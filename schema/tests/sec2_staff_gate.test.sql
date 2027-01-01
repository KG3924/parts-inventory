-- SEC2 local PG17 tests. Throwaway Postgres only. No live Supabase. ZZ names only.
--
-- Prerequisites: full schema loaded in run order through V10b (including
-- auth_lock_after_merge, c1_customer_list, co1_company_numbering, sv1_save_quote,
-- a2_approve_invoice, po5_saved_pos, web1/web2/web3, ves1..ves10b) BEFORE
-- installing schema/sec2_staff_gate.sql.
--
-- Note: CRM functions from unmerged PRs #94/#98 are not on main yet and are
-- skipped here.
--
-- Load schema/tests/sec_bootstrap.sql first to mirror Supabase default function grants.
--
-- Run with:
--   psql -d sec_test -X -v ON_ERROR_STOP=1 -f schema/tests/sec2_staff_gate.test.sql

\set ON_ERROR_STOP on

-- The preflight tests start a separate local psql session on the same database,
-- so run from the repo root with psql on PATH.
create temp table _sec2_snap (
  stage text primary key,
  catalog_md5 text not null
);

create or replace function pg_temp.sec2_catalog_md5()
returns text
language sql
as $$
  select md5(
    coalesce((
      select string_agg(
        schemaname||'|'||tablename||'|'||policyname||'|'||permissive||'|'||
        array_to_string(roles,',')||'|'||cmd||'|'||coalesce(qual,'')||'|'||coalesce(with_check,''),
        E'
' order by schemaname, tablename, policyname
      )
      from pg_policies
      where schemaname = 'public'
    ), '')
    || '||' ||
    coalesce((
      select string_agg(
        p.proname||'|'||pg_get_function_identity_arguments(p.oid)||'|'||
        p.prosecdef::text||'|'||p.provolatile::text||'|'||
        coalesce(array_to_string(p.proconfig,','),'')||'|'||
        coalesce(pg_get_functiondef(p.oid),'')||'|'||
        coalesce(array_to_string(p.proacl,','),''),
        E'
' order by p.proname, pg_get_function_identity_arguments(p.oid)
      )
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public'
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
    ), '')
  );
$$;

-- Record pre-install snapshot
insert into _sec2_snap (stage, catalog_md5) values ('before', pg_temp.sec2_catalog_md5());

-- Seed ZZ baseline data BEFORE install so we can also compare vessel_search / vessel_detail before & after.
create temp table _sec2_ids (
  k text primary key,
  v uuid not null
);

do $$
declare
  v_staff_a uuid := '11111111-1111-4111-8111-111111111111';
  v_staff_b uuid := '22222222-2222-4222-8222-222222222222';
  v_nonstaff uuid := '33333333-3333-4333-8333-333333333333';
  v_inv_id uuid;
  v_cust_id uuid;
  v_quote_id uuid;
  v_ql_id uuid;
  v_pl_id uuid;
  v_pll_id uuid;
  v_invoice_id uuid;
  v_il_id uuid;
  v_po_id uuid;
  v_pol_id uuid;
  v_wqr_id uuid;
  v_wqrl_id uuid;
  v_adj_id uuid;
  v_ph_id uuid;
  v_cl_id uuid;
  v_vessel_id uuid;
  v_batch_id uuid;
