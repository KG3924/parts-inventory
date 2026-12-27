-- PO5 saved purchase orders. Throwaway Postgres only. No live Supabase. ZZ names only.
--
-- Load order: the stubs in schema/tests/sv1_save_quote.test.sql, then the schema
-- files through schema/sv1_save_quote.sql, then schema/po5_saved_pos.sql twice,
-- then schema/co1_cutover_reset.sql twice, then this file.
-- The whole file runs inside begin; ... rollback;

begin;

create or replace function pg_temp.po5_snap()
returns jsonb
language sql
stable
as $$
  select pg_catalog.jsonb_build_object(
    'n', (select count(*) from public.inventory),
    'q', (select coalesce(sum(qty), 0) from public.inventory),
    'a', (select count(*) from public.inventory_adjustments),
    'c', (select count(*) from public.inventory_cost_layers))
$$;

savepoint po5_before_tables;
drop table if exists public.purchase_order_lines;
drop table if exists public.purchase_orders;
create temp table po5_missing as
  select * from inmar_admin.co1_cutover_reset('count only');
do $$
begin
  if not exists (
    select 1 from po5_missing
    where item = 'would clear purchase_orders (not there)' and how_many is null
  ) or not exists (
    select 1 from po5_missing
    where item = 'would clear purchase_order_lines (not there)' and how_many is null
  ) then
    raise exception 'FAIL count only before PO tables: %', (select string_agg(item || '=' || coalesce(how_many::text, 'null'), ', ') from po5_missing);
  end if;
  raise notice 'PASS count only before the PO tables exist';
end $$;
rollback to savepoint po5_before_tables;
drop table if exists po5_missing;

do $$
declare
  v_uid uuid := '33333333-3333-4333-8333-333333333333';
  v_part uuid;
  v_s uuid := '44444444-4444-4444-8444-444444444444';
  v_l uuid := '55555555-5555-4555-8555-555555555555';
  v_s2 uuid := '66666666-6666-4666-8666-666666666666';
  v_quote uuid;
  v_quote2 uuid;
  v_inv uuid;
  v_draft uuid;
  v_void_inv uuid;
  v_res jsonb;
  v_snap jsonb;
  v_msg text;
  v_line jsonb;
  v_po jsonb;
  v_qs integer;
  v_ps integer;
