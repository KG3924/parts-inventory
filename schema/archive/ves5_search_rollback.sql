-- =============================================================================
-- VESSELS V5 rollback - removes public.vessel_search RPC.
-- Safe to re-run. Does not touch any V1-V4 tables or data.
-- =============================================================================

begin;

drop function if exists public.vessel_search(text, integer);

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 0 rows.
select p.proname
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'vessel_search';
