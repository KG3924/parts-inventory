-- =============================================================================
-- CRM C1 rollback - drops the follow-up report functions only.
-- Does not drop tables, indexes, or any Vessels / archive / shop object.
-- Safe to re-run.
-- =============================================================================

begin;

drop function if exists public.crm_followup_report(text, text, text, text, integer, integer);
drop function if exists public.crm_customer_history(text);
drop function if exists public.crm_followup_freshness();
drop function if exists vessels.crm_kept_vessel(uuid);
drop function if exists vessels.crm_kept_customer(uuid);
drop function if exists vessels.crm_staff_ok();
drop function if exists vessels.crm_chicago_today();
drop function if exists vessels.crm_org_key(text);

notify pgrst, 'reload schema';

commit;

-- Read-only rollback check. Expect every value to be null.
select
  to_regprocedure('public.crm_followup_report(text,text,text,text,integer,integer)') as report_fn,
  to_regprocedure('public.crm_customer_history(text)') as history_fn,
  to_regprocedure('public.crm_followup_freshness()') as freshness_fn,
  to_regprocedure('vessels.crm_org_key(text)') as org_key_fn;
