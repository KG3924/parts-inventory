-- =============================================================================
-- VESSELS V1 rollback - removes everything schema/ves1_vessels.sql added.
--
-- Run only if Kyle decides to undo Vessels V1, after QA passes and Kyle
-- approves this exact step. Safe to re-run.
--
-- Drops the "vessels" schema and every table in it. Refuses if staff have
-- confirmed any web request vessel, so those decisions are not lost silently.
-- Leaves every existing table, the "archive" schema and pg_trgm untouched.
-- =============================================================================

begin;

do $$
begin
  if to_regclass('vessels.web_request_vessel') is not null then
    if exists (select 1 from vessels.web_request_vessel) then
      raise exception 'Not rolled back. Staff have confirmed web request vessels. Export vessels.web_request_vessel first.';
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
