-- SEC4 local PG17 tests. Throwaway Postgres only. No live Supabase. ZZ names only.
-- Run: bash schema/tests/sec4_run_local.sh
-- Prerequisites: schema/tests/sec_bootstrap.sql, full schema, sec2, sec3; before sec4.
-- Run manually from the repo root:
--   psql -d sec4_test -X -q -v ON_ERROR_STOP=1 -f schema/tests/sec4_revoke_service_role_rpcs.test.sql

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
    coalesce((select string_agg(schemaname||'|'||tablename||'|'||policyname||'|'||permissive||'|'||array_to_string(roles,',')||'|'||cmd||'|'||coalesce(qual,'')||'|'||coalesce(with_check,''), E'\n' order by schemaname, tablename, policyname)
      from pg_policies where schemaname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'.'||p.proname||'|'||pg_get_function_identity_arguments(p.oid)||'|'||pg_get_userbyid(p.proowner)||'|'||p.prosecdef::text||'|'||coalesce(array_to_string(p.proconfig,','),'')||'|'||coalesce(array_to_string(p.proacl,','),'')||'|'||coalesce(obj_description(p.oid,'pg_proc'),'')||'|'||md5(coalesce(p.prosrc,'')), E'\n' order by n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))
      from pg_proc p join pg_namespace n on n.oid=p.pronamespace
      where n.nspname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'.'||c.relname||'|'||coalesce(array_to_string(c.relacl,','),'')||'|'||c.relrowsecurity::text||'|'||c.relforcerowsecurity::text, E'\n' order by n.nspname,c.relname)
      from pg_class c join pg_namespace n on n.oid=c.relnamespace
      where n.nspname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(d.defaclrole::text||'|'||d.defaclnamespace::text||'|'||d.defaclobjtype::text||'|'||array_to_string(d.defaclacl,','), E'\n' order by d.defaclrole,d.defaclnamespace,d.defaclobjtype)
      from pg_default_acl d),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'|'||coalesce(array_to_string(n.nspacl,','),''), E'\n' order by n.nspname)
      from pg_namespace n where n.nspname in ('public','storage','vessels','archive','auth')),'')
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
begin
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  execute 'set local role service_role';
  v_res := public.web_quote_submit_request(
    case when p_phase = 'before' then 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid else 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2'::uuid end,
    jsonb_build_object('name', 'ZZ Web Buyer', 'email', 'zz-web@example.test', 'content_hash', 'zz-' || p_phase),
    jsonb_build_array(jsonb_build_object('part_number', 'ZZ-SEC3-001', 'qty', 2)));
  insert into _sec3_out values (p_phase, 'service_submit', (v_res - 'id')::text);
  execute 'reset role';
  if not exists (select 1 from public.web_quote_requests where content_hash = 'zz-' || p_phase) then
    raise exception 'FAIL service_role web submit did not store the request';
  end if;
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
    raise exception 'FAIL before sec4 after-check: got %, expected 8|8|0|4|4|0|t|t', v;
  end if;
  raise notice 'PASS before sec4 after-check = %', v;
end $check$;


create temp table _sec4_functions as
select p.oid, p.proname, p.proacl, md5(pg_get_functiondef(p.oid)) as definition
from pg_proc p
where p.oid in (
  'public.shop_approve_invoice(uuid)'::regprocedure,
  'public.shop_make_quote_from_web_request(uuid,text,jsonb,jsonb)'::regprocedure,
  'public.shop_next_doc_number(text)'::regprocedure,
  'public.shop_save_new_quote(text,jsonb,jsonb)'::regprocedure,
  'public.shop_save_po(uuid,text,jsonb,jsonb)'::regprocedure,
  'public.shop_save_quote(uuid,jsonb,jsonb)'::regprocedure,
  'public.shop_set_po_status(uuid,text)'::regprocedure,
  'public.shop_commit_qty(uuid,text,numeric,text,text)'::regprocedure
);

create temp table _sec4_other as
select p.oid, p.proacl, md5(coalesce(p.prosrc,'')) as src
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname in ('public','storage','vessels','archive','auth')
  and p.oid not in (select oid from _sec4_functions);

insert into _sec3_snap values ('before', pg_temp.sec3_catalog_md5());


\i schema/sec4_revoke_service_role_rpcs.sql
insert into _sec3_snap values ('install_1', pg_temp.sec3_catalog_md5());
\i schema/sec4_revoke_service_role_rpcs.sql
insert into _sec3_snap values ('install_2', pg_temp.sec3_catalog_md5());

