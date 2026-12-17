-- ============================================================================
-- Comercial / Administración — Circuito de cobro: certificado, factura por cobro,
-- TC y diferencia de cambio, avisos automáticos.
-- ============================================================================
-- Correr en Supabase wcpkpwxhqdcdljfwzcmy después de 2026-12-17-plan-crea-cobranza.sql.
-- Idempotente. Decisiones (Pablo, 17/12/2026):
--   * Estado "certificado / a facturar": lo marca COMERCIAL (RPC cobro_plan_certificar).
--   * Factura POR COBRO (no por venta): N°, fecha, moneda, monto y TC aplicado
--     (RPC cobro_plan_facturar, Administración). Vencimiento = fecha factura + días.
--   * Pagos imputados a un cobro del plan, con TC del cobro y diferencia de cambio.
--   * Avisos por mail y Teams a Alexis, Santiago y Micaela, desde la BASE (no desde el
--     navegador): venta ganada / nueva cobranza, cobro certificado, cobro próximo
--     (7 días) y renegociación del plan. Quedan registrados en cobro_avisos.
--   * El NÚMERO de proyecto (4417) es la clave que cruza las apps: numero_proyecto().
--   * Guardar el plan ya no borra y recrea: actualiza cada cobro por id, así no se
--     pierden facturas ni pagos imputados.
-- ============================================================================

-- 0) Número de proyecto: lo único que es igual en todas las apps (OE-V-4417-01, IF4417, 4417)
create or replace function public.numero_proyecto(p text) returns text
language sql immutable as $$ select (regexp_match(coalesce(p,''), '(\d{3,})'))[1] $$;

-- 1) Cobro: certificado + factura + TC
alter table public.cobro_plan add column if not exists certificado_en   date;
alter table public.cobro_plan add column if not exists certificado_por  text;
alter table public.cobro_plan add column if not exists certificado_nota text;
alter table public.cobro_plan add column if not exists factura_nro      text;
alter table public.cobro_plan add column if not exists factura_fecha    date;
alter table public.cobro_plan add column if not exists factura_moneda   text check (factura_moneda is null or factura_moneda in ('USD','ARS'));
alter table public.cobro_plan add column if not exists factura_monto    numeric(16,2);
alter table public.cobro_plan add column if not exists tc_aplicado      numeric(14,4);
alter table public.cobro_plan add column if not exists facturado_por    text;
alter table public.cobro_plan drop constraint if exists cobro_plan_estado_check;
alter table public.cobro_plan add constraint cobro_plan_estado_check
  check (estado in ('pendiente','certificado','facturado','cobrado','anulado'));

-- 2) Pagos imputados a un cobro, con TC y diferencia de cambio
alter table public.pagos add column if not exists cobro_plan_id uuid references public.cobro_plan(id) on delete set null;
alter table public.pagos add column if not exists moneda       text check (moneda is null or moneda in ('USD','ARS'));
alter table public.pagos add column if not exists tc_cobro     numeric(14,4);
alter table public.pagos add column if not exists dif_cambio   numeric(16,2);   -- en ARS: (TC cobro − TC factura) × USD cubiertos
create index if not exists pagos_cobro_plan on public.pagos (cobro_plan_id);

-- 3) Guardar plan: upsert por id (conserva certificado / factura / pagos)
create or replace function public.cobro_plan_guardar(p_cotizacion uuid, p_filas jsonb, p_motivo text default null, p_esquema jsonb default null)
returns setof public.cobro_plan
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_estado  text;
  v_unidad  text;
  v_moneda  text;
  v_suma    numeric;
  v_antes   jsonb;
  v_usuario text := coalesce(auth.jwt()->>'email', auth.uid()::text);
  v_cob     uuid;
  v_ref     text;
  v_esq_antes jsonb;
  v_ids     uuid[];
  v_bloq    text;
