-- Read-only. Does location exist, and does area exist yet?
select column_name, data_type, is_nullable from information_schema.columns
where table_schema = 'public' and table_name = 'inventory' and column_name in ('location', 'area')
order by column_name;

-- Location values in use (counts only)
select coalesce(nullif(btrim(location, E' \t\n\r'), ''), '(blank)') as location_value, count(*)
from public.inventory group by 1 order by 2 desc, 1;
