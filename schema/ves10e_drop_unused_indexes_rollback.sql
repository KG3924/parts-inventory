-- VESSELS V10e rollback - Recreate the 11 indexes with their original definitions.

begin;
create index if not exists equipment_part_trgm on vessels.equipment using gin (part_key extensions.gin_trgm_ops);
create index if not exists search_term_trgm_idx on vessels.search_term using gin (term_text extensions.gin_trgm_ops);
create index if not exists vessel_ref_norm_trgm on vessels.vessel_ref using gin (ref_norm extensions.gin_trgm_ops);
create index if not exists vessel_org_trgm on vessels.vessel_org using gin (org_norm extensions.gin_trgm_ops);
create index if not exists part_index_part_prefix_idx on vessels.part_index (part_key text_pattern_ops);
create index if not exists vessel_name_trgm on vessels.vessel using gin (name extensions.gin_trgm_ops);
create index if not exists equipment_part_key_idx on vessels.equipment (part_key);
create index if not exists equipment_part_key_prefix_idx on vessels.equipment (part_key text_pattern_ops);
create index if not exists search_term_lower_prefix_idx on vessels.search_term (lower(term_text) text_pattern_ops);
create index if not exists search_term_vessel_idx on vessels.search_term (vessel_id);
create index if not exists org_alias_norm_trgm_idx on vessels.org_alias using gin (org_norm extensions.gin_trgm_ops);
commit;
