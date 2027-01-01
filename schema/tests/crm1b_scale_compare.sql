-- Live-like ZZ scale compare for crm_followup_report. Throwaway local Postgres only.
-- Inserts about 8,000 vessels, 2,600 orgs, 25,000 archive quotes, 19,000 archive
-- invoices, and 52,000 documents. Prints row counts only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

insert into auth.users (id, email)
values ('c1b00000-0000-4000-8000-000000000091', 'zz-c1b-staff@example.test')
on conflict (id) do nothing;
insert into public.profiles (id, full_name, email)
values ('c1b00000-0000-4000-8000-000000000091', 'ZZ C1b Staff', 'zz-c1b-staff@example.test')
on conflict (id) do nothing;

insert into vessels.vessel (vessel_key, name, level, last_contact_basis)
select 'ZZ-SCALE-' || g, 'ZZ Scale Vessel ' || g, 'vessel', 'folder modified date only'
  from generate_series(1, 8000) g
 where not exists (select 1 from vessels.vessel v where v.vessel_key = 'ZZ-SCALE-' || g);

insert into vessels.vessel_org (vessel_id, org_name, org_norm, role)
select v.id, 'ZZ Scale Org ' || row_number() over (order by v.vessel_key),
       'zz scale org ' || row_number() over (order by v.vessel_key),
       'counterpart'
  from vessels.vessel v
 where v.vessel_key like 'ZZ-SCALE-%'
   and v.vessel_key in (select 'ZZ-SCALE-' || g from generate_series(1, 2600) g)
on conflict do nothing;

insert into archive.sys_quotes (old_id, quote_number, quote_date, customer, snapshot_date)
select 800000 + g, 'ZZ-SQ-' || g,
       to_char(date '2022-01-01' + (g % 1400), 'YYYY-MM-DD'),
       'ZZ Scale Org ' || ((g % 2600) + 1),
       date '2026-11-23'
  from generate_series(1, 8000) g
on conflict (old_id) do nothing;

insert into archive.sol_quotes (old_id, quote_number, quote_date, customer, snapshot_date)
select 810000 + g, 'ZZ-LQ-' || g,
       to_char(date '2022-01-01' + (g % 1400), 'YYYY-MM-DD'),
       'ZZ Scale Org ' || ((g % 2600) + 1),
       date '2026-11-23'
  from generate_series(1, 17000) g
on conflict (old_id) do nothing;

insert into archive.sys_invoices (old_id, invoice_number, invoice_date, customer, snapshot_date)
select 820000 + g, 'ZZ-SI-' || g,
       to_char(date '2022-01-01' + (g % 1400), 'YYYY-MM-DD'),
       'ZZ Scale Org ' || ((g % 2600) + 1),
       date '2026-11-23'
  from generate_series(1, 6000) g
on conflict (old_id) do nothing;

insert into archive.sol_invoices (old_id, invoice_number, invoice_date, customer, snapshot_date)
select 830000 + g, 'ZZ-LI-' || g,
       to_char(date '2022-01-01' + (g % 1400), 'YYYY-MM-DD'),
       'ZZ Scale Org ' || ((g % 2600) + 1),
       date '2026-11-23'
  from generate_series(1, 13000) g
on conflict (old_id) do nothing;

insert into vessels.document (doc_kind, title, doc_date, path)
select case when g % 5 = 0 then 'drawing' else 'quote' end,
       'ZZ scale doc ' || g,
       date '2022-01-01' + (g % 1400),
       'ZZ Library/Scale/ZZ-scale-' || g || '.pdf'
  from generate_series(1, 52000) g
 where not exists (
   select 1 from vessels.document d where d.path = 'ZZ Library/Scale/ZZ-scale-' || g || '.pdf'
 );

insert into vessels.vessel_document (vessel_id, document_id, link_source)
select v.id, d.id, 'equipment'
  from vessels.document d
  join vessels.vessel v
    on v.vessel_key = 'ZZ-SCALE-' || ((substring(d.path from 'ZZ-scale-([0-9]+)')::int % 8000) + 1)
 where d.path like 'ZZ Library/Scale/%'
on conflict do nothing;

select
  (select count(*) from vessels.vessel where vessel_key like 'ZZ-SCALE-%') as vessels,
  (select count(*) from vessels.vessel_org where org_name like 'ZZ Scale Org %') as orgs,
  (select count(*) from archive.sys_quotes where old_id >= 800000)
    + (select count(*) from archive.sol_quotes where old_id >= 810000) as archive_quotes,
  (select count(*) from archive.sys_invoices where old_id >= 820000)
    + (select count(*) from archive.sol_invoices where old_id >= 830000) as archive_invoices,
  (select count(*) from vessels.document where path like 'ZZ Library/Scale/%') as documents;
