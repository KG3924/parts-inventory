-- Vendor part # on parts. Safe to run more than once.
-- Adds one nullable column. Does not change RLS, grants, policies, labels or stock.
begin;
alter table public.inventory add column if not exists vendor_part_number text;
comment on column public.inventory.vendor_part_number is
  'Vendor part # for ordering and documents. Internal part # (part_number) and label ID (barcode) stay unchanged.';
commit;
notify pgrst, 'reload schema';
-- Read-only check: the column exists, and who can touch inventory
select column_name, data_type, is_nullable
from information_schema.columns
where table_schema = 'public' and table_name = 'inventory'
  and column_name in ('part_number', 'barcode', 'source', 'location', 'vendor_part_number')
order by column_name;
select grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public' and table_name = 'inventory'
order by grantee, privilege_type;
select policyname, cmd, roles
from pg_policies
where schemaname = 'public' and tablename = 'inventory'
order by policyname;