begin
  insert into _sec2_ids (k, v) values
    ('staff_a', v_staff_a),
    ('staff_b', v_staff_b),
    ('nonstaff', v_nonstaff);

  -- Only staff exist before install. The non-staff account is added after
  -- install, as if it were created later, to prove the policies still block it.
  insert into auth.users (id, email) values
    (v_staff_a, 'zz-staff-a@example.test'),
    (v_staff_b, 'zz-staff-b@example.test')
  on conflict (id) do nothing;

  insert into public.profiles (id, full_name, email) values
    (v_staff_a, 'ZZ Staff A', 'zz-staff-a@example.test'),
    (v_staff_b, 'ZZ Staff B', 'zz-staff-b@example.test')
  on conflict (id) do nothing;

  insert into public.app_settings (key, value) values
    ('zz_test_setting', 'zz_val'),
    ('web_storefront_categories', '["ZZ Cat"]')
  on conflict (key) do update set value = excluded.value;

  insert into public.app_lookups (kind, value)
  values ('zz_kind', 'ZZ Lookup Val')
  on conflict do nothing;

  insert into public.inventory (
    part_number, name, category, qty, buy_price, sell_price,
    is_active, show_on_website, web_description, web_fits, web_lead_time
  ) values (
    'ZZ-SEC-001', 'ZZ Sec Test Part', 'ZZ Cat', 10, 5.00, 12.00,
    true, true, 'ZZ Public Desc', 'ZZ Hull', '1 week'
  ) returning id into v_inv_id;
  insert into _sec2_ids (k, v) values ('inventory', v_inv_id);

  insert into public.inventory_adjustments (inventory_id, part_number, name, action, qty_before, qty_after, changed_by, details)
  values (v_inv_id, 'ZZ-SEC-001', 'ZZ Sec Test Part', 'add', 9, 10, 'ZZ Staff A', 'ZZ seed')
  returning id into v_adj_id;
  insert into _sec2_ids (k, v) values ('adjustment', v_adj_id);

  insert into public.inventory_price_history (inventory_id, part_number, name, buy_price, sell_price, note)
  values (v_inv_id, 'ZZ-SEC-001', 'ZZ Sec Test Part', 5.00, 12.00, 'ZZ seed')
  returning id into v_ph_id;
  insert into _sec2_ids (k, v) values ('price_history', v_ph_id);

  insert into public.inventory_cost_layers (inventory_id, part_number, qty_original, qty_remaining, unit_cost, source)
  values (v_inv_id, 'ZZ-SEC-001', 10, 10, 5.00, 'ZZ seed')
  returning id into v_cl_id;
  insert into _sec2_ids (k, v) values ('cost_layer', v_cl_id);

  insert into public.customers (name, phone, email, notes)
  values ('ZZ Test Marine', '555-0100', 'zz-cust@example.test', 'ZZ seed')
  returning id into v_cust_id;
  insert into _sec2_ids (k, v) values ('customer', v_cust_id);

  insert into public.document_counters (doc_type, year, last_value)
  values ('zz_counter', 2027, 1)
  on conflict do nothing;

  -- Bypass co1_number trigger only for the superuser seed row via local GUC
  perform set_config('inmar.co1_number', 'on', true);
  insert into public.quotes (number, company, customer_id, customer_name, status, created_by)
  values ('Q-S00099', 'S', v_cust_id, 'ZZ Test Marine', 'draft', 'ZZ Staff A')
  returning id into v_quote_id;
  perform set_config('inmar.co1_number', '', true);
  insert into _sec2_ids (k, v) values ('quote', v_quote_id);

  insert into public.quote_lines (quote_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_quote_id, 1, v_inv_id, 'ZZ-SEC-001', 'ZZ Sec Test Part', 1, 12.00)
  returning id into v_ql_id;
  insert into _sec2_ids (k, v) values ('quote_line', v_ql_id);

  insert into public.packing_lists (number, customer_name)
  values ('ZZ-PL-0001', 'ZZ Test Marine')
  returning id into v_pl_id;
  insert into _sec2_ids (k, v) values ('packing_list', v_pl_id);

  insert into public.packing_list_lines (packing_list_id, line_no, part_number, name, qty)
  values (v_pl_id, 1, 'ZZ-SEC-001', 'ZZ Sec Test Part', 1)
  returning id into v_pll_id;
  insert into _sec2_ids (k, v) values ('packing_list_line', v_pll_id);

  insert into public.invoices (number, company, customer_id, customer_name, status, subtotal, total, prepared_by)
  values (null, 'S', v_cust_id, 'ZZ Test Marine', 'draft', 12.00, 12.00, 'ZZ Staff A')
  returning id into v_invoice_id;
  insert into _sec2_ids (k, v) values ('invoice', v_invoice_id);

  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_invoice_id, 1, v_inv_id, 'ZZ-SEC-001', 'ZZ Sec Test Part', 1, 12.00)
  returning id into v_il_id;
  insert into _sec2_ids (k, v) values ('invoice_line', v_il_id);

  perform set_config('inmar.po5_write', 'on', true);
  insert into public.purchase_orders (company, number, status, po_date, recipient, created_by)
  values ('S', 'P-S00001', 'open', current_date, 'ZZ Vendor', v_staff_a)
  returning id into v_po_id;
  perform set_config('inmar.po5_write', '', true);
  insert into _sec2_ids (k, v) values ('po', v_po_id);

  insert into public.purchase_order_lines (purchase_order_id, line_no, part_number, name, qty, unit_price)
  values (v_po_id, 1, 'ZZ-SEC-001', 'ZZ Sec Test Part', 1, 5.00)
  returning id into v_pol_id;
  insert into _sec2_ids (k, v) values ('po_line', v_pol_id);

  insert into public.web_quote_requests (
    client_request_id, content_hash, name, email, status
  ) values (
    gen_random_uuid(), 'zz-hash-1', 'ZZ Web Buyer', 'zz-web@example.test', 'new'
  ) returning id into v_wqr_id;
  insert into _sec2_ids (k, v) values ('web_req', v_wqr_id);

  insert into public.web_quote_request_lines (request_id, line_no, part_number, qty)
  values (v_wqr_id, 1, 'ZZ-SEC-001', 2)
  returning id into v_wqrl_id;
  insert into _sec2_ids (k, v) values ('web_req_line', v_wqrl_id);

  -- Minimal ZZ vessel fixture for vessel_search & vessel_detail parity check
  insert into vessels.import_batch (source_label, notes)
  values ('zz-sec2', 'ZZ test batch')
  returning id into v_batch_id;

  insert into vessels.vessel (vessel_key, name, level, is_active, batch_id)
  values ('zz-sec-vessel', 'ZZ Sec Vessel', 'vessel', true, v_batch_id)
  returning id into v_vessel_id;
  insert into _sec2_ids (k, v) values ('vessel', v_vessel_id);

  insert into vessels.search_term (vessel_id, term_kind, term_text, origin, batch_id)
  values (v_vessel_id, 'name', 'ZZ Sec Vessel', 'import', v_batch_id);
