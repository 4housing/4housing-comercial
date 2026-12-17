-- ============================================================================
-- Administración / Comercial — Circuito de cobro, cierre:
--   registro de facturas y notas de crédito, retenciones y percepciones,
--   aviso de factura vencida, cobranza sincronizada con el plan y adjuntos.
-- ============================================================================
-- Correr en Supabase wcpkpwxhqdcdljfwzcmy después de 2026-12-18-cobro-iva-certificar-adicional.sql.
-- Idempotente. Decisiones (Pablo, 18/12/2026):
--   1) El registro de facturas es public.facturas (ya existía, vacía): cada factura y cada
--      nota de crédito de un cobro queda ahí, con neto, IVA, percepciones y total. Se cargan
--      las facturas que ya estaban en el plan. Los pagos registran las RETENCIONES que nos
--      hacen (IIBB, Ganancias, IVA, SUSS…) y las percepciones/IVA que cancelan.
--   2) Aviso por mail y Teams cuando una factura del plan vence sin cobrarse (y cada 7 días).
--   3) El monto de la cobranza (monto_total) se sincroniza con el plan de cobro.
--   4) Corregir una factura: nota de crédito por el total (anula la factura; el cobro vuelve
--      a certificado / pendiente y se vuelve a facturar).
--   5) Avisos: administracion@ (Alexis), facturacion@ (Santiago), micaela@.
--   7) Adjuntos (facturas, NC, certificados de retención, actas) en el bucket "cobranzas".
-- ============================================================================

-- 1) Registro de facturas -----------------------------------------------------
alter table public.facturas add column if not exists cobro_plan_id    uuid references public.cobro_plan(id) on delete set null;
alter table public.facturas add column if not exists entidad_id       text;
alter table public.facturas add column if not exists iva_pct          numeric(5,2);
alter table public.facturas add column if not exists percepciones     jsonb not null default '[]'::jsonb;  -- [{tipo, jurisdiccion, monto}]
alter table public.facturas add column if not exists percepciones_total numeric(16,2) not null default 0;
alter table public.facturas add column if not exists factura_origen_id uuid references public.facturas(id) on delete set null;  -- NC → factura que anula
alter table public.facturas add column if not exists anulada_por      uuid references public.facturas(id) on delete set null;  -- factura → NC que la anula
alter table public.facturas add column if not exists motivo           text;
create index if not exists facturas_cobro_plan on public.facturas (cobro_plan_id);
create index if not exists facturas_cobranza   on public.facturas (cobranza_id);

drop policy if exists facturas_adminfin_sel on public.facturas;
create policy facturas_adminfin_sel on public.facturas for select to authenticated using (public.adminfin_puede_ver('cobranzas'));
drop policy if exists facturas_adminfin_ins on public.facturas;
create policy facturas_adminfin_ins on public.facturas for insert to authenticated with check (public.adminfin_puede_editar('cobranzas'));
drop policy if exists facturas_adminfin_upd on public.facturas;
create policy facturas_adminfin_upd on public.facturas for update to authenticated using (public.adminfin_puede_editar('cobranzas')) with check (public.adminfin_puede_editar('cobranzas'));

alter table public.cobro_plan add column if not exists factura_id uuid references public.facturas(id) on delete set null;
alter table public.cobro_plan add column if not exists factura_percepciones_total numeric(16,2);

-- Retenciones y percepciones en los pagos
alter table public.pagos add column if not exists retenciones       jsonb not null default '[]'::jsonb;  -- [{tipo, jurisdiccion, certificado, monto}]
alter table public.pagos add column if not exists retenciones_total numeric(16,2) not null default 0;
alter table public.pagos add column if not exists percepciones      numeric(16,2);   -- percepciones de la factura que cancela este pago

-- Vencimiento de un cobro facturado (fecha de factura + días de la condición)
create or replace function public.cobro_vencimiento(p_fecha date, p_cond text, p_dias int) returns date
language sql immutable as $$ select case when p_fecha is null then null when p_cond = 'dias_factura' then p_fecha + coalesce(p_dias,0) else p_fecha end $$;

