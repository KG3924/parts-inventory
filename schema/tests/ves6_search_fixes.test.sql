-- VES6 local tests for public.vessel_search edge-case fixes.
-- Throwaway local Postgres only. Do not run on Supabase.
-- The first statement refuses to run unless ves.local_test is 'yes'.
--
-- How to run (throwaway local Postgres only), from the repo root:
--   PGOPTIONS='-c ves.local_test=yes' psql -v ON_ERROR_STOP=1 -f schema/tests/ves6_search_fixes.test.sql -d <db>
-- Requires V1-V6 (schema/ves1_vessels.sql through schema/ves6_search_fixes.sql).

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- 1. Function signature, SECURITY INVOKER, pinned search_path, authenticated-only ACLs
do $$
declare
  v_oid oid := to_regprocedure('public.vessel_search(text,integer)');
  v_secdef boolean;
  v_cfg text[];
begin
  if v_oid is null then
    raise exception 'FAIL public.vessel_search(text, integer) does not exist';
  end if;
  select p.prosecdef, p.proconfig into v_secdef, v_cfg from pg_proc p where p.oid = v_oid;
  if v_secdef then
    raise exception 'FAIL public.vessel_search must be SECURITY INVOKER';
  end if;
  if not ('search_path=pg_catalog, pg_temp' = any(coalesce(v_cfg, array[]::text[]))) then
    raise exception 'FAIL public.vessel_search does not pin search_path=pg_catalog, pg_temp (got %)', v_cfg;
  end if;
  if has_function_privilege('public', v_oid, 'execute')
     or has_function_privilege('anon', v_oid, 'execute')
     or has_function_privilege('service_role', v_oid, 'execute')
     or not has_function_privilege('authenticated', v_oid, 'execute') then
    raise exception 'FAIL public.vessel_search ACLs wrong';
  end if;
  raise notice 'PASS V6 function keeps SECURITY INVOKER, pinned search_path, and authenticated-only ACLs';
end $$;

-- 2. Synthetic ZZ fixtures for the 3 QA edge cases
begin;

do $$
declare
  b_seed uuid := '77777777-0000-4000-8000-000000000006';
  v_staff uuid := '77777777-0000-4000-8000-000000000096';
  v_ddg_cls uuid;
  v_ddg_86 uuid;
  v_ddg_ships uuid;
  v_ddg_other uuid;
  v_frc_cls uuid;
  v_frc_101 uuid;
  v_take_cls uuid;
  v_take_1 uuid;
  v_take_12 uuid;
  v_take_mem uuid;
  v_tao_cls uuid;
  v_tao_205 uuid;
  v_tao_mem uuid;
