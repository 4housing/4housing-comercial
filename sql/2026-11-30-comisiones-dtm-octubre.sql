-- ============================================================================
-- Comisiones DTM — los 20 servicios de octubre 2026
--
-- CORRER DESPUÉS de 2026-11-30-comisiones-dtm.sql.
--
-- Son las 20 filas de la hoja "Octubre 2026" del Excel C_IMSM_DTM, con las 18
-- columnas que estaban cargadas a mano. Es el mes semilla: desde noviembre los
-- datos entran por importación (informe de Tango + PDF de las facturas) y solo
-- `fecha_servicio` y `presupuesto` siguen siendo carga manual.
--
-- El total tiene que dar $ 3.089.353,59 de comisiones, que es exactamente lo
-- que dice la celda AD24 de esa hoja.
--
-- Va con `on conflict do nothing` sobre la clave natural, así correrlo dos
-- veces no duplica nada.
-- ============================================================================

insert into public.ind_comisiones_servicios
  (periodo, fecha_certificacion, fecha_servicio, cliente, serie, if_equipo, tipologia,
   servicio, descripcion, costo, proveedor, presupuesto, mes_cert, fecha_facturacion,
   pedido, nro_orden, num_factura, facturado, fuente, cargado_por)
values
  ('2026-10', '2026-10-31'::date, '2026-09-11'::date, 'TSB', 'XINU 824054-4', 'IF2776-PT', 'VIVIENDA', 'DTM', 'Logistica entrega TSB Base Añelo - Mata Mora Phoenix', 1332654.82, 'SYT', '3523', 202610, '2026-10-13'::date, '275', '4500320467', '00005-00007806', 2250000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'GSTU 718552-9', '3061-1', 'VIVIENDA', 'DTM', 'Logistica enrega TSB Rincon de Aranda', 810000, 'OFICIO 3', '20260907-1', 202610, '2026-10-13'::date, '276', '4500320469', '00005-00007807', 1690000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'IF 03061-2', '3061-2', 'VIVIENDA', 'DTM', 'Logistica enrega TSB Rincon de Aranda', 1536817.79, 'SYT', '3511', 202610, '2026-10-13'::date, '276', '4500320469', '00005-00007807', 1690000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'IF 4252-04', 'IF 4252-04', 'Oficina', 'DTM', 'Logistica enrega TSB Rincon de Aranda', 2800000, 'UZKUDUN', '19165', 202610, '2026-10-13'::date, '276', '4500320469', '00005-00007807', 3000000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'CLHU 859573-5', '2776-28', 'VIVIENDA', 'DTM', 'Logistica enrega TSB Rincon de Aranda', 2334600, 'JUAN VEJAR', '548', 202610, '2026-10-13'::date, '276', '4500320469', '00005-00007807', 2800000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'GSTU 718552-9', '3061-1', 'VIVIENDA', 'DTM', 'Conexionado Rincon de Aranda', 767812.75, 'SYT', '3513/12', 202610, '2026-10-13'::date, '277', '4500320471', '00005-00007808', 953375, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'IF 03061-2', '3061-2', 'VIVIENDA', 'DTM', 'Conexionado Rincon de Aranda', 767812.75, 'SYT', '3513/12', 202610, '2026-10-13'::date, '277', '4500320471', '00005-00007808', 953375, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'IF 4252-04', 'IF 4252-04', 'Oficina', 'DTM', 'Conexionado Rincon de Aranda', 767812.75, 'SYT', '3513/12', 202610, '2026-10-13'::date, '277', '4500320471', '00005-00007808', 953375, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-09-08'::date, 'TSB', 'CLHU 859573-5', '2776-28', 'VIVIENDA', 'DTM', 'Conexionado Rincon de Aranda', 767812.75, 'SYT', '3513/12', 202610, '2026-10-13'::date, '277', '4500320471', '00005-00007808', 953375, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-08-03'::date, 'TSB', 'AMZU 838073-9', '2776-9', 'VIVIENDA', 'DTM', 'Logistica entrega EL PORTON', 4194635.64, 'E&G', '3172', 202610, '2026-10-13'::date, '278', '4500320473', '00005-00007809', 6040102, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-08-03'::date, 'TSB', 'LTIU 800345-3', '2776-10', 'VIVIENDA', 'DTM', 'Logistica entrega EL PORTON', 4194635.64, 'E&G', '3172', 202610, '2026-10-13'::date, '278', '4500320473', '00005-00007809', 6040102, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-08-03'::date, 'TSB', 'TCKU 982419-9', '2776-37', 'VIVIENDA', 'DTM', 'Logistica entrega EL PORTON', 4194635.64, 'E&G', '3172', 202610, '2026-10-13'::date, '278', '4500320473', '00005-00007809', 6040102, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-09'::date, 'TSB', 'CLHU 859573-5', '2776-28', 'VIVIENDA', 'DTM', 'Desconexionado Rincon de Aranda - Conexionado Sierras Blancas', 1406453.33, 'SYT', '3661', 202610, '2026-10-26'::date, '280', '4500321383', '00005-00007840', 1554000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-09'::date, 'TSB', 'CLHU 859573-5', '2776-28', 'VIVIENDA', 'DTM', 'Logistica entrega Rincon de Aranda - Sierras Blancas', 2516048.89, 'SYT', '3661', 202610, '2026-10-26'::date, '281', '4500321384', '00005-00007841', 3050000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-09'::date, 'TSB', 'IF 03061-2', '3061-2', 'VIVIENDA', 'DTM', 'Logistica entrega Rincon de Aranda - Sierras Blancas', 1082000, 'OFICIO 3', '18663', 202610, '2026-10-26'::date, '281', '4500321384', '00005-00007841', 1200000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-08'::date, 'TSB', 'GSTU 718552-9', '3061-1', 'VIVIENDA', 'DTM', 'Logisticaa Devolución Rincon de Aranda', 810000, 'OFICIO 3', '18663', 202610, '2026-10-26'::date, '282', '4500321386', '00005-00007842', 1200000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-08'::date, 'TSB', 'IF 4252-04', 'IF 4252-04', 'Oficina', 'DTM', 'Logisticaa Devolución Rincon de Aranda', 2800000, 'UZKUDUN', '1229', 202610, '2026-10-26'::date, '282', '4500321386', '00005-00007842', 3000000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-16'::date, 'TSB', 'AMFU 848078-5', '2776-3', 'VIVIENDA', 'DTM', 'Servicio de Conexionado Aguada Pichana', 1223201.31, 'SYT', '3692', 202610, '2026-10-26'::date, '283', '4500321387', '00005-00007843', 1554000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-16'::date, 'TSB', 'AMFU 848078-5', '2776-3', 'VIVIENDA', 'DTM', 'Logistica entrega Aguada Pichana', 1935669.56, 'SYT', '3692', 202610, '2026-10-26'::date, '284', '4500321410', '00005-00007844', 2200000, 'importado', 'ignaciosanchez@4housing.com.ar'),
  ('2026-10', '2026-10-31'::date, '2026-10-02'::date, 'TSB', 'GSTU 718552-9', '3061-1', 'VIVIENDA', 'DTM', 'Servicio recambio horno', 1964296.59, 'SYT', '3650', 202610, '2026-10-29'::date, '279', '4500321591', '00005-00007854', 2263500, 'importado', 'ignaciosanchez@4housing.com.ar')
on conflict (periodo, serie, coalesce(descripcion,''), coalesce(num_factura,'')) do nothing;

-- VERIFICACIÓN: tiene que dar 20 servicios y 3089353.59 de comisión.
-- select servicios, round(costo,2) costo, round(facturado,2) facturado,
--        round(comision,2) comision, sin_margen
--   from public.ind_comisiones_v_mes where periodo = '2026-10';
