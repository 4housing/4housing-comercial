-- ============================================================================
-- Comisiones DTM — los comprobantes de cada liquidación
--
-- CORRER DESPUÉS de sql/2026-11-30-comisiones-dtm.sql.
--
-- Guarda el link de SharePoint de cada comprobante que se sube: factura de
-- venta, presupuesto del proveedor, orden de compra del cliente, factura del
-- proveedor, orden de compra nuestra y remito. Ninguno es obligatorio.
--
-- EL ARCHIVO NO SE GUARDA ACÁ. Vive en SharePoint, en la carpeta de
-- GerenciaComercial2 que pasó Ignacio. Esta tabla guarda a qué comprobante
-- corresponde y dónde está.
--
-- POR QUÉ SE ADJUNTA AL NÚMERO DE COMPROBANTE Y NO A LA FILA DEL SERVICIO.
-- Una factura cubre varios renglones: la 00005-00007807 de octubre es una sola
-- y cubre cuatro contenedores. Colgada de `servicio_id` habría que subirla
-- cuatro veces y nada garantizaría que las cuatro copias sean la misma. Colgada
-- del número se sube una vez y aparece sola en los cuatro renglones, porque la
-- pantalla la busca por el número que la fila ya tiene en `num_factura`. Lo
-- mismo con el presupuesto (varias filas comparten el 3513/12) y con la orden
-- de compra. Como contrapartida, borrar un adjunto lo saca de todas las filas
-- que lo comparten: es la consecuencia correcta, porque es un solo papel.
--
-- Es re-corrible: `if not exists`, y cada política se borra antes de crearse.
-- ============================================================================

-- ############################################################################
-- 1. LA TABLA
-- ############################################################################
create table if not exists public.ind_comisiones_adjuntos (
  id            bigint generated always as identity primary key,

  periodo       text not null,                 -- 'YYYY-MM', el mes liquidado
  tipo          text not null,                 -- cuál de los seis comprobantes
  referencia    text not null,                 -- el número: '00005-00007807', '3513/12', '4500320469'
  -- `referencia_k` es una columna GENERADA, no una expresión, porque PostgREST
  -- necesita nombres de columna reales para el `on_conflict` de un upsert y
  -- para filtrar con `eq`. Mismo motivo que `proveedor_k` en Control DTM.
  referencia_k  text generated always as (upper(btrim(referencia))) stored,

  nombre        text not null,                 -- nombre del archivo tal como quedó en SharePoint
  web_url       text not null,                 -- el link para abrirlo
  drive_id      text,                          -- driveId e itemId de Graph, por si hay que volver a tocarlo
  item_id       text,
  tamano        bigint,

  subido_por    text not null,
  subido_en     timestamptz not null default now(),

  -- La baja es lógica, como en todo el resto: el archivo queda en SharePoint y
  -- acá queda el registro de quién lo sacó de la liquidación y por qué.
  activo        boolean not null default true,
  baja_motivo   text,
  baja_por      text,
  baja_en       timestamptz,

  constraint ind_comisiones_adj_periodo_chk check (periodo ~ '^[0-9]{4}-[0-9]{2}$'),
  constraint ind_comisiones_adj_tipo_chk check (tipo in (
    'factura_venta',       -- la que le hacemos al cliente   -> num_factura
    'presupuesto',         -- el del proveedor (el costo)    -> presupuesto
    'oc_cliente',          -- la orden de compra del cliente -> nro_orden
    'factura_proveedor',   -- con la que el proveedor cobra  -> factura_proveedor
    'oc_4c',               -- nuestra orden de compra        -> oc_4c
    'remito'               --                                -> remito
  )),
  constraint ind_comisiones_adj_ref_chk check (btrim(referencia) <> ''),
  constraint ind_comisiones_adj_baja_chk check (
    activo or (baja_por is not null and btrim(baja_por) <> '')
  )
);

-- Un mismo comprobante puede tener varios archivos (una factura escaneada en
-- dos partes, el presupuesto más su anexo), así que NO hay una fila por
-- comprobante. Lo único que se impide es subir dos veces el mismo nombre al
-- mismo comprobante, y solo entre los activos: si se da de baja uno, se puede
-- volver a subir con el mismo nombre.
create unique index if not exists ind_comisiones_adj_unico
  on public.ind_comisiones_adjuntos (periodo, tipo, referencia_k, nombre)
  where activo;

