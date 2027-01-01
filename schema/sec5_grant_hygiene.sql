-- SEC5: close Supabase default-grant leftovers.
-- Safe to run more than once. Skips any object or role that does not exist.
-- Does not touch the 8 shop RPCs owned by sec4.
-- Does not change default privileges.
-- Does not change service_role table privileges.
--
-- 1. Sequence public.invoice_stock_takes_id_seq: revoke ALL from anon and authenticated.
--    Every insert into public.invoice_stock_takes is inside a SECURITY DEFINER function
--    owned by postgres (shop_approve_invoice and the inventory_cost_layers_log_take trigger),
--    and authenticated has no privilege on the table itself, so no authenticated insert
--    needs the sequence.
-- 2. Revoke TRUNCATE from authenticated on the 9 tables that have it.
--    service_role keeps its table privileges: it bypasses RLS by design, and the API
--    does not expose TRUNCATE.
-- 3. Revoke service_role EXECUTE on 28 functions whose migrations meant owner-only
--    (revoked from public, anon and authenticated) or authenticated-only (granted to
--    authenticated, revoked from public and anon, service_role left by the default).
-- 4. Revoke authenticated EXECUTE on the trigger-only functions
--    inventory_guard_qty() and invoices_guard_approve(). Nothing calls them directly.
--
-- Rollback: schema/sec5_grant_hygiene_rollback.sql
-- After-check: schema/sec5_grant_hygiene_after_check.sql

begin;

do $$
declare
  v_sig text;
  v_tbl text;
begin
  if to_regclass('public.invoice_stock_takes_id_seq') is not null then
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute 'revoke all on sequence public.invoice_stock_takes_id_seq from anon';
    end if;
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute 'revoke all on sequence public.invoice_stock_takes_id_seq from authenticated';
    end if;
  end if;

  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    foreach v_tbl in array array[
    'public.app_lookups',
    'public.app_settings',
    'public.inventory',
    'public.inventory_adjustments',
    'public.inventory_cost_layers',
    'public.inventory_price_history',
    'public.profiles',
    'public.web_quote_requests',
    'public.web_quote_request_lines'
    ] loop
      if to_regclass(v_tbl) is not null then
        execute format('revoke truncate on table %s from authenticated', v_tbl);
      end if;
    end loop;
  end if;

  if exists (select 1 from pg_roles where rolname = 'service_role') then
    foreach v_sig in array array[
    'public.customers_guard()',
    'public.customers_qb_systems_guard()',
    'public.inventory_cost_layers_log_take()',
    'public.inventory_guard_delete_open_quotes()',
    'public.inventory_guard_qty()',
    'public.invoice_lines_guard_approved_freeze()',
    'public.invoices_co1_lock()',
    'public.invoices_guard_approve()',
    'public.invoices_guard_approved_freeze()',
    'public.purchase_orders_po5_lock()',
    'public.quote_lines_guard_void_final()',
    'public.quote_lines_guard_wlock_approved()',
    'public.quotes_co1_lock()',
    'public.quotes_guard_void_final()',
    'public.shop_approve_invoice_r1(uuid)',
    'public.shop_invoice_sale_rules(uuid)',
    'public.shop_merge_customers(uuid, uuid)',
    'public.shop_next_doc_number_a1(text)',
    'public.shop_take_number(text)',
    'public.archive_list(text, text, text, text, date, date, integer)',
    'public.archive_lookups(text)',
    'public.archive_record(text, text, integer)',
    'public.shop_add_customer(text)',
    'public.shop_customer_key(text)',
    'public.shop_customer_suggest(text)',
    'public.shop_find_docs_by_part(text, text, date, date)',
    'public.shop_may_set_in_qb()',
    'public.shop_void_invoice(uuid, text)'
    ] loop
      if to_regprocedure(v_sig) is not null then
        execute format('revoke execute on function %s from service_role', v_sig);
      end if;
    end loop;
  end if;

  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    foreach v_sig in array array[
      'public.inventory_guard_qty()',
      'public.invoices_guard_approve()'
    ] loop
      if to_regprocedure(v_sig) is not null then
        execute format('revoke execute on function %s from authenticated', v_sig);
      end if;
    end loop;
  end if;
end $$;

commit;
