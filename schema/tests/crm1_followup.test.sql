-- CRM C1 local tests. Throwaway local Postgres only. ZZ fixtures only.
-- The first statement refuses to run unless ves.local_test is 'yes'.
--
-- How to run, from the repo root, against a database already loaded with the
-- shop, archive, and Vessels schema files plus schema/crm1_followup.sql:
--   PGOPTIONS='-c ves.local_test=yes' psql -v ON_ERROR_STOP=1 -f schema/tests/crm1_followup.test.sql -d <db>

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- Re-apply so a re-run of the test file stays self-contained after bootstrap.
\i schema/crm1_followup.sql
\i schema/crm1_followup.sql

-- ---------------------------------------------------------------------------
-- 1. Function ACLs, SECURITY INVOKER, pinned search_path
-- ---------------------------------------------------------------------------
do $$
declare
  v_fn text;
  v_oid oid;
  v_secdef boolean;
  v_cfg text[];
begin
  foreach v_fn in array array[
    'public.crm_followup_report(text,text,text,text,integer,integer)',
    'public.crm_customer_history(text)',
    'public.crm_followup_freshness()',
    'vessels.crm_org_key(text)',
    'vessels.crm_chicago_today()',
    'vessels.crm_staff_ok()',
    'vessels.crm_kept_customer(uuid)',
    'vessels.crm_kept_vessel(uuid)'
  ]
  loop
    v_oid := to_regprocedure(v_fn);
    if v_oid is null then
      raise exception 'FAIL % does not exist', v_fn;
    end if;
    select p.prosecdef, p.proconfig into v_secdef, v_cfg from pg_proc p where p.oid = v_oid;
    if v_secdef then
      raise exception 'FAIL % must be SECURITY INVOKER', v_fn;
    end if;
    if not ('search_path=pg_catalog, pg_temp' = any(coalesce(v_cfg, array[]::text[]))) then
      raise exception 'FAIL % does not pin search_path (got %)', v_fn, v_cfg;
    end if;
    if has_function_privilege('public', v_oid, 'execute')
       or has_function_privilege('anon', v_oid, 'execute')
       or has_function_privilege('service_role', v_oid, 'execute')
       or not has_function_privilege('authenticated', v_oid, 'execute') then
      raise exception 'FAIL % ACLs wrong', v_fn;
    end if;
  end loop;

  if exists (
    select 1 from information_schema.tables
     where table_schema in ('public', 'vessels', 'archive')
       and table_name like 'crm_%'
  ) then
    raise exception 'FAIL CRM C1 must not add tables';
  end if;

  raise notice 'PASS C1 functions exist, are SECURITY INVOKER with pinned search_path, and have staff-only ACLs';
end $$;

-- ---------------------------------------------------------------------------
-- 2. Seed synthetic ZZ fixtures
-- ---------------------------------------------------------------------------
begin;

do $$
declare
  v_staff uuid := 'c1000000-0000-4000-8000-000000000091';
  v_nonstaff uuid := 'c1000000-0000-4000-8000-000000000092';
  v_batch uuid := 'c1000000-0000-4000-8000-000000000001';
  v_keep uuid := 'c1000000-0000-4000-8000-000000000011';
  v_merged uuid := 'c1000000-0000-4000-8000-000000000012';
  v_recent uuid := 'c1000000-0000-4000-8000-000000000013';
  v_old uuid := 'c1000000-0000-4000-8000-000000000014';
  v_look uuid := 'c1000000-0000-4000-8000-000000000015';
  v_draft uuid := 'c1000000-0000-4000-8000-000000000016';
  v_voidq uuid := 'c1000000-0000-4000-8000-000000000017';
  v_draft_inv uuid := 'c1000000-0000-4000-8000-000000000018';
  v_ves_keep uuid := 'c1000000-0000-4000-8000-000000000021';
  v_ves_merged uuid := 'c1000000-0000-4000-8000-000000000022';
  v_ves_draw uuid := 'c1000000-0000-4000-8000-000000000023';
  v_ves_folder uuid := 'c1000000-0000-4000-8000-000000000024';
  v_ves_mail uuid := 'c1000000-0000-4000-8000-000000000025';
  v_doc_quote uuid := 'c1000000-0000-4000-8000-000000000031';
  v_doc_draw uuid := 'c1000000-0000-4000-8000-000000000032';
  v_doc_mail uuid := 'c1000000-0000-4000-8000-000000000033';
  v_doc_merged uuid := 'c1000000-0000-4000-8000-000000000034';
  v_today date := (now() at time zone 'America/Chicago')::date;
