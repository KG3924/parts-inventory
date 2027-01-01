-- VES5 local tests. Throwaway local Postgres only. Do not run on Supabase.
-- The first statement refuses to run unless ves.local_test is 'yes'.
--
-- How to run (throwaway local Postgres only), from the repo root:
--   PGOPTIONS='-c ves.local_test=yes' psql -v ON_ERROR_STOP=1 -f schema/tests/ves5_search.test.sql -d <db>
-- Requires V1, V2, V3, V4, and V5 (schema/ves5_search.sql).
-- Local profiles stub must have the real columns:
--   public.profiles (id uuid primary key references auth.users(id) on delete cascade,
--                    full_name text not null, email text not null unique)

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- ---------------------------------------------------------------------------
-- 1. Function ACLs, SECURITY INVOKER, pinned search_path, anon/non-staff gate
-- ---------------------------------------------------------------------------
do $$
declare
  v_oid oid := to_regprocedure('public.vessel_search(text,integer)');
  v_secdef boolean;
  v_cfg text[];
begin
  if v_oid is null then
    raise exception 'FAIL public.vessel_search(text, integer) does not exist';
  end if;

  select p.prosecdef, p.proconfig into v_secdef, v_cfg
  from pg_proc p where p.oid = v_oid;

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
    raise exception 'FAIL public.vessel_search ACLs wrong (must revoke PUBLIC/anon, grant authenticated)';
  end if;

  raise notice 'PASS V5 function exists, is SECURITY INVOKER with pinned search_path, and has staff-only ACLs';
end $$;

-- ---------------------------------------------------------------------------
-- 2. Seed synthetic ZZ fixtures and test as anon, authenticated non-staff,
--    and authenticated staff
-- ---------------------------------------------------------------------------
begin;

do $$
declare
  b_seed uuid := '77777777-0000-4000-8000-000000000001';
  v_staff uuid := '77777777-0000-4000-8000-000000000091';
  v_nonstaff uuid := '77777777-0000-4000-8000-000000000092';
  v_sea uuid;
  v_kramer uuid;
  v_frc_cls uuid;
  v_frc_101 uuid;
  v_non_ves uuid;
  v_rig_a uuid;
  v_rig_b uuid;
  v_eq1 uuid;
  v_eq2 uuid;
  v_eq3 uuid;
