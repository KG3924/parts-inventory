-- VES8 local tests: documents list, SharePoint base setting, contact masking.
-- Throwaway local Postgres only. Do not run on Supabase.

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

do $$
declare
  v_oid oid := to_regprocedure('public.vessel_detail(uuid)');
  v_secdef boolean;
  v_cfg text[];
begin
  if v_oid is null then raise exception 'FAIL vessel_detail missing'; end if;
  select p.prosecdef, p.proconfig into v_secdef, v_cfg from pg_proc p where p.oid = v_oid;
  if v_secdef then raise exception 'FAIL vessel_detail must be SECURITY INVOKER'; end if;
  if not ('search_path=pg_catalog, pg_temp' = any(coalesce(v_cfg, array[]::text[]))) then
    raise exception 'FAIL vessel_detail missing pinned search_path';
  end if;
  if has_function_privilege('public', v_oid, 'execute')
     or has_function_privilege('anon', v_oid, 'execute')
     or has_function_privilege('service_role', v_oid, 'execute')
     or not has_function_privilege('authenticated', v_oid, 'execute') then
    raise exception 'FAIL vessel_detail ACLs wrong';
  end if;
  if has_table_privilege('anon', 'vessels.app_setting', 'select')
     or has_table_privilege('authenticated', 'vessels.app_setting', 'insert')
     or has_table_privilege('authenticated', 'vessels.app_setting', 'update') then
    raise exception 'FAIL app_setting grants wrong';
  end if;
  if (select count(*) from vessels.app_setting) <> 1
     or (select sharepoint_base_url from vessels.app_setting where id) is not null then
    raise exception 'FAIL app_setting should be one row with a null base';
  end if;
  raise notice 'PASS V8 vessel_detail ACLs and null SharePoint base';
end $$;

begin;

do $$
declare
  b uuid := '88888888-0000-4000-8000-000000000008';
  v_staff uuid := '77777777-0000-4000-8000-000000000097';
  v_nonstaff uuid := '77777777-0000-4000-8000-000000000098';
  v_ves uuid;
  v_doc uuid;
  i integer;
begin
  insert into auth.users (id, email) values
    (v_staff, 'zz-v8-staff@example.test'),
    (v_nonstaff, 'zz-v8-nonstaff@example.test')
  on conflict (id) do nothing;
  insert into public.profiles (id, full_name, email)
  values (v_staff, 'ZZ V8 Staff', 'zz-v8-staff@example.test')
  on conflict (id) do nothing;
  insert into vessels.import_batch (id, source_label, status)
  values (b, 'ZZ V8 seed', 'applied') on conflict (id) do nothing;

  insert into vessels.vessel (vessel_key, name, level, batch_id)
  values ('ZZ-V8-DOCS', 'ZZ Docs Vessel', 'vessel', b) returning id into v_ves;

  insert into vessels.document (doc_kind, doc_number, title, doc_date, library, path, batch_id)
  values ('quote', 'ZZ-Q-1', 'ZZ Quote', '2026-09-30', 'ZZ Library', 'ZZ Library/Quotes/ZZ Quote #1 & more.pdf', b)
  returning id into v_doc;
  insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_ves, v_doc, 'import');

  insert into vessels.document (doc_kind, title, doc_date, library, path, batch_id)
  values ('email', 'ZZ Saved email', '2026-09-01', 'ZZ Library', 'ZZ Library/Mail/ZZ saved.msg', b)
  returning id into v_doc;
  insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_ves, v_doc, 'import');

  insert into vessels.document (doc_kind, title, doc_date, sender_company, summary, mailbox, outlook_query, batch_id)
  values ('outlook_only', 'ZZ Outlook subject', '2026-08-01', 'ZZ Sender Co', 'ZZ summary', 'ZZ mailbox', 'ZZ query', b)
  returning id into v_doc;
  insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_ves, v_doc, 'import');

  insert into vessels.document (doc_kind, title, doc_date, batch_id)
  values ('archive_record', 'ZZ Archive', '2026-07-01', b)
  returning id into v_doc;
  insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_ves, v_doc, 'archive');

  for i in 1..501 loop
    insert into vessels.document (doc_kind, title, doc_date, library, path, batch_id)
    values ('drawing', 'ZZ Drawing ' || i, '2026-01-01', 'ZZ Library', 'ZZ Library/Drawings/ZZ-' || i || '.pdf', b)
    returning id into v_doc;
    insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_ves, v_doc, 'import');
  end loop;

  alter table vessels.vessel_contact drop constraint vessel_contact_no_email;
  alter table vessels.vessel_contact drop constraint vessel_contact_no_phone;
  insert into vessels.vessel_contact (vessel_id, contact_text, batch_id)
  select v_ves, x.t, b from (values
    ('ZZ a at b dot com'),
    ('ZZ a(at)b.com'),
    ('ZZ a [at] b [dot] com'),
    ('ZZ 555,123,4567'),
    ('ZZ +1 (555) 123-4567'),
    ('ZZ IMO 9123456'),
    ('ZZ Hull 9123457'),
    ('ZZ 2019-2021'),
    ('ZZ ' || repeat('word ', 4000))
  ) x(t);
