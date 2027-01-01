-- WEB2 local tests. Throwaway Postgres only. No live Supabase. ZZ names only.
-- Load: psql -v ON_ERROR_STOP=1 -f schema/tests/web2_storefront.test.sql

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin;
  end if;
end $$;

grant usage on schema public to anon, authenticated, service_role;

-- Supabase default privileges in public (live default_acls): anon, authenticated and
-- service_role get ALL on new tables and sequences and EXECUTE on new functions.
-- Set before the first public table so the stub tables get them too.
-- Each migration's own REVOKE statements still apply afterwards.
alter default privileges in schema public grant all on tables to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to postgres, anon, authenticated, service_role;

-- Live also records the same defaults for supabase_admin. Local Postgres has no such role,
-- and nothing here is created by it, so it is added only to mirror the catalog.
do $$
begin
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'supabase_admin') then
    create role supabase_admin nologin;
  end if;
end $$;
alter default privileges for role supabase_admin in schema public grant all on tables to postgres, anon, authenticated, service_role;
alter default privileges for role supabase_admin in schema public grant all on sequences to postgres, anon, authenticated, service_role;
alter default privileges for role supabase_admin in schema public grant all on functions to postgres, anon, authenticated, service_role;

create table if not exists public.app_settings (
  key text primary key,
  value text,
  updated_at timestamptz default now()
);

create table if not exists public.inventory (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  part_number text not null,
  category text,
  qty integer not null default 0,
  qty_used integer default 0,
  buy_price numeric,
  sell_price numeric,
  is_active boolean not null default true,
  show_on_website boolean not null default false,
  show_photo_on_website boolean not null default false,
  web_description text,
  web_fits text,
  web_lead_time text,
  web_photo_path text
);

create table if not exists public.quotes (
  id uuid primary key default gen_random_uuid(),
  number text
);

create or replace function public.inventory_guard_delete_open_quotes()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  return null;
end;
$$;

grant execute on function public.inventory_guard_delete_open_quotes() to public;

drop trigger if exists inventory_delete_open_quotes on public.inventory;
create trigger inventory_delete_open_quotes
  after delete on public.inventory
  for each statement execute function public.inventory_guard_delete_open_quotes();

revoke all on table public.inventory from anon;
revoke all on table public.app_settings from anon;
grant select, insert, update, delete on table public.inventory to authenticated;
grant select, insert, update, delete on table public.app_settings to authenticated;

\i schema/web2_storefront_pilot.sql
\i schema/web2_storefront_pilot.sql

insert into public.inventory (
  name, part_number, category, qty, buy_price, sell_price, is_active,
  show_on_website, show_photo_on_website, web_description, web_fits, web_lead_time, web_photo_path
) values
  ('ZZ Arm', 'ZZ-ARM', 'Arm', 4, 10, 25, true, true, true, 'ZZ arm for the website', 'ZZ 24V', '2 weeks', 'arm/photo.jpg'),
  ('ZZ Blade', 'ZZ-BLADE', 'blades', 0, 8, 20, true, true, false, 'ZZ blade', 'ZZ 18in', '4 weeks', 'blade/photo.jpg'),
  ('ZZ Motor', 'ZZ-MOTOR', 'MOTOR', 2, 40, 90, true, true, true, 'ZZ motor', 'ZZ helm', '3 weeks', null),
  ('ZZ Hidden arm', 'ZZ-HIDE', 'Arm', 9, 10, 25, true, false, false, 'not ticked', null, null, null),
  ('ZZ Inactive blade', 'ZZ-OFF', 'Blade', 3, 8, 20, false, true, false, 'inactive', null, null, null),
  ('ZZ Pump', 'ZZ-PUMP', 'Pump', 5, 12, 30, true, true, false, 'ZZ pump', null, null, null),
  ('ZZ No price leak', 'ZZ-COST', 'Arm', 1, 99, 199, true, true, false, 'cost must stay private', null, null, null);

do $$
declare
  cols text[];
  n integer;
  band text;
  photo text;
  allowed boolean;
