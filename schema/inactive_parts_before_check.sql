-- Read-only. Do the inactive-parts columns exist yet?
select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public' and table_name = 'inventory'
  and column_name in ('is_active', 'inactive_at', 'inactive_by', 'area', 'location')
order by column_name;
-- Read-only. Access before the change (compare with the check in inactive_parts.sql)
select grantee, privilege_type from information_schema.role_table_grants
where table_schema = 'public' and table_name = 'inventory' order by grantee, privilege_type;
select policyname, cmd, roles from pg_policies
where schemaname = 'public' and tablename = 'inventory' order by policyname;
