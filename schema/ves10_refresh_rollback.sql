-- =============================================================================
-- VESSELS V10 ROLLBACK - Remove V10 refresh tables, triggers, and functions
--
-- Restores the exact V9 schema state atomically and idempotently.
-- Does not touch any V1-V9 table, data, or function.
-- Note: dropping vessels.refresh_snapshot and vessels.refresh_snapshot_row
-- permanently deletes any retained V10 rollback snapshot.
-- =============================================================================

begin;

do $$
declare
  t text;
begin
  foreach t in array array[
    'vessel', 'vessel_alias', 'document', 'equipment', 'vessel_document',
    'vessel_org', 'vessel_contact', 'possible_duplicate', 'vessel_key_redirect',
    'vessel_ref', 'part_reference', 'part_index', 'vessel_alias_extra',
    'platform_map', 'search_term', 'org_alias'
  ]
  loop
    execute format('drop trigger if exists ves10_delta_%1$s on vessels.%1$I', t);
  end loop;
end $$;

drop trigger if exists ves10_search_term_staff_guard on vessels.search_term;

drop function if exists public.vessel_refresh_report(uuid, integer);
drop function if exists vessels.ves10_get_report(uuid, integer);
drop function if exists vessels.ves10_rollback_refresh(uuid);
drop function if exists vessels.ves10_run_refresh(uuid, jsonb);
drop function if exists vessels.ves10_clear_staging();
drop function if exists vessels.ves10_truncate_staging();
drop function if exists vessels.ves10_capture_snapshot(uuid, uuid, text);
drop function if exists vessels.ves10_validate_refresh(uuid, jsonb);
drop function if exists vessels.ves10_state_checksum();
drop function if exists vessels.ves10_capture_delta();
drop function if exists vessels.ves10_protect_staff_search_term();

drop table if exists vessels.refresh_snapshot_row;
drop table if exists vessels.refresh_snapshot;
drop table if exists vessels.refresh_report;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect v10_tables = 0, v10_functions = 0, v10_triggers = 0.
select
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relkind = 'r'
      and c.relname in ('refresh_report', 'refresh_snapshot', 'refresh_snapshot_row')) as v10_tables,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and p.proname like 'ves10_%')
       or (n.nspname = 'public' and p.proname = 'vessel_refresh_report')) as v10_functions,
  (select count(*) from pg_trigger tg join pg_class c on c.oid = tg.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and not tg.tgisinternal
      and (tg.tgname like 'ves10_delta_%' or tg.tgname = 'ves10_search_term_staff_guard')) as v10_triggers;
