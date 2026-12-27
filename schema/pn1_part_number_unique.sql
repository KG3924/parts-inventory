-- Part # unique index. Run only after schema/pn1_part_number_duplicates_before_check.sql
-- returns no rows, and after this build is on Pages and every phone has hard-refreshed.
-- Safe to re-run. Does not rewrite part numbers, sell factors, or any other column.
-- ZZ-10 and zz-10 can no longer both be saved. Surrounding spaces are ignored too.

begin;

create unique index if not exists inventory_part_number_norm_uidx
  on public.inventory (lower(btrim(part_number)));

commit;

-- Read-only check: the index exists.
select indexname, indexdef
from pg_indexes
where schemaname = 'public'
  and tablename = 'inventory'
  and indexname = 'inventory_part_number_norm_uidx';
