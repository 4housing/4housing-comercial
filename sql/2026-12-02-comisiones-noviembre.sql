-- ============================================================================
-- Comisiones DTM — los 4 servicios de noviembre 2026
--
-- CORRER DESPUÉS de sql/2026-11-30-comisiones-dtm.sql.
-- (No depende de 2026-12-01-comisiones-adjuntos.sql, pero conviene tener las
--  dos corridas para poder colgarle los PDF desde la app.)
--
-- Necesita además `ind_dtmlog_norm_serie()`, de la migración de Control DTM
-- (2026-11-12). No es una dependencia nueva: el trigger de comisiones ya la
-- usa para calcular `serie_norm`, así que si falta, la tabla de servicios no
-- acepta un insert ni desde la app.
--
-- DE DÓNDE SALE CADA NÚMERO. Esto no se tipeó de memoria: se concilió contra
-- los documentos que mandó Ignacio el 1/12/2026, y cada total cierra.
--
--   · Qué servicios hubo en el mes  -> export de ventas de Tango
--     (SERVICIOS_DTM_NOVIEMBRE_2026.xlsx, filas 112 y 124: las dos únicas
--      líneas con artículo PVMANTENIM). El pie del Excel dice 4 servicios y
--      7.813.000, que es exactamente lo que suman estas cuatro filas.
--
--   · El desglose POR TRAILER        -> las facturas de venta de 4housing.
--     El export de Tango aplasta la factura 00005-00007910 en una sola línea
--     de "cantidad 3, total 6.728.000". La factura abre los tres renglones:
--       IF 2776-3 / AMFU 848078-5 .... 2.770.000
--       IF 2776-3 / AMFU 848078-5 .... 1.554.000
--       IF 3061-1 / GSTU 718552-9 .... 2.404.000   = 6.728.000  ✓
--
--   · El COSTO por trailer y concepto -> NUESTRAS órdenes de compra, que vienen
--     escaneadas adentro del PDF del proveedor (página 2 de cada uno). Son el
--     único documento que ata el costo a un módulo:
--       OC 00001-00031998, remito 3888, "MODULO: 2776-03"
--          GASTOS DTM LOGISTICA ....... 2.306.825,49
--          GASTOS DTM MANTENIMIENTO ...   822.700,21  = 3.129.525,70  ✓
--       OC 00001-00031999, remito 3923, "MODULO: 3061-01"
--          GASTOS DTM LOGISTICA ....... 1.112.606,40
--          GASTOS DTM MANTENIMIENTO ...   856.702,75  = 1.969.309,15  ✓
--     Los dos subtotales coinciden al centavo con el bruto de las facturas de
--     S&T (A-00004-00002035 y A-00004-00002036).
--
--   · La FECHA DEL SERVICIO -> las ofertas económicas, que dicen "Fecha de
--     realización: 08/11/2026". Es el único lugar donde está ese dato; para
--     los dos servicios sin OE adjunta queda en NULL a propósito.
--
--   · El costo de OTAMENDI no tiene factura de proveedor: es costo propio
--     (TV, sillas, cerradura), y sale de la captura "COSTO 4H" pegada en el
--     Excel. Suma 743.206,96, que es el total que muestra esa captura.
--
-- LO QUE NO SE INVENTÓ. `presupuesto` queda vacío en las cuatro: los
-- documentos de este mes traen la orden de compra y el remito, no un
-- presupuesto del proveedor. `fecha_servicio` queda vacía donde no hay OE.
-- `tipologia` se busca en el stock por serie normalizada y, si la serie no
-- está, queda en NULL en vez de ponerle cualquier cosa.
--
-- Va con `on conflict do nothing` sobre la clave natural, así correrlo dos
-- veces no duplica nada.
--
-- Total del mes: facturado 7.813.000 · costo 5.842.041,81 · comisión 559.618,70
-- ============================================================================

insert into public.ind_comisiones_servicios
  (periodo, fecha_servicio, cliente, serie, if_equipo, tipologia, servicio, descripcion,
   costo, proveedor, oc_4c, remito, factura_proveedor, fecha_fac,
   fecha_facturacion, pedido, nro_orden, num_factura, facturado,
   comentarios, fuente, cargado_por)
select v.periodo, v.fecha_servicio, v.cliente, v.serie, v.if_equipo,
       -- La tipología sale del stock, cruzando por serie normalizada (el stock
       -- escribe 'IF 04252-4' donde el resto escribe 'IF 4252-04'). Se usa
       -- `ind_dtmlog_norm_serie()` y no una copia de la regla: duplicarla sería
       -- tener dos definiciones que se pueden desincronizar. Si la serie no
       -- está en el stock, queda NULL en vez de inventarle una tipología.
       (select s.tipologia from public.ind_stock_items s
         where public.ind_dtmlog_norm_serie(s.serie) = public.ind_dtmlog_norm_serie(v.serie)
         limit 1),
       v.servicio, v.descripcion, v.costo, v.proveedor, v.oc_4c, v.remito,
       v.factura_proveedor, v.fecha_fac, v.fecha_facturacion, v.pedido, v.nro_orden,
       v.num_factura, v.facturado, v.comentarios, 'manual', 'ignaciosanchez@4housing.com.ar'
