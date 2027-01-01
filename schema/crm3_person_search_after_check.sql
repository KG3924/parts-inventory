-- CRM C3 read-only after-check. Does not write. Safe to run in the SQL editor.
-- Expect 1 row:
--   proname = crm_person_search
--   prosecdef = false
--   anon_exec = false
--   service_exec = false
--   auth_exec = true
--   search_path pinned (proconfig contains search_path=pg_catalog, pg_temp)
--   helper_count = 6
--   new_crm_tables = 0
--   optional_contact_indexes = 0 unless a later optional index step was run

select
  p.proname,
  p.prosecdef,
  has_function_privilege('anon', p.oid, 'execute') as anon_exec,
  has_function_privilege('service_role', p.oid, 'execute') as service_exec,
  has_function_privilege('authenticated', p.oid, 'execute') as auth_exec,
  p.proconfig,
  (select count(*) from pg_catalog.pg_proc hp
     join pg_catalog.pg_namespace hn on hn.oid = hp.pronamespace
    where hn.nspname = 'vessels'
      and hp.proname in (
        'crm_person_norm',
        'crm_person_name_part',
        'crm_person_company_part',
        'crm_person_match_kind',
        'crm_kept_vessel_id',
        'crm_kept_customer_id'
      )) as helper_count,
  (select count(*) from pg_catalog.pg_class c
     join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('public', 'vessels', 'archive')
      and c.relkind = 'r'
      and c.relname like 'crm_%') as new_crm_tables,
  (select count(*) from pg_catalog.pg_indexes
    where schemaname = 'archive'
      and indexname in ('crm3_sys_quotes_contact_trgm', 'crm3_sol_quotes_contact_trgm')
  ) as optional_contact_indexes
from pg_catalog.pg_proc p
join pg_catalog.pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'crm_person_search';
