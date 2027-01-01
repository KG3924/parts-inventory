-- =============================================================================
-- VESSELS V4 - Derived aliases, normalized part index, platform map,
--              keyword index, and customer/organization aliases.
--              (Additive migration on top of V1 + V2 + V3.)
--
-- Do NOT edit schema/ves1_vessels.sql, schema/ves2_import.sql, or
-- schema/ves3_refs.sql.
-- Never re-run schema/ves1_vessels.sql after V3/V4.
--
-- Default: Kyle runs this file himself, as-is, in the Supabase SQL editor,
-- only after QA passes this PR and Kyle approves this exact step. Safe to re-run.
--
-- No records and no customer data in this file.
--
-- Rule for functions in vessels: every function added to vessels is
-- SECURITY INVOKER with a pinned search_path, REVOKE EXECUTE from PUBLIC,
-- anon, authenticated, and GRANT EXECUTE to service_role only.
--
-- Rollback of V4 schema objects: schema/archive/ves4_aliases_parts_rollback.sql
-- Rollback of one V4 batch:      select vessels.ves4_rollback_batch('<uuid>');
-- =============================================================================

begin;

-- ---------------------------------------------------------------------------
-- 1. vessels.part_index (normalized part numbers & structured variants)
-- ---------------------------------------------------------------------------
create table if not exists vessels.part_index (
  id uuid primary key default gen_random_uuid(),
  equipment_id uuid not null references vessels.equipment (id) on delete cascade,
  vessel_id uuid not null references vessels.vessel (id) on delete cascade,
  part_display text not null,
  part_key text not null,
  variant_key text not null,
  variant_kind text not null,
  description text,
  origin text not null default 'import',
  batch_id uuid references vessels.import_batch (id) on delete set null
);

alter table vessels.part_index drop constraint if exists part_index_variant_kind_known;
alter table vessels.part_index add constraint part_index_variant_kind_known
  check (variant_kind in ('full', 'no_prefix', 'base_stem', 'segment'));

alter table vessels.part_index drop constraint if exists part_index_keys_present;
alter table vessels.part_index add constraint part_index_keys_present
  check (btrim(part_key) <> '' and btrim(variant_key) <> '');

alter table vessels.part_index drop constraint if exists part_index_origin_known;
alter table vessels.part_index add constraint part_index_origin_known
  check (origin in ('import', 'staff'));

create unique index if not exists part_index_unique
  on vessels.part_index (equipment_id, variant_key, variant_kind);

create index if not exists part_index_variant_prefix_idx
  on vessels.part_index (variant_key text_pattern_ops);

create index if not exists part_index_part_prefix_idx
  on vessels.part_index (part_key text_pattern_ops);

create index if not exists part_index_variant_trgm_idx
  on vessels.part_index using gin (variant_key extensions.gin_trgm_ops);

create index if not exists part_index_vessel_idx
  on vessels.part_index (vessel_id);

create index if not exists part_index_batch_idx
  on vessels.part_index (batch_id);

-- ---------------------------------------------------------------------------
-- 2. vessels.vessel_alias_extra (derived aliases sibling table)
--    Leaves V1 vessel_alias.alias_kind untouched; search reads both tables.
-- ---------------------------------------------------------------------------
create table if not exists vessels.vessel_alias_extra (
  id uuid primary key default gen_random_uuid(),
  vessel_id uuid not null references vessels.vessel (id) on delete cascade,
  alias text not null,
  alias_norm text not null,
  source_kind text not null,
  source_key text,
  confidence text not null default 'medium',
  review_state text not null default 'approved',
  origin text not null default 'import',
  batch_id uuid references vessels.import_batch (id) on delete set null
);

alter table vessels.vessel_alias_extra drop constraint if exists vessel_alias_extra_source_known;
alter table vessels.vessel_alias_extra add constraint vessel_alias_extra_source_known
  check (source_kind in ('equipment', 'file_name', 'folder_name', 'quote_reference', 'curated'));

alter table vessels.vessel_alias_extra drop constraint if exists vessel_alias_extra_conf_known;
alter table vessels.vessel_alias_extra add constraint vessel_alias_extra_conf_known
  check (confidence in ('high', 'medium', 'low'));

alter table vessels.vessel_alias_extra drop constraint if exists vessel_alias_extra_review_known;
alter table vessels.vessel_alias_extra add constraint vessel_alias_extra_review_known
  check (review_state in ('approved', 'needs_review', 'rejected'));

alter table vessels.vessel_alias_extra drop constraint if exists vessel_alias_extra_origin_known;
alter table vessels.vessel_alias_extra add constraint vessel_alias_extra_origin_known
  check (origin in ('import', 'staff'));

alter table vessels.vessel_alias_extra drop constraint if exists vessel_alias_extra_present;
alter table vessels.vessel_alias_extra add constraint vessel_alias_extra_present
  check (btrim(alias) <> '' and btrim(alias_norm) <> '');

create unique index if not exists vessel_alias_extra_unique
  on vessels.vessel_alias_extra (vessel_id, alias_norm, source_kind);

create index if not exists vessel_alias_extra_norm_prefix_idx
  on vessels.vessel_alias_extra (alias_norm text_pattern_ops);

create index if not exists vessel_alias_extra_norm_trgm_idx
  on vessels.vessel_alias_extra using gin (alias_norm extensions.gin_trgm_ops);

create index if not exists vessel_alias_extra_vessel_idx
  on vessels.vessel_alias_extra (vessel_id);

