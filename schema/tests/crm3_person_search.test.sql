-- CRM C3 local tests. Throwaway local Postgres only. Do not run on Supabase.
-- The first statement refuses to run unless ves.local_test is 'yes'.
--
-- How to run (throwaway local Postgres only), from the repo root:
--   PGOPTIONS='-c ves.local_test=yes' psql -v ON_ERROR_STOP=1 -f schema/tests/crm3_person_search.test.sql -d <db>
-- Requires Vessels V8b masking, archive V1, customer list, CL2 contact_name,
-- and schema/crm3_person_search.sql. Synthetic ZZ data only.

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- ---------------------------------------------------------------------------
-- 1. Function ACLs, SECURITY INVOKER, pinned search_path
-- ---------------------------------------------------------------------------
do $$
declare
  v_oid oid := to_regprocedure('public.crm_person_search(text,integer)');
  v_secdef boolean;
  v_cfg text[];
  v_fn text;
begin
  if v_oid is null then
    raise exception 'FAIL public.crm_person_search(text, integer) does not exist';
  end if;

  select p.prosecdef, p.proconfig into v_secdef, v_cfg
  from pg_proc p where p.oid = v_oid;

  if v_secdef then
    raise exception 'FAIL public.crm_person_search must be SECURITY INVOKER';
  end if;
  if not ('search_path=pg_catalog, pg_temp' = any(coalesce(v_cfg, array[]::text[]))) then
    raise exception 'FAIL public.crm_person_search does not pin search_path=pg_catalog, pg_temp (got %)', v_cfg;
  end if;
  if has_function_privilege('public', v_oid, 'execute')
     or has_function_privilege('anon', v_oid, 'execute')
     or has_function_privilege('service_role', v_oid, 'execute')
     or not has_function_privilege('authenticated', v_oid, 'execute') then
    raise exception 'FAIL public.crm_person_search ACLs wrong (must revoke PUBLIC/anon/service_role, grant authenticated)';
  end if;

  foreach v_fn in array array[
    'vessels.crm_person_norm(text)',
    'vessels.crm_person_name_part(text)',
    'vessels.crm_person_company_part(text)',
    'vessels.crm_person_match_kind(text,text)',
    'vessels.crm_kept_vessel_id(uuid)',
    'vessels.crm_kept_customer_id(uuid)'
  ]
  loop
    if to_regprocedure(v_fn) is null then
      raise exception 'FAIL helper % does not exist', v_fn;
    end if;
    if (select prosecdef from pg_proc where oid = to_regprocedure(v_fn)) then
      raise exception 'FAIL helper % must be SECURITY INVOKER', v_fn;
    end if;
    if has_function_privilege('anon', to_regprocedure(v_fn), 'execute')
       or has_function_privilege('service_role', to_regprocedure(v_fn), 'execute')
       or not has_function_privilege('authenticated', to_regprocedure(v_fn), 'execute') then
      raise exception 'FAIL helper % ACLs wrong', v_fn;
    end if;
  end loop;

  if exists (
    select 1 from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('public', 'vessels', 'archive')
      and c.relkind = 'r'
      and c.relname like 'crm_%'
  ) then
    raise exception 'FAIL C3 created a stored table';
  end if;

  raise notice 'PASS C3 function exists, is SECURITY INVOKER with pinned search_path, staff-only ACLs, and no new tables';
end $$;

-- ---------------------------------------------------------------------------
-- 2. Seed synthetic ZZ fixtures
-- ---------------------------------------------------------------------------
begin;

do $$
declare
  b_seed uuid := 'c3c3c3c3-0000-4000-8000-000000000001';
  v_staff uuid := 'c3c3c3c3-0000-4000-8000-000000000091';
  v_nonstaff uuid := 'c3c3c3c3-0000-4000-8000-000000000092';
  v_kept uuid;
  v_merged uuid;
  v_plain uuid;
  v_cust_kept uuid;
  v_cust_merged uuid;
  v_quote uuid;
  v_inv uuid;