begin
  select estado, unidad_negocio, coalesce(moneda,'USD'), ref into v_estado, v_unidad, v_moneda, v_ref
    from public.cotizaciones where id = p_cotizacion;
  if not found then raise exception 'PLAN_COBRO: la OE no existe o no tenés acceso'; end if;
  if coalesce(v_unidad,'rental') <> 'ventas' then raise exception 'PLAN_COBRO: solo aplica a OE de Ventas'; end if;
  if jsonb_typeof(p_filas) <> 'array' or jsonb_array_length(p_filas) = 0 then
    raise exception 'PLAN_COBRO: el plan no tiene filas';
  end if;
  select coalesce(sum((f->>'porcentaje')::numeric),0) into v_suma from jsonb_array_elements(p_filas) f;
  if abs(v_suma - 100) > 0.01 then
    raise exception 'PLAN_COBRO: los porcentajes suman % %% (tienen que sumar 100 %%)', round(v_suma,2);
  end if;
  if exists (select 1 from jsonb_array_elements(p_filas) f where coalesce(f->>'moneda',v_moneda) <> v_moneda) then
    raise exception 'PLAN_COBRO: todas las filas tienen que estar en la moneda de la OE (%)', v_moneda;
  end if;
  if v_estado = 'ganada' and nullif(trim(coalesce(p_motivo,'')),'') is null then
    raise exception 'PLAN_COBRO: la OE ya está ganada; para cambiar el plan hay que indicar el motivo';
  end if;

  select coalesce(jsonb_agg(to_jsonb(p) order by p.orden), '[]'::jsonb), max(p.cobranza_id::text)::uuid
    into v_antes, v_cob
    from public.cobro_plan p where p.cotizacion_id = p_cotizacion;

  if v_cob is null then
    select c.id into v_cob from public.cobranzas c
     where c.oportunidad_id in (select o.id from public.oportunidades o where o.cotizacion_id = p_cotizacion)
        or (v_ref is not null and c.ref = v_ref)
     order by c.created_at desc limit 1;
  end if;
  if v_cob is null and v_estado = 'ganada' then
    insert into public.cobranzas (ref, cliente_id, razon_social, monto_total, moneda, forma_pago, estado, notas, unidad_negocio)
    select q.ref, q.cliente_id, q.cliente,
           (select sum((f->>'monto')::numeric) from jsonb_array_elements(p_filas) f), v_moneda,
           (select jsonb_agg(jsonb_build_object('concepto', coalesce(f->>'descripcion', f->>'tipo'), 'monto', (f->>'monto')::numeric) order by o)
              from jsonb_array_elements(p_filas) with ordinality as t(f, o)),
           'pendiente', 'Creada al cargar el plan de cobro de una OE ya ganada.', 'ventas'
      from public.cotizaciones q where q.id = p_cotizacion
    returning id into v_cob;
  end if;

  -- ids que vienen (solo los que ya son de esta OE)
  select coalesce(array_agg((f->>'id')::uuid), '{}') into v_ids
    from jsonb_array_elements(p_filas) f
   where nullif(f->>'id','') is not null
     and exists (select 1 from public.cobro_plan p where p.id = (f->>'id')::uuid and p.cotizacion_id = p_cotizacion);

  -- no se puede quitar un cobro ya certificado / facturado / cobrado o con pagos imputados
  select string_agg(coalesce(p.descripcion, p.tipo)||' ('||p.estado||')', ', ') into v_bloq
    from public.cobro_plan p
   where p.cotizacion_id = p_cotizacion and not (p.id = any(v_ids))
     and (p.estado <> 'pendiente' or exists (select 1 from public.pagos g where g.cobro_plan_id = p.id));
  if v_bloq is not null then
    raise exception 'PLAN_COBRO: no se puede quitar un cobro ya certificado, facturado o cobrado: %', v_bloq;
  end if;
  -- ni cambiarle el monto a uno ya facturado o cobrado
  select string_agg(coalesce(p.descripcion, p.tipo), ', ') into v_bloq
    from public.cobro_plan p join jsonb_array_elements(p_filas) f on (f->>'id')::uuid = p.id
   where p.cotizacion_id = p_cotizacion and nullif(f->>'id','') is not null
     and p.estado in ('facturado','cobrado') and abs(p.monto - (f->>'monto')::numeric) > 0.009;
  if v_bloq is not null then
    raise exception 'PLAN_COBRO: no se puede cambiar el monto de un cobro ya facturado o cobrado: %', v_bloq;
  end if;

  delete from public.cobro_plan where cotizacion_id = p_cotizacion and not (id = any(v_ids));

  -- actualizar los que siguen (solo los datos que carga Comercial)
  update public.cobro_plan p set
         orden = t.ord::int - 1, tipo = t.f->>'tipo', descripcion = nullif(t.f->>'descripcion',''),
         porcentaje = (t.f->>'porcentaje')::numeric, monto = (t.f->>'monto')::numeric, moneda = v_moneda,
         fecha_estimada = (t.f->>'fecha_estimada')::date, condicion = t.f->>'condicion', dias = nullif(t.f->>'dias','')::int,
         tc_criterio = nullif(t.f->>'tc_criterio',''), garantia = nullif(t.f->>'garantia',''), entidad_id = t.f->>'entidad_id',
         hito = nullif(t.f->>'hito',''), hito_pct = nullif(t.f->>'hito_pct','')::numeric, bruto = nullif(t.f->>'bruto','')::numeric,
         bruto_directo = nullif(t.f->>'bruto_directo','')::numeric, bruto_indirecto = nullif(t.f->>'bruto_indirecto','')::numeric,
         descuento_anticipo = nullif(t.f->>'descuento_anticipo','')::numeric,
         cobranza_id = coalesce(p.cobranza_id, v_cob)
    from jsonb_array_elements(p_filas) with ordinality as t(f, ord)
   where nullif(t.f->>'id','') is not null and p.id = (t.f->>'id')::uuid and p.cotizacion_id = p_cotizacion;

  -- insertar los nuevos (siempre pendientes)
  insert into public.cobro_plan (cotizacion_id, cobranza_id, orden, tipo, descripcion, porcentaje, monto, moneda,
                                 fecha_estimada, condicion, dias, tc_criterio, garantia, entidad_id, estado, creado_por,
                                 hito, hito_pct, bruto, bruto_directo, bruto_indirecto, descuento_anticipo)
  select p_cotizacion, v_cob, ord::int - 1,
         f->>'tipo', nullif(f->>'descripcion',''), (f->>'porcentaje')::numeric, (f->>'monto')::numeric, v_moneda,
         (f->>'fecha_estimada')::date, f->>'condicion', nullif(f->>'dias','')::int,
         nullif(f->>'tc_criterio',''), nullif(f->>'garantia',''), f->>'entidad_id', 'pendiente', v_usuario,
         nullif(f->>'hito',''), nullif(f->>'hito_pct','')::numeric, nullif(f->>'bruto','')::numeric,
         nullif(f->>'bruto_directo','')::numeric, nullif(f->>'bruto_indirecto','')::numeric, nullif(f->>'descuento_anticipo','')::numeric
    from jsonb_array_elements(p_filas) with ordinality as t(f, ord)
   where nullif(f->>'id','') is null or not ((f->>'id')::uuid = any(v_ids));

  select e.config into v_esq_antes from public.cobro_esquema e where e.cotizacion_id = p_cotizacion;
  if p_esquema is null then
    delete from public.cobro_esquema where cotizacion_id = p_cotizacion;
  else
    insert into public.cobro_esquema (cotizacion_id, config, actualizado_en, actualizado_por)
    values (p_cotizacion, p_esquema, now(), v_usuario)
    on conflict (cotizacion_id) do update set config = excluded.config, actualizado_en = now(), actualizado_por = v_usuario;
  end if;

  if v_antes <> '[]'::jsonb or v_estado = 'ganada' then
    insert into public.cobro_plan_historial (cotizacion_id, motivo, usuario, antes, despues, esquema_antes, esquema_despues)
    select p_cotizacion, nullif(trim(coalesce(p_motivo,'')),''), v_usuario, v_antes,
           (select jsonb_agg(to_jsonb(p) order by p.orden) from public.cobro_plan p where p.cotizacion_id = p_cotizacion),
           v_esq_antes, p_esquema;
  end if;

  return query select * from public.cobro_plan where cotizacion_id = p_cotizacion order by orden;
