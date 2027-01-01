-- SEC3 local PG17 tests. Throwaway Postgres only. No live Supabase. ZZ names only.
--
-- Local PG17 has no Supabase storage schema. Before running this file, create:
--   storage.buckets (id text primary key, name text not null, public boolean,
--                    file_size_limit bigint, allowed_mime_types text[])
--   storage.objects (id uuid primary key default gen_random_uuid(),
--                    bucket_id text references storage.buckets(id), name text,
--                    version text)
-- and enable row level security on both. Then load the schema in run order.
-- The test itself adds storage.objects.version if an older local stub lacks it,
-- and grants the storage schema and table access that Supabase gives anon,
-- authenticated and service_role. This keeps the storage tests running on
-- either stub. Throwaway local databases only.
--
-- Prerequisites: full schema in run order through V10b, then
-- schema/sec2_staff_gate.sql, BEFORE schema/sec3_staff_rpcs_storage.sql.
--
-- Before loading any schema, run schema/tests/sec_bootstrap.sql to mirror Supabase defaults.
-- schema/tests/sec4_run_local.sh builds the whole local database and runs sec3 and sec4 tests.
-- sec3 alone leaves service_role with EXECUTE, so its after-check is 8|8|0|4|4|0|t|t until sec4.
--
-- Run from the repo root with:
--   psql -d sec3_test -X -v ON_ERROR_STOP=1 -f schema/tests/sec3_staff_rpcs_storage.test.sql

\set ON_ERROR_STOP on

-- Fail rather than report a false green if the local database lacks Supabase's default grants.
do $$
declare v_n int;
begin
  select count(*) into v_n
  from unnest(array[
    'public.shop_approve_invoice(uuid)',
    'public.shop_make_quote_from_web_request(uuid,text,jsonb,jsonb)',
    'public.shop_next_doc_number(text)',
    'public.shop_save_new_quote(text,jsonb,jsonb)',
    'public.shop_save_po(uuid,text,jsonb,jsonb)',
    'public.shop_save_quote(uuid,jsonb,jsonb)',
    'public.shop_set_po_status(uuid,text)',
    'public.shop_commit_qty(uuid,text,numeric,text,text)'
  ]) as x(sig)
  join pg_proc p on p.oid = to_regprocedure(x.sig)
  cross join lateral aclexplode(p.proacl) a
  where a.grantee = 'service_role'::regrole and a.privilege_type = 'EXECUTE';
  if v_n <> 8 then
    raise exception 'FAIL local setup: service_role has direct EXECUTE on % of 8 shop RPCs. Load schema/tests/sec_bootstrap.sql first to mirror Supabase default grants.', v_n;
  end if;
  if not exists (
    select 1 from pg_default_acl d cross join lateral aclexplode(d.defaclacl) a
    where d.defaclnamespace = 'public'::regnamespace and d.defaclobjtype = 'f'
      and a.grantee = 'service_role'::regrole and a.privilege_type = 'EXECUTE'
  ) then
    raise exception 'FAIL local setup: missing Supabase default privileges for service_role on public functions';
  end if;
end $$;


-- Match the local storage stub to Supabase: version column and storage grants.
do $$
begin
  if pg_catalog.to_regclass('storage.objects') is null or pg_catalog.to_regclass('storage.buckets') is null then
    raise exception 'SEC3 test needs the local storage stub described at the top of this file';
  end if;
  alter table storage.objects add column if not exists version text;
end $$;
grant usage on schema storage to anon, authenticated, service_role;
grant select, insert, update, delete on storage.objects, storage.buckets to anon, authenticated, service_role;

create temp table _sec3_snap (stage text primary key, catalog_md5 text not null);
create temp table _sec3_ids (k text primary key, v text not null);
create temp table _sec3_out (phase text not null, step text not null, val text, primary key (phase, step));
grant all on _sec3_snap, _sec3_ids, _sec3_out to authenticated, service_role, anon;

