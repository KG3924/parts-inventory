-- Bin / Box sub-location on parts. Safe to run more than once.
-- Adds one nullable column. Does not change RLS, grants, policies, labels or stock.
-- The app trims values and saves blank as null.
begin;
alter table public.inventory add column if not exists bin text;
comment on column public.inventory.bin is
  'Optional Bin / Box within the shelf. Parts with the same Bin / Box stay together.';
commit;
notify pgrst, 'reload schema';
-- Read-only check: the column exists, is nullable, and is text
select column_name, data_type, is_nullable
from information_schema.columns
where table_schema = 'public' and table_name = 'inventory'
  and column_name = 'bin';
