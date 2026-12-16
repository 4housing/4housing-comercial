-- ============================================================================
-- Comercial — Plan de cobro estructurado (requisito excluyente para GANAR una OE
-- de Ventas). Fuente única del dato de venta/cobro para Cobranzas y para el flujo
-- de fondos de Administración.
-- ============================================================================
-- Correr en el proyecto Supabase wcpkpwxhqdcdljfwzcmy (SQL Editor). Idempotente.
--
-- Decisiones (cerradas con Pablo, 16/12/2026):
--   * Solo unidad Ventas. Rental se modela aparte.
--   * Cada cobro (fila) lleva: tipo, %, monto, fecha estimada (obligatoria),
--     condición (contado / N días de factura), criterio de TC, garantía y
--     ENTIDAD FACTURANTE (puede haber varias sociedades).
--   * El input es SOLO de Comercial (editores del sector fhcomercial). Después de
--     ganada, cada cambio (renegociación) exige MOTIVO y queda en
--     cobro_plan_historial, que no se puede editar ni borrar.
--   * Administración (sector adminfin: facturación, cobranzas, flujo de fondos) lo
--     LEE; no lo edita. Cobranzas se muda del CRM a la app de Administración
--     (4housing-adminfin): allá se imputan los cobros contra cada fila del plan.
--   * El candado está en la base, no solo en la app: no se puede pasar una OE de
--     Ventas a ganada sin un plan que sume 100 % con todas las fechas cargadas.
-- ============================================================================

-- 1) Entidades facturantes ----------------------------------------------------
create table if not exists public.cobro_entidades (
  id          text primary key,            -- ej. 'ar_4commerce'
  nombre      text not null,
  cuit        text,
  pais        text not null default 'AR',
  activa      boolean not null default true,
  creado_en   timestamptz not null default now()
);
insert into public.cobro_entidades (id, nombre, pais)
values ('ar_4commerce', '4COMMERCE SRL', 'AR')
on conflict (id) do nothing;
-- Para agregar otra sociedad (p. ej. la de Uruguay):
-- insert into public.cobro_entidades (id, nombre, cuit, pais) values ('uy_xxx', 'NOMBRE', 'RUT', 'UY');

-- 2) Plan de cobro --------------------------------------------------------------
create table if not exists public.cobro_plan (
  id              uuid primary key default gen_random_uuid(),
  cotizacion_id   uuid not null references public.cotizaciones(id) on delete cascade,
  cobranza_id     uuid references public.cobranzas(id) on delete set null,
  orden           int  not null default 0,
  tipo            text not null check (tipo in ('anticipo','certificacion','hito','saldo')),
  descripcion     text,
  porcentaje      numeric(7,4) not null check (porcentaje > 0 and porcentaje <= 100),
  monto           numeric(16,2) not null check (monto > 0),
  moneda          text not null check (moneda in ('USD','ARS')),
  fecha_estimada  date not null,
  condicion       text not null check (condicion in ('contado','dias_factura')),
  dias            int  check (dias is null or dias between 0 and 365),
  tc_criterio     text,      -- ej. 'BNA divisa vendedor, último día hábil del mes de certificación'
  garantia        text,      -- ej. 'Póliza de caución'
  entidad_id      text not null references public.cobro_entidades(id),
  estado          text not null default 'pendiente' check (estado in ('pendiente','facturado','cobrado','anulado')),
  creado_en       timestamptz not null default now(),
  creado_por      text,
  constraint cobro_plan_dias_ok check (condicion <> 'dias_factura' or dias is not null)
);
create index if not exists cobro_plan_cot on public.cobro_plan (cotizacion_id);
create index if not exists cobro_plan_fecha on public.cobro_plan (fecha_estimada);

-- 3) Historial de cambios (solo se agrega, nunca se edita ni borra) -----------
create table if not exists public.cobro_plan_historial (
  id             bigint generated always as identity primary key,
  cotizacion_id  uuid not null references public.cotizaciones(id) on delete cascade,
  motivo         text,
  usuario        text,
  antes          jsonb,
  despues        jsonb,
  creado_en      timestamptz not null default now()
);
create index if not exists cobro_plan_hist_cot on public.cobro_plan_historial (cotizacion_id);

-- 4) Permisos y RLS ----------------------------------------------------------------
-- anon no toca nada; authenticated pasa por RLS. El historial es solo lectura+alta.
revoke all on public.cobro_entidades, public.cobro_plan, public.cobro_plan_historial from anon;
grant select on public.cobro_entidades to authenticated;
grant select, insert, update, delete on public.cobro_plan to authenticated;
revoke update, delete on public.cobro_plan_historial from authenticated;
grant select, insert on public.cobro_plan_historial to authenticated;

alter table public.cobro_entidades      enable row level security;
alter table public.cobro_plan           enable row level security;
alter table public.cobro_plan_historial enable row level security;

drop policy if exists cobro_entidades_sel on public.cobro_entidades;
create policy cobro_entidades_sel on public.cobro_entidades for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.tiene_sector('adminfin'));

