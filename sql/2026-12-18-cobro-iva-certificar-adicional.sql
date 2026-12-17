-- ============================================================================
-- Comercial / Administración — IVA en facturas y cobros, certificación por un
-- monto menor y adicionales de una OE ganada.
-- ============================================================================
-- Correr en Supabase wcpkpwxhqdcdljfwzcmy después de 2026-12-17-cobro-facturacion-avisos.sql.
-- Idempotente. Decisiones (Pablo, 18/12/2026):
--   * Los montos del plan y de la cobranza son SIN IVA. La factura guarda el neto y el
--     % de IVA; cada pago guarda lo que entró (con IVA) y el IVA incluido. Lo cobrado
--     contra el plan se mide en neto.
--   * Si al certificar el monto es MENOR que lo previsto, la diferencia queda como un
--     cobro nuevo "Saldo de …" pendiente (y Administración recibe el aviso de plan
--     cambiado). Certificar MÁS es renegociar: se hace con Editar plan.
--   * Adicional: OE nueva del mismo proyecto (OE-V-4417-A1) con cotizaciones.adicional_de.
--     Al ganarla genera su cobranza, pero NO otro proyecto en Compras / Planificación.
-- ============================================================================

-- 1) IVA
alter table public.cobro_plan add column if not exists factura_iva_pct numeric(5,2);
alter table public.pagos      add column if not exists iva numeric(16,2);   -- IVA incluido en el monto cobrado (moneda del pago)

drop function if exists public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric);
create or replace function public.cobro_plan_facturar(p_id uuid, p_nro text, p_fecha date, p_moneda text, p_monto numeric,
                                                      p_tc numeric default null, p_iva_pct numeric default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_est text;
begin
  if not public.adminfin_puede_editar('cobranzas') then raise exception 'PLAN_COBRO: no tenés permiso para editar Cobranzas'; end if;
  if nullif(trim(coalesce(p_nro,'')),'') is null or p_fecha is null or p_moneda not in ('USD','ARS') or coalesce(p_monto,0) <= 0 then
    raise exception 'PLAN_COBRO: faltan datos de la factura (N°, fecha, moneda y monto)';
  end if;
  if p_iva_pct is not null and (p_iva_pct < 0 or p_iva_pct > 50) then raise exception 'PLAN_COBRO: porcentaje de IVA inválido'; end if;
  select estado into v_est from public.cobro_plan where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
  if v_est = 'anulado' then raise exception 'PLAN_COBRO: el cobro está anulado'; end if;
  -- un cobro ya cobrado (marcado antes sin factura) conserva su estado: solo se completan los datos
  update public.cobro_plan set estado = case when v_est = 'cobrado' then 'cobrado' else 'facturado' end,
         factura_nro = trim(p_nro), factura_fecha = p_fecha, factura_moneda = p_moneda, factura_monto = p_monto,
         tc_aplicado = p_tc, factura_iva_pct = p_iva_pct, facturado_por = coalesce(auth.jwt()->>'email', auth.uid()::text)
   where id = p_id;
end $$;
revoke all on function public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric, numeric) from public, anon;
grant execute on function public.cobro_plan_facturar(uuid, text, date, text, numeric, numeric, numeric) to authenticated;

-- 2) Certificar por un monto menor: la diferencia pasa a un cobro "Saldo de …" pendiente
drop function if exists public.cobro_plan_certificar(uuid, date, text, boolean);
create or replace function public.cobro_plan_certificar(p_id uuid, p_fecha date default current_date, p_nota text default null,
                                                        p_deshacer boolean default false, p_monto numeric default null, p_fecha_saldo date default null)
returns void language plpgsql security definer set search_path = public as $$
declare
  r       public.cobro_plan%rowtype;
  v_antes jsonb;
  v_pct   numeric;
  v_usr   text := coalesce(auth.jwt()->>'email', auth.uid()::text);
