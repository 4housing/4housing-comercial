-- ============================================================================
-- Comisiones DTM — la oferta económica (OE) como campo y como comprobante
--
-- CORRER DESPUÉS de sql/2026-11-30-comisiones-dtm.sql y de
-- sql/2026-12-01-comisiones-adjuntos.sql.
--
-- La OE es la oferta que LE HACEMOS AL CLIENTE. Hasta ahora no tenía dónde ir:
-- en noviembre 2026 quedó escrita adentro del campo de comentarios
-- ("Venta segun OE-R-2440-01"), que no se puede buscar ni enganchar a un
-- archivo. No se confunda con `presupuesto`, que es el del PROVEEDOR (el
-- costo): son los dos lados del mismo servicio.
--
-- Importa porque es el documento que trae la **fecha de realización**, que es
-- el único lugar donde existe ese dato, y porque su importe coincide exacto
-- con el renglón de la factura de venta: es lo que ata la venta al trabajo.
--
-- POR QUÉ LAS VISTAS SE DROPEAN EN VEZ DE REEMPLAZARSE. `ind_comisiones_v_liquidacion`
-- empieza con `s.*`, y PostgreSQL expande ese `*` A LAS COLUMNAS QUE HABÍA
-- CUANDO SE CREÓ LA VISTA. La columna nueva va al final de la tabla, así que al
-- re-expandir queda ANTES de `utilidad_bruta`: o sea, una columna en el MEDIO
-- de la salida de la vista. `create or replace view` no sabe hacer eso y falla
-- con un error que no dice nada. Es la misma trampa ya documentada para las
-- vistas de Control DTM. Las tablas no se tocan: no se pierde un dato.
--
-- Es re-corrible: `if not exists` en la columna y las vistas se recrean enteras.
-- ============================================================================

-- ############################################################################
-- 1. LA COLUMNA
-- ############################################################################
alter table public.ind_comisiones_servicios
  add column if not exists oe text;

comment on column public.ind_comisiones_servicios.oe is
  'Nuestra oferta económica al cliente, formato OE-R-2440-01. Es el lado de la '
  'VENTA; el presupuesto del proveedor (el costo) va en la columna presupuesto.';

-- ############################################################################
-- 2. LA OE COMO SÉPTIMO TIPO DE COMPROBANTE
-- Se reemplaza el CHECK para sumar 'oe'. Los seis que ya estaban no cambian,
-- así que ningún adjunto cargado se vuelve inválido.
-- ############################################################################
alter table public.ind_comisiones_adjuntos
  drop constraint if exists ind_comisiones_adj_tipo_chk;

alter table public.ind_comisiones_adjuntos
  add constraint ind_comisiones_adj_tipo_chk check (tipo in (
    'factura_venta',       -- la que le hacemos al cliente   -> num_factura
    'presupuesto',         -- el del proveedor (el costo)    -> presupuesto
    'oc_cliente',          -- la orden de compra del cliente -> nro_orden
    'factura_proveedor',   -- con la que el proveedor cobra  -> factura_proveedor
    'oc_4c',               -- nuestra orden de compra        -> oc_4c
    'remito',              --                                -> remito
    'oe'                   -- nuestra oferta al cliente      -> oe
  ));

-- ############################################################################
-- 3. LAS VISTAS, recreadas enteras (ver el comentario de arriba)
-- El contenido es EL MISMO de 2026-11-30-comisiones-dtm.sql, palabra por
-- palabra. Lo único que cambia es que al re-expandir `s.*` ahora entra `oe`.
-- ############################################################################
drop view if exists public.ind_comisiones_v_mes;
drop view if exists public.ind_comisiones_v_liquidacion;

create view public.ind_comisiones_v_liquidacion
with (security_invoker = true) as
select
  s.*,
  (coalesce(s.facturado,0) - coalesce(s.costo,0))                        as utilidad_bruta,
  case when s.costo > 0
       then (coalesce(s.facturado,0) - s.costo) / s.costo end            as markup,
  case when s.costo > 0 and s.facturado > 0
       then (s.facturado - (1 + c.recargo) * s.costo) / s.facturado end  as utilidad_neta,
  case when s.costo > 0 and s.facturado > 0
       then (s.facturado - (1 + c.recargo) * s.costo) / s.facturado / c.divisor end as comision_pct,
  -- EL PISO EN CERO. `greatest` y no un case, para que no haya forma de que un
  -- camino devuelva negativo.
  case when s.costo > 0
       then greatest(0, (coalesce(s.facturado,0) - (1 + c.recargo) * s.costo) / c.divisor)
       else 0 end                                                        as comision,
  -- Marcado aparte para poder listarlos en pantalla: son los que en el Excel
  -- se ponían en cero a mano, y conviene que se vean en vez de desaparecer.
  (s.costo > 0 and (coalesce(s.facturado,0) - (1 + c.recargo) * s.costo) <= 0) as sin_margen,
  c.recargo, c.divisor
from public.ind_comisiones_servicios s
cross join (select coalesce(max(recargo),0.05) recargo, coalesce(max(divisor),3) divisor
              from public.ind_comisiones_config) c
where s.activo;

