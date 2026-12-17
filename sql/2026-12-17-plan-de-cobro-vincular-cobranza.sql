-- ============================================================================
-- Comercial — Plan de cobro: vincular la cobranza de OE ganadas ANTES del requisito.
-- ============================================================================
-- Correr en Supabase wcpkpwxhqdcdljfwzcmy, después de sql/2026-12-16-plan-de-cobro.sql.
-- Idempotente (create or replace).
--
-- Problema: la app vincula cada cobro del plan con la cobranza en el momento de ganar
-- (crearCobranzaDesdeQuote). Una OE que ya estaba ganada (ej. OE-V-4417-01, Vicuña)
-- tiene su cobranza pero, al cargarle el plan ahora, las filas quedaban con
-- cobranza_id vacío: Administración no las veía en el detalle de la cobranza y la
-- Proyección decía "sin cobranza vinculada".
-- Arreglo: cobro_plan_guardar busca la cobranza existente de la OE (por oportunidad de
-- origen o por ref) cuando no hay un vínculo previo. Nada más cambia.
-- ============================================================================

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
  v_ref     text;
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
