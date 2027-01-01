-- VES10e local tests: drop 11 unused indexes and restore them exactly.
-- Throwaway local Postgres only. Uses ZZ fixtures only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

create temp table zz_idx_names(name text primary key);
insert into zz_idx_names values
('equipment_part_trgm'),
('search_term_trgm_idx'),
('vessel_ref_norm_trgm'),
('vessel_org_trgm'),
('part_index_part_prefix_idx'),
('vessel_name_trgm'),
('equipment_part_key_idx'),
('equipment_part_key_prefix_idx'),
('search_term_lower_prefix_idx'),
('search_term_vessel_idx'),
('org_alias_norm_trgm_idx');

create or replace function pg_temp.zz_indexes() returns jsonb language sql as $$
 select coalesce(jsonb_object_agg(c.relname,
   jsonb_build_object('def',pg_get_indexdef(c.oid),'owner',pg_get_userbyid(c.relowner),
                      'valid',i.indisvalid,'ready',i.indisready)), '{}'::jsonb)
 from pg_index i join pg_class c on c.oid=i.indexrelid
 join pg_class t on t.oid=i.indrelid
 where t.relnamespace='vessels'::regnamespace
$$;

do $$
declare present text;
begin
 select string_agg(name, ', ' order by name) into present
 from zz_idx_names where to_regclass('vessels.' || name) is not null;
 if present is not null then raise exception 'FAIL fresh rebuild created dropped indexes: %', present; end if;
 if (select count(*) from pg_class where relnamespace='vessels'::regnamespace and relkind='i'
       and relname in ('part_index_variant_trgm_idx','vessel_alias_trgm','vessel_alias_extra_norm_trgm_idx','search_term_tsv_idx')) <> 4 then
   raise exception 'FAIL fresh rebuild is missing a kept index';
 end if;
 raise notice 'PASS Test 1: fresh rebuild omits all 11 dropped indexes and keeps the 4 selected indexes';
end $$;

-- Recreate the previous state with the original 11 indexes, plus ZZ data.
\i schema/ves10e_drop_unused_indexes_rollback.sql

insert into vessels.vessel (vessel_key, name, level) values ('ZZ-IDX-01', 'ZZ Index Vessel', 'vessel');

create temp table zz_idx_before as select pg_temp.zz_indexes() as defs;

do $$
begin
 if (select count(*) from zz_idx_names where to_regclass('vessels.' || name) is not null) <> 11 then
   raise exception 'FAIL could not set up the original 11 indexes';
 end if;
end $$;

\i schema/ves10e_drop_unused_indexes.sql
\i schema/ves10e_drop_unused_indexes.sql

do $$
declare
 b jsonb := (select defs from zz_idx_before);
 a jsonb := pg_temp.zz_indexes();
 expected jsonb;
begin
 select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into expected
 from jsonb_each(b) where key not in (select name from zz_idx_names);
 if a is distinct from expected then
   raise exception 'FAIL V10e did not drop exactly the 11 listed indexes';
 end if;
 if (select count(*) from pg_class where relnamespace='vessels'::regnamespace and relkind='i'
       and relname in ('part_index_variant_trgm_idx','vessel_alias_trgm','vessel_alias_extra_norm_trgm_idx','search_term_tsv_idx')) <> 4 then
   raise exception 'FAIL V10e removed a kept index';
 end if;
 if not exists (select 1 from vessels.vessel where vessel_key='ZZ-IDX-01' and name='ZZ Index Vessel') then
   raise exception 'FAIL V10e changed ZZ data';
 end if;
 raise notice 'PASS Test 2: V10e drops exactly 11 indexes, is repeatable, and preserves other indexes and data';
end $$;

\i schema/ves10e_drop_unused_indexes_rollback.sql
\i schema/ves10e_drop_unused_indexes_rollback.sql

do $$
begin
 if pg_temp.zz_indexes() is distinct from (select defs from zz_idx_before) then
   raise exception 'FAIL rollback did not recreate every index identically';
 end if;
 if not exists (select 1 from vessels.vessel where vessel_key='ZZ-IDX-01' and name='ZZ Index Vessel') then
   raise exception 'FAIL rollback changed ZZ data';
 end if;
 raise notice 'PASS Test 3: rollback recreates all 11 indexes with identical pg_get_indexdef definitions';
end $$;

\i schema/ves10e_drop_unused_indexes.sql

do $$
begin
 if exists (select 1 from zz_idx_names where to_regclass('vessels.' || name) is not null) then
   raise exception 'FAIL V10e reapply left dropped indexes';
 end if;
 raise notice 'PASS Test 4: V10e can be reapplied after rollback';
end $$;

delete from vessels.vessel where vessel_key='ZZ-IDX-01';
drop table zz_idx_before;
drop table zz_idx_names;