begin
  perform pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);
  perform pg_catalog.set_config('request.jwt.claim.email', 'zz-staff@example.test', true);
  insert into auth.users (id, email) values (v_uid, 'zz-staff@example.test');
  insert into public.profiles (id, full_name, email)
  values (v_uid, 'ZZ Staff', 'zz-staff@example.test');
  insert into public.customers (name) values ('ZZ Smoke') ;
  insert into public.inventory (part_number, name, qty, buy_price, sell_price)
  values ('ZZ-PART', 'ZZ widget', 5, 1, 5)
  returning id into v_part;

  v_line := pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
    'name', 'ZZ Smoke item', 'qty', 1, 'unit_price', 1.00));
  v_po := pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke');
  v_snap := pg_temp.po5_snap();

  v_res := public.shop_save_po(v_s, 'S', v_po, v_line);
  if v_res ->> 'number' is distinct from 'P-S00001' or (v_res ->> 'created') is distinct from 'true' then
    raise exception 'FAIL first S number: %', v_res;
  end if;
  v_res := public.shop_save_po(v_l, 'L', v_po, v_line);
  if v_res ->> 'number' is distinct from 'P-L00001' then
    raise exception 'FAIL first L number: %', v_res;
  end if;
  if (select last_value from public.shop_counters where counter = 'Q-S') <> 0
     or (select last_value from public.shop_counters where counter = 'Q-L') <> 0
     or (select last_value from public.shop_counters where counter = 'I-S') <> 0
     or (select last_value from public.shop_counters where counter = 'I-L') <> 0 then
    raise exception 'FAIL a quote or invoice counter moved';
  end if;
  if pg_temp.po5_snap() is distinct from v_snap then
    raise exception 'FAIL stock moved on the first numbers';
  end if;
  raise notice 'PASS first numbers P-S00001 and P-L00001';

  v_res := public.shop_save_po(v_s, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke Vendor'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'name', 'ZZ Smoke item', 'qty', 2, 'unit_price', 1.50)));
  if v_res ->> 'number' is distinct from 'P-S00001' or (v_res ->> 'created') is distinct from 'false' then
    raise exception 'FAIL resave took a new number: %', v_res;
  end if;
  select last_value into v_ps from public.shop_counters where counter = 'P-S';
  if v_ps is distinct from 1 then
    raise exception 'FAIL resave moved P-S to %', v_ps;
  end if;
  if pg_temp.po5_snap() is distinct from v_snap then
    raise exception 'FAIL stock moved on resave';
  end if;
  raise notice 'PASS the same id keeps P-S00001';

  v_res := public.shop_save_po(v_s, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke Vendor'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'inventory_id', v_part, 'part_number', 'ZZ-PART', 'name', 'ZZ widget',
      'qty', 1, 'unit_price', 1.50, 'vendor_part_number', 'ZZ-V-100')));
  if v_res ->> 'number' is distinct from 'P-S00001' then
    raise exception 'FAIL stock vendor resave changed the number: %', v_res;
  end if;
  if (select vendor_part_number from public.purchase_order_lines where purchase_order_id = v_s)
       is distinct from 'ZZ-V-100' then
    raise exception 'FAIL stock line vendor was not saved';
  end if;
  if (select unit_price from public.purchase_order_lines where purchase_order_id = v_s)
       is distinct from 1.50 then
    raise exception 'FAIL saved stock line price changed';
  end if;
  raise notice 'PASS a stock PO line can keep a vendor part #';

  begin
    perform public.shop_save_po(v_s, 'L', v_po, v_line);
    raise exception 'FAIL company change was allowed';
  exception when others then
    if sqlerrm is distinct from 'A saved PO keeps its company.' then
      raise exception 'FAIL company sentence: %', sqlerrm;
    end if;
  end;
  raise notice 'PASS company stays locked';

  begin
    perform public.shop_save_po(v_s2, 'S', v_po,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('name', 'ZZ Smoke item', 'qty', 1)));
    raise exception 'FAIL missing price was saved';
  exception when others then
    if sqlerrm is distinct from 'Line 1: add a price.' then
      raise exception 'FAIL price sentence: %', sqlerrm;
    end if;
  end;
  begin
    perform public.shop_save_po(v_s2, 'S', v_po,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('name', 'ZZ Smoke item', 'qty', 1.5, 'unit_price', 1)));
    raise exception 'FAIL fractional qty was saved';
  exception when others then
    if sqlerrm is distinct from 'Line 1: quantity must be a whole number above 0.' then
      raise exception 'FAIL qty sentence: %', sqlerrm;
    end if;
  end;
  begin
    perform public.shop_save_po(v_s2, 'S', v_po,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('name', 'ZZ Smoke item', 'qty', 1, 'unit_price', 1.001)));
    raise exception 'FAIL 3-decimal price was saved';
  exception when others then
    if sqlerrm is distinct from 'Line 1: price must be 0 or more, in dollars and cents.' then
      raise exception 'FAIL cents sentence: %', sqlerrm;
    end if;
  end;
  begin
    perform public.shop_save_po(v_s2, 'S', v_po,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'inventory_id', v_part, 'part_number', 'ZZ-PART', 'name', 'ZZ widget',
        'qty', 1, 'unit_price', 5, 'vendor_part_number', repeat('Z', 61))));
    raise exception 'FAIL a 61-character vendor number on a stock line was saved';
  exception when others then
    if sqlerrm is distinct from 'Line 1: vendor part # must be 60 characters or fewer.' then
      raise exception 'FAIL vendor length sentence: %', sqlerrm;
    end if;
  end;
  begin
    perform public.shop_save_po(v_s2, 'S', v_po, '[]'::jsonb);
    raise exception 'FAIL empty lines were saved';
  exception when others then
    if sqlerrm is distinct from 'Add at least one line before saving' then
      raise exception 'FAIL empty sentence: %', sqlerrm;
    end if;
  end;
  begin
    perform public.shop_save_po(v_s2, 'S', pg_catalog.jsonb_build_object('recipient', 'ZZ Smoke'), v_line);
    raise exception 'FAIL missing date was saved';
  exception when others then
    if sqlerrm is distinct from 'Pick a PO date' then
      raise exception 'FAIL date sentence: %', sqlerrm;
    end if;
  end;
  if (select last_value from public.shop_counters where counter = 'P-S') is distinct from 1 then
    raise exception 'FAIL a refused save moved P-S';
  end if;
  if pg_temp.po5_snap() is distinct from v_snap then
    raise exception 'FAIL stock moved on a refused save';
  end if;
  raise notice 'PASS bad input takes no number';

  begin
    update public.purchase_orders set number = 'P-S99999' where id = v_s;
    raise exception 'FAIL number change was allowed';
  exception when others then
    if sqlerrm is distinct from 'A saved PO keeps its number and company.' then
      raise exception 'FAIL number lock: %', sqlerrm;
    end if;
  end;
  begin
    delete from public.purchase_orders where id = v_l;
    raise exception 'FAIL delete was allowed';
  exception when others then
    if sqlerrm is distinct from 'Purchase orders are never deleted. Close it instead.' then
      raise exception 'FAIL delete sentence: %', sqlerrm;
    end if;
  end;
  raise notice 'PASS the PO lock trigger';

  v_res := public.shop_set_po_status(v_s, 'closed');
  if v_res ->> 'status' is distinct from 'closed'
     or (select closed_at from public.purchase_orders where id = v_s) is null then
    raise exception 'FAIL close: %', v_res;
  end if;
  v_res := public.shop_set_po_status(v_s, 'closed');
  if v_res ->> 'status' is distinct from 'closed' then
    raise exception 'FAIL second close: %', v_res;
  end if;
  begin
    perform public.shop_save_po(v_s, 'S', v_po, v_line);
    raise exception 'FAIL save on a closed PO was allowed';
  exception when others then
    if sqlerrm is distinct from 'P-S00001 is closed. Reopen it to change it.' then
      raise exception 'FAIL closed sentence: %', sqlerrm;
    end if;
  end;
  v_res := public.shop_set_po_status(v_s, 'open');
  if (select closed_at from public.purchase_orders where id = v_s) is not null then
    raise exception 'FAIL reopen left closed_at';
  end if;
  v_res := public.shop_save_po(v_s, 'S', v_po, v_line);
  if v_res ->> 'number' is distinct from 'P-S00001' then
    raise exception 'FAIL save after reopen: %', v_res;
  end if;
  begin
    perform public.shop_set_po_status(v_s, 'cancelled');
    raise exception 'FAIL cancelled status was allowed';
  exception when others then
    if sqlerrm is distinct from 'A PO is either open or closed.' then
      raise exception 'FAIL status sentence: %', sqlerrm;
    end if;
  end;
  if pg_temp.po5_snap() is distinct from v_snap then
    raise exception 'FAIL stock moved on status';
  end if;
  raise notice 'PASS open and closed';

  v_res := public.shop_save_new_quote('S',
    pg_catalog.jsonb_build_object('customer_name', 'ZZ Smoke', 'status', 'draft'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-PART',
      'name', 'ZZ widget', 'qty', 1, 'unit_price', 5)));
  v_quote := (v_res ->> 'id')::uuid;
  v_res := public.shop_save_new_quote('L',
    pg_catalog.jsonb_build_object('customer_name', 'ZZ Smoke', 'status', 'draft'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-PART',
      'name', 'ZZ widget', 'qty', 1, 'unit_price', 5)));
  v_quote2 := (v_res ->> 'id')::uuid;
  insert into public.invoices (quote_id, customer_name, status)
  values (v_quote, 'ZZ Smoke', 'draft')
  returning id into v_inv;
  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_inv, 1, v_part, 'ZZ-PART', 'ZZ widget', 1, 5);
  v_res := public.shop_approve_invoice(v_inv);
  if coalesce(v_res ->> 'ok', '') <> 'true' then
    raise exception 'FAIL approve: %', v_res;
  end if;
  v_snap := pg_temp.po5_snap();

  v_res := public.shop_save_po(v_s, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke',
      'quote_id', v_quote, 'invoice_id', v_inv),
    v_line);
  if (select quote_id from public.purchase_orders where id = v_s) is distinct from v_quote
     or (select invoice_id from public.purchase_orders where id = v_s) is distinct from v_inv then
    raise exception 'FAIL link did not save: %', v_res;
  end if;
  raise notice 'PASS a live quote and its approved invoice link';

  begin
    perform public.shop_save_po(v_s, 'S',
      pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke',
        'quote_id', v_quote2, 'invoice_id', v_inv),
      v_line);
    raise exception 'FAIL mismatched quote was linked';
  exception when others then
    if sqlerrm not like '% is from a different quote. Link its own quote, or unlink the quote.' then
      raise exception 'FAIL mismatch sentence: %', sqlerrm;
    end if;
  end;

  alter table public.quotes disable trigger user;
  update public.quotes set status = 'void' where id = v_quote2;
  alter table public.quotes enable trigger user;
  begin
    perform public.shop_save_po(v_s2, 'S',
      pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke', 'quote_id', v_quote2),
      v_line);
    raise exception 'FAIL void quote was linked';
  exception when others then
    if sqlerrm not like '% is cancelled. Pick another quote.' then
      raise exception 'FAIL void quote sentence: %', sqlerrm;
    end if;
  end;

  v_res := public.shop_save_new_quote('S',
    pg_catalog.jsonb_build_object('customer_name', 'ZZ Smoke', 'status', 'draft'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-PART',
      'name', 'ZZ widget', 'qty', 1, 'unit_price', 5)));
  insert into public.invoices (quote_id, customer_name, status)
  values ((v_res ->> 'id')::uuid, 'ZZ Smoke', 'draft')
  returning id into v_draft;
  begin
    perform public.shop_save_po(v_s2, 'S',
      pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke', 'invoice_id', v_draft),
      v_line);
    raise exception 'FAIL draft invoice was linked';
  exception when others then
    if sqlerrm is distinct from 'Only an approved invoice can be linked.' then
      raise exception 'FAIL draft sentence: %', sqlerrm;
    end if;
  end;

  v_res := public.shop_save_new_quote('S',
    pg_catalog.jsonb_build_object('customer_name', 'ZZ Smoke', 'status', 'draft'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-PART',
      'name', 'ZZ widget', 'qty', 1, 'unit_price', 5)));
  insert into public.invoices (quote_id, customer_name, status)
  values ((v_res ->> 'id')::uuid, 'ZZ Smoke', 'draft')
  returning id into v_void_inv;
  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_void_inv, 1, v_part, 'ZZ-PART', 'ZZ widget', 1, 5);
  v_res := public.shop_approve_invoice(v_void_inv);
  if coalesce(v_res ->> 'ok', '') <> 'true' then
    raise exception 'FAIL second approve: %', v_res;
  end if;
  v_res := public.shop_void_invoice(v_void_inv, 'ZZ void test');
  if coalesce(v_res ->> 'ok', '') <> 'true' then
    raise exception 'FAIL void invoice: %', v_res;
  end if;
  v_snap := pg_temp.po5_snap();
  begin
    perform public.shop_save_po(v_s2, 'S',
      pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke', 'invoice_id', v_void_inv),
      v_line);
    raise exception 'FAIL void invoice was linked';
  exception when others then
    v_msg := sqlerrm;
    if v_msg not like '% is void. Pick another invoice.' then
      raise exception 'FAIL void invoice sentence: %', v_msg;
    end if;
  end;

  v_res := public.shop_save_po(v_s, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke'),
    v_line);
  if (select quote_id from public.purchase_orders where id = v_s) is not null
     or (select invoice_id from public.purchase_orders where id = v_s) is not null then
    raise exception 'FAIL unlink: %', v_res;
  end if;

  v_res := public.shop_save_po(v_s, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke',
      'quote_id', v_quote, 'invoice_id', v_inv),
    v_line);
  alter table public.quotes disable trigger user;
  alter table public.invoices disable trigger user;
  update public.quotes set status = 'void' where id = v_quote;
  update public.invoices set status = 'void' where id = v_inv;
  alter table public.quotes enable trigger user;
  alter table public.invoices enable trigger user;
  v_res := public.shop_save_po(v_s, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke',
      'quote_id', v_quote, 'invoice_id', v_inv),
    v_line);
  if (select quote_id from public.purchase_orders where id = v_s) is distinct from v_quote
     or (select invoice_id from public.purchase_orders where id = v_s) is distinct from v_inv then
    raise exception 'FAIL stale link was dropped: %', v_res;
  end if;
  raise notice 'PASS stale links stay';

  v_res := public.shop_save_new_quote('S',
    pg_catalog.jsonb_build_object('customer_name', 'ZZ Smoke', 'status', 'draft'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-PART',
      'name', 'ZZ widget', 'qty', 1, 'unit_price', 5)));
  v_res := public.shop_save_po(v_s, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke', 'quote_id', v_res ->> 'id'),
    v_line);
  v_res := public.shop_save_po(v_l, 'L',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke', 'quote_id',
      (select quote_id from public.purchase_orders where id = v_s)),
    v_line);
  if (select count(*) from public.purchase_orders where quote_id = (select quote_id from public.purchase_orders where id = v_s)) is distinct from 2 then
    raise exception 'FAIL two POs on one quote';
  end if;
  if pg_temp.po5_snap() is distinct from v_snap then
    raise exception 'FAIL stock moved on a PO call';
  end if;
  raise notice 'PASS two POs can share one quote';

  perform pg_catalog.set_config('request.jwt.claim.sub', '', true);
  begin
    perform public.shop_save_po(v_s2, 'S', v_po, v_line);
    raise exception 'FAIL signed-out save was allowed';
  exception when others then
    if sqlerrm is distinct from 'Sign in required' then
      raise exception 'FAIL save sign-in: %', sqlerrm;
    end if;
  end;
  begin
    perform public.shop_set_po_status(v_s, 'closed');
    raise exception 'FAIL signed-out status was allowed';
  exception when others then
    if sqlerrm is distinct from 'Sign in required' then
      raise exception 'FAIL status sign-in: %', sqlerrm;
    end if;
  end;
  perform pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);
  raise notice 'PASS signed-out calls are refused';

  if (select count(*) from public.purchase_orders) is distinct from 2
     or (select count(*) from public.purchase_order_lines) is distinct from 2 then
    raise exception 'FAIL expected 2 POs before count only';
  end if;

  if pg_catalog.has_function_privilege('authenticated', 'public.shop_take_number(text)', 'execute') then
    raise exception 'FAIL authenticated can call shop_take_number';
  end if;
  if (select count(*) from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname like 'shop\_take\_po%') <> 0 then
    raise exception 'FAIL a print-time PO number function still exists';
  end if;
  raise notice 'PASS no other number path';