create index if not exists vessel_alias_extra_batch_idx
  on vessels.vessel_alias_extra (batch_id);

-- ---------------------------------------------------------------------------
-- 3. vessels.platform_map (class/program -> member vessel map, zero orphans)
-- ---------------------------------------------------------------------------
create table if not exists vessels.platform_map (
  id uuid primary key default gen_random_uuid(),
  platform_code text not null,
  platform_id uuid not null references vessels.vessel (id) on delete cascade,
  vessel_id uuid not null references vessels.vessel (id) on delete cascade,
  relation text not null,
  confidence text not null default 'high',
  source_key text,
  origin text not null default 'import',
  batch_id uuid references vessels.import_batch (id) on delete set null
);

alter table vessels.platform_map drop constraint if exists platform_map_no_self;
alter table vessels.platform_map add constraint platform_map_no_self
  check (platform_id <> vessel_id);

alter table vessels.platform_map drop constraint if exists platform_map_code_present;
alter table vessels.platform_map add constraint platform_map_code_present
  check (btrim(platform_code) <> '' and platform_code = upper(btrim(platform_code)));

alter table vessels.platform_map drop constraint if exists platform_map_relation_known;
alter table vessels.platform_map add constraint platform_map_relation_known
  check (relation in ('class', 'program', 'part_code', 'curated'));

alter table vessels.platform_map drop constraint if exists platform_map_conf_known;
alter table vessels.platform_map add constraint platform_map_conf_known
  check (confidence in ('high', 'medium', 'low'));

alter table vessels.platform_map drop constraint if exists platform_map_origin_known;
alter table vessels.platform_map add constraint platform_map_origin_known
  check (origin in ('import', 'staff'));

create unique index if not exists platform_map_unique
  on vessels.platform_map (platform_id, vessel_id, relation);

create index if not exists platform_map_code_idx
  on vessels.platform_map (platform_code);

create index if not exists platform_map_platform_idx
  on vessels.platform_map (platform_id);

create index if not exists platform_map_vessel_idx
  on vessels.platform_map (vessel_id);

create index if not exists platform_map_batch_idx
  on vessels.platform_map (batch_id);

-- ---------------------------------------------------------------------------
-- 4. vessels.search_term (keyword index with full-text GIN + trigram)
-- ---------------------------------------------------------------------------
create table if not exists vessels.search_term (
  id uuid primary key default gen_random_uuid(),
  vessel_id uuid not null references vessels.vessel (id) on delete cascade,
  term_kind text not null,
  term_text text not null,
  term_tsv tsvector generated always as (to_tsvector('simple', coalesce(term_text, ''))) stored,
  origin text not null default 'import',
  batch_id uuid references vessels.import_batch (id) on delete set null
);

alter table vessels.search_term drop constraint if exists search_term_kind_known;
alter table vessels.search_term add constraint search_term_kind_known
  check (term_kind in ('name', 'project', 'program', 'class', 'equipment', 'organization'));

alter table vessels.search_term drop constraint if exists search_term_text_present;
alter table vessels.search_term add constraint search_term_text_present
  check (btrim(term_text) <> '');

alter table vessels.search_term drop constraint if exists search_term_origin_known;
alter table vessels.search_term add constraint search_term_origin_known
  check (origin in ('import', 'staff'));

create unique index if not exists search_term_unique
  on vessels.search_term (vessel_id, term_kind, term_text);

create index if not exists search_term_tsv_idx
  on vessels.search_term using gin (term_tsv);

create index if not exists search_term_trgm_idx
  on vessels.search_term using gin (term_text extensions.gin_trgm_ops);

create index if not exists search_term_lower_prefix_idx
  on vessels.search_term (lower(term_text) text_pattern_ops);

create index if not exists search_term_vessel_idx
  on vessels.search_term (vessel_id);

create index if not exists search_term_batch_idx
  on vessels.search_term (batch_id);

-- ---------------------------------------------------------------------------
-- 5. vessels.org_alias (confirmed customer/organization alternate names)
-- ---------------------------------------------------------------------------
create table if not exists vessels.org_alias (
  id uuid primary key default gen_random_uuid(),
  org_norm text not null,
  canonical_org text not null,
  alias text not null,
  source_kind text not null,
  origin text not null default 'import',
  batch_id uuid references vessels.import_batch (id) on delete set null
);

alter table vessels.org_alias drop constraint if exists org_alias_present;
alter table vessels.org_alias add constraint org_alias_present
  check (btrim(org_norm) <> '' and btrim(canonical_org) <> '' and btrim(alias) <> '');

alter table vessels.org_alias drop constraint if exists org_alias_source_known;
alter table vessels.org_alias add constraint org_alias_source_known
  check (source_kind in ('curated', 'vessel_org', 'customers'));

alter table vessels.org_alias drop constraint if exists org_alias_origin_known;
alter table vessels.org_alias add constraint org_alias_origin_known
  check (origin in ('import', 'staff'));

create unique index if not exists org_alias_unique
  on vessels.org_alias (org_norm, canonical_org);

create index if not exists org_alias_norm_prefix_idx
  on vessels.org_alias (org_norm text_pattern_ops);

create index if not exists org_alias_norm_trgm_idx
  on vessels.org_alias using gin (org_norm extensions.gin_trgm_ops);

create index if not exists org_alias_canonical_idx
  on vessels.org_alias (canonical_org);

create index if not exists org_alias_batch_idx
  on vessels.org_alias (batch_id);

