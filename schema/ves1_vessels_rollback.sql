-- =============================================================================
-- VESSELS V1 rollback - removes everything schema/ves1_vessels.sql added.
--
-- Run only if Kyle decides to undo Vessels V1, after QA passes and Kyle
-- approves this exact step. Safe to re-run.
--
-- Drops the "vessels" schema and every table and function in it.
-- Leaves every existing table, the "archive" schema and pg_trgm untouched.
-- =============================================================================

begin;

drop schema if exists vessels cascade;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect vessels_schema_left = false and 0 tables.
select exists (select 1 from pg_namespace where nspname = 'vessels') as vessels_schema_left,
       (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
         where n.nspname = 'vessels') as vessels_objects_left;
