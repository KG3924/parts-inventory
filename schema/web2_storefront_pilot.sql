-- Storefront pilot backend. Additive. Safe to run more than once.
-- The catalog view matches web3: no photo_path. If an older copy of this file
-- is ever run, run schema/web3_storefront_hardening.sql again afterward.
-- Creates the public catalog view, website quote-request tables, and staff settings.
-- Grants nothing new to anon. A re-run keeps anon SELECT if anon already had it.
-- The public catalog grant is a separate file:
--   schema/web2_DO_NOT_RUN_until_website_launch.sql
-- DO NOT RUN that go-live file yet.
--
-- Run once after this build is on Pages and every phone has hard-refreshed.
-- Needs schema/web1_show_on_website.sql already applied.
-- Does not send email. Does not change stock, prices, labels, or quotes.

begin;

-- Website categories live in app_settings so staff can open a new category
-- later with no SQL and no code change. Seed uses the spellings already on
-- parts (Arm, Blade, Motor). Matching ignores capitals, extra spaces, and a
-- trailing s, so Arms / blades / MOTORS still count.
insert into public.app_settings (key, value, updated_at)
select
  'web_storefront_categories',
  coalesce(
    (
      select jsonb_agg(to_jsonb(cat) order by cat)::text
      from (
        select distinct btrim(category) as cat
        from public.inventory
        where lower(btrim(category)) in ('arm', 'arms', 'blade', 'blades', 'motor', 'motors')
      ) seeded
    ),
    '["Arm","Blade","Motor"]'
  ),
  now()
where not exists (
  select 1 from public.app_settings where key = 'web_storefront_categories'
);

-- One In-Mar inbox for website requests. Blank until staff type it.
-- This SQL does not send email.
insert into public.app_settings (key, value, updated_at)
select 'web_quote_inbox', '', now()
where not exists (
  select 1 from public.app_settings where key = 'web_quote_inbox'
);

drop function if exists public.storefront_category_allowed(text);

-- Catalog view. Explicit columns only. No cost, buy price, sell factor,
-- vendor part number, supplier, shelf, area, qty, or valuation.
-- Not security_invoker: unsigned visitors must not be granted inventory.
-- The view owner reads inventory and the category setting, then returns
-- only these columns for parts that are ticked, active, and in a website category.
-- The category list is read inline so the public role never needs EXECUTE
-- on a helper function.
-- Remember whether anon could read the catalog before the view is dropped,
-- so a re-run after launch does not take the public catalog away.
select set_config(
  'storefront.anon_had_select',
  case
    when to_regclass('public.storefront_parts') is not null
     and has_table_privilege('anon', 'public.storefront_parts', 'SELECT')
    then 'on' else 'off'
  end,
  true
);

drop view if exists public.storefront_parts;
create view public.storefront_parts
with (security_barrier = true)
as
select
  i.part_number,
  i.web_description,
  i.web_fits as fits,
  i.category,
  i.web_lead_time as lead_time,
  case
    when coalesce(i.qty, 0) > 0 then 'In stock'
    else 'Call for availability'
  end as stock_band,
  (
    i.show_photo_on_website is true
    and nullif(btrim(i.web_photo_path), '') is not null
  ) as photo_on_website
from public.inventory i
where i.show_on_website is true
  and coalesce(i.is_active, true) is true
  and i.category is not null
  and btrim(i.category) <> ''
  and exists (
    select 1
    from public.app_settings s
    cross join lateral jsonb_array_elements_text(
      case
        when s.value is null or btrim(s.value) = '' then '[]'::jsonb
        when left(btrim(s.value), 1) = '[' then
          case
            when s.value ~ '^\s*\[' then s.value::jsonb
            else '[]'::jsonb
          end
        else to_jsonb(string_to_array(s.value, ','))
      end
    ) as cat(name)
    where s.key = 'web_storefront_categories'
      and regexp_replace(lower(btrim(cat.name)), 's$', '')
        = regexp_replace(lower(btrim(i.category)), 's$', '')
  );

comment on view public.storefront_parts is
  'Public spare-parts catalog. Quote only. No prices, no stock counts. Filtered by the web_storefront_categories setting.';

-- Grants are re-applied every run, because dropping the view drops them.
-- anon keeps SELECT only if it already had it before this run (the launch grant).
-- A first run, before launch, still grants nothing to anon.
-- authenticated gets SELECT only. service_role gets SELECT.
revoke all on table public.storefront_parts from public, anon, authenticated;
grant select on table public.storefront_parts to authenticated, service_role;
do $$
begin
  if coalesce(current_setting('storefront.anon_had_select', true), 'off') = 'on' then
    grant select on table public.storefront_parts to anon;
  end if;
end $$;

