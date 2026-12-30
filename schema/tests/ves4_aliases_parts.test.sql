-- VES4 local tests. Throwaway local Postgres only. Do not run on Supabase.
-- The first statement refuses to run unless ves.local_test is 'yes'.
--
-- How to run (throwaway local Postgres only), from the repo root:
--   PGOPTIONS='-c ves.local_test=yes' psql -v ON_ERROR_STOP=1 -f schema/tests/ves4_aliases_parts.test.sql -d <db>
-- Requires V1, V2, V3, and V4 (schema/ves4_aliases_parts.sql).

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- ---------------------------------------------------------------------------
-- 1. Function ACLs, RLS, table grants (authenticated read-only, staging locked,
--    service_role CRUD), and required indexes
-- ---------------------------------------------------------------------------
do $$
declare
  bad text;
  t text;
begin
  if exists (
    select 1
    from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace,
    lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where ns.nspname = 'vessels'
      and p.proname like 'ves4_%'
      and (a.grantee = 0 or a.grantee in ('anon'::regrole::oid, 'authenticated'::regrole::oid))
  ) then
    raise exception 'FAIL PUBLIC, anon or authenticated can execute a ves4_* function';
  end if;

  select string_agg(p.proname, ', ') into bad
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname = 'vessels' and p.proname like 'ves4_%'
    and not has_function_privilege('service_role', p.oid, 'execute');
  if bad is not null then
    raise exception 'FAIL service_role lacks execute on: %', bad;
  end if;

  foreach t in array array['part_index', 'vessel_alias_extra', 'platform_map', 'search_term', 'org_alias']
  loop
    if not (select relrowsecurity from pg_class where oid = ('vessels.' || t)::regclass)
       or has_table_privilege('anon', 'vessels.' || t, 'SELECT')
       or not has_table_privilege('authenticated', 'vessels.' || t, 'SELECT')
       or has_table_privilege('authenticated', 'vessels.' || t, 'INSERT')
       or has_table_privilege('authenticated', 'vessels.' || t, 'UPDATE')
       or has_table_privilege('authenticated', 'vessels.' || t, 'DELETE')
       or not has_table_privilege('service_role', 'vessels.' || t, 'SELECT')
       or not has_table_privilege('service_role', 'vessels.' || t, 'INSERT')
       or not has_table_privilege('service_role', 'vessels.' || t, 'UPDATE')
       or not has_table_privilege('service_role', 'vessels.' || t, 'DELETE') then
      raise exception 'FAIL RLS or grants wrong on vessels.%', t;
    end if;
  end loop;

  foreach t in array array['stg_v4_alias_extra', 'stg_v4_org_alias']
  loop
    if not (select relrowsecurity from pg_class where oid = ('vessels.' || t)::regclass)
       or has_table_privilege('anon', 'vessels.' || t, 'SELECT')
       or has_table_privilege('authenticated', 'vessels.' || t, 'SELECT')
       or not has_table_privilege('service_role', 'vessels.' || t, 'INSERT') then
      raise exception 'FAIL staging lockdown or service_role grant wrong on vessels.%', t;
    end if;
  end loop;

  if to_regclass('vessels.part_index_variant_prefix_idx') is null
     or to_regclass('vessels.part_index_variant_trgm_idx') is null
     or to_regclass('vessels.vessel_alias_extra_norm_prefix_idx') is null
     or to_regclass('vessels.vessel_alias_extra_norm_trgm_idx') is null
     or to_regclass('vessels.search_term_tsv_idx') is null
     or to_regclass('vessels.search_term_trgm_idx') is null
     or to_regclass('vessels.org_alias_norm_prefix_idx') is null then
    raise exception 'FAIL one or more V4 indexes are missing';
  end if;

  raise notice 'PASS V4 function ACLs, RLS, grants, staging lockdown, and indexes';
end $$;

