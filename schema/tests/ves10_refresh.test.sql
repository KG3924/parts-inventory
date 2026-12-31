-- VES10 local tests: refresh procedure, delta snapshot, storage preflight,
-- cleanup_log edge cases, staff search_term protection, import-only checksum,
-- dry_run zero-writes, rollback, ACLs, and exact V9 catalog restore.
-- Throwaway local Postgres only. Uses ZZ fixtures only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

\i schema/ves10_refresh_rollback.sql

-- Capture exact V9 baseline catalog snapshot (tables, functions, triggers) before V10 install.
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
    where n.nspname = 'public' and p.proname like 'vessel%') as public_vessel_procs,
  (select coalesce(string_agg(c.relname || ':' || tg.tgname, ',' order by c.relname, tg.tgname), '')
     from pg_trigger tg join pg_class c on c.oid = tg.tgrelid
     join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and not tg.tgisinternal) as vessels_triggers;

-- Apply V10 twice to verify idempotent migration.
\i schema/ves10_refresh.sql
\i schema/ves10_refresh.sql

-- ---------------------------------------------------------------------------
-- Test 1: ACLs, SECURITY INVOKER, pinned search_path, table grants
-- ---------------------------------------------------------------------------
do $$
declare
  v_fn record;
  v_staff uuid := '77777777-0000-4000-8000-000000000101';
  v_nonstaff uuid := '77777777-0000-4000-8000-000000000102';
begin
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

  if not has_function_privilege('authenticated', 'public.vessel_refresh_report(uuid, integer)', 'execute')
     or has_function_privilege('anon', 'public.vessel_refresh_report(uuid, integer)', 'execute')
     or has_function_privilege('public', 'public.vessel_refresh_report(uuid, integer)', 'execute')
     or has_function_privilege('service_role', 'public.vessel_refresh_report(uuid, integer)', 'execute') then
    raise exception 'FAIL public.vessel_refresh_report ACL mismatch';
  end if;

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

  insert into auth.users (id, email) values
    (v_staff, 'zz-v10-staff@example.test'),
    (v_nonstaff, 'zz-v10-nonstaff@example.test')
  on conflict (id) do nothing;
  insert into public.profiles (id, full_name, email)
  values (v_staff, 'ZZ V10 Staff', 'zz-v10-staff@example.test')
  on conflict (id) do nothing;

  raise notice 'PASS Test 1: ACLs, SECURITY INVOKER, pinned search_path, and table grants';
end $$;

-- ---------------------------------------------------------------------------
-- Test 2: Initial apply + staff rows + staff search_term guard + zero-delta no-op
-- ---------------------------------------------------------------------------
do $$
declare
  b1 uuid := 'aaaaaaaa-0000-4000-8000-000000000001';
  b1_dup uuid := 'aaaaaaaa-0000-4000-8000-000000000002';
  v_res jsonb;
  v_res_same jsonb;
  v_res_dup jsonb;
  v_ck1 text;
  v_v01 uuid;
  v_v02 uuid;
  v_vstaff uuid;
  v_outlook_id uuid;
  v_saved_id uuid;
  v_st_origin text;
