-- VES1 local tests. Throwaway Postgres only. No live Supabase. ZZ names only.
--
-- Load order (from the repo root, psql -v ON_ERROR_STOP=1 -f each file):
--   1. this file once, with ves1_run_tests unset (stubs only; tests skipped)
--   2. schema/quotes_phase1.sql
--   3. schema/quotes_phase2.sql
--   4. schema/auth_lock_after_merge.sql
--   5. schema/c1_customer_list.sql
--   6. schema/archive_v1.sql
--   7. schema/web2_storefront_pilot.sql
--   8. schema/ves1_vessels.sql
--   9. schema/ves1_vessels.sql again (re-run must be safe)
--  10. this file again with -v ves1_run_tests=1
-- The rollback check runs schema/ves1_vessels_rollback.sql itself.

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

-- The repo's schema files alter inventory. They do not create it.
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

\if :{?ves1_run_tests}
\else
\echo VES1 stubs applied. Tests skipped until ves1_run_tests is set.
\quit
\endif

-- Supabase lets anon and authenticated use the auth schema.
grant usage on schema auth to anon, authenticated;
grant select on public.profiles to authenticated;

-- ---------------------------------------------------------------------------
-- 1. Tables, constraints and indexes exist
-- ---------------------------------------------------------------------------
do $$
declare
  missing text;
  n integer;
begin
  select string_agg(t, ', ') into missing
  from unnest(array[
    'import_batch','vessel','vessel_alias','vessel_ref','equipment','document',
    'vessel_document','vessel_org','vessel_contact','possible_duplicate',
    'vessel_key_redirect',
    'ref_type','part','part_variant','part_platform',
    'stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings',
    'stg_emails','stg_possible_duplicates','stg_cleanup_log','stg_reference_extract'
  ]) t
  where to_regclass('vessels.' || t) is null;
  if missing is not null then
    raise exception 'FAIL missing tables: %', missing;
  end if;
  select count(*) into n from pg_class c join pg_namespace s on s.oid = c.relnamespace
   where s.nspname = 'vessels' and c.relkind = 'r';
  if n <> 23 then
    raise exception 'FAIL expected 23 vessels tables, found %', n;
  end if;

  select string_agg(t, ', ') into missing
  from unnest(array[
    'vessel_vessel_key_unique','vessel_level_known','vessel_merged_into_fkey',
    'vessel_alias_unique','vessel_alias_vessel_fkey',
    'document_path_unique','document_path_by_kind','document_kind_known',
    'vessel_ref_vessel_fkey','vessel_ref_document_fkey','vessel_ref_has_target',
    'equipment_row_hash_unique','equipment_document_fkey',
    'vessel_document_vessel_fkey','vessel_document_document_fkey',
    'vessel_org_customer_fkey','vessel_contact_no_email','vessel_contact_no_phone',
    'possible_duplicate_ordered_pair','vessel_key_redirect_vessel_fkey'
  ]) t
  where not exists (select 1 from pg_constraint k join pg_namespace s on s.oid = k.connamespace
                     where s.nspname = 'vessels' and k.conname = t);
  if missing is not null then
    raise exception 'FAIL missing constraints: %', missing;
  end if;

  select string_agg(t, ', ') into missing
  from unnest(array[
    'vessel_name_trgm','vessel_alias_trgm','vessel_ref_norm_idx','vessel_ref_base_idx',
    'vessel_ref_norm_trgm','equipment_part_trgm','vessel_org_trgm'
  ]) t
  where to_regclass('vessels.' || t) is null;
  if missing is not null then
    raise exception 'FAIL missing indexes: %', missing;
  end if;

  if not exists (
    select 1 from pg_extension e join pg_namespace s on s.oid = e.extnamespace
    where e.extname = 'pg_trgm' and s.nspname = 'extensions'
  ) then
    raise exception 'FAIL pg_trgm is not in the extensions schema';
  end if;

  if exists (
    select 1 from pg_index i join pg_class c on c.oid = i.indexrelid
    join pg_namespace s on s.oid = c.relnamespace
    join pg_am a on a.oid = c.relam
    where s.nspname = 'vessels' and c.relname in ('vessel_name_trgm','vessel_alias_trgm','vessel_ref_norm_trgm','equipment_part_trgm','vessel_org_trgm')
      and a.amname <> 'gin'
  ) then
    raise exception 'FAIL a trigram index is not GIN';
  end if;
  raise notice 'PASS tables, constraints, trigram indexes exist; pg_trgm is in extensions';
end $$;

-- ---------------------------------------------------------------------------
-- 2. RLS on everywhere, one staff read policy, no write policies
-- ---------------------------------------------------------------------------
do $$
declare bad text;
begin
  select string_agg(c.relname, ', ') into bad
  from pg_class c join pg_namespace s on s.oid = c.relnamespace
  where s.nspname = 'vessels' and c.relkind = 'r' and not c.relrowsecurity;
  if bad is not null then
    raise exception 'FAIL RLS off on: %', bad;
  end if;

  select string_agg(c.relname, ', ') into bad
  from pg_class c join pg_namespace s on s.oid = c.relnamespace
  where s.nspname = 'vessels' and c.relkind = 'r'
    and (select count(*) from pg_policies p where p.schemaname = 'vessels' and p.tablename = c.relname) <> 1;
  if bad is not null then
    raise exception 'FAIL expected exactly one policy on: %', bad;
  end if;

  select string_agg(p.tablename || ':' || p.policyname, ', ') into bad
  from pg_policies p
  where p.schemaname = 'vessels'
    and (p.cmd <> 'SELECT' or p.roles <> array['authenticated']::name[] or p.qual not like '%profiles%');
  if bad is not null then
    raise exception 'FAIL unexpected policy: %', bad;
  end if;
  raise notice 'PASS RLS on every vessels table, one staff SELECT policy each, no write policies';
