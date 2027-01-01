-- OPTIONAL. Do not run unless Find by person timing on archive quote contacts
-- is too slow. Creates two trigram indexes. No new tables.
-- Size estimate: archive quote tables are about 25k rows; each index is well
-- under 1 MB, both together under 2 MB.
-- Rollback: schema/crm3_person_search_optional_indexes_rollback.sql

begin;

create index if not exists crm3_sys_quotes_contact_trgm
  on archive.sys_quotes
  using gin (vessels.crm_person_norm(contact) extensions.gin_trgm_ops);

create index if not exists crm3_sol_quotes_contact_trgm
  on archive.sol_quotes
  using gin (vessels.crm_person_norm(contact) extensions.gin_trgm_ops);

commit;

-- Read-only after-check. Expect 2 rows.
select schemaname, indexname
from pg_catalog.pg_indexes
where schemaname = 'archive'
  and indexname in ('crm3_sys_quotes_contact_trgm', 'crm3_sol_quotes_contact_trgm')
order by indexname;