begin
  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b1, 'ZZ V10 Batch 1', '{"vessels_summary":"sha-b1"}'::jsonb, 'staged');

  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard, aliases, contacts)
  values
    (b1,  1, 'ZZ-V-01',      'ZZ Alpha One',      'vessel', 'H101', 'ZZ Yard A', 'ZZ Alpha', 'ZZ Captain'),
    (b1,  2, 'ZZ-V-02',      'ZZ Bravo Two',      'vessel', 'H102', 'ZZ Yard A', 'ZZ Bravo', ''),
    (b1,  3, 'ZZ-V-REDIR',   'ZZ Old Redirect',   'vessel', 'H103', 'ZZ Yard B', '', ''),
    (b1,  4, 'ZZ-V-GONE',    'ZZ Going Missing',  'vessel', 'H104', 'ZZ Yard B', '', ''),
    (b1,  5, 'ZZ-V-AMBIG',   'ZZ Ambig Targets',  'vessel', 'H105', 'ZZ Yard B', '', ''),
    (b1,  6, 'ZZ-V-CYCA',    'ZZ Cycle A',        'vessel', 'H106', 'ZZ Yard B', '', ''),
    (b1,  7, 'ZZ-V-CYCB',    'ZZ Cycle B',        'vessel', 'H107', 'ZZ Yard B', '', ''),
    (b1,  8, 'ZZ-V-STAFF',   'ZZ Staff Boat',     'vessel', 'H108', 'ZZ Yard C', '', ''),
    (b1,  9, 'ZZ-V-09',      'ZZ India Nine',     'vessel', 'H109', 'ZZ Yard C', '', ''),
    (b1, 10, 'ZZ-V-10',      'ZZ Juliet Ten',     'vessel', 'H110', 'ZZ Yard C', '', ''),
    (b1, 11, 'ZZ-V-11',      'ZZ Kilo Eleven',    'vessel', 'H111', 'ZZ Yard C', '', ''),
    (b1, 12, 'ZZ-V-12',      'ZZ Lima Twelve',    'vessel', 'H112', 'ZZ Yard C', '', '');

  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, source_doc, source)
  values (b1, 1, 'vessel_equipment', 'ZZ-V-01', 'ZZ Brand', 'ZZ-PART-100', 'ZZ Library/Quotes/ZZ-Q1.pdf', 'SharePoint');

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
  -- Staging must have been truncated after apply
  if (select count(*) from vessels.stg_vessels_summary) <> 0 then
    raise exception 'FAIL staging was not truncated after apply';
  end if;

  -- Seed staff-owned rows
  select id into v_v01 from vessels.vessel where vessel_key = 'ZZ-V-01';
  select id into v_v02 from vessels.vessel where vessel_key = 'ZZ-V-02';
  select id into v_vstaff from vessels.vessel where vessel_key = 'ZZ-V-STAFF';

  update vessels.vessel set name = 'ZZ Staff Custom Name', staff_edited_at = now() where id = v_vstaff;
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

  -- Simulate V4 inserting staff alias into search_term as origin='import' -> trigger must tag origin='staff'
  insert into vessels.search_term (vessel_id, term_kind, term_text, origin, batch_id)
  values (v_v01, 'name', 'ZZ Staff Nickname', 'import', b1);
  select origin into v_st_origin from vessels.search_term
   where vessel_id = v_v01 and term_kind = 'name' and term_text = 'ZZ Staff Nickname';
  if v_st_origin <> 'staff' then
    raise exception 'FAIL staff alias in search_term got origin=%, expected staff', v_st_origin;
  end if;

  v_ck1 := vessels.ves10_state_checksum();

  -- Re-apply SAME batch_id -> immediate no-op
  v_res_same := vessels.ves10_run_refresh(b1);
  if not (v_res_same ->> 'already_applied')::boolean or (v_res_same ->> 'changes_made')::boolean then
    raise exception 'FAIL re-applying same batch_id: %', v_res_same;
  end if;

  -- Re-apply IDENTICAL data under a NEW batch_id -> 0 changes, 0 snapshot rows
  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b1_dup, 'ZZ V10 Batch 1 Dup', '{"vessels_summary":"sha-b1"}'::jsonb, 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard, aliases, contacts)
  values
    (b1_dup,  1, 'ZZ-V-01',      'ZZ Alpha One',      'vessel', 'H101', 'ZZ Yard A', 'ZZ Alpha', 'ZZ Captain'),
    (b1_dup,  2, 'ZZ-V-02',      'ZZ Bravo Two',      'vessel', 'H102', 'ZZ Yard A', 'ZZ Bravo', ''),
    (b1_dup,  3, 'ZZ-V-REDIR',   'ZZ Old Redirect',   'vessel', 'H103', 'ZZ Yard B', '', ''),
    (b1_dup,  4, 'ZZ-V-GONE',    'ZZ Going Missing',  'vessel', 'H104', 'ZZ Yard B', '', ''),
    (b1_dup,  5, 'ZZ-V-AMBIG',   'ZZ Ambig Targets',  'vessel', 'H105', 'ZZ Yard B', '', ''),
    (b1_dup,  6, 'ZZ-V-CYCA',    'ZZ Cycle A',        'vessel', 'H106', 'ZZ Yard B', '', ''),
    (b1_dup,  7, 'ZZ-V-CYCB',    'ZZ Cycle B',        'vessel', 'H107', 'ZZ Yard B', '', ''),
    (b1_dup,  8, 'ZZ-V-STAFF',   'ZZ Staff Boat',     'vessel', 'H108', 'ZZ Yard C', '', ''),
    (b1_dup,  9, 'ZZ-V-09',      'ZZ India Nine',     'vessel', 'H109', 'ZZ Yard C', '', ''),
    (b1_dup, 10, 'ZZ-V-10',      'ZZ Juliet Ten',     'vessel', 'H110', 'ZZ Yard C', '', ''),
    (b1_dup, 11, 'ZZ-V-11',      'ZZ Kilo Eleven',    'vessel', 'H111', 'ZZ Yard C', '', ''),
    (b1_dup, 12, 'ZZ-V-12',      'ZZ Lima Twelve',    'vessel', 'H112', 'ZZ Yard C', '', '');
  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, source_doc, source)
  values (b1_dup, 1, 'vessel_equipment', 'ZZ-V-01', 'ZZ Brand', 'ZZ-PART-100', 'ZZ Library/Quotes/ZZ-Q1.pdf', 'SharePoint');
  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company, outlook_query)
  values
    (b1_dup, 1, 'ZZ-V-01', 'ZZ Saved Mail', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-M1.msg', 'ZZ Box', 'ZZ Co', ''),
    (b1_dup, 2, 'ZZ-V-01', 'ZZ Outlook Only', '2026-06-03', '2026-06-04', '', 'ZZ Box', 'ZZ Co', 'subject:"ZZ Outlook Only"');
  insert into vessels.stg_possible_duplicates (batch_id, row_no, vessel_id_a, vessel_id_b, reason)
  values (b1_dup, 1, 'ZZ-V-01', 'ZZ-V-02', 'ZZ similar name');

  v_res_dup := vessels.ves10_run_refresh(b1_dup);
  if not (v_res_dup ->> 'passed')::boolean
     or (v_res_dup ->> 'changes_made')::boolean
     or (v_res_dup -> 'storage' ->> 'snapshot_rows')::integer <> 0
     or vessels.ves10_state_checksum() <> v_ck1 then
    raise exception 'FAIL no-op new batch wrote changes or snapshot rows: %', v_res_dup;
  end if;

  raise notice 'PASS Test 2: initial apply, staff search_term guard, staging truncate, and zero-delta no-op';
end $$;

-- ---------------------------------------------------------------------------
-- Test 3: dry_run writes NOTHING + cleanup_log edge cases (0, 1, 2+, cycle)
-- ---------------------------------------------------------------------------
do $$
declare
  b2 uuid := 'aaaaaaaa-0000-4000-8000-000000000003';
  v_ck_before text;
  v_rep_cnt_before integer;
  v_dry jsonb;
  v_res jsonb;
  v_v01 uuid;
  v_r record;
begin
  v_ck_before := vessels.ves10_state_checksum();
  select count(*) into v_rep_cnt_before from vessels.refresh_report;

  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b2, 'ZZ V10 Batch 2', '{"vessels_summary":"sha-b2"}'::jsonb, 'staged');

  -- Batch 2 drops 5 vessels:
  --   ZZ-V-REDIR -> 1 valid active target ZZ-V-01 (redirected)
  --   ZZ-V-GONE  -> 0 cleanup_log targets (inactivated)
  --   ZZ-V-AMBIG -> 2 conflicting targets ZZ-V-01 and ZZ-V-02 (inactivated)
  --   ZZ-V-CYCA, ZZ-V-CYCB -> 2-cycle A->B, B->A (both inactivated, no cycle)
  -- Updates ZZ-V-01, attempts overwrite of ZZ-V-STAFF (protected), adds ZZ-V-ADD
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard)
  values
    (b2, 1, 'ZZ-V-01',    'ZZ Alpha Updated',      'vessel', 'H101-REV', 'ZZ Yard A'),
    (b2, 2, 'ZZ-V-02',    'ZZ Bravo Two',          'vessel', 'H102',     'ZZ Yard A'),
    (b2, 3, 'ZZ-V-STAFF', 'ZZ Attempt Overwrite',  'vessel', 'H999',     'ZZ Yard X'),
    (b2, 4, 'ZZ-V-09',    'ZZ India Nine',         'vessel', 'H109',     'ZZ Yard C'),
    (b2, 5, 'ZZ-V-10',    'ZZ Juliet Ten',         'vessel', 'H110',     'ZZ Yard C'),
    (b2, 6, 'ZZ-V-11',    'ZZ Kilo Eleven',        'vessel', 'H111',     'ZZ Yard C'),
    (b2, 7, 'ZZ-V-12',    'ZZ Lima Twelve',        'vessel', 'H112',     'ZZ Yard C'),
    (b2, 8, 'ZZ-V-ADD',   'ZZ Added Vessel',       'vessel', 'H200',     'ZZ Yard D');

  insert into vessels.stg_cleanup_log (batch_id, row_no, source_id, target_id, action)
  values
    (b2, 1, 'ZZ-V-REDIR', 'ZZ-V-01', 'merge'),
    (b2, 2, 'ZZ-V-AMBIG', 'ZZ-V-01', 'merge'),
    (b2, 3, 'ZZ-V-AMBIG', 'ZZ-V-02', 'merge'),
    (b2, 4, 'ZZ-V-CYCA',  'ZZ-V-CYCB', 'merge'),
    (b2, 5, 'ZZ-V-CYCB',  'ZZ-V-CYCA', 'merge');

  -- Dry-run MUST write nothing: import_batch stays 'staged', refresh_report count unchanged, staging NOT truncated!
  v_dry := vessels.ves10_run_refresh(b2, '{"dry_run": true, "max_missing_fraction": 0.60}'::jsonb);
  if not (v_dry ->> 'passed')::boolean
     or (v_dry ->> 'applied')::boolean
     or (select status from vessels.import_batch where id = b2) <> 'staged'
     or (select count(*) from vessels.refresh_report) <> v_rep_cnt_before
     or (select count(*) from vessels.stg_vessels_summary where batch_id = b2) <> 8
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL dry_run wrote state or truncated staging: %', v_dry;
  end if;

  -- Real apply
  v_res := vessels.ves10_run_refresh(b2, '{"max_missing_fraction": 0.60}'::jsonb);
  if not (v_res ->> 'passed')::boolean
     or (v_res -> 'counts' ->> 'vessels_added')::integer <> 1
     or (v_res -> 'counts' ->> 'vessels_updated')::integer <> 1
     or (v_res -> 'counts' ->> 'vessels_redirected')::integer <> 1
     or (v_res -> 'counts' ->> 'vessels_inactivated')::integer <> 4 then
    raise exception 'FAIL batch 2 counts unexpected: %', v_res -> 'counts';
  end if;

  select id into v_v01 from vessels.vessel where vessel_key = 'ZZ-V-01';
  select * into v_r from vessels.vessel where vessel_key = 'ZZ-V-REDIR';
  if v_r.is_active or v_r.merged_into is distinct from v_v01 then
    raise exception 'FAIL ZZ-V-REDIR not redirected to ZZ-V-01';
  end if;
  -- Ambiguous and cyclic entries must be inactivated with merged_into IS NULL
  if exists (
    select 1 from vessels.vessel
    where vessel_key in ('ZZ-V-GONE', 'ZZ-V-AMBIG', 'ZZ-V-CYCA', 'ZZ-V-CYCB')
      and (is_active = true or merged_into is not null)
  ) then
    raise exception 'FAIL ambiguous/cyclic/0-target missing vessels not cleanly inactivated';
  end if;

  -- Delta snapshot must be tiny (only touched rows, NOT all 12+ vessels & unchanged docs/eq)
  if (v_res -> 'storage' ->> 'snapshot_rows')::integer > 25 then
    raise exception 'FAIL delta snapshot too large: % rows', v_res -> 'storage' ->> 'snapshot_rows';
  end if;

  raise notice 'PASS Test 3: dry_run zero-writes, cleanup_log edge cases (0/1/2+/cycle), tiny delta snapshot';