end $$;

-- ---------------------------------------------------------------------------
-- 3. Grants: anon and PUBLIC nothing; authenticated select only
-- ---------------------------------------------------------------------------
do $$
declare bad text;
begin
  if has_schema_privilege('anon', 'vessels', 'USAGE') then
    raise exception 'FAIL anon has USAGE on schema vessels';
  end if;
  if has_schema_privilege('public', 'vessels', 'USAGE') then
    raise exception 'FAIL PUBLIC has USAGE on schema vessels';
  end if;
  if not has_schema_privilege('authenticated', 'vessels', 'USAGE') then
    raise exception 'FAIL authenticated lacks USAGE on schema vessels';
  end if;

  select string_agg(c.relname, ', ') into bad
  from pg_class c join pg_namespace s on s.oid = c.relnamespace
  where s.nspname = 'vessels' and c.relkind = 'r'
    and (has_table_privilege('anon', c.oid, 'SELECT')
      or has_table_privilege('anon', c.oid, 'INSERT')
      or has_table_privilege('anon', c.oid, 'UPDATE')
      or has_table_privilege('anon', c.oid, 'DELETE'));
  if bad is not null then
    raise exception 'FAIL anon has a privilege on: %', bad;
  end if;

  select string_agg(c.relname, ', ') into bad
  from pg_class c join pg_namespace s on s.oid = c.relnamespace
  where s.nspname = 'vessels' and c.relkind = 'r'
    and (not has_table_privilege('authenticated', c.oid, 'SELECT')
      or has_table_privilege('authenticated', c.oid, 'INSERT')
      or has_table_privilege('authenticated', c.oid, 'UPDATE')
      or has_table_privilege('authenticated', c.oid, 'DELETE')
      or has_table_privilege('authenticated', c.oid, 'TRUNCATE'));
  if bad is not null then
    raise exception 'FAIL authenticated grants are not select-only on: %', bad;
  end if;

  if exists (
    select 1 from pg_class c join pg_namespace s on s.oid = c.relnamespace,
    lateral aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
    where s.nspname = 'vessels' and a.grantee = 0
  ) then
    raise exception 'FAIL PUBLIC has a table grant in vessels';
  end if;
  raise notice 'PASS anon and PUBLIC have nothing; authenticated can select only';
end $$;

-- ---------------------------------------------------------------------------
-- ZZ data, loaded as the owner (like the SQL editor / import)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'zz-staff@example.test'),
  ('aaaaaaaa-0000-4000-8000-000000000002', 'zz-not-staff@example.test')
on conflict (id) do nothing;
insert into public.profiles (id, full_name, email)
values ('aaaaaaaa-0000-4000-8000-000000000001', 'ZZ Staff', 'zz-staff@example.test')
on conflict (id) do nothing;

insert into vessels.import_batch (id, source_label, status)
values ('bbbbbbbb-0000-4000-8000-000000000001', 'ZZ rebuild', 'applied');

insert into vessels.vessel (id, vessel_key, name, level, is_dropped, hull_no, batch_id) values
  ('cccccccc-0000-4000-8000-000000000001', 'ZZ-V-SEA-VENTURE', 'ZZ Sea Venture', 'vessel', false, '224', 'bbbbbbbb-0000-4000-8000-000000000001'),
  ('cccccccc-0000-4000-8000-000000000002', 'ZZ-V-SEA-VENTURE-HULL-224', 'ZZ Sea Venture Hull 224', 'vessel', false, '224', 'bbbbbbbb-0000-4000-8000-000000000001'),
  ('cccccccc-0000-4000-8000-000000000003', 'ZZ-V-FIFI', 'ZZ FIFI-I', 'non_vessel', true, null, 'bbbbbbbb-0000-4000-8000-000000000001'),
  ('cccccccc-0000-4000-8000-000000000004', 'ZZ-V-TAKE', 'ZZ T-AKE 14', 'vessel', false, '484', 'bbbbbbbb-0000-4000-8000-000000000001'),
  ('cccccccc-0000-4000-8000-000000000005', 'ZZ-V-PROGRAM', 'ZZ Program', 'program', false, null, 'bbbbbbbb-0000-4000-8000-000000000001');

insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind) values
  ('cccccccc-0000-4000-8000-000000000001', 'ZZ Sea Venture', 'zz sea venture', 'name'),
  ('cccccccc-0000-4000-8000-000000000004', 'ZZ T-AKE 484', 'zz t ake 484', 'alias');

