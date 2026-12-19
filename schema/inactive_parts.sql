-- Inactive parts. Additive only. Safe to run more than once.
-- Adds three columns to inventory. Does not change RLS, grants, policies, stock or documents.
begin;
alter table public.inventory add column if not exists is_active boolean not null default true;
alter table public.inventory add column if not exists inactive_at timestamptz;
alter table public.inventory add column if not exists inactive_by text;
create index if not exists inventory_is_active_idx on public.inventory (is_active) where is_active = false;
commit;
notify pgrst, 'reload schema';
-- Read-only check: columns exist, and counts by state
select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public' and table_name = 'inventory'
  and column_name in ('is_active', 'inactive_at', 'inactive_by')
order by column_name;
select is_active, count(*) as parts from public.inventory group by is_active;
-- Read-only check: access unchanged
select grantee, privilege_type from information_schema.role_table_grants
where table_schema = 'public' and table_name = 'inventory' order by grantee, privilege_type;
select policyname, cmd, roles from pg_policies
where schemaname = 'public' and tablename = 'inventory' order by policyname;
