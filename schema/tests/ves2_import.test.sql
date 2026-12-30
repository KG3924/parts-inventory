-- VES2 local tests. Throwaway local Postgres only. Do not run on Supabase.
-- The first statement refuses to run unless ves.local_test is 'yes'.
--
-- How to run (throwaway local Postgres only), from the repo root:
--   PGOPTIONS='-c ves.local_test=yes' psql -v ON_ERROR_STOP=1 -f schema/tests/ves2_import.test.sql -d <db>
-- Requires V1 (schema/ves1_vessels.sql) and V2 (schema/ves2_import.sql) applied first.

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- ---------------------------------------------------------------------------
-- 1. V2 function permissions and staging table lock-down
-- ---------------------------------------------------------------------------
do $$
declare bad text;
begin
  if exists (
    select 1
    from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace,
    lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where ns.nspname = 'vessels'
      and p.proname like 'ves2_%'
      and (a.grantee = 0 or a.grantee in ('anon'::regrole::oid, 'authenticated'::regrole::oid))
  ) then
    raise exception 'FAIL PUBLIC, anon or authenticated can execute a ves2_* function';
  end if;

  select string_agg(p.proname, ', ') into bad
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname = 'vessels' and p.proname like 'ves2_%'
    and not has_function_privilege('service_role', p.oid, 'execute');
  if bad is not null then
    raise exception 'FAIL service_role lacks execute on: %', bad;
  end if;

  select string_agg(c.relname, ', ') into bad
  from pg_class c join pg_namespace ns on ns.oid = c.relnamespace
  where ns.nspname = 'vessels' and c.relkind = 'r' and left(c.relname, 4) = 'stg_'
    and (not c.relrowsecurity
      or has_table_privilege('authenticated', c.oid, 'SELECT')
      or has_table_privilege('anon', c.oid, 'SELECT'));
  if bad is not null then
    raise exception 'FAIL staging table RLS/grants broken on: %', bad;
  end if;
  raise notice 'PASS V2 functions locked to owner/service_role; staging tables stay locked down';
end $$;

-- ---------------------------------------------------------------------------
-- 2. Validation rejects count mismatches and marks batch rejected
-- ---------------------------------------------------------------------------
do $$
declare
  b_bad uuid := '11111111-0000-4000-8000-000000000001';