begin
  insert into auth.users (id, email) values
    (v_staff, 'zz-c3-staff@example.test'),
    (v_nonstaff, 'zz-c3-nonstaff@example.test')
  on conflict (id) do nothing;

  insert into public.profiles (id, full_name, email) values
    (v_staff, 'ZZ C3 Staff', 'zz-c3-staff@example.test')
  on conflict (id) do nothing;

  insert into vessels.import_batch (id, source_label, status)
  values (b_seed, 'ZZ C3 seed', 'applied')
  on conflict (id) do nothing;

  insert into vessels.vessel (vessel_key, name, level, last_contact, batch_id)
  values ('ZZ-C3-KEPT', 'ZZ Kept Vessel', 'vessel', '2026-03-04', b_seed)
  returning id into v_kept;

  insert into vessels.vessel (vessel_key, name, level, last_contact, merged_into, batch_id)
  values ('ZZ-C3-MERGED', 'ZZ Merged Vessel', 'vessel', '2026-01-02', v_kept, b_seed)
  returning id into v_merged;

  insert into vessels.vessel (vessel_key, name, level, last_contact, batch_id)
  values ('ZZ-C3-PLAIN', 'ZZ Plain Vessel', 'vessel', '2025-11-12', b_seed)
  returning id into v_plain;

  insert into vessels.vessel_contact (vessel_id, contact_text, batch_id) values
    (v_plain, 'ZZ Ada Lovelace (ZZ Marine)', b_seed),
    (v_merged, 'ZZ Merged Contact (ZZ Yard)', b_seed);

  insert into archive.sys_quotes (old_id, quote_number, quote_date, customer, contact, snapshot_date)
  values
    (93001, 'ZZ-Q-SYS-1', '2026-04-01', 'ZZ Sys Co', 'ZZ Ada Lovelace', '2026-11-23'),
    (93002, 'ZZ-Q-SYS-2', '2026-04-02', 'ZZ Sys Co', 'ZZ Mask Person zz.mask@example.test 555-010-0199', '2026-11-23');

  insert into archive.sol_quotes (old_id, quote_number, quote_date, customer, contact, snapshot_date)
  values
    (93011, 'ZZ-Q-SOL-1', '2026-05-01', 'ZZ Sol Co', 'ZZ Ada Lovelace', '2026-11-23');

  insert into public.customers (id, name, contact_name)
  values ('c3c3c3c3-0000-4000-8000-000000000021', 'ZZ Kept Customer', 'ZZ Kept Contact')
  returning id into v_cust_kept;

  insert into public.customers (id, name, contact_name)
  values ('c3c3c3c3-0000-4000-8000-000000000022', 'ZZ Merged Customer', 'ZZ Merge Person')
  returning id into v_cust_merged;

  perform set_config('inmar.customer_merge', 'on', true);
  update public.customers set merged_into = v_cust_kept where id = v_cust_merged;
  perform set_config('inmar.customer_merge', '', true);

  perform set_config('inmar.co1_number', 'on', true);
  insert into public.quotes (id, number, customer_name, contact_name, quote_date, status, company)
  values ('c3c3c3c3-0000-4000-8000-000000000031', 'Q-S90011', 'ZZ App Co', 'ZZ Quote Contact', '2026-06-01', 'draft', 'S')
  returning id into v_quote;

  insert into public.invoices (id, number, quote_id, customer_name, contact_name, invoice_date, status, company)
  values ('c3c3c3c3-0000-4000-8000-000000000041', 'I-S90011', v_quote, 'ZZ App Co', 'ZZ Invoice Contact', '2026-06-15', 'draft', 'S')
  returning id into v_inv;
  perform set_config('inmar.co1_number', 'off', true);

  insert into vessels.document (
    id, doc_kind, title, doc_date, sender_company, summary, mailbox, outlook_query, batch_id
  ) values (
    'c3c3c3c3-0000-4000-8000-000000000051',
    'outlook_only',
    'ZZ Outlook subject zz.mail@example.test',
    '2026-07-01',
    'ZZ C3 Sender Co 555-010-0188',
    'ZZ summary',
    'zz-box',
    'subject:"ZZ Outlook"',
    b_seed
  );

  insert into vessels.vessel_document (vessel_id, document_id, link_source)
  values (v_plain, 'c3c3c3c3-0000-4000-8000-000000000051', 'email');
