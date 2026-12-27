-- Read-only. Run this first. It lists part numbers that would block the unique index.
-- Capitals and surrounding spaces do not count as different numbers.
-- This file writes nothing. Clean up every row it returns before running
-- schema/pn1_part_number_unique.sql.

-- Groups that share the same part # after trim and lower-case.
select
  lower(btrim(part_number)) as part_key,
  count(*) as copies,
  string_agg(part_number || ' — ' || coalesce(name, ''), ' | ' order by part_number, name) as parts
from public.inventory
group by 1
having count(*) > 1
order by 1;

-- Rows whose stored part # has leading or trailing spaces.
select id, part_number, name
from public.inventory
where part_number is distinct from btrim(part_number)
order by part_number, name;