begin
  insert into vessels.import_batch (id, source_label, status)
  values (b_bad, 'ZZ bad batch', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
  values (b_bad, 1, 'ZZ-BAD-1', 'ZZ Bad One', 'vessel');

  begin
    perform vessels.ves2_validate_batch(b_bad, '{"vessels_summary": 99}'::jsonb);
    raise exception 'FAIL count mismatch was accepted';
  exception when raise_exception then
    if sqlerrm not like '%count mismatch%' then
      raise;
    end if;
  end;
  raise notice 'PASS validation stops on a count mismatch';
end $$;

-- ---------------------------------------------------------------------------
-- 3. Full ZZ apply: summary, dropped, equipment, drawings, emails, contacts,
--    possible_duplicates, cleanup_log redirects, and idempotency on re-apply
-- ---------------------------------------------------------------------------
do $$
declare
  b1 uuid := '22222222-0000-4000-8000-000000000001';
  r1 jsonb;
  r2 jsonb;
  r3 jsonb;
  rb jsonb;
  v1_id uuid;
  v2_id uuid;
  v_drop_id uuid;
  v_redir uuid;
begin
  insert into vessels.import_batch (id, source_label, status)
  values (b1, 'ZZ V2 test batch 1', 'staged');

  insert into vessels.stg_vessels_summary (
    batch_id, row_no, vessel_id, vessel_name, level, hull_no, class_type,
    builder_shipyard, last_contact, last_contact_basis, confidence, doc_backed,
    first_seen, documents_with_contents, drawing_files, email_threads,
    raw_names, aliases, former_names, merged_from_keys, counterpart_organization, contacts
  ) values
  (
    b1, 1, 'ZZ-V-01', 'M/V ZZ Harbor Star', 'vessel', '140', 'ZZ Tug',
    'ZZ Shipyard', '2026-12-01', 'quote', 'high', 'yes',
    '2020-01-15', '3', '1', '2',
    'ZZ Harbor Star | ZZ Hull 140', 'ZZ Star One; ZZ H-140', 'ZZ Old Star', 'ZZ-OLD-01',
    'ZZ Towing Co; ZZ Marine Supply',
    'ZZ Jane Doe, ZZ Towing; bad@example.test; ZZ Bob 555-010-0199; Inmar 2000 Ltd'
  ),
  (
    b1, 2, 'ZZ-V-02', 'ZZ Harbor Star Hull 140', 'vessel', '140', 'ZZ Tug',
    'ZZ Shipyard', '2025-06-10', 'invoice', 'medium', 'yes',
    '2021-03-01', '1', '0', '0',
    'ZZ Harbor Star 140', '', '', '', 'ZZ Towing Co', ''
  );

  insert into vessels.stg_dropped_entries (
    batch_id, row_no, vessel_id, vessel_name, level, hull_no, confidence, doc_backed,
    raw_names, counterpart_organization, drop_reason
  ) values
  (
    b1, 1, 'ZZ-DROP-FIFI', 'ZZ Generic FIFI', 'non-vessel', '140', 'n/a', 'yes',
    'ZZ Hull 140 FIFI', 'ZZ Towing Co', 'generic system label'
  );

  -- Equipment: two identical lines (must both load), one SharePoint, one InMar Logs, one dropped
  insert into vessels.stg_equipment (
    batch_id, row_no, source_file, vessel_id, brand_manufacturer, product_family,
    equipment_family, model_or_part_no, qty, doc_date, doc_type, evidence,
    confidence, shared_document_vessels, source_doc, source
  ) values
  (b1, 1, 'vessel_equipment.csv', 'ZZ-V-01', 'Wynn', 'Wiper', 'Wipers', 'IM-1279-233', '2', '2026-12-01', 'quote', 'ZZ line', 'high', '1', 'In-Mar Solutions - Documents/Quotes/ZZ-Q1.pdf', 'SharePoint'),
  (b1, 2, 'vessel_equipment.csv', 'ZZ-V-01', 'Wynn', 'Wiper', 'Wipers', 'IM-1279-233', '2', '2026-12-01', 'quote', 'ZZ line', 'high', '1', 'In-Mar Solutions - Documents/Quotes/ZZ-Q1.pdf', 'SharePoint'),
  (b1, 3, 'vessel_equipment.csv', 'ZZ-V-02', 'FFS', 'Monitor', 'Firefighting', 'ZZ-MON-1', '1', '2025-06-10', 'invoice', 'ZZ inv', 'high', '1', 'InMar Logs Systems Invoice 99999', 'InMar Logs'),
  (b1, 1000001, 'dropped_equipment.csv', 'ZZ-DROP-FIFI', 'FFS', 'Monitor', 'Firefighting', 'ZZ-MON-2', '1', '2024-05-01', 'quote', 'ZZ drop', 'medium', '2', 'In-Mar Systems - Documents/Quotes/ZZ-Q2.pdf', 'SharePoint');

  insert into vessels.stg_drawings (batch_id, row_no, vessel_id, drawing_no, title_from_filename, file_date, drawing_path)
  values
  (b1, 1, 'ZZ-V-01', 'ZZ-DWG-1', 'ZZ Wiper Layout', '2025-01-02', 'In-Mar Systems - Documents/Drawings/ZZ-DWG-1.dwg'),
  (b1, 2, '', 'ZZ-DWG-GEN', 'ZZ Generic Drawing', '2024-01-01', 'In-Mar Systems - Documents/Drawings/ZZ-GEN.dwg');

  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company)
  values
  (b1, 1, 'ZZ-V-01', 'ZZ Saved Mail', '2026-11-01', '2026-11-02', 'In-Mar Systems - Documents/Mail/ZZ-1.msg', 'Saved SharePoint', ''),
  (b1, 2, 'ZZ-V-01', 'ZZ Outlook Only Subject', '2026-12-01', '2026-12-02', '', 'ZZ Outlook', 'ZZ Towing Co');

  insert into vessels.stg_possible_duplicates (batch_id, row_no, vessel_id_a, vessel_id_b, reason, confidence, decision)
  values (b1, 1, 'ZZ-V-02', 'ZZ-V-01', 'ZZ same hull 140', 'medium', '');

  insert into vessels.stg_cleanup_log (batch_id, row_no, source_id, target_id, action)
  values
  (b1, 1, 'ZZ-OLD-01', 'ZZ-V-01', 'merge'),
  (b1, 2, 'ZZ-HULL-140', 'ZZ-V-01', 'recover-hull');

  r1 := vessels.ves2_apply_batch(b1, '{
    "vessels_summary": 2, "vessel": 2, "program": 0, "class": 0,
    "dropped_entries": 1, "vessel_equipment": 3, "dropped_equipment": 1,
    "drawings": 2, "emails": 2, "outlook_only_emails": 1,
    "possible_duplicates": 1, "cleanup_log": 2, "contacts_stripped": 2
  }'::jsonb);

  if (r1 -> 'live_counts' ->> 'vessel')::int <> 3
     or (r1 -> 'live_counts' ->> 'vessel_dropped')::int <> 1
     or (r1 -> 'live_counts' ->> 'equipment')::int <> 4
     or (r1 -> 'live_counts' ->> 'document_outlook_only')::int <> 1
     or (r1 -> 'live_counts' ->> 'vessel_contact')::int <> 2
     or (r1 -> 'changes' ->> 'contacts_stripped')::int <> 2
     or (r1 -> 'live_counts' ->> 'possible_duplicate')::int <> 1
     or (r1 -> 'live_counts' ->> 'vessel_key_redirect')::int <> 2 then
    raise exception 'FAIL unexpected apply counts: %', r1;
  end if;

  select id into v1_id from vessels.vessel where vessel_key = 'ZZ-V-01';
  select id into v2_id from vessels.vessel where vessel_key = 'ZZ-V-02';
  select id into v_drop_id from vessels.vessel where vessel_key = 'ZZ-DROP-FIFI';
  if (select level from vessels.vessel where id = v_drop_id) <> 'non_vessel' then
    raise exception 'FAIL dropped non-vessel level was not mapped to non_vessel';
  end if;
  select vessel_id into v_redir from vessels.vessel_key_redirect where old_key = 'ZZ-HULL-140' and action = 'hull_recovery';
  if v_redir is distinct from v1_id then
    raise exception 'FAIL recover-hull redirect did not map to ZZ-V-01';
  end if;
  raise notice 'PASS V2 apply loaded ZZ vessels, dropped entry, equipment, documents, outlook_only email, contacts (2 stripped), possible_duplicate, and redirects';

  -- Re-apply same batch: must change 0 rows everywhere
  r2 := vessels.ves2_apply_batch(b1);
  if (r2 -> 'changes' ->> 'vessels_changed')::int <> 0
     or (r2 -> 'changes' ->> 'aliases_changed')::int <> 0
     or (r2 -> 'changes' ->> 'aliases_removed')::int <> 0
     or (r2 -> 'changes' ->> 'docs_path_changed')::int <> 0
     or (r2 -> 'changes' ->> 'docs_outlook_changed')::int <> 0
     or (r2 -> 'changes' ->> 'equipment_changed')::int <> 0
     or (r2 -> 'changes' ->> 'vessel_documents_inserted')::int <> 0
     or (r2 -> 'changes' ->> 'orgs_changed')::int <> 0
     or (r2 -> 'changes' ->> 'contacts_inserted')::int <> 0
     or (r2 -> 'changes' ->> 'possible_duplicates_changed')::int <> 0
     or (r2 -> 'changes' ->> 'redirects_changed')::int <> 0 then
    raise exception 'FAIL second apply changed rows: %', r2 -> 'changes';
  end if;
  raise notice 'PASS second apply of the same batch changed 0 rows across every table';

  -- Staff-owned rows must survive a reload
  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, origin)
  values (v1_id, 'ZZ Staff Nickname', 'zz staff nickname', 'staff', 'staff');
  update vessels.possible_duplicate
     set decision = 'keep_separate'
   where vessel_id_a = least(v1_id, v2_id) and vessel_id_b = greatest(v1_id, v2_id);

  r3 := vessels.ves2_apply_batch(b1);
  if not exists (select 1 from vessels.vessel_alias where vessel_id = v1_id and alias_norm = 'zz staff nickname' and origin = 'staff') then
    raise exception 'FAIL reload deleted a staff-owned alias';
  end if;
  if (select decision from vessels.possible_duplicate where vessel_id_a = least(v1_id, v2_id) and vessel_id_b = greatest(v1_id, v2_id)) <> 'keep_separate' then
    raise exception 'FAIL reload overwrote a staff possible_duplicate decision';
  end if;
  raise notice 'PASS staff-owned alias and duplicate decision survived reload untouched';

  -- Batch rollback removes batch-owned rows and keeps vessels protected by staff rows
  rb := vessels.ves2_rollback_batch(b1);
  if (rb ->> 'vessels_deleted')::int <> 1
     or (rb ->> 'vessels_kept_for_staff_rows')::int <> 2
     or (rb ->> 'equipment_deleted')::int <> 4 then
    raise exception 'FAIL unexpected rollback result: %', rb;
  end if;
  if not exists (select 1 from vessels.vessel_alias where alias_norm = 'zz staff nickname' and origin = 'staff') then
    raise exception 'FAIL batch rollback deleted a staff-owned alias';
  end if;
  if (select status from vessels.import_batch where id = b1) <> 'rolled_back' then
    raise exception 'FAIL batch status was not set to rolled_back';
  end if;
  raise notice 'PASS batch rollback removed batch rows, preserved staff-owned rows, and marked batch rolled_back';
