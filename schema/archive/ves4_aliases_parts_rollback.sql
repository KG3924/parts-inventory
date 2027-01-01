-- =============================================================================
-- VESSELS V4 rollback - removes V4 functions, live tables, and staging tables.
-- Safe to re-run.
--
-- Refuses if any V4 live table (part_index, vessel_alias_extra, platform_map,
-- search_term, org_alias) has rows. Export or roll back V4 batches first.
-- To override in the same session, run:
--   set vessels.allow_drop_v4 = 'yes';
--
-- WARNING: with vessels.allow_drop_v4 = 'yes', this rollback drops all V4
-- tables including any staff-owned rows in those tables. Batch rollback
-- (select vessels.ves4_rollback_batch('<batch-uuid>');) preserves staff rows.
-- =============================================================================

begin;

do $$
declare t text;
        has_rows boolean;
begin
  foreach t in array array['part_index', 'vessel_alias_extra', 'platform_map', 'search_term', 'org_alias']
  loop
    if to_regclass('vessels.' || t) is not null then
      execute format('lock table vessels.%I in access exclusive mode', t);
      execute format('select exists (select 1 from vessels.%I)', t) into has_rows;
      if has_rows and current_setting('vessels.allow_drop_v4', true) is distinct from 'yes' then
        raise exception 'Not rolled back. vessels.% has rows. Export or roll back V4 batches first, then run: set vessels.allow_drop_v4 = ''yes'';', t;
      end if;
    end if;
  end loop;
end $$;

drop function if exists vessels.ves4_rollback_batch(uuid);
drop function if exists vessels.ves4_apply_batch(uuid, jsonb);
drop function if exists vessels.ves4_validate_batch(uuid, jsonb);
drop function if exists vessels.ves4_part_variants(text);

drop table if exists vessels.stg_v4_org_alias;
drop table if exists vessels.stg_v4_alias_extra;
drop table if exists vessels.org_alias;
drop table if exists vessels.search_term;
drop table if exists vessels.platform_map;
drop table if exists vessels.vessel_alias_extra;
drop table if exists vessels.part_index;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 0 rows.
select p.proname as remaining_ves4_functions
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'vessels' and p.proname like 'ves4_%';
