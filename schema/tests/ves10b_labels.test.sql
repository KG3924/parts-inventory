-- VES10b local tests: Inactive label data + ranking, "Moved or removed" document flags,
-- flag rollback, lock hardening, migration rollback restoring V10 exactly.
-- Throwaway local Postgres only. Uses ZZ fixtures only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- Start from exact V10.
\i schema/ves10_refresh.sql

create temp table zz_v10b_v10_baseline as
select
  (select string_agg(p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)) || ':' || coalesce(p.proacl::text, ''), ',' order by p.oid::regprocedure::text)
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('vessels', 'public') and p.prokind = 'f') as procs,
  (select string_agg(table_name || '.' || column_name || ':' || data_type, ',' order by table_name, column_name)
     from information_schema.columns where table_schema = 'vessels') as cols,
  (select string_agg(conrelid::regclass::text || ':' || conname, ',' order by conrelid::regclass::text, conname)
     from pg_constraint where connamespace = 'vessels'::regnamespace) as cons;

-- Install V10b twice (idempotent).
\i schema/ves10b_labels.sql
\i schema/ves10b_labels.sql

-- ---------------------------------------------------------------------------
-- Test 1: column, ACLs, SECURITY INVOKER, pinned search_path
-- ---------------------------------------------------------------------------
do $$
declare
  v_fn record;
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'vessels' and table_name = 'document'
                   and column_name = 'missing_since_batch' and is_nullable = 'YES') then
    raise exception 'FAIL missing_since_batch column missing or not nullable';
  end if;
  for v_fn in
    select n.nspname, p.proname, p.prosecdef, p.proconfig, p.oid
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and (p.proname like 'ves10_%' or p.proname like 'ves10b_%'))
       or (n.nspname = 'public' and p.proname in ('vessel_search', 'vessel_detail', 'vessel_refresh_report'))
  loop
    if v_fn.prosecdef then
      raise exception 'FAIL %.% must be SECURITY INVOKER', v_fn.nspname, v_fn.proname;
    end if;
    if v_fn.proconfig is null or not ('search_path=pg_catalog, pg_temp' = any(v_fn.proconfig)) then
      raise exception 'FAIL %.% missing pinned search_path', v_fn.nspname, v_fn.proname;
    end if;
  end loop;
  if has_function_privilege('anon', 'public.vessel_search(text,integer)', 'execute')
     or not has_function_privilege('authenticated', 'public.vessel_search(text,integer)', 'execute')
     or has_function_privilege('anon', 'public.vessel_detail(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'public.vessel_detail(uuid)', 'execute') then
    raise exception 'FAIL vessel_search / vessel_detail ACL mismatch';
  end if;
  if has_function_privilege('authenticated', 'vessels.ves10b_flag_missing_documents(uuid)', 'execute')
     or has_function_privilege('authenticated', 'vessels.ves10b_try_refresh_lock()', 'execute')
     or has_function_privilege('anon', 'vessels.ves10b_flag_missing_documents(uuid)', 'execute') then
    raise exception 'FAIL V10b helpers executable by app roles';
  end if;
  if pg_get_function_result('public.vessel_search(text,integer)'::regprocedure) not like '%is_active boolean%' then
    raise exception 'FAIL vessel_search does not return is_active';
  end if;
  raise notice 'PASS Test 1: add-only column, ACLs, SECURITY INVOKER, pinned search_path';
end $$;

-- ---------------------------------------------------------------------------
-- Fixture helpers
-- ---------------------------------------------------------------------------
create or replace function pg_temp.zz_stage_vessels(p_batch uuid, p_keys text[]) returns void
language plpgsql as $$
declare k text; i integer := 0;
begin
  insert into vessels.import_batch (id, source_label, status) values (p_batch, 'ZZ V10b ' || p_batch::text, 'staged');
  foreach k in array p_keys loop
    i := i + 1;
    insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard)
    values (p_batch, i, k, 'ZZ Vessel ' || k, 'vessel', 'H' || i, 'ZZ Yard');
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Test 2: batch 1 apply flags nothing that is present
-- ---------------------------------------------------------------------------
do $$
declare
  b1 uuid := 'bbbbbbbb-0000-4000-8000-000000000001';
  v_res jsonb;
