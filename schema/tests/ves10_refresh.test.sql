-- VES10 local tests: refresh procedure, batch report, thresholds, rollback, ACLs.
-- Throwaway local Postgres only. Uses ZZ fixtures only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

\i schema/ves10_refresh_rollback.sql

-- Capture exact V9 baseline catalog snapshot and function MD5s before V10 install.
create temp table zz_v10_v9_baseline as
select
  (select md5(prosrc) from pg_proc where oid = 'public.vessel_detail(uuid)'::regprocedure) as detail_md5,
  (select md5(prosrc) from pg_proc where oid = 'public.vessel_search(text,integer)'::regprocedure) as search_md5,
  (select string_agg(c.relname, ',' order by c.relname)
     from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relkind = 'r') as vessels_tables,
  (select string_agg(p.proname || ':' || md5(p.prosrc), ',' order by p.proname, p.oid)
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'vessels') as vessels_procs,
  (select string_agg(p.proname || ':' || md5(p.prosrc), ',' order by p.proname, p.oid)
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'vessel%') as public_vessel_procs;

-- Apply V10 twice to verify idempotent migration.
\i schema/ves10_refresh.sql
\i schema/ves10_refresh.sql

-- ---------------------------------------------------------------------------
-- Test 1: ACLs, SECURITY INVOKER, pinned search_path, RLS
-- ---------------------------------------------------------------------------
do $$
declare
  v_fn record;
  v_staff uuid := '77777777-0000-4000-8000-000000000101';
  v_nonstaff uuid := '77777777-0000-4000-8000-000000000102';
  v_res jsonb;
begin
  -- Every V10 function must be SECURITY INVOKER with search_path = pg_catalog, pg_temp
  for v_fn in
    select n.nspname, p.proname, p.prosecdef, p.proconfig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and p.proname like 'ves10_%')
       or (n.nspname = 'public' and p.proname = 'vessel_refresh_report')
  loop
    if v_fn.prosecdef then
      raise exception 'FAIL %.% must be SECURITY INVOKER', v_fn.nspname, v_fn.proname;
    end if;
    if v_fn.proconfig is null or not ('search_path=pg_catalog, pg_temp' = any(v_fn.proconfig)) then
      raise exception 'FAIL %.% missing pinned search_path', v_fn.nspname, v_fn.proname;
    end if;
  end loop;

  -- public.vessel_refresh_report: authenticated only
  if not has_function_privilege('authenticated', 'public.vessel_refresh_report(uuid, integer)', 'execute')
     or has_function_privilege('anon', 'public.vessel_refresh_report(uuid, integer)', 'execute')
     or has_function_privilege('public', 'public.vessel_refresh_report(uuid, integer)', 'execute')
     or has_function_privilege('service_role', 'public.vessel_refresh_report(uuid, integer)', 'execute') then
    raise exception 'FAIL public.vessel_refresh_report ACL mismatch';
  end if;

  -- vessels.ves10_* operator functions: service_role only (not public, anon, authenticated)
  for v_fn in
    select p.oid, p.proname
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'vessels' and p.proname like 'ves10_%'
  loop
    if has_function_privilege('public', v_fn.oid, 'execute')
       or has_function_privilege('anon', v_fn.oid, 'execute')
       or has_function_privilege('authenticated', v_fn.oid, 'execute')
       or not has_function_privilege('service_role', v_fn.oid, 'execute') then
      raise exception 'FAIL vessels.% ACL mismatch', v_fn.proname;
    end if;
  end loop;

  -- Table privileges
  if has_table_privilege('anon', 'vessels.refresh_report', 'select')
     or not has_table_privilege('authenticated', 'vessels.refresh_report', 'select')
     or has_table_privilege('authenticated', 'vessels.refresh_report', 'insert')
     or has_table_privilege('authenticated', 'vessels.refresh_report', 'update')
     or has_table_privilege('authenticated', 'vessels.refresh_report', 'delete') then
    raise exception 'FAIL vessels.refresh_report table grants';
  end if;

  if has_table_privilege('anon', 'vessels.refresh_snapshot', 'select')
     or has_table_privilege('authenticated', 'vessels.refresh_snapshot', 'select')
     or has_table_privilege('anon', 'vessels.refresh_snapshot_row', 'select')
     or has_table_privilege('authenticated', 'vessels.refresh_snapshot_row', 'select') then
    raise exception 'FAIL snapshot tables must not be readable by anon or authenticated';
  end if;

  -- Seed staff and non-staff users
  insert into auth.users (id, email) values
    (v_staff, 'zz-v10-staff@example.test'),
    (v_nonstaff, 'zz-v10-nonstaff@example.test')
  on conflict (id) do nothing;
  insert into public.profiles (id, full_name, email)
  values (v_staff, 'ZZ V10 Staff', 'zz-v10-staff@example.test')
  on conflict (id) do nothing;

  raise notice 'PASS Test 1: ACLs, SECURITY INVOKER, search_path, and table grants';