create or replace function pg_temp.sec3_catalog_md5()
returns text language sql as $$
  select md5(
    coalesce((select string_agg(schemaname||'|'||tablename||'|'||policyname||'|'||permissive||'|'||array_to_string(roles,',')||'|'||cmd||'|'||coalesce(qual,'')||'|'||coalesce(with_check,''), E'\n' order by schemaname, tablename, policyname) from pg_policies where schemaname in ('public','storage')),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'.'||p.proname||'|'||pg_get_function_identity_arguments(p.oid)||'|'||pg_get_userbyid(p.proowner)||'|'||p.prosecdef::text||'|'||coalesce(array_to_string(p.proconfig,','),'')||'|'||coalesce(array_to_string(p.proacl,','),'')||'|'||coalesce(obj_description(p.oid,'pg_proc'),'')||'|'||md5(pg_get_functiondef(p.oid)), E'\n' order by n.nspname, p.proname, pg_get_function_identity_arguments(p.oid)) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','storage') and p.prokind='f' and not exists (select 1 from pg_depend d where d.objid=p.oid and d.deptype='e')),'')
  );
$$;

create or replace function pg_temp.sec3_id(p_k text) returns uuid language sql as $$
  select v::uuid from _sec3_ids where k = p_k
$$;
grant execute on function pg_temp.sec3_id(text) to authenticated, service_role, anon;

-- Data snapshot used to prove rejected calls change nothing.
create or replace function pg_temp.sec3_data_md5()
returns text language sql as $$
  select md5(
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.quotes t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.quote_lines t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.invoices t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.invoice_lines t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.purchase_orders t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.purchase_order_lines t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.web_quote_requests t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.shop_counters t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.document_counters t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from storage.objects t)
  );
$$;


-- Compare results with sequential document numbers and approved_at timestamps reduced to a marker,
-- because the "after" run continues the same counters as the "before" run.
create or replace function pg_temp.sec3_norm(p text) returns text language sql immutable as $$
  select regexp_replace(
           regexp_replace(coalesce(p, ''), '"approved_at": "[^"]*"', '"approved_at": "#"', 'g'),
           '((Q|I|P)-[LS]|PL-[0-9]{4}-)[0-9]+', '\1#', 'g')
$$;

-- ---------------------------------------------------------------------------
-- Seed ZZ data (as owner).
-- ---------------------------------------------------------------------------
do $$
declare
  v_staff uuid := '11111111-1111-4111-8111-111111111111';
  v_nonstaff uuid := '33333333-3333-4333-8333-333333333333';
  v_part uuid;
  v_cust uuid;
  v_inv_a uuid;
  v_inv_b uuid;
  v_req_a uuid;
  v_req_b uuid;
begin
  insert into auth.users (id, email) values
    (v_staff, 'zz-staff@example.test'),
    (v_nonstaff, 'zz-outsider@example.test')
  on conflict (id) do nothing;
  insert into public.profiles (id, full_name, email) values
    (v_staff, 'ZZ Staff', 'zz-staff@example.test')
  on conflict (id) do nothing;
  insert into _sec3_ids values ('staff', v_staff), ('nonstaff', v_nonstaff);

  insert into public.inventory (part_number, name, category, qty, buy_price, sell_price, is_active, show_on_website, web_description)
  values ('ZZ-SEC3-001', 'ZZ Sec3 Part', 'Arm', 10, 5, 12, true, true, 'ZZ public desc')
  returning id into v_part;
  insert into _sec3_ids values ('part', v_part);

  insert into public.customers (name) values ('ZZ Sec3 Customer') returning id into v_cust;
  insert into _sec3_ids values ('cust', v_cust);

  insert into public.invoices (company, customer_id, customer_name, status, subtotal, total)
  values ('S', v_cust, 'ZZ Sec3 Customer', 'draft', 12, 12) returning id into v_inv_a;
  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_inv_a, 1, v_part, 'ZZ-SEC3-001', 'ZZ Sec3 Part', 1, 12);
  insert into public.invoices (company, customer_id, customer_name, status, subtotal, total)
  values ('S', v_cust, 'ZZ Sec3 Customer', 'draft', 12, 12) returning id into v_inv_b;
  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_inv_b, 1, v_part, 'ZZ-SEC3-001', 'ZZ Sec3 Part', 1, 12);
  insert into _sec3_ids values ('inv_before', v_inv_a), ('inv_after', v_inv_b);

  insert into public.web_quote_requests (name, email, status) values ('ZZ Web Buyer A', 'zz-a@example.test', 'new') returning id into v_req_a;
  insert into public.web_quote_requests (name, email, status) values ('ZZ Web Buyer B', 'zz-b@example.test', 'new') returning id into v_req_b;
  insert into _sec3_ids values ('req_before', v_req_a), ('req_after', v_req_b);

  insert into _sec3_ids values
    ('po_before', gen_random_uuid()), ('po_after', gen_random_uuid()),
    ('po_ns', gen_random_uuid());

  insert into storage.objects (bucket_id, name) values ('part-photos', v_part::text || '/photo.jpg');