begin
  insert into auth.users (id, email)
  values (v_staff, 'zz-v6-staff@example.test')
  on conflict (id) do nothing;

  insert into public.profiles (id, full_name, email)
  values (v_staff, 'ZZ V6 Staff', 'zz-v6-staff@example.test')
  on conflict (id) do nothing;

  insert into vessels.import_batch (id, source_label, status)
  values (b_seed, 'ZZ V6 edge-case seed', 'applied');

  -- DDG class + specific hull 86 + member with alias 'ships' + unrelated member
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V6-DDG-CLS', 'DDG', 'class', 'DDG', b_seed) returning id into v_ddg_cls;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V6-DDG-86', 'DDG 86', 'vessel', '86', 'DDG', b_seed) returning id into v_ddg_86;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V6-DDG-SHIPS', 'ZZ DDG 113 Ships', 'vessel', '113', 'DDG', b_seed) returning id into v_ddg_ships;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V6-DDG-OTHER', 'ZZ DDG 1000', 'vessel', '1000', 'DDG', b_seed) returning id into v_ddg_other;

  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, batch_id)
  values (v_ddg_ships, 'ships', 'ships', 'name', b_seed);

  insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id) values
    (v_ddg_cls, 'class', 'DDG', b_seed),
    (v_ddg_86, 'name', 'DDG 86', b_seed),
    (v_ddg_ships, 'name', 'ZZ DDG 113 Ships', b_seed),
    (v_ddg_other, 'name', 'ZZ DDG 1000', b_seed);

  insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id) values
    ('DDG', v_ddg_cls, v_ddg_86, 'class', 'high', b_seed),
    ('DDG', v_ddg_cls, v_ddg_ships, 'class', 'high', b_seed),
    ('DDG', v_ddg_cls, v_ddg_other, 'class', 'high', b_seed);

  -- FRC class + member
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V6-FRC-CLS', 'FRC', 'class', 'FRC', b_seed) returning id into v_frc_cls;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V6-FRC-101', 'ZZ FRC 101', 'vessel', '101', 'FRC', b_seed) returning id into v_frc_101;
  insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id) values
    (v_frc_cls, 'class', 'FRC', b_seed),
    (v_frc_101, 'name', 'ZZ FRC 101', b_seed);
  insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id) values
    ('FRC', v_frc_cls, v_frc_101, 'class', 'high', b_seed);

  -- T-AKE class + T-AKE 1 (real specific vessel) + T-AKE 12 + member named TAKE
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V6-TAKE-CLS', 'T-AKE', 'class', 'T-AKE', b_seed) returning id into v_take_cls;
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V6-TAKE-1', 'T-AKE 1', 'vessel', 'T-AKE', b_seed) returning id into v_take_1;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V6-TAKE-12', 'T-AKE 12', 'vessel', '12', 'T-AKE', b_seed) returning id into v_take_12;
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V6-TAKE-MEM', 'TAKE', 'vessel', 'T-AKE', b_seed) returning id into v_take_mem;
  insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id) values
    (v_take_cls, 'class', 'T-AKE', b_seed),
    (v_take_1, 'name', 'T-AKE 1', b_seed),
    (v_take_12, 'name', 'T-AKE 12', b_seed),
    (v_take_mem, 'name', 'TAKE', b_seed);
  insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id) values
    ('T-AKE', v_take_cls, v_take_1, 'class', 'high', b_seed),
    ('T-AKE', v_take_cls, v_take_12, 'class', 'high', b_seed),
    ('T-AKE', v_take_cls, v_take_mem, 'class', 'high', b_seed);

  -- T-AO program + TAO 205 + member named TAO
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V6-TAO-CLS', 'T-AO', 'program', 'T-AO', b_seed) returning id into v_tao_cls;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V6-TAO-205', 'TAO 205', 'vessel', '205', 'T-AO', b_seed) returning id into v_tao_205;
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V6-TAO-MEM', 'TAO', 'vessel', 'T-AO', b_seed) returning id into v_tao_mem;
  insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id) values
    (v_tao_cls, 'program', 'T-AO', b_seed),
    (v_tao_205, 'name', 'TAO 205', b_seed),
    (v_tao_mem, 'name', 'TAO', b_seed);
  insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id) values
    ('T-AO', v_tao_cls, v_tao_205, 'program', 'high', b_seed),
    ('T-AO', v_tao_cls, v_tao_mem, 'program', 'high', b_seed);
end $$;

select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000096', true);
set local role authenticated;

do $$
declare
  tc record;
  v_failures text[] := array[]::text[];
