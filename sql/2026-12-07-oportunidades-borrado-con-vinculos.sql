-- ============================================================================
-- Comercial — Permitir eliminar oportunidades que tienen mails, actividades o
-- prospectos vinculados.
-- ============================================================================
-- Correr a mano en el SQL Editor del proyecto Supabase wcpkpwxhqdcdljfwzcmy.
--
-- Problema: las FK de mails_entrantes, actividades y prospectos hacia
-- oportunidades no tenían ON DELETE, así que Postgres rechazaba (23503) el
-- DELETE de cualquier OP que tuviera algo apuntándole. Al 7/12/2026 eran 650 de
-- 658 OP: casi todas nacen de un mail entrante y tienen una actividad. Por eso
-- "Eliminar" no funcionaba, ni de a una ni en lote. Además, al borrar una OE
-- desde la ficha, el borrado de su OP de origen fallaba en silencio y la OP
-- reaparecía como vigente.
--
-- Arreglo: ON DELETE SET NULL. Al borrar la OP, el mail, la actividad y el
-- prospecto se conservan (quedan sin oportunidad). Es el mismo criterio que ya
-- tiene cobranzas.oportunidad_id. Las tres columnas ya aceptan NULL.
--
-- Idempotente. Se puede correr más de una vez.
-- ============================================================================

begin;

alter table public.mails_entrantes drop constraint if exists mails_entrantes_oportunidad_id_fkey;
alter table public.mails_entrantes add constraint mails_entrantes_oportunidad_id_fkey
  foreign key (oportunidad_id) references public.oportunidades(id) on delete set null;

alter table public.actividades drop constraint if exists actividades_oportunidad_id_fkey;
alter table public.actividades add constraint actividades_oportunidad_id_fkey
  foreign key (oportunidad_id) references public.oportunidades(id) on delete set null;

alter table public.prospectos drop constraint if exists prospectos_oportunidad_id_fkey;
alter table public.prospectos add constraint prospectos_oportunidad_id_fkey
  foreign key (oportunidad_id) references public.oportunidades(id) on delete set null;

commit;

-- Verificación: las tres deben mostrar "ON DELETE SET NULL".
-- select conrelid::regclass, pg_get_constraintdef(oid)
--   from pg_constraint where confrelid = 'public.oportunidades'::regclass;

-- Rollback (vuelve al comportamiento anterior, sin ON DELETE):
-- alter table public.mails_entrantes drop constraint mails_entrantes_oportunidad_id_fkey;
-- alter table public.mails_entrantes add constraint mails_entrantes_oportunidad_id_fkey foreign key (oportunidad_id) references public.oportunidades(id);
-- alter table public.actividades drop constraint actividades_oportunidad_id_fkey;
-- alter table public.actividades add constraint actividades_oportunidad_id_fkey foreign key (oportunidad_id) references public.oportunidades(id);
-- alter table public.prospectos drop constraint prospectos_oportunidad_id_fkey;
-- alter table public.prospectos add constraint prospectos_oportunidad_id_fkey foreign key (oportunidad_id) references public.oportunidades(id);