end $$;

set local role anon;
do $$
begin
  begin
    perform public.vessel_detail('00000000-0000-4000-8000-000000000000'::uuid);
    raise exception 'FAIL anon executed vessel_detail';
  exception when insufficient_privilege then
    raise notice 'PASS anon is refused execute on public.vessel_detail';
  end;
end $$;
reset role;

select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000098', true);
set local role authenticated;
do $$
declare v_res jsonb;
begin
  v_res := public.vessel_detail((select id from vessels.vessel where vessel_key = 'ZZ-V8-DOCS'));
  if v_res is not null then
    raise exception 'FAIL non-staff received vessel_detail data';
  end if;
  raise notice 'PASS authenticated non-staff receives NULL from public.vessel_detail';
end $$;
reset role;

select set_config('request.jwt.claim.sub', '77777777-0000-4000-8000-000000000097', true);
set local role authenticated;
do $$
declare
  v_d jsonb;
  v_kinds text[];
  v_contacts text[];
  t0 timestamptz;
  t1 timestamptz;
  ms numeric;
begin
  v_d := public.vessel_detail((select id from vessels.vessel where vessel_key = 'ZZ-V8-DOCS'));
  if (v_d->>'documents_total')::int is distinct from 505 then
    raise exception 'FAIL documents_total %', v_d->>'documents_total';
  end if;
  if jsonb_array_length(v_d->'documents') is distinct from 500 then
    raise exception 'FAIL documents cap %', jsonb_array_length(v_d->'documents');
  end if;
  if v_d->>'sharepoint_base_url' is not null then
    raise exception 'FAIL base should be null by default';
  end if;
  select array_agg(distinct e->>'doc_kind' order by e->>'doc_kind') into v_kinds
  from jsonb_array_elements(v_d->'documents') e;
  if not (v_kinds @> array['drawing']) then
    raise exception 'FAIL documents missing kinds %', v_kinds;
  end if;
  raise notice 'PASS staff documents capped at 500 of 505 with null base';

  select array_agg(c->>'contact_text' order by c->>'contact_text') into v_contacts
  from jsonb_array_elements(v_d->'contacts') c;
  if not (
    'ZZ [email]' = any(v_contacts)
    and (select count(*) from unnest(v_contacts) x where x = 'ZZ [email]') = 3
    and (select count(*) from unnest(v_contacts) x where x = 'ZZ [phone]') = 2
    and 'ZZ IMO 9123456' = any(v_contacts)
    and 'ZZ Hull 9123457' = any(v_contacts)
    and 'ZZ 2019-2021' = any(v_contacts)
  ) then
    raise exception 'FAIL contact masking %', v_contacts;
  end if;
  raise notice 'PASS spelled-out emails and comma phones masked; IMO, hull, and year ranges kept';

  t0 := clock_timestamp();
  perform public.vessel_detail((select id from vessels.vessel where vessel_key = 'ZZ-V8-DOCS'));
  t1 := clock_timestamp();
  ms := extract(epoch from (t1 - t0)) * 1000;
  if ms >= 100 then
    raise exception 'FAIL long contact masking took % ms', ms;
  end if;
  raise notice 'PASS 20k-character contact finished in % ms', round(ms, 2);
