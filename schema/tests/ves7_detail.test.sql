-- VES7 local tests: public.vessel_detail(uuid) + multi-platform public.vessel_search fix.
-- Throwaway local Postgres only. Do not run on Supabase.
-- The first statement refuses to run unless ves.local_test is 'yes'.

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- 1. Function ACLs, SECURITY INVOKER, pinned search_path for both vessel_detail and vessel_search
do $$
declare
  fn text;
  v_oid oid;
  v_secdef boolean;
  v_cfg text[];
begin
  foreach fn in array array['public.vessel_detail(uuid)', 'public.vessel_search(text,integer)'] loop
    v_oid := to_regprocedure(fn);
    if v_oid is null then
      raise exception 'FAIL % does not exist', fn;
    end if;
    select p.prosecdef, p.proconfig into v_secdef, v_cfg from pg_proc p where p.oid = v_oid;
    if v_secdef then
      raise exception 'FAIL % must be SECURITY INVOKER', fn;
    end if;
    if not ('search_path=pg_catalog, pg_temp' = any(coalesce(v_cfg, array[]::text[]))) then
      raise exception 'FAIL % missing pinned search_path', fn;
    end if;
    if has_function_privilege('public', v_oid, 'execute')
       or has_function_privilege('anon', v_oid, 'execute')
       or has_function_privilege('service_role', v_oid, 'execute')
       or not has_function_privilege('authenticated', v_oid, 'execute') then
      raise exception 'FAIL % ACLs wrong', fn;
    end if;
  end loop;
  raise notice 'PASS V7 functions are SECURITY INVOKER, pinned search_path, authenticated-only ACLs';
end $$;

-- 2. Synthetic ZZ fixtures: staff, non-staff, anon, detail sections, redirect, dropped suggestions, multi-platform search
begin;

do $$
declare
  b_seed uuid := '77777777-0000-4000-8000-000000000007';
  v_staff uuid := '77777777-0000-4000-8000-000000000097';
  v_nonstaff uuid := '77777777-0000-4000-8000-000000000098';
  v_cvn_cls uuid;
  v_ddg_cls uuid;
  v_cvn_75 uuid;
  v_ddg_86 uuid;
  v_merged uuid;
  v_dup uuid;
  v_dropped uuid;
  v_doc uuid;