drop policy if exists cobro_plan_sel on public.cobro_plan;
create policy cobro_plan_sel on public.cobro_plan for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.tiene_sector('adminfin'));
drop policy if exists cobro_plan_ins on public.cobro_plan;
create policy cobro_plan_ins on public.cobro_plan for insert to authenticated
  with check (public.puede_editar_sector('fhcomercial'));
drop policy if exists cobro_plan_upd on public.cobro_plan;
create policy cobro_plan_upd on public.cobro_plan for update to authenticated
  using (public.puede_editar_sector('fhcomercial')) with check (public.puede_editar_sector('fhcomercial'));
drop policy if exists cobro_plan_del on public.cobro_plan;
create policy cobro_plan_del on public.cobro_plan for delete to authenticated
  using (public.puede_editar_sector('fhcomercial'));

drop policy if exists cobro_plan_hist_sel on public.cobro_plan_historial;
create policy cobro_plan_hist_sel on public.cobro_plan_historial for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.tiene_sector('adminfin'));
drop policy if exists cobro_plan_hist_ins on public.cobro_plan_historial;
create policy cobro_plan_hist_ins on public.cobro_plan_historial for insert to authenticated
  with check (public.puede_editar_sector('fhcomercial'));
-- sin políticas de update/delete: el historial no se toca.

-- 5) Guardar el plan completo de una OE, atómico y validado ----------------------
-- La app llama a esta función (no escribe la tabla fila por fila): reemplaza el
-- plan entero en una transacción, valida que sume 100 %, y si la OE ya está ganada
-- exige motivo y deja el antes/después en el historial.
create or replace function public.cobro_plan_guardar(p_cotizacion uuid, p_filas jsonb, p_motivo text default null)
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
begin
  select estado, unidad_negocio, coalesce(moneda,'USD') into v_estado, v_unidad, v_moneda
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

  delete from public.cobro_plan where cotizacion_id = p_cotizacion;

  insert into public.cobro_plan (cotizacion_id, cobranza_id, orden, tipo, descripcion, porcentaje, monto, moneda,
                                 fecha_estimada, condicion, dias, tc_criterio, garantia, entidad_id, estado, creado_por)
  select p_cotizacion, coalesce(nullif(f->>'cobranza_id','')::uuid, v_cob), ord::int - 1,
         f->>'tipo', nullif(f->>'descripcion',''), (f->>'porcentaje')::numeric, (f->>'monto')::numeric, v_moneda,
         (f->>'fecha_estimada')::date, f->>'condicion', nullif(f->>'dias','')::int,
         nullif(f->>'tc_criterio',''), nullif(f->>'garantia',''), f->>'entidad_id',
         coalesce(nullif(f->>'estado',''),'pendiente'), v_usuario
    from jsonb_array_elements(p_filas) with ordinality as t(f, ord);

  if v_antes <> '[]'::jsonb or v_estado = 'ganada' then
    insert into public.cobro_plan_historial (cotizacion_id, motivo, usuario, antes, despues)
    select p_cotizacion, nullif(trim(coalesce(p_motivo,'')),''), v_usuario, v_antes,
           (select jsonb_agg(to_jsonb(p) order by p.orden) from public.cobro_plan p where p.cotizacion_id = p_cotizacion);
  end if;

  return query select * from public.cobro_plan where cotizacion_id = p_cotizacion order by orden;
end $$;
revoke all on function public.cobro_plan_guardar(uuid, jsonb, text) from public, anon;
grant execute on function public.cobro_plan_guardar(uuid, jsonb, text) to authenticated;

-- 6) Candado: no se gana una OE de Ventas sin plan de cobro completo -----------
create or replace function public.cotizacion_exige_plan_cobro()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare v_n int; v_suma numeric;
begin
  if NEW.estado = 'ganada' and NEW.unidad_negocio = 'ventas'
     and (TG_OP = 'INSERT' or OLD.estado is distinct from 'ganada') then
    select count(*), coalesce(sum(porcentaje),0) into v_n, v_suma
      from public.cobro_plan where cotizacion_id = NEW.id;
    if v_n = 0 or abs(v_suma - 100) > 0.01 then
      raise exception 'FALTA_PLAN_COBRO: para ganar % hay que cargar el plan de cobro completo (forma de pago que sume 100 %%)', coalesce(NEW.ref, NEW.id::text);
    end if;
  end if;
  return NEW;
end $$;

drop trigger if exists trg_cotizacion_exige_plan_cobro on public.cotizaciones;
create trigger trg_cotizacion_exige_plan_cobro
  before insert or update of estado on public.cotizaciones
  for each row execute function public.cotizacion_exige_plan_cobro();

-- Auditoría general (si existe fn_audit, igual que el resto de las tablas)
do $$ begin
  if to_regproc('public.fn_audit') is not null then
    execute 'drop trigger if exists trg_audit on public.cobro_plan';
    execute 'create trigger trg_audit after insert or update or delete on public.cobro_plan for each row execute function public.fn_audit()';
  end if;
end $$;

-- Rollback:
-- drop trigger if exists trg_cotizacion_exige_plan_cobro on public.cotizaciones;
-- drop function if exists public.cotizacion_exige_plan_cobro();
-- drop function if exists public.cobro_plan_guardar(uuid, jsonb, text);
-- drop table if exists public.cobro_plan_historial, public.cobro_plan, public.cobro_entidades;
