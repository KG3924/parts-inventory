-- Read-only after-check for schema/sec5_grant_hygiene.sql.
-- Returns one row. Expected after install:
--   seq_anon_auth_grants          = 0
--   authenticated_truncate_tables = 0
--   revoked_still_service_role    = 0
--   kept_service_role_ok          = 27
--   trigger_authenticated_exec    = 0
--   sec4_functions_present        = 8
--   sec4_authenticated_exec       = 8
--   sec4_anon_or_public_exec      = 0
--   default_acls_unchanged        = true
--
-- sec4_service_role_exec is informational: 8 if sec4 has not run, 0 if it has.
-- sec5 does not change those 8 functions.
-- default_acls_unchanged is true only while the six live default ACLs are unchanged.
-- unexpected_service_role_functions counts functions in public, vessels and archive
-- that service_role can execute and that are not one of the 27 kept functions or
-- one of the 8 sec4 functions. It is 0 after sec5, before or after sec4. A new
-- function that picks up service_role from the unchanged defaults makes it > 0.

with seq as (
  select count(*) as n
  from pg_class c
  cross join lateral aclexplode(coalesce(c.relacl, acldefault('S', c.relowner))) a
  where c.oid = to_regclass('public.invoice_stock_takes_id_seq')
    and a.grantee in (select oid from pg_roles where rolname in ('anon', 'authenticated'))
),
trunc as (
  select count(distinct c.oid) as n
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  cross join lateral aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
  where n.nspname = 'public'
    and c.relkind in ('r', 'p', 'v', 'm')
    and a.privilege_type = 'TRUNCATE'
    and a.grantee = (select oid from pg_roles where rolname = 'authenticated')
),
revoked(sig) as (
  values
    ('public.customers_guard()'),
    ('public.customers_qb_systems_guard()'),
    ('public.inventory_cost_layers_log_take()'),
    ('public.inventory_guard_delete_open_quotes()'),
    ('public.inventory_guard_qty()'),
    ('public.invoice_lines_guard_approved_freeze()'),
    ('public.invoices_co1_lock()'),
    ('public.invoices_guard_approve()'),
    ('public.invoices_guard_approved_freeze()'),
    ('public.purchase_orders_po5_lock()'),
    ('public.quote_lines_guard_void_final()'),
    ('public.quote_lines_guard_wlock_approved()'),
    ('public.quotes_co1_lock()'),
    ('public.quotes_guard_void_final()'),
    ('public.shop_approve_invoice_r1(uuid)'),
    ('public.shop_invoice_sale_rules(uuid)'),
    ('public.shop_merge_customers(uuid, uuid)'),
    ('public.shop_next_doc_number_a1(text)'),
    ('public.shop_take_number(text)'),
    ('public.archive_list(text, text, text, text, date, date, integer)'),
    ('public.archive_lookups(text)'),
    ('public.archive_record(text, text, integer)'),
    ('public.shop_add_customer(text)'),
    ('public.shop_customer_key(text)'),
    ('public.shop_customer_suggest(text)'),
    ('public.shop_find_docs_by_part(text, text, date, date)'),
    ('public.shop_may_set_in_qb()'),
    ('public.shop_void_invoice(uuid, text)')),