end $$;

-- ---------------------------------------------------------------------------
-- Test 2: Initial batch apply + staff rows + idempotent re-apply (same & new batch_id)
-- ---------------------------------------------------------------------------
do $$
declare
  b1 uuid := 'aaaaaaaa-0000-4000-8000-000000000001';
  b1_dup uuid := 'aaaaaaaa-0000-4000-8000-000000000002';
  v_res jsonb;
  v_res_same jsonb;
  v_res_dup jsonb;
  v_ck1 text;
  v_ck2 text;
  v_ck3 text;
  v_v01 uuid;
  v_v02 uuid;
  v_vstaff uuid;
  v_outlook_id uuid;
  v_saved_id uuid;
begin
  -- Stage batch 1: 12 vessels so 2 missing later is ~16.7% (exceeds 10%) and 1 missing is ~8.3% (passes 10%)
  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b1, 'ZZ V10 Batch 1', '{"vessels_summary":"sha-b1"}'::jsonb, 'staged');

  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard, aliases, contacts)
  values
    (b1,  1, 'ZZ-V-01',    'ZZ Alpha One',    'vessel', 'H101', 'ZZ Yard A', 'ZZ Alpha', 'ZZ Captain'),
    (b1,  2, 'ZZ-V-02',    'ZZ Bravo Two',    'vessel', 'H102', 'ZZ Yard A', 'ZZ Bravo', ''),
    (b1,  3, 'ZZ-V-OLD',   'ZZ Old Redirect', 'vessel', 'H103', 'ZZ Yard B', '', ''),
    (b1,  4, 'ZZ-V-GONE',  'ZZ Going Missing','vessel', 'H104', 'ZZ Yard B', '', ''),
    (b1,  5, 'ZZ-V-STAFF', 'ZZ Staff Boat',   'vessel', 'H105', 'ZZ Yard C', '', ''),
    (b1,  6, 'ZZ-V-06',    'ZZ Foxtrot Six',  'vessel', 'H106', 'ZZ Yard C', '', ''),
    (b1,  7, 'ZZ-V-07',    'ZZ Golf Seven',   'vessel', 'H107', 'ZZ Yard C', '', ''),
    (b1,  8, 'ZZ-V-08',    'ZZ Hotel Eight',  'vessel', 'H108', 'ZZ Yard C', '', ''),
    (b1,  9, 'ZZ-V-09',    'ZZ India Nine',   'vessel', 'H109', 'ZZ Yard C', '', ''),
    (b1, 10, 'ZZ-V-10',    'ZZ Juliet Ten',   'vessel', 'H110', 'ZZ Yard C', '', ''),
    (b1, 11, 'ZZ-V-11',    'ZZ Kilo Eleven',  'vessel', 'H111', 'ZZ Yard C', '', ''),
    (b1, 12, 'ZZ-V-12',    'ZZ Lima Twelve',  'vessel', 'H112', 'ZZ Yard C', '', '');

  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, source_doc, source)
  values
    (b1, 1, 'vessel_equipment', 'ZZ-V-01', 'ZZ Brand', 'ZZ-PART-100', 'ZZ Library/Quotes/ZZ-Q1.pdf', 'SharePoint');

  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company, outlook_query)
  values
    (b1, 1, 'ZZ-V-01', 'ZZ Saved Mail', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-M1.msg', 'ZZ Box', 'ZZ Co', ''),
    (b1, 2, 'ZZ-V-01', 'ZZ Outlook Only', '2026-06-03', '2026-06-04', '', 'ZZ Box', 'ZZ Co', 'subject:"ZZ Outlook Only"');

  insert into vessels.stg_possible_duplicates (batch_id, row_no, vessel_id_a, vessel_id_b, reason)
  values (b1, 1, 'ZZ-V-01', 'ZZ-V-02', 'ZZ similar name');

  v_res := vessels.ves10_run_refresh(b1);
  if not (v_res ->> 'passed')::boolean or (v_res ->> 'status') <> 'applied' then
    raise exception 'FAIL batch 1 apply failed: %', v_res;
  end if;
  if (v_res -> 'counts' ->> 'vessels_added')::integer <> 12 then
    raise exception 'FAIL batch 1 expected 12 added, got %', v_res -> 'counts';
  end if;

  -- Add staff-owned rows that MUST survive every future refresh and rollback
  select id into v_v01 from vessels.vessel where vessel_key = 'ZZ-V-01';
  select id into v_v02 from vessels.vessel where vessel_key = 'ZZ-V-02';
  select id into v_vstaff from vessels.vessel where vessel_key = 'ZZ-V-STAFF';

  update vessels.vessel
     set name = 'ZZ Staff Custom Name',
         staff_edited_at = now()
   where id = v_vstaff;

  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, origin)
  values (v_v01, 'ZZ Staff Nickname', 'zz staff nickname', 'staff', 'staff');

  insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, source_kind, origin)
  values (v_v01, 'quote', 'ZZ-STAFF-Q99', 'ZZSTAFFQ99', 'app', 'staff');

  update vessels.possible_duplicate
     set decision = 'keep_separate'
   where vessel_id_a = least(v_v01, v_v02) and vessel_id_b = greatest(v_v01, v_v02);

  select id into v_outlook_id from vessels.document where doc_kind = 'outlook_only' and title = 'ZZ Outlook Only';
  select id into v_saved_id from vessels.document where doc_kind = 'email' and path = 'ZZ Library/Mail/ZZ-M1.msg';
  update vessels.document set saved_document_id = v_saved_id where id = v_outlook_id;

  v_ck1 := vessels.ves10_state_checksum();

  -- Re-apply SAME batch_id -> must be immediate no-op
  v_res_same := vessels.ves10_run_refresh(b1);
  v_ck2 := vessels.ves10_state_checksum();
  if not (v_res_same ->> 'already_applied')::boolean
     or (v_res_same ->> 'changes_made')::boolean
     or v_ck2 <> v_ck1 then
    raise exception 'FAIL re-applying same batch_id changed state: %', v_res_same;
  end if;

  -- Re-apply IDENTICAL data under a NEW batch_id -> must also be a zero-change no-op
  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b1_dup, 'ZZ V10 Batch 1 Duplicate', '{"vessels_summary":"sha-b1"}'::jsonb, 'staged');

  insert into vessels.stg_vessels_summary
  select b1_dup, row_no, vessel_id, vessel_name, level, hull_no, class_type, builder_shipyard,
         last_contact, last_contact_basis, confidence, doc_backed, first_seen,
         documents_with_contents, drawing_files, email_threads, raw_names, aliases,
         former_names, merged_from_keys, counterpart_organization, contacts, level_note, shared_doc_rows
  from vessels.stg_vessels_summary where batch_id = b1;

  insert into vessels.stg_equipment
  select b1_dup, row_no, source_file, vessel_id, brand_manufacturer, product_family, equipment_family,
         brand_confidence, classification_signal, record_type, model_or_part_no, qty, doc_date, doc_type,
         evidence, confidence, shared_document_vessels, source_doc, source,
         classification_basis, counterpart_organization, raw_vessel_string, original_vessel_key
  from vessels.stg_equipment where batch_id = b1;

  insert into vessels.stg_emails
  select b1_dup, row_no, vessel_id, subject, first_date, last_date, saved_file_path,
         mailbox, sender_company, summary, outlook_query, messages_in_thread
  from vessels.stg_emails where batch_id = b1;

  insert into vessels.stg_possible_duplicates
  select b1_dup, row_no, vessel_id_a, vessel_id_b, reason, confidence, decision
  from vessels.stg_possible_duplicates where batch_id = b1;

  v_res_dup := vessels.ves10_run_refresh(b1_dup);
  v_ck3 := vessels.ves10_state_checksum();
  if not (v_res_dup ->> 'passed')::boolean
     or (v_res_dup ->> 'changes_made')::boolean
     or (v_res_dup -> 'counts' ->> 'vessels_added')::integer <> 0
     or (v_res_dup -> 'counts' ->> 'vessels_updated')::integer <> 0
     or (v_res_dup -> 'counts' ->> 'vessels_redirected')::integer <> 0
     or (v_res_dup -> 'counts' ->> 'vessels_inactivated')::integer <> 0
     or v_ck3 <> v_ck1 then
    raise exception 'FAIL identical new batch changed state: % (ck1=% ck3=%)', v_res_dup, v_ck1, v_ck3;
  end if;

  raise notice 'PASS Test 2: initial apply, staff rows seeded, and no-op re-apply proven by checksum';
