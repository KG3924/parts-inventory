-- Rollback for schema/sec2_staff_gate.sql.
-- Restores the exact prior policies on all 18 shop tables and public.profiles,
-- and drops public.is_staff(). Safe to run more than once.
-- Rollback order: first roll back sec3 (#104) with
-- schema/sec3_staff_rpcs_storage_rollback.sql, then sec2 (#102) with this file.
-- sec3 depends on public.is_staff().

begin;

-- 1. Restore the 15 full-CRUD shop tables to using (true) / with check (true).
do $$
declare
  t text;
begin
  foreach t in array array[
    'inventory',
    'inventory_adjustments',
    'inventory_price_history',
    'inventory_cost_layers',
    'app_settings',
    'app_lookups',
    'customers',
    'quote_lines',
    'document_counters',
    'packing_lists',
    'packing_list_lines',
    'invoices',
    'invoice_lines',
    'web_quote_requests',
    'web_quote_request_lines'
  ]
  loop
    execute format('drop policy if exists "shop read %1$s" on public.%1$I', t);
    execute format('drop policy if exists "shop insert %1$s" on public.%1$I', t);
    execute format('drop policy if exists "shop update %1$s" on public.%1$I', t);
    execute format('drop policy if exists "shop delete %1$s" on public.%1$I', t);

    execute format(
      'create policy "shop read %1$s" on public.%1$I for select to authenticated using (true)',
      t
    );
    execute format(
      'create policy "shop insert %1$s" on public.%1$I for insert to authenticated with check (true)',
      t
    );
    execute format(
      'create policy "shop update %1$s" on public.%1$I for update to authenticated using (true) with check (true)',
      t
    );
    execute format(
      'create policy "shop delete %1$s" on public.%1$I for delete to authenticated using (true)',
      t
    );
  end loop;
end $$;

-- 2. Restore quotes (SELECT + UPDATE only, matching post-co1 state).
drop policy if exists "shop read quotes" on public.quotes;
drop policy if exists "shop update quotes" on public.quotes;

create policy "shop read quotes"
  on public.quotes
  for select
  to authenticated
  using (true);

create policy "shop update quotes"
  on public.quotes
  for update
  to authenticated
  using (true)
  with check (true);

-- 3. Restore purchase_orders and purchase_order_lines (SELECT-only per po5).
drop policy if exists purchase_orders_read on public.purchase_orders;
create policy purchase_orders_read
  on public.purchase_orders
  for select
  to authenticated
  using (true);

drop policy if exists purchase_order_lines_read on public.purchase_order_lines;
create policy purchase_order_lines_read
  on public.purchase_order_lines
  for select
  to authenticated
  using (true);

-- 4. Restore "shop read profiles" to using (true).
drop policy if exists "shop read profiles" on public.profiles;
create policy "shop read profiles"
  on public.profiles
  for select
  to authenticated
  using (true);

-- 5. Drop public.is_staff().
drop function if exists public.is_staff();

commit;

notify pgrst, 'reload schema';