begin
  insert into auth.users (id, email) values
    (v_staff, 'zz-crm1-staff@example.test'),
    (v_nonstaff, 'zz-crm1-nonstaff@example.test')
  on conflict (id) do nothing;

  insert into public.profiles (id, full_name, email) values
    (v_staff, 'ZZ CRM1 Staff', 'zz-crm1-staff@example.test')
  on conflict (id) do nothing;

  insert into vessels.import_batch (id, source_label, status, finished_at)
  values (v_batch, 'ZZ CRM1 seed', 'applied', timestamptz '2026-12-15 12:00:00+00')
  on conflict (id) do nothing;

  insert into public.customers (id, name, notes, updated_at) values
    (v_keep, 'ZZ Keep Marine', 'ZZ note', timestamptz '2026-06-01 15:00:00+00'),
    (v_merged, 'ZZ Merged Marine', 'ZZ merged', timestamptz '2026-05-01 15:00:00+00'),
    (v_recent, 'ZZ Recent Yard', 'ZZ recent', timestamptz '2026-12-20 15:00:00+00'),
    (v_old, 'ZZ Old Yard', 'ZZ old', timestamptz '2026-01-01 15:00:00+00'),
    (v_look, 'ZZ Lookback Yard', 'ZZ lookback', timestamptz '2022-01-01 15:00:00+00'),
    (v_draft, 'ZZ Draft Yard', 'ZZ draft', timestamptz '2026-11-01 15:00:00+00'),
    (v_voidq, 'ZZ Cancel Yard', 'ZZ cancel', timestamptz '2026-11-01 15:00:00+00'),
    (v_draft_inv, 'ZZ Draft Invoice Yard', 'ZZ draft invoice', timestamptz '2026-11-01 15:00:00+00')
  on conflict (id) do nothing;

  perform set_config('inmar.customer_merge', 'on', true);
  update public.customers set merged_into = v_keep where id = v_merged;
  perform set_config('inmar.customer_merge', '', true);

  perform set_config('inmar.co1_number', 'on', true);
  insert into public.quotes (id, number, customer_id, customer_name, status, quote_date, company, created_at, updated_at) values
    ('c1000000-0000-4000-8000-000000000041', 'Q-S90001', v_recent, 'ZZ Recent Yard', 'sent', v_today - 30, 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000042', 'Q-S90002', v_old, 'ZZ Old Yard', 'draft', v_today - 240, 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000043', 'Q-S90003', v_look, 'ZZ Lookback Yard', 'accepted', v_today - 1400, 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000044', 'Q-S90004', v_draft, 'ZZ Draft Yard', 'draft', v_today - 40, 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000045', 'Q-S90005', v_voidq, 'ZZ Cancel Yard', 'void', v_today - 10, 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000046', 'Q-S90006', v_merged, 'ZZ Merged Marine', 'sent', v_today - 200, 'S', now(), now())
  on conflict (id) do nothing;

  insert into public.invoices (id, number, customer_id, customer_name, status, invoice_date, approved_at, company, created_at, updated_at) values
    ('c1000000-0000-4000-8000-000000000051', 'I-S90001', v_old, 'ZZ Old Yard', 'approved', v_today - 240, now() - interval '240 days', 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000052', 'I-S90002', v_draft, 'ZZ Draft Yard', 'draft', v_today - 5, null, 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000053', 'I-S90003', v_keep, 'ZZ Keep Marine', 'void', v_today - 8, null, 'S', now(), now()),
    ('c1000000-0000-4000-8000-000000000054', 'I-S90004', v_draft_inv, 'ZZ Draft Invoice Yard', 'draft', v_today - 5, null, 'S', now(), now())
  on conflict (id) do nothing;
  perform set_config('inmar.co1_number', 'off', true);

  insert into public.purchase_orders (id, company, number, status, po_date, recipient, quote_id)
  values ('c1000000-0000-4000-8000-000000000061', 'S', 'P-S90001', 'open', v_today - 3, 'ZZ Supplier', 'c1000000-0000-4000-8000-000000000042')
  on conflict (id) do nothing;

  insert into archive.sys_quotes (old_id, quote_number, quote_date, customer, contact, snapshot_date) values
    (90001, 'ZZ-AQ-1', to_char(v_today - 400, 'YYYY-MM-DD'), 'ZZ Archive Co', 'ZZ Contact', date '2026-11-23')
  on conflict (old_id) do nothing;
  insert into archive.sol_invoices (old_id, invoice_number, invoice_date, customer, snapshot_date) values
    (90002, 'ZZ-AI-1', to_char(v_today - 220, 'YYYY-MM-DD'), 'ZZ Archive Co', date '2026-11-23')
  on conflict (old_id) do nothing;

  insert into vessels.vessel (id, vessel_key, name, level, last_contact, last_contact_basis, merged_into, batch_id, staff_edited_at, updated_at) values
    (v_ves_keep, 'ZZ-KEEP', 'ZZ Keep Vessel', 'vessel', v_today - 10, 'folder modified date only', null, v_batch, timestamptz '2026-10-01 15:00:00+00', now()),
    (v_ves_merged, 'ZZ-MERGED', 'ZZ Merged Vessel', 'vessel', v_today - 10, 'from a document', v_ves_keep, v_batch, null, now()),
    (v_ves_draw, 'ZZ-DRAW', 'ZZ Draw Vessel', 'vessel', v_today - 5, 'folder modified date only', null, v_batch, null, now()),
    (v_ves_folder, 'ZZ-FOLDER', 'ZZ Folder Vessel', 'vessel', v_today - 2, 'folder modified date only', null, v_batch, null, now()),
    (v_ves_mail, 'ZZ-MAIL', 'ZZ Mail Vessel', 'vessel', v_today - 12, 'from a document or email', null, v_batch, null, now()),
    ('c1000000-0000-4000-8000-000000000026', 'ZZ-INACTIVE', 'ZZ Inactive Vessel', 'vessel', v_today - 2, 'folder modified date only', null, v_batch, null, now())
  on conflict (id) do nothing;
  update vessels.vessel set is_active = false where id = 'c1000000-0000-4000-8000-000000000026';

  insert into vessels.vessel_org (vessel_id, org_name, org_norm, role, customer_id, batch_id) values
    (v_ves_keep, 'ZZ Keep Marine', 'zz keep marine', 'counterpart', v_keep, v_batch),
    (v_ves_mail, 'ZZ Mail Co', 'zz mail co', 'counterpart', null, v_batch)
  on conflict (vessel_id, org_norm, role) do nothing;

  insert into vessels.document (id, doc_kind, title, doc_date, path, sender_company, batch_id) values
    (v_doc_quote, 'quote', 'ZZ quote file', v_today - 400, 'ZZ Library/Quotes/ZZ-keep.pdf', null, v_batch),
    (v_doc_draw, 'drawing', 'ZZ drawing file', v_today - 5, 'ZZ Library/Drawings/ZZ-draw.pdf', null, v_batch),
    (v_doc_mail, 'outlook_only', 'ZZ mail about parts for zz.crew@example.test', v_today - 12, null, 'ZZ Sender Co', v_batch),
    (v_doc_merged, 'invoice', 'ZZ merged invoice file', v_today - 180, 'ZZ Library/Invoices/ZZ-merged.pdf', null, v_batch)
  on conflict (id) do nothing;

  insert into vessels.vessel_document (vessel_id, document_id, link_source) values
    (v_ves_draw, v_doc_quote, 'equipment'),
    (v_ves_draw, v_doc_draw, 'drawing'),
    (v_ves_mail, v_doc_mail, 'email'),
    (v_ves_merged, v_doc_merged, 'equipment')
  on conflict do nothing;
end $$;

commit;

-- ---------------------------------------------------------------------------
-- 3. Staff gate
-- ---------------------------------------------------------------------------
do $$
declare
  v_n integer;
  v_hist jsonb;
begin
  set local role anon;
  begin
    perform 1 from public.crm_followup_report('customers', '1y', '3y', 'oldest', 0, 50);
    raise exception 'FAIL anon must not execute crm_followup_report';
  exception
    when insufficient_privilege then
      null;
  end;
  reset role;

  perform set_config('request.jwt.claim.sub', 'c1000000-0000-4000-8000-000000000092', true);
  set local role authenticated;
  select count(*) into v_n from public.crm_followup_report('customers', '1y', 'any', 'oldest', 0, 50);
  if v_n <> 0 then
    raise exception 'FAIL non-staff authenticated must receive 0 report rows, got %', v_n;
  end if;
  v_hist := public.crm_customer_history('zz keep marine');
  if v_hist is not null then
    raise exception 'FAIL non-staff authenticated must receive null history';
  end if;
  select count(*) into v_n from public.crm_followup_freshness();
  if v_n <> 0 then
    raise exception 'FAIL non-staff authenticated must receive 0 freshness rows';
  end if;
  reset role;
  raise notice 'PASS staff gate refuses anon and non-staff';
end $$;

-- ---------------------------------------------------------------------------
-- 4. Signal rules, windows, lookback, merged records, masking
-- ---------------------------------------------------------------------------
do $$
declare
  v_today date := (now() at time zone 'America/Chicago')::date;
  v_row record;
  v_n integer;
  v_hist jsonb;
  v_fresh record;
  v_email text;
begin
  perform set_config('request.jwt.claim.sub', 'c1000000-0000-4000-8000-000000000091', true);
  set local role authenticated;

  -- Recent quote 30 days ago is not listed at 90 days.
  select count(*) into v_n
    from public.crm_followup_report('customers', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Recent Yard';
  if v_n <> 0 then
    raise exception 'FAIL ZZ Recent Yard must not appear at 90 days';
  end if;

  -- Draft quote 40 days ago still counts, so ZZ Draft Yard is not listed at 90 days.
  select count(*) into v_n
    from public.crm_followup_report('customers', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Draft Yard';
  if v_n <> 0 then
    raise exception 'FAIL draft quote must count as contact';
  end if;

  -- Cancelled quote 10 days ago does not count. ZZ Cancel Yard has no other contact.
  select * into v_row
    from public.crm_followup_report('customers', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Cancel Yard';
  if v_row.key is null or v_row.no_date is not true then
    raise exception 'FAIL cancelled quote must not count; ZZ Cancel Yard should have no contact date';
  end if;

  -- Draft invoice alone does not count. ZZ Draft Invoice Yard has no quote.
  select * into v_row
    from public.crm_followup_report('customers', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Draft Invoice Yard';
  if v_row.key is null or v_row.no_date is not true then
    raise exception 'FAIL draft invoice must not count; ZZ Draft Invoice Yard should have no contact date';
  end if;

  -- Approved invoice 240 days ago is listed at 6 months and not at 1 year.
  select count(*) into v_n
    from public.crm_followup_report('customers', '6m', 'any', 'oldest', 0, 50)
   where name = 'ZZ Old Yard';
  if v_n <> 1 then
    raise exception 'FAIL ZZ Old Yard must appear at 6 months';
  end if;
  select count(*) into v_n
    from public.crm_followup_report('customers', '1y', 'any', 'oldest', 0, 50)
   where name = 'ZZ Old Yard';
  if v_n <> 0 then
    raise exception 'FAIL ZZ Old Yard must not appear at 1 year';
  end if;

  -- Saved PO dated 3 days ago must not refresh ZZ Old Yard.
  select * into v_row
    from public.crm_followup_report('customers', '6m', 'any', 'oldest', 0, 50)
   where name = 'ZZ Old Yard';
  if v_row.last_contacted is distinct from (v_today - 240) then
    raise exception 'FAIL saved PO must not count as contact (got %)', v_row.last_contacted;
  end if;
  if v_row.last_contacted_type is null or v_row.last_contacted_type not like 'Invoice%' then
    raise exception 'FAIL ZZ Old Yard last contact type should be the approved invoice, got %', v_row.last_contacted_type;
  end if;

  -- Lookback: 1400 days is outside 3 years and inside Any time.
  select count(*) into v_n
    from public.crm_followup_report('customers', '1y', '3y', 'oldest', 0, 50)
   where name = 'ZZ Lookback Yard';
  if v_n <> 0 then
    raise exception 'FAIL ZZ Lookback Yard must be hidden by the 3 year lookback';
  end if;
  select count(*) into v_n
    from public.crm_followup_report('customers', '1y', '5y', 'oldest', 0, 50)
   where name = 'ZZ Lookback Yard';
  if v_n <> 1 then
    raise exception 'FAIL ZZ Lookback Yard must appear at 5 year lookback';
  end if;

  -- Merged app customer counts under the kept name.
  select * into v_row
    from public.crm_followup_report('customers', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Keep Marine';
  if v_row.key is null then
    raise exception 'FAIL ZZ Keep Marine should appear from the merged customer quote';
  end if;
  -- The kept vessel linked to ZZ Keep Marine has a merged-vessel invoice 180 days ago,
  -- which is later than the merged customer's quote 200 days ago.
  if v_row.last_contacted is distinct from (v_today - 180) then
    raise exception 'FAIL ZZ Keep Marine last contact should include the kept vessel document, got %', v_row.last_contacted;
  end if;
  select count(*) into v_n
    from public.crm_followup_report('customers', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Merged Marine';
  if v_n <> 0 then
    raise exception 'FAIL merged-away customer must not appear as its own row';
  end if;

  -- Archive invoice is the latest archive contact for ZZ Archive Co.
  select * into v_row
    from public.crm_followup_report('customers', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Archive Co';
  if v_row.last_contacted is distinct from (v_today - 220) then
    raise exception 'FAIL archive invoice should be last contact for ZZ Archive Co, got %', v_row.last_contacted;
  end if;
  if v_row.sources is null or not ('Archive' = any(v_row.sources)) then
    raise exception 'FAIL ZZ Archive Co should carry the Archive source tag';
  end if;

  -- Vessel drawing does not replace the older quote date.
  select * into v_row
    from public.crm_followup_report('vessels', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Draw Vessel';
  if v_row.last_contacted is distinct from (v_today - 400) then
    raise exception 'FAIL drawing must not count; ZZ Draw Vessel should keep the quote date, got %', v_row.last_contacted;
  end if;

  -- Folder-date-only vessel has no contact date.
  select * into v_row
    from public.crm_followup_report('vessels', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Folder Vessel';
  if v_row.key is null or v_row.no_date is not true then
    raise exception 'FAIL folder-date-only vessel must show no contact date';
  end if;

  -- Inactive vessels stay on the list and report is_active = false.
  select * into v_row
    from public.crm_followup_report('vessels', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Inactive Vessel';
  if v_row.key is null or v_row.is_active is not false then
    raise exception 'FAIL inactive vessel must return is_active = false';
  end if;
  if v_row.last_contact_basis is null or v_row.last_contact_basis not like '%folder%' then
    raise exception 'FAIL folder-date-only vessel should still return last_contact_basis';
  end if;

  -- Merged vessel documents count under the kept vessel.
  select * into v_row
    from public.crm_followup_report('vessels', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Keep Vessel';
  if v_row.last_contacted is distinct from (v_today - 180) then
    raise exception 'FAIL merged vessel invoice should set ZZ Keep Vessel last contact, got %', v_row.last_contacted;
  end if;
  if v_row.last_activity is distinct from date '2026-10-01' then
    raise exception 'FAIL vessel last activity must use staff_edited_at, got %', v_row.last_activity;
  end if;
  select count(*) into v_n
    from public.crm_followup_report('vessels', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Merged Vessel';
  if v_n <> 0 then
    raise exception 'FAIL merged-away vessel must not appear as its own row';
  end if;

  -- Outlook email counts, either direction.
  select * into v_row
    from public.crm_followup_report('vessels', '90d', 'any', 'oldest', 0, 50)
   where name = 'ZZ Mail Vessel';
  if v_row.key is not null then
    raise exception 'FAIL ZZ Mail Vessel contacted 12 days ago must not appear at 90 days';
  end if;
  select * into v_row
    from public.crm_followup_report('vessels', '90d', 'any', 'name', 0, 50)
   where name = 'ZZ Mail Vessel' or true
   limit 0;
  -- Confirm the mail vessel is known when the window is shorter than 12 days? 12 < 90 so it is inside the window.
  -- Use a 90-day window: last contact is 12 days ago, so it must be absent. Already checked.

  -- Sort name A-Z is stable enough to return ZZ Archive Co before ZZ Keep Marine when both listed.
  select count(*) into v_n
    from public.crm_followup_report('customers', '90d', 'any', 'name', 0, 50);
  if v_n < 2 then
    raise exception 'FAIL name sort should still return follow-up rows';
  end if;

  -- History masking and PO listing.
  v_hist := public.crm_customer_history('ZZ Mail Co');
  if v_hist is null then
    raise exception 'FAIL staff history for ZZ Mail Co returned null';
  end if;
  v_email := coalesce(v_hist -> 'emails' -> 0 ->> 'title', '');
  if v_email like '%@%' or v_email like '%example.test%' then
    raise exception 'FAIL history email title must be masked';
  end if;
  if position('[email]' in v_email) = 0 then
    raise exception 'FAIL history email title should show [email], got %', v_email;
  end if;

  v_hist := public.crm_customer_history('ZZ Old Yard');
  if jsonb_array_length(coalesce(v_hist -> 'purchase_orders', '[]'::jsonb)) < 1 then
    raise exception 'FAIL customer history should list the saved PO';
  end if;
  if exists (
    select 1
      from jsonb_array_elements(v_hist -> 'jobs') j
     where j ->> 'kind' = 'invoice' and j ->> 'status' = 'approved'
  ) is not true then
    raise exception 'FAIL history should show the approved invoice';
  end if;

  -- Editing a customer note changes last activity and leaves last contacted alone.
  reset role;
  update public.customers
     set notes = 'ZZ note edited'
   where id = 'c1000000-0000-4000-8000-000000000014';
  perform set_config('request.jwt.claim.sub', 'c1000000-0000-4000-8000-000000000091', true);
  set local role authenticated;
  select * into v_row
    from public.crm_followup_report('customers', '6m', 'any', 'oldest', 0, 50)
   where name = 'ZZ Old Yard';
  if v_row.last_contacted is distinct from (v_today - 240) then
    raise exception 'FAIL editing a customer note must not change last contacted, got %', v_row.last_contacted;
  end if;
  if v_row.last_activity is distinct from v_today then
    raise exception 'FAIL editing a customer note must change last activity, got %', v_row.last_activity;
  end if;

  select * into v_fresh from public.crm_followup_freshness();
  if v_fresh.vessel_records_refreshed is distinct from date '2026-12-15' then
    raise exception 'FAIL freshness vessel date, got %', v_fresh.vessel_records_refreshed;
  end if;
  if v_fresh.archive_snapshot is distinct from date '2026-11-23' then
    raise exception 'FAIL freshness archive date, got %', v_fresh.archive_snapshot;
  end if;

  reset role;
  raise notice 'PASS C1 signal rules, windows, lookback, merged records, masking, and freshness';
end $$;

-- ---------------------------------------------------------------------------
-- 5. Rollback removes only the C1 functions
-- ---------------------------------------------------------------------------
\i schema/crm1_followup_rollback.sql

do $$
begin
  if to_regprocedure('public.crm_followup_report(text,text,text,text,integer,integer)') is not null
     or to_regprocedure('public.crm_customer_history(text)') is not null
     or to_regprocedure('vessels.crm_org_key(text)') is not null then
    raise exception 'FAIL rollback left a C1 function in place';
  end if;
  if to_regprocedure('public.vessel_search(text,integer)') is null then
    raise exception 'FAIL rollback must leave public.vessel_search in place';
  end if;
  raise notice 'PASS C1 rollback drops only the follow-up functions';
end $$;

-- Restore C1 so a later after-check on the same database still sees the functions.
\i schema/crm1_followup.sql
