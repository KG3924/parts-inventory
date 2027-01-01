\set ON_ERROR_STOP on

-- SEC5b local PG17 tests. Throwaway Postgres only. No live Supabase. ZZ names only.
-- Prerequisites: schema/tests/sec_bootstrap.sql, the full schema, schema/sec1_after_merge.sql,
-- schema/sec4_revoke_service_role_rpcs.sql and schema/sec5_grant_hygiene.sql.
-- Run from the repo root:
--   psql -d sec5b_test -X -q -v ON_ERROR_STOP=1 -f schema/tests/sec5b_vessels_service_role.test.sql

\i schema/sec1_after_merge.sql

create or replace function pg_temp.sec5b_catalog_md5()
returns text language sql as $$
  select md5(
    coalesce((select string_agg(schemaname||'|'||tablename||'|'||policyname||'|'||permissive||'|'||array_to_string(roles,',')||'|'||cmd||'|'||coalesce(qual,'')||'|'||coalesce(with_check,''), E'\n' order by schemaname, tablename, policyname)
      from pg_policies where schemaname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'.'||p.proname||'|'||pg_get_function_identity_arguments(p.oid)||'|'||pg_get_userbyid(p.proowner)||'|'||p.prosecdef::text||'|'||coalesce(array_to_string(p.proconfig,','),'')||'|'||coalesce(array_to_string(p.proacl,','),'')||'|'||coalesce(obj_description(p.oid,'pg_proc'),'')||'|'||md5(coalesce(p.prosrc,'')), E'\n' order by n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))
      from pg_proc p join pg_namespace n on n.oid=p.pronamespace
      where n.nspname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'.'||c.relname||'|'||coalesce(array_to_string(c.relacl,','),'')||'|'||c.relrowsecurity::text||'|'||c.relforcerowsecurity::text, E'\n' order by n.nspname,c.relname)
      from pg_class c join pg_namespace n on n.oid=c.relnamespace
      where n.nspname in ('public','storage','vessels','archive','auth')),'')
    || '||' ||
    coalesce((select string_agg(d.defaclrole::text||'|'||d.defaclnamespace::text||'|'||d.defaclobjtype::text||'|'||array_to_string(d.defaclacl,','), E'\n' order by d.defaclrole,d.defaclnamespace,d.defaclobjtype)
      from pg_default_acl d),'')
    || '||' ||
    coalesce((select string_agg(n.nspname||'|'||coalesce(array_to_string(n.nspacl,','),''), E'\n' order by n.nspname)
      from pg_namespace n where n.nspname in ('public','storage','vessels','archive','auth')),'')
  );
$$;


create temp table _sec5b_target(sig text primary key);
insert into _sec5b_target values
  ('vessels.contact_text_has_phone(text)'),
  ('vessels.ves10_capture_delta()'),
  ('vessels.ves10_clear_staging()'),
  ('vessels.ves10_get_report(uuid, integer)'),
  ('vessels.ves10_protect_staff_search_term()'),
  ('vessels.ves10_rollback_refresh(uuid)'),
  ('vessels.ves10_run_refresh(uuid, jsonb)'),
  ('vessels.ves10_state_checksum()'),
  ('vessels.ves10_truncate_staging()'),
  ('vessels.ves10_validate_refresh(uuid, jsonb)'),
  ('vessels.ves10b_flag_missing_documents(uuid)'),
  ('vessels.ves10b_try_refresh_lock()'),
  ('vessels.ves2_norm_alias(text)'),
  ('vessels.ves2_norm_org(text)'),
  ('vessels.ves2_norm_part(text)'),
  ('vessels.ves2_validate_batch(uuid, jsonb)'),
  ('vessels.ves3_norm_ref(text, text)'),
  ('vessels.ves3_recompute_nsn_conflicts()'),
  ('vessels.ves3_ref_base(text, text)'),
  ('vessels.ves3_validate_ref_batch(uuid, jsonb)'),
  ('vessels.ves4_part_variants(text)'),
  ('vessels.ves4_validate_batch(uuid, jsonb)');

create temp table _sec5b_snap(stage text primary key, catalog_md5 text not null);
create temp table _sec5b_read(stage text primary key, val text not null);

