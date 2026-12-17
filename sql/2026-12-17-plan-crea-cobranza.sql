-- ============================================================================
-- Comercial — Plan de cobro: si la OE ya está ganada y no tiene cobranza, crearla.
-- ============================================================================
-- Correr en Supabase wcpkpwxhqdcdljfwzcmy después de 2026-12-17-plan-de-cobro-hitos.sql.
-- Idempotente (create or replace, misma firma).
--
-- Contexto: el 17/12/2026 se limpiaron las cobranzas (quedó solo Vicuña) para recargar
-- los planes de cobro de los proyectos en curso. La cobranza solo se creaba al GANAR la
-- OE, así que una OE ya ganada a la que se le carga el plan ahora quedaba sin cobranza y
-- Administración no la veía. Ahora cobro_plan_guardar la crea (total = suma del plan).
-- ============================================================================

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

  -- OE ya ganada y sin cobranza (p. ej. después de la limpieza del 17/12/2026): la cobranza
  -- nace del plan, con el total del plan y una línea de forma de pago por cobro. Así lo que
  -- carga Comercial siempre llega a Administración.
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