do $$
begin
  if (select catalog_md5 from _sec3_snap where stage='install_1')
     <> (select catalog_md5 from _sec3_snap where stage='install_2') then
    raise exception 'FAIL install twice changed the catalog';
  end if;
  if (select catalog_md5 from _sec3_snap where stage='before')
     = (select catalog_md5 from _sec3_snap where stage='install_1') then
    raise exception 'FAIL install did not change anything';
  end if;
  if (select count(*) from _sec4_functions) <> 8 then
    raise exception 'FAIL expected 8 functions';
  end if;
  if exists (
    select 1 from _sec4_functions b join pg_proc p on p.oid=b.oid
    where md5(pg_get_functiondef(p.oid)) <> b.definition
       or exists (
         (select grantor,grantee,privilege_type,is_grantable from aclexplode(b.proacl)
          where grantee <> 'service_role'::regrole
          except
          select grantor,grantee,privilege_type,is_grantable from aclexplode(p.proacl))
         union all
         (select grantor,grantee,privilege_type,is_grantable from aclexplode(p.proacl)
          except
          select grantor,grantee,privilege_type,is_grantable from aclexplode(b.proacl)
          where grantee <> 'service_role'::regrole)
       )
  ) then
    raise exception 'FAIL a function definition or another grant changed';
  end if;
  if exists (
    select 1 from _sec4_other b
    full join (
      select p.oid,p.proacl,md5(coalesce(p.prosrc,'')) as src
      from pg_proc p join pg_namespace n on n.oid=p.pronamespace
      where n.nspname in ('public','storage','vessels','archive','auth')
        and p.oid not in (select oid from _sec4_functions)
    ) a on a.oid=b.oid
    where b.oid is null or a.oid is null
       or b.proacl::text is distinct from a.proacl::text
       or b.src is distinct from a.src
  ) then
    raise exception 'FAIL another function changed';
  end if;
  raise notice 'PASS sec4 install twice is a no-op; only service_role EXECUTE on the 8 RPCs changed';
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
  if v is distinct from '8|8|8|4|4|0|t|t' then
    raise exception 'FAIL after sec4 after-check: got %, expected 8|8|8|4|4|0|t|t', v;
  end if;
  raise notice 'PASS after sec4 after-check = %', v;
end $check$;

do $$
declare
  v_part uuid := pg_temp.sec3_id('part');
  v_lines jsonb := jsonb_build_array(jsonb_build_object('line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-SEC3-001', 'name', 'ZZ Sec3 Part', 'qty', 1, 'unit_price', 12));
  v_names text[] := array['shop_approve_invoice','shop_make_quote_from_web_request','shop_next_doc_number','shop_save_new_quote','shop_save_po','shop_save_quote','shop_set_po_status','shop_commit_qty'];
  v_calls text[] := array[
    format('select public.shop_approve_invoice(%L)', pg_temp.sec3_id('inv_after')),
    format('select public.shop_make_quote_from_web_request(%L, %L, %L, %L)', pg_temp.sec3_id('req_after'), 'S', '{}', v_lines),
    'select public.shop_next_doc_number(''packing_list'')',
    format('select public.shop_save_new_quote(%L, %L, %L)', 'S', '{}', v_lines),
    format('select public.shop_save_po(%L, %L, %L, %L)', gen_random_uuid(), 'S', '{"po_date":"2026-12-08"}', '[{"name":"ZZ","qty":1,"unit_price":1}]'),
    format('select public.shop_save_quote(%L, %L, %L)', gen_random_uuid(), '{}', v_lines),
    format('select public.shop_set_po_status(%L, %L)', pg_temp.sec3_id('po_after'), 'closed'),
    format('select public.shop_commit_qty(%L, %L, 1, %L, %L)', pg_temp.sec3_id('stock_part'), 'add', 'new', 'ZZ rejected')
  ];
  v_data text;
  v_stock text;
  v_msg text;
  v_state text;
  v_role text;
  i int;
  v_staff boolean;
