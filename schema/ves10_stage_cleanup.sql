-- =============================================================================
-- VESSELS V10 ONE-TIME STAGING CLEANUP - TRUNCATE leftover vessels.stg_* rows
--
-- Standalone, operator-approved cleanup for staging rows left behind by earlier
-- V2/V3/V4 loads (e.g., vessels.stg_equipment). TRUNCATE returns disk space to
-- PostgreSQL immediately, unlike DELETE + VACUUM on Supabase Free.
--
-- Safety guard: refuses to run unless the latest vessels.import_batch row has
-- status = 'applied' and no batch is currently staged/validated/applying.
--
-- Kyle runs this script himself (in the Supabase SQL Editor or via psql from
-- his Mac) after QA pass. A bot runs nothing on live without Kyle's own direct
-- approval.
-- =============================================================================

begin;

set local lock_timeout = '10s';

do $$
declare
  v_latest record;
  v_in_flight integer;
begin
  select id, source_label, status, started_at
    into v_latest
    from vessels.import_batch
   order by started_at desc, id desc
   limit 1;

  if v_latest.id is null then
    raise exception 'ves10_stage_cleanup refused: vessels.import_batch has no batches';
  end if;

  if v_latest.status <> 'applied' then
    raise exception 'ves10_stage_cleanup refused: latest batch % (%) has status %, expected applied',
      v_latest.id, v_latest.source_label, v_latest.status;
  end if;

  select count(*)
    into v_in_flight
    from vessels.import_batch
   where status in ('staged', 'staging', 'validated', 'applying');

  if v_in_flight > 0 then
    raise exception 'ves10_stage_cleanup refused: % in-flight batch(es) found in vessels.import_batch',
      v_in_flight;
  end if;
end $$;

truncate table
  vessels.stg_vessels_summary,
  vessels.stg_dropped_entries,
  vessels.stg_equipment,
  vessels.stg_drawings,
  vessels.stg_emails,
  vessels.stg_possible_duplicates,
  vessels.stg_cleanup_log,
  vessels.stg_reference_extract,
  vessels.stg_v4_alias_extra,
  vessels.stg_v4_org_alias;

commit;

-- Read-only after-check: row count and pg_total_relation_size per staging table.
-- Expect row_count = 0 for every table.
select
  table_name,
  row_count,
  total_bytes,
  pg_size_pretty(total_bytes) as pretty_size
from (
  select 'stg_vessels_summary' as table_name,
         (select count(*) from vessels.stg_vessels_summary) as row_count,
         pg_total_relation_size('vessels.stg_vessels_summary'::regclass) as total_bytes
  union all
  select 'stg_dropped_entries',
         (select count(*) from vessels.stg_dropped_entries),
         pg_total_relation_size('vessels.stg_dropped_entries'::regclass)
  union all
  select 'stg_equipment',
         (select count(*) from vessels.stg_equipment),
         pg_total_relation_size('vessels.stg_equipment'::regclass)
  union all
  select 'stg_drawings',
         (select count(*) from vessels.stg_drawings),
         pg_total_relation_size('vessels.stg_drawings'::regclass)
  union all
  select 'stg_emails',
         (select count(*) from vessels.stg_emails),
         pg_total_relation_size('vessels.stg_emails'::regclass)
  union all
  select 'stg_possible_duplicates',
         (select count(*) from vessels.stg_possible_duplicates),
         pg_total_relation_size('vessels.stg_possible_duplicates'::regclass)
  union all
  select 'stg_cleanup_log',
         (select count(*) from vessels.stg_cleanup_log),
         pg_total_relation_size('vessels.stg_cleanup_log'::regclass)
  union all
  select 'stg_reference_extract',
         (select count(*) from vessels.stg_reference_extract),
         pg_total_relation_size('vessels.stg_reference_extract'::regclass)
  union all
  select 'stg_v4_alias_extra',
         (select count(*) from vessels.stg_v4_alias_extra),
         pg_total_relation_size('vessels.stg_v4_alias_extra'::regclass)
  union all
  select 'stg_v4_org_alias',
         (select count(*) from vessels.stg_v4_org_alias),
         pg_total_relation_size('vessels.stg_v4_org_alias'::regclass)
) s
order by table_name;
