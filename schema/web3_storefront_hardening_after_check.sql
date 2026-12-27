-- Read-only verification after schema/web3_storefront_hardening.sql.
-- SELECTs only. Writes nothing.

-- 1. New columns exist.
select table_name, column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public'
  and (
    (table_name = 'web_quote_requests' and column_name in ('client_request_id', 'content_hash', 'draft_quote_created_at', 'email_status', 'email_error', 'email_attempted_at'))
    or (table_name = 'web_quote_request_lines' and column_name in ('is_manual'))
  )
order by table_name, column_name;

-- 2. Kill switch setting. web_quotes_enabled must be 'false' after web3 (unless staff already changed it on purpose).
select key, value
from public.app_settings
where key in ('web_quotes_enabled', 'web_quote_inbox', 'web_storefront_categories')
order by key;

-- 3. Unique indexes exist.
select indexname, tablename
from pg_indexes
where schemaname = 'public'
  and indexname in (
    'web_quote_requests_client_request_id_uidx',
    'web_quote_requests_quote_id_uidx'
  )
order by indexname;

-- 4. Anon still has SELECT ONLY on storefront_parts and NOTHING on tables.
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

-- 5. New functions: anon and public must be FALSE; only intended roles TRUE.
select
  p.proname as function_name,
  has_function_privilege('public', p.oid, 'EXECUTE') as public_exec,
  has_function_privilege('anon', p.oid, 'EXECUTE') as anon_exec,
  has_function_privilege('authenticated', p.oid, 'EXECUTE') as staff_exec,
  has_function_privilege('service_role', p.oid, 'EXECUTE') as service_exec
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in (
    'web_quote_check_and_record_rate',
    'web_quote_submit_request',
    'web_quote_record_email_result',
    'shop_make_quote_from_web_request'
  )
order by p.proname;
