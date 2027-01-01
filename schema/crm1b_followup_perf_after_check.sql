-- CRM C1b read-only after-check. Does not write. Does not print customer data.
-- Run after schema/crm1b_followup_perf.sql.
--
-- Expect one row:
--   report_fn = true
--   report_invoker_pinned = true
--   report_auth_only = true
--   report_set_based = true
--   vessel_hop_20 = true
--   customer_hop_20 = true
--   new_crm_tables = 0
--   optional_contact_indexes = 0

select
  (to_regprocedure('public.crm_followup_report(text,text,text,text,integer,integer)') is not null) as report_fn,
  (select not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%'
     from pg_proc p where p.oid = 'public.crm_followup_report(text,text,text,text,integer,integer)'::regprocedure) as report_invoker_pinned,
  (has_function_privilege('authenticated', 'public.crm_followup_report(text,text,text,text,integer,integer)', 'execute')
    and not has_function_privilege('anon', 'public.crm_followup_report(text,text,text,text,integer,integer)', 'execute')
    and not has_function_privilege('service_role', 'public.crm_followup_report(text,text,text,text,integer,integer)', 'execute')) as report_auth_only,
  (pg_get_functiondef('public.crm_followup_report(text,text,text,text,integer,integer)'::regprocedure) like '%kept_pick%'
    and pg_get_functiondef('public.crm_followup_report(text,text,text,text,integer,integer)'::regprocedure) not like '%select kc.name from kept_customers kc where kc.org_key%') as report_set_based,
  (pg_get_functiondef('vessels.crm_kept_vessel_id(uuid)'::regprocedure) like '%v_hops < 20%') as vessel_hop_20,
  (pg_get_functiondef('vessels.crm_kept_customer_id(uuid)'::regprocedure) like '%v_hops < 20%') as customer_hop_20,
  (select count(*) from information_schema.tables
    where table_schema in ('public', 'vessels', 'archive')
      and table_name like 'crm_%') as new_crm_tables,
  (select count(*) from pg_indexes
    where schemaname = 'archive'
      and indexname in ('crm3_sys_quotes_contact_trgm', 'crm3_sol_quotes_contact_trgm')) as optional_contact_indexes;