end $$;

do $$
declare
  v_stock uuid;
  v_removed uuid := '44444444-4444-4444-8444-444444444444';
begin
  insert into public.inventory (part_number, name, category, qty, buy_price, sell_price, is_active)
  values ('ZZ-SEC3-STOCK', 'ZZ Sec3 Stock Part', 'Arm', 5, 3, 9, true)
  returning id into v_stock;
  insert into auth.users (id, email) values (v_removed, 'zz-removed@example.test');
  insert into public.profiles (id, full_name, email) values (v_removed, 'ZZ Former Staff', 'zz-removed@example.test');
  insert into _sec3_ids values ('stock_part', v_stock), ('removed_profile', v_removed);
end $$;

create or replace function pg_temp.sec3_stock_snapshot()
returns text language sql as $$
  select md5(
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.inventory t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.inventory_adjustments t) ||
    (select coalesce(string_agg(t::text, '|' order by t::text), '') from public.inventory_cost_layers t)
  );
$$;

-- Staff stock changes: add 2, remove 2, set 5. Ids are removed before storing.
create or replace function pg_temp.sec3_staff_stock(p_phase text) returns void language plpgsql as $$
declare
  v_staff uuid := pg_temp.sec3_id('staff');
  v_part uuid := pg_temp.sec3_id('stock_part');
  v_res jsonb;
  v_adj jsonb;
  v_count bigint;
  v_ids uuid[] := array[]::uuid[];
begin
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_staff, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';

  v_res := public.shop_commit_qty(v_part, 'add', 2, 'new', 'ZZ add');
  v_ids := v_ids || (v_res->>'adjustment_id')::uuid;
  insert into _sec3_out values (p_phase, 'commit_qty_add', (v_res - 'inventory_id' - 'adjustment_id')::text);
  v_res := public.shop_commit_qty(v_part, 'remove', 2, 'new', 'ZZ remove');
  v_ids := v_ids || (v_res->>'adjustment_id')::uuid;
  insert into _sec3_out values (p_phase, 'commit_qty_remove', (v_res - 'inventory_id' - 'adjustment_id')::text);

  execute 'reset role';
  -- Record the two adjustment rows this phase wrote.
  select jsonb_agg(jsonb_build_object('action', a.action, 'before', a.qty_before, 'after', a.qty_after,
                                      'changed_by', a.changed_by, 'details', a.details) order by a.created_at, a.qty_after desc)
    into v_adj
  from public.inventory_adjustments a
  where a.inventory_id = v_part and a.id = any(v_ids);
  select count(*) into v_count from public.inventory_adjustments where inventory_id = v_part;
  if v_count <> (case when p_phase = 'before' then 2 else 4 end) then
    raise exception 'FAIL staff stock change wrote % adjustment rows in total (% phase)', v_count, p_phase;
  end if;
  insert into _sec3_out values (p_phase, 'commit_qty_adjustments', v_adj::text);
end $$;

insert into _sec3_snap values ('before', pg_temp.sec3_catalog_md5());

