-- PO4 one-off line tests. Throwaway Postgres only. No live Supabase. ZZ names only.
--
-- Load order: the stubs in schema/tests/sv1_save_quote.test.sql, then schema/po5_saved_pos.sql.
-- Runs inside begin; ... rollback;
--
-- Check 7 is a comment, not a Void call. Approve refuses a line that has a
-- part number and no shelf id (check 6), so an approved invoice can never
-- hold that line, and Void is never reached with one.

begin;

do $$
declare
  v_uid uuid := '22222222-2222-4222-8222-222222222222';
  v_cust uuid;
  v_part uuid;
  v_quote uuid;
  v_quote2 uuid;
  v_inv uuid;
  v_inv2 uuid;
  v_bad uuid;
  v_res jsonb;
  v_qty integer;
  v_layer numeric;
  v_layers integer;
  v_adjs integer;
  v_msg text;
  v_both jsonb;
  v_off jsonb;
begin
  perform pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);
  perform pg_catalog.set_config('request.jwt.claim.email', 'zz-staff@example.test', true);
  insert into auth.users (id, email) values (v_uid, 'zz-staff@example.test');
  insert into public.profiles (id, full_name, email)
  values (v_uid, 'ZZ Staff', 'zz-staff@example.test');
  insert into public.customers (name) values ('ZZ Customer') returning id into v_cust;
  insert into public.inventory (part_number, name, qty, buy_price, sell_price)
  values ('ZZ-PART', 'ZZ widget', 5, 1, 5)
  returning id into v_part;
  insert into public.inventory_cost_layers (
    inventory_id, part_number, unit_cost, qty_original, qty_remaining, condition, source, changed_by
  ) values (
    v_part, 'ZZ-PART', 1, 5, 5, 'new', 'ZZ', 'ZZ Staff'
  );

  v_both := pg_catalog.jsonb_build_array(
    pg_catalog.jsonb_build_object(
      'line_no', 1, 'inventory_id', v_part, 'part_number', 'ZZ-PART',
      'name', 'ZZ widget', 'qty', 1, 'unit_price', 5),
    pg_catalog.jsonb_build_object(
      'line_no', 2, 'inventory_id', null, 'part_number', null,
      'name', 'ZZ one-off', 'qty', 2, 'unit_price', 12.50));
  v_off := pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
    'line_no', 1, 'inventory_id', null, 'part_number', null,
    'name', 'ZZ one-off', 'qty', 2, 'unit_price', 12.50));

  v_res := public.shop_save_new_quote('S',
    pg_catalog.jsonb_build_object('customer_id', v_cust, 'customer_name', 'ZZ Customer', 'status', 'draft'),
    v_both);
  v_quote := (v_res ->> 'id')::uuid;
  if (select count(*) from public.quote_lines where quote_id = v_quote) is distinct from 2 then
    raise exception 'FAIL quote did not save both lines';
  end if;
  if exists (
    select 1 from public.quote_lines
    where quote_id = v_quote and name = 'ZZ one-off'
      and (inventory_id is not null or part_number is not null)
  ) then
    raise exception 'FAIL one-off quote line was not null/null';
  end if;
  raise notice 'PASS new quote kept the one-off line null/null';

  v_res := public.shop_save_quote(v_quote,
    pg_catalog.jsonb_build_object('notes', 'ZZ one-off only', 'status', 'draft'),
    v_off);
  if (select count(*) from public.quote_lines where quote_id = v_quote) is distinct from 1
     or exists (
       select 1 from public.quote_lines
       where quote_id = v_quote
         and (inventory_id is not null or part_number is not null or name is distinct from 'ZZ one-off')
     ) then
    raise exception 'FAIL save with only the one-off line: %', v_res;
  end if;
  raise notice 'PASS shop_save_quote with only the one-off line';

  insert into public.invoices (quote_id, customer_name, status)
  values (v_quote, 'ZZ Customer', 'draft')
  returning id into v_inv;
  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values
    (v_inv, 1, null, null, 'ZZ one-off', 2, 12.50),
    (v_inv, 2, v_part, 'ZZ-PART', 'ZZ widget', 1, 5);
  v_res := public.shop_approve_invoice(v_inv);
  if coalesce(v_res ->> 'ok', '') <> 'true' or coalesce(v_res ->> 'already_approved', '') = 'true' then
    raise exception 'FAIL mixed approve: %', v_res;
  end if;
  select qty into v_qty from public.inventory where id = v_part;
  if v_qty is distinct from 4 then
    raise exception 'FAIL stock qty after mixed approve: %', v_qty;
  end if;
  select count(*) into v_adjs from public.inventory_adjustments;
  if v_adjs is distinct from 1
     or exists (
       select 1 from public.inventory_adjustments
       where inventory_id is null or inventory_id is distinct from v_part or name = 'ZZ one-off'
     ) then
    raise exception 'FAIL adjustments after mixed approve: %', v_adjs;
  end if;
  select count(*), coalesce(sum(qty_remaining), 0) into v_layers, v_layer
  from public.inventory_cost_layers;
  if v_layers is distinct from 1 or v_layer is distinct from 4
     or exists (select 1 from public.inventory_cost_layers where inventory_id is null) then
    raise exception 'FAIL cost layers after mixed approve: count % remaining %', v_layers, v_layer;
  end if;
  raise notice 'PASS mixed approve debited the stock line only';

  v_res := public.shop_save_new_quote('S',
    pg_catalog.jsonb_build_object('customer_id', v_cust, 'customer_name', 'ZZ Customer', 'status', 'draft'),
    v_off);
  v_quote2 := (v_res ->> 'id')::uuid;
  insert into public.invoices (quote_id, customer_name, status)
  values (v_quote2, 'ZZ Customer', 'draft')
  returning id into v_inv2;
  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_inv2, 1, null, null, 'ZZ one-off', 2, 12.50);
  v_res := public.shop_approve_invoice(v_inv2);
  if coalesce(v_res ->> 'ok', '') <> 'true' or coalesce(v_res ->> 'already_approved', '') = 'true' then
    raise exception 'FAIL one-off approve: %', v_res;
  end if;
  select qty into v_qty from public.inventory where id = v_part;
  select count(*) into v_adjs from public.inventory_adjustments;
  select count(*), coalesce(sum(qty_remaining), 0) into v_layers, v_layer
  from public.inventory_cost_layers;
  if v_qty is distinct from 4 or v_adjs is distinct from 1 or v_layers is distinct from 1 or v_layer is distinct from 4 then
    raise exception 'FAIL one-off approve touched stock: qty % adjs % layers % remaining %', v_qty, v_adjs, v_layers, v_layer;
  end if;
  raise notice 'PASS one-off-only approve left stock and cost layers alone';

  v_res := public.shop_void_invoice(v_inv2, 'ZZ void test');
  if coalesce(v_res ->> 'ok', '') <> 'true' or coalesce(v_res ->> 'status', '') <> 'void' then
    raise exception 'FAIL void one-off invoice: %', v_res;
  end if;
  select qty into v_qty from public.inventory where id = v_part;
  select count(*) into v_adjs from public.inventory_adjustments;
  if v_qty is distinct from 4 or v_adjs is distinct from 1 then
    raise exception 'FAIL void changed stock: qty % adjs %', v_qty, v_adjs;
  end if;
  raise notice 'PASS void of the one-off invoice left stock unchanged';

  v_res := public.shop_save_new_quote('S',
    pg_catalog.jsonb_build_object('customer_name', 'ZZ Customer', 'status', 'draft'),
    v_off);
  insert into public.invoices (quote_id, customer_name, status)
  values ((v_res ->> 'id')::uuid, 'ZZ Customer', 'draft')
  returning id into v_bad;
  insert into public.invoice_lines (invoice_id, line_no, inventory_id, part_number, name, qty, unit_price)
  values (v_bad, 1, null, 'ZZ-CODE', 'ZZ one-off', 1, 5);
  begin
    perform public.shop_approve_invoice(v_bad);
    raise exception 'FAIL approve allowed a part number with no shelf id';
  exception when others then
    v_msg := sqlerrm;
    if v_msg not like 'Stock line 1 (ZZ-CODE) has no shelf part%' then
      raise exception 'FAIL trap sentence: %', v_msg;
    end if;
  end;
  if (select status from public.invoices where id = v_bad) is distinct from 'draft'
     or (select approved_at from public.invoices where id = v_bad) is not null then
    raise exception 'FAIL trap invoice did not stay a draft';
  end if;
  raise notice 'PASS approve refused Stock line 1 (ZZ-CODE) has no shelf part';

  -- No separate Void test: the line above cannot be approved, so Void is never
  -- reached with a null inventory_id and a part number. Void's own guard would
  -- also refuse that shape, but an approved invoice cannot hold it.
end $$;

rollback;
