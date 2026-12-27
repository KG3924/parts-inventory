-- Read-only public-access check. Writes nothing.
-- Run AFTER schema/web2_storefront_pilot.sql.
-- Before website launch, catalog reads as anon should FAIL (that is correct).
-- After schema/web2_DO_NOT_RUN_until_website_launch.sql, catalog reads as anon
-- should WORK, and every other read below should still FAIL.
--
-- How to read the results:
--   1. Grant list: after launch, storefront_parts SELECT for anon is true.
--      inventory, web_quote_requests, web_quote_request_lines, app_settings,
--      quotes, and customers stay false for anon.
--   2. Catalog columns: only part_number, web_description, fits, category,
--      lead_time, stock_band, photo_on_website, photo_path.
--   3. SET ROLE anon tests print PASS or FAIL in notice messages.
--      A FAIL means the public key can see something it should not,
--      or cannot see the catalog after launch.

-- 1. Grants
select
  c.relname as name,
  has_table_privilege('anon', c.oid, 'SELECT') as anon_select
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in (
    'storefront_parts',
    'inventory',
    'web_quote_requests',
    'web_quote_request_lines',
    'web_quote_rate_events',
    'app_settings',
    'quotes',
    'quote_lines',
    'customers',
    'invoices'
  )
order by name;

-- 2. Catalog columns
select column_name
from information_schema.columns
where table_schema = 'public' and table_name = 'storefront_parts'
order by ordinal_position;

-- 3. Try the reads as the public role.
do $$
declare
  launched boolean;
  n integer;
begin
  launched := has_table_privilege('anon', 'public.storefront_parts', 'SELECT');

  begin
    set local role anon;
    select count(*) into n from public.storefront_parts;
    reset role;
    if launched then
      raise notice 'PASS anon can read storefront_parts (% rows visible to this check).', n;
    else
      raise notice 'FAIL anon read storefront_parts before the launch grant.';
    end if;
  exception when insufficient_privilege then
    reset role;
    if launched then
      raise notice 'FAIL anon cannot read storefront_parts after the launch grant.';
    else
      raise notice 'PASS anon cannot read storefront_parts yet. That is correct until website launch.';
    end if;
  end;

  begin
    set local role anon;
    perform qty from public.storefront_parts limit 1;
    reset role;
    raise notice 'FAIL anon can read a stock count column on storefront_parts.';
  exception
    when undefined_column then
      reset role;
      raise notice 'PASS storefront_parts has no qty column.';
    when insufficient_privilege then
      reset role;
      if launched then
        raise notice 'PASS anon cannot read qty on storefront_parts.';
      else
        raise notice 'PASS anon cannot read storefront_parts yet, so qty stays hidden.';
      end if;
  end;

  begin
    set local role anon;
    perform buy_price from public.inventory limit 1;
    reset role;
    raise notice 'FAIL anon can read inventory.';
  exception when insufficient_privilege then
    reset role;
    raise notice 'PASS anon cannot read inventory.';
  end;

  begin
    set local role anon;
    perform id from public.web_quote_requests limit 1;
    reset role;
    raise notice 'FAIL anon can read web_quote_requests.';
  exception when insufficient_privilege then
    reset role;
    raise notice 'PASS anon cannot read web_quote_requests.';
  end;

  begin
    set local role anon;
    perform id from public.web_quote_request_lines limit 1;
    reset role;
    raise notice 'FAIL anon can read web_quote_request_lines.';
  exception when insufficient_privilege then
    reset role;
    raise notice 'PASS anon cannot read web_quote_request_lines.';
  end;

  begin
    set local role anon;
    perform key from public.app_settings limit 1;
    reset role;
    raise notice 'FAIL anon can read app_settings.';
  exception when insufficient_privilege then
    reset role;
    raise notice 'PASS anon cannot read app_settings.';
  end;

  begin
    set local role anon;
    perform id from public.quotes limit 1;
    reset role;
    raise notice 'FAIL anon can read quotes.';
  exception when insufficient_privilege then
    reset role;
    raise notice 'PASS anon cannot read quotes.';
  end;
end $$;
