-- =============================================================================
-- VESSELS V2 rollback - removes the functions, constraints, and the
-- vessels.vessel.staff_edited_at column added by
-- schema/ves2_import.sql. Safe to re-run.
--
-- Leaves V1 tables and any existing rows untouched. To undo the rows loaded
-- by a specific import batch first, run:
--   select vessels.ves2_rollback_batch('<batch-uuid>');
-- =============================================================================

begin;

drop function if exists vessels.ves2_rollback_batch(uuid);
drop function if exists vessels.ves2_apply_batch(uuid, jsonb);
drop function if exists vessels.ves2_validate_batch(uuid, jsonb);
drop function if exists vessels.ves2_norm_part(text);
drop function if exists vessels.ves2_norm_org(text);
drop function if exists vessels.ves2_norm_alias(text);

do $$
begin
  if to_regclass('vessels.vessel_contact') is not null then
    alter table vessels.vessel_contact drop constraint if exists vessel_contact_unique;
  end if;
  if to_regclass('vessels.document') is not null then
    alter table vessels.document drop constraint if exists document_source_key_unique;
  end if;
  if to_regclass('vessels.vessel') is not null then
    alter table vessels.vessel drop column if exists staff_edited_at;
  end if;
end $$;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 0 rows.
select p.proname as remaining_ves2_functions
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'vessels' and p.proname like 'ves2_%';