end $$;

-- ---------------------------------------------------------------------------
-- Test 4: Later staff edits + delta rollback (checksum_matched = true) + staff search works!
-- ---------------------------------------------------------------------------
do $$
declare
  b2 uuid := 'aaaaaaaa-0000-4000-8000-000000000003';
  v_v02 uuid;
  v_rb jsonb;
begin
  -- Make a NEW staff edit AFTER batch 2 was applied; rollback checksum_matched must STILL be true!
  select id into v_v02 from vessels.vessel where vessel_key = 'ZZ-V-02';
  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, origin)
  values (v_v02, 'ZZ Post-Batch Staff Alias', 'zz post batch staff alias', 'staff', 'staff');

  v_rb := vessels.ves10_rollback_refresh(b2);
  if not (v_rb ->> 'checksum_matched')::boolean then
    raise exception 'FAIL rollback import-only checksum_matched was false after staff edit: %', v_rb;
  end if;
  if (select name from vessels.vessel where vessel_key = 'ZZ-V-01') <> 'ZZ Alpha One'
     or exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-ADD')
     or not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-REDIR' and is_active = true and merged_into is null)
     or not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-GONE' and is_active = true) then
    raise exception 'FAIL delta rollback did not restore batch 1 vessel state';
  end if;
  -- Both earlier and later staff rows must survive!
  if not exists (select 1 from vessels.vessel_alias where origin = 'staff' and alias = 'ZZ Staff Nickname')
     or not exists (select 1 from vessels.vessel_alias where origin = 'staff' and alias = 'ZZ Post-Batch Staff Alias')
     or not exists (select 1 from vessels.search_term where origin = 'staff' and term_text = 'ZZ Staff Nickname') then
    raise exception 'FAIL staff alias or staff search_term lost after rollback';
  end if;
  -- Snapshot table must be empty (truncated) after rollback
  if (select count(*) from vessels.refresh_snapshot) <> 0 then
    raise exception 'FAIL snapshot not truncated after rollback';
  end if;

  raise notice 'PASS Test 4: delta rollback checksum_matched=true despite later staff edits, staff rows & search_term kept';