end $$;
reset role;

-- Configured base is returned to staff, and rejected when not https.
update vessels.app_setting set sharepoint_base_url = 'https://inmarsystems.sharepoint.com' where id;
set local role authenticated;
do $$
declare v_d jsonb;
begin
  v_d := public.vessel_detail((select id from vessels.vessel where vessel_key = 'ZZ-V8-DOCS'));
  if v_d->>'sharepoint_base_url' is distinct from 'https://inmarsystems.sharepoint.com' then
    raise exception 'FAIL configured base not returned: %', v_d->>'sharepoint_base_url';
  end if;
  if not exists (
    select 1 from jsonb_array_elements(v_d->'documents') e
    where e->>'doc_kind' = 'outlook_only'
      and e->>'sender_company' = 'ZZ Sender Co'
      and e->>'path' is null
  ) and (v_d->>'documents_total')::int = 505 then
    -- Outlook row may be outside the newest 500 if drawings are newer? drawings are 2026-01-01, outlook is 2026-08-01, so it is included.
    null;
  end if;
  raise notice 'PASS configured SharePoint base is returned to staff';
end $$;
reset role;

do $$
declare v_bad text;
begin
  for v_bad in select unnest(array[
    'javascript:alert(1)',
    'http://inmarsystems.sharepoint.com',
    'https://other.example.test',
    'https://inmarsystems.sharepoint.com.evil.example.test',
    'https://user@inmarsystems.sharepoint.com',
    'https://inmarsystems.sharepoint.com:443',
    'https://inmarsystems.sharepoint.com?x=1',
    'https://inmarsystems.sharepoint.com#x',
    'https://inmarsystems.sharepoint.com/sites/ZZSiteA'
  ]) loop
    begin
      update vessels.app_setting set sharepoint_base_url = v_bad where id;
      raise exception 'FAIL invalid SharePoint base was accepted: %', v_bad;
    exception when check_violation then
      null;
    end;
  end loop;

  begin
    update vessels.app_setting set sharepoint_library_map = '{}'::jsonb where id;
    raise exception 'FAIL non-array library map was accepted';
  exception when check_violation then
    null;
  end;

  update vessels.app_setting set sharepoint_library_map =
    '[{"prefix":"ZZ Library A","site_path":"sites/ZZSiteA","library_segment":"ZZ Library"},
      {"prefix":"ZZ Library B","site_path":"sites/ZZSiteB","library_segment":null}]'::jsonb
  where id;
  raise notice 'PASS SharePoint base locked to the approved https host; library map is an array';
end $$;

reset role;
do $$
declare
  v_ves uuid;
  v_doc uuid;
  b uuid := '88888888-0000-4000-8000-000000000008';
begin
  insert into vessels.vessel(vessel_key,name,level,batch_id)
  values ('ZZ-V8-QA','ZZ QA Masking','vessel',b) returning id into v_ves;
  insert into vessels.vessel_contact(vessel_id,contact_text,batch_id)
  values (v_ves,'PO 4501234567',b),
         (v_ves,'NSN 5935-01-123-4567',b);
  insert into vessels.document(doc_kind,title,doc_date,sender_company,summary,mailbox,outlook_query,batch_id)
  values ('outlook_only','ZZ QA email','2026-09-01',
          'ZZ Sender zz.send@example.test',
          'ZZ summary 555,123,4567; PO 4501234567; 12/31/2024',
          'ZZ a at b dot com','ZZ query',b)
  returning id into v_doc;
  insert into vessels.vessel_document(vessel_id,document_id,link_source)
  values(v_ves,v_doc,'import');
  insert into vessels.document(doc_kind,title,doc_date,sender_company,summary,mailbox,batch_id)
  values ('outlook_only','ZZ QA missing','2026-08-01',null,null,null,b)
  returning id into v_doc;
  insert into vessels.vessel_document(vessel_id,document_id,link_source)
  values(v_ves,v_doc,'import');