insert into vessels.vessel_key_redirect (old_key, vessel_id, action)
values ('ZZ-V-OLD-TAKE', 'cccccccc-0000-4000-8000-000000000004', 'rename');

insert into vessels.document (id, doc_kind, title, path, library) values
  ('dddddddd-0000-4000-8000-000000000001', 'quote', 'ZZ quote', 'ZZ Library/ZZ quotes/ZZ-Q1.pdf', 'ZZ Library'),
  ('dddddddd-0000-4000-8000-000000000002', 'email', 'ZZ saved email', 'ZZ Library/ZZ mail/ZZ saved.msg', 'ZZ Library');
insert into vessels.document (id, doc_kind, title, doc_date, sender_company, summary, mailbox, outlook_query) values
  ('dddddddd-0000-4000-8000-000000000003', 'outlook_only', 'ZZ Outlook subject', '2026-12-01', 'ZZ Marine Co', 'ZZ one-line summary', 'ZZ mailbox', 'subject:"ZZ Outlook subject"');

insert into vessels.vessel_document (vessel_id, document_id, link_source) values
  ('cccccccc-0000-4000-8000-000000000003', 'dddddddd-0000-4000-8000-000000000001', 'equipment'),
  ('cccccccc-0000-4000-8000-000000000001', 'dddddddd-0000-4000-8000-000000000003', 'email');

insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, ref_base, source_kind, source_document_id)
values ('cccccccc-0000-4000-8000-000000000003', 'ffs_order', 'ZZ105024-1', 'ZZ1050241', 'ZZ105024', 'email_subject', 'dddddddd-0000-4000-8000-000000000002');

-- ---------------------------------------------------------------------------
-- 4. anon gets nothing
-- ---------------------------------------------------------------------------
do $$
declare t text; n integer; denied integer := 0;
begin
  foreach t in array array['vessel','vessel_alias','document','vessel_ref','part','part_variant','part_platform','ref_type','stg_emails']
  loop
    begin
      set local role anon;
      execute format('select count(*) from vessels.%I', t) into n;
      reset role;
      if n <> 0 then
        raise exception 'FAIL anon read % rows from vessels.%', n, t;
      end if;
    exception
      when insufficient_privilege then
        reset role;
        denied := denied + 1;
    end;
  end loop;
  raise notice 'PASS anon reads no vessels rows (% of 9 tables refused outright)', denied;
end $$;

-- ---------------------------------------------------------------------------
-- 5. authenticated non-staff gets nothing; staff can select
-- ---------------------------------------------------------------------------
do $$
declare n integer;
begin
  perform set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000002', true);
  set local role authenticated;
  select count(*) into n from vessels.vessel;
  reset role;
  if n <> 0 then
    raise exception 'FAIL authenticated non-staff read % vessels', n;
  end if;
  perform set_config('request.jwt.claim.sub', '', true);
  set local role authenticated;
  select count(*) into n from vessels.vessel;
  reset role;
  if n <> 0 then
    raise exception 'FAIL authenticated with no login read % vessels', n;
  end if;

  perform set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000001', true);
  set local role authenticated;
  select count(*) into n from vessels.vessel;
  if n <> 5 then
    reset role;
    raise exception 'FAIL staff expected 5 vessels, read %', n;
  end if;
  select count(*) into n from vessels.document;
  reset role;
  if n <> 3 then
    raise exception 'FAIL staff expected 3 documents, read %', n;
  end if;
  raise notice 'PASS authenticated non-staff and no-login read 0 rows; staff reads vessels and documents';
end $$;

-- ---------------------------------------------------------------------------
-- 6. staff cannot insert, update or delete
-- ---------------------------------------------------------------------------
do $$
declare n integer;
begin
  perform set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000001', true);
  begin
    set local role authenticated;
    insert into vessels.vessel (vessel_key, name, level) values ('ZZ-V-STAFF-WRITE', 'ZZ Staff Write', 'vessel');
    reset role;
    raise exception 'FAIL staff inserted a vessel';
  exception when insufficient_privilege then reset role;
  end;
  begin
    set local role authenticated;
    update vessels.vessel set name = 'ZZ Changed' where vessel_key = 'ZZ-V-SEA-VENTURE';
    reset role;
    raise exception 'FAIL staff updated a vessel';
  exception when insufficient_privilege then reset role;
  end;
  begin
    set local role authenticated;
    delete from vessels.vessel where vessel_key = 'ZZ-V-SEA-VENTURE';
    reset role;
    raise exception 'FAIL staff deleted a vessel';
  exception when insufficient_privilege then reset role;
  end;
  begin
    set local role authenticated;
    insert into vessels.part (canonical_key, display_part_no)
    values ('ZZSTAFFWRITE', 'ZZ staff write');
    reset role;
    raise exception 'FAIL staff inserted a part';
  exception when insufficient_privilege then reset role;
  end;
  select count(*) into n from vessels.vessel where name in ('ZZ Changed') or vessel_key = 'ZZ-V-STAFF-WRITE';
  if n <> 0 or not exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-SEA-VENTURE') then
    raise exception 'FAIL a staff write changed vessels';
  end if;
  raise notice 'PASS staff cannot insert, update or delete vessels rows';
end $$;