begin
  insert into auth.users (id, email) values
    (v_staff, 'zz-v5-staff@example.test'),
    (v_nonstaff, 'zz-v5-nonstaff@example.test')
  on conflict (id) do nothing;

  insert into public.profiles (id, full_name, email) values
    (v_staff, 'ZZ V5 Staff', 'zz-v5-staff@example.test')
  on conflict (id) do nothing;

  insert into vessels.import_batch (id, source_label, status)
  values (b_seed, 'ZZ V5 seed', 'applied');

  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, builder_shipyard, documents_with_contents, batch_id)
  values ('ZZ-V5-SEA', 'ZZ Sea Venture', 'vessel', '224', 'Supply', 'ZZ Yard', 5, b_seed) returning id into v_sea;

  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, builder_shipyard, documents_with_contents, batch_id)
  values ('ZZ-V5-KRAMER', 'ZZ Edward V Kramer', 'vessel', '305', 'Tug', 'ZZ Yard', 3, b_seed) returning id into v_kramer;

  insert into vessels.vessel (vessel_key, name, level, class_type, builder_shipyard, documents_with_contents, batch_id)
  values ('ZZ-V5-FRC-CLS', 'ZZ FRC Class', 'class', 'FRC', 'ZZ Yard', 10, b_seed) returning id into v_frc_cls;

  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, builder_shipyard, documents_with_contents, batch_id)
  values ('ZZ-V5-FRC-101', 'ZZ FRC 101', 'vessel', '101', 'FRC', 'ZZ Yard', 4, b_seed) returning id into v_frc_101;

  insert into vessels.vessel (vessel_key, name, level, is_dropped, batch_id)
  values ('ZZ-V5-NONVES', 'ZZ Generic Non-Vessel', 'non_vessel', true, b_seed) returning id into v_non_ves;

  -- Two vessels sharing a short name to test customer boost within the same tier
  insert into vessels.vessel (vessel_key, name, level, builder_shipyard, documents_with_contents, batch_id)
  values ('ZZ-V5-CORCO-A', 'ZZ Corcovado', 'vessel', 'ZZ Yard A', 10, b_seed) returning id into v_rig_a;

  insert into vessels.vessel (vessel_key, name, level, builder_shipyard, documents_with_contents, batch_id)
  values ('ZZ-V5-CORCO-B', 'ZZ Corcovado', 'vessel', 'ZZ Yard B', 1, b_seed) returning id into v_rig_b;

  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, batch_id) values
    (v_sea, 'ZZ Sea Venture', 'zz sea venture', 'name', b_seed),
    (v_kramer, 'ZZ Edward V Kramer', 'zz edward v kramer', 'name', b_seed),
    (v_frc_cls, 'FRC', 'frc', 'name', b_seed),
    (v_rig_a, 'ZZ Corcovado', 'zz corcovado', 'name', b_seed),
    (v_rig_b, 'ZZ Corcovado', 'zz corcovado', 'name', b_seed);

  -- Customer boost org + org_alias
  insert into vessels.vessel_org (vessel_id, org_name, org_norm, role, batch_id) values
    (v_rig_b, 'ZZ Alpha Marine LLC', 'zz alpha marine llc', 'operator', b_seed);
  insert into vessels.org_alias (org_norm, canonical_org, alias, source_kind, batch_id) values
    ('zz alpha marine', 'zz alpha marine llc', 'ZZ Alpha Marine', 'vessel_org', b_seed);

  -- Search terms
  insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id) values
    (v_kramer, 'name', 'ZZ Edward V Kramer', b_seed),
    (v_sea, 'name', 'ZZ Sea Venture', b_seed),
    (v_frc_101, 'name', 'ZZ FRC 101', b_seed),
    (v_frc_cls, 'class', 'FRC', b_seed);

  -- Equipment + part_index covering full (exact), no_prefix (same_base_part), base_stem & segment (did_you_mean)
  insert into vessels.equipment (vessel_id, brand_manufacturer, model_or_part_no, part_key, row_hash, batch_id)
  values (v_frc_101, 'ZZ Brand', 'ZZ-1279-233', 'ZZ1279233', md5('zz-v5-eq1'), b_seed) returning id into v_eq1;
  insert into vessels.equipment (vessel_id, brand_manufacturer, model_or_part_no, part_key, row_hash, batch_id)
  values (v_sea, 'ZZ Brand', 'SP9876-543', 'SP9876543', md5('zz-v5-eq2'), b_seed) returning id into v_eq2;
  insert into vessels.equipment (vessel_id, brand_manufacturer, model_or_part_no, part_key, row_hash, batch_id)
  values (v_kramer, 'ZZ Brand', 'IM-FRC-9876-543-001', 'IMFRC9876543001', md5('zz-v5-eq3'), b_seed) returning id into v_eq3;

  insert into vessels.part_index (equipment_id, vessel_id, part_display, part_key, variant_key, variant_kind, batch_id) values
    (v_eq1, v_frc_101, '9876-543', '9876543', '9876543', 'full', b_seed),
    (v_eq2, v_sea, 'SP9876-543', 'SP9876543', 'SP9876543', 'full', b_seed),
    (v_eq2, v_sea, 'SP9876-543', 'SP9876543', '9876543', 'no_prefix', b_seed),
    (v_eq3, v_kramer, 'IM-FRC-9876-543-001', 'IMFRC9876543001', 'IMFRC9876543001', 'full', b_seed),
    (v_eq3, v_kramer, 'IM-FRC-9876-543-001', 'IMFRC9876543001', '9876543', 'base_stem', b_seed),
    (v_eq3, v_kramer, 'IM-FRC-9876-543-001', 'IMFRC9876543001', '543001', 'segment', b_seed);

  -- Exact vessel_ref (FFS ref with suffix + archive serial)
  insert into vessels.vessel_ref (vessel_id, ref_type, ref_value, ref_norm, ref_base, source_kind, batch_id) values
    (v_frc_101, 'ffs_order', 'ZZ105024-1', 'ZZ1050241', 'ZZ105024', 'email_subject', b_seed),
    (v_kramer, 'serial', 'ZZSER-778899', 'ZZSER778899', 'ZZSER778899', 'archive_serial', b_seed);

  -- Platform map including non_vessel on part_code caveat
  insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id) values
    ('FRC', v_frc_cls, v_frc_101, 'class', 'medium', b_seed),
    ('FRC', v_frc_cls, v_non_ves, 'part_code', 'medium', b_seed);