comment on view public.ind_comisiones_v_liquidacion is
  'La liquidación servicio por servicio. comision = (facturado - (1+recargo) * '
  'costo) / divisor, con piso en cero: nunca negativa (es el criterio del Excel '
  'desde 2021, donde los 33 casos sin margen se forzaban a cero a mano).';

create view public.ind_comisiones_v_mes
with (security_invoker = true) as
select
  periodo,
  count(*)                        as servicios,
  sum(coalesce(costo,0))          as costo,
  sum(coalesce(facturado,0))      as facturado,
  sum(utilidad_bruta)             as utilidad_bruta,
  sum(comision)                   as comision,
  count(*) filter (where sin_margen)                          as sin_margen,
  count(*) filter (where fecha_servicio is null)              as falta_fecha_servicio,
  count(*) filter (where presupuesto is null or presupuesto='') as falta_presupuesto,
  count(*) filter (where fuente = 'manual')                   as cargados_a_mano,
  max(editado_en)                 as ultima_edicion
from public.ind_comisiones_v_liquidacion
group by periodo;

-- Los grants se vuelven a dar: el drop se los llevó.
revoke all on public.ind_comisiones_v_liquidacion from anon;
revoke all on public.ind_comisiones_v_mes         from anon;
grant select on public.ind_comisiones_v_liquidacion to authenticated;
grant select on public.ind_comisiones_v_mes         to authenticated;

-- ############################################################################
-- 4. NOVIEMBRE 2026: pasar la OE del comentario a su campo
-- Las dos del IF 2776-03 son las únicas de las que vino la OE. Se identifican
-- por la descripción, que es parte de la clave natural del mes.
-- El comentario NO se toca: deja el rastro de de dónde salió el dato.
-- ############################################################################
update public.ind_comisiones_servicios
   set oe = 'OE-R-2440-01'
 where periodo = '2026-11' and oe is null
   and descripcion like 'Logistica traslado IF 2776-03%';

update public.ind_comisiones_servicios
   set oe = 'OE-R-2441-01'
 where periodo = '2026-11' and oe is null
   and descripcion like 'Desconexionado en Aguada Pichana%';

-- ############################################################################
-- 5. VERIFICACIÓN — las 6 filas tienen que decir OK
-- ############################################################################
-- select chequeo, resultado, esperado,
--        case when resultado = esperado then 'OK' else '>>> REVISAR' end as estado
-- from (
--   select '1. la columna oe existe' as chequeo,
--          (select count(*)::text from information_schema.columns
--            where table_schema='public' and table_name='ind_comisiones_servicios'
--              and column_name='oe') as resultado, '1' as esperado
--   union all
--   select '2. la vista la expone',
--          (select count(*)::text from information_schema.columns
--            where table_schema='public' and table_name='ind_comisiones_v_liquidacion'
--              and column_name='oe'), '1'
--   union all
--   select '3. las 2 OE de noviembre cargadas',
--          (select count(*)::text from public.ind_comisiones_servicios
--            where periodo='2026-11' and oe is not null), '2'
--   union all
--   select '4. el adjunto tipo oe esta permitido',
--          (select case when pg_get_constraintdef(oid) like '%''oe''%' then 'si' else 'no' end
--             from pg_constraint where conname='ind_comisiones_adj_tipo_chk'), 'si'
--   union all
--   select '5. la comision de noviembre no se movio',
--          (select to_char(round(comision,2),'FM9999999990.00') from public.ind_comisiones_v_mes
--            where periodo='2026-11'), '559618.70'
--   union all
--   select '6. la de octubre tampoco',
--          (select to_char(round(comision,2),'FM9999999990.00') from public.ind_comisiones_v_mes
--            where periodo='2026-10'), '3089353.59'
--   union all
--   select '7. los 6 tipos viejos siguen permitidos',
--          (select count(*)::text from unnest(array['factura_venta','presupuesto','oc_cliente',
--                                                   'factura_proveedor','oc_4c','remito']) as t
--            where exists (select 1 from pg_constraint c where c.conname='ind_comisiones_adj_tipo_chk'
--                            and pg_get_constraintdef(c.oid) like '%'''||t||'''%')), '6'
--   union all
--   select '8. las vistas volvieron con security_invoker',
--          (select count(*)::text from pg_class
--            where relname in ('ind_comisiones_v_liquidacion','ind_comisiones_v_mes')
--              and array_to_string(reloptions,',') like '%security_invoker=true%'), '2'
-- ) q order by 1;
--
-- Y que anon siga sin ver nada (0 filas):
-- select grantee, privilege_type from information_schema.role_table_grants
--  where table_name like 'ind_comisiones_v_%' and grantee='anon';

-- ############################################################################
-- 6. ROLLBACK
-- Saca la columna y vuelve el CHECK a los seis tipos. Las vistas hay que
-- recrearlas con la definición de 2026-11-30-comisiones-dtm.sql.
-- ############################################################################
-- alter table public.ind_comisiones_servicios drop column if exists oe;
-- alter table public.ind_comisiones_adjuntos drop constraint if exists ind_comisiones_adj_tipo_chk;
-- alter table public.ind_comisiones_adjuntos add constraint ind_comisiones_adj_tipo_chk
--   check (tipo in ('factura_venta','presupuesto','oc_cliente','factura_proveedor','oc_4c','remito'));