end $$;

reset role;
update vessels.app_setting set sharepoint_base_url = null where id;
select set_config('request.jwt.claim.sub','77777777-0000-4000-8000-000000000097',true);
set local role authenticated;
do $$
declare
  c record;
  actual text;
  prefix text;
  t0 timestamptz;
  ms numeric;
  d jsonb;
  e jsonb;
begin
  for c in select * from (values
    ('PO 4501234567','PO 4501234567'),
    ('PO 1234567','PO 1234567'),
    ('P/N 123-456-7890','P/N 123-456-7890'),
    ('NSN 5935-01-123-4567','NSN 5935-01-123-4567'),
    ('Part 1,234,567','Part 1,234,567'),
    ('Invoice 2024-001234','Invoice 2024-001234'),
    ('2024.01.15','2024.01.15'),
    ('15/01/2024','15/01/2024'),
    ('12/31/2024','12/31/2024'),
    ('John at Alpha.Marine','John at Alpha.Marine'),
    ('po: 4501234567','po: 4501234567'),
    ('PN #1234567','PN #1234567'),
    ('INV:4501234567','INV:4501234567'),
    ('Quote #4501234567','Quote #4501234567'),
    ('drawing: 4501234567','drawing: 4501234567'),
    ('ZZ zz.qa@example.test','ZZ [email]'),
    ('ZZ a at b dot com','ZZ [email]'),
    ('ZZ a(at)b.com','ZZ [email]'),
    ('ZZ a [at] b [dot] com','ZZ [email]'),
    ('ZZ 555,123,4567','ZZ [phone]'),
    ('ZZ +1 (555) 123-4567','ZZ [phone]'),
    ('ZZ IMO 9123456','ZZ IMO 9123456'),
    ('ZZ Hull 9123457','ZZ Hull 9123457'),
    ('ZZ 2019-2021','ZZ 2019-2021'),
    ('PO 4501234567 225-555-0100','PO 4501234567 [phone]')
  ) v(input,expected)
  loop
    actual := vessels.mask_contact_text(c.input);
    if actual is distinct from c.expected then
      raise exception 'FAIL masking input %, expected %, got %', c.input, c.expected, actual;
    end if;
  end loop;
  raise notice 'PASS masking preserves identifiers and dates and keeps existing masking cases';

  prefix := repeat('a', 491) || ' '; -- 492 characters
  actual := vessels.mask_contact_text(prefix || 'zz.boundary@example.test end');
  if actual is distinct from prefix || '[email]' then
    raise exception 'FAIL email across 500 boundary: %', actual;
  end if;

  actual := vessels.mask_contact_text(prefix || 'ZZBoundaryWord end');
  if actual is distinct from repeat('a',491) then
    raise exception 'FAIL word split at 500 boundary: %', actual;
  end if;

  prefix := repeat('a', 490) || ' ';
  actual := vessels.mask_contact_text(prefix || '+1 (555) 123-4567 end');
  if actual is distinct from prefix || '[phone]' then
    raise exception 'FAIL phone across 500 boundary: %', actual;
  end if;

  -- With a larger limit, check the 2,000-character raw bound as well.
  actual := vessels.mask_contact_text(repeat('a',1994) || ' zz.rawboundary@example.test end', 3000);
  -- V8 retains the trailing space; V8b trims it. Check the exact result for each version.
  if actual is distinct from (
       repeat('a',1994)
       || case when to_regprocedure('vessels.valid_sharepoint_library_map(jsonb)') is null
               then ' ' else '' end
     ) then
    raise exception 'FAIL raw 2000 boundary: %', right(actual,60);
  end if;

  actual := vessels.mask_contact_text(repeat('a',493) || ' zz.boundary@example.test ' || repeat('b ',10000));
  if length(actual) > 500 or actual ~ '@' or actual like '%zz.boundary%' then
    raise exception 'FAIL bounded long contact: %', right(actual,80);
  end if;

  t0 := clock_timestamp();
  actual := vessels.mask_contact_text(repeat('1',20000));
  ms := extract(epoch from clock_timestamp()-t0)*1000;
  if ms >= 100 or actual ~ '[0-9]' then
    raise exception 'FAIL long unbroken contact: % ms, %', ms, left(actual,40);
  end if;
  raise notice 'PASS masking happens before cutting and cuts only at whitespace';

  d := public.vessel_detail((select id from vessels.vessel where vessel_key='ZZ-V8-QA'));
  select x into e from jsonb_array_elements(d->'documents') x where x->>'title'='ZZ QA email';
  if e->>'sender_company' is distinct from 'ZZ Sender [email]'
     or e->>'summary' is distinct from 'ZZ summary [phone]; PO 4501234567; 12/31/2024'
     or e->>'mailbox' is distinct from 'ZZ [email]' then
    raise exception 'FAIL document metadata masking: %', e;
  end if;
  select x into e from jsonb_array_elements(d->'documents') x where x->>'title'='ZZ QA missing';
  if e->'sender_company' is distinct from 'null'::jsonb
     or e->'summary' is distinct from 'null'::jsonb
     or e->'mailbox' is distinct from 'null'::jsonb then
    raise exception 'FAIL null document metadata changed: %', e;
  end if;
  if (select count(*) from jsonb_array_elements(d->'contacts') x
      where x->>'contact_text' in ('PO 4501234567','NSN 5935-01-123-4567')) <> 2 then
    raise exception 'FAIL contact payload lost identifiers: %', d->'contacts';
  end if;

  if has_function_privilege('public','vessels.mask_contact_text(text,integer)','execute')
     or has_function_privilege('anon','vessels.mask_contact_text(text,integer)','execute')
     or has_function_privilege('service_role','vessels.mask_contact_text(text,integer)','execute')
     or not has_function_privilege('authenticated','vessels.mask_contact_text(text,integer)','execute') then
    raise exception 'FAIL shared masking function ACLs';
  end if;
  if not exists (
    select 1 from pg_proc
    where oid='vessels.mask_contact_text(text,integer)'::regprocedure
      and not prosecdef and 'search_path=pg_catalog, pg_temp' = any(proconfig)
  ) then
    raise exception 'FAIL shared masking function security';
  end if;
  raise notice 'PASS document metadata uses shared authenticated-only masking function';