create or replace function pg_temp.sec5b_acls()
returns table(fn oid, grantee oid, grantor oid, privilege_type text, is_grantable boolean)
language sql as $$
  select p.oid, a.grantee, a.grantor, a.privilege_type, a.is_grantable
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
  where n.nspname in ('public','vessels','archive');
$$;
create temp table _sec5b_before_acl as select * from pg_temp.sec5b_acls();

-- Capture every table, sequence and schema grant too.
create or replace function pg_temp.sec5b_other_acls() returns text language sql as $$
  select md5(
    coalesce((select string_agg(n.nspname || '.' || c.relname || '|' || coalesce(c.relacl::text,''), E'\n' order by n.nspname, c.relname)
      from pg_class c join pg_namespace n on n.oid=c.relnamespace
      where n.nspname in ('public','vessels','archive')),'')
    || coalesce((select string_agg(n.nspname || '|' || coalesce(n.nspacl::text,''), E'\n' order by n.nspname)
      from pg_namespace n where n.nspname in ('public','vessels','archive')),'')
    || coalesce((select string_agg(d.defaclrole::text || '|' || d.defaclnamespace::text || '|' || d.defaclobjtype::text || '|' || d.defaclacl::text, E'\n'
          order by d.defaclrole, d.defaclnamespace, d.defaclobjtype)
      from pg_default_acl d),'')
  );
$$;
create temp table _sec5b_other as select pg_temp.sec5b_other_acls() as md5;

create or replace function pg_temp.sec5b_refresh(b uuid, vkey text, vname text) returns void language plpgsql as $$
declare
  v_dry jsonb;
  v_res jsonb;
  v_vessels text;
begin
  set local role postgres;
  if current_user <> 'postgres' then raise exception 'FAIL refresh is not running as postgres'; end if;
  insert into vessels.import_batch (id, source_label, file_hashes, status)
  values (b, 'ZZ Sec5b Batch ' || vkey, '{"vessels_summary":"sha-sec5b"}'::jsonb, 'staged');
  insert into vessels.stg_vessels_summary (batch_id, row_no, vessel_id, vessel_name, level, hull_no, builder_shipyard, aliases, contacts)
  values (b, 1, vkey, vname, 'vessel', 'H501', 'ZZ Yard', '', '');

  select md5(coalesce(string_agg(v::text, ',' order by v.vessel_key),'')) into v_vessels from vessels.vessel v;
  v_dry := vessels.ves10_run_refresh(b, '{"dry_run": true}'::jsonb);
  if not coalesce((v_dry ->> 'passed')::boolean, false) then
    raise exception 'FAIL vessels dry run: %', v_dry;
  end if;
  if (select md5(coalesce(string_agg(v::text, ',' order by v.vessel_key),'')) from vessels.vessel v) is distinct from v_vessels then
    raise exception 'FAIL dry run wrote a vessel';
  end if;
  v_res := vessels.ves10_run_refresh(b);
  if not coalesce((v_res ->> 'passed')::boolean, false) or (v_res ->> 'status') <> 'applied' then
    raise exception 'FAIL vessels apply: %', v_res;
  end if;
  if not exists (select 1 from vessels.vessel where vessel_key = vkey) then
    raise exception 'FAIL vessels apply did not create the vessel';
  end if;
  reset role;
end $$;

insert into auth.users (id,email) values ('55555555-5555-4555-8555-555555555555','zz-sec5b@example.test');
insert into public.profiles(id,full_name,email) values ('55555555-5555-4555-8555-555555555555','ZZ Sec5b Staff','zz-sec5b@example.test');
select pg_temp.sec5b_refresh('bbbbbbbb-0000-4000-8000-000000000055', 'ZZ-SEC5B-V1', 'ZZ Sec5b Vessel') \g /dev/null

create or replace function pg_temp.sec5b_staff() returns jsonb language plpgsql as $$
declare
  v_staff uuid := '55555555-5555-4555-8555-555555555555';
  v_id uuid;
  v_out jsonb;