end $$;

-- Additional DDG platform fixtures
do $$
declare
  b_seed uuid := '77777777-0000-4000-8000-000000000001';
  v_cls uuid;
  v_mem uuid;
  v_alias_mem uuid;
begin
  insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
  values ('ZZ-V5-DDG-CLS', 'DDG', 'class', 'DDG', b_seed) returning id into v_cls;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V5-DDG-86', 'DDG 86', 'vessel', '86', 'DDG', b_seed) returning id into v_mem;
  insert into vessels.vessel (vessel_key, name, level, hull_no, class_type, batch_id)
  values ('ZZ-V5-DDG-87', 'ZZ Destroyer Alias', 'vessel', '87', 'DDG', b_seed) returning id into v_alias_mem;
  insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, batch_id)
  values (v_alias_mem, 'DDG', 'ddg', 'name', b_seed);
  insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id)
  values (v_cls, 'class', 'DDG', b_seed), (v_mem, 'name', 'DDG 86', b_seed);
  insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id)
  values ('DDG', v_cls, v_mem, 'class', 'high', b_seed),
         ('DDG', v_cls, v_alias_mem, 'class', 'high', b_seed);
end $$;

-- 2a. anon is refused
set local role anon;
do $$
begin
  perform * from public.vessel_search('ZZ Sea Venture', 10);
  raise exception 'FAIL anon was allowed to execute public.vessel_search';
exception when insufficient_privilege then
  raise notice 'PASS anon is refused execute on public.vessel_search';
end $$;
reset role;

-- 2b. authenticated non-staff gets 0 rows (not even no_match)
select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000092', true);
set local role authenticated;
do $$
declare c integer;
begin
  select count(*) into c from public.vessel_search('ZZ Sea Venture', 10);
  if c <> 0 then
    raise exception 'FAIL authenticated non-staff received % rows', c;
  end if;
  raise notice 'PASS authenticated non-staff receives 0 rows';
end $$;
reset role;

-- 2c. authenticated staff: test all 4 tiers, fuzzy rejection, customer boost, LIKE escaping, platform caveats, edge cases
select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000091', true);
set local role authenticated;
do $$
declare
  v_top record;
  v_cnt integer;