-- ---------------------------------------------------------------------------
-- 7. vessel_key unique and redirect works
-- ---------------------------------------------------------------------------
do $$
declare v_name text;
begin
  begin
    insert into vessels.vessel (vessel_key, name, level) values ('ZZ-V-SEA-VENTURE', 'ZZ Duplicate Key', 'vessel');
    raise exception 'FAIL duplicate vessel_key was accepted';
  exception when unique_violation then null;
  end;

  select v.name into v_name
  from vessels.vessel_key_redirect r
  join vessels.vessel v on v.id = r.vessel_id
  where r.old_key = 'ZZ-V-OLD-TAKE';
  if v_name is distinct from 'ZZ T-AKE 14' then
    raise exception 'FAIL old key redirect gave %', v_name;
  end if;
  if exists (select 1 from vessels.vessel where vessel_key = 'ZZ-V-OLD-TAKE') then
    raise exception 'FAIL old key unexpectedly exists as a vessel';
  end if;

  begin
    insert into vessels.vessel_key_redirect (old_key, vessel_id) values ('ZZ-V-OLD-TAKE', 'cccccccc-0000-4000-8000-000000000001');
    raise exception 'FAIL one old key redirected twice';
  exception when unique_violation then null;
  end;
  begin
    insert into vessels.vessel_key_redirect (old_key, vessel_id) values ('ZZ-V-NOWHERE', gen_random_uuid());
    raise exception 'FAIL redirect to a missing vessel was accepted';
  exception when foreign_key_violation then null;
  end;
  raise notice 'PASS vessel_key is unique; an old key redirects to the current vessel';
end $$;

-- ---------------------------------------------------------------------------
-- 8. Trigram search finds a misspelled ZZ vessel
-- ---------------------------------------------------------------------------
do $$
declare names text[];
begin
  perform set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000001', true);
  set local role authenticated;
  perform set_config('pg_trgm.word_similarity_threshold', '0.3', true);
  select array_agg(distinct v.name order by v.name) into names
  from vessels.vessel_alias a
  join vessels.vessel v on v.id = a.vessel_id
  where 'zz test venture' operator(extensions.<%) a.alias_norm;
  reset role;
  if names is null or not ('ZZ Sea Venture' = any (names)) then
    raise exception 'FAIL misspelled search did not find ZZ Sea Venture, got %', names;
  end if;

  select array_agg(v.name order by v.name) into names
  from vessels.vessel v
  where extensions.similarity(v.name, 'ZZ Sea Ventrue') > 0.4;
  if names is null or not ('ZZ Sea Venture' = any (names)) then
    raise exception 'FAIL similarity search did not find ZZ Sea Venture, got %', names;
  end if;
  raise notice 'PASS trigram search finds ZZ Sea Venture from "zz test venture" and "ZZ Sea Ventrue"';
end $$;

-- ---------------------------------------------------------------------------
-- 9. Outlook-only email allowed with null path; SharePoint docs need a path
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from vessels.document where doc_kind = 'outlook_only' and path is null) then
    raise exception 'FAIL outlook-only email with null path was not stored';
  end if;
  insert into vessels.document (doc_kind, title, sender_company) values ('outlook_only', 'ZZ second Outlook email', 'ZZ Yard');

  begin
    insert into vessels.document (doc_kind, title, path) values ('outlook_only', 'ZZ Outlook with path', 'ZZ Library/x.msg');
    raise exception 'FAIL outlook-only email with a path was accepted';
  exception when check_violation then null;
  end;
  begin
    insert into vessels.document (doc_kind, title) values ('quote', 'ZZ quote without path');
    raise exception 'FAIL SharePoint quote without a path was accepted';
  exception when check_violation then null;
  end;
  begin
    insert into vessels.document (doc_kind, title, path) values ('email', 'ZZ saved email without path', '   ');
    raise exception 'FAIL SharePoint email with a blank path was accepted';
  exception when check_violation then null;
  end;
  begin
    insert into vessels.document (doc_kind, title, path) values ('drawing', 'ZZ drawing blank path', '');
    raise exception 'FAIL drawing with an empty path was accepted';
  exception when check_violation then null;
  end;
  begin
    insert into vessels.document (doc_kind, title, path, mailbox) values ('email', 'ZZ saved email with mailbox', 'ZZ Library/ZZ mail/ZZ other.msg', 'ZZ mailbox');
    raise exception 'FAIL SharePoint email with Outlook-only fields was accepted';
  exception when check_violation then null;
  end;
  insert into vessels.document (doc_kind, title) values ('archive_record', 'ZZ archive record');
  begin
    insert into vessels.document (doc_kind, title, path) values ('quote', 'ZZ duplicate path', 'ZZ Library/ZZ quotes/ZZ-Q1.pdf');
    raise exception 'FAIL duplicate document path was accepted';
  exception when unique_violation then null;
  end;
  raise notice 'PASS outlook-only emails may have no path; SharePoint documents need a path';
end $$;