-- ---------------------------------------------------------------------------
-- 2. Part variant normalization keeps meaningful differences
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from vessels.ves4_part_variants('IM-FRC-1279-553-650') where variant_kind = 'full' and variant_key = 'IMFRC1279553650')
     or not exists (select 1 from vessels.ves4_part_variants('IM-FRC-1279-553-650') where variant_kind = 'no_prefix' and variant_key = '1279553650')
     or not exists (select 1 from vessels.ves4_part_variants('IM-FRC-1279-553-650') where variant_kind = 'segment' and variant_key = '553650') then
    raise exception 'FAIL IM-FRC-1279-553-650 variants wrong';
  end if;
  if not exists (select 1 from vessels.ves4_part_variants('SP1588-312') where variant_kind = 'full' and variant_key = 'SP1588312')
     or not exists (select 1 from vessels.ves4_part_variants('SP1588-312') where variant_kind = 'no_prefix' and variant_key = '1588312') then
    raise exception 'FAIL SP1588-312 variants wrong';
  end if;
  if not exists (select 1 from vessels.ves4_part_variants('IM-CVN-GA61') where variant_kind = 'full' and variant_key = 'IMCVNGA61')
     or not exists (select 1 from vessels.ves4_part_variants('IM-CVN-GA61') where variant_kind = 'no_prefix' and variant_key = 'GA61') then
    raise exception 'FAIL IM-CVN-GA61 variants wrong';
  end if;
  if not exists (select 1 from vessels.ves4_part_variants('1279-233-001') where variant_kind = 'full' and variant_key = '1279233001')
     or not exists (select 1 from vessels.ves4_part_variants('1279-233-001') where variant_kind = 'base_stem' and variant_key = '1279233') then
    raise exception 'FAIL 1279-233-001 base_stem wrong';
  end if;
  if not exists (select 1 from vessels.ves4_part_variants('1770BB11AF55NML - 70NM 110VDC') where variant_kind = 'full' and variant_key = '1770BB11AF55NML')
     or not exists (select 1 from vessels.ves4_part_variants('ZZ Assembly P/N: SP1588-312-975') where variant_kind = 'base_stem' and variant_key = '1588312') then
    raise exception 'FAIL description/PN extraction in ves4_part_variants broken';
  end if;
  raise notice 'PASS V4 part variants normalize prefixes, suffixes, and segments while keeping meaningful differences';
end $$;

-- ---------------------------------------------------------------------------
-- 3. Run full apply, 0-change re-apply, staff preservation, authenticated RLS
--    read/write enforcement, and batch rollback using ZZ fixtures
-- ---------------------------------------------------------------------------
begin;

do $$
declare
  b_seed uuid := '88888888-0000-4000-8000-000000000001';
  v_cls uuid;
  v_mem uuid;
  v_staff_uid uuid := '88888888-0000-4000-8000-000000000099';
begin
  insert into public.profiles (id, role) values (v_staff_uid, 'staff') on conflict do nothing;
  insert into vessels.import_batch (id, source_label, status) values (b_seed, 'ZZ V4 seed', 'applied');

  insert into vessels.vessel (vessel_key, name, level, class_type, builder_shipyard, batch_id)
  values ('ZZ-FRC-CLASS', 'ZZ FRC Class', 'class', 'FRC', 'ZZ Yard', b_seed) returning id into v_cls;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, builder_shipyard, batch_id)
  values ('ZZ-FRC-101', 'ZZ FRC 101', 'vessel', 'FRC 101', 'FRC', 'ZZ Yard', b_seed) returning id into v_mem;

  insert into vessels.equipment (vessel_id, brand_manufacturer, equipment_family, model_or_part_no, part_key, row_hash, batch_id)
  values (v_mem, 'ZZ Brand', 'ZZ Wiper', 'IM-FRC-1279-553-650', 'IMFRC1279553650', md5('zz-eq-v4-1'), b_seed);

  insert into vessels.vessel_org (vessel_id, org_name, org_norm, role, batch_id)
  values (v_mem, 'ZZ Marine Services LLC', 'zz marine services llc', 'counterpart', b_seed);

  -- Staff-owned derived alias must survive reload and batch rollback
  insert into vessels.vessel_alias_extra (vessel_id, alias, alias_norm, source_kind, confidence, review_state, origin)
  values (v_mem, 'ZZ Staff Nickname', 'zz staff nickname', 'curated', 'high', 'approved', 'staff');