begin
  insert into auth.users (id, email) values
    (v_staff, 'zz-v7-staff@example.test'),
    (v_nonstaff, 'zz-v7-nonstaff@example.test')
  on conflict (id) do nothing;

  insert into public.profiles (id, full_name, email)
  values (v_staff, 'ZZ V7 Staff', 'zz-v7-staff@example.test')
  on conflict (id) do nothing;

  insert into vessels.import_batch (id, source_label, status)
  values (b_seed, 'ZZ V7 seed', 'applied');

  insert into vessels.vessel (vessel_key, name, level, class_type, confidence, last_contact, last_contact_basis, batch_id)
  values ('ZZ-V7-CVN-CLS', 'CVN', 'class', 'CVN', 'high', '2026-09-30', 'document or email date', b_seed) returning id into v_cvn_cls;

  insert into vessels.vessel (vessel_key, name, level, class_type, confidence, last_contact, last_contact_basis, batch_id)
  values ('ZZ-V7-DDG-CLS', 'DDG', 'class', 'DDG', 'high', '2026-09-30', 'document or email date', b_seed) returning id into v_ddg_cls;

  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, builder_shipyard, confidence, last_contact, last_contact_basis, batch_id)
  values ('ZZ-V7-CVN-75', 'ZZ CVN 75 Carrier', 'vessel', '75', 'CVN', 'ZZ Yard', 'high', '2026-09-15', 'document or email date', b_seed) returning id into v_cvn_75;

  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, builder_shipyard, confidence, last_contact, last_contact_basis, batch_id)
  values ('ZZ-V7-DDG-86', 'ZZ DDG 86 Destroyer', 'vessel', '86', 'DDG', 'ZZ Yard', 'medium', '2026-08-01', 'folder modified date only', b_seed) returning id into v_ddg_86;

  insert into vessels.vessel (vessel_key, name, level, merged_into, batch_id)
  values ('ZZ-V7-MERGED', 'ZZ Old Name', 'vessel', v_cvn_75, b_seed) returning id into v_merged;

  insert into vessels.vessel (vessel_key, name, level, hull_no, batch_id)
  values ('ZZ-V7-DUP', 'ZZ CVN 75 Duplicate', 'vessel', '75', b_seed) returning id into v_dup;

  insert into vessels.vessel (vessel_key, name, level, is_dropped, hull_no, confidence, batch_id)
  values ('ZZ-V7-DROPPED', 'ZZ FIFI-I', 'non_vessel', true, '75', 'n/a', b_seed) returning id into v_dropped;

  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, batch_id)
  values (v_cvn_75, 'ZZ Truman Alias', 'zz truman alias', 'former_name', b_seed);

  insert into vessels.vessel_key_redirect (old_key, vessel_id, action, batch_id)
  values ('ZZ-V7-OLDKEY', v_cvn_75, 'rename', b_seed);

  insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id) values
    ('CVN', v_cvn_cls, v_cvn_75, 'class', 'high', b_seed),
    ('DDG', v_ddg_cls, v_ddg_86, 'class', 'high', b_seed);

  -- Multi-platform search term: a CVN member whose text mentions both CVN and DDG
  insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id) values
    (v_cvn_cls, 'class', 'CVN', b_seed),
    (v_ddg_cls, 'class', 'DDG', b_seed),
    (v_cvn_75, 'name', 'ZZ CVN 75 DDG Joint', b_seed),
    (v_ddg_86, 'name', 'ZZ DDG 86 CVN Joint', b_seed);

  insert into vessels.document (doc_kind, doc_number, title, doc_date, path, batch_id)
  values ('quote', 'ZZ-Q-100', 'ZZ Quote', '2026-09-10', '/zz/quotes/zz-q-100.pdf', b_seed) returning id into v_doc;

  insert into vessels.vessel_document (vessel_id, document_id, link_source)
  values (v_cvn_75, v_doc, 'import');

  insert into vessels.equipment (vessel_id, brand_manufacturer, product_family, brand_confidence, record_type, model_or_part_no, part_key, qty, doc_date, doc_type, shared_document_vessels, document_id, row_hash, batch_id) values
    (v_cvn_75, 'ZZ Brand', 'Wipers', 'high', 'equipment', 'ZZ-PART-1', 'ZZPART1', '2', '2026-09-10', 'quote', 2, v_doc, md5('zz-v7-eq1'), b_seed),
    (v_cvn_75, 'ZZ Brand', 'Freight', 'low', 'non-equipment', 'ZZ-FREIGHT', 'ZZFREIGHT', '1', '2026-09-10', 'quote', null, v_doc, md5('zz-v7-eq2'), b_seed);

  insert into vessels.vessel_ref (vessel_id, ref_type, company, ref_value, ref_norm, ref_base, source_kind, batch_id) values
    (v_cvn_75, 'ffs_order', null, 'ZZ105024', 'ZZ105024', 'ZZ105024', 'email_subject', b_seed),
    (v_dropped, 'ffs_order', null, 'ZZ105024', 'ZZ105024', 'ZZ105024', 'email_subject', b_seed);

  insert into vessels.vessel_org (vessel_id, org_name, org_norm, role, doc_count, batch_id)
  values (v_cvn_75, 'ZZ Alpha Marine', 'zz alpha marine', 'operator', 4, b_seed);

  insert into vessels.vessel_contact (vessel_id, contact_text, batch_id)
  values (v_cvn_75, 'ZZ Pat (ZZ Alpha Marine)', b_seed);

  insert into vessels.possible_duplicate (vessel_id_a, vessel_id_b, reason, batch_id)
  values (least(v_cvn_75, v_dup), greatest(v_cvn_75, v_dup), 'shared hull 75', b_seed);
end $$;

-- 2a. anon is refused execute on public.vessel_detail
set local role anon;
do $$
declare
  v_ok boolean := false;
begin
  begin
    perform public.vessel_detail('00000000-0000-4000-8000-000000000000'::uuid);
  exception when insufficient_privilege then
    v_ok := true;
  end;
  if not v_ok then
    raise exception 'FAIL anon was allowed to execute public.vessel_detail';
  end if;
  raise notice 'PASS anon is refused execute on public.vessel_detail';
end $$;
reset role;

-- 2b. authenticated non-staff receives NULL
select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000098', true);
set local role authenticated;
do $$
declare
  v_res jsonb;
begin
  v_res := public.vessel_detail((select id from vessels.vessel where vessel_key = 'ZZ-V7-CVN-75'));
  if v_res is not null then
    raise exception 'FAIL authenticated non-staff received vessel_detail data: %', v_res;
  end if;
  raise notice 'PASS authenticated non-staff receives NULL from public.vessel_detail';
end $$;
reset role;

-- 2c. authenticated staff tests
select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000097', true);
set local role authenticated;
do $$
declare
  v_cvn_id uuid := (select id from vessels.vessel where vessel_key = 'ZZ-V7-CVN-75');
  v_merged_id uuid := (select id from vessels.vessel where vessel_key = 'ZZ-V7-MERGED');
  v_dropped_id uuid := (select id from vessels.vessel where vessel_key = 'ZZ-V7-DROPPED');
  v_cls_id uuid := (select id from vessels.vessel where vessel_key = 'ZZ-V7-CVN-CLS');
  v_d jsonb;
