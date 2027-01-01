-- Throwaway local Postgres stubs for CRM C1 tests. No real customer data.
-- Load this first, then the shop / archive / vessels schema files, then
-- schema/crm1_followup.sql, then schema/tests/crm1_followup.test.sql.

do $$
begin
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'service_role') then
    create role service_role nologin;
  end if;
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'authenticator') then
    create role authenticator nologin;
  end if;
end $$;

create schema if not exists auth;
create schema if not exists extensions;

create table if not exists auth.users (
  id uuid primary key,
  email text
);

create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid $$;

create or replace function auth.jwt()
returns jsonb language sql stable
as $$
  select case
    when coalesce(pg_catalog.current_setting('request.jwt.claim.email', true), '') = '' then null::jsonb
    else pg_catalog.jsonb_build_object('email', pg_catalog.current_setting('request.jwt.claim.email', true))
  end
$$;

grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant execute on function auth.jwt() to anon, authenticated, service_role;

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

create table if not exists public.inventory (
  id uuid primary key default gen_random_uuid(),
  part_number text,
  name text,
  qty integer default 0,
  qty_used integer default 0,
  buy_price numeric,
  sell_price numeric,
  source text,
  location text,
  category text,
  barcode text,
  updated_by text,
  updated_at timestamptz default now()
);

create table if not exists public.inventory_adjustments (
  id uuid primary key default gen_random_uuid(),
  inventory_id uuid,
  part_number text,
  name text,
  action text not null,
  qty_before integer,
  qty_after integer,
  changed_by text,
  details text,
  created_at timestamptz default now()
);

grant usage on schema public to anon, authenticated, service_role;