end $$;

-- Execute V4 staging + apply + re-apply as service_role
set local role service_role;

do $$
declare
  b_v4 uuid := '88888888-0000-4000-8000-000000000010';
  r1 jsonb;
  r2 jsonb;
begin
  if current_user <> 'service_role' then raise exception 'FAIL not running as service_role'; end if;

  insert into vessels.import_batch (id, source_label, status) values (b_v4, 'ZZ V4 test batch', 'staged');
  insert into vessels.stg_v4_alias_extra (batch_id, row_no, vessel_id, alias, source_kind, source_key, confidence, review_state)
  values
    (b_v4, 1, 'ZZ-FRC-101', 'ZZ Derived Equipment Alias', 'equipment', 'eq:zz', 'high', 'approved'),
    (b_v4, 2, 'ZZ-FRC-101', 'ZZ Job Manual Alias', 'file_name', 'file:zz', 'medium', 'needs_review');
  insert into vessels.stg_v4_org_alias (batch_id, row_no, alias, canonical_org, source_kind)
  values (b_v4, 1, 'ZZ Marine Services', 'ZZ Marine Services LLC', 'vessel_org');

  r1 := vessels.ves4_apply_batch(b_v4, '{"v4_alias_extra": 2, "v4_org_alias": 1}'::jsonb);
  if (r1 -> 'changes' ->> 'vessel_alias_extra_changed')::int <> 2
     or (r1 -> 'changes' ->> 'org_alias_changed')::int <> 1
     or (r1 -> 'changes' ->> 'part_index_changed')::int < 3
     or (r1 -> 'changes' ->> 'platform_map_changed')::int < 1
     or (r1 -> 'changes' ->> 'search_term_changed')::int < 4 then
    raise exception 'FAIL service_role V4 apply unexpected changes: %', r1 -> 'changes';
  end if;

  -- Confirm zero orphan links in platform_map
  if exists (
    select 1 from vessels.platform_map pm
    left join vessels.vessel p on p.id = pm.platform_id
    left join vessels.vessel v on v.id = pm.vessel_id
    where p.id is null or v.id is null or pm.platform_id = pm.vessel_id
  ) then
    raise exception 'FAIL orphan or self-link in platform_map';
  end if;

  -- Re-apply same batch: 0 changes
  r2 := vessels.ves4_apply_batch(b_v4);
  if (r2 -> 'changes' ->> 'vessel_alias_extra_changed')::int <> 0
     or (r2 -> 'changes' ->> 'org_alias_changed')::int <> 0
     or (r2 -> 'changes' ->> 'part_index_changed')::int <> 0
     or (r2 -> 'changes' ->> 'platform_map_changed')::int <> 0
     or (r2 -> 'changes' ->> 'search_term_changed')::int <> 0 then
    raise exception 'FAIL second V4 apply changed rows: %', r2 -> 'changes';
  end if;

  raise notice 'PASS service_role V4 apply and 0-change re-apply succeeded';
end $$;

reset role;

-- Verify authenticated RLS: non-staff sees 0 rows; staff sees rows; writes refused
create or replace function auth.uid() returns uuid language sql stable as 'select ''88888888-0000-4000-8000-000000000099''::uuid';
set local role authenticated;

do $$
declare c integer;
begin
  select count(*) into c from vessels.part_index;
  if c < 3 then raise exception 'FAIL authenticated staff cannot read part_index (got %)', c; end if;
  select count(*) into c from vessels.vessel_alias_extra;
  if c < 3 then raise exception 'FAIL authenticated staff cannot read vessel_alias_extra (got %)', c; end if;
  select count(*) into c from vessels.platform_map;
  if c < 1 then raise exception 'FAIL authenticated staff cannot read platform_map (got %)', c; end if;
  select count(*) into c from vessels.search_term;
  if c < 4 then raise exception 'FAIL authenticated staff cannot read search_term (got %)', c; end if;
  select count(*) into c from vessels.org_alias;
  if c < 1 then raise exception 'FAIL authenticated staff cannot read org_alias (got %)', c; end if;

  begin
    insert into vessels.org_alias (org_norm, canonical_org, alias, source_kind) values ('zz', 'zz', 'ZZ', 'curated');
    raise exception 'FAIL authenticated was allowed to insert into org_alias';
  exception when insufficient_privilege then null;
  end;

  raise notice 'PASS authenticated staff can read all 5 V4 tables and cannot write';
