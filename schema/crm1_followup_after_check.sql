-- CRM C1 read-only after-check. Does not write. Does not print customer data.
-- Run in the SQL editor after schema/crm1_followup.sql.
--
-- Expect one row:
--   report_fn / history_fn / freshness_fn / org_key_fn = true
--   report_invoker_pinned / history_invoker_pinned / freshness_invoker_pinned = true
--   report_auth_only / history_auth_only / freshness_auth_only = true
--   helper_auth_only = true  (all five helper functions)
--   new_crm_tables = 0
--   new_crm_indexes = 0

select
  (to_regprocedure('public.crm_followup_report(text,text,text,text,integer,integer)') is not null) as report_fn,
  (to_regprocedure('public.crm_customer_history(text)') is not null) as history_fn,
  (to_regprocedure('public.crm_followup_freshness()') is not null) as freshness_fn,
  (to_regprocedure('vessels.crm_org_key(text)') is not null) as org_key_fn,
  (select not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%'
     from pg_proc p where p.oid = 'public.crm_followup_report(text,text,text,text,integer,integer)'::regprocedure) as report_invoker_pinned,
  (select not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%'
     from pg_proc p where p.oid = 'public.crm_customer_history(text)'::regprocedure) as history_invoker_pinned,
  (select not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%'
     from pg_proc p where p.oid = 'public.crm_followup_freshness()'::regprocedure) as freshness_invoker_pinned,
  (has_function_privilege('authenticated', 'public.crm_followup_report(text,text,text,text,integer,integer)', 'execute')
    and not has_function_privilege('anon', 'public.crm_followup_report(text,text,text,text,integer,integer)', 'execute')
    and not has_function_privilege('service_role', 'public.crm_followup_report(text,text,text,text,integer,integer)', 'execute')) as report_auth_only,
  (has_function_privilege('authenticated', 'public.crm_customer_history(text)', 'execute')
    and not has_function_privilege('anon', 'public.crm_customer_history(text)', 'execute')
    and not has_function_privilege('service_role', 'public.crm_customer_history(text)', 'execute')) as history_auth_only,
  (has_function_privilege('authenticated', 'public.crm_followup_freshness()', 'execute')
    and not has_function_privilege('anon', 'public.crm_followup_freshness()', 'execute')
    and not has_function_privilege('service_role', 'public.crm_followup_freshness()', 'execute')) as freshness_auth_only,
  (
    has_function_privilege('authenticated', 'vessels.crm_org_key(text)', 'execute')
    and not has_function_privilege('anon', 'vessels.crm_org_key(text)', 'execute')
    and not has_function_privilege('service_role', 'vessels.crm_org_key(text)', 'execute')
    and has_function_privilege('authenticated', 'vessels.crm_chicago_today()', 'execute')
    and not has_function_privilege('anon', 'vessels.crm_chicago_today()', 'execute')
    and not has_function_privilege('service_role', 'vessels.crm_chicago_today()', 'execute')
    and has_function_privilege('authenticated', 'vessels.crm_staff_ok()', 'execute')
    and not has_function_privilege('anon', 'vessels.crm_staff_ok()', 'execute')
    and not has_function_privilege('service_role', 'vessels.crm_staff_ok()', 'execute')
    and has_function_privilege('authenticated', 'vessels.crm_kept_customer(uuid)', 'execute')
    and not has_function_privilege('anon', 'vessels.crm_kept_customer(uuid)', 'execute')
    and not has_function_privilege('service_role', 'vessels.crm_kept_customer(uuid)', 'execute')
    and has_function_privilege('authenticated', 'vessels.crm_kept_vessel(uuid)', 'execute')
    and not has_function_privilege('anon', 'vessels.crm_kept_vessel(uuid)', 'execute')
    and not has_function_privilege('service_role', 'vessels.crm_kept_vessel(uuid)', 'execute')
  ) as helper_auth_only,
  (select count(*) from information_schema.tables
    where table_schema in ('public', 'vessels', 'archive')
      and table_name like 'crm_%') as new_crm_tables,
  (select count(*) from pg_indexes
    where schemaname in ('public', 'vessels', 'archive')
      and indexname like 'crm_%') as new_crm_indexes;