-- ---------------------------------------------------------------------------
-- Staff flows. Runs as the signed-in staff user. Results (ids and timestamps
-- removed) are stored per phase so before and after can be compared.
-- ---------------------------------------------------------------------------
create or replace function pg_temp.sec3_staff_flows(p_phase text) returns void language plpgsql as $$
declare
  v_staff uuid := pg_temp.sec3_id('staff');
  v_part uuid := pg_temp.sec3_id('part');
  v_cust uuid := pg_temp.sec3_id('cust');
  v_inv uuid := pg_temp.sec3_id(case when p_phase = 'before' then 'inv_before' else 'inv_after' end);
  v_req uuid := pg_temp.sec3_id(case when p_phase = 'before' then 'req_before' else 'req_after' end);
  v_po uuid := pg_temp.sec3_id(case when p_phase = 'before' then 'po_before' else 'po_after' end);
  v_lines jsonb := jsonb_build_array(jsonb_build_object('line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-SEC3-001', 'name', 'ZZ Sec3 Part', 'qty', 1, 'unit_price', 12));
  v_res jsonb;
  v_qid uuid;
  v_txt text;
  v_n bigint;
begin
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_staff, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';

  -- new quote (numbering through shop_take_number)
  v_res := public.shop_save_new_quote('S', jsonb_build_object('customer_id', v_cust, 'customer_name', 'ZZ Sec3 Customer', 'status', 'draft'), v_lines);
  v_qid := (v_res->>'id')::uuid;
  insert into _sec3_out values (p_phase, 'new_quote', (v_res - 'id')::text);

  -- quote Save
  v_res := public.shop_save_quote(v_qid, jsonb_build_object('notes', 'ZZ saved', 'status', 'sent'), v_lines);
  insert into _sec3_out values (p_phase, 'save_quote', (v_res - 'id')::text);

  -- packing list number
  v_txt := public.shop_next_doc_number('packing_list');
  insert into _sec3_out values (p_phase, 'next_doc_number', v_txt);

  -- PO save (new) and status
  v_res := public.shop_save_po(v_po, 'S', jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Vendor'),
             jsonb_build_array(jsonb_build_object('name', 'ZZ Sec3 item', 'qty', 1, 'unit_price', 5)));
  insert into _sec3_out values (p_phase, 'save_po', (v_res - 'id')::text);
  v_res := public.shop_set_po_status(v_po, 'closed');
  insert into _sec3_out values (p_phase, 'set_po_status', (v_res - 'id')::text);

  -- invoice approve
  v_res := public.shop_approve_invoice(v_inv);
  insert into _sec3_out values (p_phase, 'approve_invoice', (v_res - 'id' - 'invoice_id')::text);
  select status || '|' || coalesce(number, '') into v_txt from public.invoices where id = v_inv;
  insert into _sec3_out values (p_phase, 'approve_invoice_row', v_txt);

  -- quote from website request
  v_res := public.shop_make_quote_from_web_request(v_req, 'S', jsonb_build_object('customer_name', 'ZZ Web Buyer', 'status', 'draft'), v_lines);
  insert into _sec3_out values (p_phase, 'web_request_quote', (v_res - 'id')::text);
  select status into v_txt from public.web_quote_requests where id = v_req;
  insert into _sec3_out values (p_phase, 'web_request_status', v_txt);

  -- part-photos: staff can read, insert, update, delete
  select count(*) into v_n from storage.objects where bucket_id = 'part-photos';
  insert into _sec3_out values (p_phase, 'photos_staff_read', v_n::text);
  insert into storage.objects (bucket_id, name) values ('part-photos', 'zz-staff/upload.jpg');
  update storage.objects set version = 'v2' where name = 'zz-staff/upload.jpg';
  get diagnostics v_n = row_count;
  insert into _sec3_out values (p_phase, 'photos_staff_update', v_n::text);
  delete from storage.objects where name = 'zz-staff/upload.jpg';
  get diagnostics v_n = row_count;
  insert into _sec3_out values (p_phase, 'photos_staff_delete', v_n::text);

  execute 'reset role';
end $$;

-- service_role website request path (submit-web-quote-request uses service_role).
create or replace function pg_temp.sec3_service_flow(p_phase text) returns void language plpgsql as $$
declare
  v_res jsonb;
  v_msg text;
  v_state text;
