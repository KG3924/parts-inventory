-- SEC5 local PG17 tests. Throwaway Postgres only. No live Supabase. ZZ names only.
-- Prerequisites: schema/tests/sec_bootstrap.sql and the full schema through sec3.
-- This test applies schema/sec1_after_merge.sql first, which drops the old
-- public.set_staff_password(text, text), as on live.
-- Matches live before sec4. A second run after sec4 checks the 8 sec4 grants stay as sec4 left them.
-- Run from the repo root:
--   psql -d sec5_test -X -q -v ON_ERROR_STOP=1 -f schema/tests/sec5_grant_hygiene.test.sql

\set ON_ERROR_STOP on

-- Match live: drop the old email-based password function before taking the baseline.
\i schema/sec1_after_merge.sql
do $$
begin
  if pg_catalog.to_regprocedure('public.set_staff_password(text, text)') is not null then
    raise exception 'FAIL old public.set_staff_password(text, text) still exists';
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


-- ---------------------------------------------------------------------------
-- SEC5 checks
-- ---------------------------------------------------------------------------

create or replace function pg_temp.sec5_catalog_md5()
returns text language sql as $$
  select md5(
    coalesce((select string_agg(n.nspname||'.'||p.proname||'|'||pg_get_function_identity_arguments(p.oid)||'|'||coalesce(array_to_string(p.proacl,','),'')||'|'||md5(coalesce(p.prosrc,'')), E'\n' order by n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))
      from pg_proc p join pg_namespace n on n.oid=p.pronamespace
      where n.nspname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'.'||c.relname||'|'||c.relkind::text||'|'||coalesce(array_to_string(c.relacl,','),''), E'\n' order by n.nspname, c.relname, c.relkind)
      from pg_class c join pg_namespace n on n.oid=c.relnamespace
      where n.nspname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(schemaname||'|'||tablename||'|'||policyname||'|'||cmd||'|'||array_to_string(roles,',')||'|'||coalesce(qual,'')||'|'||coalesce(with_check,''), E'\n' order by schemaname, tablename, policyname)
      from pg_policies),'')
    || '||' ||
    coalesce((select string_agg(d.defaclrole::text||'|'||d.defaclnamespace::text||'|'||d.defaclobjtype::text||'|'||array_to_string(d.defaclacl,','), E'\n' order by d.defaclrole, d.defaclnamespace, d.defaclobjtype)
      from pg_default_acl d),'')
  );
$$;

create temp table _sec5_snap (stage text primary key, catalog_md5 text not null);
create temp table _sec5_sec4 (sig text primary key, acl text);
insert into _sec5_sec4
select x.sig, coalesce(array_to_string(p.proacl, ','), '')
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
join pg_proc p on p.oid = to_regprocedure(x.sig);

-- Local auth stub lacks the session tables the password function clears.
create table if not exists auth.sessions (user_id uuid);
create table if not exists auth.refresh_tokens (user_id text);

insert into _sec5_snap values ('before', pg_temp.sec5_catalog_md5());

select pg_temp.sec3_staff_stock('before');
select pg_temp.sec3_staff_flows('before');
select pg_temp.sec3_service_flow('before');
select pg_temp.sec3_anon_flow('before');

\i schema/sec5_grant_hygiene.sql
insert into _sec5_snap values ('install_1', pg_temp.sec5_catalog_md5());
\i schema/sec5_grant_hygiene.sql
insert into _sec5_snap values ('install_2', pg_temp.sec5_catalog_md5());

do $$
begin
  if (select catalog_md5 from _sec5_snap where stage = 'install_1')
     <> (select catalog_md5 from _sec5_snap where stage = 'install_2') then
    raise exception 'FAIL install twice changed the catalog';
  end if;
  if (select catalog_md5 from _sec5_snap where stage = 'before')
     = (select catalog_md5 from _sec5_snap where stage = 'install_1') then
    raise exception 'FAIL install did not change anything';
  end if;
  if exists (
    select 1 from _sec5_sec4 b
    join pg_proc p on p.oid = to_regprocedure(b.sig)
    where coalesce(array_to_string(p.proacl, ','), '') <> b.acl
  ) then
    raise exception 'FAIL sec5 changed a sec4 shop RPC grant';
  end if;
  raise notice 'PASS sec5 install twice is a no-op; sec4 shop RPC grants unchanged';
end $$;

select current_database() as sec_db, current_setting('port') as sec_port, current_user as sec_user \gset
\setenv PGDATABASE :sec_db
\setenv PGPORT :sec_port
\setenv PGUSER :sec_user
\set sec_check_result `psql -X -q -At -v ON_ERROR_STOP=1 -f schema/sec5_grant_hygiene_after_check.sql`
select set_config('sec.check_result', :'sec_check_result', false) \g /dev/null

do $$
declare v text := current_setting('sec.check_result');
begin
  if v is distinct from '0|0|0|27|0|8|8|0|8|t|0' and v is distinct from '0|0|0|27|0|8|8|0|0|t|0' then
    raise exception 'FAIL sec5 after-check: got %', v;
  end if;
  raise notice 'PASS sec5 after-check = %', v;
end $$;

-- Staff customer insert maintains the expression index on shop_customer_key,
-- and staff can still change stock, which fires inventory_guard_qty.
do $$
declare
  v_staff uuid := pg_temp.sec3_id('staff');
  v_id uuid;
  v_n int;
begin
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_staff, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  insert into public.customers (name) values ('ZZ Sec5 Customer') returning id into v_id;
  update public.customers set name = 'ZZ Sec5 Customer Two' where id = v_id;
  execute 'reset role';
  raise notice 'PASS staff customer insert and update still work';