end $$;

-- ---------------------------------------------------------------------------
-- Test 3: Dry-run, then new batch with add + update + redirect + inactivate + staff survival
-- ---------------------------------------------------------------------------
do $$
declare
  b2 uuid := 'aaaaaaaa-0000-4000-8000-000000000003';
  v_ck_before text;
  v_dry jsonb;
  v_res jsonb;
  v_v01 uuid;
  v_old record;
  v_gone record;
  v_staff_name text;
begin
  v_ck_before := vessels.ves10_state_checksum();

  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b2, 'ZZ V10 Batch 2', '{"vessels_summary":"sha-b2"}'::jsonb, 'staged');

  -- Batch 2:
  --   ZZ-V-01 updated (name + hull)
  --   ZZ-V-OLD missing, redirected via cleanup_log -> ZZ-V-01
  --   ZZ-V-GONE missing, no cleanup_log -> inactivated
  --   ZZ-V-STAFF present with different name -> staff_edited_at protects it!
  --   ZZ-V-ADD newly added
  --   ZZ-V-02, ZZ-V-06..12 unchanged
  -- Missing = 2 of 11 non-staff active = 0.181818 -> pass max_missing_fraction = 0.25 here
  -- (threshold rejection is tested in Test 5!)
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard)
  values
    (b2,  1, 'ZZ-V-01',    'ZZ Alpha Updated', 'vessel', 'H101-REV', 'ZZ Yard A'),
    (b2,  2, 'ZZ-V-02',    'ZZ Bravo Two',     'vessel', 'H102',     'ZZ Yard A'),
    (b2,  3, 'ZZ-V-STAFF', 'ZZ Attempt Overwrite', 'vessel', 'H999', 'ZZ Yard X'),
    (b2,  4, 'ZZ-V-06',    'ZZ Foxtrot Six',   'vessel', 'H106',     'ZZ Yard C'),
    (b2,  5, 'ZZ-V-07',    'ZZ Golf Seven',    'vessel', 'H107',     'ZZ Yard C'),
    (b2,  6, 'ZZ-V-08',    'ZZ Hotel Eight',   'vessel', 'H108',     'ZZ Yard C'),
    (b2,  7, 'ZZ-V-09',    'ZZ India Nine',    'vessel', 'H109',     'ZZ Yard C'),
    (b2,  8, 'ZZ-V-10',    'ZZ Juliet Ten',    'vessel', 'H110',     'ZZ Yard C'),
    (b2,  9, 'ZZ-V-11',    'ZZ Kilo Eleven',   'vessel', 'H111',     'ZZ Yard C'),
    (b2, 10, 'ZZ-V-12',    'ZZ Lima Twelve',   'vessel', 'H112',     'ZZ Yard C'),
    (b2, 11, 'ZZ-V-ADD',   'ZZ Added Vessel',  'vessel', 'H200',     'ZZ Yard D');

  insert into vessels.stg_cleanup_log (batch_id, row_no, source_id, target_id, action)
  values (b2, 1, 'ZZ-V-OLD', 'ZZ-V-01', 'merge');

  -- Dry-run first: must validate cleanly and change nothing
  v_dry := vessels.ves10_run_refresh(b2, '{"dry_run": true, "max_missing_fraction": 0.25}'::jsonb);
  if not (v_dry ->> 'passed')::boolean
     or (v_dry ->> 'applied')::boolean
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL dry-run mutated state or failed: %', v_dry;
  end if;

  -- Real apply
  v_res := vessels.ves10_run_refresh(b2, '{"max_missing_fraction": 0.25}'::jsonb);
  if not (v_res ->> 'passed')::boolean
     or (v_res ->> 'status') <> 'applied'
     or (v_res -> 'counts' ->> 'vessels_added')::integer <> 1
     or (v_res -> 'counts' ->> 'vessels_updated')::integer <> 1
     or (v_res -> 'counts' ->> 'vessels_redirected')::integer <> 1
     or (v_res -> 'counts' ->> 'vessels_inactivated')::integer <> 1
     or (v_res -> 'counts' ->> 'vessels_rejected')::integer <> 0 then
    raise exception 'FAIL batch 2 counts unexpected: %', v_res -> 'counts';
  end if;

  select id into v_v01 from vessels.vessel where vessel_key = 'ZZ-V-01';
  select * into v_old from vessels.vessel where vessel_key = 'ZZ-V-OLD';
  select * into v_gone from vessels.vessel where vessel_key = 'ZZ-V-GONE';

  if v_old.id is null or v_old.is_active or v_old.merged_into is distinct from v_v01 then
    raise exception 'FAIL ZZ-V-OLD not redirected properly: is_active=% merged_into=%', v_old.is_active, v_old.merged_into;
  end if;
  if not exists (select 1 from vessels.vessel_key_redirect where old_key = 'ZZ-V-OLD' and vessel_id = v_v01) then
    raise exception 'FAIL vessel_key_redirect missing for ZZ-V-OLD';
  end if;
  if v_gone.id is null or v_gone.is_active or v_gone.merged_into is not null then
    raise exception 'FAIL ZZ-V-GONE not inactivated properly: is_active=% merged_into=%', v_gone.is_active, v_gone.merged_into;
  end if;

  -- Verify ALL staff-owned rows survived untouched
  select name into v_staff_name from vessels.vessel where vessel_key = 'ZZ-V-STAFF';
  if v_staff_name <> 'ZZ Staff Custom Name' then
    raise exception 'FAIL staff-edited vessel overwritten: %', v_staff_name;
  end if;
  if not exists (select 1 from vessels.vessel_alias where vessel_id = v_v01 and origin = 'staff' and alias = 'ZZ Staff Nickname') then
    raise exception 'FAIL staff alias lost';
  end if;
  if not exists (select 1 from vessels.vessel_ref where vessel_id = v_v01 and origin = 'staff' and ref_value = 'ZZ-STAFF-Q99') then
    raise exception 'FAIL staff ref lost';
  end if;
  if not exists (select 1 from vessels.possible_duplicate where decision = 'keep_separate') then
    raise exception 'FAIL staff duplicate decision lost';
  end if;
  if not exists (select 1 from vessels.document where doc_kind = 'outlook_only' and saved_document_id is not null) then
    raise exception 'FAIL staff saved_document_id lost';
  end if;

  -- Verify missing_vessels list in report has both ZZ-V-GONE and ZZ-V-OLD
  if jsonb_array_length(v_res -> 'missing_vessels') <> 2 then
    raise exception 'FAIL missing_vessels length expected 2, got %', v_res -> 'missing_vessels';
  end if;

  raise notice 'PASS Test 3: batch 2 add/update/redirect/inactivate + all staff rows preserved';
