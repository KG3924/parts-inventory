-- =============================================================================
-- VESSELS V3 rollback - removes the functions, table, indexes, and additive
-- columns added by schema/ves3_refs.sql, and restores V1's narrower CHECK
-- constraints on vessels.vessel_ref. Safe to re-run.
--
-- Refuses if vessels.part_reference has rows OR vessels.vessel_ref has V3-only
-- rows (nsn, niin, solicitation, serial, archive_serial, archive_drawing,
-- raw_quote, nsn_crossref, or part_code set). Export first. Then, in the same
-- session, run  set vessels.allow_drop_v3 = 'yes';  and run this file again.
--
-- WARNING: with vessels.allow_drop_v3 = 'yes', this rollback also deletes
-- staff rows in vessels.vessel_ref that use V3 reference types or source kinds.
-- It drops vessels.part_reference, including its staff rows, and drops the
-- part_code column, including part codes on remaining staff rows.
-- Batch rollback (ves3_rollback_batch) preserves staff rows.
--
-- To undo the rows loaded by a specific V3 batch first, run:
--   select vessels.ves3_rollback_batch('<batch-uuid>');
-- =============================================================================

begin;

do $$
begin
  if to_regclass('vessels.part_reference') is not null then
    lock table vessels.part_reference in access exclusive mode;
    if exists (select 1 from vessels.part_reference)
       and current_setting('vessels.allow_drop_v3', true) is distinct from 'yes' then
      raise exception 'Not rolled back. vessels.part_reference has rows. Export first, then run: set vessels.allow_drop_v3 = ''yes'';';
    end if;
  end if;

  if to_regclass('vessels.vessel_ref') is not null then
    lock table vessels.vessel_ref in access exclusive mode;
    if exists (
      select 1 from vessels.vessel_ref
      where ref_type in ('nsn','niin','solicitation','serial')
         or source_kind in ('archive_serial','archive_drawing','raw_quote','nsn_crossref')
    ) and current_setting('vessels.allow_drop_v3', true) is distinct from 'yes' then
      raise exception 'Not rolled back. vessels.vessel_ref has V3-only rows. Export or roll back V3 batches first, then run: set vessels.allow_drop_v3 = ''yes'';';
    end if;

    if exists (
      select 1 from pg_catalog.pg_attribute
      where attrelid = to_regclass('vessels.vessel_ref')
        and attname = 'part_code'
        and not attisdropped
    ) then
      if exists (select 1 from vessels.vessel_ref where part_code is not null)
         and current_setting('vessels.allow_drop_v3', true) is distinct from 'yes' then
        raise exception 'Not rolled back. vessels.vessel_ref has rows with part_code set. Export first, then run: set vessels.allow_drop_v3 = ''yes'';';
      end if;
    end if;
  end if;
end $$;

drop function if exists vessels.ves3_rollback_batch(uuid);
drop function if exists vessels.ves3_extract_from_archive(uuid);
drop function if exists vessels.ves3_apply_ref_batch(uuid, jsonb);
drop function if exists vessels.ves3_validate_ref_batch(uuid, jsonb);
drop function if exists vessels.ves3_recompute_nsn_conflicts();
drop function if exists vessels.ves3_ref_base(text, text);
drop function if exists vessels.ves3_norm_ref(text, text);

drop table if exists vessels.part_reference;

drop index if exists vessels.vessel_ref_import_hash_unique;
drop index if exists vessels.vessel_ref_norm_prefix_idx;
drop index if exists vessels.vessel_ref_base_prefix_idx;
drop index if exists vessels.equipment_part_key_prefix_idx;

do $$
begin
  if to_regclass('vessels.vessel_ref') is not null then
    -- If override was used, delete V3-only rows so V1 CHECK constraints can be restored cleanly.
    delete from vessels.vessel_ref
    where ref_type in ('nsn','niin','solicitation','serial')
       or source_kind in ('archive_serial','archive_drawing','raw_quote','nsn_crossref');

    alter table vessels.vessel_ref drop column if exists part_code;
    alter table vessels.vessel_ref drop column if exists ref_hash;

    alter table vessels.vessel_ref drop constraint if exists vessel_ref_type_known;
    alter table vessels.vessel_ref add constraint vessel_ref_type_known check (
      ref_type in ('quote','invoice','customer_po','ffs_order','vendor_order','project','hull','drawing','other')
    );

    alter table vessels.vessel_ref drop constraint if exists vessel_ref_source_known;
    alter table vessels.vessel_ref add constraint vessel_ref_source_known check (
      source_kind in ('source_doc_path','email_subject','file_name','archive_po','folder_path','app')
    );
  end if;
end $$;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 0 rows and part_reference_exists = false.
select p.proname as remaining_ves3_functions
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'vessels' and p.proname like 'ves3_%';