kept(sig) as (
  values
    ('public.set_staff_password_by_name(text, text)'),
    ('public.shop_staff_email(text)'),
    ('public.web_quote_check_and_record_rate(text, text, integer, integer, integer)'),
    ('public.web_quote_record_email_result(uuid, text, text)'),
    ('public.web_quote_submit_request(uuid, jsonb, jsonb)'),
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
sec4(sig) as (
  values
    ('public.shop_approve_invoice(uuid)'),
    ('public.shop_make_quote_from_web_request(uuid, text, jsonb, jsonb)'),
    ('public.shop_next_doc_number(text)'),
    ('public.shop_save_new_quote(text, jsonb, jsonb)'),
    ('public.shop_save_po(uuid, text, jsonb, jsonb)'),
    ('public.shop_save_quote(uuid, jsonb, jsonb)'),
    ('public.shop_set_po_status(uuid, text)'),
    ('public.shop_commit_qty(uuid, text, numeric, text, text)')),
defaults(acl) as (
  values
    ('{postgres=arwdDxtm/postgres,anon=arwdDxtm/postgres,authenticated=arwdDxtm/postgres,service_role=arwdDxtm/postgres}'),
    ('{postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}'),
    ('{postgres=rwU/postgres,anon=rwU/postgres,authenticated=rwU/postgres,service_role=rwU/postgres}'),
    ('{postgres=rwU/supabase_admin,anon=rwU/supabase_admin,authenticated=rwU/supabase_admin,service_role=rwU/supabase_admin}'),
    ('{postgres=arwdDxtm/supabase_admin,anon=arwdDxtm/supabase_admin,authenticated=arwdDxtm/supabase_admin,service_role=arwdDxtm/supabase_admin}'),
    ('{postgres=X/supabase_admin,anon=X/supabase_admin,authenticated=X/supabase_admin,service_role=X/supabase_admin}'))
select
  (select n from seq) as seq_anon_auth_grants,
  (select n from trunc) as authenticated_truncate_tables,
  (select count(*) from revoked r
     where to_regprocedure(r.sig) is not null
       and has_function_privilege('service_role', to_regprocedure(r.sig), 'EXECUTE')) as revoked_still_service_role,
  (select count(*) from kept k
     where to_regprocedure(k.sig) is not null
       and has_function_privilege('service_role', to_regprocedure(k.sig), 'EXECUTE')) as kept_service_role_ok,
  (select count(*) from (values ('public.inventory_guard_qty()'), ('public.invoices_guard_approve()')) t(sig)
     where to_regprocedure(t.sig) is not null
       and has_function_privilege('authenticated', to_regprocedure(t.sig), 'EXECUTE')) as trigger_authenticated_exec,
  (select count(*) from sec4 s where to_regprocedure(s.sig) is not null) as sec4_functions_present,
  (select count(*) from sec4 s
     where to_regprocedure(s.sig) is not null
       and has_function_privilege('authenticated', to_regprocedure(s.sig), 'EXECUTE')) as sec4_authenticated_exec,
  (select count(*) from sec4 s
     where to_regprocedure(s.sig) is not null
       and (has_function_privilege('anon', to_regprocedure(s.sig), 'EXECUTE')
         or has_function_privilege('public', to_regprocedure(s.sig), 'EXECUTE'))) as sec4_anon_or_public_exec,
  (select count(*) from sec4 s
     where to_regprocedure(s.sig) is not null
       and has_function_privilege('service_role', to_regprocedure(s.sig), 'EXECUTE')) as sec4_service_role_exec,
  (
    (select count(*) from pg_default_acl d
       left join pg_namespace n on n.oid = d.defaclnamespace
      where n.nspname = 'public'
        and pg_get_userbyid(d.defaclrole) in ('postgres', 'supabase_admin')
        and d.defaclobjtype in ('r', 'S', 'f')) = 6
    and not exists (
      select 1 from pg_default_acl d
      left join pg_namespace n on n.oid = d.defaclnamespace
      where n.nspname = 'public'
        and pg_get_userbyid(d.defaclrole) in ('postgres', 'supabase_admin')
        and d.defaclobjtype in ('r', 'S', 'f')
        and d.defaclacl::text not in (select acl from defaults)
    )
  ) as default_acls_unchanged,
  (select count(*)
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('public', 'vessels', 'archive')
      and p.prokind in ('f', 'p')
      and has_function_privilege('service_role', p.oid, 'EXECUTE')
      and p.oid not in (select to_regprocedure(k.sig) from kept k where to_regprocedure(k.sig) is not null)
      and p.oid not in (select to_regprocedure(s4.sig) from sec4 s4 where to_regprocedure(s4.sig) is not null)
  ) as unexpected_service_role_functions;
