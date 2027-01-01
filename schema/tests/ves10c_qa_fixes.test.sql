-- VES10c local tests: parked V8b, V9, and V10b QA fixes + exact rollback to V10b.
-- Throwaway local Postgres only. Uses ZZ fixtures only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- Start from exact V10b live state (V1-V9 + V10 + V10b).
\i schema/ves10_refresh.sql
\i schema/ves10b_labels.sql

create or replace function pg_temp.zz_catalog_snapshot() returns jsonb
language sql as $$
  select jsonb_build_object(
    'procs', (
      select string_agg(p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)) || ':' || coalesce(p.proacl::text, ''), ',' order by p.oid::regprocedure::text)
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname in ('vessels', 'public') and p.prokind = 'f'
    ),
    'cols', (
      select string_agg(table_name || '.' || column_name || ':' || data_type, ',' order by table_name, column_name)
        from information_schema.columns where table_schema = 'vessels'
    ),
    'cons', (
      select string_agg(conrelid::regclass::text || ':' || conname || ':' || pg_get_constraintdef(oid), ',' order by conrelid::regclass::text, conname)
        from pg_constraint where connamespace = 'vessels'::regnamespace
    ),
    'triggers', (
      select string_agg(tgrelid::regclass::text || ':' || tgname || ':' || pg_get_triggerdef(oid), ',' order by tgrelid::regclass::text, tgname)
        from pg_trigger where not tgisinternal and tgrelid in (select oid from pg_class where relnamespace = 'vessels'::regnamespace)
    ),
    'acls', (
      select coalesce(jsonb_object_agg(k, v), '{}'::jsonb) from (
        select c.relname::text as k,
               jsonb_build_object(
                 'owner', pg_get_userbyid(c.relowner),
                 'rls', c.relrowsecurity,
                 'table', (select coalesce(jsonb_agg(x order by x), '[]'::jsonb) from (
                    select concat_ws(':', pg_get_userbyid(a.grantor),
                           case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee)::text end,
                           a.privilege_type, a.is_grantable) as x
                    from aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a) q)
               ) as v
          from pg_class c
         where c.relnamespace = 'vessels'::regnamespace and c.relkind in ('r','p','v','m','S')
      ) z
    )
  )
$$;

create temp table zz_v10c_v10b_baseline as select pg_temp.zz_catalog_snapshot() as snap;

-- Install V10c twice (idempotent).
\i schema/ves10c_qa_fixes.sql
\i schema/ves10c_qa_fixes.sql