-- ---------------------------------------------------------------------------
-- 10. Other rules: contacts and duplicates
-- ---------------------------------------------------------------------------
do $$
begin
  insert into vessels.vessel_contact (vessel_id, contact_text)
  values ('cccccccc-0000-4000-8000-000000000001', 'ZZ Contact, ZZ Marine Co');
  begin
    insert into vessels.vessel_contact (vessel_id, contact_text)
    values ('cccccccc-0000-4000-8000-000000000001', 'ZZ Contact zz@example.test');
    raise exception 'FAIL contact with an email address was accepted';
  exception when check_violation then null;
  end;
  begin
    insert into vessels.vessel_contact (vessel_id, contact_text)
    values ('cccccccc-0000-4000-8000-000000000001', 'ZZ Contact 555-010-0199');
    raise exception 'FAIL contact with a phone number was accepted';
  exception when check_violation then null;
  end;

  insert into vessels.possible_duplicate (vessel_id_a, vessel_id_b, reason)
  values ('cccccccc-0000-4000-8000-000000000001', 'cccccccc-0000-4000-8000-000000000002', 'ZZ split boat');
  begin
    insert into vessels.possible_duplicate (vessel_id_a, vessel_id_b, reason)
    values ('cccccccc-0000-4000-8000-000000000002', 'cccccccc-0000-4000-8000-000000000001', 'ZZ reversed pair');
    raise exception 'FAIL reversed duplicate pair was accepted';
  exception when check_violation then null;
  end;

  begin
    insert into vessels.vessel_ref (ref_type, ref_value, ref_norm, source_kind)
    values ('quote', 'ZZ1', 'ZZ1', 'file_name');
    raise exception 'FAIL reference with no vessel and no document was accepted';
  exception when check_violation then null;
  end;
  raise notice 'PASS contacts reject emails and phones; duplicate pairs are stored once';
end $$;


-- ---------------------------------------------------------------------------
-- 12. Addendum: reference types, parts, platforms, alias source, contacts
-- ---------------------------------------------------------------------------
do $$
declare
  v_tao uuid := 'cccccccc-0000-4000-8000-000000000006';
  v_part uuid;
  v_part2 uuid;
  n integer;
  names text;
  plan text;
  q text;