begin
  execute 'set local role service_role';
  v_res := public.web_quote_submit_request(
    case when p_phase = 'before' then 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid else 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2'::uuid end,
    jsonb_build_object('name', 'ZZ Web Buyer', 'email', 'zz-web@example.test', 'content_hash', 'zz-' || p_phase),
    jsonb_build_array(jsonb_build_object('part_number', 'ZZ-SEC3-001', 'qty', 2)));
  insert into _sec3_out values (p_phase, 'service_submit', (v_res - 'id')::text);
  -- Before sec4, service_role has the default EXECUTE grant and reaches the function.
  -- Without a signed-in JWT, the function itself rejects the call.
  begin
    perform public.shop_next_doc_number('packing_list');
  exception when others then
    get stacked diagnostics v_msg = message_text, v_state = returned_sqlstate;
  end;
  if v_state = '42501' or v_msg is distinct from
     (case when p_phase = 'before' then 'Sign in required'
           else 'Only signed-in staff can get the next document number.' end) then
    raise exception 'FAIL service_role call to shop_next_doc_number in % phase: % %', p_phase, v_state, v_msg;
  end if;
  execute 'reset role';
end $$;

create or replace function pg_temp.sec3_anon_flow(p_phase text) returns void language plpgsql as $$
declare
  v_txt text;
begin
  execute 'set local role anon';
  select coalesce(jsonb_agg(to_jsonb(s) order by s.part_number)::text, '[]') into v_txt from public.storefront_parts s;
  insert into _sec3_out values (p_phase, 'anon_storefront', v_txt);
  execute 'reset role';
end $$;

select pg_temp.sec3_staff_stock('before');
select pg_temp.sec3_staff_flows('before');
select pg_temp.sec3_service_flow('before');
select pg_temp.sec3_anon_flow('before');

-- ---------------------------------------------------------------------------
-- Install twice.
-- ---------------------------------------------------------------------------
\i schema/sec3_staff_rpcs_storage.sql
insert into _sec3_snap values ('install_1', pg_temp.sec3_catalog_md5());
\i schema/sec3_staff_rpcs_storage.sql
insert into _sec3_snap values ('install_2', pg_temp.sec3_catalog_md5());

do $$
begin
  if (select catalog_md5 from _sec3_snap where stage = 'install_1') <> (select catalog_md5 from _sec3_snap where stage = 'install_2') then
    raise exception 'FAIL install twice changed the catalog';
  end if;
  if (select catalog_md5 from _sec3_snap where stage = 'before') = (select catalog_md5 from _sec3_snap where stage = 'install_1') then
    raise exception 'FAIL install did not change anything';
  end if;
  raise notice 'PASS 1: install twice is a no-op (md5=%)', (select catalog_md5 from _sec3_snap where stage = 'install_1');
end $$;

-- Run the actual after-check file so the test asserts on the same query Kyle runs.
select current_database() as sec_db, current_setting('port') as sec_port, current_user as sec_user \gset
\setenv PGDATABASE :sec_db
\setenv PGPORT :sec_port
\setenv PGUSER :sec_user
\set sec_check_result `psql -X -q -At -v ON_ERROR_STOP=1 -f schema/sec3_staff_rpcs_storage_after_check.sql`
select set_config('sec.check_result', :'sec_check_result', false) \g /dev/null
do $check$
declare v text := current_setting('sec.check_result');
begin
  if v is distinct from '8|8|0|4|4|0|t|t' then
    raise exception 'FAIL sec3 (before sec4) after-check: got %, expected 8|8|0|4|4|0|t|t', v;
  end if;
  raise notice 'PASS sec3 (before sec4) after-check = %', v;
end $check$;