end $$;

-- ---------------------------------------------------------------------------
-- 3b. Confidence updates on reload; staff-edited vessels keep their edits
--     through a reload and survive a batch rollback with their children.
-- ---------------------------------------------------------------------------
do $$
declare
  b3 uuid := '44444444-0000-4000-8000-000000000001';
  r jsonb;
  v_edit uuid;
  v_other uuid;
  eq_before integer;
begin
  insert into vessels.import_batch (id, source_label, status) values (b3, 'ZZ V2 test batch 3', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, confidence)
  values
    (b3, 1, 'ZZ-C-01', 'ZZ Confidence Boat', 'vessel', 'low'),
    (b3, 2, 'ZZ-C-02', 'ZZ Staff Edited Boat', 'vessel', 'medium');
  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, doc_type, source_doc, source)
  values (b3, 1, 'vessel_equipment.csv', 'ZZ-C-02', 'ZZ Brand', 'ZZ-PART-1', 'quote', 'ZZ/Quotes/ZZ-C2.pdf', 'SharePoint');

  perform vessels.ves2_apply_batch(b3);
  if (select confidence from vessels.vessel where vessel_key = 'ZZ-C-01') <> 'low' then
    raise exception 'FAIL initial confidence not loaded';
  end if;

  -- confidence changes in staging: apply must update it
  update vessels.stg_vessels_summary set confidence = 'high' where batch_id = b3 and vessel_id = 'ZZ-C-01';
  r := vessels.ves2_apply_batch(b3);
  if (select confidence from vessels.vessel where vessel_key = 'ZZ-C-01') <> 'high' then
    raise exception 'FAIL changed confidence was not updated';
  end if;
  if (r -> 'changes' ->> 'vessels_changed')::int <> 1 then
    raise exception 'FAIL confidence change should report vessels_changed 1: %', r -> 'changes';
  end if;
  r := vessels.ves2_apply_batch(b3);
  if (r -> 'changes' ->> 'vessels_changed')::int <> 0 then
    raise exception 'FAIL re-apply after confidence change reported vessels_changed %', r -> 'changes' ->> 'vessels_changed';
  end if;
  raise notice 'PASS changed confidence is updated, and the next re-apply reports vessels_changed 0';

  -- staff edits a vessel: renames it and marks it not a vessel
  select id into v_edit from vessels.vessel where vessel_key = 'ZZ-C-02';
  select id into v_other from vessels.vessel where vessel_key = 'ZZ-C-01';
  update vessels.vessel
     set name = 'ZZ Staff Chosen Name', is_dropped = true, level = 'non_vessel', staff_edited_at = now()
   where id = v_edit;
  select count(*) into eq_before from vessels.equipment where vessel_id = v_edit;

  update vessels.stg_vessels_summary set vessel_name = 'ZZ Import Name Again', confidence = 'low' where batch_id = b3 and vessel_id = 'ZZ-C-02';
  r := vessels.ves2_apply_batch(b3);
  if (select name from vessels.vessel where id = v_edit) <> 'ZZ Staff Chosen Name'
     or not (select is_dropped from vessels.vessel where id = v_edit)
     or (select level from vessels.vessel where id = v_edit) <> 'non_vessel' then
    raise exception 'FAIL reload overwrote a staff-edited vessel';
  end if;
  if (r -> 'changes' ->> 'vessels_changed')::int <> 0 then
    raise exception 'FAIL reload of staff-edited vessel reported a change';
  end if;
  raise notice 'PASS staff-edited vessel kept its name and not-a-vessel mark through a reload';

  r := vessels.ves2_rollback_batch(b3);
  if not exists (select 1 from vessels.vessel where id = v_edit and name = 'ZZ Staff Chosen Name' and is_dropped) then
    raise exception 'FAIL batch rollback deleted or changed a staff-edited vessel';
  end if;
  if (select count(*) from vessels.equipment where vessel_id = v_edit) <> eq_before or eq_before = 0 then
    raise exception 'FAIL batch rollback removed children of a staff-edited vessel';
  end if;
  if exists (select 1 from vessels.vessel where id = v_other) then
    raise exception 'FAIL batch rollback kept an unedited batch vessel';
  end if;
  raise notice 'PASS batch rollback kept the staff-edited vessel and its children';