end $$;

-- Re-apply the counter section after P-S has reached 2. begin/commit are omitted.
do $$
declare v_ps integer;
  v_uid uuid := '33333333-3333-4333-8333-333333333333';
  v_id uuid := '77777777-7777-4777-8777-777777777777';
begin
  perform pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);
  perform public.shop_save_po(v_id, 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('name', 'ZZ Smoke item', 'qty', 1, 'unit_price', 1)));
  select last_value into v_ps from public.shop_counters where counter = 'P-S';
  if v_ps is distinct from 2 then
    raise exception 'FAIL P-S was not 2 before the re-apply: %', v_ps;
  end if;
end $$;

do $$
declare c record;
begin
  for c in
    select conname from pg_catalog.pg_constraint
    where conrelid = 'public.shop_counters'::regclass
      and contype = 'c'
      and pg_catalog.pg_get_constraintdef(oid) like '%''Q-L''%'
  loop
    execute pg_catalog.format('alter table public.shop_counters drop constraint %I', c.conname);
  end loop;
end $$;
alter table public.shop_counters drop constraint if exists shop_counters_counter_known;
alter table public.shop_counters add constraint shop_counters_counter_known
  check (counter in ('Q-L', 'I-L', 'Q-S', 'I-S', 'P-L', 'P-S'));