begin
  -- Not found
  v_d := public.vessel_detail('00000000-0000-4000-8000-000000000000'::uuid);
  if coalesce((v_d->>'found')::boolean, true) then
    raise exception 'FAIL unknown id should return found=false';
  end if;
  raise notice 'PASS unknown id returns found=false';

  -- Full vessel detail
  v_d := public.vessel_detail(v_cvn_id);
  if not (v_d->>'found')::boolean
     or v_d->'vessel'->>'vessel_key' <> 'ZZ-V7-CVN-75'
     or jsonb_array_length(v_d->'aliases') < 1
     or jsonb_array_length(v_d->'parent_platforms') < 1
     or jsonb_array_length(v_d->'equipment') <> 2
     or jsonb_array_length(v_d->'refs') < 1
     or jsonb_array_length(v_d->'orgs') <> 1
     or jsonb_array_length(v_d->'contacts') <> 1
     or jsonb_array_length(v_d->'possible_duplicates') <> 1
     or jsonb_array_length(v_d->'redirects') <> 1
     or (v_d->>'document_count')::int <> 1 then
    raise exception 'FAIL vessel_detail missing expected sections: %', v_d;
  end if;
  raise notice 'PASS vessel_detail returns header, aliases, platforms, equipment, refs, orgs, contacts, duplicates, redirects, and doc count';

  -- Merged vessel redirect
  v_d := public.vessel_detail(v_merged_id);
  if not (v_d->>'found')::boolean
     or v_d->'vessel'->>'vessel_key' <> 'ZZ-V7-CVN-75'
     or v_d->'redirected_from'->>'vessel_key' <> 'ZZ-V7-MERGED' then
    raise exception 'FAIL merged_into redirect did not resolve: %', v_d;
  end if;
  raise notice 'PASS merged_into redirect resolves to target vessel with redirected_from';

  -- Class vessel returns platform members
  v_d := public.vessel_detail(v_cls_id);
  if (v_d->>'members_total')::int < 1 or jsonb_array_length(v_d->'members') < 1 then
    raise exception 'FAIL class vessel_detail missing platform members';
  end if;
  raise notice 'PASS class vessel_detail includes platform members';

  -- Dropped entry returns suggested vessels
  v_d := public.vessel_detail(v_dropped_id);
  if not (v_d->'vessel'->>'is_dropped')::boolean or jsonb_array_length(v_d->'suggested_vessels') < 1 then
    raise exception 'FAIL dropped entry missing suggested_vessels: %', v_d;
  end if;
  raise notice 'PASS dropped entry returns suggested_vessels';

  -- Nit #1: multi-platform query 'CVN DDG' must downgrade members of BOTH platforms
  if exists (
    select 1 from public.vessel_search('CVN DDG', 100)
    where vessel_key in ('ZZ-V7-CVN-75', 'ZZ-V7-DDG-86')
      and (match_tier = 'exact' or not is_suggestion)
  ) or not exists (
    select 1 from public.vessel_search('CVN DDG', 100)
    where vessel_key = 'ZZ-V7-CVN-75' and match_tier = 'did_you_mean' and is_suggestion
  ) or not exists (
    select 1 from public.vessel_search('CVN DDG', 100)
    where vessel_key = 'ZZ-V7-DDG-86' and match_tier = 'did_you_mean' and is_suggestion
  ) then
    raise exception 'FAIL multi-platform query CVN DDG returned members as exact';
  end if;
  raise notice 'PASS multi-platform query CVN DDG downgrades members of both platforms';
end $$;
reset role;

rollback;

-- 3. V7 rollback drops vessel_detail and restores exact V6 vessel_search body (MD5 8d2cd9c35530621c7246379c7b5fb13d)
\i schema/ves7_detail_rollback.sql
do $$
declare
  v_md5 text;
begin
  if to_regprocedure('public.vessel_detail(uuid)') is not null then
    raise exception 'FAIL V7 rollback left public.vessel_detail behind';
  end if;
  select md5(prosrc) into v_md5 from pg_proc where oid = to_regprocedure('public.vessel_search(text,integer)');
  if v_md5 <> '8d2cd9c35530621c7246379c7b5fb13d' then
    raise exception 'FAIL V7 rollback did not restore exact V6 vessel_search body (got %)', v_md5;
  end if;
  raise notice 'PASS V7 rollback dropped vessel_detail and restored exact V6 vessel_search body';
end $$;

\i schema/ves7_detail.sql

\echo VES7 tests finished