end $$;

select pg_temp.sec3_staff_stock('after');
select pg_temp.sec3_staff_flows('after');
select pg_temp.sec3_service_flow('after');
select pg_temp.sec3_anon_flow('after');

do $$
declare r record; v_diff int := 0;
begin
  for r in
    select b.step, b.val as before_val, a.val as after_val
    from _sec3_out b join _sec3_out a on a.step = b.step and a.phase = 'after'
    where b.phase = 'before'
  loop
    if pg_temp.sec3_norm(r.before_val) is distinct from pg_temp.sec3_norm(r.after_val) then
      v_diff := v_diff + 1;
      raise warning 'DIFF %: % vs %', r.step, r.before_val, r.after_val;
    end if;
  end loop;
  if v_diff <> 0 then
    raise exception 'FAIL % staff/service/anon results differ after sec5', v_diff;
  end if;
  if coalesce((select val from _sec3_out where phase = 'after' and step = 'anon_storefront'), '[]') not like '%ZZ-SEC3-001%' then
    raise exception 'FAIL anon storefront did not show the public part';
  end if;
  raise notice 'PASS staff flows, service_role web submit, and anon storefront match before sec5';
end $$;

-- Stock takes are written by the definer approve path.
do $$
declare v_n int;
begin
  select count(*) into v_n from public.invoice_stock_takes;
  if v_n < 1 then
    raise exception 'FAIL invoice approve wrote no invoice_stock_takes rows';
  end if;
  raise notice 'PASS invoice stock takes recorded (%)', v_n;
end $$;

-- service_role staff-password and sign-in lookup still work.
do $$
declare
  v_email text;
begin
  execute 'set local role service_role';
  v_email := public.shop_staff_email('ZZ Staff');
  perform public.set_staff_password_by_name('ZZ Staff', 'zz-password-1');
  execute 'reset role';
  if v_email is distinct from 'zz-staff@example.test' then
    raise exception 'FAIL shop_staff_email returned %', coalesce(v_email, '<null>');
  end if;
  if not exists (select 1 from auth.users where email = 'zz-staff@example.test' and encrypted_password is not null) then
    raise exception 'FAIL set_staff_password_by_name did not set a password';
  end if;
  raise notice 'PASS service_role staff-password and staff email lookup still work';
end $$;

-- Direct calls that sec5 revoked are denied.
do $$
declare
  v_state text;
  v_msg text;
begin
  begin
    execute 'set local role service_role';
    perform public.shop_take_number('Q-S');
  exception when others then
    get stacked diagnostics v_msg = message_text, v_state = returned_sqlstate;
  end;
  execute 'reset role';
  if v_state is distinct from '42501' then
    raise exception 'FAIL service_role shop_take_number got % %', v_state, v_msg;
  end if;

  begin
    execute 'set local role authenticated';
    perform public.inventory_guard_qty();
  exception when others then
    get stacked diagnostics v_msg = message_text, v_state = returned_sqlstate;
  end;
  execute 'reset role';
  if v_state is distinct from '42501' then
    raise exception 'FAIL authenticated inventory_guard_qty got % %', v_state, v_msg;
  end if;
  raise notice 'PASS revoked direct calls are denied';
end $$;

-- Owner vessels refresh: dry run and apply.
do $$
declare
  b uuid := 'bbbbbbbb-0000-4000-8000-000000000005';
  v_dry jsonb;
  v_res jsonb;
begin
  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b, 'ZZ Sec5 Batch', '{"vessels_summary":"sha-sec5"}'::jsonb, 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard, aliases, contacts)
  values (b, 1, 'ZZ-SEC5-V1', 'ZZ Sec5 Vessel', 'vessel', 'H501', 'ZZ Yard', '', '');

  v_dry := vessels.ves10_run_refresh(b, '{"dry_run": true}'::jsonb);
  if coalesce(v_dry ->> 'status', '') not in ('validated', 'dry_run', 'applied') and coalesce((v_dry ->> 'passed')::boolean, false) is not true then
    raise exception 'FAIL vessels dry run: %', v_dry;
  end if;
  v_res := vessels.ves10_run_refresh(b);
  if not coalesce((v_res ->> 'passed')::boolean, false) or (v_res ->> 'status') <> 'applied' then
    raise exception 'FAIL vessels apply: %', v_res;
  end if;
  if not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-SEC5-V1') then
    raise exception 'FAIL vessels apply did not create the vessel';
  end if;
  raise notice 'PASS owner vessels refresh dry run and apply';
end $$;

\i schema/sec5_grant_hygiene_rollback.sql
insert into _sec5_snap values ('rollback', pg_temp.sec5_catalog_md5());
\i schema/sec5_grant_hygiene_rollback.sql
insert into _sec5_snap values ('rollback_2', pg_temp.sec5_catalog_md5());

do $$
declare b text;
begin
  select catalog_md5 into b from _sec5_snap where stage = 'before';
  if (select catalog_md5 from _sec5_snap where stage = 'rollback') <> b
     or (select catalog_md5 from _sec5_snap where stage = 'rollback_2') <> b then
    raise exception 'FAIL rollback md5 % / % <> before %',
      (select catalog_md5 from _sec5_snap where stage = 'rollback'),
      (select catalog_md5 from _sec5_snap where stage = 'rollback_2'),
      b;
  end if;
  raise notice 'PASS sec5 rollback twice: catalog md5 exactly matches before (%)', b;
end $$;