end $$;

-- Capture pre-install vessel_search, vessel_detail, and anon storefront_parts baseline
create temp table _sec2_baseline (
  k text primary key,
  val text not null
);

do $$
declare
  v_staff_a uuid := (select v from _sec2_ids where k = 'staff_a');
  v_vessel_id uuid := (select v from _sec2_ids where k = 'vessel');
  v_vs text;
  v_vd text;
  v_sf text;
begin
  perform set_config('request.jwt.claim.sub', v_staff_a::text, true);
  perform set_config('request.jwt.claim.email', 'zz-staff-a@example.test', true);
  execute 'set local role authenticated';
  select coalesce(jsonb_agg(to_jsonb(r) order by r.vessel_id)::text, '[]')
    into v_vs from public.vessel_search('ZZ Sec', 10) r;
  select coalesce(public.vessel_detail(v_vessel_id)::text, 'null') into v_vd;
  execute 'reset role';

  execute 'set local role anon';
  select coalesce(jsonb_agg(to_jsonb(s) order by s.part_number)::text, '[]')
    into v_sf from public.storefront_parts s;
  execute 'reset role';

  insert into _sec2_baseline (k, val) values
    ('vessel_search', v_vs),
    ('vessel_detail', v_vd),
    ('storefront_parts', v_sf);
end $$;

-- 0. Preflight: run the real migration file in a separate local psql session.
--    An orphan account must stop it before any change.
insert into auth.users (id, email)
select v, 'zz-outsider@example.test' from _sec2_ids where k = 'nonstaff';

\set sec2_preflight_result `psql -X -q -v ON_ERROR_STOP=1 -d :DBNAME -f schema/sec2_staff_gate.sql 2>&1; echo rc=$?`
select set_config('sec2.test_result', :'sec2_preflight_result', false);

do $$
declare
  r text := current_setting('sec2.test_result');
begin
  if position('SEC2 stopped before any change: 1 of 3 account(s) have no staff profile.' in r) = 0
     or position('rc=3' in r) = 0 then
    raise exception 'FAIL preflight did not stop on an orphan account: %', r;
  end if;
  if position('zz-outsider@example.test' in r) > 0
     or position((select v::text from _sec2_ids where k = 'nonstaff') in r) > 0 then
    raise exception 'FAIL preflight message exposed an email or id';
  end if;
  if pg_temp.sec2_catalog_md5() <> (select catalog_md5 from _sec2_snap where stage = 'before')
     or to_regprocedure('public.is_staff()') is not null then
    raise exception 'FAIL preflight failure changed the catalog';
  end if;
  raise notice 'PASS 0a: preflight stopped on an orphan account, counts only, catalog unchanged';
end $$;

-- Remove the orphan. Now every account has a profile: the real file passes.
delete from auth.users where id = (select v from _sec2_ids where k = 'nonstaff');

\set sec2_preflight_result `psql -X -q -v ON_ERROR_STOP=1 -d :DBNAME -f schema/sec2_staff_gate.sql 2>&1; echo rc=$?`
select set_config('sec2.test_result', :'sec2_preflight_result', false);

do $$
declare
  r text := current_setting('sec2.test_result');
begin
  if position('SEC2 preflight passed: all 2 account(s) have a staff profile.' in r) = 0
     or position('rc=0' in r) = 0
     or to_regprocedure('public.is_staff()') is null then
    raise exception 'FAIL preflight did not pass when every account has a profile: %', r;
  end if;
  raise notice 'PASS 0b: preflight passed and installed when every account has a profile';
end $$;

-- Undo that install so the normal install-twice and rollback tests start clean.
\i schema/sec2_staff_gate_rollback.sql

-- Local database without auth.users: skipped with a NOTICE.
alter table auth.users rename to sec2_test_users_hidden;
\set sec2_preflight_result `psql -X -q -v ON_ERROR_STOP=1 -d :DBNAME -f schema/sec2_staff_gate.sql 2>&1; echo rc=$?`
alter table auth.sec2_test_users_hidden rename to users;
select set_config('sec2.test_result', :'sec2_preflight_result', false);

do $$
declare
  r text := current_setting('sec2.test_result');
begin
  if position('SEC2 preflight skipped: auth.users does not exist' in r) = 0
     or position('rc=0' in r) = 0 then
    raise exception 'FAIL preflight did not skip when auth.users is missing: %', r;
  end if;
  raise notice 'PASS 0c: preflight skipped with a NOTICE when auth.users is missing';
end $$;
\i schema/sec2_staff_gate_rollback.sql

-- 1. Install schema/sec2_staff_gate.sql twice and prove idempotency
\i schema/sec2_staff_gate.sql
insert into _sec2_snap (stage, catalog_md5) values ('install_1', pg_temp.sec2_catalog_md5());

