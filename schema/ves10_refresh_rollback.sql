-- =============================================================================
-- VESSELS V10 ROLLBACK - Remove V10 refresh tables and functions
--
-- Restores the exact V9 schema state atomically and idempotently.
-- Does not touch any V1-V9 table, data, or function.
-- =============================================================================

begin;

drop function if exists public.vessel_refresh_report(uuid, integer);
drop function if exists vessels.ves10_get_report(uuid, integer);
drop function if exists vessels.ves10_rollback_refresh(uuid);
drop function if exists vessels.ves10_run_refresh(uuid, jsonb);
drop function if exists vessels.ves10_capture_snapshot(uuid, uuid, text);
drop function if exists vessels.ves10_validate_refresh(uuid, jsonb);
drop function if exists vessels.ves10_state_checksum();

drop table if exists vessels.refresh_snapshot_row;
drop table if exists vessels.refresh_snapshot;
drop table if exists vessels.refresh_report;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect v10_tables = 0 and v10_functions = 0.
select
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relkind = 'r'
      and c.relname in ('refresh_report', 'refresh_snapshot', 'refresh_snapshot_row')) as v10_tables,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and p.proname like 'ves10_%')
       or (n.nspname = 'public' and p.proname = 'vessel_refresh_report')) as v10_functions;