begin
  -- Tier 1 exact vs Tier 2 same_base_part vs Tier 3 did_you_mean on part 9876-543
  if not exists (select 1 from public.vessel_search('9876-543', 20) where vessel_key = 'ZZ-V5-FRC-101' and match_tier = 'exact' and match_kind = 'part_exact' and original_value = '9876-543' and not is_suggestion) then
    raise exception 'FAIL Tier 1 exact part_index full match missing';
  end if;
  if not exists (select 1 from public.vessel_search('9876-543', 20) where vessel_key = 'ZZ-V5-SEA' and match_tier = 'same_base_part' and match_kind = 'part_same_base' and matched_on like 'Same base part:%' and original_value = 'SP9876-543' and not is_suggestion) then
    raise exception 'FAIL Tier 2 same_base_part match missing or unlabeled';
  end if;
  if not exists (select 1 from public.vessel_search('9876-543', 20) where vessel_key = 'ZZ-V5-KRAMER' and match_tier = 'did_you_mean' and match_kind = 'part_partial' and original_value = 'IM-FRC-9876-543-001' and is_suggestion) then
    raise exception 'FAIL Tier 3 base_stem did_you_mean match missing';
  end if;
  if not exists (select 1 from public.vessel_search('543-001', 20) where vessel_key = 'ZZ-V5-KRAMER' and match_tier = 'did_you_mean' and is_suggestion) then
    raise exception 'FAIL Tier 3 segment did_you_mean match missing';
  end if;
  raise notice 'PASS part tiers 1 (exact), 2 (same_base_part), and 3 (did_you_mean) with original part numbers';

  -- Exact vessel_ref (FFS base + archive serial)
  if not exists (select 1 from public.vessel_search('FFS Order No: ZZ105024', 10) where vessel_key = 'ZZ-V5-FRC-101' and match_tier = 'exact' and match_kind = 'ref_exact' and original_value = 'ZZ105024-1') then
    raise exception 'FAIL FFS ref_base exact match failed';
  end if;
  if not exists (select 1 from public.vessel_search('ZZSER-778899', 10) where vessel_key = 'ZZ-V5-KRAMER' and match_tier = 'exact' and match_kind = 'ref_exact' and original_value = 'ZZSER-778899') then
    raise exception 'FAIL archive serial exact match failed';
  end if;
  raise notice 'PASS exact vessel_ref matches (FFS ref and archive serial)';

  -- Keyword match and typed pattern ("vessel: Y")
  if not exists (select 1 from public.vessel_search('Kramer', 10) where vessel_key = 'ZZ-V5-KRAMER' and match_tier = 'exact' and match_kind = 'keyword') then
    raise exception 'FAIL single keyword match failed';
  end if;
  if not exists (select 1 from public.vessel_search('ZZ Supplier vessel: ZZ Edward V Kramer', 10) where vessel_key = 'ZZ-V5-KRAMER' and match_tier = 'exact') then
    raise exception 'FAIL typed vessel: pattern failed';
  end if;

  -- Customer boost within same tier ("ZZ Alpha Marine FOR ZZ Corcovado" ranks ZZ-V5-CORCO-B above ZZ-V5-CORCO-A)
  select * into v_top from public.vessel_search('ZZ Alpha Marine FOR ZZ Corcovado', 5) limit 1;
  if v_top.vessel_key <> 'ZZ-V5-CORCO-B' or v_top.matched_on not like '%Customer: ZZ Alpha Marine%' then
    raise exception 'FAIL customer boost did not rank operated vessel first (got % / %)', v_top.vessel_key, v_top.matched_on;
  end if;
  raise notice 'PASS typed patterns and customer boost within tier';

  -- Strict fuzzy: "zz sark venture" -> no_match; "zz sea vnture" -> did_you_mean
  select count(*) into v_cnt from public.vessel_search('zz sark venture', 10) where match_tier = 'no_match' and vessel_id is null;
  if v_cnt <> 1 then
    raise exception 'FAIL "zz sark venture" did not return explicit no_match';
  end if;
  if not exists (select 1 from public.vessel_search('zz sea vnture', 10) where vessel_key = 'ZZ-V5-SEA' and match_tier = 'did_you_mean' and match_kind = 'fuzzy' and is_suggestion) then
    raise exception 'FAIL close typo "zz sea vnture" did not return did_you_mean';
  end if;
  raise notice 'PASS strict fuzzy rejects "zz sark venture" and suggests "zz sea vnture"';

  -- Platform caveats: member link is did_you_mean (never exact), non_vessel on part_code is excluded
  if exists (select 1 from public.vessel_search('FRC', 20) where vessel_key = 'ZZ-V5-NONVES') then
    raise exception 'FAIL non_vessel row on part_code platform link was surfaced';
  end if;
  if exists (select 1 from public.vessel_search('FRC', 20) where vessel_key = 'ZZ-V5-FRC-101' and match_tier = 'exact') then
    raise exception 'FAIL platform_map member link was presented as exact';
  end if;
  if exists (
    select 1
    from (values ('DDG'), ('FRC')) q(code)
    cross join lateral public.vessel_search(q.code, 100) r
    join vessels.platform_map pm
      on pm.platform_code = q.code and pm.vessel_id = r.vessel_id
    where (r.match_tier = 'exact' or not r.is_suggestion)
      and not exists (
        select 1 from vessels.platform_map root
        where root.platform_code = q.code and root.platform_id = r.vessel_id
      )
  ) then
    raise exception 'FAIL DDG or FRC returned a platform member as an exact match';
  end if;
  if not exists (select 1 from public.vessel_search('FRC', 100) where vessel_key = 'ZZ-V5-FRC-101' and match_tier = 'did_you_mean' and is_suggestion)
     or not exists (select 1 from public.vessel_search('DDG', 100) where vessel_key = 'ZZ-V5-DDG-86' and match_tier = 'did_you_mean' and is_suggestion)
     or not exists (select 1 from public.vessel_search('DDG', 100) where vessel_key = 'ZZ-V5-DDG-CLS' and match_tier = 'exact' and not is_suggestion) then
    raise exception 'FAIL platform class or member results missing';
  end if;
  if not exists (select 1 from public.vessel_search('DDG 86', 100) where vessel_key = 'ZZ-V5-DDG-86' and match_tier = 'exact' and match_kind = 'name_exact')
     or not exists (select 1 from public.vessel_search('DDG-86', 100) where vessel_key = 'ZZ-V5-DDG-86' and match_tier = 'exact' and match_kind = 'name_exact') then
    raise exception 'FAIL specific platform hull number lost its exact name match';
  end if;
  raise notice 'PASS platform_map caveats respected';

  -- Input length cap: reject rather than truncate
  if not exists (
    select 1 from public.vessel_search('Kramer ' || repeat('x', 9993), 10)
    where match_tier = 'no_match' and vessel_id is null
      and matched_on = 'Search text is too long; use 100 characters or fewer'
  ) or exists (
    select 1 from public.vessel_search('Kramer' || repeat('.', 94), 10)
    where matched_on = 'Search text is too long; use 100 characters or fewer'
  ) then
    raise exception 'FAIL 100-character input limit wrong';
  end if;
  raise notice 'PASS input over 100 characters is rejected';

  -- Keyword prefixes are suggestions only; accented input folds to plain Latin
  if not exists (
    select 1 from public.vessel_search('kram', 10)
    where vessel_key = 'ZZ-V5-KRAMER' and match_tier = 'did_you_mean'
      and match_kind = 'keyword' and is_suggestion
  ) or exists (
    select 1 from public.vessel_search('kram', 10) where match_tier = 'exact'
  ) or exists (
    select 1 from public.vessel_search('kr', 10) where match_kind = 'keyword'
  ) then
    raise exception 'FAIL keyword prefix matching or minimum length wrong';
  end if;
  if not exists (
    select 1 from public.vessel_search('Krámér', 10)
    where vessel_key = 'ZZ-V5-KRAMER' and match_tier = 'exact' and match_kind = 'keyword'
  ) then
    raise exception 'FAIL accented input was not folded';
  end if;
  raise notice 'PASS keyword prefixes are suggestions and accented input is folded';

  -- LIKE escaping & edge-case inputs (empty, whitespace, 1-char, punctuation, wildcards, bare number pairs)
  if exists (select 1 from public.vessel_search('%%%', 10) where vessel_id is not null)
     or exists (select 1 from public.vessel_search('___', 10) where vessel_id is not null)
     or exists (select 1 from public.vessel_search('', 10) where match_tier <> 'no_match')
     or exists (select 1 from public.vessel_search('   ', 10) where match_tier <> 'no_match')
     or exists (select 1 from public.vessel_search('a', 10) where match_tier <> 'no_match')
     or exists (select 1 from public.vessel_search('480 2105704', 10) where match_tier <> 'no_match') then
    raise exception 'FAIL edge-case or LIKE wildcard input returned unexpected match';
  end if;
  raise notice 'PASS LIKE escaping and edge-case inputs handled safely';