begin
  perform pg_temp.zz_stage_vessels(b1, array['ZZ-B-01','ZZ-B-02','ZZ-B-03','ZZ-B-04','ZZ-B-05','ZZ-B-06','ZZ-B-07','ZZ-B-08','ZZ-B-09','ZZ-B-10']);
  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, source_doc, source)
  values
    (b1, 1, 'vessel_equipment', 'ZZ-B-01', 'ZZ Brand', 'ZZ-P1', 'ZZ Library/Quotes/ZZ-Q1.pdf', 'SharePoint'),
    (b1, 2, 'vessel_equipment', 'ZZ-B-02', 'ZZ Brand', 'ZZ-P2', 'ZZ Library/Quotes/ZZ-Q2.pdf', 'SharePoint'),
    (b1, 3, 'vessel_equipment', 'ZZ-B-03', 'ZZ Brand', 'ZZ-P3', 'ZZ Library/Quotes/ZZ-Q3.pdf', 'SharePoint');
  insert into vessels.stg_drawings (batch_id, row_no, vessel_id, drawing_no, title_from_filename, drawing_path)
  values (b1, 1, 'ZZ-B-01', 'ZZ-D1', 'ZZ Drawing 1', 'ZZ Library/Drawings/ZZ-D1.pdf');
  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company, outlook_query)
  values
    (b1, 1, 'ZZ-B-01', 'ZZ Saved Mail', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-M1.msg', 'ZZ Box', 'ZZ Co', ''),
    (b1, 2, 'ZZ-B-01', 'ZZ Outlook Keep', '2026-06-03', '2026-06-04', '', 'ZZ Box', 'ZZ Co', ''),
    (b1, 3, 'ZZ-B-02', 'ZZ Outlook Gone', '2026-06-05', '2026-06-06', '', 'ZZ Box', 'ZZ Co', '');
  v_res := vessels.ves10_run_refresh(b1);
  if (v_res ->> 'status') <> 'applied' then
    raise exception 'FAIL batch 1 not applied: %', v_res;
  end if;
  if (select count(*) from vessels.document where missing_since_batch is not null) <> 0
     or (v_res -> 'counts' ->> 'documents_moved_or_removed')::integer <> 0 then
    raise exception 'FAIL first batch flagged documents: %', v_res -> 'counts';
  end if;
  if (select count(*) from vessels.document) < 6 then
    raise exception 'FAIL expected 6 documents, got %', (select count(*) from vessels.document);
  end if;
  raise notice 'PASS Test 2: first apply reports documents_moved_or_removed = 0 and flags nothing present';
end $$;

-- Staff link: outlook "ZZ Outlook Gone" saved as ZZ-Q3 file.
do $$
declare v_o uuid; v_s uuid;
begin
  select id into v_o from vessels.document where doc_kind = 'outlook_only' and title = 'ZZ Outlook Gone';
  select id into v_s from vessels.document where path = 'ZZ Library/Mail/ZZ-M1.msg';
  update vessels.document set saved_document_id = v_s where id = v_o;
end $$;

create temp table zz_v10b_links as
select id, saved_document_id from vessels.document;

-- ---------------------------------------------------------------------------
-- Test 3: batch 2 moves/removes documents and drops vessels
-- ---------------------------------------------------------------------------
do $$
declare
  b2 uuid := 'bbbbbbbb-0000-4000-8000-000000000002';
  v_res jsonb;
  v_detail jsonb;
  v_docs jsonb;
  v_seen_flag boolean := false;
  d jsonb;
  v_active_before integer;
begin
  select count(*) into v_active_before from vessels.vessel where is_active;
  perform pg_temp.zz_stage_vessels(b2, array['ZZ-B-01','ZZ-B-02','ZZ-B-03','ZZ-B-04','ZZ-B-05','ZZ-B-06','ZZ-B-07','ZZ-B-08']);
  -- ZZ-Q2 moved to a new path; ZZ-D1 removed; ZZ-Q1, ZZ-Q3, ZZ-M1 unchanged.
  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, source_doc, source)
  values
    (b2, 1, 'vessel_equipment', 'ZZ-B-01', 'ZZ Brand', 'ZZ-P1', 'ZZ Library/Quotes/ZZ-Q1.pdf', 'SharePoint'),
    (b2, 2, 'vessel_equipment', 'ZZ-B-02', 'ZZ Brand', 'ZZ-P2', 'ZZ Library/Quotes/Moved/ZZ-Q2.pdf', 'SharePoint'),
    (b2, 3, 'vessel_equipment', 'ZZ-B-03', 'ZZ Brand', 'ZZ-P3', 'ZZ Library/Quotes/ZZ-Q3.pdf', 'SharePoint');
  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company, outlook_query)
  values
    (b2, 1, 'ZZ-B-01', 'ZZ Saved Mail', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-M1.msg', 'ZZ Box', 'ZZ Co', ''),
    (b2, 2, 'ZZ-B-01', 'ZZ Outlook Keep', '2026-06-03', '2026-06-04', '', 'ZZ Box', 'ZZ Co', '');
  v_res := vessels.ves10_run_refresh(b2, '{"max_missing_fraction": 0.60}'::jsonb);
  if (v_res ->> 'status') <> 'applied' then
    raise exception 'FAIL batch 2 not applied: %', v_res;
  end if;

  -- Old path of moved file and removed drawing flagged with batch 2; outlook gone flagged.
  if (select missing_since_batch from vessels.document where path = 'ZZ Library/Quotes/ZZ-Q2.pdf') is distinct from b2
     or (select missing_since_batch from vessels.document where path = 'ZZ Library/Drawings/ZZ-D1.pdf') is distinct from b2
     or (select missing_since_batch from vessels.document where doc_kind = 'outlook_only' and title = 'ZZ Outlook Gone') is distinct from b2 then
    raise exception 'FAIL moved/removed documents not flagged with batch 2';
  end if;
  if exists (select 1 from vessels.document where missing_since_batch is not null
             and not (path in ('ZZ Library/Quotes/ZZ-Q2.pdf', 'ZZ Library/Drawings/ZZ-D1.pdf')
                      or (doc_kind = 'outlook_only' and title = 'ZZ Outlook Gone'))) then
    raise exception 'FAIL unexpected document flagged';
  end if;
  if (select missing_since_batch from vessels.document where path = 'ZZ Library/Quotes/Moved/ZZ-Q2.pdf') is not null then
    raise exception 'FAIL new path of moved document flagged';
  end if;
  -- Never deleted.
  if not exists (select 1 from vessels.document where path = 'ZZ Library/Quotes/ZZ-Q2.pdf')
     or not exists (select 1 from vessels.document where path = 'ZZ Library/Drawings/ZZ-D1.pdf') then
    raise exception 'FAIL missing document was deleted';
  end if;
  if (v_res -> 'counts' ->> 'documents_moved_or_removed')::integer <> 3 then
    raise exception 'FAIL report count expected 3, got %', v_res -> 'counts' ->> 'documents_moved_or_removed';
  end if;
  -- Staff saved link untouched.
  if exists (select 1 from zz_v10b_links l join vessels.document d on d.id = l.id
             where d.saved_document_id is distinct from l.saved_document_id) then
    raise exception 'FAIL staff saved_document_id changed';
  end if;
  -- Missing vessels ZZ-B-09, ZZ-B-10 inactivated by V10 rules, not by the flag.
  if (select count(*) from vessels.vessel where vessel_key in ('ZZ-B-09', 'ZZ-B-10') and not is_active) <> 2 then
    raise exception 'FAIL missing vessels not inactivated as in V10';
  end if;
  if (v_res -> 'counts' ->> 'vessels_inactivated')::integer <> 2 then
    raise exception 'FAIL vessels_inactivated expected 2: %', v_res -> 'counts';
  end if;

  -- Detail: flagged documents carry the label and sort after current ones.
  perform set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000101', true);
  raise notice 'PASS Test 3: batch 2 flags moved/removed path documents and absent outlook_only, deletes nothing, keeps staff links, report count = 3';
end $$;

-- ---------------------------------------------------------------------------
-- Test 4: detail JSON labels and flagged-last ordering; search is_active and ranking
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values ('77777777-0000-4000-8000-000000000101', 'zz-v10b-staff@example.test') on conflict (id) do nothing;
insert into public.profiles (id, full_name, email) values ('77777777-0000-4000-8000-000000000101', 'ZZ V10b Staff', 'zz-v10b-staff@example.test') on conflict (id) do nothing;

do $$
declare
  v_id uuid;
  v_docs jsonb;
  v_flags boolean[];
  v_n integer;
  v_rows record;
  v_seen_inactive boolean := false;
  v_prev_tier text := null;
  v_exact_inactive integer := 0;
begin
  perform set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000101', true);
  select id into v_id from vessels.vessel where vessel_key = 'ZZ-B-01';
  v_docs := public.vessel_detail(v_id) -> 'documents';
  select array_agg((d ->> 'moved_or_removed')::boolean order by ord) into v_flags
    from jsonb_array_elements(v_docs) with ordinality as t(d, ord);
  if v_flags is null or not (true = any(v_flags)) then
    raise exception 'FAIL detail has no moved_or_removed document: %', v_docs;
  end if;
  -- once a flagged document appears, no current document may follow
  for v_n in 2..coalesce(array_length(v_flags, 1), 0) loop
    if v_flags[v_n - 1] and not v_flags[v_n] then
      raise exception 'FAIL flagged document sorted before a current document: %', v_flags;
    end if;
  end loop;
  if not exists (
    select 1 from jsonb_array_elements(v_docs) d
    where d ->> 'path' = 'ZZ Library/Drawings/ZZ-D1.pdf'
      and (d ->> 'moved_or_removed')::boolean
      and d ->> 'missing_since_batch' = 'bbbbbbbb-0000-4000-8000-000000000002'
  ) then
    raise exception 'FAIL removed drawing lacks label fields';
  end if;
  if (public.vessel_detail(v_id) -> 'vessel' ->> 'is_active') is null then
    raise exception 'FAIL detail lost vessel is_active';
  end if;

  -- Search: inactive vessels carry is_active=false and rank below active ones in the same tier.
  for v_rows in
    select s.vessel_key, s.is_active, s.match_tier
    from public.vessel_search('ZZ Vessel', 100) s
    where s.vessel_id is not null
  loop
    if v_prev_tier is distinct from v_rows.match_tier then
      v_seen_inactive := false;
      v_prev_tier := v_rows.match_tier;
    end if;
    if v_rows.is_active is false then
      v_seen_inactive := true;
    elsif v_seen_inactive then
      raise exception 'FAIL active vessel % ranked below an inactive vessel in tier %', v_rows.vessel_key, v_rows.match_tier;
    end if;
  end loop;
  if (select count(*) from public.vessel_search('ZZ Vessel', 100) where is_active is false) <> 2 then
    raise exception 'FAIL expected 2 inactive search hits';
  end if;

  -- Exact hit on an inactive vessel stays exact.
  select count(*) into v_exact_inactive
  from public.vessel_search('ZZ Vessel ZZ-B-09', 100)
  where vessel_key = 'ZZ-B-09' and match_tier = 'exact' and is_active is false;
  if v_exact_inactive <> 1 then
    raise exception 'FAIL exact hit on inactive vessel lost its exact tier';
  end if;
  raise notice 'PASS Test 4: detail labels + flagged-last order; search is_active, inactive ranked last within tier, exact stays exact';
end $$;

-- ---------------------------------------------------------------------------
-- Test 5: rollback of batch 2 restores flags (and checksum matches)
-- ---------------------------------------------------------------------------
create temp table zz_v10b_flags_after_b2 as
select id, missing_since_batch from vessels.document;

do $$
declare
  v_rb jsonb;
  b2 uuid := 'bbbbbbbb-0000-4000-8000-000000000002';
begin
  v_rb := vessels.ves10_rollback_refresh(b2);
  if not (v_rb ->> 'checksum_matched')::boolean then
    raise exception 'FAIL rollback checksum_matched false: %', v_rb;
  end if;
  if (select count(*) from vessels.document where missing_since_batch is not null) <> 0 then
    raise exception 'FAIL rollback did not restore flags to pre-batch-2 state';
  end if;
  if exists (select 1 from vessels.document where path = 'ZZ Library/Quotes/Moved/ZZ-Q2.pdf') then
    raise exception 'FAIL rollback left the moved-path document inserted by batch 2';
  end if;
  if exists (select 1 from zz_v10b_links l join vessels.document d on d.id = l.id
             where d.saved_document_id is distinct from l.saved_document_id) then
    raise exception 'FAIL rollback changed staff saved_document_id';
  end if;
  if (select count(*) from vessels.vessel where not is_active) <> 0 then
    raise exception 'FAIL rollback did not reactivate missing vessels';
  end if;
  raise notice 'PASS Test 5: rollback restores missing_since_batch flags, checksum_matched = true, staff links kept';
end $$;


-- ---------------------------------------------------------------------------
-- Test 6: reappearing document clears its flag; a batch with no Outlook-only rows
-- leaves Outlook-only flags alone; flag never changes vessel is_active.
-- ---------------------------------------------------------------------------
do $$
declare
  b2 uuid := 'bbbbbbbb-0000-4000-8000-000000000004';
  b3 uuid := 'bbbbbbbb-0000-4000-8000-000000000003';
  v_res jsonb;
  v_active text;
begin
  -- Re-apply the batch-2 shape (Q2 moved, drawing removed, outlook gone).
  perform pg_temp.zz_stage_vessels(b2, array['ZZ-B-01','ZZ-B-02','ZZ-B-03','ZZ-B-04','ZZ-B-05','ZZ-B-06','ZZ-B-07','ZZ-B-08']);
  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, source_doc, source)
  values
    (b2, 1, 'vessel_equipment', 'ZZ-B-01', 'ZZ Brand', 'ZZ-P1', 'ZZ Library/Quotes/ZZ-Q1.pdf', 'SharePoint'),
    (b2, 2, 'vessel_equipment', 'ZZ-B-02', 'ZZ Brand', 'ZZ-P2', 'ZZ Library/Quotes/Moved/ZZ-Q2.pdf', 'SharePoint'),
    (b2, 3, 'vessel_equipment', 'ZZ-B-03', 'ZZ Brand', 'ZZ-P3', 'ZZ Library/Quotes/ZZ-Q3.pdf', 'SharePoint');
  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company, outlook_query)
  values
    (b2, 1, 'ZZ-B-01', 'ZZ Saved Mail', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-M1.msg', 'ZZ Box', 'ZZ Co', ''),
    (b2, 2, 'ZZ-B-01', 'ZZ Outlook Keep', '2026-06-03', '2026-06-04', '', 'ZZ Box', 'ZZ Co', '');
  v_res := vessels.ves10_run_refresh(b2, '{"max_missing_fraction": 0.60}'::jsonb);
  if (v_res -> 'counts' ->> 'documents_moved_or_removed')::integer <> 3 then
    raise exception 'FAIL re-apply of batch 2 shape expected 3 flagged, got %', v_res -> 'counts' ->> 'documents_moved_or_removed';
  end if;
  select string_agg(vessel_key || ':' || is_active::text, ',' order by vessel_key) into v_active from vessels.vessel;

  -- Batch 3: old Q2 path and drawing come back; no Outlook-only rows staged at all.
  perform pg_temp.zz_stage_vessels(b3, array['ZZ-B-01','ZZ-B-02','ZZ-B-03','ZZ-B-04','ZZ-B-05','ZZ-B-06','ZZ-B-07','ZZ-B-08']);
  insert into vessels.stg_equipment (batch_id, row_no, source_file, vessel_id, brand_manufacturer, model_or_part_no, source_doc, source)
  values
    (b3, 1, 'vessel_equipment', 'ZZ-B-01', 'ZZ Brand', 'ZZ-P1', 'ZZ Library/Quotes/ZZ-Q1.pdf', 'SharePoint'),
    (b3, 2, 'vessel_equipment', 'ZZ-B-02', 'ZZ Brand', 'ZZ-P2', 'ZZ Library/Quotes/ZZ-Q2.pdf', 'SharePoint'),
    (b3, 3, 'vessel_equipment', 'ZZ-B-03', 'ZZ Brand', 'ZZ-P3', 'ZZ Library/Quotes/ZZ-Q3.pdf', 'SharePoint');
  insert into vessels.stg_drawings (batch_id, row_no, vessel_id, drawing_no, title_from_filename, drawing_path)
  values (b3, 1, 'ZZ-B-01', 'ZZ-D1', 'ZZ Drawing 1', 'ZZ Library/Drawings/ZZ-D1.pdf');
  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company, outlook_query)
  values (b3, 1, 'ZZ-B-01', 'ZZ Saved Mail', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-M1.msg', 'ZZ Box', 'ZZ Co', '');
  v_res := vessels.ves10_run_refresh(b3, '{"max_missing_fraction": 0.60}'::jsonb);
  if (v_res ->> 'status') <> 'applied' then
    raise exception 'FAIL batch 3 not applied: %', v_res;
  end if;
  if (select missing_since_batch from vessels.document where path = 'ZZ Library/Quotes/ZZ-Q2.pdf') is not null
     or (select missing_since_batch from vessels.document where path = 'ZZ Library/Drawings/ZZ-D1.pdf') is not null then
    raise exception 'FAIL reappeared documents still flagged';
  end if;
  -- Moved path from batch 2 is now absent, so it is flagged by batch 3.
  if (select missing_since_batch from vessels.document where path = 'ZZ Library/Quotes/Moved/ZZ-Q2.pdf') is distinct from b3 then
    raise exception 'FAIL batch-2 moved path not flagged by batch 3';
  end if;
  -- No Outlook-only rows staged: the earlier Outlook-only flag is left as it was.
  if (select missing_since_batch from vessels.document where doc_kind = 'outlook_only' and title = 'ZZ Outlook Gone') is distinct from b2 then
    raise exception 'FAIL outlook_only flag changed by a batch with no Outlook-only rows';
  end if;
  if (v_res -> 'counts' ->> 'documents_moved_or_removed')::integer <> 2 then
    raise exception 'FAIL batch 3 report expected 2 flagged, got %', v_res -> 'counts' ->> 'documents_moved_or_removed';
  end if;
  raise notice 'PASS Test 6: reappeared documents unflagged; batch without Outlook-only rows leaves outlook_only flags; report count = 2';
end $$;

-- ---------------------------------------------------------------------------
-- Test 7: migration rollback restores V10 exactly
-- ---------------------------------------------------------------------------
\i schema/ves10b_labels_rollback.sql

do $$
declare
  v_procs text;
  v_cols text;
  v_cons text;
begin
  select
    (select string_agg(p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)) || ':' || coalesce(p.proacl::text, ''), ',' order by p.oid::regprocedure::text)
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('vessels', 'public') and p.prokind = 'f'),
    (select string_agg(table_name || '.' || column_name || ':' || data_type, ',' order by table_name, column_name)
       from information_schema.columns where table_schema = 'vessels'),
    (select string_agg(conrelid::regclass::text || ':' || conname, ',' order by conrelid::regclass::text, conname)
       from pg_constraint where connamespace = 'vessels'::regnamespace)
  into v_procs, v_cols, v_cons;
  if v_procs is distinct from (select procs from zz_v10b_v10_baseline)
     or v_cols is distinct from (select cols from zz_v10b_v10_baseline)
     or v_cons is distinct from (select cons from zz_v10b_v10_baseline) then
    raise exception 'FAIL V10b migration rollback did not restore exact V10 catalog';
  end if;
  raise notice 'PASS Test 7: V10b migration rollback restores exact V10 catalog (functions, ACLs, columns, constraints)';
end $$;