insert into public.shop_counters (counter) values ('P-L'), ('P-S')
  on conflict (counter) do nothing;

do $$
declare v_ps integer;
begin
  select last_value into v_ps from public.shop_counters where counter = 'P-S';
  if v_ps is distinct from 2 then
    raise exception 'FAIL re-apply reset P-S to %', v_ps;
  end if;
  begin
    insert into public.shop_counters (counter) values ('P-X');
    raise exception 'FAIL P-X was accepted';
  exception when check_violation then
    null;
  end;
  begin
    insert into public.shop_counters (counter) values ('ZZ-1');
    raise exception 'FAIL ZZ-1 was accepted';
  exception when check_violation then
    null;
  end;
  raise notice 'PASS the six-counter check and a re-apply leaves P-S at 2';
end $$;

set local role anon;
do $$
begin
  begin
    perform 1 from public.purchase_orders limit 1;
    raise exception 'FAIL anon read purchase_orders';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform 1 from public.purchase_order_lines limit 1;
    raise exception 'FAIL anon read purchase_order_lines';
  exception when insufficient_privilege then
    null;
  end;
  if pg_catalog.has_function_privilege('anon', 'public.shop_save_po(uuid,text,jsonb,jsonb)', 'execute')
     or pg_catalog.has_function_privilege('anon', 'public.shop_set_po_status(uuid,text)', 'execute') then
    raise exception 'FAIL anon can execute a PO function';
  end if;
  raise notice 'PASS anon is refused';
