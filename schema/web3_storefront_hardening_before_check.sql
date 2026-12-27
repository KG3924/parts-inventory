-- Read-only pre-flight check before schema/web3_storefront_hardening.sql.
-- SELECTs only. Writes nothing.

-- 1. Confirm web2 tables and view exist.
select c.relname, c.relkind
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in (
    'storefront_parts',
    'web_quote_requests',
    'web_quote_request_lines',
    'web_quote_rate_events'
  )
order by c.relname;

-- 2. Confirm shop_save_new_quote exists (reused by shop_make_quote_from_web_request).
select p.proname, pg_get_function_identity_arguments(p.oid) as args
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'shop_save_new_quote';

-- 3. Check for any duplicate non-null quote_id on web_quote_requests (must be 0 rows).
select quote_id, count(*) as request_count
from public.web_quote_requests
where quote_id is not null
group by quote_id
having count(*) > 1;

-- 4. Current anon privileges on storefront objects.
select
  c.relname as object_name,
  has_table_privilege('anon', c.oid, 'SELECT') as anon_select,
  has_table_privilege('anon', c.oid, 'INSERT') as anon_insert,
  has_table_privilege('anon', c.oid, 'UPDATE') as anon_update,
  has_table_privilege('anon', c.oid, 'DELETE') as anon_delete
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in (
    'storefront_parts',
    'inventory',
    'web_quote_requests',
    'web_quote_request_lines',
    'web_quote_rate_events'
  )
order by c.relname;

-- 5. Current app_settings for web storefront.
select key, value
from public.app_settings
where key in ('web_storefront_categories', 'web_quote_inbox', 'web_quotes_enabled')
order by key;

-- 6. Anything that depends on the storefront_parts view (web3 drops and recreates it).
-- Expect 0 rows. A row here means stop and check before running web3.
select distinct
  dep.relname as dependent_object,
  dep.relkind as dependent_kind
from pg_depend d
join pg_rewrite rw on rw.oid = d.objid
join pg_class dep on dep.oid = rw.ev_class
join pg_class src on src.oid = d.refobjid
join pg_namespace n on n.oid = src.relnamespace
where n.nspname = 'public'
  and src.relname = 'storefront_parts'
  and dep.oid <> src.oid
order by dep.relname;

-- 7. Current storefront_parts columns (photo_path is expected here, before web3).
select ordinal_position, column_name
from information_schema.columns
where table_schema = 'public' and table_name = 'storefront_parts'
order by ordinal_position;
