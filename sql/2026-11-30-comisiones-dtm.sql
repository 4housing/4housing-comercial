-- ============================================================================
-- Liquidación de comisiones de DTM
--
-- CORRER en el SQL Editor del proyecto del CRM (wcpkpwxhqdcdljfwzcmy),
-- DESPUÉS de 2026-11-02-indicadores-tablas.sql.
--
-- QUÉ RESUELVE
-- ------------
-- La liquidación mensual de comisiones por los servicios de DTM se lleva en un
-- Excel (C_IMSM_DTM) con una hoja por mes desde septiembre de 2021: 55 hojas,
-- 499 servicios, $ 22,1 millones de comisiones. Esto la trae al CRM y genera
-- el mismo archivo, con el mismo formato, para seguir mandándolo por mail.
--
-- LA REGLA DE CÁLCULO
-- -------------------
-- En el Excel son cinco columnas encadenadas:
--     UTILIDAD BRUTA  Z = Y - K                              (facturado - costo)
--     MARK UP        AA = Z / K
--     UTILIDAD NETA  AB = ((AA - 5%) * 100 / (AA + 1)) / 100
--     COMISIONES %   AC = AB / 3
--     COMISIONES $   AD = Y * AC
-- Desarrollando: AA + 1 = Y/K, así que AB = (Y - 1,05*K)/Y, y entonces
--
--     comisión = (facturado - 1,05 * costo) / 3
--
-- Verificado contra los 499 servicios de las 55 hojas: da exacto en todos.
-- El 5% y el 3 van en `ind_comisiones_config` y no clavados, porque la tarifa
-- de Repcont ya enseñó que estas constantes cambian una vez cada tantos años y
-- después hay que poder regenerar un mes viejo con la regla de entonces.
--
-- SIN MARGEN, LA COMISIÓN ES CERO, NUNCA NEGATIVA. En el Excel hay 33
-- servicios donde el facturado no llega a cubrir costo + 5%, y en los 33
-- alguien borró a mano una de las celdas intermedias para forzar el cero (si
-- se hubieran calculado en negativo habrían restado $ 1.169.866). Acá el piso
-- es parte de la vista y no depende de que alguien se acuerde.
--
-- POR QUÉ ESTAS TABLAS NO SE PARECEN A LAS OTRAS `ind_`
-- -----------------------------------------------------
-- Las once tablas de Indicadores tienen una política de lectura
-- `using (tiene_sector('fhcomercial'))`: cualquiera del sector comercial las
-- lee entera. Para comisiones eso no sirve. Esta es la PRIMERA información del
-- CRM que un usuario logueado no tiene que poder ver, y hasta hoy
-- `CLAUDE.md` lo tenía anotado como pendiente ("compartimentalización
-- row-level entre usuarios internos").
--
-- Así que acá el RLS pregunta por el MAIL, no por el sector: solo las personas
-- que figuran en `ind_comisiones_editores` leen y escriben. El botón de la
-- pantalla consulta la MISMA función que usa el RLS, así que si alguna vez
-- discrepan, discrepan para el lado seguro: el botón no se dibuja.
--
-- ES ADITIVO: crea tablas nuevas con prefijo `ind_comisiones_`. No toca
-- ninguna tabla, función ni política existente, ni del CRM ni de Indicadores.
-- ============================================================================


-- ############################################################################
-- 1. QUIÉN PUEDE VER LA LIQUIDACIÓN
-- ############################################################################
-- Se identifica por mail y no por uuid, igual que `ind_editores`: es lo que se
-- lee del JWT de Azure, y así dar de alta a alguien no obliga a buscarle el id.
create table if not exists public.ind_comisiones_editores (
  email       text primary key,
  nota        text,
  created_at  timestamptz default now()
);

comment on table public.ind_comisiones_editores is
  'Las únicas personas que pueden ver y editar la liquidación de comisiones de '
  'DTM. Se administra SOLO desde el SQL Editor: la API no tiene permisos sobre '
  'esta tabla a propósito, para que nadie se agregue a sí mismo.';

insert into public.ind_comisiones_editores (email, nota) values
  ('ignaciosanchez@4housing.com.ar', 'Arma la liquidación'),
  ('pablospinetto@4housing.com.ar',  'Comercial'),
  ('micaela@4housing.com.ar',        'Administración y Finanzas')
on conflict (email) do nothing;

-- Para dar de alta a alguien más:
--   insert into public.ind_comisiones_editores (email, nota)
--   values ('alguien@4housing.com.ar', 'motivo') on conflict (email) do nothing;
-- Para dar de baja:
--   delete from public.ind_comisiones_editores where email = 'alguien@4housing.com.ar';

create or replace function public.ind_comisiones_puede()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.ind_comisiones_editores e
    where lower(e.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

comment on function public.ind_comisiones_puede() is
  'La única puerta de la liquidación de comisiones. La usan todas las '
  'políticas RLS y también el botón de la pantalla, así que interfaz y base no '
  'pueden discrepar. `security definer` para que pueda leer la lista de '
  'editores aunque el usuario no tenga permiso sobre esa tabla.';

revoke all on function public.ind_comisiones_puede() from public, anon;
grant execute on function public.ind_comisiones_puede() to authenticated;

-- RLS activo y CERO políticas, grants revocados: nadie lee ni escribe esta
-- lista desde la app. La función de arriba la lee igual porque es
-- `security definer`. Sin esto, cualquiera se daría permiso a sí mismo.
alter table public.ind_comisiones_editores enable row level security;
revoke all on public.ind_comisiones_editores from anon, authenticated;


-- ############################################################################
-- 2. LA CONFIGURACIÓN DEL CÁLCULO
-- ############################################################################
-- Una sola fila, patrón de la tabla `contador`.
create table if not exists public.ind_comisiones_config (
  id         integer primary key default 1,
  -- El 5% que se le suma al costo antes de repartir. En el Excel aparece como
  -- el literal `5%` adentro de la fórmula de UTILIDAD NETA.
  recargo    numeric not null default 0.05,
  -- El 3 por el que se divide la utilidad neta.
  divisor    numeric not null default 3,
  -- Desde qué período se liquida en el CRM. Lo anterior vive en el Excel.
  desde      text    not null default '2026-10',
  constraint ind_comisiones_config_una_fila check (id = 1),
  constraint ind_comisiones_config_divisor  check (divisor > 0),
  constraint ind_comisiones_config_recargo  check (recargo >= 0),
  constraint ind_comisiones_config_desde    check (desde ~ '^[0-9]{4}-[0-9]{2}$')
);
insert into public.ind_comisiones_config (id) values (1) on conflict (id) do nothing;


-- ############################################################################
-- 3. LOS SERVICIOS
-- ############################################################################
-- Una fila por servicio y período: exactamente una fila de la hoja del mes.
-- Los nombres siguen las columnas del Excel para que el que abra la tabla y el
-- que abra la planilla estén mirando lo mismo.
create table if not exists public.ind_comisiones_servicios (
  id                  bigint generated always as identity primary key,
  periodo             text not null,                 -- 'YYYY-MM', el mes liquidado

  -- Bloque A-M del Excel (banda azul)
  fecha_certificacion date,                          -- siempre el último día del mes
  fecha_servicio      date,                          -- MANUAL: no está en ninguna fuente
  cliente             text,
  remito              text,
  serie               text not null,
  serie_norm          text,                          -- para cruzar con el resto del CRM
  if_equipo           text,
  tipologia           text,
  servicio            text default 'DTM',
  descripcion         text,
  costo               numeric,
  proveedor           text,
  presupuesto         text,                          -- MANUAL: el Excel de presupuestos son imágenes

  -- Bloque N-S (banda verde, la factura del proveedor). En 107 servicios del
  -- layout nuevo estas columnas se usan entre el 0% y el 16% de las veces.
  oc_4c               text,
  fecha_fac           date,
  factura_proveedor   text,
  vto_factura         text,
  estado              text,
  micaela_fac         text,

  -- Bloque T-Y (banda magenta, la facturación al cliente)
  mes_cert            integer,                       -- 202610
  fecha_facturacion   date,
  pedido              text,                          -- del PDF: "REF.: 0000400000275" -> 275
  nro_orden           text,                          -- del PDF: "OC: 4500320467-MIGO…" -> 4500320467
  nro_orden_crudo     text,                          -- lo que decía el PDF, sin tocar
  num_factura         text,                          -- '00005-00007806'
  facturado           numeric,

  comentarios         text,

  -- De dónde salió cada fila y quién la tocó.
  fuente              text not null default 'importado',
  cargado_por         text,
  cargado_en          timestamptz default now(),
  editado_por         text,
  editado_en          timestamptz,

  activo              boolean not null default true,
  baja_motivo         text,
  baja_por            text,
  baja_en             timestamptz,

  constraint ind_comisiones_periodo_chk check (periodo ~ '^[0-9]{4}-[0-9]{2}$'),
  constraint ind_comisiones_fuente_chk  check (fuente in ('importado','manual')),
  -- La baja es lógica y tiene que dejar rastro de quién y por qué, igual que en
  -- Control DTM: si se pudiera borrar, el mes liquidado dejaría de ser
  -- reconstruible y no quedaría registro de que algo se sacó.
  constraint ind_comisiones_baja_chk check (
    activo or (baja_motivo is not null and btrim(baja_motivo) <> ''
               and baja_por is not null and btrim(baja_por) <> '')
  )
);

-- La clave natural: un mismo contenedor puede tener varios servicios en el mes
-- (CLHU 859573-5 tiene cuatro en octubre), así que la serie sola no alcanza;
-- lo que los distingue es la descripción del trabajo y la factura.
create unique index if not exists ind_comisiones_natural_key
  on public.ind_comisiones_servicios
     (periodo, serie, coalesce(descripcion,''), coalesce(num_factura,''));

create index if not exists ind_comisiones_periodo_idx
  on public.ind_comisiones_servicios (periodo) where activo;
create index if not exists ind_comisiones_serie_idx
  on public.ind_comisiones_servicios (serie_norm, periodo) where activo;

comment on table public.ind_comisiones_servicios is
  'Un servicio de DTM de un mes, con las mismas columnas que la hoja del Excel '
  'C_IMSM_DTM. `fecha_servicio` y `presupuesto` se cargan a mano: la primera no '
  'está en ninguna fuente y la segunda vive en un Excel donde los presupuestos '
  'están pegados como imágenes.';


-- La normalización de serie es la MISMA que usa Control DTM, así los dos
-- módulos cuentan el mismo contenedor como el mismo contenedor.
create or replace function public.ind_comisiones_sincroniza()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.serie_norm := public.ind_dtmlog_norm_serie(new.serie);
  -- La fecha de certificación es el último día del mes liquidado: en las 97
  -- filas del Excel que la tienen, es el último día sin una sola excepción.
  if new.fecha_certificacion is null then
    new.fecha_certificacion := (to_date(new.periodo || '-01','YYYY-MM-DD')
                                + interval '1 month - 1 day')::date;
  end if;
  if new.mes_cert is null then
    new.mes_cert := (replace(new.periodo,'-',''))::integer;
  end if;
  return new;
end;
$$;

drop trigger if exists ind_comisiones_sync on public.ind_comisiones_servicios;
create trigger ind_comisiones_sync
  before insert or update on public.ind_comisiones_servicios
  for each row execute function public.ind_comisiones_sincroniza();


-- ############################################################################
-- 4. EL REGISTRO DE CAMBIOS MANUALES
-- ############################################################################
-- Pedido explícito: "que quede registro si alguien lo modifica manual".
-- APPEND ONLY: sin update ni delete, ni política ni grant. Un valor corregido
-- no se pisa, se agrega una fila más y queda la cadena entera.
create table if not exists public.ind_comisiones_cambios (
  id             bigint generated always as identity primary key,
  servicio_id    bigint not null references public.ind_comisiones_servicios(id) on delete cascade,
  campo          text not null,
  valor_anterior text,
  valor_nuevo    text,
  usuario        text not null,
  cambiado_en    timestamptz not null default now()
);
create index if not exists ind_comisiones_cambios_idx
  on public.ind_comisiones_cambios (servicio_id, cambiado_en desc);

comment on table public.ind_comisiones_cambios is
  'Cada corrección manual sobre un servicio, con el valor que había antes. '
  'Append-only: no se edita ni se borra.';


-- ############################################################################
-- 5. LA LIQUIDACIÓN
-- ############################################################################
-- No se materializa: son decenas de filas por mes y una vista materializada no
-- respeta RLS, con lo cual todo el esquema de permisos de este archivo se
-- evaporaría.
drop view if exists public.ind_comisiones_v_mes        cascade;
drop view if exists public.ind_comisiones_v_liquidacion cascade;

create or replace view public.ind_comisiones_v_liquidacion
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


create or replace view public.ind_comisiones_v_mes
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


-- ############################################################################
-- 6. RLS — por MAIL, no por sector
-- ############################################################################
alter table public.ind_comisiones_servicios enable row level security;
alter table public.ind_comisiones_cambios   enable row level security;
alter table public.ind_comisiones_config    enable row level security;

do $$
declare t text;
begin
  foreach t in array array['ind_comisiones_servicios','ind_comisiones_config'] loop
    execute format($f$
      drop policy if exists "%1$s_leer" on public.%1$I;
      create policy "%1$s_leer" on public.%1$I
        for select to authenticated using (public.ind_comisiones_puede());

      drop policy if exists "%1$s_escribir" on public.%1$I;
      create policy "%1$s_escribir" on public.%1$I
        for insert to authenticated with check (public.ind_comisiones_puede());

      drop policy if exists "%1$s_actualizar" on public.%1$I;
      create policy "%1$s_actualizar" on public.%1$I
        for update to authenticated
        using (public.ind_comisiones_puede()) with check (public.ind_comisiones_puede());
    $f$, t);
  end loop;
end $$;

-- Los cambios se leen y se agregan, nunca se editan ni se borran. Y la firma
-- tiene que coincidir con el mail del JWT, para que nadie firme por otro.
drop policy if exists "ind_comisiones_cambios_leer" on public.ind_comisiones_cambios;
create policy "ind_comisiones_cambios_leer" on public.ind_comisiones_cambios
  for select to authenticated using (public.ind_comisiones_puede());

drop policy if exists "ind_comisiones_cambios_escribir" on public.ind_comisiones_cambios;
create policy "ind_comisiones_cambios_escribir" on public.ind_comisiones_cambios
  for insert to authenticated
  with check (public.ind_comisiones_puede()
              and lower(usuario) = lower(coalesce(auth.jwt() ->> 'email','')));

-- Grants. Sin grant el RLS ni se evalúa: falla antes con un "permission denied
-- for table" que despista. Y se revoca de `anon` aunque ninguna política lo
-- mencione.
revoke all on public.ind_comisiones_servicios from anon;
revoke all on public.ind_comisiones_cambios   from anon;
revoke all on public.ind_comisiones_config    from anon;
grant select, insert, update on public.ind_comisiones_servicios to authenticated;
grant select, insert         on public.ind_comisiones_cambios   to authenticated;
grant select, insert, update on public.ind_comisiones_config    to authenticated;

revoke all on public.ind_comisiones_v_liquidacion from anon;
revoke all on public.ind_comisiones_v_mes         from anon;
grant select on public.ind_comisiones_v_liquidacion to authenticated;
grant select on public.ind_comisiones_v_mes         to authenticated;


-- ############################################################################
-- 7. VERIFICACIÓN — correr después y mirar los resultados
-- ############################################################################
-- 7.a — quién quedó habilitado (tienen que ser los tres, y nadie más)
-- select email, nota from public.ind_comisiones_editores order by email;
--
-- 7.b — la lista de editores NO se puede leer desde la app (0 políticas)
-- select count(*) as politicas from pg_policies
--  where schemaname='public' and tablename='ind_comisiones_editores';
--
-- 7.c — anon no tiene ningún grant (0 filas)
-- select table_name, grantee, privilege_type from information_schema.role_table_grants
--  where table_schema='public' and table_name like 'ind_comisiones%' and grantee='anon';
--
-- 7.d — las dos vistas con security_invoker
-- select c.relname, c.reloptions from pg_class c join pg_namespace n on n.oid=c.relnamespace
--  where n.nspname='public' and c.relname like 'ind_comisiones_v_%';
--
-- 7.e — DESPUÉS DE LA SEMILLA: el mes tiene que dar 20 servicios y
--       $ 3.089.353,59 de comisiones, que es el total de la fila 24 del Excel.
-- select periodo, servicios, round(costo,2) costo, round(facturado,2) facturado,
--        round(comision,2) comision, sin_margen
--   from public.ind_comisiones_v_mes order by periodo desc;


-- ############################################################################
-- 8. ROLLBACK — deshace TODO, sin tocar nada del CRM
-- ############################################################################
-- drop view  if exists public.ind_comisiones_v_mes;
-- drop view  if exists public.ind_comisiones_v_liquidacion;
-- drop trigger if exists ind_comisiones_sync on public.ind_comisiones_servicios;
-- drop function if exists public.ind_comisiones_sincroniza();
-- drop table if exists public.ind_comisiones_cambios;
-- drop table if exists public.ind_comisiones_servicios;
-- drop table if exists public.ind_comisiones_config;
-- drop table if exists public.ind_comisiones_editores;
-- drop function if exists public.ind_comisiones_puede();