end $$;
revoke all on function public.cobro_plan_guardar(uuid, jsonb, text, jsonb) from public, anon;
grant execute on function public.cobro_plan_guardar(uuid, jsonb, text, jsonb) to authenticated;

-- 4) Comercial certifica (o deshace la certificación de) un cobro
create or replace function public.cobro_plan_certificar(p_id uuid, p_fecha date default current_date, p_nota text default null, p_deshacer boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare v_est text;
begin
  if not public.puede_editar_sector('fhcomercial') then raise exception 'PLAN_COBRO: solo Comercial puede certificar un cobro'; end if;
  select estado into v_est from public.cobro_plan where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
  if p_deshacer then
    if v_est <> 'certificado' then raise exception 'PLAN_COBRO: el cobro no está certificado (está %)', v_est; end if;
    update public.cobro_plan set estado = 'pendiente', certificado_en = null, certificado_por = null, certificado_nota = null where id = p_id;
  else
    if v_est <> 'pendiente' then raise exception 'PLAN_COBRO: solo se certifica un cobro pendiente (está %)', v_est; end if;
    update public.cobro_plan set estado = 'certificado', certificado_en = coalesce(p_fecha, current_date),
           certificado_por = coalesce(auth.jwt()->>'email', auth.uid()::text), certificado_nota = nullif(trim(coalesce(p_nota,'')),'')
     where id = p_id;
  end if;
end $$;
revoke all on function public.cobro_plan_certificar(uuid, date, text, boolean) from public, anon;
grant execute on function public.cobro_plan_certificar(uuid, date, text, boolean) to authenticated;

-- 5) Administración factura un cobro (N°, fecha, moneda, monto, TC aplicado)
create or replace function public.cobro_plan_facturar(p_id uuid, p_nro text, p_fecha date, p_moneda text, p_monto numeric, p_tc numeric default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_est text;
begin
  if not public.adminfin_puede_editar('cobranzas') then raise exception 'PLAN_COBRO: no tenés permiso para editar Cobranzas'; end if;
  if nullif(trim(coalesce(p_nro,'')),'') is null or p_fecha is null or p_moneda not in ('USD','ARS') or coalesce(p_monto,0) <= 0 then
    raise exception 'PLAN_COBRO: faltan datos de la factura (N°, fecha, moneda y monto)';
  end if;
  select estado into v_est from public.cobro_plan where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
  if v_est = 'anulado' then raise exception 'PLAN_COBRO: el cobro está anulado'; end if;
  -- un cobro ya cobrado (marcado antes sin factura) conserva su estado: solo se completan los datos
  update public.cobro_plan set estado = case when v_est = 'cobrado' then 'cobrado' else 'facturado' end, factura_nro = trim(p_nro), factura_fecha = p_fecha, factura_moneda = p_moneda,
         factura_monto = p_monto, tc_aplicado = p_tc, facturado_por = coalesce(auth.jwt()->>'email', auth.uid()::text)
   where id = p_id;
end $$;
revoke all on function public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric) from public, anon;
grant execute on function public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric) to authenticated;