begin
  v_data := pg_temp.sec3_data_md5();
  v_stock := pg_temp.sec3_stock_snapshot();

  -- Even a service_role session carrying a staff JWT must be denied by the grant.
  foreach v_staff in array array[false,true] loop
    perform set_config('request.jwt.claim.sub', case when v_staff then pg_temp.sec3_id('staff')::text else '' end, true);
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    foreach v_role in array array['service_role','anon'] loop
      for i in 1..8 loop
        v_msg := null;
        v_state := null;
        begin
          execute format('set local role %I', v_role);
          execute v_calls[i];
        exception when others then
          get stacked diagnostics v_msg = message_text, v_state = returned_sqlstate;
        end;
        execute 'reset role';
        if v_state is distinct from '42501' or v_msg is distinct from 'permission denied for function ' || v_names[i] then
          raise exception 'FAIL % % got %: %', v_role, v_names[i], coalesce(v_state,'<no error>'), coalesce(v_msg,'<no error>');
        end if;
      end loop;
    end loop;
  end loop;

  if v_data <> pg_temp.sec3_data_md5() or v_stock <> pg_temp.sec3_stock_snapshot() then
    raise exception 'FAIL denied calls changed data';
  end if;
  raise notice 'PASS service_role and anon denied by permission check on all 8 RPCs; data unchanged';

  -- Non-staff signed-in user is still rejected inside the RPCs.
  perform set_config('request.jwt.claim.sub', pg_temp.sec3_id('nonstaff')::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub',pg_temp.sec3_id('nonstaff'),'role','authenticated')::text, true);
  for i in 1..8 loop
    v_msg := null;
    begin
      execute 'set local role authenticated';
      execute v_calls[i];
    exception when others then
      get stacked diagnostics v_msg = message_text;
    end;
    execute 'reset role';
    if v_msg is null or v_msg not like 'Only signed-in staff can %' then
      raise exception 'FAIL non-staff % got %', v_names[i], coalesce(v_msg,'<no error>');
    end if;
  end loop;
  if v_data <> pg_temp.sec3_data_md5() or v_stock <> pg_temp.sec3_stock_snapshot() then
    raise exception 'FAIL non-staff calls changed data';
  end if;
  raise notice 'PASS non-staff authenticated user still rejected by all 8 RPCs';
end $$;

select pg_temp.sec3_staff_stock('after');
select pg_temp.sec3_staff_flows('after');
select pg_temp.sec3_service_flow('after');
select pg_temp.sec3_anon_flow('after');

do $$
declare r record; v_diff int := 0;
begin
  for r in
    select b.step,b.val as before_val,a.val as after_val
    from _sec3_out b join _sec3_out a on a.step=b.step and a.phase='after'
    where b.phase='before'
  loop
    if pg_temp.sec3_norm(r.before_val) is distinct from pg_temp.sec3_norm(r.after_val) then
      v_diff := v_diff+1;
      raise warning 'DIFF %: % vs %',r.step,r.before_val,r.after_val;
    end if;
  end loop;
  if (select count(*) from _sec3_out where phase='before') <> (select count(*) from _sec3_out where phase='after') then
    raise exception 'FAIL before/after step counts differ';
  end if;
  if v_diff <> 0 then raise exception 'FAIL % staff/service/anon results differ after sec4',v_diff; end if;
  if coalesce((select val from _sec3_out where phase='after' and step='anon_storefront'),'[]') not like '%ZZ-SEC3-001%' then
    raise exception 'FAIL anon storefront did not show the public part';
  end if;
  if (select val from _sec3_out where phase='after' and step='photos_staff_read')::int < 1
     or (select val from _sec3_out where phase='after' and step='photos_staff_update') <> '1'
     or (select val from _sec3_out where phase='after' and step='photos_staff_delete') <> '1' then
    raise exception 'FAIL staff part-photos access';
  end if;
  raise notice 'PASS staff flows for all 8 RPCs, service_role web submit, and anon storefront match before sec4';
end $$;

\i schema/sec4_revoke_service_role_rpcs_rollback.sql
insert into _sec3_snap values ('rollback', pg_temp.sec3_catalog_md5());
\i schema/sec4_revoke_service_role_rpcs_rollback.sql
insert into _sec3_snap values ('rollback_2', pg_temp.sec3_catalog_md5());

do $$
declare v text; b text;
begin
  select catalog_md5 into b from _sec3_snap where stage='before';
  for v in select catalog_md5 from _sec3_snap where stage in ('rollback','rollback_2') loop
    if v <> b then raise exception 'FAIL rollback md5 % <> before %',v,b; end if;
  end loop;
  raise notice 'PASS sec4 rollback twice: catalog md5 exactly matches before (%)',b;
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
    raise exception 'FAIL after sec4 rollback after-check: got %, expected 8|8|0|4|4|0|t|t', v;
  end if;
  raise notice 'PASS after sec4 rollback after-check = %', v;
end $check$;


do $$
declare v_msg text;
begin
  if (select count(*) from _sec4_functions where has_function_privilege('service_role',oid,'EXECUTE')) <> 8 then
    raise exception 'FAIL rollback did not restore service_role on all 8';
  end if;
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  begin
    execute 'set local role service_role';
    perform public.shop_next_doc_number('packing_list');
  exception when others then
    get stacked diagnostics v_msg=message_text;
  end;
  execute 'reset role';
  if v_msg is distinct from 'Only signed-in staff can get the next document number.' then
    raise exception 'FAIL restored service_role call got %',coalesce(v_msg,'<no error>');
  end if;
  raise notice 'PASS rollback restores service_role EXECUTE; sec3 staff checks remain';
end $$;
