-- VES9 local tests: Outlook-only email records. Throwaway local Postgres only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

\i schema/archive/ves9_outlook_rollback.sql

create temp table zz_v9_before as
select
 (select md5(prosrc) from pg_proc where oid='public.vessel_detail(uuid)'::regprocedure) as detail,
 (select md5(prosrc) from pg_proc where oid='public.vessel_search(text,integer)'::regprocedure) as search,
 (select string_agg(column_name, ',' order by column_name) from information_schema.columns
   where table_schema='vessels' and table_name='document') as columns,
 (select string_agg(conname || ':' || pg_get_constraintdef(oid), ',' order by conname)
    from pg_constraint where conrelid='vessels.document'::regclass) as constraints,
 (select count(*) from vessels.document where doc_kind='outlook_only') as outlook_count,
 (select md5(string_agg(id::text || ':' || coalesce(source_key,''), ',' order by id))
    from vessels.document where doc_kind='outlook_only') as outlook_keys;

\i schema/ves9_outlook.sql
\i schema/ves9_outlook.sql

do $$
declare
  b uuid := '99999999-0000-4000-8000-000000000009';
  v_staff uuid := '77777777-0000-4000-8000-000000000091';
  v_nonstaff uuid := '77777777-0000-4000-8000-000000000092';
  v_ves uuid;
  v_other uuid;
  v_outlook uuid;
  v_saved uuid;
  v_quote uuid;
  v_key text;
  v_detail jsonb;
  v_row jsonb;
  v_cols text;