end $$;

-- ---------------------------------------------------------------------------
-- Test 4: One-step rollback restores batch 1 exactly (checksum match + staff rows kept)
-- ---------------------------------------------------------------------------
do $$
declare
  b2 uuid := 'aaaaaaaa-0000-4000-8000-000000000003';
  v_rb jsonb;
  v_v01_name text;
begin
  v_rb := vessels.ves10_rollback_refresh(b2);
  if not (v_rb ->> 'checksum_matched')::boolean then
    raise exception 'FAIL rollback checksum mismatch: %', v_rb;
  end if;
  select name into v_v01_name from vessels.vessel where vessel_key = 'ZZ-V-01';
  if v_v01_name <> 'ZZ Alpha One' then
    raise exception 'FAIL ZZ-V-01 not restored to Alpha One, got %', v_v01_name;
  end if;
  if exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-ADD') then
    raise exception 'FAIL ZZ-V-ADD not removed on rollback';
  end if;
  if not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-OLD' and is_active = true and merged_into is null) then
    raise exception 'FAIL ZZ-V-OLD not restored to active';
  end if;
  if not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-GONE' and is_active = true) then
    raise exception 'FAIL ZZ-V-GONE not restored to active';
  end if;
  -- Staff rows still intact after rollback
  if (select name from vessels.vessel where vessel_key = 'ZZ-V-STAFF') <> 'ZZ Staff Custom Name'
     or not exists (select 1 from vessels.vessel_alias where origin = 'staff' and alias = 'ZZ Staff Nickname')
     or not exists (select 1 from vessels.vessel_ref where origin = 'staff' and ref_value = 'ZZ-STAFF-Q99')
     or not exists (select 1 from vessels.possible_duplicate where decision = 'keep_separate')
     or not exists (select 1 from vessels.document where doc_kind = 'outlook_only' and saved_document_id is not null) then
    raise exception 'FAIL staff rows damaged by rollback';
  end if;

  raise notice 'PASS Test 4: rollback restored exact previous batch checksum and kept all staff rows';