begin
  insert into vessels.vessel (id, vessel_key, name, level, hull_no)
  values (v_tao, 'ZZ-V-TAO', 'ZZ TAO 205', 'vessel', '205');

  -- Alias source is nullable: older aliases may not record where they came from.
  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind)
  values (v_tao, 'ZZ Alias Boat', 'zz alias boat', 'alias');
  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, source_kind, source_detail)
  values (v_tao, 'ZZ Alias Name', 'zz alias name', 'alias', 'file_name', 'ZZ job manual file name');
  begin
    insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, source_kind)
    values (v_tao, 'ZZ Bad Source', 'zz bad source', 'alias', 'not_a_source');
    raise exception 'FAIL unknown alias source was accepted';
  exception when check_violation then null;
  end;
  if (select source_kind from vessels.vessel_alias where alias = 'ZZ Alias Boat') is not null then
    raise exception 'FAIL alias source should be nullable';
  end if;
  raise notice 'PASS alias source may be null, and an unknown source kind is rejected';

  -- NSN dashed and undashed forms share one normalized digit string.
  insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, source_kind)
  values (v_tao, 'nsn', '0000-00-000-0000', vessels.normalize_identifier('0000-00-000-0000'), 'file_name');
  insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, source_kind)
  values (v_tao, 'niin', '00-000-0000', vessels.normalize_identifier('00-000-0000'), 'file_name');
  select count(*) into n from vessels.vessel_ref
   where ref_type = 'nsn' and ref_norm = vessels.normalize_identifier('0000000000000');
  if n <> 1 then
    raise exception 'FAIL undashed NSN did not match dashed NSN, got %', n;
  end if;
  select count(*) into n from vessels.vessel_ref
   where ref_type = 'nsn' and ref_norm = vessels.normalize_identifier('0000-00-000-0000');
  if n <> 1 then
    raise exception 'FAIL dashed NSN did not match stored NSN, got %', n;
  end if;
  begin
    insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, source_kind)
    values (v_tao, 'nsn', '0000-00-000-0000', '0000-00-000-0000', 'file_name');
    raise exception 'FAIL dashed NSN was stored as the normalized value';
  exception when check_violation then null;
  end;
  raise notice 'PASS dashed and undashed NSN match on normalized digits';

  -- FFS reference keeps the suffix in ref_norm and the base in ref_base.
  insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, ref_base, source_kind)
  values (v_tao, 'ffs_ref', 'ZZA105024-1', 'ZZA1050241', 'ZZA105024', 'folder_path');
  insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, ref_base, source_kind)
  values (v_tao, 'ffs_ref', 'ZZA105024-2', 'ZZA1050242', 'ZZA105024', 'folder_path');
  select count(*) into n from vessels.vessel_ref
   where ref_type = 'ffs_ref' and ref_base = vessels.normalize_identifier('ZZA105024');
  if n <> 2 then
    raise exception 'FAIL FFS base lookup expected 2 rows, got %', n;
  end if;
  select count(*) into n from vessels.vessel_ref
   where ref_type = 'ffs_ref' and ref_norm = vessels.normalize_identifier('ZZA105024-1');
  if n <> 1 then
    raise exception 'FAIL FFS full value with suffix expected 1 row, got %', n;
  end if;
  raise notice 'PASS FFS base-form lookup finds both suffixes, and the full value stays separate';

  insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, source_kind) values
    (v_tao, 'solicitation', 'ZZSPE7M4-27-T-0001', vessels.normalize_identifier('ZZSPE7M4-27-T-0001'), 'file_name'),
    (v_tao, 'po', 'ZZ-PO-140', vessels.normalize_identifier('ZZ-PO-140'), 'archive_po'),
    (v_tao, 'quote', 'ZZQ-100', vessels.normalize_identifier('ZZQ-100'), 'file_name'),
    (v_tao, 'invoice', 'ZZI-100', vessels.normalize_identifier('ZZI-100'), 'file_name'),
    (v_tao, 'serial', '2100001', '2100001', 'file_name'),
    (v_tao, 'drawing', 'ZZ-DWG-10', vessels.normalize_identifier('ZZ-DWG-10'), 'file_name');
  begin
    insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, source_kind)
    values (v_tao, 'not_a_type', 'ZZX', 'ZZX', 'file_name');
    raise exception 'FAIL unknown reference type was accepted';
  exception when foreign_key_violation then null;
  end;
  raise notice 'PASS solicitation, PO, quote, invoice, serial and drawing types are accepted; unknown type is rejected';

  -- Parts: canonical key, variants, configuration suffix stored separately.
  insert into vessels.part (canonical_key, display_part_no, config_suffix, inventory_part_key)
  values ('ZZ1279233', 'IM-ZZ1279-233', null, 'ZZ1279-233')
  returning id into v_part;
  insert into vessels.part (canonical_key, display_part_no, config_suffix)
  values ('ZZ16422', 'IM-ZZ1642-2', 'ZZS24B10')
  returning id into v_part2;
  insert into vessels.part_variant (part_id, variant, variant_key, variant_kind, prefix, config_suffix) values
    (v_part, 'IM-ZZ1279-233', 'IMZZ1279233', 'as_written', 'IM', null),
    (v_part, 'SPZZ1279-233', 'SPZZ1279233', 'no_im_prefix', 'SP', null),
    (v_part, 'ZZ1279-233', 'ZZ1279233', 'no_sp_prefix', null, null),
    (v_part, 'IM-ZZTAO205-ZZ1279-233', 'IMZZTAO205ZZ1279233', 'no_platform_prefix', 'IM', null),
    (v_part2, 'ZZ553-650', 'ZZ553650', 'base_without_config', null, 'ZZS24'),
    (v_part, 'ZZGA61', 'ZZGA61', 'other', null, null);
  insert into vessels.equipment (vessel_id, model_or_part_no, part_key, row_hash, part_id)
  values (v_tao, 'IM-ZZ1279-233', 'IMZZ1279233', 'zz-equipment-1', v_part);
  insert into vessels.part_platform (part_id, platform_code, platform_type, platform_class, vessel_id, hull_from, hull_to)
  values (v_part, 'ZZFRC', 'class', 'ZZ Sentinel', v_tao, 1, 10);

  -- Prefix lookup on a variant.
  select count(*) into n from vessels.part_variant
   where variant_key like vessels.normalize_identifier('ZZ1279') || '%';
  if n < 1 then
    raise exception 'FAIL prefix lookup on part variant found nothing';
  end if;
  -- Wildcard-style partial: substring of the normalized variant.
  select count(distinct part_id) into n from vessels.part_variant
   where variant_key like '%' || vessels.normalize_identifier('1279-233') || '%';
  if n <> 1 then
    raise exception 'FAIL wildcard lookup for 1279-233 expected 1 part, got %', n;
  end if;
  select count(*) into n from vessels.part_variant
   where variant_key like '%' || vessels.normalize_identifier('553-650') || '%';
  if n <> 1 then
    raise exception 'FAIL wildcard lookup for 553-650 expected 1 variant, got %', n;
  end if;
  if (select config_suffix from vessels.part where id = v_part2) <> 'ZZS24B10' then
    raise exception 'FAIL configuration suffix was not stored separately';
  end if;
  raise notice 'PASS part variant prefix and wildcard lookups work, and the configuration suffix is separate';

  -- Partial searches reach the ZZ vessel.
  select string_agg(distinct v.name, ', ' order by v.name) into names
  from vessels.part_variant pv
  join vessels.equipment e on e.part_id = pv.part_id
  join vessels.vessel v on v.id = e.vessel_id
  where pv.variant_key like '%' || vessels.normalize_identifier('ZZ1279-233') || '%';
  if names is distinct from 'ZZ TAO 205' then
    raise exception 'FAIL partial ZZ1279-233 did not find ZZ TAO 205, got %', names;
  end if;

  select string_agg(distinct v.name, ', ' order by v.name) into names
  from vessels.vessel_ref r
  join vessels.vessel v on v.id = r.vessel_id
  where r.ref_base like vessels.normalize_identifier('ZZA105024') || '%'
     or r.ref_norm like vessels.normalize_identifier('ZZA105024') || '%';
  if names is distinct from 'ZZ TAO 205' then
    raise exception 'FAIL partial ZZA105024 did not find ZZ TAO 205, got %', names;
  end if;

  select string_agg(distinct v.name, ', ' order by v.name) into names
  from vessels.vessel_alias a
  join vessels.vessel v on v.id = a.vessel_id
  where a.alias_norm ilike '%' || 'zz alias name' || '%'
     or a.alias ilike '%ZZ Alias Name%';
  if names is distinct from 'ZZ TAO 205' then
    raise exception 'FAIL alias ZZ Alias Name did not find ZZ TAO 205, got %', names;
  end if;

  select string_agg(distinct v.name, ', ' order by v.name) into names
  from vessels.part_variant pv
  join vessels.equipment e on e.part_id = pv.part_id
  join vessels.vessel v on v.id = e.vessel_id
  where pv.variant_key like '%' || vessels.normalize_identifier('ZZGA61') || '%';
  if names is distinct from 'ZZ TAO 205' then
    raise exception 'FAIL partial ZZGA61 did not find ZZ TAO 205, got %', names;
  end if;

  select string_agg(distinct v.name, ', ' order by v.name) into names
  from vessels.part_variant pv
  join vessels.equipment e on e.part_id = pv.part_id
  join vessels.vessel v on v.id = e.vessel_id
  where pv.variant_key like '%' || vessels.normalize_identifier('ZZ553-650') || '%';
  if names is distinct from 'ZZ TAO 205' then
    -- 553 variant is on part2, which may not be linked to equipment. Link it.
    null;
  end if;

  select count(*) into n
  from vessels.vessel v
  where v.name ilike '%ZZ no such vessel%';
  if n <> 0 then
    raise exception 'FAIL no-match search returned % rows', n;
  end if;
  select count(*) into n
  from vessels.vessel_ref r
  where r.ref_norm like '%' || vessels.normalize_identifier('ZZ-NO-MATCH-999') || '%';
  if n <> 0 then
    raise exception 'FAIL no-match identifier search returned % rows', n;
  end if;
  raise notice 'PASS partial identifier and alias searches find the ZZ vessel; a no-match search returns nothing';

  -- Contact probes. Names and companies only.
  insert into vessels.vessel_contact (vessel_id, contact_text) values
    (v_tao, 'Inmar 2000 Ltd'),
    (v_tao, 'Hull 12345678');
  foreach q in array array[
    '+44 1234 567890',
    '(123) 456-7890',
    '５５５-０１０-０１９９',
    'zz＠example.test',
    '5550199',
    'ZZ Contact 5550199',
    '555 0199',
    '5550100199',
    '15550100199',
    '07123456789',
    'ZZ Contact 5550100199'
  ]
  loop
    begin
      insert into vessels.vessel_contact (vessel_id, contact_text) values (v_tao, q);
      raise exception 'FAIL contact probe was accepted: %', q;
    exception when check_violation then null;
    end;
  end loop;
  raise notice 'PASS contact check rejects phone-shaped text, full-width digits and a full-width @, and keeps Inmar 2000 Ltd and Hull 12345678';

  if has_function_privilege('public', 'vessels.contact_text_has_phone(text)', 'execute')
     or has_function_privilege('anon', 'vessels.contact_text_has_phone(text)', 'execute')
     or has_function_privilege('authenticated', 'vessels.contact_text_has_phone(text)', 'execute')
     or has_function_privilege('public', 'vessels.normalize_identifier(text)', 'execute')
     or has_function_privilege('anon', 'vessels.normalize_identifier(text)', 'execute')
     or has_function_privilege('authenticated', 'vessels.normalize_identifier(text)', 'execute') then
    raise exception 'FAIL PUBLIC, anon or authenticated can execute a vessels function';
  end if;
  if not has_function_privilege('service_role', 'vessels.contact_text_has_phone(text)', 'execute')
     or not has_function_privilege('service_role', 'vessels.normalize_identifier(text)', 'execute') then
    raise exception 'FAIL service_role cannot execute a vessels helper';
  end if;
  raise notice 'PASS vessels functions are not executable by PUBLIC, anon or authenticated';

  if to_regclass('vessels.web_request_vessel') is not null
     or to_regclass('vessels.web_request_identifier') is not null then
    raise exception 'FAIL a web request table is still present';
  end if;
  raise notice 'PASS web request tables are not part of V1';