-- ---------------------------------------------------------------------------
-- Non-staff authenticated: all 7 RPCs rejected with the staff message, nothing
-- changes, and part-photos objects cannot be read or written.
-- Also an unsigned authenticated session still gets "Sign in required".
-- ---------------------------------------------------------------------------
do $$
declare
  v_nonstaff uuid := pg_temp.sec3_id('nonstaff');
  v_part uuid := pg_temp.sec3_id('part');
  v_lines jsonb := jsonb_build_array(jsonb_build_object('line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-SEC3-001', 'name', 'ZZ Sec3 Part', 'qty', 1, 'unit_price', 12));
  v_calls text[] := array[
    format('select public.shop_approve_invoice(%L)', pg_temp.sec3_id('inv_before')),
    format('select public.shop_make_quote_from_web_request(%L, %L, %L, %L)', pg_temp.sec3_id('req_before'), 'S', '{}', v_lines),
    'select public.shop_next_doc_number(''packing_list'')',
    format('select public.shop_save_new_quote(%L, %L, %L)', 'S', '{}', v_lines),
    format('select public.shop_save_po(%L, %L, %L, %L)', pg_temp.sec3_id('po_ns'), 'S', '{"po_date":"2026-12-08"}', '[{"name":"ZZ","qty":1,"unit_price":1}]'),
    format('select public.shop_save_quote(%L, %L, %L)', pg_temp.sec3_id('inv_before'), '{}', v_lines),
    format('select public.shop_set_po_status(%L, %L)', pg_temp.sec3_id('po_before'), 'open')
  ];
  v_expect text[] := array[
    'Only signed-in staff can approve an invoice.',
    'Only signed-in staff can make a quote from a website request.',
    'Only signed-in staff can get the next document number.',
    'Only signed-in staff can save a new quote.',
    'Only signed-in staff can save a PO.',
    'Only signed-in staff can save a quote.',
    'Only signed-in staff can change a PO status.'
  ];
  v_before text;
  v_msg text;
  v_state text;
  v_n bigint;
  v_blocked boolean;
  i int;