end $$;

-- 2a. anon is refused
set local role anon;
do $$
begin
  perform * from public.crm_person_search('ZZ Ada', 10);
  raise exception 'FAIL anon was allowed to execute public.crm_person_search';
exception when insufficient_privilege then
  raise notice 'PASS anon is refused execute on public.crm_person_search';
end $$;
reset role;

-- 2b. authenticated non-staff gets 0 rows
select set_config('request.jwt.claim.sub', 'c3c3c3c3-0000-4000-8000-000000000092', true);
set local role authenticated;
do $$
declare c integer;
begin
  select count(*) into c from public.crm_person_search('ZZ Ada Lovelace', 10);
  if c <> 0 then
    raise exception 'FAIL authenticated non-staff received % rows', c;
  end if;
  raise notice 'PASS authenticated non-staff receives 0 rows';
end $$;
reset role;

-- 2c. authenticated staff
select set_config('request.jwt.claim.sub', 'c3c3c3c3-0000-4000-8000-000000000091', true);
set local role authenticated;
do $$
declare
  v_cnt integer;
  v_title text;
  v_sub text;
  v_kept uuid;
  v_row record;
begin
  -- Sources: vessel, archive jobs, app jobs, outlook email
  if not exists (
    select 1 from public.crm_person_search('ZZ Ada Lovelace', 20)
    where result_group = 'vessel' and title = 'ZZ Plain Vessel'
      and matched_on = 'Matched on contact name' and tier = 'match'
  ) then
    raise exception 'FAIL vessel contact name match missing';
  end if;

  if not exists (
    select 1 from public.crm_person_search('ZZ Marine', 20)
    where result_group = 'vessel' and title = 'ZZ Plain Vessel'
      and matched_on = 'Matched on contact company' and tier = 'match'
  ) then
    raise exception 'FAIL vessel contact company match missing';
  end if;

  if not exists (
    select 1 from public.crm_person_search('ZZ Ada Lovelace', 20)
    where result_group = 'job' and job_kind = 'archive_quote' and company = 'systems'
      and matched_on = 'Matched on quote contact (archive)' and tier = 'match'
  ) then
    raise exception 'FAIL systems archive quote contact match missing';
  end if;

  if not exists (
    select 1 from public.crm_person_search('ZZ Ada Lovelace', 20)
    where result_group = 'job' and job_kind = 'archive_quote' and company = 'solutions'
      and old_id = 93011 and tier = 'match'
  ) then
    raise exception 'FAIL solutions archive quote contact match missing';
  end if;

  if not exists (
    select 1 from public.crm_person_search('ZZ Quote Contact', 20)
    where result_group = 'job' and job_kind = 'app_quote'
      and matched_on = 'Matched on quote contact (app)' and tier = 'match'
  ) then
    raise exception 'FAIL app quote contact match missing';
  end if;

  if not exists (
    select 1 from public.crm_person_search('ZZ Invoice Contact', 20)
    where result_group = 'job' and job_kind = 'app_invoice'
      and matched_on = 'Matched on invoice contact (app)' and tier = 'match'
  ) then
    raise exception 'FAIL app invoice contact match missing';
  end if;

  if not exists (
    select 1 from public.crm_person_search('ZZ C3 Sender Co', 20)
    where result_group = 'email' and matched_on = 'Matched on sender company' and tier = 'match'
  ) then
    raise exception 'FAIL outlook sender company match missing';
  end if;

  -- Prefix / word starts
  if not exists (
    select 1 from public.crm_person_search('ZZ Ada', 20)
    where result_group = 'vessel' and title = 'ZZ Plain Vessel' and tier = 'match'
  ) then
    raise exception 'FAIL prefix/word match missing';
  end if;

  -- Merged vessel contact counts under the kept vessel
  select id into v_kept from vessels.vessel where vessel_key = 'ZZ-C3-KEPT';
  if not exists (
    select 1 from public.crm_person_search('ZZ Merged Contact', 20)
    where result_group = 'vessel' and vessel_id = v_kept and title = 'ZZ Kept Vessel' and tier = 'match'
  ) then
    raise exception 'FAIL merged vessel contact did not follow merged_into';
  end if;
  if exists (
    select 1 from public.crm_person_search('ZZ Merged Contact', 20)
    where result_group = 'vessel' and title = 'ZZ Merged Vessel'
  ) then
    raise exception 'FAIL merged vessel was returned instead of the kept vessel';
  end if;

  -- Merged customer contact counts under the kept customer
  if not exists (
    select 1 from public.crm_person_search('ZZ Merge Person', 20)
    where result_group = 'job' and job_kind = 'app_customer'
      and title = 'ZZ Kept Customer' and tier = 'match'
  ) then
    raise exception 'FAIL merged customer contact did not follow merged_into';
  end if;

  -- Misspelling is Did you mean only
  if exists (
    select 1 from public.crm_person_search('ZZ Adaa Lovelace', 20)
    where tier = 'match'
  ) then
    raise exception 'FAIL misspelled name returned a match-tier row';
  end if;
  if not exists (
    select 1 from public.crm_person_search('ZZ Adaa Lovelace', 20)
    where tier = 'did_you_mean' and matched_on = 'Did you mean — similar name'
  ) then
    raise exception 'FAIL misspelled name missing from Did you mean';
  end if;

  -- No match
  select count(*) into v_cnt from public.crm_person_search('ZZ Nobody', 20);
  if v_cnt <> 1 then
    raise exception 'FAIL ZZ Nobody expected 1 no_match row, got %', v_cnt;
  end if;
  if not exists (
    select 1 from public.crm_person_search('ZZ Nobody', 20)
    where tier = 'no_match' and matched_on = 'No match'
  ) then
    raise exception 'FAIL ZZ Nobody did not return No match';
  end if;

  -- Masking: emails and phones in returned text; names stay
  select title, subtitle into v_title, v_sub
  from public.crm_person_search('ZZ Mask Person', 20)
  where job_kind = 'archive_quote' and old_id = 93002;
  if v_sub is null then
    raise exception 'FAIL masked archive contact row missing';
  end if;
  if v_sub like '%@%' or v_sub like '%555-010-0199%' or v_sub like '%5550100199%' then
    raise exception 'FAIL archive contact text was not masked: %', v_sub;
  end if;
  if v_sub not like '%[email]%' or v_sub not like '%[phone]%' then
    raise exception 'FAIL archive contact text missing [email]/[phone]: %', v_sub;
  end if;
  if v_sub not like 'ZZ Mask Person%' then
    raise exception 'FAIL name was masked: %', v_sub;
  end if;

  select title, subtitle into v_title, v_sub
  from public.crm_person_search('ZZ C3 Sender Co', 20)
  where result_group = 'email';
  if v_title like '%@%' or v_title not like '%[email]%' then
    raise exception 'FAIL email subject was not masked: %', v_title;
  end if;
  if v_sub like '%555-010-0188%' or v_sub not like '%[phone]%' then
    raise exception 'FAIL sender company phone was not masked: %', v_sub;
  end if;
  if v_sub not like 'ZZ C3 Sender Co%' then
    raise exception 'FAIL sender name/company was masked: %', v_sub;
  end if;

  -- Stored text is unchanged
  if (select contact from archive.sys_quotes where old_id = 93002)
       is distinct from 'ZZ Mask Person zz.mask@example.test 555-010-0199' then
    raise exception 'FAIL search changed stored archive contact text';
  end if;

  -- Short query returns no rows
  select count(*) into v_cnt from public.crm_person_search('Z', 20);
  if v_cnt <> 0 then
    raise exception 'FAIL 1-letter query returned % rows', v_cnt;
  end if;

  raise notice 'PASS staff person search: sources, groups, Did you mean, No match, masking, merged records';
end $$;
reset role;

rollback;

-- Rollback file removes the function; re-apply is the caller's job after this suite
-- if later tests need it. This suite itself rolls back ZZ rows.
do $$
begin
  raise notice 'PASS C3 tests finished; ZZ fixture transaction rolled back';
end $$;