-- cobro_plan_marcar: Administración ya no "certifica" (eso es de Comercial)
create or replace function public.cobro_plan_marcar(p_id uuid, p_estado text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.adminfin_puede_editar('cobranzas') then raise exception 'PLAN_COBRO: no tenés permiso para editar Cobranzas'; end if;
  if p_estado not in ('pendiente','facturado','cobrado','anulado') then raise exception 'PLAN_COBRO: estado inválido'; end if;
  update public.cobro_plan set estado = p_estado where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
end $$;

-- 6) Avisos: bandeja de salida + configuración
create table if not exists public.cobro_avisos (
  id           bigint generated always as identity primary key,
  tipo         text not null check (tipo in ('venta_ganada','certificado','cobro_proximo','plan_renegociado')),
  numero       text,
  ref          text,
  cotizacion_id uuid,
  cobranza_id  uuid,
  cobro_plan_id uuid,
  datos        jsonb not null default '{}'::jsonb,
  creado_en    timestamptz not null default now(),
  enviado_en   timestamptz,
  intentos     int not null default 0,
  error        text
);
create index if not exists cobro_avisos_pend on public.cobro_avisos (enviado_en) where enviado_en is null;
alter table public.cobro_avisos enable row level security;
revoke all on public.cobro_avisos from anon;
grant select on public.cobro_avisos to authenticated;
drop policy if exists cobro_avisos_sel on public.cobro_avisos;
create policy cobro_avisos_sel on public.cobro_avisos for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.adminfin_puede_ver('cobranzas'));

