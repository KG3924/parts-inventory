-- Read-only grants and row-security check. Paste into the Supabase SQL editor.
-- This file writes nothing. It lists every public table, view, and function
-- that the anon role (unsigned / public) or the authenticated role (signed-in
-- staff) can touch, plus whether row security is on for each table.
--
-- How to read the first result (tables and views):
--   anon_select / anon_insert / anon_update / anon_delete
--     true means the public key can try that action.
--     For shop data these should all be false.
--   rls_enabled
--     true means row security is on. false on a table the public can select
--     is a problem.
--   A view with anon_select true is only safe if that view is meant to be public.
--     Today no storefront view should exist.
--
-- How to read the second result (functions):
--   anon_execute true means the public can call that function.
--   Staff functions such as shop_save_po should be false for anon and true
--   for authenticated.
--
-- How to read the third result (policies):
--   roles containing anon, or a policy with no role limit, would let unsigned
--   visitors through if a grant also exists. Shop policies should say authenticated.

-- 1. Tables and views in public.
select
  c.relname as name,
  case c.relkind
    when 'r' then 'table'
    when 'p' then 'partitioned table'
    when 'v' then 'view'
    when 'm' then 'materialized view'
    else c.relkind::text
  end as kind,
  c.relrowsecurity as rls_enabled,
  c.relforcerowsecurity as rls_forced,
  has_table_privilege('anon', c.oid, 'SELECT') as anon_select,
  has_table_privilege('anon', c.oid, 'INSERT') as anon_insert,
  has_table_privilege('anon', c.oid, 'UPDATE') as anon_update,
  has_table_privilege('anon', c.oid, 'DELETE') as anon_delete,
  has_table_privilege('authenticated', c.oid, 'SELECT') as staff_select,
  has_table_privilege('authenticated', c.oid, 'INSERT') as staff_insert,
  has_table_privilege('authenticated', c.oid, 'UPDATE') as staff_update,
  has_table_privilege('authenticated', c.oid, 'DELETE') as staff_delete
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relkind in ('r', 'p', 'v', 'm')
order by kind, name;

-- 2. Functions in public.
select
  p.proname as name,
  pg_get_function_identity_arguments(p.oid) as arguments,
  has_function_privilege('anon', p.oid, 'EXECUTE') as anon_execute,
  has_function_privilege('authenticated', p.oid, 'EXECUTE') as staff_execute
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and not exists (
    select 1
    from pg_depend d
    where d.objid = p.oid
      and d.deptype = 'e'
  )
order by name, arguments;

-- 3. Row-security policies in public.
select
  tablename as table_name,
  policyname,
  cmd,
  roles,
  qual as using_expression,
  with_check
from pg_policies
where schemaname = 'public'
order by tablename, policyname;
