-- =============================================================================
-- CRM C3 rollback - removes Find by person SQL.
-- Safe to re-run. Does not touch Vessels, archive, or customer rows.
-- =============================================================================

begin;

drop function if exists public.crm_person_search(text, integer);
drop function if exists vessels.crm_kept_customer_id(uuid);
drop function if exists vessels.crm_kept_vessel_id(uuid);
drop function if exists vessels.crm_person_match_kind(text, text);
drop function if exists vessels.crm_person_company_part(text);
drop function if exists vessels.crm_person_name_part(text);
drop function if exists vessels.crm_person_norm(text);

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 0 rows.
select p.proname
from pg_catalog.pg_proc p
join pg_catalog.pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'crm_person_search';
