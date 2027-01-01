-- CRM C1b local tests. Throwaway local Postgres only. ZZ fixtures only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

\i schema/crm1b_followup_perf.sql

do $$
declare
  v_staff uuid := 'c1b00000-0000-4000-8000-000000000091';
  v_ids uuid[] := array[]::uuid[];
  v_id uuid;
  v_i integer;
  v_kept uuid;
  v_found uuid;
begin
  if pg_get_functiondef('vessels.crm_kept_vessel_id(uuid)'::regprocedure) not like '%v_hops < 20%'
     or pg_get_functiondef('vessels.crm_kept_customer_id(uuid)'::regprocedure) not like '%v_hops < 20%' then
    raise exception 'FAIL C3 merge helpers must follow 20 hops';
  end if;

  insert into auth.users (id, email) values (v_staff, 'zz-c1b-staff@example.test')
  on conflict (id) do nothing;
  insert into public.profiles (id, full_name, email)
  values (v_staff, 'ZZ C1b Staff', 'zz-c1b-staff@example.test')
  on conflict (id) do nothing;

  -- Six merge hops: the oldest vessel must resolve to the kept vessel.
  for v_i in 1..7 loop
    insert into vessels.vessel (vessel_key, name, level)
    values ('ZZ-C1B-HOP-' || v_i, 'ZZ Hop Vessel ' || v_i, 'vessel')
    returning id into v_id;
    v_ids := v_ids || v_id;
  end loop;
  for v_i in 1..6 loop
    update vessels.vessel set merged_into = v_ids[v_i + 1] where id = v_ids[v_i];
  end loop;
  v_kept := vessels.crm_kept_vessel_id(v_ids[1]);
  if v_kept is distinct from v_ids[7] then
    raise exception 'FAIL 6-hop vessel merge must resolve to the kept vessel';
  end if;
  if vessels.crm_kept_vessel(v_ids[1]) is distinct from v_ids[7] then
    raise exception 'FAIL C1 kept-vessel helper must resolve the same 6-hop chain';
  end if;

  insert into vessels.vessel_contact (vessel_id, contact_text)
  values (v_ids[1], 'ZZ Hop Contact (ZZ Hop Yard)');

  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  set local role authenticated;
  select id::uuid into v_found
    from public.crm_person_search('ZZ Hop Contact', 20)
   where result_group = 'vessel' and tier = 'match'
   limit 1;
  if v_found is distinct from v_ids[7] then
    raise exception 'FAIL person search must follow the 6-hop vessel merge, got %', v_found;
  end if;
  reset role;
  raise notice 'PASS C1b 20-hop merge limit matches C1 and person search';
end $$;
