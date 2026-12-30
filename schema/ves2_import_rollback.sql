-- =============================================================================
-- VESSELS V2 rollback - removes the functions, constraints, and the
-- vessels.vessel.staff_edited_at column added by
-- schema/ves2_import.sql. Safe to re-run.
--
-- Refuses if any vessels.vessel row has staff_edited_at set. Export first.
-- Then, in the same session, run  set vessels.allow_drop_staff_marks = 'yes';
-- and run this file again. In the Supabase SQL editor, put that set statement
-- at the top of the script.
--
-- Leaves V1 tables and any existing rows untouched. To undo the rows loaded
-- by a specific import batch first, run:
--   select vessels.ves2_rollback_batch('<batch-uuid>');
-- =============================================================================

begin;

do $$
begin
  if to_regclass('vessels.vessel') is not null then
    if exists (
      select 1 from pg_catalog.pg_attribute
      where attrelid = to_regclass('vessels.vessel')
        and attname = 'staff_edited_at'
        and not attisdropped
    ) then
      lock table vessels.vessel in access exclusive mode;
      if exists (select 1 from vessels.vessel where staff_edited_at is not null)
         and current_setting('vessels.allow_drop_staff_marks', true) is distinct from 'yes' then
        raise exception 'Not rolled back. vessels.vessel has rows with staff_edited_at set. Export first, then run: set vessels.allow_drop_staff_marks = ''yes'';';
      end if;
    end if;
  end if;
end $$;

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