end $$;
reset role;

set local role authenticated;
do $$
begin
  perform 1 from public.purchase_orders limit 1;
  perform 1 from public.purchase_order_lines limit 1;
  begin
    insert into public.purchase_orders (company, number, po_date) values ('S', 'P-S99999', '2026-12-08');
    raise exception 'FAIL authenticated insert was allowed';
  exception when insufficient_privilege then
    null;
  end;
  begin
    update public.purchase_orders set recipient = 'ZZ' where false;
    raise exception 'FAIL authenticated update was allowed';
  exception when insufficient_privilege then
    null;
  end;
  begin
    delete from public.purchase_order_lines where false;
    raise exception 'FAIL authenticated delete was allowed';
  exception when insufficient_privilege then
    null;
  end;
  raise notice 'PASS authenticated can read and cannot write';
end $$;
reset role;

-- Cutover reset. Count only, then clear, then the run-once guard.
do $$
declare
  v_lines bigint;
  v_pos bigint;
begin
  select how_many into v_lines from inmar_admin.co1_cutover_reset('count only')
    where item = 'would clear purchase_order_lines';
  select how_many into v_pos from inmar_admin.co1_cutover_reset('count only')
    where item = 'would clear purchase_orders';
  if v_lines is distinct from 3 or v_pos is distinct from 3 then
    raise exception 'FAIL count only lines % orders %', v_lines, v_pos;
  end if;
  if (select count(*) from public.purchase_orders) is distinct from 3 then
    raise exception 'FAIL count only deleted POs';
  end if;
  raise notice 'PASS count only lists the PO tables and deletes nothing';