begin
  if not public.puede_editar_sector('fhcomercial') then raise exception 'PLAN_COBRO: solo Comercial puede certificar un cobro'; end if;
  select * into r from public.cobro_plan where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
  if p_deshacer then
    if r.estado <> 'certificado' then raise exception 'PLAN_COBRO: el cobro no está certificado (está %)', r.estado; end if;
    update public.cobro_plan set estado = 'pendiente', certificado_en = null, certificado_por = null, certificado_nota = null where id = p_id;
    return;
  end if;
  if r.estado <> 'pendiente' then raise exception 'PLAN_COBRO: solo se certifica un cobro pendiente (está %)', r.estado; end if;

  if p_monto is not null and abs(p_monto - r.monto) > 0.009 then
    if p_monto <= 0 then raise exception 'PLAN_COBRO: el monto certificado tiene que ser mayor que cero'; end if;
    if p_monto > r.monto then
      raise exception 'PLAN_COBRO: se certifica más que lo previsto (%); para eso ajustá el plan con Editar plan', r.monto;
    end if;
    select coalesce(jsonb_agg(to_jsonb(p) order by p.orden), '[]'::jsonb) into v_antes
      from public.cobro_plan p where p.cotizacion_id = r.cotizacion_id;
    v_pct := round(r.porcentaje * p_monto / r.monto, 4);
    update public.cobro_plan set orden = orden + 1 where cotizacion_id = r.cotizacion_id and orden > r.orden;
    insert into public.cobro_plan (cotizacion_id, cobranza_id, orden, tipo, descripcion, porcentaje, monto, moneda,
                                   fecha_estimada, condicion, dias, tc_criterio, garantia, entidad_id, estado, creado_por, hito)
    values (r.cotizacion_id, r.cobranza_id, r.orden + 1, r.tipo, 'Saldo de ' || coalesce(r.descripcion, r.tipo),
            r.porcentaje - v_pct, r.monto - p_monto, r.moneda, coalesce(p_fecha_saldo, r.fecha_estimada + 30),
            r.condicion, r.dias, r.tc_criterio, r.garantia, r.entidad_id, 'pendiente', v_usr, r.hito);
    update public.cobro_plan set monto = p_monto, porcentaje = v_pct where id = p_id;
    insert into public.cobro_plan_historial (cotizacion_id, motivo, usuario, antes, despues)
    select r.cotizacion_id, 'Certificación por un monto menor: ' || coalesce(r.descripcion, r.tipo) || ' — se certificaron '
             || to_char(p_monto, 'FM999G999G990D00') || ' de ' || to_char(r.monto, 'FM999G999G990D00') || '; el resto queda como saldo pendiente',
           v_usr, v_antes, (select jsonb_agg(to_jsonb(p) order by p.orden) from public.cobro_plan p where p.cotizacion_id = r.cotizacion_id);
  end if;

  update public.cobro_plan set estado = 'certificado', certificado_en = coalesce(p_fecha, current_date),
         certificado_por = v_usr, certificado_nota = nullif(trim(coalesce(p_nota,'')),'')
   where id = p_id;
end $$;
revoke all on function public.cobro_plan_certificar(uuid, date, text, boolean, numeric, date) from public, anon;
grant execute on function public.cobro_plan_certificar(uuid, date, text, boolean, numeric, date) to authenticated;

-- 3) Adicionales: OE del mismo proyecto. No crean otro proyecto en Compras / Planificación.
alter table public.cotizaciones add column if not exists adicional_de uuid references public.cotizaciones(id) on delete set null;
create index if not exists cotizaciones_adicional_de on public.cotizaciones (adicional_de) where adicional_de is not null;
drop trigger if exists trg_compras_gp_cascada on public.cotizaciones;
create trigger trg_compras_gp_cascada after insert or update on public.cotizaciones
  for each row when (NEW.adicional_de is null) execute function public.compras_gp_cascada_ganada();