create table if not exists public.cobro_avisos_config (clave text primary key, valor text not null);
alter table public.cobro_avisos_config enable row level security;
revoke all on public.cobro_avisos_config from anon, authenticated;   -- solo la función de envío (service role)
insert into public.cobro_avisos_config (clave, valor) values
  ('destinatarios', 'administracion@4housing.com.ar,facturacion@4housing.com.ar,micaela@4housing.com.ar'),
  ('app_admin_url', 'https://4housing.github.io/4housing-adminfin/#cobranzas'),
  ('app_comercial_url', 'https://4housing.github.io/4housing-comercial/'),
  ('dias_aviso_proximo', '7')
on conflict (clave) do nothing;
-- teams_webhook: se carga aparte (es la URL firmada del Workflow de Teams que ya usa el CRM)

-- datos comunes de una OE para los avisos
create or replace function public.cobro_aviso_datos_oe(p_cot uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ref', q.ref, 'numero', public.numero_proyecto(q.ref), 'cliente', q.cliente,
           'proyecto', coalesce(nullif(q.proyecto,''), q.titulo), 'comercial', q.comercial, 'moneda', coalesce(q.moneda,'USD'))
    from public.cotizaciones q where q.id = p_cot
$$;

-- 6a) nueva cobranza (venta ganada, o plan cargado a una OE ya ganada)
create or replace function public.cobro_aviso_cobranza() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_cot uuid; v_com text;
begin
  select q.id, q.comercial into v_cot, v_com from public.cotizaciones q where q.ref = NEW.ref order by q.updated_at desc nulls last limit 1;
  insert into public.cobro_avisos (tipo, numero, ref, cotizacion_id, cobranza_id, datos)
  values ('venta_ganada', public.numero_proyecto(NEW.ref), NEW.ref, v_cot, NEW.id,
          jsonb_build_object('cliente', NEW.razon_social, 'cuit', NEW.cuit, 'monto', NEW.monto_total, 'moneda', NEW.moneda,
            'unidad', NEW.unidad_negocio, 'comercial', v_com, 'forma_pago', NEW.forma_pago, 'nota', NEW.notas));
  return NEW;
end $$;
drop trigger if exists trg_cobro_aviso_cobranza on public.cobranzas;
create trigger trg_cobro_aviso_cobranza after insert on public.cobranzas
  for each row execute function public.cobro_aviso_cobranza();

-- 6b) cobro certificado
create or replace function public.cobro_aviso_certificado() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if NEW.estado = 'certificado' and OLD.estado is distinct from 'certificado' then
    insert into public.cobro_avisos (tipo, numero, ref, cotizacion_id, cobranza_id, cobro_plan_id, datos)
    select 'certificado', d->>'numero', d->>'ref', NEW.cotizacion_id, NEW.cobranza_id, NEW.id,
           d || jsonb_build_object('cobro', to_jsonb(NEW), 'entidad', (select nombre from public.cobro_entidades where id = NEW.entidad_id))
      from (select public.cobro_aviso_datos_oe(NEW.cotizacion_id) d) x;
  end if;
  return NEW;
end $$;
drop trigger if exists trg_cobro_aviso_certificado on public.cobro_plan;
create trigger trg_cobro_aviso_certificado after update of estado on public.cobro_plan
  for each row execute function public.cobro_aviso_certificado();