create table if not exists public.web_quote_requests (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  company text,
  email text not null,
  phone text,
  vessel_model text,
  serial_number text,
  tax_exempt_number text,
  notes text,
  status text not null default 'new',
  quote_id uuid references public.quotes (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.web_quote_requests drop constraint if exists web_quote_requests_status_known;
alter table public.web_quote_requests
  add constraint web_quote_requests_status_known
  check (status in ('new', 'quoted', 'closed'));

create index if not exists web_quote_requests_status_idx
  on public.web_quote_requests (status, created_at desc);
create index if not exists web_quote_requests_email_idx
  on public.web_quote_requests (lower(email), created_at desc);

create table if not exists public.web_quote_request_lines (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references public.web_quote_requests (id) on delete cascade,
  line_no integer not null default 1,
  inventory_id uuid references public.inventory (id) on delete set null,
  part_number text not null,
  qty integer not null,
  constraint web_quote_request_lines_qty_positive check (qty >= 1)
);

create index if not exists web_quote_request_lines_request_idx
  on public.web_quote_request_lines (request_id, line_no);

-- Rate-limit events. Service role only. No staff screen.
create table if not exists public.web_quote_rate_events (
  id uuid primary key default gen_random_uuid(),
  email_key text not null,
  ip_hash text not null,
  created_at timestamptz not null default now()
);

create index if not exists web_quote_rate_events_email_idx
  on public.web_quote_rate_events (email_key, created_at desc);
create index if not exists web_quote_rate_events_ip_idx
  on public.web_quote_rate_events (ip_hash, created_at desc);

alter table public.web_quote_requests enable row level security;
alter table public.web_quote_request_lines enable row level security;
alter table public.web_quote_rate_events enable row level security;

revoke all on table public.web_quote_requests from public, anon;
revoke all on table public.web_quote_request_lines from public, anon;
revoke all on table public.web_quote_rate_events from public, anon, authenticated;

grant select, insert, update, delete on table public.web_quote_requests to authenticated;
grant select, insert, update, delete on table public.web_quote_request_lines to authenticated;

drop policy if exists "shop read web_quote_requests" on public.web_quote_requests;
drop policy if exists "shop insert web_quote_requests" on public.web_quote_requests;
drop policy if exists "shop update web_quote_requests" on public.web_quote_requests;
drop policy if exists "shop delete web_quote_requests" on public.web_quote_requests;
create policy "shop read web_quote_requests"
  on public.web_quote_requests for select to authenticated using (true);
create policy "shop insert web_quote_requests"
  on public.web_quote_requests for insert to authenticated with check (true);
create policy "shop update web_quote_requests"
  on public.web_quote_requests for update to authenticated using (true) with check (true);
create policy "shop delete web_quote_requests"
  on public.web_quote_requests for delete to authenticated using (true);

drop policy if exists "shop read web_quote_request_lines" on public.web_quote_request_lines;
drop policy if exists "shop insert web_quote_request_lines" on public.web_quote_request_lines;
drop policy if exists "shop update web_quote_request_lines" on public.web_quote_request_lines;
drop policy if exists "shop delete web_quote_request_lines" on public.web_quote_request_lines;
create policy "shop read web_quote_request_lines"
  on public.web_quote_request_lines for select to authenticated using (true);
create policy "shop insert web_quote_request_lines"
  on public.web_quote_request_lines for insert to authenticated with check (true);
create policy "shop update web_quote_request_lines"
  on public.web_quote_request_lines for update to authenticated using (true) with check (true);
create policy "shop delete web_quote_request_lines"
  on public.web_quote_request_lines for delete to authenticated using (true);

-- No policies on web_quote_rate_events. Unsigned and staff cannot read it.

-- Trigger function stays in place. Revoke public/anon/staff EXECUTE.
-- Postgres checks EXECUTE when the trigger is created, not when it fires,
-- so the delete guard still runs.
revoke all on function public.inventory_guard_delete_open_quotes() from public;
revoke all on function public.inventory_guard_delete_open_quotes() from anon;
revoke all on function public.inventory_guard_delete_open_quotes() from authenticated;

commit;
notify pgrst, 'reload schema';

-- Read-only checks
select key, value
from public.app_settings
where key in ('web_storefront_categories', 'web_quote_inbox')
order by key;

select column_name
from information_schema.columns
where table_schema = 'public' and table_name = 'storefront_parts'
order by ordinal_position;

select
  has_table_privilege('anon', 'public.storefront_parts', 'SELECT') as anon_can_read_catalog,
  has_table_privilege('authenticated', 'public.storefront_parts', 'SELECT') as staff_can_read_catalog,
  has_table_privilege('anon', 'public.inventory', 'SELECT') as anon_can_read_inventory,
  has_table_privilege('anon', 'public.web_quote_requests', 'SELECT') as anon_can_read_requests,
  has_table_privilege('anon', 'public.web_quote_request_lines', 'SELECT') as anon_can_read_request_lines;

select
  has_function_privilege('anon', 'public.inventory_guard_delete_open_quotes()', 'EXECUTE') as anon_can_run_delete_guard,
  has_function_privilege('authenticated', 'public.inventory_guard_delete_open_quotes()', 'EXECUTE') as staff_can_run_delete_guard,
  has_function_privilege('public', 'public.inventory_guard_delete_open_quotes()', 'EXECUTE') as public_can_run_delete_guard;

select tgname, tgenabled
from pg_trigger
where tgname = 'inventory_delete_open_quotes';
