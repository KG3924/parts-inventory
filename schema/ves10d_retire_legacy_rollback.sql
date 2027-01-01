-- =============================================================================
-- VESSELS V10d rollback - restore the exact legacy function privileges
--
-- Restores the EXECUTE grants saved by schema/ves10d_retire_legacy.sql on the
-- legacy V2/V3/V4 apply, rollback and extract functions, including the
-- service_role grants, then drops vessels.ves10d_saved_grant.
-- Safe to re-run: if the saved table is already gone, nothing changes.
--
-- Kyle runs this himself only with his own direct approval. A bot runs nothing
-- on live without Kyle's own direct approval.
-- =============================================================================

begin;

set local lock_timeout = '10s';

do $restore$
declare
  f text;
  fn oid;
  g record;
  r text;
begin
  if to_regclass('vessels.ves10d_saved_grant') is null then
    raise notice 'ves10d rollback: vessels.ves10d_saved_grant is absent; nothing to restore';
    return;
  end if;

  for f in select distinct function_sig from vessels.ves10d_saved_grant loop
    fn := to_regprocedure(f);
    if fn is null then
      raise exception 'ves10d rollback: function % is missing', f;
    end if;

    -- Remove every current non-owner grant, then replay the saved ones.
    execute pg_catalog.format('revoke execute on function %s from public, anon, authenticated, service_role', fn::regprocedure);
    for g in
      select distinct case when a.grantee = 0 then 'PUBLIC' else quote_ident(pg_catalog.pg_get_userbyid(a.grantee)) end as who
      from pg_catalog.pg_proc p
      cross join lateral pg_catalog.aclexplode(p.proacl) a
      where p.oid = fn and a.grantee <> p.proowner
    loop
      execute pg_catalog.format('revoke execute on function %s from %s', fn::regprocedure, g.who);
    end loop;
    -- Also drop the owner's own explicit entry so the replay rebuilds it exactly.
    execute pg_catalog.format('revoke execute on function %s from %I', fn::regprocedure,
      pg_catalog.pg_get_userbyid((select proowner from pg_catalog.pg_proc where oid = fn)));

    for g in
      select grantor, grantee, privilege_type, is_grantable
      from vessels.ves10d_saved_grant
      where function_sig = f
      order by grantor, grantee
    loop
      r := case when g.grantee = 'PUBLIC' then 'PUBLIC' else quote_ident(g.grantee) end;
      execute pg_catalog.format('grant %s on function %s to %s%s',
        g.privilege_type, fn::regprocedure, r,
        case when g.is_grantable then ' with grant option' else '' end);
    end loop;
  end loop;
end $restore$;

drop table if exists vessels.ves10d_saved_grant;

commit;

notify pgrst, 'reload schema';