-- Facturar: además del cobro, deja la factura en el registro (o corrige la vigente)
drop function if exists public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric, numeric);
create or replace function public.cobro_plan_facturar(p_id uuid, p_nro text, p_fecha date, p_moneda text, p_monto numeric,
                                                      p_tc numeric default null, p_iva_pct numeric default null,
                                                      p_percepciones jsonb default '[]'::jsonb, p_comprobante text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  r      public.cobro_plan%rowtype;
  c      public.cobranzas%rowtype;
  v_iva  numeric; v_perc numeric; v_fid uuid;
  v_usr  text := coalesce(auth.jwt()->>'email', auth.uid()::text);
begin
  if not public.adminfin_puede_editar('cobranzas') then raise exception 'PLAN_COBRO: no tenés permiso para editar Cobranzas'; end if;
  if nullif(trim(coalesce(p_nro,'')),'') is null or p_fecha is null or p_moneda not in ('USD','ARS') or coalesce(p_monto,0) <= 0 then
    raise exception 'PLAN_COBRO: faltan datos de la factura (N°, fecha, moneda y monto)';
  end if;
  if p_iva_pct is not null and (p_iva_pct < 0 or p_iva_pct > 50) then raise exception 'PLAN_COBRO: porcentaje de IVA inválido'; end if;
  select * into r from public.cobro_plan where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
  if r.estado = 'anulado' then raise exception 'PLAN_COBRO: el cobro está anulado'; end if;
  select * into c from public.cobranzas where id = r.cobranza_id;
  v_iva  := round(p_monto * coalesce(p_iva_pct,0) / 100, 2);
  v_perc := coalesce((select sum((x->>'monto')::numeric) from jsonb_array_elements(coalesce(p_percepciones,'[]'::jsonb)) x), 0);

  if r.factura_id is not null and exists (select 1 from public.facturas f where f.id = r.factura_id and f.anulada_por is null) then
    update public.facturas set numero = trim(p_nro), comprobante = coalesce(p_comprobante, comprobante), fecha_emision = p_fecha,
           fecha_vencimiento = public.cobro_vencimiento(p_fecha, r.condicion, r.dias), neto = p_monto, iva_pct = p_iva_pct, iva = v_iva,
           percepciones = coalesce(p_percepciones,'[]'::jsonb), percepciones_total = v_perc, total = p_monto + v_iva + v_perc,
           moneda = p_moneda, cotizacion_usd = p_tc, entidad_id = r.entidad_id
     where id = r.factura_id
    returning id into v_fid;
  else
    insert into public.facturas (cobranza_id, cobro_plan_id, tipo, comprobante, numero, fecha_emision, fecha_vencimiento, cliente_cuit, razon_social,
                                 neto, iva_pct, iva, percepciones, percepciones_total, total, moneda, cotizacion_usd, estado_cobro, monto_cobrado,
                                 origen, creado_por, entidad_id)
    values (r.cobranza_id, r.id, 'factura', p_comprobante, trim(p_nro), p_fecha, public.cobro_vencimiento(p_fecha, r.condicion, r.dias), c.cuit, c.razon_social,
            p_monto, p_iva_pct, v_iva, coalesce(p_percepciones,'[]'::jsonb), v_perc, p_monto + v_iva + v_perc, p_moneda, p_tc,
            case when r.estado = 'cobrado' then 'cobrado' else 'pendiente' end, 0, 'manual', v_usr, r.entidad_id)
    returning id into v_fid;
  end if;

  -- un cobro ya cobrado (marcado antes sin factura) conserva su estado: solo se completan los datos
  update public.cobro_plan set estado = case when r.estado = 'cobrado' then 'cobrado' else 'facturado' end,
         factura_id = v_fid, factura_nro = trim(p_nro), factura_fecha = p_fecha, factura_moneda = p_moneda, factura_monto = p_monto,
         tc_aplicado = p_tc, factura_iva_pct = p_iva_pct, factura_percepciones_total = v_perc, facturado_por = v_usr
   where id = p_id;
  return v_fid;
end $$;
revoke all on function public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric, numeric, jsonb, text) from public, anon;
grant execute on function public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric, numeric, jsonb, text) to authenticated;

