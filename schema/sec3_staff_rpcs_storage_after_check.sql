-- Read-only after-check for schema/sec3_staff_rpcs_storage.sql and schema/sec4_revoke_service_role_rpcs.sql.
-- Supabase grants service_role EXECUTE on new public functions by default, and sec3 did not revoke it.
--   After sec3, before sec4 (and after sec4 rollback): 8|8|0|4|4|0|t|t
--   After sec4:                                      8|8|8|4|4|0|t|t
-- Returns one row. Expected after sec3 and sec4:
--   sec3_functions_with_staff_check = 8
--   sec3_functions_definer_pinned   = 8
--   sec3_functions_auth_only        = 8
--   photo_policies_staff_only       = 4
--   photo_policies_total            = 4
--   anon_photo_policies             = 0
--   part_photos_private             = true
--   is_staff_invoker                = true

with f(sig) as (
  values
    ('public.shop_approve_invoice(uuid)'),
    ('public.shop_make_quote_from_web_request(uuid,text,jsonb,jsonb)'),
    ('public.shop_next_doc_number(text)'),
    ('public.shop_save_new_quote(text,jsonb,jsonb)'),
    ('public.shop_save_po(uuid,text,jsonb,jsonb)'),
    ('public.shop_save_quote(uuid,jsonb,jsonb)'),
    ('public.shop_set_po_status(uuid,text)'),
    ('public.shop_commit_qty(uuid,text,numeric,text,text)')
),
p as (
  select oid, proname from pg_proc
  where oid in (select to_regprocedure(sig) from f)
)
select
  (select count(*) from p where pg_get_functiondef(oid) like '%if not public.is_staff() then%') as sec3_functions_with_staff_check,
  (select count(*) from pg_proc
     where oid in (select oid from p)
       and prosecdef
       and proconfig is not null
       and 'search_path=""' = any(proconfig)) as sec3_functions_definer_pinned,
  (select count(*) from pg_proc
     where oid in (select oid from p)
       and has_function_privilege('authenticated', oid, 'EXECUTE')
       and not has_function_privilege('anon', oid, 'EXECUTE')
       and not has_function_privilege('service_role', oid, 'EXECUTE')) as sec3_functions_auth_only,
  (select count(*) from pg_policies
     where schemaname = 'storage' and tablename = 'objects'
       and policyname like 'shop % part photos'
       and roles = array['authenticated']::name[]
       and coalesce(qual, with_check) like '%part-photos%'
       and coalesce(qual, '') || coalesce(with_check, '') like '%is_staff()%'
       and (cmd <> 'UPDATE' or (qual like '%is_staff()%' and with_check like '%is_staff()%'))) as photo_policies_staff_only,
  (select count(*) from pg_policies
     where schemaname = 'storage' and tablename = 'objects'
       and coalesce(qual, '') || coalesce(with_check, '') like '%part-photos%') as photo_policies_total,
  (select count(*) from pg_policies
     where schemaname = 'storage' and tablename = 'objects'
       and ('anon' = any(roles) or 'public' = any(roles))) as anon_photo_policies,
  coalesce((select not b.public from storage.buckets b where b.id = 'part-photos'), false) as part_photos_private,
  coalesce((select not pr.prosecdef from pg_proc pr where pr.oid = to_regprocedure('public.is_staff()')), false) as is_staff_invoker;