end $$;

create temp table po5_inv_before as
  select count(*)::bigint as n, coalesce(sum(qty), 0)::bigint as q from public.inventory;

select * from inmar_admin.co1_cutover_reset('CLEAR PRACTICE DATA');

do $$
declare
  v_uid uuid := '33333333-3333-4333-8333-333333333333';
  v_res jsonb;
  v_msg text;
begin
  if (select count(*) from public.purchase_orders) <> 0
     or (select count(*) from public.purchase_order_lines) <> 0
     or (select count(*) from public.quotes) <> 0
     or (select count(*) from public.quote_lines) <> 0
     or (select count(*) from public.invoices) <> 0
     or (select count(*) from public.invoice_lines) <> 0 then
    raise exception 'FAIL clear left documents';
  end if;
  if exists (select 1 from public.shop_counters where last_value <> 0) then
    raise exception 'FAIL a counter was not reset';
  end if;
  if (select n from po5_inv_before) is distinct from (select count(*) from public.inventory)
     or (select q from po5_inv_before) is distinct from (select coalesce(sum(qty), 0) from public.inventory) then
    raise exception 'FAIL clear changed inventory';
  end if;
  if (select tgenabled from pg_catalog.pg_trigger where tgname = 'purchase_orders_po5_lock') is distinct from 'O' then
    raise exception 'FAIL the PO lock trigger was left off';
  end if;
  perform pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);
  v_res := public.shop_save_po('88888888-8888-4888-8888-888888888888', 'S',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('name', 'ZZ Smoke item', 'qty', 1, 'unit_price', 1)));
  if v_res ->> 'number' is distinct from 'P-S00001' then
    raise exception 'FAIL next S after clear: %', v_res;
  end if;
  v_res := public.shop_save_po('99999999-9999-4999-8999-999999999999', 'L',
    pg_catalog.jsonb_build_object('po_date', '2026-12-08', 'recipient', 'ZZ Smoke'),
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('name', 'ZZ Smoke item', 'qty', 1, 'unit_price', 1)));
  if v_res ->> 'number' is distinct from 'P-L00001' then
    raise exception 'FAIL next L after clear: %', v_res;
  end if;
  begin
    perform 1 from inmar_admin.co1_cutover_reset('CLEAR PRACTICE DATA');
    raise exception 'FAIL a second clear was allowed';
  exception when others then
    v_msg := sqlerrm;
    if v_msg not like 'Nothing changed. The cutover reset already ran at %' then
      raise exception 'FAIL guard sentence: %', v_msg;
    end if;
  end;
  if (select count(*) from public.purchase_orders) is distinct from 2 then
    raise exception 'FAIL the guard clear removed the new POs';
  end if;
  begin
    delete from public.purchase_orders where number = 'P-S00001';
    raise exception 'FAIL delete after clear was allowed';
  exception when others then
    if sqlerrm is distinct from 'Purchase orders are never deleted. Close it instead.' then
      raise exception 'FAIL delete after clear: %', sqlerrm;
    end if;
  end;
  raise notice 'PASS clear, next numbers, the run-once guard, and the delete lock';
end $$;

rollback;