begin
  select id into v_id from vessels.vessel where vessel_key='ZZ-SEC5B-V1';
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub',v_staff,'role','authenticated')::text, true);
  execute 'set local role authenticated';
  if current_user <> 'authenticated' then raise exception 'FAIL not authenticated'; end if;
  select jsonb_build_object(
    'search', (select coalesce(jsonb_agg(s.vessel_key order by s.vessel_key),'[]') from public.vessel_search('ZZ Sec5b Vessel',20) s),
    'detail', public.vessel_detail(v_id),
    'report', public.vessel_refresh_report('bbbbbbbb-0000-4000-8000-000000000055',20) - 'size_headroom',
    'recent', (select coalesce(jsonb_agg(e->>'batch_id' order by e->>'batch_id'),'[]')
                 from jsonb_array_elements(public.vessel_refresh_report(null,20)->'recent') e),
    'crm_rows', (select count(*) from public.crm_followup_report(null,null,null,null,20,0))
  ) into v_out;
  execute 'reset role';
  if not (v_out->'search') ? 'ZZ-SEC5B-V1' then
    raise exception 'FAIL staff vessel search: %', v_out->'search';
  end if;
  if v_out->'detail' is null or v_out->'detail' = 'null'::jsonb or (v_out->'detail')::text not like '%ZZ-SEC5B-V1%' then
    raise exception 'FAIL staff vessel detail: %', v_out->'detail';
  end if;
  if coalesce(v_out->'report'->>'status','') <> 'applied' then
    raise exception 'FAIL staff refresh report: %', v_out->'report';
  end if;
  if not (v_out->'recent') ? 'bbbbbbbb-0000-4000-8000-000000000055' then
    raise exception 'FAIL staff recent reports: %', v_out->'recent';
  end if;
  return v_out;
end $$;

create temp table _sec5b_staff_before as select pg_temp.sec5b_staff() as val;

insert into _sec5b_snap values ('before', pg_temp.sec5b_catalog_md5());

select current_database() as sec_db, current_setting('port') as sec_port, current_user as sec_user \gset
\setenv PGDATABASE :sec_db
\setenv PGPORT :sec_port
\setenv PGUSER :sec_user

\set r1 `psql -X -q -At -v ON_ERROR_STOP=1 -f schema/sec5b_vessels_service_role_after_check.sql`
insert into _sec5b_read values ('before_5b', :'r1');
\set r2 `psql -X -q -At -v ON_ERROR_STOP=1 -f schema/sec5_grant_hygiene_after_check.sql`
insert into _sec5b_read values ('before_5', :'r2');

\i schema/sec5b_vessels_service_role.sql
insert into _sec5b_snap values ('install_1', pg_temp.sec5b_catalog_md5());
\i schema/sec5b_vessels_service_role.sql
insert into _sec5b_snap values ('install_2', pg_temp.sec5b_catalog_md5());

\set r3 `psql -X -q -At -v ON_ERROR_STOP=1 -f schema/sec5b_vessels_service_role_after_check.sql`
insert into _sec5b_read values ('after_5b', :'r3');
\set r4 `psql -X -q -At -v ON_ERROR_STOP=1 -f schema/sec5_grant_hygiene_after_check.sql`
insert into _sec5b_read values ('after_5', :'r4');

do $$
declare
  v_removed int;
  v_other int;
begin
  if (select count(*) from _sec5b_target) <> 22
     or exists(select 1 from _sec5b_target where to_regprocedure(sig) is null) then
    raise exception 'FAIL expected 22 target functions';
  end if;
  if (select catalog_md5 from _sec5b_snap where stage='install_1')
     <> (select catalog_md5 from _sec5b_snap where stage='install_2') then
    raise exception 'FAIL second install changed the catalog';
  end if;
  if (select catalog_md5 from _sec5b_snap where stage='before')
     = (select catalog_md5 from _sec5b_snap where stage='install_1') then
    raise exception 'FAIL install did not change anything';
  end if;

  select count(*) into v_removed
  from (select * from _sec5b_before_acl except select * from pg_temp.sec5b_acls()) d
  where d.grantee = (select oid from pg_roles where rolname='service_role')
    and d.privilege_type='EXECUTE'
    and d.fn in (select to_regprocedure(sig) from _sec5b_target);

  select count(*) into v_other
  from (
    (select * from _sec5b_before_acl except select * from pg_temp.sec5b_acls())
    union all
    (select * from pg_temp.sec5b_acls() except select * from _sec5b_before_acl)
  ) d;

  if v_removed <> 22 or v_other <> 22
     or (select md5 from _sec5b_other) <> pg_temp.sec5b_other_acls() then
    raise exception 'FAIL unexpected grant changes: removed %, total changes %', v_removed, v_other;
  end if;
  raise notice 'PASS sec5b install twice is a no-op; only service_role EXECUTE on the 22 functions changed';
