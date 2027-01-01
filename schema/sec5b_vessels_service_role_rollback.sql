-- SEC5b rollback: re-grant service_role EXECUTE on the same 22 vessels functions.
-- Each had {postgres=X/postgres,service_role=X/postgres}; appending service_role restores that order.
-- Safe to run more than once. Skips any function or role that does not exist.

begin;

do $$
declare
  v_sig text;
begin
  if exists (select 1 from pg_catalog.pg_roles where rolname = 'service_role') then
    foreach v_sig in array array[
    'vessels.contact_text_has_phone(text)',
    'vessels.ves10_capture_delta()',
    'vessels.ves10_clear_staging()',
    'vessels.ves10_get_report(uuid, integer)',
    'vessels.ves10_protect_staff_search_term()',
    'vessels.ves10_rollback_refresh(uuid)',
    'vessels.ves10_run_refresh(uuid, jsonb)',
    'vessels.ves10_state_checksum()',
    'vessels.ves10_truncate_staging()',
    'vessels.ves10_validate_refresh(uuid, jsonb)',
    'vessels.ves10b_flag_missing_documents(uuid)',
    'vessels.ves10b_try_refresh_lock()',
    'vessels.ves2_norm_alias(text)',
    'vessels.ves2_norm_org(text)',
    'vessels.ves2_norm_part(text)',
    'vessels.ves2_validate_batch(uuid, jsonb)',
    'vessels.ves3_norm_ref(text, text)',
    'vessels.ves3_recompute_nsn_conflicts()',
    'vessels.ves3_ref_base(text, text)',
    'vessels.ves3_validate_ref_batch(uuid, jsonb)',
    'vessels.ves4_part_variants(text)',
    'vessels.ves4_validate_batch(uuid, jsonb)'
    ] loop
      if pg_catalog.to_regprocedure(v_sig) is not null then
        execute pg_catalog.format('grant execute on function %s to service_role', pg_catalog.to_regprocedure(v_sig)::text);
      end if;
    end loop;
  end if;
end $$;

commit;