-- Nota de crédito por el total: anula la factura vigente del cobro. El cobro vuelve a
-- "certificado" (si lo estaba) o "pendiente" y se vuelve a facturar. Si tiene pagos
-- imputados, primero hay que quitarlos o imputarlos a otro cobro.
create or replace function public.cobro_plan_nota_credito(p_id uuid, p_nro text, p_fecha date, p_motivo text, p_comprobante text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  r     public.cobro_plan%rowtype;
  f     public.facturas%rowtype;
  v_nc  uuid;
  v_usr text := coalesce(auth.jwt()->>'email', auth.uid()::text);
begin
  if not public.adminfin_puede_editar('cobranzas') then raise exception 'PLAN_COBRO: no tenés permiso para editar Cobranzas'; end if;
  if nullif(trim(coalesce(p_nro,'')),'') is null or p_fecha is null or nullif(trim(coalesce(p_motivo,'')),'') is null then
    raise exception 'PLAN_COBRO: faltan datos de la nota de crédito (N°, fecha y motivo)';
  end if;
  select * into r from public.cobro_plan where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
  if r.factura_id is null then raise exception 'PLAN_COBRO: el cobro no tiene una factura cargada en el registro'; end if;
  if exists (select 1 from public.pagos g where g.cobro_plan_id = p_id) then
    raise exception 'PLAN_COBRO: el cobro tiene pagos imputados; quitalos o imputalos a otro cobro antes de anular la factura';
  end if;
  select * into f from public.facturas where id = r.factura_id;
  if f.anulada_por is not null then raise exception 'PLAN_COBRO: esa factura ya está anulada'; end if;
  insert into public.facturas (cobranza_id, cobro_plan_id, tipo, comprobante, numero, fecha_emision, cliente_cuit, razon_social, neto, iva_pct, iva,
                               percepciones, percepciones_total, total, moneda, cotizacion_usd, estado_cobro, monto_cobrado, origen, creado_por,
                               entidad_id, factura_origen_id, motivo)
  values (f.cobranza_id, f.cobro_plan_id, 'nota_credito', p_comprobante, trim(p_nro), p_fecha, f.cliente_cuit, f.razon_social, f.neto, f.iva_pct, f.iva,
          f.percepciones, f.percepciones_total, f.total, f.moneda, f.cotizacion_usd, 'cobrado', 0, 'manual', v_usr, f.entidad_id, f.id, trim(p_motivo))
  returning id into v_nc;
  update public.facturas set anulada_por = v_nc where id = f.id;
  update public.cobro_plan set estado = case when certificado_en is not null then 'certificado' else 'pendiente' end,
         factura_id = null, factura_nro = null, factura_fecha = null, factura_moneda = null, factura_monto = null,
         tc_aplicado = null, factura_iva_pct = null, factura_percepciones_total = null, facturado_por = null
   where id = p_id;
  return v_nc;
end $$;
revoke all on function public.cobro_plan_nota_credito(uuid, text, date, text, text) from public, anon;
grant execute on function public.cobro_plan_nota_credito(uuid, text, date, text, text) to authenticated;

-- Las facturas que ya estaban cargadas en el plan pasan al registro
do $$
declare r record; v_fid uuid;
begin
  for r in select p.*, c.cuit, c.razon_social from public.cobro_plan p left join public.cobranzas c on c.id = p.cobranza_id
            where p.factura_nro is not null and p.factura_id is null loop
    insert into public.facturas (cobranza_id, cobro_plan_id, tipo, numero, fecha_emision, fecha_vencimiento, cliente_cuit, razon_social,
                                 neto, iva_pct, iva, total, moneda, cotizacion_usd, estado_cobro, monto_cobrado, origen, creado_por, entidad_id)
    values (r.cobranza_id, r.id, 'factura', r.factura_nro, r.factura_fecha, public.cobro_vencimiento(r.factura_fecha, r.condicion, r.dias),
            r.cuit, r.razon_social, r.factura_monto, r.factura_iva_pct, round(coalesce(r.factura_monto,0) * coalesce(r.factura_iva_pct,0) / 100, 2),
            coalesce(r.factura_monto,0) * (1 + coalesce(r.factura_iva_pct,0) / 100), coalesce(r.factura_moneda, r.moneda), r.tc_aplicado,
            case when r.estado = 'cobrado' then 'cobrado' else 'pendiente' end, 0, 'manual', coalesce(r.facturado_por, 'migración'), r.entidad_id)
    returning id into v_fid;
    update public.cobro_plan set factura_id = v_fid where id = r.id;
    update public.pagos set factura_id = v_fid where cobro_plan_id = r.id and factura_id is null;
  end loop;
end $$;

-- 3) La cobranza sigue al plan: monto_total = suma de los cobros no anulados -----------
create or replace function public.cobro_plan_sync_cobranza() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_ids uuid[];
begin
  v_ids := array_remove(array[case when TG_OP <> 'INSERT' then OLD.cobranza_id end, case when TG_OP <> 'DELETE' then NEW.cobranza_id end], null);
  update public.cobranzas c set monto_total = s.total
    from (select cobranza_id, sum(monto) total from public.cobro_plan where cobranza_id = any(v_ids) and estado <> 'anulado' group by cobranza_id) s
   where c.id = s.cobranza_id and c.monto_total is distinct from s.total;
  return null;
end $$;
drop trigger if exists trg_cobro_plan_sync_cobranza on public.cobro_plan;
create trigger trg_cobro_plan_sync_cobranza after insert or delete or update of monto, estado, cobranza_id on public.cobro_plan
  for each row execute function public.cobro_plan_sync_cobranza();
update public.cobranzas c set monto_total = s.total
  from (select cobranza_id, sum(monto) total from public.cobro_plan where cobranza_id is not null and estado <> 'anulado' group by cobranza_id) s
 where c.id = s.cobranza_id and c.monto_total is distinct from s.total;

-- 2) Aviso de factura vencida -------------------------------------------------
alter table public.cobro_avisos drop constraint if exists cobro_avisos_tipo_check;
alter table public.cobro_avisos add constraint cobro_avisos_tipo_check
  check (tipo in ('venta_ganada','certificado','cobro_proximo','plan_renegociado','factura_vencida'));

