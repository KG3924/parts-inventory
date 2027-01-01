-- Read-only after-check for schema/sec5b_vessels_service_role.sql.
-- Returns one row. On a database where sec4 and sec5 are both applied:
--   before sec5b: 22|22|0|22|0|5
--   after sec5b:  22|0|0|22|0|5
--
--   sec5b_functions_present        = 22
--   sec5b_service_role_exec        = 22 before, 0 after
--   sec5b_anon_or_auth_exec        = 0   (anon, authenticated or PUBLIC)
--   sec5b_postgres_exec            = 22  (postgres owns and can execute all 22)
--   other_vessels_service_role     = 0   (any other vessels function service_role can execute)
--   edge_functions_service_role    = 5   (Edge Function RPCs keep service_role)

with target(sig) as (
  values
    ('vessels.contact_text_has_phone(text)'),
    ('vessels.ves10_capture_delta()'),
    ('vessels.ves10_clear_staging()'),
    ('vessels.ves10_get_report(uuid, integer)'),
    ('vessels.ves10_protect_staff_search_term()'),
    ('vessels.ves10_rollback_refresh(uuid)'),
    ('vessels.ves10_run_refresh(uuid, jsonb)'),
    ('vessels.ves10_state_checksum()'),
    ('vessels.ves10_truncate_staging()'),
    ('vessels.ves10_validate_refresh(uuid, jsonb)'),
    ('vessels.ves10b_flag_missing_documents(uuid)'),
    ('vessels.ves10b_try_refresh_lock()'),
    ('vessels.ves2_norm_alias(text)'),
    ('vessels.ves2_norm_org(text)'),
    ('vessels.ves2_norm_part(text)'),
    ('vessels.ves2_validate_batch(uuid, jsonb)'),
    ('vessels.ves3_norm_ref(text, text)'),
    ('vessels.ves3_recompute_nsn_conflicts()'),
    ('vessels.ves3_ref_base(text, text)'),
    ('vessels.ves3_validate_ref_batch(uuid, jsonb)'),
    ('vessels.ves4_part_variants(text)'),
    ('vessels.ves4_validate_batch(uuid, jsonb)')),
present as (
  select p.oid, p.proacl, p.proowner
  from target t
  join pg_catalog.pg_proc p on p.oid = pg_catalog.to_regprocedure(t.sig)
),
edge(sig) as (
  values
    ('public.set_staff_password_by_name(text, text)'),
    ('public.shop_staff_email(text)'),
    ('public.web_quote_check_and_record_rate(text, text, integer, integer, integer)'),
    ('public.web_quote_record_email_result(uuid, text, text)'),
    ('public.web_quote_submit_request(uuid, jsonb, jsonb)'))
select
  (select count(*) from present) as sec5b_functions_present,
  (select count(*) from present p join pg_catalog.pg_roles r on r.rolname = 'service_role'
     where pg_catalog.has_function_privilege(r.oid, p.oid, 'EXECUTE')) as sec5b_service_role_exec,
  (select count(distinct p.oid)
     from present p
     cross join lateral pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
    where a.privilege_type = 'EXECUTE'
      and (a.grantee = 0 or a.grantee in (select oid from pg_catalog.pg_roles where rolname in ('anon','authenticated')))
  ) as sec5b_anon_or_auth_exec,
  (select count(*) from present p join pg_catalog.pg_roles r on r.rolname = 'postgres'
     where p.proowner = r.oid and pg_catalog.has_function_privilege(r.oid, p.oid, 'EXECUTE')) as sec5b_postgres_exec,
  (select count(*)
     from pg_catalog.pg_proc p
     join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     join pg_catalog.pg_roles r on r.rolname = 'service_role'
    where n.nspname = 'vessels'
      and p.prokind in ('f','p')
      and pg_catalog.has_function_privilege(r.oid, p.oid, 'EXECUTE')
      and p.oid not in (select oid from present)) as other_vessels_service_role,
  (select count(*)
     from edge e
     join pg_catalog.pg_proc p on p.oid = pg_catalog.to_regprocedure(e.sig)
     join pg_catalog.pg_roles r on r.rolname = 'service_role'
    where pg_catalog.has_function_privilege(r.oid, p.oid, 'EXECUTE')) as edge_functions_service_role;
