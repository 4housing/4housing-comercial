-- ============================================================================
-- 2026-10-07 · FK oportunidades.cotizacion_id → ON DELETE SET NULL
-- ============================================================================
-- Problema: al eliminar una cotización, si una oportunidad la referencia, la FK
-- (RESTRICT por defecto) lo bloquea:
--   409 23503 ... update or delete on "cotizaciones" violates foreign key
--   constraint "oportunidades_cotizacion_id_fkey" on table "oportunidades".
--
-- Solución: cambiar la FK a ON DELETE SET NULL. Al borrar la cotización, la
-- oportunidad se CONSERVA pero su vínculo (cotizacion_id) queda en NULL — no se
-- pierde la oportunidad ni su historial. La app ya maneja aparte el caso de
-- varias versiones (re-vincula la OP a la versión que sobrevive) y el de versión
-- única (borra la OP de origen); esto es la red de seguridad para que el borrado
-- de la cotización nunca falle por esta FK.
--
-- Idempotente. Correr en el SQL Editor de wcpk.
-- ============================================================================

alter table public.oportunidades
  drop constraint if exists oportunidades_cotizacion_id_fkey;

alter table public.oportunidades
  add constraint oportunidades_cotizacion_id_fkey
  foreign key (cotizacion_id)
  references public.cotizaciones (id)
  on delete set null;
