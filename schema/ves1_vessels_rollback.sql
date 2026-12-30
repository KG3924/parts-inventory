-- =============================================================================
-- VESSELS V1 rollback - removes everything schema/ves1_vessels.sql added.
--
-- Run only if Kyle decides to undo Vessels V1, after QA passes and Kyle
-- approves this exact step. Safe to re-run.
--
-- Drops the "vessels" schema and every table and function in it.
-- Leaves every existing table, the "archive" schema and pg_trgm untouched.
--
-- Refuses if vessels.vessel has rows. Export first. Then, in the same session,
-- run  set vessels.allow_drop = 'yes';  and run this file again.
-- In the Supabase SQL editor, put that set statement at the top of the script.
-- =============================================================================

begin;

do $$
begin
  if to_regclass('vessels.vessel') is not null then
    if exists (select 1 from vessels.vessel)
       and current_setting('vessels.allow_drop', true) is distinct from 'yes' then
      raise exception 'Not rolled back. vessels.vessel has rows. Export first, then run: set vessels.allow_drop = ''yes'';';
    end if;
  end if;
end $$;

drop schema if exists vessels cascade;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect vessels_schema_left = false and 0 tables.
select exists (select 1 from pg_namespace where nspname = 'vessels') as vessels_schema_left,
       (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
         where n.nspname = 'vessels') as vessels_objects_left;