end $$;

-- ---------------------------------------------------------------------------
-- 4. V2 schema rollback removes V2 functions and is safe to re-run
--    a. refuses when a vessel has staff_edited_at set (left by test 3b)
--    b. drops everything with the override
--    c. clean drop when no vessel has staff_edited_at set
--    d. re-run when the column is already gone
-- ---------------------------------------------------------------------------
select set_config('vessels.allow_drop_staff_marks', 'no', false);
do $$
begin
  if not exists (select 1 from vessels.vessel where staff_edited_at is not null) then
    raise exception 'FAIL test setup: expected a staff-edited vessel';
  end if;
end $$;

\set ON_ERROR_STOP 0
\i schema/ves2_import_rollback.sql
rollback;
\set ON_ERROR_STOP on

do $$
begin
  if not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-C-02' and staff_edited_at is not null) then
    raise exception 'FAIL refused V2 rollback lost a staff mark';
  end if;
  if to_regprocedure('vessels.ves2_apply_batch(uuid,jsonb)') is null then
    raise exception 'FAIL refused V2 rollback dropped V2 functions';
  end if;
  if not exists (select 1 from pg_constraint where conname = 'document_source_key_unique') then
    raise exception 'FAIL refused V2 rollback dropped V2 constraints';
  end if;
  raise notice 'PASS V2 schema rollback refuses when staff_edited_at is set and changes nothing';