end $$;

-- ---------------------------------------------------------------------------
-- Test 5: Invalid batch rejected atomically & missing-vessel threshold stops batch
-- ---------------------------------------------------------------------------
do $$
declare
  b_bad uuid := 'aaaaaaaa-0000-4000-8000-000000000004';
  b_thr uuid := 'aaaaaaaa-0000-4000-8000-000000000005';
  b_cnt uuid := 'aaaaaaaa-0000-4000-8000-000000000006';
  v_ck_before text;
  v_res jsonb;
begin
  v_ck_before := vessels.ves10_state_checksum();

  -- 5a: Invalid batch (duplicate vessel_id in stg_vessels_summary)
  insert into vessels.import_batch (id, source_label, status)
  values (b_bad, 'ZZ V10 Invalid Batch', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
  values
    (b_bad, 1, 'ZZ-V-01', 'ZZ Alpha One', 'vessel'),
    (b_bad, 2, 'ZZ-V-01', 'ZZ Duplicate', 'vessel');

  v_res := vessels.ves10_run_refresh(b_bad, '{"max_missing_fraction": 1.0}'::jsonb);
  if (v_res ->> 'passed')::boolean
     or (v_res ->> 'status') <> 'rejected'
     or (v_res ->> 'applied')::boolean
     or jsonb_array_length(v_res -> 'validation_failures') = 0
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL invalid batch not rejected cleanly: %', v_res;
  end if;
  if (select status from vessels.import_batch where id = b_bad) <> 'rejected'
     or (select status from vessels.refresh_report where batch_id = b_bad) <> 'rejected' then
    raise exception 'FAIL rejection not recorded in import_batch / refresh_report';
  end if;

  -- 5b: Threshold failure (missing_vessel_fraction_exceeded under default 0.10)
  -- Only staging 9 of 11 non-staff active vessels -> 2/11 = 18.2% > 10%
  insert into vessels.import_batch (id, source_label, status)
  values (b_thr, 'ZZ V10 Threshold Batch', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
  values
    (b_thr, 1, 'ZZ-V-01', 'ZZ Alpha One', 'vessel'),
    (b_thr, 2, 'ZZ-V-02', 'ZZ Bravo Two', 'vessel'),
    (b_thr, 3, 'ZZ-V-STAFF', 'ZZ Staff Boat', 'vessel'),
    (b_thr, 4, 'ZZ-V-06', 'ZZ Foxtrot Six', 'vessel'),
    (b_thr, 5, 'ZZ-V-07', 'ZZ Golf Seven', 'vessel'),
    (b_thr, 6, 'ZZ-V-08', 'ZZ Hotel Eight', 'vessel'),
    (b_thr, 7, 'ZZ-V-09', 'ZZ India Nine', 'vessel'),
    (b_thr, 8, 'ZZ-V-10', 'ZZ Juliet Ten', 'vessel'),
    (b_thr, 9, 'ZZ-V-11', 'ZZ Kilo Eleven', 'vessel'),
    (b_thr, 10, 'ZZ-V-12', 'ZZ Lima Twelve', 'vessel');

  v_res := vessels.ves10_run_refresh(b_thr);
  if (v_res ->> 'passed')::boolean
     or (v_res ->> 'status') <> 'rejected'
     or position('missing_vessel_fraction_exceeded' in (v_res -> 'validation_failures')::text) = 0
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL missing_vessel_fraction_exceeded not enforced: %', v_res;
  end if;

  -- 5c: max_missing_count threshold failure (missing 2 > max_missing_count 1 even when fraction allowed)
  insert into vessels.import_batch (id, source_label, status)
  values (b_cnt, 'ZZ V10 Max Count Batch', 'staged');
  insert into vessels.stg_vessels_summary
  select b_cnt, row_no, vessel_id, vessel_name, level, hull_no, class_type, builder_shipyard,
         last_contact, last_contact_basis, confidence, doc_backed, first_seen,
         documents_with_contents, drawing_files, email_threads, raw_names, aliases,
         former_names, merged_from_keys, counterpart_organization, contacts, level_note, shared_doc_rows
  from vessels.stg_vessels_summary where batch_id = b_thr;

  v_res := vessels.ves10_run_refresh(b_cnt, '{"max_missing_fraction": 0.50, "max_missing_count": 1}'::jsonb);
  if (v_res ->> 'passed')::boolean
     or position('missing_vessel_count_exceeded' in (v_res -> 'validation_failures')::text) = 0
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL missing_vessel_count_exceeded not enforced: %', v_res;
  end if;

  raise notice 'PASS Test 5: invalid batch and threshold failures rejected atomically with reasons recorded';
end $$;

-- ---------------------------------------------------------------------------
-- Test 6: Staff vs non-staff RPC execution (public.vessel_refresh_report)
-- ---------------------------------------------------------------------------
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000102', true);
do $$
declare
  v_rep jsonb;
  v_cnt integer;
begin
  v_rep := public.vessel_refresh_report();
  if v_rep is not null then
    raise exception 'FAIL non-staff received report: %', v_rep;
  end if;
  select count(*) into v_cnt from vessels.refresh_report;
  if v_cnt <> 0 then
    raise exception 'FAIL non-staff saw % rows in vessels.refresh_report', v_cnt;
  end if;
  raise notice 'PASS Test 6a: non-staff authenticated receives NULL and 0 RLS rows';
end $$;

select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000101', true);
do $$
declare
  v_rep jsonb;
begin
  v_rep := public.vessel_refresh_report();
  if v_rep is null or (v_rep -> 'latest') is null or jsonb_array_length(v_rep -> 'recent') < 3 then
    raise exception 'FAIL staff did not receive reports: %', v_rep;
  end if;
  raise notice 'PASS Test 6b: staff authenticated receives batch reports via public.vessel_refresh_report';
end $$;
commit;

-- ---------------------------------------------------------------------------
-- Test 7: Migration rollback restores exact V9 catalog snapshot & function MD5s
-- ---------------------------------------------------------------------------
\i schema/ves10_refresh_rollback.sql
\i schema/ves10_refresh_rollback.sql

do $$
declare
  v_base record;
  v_now record;
begin
  select * into v_base from zz_v10_v9_baseline;
  select
    (select md5(prosrc) from pg_proc where oid = 'public.vessel_detail(uuid)'::regprocedure) as detail_md5,
    (select md5(prosrc) from pg_proc where oid = 'public.vessel_search(text,integer)'::regprocedure) as search_md5,
    (select string_agg(c.relname, ',' order by c.relname)
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'vessels' and c.relkind = 'r') as vessels_tables,
    (select string_agg(p.proname || ':' || md5(p.prosrc), ',' order by p.proname, p.oid)
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'vessels') as vessels_procs,
    (select string_agg(p.proname || ':' || md5(p.prosrc), ',' order by p.proname, p.oid)
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname like 'vessel%') as public_vessel_procs
  into v_now;

  if v_now.detail_md5 is distinct from v_base.detail_md5
     or v_now.search_md5 is distinct from v_base.search_md5
     or v_now.vessels_tables is distinct from v_base.vessels_tables
     or v_now.vessels_procs is distinct from v_base.vessels_procs
     or v_now.public_vessel_procs is distinct from v_base.public_vessel_procs then
    raise exception 'FAIL V10 rollback did not restore exact V9 snapshot';
  end if;
  raise notice 'PASS Test 7: V10 migration rollback is idempotent and restores exact V9 catalog snapshot';
end $$;