create or replace function public.cobro_avisos_vencidas() returns int
language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  insert into public.cobro_avisos (tipo, numero, ref, cotizacion_id, cobranza_id, cobro_plan_id, datos)
  select 'factura_vencida', d->>'numero', d->>'ref', p.cotizacion_id, p.cobranza_id, p.id,
         d || jsonb_build_object('cobro', to_jsonb(p), 'vencimiento', v.vence, 'dias_vencida', current_date - v.vence, 'entidad', e.nombre,
                                 'cobrado', coalesce((select sum(coalesce(g.monto,0) + coalesce(g.retenciones_total,0) - coalesce(g.iva,0) - coalesce(g.percepciones,0))
                                                       from public.pagos g where g.cobro_plan_id = p.id), 0))
    from public.cobro_plan p
    cross join lateral (select public.cobro_vencimiento(p.factura_fecha, p.condicion, p.dias) vence) v
    left join public.cobro_entidades e on e.id = p.entidad_id
    cross join lateral (select public.cobro_aviso_datos_oe(p.cotizacion_id) d) x
   where p.estado = 'facturado' and v.vence < current_date
     and not exists (select 1 from public.cobro_avisos a where a.tipo = 'factura_vencida' and a.cobro_plan_id = p.id
                       and a.creado_en > now() - interval '6 days 12 hours');
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function public.cobro_avisos_vencidas() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname = 'cobro-avisos-proximos';
select cron.schedule('cobro-avisos-proximos', '0 11 * * *', 'select public.cobro_avisos_proximos(), public.cobro_avisos_vencidas()');   -- 08:00 ART

-- 5) Destinatarios: Alexis (administración), Santiago (facturación) y Micaela
update public.cobro_avisos_config set valor = 'administracion@4housing.com.ar,facturacion@4housing.com.ar,micaela@4housing.com.ar'
 where clave = 'destinatarios';

-- 7) Adjuntos -----------------------------------------------------------------
insert into storage.buckets (id, name, public) values ('cobranzas', 'cobranzas', false) on conflict (id) do nothing;

create table if not exists public.cobro_adjuntos (
  id            uuid primary key default gen_random_uuid(),
  cobranza_id   uuid references public.cobranzas(id) on delete cascade,
  cotizacion_id uuid,
  cobro_plan_id uuid references public.cobro_plan(id) on delete set null,
  factura_id    uuid references public.facturas(id) on delete set null,
  pago_id       uuid references public.pagos(id) on delete set null,
  tipo          text not null default 'otro' check (tipo in ('factura','nota_credito','retencion','acta','comprobante_pago','otro')),
  nombre        text not null,
  path          text not null,
  tamano        bigint,
  subido_por    text,
  created_at    timestamptz not null default now()
);
create index if not exists cobro_adjuntos_cobranza on public.cobro_adjuntos (cobranza_id);
create index if not exists cobro_adjuntos_cot on public.cobro_adjuntos (cotizacion_id);
alter table public.cobro_adjuntos enable row level security;
revoke all on public.cobro_adjuntos from anon;
grant select, insert, delete on public.cobro_adjuntos to authenticated;
drop policy if exists cobro_adjuntos_sel on public.cobro_adjuntos;
create policy cobro_adjuntos_sel on public.cobro_adjuntos for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.adminfin_puede_ver('cobranzas'));
drop policy if exists cobro_adjuntos_ins on public.cobro_adjuntos;
create policy cobro_adjuntos_ins on public.cobro_adjuntos for insert to authenticated
  with check (public.puede_editar_sector('fhcomercial') or public.adminfin_puede_editar('cobranzas'));
drop policy if exists cobro_adjuntos_del on public.cobro_adjuntos;
create policy cobro_adjuntos_del on public.cobro_adjuntos for delete to authenticated
  using (public.adminfin_puede_editar('cobranzas') or subido_por = coalesce(auth.jwt()->>'email', auth.uid()::text));

drop policy if exists cobranzas_obj_sel on storage.objects;
create policy cobranzas_obj_sel on storage.objects for select to authenticated
  using (bucket_id = 'cobranzas' and (public.tiene_sector('fhcomercial') or public.adminfin_puede_ver('cobranzas')));
drop policy if exists cobranzas_obj_ins on storage.objects;
create policy cobranzas_obj_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'cobranzas' and (public.puede_editar_sector('fhcomercial') or public.adminfin_puede_editar('cobranzas')));
drop policy if exists cobranzas_obj_del on storage.objects;
create policy cobranzas_obj_del on storage.objects for delete to authenticated
  using (bucket_id = 'cobranzas' and (public.adminfin_puede_editar('cobranzas') or owner = auth.uid()));
