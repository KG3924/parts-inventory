-- VESSELS V10e - Drop 11 unused indexes identified by QA.
-- Does not require V10c or V10d. Planned run order: V10c, V10d, then V10e.
-- Rollback: schema/ves10e_drop_unused_indexes_rollback.sql

begin;
set local lock_timeout = '10s';
drop index if exists vessels.equipment_part_trgm, vessels.search_term_trgm_idx, vessels.vessel_ref_norm_trgm, vessels.vessel_org_trgm, vessels.part_index_part_prefix_idx, vessels.vessel_name_trgm, vessels.equipment_part_key_idx, vessels.equipment_part_key_prefix_idx, vessels.search_term_lower_prefix_idx, vessels.search_term_vessel_idx, vessels.org_alias_norm_trgm_idx;
commit;

-- Read-only after-check. Expect: dropped_left = 0, kept_ok = 4
select
 (select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='vessels' and c.relname in ('equipment_part_trgm','search_term_trgm_idx','vessel_ref_norm_trgm','vessel_org_trgm','part_index_part_prefix_idx','vessel_name_trgm','equipment_part_key_idx','equipment_part_key_prefix_idx','search_term_lower_prefix_idx','search_term_vessel_idx','org_alias_norm_trgm_idx')) as dropped_left,
 (select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='vessels' and c.relname in ('part_index_variant_trgm_idx','vessel_alias_trgm','vessel_alias_extra_norm_trgm_idx','search_term_tsv_idx')) as kept_ok,
 pg_size_pretty(pg_database_size(current_database())) as db_size;