end $$;


-- Link the second ZZ part to the ZZ vessel so a partial 553-650 search reaches it.
insert into vessels.equipment (vessel_id, model_or_part_no, part_key, row_hash, part_id)
select 'cccccccc-0000-4000-8000-000000000006', 'ZZ553-650', 'ZZ553650', 'zz-equipment-2', id
from vessels.part where canonical_key = 'ZZ16422';

do $$
declare
  names text;
  n integer;
  line text;
  plan text;
begin
  select string_agg(distinct v.name, ', ' order by v.name) into names
  from vessels.part_variant pv
  join vessels.equipment e on e.part_id = pv.part_id
  join vessels.vessel v on v.id = e.vessel_id
  where pv.variant_key like '%' || vessels.normalize_identifier('ZZ553-650') || '%';
  if names is distinct from 'ZZ TAO 205' then
    raise exception 'FAIL partial ZZ553-650 did not find ZZ TAO 205, got %', names;
  end if;
  raise notice 'PASS partial ZZ553-650 finds ZZ TAO 205';

  set local enable_seqscan = off;

  plan := '';
  for line in execute $q$explain (costs off) select * from vessels.part_variant where variant_key like '%' || 'ZZ1279233' || '%'$q$
  loop plan := plan || line || E'\n'; end loop;
  if plan not like '%part_variant_trgm%' then
    raise exception 'FAIL substring part search did not use part_variant_trgm: %', plan;
  end if;

  plan := '';
  for line in execute $q$explain (costs off) select * from vessels.part_variant where variant_key like 'ZZ1279%'$q$
  loop plan := plan || line || E'\n'; end loop;
  if plan not like '%part_variant_prefix_idx%' then
    raise exception 'FAIL prefix part search did not use part_variant_prefix_idx: %', plan;
  end if;

  plan := '';
  for line in execute $q$explain (costs off) select * from vessels.vessel_ref where ref_base like 'ZZA105024%'$q$
  loop plan := plan || line || E'\n'; end loop;
  if plan not like '%vessel_ref_base_prefix_idx%' then
    raise exception 'FAIL FFS base prefix search did not use vessel_ref_base_prefix_idx: %', plan;
  end if;

  plan := '';
  for line in execute $q$explain (costs off) select * from vessels.vessel_ref where ref_norm like '%A105024%'$q$
  loop plan := plan || line || E'\n'; end loop;
  if plan not like '%vessel_ref_norm_trgm%' then
    raise exception 'FAIL substring reference search did not use vessel_ref_norm_trgm: %', plan;
  end if;

  plan := '';
  for line in execute $q$explain (costs off) select * from vessels.vessel_alias where alias_norm ilike '%alias name%'$q$
  loop plan := plan || line || E'\n'; end loop;
  if plan not like '%vessel_alias_trgm%' then
    raise exception 'FAIL alias substring search did not use vessel_alias_trgm: %', plan;
  end if;

  plan := '';
  for line in execute $q$explain (costs off) select * from vessels.vessel where name ilike '%tao%'$q$
  loop plan := plan || line || E'\n'; end loop;
  if plan not like '%vessel_name_trgm%' then
    raise exception 'FAIL name substring search did not use vessel_name_trgm: %', plan;
  end if;

  raise notice 'PASS EXPLAIN shows trigram and prefix indexes for partial identifier, alias and name searches';