begin
  v_before := pg_temp.sec3_data_md5();

  perform set_config('request.jwt.claim.sub', v_nonstaff::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_nonstaff, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';

  if public.is_staff() then
    raise exception 'FAIL non-staff is_staff() is true';
  end if;
  if auth.uid() is distinct from v_nonstaff then
    raise exception 'FAIL auth.uid() does not reflect the caller';
  end if;

  for i in 1..array_length(v_calls, 1) loop
    v_msg := null;
    begin
      execute v_calls[i];
    exception when others then
      get stacked diagnostics v_msg = message_text, v_state = returned_sqlstate;
    end;
    if v_msg is distinct from v_expect[i] then
      raise exception 'FAIL non-staff call % got message % (state %), expected %', i, coalesce(v_msg, '<no error>'), v_state, v_expect[i];
    end if;
  end loop;

  -- part-photos
  select count(*) into v_n from storage.objects where bucket_id = 'part-photos';
  if v_n <> 0 then
    raise exception 'FAIL non-staff read % part-photos objects', v_n;
  end if;
  v_blocked := false;
  begin
    insert into storage.objects (bucket_id, name) values ('part-photos', 'zz-nonstaff/upload.jpg');
  exception when insufficient_privilege then
    v_blocked := true;
  end;
  if not v_blocked then
    raise exception 'FAIL non-staff inserted a part-photos object';
  end if;
  update storage.objects set version = 'hacked' where bucket_id = 'part-photos';
  get diagnostics v_n = row_count;
  if v_n <> 0 then
    raise exception 'FAIL non-staff updated % part-photos objects', v_n;
  end if;
  delete from storage.objects where bucket_id = 'part-photos';
  get diagnostics v_n = row_count;
  if v_n <> 0 then
    raise exception 'FAIL non-staff deleted % part-photos objects', v_n;
  end if;
  execute 'reset role';

  if pg_temp.sec3_data_md5() <> v_before then
    raise exception 'FAIL non-staff attempts changed data';
  end if;

  -- unsigned authenticated session (no sub): existing sign-in message is kept
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
  execute 'set local role authenticated';
  v_msg := null;
  begin
    perform public.shop_save_new_quote('S', '{}'::jsonb, v_lines);
  exception when others then
    get stacked diagnostics v_msg = message_text;
  end;
  if v_msg is distinct from 'Sign in required' then
    raise exception 'FAIL unsigned shop_save_new_quote got %', coalesce(v_msg, '<no error>');
  end if;
  v_msg := null;
  begin
    perform public.shop_next_doc_number('packing_list');
  exception when others then
    get stacked diagnostics v_msg = message_text;
  end;
  if v_msg is distinct from 'Only signed-in staff can get the next document number.' then
    raise exception 'FAIL unsigned shop_next_doc_number got %', coalesce(v_msg, '<no error>');
  end if;
  execute 'reset role';

  raise notice 'PASS 2: non-staff rejected by all 7 RPCs with the staff message, no data changed, part-photos read/insert/update/delete blocked; unsigned keeps "Sign in required"';
end $$;

-- ---------------------------------------------------------------------------
-- shop_commit_qty rejects a non-staff account and a user whose profile is gone.
-- ---------------------------------------------------------------------------
do $$
declare
  v_part uuid := pg_temp.sec3_id('stock_part');
  v_who text;
  v_uid uuid;
  v_action text;
  v_before text;
  v_msg text;
  v_stock numeric;
  v_adj bigint;
begin
  -- The former staff member loses the profile but still has a signed-in session.
  delete from public.profiles where id = pg_temp.sec3_id('removed_profile');

  v_before := pg_temp.sec3_stock_snapshot();
  select qty into v_stock from public.inventory where id = v_part;
  select count(*) into v_adj from public.inventory_adjustments;

  foreach v_who in array array['nonstaff', 'removed_profile'] loop
    v_uid := pg_temp.sec3_id(v_who);
    perform set_config('request.jwt.claim.sub', v_uid::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_uid, 'role', 'authenticated', 'email', 'zz-outsider@example.test')::text, true);
    execute 'set local role authenticated';

    foreach v_action in array array['add', 'remove', 'set'] loop
      v_msg := null;
      begin
        perform public.shop_commit_qty(v_part, v_action, 1, 'new', 'ZZ rejected');
      exception when others then
        get stacked diagnostics v_msg = message_text;
      end;
      if v_msg is distinct from 'Only signed-in staff can change stock.' then
        raise exception 'FAIL % shop_commit_qty % got %', v_who, v_action, coalesce(v_msg, '<no error>');
      end if;
    end loop;
    execute 'reset role';

    if pg_temp.sec3_stock_snapshot() <> v_before then
      raise exception 'FAIL % changed stock, adjustments or cost layers', v_who;
    end if;
  end loop;

  if (select qty from public.inventory where id = v_part) <> v_stock
     or (select count(*) from public.inventory_adjustments) <> v_adj then
    raise exception 'FAIL rejected stock change altered stock or adjustments';
  end if;

  -- No signed-in user: the original message is kept.
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
  execute 'set local role authenticated';
  v_msg := null;
  begin
    perform public.shop_commit_qty(v_part, 'add', 1, 'new', 'ZZ rejected');
  exception when others then
    get stacked diagnostics v_msg = message_text;
  end;
  execute 'reset role';
  if v_msg is distinct from 'Sign in required' then
    raise exception 'FAIL unsigned shop_commit_qty got %', coalesce(v_msg, '<no error>');
  end if;
  if pg_temp.sec3_stock_snapshot() <> v_before then
    raise exception 'FAIL unsigned stock change altered stock or adjustments';
  end if;

  raise notice 'PASS 2b: shop_commit_qty rejects non-staff and no-profile users for add, remove and set; stock, adjustments and cost layers unchanged';
end $$;

-- ---------------------------------------------------------------------------
-- Trap check: is_staff() is SECURITY INVOKER, so inside a SECURITY DEFINER
-- function it runs as the owner and reads profiles without RLS, while
-- auth.uid() still reads the caller's JWT.
-- Temporarily hide every profiles row from authenticated (test only), then
-- restore the own-row policy.
-- ---------------------------------------------------------------------------
alter policy "shop read profiles" on public.profiles using (false);

do $$
declare
  v_staff uuid := pg_temp.sec3_id('staff');
  v_direct boolean;
  v_txt text;
  v_msg text;
begin
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_staff, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  v_direct := public.is_staff();
  -- Inside the definer, is_staff() must still see the staff row.
  v_txt := public.shop_next_doc_number('packing_list');
  execute 'reset role';
  if v_direct then
    raise exception 'FAIL direct is_staff() ignored RLS on profiles';
  end if;
  if v_txt is null or v_txt = '' then
    raise exception 'FAIL staff packing list number empty';
  end if;
  raise notice 'PASS 3: with profiles hidden by RLS, direct is_staff() is false but the definer RPC still sees staff (owner bypass); auth.uid() still the caller';