end $$;

do $$
begin
  if (select val from _sec5b_read where stage='before_5b') is distinct from '22|22|0|22|0|5'
     or (select val from _sec5b_read where stage='after_5b') is distinct from '22|0|0|22|0|5'
     or (select val from _sec5b_read where stage='before_5') is distinct from '0|0|0|27|0|8|8|0|0|t|0'
     or (select val from _sec5b_read where stage='after_5') is distinct from '0|0|0|5|0|8|8|0|0|t|0' then
    raise exception 'FAIL after-check readings: %', (select jsonb_object_agg(stage,val) from _sec5b_read);
  end if;
  raise notice 'PASS sec5b after-check % before, % after; sec5 after-check % before, % after',
    (select val from _sec5b_read where stage='before_5b'),
    (select val from _sec5b_read where stage='after_5b'),
    (select val from _sec5b_read where stage='before_5'),
    (select val from _sec5b_read where stage='after_5');
end $$;

select pg_temp.sec5b_refresh('bbbbbbbb-0000-4000-8000-000000000056', 'ZZ-SEC5B-V1', 'ZZ Sec5b Vessel') \g /dev/null

do $$
declare
  v_after jsonb;
  v_before jsonb;
begin
  if vessels.ves10_get_report('bbbbbbbb-0000-4000-8000-000000000056',10) is null then
    raise exception 'FAIL owner report is empty';
  end if;
  raise notice 'PASS owner vessels refresh dry run and apply as postgres';

  select val into v_before from _sec5b_staff_before;
  v_after := pg_temp.sec5b_staff();
  if not (v_after->'recent') ? 'bbbbbbbb-0000-4000-8000-000000000056' then
    raise exception 'FAIL staff report missing the refresh applied after sec5b';
  end if;
  if v_after->'search' is distinct from v_before->'search' then
    raise exception 'FAIL staff vessel search or detail changed';
  end if;

  begin
    execute 'set local role service_role';
    perform vessels.ves2_norm_alias('ZZ');
    execute 'reset role';
    raise exception 'FAIL service_role can still execute vessels.ves2_norm_alias';
  exception when insufficient_privilege then
    execute 'reset role';
  end;
  reset role;
  raise notice 'PASS staff vessel search, detail and reports as authenticated; service_role denied';

  begin
    execute 'set local role service_role';
    insert into public.customers(name) values ('ZZ Sec5b Service Customer');
    execute 'reset role';
    raise exception 'FAIL service_role customer insert unexpectedly succeeded';
  exception when insufficient_privilege then
    execute 'reset role';
  end;
  reset role;
  if exists(select 1 from public.customers where name='ZZ Sec5b Service Customer') then
    raise exception 'FAIL service_role customer row exists';
  end if;
  raise notice 'PASS service_role customer insert is denied after sec5';
end $$;

\i schema/sec5b_vessels_service_role_rollback.sql
insert into _sec5b_snap values ('rollback', pg_temp.sec5b_catalog_md5());
\i schema/sec5b_vessels_service_role_rollback.sql
insert into _sec5b_snap values ('rollback_2', pg_temp.sec5b_catalog_md5());

do $$
declare b text := (select catalog_md5 from _sec5b_snap where stage='before');
begin
  if (select catalog_md5 from _sec5b_snap where stage='rollback') <> b
     or (select catalog_md5 from _sec5b_snap where stage='rollback_2') <> b then
    raise exception 'FAIL rollback md5 % / % <> before %',
      (select catalog_md5 from _sec5b_snap where stage='rollback'),
      (select catalog_md5 from _sec5b_snap where stage='rollback_2'), b;
  end if;
  raise notice 'PASS sec5b rollback twice: catalog md5 exactly matches before (%)', b;
end $$;