-- El índice de lectura: la pantalla pide todos los adjuntos de un mes de una.
create index if not exists ind_comisiones_adj_mes
  on public.ind_comisiones_adjuntos (periodo) where activo;

comment on table public.ind_comisiones_adjuntos is
  'Comprobantes de la liquidación de comisiones de DTM. El archivo vive en SharePoint; acá va el link y a qué número de comprobante corresponde.';

-- ############################################################################
-- 2. RLS
--
-- Los MISMOS tres que ven la liquidación, y nadie más: esto es parte de la
-- liquidación, no un repositorio general de comprobantes. Se gobierna con
-- `ind_comisiones_puede()`, la misma función que usa el resto del módulo, así
-- que no hay dos listas que se puedan desincronizar.
--
-- OJO: esto protege el REGISTRO, no el archivo. Quién puede abrir el archivo lo
-- decide SharePoint con sus propios permisos sobre la carpeta de
-- GerenciaComercial2. Son dos barreras distintas y las dos tienen que estar.
-- ############################################################################
alter table public.ind_comisiones_adjuntos enable row level security;

drop policy if exists "ind_comisiones_adj_leer"     on public.ind_comisiones_adjuntos;
drop policy if exists "ind_comisiones_adj_escribir" on public.ind_comisiones_adjuntos;
drop policy if exists "ind_comisiones_adj_baja"     on public.ind_comisiones_adjuntos;

create policy "ind_comisiones_adj_leer" on public.ind_comisiones_adjuntos
  for select to authenticated
  using (public.ind_comisiones_puede());

-- La firma tiene que coincidir con el mail del JWT: nadie sube un comprobante
-- a nombre de otro.
create policy "ind_comisiones_adj_escribir" on public.ind_comisiones_adjuntos
  for insert to authenticated
  with check (
    public.ind_comisiones_puede()
    and lower(subido_por) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );

-- El único update permitido es la baja lógica, firmada. No hay delete: ni
-- política ni grant, así que un `delete` rebota aunque alguien lo intente.
create policy "ind_comisiones_adj_baja" on public.ind_comisiones_adjuntos
  for update to authenticated
  using (public.ind_comisiones_puede())
  with check (
    public.ind_comisiones_puede()
    and activo = false
    and lower(baja_por) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );

-- ############################################################################
-- 3. GRANTS
-- Sin grant el RLS ni se evalúa: falla antes con un "permission denied for
-- table", que no menciona las políticas por ningún lado.
-- ############################################################################
revoke all on public.ind_comisiones_adjuntos from anon;
grant select, insert, update on public.ind_comisiones_adjuntos to authenticated;

-- ############################################################################
-- 4. VERIFICACIÓN — correr después y mirar que dé lo que dice cada comentario
-- ############################################################################
-- 4.a — la tabla existe y tiene RLS prendido (rowsecurity = true)
-- select relname, relrowsecurity from pg_class
--  where oid = 'public.ind_comisiones_adjuntos'::regclass;
--
-- 4.b — las tres políticas (3 filas: leer / escribir / baja)
-- select policyname, cmd from pg_policies
--  where schemaname='public' and tablename='ind_comisiones_adjuntos' order by policyname;
--
-- 4.c — anon no tiene NINGÚN grant (0 filas)
-- select grantee, privilege_type from information_schema.role_table_grants
--  where table_schema='public' and table_name='ind_comisiones_adjuntos' and grantee='anon';
--
-- 4.d — no hay política de delete (0 filas)
-- select policyname from pg_policies
--  where schemaname='public' and tablename='ind_comisiones_adjuntos' and cmd='DELETE';
--
-- 4.e — la columna generada se calcula sola: tiene que decir 'ALWAYS'
-- select column_name, is_generated, generation_expression
--   from information_schema.columns
--  where table_schema='public' and table_name='ind_comisiones_adjuntos'
--    and column_name='referencia_k';

-- ############################################################################
-- 5. ROLLBACK — deshace todo, sin tocar nada de lo que ya estaba
-- ############################################################################
-- drop table if exists public.ind_comisiones_adjuntos;
