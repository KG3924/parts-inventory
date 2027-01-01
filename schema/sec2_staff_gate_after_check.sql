-- Read-only after-check for schema/sec2_staff_gate.sql.
-- Returns one row. Expected values after install:
--   true_auth_policies_public = 0
--   gated_shop_policies       = 64
--   is_staff_exists           = true
--   is_staff_invoker_pinned   = true
--   is_staff_grants_ok        = true
--   profiles_own_row_ok       = true
--   anon_no_shop_table_access = true
--   anon_storefront_view_ok   = true

with shop_tables(relname) as (
  values
    ('inventory'),
    ('inventory_adjustments'),
    ('inventory_price_history'),
    ('inventory_cost_layers'),
    ('app_settings'),
    ('app_lookups'),
    ('customers'),
    ('quotes'),
    ('quote_lines'),
    ('document_counters'),
    ('packing_lists'),
    ('packing_list_lines'),
    ('invoices'),
    ('invoice_lines'),
    ('purchase_orders'),
    ('purchase_order_lines'),
    ('web_quote_requests'),
    ('web_quote_request_lines')
)
select
  -- 1. Zero authenticated policies in public still using bare true.
  (
    select count(*)
    from pg_policies
    where schemaname = 'public'
      and 'authenticated' = any(roles)
      and (coalesce(qual, '') = 'true' or coalesce(with_check, '') = 'true')
  ) as true_auth_policies_public,

  -- 2. All 64 shop policies across the 18 gated tables call is_staff().
  (
    select count(*)
    from pg_policies p
    join shop_tables s on s.relname = p.tablename
    where p.schemaname = 'public'
      and 'authenticated' = any(p.roles)
      and (
        (p.cmd in ('SELECT', 'DELETE') and p.qual like '%is_staff()%')
        or (p.cmd = 'INSERT' and p.with_check like '%is_staff()%')
        or (p.cmd = 'UPDATE' and p.qual like '%is_staff()%' and p.with_check like '%is_staff()%')
      )
  ) as gated_shop_policies,

  -- 3. public.is_staff() exists.
  (to_regprocedure('public.is_staff()') is not null) as is_staff_exists,

  -- 4. public.is_staff() is STABLE, SECURITY INVOKER, pinned search_path = pg_catalog, pg_temp.
  coalesce((
    select
      p.prosecdef = false
      and p.provolatile = 's'
      and p.proconfig is not null
      and 'search_path=pg_catalog, pg_temp' = any(p.proconfig)
    from pg_proc p
    where p.oid = to_regprocedure('public.is_staff()')
  ), false) as is_staff_invoker_pinned,

  -- 5. EXECUTE on public.is_staff() is granted to authenticated only (revoked from public, anon, service_role).
  coalesce((
    select
      has_function_privilege('authenticated', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and not has_function_privilege('service_role', p.oid, 'EXECUTE')
    from pg_proc p
    where p.oid = to_regprocedure('public.is_staff()')
  ), false) as is_staff_grants_ok,

  -- 6. public.profiles has own-row SELECT policy for authenticated only.
  coalesce((
    select
      count(*) = 1
      and bool_and(
        policyname = 'shop read profiles'
        and cmd = 'SELECT'
        and roles = array['authenticated']::name[]
        and qual like '%id =%'
        and qual like '%auth.uid()%'
        and qual <> 'true'
      )
    from pg_policies
    where schemaname = 'public'
      and tablename = 'profiles'
  ), false) as profiles_own_row_ok,

  -- 7. anon has no table privileges on the 18 shop tables or profiles, and no public RLS policy applies to anon.
  (
    not exists (
      select 1
      from (
        select relname from shop_tables
        union all
        select 'profiles'
      ) t
      join pg_class c on c.relname = t.relname
      join pg_namespace n on n.oid = c.relnamespace and n.nspname = 'public'
      where has_table_privilege('anon', c.oid, 'SELECT')
         or has_table_privilege('anon', c.oid, 'INSERT')
         or has_table_privilege('anon', c.oid, 'UPDATE')
         or has_table_privilege('anon', c.oid, 'DELETE')
    )
    and not exists (
      select 1
      from pg_policies
      where schemaname = 'public'
        and ('anon' = any(roles) or 'public' = any(roles))
    )
  ) as anon_no_shop_table_access,

  -- 8. Storefront public catalog view remains readable by anon.
  coalesce(
    to_regclass('public.storefront_parts') is not null
    and has_table_privilege('anon', 'public.storefront_parts', 'SELECT'),
    false
  ) as anon_storefront_view_ok;
