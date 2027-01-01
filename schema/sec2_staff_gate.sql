-- SEC2: Staff-only RLS gate on public shop tables and own-row profiles read.
-- Additive migration. Safe to run more than once.
--
-- Closes the exposure where any signed-in Supabase user (role authenticated)
-- could read and write all shop tables via using (true) / with check (true),
-- and list all staff via "shop read profiles".
--
-- What this file does:
--   1. Adds public.is_staff() (SQL, STABLE, SECURITY INVOKER, pinned search_path)
--      matching the Vessels staff gate (a row in public.profiles for auth.uid()).
--   2. Tightens "shop read profiles" to own-row only (id = (select auth.uid())),
--      which prevents non-staff from listing staff and avoids RLS recursion
--      when SECURITY INVOKER public.is_staff() reads public.profiles.
--   3. Replaces using (true) / with check (true) policies on all 18 public shop
--      tables for role authenticated with ((select public.is_staff())):
--        - 13 full-CRUD tables from auth_lock_after_merge.sql / c1_customer_list.sql:
--          inventory, inventory_adjustments, inventory_price_history,
--          inventory_cost_layers, app_settings, app_lookups, customers,
--          quote_lines, document_counters, packing_lists, packing_list_lines,
--          invoices, invoice_lines
--        - quotes (SELECT and UPDATE only; INSERT/DELETE stay dropped per co1)
--        - purchase_orders, purchase_order_lines (SELECT only per po5)
--        - web_quote_requests, web_quote_request_lines (full CRUD per web2)
--
-- Before running: check accounts with the read-only query in README.md
-- (Staff-only access, sec2 and sec3).
-- Rollback: schema/sec2_staff_gate_rollback.sql
-- Rollback order: first roll back sec3 (#104, schema/sec3_staff_rpcs_storage_rollback.sql),
-- then sec2 (#102, schema/sec2_staff_gate_rollback.sql). sec3 depends on public.is_staff().
-- After-check: schema/sec2_staff_gate_after_check.sql

begin;

-- 0. Lockout preflight. Staff means a public.profiles row. If any login account
--    has no profile, stop before changing anything, so that account is not
--    locked out by surprise. Counts only: no emails or ids in the message.
--    Local Postgres may have no auth.users; then the check is skipped.
do $sec2_preflight$
declare
  v_total bigint;
  v_missing bigint;
begin
  if pg_catalog.to_regclass('auth.users') is null then
    raise notice 'SEC2 preflight skipped: auth.users does not exist (local database).';
    return;
  end if;

  execute $q$
    select count(*),
           count(*) filter (where not exists (select 1 from public.profiles p where p.id = u.id))
    from auth.users u
  $q$ into v_total, v_missing;

  if v_missing > 0 then
    raise exception 'SEC2 stopped before any change: % of % account(s) have no staff profile. Add a public.profiles row for each staff account, or remove each account that should not have access (Supabase dashboard, Authentication > Users). Then run schema/sec2_staff_gate.sql again.',
      v_missing, v_total;
  end if;

  raise notice 'SEC2 preflight passed: all % account(s) have a staff profile.', v_total;
end
$sec2_preflight$;

-- 1. Staff check helper (SECURITY INVOKER, STABLE, pinned search_path).
create or replace function public.is_staff()
returns boolean
language sql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
  );
$$;

comment on function public.is_staff() is
  'True when the signed-in caller has a row in public.profiles (shop staff). SECURITY INVOKER; relies on own-row SELECT policy on public.profiles.';

revoke all on function public.is_staff() from public, anon, authenticated, service_role;
grant execute on function public.is_staff() to authenticated;

-- 2. Own-row profiles policy (no recursion with SECURITY INVOKER is_staff()).
drop policy if exists "shop read profiles" on public.profiles;
create policy "shop read profiles"
  on public.profiles
  for select
  to authenticated
  using (id = (select auth.uid()));

-- 3. Staff-only policies on the 13 full-CRUD shop tables from auth_lock_after_merge.sql
--    (including customers from c1_customer_list.sql) plus the 2 storefront request tables
--    from web2_storefront_pilot.sql.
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
      'create policy "shop read %1$s" on public.%1$I for select to authenticated using ((select public.is_staff()))',
      t
    );
    execute format(
      'create policy "shop insert %1$s" on public.%1$I for insert to authenticated with check ((select public.is_staff()))',
      t
    );
    execute format(
      'create policy "shop update %1$s" on public.%1$I for update to authenticated using ((select public.is_staff())) with check ((select public.is_staff()))',
      t
    );
    execute format(
      'create policy "shop delete %1$s" on public.%1$I for delete to authenticated using ((select public.is_staff()))',
      t
    );
  end loop;
end $$;

-- 4. quotes: keep the co1_company_numbering.sql command split (SELECT + UPDATE only;
--    INSERT and DELETE remain dropped and revoked).
drop policy if exists "shop read quotes" on public.quotes;
drop policy if exists "shop update quotes" on public.quotes;

create policy "shop read quotes"
  on public.quotes
  for select
  to authenticated
  using ((select public.is_staff()));

create policy "shop update quotes"
  on public.quotes
  for update
  to authenticated
  using ((select public.is_staff()))
  with check ((select public.is_staff()));

-- 5. purchase_orders and purchase_order_lines (SELECT-only policies from po5_saved_pos.sql).
drop policy if exists purchase_orders_read on public.purchase_orders;
create policy purchase_orders_read
  on public.purchase_orders
  for select
  to authenticated
  using ((select public.is_staff()));

drop policy if exists purchase_order_lines_read on public.purchase_order_lines;
create policy purchase_order_lines_read
  on public.purchase_order_lines
  for select
  to authenticated
  using ((select public.is_staff()));

commit;

notify pgrst, 'reload schema';
