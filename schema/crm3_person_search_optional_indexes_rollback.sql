-- Rollback for the optional C3 archive contact indexes. Safe to re-run.

begin;

drop index if exists archive.crm3_sys_quotes_contact_trgm;
drop index if exists archive.crm3_sol_quotes_contact_trgm;

commit;

select count(*) as remaining_optional_indexes
from pg_catalog.pg_indexes
where schemaname = 'archive'
  and indexname in ('crm3_sys_quotes_contact_trgm', 'crm3_sol_quotes_contact_trgm');