end $$;

alter policy "shop read profiles" on public.profiles using (id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- Staff flows after install, compared with before.
-- ---------------------------------------------------------------------------
select pg_temp.sec3_staff_stock('after');
select pg_temp.sec3_staff_flows('after');
select pg_temp.sec3_service_flow('after');
select pg_temp.sec3_anon_flow('after');

do $$
declare
  r record;
  v_diff int := 0;
begin
  for r in
    select b.step, b.val as before_val, a.val as after_val
    from _sec3_out b join _sec3_out a on a.step = b.step and a.phase = 'after'
    where b.phase = 'before'
    order by b.step
  loop
    if pg_temp.sec3_norm(r.before_val) is distinct from pg_temp.sec3_norm(r.after_val) then
      v_diff := v_diff + 1;
      raise warning 'DIFF %: % vs %', r.step, r.before_val, r.after_val;
    end if;
    raise notice '  % | before=% | after=%', r.step, r.before_val, r.after_val;
  end loop;
  if (select count(*) from _sec3_out where phase = 'before') <> (select count(*) from _sec3_out where phase = 'after') then
    raise exception 'FAIL before/after step counts differ';
  end if;
  if v_diff <> 0 then
    raise exception 'FAIL % staff/service/anon results differ after sec3', v_diff;
  end if;
  -- Sequential numbering continues: each "after" number is higher than its "before" number.
  for r in
    select b.step, b.val as before_val, a.val as after_val
    from _sec3_out b join _sec3_out a on a.step = b.step and a.phase = 'after'
    where b.phase = 'before' and b.step in ('new_quote', 'next_doc_number', 'save_po', 'approve_invoice_row', 'web_request_quote')
  loop
    if r.after_val <= r.before_val then
      raise exception 'FAIL % numbering did not advance: % then %', r.step, r.before_val, r.after_val;
    end if;
  end loop;
  if (select val from _sec3_out where phase = 'after' and step = 'photos_staff_read')::int < 1
     or (select val from _sec3_out where phase = 'after' and step = 'photos_staff_update') <> '1'
     or (select val from _sec3_out where phase = 'after' and step = 'photos_staff_delete') <> '1' then
    raise exception 'FAIL staff part-photos access';
  end if;
  if not has_function_privilege('service_role', 'public.shop_next_doc_number(text)', 'EXECUTE') then
    raise exception 'FAIL sec3 unexpectedly changed service_role execute on shop_next_doc_number';
  end if;
  raise notice 'PASS 4: staff flows (new quote, Save, packing list number, PO save/status, invoice approve, quote from web request, part-photos), service_role submit, and anon storefront match before install';
end $$;

-- ---------------------------------------------------------------------------
-- Rollback exact.
-- ---------------------------------------------------------------------------
\i schema/sec3_staff_rpcs_storage_rollback.sql
insert into _sec3_snap values ('rollback', pg_temp.sec3_catalog_md5());

do $$
begin
  if (select catalog_md5 from _sec3_snap where stage = 'before') <> (select catalog_md5 from _sec3_snap where stage = 'rollback') then
    raise exception 'FAIL rollback md5 % <> before %',
      (select catalog_md5 from _sec3_snap where stage = 'rollback'),
      (select catalog_md5 from _sec3_snap where stage = 'before');
  end if;
  raise notice 'PASS 5: rollback catalog md5 matches before (%)', (select catalog_md5 from _sec3_snap where stage = 'rollback');
end $$;

\i schema/sec3_staff_rpcs_storage_rollback.sql
insert into _sec3_snap values ('rollback_2', pg_temp.sec3_catalog_md5());
do $$
begin
  if (select catalog_md5 from _sec3_snap where stage = 'rollback') <> (select catalog_md5 from _sec3_snap where stage = 'rollback_2') then
    raise exception 'FAIL rollback twice changed the catalog';
  end if;
  raise notice 'PASS 6: rollback twice is a no-op';
end $$;