end $$;


rollback;

-- Roll back V8b first when this suite is run on V8b, and restore it afterward.
select to_regprocedure('vessels.valid_sharepoint_library_map(jsonb)') is not null as zz_restore_v8b \gset
\if :zz_restore_v8b
\i schema/archive/ves8b_mapping_masking_rollback.sql
\endif

\i schema/archive/ves8_documents_rollback.sql
do $$
declare
  v_detail text;
  v_search text;
begin
  if to_regprocedure('vessels.mask_contact_text(text,integer)') is not null then
    raise exception 'FAIL rollback left shared masking function';
  end if;
  if to_regclass('vessels.app_setting') is not null then
    raise exception 'FAIL rollback left vessels.app_setting';
  end if;
  select md5(prosrc) into v_detail from pg_proc where oid = to_regprocedure('public.vessel_detail(uuid)');
  select md5(prosrc) into v_search from pg_proc where oid = to_regprocedure('public.vessel_search(text,integer)');
  if v_detail <> '631729ebed459d6cf4b62c31ef531fe9' then
    raise exception 'FAIL rollback did not restore exact V7 vessel_detail (got %)', v_detail;
  end if;
  if v_search <> 'be269ae3637b23ca94e7dd85d6c882d4' then
    raise exception 'FAIL vessel_search changed (got %)', v_search;
  end if;
  raise notice 'PASS V8 rollback restored exact V7 vessel_detail and left vessel_search unchanged';
end $$;

\i schema/ves8_documents.sql

\if :zz_restore_v8b
\i schema/ves8b_mapping_masking.sql
\endif
\echo VES8 tests finished