-- ---------------------------------------------------------------------------
-- Test 1: ACLs (including SF-5), SECURITY INVOKER, pinned search_path
-- ---------------------------------------------------------------------------
do $$
declare v_fn record;
begin
  for v_fn in
    select n.nspname, p.proname, p.prosecdef, p.proconfig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and p.proname in (
            'check_saved_document', 'guard_saved_document_vessel_link',
            'normalize_outlook_query', 'ves2_apply_batch',
            'valid_sharepoint_library_map', 'mask_contact_text'
          ))
       or (n.nspname = 'public' and p.proname = 'vessel_detail')
  loop
    if v_fn.prosecdef then
      raise exception 'FAIL %.% must be SECURITY INVOKER', v_fn.nspname, v_fn.proname;
    end if;
    if v_fn.proconfig is null or not ('search_path=pg_catalog, pg_temp' = any(v_fn.proconfig)) then
      raise exception 'FAIL %.% missing pinned search_path', v_fn.nspname, v_fn.proname;
    end if;
  end loop;

  if has_function_privilege('service_role', 'vessels.ves10_size_headroom(bigint)', 'execute')
     or has_function_privilege('anon', 'vessels.ves10_size_headroom(bigint)', 'execute')
     or not has_function_privilege('authenticated', 'vessels.ves10_size_headroom(bigint)', 'execute')
     or has_function_privilege('anon', 'public.vessel_detail(uuid)', 'execute')
     or has_function_privilege('service_role', 'public.vessel_detail(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'public.vessel_detail(uuid)', 'execute')
     or has_function_privilege('anon', 'vessels.normalize_outlook_query(text,text)', 'execute')
     or not has_function_privilege('authenticated', 'vessels.normalize_outlook_query(text,text)', 'execute') then
    raise exception 'FAIL V10c function ACL mismatch';
  end if;
  raise notice 'PASS Test 1: V10c functions are SECURITY INVOKER, pinned search_path, and SF-5 revokes service_role on ves10_size_headroom';
end $$;

-- ---------------------------------------------------------------------------
-- Test 2: V8b-a/b mapping validation (C collation Turkish İ/i̇, JSON null, strict prefixes)
-- ---------------------------------------------------------------------------
do $$
declare
  v_valid jsonb;
  v_bad jsonb;
begin
  if not vessels.valid_sharepoint_library_map(null)
     or not vessels.valid_sharepoint_library_map('null'::jsonb) then
    raise exception 'FAIL SQL NULL and JSON null must both be accepted';
  end if;
  update vessels.app_setting set sharepoint_library_map = 'null'::jsonb where id;
  update vessels.app_setting set sharepoint_library_map = null where id;

  v_valid := jsonb_build_array(
    jsonb_build_object('prefix', E'ZZ \u0130stanbul', 'site_path', 'sites/ZZSiteA', 'library_segment', 'Shared A'),
    jsonb_build_object('prefix', E'ZZ i\u0307stanbul', 'site_path', 'sites/ZZSiteB', 'library_segment', 'Shared B')
  );
  if not vessels.valid_sharepoint_library_map(v_valid) then
    raise exception 'FAIL Turkish İ and i̇ should be distinct under ASCII C-collation folding';
  end if;

  v_bad := jsonb_build_array(
    jsonb_build_object('prefix', 'ZZ Library', 'site_path', 'sites/ZZSiteA', 'library_segment', 'Shared A'),
    jsonb_build_object('prefix', 'zz library', 'site_path', 'sites/ZZSiteB', 'library_segment', 'Shared B')
  );
  if vessels.valid_sharepoint_library_map(v_bad) then
    raise exception 'FAIL ASCII duplicate prefix should be rejected';
  end if;

  for v_bad in
    select jsonb_build_array(jsonb_build_object('prefix', p, 'site_path', 'sites/ZZSiteA', 'library_segment', 'Shared A'))
    from unnest(array[
      'ZZ\Backslash', '.', '..', ' ZZ Leading', 'ZZ Trailing ',
      E'\u00a0ZZ NBSP', 'http:ZZ', 'javascript:ZZ', 'custom+scheme:ZZ'
    ]) as t(p)
  loop
    if vessels.valid_sharepoint_library_map(v_bad) then
      raise exception 'FAIL invalid prefix was accepted: %', v_bad;
    end if;
  end loop;

  raise notice 'PASS Test 2: V8b-a/b mapping validation (C collation, JSON null, strict prefixes)';
end $$;

-- ---------------------------------------------------------------------------
-- Test 3: V8b-c mask_contact_text 2,000-char boundary right after "name "
-- ---------------------------------------------------------------------------
do $$
declare
  v_pad text := repeat('w ', 990) || repeat('z', 14) || ' '; -- 1995 chars
  v_in text;
  v_out text;
begin
  if length(v_pad || 'jane ') <> 2000 then
    raise exception 'FAIL test pad length: %', length(v_pad || 'jane ');
  end if;

  for v_in in
    select v_pad || 'jane ' || suffix
    from unnest(array['at example dot com', '[at] example.com', '(at) example.com', '@example.com']) as s(suffix)
  loop
    v_out := vessels.mask_contact_text(v_in, 2500);
    if v_out ~ 'jane$' then
      raise exception 'FAIL bare name survived 2,000-char cut: tail=%', right(v_out, 30);
    end if;
  end loop;

  v_out := vessels.mask_contact_text(v_pad || 'jane attention please', 2500);
  if v_out !~ 'jane$' then
    raise exception 'FAIL non-email word after space falsely trimmed name: tail=%', right(v_out, 30);
  end if;
  raise notice 'PASS Test 3: V8b-c mask_contact_text trims bare name at 2,000-char cut before at/[at]/(at)/@';
end $$;

-- ---------------------------------------------------------------------------
-- Test 4: V9-3/SF-3 quote stripping in ves2_apply_batch & vessel_detail,
--         SF-4 target guard, V9-6 same-vessel rule & masked saved_document,
--         MF-2 independent saved_document moved_or_removed, SF-2 document_count
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values ('77777777-0000-4000-8000-00000000010c', 'zz-v10c-staff@example.test') on conflict (id) do nothing;
insert into public.profiles (id, full_name, email) values ('77777777-0000-4000-8000-00000000010c', 'ZZ V10c Staff', 'zz-v10c-staff@example.test') on conflict (id) do nothing;

do $$
declare
  b1 uuid := 'cccccccc-0000-4000-8000-00000000010c';
  v1 uuid;
  v2 uuid;
  d_out uuid;
  d_saved uuid;
  d_other_saved uuid;
  d_quote uuid;
  v_detail jsonb;
  v_row jsonb;
begin
  -- Stage a V2 batch with a quoted Outlook subject and apply via ves2_apply_batch
  insert into vessels.import_batch (id, source_label, status) values (b1, 'ZZ V10c', 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard) values
    (b1, 1, 'ZZ-10C-01', 'ZZ Vessel One', 'vessel', 'H1', 'ZZ Yard'),
    (b1, 2, 'ZZ-10C-02', 'ZZ Vessel Two', 'vessel', 'H2', 'ZZ Yard');
  insert into vessels.stg_emails (batch_id, row_no, vessel_id, subject, first_date, last_date, saved_file_path, mailbox, sender_company, outlook_query) values
    (b1, 1, 'ZZ-10C-01', 'ZZ "Alpha" Quote', '2026-06-01', '2026-06-02', '', 'ZZ Box', 'ZZ Co', ''),
    (b1, 2, 'ZZ-10C-01', 'ZZ Saved Call 555-234-5678 jane@example.test', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-10c.msg', 'ZZ Box', 'ZZ Co', ''),
    (b1, 3, 'ZZ-10C-02', 'ZZ Other Vessel Email', '2026-06-01', '2026-06-02', 'ZZ Library/Mail/ZZ-10c-other.msg', 'ZZ Box', 'ZZ Co', '');

  perform vessels.ves2_apply_batch(b1);

  select id into v1 from vessels.vessel where vessel_key = 'ZZ-10C-01';
  select id into v2 from vessels.vessel where vessel_key = 'ZZ-10C-02';
  select id into d_out from vessels.document where doc_kind = 'outlook_only' and title = 'ZZ "Alpha" Quote';
  select id into d_saved from vessels.document where path = 'ZZ Library/Mail/ZZ-10c.msg';
  select id into d_other_saved from vessels.document where path = 'ZZ Library/Mail/ZZ-10c-other.msg';

  -- V9-3 / SF-3: stored outlook_query stripped internal double quotes
  if (select outlook_query from vessels.document where id = d_out) <> 'subject:"ZZ Alpha Quote"' then
    raise exception 'FAIL ves2_apply_batch did not strip quotes from outlook_query: %', (select outlook_query from vessels.document where id = d_out);
  end if;

  -- Add a quote doc with 2 link_sources to test SF-2 distinct document_count
  insert into vessels.document (doc_kind, title, doc_date, path, batch_id)
  values ('quote', 'ZZ Quote Doc', '2026-06-02', 'ZZ Library/Quotes/ZZ-10c.pdf', b1)
  returning id into d_quote;
  insert into vessels.vessel_document (vessel_id, document_id, link_source) values
    (v1, d_quote, 'equipment'),
    (v1, d_quote, 'drawing');

  -- V9-6: cross-vessel saved_document_id rejected
  begin
    update vessels.document set saved_document_id = d_other_saved where id = d_out;
    raise exception 'FAIL cross-vessel saved_document_id was allowed';
  exception when check_violation then null;
  end;

  -- Same-vessel link succeeds
  update vessels.document set saved_document_id = d_saved where id = d_out;
  -- Flag ONLY the saved email (not the Outlook row) to test MF-2
  update vessels.document set missing_since_batch = b1 where id = d_saved;

  -- SF-4 (V9-2): check_saved_document rejects changing target doc_kind away from email or blanking path
  begin
    update vessels.document set doc_kind = 'quote' where id = d_saved;
    raise exception 'FAIL target doc_kind change was allowed';
  exception when check_violation then null;
  end;
  begin
    update vessels.document set path = null where id = d_saved;
    raise exception 'FAIL target path nulling was allowed';
  exception when check_violation then null;
  end;

  -- V9-6: vessel_document guard blocks breaking the shared vessel
  begin
    delete from vessels.vessel_document where vessel_id = v1 and document_id = d_saved;
    raise exception 'FAIL deleting shared vessel_document link was allowed';
  exception when check_violation then null;
  end;
  begin
    update vessels.vessel_document set vessel_id = v2 where vessel_id = v1 and document_id = d_saved;
    raise exception 'FAIL moving saved email to another vessel was allowed';
  exception when check_violation then null;
  end;

  -- Check vessel_detail as staff
  perform set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-00000000010c', true);
  set local role authenticated;
  v_detail := public.vessel_detail(v1);
  reset role;

  if (v_detail->>'documents_total')::int <> 2 or (v_detail->>'document_count')::int <> 2 then
    raise exception 'FAIL SF-2 documents_total (%) / document_count (%) expected 2', v_detail->>'documents_total', v_detail->>'document_count';
  end if;

  select e into v_row from jsonb_array_elements(v_detail->'documents') e where e->>'id' = d_out::text;
  if v_row is null
     or v_row->>'outlook_query' <> 'subject:"ZZ Alpha Quote"'
     or (v_row->>'moved_or_removed')::boolean is not false
     or (v_row->'saved_document'->>'moved_or_removed')::boolean is not true
     or (v_row->'saved_document'->>'missing_since_batch') is distinct from b1::text
     or (v_row->'saved_document'->>'title') like '%555-234-5678%'
     or (v_row->'saved_document'->>'title') like '%jane@example.test%'
     or (v_row->'saved_document'->>'title') not like '%[phone]%'
     or (v_row->'saved_document'->>'title') not like '%[email]%' then
    raise exception 'FAIL vessel_detail V10c payload: %', v_row;
  end if;

  -- Clean up ZZ rows
  update vessels.document set saved_document_id = null where id = d_out;
  delete from vessels.vessel_document where vessel_id in (v1, v2);
  delete from vessels.document where batch_id = b1;
  delete from vessels.vessel where batch_id = b1;
  delete from vessels.stg_emails where batch_id = b1;
  delete from vessels.stg_vessels_summary where batch_id = b1;
  delete from vessels.import_batch where id = b1;

  raise notice 'PASS Test 4: SF-3 quote stripping, SF-4 target guard, V9-6 same-vessel & masked title, MF-2 independent saved moved flag, SF-2 document_count';
end $$;

-- ---------------------------------------------------------------------------
-- Test 5: V10c migration rollback restores exact V10b catalog, grants, and md5s
-- ---------------------------------------------------------------------------
\i schema/ves10c_qa_fixes_rollback.sql

do $$
begin
  if pg_temp.zz_catalog_snapshot() is distinct from (select snap from zz_v10c_v10b_baseline) then
    raise exception 'FAIL V10c migration rollback did not restore exact V10b catalog, grants, triggers, constraints, and function md5s';
  end if;
  raise notice 'PASS Test 5: V10c migration rollback restores exact V10b catalog, grants, triggers, constraints, and function md5s';
end $$;

drop table zz_v10c_v10b_baseline;
\echo VES10c tests finished
