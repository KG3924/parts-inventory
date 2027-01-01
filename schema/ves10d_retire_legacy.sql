-- =============================================================================
-- VESSELS V10d - retire the legacy V2/V3/V4 apply, rollback and extract functions
--
-- Add-only. Drops nothing and changes no function body.
-- Revokes EXECUTE on the legacy functions below from every role except the
-- function owner, including service_role by name, so they cannot be called by
-- accident. The owner keeps EXECUTE, so vessels.ves10_run_refresh (SECURITY
-- INVOKER, run by the owner / postgres through psql) still calls
-- ves2_apply_batch, ves3_apply_ref_batch and ves4_apply_batch internally.
--
-- The exact privileges before this migration are saved in
-- vessels.ves10d_saved_grant so schema/ves10d_retire_legacy_rollback.sql can
-- restore them exactly.
--
-- Requires V10b (schema/ves10b_labels.sql).
-- Kyle runs this himself, as-is, after QA passes and he approves. A bot runs
-- nothing on live without Kyle's own direct approval.
-- =============================================================================

begin;

set local lock_timeout = '10s';

do $pre$
begin
  if to_regprocedure('vessels.ves10b_try_refresh_lock()') is null then
    raise exception 'ves10d requires V10b (schema/ves10b_labels.sql) to be installed first';
  end if;
end $pre$;

create table if not exists vessels.ves10d_saved_grant (
  function_sig text not null,
  grantor text not null,
  grantee text not null,
  privilege_type text not null,
  is_grantable boolean not null,
  primary key (function_sig, grantor, grantee, privilege_type)
);
alter table vessels.ves10d_saved_grant enable row level security;
revoke all on table vessels.ves10d_saved_grant from public, anon, authenticated, service_role;

do $retire$
declare
  f text;
  fn oid;
  owner_oid oid;
  g record;
  legacy text[] := array[
    'vessels.ves2_apply_batch(uuid,jsonb)',
    'vessels.ves2_rollback_batch(uuid)',
    'vessels.ves3_apply_ref_batch(uuid,jsonb)',
    'vessels.ves3_rollback_batch(uuid)',
    'vessels.ves3_extract_from_archive(uuid)',
    'vessels.ves4_apply_batch(uuid,jsonb)',
    'vessels.ves4_rollback_batch(uuid)'
  ];
begin
  foreach f in array legacy loop
    fn := to_regprocedure(f);
    if fn is null then
      raise exception 'ves10d: legacy function % is missing', f;
    end if;
    select p.proowner into owner_oid from pg_catalog.pg_proc p where p.oid = fn;

    -- Save the exact ACL once. A re-run must not overwrite the original.
    if pg_catalog.obj_description('vessels.ves10d_saved_grant'::regclass, 'pg_class') is null then
      insert into vessels.ves10d_saved_grant (function_sig, grantor, grantee, privilege_type, is_grantable)
      select f,
             pg_catalog.pg_get_userbyid(a.grantor),
             case when a.grantee = 0 then 'PUBLIC' else pg_catalog.pg_get_userbyid(a.grantee) end,
             a.privilege_type,
             a.is_grantable
      from pg_catalog.pg_proc p
      cross join lateral pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
      where p.oid = fn;
      -- proacl null means the default ACL (owner + PUBLIC execute); record that.
      insert into vessels.ves10d_saved_grant (function_sig, grantor, grantee, privilege_type, is_grantable)
      select f, pg_catalog.pg_get_userbyid(p.proowner), 'PUBLIC', 'EXECUTE', false
      from pg_catalog.pg_proc p
      where p.oid = fn and p.proacl is null
      on conflict do nothing;
    end if;

    -- Revoke from PUBLIC and from every grantee except the owner.
    execute pg_catalog.format('revoke execute on function %s from public, anon, authenticated, service_role', fn::regprocedure);
    for g in
      select distinct case when a.grantee = 0 then 'PUBLIC' else quote_ident(pg_catalog.pg_get_userbyid(a.grantee)) end as who,
             a.grantee
      from pg_catalog.pg_proc p
      cross join lateral pg_catalog.aclexplode(p.proacl) a
      where p.oid = fn and a.grantee <> owner_oid
    loop
      execute pg_catalog.format('revoke execute on function %s from %s', fn::regprocedure, g.who);
    end loop;
  end loop;

  comment on table vessels.ves10d_saved_grant is
    'V10d: EXECUTE privileges on the legacy V2/V3/V4 apply, rollback and extract functions before retirement, restored by schema/ves10d_retire_legacy_rollback.sql.';