begin
  -- Edge case 1: single-digit tokens that do NOT identify a vessel keep the downgrade
  for tc in
    select * from (values
      ('DDG 1', 'DDG'),
      ('DDG 0', 'DDG'),
      ('FRC 2', 'FRC')
    ) as t(q, code)
  loop
    if exists (
      select 1
      from public.vessel_search(tc.q, 100) r
      join vessels.platform_map pm
        on pm.platform_code = tc.code and pm.vessel_id = r.vessel_id
      where (r.match_tier = 'exact' or not r.is_suggestion)
        and not exists (
          select 1 from vessels.platform_map root
          where root.platform_code = tc.code and root.platform_id = r.vessel_id
        )
    ) or not exists (
      select 1
      from public.vessel_search(tc.q, 100) r
      join vessels.platform_map pm
        on pm.platform_code = tc.code and pm.platform_id = r.vessel_id
      where r.match_tier = 'exact' and not r.is_suggestion
    ) then
      v_failures := array_append(v_failures, tc.q);
      raise notice 'FAIL single-digit platform query: %', tc.q;
    else
      raise notice 'PASS single-digit platform query: %', tc.q;
    end if;
  end loop;

  -- Edge case 1b: T-AKE 1 identifies ZZ-V6-TAKE-1 as exact, but other T-AKE members (T-AKE 12) must be downgraded
  if not exists (
    select 1 from public.vessel_search('T-AKE 1', 100)
    where vessel_key = 'ZZ-V6-TAKE-1' and match_tier = 'exact' and not is_suggestion
  ) or exists (
    select 1 from public.vessel_search('T-AKE 1', 100)
    where vessel_key = 'ZZ-V6-TAKE-12' and (match_tier = 'exact' or not is_suggestion)
  ) then
    v_failures := array_append(v_failures, 'T-AKE 1');
    raise notice 'FAIL T-AKE 1 specific exemption + downgrade of other members';
  else
    raise notice 'PASS T-AKE 1 keeps T-AKE 1 exact and downgrades other members';
  end if;

  -- Edge case 2: synthetic member with alias 'ships' -> 'DDG ships' keeps ZZ-V6-DDG-SHIPS exact,
  -- keeps DDG class exact, and downgrades every other DDG member (ZZ-V6-DDG-86, ZZ-V6-DDG-OTHER)
  if not exists (
    select 1 from public.vessel_search('DDG ships', 100)
    where vessel_key = 'ZZ-V6-DDG-SHIPS' and match_tier = 'exact' and not is_suggestion
  ) or not exists (
    select 1 from public.vessel_search('DDG ships', 100)
    where vessel_key = 'ZZ-V6-DDG-CLS' and match_tier = 'exact' and not is_suggestion
  ) or exists (
    select 1 from public.vessel_search('DDG ships', 100)
    where vessel_key in ('ZZ-V6-DDG-86', 'ZZ-V6-DDG-OTHER')
      and (match_tier = 'exact' or not is_suggestion)
  ) then
    v_failures := array_append(v_failures, 'DDG ships');
    raise notice 'FAIL DDG ships selective exemption';
  else
    raise notice 'PASS DDG ships exempts only the identified member and downgrades all other members';
  end if;

  -- Edge case 3: hyphenless TAKE and TAO are detected as T-AKE and T-AO platform codes
  for tc in
    select * from (values
      ('TAKE', 'T-AKE', 'ZZ-V6-TAKE-CLS', 'ZZ-V6-TAKE-MEM'),
      ('TAO', 'T-AO', 'ZZ-V6-TAO-CLS', 'ZZ-V6-TAO-MEM')
    ) as t(q, code, cls_key, mem_key)
  loop
    if not exists (
      select 1 from public.vessel_search(tc.q, 100)
      where vessel_key = tc.cls_key and match_tier = 'exact' and not is_suggestion
    ) or exists (
      select 1
      from public.vessel_search(tc.q, 100) r
      join vessels.platform_map pm
        on pm.platform_code = tc.code and pm.vessel_id = r.vessel_id
      where (r.match_tier = 'exact' or not r.is_suggestion)
        and not exists (
          select 1 from vessels.platform_map root
          where root.platform_code = tc.code and root.platform_id = r.vessel_id
        )
    ) or not exists (
      select 1 from public.vessel_search(tc.q, 100)
      where vessel_key = tc.mem_key and match_tier = 'did_you_mean' and is_suggestion
    ) then
      v_failures := array_append(v_failures, tc.q);
      raise notice 'FAIL hyphenless platform code: %', tc.q;
    else
      raise notice 'PASS hyphenless platform code: %', tc.q;
    end if;
  end loop;

  -- Regression: DDG 86 and DDG-86 remain 1 exact name match (no member flood)
  if (select count(*) from public.vessel_search('DDG 86', 100)) <> 1
     or not exists (select 1 from public.vessel_search('DDG 86', 100) where vessel_key = 'ZZ-V6-DDG-86' and match_tier = 'exact' and match_kind = 'name_exact')
     or (select count(*) from public.vessel_search('DDG-86', 100)) <> 1
     or not exists (select 1 from public.vessel_search('DDG-86', 100) where vessel_key = 'ZZ-V6-DDG-86' and match_tier = 'exact' and match_kind = 'name_exact') then
    v_failures := array_append(v_failures, 'DDG 86 / DDG-86');
    raise notice 'FAIL DDG 86 / DDG-86 regression';
  else
    raise notice 'PASS DDG 86 and DDG-86 remain single exact name matches';
  end if;

  if cardinality(v_failures) > 0 then
    raise exception 'FAIL V6 edge-case checks: %', array_to_string(v_failures, ', ');
  end if;
end $$;

reset role;

-- Full names and aliases containing platform codes, and program-level members
do $$
declare
  b_seed uuid := '77777777-0000-4000-8000-000000000006';
  v_ddg uuid := (select id from vessels.vessel where vessel_key = 'ZZ-V6-DDG-CLS');
  v_take uuid := (select id from vessels.vessel where vessel_key = 'ZZ-V6-TAKE-CLS');
  v_a uuid;
  v_b uuid;
  v_program uuid;
  v_other uuid;