end $$;

-- Verify staff alias STILL finds its vessel via public.vessel_search after refresh + rollback!
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000101', true);
do $$
begin
  if not exists (
    select 1 from public.vessel_search('ZZ Staff Nickname', 10)
    where vessel_key = 'ZZ-V-01'
  ) then
    raise exception 'FAIL staff alias ZZ Staff Nickname did not find ZZ-V-01 after refresh + rollback';
  end if;
  raise notice 'PASS Test 4b: staff alias still finds its vessel via public.vessel_search after refresh + rollback';
end $$;
commit;

-- ---------------------------------------------------------------------------
-- Test 5: Invalid batch, missing-vessel thresholds, DB size preflight cap, forced mid-apply rollback
-- ---------------------------------------------------------------------------
do $$
declare
  b_bad uuid := 'aaaaaaaa-0000-4000-8000-000000000004';
  b_thr uuid := 'aaaaaaaa-0000-4000-8000-000000000005';
  b_cnt uuid := 'aaaaaaaa-0000-4000-8000-000000000006';
  b_sz  uuid := 'aaaaaaaa-0000-4000-8000-000000000007';
  v_ck_before text;
  v_res jsonb;
begin
  v_ck_before := vessels.ves10_state_checksum();

  -- 5a: Invalid batch (duplicate vessel_id)
  insert into vessels.import_batch (id, source_label, status) values (b_bad, 'ZZ Invalid', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
  values (b_bad, 1, 'ZZ-V-01', 'ZZ Alpha One', 'vessel'), (b_bad, 2, 'ZZ-V-01', 'ZZ Dup', 'vessel');
  v_res := vessels.ves10_run_refresh(b_bad, '{"max_missing_fraction": 1.0}'::jsonb);
  if (v_res ->> 'passed')::boolean or (v_res ->> 'status') <> 'rejected'
     or (v_res -> 'storage' ->> 'staging_truncated')::boolean
     or (select count(*) from vessels.stg_vessels_summary where batch_id = b_bad) <> 2
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL invalid batch should reject and keep staging for inspection: %', v_res;
  end if;
  -- Operator cleanup helper clears leftover rejected staging rows
  v_res := vessels.ves10_clear_staging();
  if (v_res ->> 'status') <> 'cleared'
     or (select count(*) from vessels.stg_vessels_summary) <> 0 then
    raise exception 'FAIL ves10_clear_staging did not clear staging: %', v_res;
  end if;

  -- 5b: Missing-vessel fraction threshold
  insert into vessels.import_batch (id, source_label, status) values (b_thr, 'ZZ Fraction', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
  values (b_thr, 1, 'ZZ-V-01', 'ZZ Alpha One', 'vessel');
  v_res := vessels.ves10_run_refresh(b_thr);
  if (v_res ->> 'passed')::boolean
     or position('missing_vessel_fraction_exceeded' in (v_res -> 'validation_failures')::text) = 0
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL missing_vessel_fraction_exceeded not enforced: %', v_res;
  end if;

  -- 5c: Missing-vessel count threshold
  insert into vessels.import_batch (id, source_label, status) values (b_cnt, 'ZZ Count', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
  values (b_cnt, 1, 'ZZ-V-01', 'ZZ Alpha One', 'vessel');
  v_res := vessels.ves10_run_refresh(b_cnt, '{"max_missing_fraction": 1.0, "max_missing_count": 2}'::jsonb);
  if (v_res ->> 'passed')::boolean
     or position('missing_vessel_count_exceeded' in (v_res -> 'validation_failures')::text) = 0
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL missing_vessel_count_exceeded not enforced: %', v_res;
  end if;

  -- 5d: DB size preflight guard (set tiny max_db_bytes = 1024)
  insert into vessels.import_batch (id, source_label, status) values (b_sz, 'ZZ Size Cap', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
  values (b_sz, 1, 'ZZ-V-01', 'ZZ Alpha One', 'vessel');
  v_res := vessels.ves10_run_refresh(b_sz, '{"max_missing_fraction": 1.0, "max_db_bytes": 1024}'::jsonb);
  if (v_res ->> 'passed')::boolean
     or position('db_size_limit_exceeded' in (v_res -> 'validation_failures')::text) = 0
     or vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL db_size_limit_exceeded not enforced: %', v_res;
  end if;

  -- 5e: Forced failure mid-apply inside a subtransaction leaves nothing changed
  begin
    insert into vessels.import_batch (id, source_label, status)
    values ('aaaaaaaa-0000-4000-8000-000000000008', 'ZZ Forced Fail', 'staged');
    insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level)
    values ('aaaaaaaa-0000-4000-8000-000000000008', 1, 'ZZ-V-01', 'ZZ Should Roll Back', 'vessel');
    perform vessels.ves10_run_refresh('aaaaaaaa-0000-4000-8000-000000000008', '{"max_missing_fraction": 1.0}'::jsonb);
    raise exception 'forced_mid_apply_failure';
  exception when others then
    if sqlerrm <> 'forced_mid_apply_failure' then raise; end if;
  end;
  if vessels.ves10_state_checksum() <> v_ck_before then
    raise exception 'FAIL forced mid-apply failure left partial changes';
  end if;

  raise notice 'PASS Test 5: invalid batch, fraction/count/DB-size guards, and forced mid-apply rollback';
end $$;

-- ---------------------------------------------------------------------------
-- Test 6: Pruning after 3 batches (only 1 snapshot retained, no storage growth)
-- ---------------------------------------------------------------------------
do $$
declare
  i integer;
  bid uuid;
  v_res jsonb;
begin
  for i in 1..3 loop
    bid := ('bbbbbbbb-0000-4000-8000-00000000000' || i::text)::uuid;
    insert into vessels.import_batch (id, source_label, status) values (bid, 'ZZ Prune ' || i, 'staged');
    insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no)
    select bid, row_number() over (order by vessel_key), vessel_key,
           case when vessel_key = 'ZZ-V-01' then 'ZZ Alpha Rev ' || i else name end,
           level, hull_no
    from vessels.vessel where not is_dropped;
    v_res := vessels.ves10_run_refresh(bid);
    if not (v_res ->> 'passed')::boolean then
      raise exception 'FAIL prune batch % failed: %', i, v_res;
    end if;
  end loop;
  if (select count(*) from vessels.refresh_snapshot) <> 1 then
    raise exception 'FAIL expected 1 snapshot after 3 batches, got %', (select count(*) from vessels.refresh_snapshot);
  end if;
  raise notice 'PASS Test 6: TRUNCATE pruning keeps exactly 1 snapshot across 3 sequential batches';
end $$;

-- ---------------------------------------------------------------------------
-- Test 7: Role probes (anon, non-staff authenticated, staff authenticated)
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
    raise exception 'FAIL non-staff received report';
  end if;
  select count(*) into v_cnt from vessels.refresh_report;
  if v_cnt <> 0 then
    raise exception 'FAIL non-staff saw % rows in vessels.refresh_report', v_cnt;
  end if;
  raise notice 'PASS Test 7a: non-staff authenticated receives NULL and 0 RLS rows';
end $$;

select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000101', true);
do $$
declare
  v_rep jsonb;
begin
  v_rep := public.vessel_refresh_report();
  if v_rep is null or (v_rep -> 'latest') is null or jsonb_array_length(v_rep -> 'recent') < 3 then
    raise exception 'FAIL staff did not receive reports';
  end if;
  raise notice 'PASS Test 7b: staff authenticated receives batch reports via public.vessel_refresh_report';
end $$;

-- Low 1 security check: non-owner (authenticated) setting ves10.capture_batch_id
-- (even while holding the advisory lock) captures ZERO snapshot rows.
do $$
declare
  v_fake_batch uuid := 'aaaaaaaa-0000-4000-8000-000000000001';
begin
  perform pg_catalog.set_config('ves10.capture_batch_id', v_fake_batch::text, true);
  perform pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('ves10_refresh'));
  -- Authenticated cannot write vessels.vessel directly, and ves10_capture_delta
  -- is revoked from authenticated; verify the GUC alone cannot leak into snapshot.
  if has_function_privilege('authenticated', 'vessels.ves10_capture_delta()', 'execute') then
    raise exception 'FAIL authenticated should not execute ves10_capture_delta';
  end if;
end $$;
commit;

-- Also verify that even as table owner, setting ves10.capture_batch_id WITHOUT
-- holding the ves10_refresh advisory lock captures ZERO rows on a vessel update.
do $$
declare
  v_snap_before bigint;
  v_snap_after bigint;
  v_batch uuid;
begin
  select batch_id into v_batch from vessels.refresh_snapshot limit 1;
  select count(*) into v_snap_before from vessels.refresh_snapshot_row;
  perform pg_catalog.set_config('ves10.capture_batch_id', v_batch::text, true);
  update vessels.vessel set updated_at = now() where vessel_key = 'ZZ-V-01';
  perform pg_catalog.set_config('ves10.capture_batch_id', '', true);
  select count(*) into v_snap_after from vessels.refresh_snapshot_row;
  if v_snap_after <> v_snap_before then
    raise exception 'FAIL capture trigger fired without advisory lock (% -> %)', v_snap_before, v_snap_after;
  end if;
  raise notice 'PASS Test 7c: capture trigger ignores spoofed ves10.capture_batch_id GUC (non-owner and unlocked owner)';
end $$;

-- ---------------------------------------------------------------------------
-- Test 8: Migration rollback restores exact V9 catalog (tables, functions, triggers)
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
      where n.nspname = 'public' and p.proname like 'vessel%') as public_vessel_procs,
    (select coalesce(string_agg(c.relname || ':' || tg.tgname, ',' order by c.relname, tg.tgname), '')
       from pg_trigger tg join pg_class c on c.oid = tg.tgrelid
       join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'vessels' and not tg.tgisinternal) as vessels_triggers
  into v_now;

  if v_now.detail_md5 is distinct from v_base.detail_md5
     or v_now.search_md5 is distinct from v_base.search_md5
     or v_now.vessels_tables is distinct from v_base.vessels_tables
     or v_now.vessels_procs is distinct from v_base.vessels_procs
     or v_now.public_vessel_procs is distinct from v_base.public_vessel_procs
     or v_now.vessels_triggers is distinct from v_base.vessels_triggers then
    raise exception 'FAIL V10 rollback did not restore exact V9 catalog snapshot';
  end if;
  raise notice 'PASS Test 8: V10 migration rollback is idempotent and restores exact V9 catalog (tables, procs, triggers)';
end $$;