begin
  if (select count(*) from zz_v9_before) <> 1 then
    raise exception 'FAIL missing baseline';
  end if;

  select string_agg(column_name, ',' order by column_name) into v_cols
  from information_schema.columns
  where table_schema='vessels' and table_name='document';
  if v_cols ~ '(^|,)(body|email|email_address|sender_email|attachment|attachments)(,|$)' then
    raise exception 'FAIL document table has a body, address, or attachment column: %', v_cols;
  end if;
  if position('saved_document_id' in v_cols) = 0 or position('source_key' in v_cols) = 0 then
    raise exception 'FAIL expected source_key and saved_document_id columns';
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid='vessels.document'::regclass and conname='document_source_key_unique'
  ) then
    raise exception 'FAIL source_key is not unique';
  end if;
  raise notice 'PASS source_key exists and is unique; no body, address, or attachment columns';

  if has_function_privilege('anon', 'public.vessel_detail(uuid)', 'execute')
     or has_function_privilege('public', 'public.vessel_detail(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'public.vessel_detail(uuid)', 'execute')
     or (select prosecdef from pg_proc where oid='public.vessel_detail(uuid)'::regprocedure) then
    raise exception 'FAIL vessel_detail ACLs';
  end if;
  if has_table_privilege('anon', 'vessels.document', 'select')
     or has_table_privilege('authenticated', 'vessels.document', 'insert')
     or has_table_privilege('authenticated', 'vessels.document', 'update') then
    raise exception 'FAIL document table grants';
  end if;

  insert into auth.users (id, email) values
    (v_staff, 'zz-v9-staff@example.test'),
    (v_nonstaff, 'zz-v9-nonstaff@example.test')
  on conflict (id) do nothing;
  insert into public.profiles (id, full_name, email)
  values (v_staff, 'ZZ V9 Staff', 'zz-v9-staff@example.test')
  on conflict (id) do nothing;
  insert into vessels.import_batch (id, source_label, status)
  values (b, 'ZZ V9 seed', 'applied') on conflict (id) do nothing;

  insert into vessels.vessel (vessel_key, name, level, batch_id)
  values ('ZZ-V9-OUTLOOK', 'ZZ Outlook Vessel', 'vessel', b) returning id into v_ves;
  insert into vessels.vessel (vessel_key, name, level, batch_id)
  values ('ZZ-V9-OTHER', 'ZZ Other Vessel', 'vessel', b) returning id into v_other;

  v_key := 'outlook:' || md5('ZZ Mailbox|2026-08-02|2026-08-01|ZZ Subject|ZZ-V9-OUTLOOK');
  insert into vessels.document (doc_kind, title, doc_date, sender_company, summary, mailbox, outlook_query, source_key, batch_id)
  values ('outlook_only', 'ZZ Subject', '2026-08-02', 'ZZ Sender Co', null, 'ZZ Mailbox',
          'subject:"ZZ Subject"', v_key, b)
  returning id into v_outlook;
  insert into vessels.vessel_document (vessel_id, document_id, link_source)
  values (v_ves, v_outlook, 'import');

  -- Same source key updates the same row instead of inserting another.
  insert into vessels.document (doc_kind, title, doc_date, sender_company, summary, mailbox, outlook_query, source_key, batch_id)
  values ('outlook_only', 'ZZ Subject', '2026-08-02', 'ZZ Sender Co', null, 'ZZ Mailbox',
          'subject:"ZZ Subject"', v_key, b)
  on conflict (source_key) do update set title = excluded.title;
  if (select count(*) from vessels.document where source_key = v_key) <> 1
     or (select id from vessels.document where source_key = v_key) <> v_outlook then
    raise exception 'FAIL reload changed the Outlook source key or duplicated the row';
  end if;
  raise notice 'PASS reloading the same source_key keeps one Outlook record';

  insert into vessels.document (doc_kind, title, doc_date, path, batch_id)
  values ('email', 'ZZ Saved email', '2026-08-03', 'ZZ Library/Mail/ZZ saved.msg', b)
  returning id into v_saved;
  insert into vessels.vessel_document (vessel_id, document_id, link_source)
  values (v_ves, v_saved, 'import');

  insert into vessels.document (doc_kind, title, doc_date, path, batch_id)
  values ('quote', 'ZZ Quote', '2026-08-04', 'ZZ Library/Quotes/ZZ quote.pdf', b)
  returning id into v_quote;

  begin
    update vessels.document set saved_document_id = v_quote where id = v_outlook;
    raise exception 'FAIL saved_document_id accepted a non-email document';
  exception when check_violation then null;
  end;
  begin
    update vessels.document set saved_document_id = v_outlook where id = v_outlook;
    raise exception 'FAIL saved_document_id accepted itself';
  exception when check_violation then null;
  end;
  begin
    update vessels.document set saved_document_id = v_saved where id = v_quote;
    raise exception 'FAIL saved_document_id accepted on a non-Outlook row';
  exception when check_violation then null;
  end;
  begin
    update vessels.document set saved_document_id = gen_random_uuid() where id = v_outlook;
    raise exception 'FAIL saved_document_id accepted a missing document';
  exception when foreign_key_violation or check_violation then null;
  end;

  update vessels.document set saved_document_id = v_saved where id = v_outlook;
  raise notice 'PASS saved_document_id accepts a saved email and rejects other targets';

  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  set local role authenticated;
  v_detail := public.vessel_detail(v_ves);
  reset role;
  if v_detail is null or (v_detail->>'found') <> 'true' then
    raise exception 'FAIL staff detail missing';
  end if;
  if (v_detail->>'documents_total')::int <> 1 then
    raise exception 'FAIL expected one email after linking the saved file: %', v_detail->>'documents_total';
  end if;
  select e into v_row from jsonb_array_elements(v_detail->'documents') e where e->>'id' = v_outlook::text;
  if v_row is null
     or v_row->>'title' is distinct from 'ZZ Subject'
     or v_row->>'summary' is not null
     or v_row->>'outlook_query' is distinct from 'subject:"ZZ Subject"'
     or v_row->'saved_document'->>'path' is distinct from 'ZZ Library/Mail/ZZ saved.msg' then
    raise exception 'FAIL Outlook payload: %', v_row;
  end if;
  if exists (select 1 from jsonb_array_elements(v_detail->'documents') e where e->>'id' = v_saved::text) then
    raise exception 'FAIL saved email still listed separately';
  end if;
  if v_row ? 'body' or v_row ? 'email' or v_row ? 'attachment' then
    raise exception 'FAIL payload contains body, address, or attachment';
  end if;
  raise notice 'PASS staff sees one Outlook email with saved document and null summary';

  perform set_config('request.jwt.claim.sub', v_nonstaff::text, true);
  set local role authenticated;
  if public.vessel_detail(v_ves) is not null then
    raise exception 'FAIL non-staff received detail';
  end if;
  reset role;

  set local role anon;
  begin
    perform public.vessel_detail(v_ves);
    raise exception 'FAIL anon executed vessel_detail';
  exception when insufficient_privilege then null;
  end;
  reset role;
  raise notice 'PASS anon and non-staff cannot read vessel detail';
end $$;

\i schema/archive/ves9_outlook_rollback.sql

do $$
declare b record;
begin
  select * into b from zz_v9_before;
  if b.detail is distinct from (select md5(prosrc) from pg_proc where oid='public.vessel_detail(uuid)'::regprocedure)
     or b.search is distinct from (select md5(prosrc) from pg_proc where oid='public.vessel_search(text,integer)'::regprocedure)
     or b.columns is distinct from (select string_agg(column_name, ',' order by column_name) from information_schema.columns
          where table_schema='vessels' and table_name='document')
     or b.constraints is distinct from (select string_agg(conname || ':' || pg_get_constraintdef(oid), ',' order by conname)
          from pg_constraint where conrelid='vessels.document'::regclass)
     or to_regprocedure('vessels.check_saved_document()') is not null
     or exists (select 1 from pg_trigger where tgname='document_saved_document_check') then
    raise exception 'FAIL rollback did not restore V8b';
  end if;
  raise notice 'PASS V9 rollback restored V8b vessel_detail, columns, constraints, and Outlook keys';
end $$;

\i schema/ves9_outlook.sql
delete from vessels.vessel_document where vessel_id in (select id from vessels.vessel where vessel_key like 'ZZ-V9-%');
delete from vessels.document where batch_id = '99999999-0000-4000-8000-000000000009';
delete from vessels.vessel where vessel_key like 'ZZ-V9-%';
delete from vessels.import_batch where id = '99999999-0000-4000-8000-000000000009';
drop table zz_v9_before;
\echo VES9 tests finished