begin
  insert into vessels.vessel(vessel_key,name,level,class_type,batch_id)
  values ('ZZ-V6-FULL-A','DDG 1000 - ZZ Harbor','vessel','DDG',b_seed) returning id into v_a;
  insert into vessels.vessel(vessel_key,name,level,class_type,batch_id)
  values ('ZZ-V6-FULL-B','T-AKE 476 - USNS ZZ Vessel','vessel','T-AKE',b_seed) returning id into v_b;
  insert into vessels.vessel(vessel_key,name,level,class_type,batch_id)
  values ('ZZ-V6-PROGRAM','DDG 1000 - ZZ Program','program','DDG',b_seed) returning id into v_program;
  insert into vessels.vessel(vessel_key,name,level,class_type,batch_id)
  values ('ZZ-V6-PROGRAM-OTHER','ZZ DDG 1000 - ZZ Harbor extension','program','DDG',b_seed) returning id into v_other;

  insert into vessels.vessel_alias(vessel_id,alias,alias_norm,alias_kind,batch_id)
  values (v_a,'DDG 1000 - ZZ Former Name','ddg 1000 zz former name','name',b_seed),
         (v_program,'DDG ZZ Program Alias','ddg zz program alias','name',b_seed);

  insert into vessels.search_term(vessel_id,term_kind,term_text,batch_id)
  values (v_a,'name','DDG 1000 - ZZ Former Name',b_seed),
         (v_program,'program','DDG ZZ Program Alias',b_seed);

  insert into vessels.platform_map(platform_code,platform_id,vessel_id,relation,confidence,batch_id)
  values ('DDG',v_ddg,v_a,'class','high',b_seed),
         ('T-AKE',v_take,v_b,'class','high',b_seed),
         ('DDG',v_ddg,v_program,'class','high',b_seed),
         ('DDG',v_ddg,v_other,'class','high',b_seed);

  insert into vessels.search_term(vessel_id,term_kind,term_text,batch_id)
  select v.id,'name',v.name,b_seed from vessels.vessel v
  where v.id in (v_a,v_b,v_program,v_other);
end $$;

set local role authenticated;
do $$
declare
  tc record;
  v_failures text[] := array[]::text[];
begin
  for tc in select * from (values
    ('DDG DDG 1000 - ZZ Harbor','ZZ-V6-FULL-A'),
    ('DDG ZZ DDG 1000','ZZ-V6-DDG-OTHER'),
    ('T-AKE T-AKE 476 - USNS ZZ Vessel','ZZ-V6-FULL-B'),
    ('DDG DDG 1000 - ZZ Former Name','ZZ-V6-FULL-A'),
    ('DDG DDG 1000 - ZZ Program','ZZ-V6-PROGRAM'),
    ('DDG DDG ZZ Program Alias','ZZ-V6-PROGRAM')
  ) as t(q,k)
  loop
    if not exists (
      select 1 from public.vessel_search(tc.q,100)
      where vessel_key=tc.k and match_tier='exact' and not is_suggestion
    ) then
      v_failures := array_append(v_failures,tc.q);
      raise notice 'FAIL full name or alias should stay exact: %',tc.q;
    else
      raise notice 'PASS full name or alias stays exact: %',tc.q;
    end if;
  end loop;

  if exists (
    select 1 from public.vessel_search('DDG DDG 1000 - ZZ Harbor',100)
    where vessel_key='ZZ-V6-PROGRAM-OTHER'
      and (match_tier='exact' or not is_suggestion)
  ) or not exists (
    select 1 from public.vessel_search('DDG DDG 1000 - ZZ Harbor',100)
    where vessel_key='ZZ-V6-PROGRAM-OTHER'
      and match_tier='did_you_mean' and is_suggestion
  ) then
    v_failures := array_append(v_failures,'other program member downgrade');
  else
    raise notice 'PASS other program member is still a suggestion';
  end if;

  if cardinality(v_failures)>0 then
    raise exception 'FAIL V6 full-name checks: %',array_to_string(v_failures,', ');
  end if;
end $$;

reset role;
rollback;

-- 3. V6 rollback restores V5 body cleanly and re-apply works
\i schema/archive/ves6_search_fixes_rollback.sql
do $$
declare
  v_src text;
begin
  select p.prosrc into v_src from pg_proc p where p.oid = to_regprocedure('public.vessel_search(text,integer)');
  if v_src is null then
    raise exception 'FAIL V6 rollback dropped public.vessel_search instead of restoring V5';
  end if;
  if v_src like '%v_platform_exempt%' then
    raise exception 'FAIL V6 rollback did not restore the V5 function body';
  end if;
  raise notice 'PASS V6 rollback restored V5 public.vessel_search body cleanly';
end $$;

\i schema/ves6_search_fixes.sql

\echo VES6 tests finished