end $$;

reset role;
create or replace function auth.uid() returns uuid language sql stable as 'select null::uuid';
set local role authenticated;

do $$
declare c integer;
begin
  select count(*) into c from vessels.part_index;
  if c <> 0 then raise exception 'FAIL non-staff authenticated read part_index (%)', c; end if;
  raise notice 'PASS non-staff authenticated sees 0 V4 rows under RLS';
end $$;

reset role;

-- Roll back V4 batch as service_role and verify staff row survived
set local role service_role;

do $$
declare
  b_v4 uuid := '88888888-0000-4000-8000-000000000010';
  rb jsonb;
begin
  rb := vessels.ves4_rollback_batch(b_v4);
  if (rb ->> 'part_index_deleted')::int < 3
     or (rb ->> 'vessel_alias_extra_deleted')::int <> 2
     or (rb ->> 'platform_map_deleted')::int < 1
     or (rb ->> 'search_term_deleted')::int < 4
     or (rb ->> 'org_alias_deleted')::int <> 1 then
    raise exception 'FAIL service_role V4 batch rollback unexpected counts: %', rb;
  end if;
  if not exists (select 1 from vessels.vessel_alias_extra where alias_norm = 'zz staff nickname' and origin = 'staff') then
    raise exception 'FAIL V4 batch rollback deleted staff alias';
  end if;
  raise notice 'PASS service_role V4 batch rollback removed import rows and preserved staff rows';
end $$;

reset role;
rollback;

-- ---------------------------------------------------------------------------
-- 4. V4 schema rollback: refuse with data, drop with override, clean drop, re-run
-- ---------------------------------------------------------------------------
insert into vessels.org_alias (org_norm, canonical_org, alias, source_kind)
values ('zz test org', 'zz test org llc', 'ZZ Test Org', 'curated');

select set_config('vessels.allow_drop_v4', 'no', false);
\set ON_ERROR_STOP 0
\i schema/ves4_aliases_parts_rollback.sql
rollback;
\set ON_ERROR_STOP on

do $$
begin
  if to_regclass('vessels.org_alias') is null
     or to_regprocedure('vessels.ves4_apply_batch(uuid,jsonb)') is null then
    raise exception 'FAIL refused V4 rollback dropped objects';
  end if;
  raise notice 'PASS V4 schema rollback refuses when V4 data exists';
end $$;

select set_config('vessels.allow_drop_v4', 'yes', false);
\i schema/ves4_aliases_parts_rollback.sql
select set_config('vessels.allow_drop_v4', 'no', false);

do $$
begin
  if to_regclass('vessels.part_index') is not null
     or to_regprocedure('vessels.ves4_apply_batch(uuid,jsonb)') is not null then
    raise exception 'FAIL V4 schema rollback with override left objects behind';
  end if;
  raise notice 'PASS V4 schema rollback drops all V4 objects with vessels.allow_drop_v4 = yes';
end $$;

-- Re-apply V4, clean drop (empty), and safe re-run
\i schema/ves4_aliases_parts.sql
\i schema/ves4_aliases_parts_rollback.sql
\i schema/ves4_aliases_parts_rollback.sql

do $$
begin
  if to_regclass('vessels.part_index') is not null
     or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'vessels' and p.proname like 'ves4_%') then
    raise exception 'FAIL clean V4 schema rollback left objects behind';
  end if;
  raise notice 'PASS clean V4 schema rollback removed all V4 objects and is safe to re-run';
end $$;

\echo VES4 tests finished