from (values
  -- 1. IF 2776-03 — el traslado. Venta 2.770.000 contra costo 2.306.825,49:
  --    markup 20,1 %, o sea JUSTO por encima del mínimo del 20 %.
  ('2026-11', '2026-11-08'::date, 'TSB', 'AMFU 848078-5', 'IF 2776-03', 'DTM',
   'Logistica traslado IF 2776-03 de Aguada Pichana (TOTAL) a Mata Mora (Phoenix)',
   2306825.49, 'S&T - LOCAR SRL', '00001-00031998', '3888', 'A-00004-00002035',
   '2026-11-25'::date, '2026-11-25'::date, '285', '4500323429', '00005-00007910', 2770000,
   'Costo = GASTOS DTM LOGISTICA de la OC 00001-00031998. Venta segun OE-R-2440-01. Coordinador: Omar Diaz.'),

  -- 2. IF 2776-03 — el desconexionado y conexionado, mismo trailer y misma
  --    factura, pero otro servicio y otra OE.
  ('2026-11', '2026-11-08'::date, 'TSB', 'AMFU 848078-5', 'IF 2776-03', 'DTM',
   'Desconexionado en Aguada Pichana y conexionado en Mata Mora (Phoenix)',
   822700.21, 'S&T - LOCAR SRL', '00001-00031998', '3888', 'A-00004-00002035',
   '2026-11-25'::date, '2026-11-25'::date, '285', '4500323429', '00005-00007910', 1554000,
   'Costo = GASTOS DTM MANTENIMIENTO de la OC 00001-00031998. Venta segun OE-R-2441-01 (operador + supervisor + kit). Coordinador: Facundo Paganini.'),

  -- 3. IF 3061-01 — acá la venta vino en UNA sola línea, así que el costo va
  --    junto: logistica 1.112.606,40 + mantenimiento 856.702,75.
  ('2026-11', null::date, 'TSB', 'GSTU 718552-9', '3061-1', 'DTM',
   'Traslado del modulo a Mata Mora y conexionado',
   1969309.15, 'S&T - LOCAR SRL', '00001-00031999', '3923', 'A-00004-00002036',
   '2026-11-25'::date, '2026-11-25'::date, '285', '4500323429', '00005-00007910', 2404000,
   'Costo = los dos conceptos de la OC 00001-00031999 juntos, porque la factura de venta no los separo. Sin OE adjunta: falta la fecha del servicio.'),

  -- 4. OTAMENDI — sin proveedor: el costo es nuestro.
  ('2026-11', null::date, 'OTAMENDI Y COMPAÑIA SRL', 'TTNU 943314-4', 'IF 2776-39', 'DTM',
   'Reparaciones y faltantes Company Man',
   743206.96, null, null, null, null,
   null::date, '2026-11-30'::date, '286', null, '00005-00007917', 1085000,
   'Costo propio, sin factura de proveedor: TV led 400.000 + sillas 264.000 + reparaciones 9.206,96 + cerradura 70.000 (captura COSTO 4H). Sin OE adjunta: falta la fecha del servicio.')
) as v(periodo, fecha_servicio, cliente, serie, if_equipo, servicio, descripcion,
       costo, proveedor, oc_4c, remito, factura_proveedor, fecha_fac,
       fecha_facturacion, pedido, nro_orden, num_factura, facturado, comentarios)
on conflict do nothing;

-- ############################################################################
-- VERIFICACIÓN — correr después; las cinco filas tienen que decir OK
-- ############################################################################
-- select chequeo, resultado, esperado,
--        case when resultado = esperado then 'OK' else '>>> REVISAR' end as estado
-- from (
--   select 'servicios cargados' as chequeo,
--          (select count(*)::text from public.ind_comisiones_servicios
--            where periodo='2026-11' and activo) as resultado, '4' as esperado
--   union all
--   select 'facturado del mes',
--          (select to_char(sum(facturado),'FM9999999990') from public.ind_comisiones_servicios
--            where periodo='2026-11' and activo), '7813000'
--   union all
--   select 'costo del mes',
--          (select to_char(sum(costo),'FM9999999990.00') from public.ind_comisiones_servicios
--            where periodo='2026-11' and activo), '5842041.81'
--   union all
--   select 'comision del mes',
--          (select to_char(round(comision,2),'FM9999999990.00') from public.ind_comisiones_v_mes
--            where periodo='2026-11'), '559618.70'
--   union all
--   select 'ninguno sin margen',
--          (select coalesce(sin_margen,0)::text from public.ind_comisiones_v_mes
--            where periodo='2026-11'), '0'
--   union all
--   select 'mes_cert lo puso el trigger',
--          (select count(distinct mes_cert)::text||':'||max(mes_cert)::text
--             from public.ind_comisiones_servicios where periodo='2026-11'), '1:202611'
--   union all
--   select 'fecha_cert = ultimo dia del mes',
--          (select count(*)::text from public.ind_comisiones_servicios
--            where periodo='2026-11' and fecha_certificacion='2026-11-30'), '4'
--   union all
--   select 'octubre sigue intacto',
--          (select count(*)::text from public.ind_comisiones_servicios
--            where periodo='2026-10' and activo), '20'
-- ) q order by 1;
--
-- El detalle por trailer, para mirar los markup:
-- select serie, if_equipo, descripcion, costo, facturado,
--        round(markup*100,1) as markup_pct, round(comision,2) as comision
--   from public.ind_comisiones_v_liquidacion
--  where periodo='2026-11' order by serie, descripcion;

-- ############################################################################
-- ROLLBACK — saca solo lo que cargó este archivo
-- ############################################################################
-- delete from public.ind_comisiones_servicios
--  where periodo='2026-11' and fuente='manual'
--    and cargado_por='ignaciosanchez@4housing.com.ar';