-- ---------------------------------------------------------------------------
-- 6. V4 staging tables (locked down: no authenticated/anon grants)
-- ---------------------------------------------------------------------------
create table if not exists vessels.stg_v4_alias_extra (
  batch_id uuid not null,
  row_no integer not null,
  vessel_id text,
  alias text,
  source_kind text,
  source_key text,
  confidence text,
  review_state text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_v4_org_alias (
  batch_id uuid not null,
  row_no integer not null,
  alias text,
  canonical_org text,
  source_kind text,
  primary key (batch_id, row_no)
);

-- Deleting a failed staged batch also removes every staging row in that batch.
do $$
declare t text;
begin
  foreach t in array array['stg_v4_alias_extra', 'stg_v4_org_alias']
  loop
    if not exists (
      select 1 from pg_catalog.pg_constraint
      where conrelid = ('vessels.' || t)::regclass
        and conname = t || '_batch_id_fkey'
    ) then
      execute format(
        'alter table vessels.%I add constraint %I foreign key (batch_id) references vessels.import_batch (id) on delete cascade',
        t, t || '_batch_id_fkey'
      );
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 7. RLS and table grants (staff read-only on live tables; service_role CRUD
--    on all V4 live + staging tables and every table V4 functions touch)
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['part_index', 'vessel_alias_extra', 'platform_map', 'search_term', 'org_alias']
  loop
    execute format('alter table vessels.%I enable row level security', t);
    execute format('revoke all on vessels.%I from public, anon, authenticated', t);
    execute format('grant select on vessels.%I to authenticated', t);
    execute format('grant select, insert, update, delete on vessels.%I to service_role', t);
    execute format('drop policy if exists "staff read %1$s" on vessels.%1$I', t);
    execute format(
      'create policy "staff read %1$s" on vessels.%1$I for select to authenticated '
      'using (exists (select 1 from public.profiles p where p.id = (select auth.uid())))',
      t
    );
  end loop;

  foreach t in array array['stg_v4_alias_extra', 'stg_v4_org_alias']
  loop
    execute format('alter table vessels.%I enable row level security', t);
    execute format('revoke all on vessels.%I from public, anon, authenticated', t);
    execute format('grant select, insert, update, delete on vessels.%I to service_role', t);
  end loop;
end $$;

-- Ensure service_role has access to existing V1 tables touched by V4 functions.
grant select, insert, update, delete on vessels.import_batch to service_role;
grant select on vessels.vessel, vessels.vessel_alias, vessels.equipment, vessels.vessel_org, vessels.vessel_ref, vessels.vessel_key_redirect to service_role;

-- ---------------------------------------------------------------------------
-- 8. Part-number normalization & structured variant generator
--    Keeps meaningful differences via variant_kind:
--      'full'      : full compact alphanumeric (dashes/spaces/punct removed)
--      'no_prefix' : optional leading catalog/platform prefix stripped
--      'base_stem' : trailing configuration suffix stripped (e.g. 1279-233-001 -> 1279233)
--      'segment'   : inner/tail 2-segment stem for 3+ segment part codes
--                    (e.g. IM-FRC-1279-553-650 -> 553650, 1279553)
-- ---------------------------------------------------------------------------
create or replace function vessels.ves4_part_variants(p_raw text)
returns table(variant_key text, variant_kind text)
language plpgsql
immutable
set search_path = pg_catalog, pg_temp
as $$
declare
  v_in text := upper(btrim(coalesce(p_raw, '')));
  v_pn text[];
  v_raw text;
  v_full text;
  v_nopref_raw text;
  v_nopref text;
  v_stem_raw text;
  v_stem text;
  v_parts text[];
  v_n integer;
  v_seg text;
  v_seg_raw text;
  v_date_tail text;
  v_date_lead text;
  v_date constant text := '((19|20)[0-9]{2}[-/.](0?[1-9]|1[0-2])[-/.](0?[1-9]|[12][0-9]|3[01])|((0?[1-9]|1[0-2])[-/.](0?[1-9]|[12][0-9]|3[01])|(0?[1-9]|[12][0-9]|3[01])[-/.](0?[1-9]|1[0-2]))[-/.](19|20)[0-9]{2})';
begin
  -- Normalize Unicode dashes before locating or splitting part-number segments.
  v_in := translate(
    v_in,
    chr(8208) || chr(8209) || chr(8210) || chr(8211) || chr(8212) || chr(8213) ||
    chr(8722) || chr(65112) || chr(65187) || chr(65293),
    '----------'
  );
  if v_in = '' then
    return;
  end if;

  -- Extract explicit P/N: <code> or leading <code> before " - <description>"
  v_pn := regexp_match(v_in, '(?:^|[^A-Z0-9])P/?N\s*[:#]?\s*([A-Z0-9][A-Z0-9._/-]{2,40})');
  if v_pn is not null then
    v_raw := btrim(v_pn[1]);
  elsif position(' - ' in v_in) > 0
        and length(btrim(split_part(v_in, ' - ', 1))) between 3 and 40
        and split_part(v_in, ' - ', 1) ~ '[0-9]' then
    v_raw := btrim(split_part(v_in, ' - ', 1));
  else
    v_raw := v_in;
  end if;

  -- Calendar-shaped tokens are not part numbers.
  v_date_tail := '(^|[^A-Z0-9])' || v_date || '[^A-Z0-9]*$';
  v_date_lead := '^[^A-Z0-9]*' || v_date || '([^A-Z0-9]|$)';
  if v_in ~ ('^[^A-Z0-9]*' || v_date || '[^A-Z0-9]*$') or v_raw ~ ('^[^A-Z0-9]*' || v_date || '[^A-Z0-9]*$') then
    return;
  end if;

  v_full := regexp_replace(v_raw, '[^A-Z0-9]', '', 'g');
  if length(v_full) < 2 then
    return;
  end if;

  -- Identify optional leading prefix (IM-<PLATFORM>-, IM-, SP-, P-, PN-)
  -- SP is a prefix only before a digit or a separator, never inside a word.
  if v_raw ~ '^SP[0-9]' then
    v_nopref_raw := substr(v_raw, 3);
  else
    v_nopref_raw := regexp_replace(
      v_raw,
      '^(IM[- /]+(FRC|CVN|DDG|LPD|NSC|TAO|T-AO|TAKE|T-AKE|LCC|LCS|LHD|LHA|LSD|CG|SSN|SSBN|WMEC|WMSL|WPC|WLB|WLM|WPB|OPC|PCU)[- /]+|IM[- /]+|SP[- /]+|PN[- /]+|P[- /]+)',
      ''
    );
  end if;
  v_nopref := regexp_replace(v_nopref_raw, '[^A-Z0-9]', '', 'g');
  if v_nopref_raw ~ ('^[^A-Z0-9]*' || v_date || '[^A-Z0-9]*$') then
    return;
  end if;

  -- 1. Full normalized part key
  variant_key := v_full;
  variant_kind := 'full';
  return next;

  if length(v_nopref) >= 4 and v_nopref <> v_full then
    variant_key := v_nopref;
    variant_kind := 'no_prefix';
    return next;
  end if;

  -- 3. Base stem (strip trailing dash-separated revision/config suffix on 2+ dash codes)
  if v_nopref_raw ~ '^[A-Z0-9]+-[A-Z0-9]+-[A-Z0-9]{1,4}$' then
    v_stem_raw := regexp_replace(v_nopref_raw, '-[A-Z0-9]{1,4}$', '');
    v_stem := regexp_replace(v_stem_raw, '[^A-Z0-9]', '', 'g');
    if length(v_stem) >= 5 and v_stem <> v_full and v_stem <> v_nopref and v_stem_raw !~ ('(^|[^A-Z0-9])' || v_date || '([^A-Z0-9]|$)') then
      variant_key := v_stem;
      variant_kind := 'base_stem';
      return next;
    end if;
  elsif v_raw ~ '^[A-Z0-9]+-[A-Z0-9]+-[A-Z0-9]{1,4}$' then
    v_stem_raw := regexp_replace(v_raw, '-[A-Z0-9]{1,4}$', '');
    v_stem := regexp_replace(v_stem_raw, '[^A-Z0-9]', '', 'g');
    if length(v_stem) >= 5 and v_stem <> v_full and v_stem <> v_nopref and v_stem_raw !~ ('(^|[^A-Z0-9])' || v_date || '([^A-Z0-9]|$)') then
      variant_key := v_stem;
      variant_kind := 'base_stem';
      return next;
    end if;
  end if;

  -- 4. Meaningful 2-segment tail/inner stems for hyphenated multi-part codes
  --    (e.g. 1279-553-650 -> 553650; IM-FRC-1279-553-650 -> 553650, 1279553)
  v_parts := regexp_split_to_array(regexp_replace(v_nopref_raw, '^[^A-Z0-9]+|[^A-Z0-9]+$', '', 'g'), '[- /]+');
  v_n := coalesce(array_length(v_parts, 1), 0);
  if v_n >= 3 then
    -- Tail 2 segments (e.g. 553-650 -> 553650)
    v_seg_raw := v_parts[v_n - 2] || '-' || v_parts[v_n - 1] || '-' || v_parts[v_n];
    v_seg := regexp_replace(v_parts[v_n - 1] || v_parts[v_n], '[^A-Z0-9]', '', 'g');
    if length(v_seg) >= 6 and v_seg ~ '[0-9]' and v_seg <> v_full and v_seg <> v_nopref and v_seg is distinct from v_stem and not (v_seg_raw ~ v_date_tail or v_parts[v_n - 1] ~ ('(^|[^A-Z0-9])' || v_date || '([^A-Z0-9]|$)') or v_parts[v_n] ~ ('(^|[^A-Z0-9])' || v_date || '([^A-Z0-9]|$)')) then
      variant_key := v_seg;
      variant_kind := 'segment';
      return next;
    end if;
    -- Leading 2 segments (e.g. 1279-233 from 1279-233-105-A)
    v_seg_raw := v_parts[1] || '-' || v_parts[2] || '-' || v_parts[3];
    v_seg := regexp_replace(v_parts[1] || v_parts[2], '[^A-Z0-9]', '', 'g');
    if length(v_seg) >= 6 and v_seg ~ '[0-9]' and v_seg <> v_full and v_seg <> v_nopref and v_seg is distinct from v_stem and not (v_seg_raw ~ v_date_lead or v_parts[1] ~ ('(^|[^A-Z0-9])' || v_date || '([^A-Z0-9]|$)') or v_parts[2] ~ ('(^|[^A-Z0-9])' || v_date || '([^A-Z0-9]|$)')) then
      variant_key := v_seg;
      variant_kind := 'segment';
      return next;
    end if;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. Validate staged V4 batch (stg_v4_alias_extra + stg_v4_org_alias)
-- ---------------------------------------------------------------------------
create or replace function vessels.ves4_validate_batch(
  p_batch_id uuid,
  p_expected jsonb default null
)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_alias_total integer;
  v_alias_bad_source integer;
  v_alias_bad_conf integer;
  v_alias_bad_review integer;
  v_alias_blank integer;
  v_alias_bad_contact integer;
  v_org_total integer;
  v_org_bad_source integer;
  v_org_blank integer;
  v_org_bad_contact integer;
  v_errors text[] := array[]::text[];
  v_report jsonb;
  v_k text;
  v_want integer;
  v_got integer;
begin
  if not exists (select 1 from vessels.import_batch where id = p_batch_id) then
    raise exception 'Import batch % not found in vessels.import_batch', p_batch_id;
  end if;

  select
    count(*),
    count(*) filter (where lower(btrim(coalesce(source_kind, ''))) not in ('equipment', 'file_name', 'folder_name', 'quote_reference', 'curated')),
    count(*) filter (where coalesce(nullif(lower(btrim(confidence)), ''), 'medium') not in ('high', 'medium', 'low')),
    count(*) filter (where coalesce(nullif(lower(btrim(review_state)), ''), 'approved') not in ('approved', 'needs_review', 'rejected')),
    count(*) filter (where coalesce(btrim(vessel_id), '') = '' or coalesce(btrim(alias), '') = '' or vessels.ves2_norm_alias(alias) = ''),
    count(*) filter (where normalize(coalesce(alias, ''), NFKC) ~ '@' or vessels.contact_text_has_phone(coalesce(alias, '')))
  into v_alias_total, v_alias_bad_source, v_alias_bad_conf, v_alias_bad_review, v_alias_blank, v_alias_bad_contact
  from vessels.stg_v4_alias_extra
  where batch_id = p_batch_id;

  select
    count(*),
    count(*) filter (where lower(btrim(coalesce(source_kind, ''))) not in ('curated', 'vessel_org', 'customers')),
    count(*) filter (where coalesce(btrim(alias), '') = '' or vessels.ves2_norm_org(alias) = '' or coalesce(btrim(canonical_org), '') = '' or vessels.ves2_norm_org(canonical_org) = ''),
    count(*) filter (where normalize(coalesce(alias, ''), NFKC) ~ '@' or vessels.contact_text_has_phone(coalesce(alias, '')))
  into v_org_total, v_org_bad_source, v_org_blank, v_org_bad_contact
  from vessels.stg_v4_org_alias
  where batch_id = p_batch_id;

  if v_alias_bad_source > 0 then v_errors := array_append(v_errors, format('alias_extra invalid source_kind: %s', v_alias_bad_source)); end if;
  if v_alias_bad_conf > 0 then v_errors := array_append(v_errors, format('alias_extra invalid confidence: %s', v_alias_bad_conf)); end if;
  if v_alias_bad_review > 0 then v_errors := array_append(v_errors, format('alias_extra invalid review_state: %s', v_alias_bad_review)); end if;
  if v_alias_blank > 0 then v_errors := array_append(v_errors, format('alias_extra blank vessel_id/alias: %s', v_alias_blank)); end if;
  if v_alias_bad_contact > 0 then v_errors := array_append(v_errors, format('alias_extra email/phone text: %s', v_alias_bad_contact)); end if;
  if v_org_bad_source > 0 then v_errors := array_append(v_errors, format('org_alias invalid source_kind: %s', v_org_bad_source)); end if;
  if v_org_blank > 0 then v_errors := array_append(v_errors, format('org_alias blank alias/canonical_org: %s', v_org_blank)); end if;
  if v_org_bad_contact > 0 then v_errors := array_append(v_errors, format('org_alias email/phone text: %s', v_org_bad_contact)); end if;

  v_report := jsonb_build_object(
    'v4_alias_extra', v_alias_total,
    'v4_org_alias', v_org_total
  );

  if p_expected is not null then
    for v_k, v_want in select key, value::integer from jsonb_each_text(p_expected)
    loop
      v_got := (v_report ->> v_k)::integer;
      if v_got is distinct from v_want then
        v_errors := array_append(v_errors, format('count mismatch for %s: expected %s, got %s', v_k, v_want, v_got));
      end if;
    end loop;
  end if;

  if array_length(v_errors, 1) is not null then
    raise exception 'Vessels V4 validation failed: %', array_to_string(v_errors, '; ');
  end if;

  return v_report;
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. Apply staged V4 batch + build in-database derived indexes
--     Idempotent: re-applying changes 0 rows. Preserves staff rows.
-- ---------------------------------------------------------------------------
create or replace function vessels.ves4_apply_batch(
  p_batch_id uuid,
  p_expected jsonb default null
)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_val jsonb;
  v_alias_changed integer := 0;
  v_org_changed integer := 0;
  v_part_changed integer := 0;
  v_platform_changed integer := 0;
  v_term_changed integer := 0;
  v_summary jsonb;
begin
  v_val := vessels.ves4_validate_batch(p_batch_id, p_expected);

  -- 10a. Apply staged derived aliases -> vessels.vessel_alias_extra
  with resolved as (
    select
      coalesce(v.id, vr.vessel_id) as vessel_id,
      btrim(s.alias) as alias,
      vessels.ves2_norm_alias(s.alias) as alias_norm,
      lower(btrim(s.source_kind)) as source_kind,
      nullif(btrim(coalesce(s.source_key, '')), '') as source_key,
      coalesce(nullif(lower(btrim(coalesce(s.confidence, ''))), ''), 'medium') as confidence,
      coalesce(nullif(lower(btrim(coalesce(s.review_state, ''))), ''), 'approved') as review_state
    from vessels.stg_v4_alias_extra s
    left join vessels.vessel v on v.vessel_key = btrim(s.vessel_id)
    left join vessels.vessel_key_redirect vr on v.id is null and vr.old_key = btrim(s.vessel_id)
    where s.batch_id = p_batch_id
      and coalesce(v.id, vr.vessel_id) is not null
  ),
  dedup as (
    select distinct on (vessel_id, alias_norm, source_kind)
      vessel_id, alias, alias_norm, source_kind, source_key, confidence, review_state
    from resolved
    where alias_norm <> ''
    order by vessel_id, alias_norm, source_kind,
      case confidence when 'high' then 1 when 'medium' then 2 else 3 end,
      length(alias) desc,
      alias
  ),
  upserted as (
    insert into vessels.vessel_alias_extra (
      vessel_id, alias, alias_norm, source_kind, source_key, confidence, review_state, origin, batch_id
    )
    select vessel_id, alias, alias_norm, source_kind, source_key, confidence, review_state, 'import', p_batch_id
    from dedup
    on conflict (vessel_id, alias_norm, source_kind) do update
      set alias = excluded.alias,
          source_key = excluded.source_key,
          confidence = excluded.confidence,
          review_state = excluded.review_state,
          batch_id = p_batch_id
      where vessels.vessel_alias_extra.origin = 'import'
        and (
          vessels.vessel_alias_extra.alias,
          vessels.vessel_alias_extra.source_key,
          vessels.vessel_alias_extra.confidence,
          vessels.vessel_alias_extra.review_state
        ) is distinct from (
          excluded.alias,
          excluded.source_key,
          excluded.confidence,
          excluded.review_state
        )
    returning 1
  )
  select count(*) into v_alias_changed from upserted;

  -- 10b. Apply staged org aliases -> vessels.org_alias
  with dedup as (
    select distinct on (org_norm, canonical_org)
      vessels.ves2_norm_org(alias) as org_norm,
      vessels.ves2_norm_org(canonical_org) as canonical_org,
      btrim(alias) as alias,
      lower(btrim(source_kind)) as source_kind
    from vessels.stg_v4_org_alias
    where batch_id = p_batch_id
      and vessels.ves2_norm_org(alias) <> ''
      and vessels.ves2_norm_org(canonical_org) <> ''
    order by org_norm, canonical_org,
      case lower(btrim(source_kind)) when 'curated' then 1 when 'customers' then 2 else 3 end,
      length(btrim(alias)) desc
  ),
  upserted as (
    insert into vessels.org_alias (
      org_norm, canonical_org, alias, source_kind, origin, batch_id
    )
    select org_norm, canonical_org, alias, source_kind, 'import', p_batch_id
    from dedup
    on conflict (org_norm, canonical_org) do update
      set alias = excluded.alias,
          source_kind = excluded.source_kind,
          batch_id = p_batch_id
      where vessels.org_alias.origin = 'import'
        and (vessels.org_alias.alias, vessels.org_alias.source_kind)
            is distinct from (excluded.alias, excluded.source_kind)
    returning 1
  )
  select count(*) into v_org_changed from upserted;

  -- 10c. Build normalized part index -> vessels.part_index from vessels.equipment
  with raw_parts as (
    select
      e.id as equipment_id,
      e.vessel_id,
      btrim(e.model_or_part_no) as part_display,
      coalesce(nullif(btrim(e.part_key), ''), vessels.ves2_norm_part(e.model_or_part_no)) as part_key,
      nullif(btrim(coalesce(e.equipment_family, '') ||
        case when coalesce(btrim(e.product_family), '') <> '' then ' ' || btrim(e.product_family) else '' end), '') as description
    from vessels.equipment e
    where coalesce(btrim(e.model_or_part_no), '') <> ''
  ),
  variants as (
    select distinct on (rp.equipment_id, pv.variant_key, pv.variant_kind)
      rp.equipment_id,
      rp.vessel_id,
      rp.part_display,
      rp.part_key,
      pv.variant_key,
      pv.variant_kind,
      rp.description
    from raw_parts rp
    cross join lateral vessels.ves4_part_variants(rp.part_display) pv
    where rp.part_key <> '' and pv.variant_key <> ''
    order by rp.equipment_id, pv.variant_key, pv.variant_kind
  ),
  upserted as (
    insert into vessels.part_index (
      equipment_id, vessel_id, part_display, part_key, variant_key, variant_kind, description, origin, batch_id
    )
    select equipment_id, vessel_id, part_display, part_key, variant_key, variant_kind, description, 'import', p_batch_id
    from variants
    on conflict (equipment_id, variant_key, variant_kind) do update
      set part_display = excluded.part_display,
          part_key = excluded.part_key,
          description = excluded.description,
          batch_id = p_batch_id
      where vessels.part_index.origin = 'import'
        and (
          vessels.part_index.part_display,
          vessels.part_index.part_key,
          vessels.part_index.description
        ) is distinct from (
          excluded.part_display,
          excluded.part_key,
          excluded.description
        )
    returning 1
  )
  select count(*) into v_part_changed from upserted;

  -- 10d. Build platform map -> vessels.platform_map (zero orphans via FK to vessels.vessel)
  with codes(code, pattern) as (
    values
      ('FRC',   '(^|[^A-Z0-9])(FRC|WPC)([^A-Z0-9]|$)'),
      ('DDG',   '(^|[^A-Z0-9])DDG([^A-Z0-9]|$)'),
      ('CVN',   '(^|[^A-Z0-9])CVN([^A-Z0-9]|$)'),
      ('LPD',   '(^|[^A-Z0-9])LPD([^A-Z0-9]|$)'),
      ('NSC',   '(^|[^A-Z0-9])(NSC|WMSL)([^A-Z0-9]|$)'),
      ('T-AKE', '(^|[^A-Z0-9])T[- ]?AKE([^A-Z0-9]|$)'),
      ('T-AO',  '(^|[^A-Z0-9])T[- ]?AO([^A-Z0-9]|$)'),
      ('LCS',   '(^|[^A-Z0-9])LCS([^A-Z0-9]|$)'),
      ('LHA',   '(^|[^A-Z0-9])LHA([^A-Z0-9]|$)'),
      ('LHD',   '(^|[^A-Z0-9])LHD([^A-Z0-9]|$)'),
      ('LSD',   '(^|[^A-Z0-9])LSD([^A-Z0-9]|$)'),
      ('WMEC',  '(^|[^A-Z0-9])WMEC([^A-Z0-9]|$)'),
      ('WLB',   '(^|[^A-Z0-9])WLB([^A-Z0-9]|$)'),
      ('WLM',   '(^|[^A-Z0-9])WLM([^A-Z0-9]|$)'),
      ('WPB',   '(^|[^A-Z0-9])WPB([^A-Z0-9]|$)'),
      ('OPC',   '(^|[^A-Z0-9])OPC([^A-Z0-9]|$)'),
      ('LCC',   '(^|[^A-Z0-9])LCC([^A-Z0-9]|$)')
  ),
  -- Pick canonical class/program vessel row per platform code
  platform_roots as materialized (
    select distinct on (c.code)
      c.code as platform_code,
      v.id as platform_id,
      v.level as root_level
    from codes c
    join vessels.vessel v
      on v.level in ('class', 'program')
     and not v.is_dropped
     and (
       upper(v.name) ~ c.pattern
       or upper(coalesce(v.class_type, '')) ~ c.pattern
     )
    order by c.code,
      case when upper(btrim(v.name)) = c.code then 0
           when upper(v.name) like c.code || '%' then 1
           else 2 end,
      case when v.level = 'class' then 0 else 1 end,
      length(v.name),
      v.vessel_key
  ),
  -- Class/program members by vessel name, hull_no, or class_type
  class_links as (
    select
      pr.platform_code,
      pr.platform_id,
      v.id as vessel_id,
      case when pr.root_level = 'class' then 'class' else 'program' end as relation,
      'high'::text as confidence,
      'vessel:' || v.vessel_key as source_key
    from platform_roots pr
    join codes c on c.code = pr.platform_code
    join vessels.vessel v
      on v.id <> pr.platform_id
     and not v.is_dropped
     and (
       upper(v.name) ~ c.pattern
       or upper(coalesce(v.hull_no, '')) ~ c.pattern
       or upper(coalesce(v.class_type, '')) ~ c.pattern
     )
  ),
  -- Part-code platform links (e.g. IM-FRC-*, IM-CVN-*)
  part_links as (
    select distinct
      pr.platform_code,
      pr.platform_id,
      e.vessel_id,
      'part_code'::text as relation,
      'medium'::text as confidence,
      'part:' || pr.platform_code as source_key
    from platform_roots pr
    join vessels.equipment e
      on e.vessel_id <> pr.platform_id
     and upper(coalesce(e.model_or_part_no, '')) ~ ('^IM[- /]+' || replace(pr.platform_code, '-', '[- ]?') || '[- /]+')
  ),
  all_links as (
    select distinct on (platform_id, vessel_id, relation)
      platform_code, platform_id, vessel_id, relation, confidence, source_key
    from (
      select * from class_links
      union all
      select * from part_links
    ) u
    order by platform_id, vessel_id, relation, confidence
  ),
  upserted as (
    insert into vessels.platform_map (
      platform_code, platform_id, vessel_id, relation, confidence, source_key, origin, batch_id
    )
    select platform_code, platform_id, vessel_id, relation, confidence, source_key, 'import', p_batch_id
    from all_links
    on conflict (platform_id, vessel_id, relation) do update
      set platform_code = excluded.platform_code,
          confidence = excluded.confidence,
          source_key = excluded.source_key,
          batch_id = p_batch_id
      where vessels.platform_map.origin = 'import'
        and (
          vessels.platform_map.platform_code,
          vessels.platform_map.confidence,
          vessels.platform_map.source_key
        ) is distinct from (
          excluded.platform_code,
          excluded.confidence,
          excluded.source_key
        )
    returning 1
  )
  select count(*) into v_platform_changed from upserted;

  -- 10e. Build keyword index -> vessels.search_term
  with raw_terms as (
    -- Vessel names, hulls, builder
    select v.id as vessel_id,
           case when v.level = 'class' then 'class'
                when v.level = 'program' then 'program'
                else 'name' end as term_kind,
           btrim(v.name) as term_text
    from vessels.vessel v
    where btrim(coalesce(v.name, '')) <> ''
    union all
    select v.id, 'class', btrim(v.class_type)
    from vessels.vessel v
    where btrim(coalesce(v.class_type, '')) <> ''
    union all
    select v.id, 'organization', btrim(v.builder_shipyard)
    from vessels.vessel v
    where btrim(coalesce(v.builder_shipyard, '')) <> ''
    union all
    -- V1 aliases
    select a.vessel_id, 'name', btrim(a.alias)
    from vessels.vessel_alias a
    where btrim(coalesce(a.alias, '')) <> ''
    union all
    -- V4 derived aliases (excluding rejected)
    select ae.vessel_id, 'name', btrim(ae.alias)
    from vessels.vessel_alias_extra ae
    where ae.review_state <> 'rejected' and btrim(coalesce(ae.alias, '')) <> ''
    union all
    -- Project refs from vessel_ref
    select r.vessel_id, 'project', btrim(r.ref_value)
    from vessels.vessel_ref r
    where r.vessel_id is not null and r.ref_type = 'project' and btrim(coalesce(r.ref_value, '')) <> ''
    union all
    -- Equipment families, brands, product families
    select distinct e.vessel_id, 'equipment',
           btrim(concat_ws(' ', nullif(btrim(e.brand_manufacturer), ''), nullif(btrim(e.equipment_family), ''), nullif(btrim(e.product_family), '')))
    from vessels.equipment e
    where coalesce(btrim(e.brand_manufacturer), '') <> ''
       or coalesce(btrim(e.equipment_family), '') <> ''
       or coalesce(btrim(e.product_family), '') <> ''
    union all
    -- Organizations
    select o.vessel_id, 'organization', btrim(o.org_name)
    from vessels.vessel_org o
    where btrim(coalesce(o.org_name, '')) <> ''
  ),
  dedup as (
    select distinct vessel_id, term_kind, left(term_text, 400) as term_text
    from raw_terms
    where btrim(coalesce(term_text, '')) <> ''
  ),
  upserted as (
    insert into vessels.search_term (vessel_id, term_kind, term_text, origin, batch_id)
    select vessel_id, term_kind, term_text, 'import', p_batch_id
    from dedup
    on conflict (vessel_id, term_kind, term_text) do nothing
    returning 1
  )
  select count(*) into v_term_changed from upserted;

  v_summary := jsonb_build_object(
    'validated', v_val,
    'changes', jsonb_build_object(
      'vessel_alias_extra_changed', v_alias_changed,
      'org_alias_changed', v_org_changed,
      'part_index_changed', v_part_changed,
      'platform_map_changed', v_platform_changed,
      'search_term_changed', v_term_changed
    ),
    'live_counts', jsonb_build_object(
      'part_index', (select count(*) from vessels.part_index),
      'vessel_alias_extra', (select count(*) from vessels.vessel_alias_extra),
      'platform_map', (select count(*) from vessels.platform_map),
      'search_term', (select count(*) from vessels.search_term),
      'org_alias', (select count(*) from vessels.org_alias)
    )
  );

  update vessels.import_batch
     set status = 'applied',
         finished_at = now(),
         row_counts = v_summary
   where id = p_batch_id;

  return v_summary;
end;
$$;

-- ---------------------------------------------------------------------------
-- 11. Roll back one V4 batch (import-owned rows only; preserves staff rows)
-- ---------------------------------------------------------------------------
create or replace function vessels.ves4_rollback_batch(p_batch_id uuid)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_part_deleted integer := 0;
  v_alias_deleted integer := 0;
  v_platform_deleted integer := 0;
  v_term_deleted integer := 0;
  v_org_deleted integer := 0;
begin
  if not exists (select 1 from vessels.import_batch where id = p_batch_id) then
    raise exception 'Import batch % not found', p_batch_id;
  end if;

  delete from vessels.part_index where batch_id = p_batch_id and origin = 'import';
  get diagnostics v_part_deleted = row_count;

  delete from vessels.vessel_alias_extra where batch_id = p_batch_id and origin = 'import';
  get diagnostics v_alias_deleted = row_count;

  delete from vessels.platform_map where batch_id = p_batch_id and origin = 'import';
  get diagnostics v_platform_deleted = row_count;

  delete from vessels.search_term where batch_id = p_batch_id and origin = 'import';
  get diagnostics v_term_deleted = row_count;

  delete from vessels.org_alias where batch_id = p_batch_id and origin = 'import';
  get diagnostics v_org_deleted = row_count;

  update vessels.import_batch
     set status = 'rolled_back',
         finished_at = now()
   where id = p_batch_id;

  return jsonb_build_object(
    'batch_id', p_batch_id,
    'part_index_deleted', v_part_deleted,
    'vessel_alias_extra_deleted', v_alias_deleted,
    'platform_map_deleted', v_platform_deleted,
    'search_term_deleted', v_term_deleted,
    'org_alias_deleted', v_org_deleted
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 12. Function permissions: explicit REVOKE from PUBLIC, anon, authenticated.
--     Only service_role (and the owner / SQL editor) may execute V4 functions.
-- ---------------------------------------------------------------------------
revoke execute on function vessels.ves4_part_variants(text) from public, anon, authenticated;
revoke execute on function vessels.ves4_validate_batch(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves4_apply_batch(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves4_rollback_batch(uuid) from public, anon, authenticated;

grant execute on function vessels.ves4_part_variants(text) to service_role;
grant execute on function vessels.ves4_validate_batch(uuid, jsonb) to service_role;
grant execute on function vessels.ves4_apply_batch(uuid, jsonb) to service_role;
grant execute on function vessels.ves4_rollback_batch(uuid) to service_role;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 4 V4 functions (none executable by anon/authenticated)
-- and 5 V4 live tables with RLS enabled.
select p.proname as function_name,
       has_function_privilege('anon', p.oid, 'execute') as anon_exec,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated_exec,
       has_function_privilege('service_role', p.oid, 'execute') as service_role_exec
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'vessels' and p.proname like 'ves4_%'
order by p.proname;
