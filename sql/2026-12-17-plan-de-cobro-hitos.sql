-- ============================================================================
-- Comercial — Plan de cobro: CONTRATOS POR HITOS + entidades facturantes.
-- ============================================================================
-- Correr en Supabase wcpkpwxhqdcdljfwzcmy, después de 2026-12-16-plan-de-cobro.sql y
-- 2026-12-17-plan-de-cobro-vincular-cobranza.sql. Idempotente.
--
-- Caso de referencia: Vicuña (Fluor), cerrado con Pablo el 17/12/2026:
--   * Anticipo % del contrato; cada certificación descuenta ese mismo % (proporcional).
--   * Costos DIRECTOS e INDIRECTOS: el % de cada hito (PMB) se aplica a los dos.
--   * MOVILIZACIÓN: regla de crédito propia (subhitos, ej. 20/30/25/25); fuera del % de los PMB.
--   * Un hito puede certificarse en tramos (avance parcial / regla de crédito, ej. PMB 1 al
--     87,5 %): lo carga Comercial como renegociación; el saldo se certifica más adelante.
-- El plan sigue siendo una fila por cobro (lo que leen Cobranzas y el flujo de fondos); la
-- app las GENERA desde el esquema. Cada fila guarda su composición: bruto directo / indirecto,
-- bruto, descuento de anticipo y neto (monto). porcentaje = neto / total de la OE.
-- ============================================================================

-- 1) Composición de cada cobro
alter table public.cobro_plan add column if not exists hito               text;
alter table public.cobro_plan add column if not exists hito_pct           numeric(7,4);   -- % del hito que cubre este tramo
alter table public.cobro_plan add column if not exists bruto              numeric(16,2);  -- antes de descontar anticipo
alter table public.cobro_plan add column if not exists bruto_directo      numeric(16,2);
alter table public.cobro_plan add column if not exists bruto_indirecto    numeric(16,2);
alter table public.cobro_plan add column if not exists descuento_anticipo numeric(16,2);

-- 2) Tipo nuevo: movilización (subhitos con regla de crédito propia)
alter table public.cobro_plan drop constraint if exists cobro_plan_tipo_check;
alter table public.cobro_plan add constraint cobro_plan_tipo_check
  check (tipo in ('anticipo','certificacion','hito','movilizacion','saldo'));

-- 3) Esquema del contrato (para reabrir y regenerar el plan)
create table if not exists public.cobro_esquema (
  cotizacion_id   uuid primary key references public.cotizaciones(id) on delete cascade,
  config          jsonb not null,
  actualizado_en  timestamptz not null default now(),
  actualizado_por text
);
revoke all on public.cobro_esquema from anon;
grant select, insert, update, delete on public.cobro_esquema to authenticated;
alter table public.cobro_esquema enable row level security;
drop policy if exists cobro_esquema_sel on public.cobro_esquema;
create policy cobro_esquema_sel on public.cobro_esquema for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.adminfin_puede_ver('cobranzas'));
drop policy if exists cobro_esquema_ins on public.cobro_esquema;
create policy cobro_esquema_ins on public.cobro_esquema for insert to authenticated with check (public.puede_editar_sector('fhcomercial'));
drop policy if exists cobro_esquema_upd on public.cobro_esquema;
create policy cobro_esquema_upd on public.cobro_esquema for update to authenticated
  using (public.puede_editar_sector('fhcomercial')) with check (public.puede_editar_sector('fhcomercial'));
drop policy if exists cobro_esquema_del on public.cobro_esquema;
create policy cobro_esquema_del on public.cobro_esquema for delete to authenticated using (public.puede_editar_sector('fhcomercial'));

alter table public.cobro_plan_historial add column if not exists esquema_antes   jsonb;
alter table public.cobro_plan_historial add column if not exists esquema_despues jsonb;

-- 4) Entidades facturantes: Avance Oriental SAS (Uruguay) y alta de otras desde la app
insert into public.cobro_entidades (id, nombre, cuit, pais)
values ('uy_avance_oriental', 'AVANCE ORIENTAL SAS', '220754030013', 'UY')
on conflict (id) do nothing;
grant insert on public.cobro_entidades to authenticated;
drop policy if exists cobro_entidades_ins on public.cobro_entidades;
create policy cobro_entidades_ins on public.cobro_entidades for insert to authenticated
  with check (public.puede_editar_sector('fhcomercial'));

-- 5) Guardar plan: misma función, con las columnas nuevas y el esquema (4.º parámetro).
--    Se reemplaza la versión de 3 parámetros (la app la llama con nombres: sigue andando).
drop function if exists public.cobro_plan_guardar(uuid, jsonb, text);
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

  -- OE ganada antes de que existiera el plan: su cobranza ya está creada pero no hay
  -- filas previas de dónde tomar el vínculo. Se busca con el mismo criterio que usa la
  -- app al ganar (crearCobranzaDesdeQuote): por la oportunidad de origen o por la ref.
  if v_cob is null then
    select c.id into v_cob from public.cobranzas c
     where c.oportunidad_id in (select o.id from public.oportunidades o where o.cotizacion_id = p_cotizacion)
        or (v_ref is not null and c.ref = v_ref)
     order by c.created_at desc limit 1;
  end if;

  delete from public.cobro_plan where cotizacion_id = p_cotizacion;

  insert into public.cobro_plan (cotizacion_id, cobranza_id, orden, tipo, descripcion, porcentaje, monto, moneda,
                                 fecha_estimada, condicion, dias, tc_criterio, garantia, entidad_id, estado, creado_por,
                                 hito, hito_pct, bruto, bruto_directo, bruto_indirecto, descuento_anticipo)
  select p_cotizacion, coalesce(nullif(f->>'cobranza_id','')::uuid, v_cob), ord::int - 1,
         f->>'tipo', nullif(f->>'descripcion',''), (f->>'porcentaje')::numeric, (f->>'monto')::numeric, v_moneda,
         (f->>'fecha_estimada')::date, f->>'condicion', nullif(f->>'dias','')::int,
         nullif(f->>'tc_criterio',''), nullif(f->>'garantia',''), f->>'entidad_id',
         coalesce(nullif(f->>'estado',''),'pendiente'), v_usuario,
         nullif(f->>'hito',''), nullif(f->>'hito_pct','')::numeric, nullif(f->>'bruto','')::numeric,
         nullif(f->>'bruto_directo','')::numeric, nullif(f->>'bruto_indirecto','')::numeric, nullif(f->>'descuento_anticipo','')::numeric
    from jsonb_array_elements(p_filas) with ordinality as t(f, ord);

  -- Esquema del contrato (modo "contrato por hitos"): se guarda para poder reabrirlo y
  -- regenerar. Un plan simple (p_esquema null) borra el esquema anterior.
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