-- 6c) renegociación del plan (cambio con motivo en una OE ganada)
create or replace function public.cobro_aviso_renegociado() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if NEW.motivo is not null and jsonb_array_length(coalesce(NEW.antes,'[]'::jsonb)) > 0 then
    insert into public.cobro_avisos (tipo, numero, ref, cotizacion_id, datos)
    select 'plan_renegociado', d->>'numero', d->>'ref', NEW.cotizacion_id,
           d || jsonb_build_object('motivo', NEW.motivo, 'usuario', NEW.usuario, 'antes', NEW.antes, 'despues', NEW.despues)
      from (select public.cobro_aviso_datos_oe(NEW.cotizacion_id) d) x;
  end if;
  return NEW;
end $$;
drop trigger if exists trg_cobro_aviso_renegociado on public.cobro_plan_historial;
create trigger trg_cobro_aviso_renegociado after insert on public.cobro_plan_historial
  for each row execute function public.cobro_aviso_renegociado();

-- 6d) cobros próximos (lo corre pg_cron todos los días): pendientes o certificados con
-- fecha estimada dentro de los próximos N días. Uno por cobro y por fecha (si la fecha
-- cambia, vuelve a avisar).
create or replace function public.cobro_avisos_proximos() returns int
language plpgsql security definer set search_path = public as $$
declare v_dias int := coalesce((select valor::int from public.cobro_avisos_config where clave = 'dias_aviso_proximo'), 7); v_n int;
begin
  insert into public.cobro_avisos (tipo, numero, ref, cotizacion_id, cobranza_id, cobro_plan_id, datos)
  select 'cobro_proximo', d->>'numero', d->>'ref', p.cotizacion_id, p.cobranza_id, p.id,
         d || jsonb_build_object('cobro', to_jsonb(p), 'fecha_estimada', p.fecha_estimada, 'entidad', e.nombre)
    from public.cobro_plan p
    join public.cotizaciones q on q.id = p.cotizacion_id and q.estado = 'ganada'
    left join public.cobro_entidades e on e.id = p.entidad_id
    cross join lateral (select public.cobro_aviso_datos_oe(p.cotizacion_id) d) x
   where p.estado in ('pendiente','certificado')
     and p.fecha_estimada between current_date and current_date + v_dias
     and not exists (select 1 from public.cobro_avisos a where a.tipo = 'cobro_proximo' and a.cobro_plan_id = p.id
                       and a.datos->>'fecha_estimada' = p.fecha_estimada::text);
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function public.cobro_avisos_proximos() from public, anon, authenticated;

-- 7) Tareas programadas (requieren el secreto 'avisos_cobranza_token' en el vault y la
--    Edge Function avisos-cobranza desplegada con el mismo token en AVISOS_TOKEN)
select cron.unschedule(jobid) from cron.job where jobname in ('cobro-avisos-proximos','cobro-avisos-envio');
select cron.schedule('cobro-avisos-proximos', '0 11 * * *', 'select public.cobro_avisos_proximos()');   -- 08:00 ART
select cron.schedule('cobro-avisos-envio', '*/5 * * * *', $c$
  select net.http_post(
    url := 'https://wcpkpwxhqdcdljfwzcmy.supabase.co/functions/v1/avisos-cobranza',
    headers := jsonb_build_object('content-type','application/json',
      'x-avisos-token', (select decrypted_secret from vault.decrypted_secrets where name = 'avisos_cobranza_token')),
    body := '{}'::jsonb, timeout_milliseconds := 30000)
  where exists (select 1 from public.cobro_avisos where enviado_en is null and intentos < 5)
$c$);

-- 8) Token de la función de envío: se genera y vive en el vault (no va al código).
--    La función lo valida con esta RPC (solo service_role).
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'avisos_cobranza_token') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'avisos_cobranza_token', 'Token de pg_cron → Edge Function avisos-cobranza');
  end if;
end $$;
create or replace function public.cobro_avisos_token_ok(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(p, '') <> '' and p = (select decrypted_secret from vault.decrypted_secrets where name = 'avisos_cobranza_token')
$$;
revoke all on function public.cobro_avisos_token_ok(text) from public, anon, authenticated;
grant execute on function public.cobro_avisos_token_ok(text) to service_role;
grant select, update on public.cobro_avisos to service_role;
grant select on public.cobro_avisos_config to service_role;
