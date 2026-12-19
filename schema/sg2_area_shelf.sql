-- Area + Shelf. Safe to run more than once.
-- Adds one nullable column (and location only if it is missing). Does not change RLS, grants, policies, labels or stock.
begin;
alter table public.inventory add column if not exists location text;
alter table public.inventory add column if not exists area text;
comment on column public.inventory.area is
  'Area (Mezzanine, Parts Room, Warehouse Rack, or a team-added area). location holds the Shelf inside the area.';
create index if not exists inventory_area_idx on public.inventory (area);
create index if not exists inventory_location_idx on public.inventory (location);

-- One-time move: a shelf that is exactly an area name becomes that Area, with the shelf cleared.
-- The "area is null" guard keeps parts that already have an Area as they are. A rerun is not a no-op if a part with no Area has since been given a shelf named exactly like an area (for example shelf "Mezzanine" with no Area); run it once.
update public.inventory
set area = case lower(btrim(location, E' \t\n\r'))
             when 'mezzanine' then 'Mezzanine'
             when 'parts room' then 'Parts Room'
             when 'warehouse rack' then 'Warehouse Rack' end,
    location = null
where area is null
  and lower(btrim(location, E' \t\n\r')) in ('mezzanine', 'parts room', 'warehouse rack');
commit;
notify pgrst, 'reload schema';

-- Read-only checks (select only)
select column_name, data_type, is_nullable from information_schema.columns
where table_schema = 'public' and table_name = 'inventory' and column_name in ('location', 'area')
order by column_name;

select coalesce(area, '(no area)') as area,
       case when nullif(btrim(location), '') is null then '(no shelf)' else 'has shelf' end as shelf_state,
       count(*)
from public.inventory group by 1, 2 order by 1, 2;

-- Should be 0: shelf still exactly an area name, with no area
select count(*) as shelf_still_area_name from public.inventory
where area is null and lower(btrim(location, E' \t\n\r')) in ('mezzanine', 'parts room', 'warehouse rack');

-- Review list (decision 2A): shelf values that contain an area name but are not exactly one (left as shelf)
select btrim(location) as shelf_value, count(*) from public.inventory
where location ~* '(mezzanine|parts\s*room|warehouse\s*rack)'
  and lower(btrim(location, E' \t\n\r')) not in ('mezzanine', 'parts room', 'warehouse rack')
group by 1 order by 1;

select grantee, privilege_type from information_schema.role_table_grants
where table_schema = 'public' and table_name = 'inventory' order by grantee, privilege_type;
select policyname, cmd, roles from pg_policies
where schemaname = 'public' and tablename = 'inventory' order by policyname;