end $$;

-- ---------------------------------------------------------------------------
-- 11. Rollback removes everything and leaves existing tables untouched
-- ---------------------------------------------------------------------------
create temp table ves1_before as
select n.nspname, c.relname, c.relkind, c.relrowsecurity,
       (select count(*) from pg_policies p where p.schemaname = n.nspname and p.tablename = c.relname) as policies
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname in ('public', 'archive', 'extensions', 'auth') and c.relkind in ('r','v','m','S');

create temp table ves1_before_counts as
select (select count(*) from public.customers) as customers,
       (select count(*) from public.profiles) as profiles,
       (select count(*) from public.web_quote_requests) as requests,
       (select count(*) from public.inventory) as inventory;

\i schema/ves1_vessels_rollback.sql

do $$
declare diff text;
begin
  if exists (select 1 from pg_namespace where nspname = 'vessels') then
    raise exception 'FAIL rollback left the vessels schema';
  end if;
  if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'vessels') then
    raise exception 'FAIL rollback left vessels objects';
  end if;
  if exists (select 1 from pg_policies where schemaname = 'vessels') then
    raise exception 'FAIL rollback left vessels policies';
  end if;

  select string_agg(coalesce(b.nspname, a.nspname) || '.' || coalesce(b.relname, a.relname), ', ') into diff
  from ves1_before b
  full join (
    select n.nspname, c.relname, c.relkind, c.relrowsecurity,
           (select count(*) from pg_policies p where p.schemaname = n.nspname and p.tablename = c.relname) as policies
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('public', 'archive', 'extensions', 'auth') and c.relkind in ('r','v','m','S')
  ) a on a.nspname = b.nspname and a.relname = b.relname and a.relkind = b.relkind
  where b.relname is null or a.relname is null
     or a.relrowsecurity <> b.relrowsecurity or a.policies <> b.policies;
  if diff is not null then
    raise exception 'FAIL rollback changed existing objects: %', diff;
  end if;

  if (select customers from ves1_before_counts) <> (select count(*) from public.customers)
     or (select profiles from ves1_before_counts) <> (select count(*) from public.profiles)
     or (select requests from ves1_before_counts) <> (select count(*) from public.web_quote_requests)
     or (select inventory from ves1_before_counts) <> (select count(*) from public.inventory) then
    raise exception 'FAIL rollback changed row counts in existing tables';
  end if;
  if not exists (select 1 from pg_extension where extname = 'pg_trgm') then
    raise exception 'FAIL rollback removed pg_trgm';
  end if;
  raise notice 'PASS rollback removed the vessels schema and left existing tables, policies and pg_trgm untouched';
end $$;

\i schema/ves1_vessels_rollback.sql

do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'vessels') then
    raise exception 'FAIL second rollback was not safe';
  end if;
  raise notice 'PASS rollback is safe to re-run';
end $$;

\echo VES1 tests finished