\i schema/sec2_staff_gate.sql
insert into _sec2_snap (stage, catalog_md5) values ('install_2', pg_temp.sec2_catalog_md5());

do $$
declare
  m1 text := (select catalog_md5 from _sec2_snap where stage = 'install_1');
  m2 text := (select catalog_md5 from _sec2_snap where stage = 'install_2');
begin
  if m1 <> m2 then
    raise exception 'FAIL idempotency: install_1 (%) <> install_2 (%)', m1, m2;
  end if;
  raise notice 'PASS 1: idempotency verified (md5=%)', m1;
end $$;

-- Add the non-staff account after install, as if it were created later.
insert into auth.users (id, email)
select v, 'zz-outsider@example.test' from _sec2_ids where k = 'nonstaff';

-- 2. Verify after-check assertions
do $$
declare
  r record;
begin
  with shop_tables(relname) as (
    values
      ('inventory'),('inventory_adjustments'),('inventory_price_history'),
      ('inventory_cost_layers'),('app_settings'),('app_lookups'),
      ('customers'),('quotes'),('quote_lines'),('document_counters'),
      ('packing_lists'),('packing_list_lines'),('invoices'),('invoice_lines'),
      ('purchase_orders'),('purchase_order_lines'),
      ('web_quote_requests'),('web_quote_request_lines')
  )
  select
    (select count(*) from pg_policies
     where schemaname = 'public' and 'authenticated' = any(roles)
       and (coalesce(qual,'') = 'true' or coalesce(with_check,'') = 'true')) as true_cnt,
    (select count(*) from pg_policies p join shop_tables s on s.relname = p.tablename
     where p.schemaname = 'public' and 'authenticated' = any(p.roles)
       and ((p.cmd in ('SELECT','DELETE') and p.qual like '%is_staff()%')
         or (p.cmd = 'INSERT' and p.with_check like '%is_staff()%')
         or (p.cmd = 'UPDATE' and p.qual like '%is_staff()%' and p.with_check like '%is_staff()%'))) as gated_cnt,
    (to_regprocedure('public.is_staff()') is not null) as fn_exists,
    coalesce((select not p.prosecdef and p.provolatile = 's'
      and 'search_path=pg_catalog, pg_temp' = any(p.proconfig)
      from pg_proc p where p.oid = to_regprocedure('public.is_staff()')), false) as fn_attrs,
    coalesce((select has_function_privilege('authenticated', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and not has_function_privilege('service_role', p.oid, 'EXECUTE')
      from pg_proc p where p.oid = to_regprocedure('public.is_staff()')), false) as fn_grants
  into r;

  if r.true_cnt <> 0 then
    raise exception 'FAIL after-check: true_auth_policies_public = % (expected 0)', r.true_cnt;
  end if;
  if r.gated_cnt <> 64 then
    raise exception 'FAIL after-check: gated_shop_policies = % (expected 64)', r.gated_cnt;
  end if;
  if not (r.fn_exists and r.fn_attrs and r.fn_grants) then
    raise exception 'FAIL after-check: is_staff check failed (%/%/%)', r.fn_exists, r.fn_attrs, r.fn_grants;
  end if;
  raise notice 'PASS 2: after-check invariants verified (true=0, gated=64)';
end $$;

-- 3. Non-staff authenticated session: 0 rows on ALL 18 shop tables + profiles, and ALL writes rejected / 0 rows affected
do $$
declare
  v_nonstaff uuid := (select v from _sec2_ids where k = 'nonstaff');
  v_inv_id uuid := (select v from _sec2_ids where k = 'inventory');
  v_quote_id uuid := (select v from _sec2_ids where k = 'quote');
  v_pl_id uuid := (select v from _sec2_ids where k = 'packing_list');
  v_invoice_id uuid := (select v from _sec2_ids where k = 'invoice');
  v_po_id uuid := (select v from _sec2_ids where k = 'po');
  v_wqr_id uuid := (select v from _sec2_ids where k = 'web_req');
  v_vessel_id uuid := (select v from _sec2_ids where k = 'vessel');
  v_tbl text;
  v_cnt bigint;
  v_rows bigint;
  v_blocked boolean;
begin
  perform set_config('request.jwt.claim.sub', v_nonstaff::text, true);
  perform set_config('request.jwt.claim.email', 'zz-outsider@example.test', true);
  execute 'set local role authenticated';

  if public.is_staff() is not false then
    raise exception 'FAIL non-staff: is_staff() returned %', public.is_staff();
  end if;

  -- 3a. SELECT returns 0 rows on profiles + all 18 shop tables
  foreach v_tbl in array array[
    'profiles',
    'inventory','inventory_adjustments','inventory_price_history','inventory_cost_layers',
    'app_settings','app_lookups','customers','quotes','quote_lines','document_counters',
    'packing_lists','packing_list_lines','invoices','invoice_lines',
    'purchase_orders','purchase_order_lines','web_quote_requests','web_quote_request_lines'
  ]
  loop
    execute format('select count(*) from public.%I', v_tbl) into v_cnt;
    if v_cnt <> 0 then
      raise exception 'FAIL non-staff SELECT on public.% returned % rows (expected 0)', v_tbl, v_cnt;
    end if;
  end loop;

  -- 3b. UPDATE affects 0 rows (or raises 42501) on all 18 shop tables + profiles
  foreach v_tbl in array array[
    'profiles',
    'inventory','inventory_adjustments','inventory_price_history','inventory_cost_layers',
    'app_settings','app_lookups','customers','quotes','quote_lines','document_counters',
    'packing_lists','packing_list_lines','invoices','invoice_lines',
    'purchase_orders','purchase_order_lines','web_quote_requests','web_quote_request_lines'
  ]
  loop
    begin
      if v_tbl = 'app_settings' then
        update public.app_settings set value = 'hacked';
      elsif v_tbl = 'document_counters' then
        update public.document_counters set last_value = 999;
      elsif v_tbl = 'profiles' then
        update public.profiles set full_name = 'Hacked';
      elsif v_tbl = 'inventory' then
        update public.inventory set name = 'Hacked';
      elsif v_tbl = 'inventory_adjustments' then
        update public.inventory_adjustments set details = 'Hacked';
      elsif v_tbl = 'inventory_price_history' then
        update public.inventory_price_history set note = 'Hacked';
      elsif v_tbl = 'inventory_cost_layers' then
        update public.inventory_cost_layers set source = 'Hacked';
      elsif v_tbl = 'app_lookups' then
        update public.app_lookups set value = 'Hacked';
      elsif v_tbl = 'customers' then
        update public.customers set notes = 'Hacked';
      elsif v_tbl = 'quotes' then
        update public.quotes set notes = 'Hacked';
      elsif v_tbl = 'quote_lines' then
        update public.quote_lines set name = 'Hacked';
      elsif v_tbl = 'packing_lists' then
        update public.packing_lists set notes = 'Hacked';
      elsif v_tbl = 'packing_list_lines' then
        update public.packing_list_lines set name = 'Hacked';
      elsif v_tbl = 'invoices' then
        update public.invoices set notes = 'Hacked';
      elsif v_tbl = 'invoice_lines' then
        update public.invoice_lines set name = 'Hacked';
      elsif v_tbl = 'purchase_orders' then
        update public.purchase_orders set notes = 'Hacked';
      elsif v_tbl = 'purchase_order_lines' then
        update public.purchase_order_lines set name = 'Hacked';
      elsif v_tbl = 'web_quote_requests' then
        update public.web_quote_requests set status = 'closed';
      elsif v_tbl = 'web_quote_request_lines' then
        update public.web_quote_request_lines set part_number = 'HACK';
      end if;
      get diagnostics v_rows = row_count;
      if v_rows <> 0 then
        raise exception 'FAIL non-staff UPDATE on public.% affected % rows', v_tbl, v_rows;
      end if;
    exception when insufficient_privilege then
      null;
    end;
  end loop;

  -- 3c. DELETE affects 0 rows (or raises 42501) on all 18 shop tables + profiles
  foreach v_tbl in array array[
    'profiles',
    'inventory','inventory_adjustments','inventory_price_history','inventory_cost_layers',
    'app_settings','app_lookups','customers','quotes','quote_lines','document_counters',
    'packing_lists','packing_list_lines','invoices','invoice_lines',
    'purchase_orders','purchase_order_lines','web_quote_requests','web_quote_request_lines'
  ]
  loop
    begin
      execute format('delete from public.%I', v_tbl);
      get diagnostics v_rows = row_count;
      if v_rows <> 0 then
        raise exception 'FAIL non-staff DELETE on public.% affected % rows', v_tbl, v_rows;
      end if;
    exception when insufficient_privilege then
      null;
    end;
  end loop;

  -- 3d. INSERT rejected (42501 RLS or privilege denied) on all 18 shop tables + profiles
  foreach v_tbl in array array[
    'profiles',
    'inventory','inventory_adjustments','inventory_price_history','inventory_cost_layers',
    'app_settings','app_lookups','customers','quotes','quote_lines','document_counters',
    'packing_lists','packing_list_lines','invoices','invoice_lines',
    'purchase_orders','purchase_order_lines','web_quote_requests','web_quote_request_lines'
  ]
  loop
    v_blocked := false;
    begin
      if v_tbl = 'profiles' then
        insert into public.profiles (id, full_name, email) values (v_nonstaff, 'ZZ Hack', 'h@example.test');
      elsif v_tbl = 'inventory' then
        insert into public.inventory (part_number, name) values ('ZZ-HACK', 'Hack');
      elsif v_tbl = 'inventory_adjustments' then
        insert into public.inventory_adjustments (inventory_id, action, details) values (v_inv_id, 'add', 'Hack');
      elsif v_tbl = 'inventory_price_history' then
        insert into public.inventory_price_history (inventory_id, part_number, name, buy_price) values (v_inv_id, 'ZZ-H', 'H', 1);
      elsif v_tbl = 'inventory_cost_layers' then
        insert into public.inventory_cost_layers (inventory_id, qty_original, qty_remaining, unit_cost) values (v_inv_id, 1, 1, 1);
      elsif v_tbl = 'app_settings' then
        insert into public.app_settings (key, value) values ('zz_hack', '1');
      elsif v_tbl = 'app_lookups' then
        insert into public.app_lookups (kind, value) values ('zz_hack', '1');
      elsif v_tbl = 'customers' then
        insert into public.customers (name) values ('ZZ Hack Cust');
      elsif v_tbl = 'quotes' then
        insert into public.quotes (number, company, customer_name) values ('Q-S99999', 'S', 'Hack');
      elsif v_tbl = 'quote_lines' then
        insert into public.quote_lines (quote_id, line_no, name) values (v_quote_id, 99, 'Hack');
      elsif v_tbl = 'document_counters' then
        insert into public.document_counters (doc_type, year, last_value) values ('zz_hack', 2027, 1);
      elsif v_tbl = 'packing_lists' then
        insert into public.packing_lists (number) values ('ZZ-PL-HACK');
      elsif v_tbl = 'packing_list_lines' then
        insert into public.packing_list_lines (packing_list_id, line_no, name) values (v_pl_id, 99, 'Hack');
      elsif v_tbl = 'invoices' then
        insert into public.invoices (number, company) values (null, 'S');
      elsif v_tbl = 'invoice_lines' then
        insert into public.invoice_lines (invoice_id, line_no, name) values (v_invoice_id, 99, 'Hack');
      elsif v_tbl = 'purchase_orders' then
        insert into public.purchase_orders (company, number, po_date) values ('S', 'P-S99999', current_date);
      elsif v_tbl = 'purchase_order_lines' then
        insert into public.purchase_order_lines (purchase_order_id, line_no, name, qty, unit_price) values (v_po_id, 99, 'Hack', 1, 1);
      elsif v_tbl = 'web_quote_requests' then
        insert into public.web_quote_requests (client_request_id, content_hash, name, email)
        values (gen_random_uuid(), 'zz-hack', 'Hack', 'h@example.test');
      elsif v_tbl = 'web_quote_request_lines' then
        insert into public.web_quote_request_lines (request_id, line_no, part_number, qty)
        values (v_wqr_id, 99, 'ZZ-HACK', 1);
      end if;
    exception when insufficient_privilege then
      v_blocked := true;
    end;
    if not v_blocked then
      raise exception 'FAIL non-staff INSERT on public.% unexpectedly succeeded!', v_tbl;
    end if;
  end loop;

  -- 3e. Non-staff gets 0 rows from vessel_search and NULL from vessel_detail
  select count(*) into v_cnt from public.vessel_search('ZZ Sec', 10);
  if v_cnt <> 0 then
    raise exception 'FAIL non-staff vessel_search returned % rows', v_cnt;
  end if;
  if public.vessel_detail(v_vessel_id) is not null then
    raise exception 'FAIL non-staff vessel_detail returned non-null';
  end if;

  execute 'reset role';
  raise notice 'PASS 3: non-staff blocked from reading and writing all 18 shop tables, profiles, and vessels';
end $$;

-- 4. Staff authenticated session: own-row profiles, full CRUD on shop tables, Quote Save numbering, Invoice Approve, Vessels parity
do $$
declare
  v_staff_a uuid := (select v from _sec2_ids where k = 'staff_a');
  v_inv_id uuid := (select v from _sec2_ids where k = 'inventory');
  v_cust_id uuid := (select v from _sec2_ids where k = 'customer');
  v_quote_id uuid := (select v from _sec2_ids where k = 'quote');
  v_invoice_id uuid := (select v from _sec2_ids where k = 'invoice');
  v_vessel_id uuid := (select v from _sec2_ids where k = 'vessel');
  v_tbl text;
  v_cnt bigint;
  v_new_id uuid;
  v_new_id2 uuid;
  v_saved jsonb;
  v_saved_qid uuid;
  v_approve jsonb;
  v_vs text;
  v_vd text;
  v_base_vs text := (select val from _sec2_baseline where k = 'vessel_search');
  v_base_vd text := (select val from _sec2_baseline where k = 'vessel_detail');
begin
  perform set_config('request.jwt.claim.sub', v_staff_a::text, true);
  perform set_config('request.jwt.claim.email', 'zz-staff-a@example.test', true);
  execute 'set local role authenticated';

  if public.is_staff() is not true then
    raise exception 'FAIL staff: is_staff() returned %', public.is_staff();
  end if;

  -- 4a. profiles returns ONLY own row (1 row, not Staff B)
  select count(*) into v_cnt from public.profiles;
  if v_cnt <> 1 then
    raise exception 'FAIL staff profiles count = % (expected 1 own row)', v_cnt;
  end if;

  -- 4b. Staff can SELECT every one of the 18 shop tables (>= 1 row seeded in each)
  foreach v_tbl in array array[
    'inventory','inventory_adjustments','inventory_price_history','inventory_cost_layers',
    'app_settings','app_lookups','customers','quotes','quote_lines','document_counters',
    'packing_lists','packing_list_lines','invoices','invoice_lines',
    'purchase_orders','purchase_order_lines','web_quote_requests','web_quote_request_lines'
  ]
  loop
    execute format('select count(*) from public.%I', v_tbl) into v_cnt;
    if v_cnt < 1 then
      raise exception 'FAIL staff SELECT on public.% returned % rows (expected >= 1)', v_tbl, v_cnt;
    end if;
  end loop;

  -- 4c. Staff CRUD on direct-CRUD tables
  insert into public.app_settings (key, value) values ('zz_staff_crud', 'v1');
  update public.app_settings set value = 'v2' where key = 'zz_staff_crud';
  delete from public.app_settings where key = 'zz_staff_crud';

  insert into public.app_lookups (kind, value) values ('zz_crud', 'v1');
  update public.app_lookups set value = 'v2' where kind = 'zz_crud' and value = 'v1';
  delete from public.app_lookups where kind = 'zz_crud' and value = 'v2';

  insert into public.customers (name, notes) values ('ZZ Staff CRUD Cust', 'n1') returning id into v_new_id;
  update public.customers set notes = 'n2' where id = v_new_id;
  delete from public.customers where id = v_new_id;

  insert into public.inventory (part_number, name, qty) values ('ZZ-CRUD-1', 'ZZ Crud Part', 2) returning id into v_new_id;
  update public.inventory set name = 'ZZ Crud Part 2' where id = v_new_id;

  insert into public.inventory_adjustments (inventory_id, action, details) values (v_new_id, 'add', 'r1') returning id into v_new_id2;
  update public.inventory_adjustments set details = 'r2' where id = v_new_id2;
  delete from public.inventory_adjustments where id = v_new_id2;

  insert into public.inventory_price_history (inventory_id, part_number, name, buy_price, note)
  values (v_new_id, 'ZZ-CRUD-1', 'ZZ Crud Part 2', 9.00, 'n1') returning id into v_new_id2;
  update public.inventory_price_history set note = 'n2' where id = v_new_id2;
  delete from public.inventory_price_history where id = v_new_id2;

  insert into public.inventory_cost_layers (inventory_id, qty_original, qty_remaining, unit_cost, source)
  values (v_new_id, 2, 2, 3.00, 's1') returning id into v_new_id2;
  update public.inventory_cost_layers set source = 's2' where id = v_new_id2;
  delete from public.inventory_cost_layers where id = v_new_id2;

  delete from public.inventory where id = v_new_id;

  -- quotes UPDATE (insert/delete remain revoked by co1)
  update public.quotes set notes = 'ZZ staff edit' where id = v_quote_id;

  -- quote_lines CRUD
  insert into public.quote_lines (quote_id, line_no, name, qty, unit_price)
  values (v_quote_id, 2, 'ZZ extra line', 1, 5.00) returning id into v_new_id;
  update public.quote_lines set name = 'ZZ extra line 2' where id = v_new_id;
  delete from public.quote_lines where id = v_new_id;

  -- packing_lists & packing_list_lines CRUD
  insert into public.packing_lists (number, customer_name)
  values ('ZZ-PL-CRUD', 'ZZ Test Marine') returning id into v_new_id;
  update public.packing_lists set notes = 'n2' where id = v_new_id;
  insert into public.packing_list_lines (packing_list_id, line_no, name, qty)
  values (v_new_id, 1, 'd1', 1) returning id into v_new_id2;
  update public.packing_list_lines set name = 'd2' where id = v_new_id2;
  delete from public.packing_list_lines where id = v_new_id2;
  delete from public.packing_lists where id = v_new_id;

  -- invoices & invoice_lines CRUD (on a draft invoice)
  insert into public.invoices (number, company, customer_name, status)
  values (null, 'S', 'ZZ Test Marine', 'draft') returning id into v_new_id;
  update public.invoices set notes = 'n2' where id = v_new_id;
  insert into public.invoice_lines (invoice_id, line_no, name, qty, unit_price)
  values (v_new_id, 1, 'd1', 1, 10.00) returning id into v_new_id2;
  update public.invoice_lines set name = 'd2' where id = v_new_id2;
  delete from public.invoice_lines where id = v_new_id2;
  delete from public.invoices where id = v_new_id;

  -- web_quote_requests & web_quote_request_lines CRUD
  insert into public.web_quote_requests (client_request_id, content_hash, name, email)
  values (gen_random_uuid(), 'zz-crud-hash', 'ZZ Web CRUD', 'zz-crud@example.test') returning id into v_new_id;
  update public.web_quote_requests set status = 'closed' where id = v_new_id;
  insert into public.web_quote_request_lines (request_id, line_no, part_number, qty)
  values (v_new_id, 1, 'ZZ-SEC-001', 1) returning id into v_new_id2;
  update public.web_quote_request_lines set qty = 3 where id = v_new_id2;
  delete from public.web_quote_request_lines where id = v_new_id2;
  delete from public.web_quote_requests where id = v_new_id;

  -- 4d. Quote Save numbering path (co1 shop_save_new_quote + sv1 shop_save_quote)
  v_saved := public.shop_save_new_quote(
    'S',
    jsonb_build_object(
      'customer_id', v_cust_id,
      'customer_name', 'ZZ Test Marine',
      'status', 'draft',
      'created_by', 'ZZ Staff A'
    ),
    jsonb_build_array(
      jsonb_build_object(
        'line_no', 1,
        'inventory_id', v_inv_id,
        'part_number', 'ZZ-SEC-001',
        'name', 'ZZ Sec Test Part',
        'qty', 1,
        'unit_price', 12.00
      )
    )
  );
  v_saved_qid := nullif(v_saved->>'id', '')::uuid;
  if v_saved_qid is null or coalesce(v_saved->>'number', '') = '' then
    raise exception 'FAIL staff shop_save_new_quote returned %', v_saved;
  end if;

  v_saved := public.shop_save_quote(
    v_saved_qid,
    jsonb_build_object('notes', 'ZZ updated via sv1'),
    jsonb_build_array(
      jsonb_build_object(
        'line_no', 1,
        'inventory_id', v_inv_id,
        'part_number', 'ZZ-SEC-001',
        'name', 'ZZ Sec Test Part',
        'qty', 2,
        'unit_price', 12.00
      )
    )
  );
  if nullif(v_saved->>'id', '')::uuid <> v_saved_qid then
    raise exception 'FAIL staff shop_save_quote returned %', v_saved;
  end if;

  -- 4e. Invoice Approve path (shop_approve_invoice)
  v_approve := public.shop_approve_invoice(v_invoice_id);
  if coalesce(v_approve->>'status', '') <> 'approved' then
    raise exception 'FAIL staff shop_approve_invoice returned %', v_approve;
  end if;

  -- 4f. vessel_search and vessel_detail parity with pre-install baseline
  select coalesce(jsonb_agg(to_jsonb(r) order by r.vessel_id)::text, '[]')
    into v_vs from public.vessel_search('ZZ Sec', 10) r;
  select coalesce(public.vessel_detail(v_vessel_id)::text, 'null') into v_vd;

  if v_vs <> v_base_vs then
    raise exception 'FAIL staff vessel_search mismatch: got % expected %', v_vs, v_base_vs;
  end if;
  if v_vd <> v_base_vd then
    raise exception 'FAIL staff vessel_detail mismatch: got % expected %', v_vd, v_base_vd;
  end if;

  execute 'reset role';
  raise notice 'PASS 4: staff CRUD, Quote Save numbering, Invoice Approve, own-row profiles, and Vessels parity verified';
end $$;

-- 5. Anon & storefront flows: storefront_parts identical, direct shop tables & is_staff() denied
do $$
declare
  v_sf text;
  v_base_sf text := (select val from _sec2_baseline where k = 'storefront_parts');
  v_tbl text;
  v_denied boolean;
begin
  execute 'set local role anon';

  select coalesce(jsonb_agg(to_jsonb(s) order by s.part_number)::text, '[]')
    into v_sf from public.storefront_parts s;
  if v_sf <> v_base_sf then
    raise exception 'FAIL anon storefront_parts mismatch: got % expected %', v_sf, v_base_sf;
  end if;

  -- is_staff() denied for anon
  v_denied := false;
  begin
    perform public.is_staff();
  exception when insufficient_privilege then
    v_denied := true;
  end;
  if not v_denied then
    raise exception 'FAIL anon could execute public.is_staff()';
  end if;

  -- Direct reads on shop tables + profiles denied for anon
  foreach v_tbl in array array['inventory', 'customers', 'profiles', 'web_quote_requests', 'quotes', 'invoices']
  loop
    v_denied := false;
    begin
      execute format('select count(*) from public.%I', v_tbl);
    exception when insufficient_privilege then
      v_denied := true;
    end;
    if not v_denied then
      raise exception 'FAIL anon could SELECT public.%', v_tbl;
    end if;
  end loop;

  execute 'reset role';
  raise notice 'PASS 5: anon storefront_parts unchanged; direct shop tables and is_staff() denied';
end $$;

-- 6. Rollback exactness: pg_policies + pg_proc md5 matches pre-install snapshot
\i schema/sec2_staff_gate_rollback.sql
insert into _sec2_snap (stage, catalog_md5) values ('rollback', pg_temp.sec2_catalog_md5());

do $$
declare
  m0 text := (select catalog_md5 from _sec2_snap where stage = 'before');
  mr text := (select catalog_md5 from _sec2_snap where stage = 'rollback');
begin
  if m0 <> mr then
    raise exception 'FAIL rollback md5 mismatch: before (%) <> rollback (%)', m0, mr;
  end if;
  raise notice 'PASS 6: rollback matches pre-install catalog md5 exactly (%)', mr;
end $$;