end $$;
reset role;

-- Hyphenated platform fixtures
do $$
declare
  b_seed uuid := '77777777-0000-4000-8000-000000000001';
  v_code text;
  v_cls uuid;
  v_mem uuid;
begin
  foreach v_code in array array['T-AKE','T-AO'] loop
    insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
    values ('ZZ-V5-' || v_code || '-CLS', v_code,
            case when v_code = 'T-AO' then 'program' else 'class' end,
            v_code, b_seed)
    returning id into v_cls;
    insert into vessels.vessel (vessel_key, name, level, class_type, batch_id)
    values ('ZZ-V5-' || v_code || '-MEM', 'ZZ ' || v_code || ' member', 'vessel', v_code, b_seed)
    returning id into v_mem;
    insert into vessels.search_term (vessel_id, term_kind, term_text, batch_id)
    values (v_cls, case when v_code = 'T-AO' then 'program' else 'class' end, v_code, b_seed),
           (v_mem, 'name', 'ZZ ' || v_code || ' member', b_seed);
    insert into vessels.platform_map (platform_code, platform_id, vessel_id, relation, confidence, batch_id)
    values (v_code, v_cls, v_mem, case when v_code = 'T-AO' then 'program' else 'class' end, 'high', b_seed);
  end loop;
end $$;

