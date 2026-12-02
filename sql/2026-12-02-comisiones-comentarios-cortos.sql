-- ============================================================================
-- Comisiones DTM — acortar los comentarios de noviembre 2026
--
-- CORRER DESPUÉS de sql/2026-12-02-comisiones-noviembre.sql y de
-- sql/2026-12-02-comisiones-oe.sql.
--
-- EL PROBLEMA. Al cargar noviembre puse en `comentarios` la trazabilidad de
-- cada número ("Costo = GASTOS DTM LOGISTICA de la OC 00001-00031998. Venta
-- segun OE-R-2440-01..."): 103, 144, 144 y 179 caracteres, en las CUATRO filas.
-- La columna AE del Excel lleva `wrapText`, así que cada una de esas celdas
-- estira su fila a cinco o más renglones y la planilla deja de leerse.
--
-- POR QUÉ NO SE ARREGLA EN EL EXCEL. Se miró la planilla histórica: la columna
-- de comentarios **sí se usa**, 9 celdas en 54 meses, con textos de hasta 384
-- caracteres ("El cliente descontó los valores de un mes de alquiler de la
-- certificación..."). O sea que es un campo real, con notas comerciales
-- legítimas, y sacarlo del archivo o truncarlo sería perder información que
-- alguien escribió a propósito. El formato está bien; lo que estaba mal era
-- el contenido que puse yo.
--
-- QUÉ SE PIERDE: nada. Esa trazabilidad ya vive en tres lugares mejores:
--   · los campos propios: `oe`, `oc_4c`, `remito`, `factura_proveedor`
--   · el encabezado de sql/2026-12-02-comisiones-noviembre.sql, que explica
--     de dónde salió cada número con los totales que cierran
--   · CLAUDE.md, en el apartado del paquete de documentos del mes
-- Lo que queda en `comentarios` es lo que de verdad es una nota comercial,
-- del mismo tipo que las nueve del histórico.
--
-- Es re-corrible: cada update busca por el texto largo, así que correrlo dos
-- veces no hace nada la segunda vez.
-- ============================================================================

update public.ind_comisiones_servicios
   set comentarios = 'Coordinador: Omar Diaz.'
 where periodo = '2026-11'
   and comentarios like 'Costo = GASTOS DTM LOGISTICA%';

update public.ind_comisiones_servicios
   set comentarios = 'Coordinador: Facundo Paganini.'
 where periodo = '2026-11'
   and comentarios like 'Costo = GASTOS DTM MANTENIMIENTO%';

update public.ind_comisiones_servicios
   set comentarios = 'Costo de logistica y conexionado juntos.'
 where periodo = '2026-11'
   and comentarios like 'Costo = los dos conceptos%';

update public.ind_comisiones_servicios
   set comentarios = 'Costo propio, sin factura de proveedor: TV, sillas y cerradura.'
 where periodo = '2026-11'
   and comentarios like 'Costo propio, sin factura de proveedor: TV led%';

-- ############################################################################
-- VERIFICACIÓN — las 4 filas tienen que decir OK
-- ############################################################################
-- select chequeo, resultado, esperado,
--        case when resultado = esperado then 'OK' else '>>> REVISAR' end as estado
-- from (
--   select '1. los 4 comentarios siguen estando' as chequeo,
--          (select count(*)::text from public.ind_comisiones_servicios
--            where periodo='2026-11' and comentarios is not null
--              and btrim(comentarios) <> '') as resultado, '4' as esperado
--   union all
--   select '2. ninguno pasa de 70 caracteres',
--          (select coalesce(max(length(comentarios)),0)::text
--             from public.ind_comisiones_servicios where periodo='2026-11'), '63'
--   union all
--   select '3. no quedo ninguno de los largos',
--          (select count(*)::text from public.ind_comisiones_servicios
--            where periodo='2026-11' and comentarios like 'Costo = %'), '0'
--   union all
--   select '4. la comision del mes no se movio',
--          (select to_char(round(comision,2),'FM9999999990.00')
--             from public.ind_comisiones_v_mes where periodo='2026-11'), '559618.70'
-- ) q order by 1;

-- ############################################################################
-- ROLLBACK — vuelve a los textos largos
-- ############################################################################
-- update public.ind_comisiones_servicios set comentarios =
--   'Costo = GASTOS DTM LOGISTICA de la OC 00001-00031998. Venta segun OE-R-2440-01. Coordinador: Omar Diaz.'
--  where periodo='2026-11' and comentarios = 'Coordinador: Omar Diaz.';
-- update public.ind_comisiones_servicios set comentarios =
--   'Costo = GASTOS DTM MANTENIMIENTO de la OC 00001-00031998. Venta segun OE-R-2441-01 (operador + supervisor + kit). Coordinador: Facundo Paganini.'
--  where periodo='2026-11' and comentarios = 'Coordinador: Facundo Paganini.';
-- update public.ind_comisiones_servicios set comentarios =
--   'Costo = los dos conceptos de la OC 00001-00031999 juntos, porque la factura de venta no los separo. Sin OE adjunta: falta la fecha del servicio.'
--  where periodo='2026-11' and comentarios = 'Costo de logistica y conexionado juntos.';
-- update public.ind_comisiones_servicios set comentarios =
--   'Costo propio, sin factura de proveedor: TV led 400.000 + sillas 264.000 + reparaciones 9.206,96 + cerradura 70.000 (captura COSTO 4H). Sin OE adjunta: falta la fecha del servicio.'
--  where periodo='2026-11' and comentarios = 'Costo propio, sin factura de proveedor: TV, sillas y cerradura.';