begin
  select array_agg(column_name order by ordinal_position) into cols
  from information_schema.columns
  where table_schema = 'public' and table_name = 'storefront_parts';
  if cols <> array['part_number','web_description','fits','category','lead_time','stock_band','photo_on_website'] then
    raise exception 'FAIL catalog columns were %', cols;
  end if;
  raise notice 'PASS catalog has the explicit public columns only';

  if has_table_privilege('anon', 'public.storefront_parts', 'SELECT') then
    raise exception 'FAIL main SQL granted anon SELECT on storefront_parts';
  end if;
  raise notice 'PASS main SQL grants nothing to anon on the catalog';

  if has_table_privilege('anon', 'public.inventory', 'SELECT')
     or has_table_privilege('anon', 'public.web_quote_requests', 'SELECT')
     or has_table_privilege('anon', 'public.web_quote_request_lines', 'SELECT') then
    raise exception 'FAIL anon can read a shop table';
  end if;
  raise notice 'PASS anon cannot read inventory or quote-request tables';

  if has_function_privilege('anon', 'public.inventory_guard_delete_open_quotes()', 'EXECUTE')
     or has_function_privilege('public', 'public.inventory_guard_delete_open_quotes()', 'EXECUTE') then
    raise exception 'FAIL delete-guard function is still executable by public or anon';
  end if;
  raise notice 'PASS public and anon cannot execute the delete-guard function';

  select count(*) into n from public.storefront_parts;
  if n <> 4 then
    raise exception 'FAIL expected 4 catalog rows, got %', n;
  end if;
  raise notice 'PASS catalog shows ticked active Arm/Blade/Motor parts, including spelling variants';

  if exists (select 1 from public.storefront_parts where part_number in ('ZZ-HIDE', 'ZZ-OFF', 'ZZ-PUMP')) then
    raise exception 'FAIL catalog included a hidden, inactive, or non-pilot part';
  end if;
  raise notice 'PASS unticked, inactive, and Pump parts stay off the catalog';

  select stock_band into band from public.storefront_parts where part_number = 'ZZ-ARM';
  if band <> 'In stock' then
    raise exception 'FAIL ZZ-ARM stock band was %', band;
  end if;
  select stock_band into band from public.storefront_parts where part_number = 'ZZ-BLADE';
  if band <> 'Call for availability' then
    raise exception 'FAIL ZZ-BLADE stock band was %', band;
  end if;
  raise notice 'PASS stock shows as a band, never a count';

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'storefront_parts' and column_name = 'photo_path'
  ) then
    raise exception 'FAIL catalog still exposes photo_path';
  end if;
  raise notice 'PASS catalog does not expose photo_path';

  update public.app_settings
    set value = '["Arm","Blade","Motor","Pump"]'
    where key = 'web_storefront_categories';
  if not exists (select 1 from public.storefront_parts where part_number = 'ZZ-PUMP') then
    raise exception 'FAIL opening Pump on the category setting did not add the pump';
  end if;
  raise notice 'PASS a new website category needs only the setting, no view rewrite';

  update public.app_settings
    set value = '["Arm","Blade","Motor"]'
    where key = 'web_storefront_categories';

  delete from public.inventory where part_number = 'ZZ-COST';
  raise notice 'PASS delete guard trigger still runs after EXECUTE revoke';
end $$;

\i schema/web2_DO_NOT_RUN_until_website_launch.sql

do $$
begin
  if not has_table_privilege('anon', 'public.storefront_parts', 'SELECT') then
    raise exception 'FAIL launch grant did not give anon SELECT on storefront_parts';
  end if;
  raise notice 'PASS launch grant lets anon read the catalog view';
end $$;

set role anon;
select part_number, web_description, fits, category, lead_time, stock_band, photo_on_website
from public.storefront_parts
order by part_number;
reset role;

do $$
begin
  begin
    set local role anon;
    perform buy_price from public.inventory limit 1;
    reset role;
    raise exception 'FAIL anon read inventory';
  exception when insufficient_privilege then
    reset role;
    raise notice 'PASS anon still cannot read inventory after launch';
  end;

  begin
    set local role anon;
    perform id from public.web_quote_requests limit 1;
    reset role;
    raise exception 'FAIL anon read web_quote_requests';
  exception when insufficient_privilege then
    reset role;
    raise notice 'PASS anon still cannot read web_quote_requests after launch';
  end;
end $$;

\i schema/web2_anon_storefront_check.sql