set local role authenticated;
do $$
declare
  tc record;
  v_failures text[] := array[]::text[];
begin
  for tc in
    select * from (values
      ('ddg.', 'DDG'),
      ('(DDG)', 'DDG'),
      ('DDG,', 'DDG'),
      ('DDG please', 'DDG'),
      ('FRC.', 'FRC'),
      ('T-AKE.', 'T-AKE'),
      ('(T-AO)', 'T-AO'),
      ('DDG ships', 'DDG'),
      ('T-AKE', 'T-AKE'),
      ('T-AO', 'T-AO')
    ) as t(q, code)
  loop
    if exists (
      select 1
      from public.vessel_search(tc.q, 100) r
      join vessels.platform_map pm
        on pm.platform_code = tc.code and pm.vessel_id = r.vessel_id
      where (r.match_tier = 'exact' or r.match_tier <> 'did_you_mean' or not r.is_suggestion)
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
    ) or not exists (
      select 1
      from public.vessel_search(tc.q, 100) r
      join vessels.platform_map pm
        on pm.platform_code = tc.code and pm.vessel_id = r.vessel_id
      where r.match_tier = 'did_you_mean' and r.is_suggestion
        and not exists (
          select 1 from vessels.platform_map root
          where root.platform_code = tc.code and root.platform_id = r.vessel_id
        )
    ) then
      v_failures := array_append(v_failures, tc.q);
      raise notice 'FAIL normalized platform query: %', tc.q;
    else
      raise notice 'PASS normalized platform query: %', tc.q;
    end if;
  end loop;
  if cardinality(v_failures) > 0 then
    raise exception 'FAIL normalized platform queries: %', array_to_string(v_failures, ', ');
  end if;
end $$;

reset role;

rollback;

-- ---------------------------------------------------------------------------
-- 3. V5 schema rollback and safe re-run
-- ---------------------------------------------------------------------------
\i schema/archive/ves5_search_rollback.sql
\i schema/archive/ves5_search_rollback.sql

do $$
begin
  if to_regprocedure('public.vessel_search(text,integer)') is not null then
    raise exception 'FAIL V5 rollback left public.vessel_search behind';
  end if;
  raise notice 'PASS V5 rollback dropped public.vessel_search cleanly and is safe to re-run';
end $$;

\i schema/ves5_search.sql

\echo VES5 tests finished