end $retire$;

commit;

-- After-check (read-only). Expect one row, all true, with legacy_functions = 7.
select
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'vessels'
      and p.oid in (
        to_regprocedure('vessels.ves2_apply_batch(uuid,jsonb)'),
        to_regprocedure('vessels.ves2_rollback_batch(uuid)'),
        to_regprocedure('vessels.ves3_apply_ref_batch(uuid,jsonb)'),
        to_regprocedure('vessels.ves3_rollback_batch(uuid)'),
        to_regprocedure('vessels.ves3_extract_from_archive(uuid)'),
        to_regprocedure('vessels.ves4_apply_batch(uuid,jsonb)'),
        to_regprocedure('vessels.ves4_rollback_batch(uuid)'))) as legacy_functions,
  (select bool_and(not has_function_privilege('service_role', f, 'execute'))
     from unnest(array[
        'vessels.ves2_apply_batch(uuid,jsonb)','vessels.ves2_rollback_batch(uuid)',
        'vessels.ves3_apply_ref_batch(uuid,jsonb)','vessels.ves3_rollback_batch(uuid)',
        'vessels.ves3_extract_from_archive(uuid)',
        'vessels.ves4_apply_batch(uuid,jsonb)','vessels.ves4_rollback_batch(uuid)']) f) as service_role_revoked,
  (select bool_and(not has_function_privilege('anon', f, 'execute') and not has_function_privilege('authenticated', f, 'execute'))
     from unnest(array[
        'vessels.ves2_apply_batch(uuid,jsonb)','vessels.ves2_rollback_batch(uuid)',
        'vessels.ves3_apply_ref_batch(uuid,jsonb)','vessels.ves3_rollback_batch(uuid)',
        'vessels.ves3_extract_from_archive(uuid)',
        'vessels.ves4_apply_batch(uuid,jsonb)','vessels.ves4_rollback_batch(uuid)']) f) as anon_authenticated_revoked,
  (select bool_and(not exists (
      select 1 from pg_catalog.pg_proc p
      cross join lateral pg_catalog.aclexplode(p.proacl) a
      where p.oid = to_regprocedure(f) and a.grantee <> p.proowner))
     from unnest(array[
        'vessels.ves2_apply_batch(uuid,jsonb)','vessels.ves2_rollback_batch(uuid)',
        'vessels.ves3_apply_ref_batch(uuid,jsonb)','vessels.ves3_rollback_batch(uuid)',
        'vessels.ves3_extract_from_archive(uuid)',
        'vessels.ves4_apply_batch(uuid,jsonb)','vessels.ves4_rollback_batch(uuid)']) f) as only_owner_can_execute,
  (select bool_and(has_function_privilege(pg_catalog.pg_get_userbyid(p.proowner), p.oid, 'execute'))
     from pg_proc p where p.oid in (
        to_regprocedure('vessels.ves2_apply_batch(uuid,jsonb)'),
        to_regprocedure('vessels.ves2_rollback_batch(uuid)'),
        to_regprocedure('vessels.ves3_apply_ref_batch(uuid,jsonb)'),
        to_regprocedure('vessels.ves3_rollback_batch(uuid)'),
        to_regprocedure('vessels.ves3_extract_from_archive(uuid)'),
        to_regprocedure('vessels.ves4_apply_batch(uuid,jsonb)'),
        to_regprocedure('vessels.ves4_rollback_batch(uuid)'))) as owner_can_execute,
  (to_regclass('vessels.ves10d_saved_grant') is not null) as saved_grants_kept,
  (to_regprocedure('vessels.ves10_run_refresh(uuid,jsonb)') is not null
     and to_regprocedure('vessels.ves10_rollback_refresh(uuid)') is not null) as refresh_present;

notify pgrst, 'reload schema';