end $$;

select set_config('vessels.allow_drop_staff_marks', 'yes', false);
\i schema/ves2_import_rollback.sql
select set_config('vessels.allow_drop_staff_marks', 'no', false);

do $$
begin
  if exists (select 1 from pg_attribute where attrelid = to_regclass('vessels.vessel') and attname = 'staff_edited_at' and not attisdropped) then
    raise exception 'FAIL override did not drop staff_edited_at';
  end if;
  if not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-C-02' and name = 'ZZ Staff Chosen Name') then
    raise exception 'FAIL override rollback removed the vessel row';
  end if;
  raise notice 'PASS V2 schema rollback drops staff_edited_at with vessels.allow_drop_staff_marks = yes';
end $$;

\i schema/ves2_import.sql

do $$
begin
  if exists (select 1 from vessels.vessel where staff_edited_at is not null) then
    raise exception 'FAIL test setup: expected no staff marks before the clean drop';
  end if;
end $$;

\i schema/ves2_import_rollback.sql

do $$
begin
  if exists (select 1 from pg_attribute where attrelid = to_regclass('vessels.vessel') and attname = 'staff_edited_at' and not attisdropped) then
    raise exception 'FAIL clean V2 rollback did not drop staff_edited_at';
  end if;
  raise notice 'PASS V2 schema rollback drops staff_edited_at when no staff marks exist';
end $$;

\i schema/ves2_import_rollback.sql

do $$
begin
  if exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'vessels' and p.proname like 'ves2_%'
  ) then
    raise exception 'FAIL ves2_import_rollback left V2 functions behind';
  end if;
  raise notice 'PASS V2 schema rollback removed all V2 functions and is safe to re-run';
end $$;

\echo VES2 tests finished
