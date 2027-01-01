-- =============================================================================
-- VESSELS V2 - additive staging columns, validation, apply/upsert, redirects,
-- and per-batch rollback for the base Vessels CSV import.
--
-- Additive migration on top of schema/ves1_vessels.sql (do not edit V1).
-- Run once in the Supabase SQL editor, only after QA passes this PR and Kyle
-- approves this exact step. Safe to re-run.
--
-- No records and no customer data in this file.
--
-- Rule for functions in vessels: every function added to the vessels schema
-- carries its own REVOKE EXECUTE ... FROM PUBLIC, anon, authenticated.
--
-- Rollback of V2 schema objects: schema/archive/ves2_import_rollback.sql
-- Rollback of one import batch:  select vessels.ves2_rollback_batch('<uuid>');
-- =============================================================================

begin;

-- ---------------------------------------------------------------------------
-- Additive columns to match the delivered CSV headers and support idempotency.
-- Existing V1 RLS and grants on these tables stay unchanged.
-- ---------------------------------------------------------------------------
alter table vessels.document add column if not exists source_key text;

-- Set by any staff edit path that changes a vessel row. While it is set, the
-- V2 import leaves that vessel's row alone and batch rollback keeps it.
alter table vessels.vessel add column if not exists staff_edited_at timestamptz;
comment on column vessels.vessel.staff_edited_at is
  'Set by any staff edit path that changes this vessel. While not null, the V2 import does not overwrite the vessel and batch rollback keeps it with its children.';

alter table vessels.stg_vessels_summary add column if not exists level_note text;
alter table vessels.stg_vessels_summary add column if not exists shared_doc_rows text;

alter table vessels.stg_dropped_entries add column if not exists level_note text;
alter table vessels.stg_dropped_entries add column if not exists former_names text;
alter table vessels.stg_dropped_entries add column if not exists merged_from_keys text;

alter table vessels.stg_equipment add column if not exists classification_basis text;
alter table vessels.stg_equipment add column if not exists counterpart_organization text;
alter table vessels.stg_equipment add column if not exists raw_vessel_string text;
alter table vessels.stg_equipment add column if not exists original_vessel_key text;

alter table vessels.stg_drawings add column if not exists assigned text;

alter table vessels.stg_emails add column if not exists messages_in_thread text;

alter table vessels.stg_cleanup_log add column if not exists source_name text;
alter table vessels.stg_cleanup_log add column if not exists target_name text;
alter table vessels.stg_cleanup_log add column if not exists reason text;
alter table vessels.stg_cleanup_log add column if not exists records text;

-- Unique constraints needed for idempotent upserts on re-run.
do $$
begin
  if not exists (
    select 1 from pg_constraint k
    join pg_namespace n on n.oid = k.connamespace
    where n.nspname = 'vessels' and k.conname = 'document_source_key_unique'
  ) then
    alter table vessels.document add constraint document_source_key_unique unique (source_key);
  end if;

  if not exists (
    select 1 from pg_constraint k
    join pg_namespace n on n.oid = k.connamespace
    where n.nspname = 'vessels' and k.conname = 'vessel_contact_unique'
  ) then
    alter table vessels.vessel_contact add constraint vessel_contact_unique unique (vessel_id, contact_text);
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Normalization helpers
-- ---------------------------------------------------------------------------
create or replace function vessels.ves2_norm_alias(raw text)
returns text
language plpgsql
immutable
parallel safe
set search_path = pg_catalog, pg_temp
as $$
declare
  base text;
  stripped text;
begin
  if raw is null then
    return '';
  end if;
  base := btrim(regexp_replace(lower(normalize(raw, NFKC)), '[^a-z0-9]+', ' ', 'g'));
  if base = '' then
    return '';
  end if;
  stripped := btrim(regexp_replace(base, '^(m v|mv|s v|sv|m t|mt|r v|rv|f v|fv|usns|uscgc|cgc|uss|tug|ss)\s+', ''));
  if stripped <> '' then
    return stripped;
  end if;
  return base;
end;
$$;

create or replace function vessels.ves2_norm_org(raw text)
returns text
language sql
immutable
parallel safe
set search_path = pg_catalog, pg_temp
as $$
  select btrim(regexp_replace(lower(normalize(coalesce(raw, ''), NFKC)), '[^a-z0-9]+', ' ', 'g'))
$$;

create or replace function vessels.ves2_norm_part(raw text)
returns text
language sql
immutable
parallel safe
set search_path = pg_catalog, pg_temp
as $$
  select nullif(upper(regexp_replace(normalize(coalesce(raw, ''), NFKC), '[-.[:space:]]', '', 'g')), '')
$$;

-- ---------------------------------------------------------------------------
-- Validate a staged batch. Returns aggregate counts only (no names or paths).
-- Raises on any mismatch or bad key. Nothing is written when it raises.
-- ---------------------------------------------------------------------------
create or replace function vessels.ves2_validate_batch(
  p_batch_id uuid,
  p_expected jsonb default null
)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_sum_total integer;
  v_sum_vessel integer;
  v_sum_program integer;
  v_sum_class integer;
  v_sum_blank_id integer;
  v_sum_dup_id integer;
  v_sum_blank_name integer;
  v_sum_bad_level integer;
  v_sum_bad_conf integer;
  v_sum_bad_date integer;

  v_drop_total integer;
  v_drop_customer integer;
  v_drop_non_vessel integer;
  v_drop_blank_id integer;
  v_drop_dup_id integer;
  v_drop_overlap integer;
  v_drop_bad_level integer;

  v_eq_main integer;
  v_eq_dropped integer;
  v_eq_orphan integer;
  v_eq_bad_date integer;
  v_eq_bad_shared integer;

  v_dr_total integer;
  v_dr_orphan integer;
  v_dr_blank_path integer;
  v_dr_bad_date integer;

  v_em_total integer;
  v_em_outlook integer;
  v_em_saved integer;
  v_em_orphan integer;
  v_em_outlook_blank_subj integer;
  v_em_bad_date integer;

  v_pd_total integer;
  v_pd_orphan integer;
  v_pd_self integer;

  v_cl_total integer;

  v_contacts_total integer;
  v_contacts_stripped integer;

  v_errors text[] := array[]::text[];
  v_report jsonb;
  v_k text;
  v_want integer;
  v_got integer;
begin
  if not exists (select 1 from vessels.import_batch where id = p_batch_id) then
    raise exception 'Import batch % not found in vessels.import_batch', p_batch_id;
  end if;

  -- vessels_summary
  select
    count(*),
    count(*) filter (where btrim(level) = 'vessel'),
    count(*) filter (where btrim(level) = 'program'),
    count(*) filter (where btrim(level) = 'class'),
    count(*) filter (where coalesce(btrim(vessel_id), '') = ''),
    count(*) filter (where coalesce(btrim(vessel_name), '') = ''),
    count(*) filter (where btrim(coalesce(level, '')) not in ('vessel','program','class')),
    count(*) filter (where nullif(btrim(coalesce(confidence, '')), '') is not null
                       and lower(btrim(confidence)) not in ('high','medium','low','n/a')),
    count(*) filter (where (nullif(btrim(coalesce(last_contact, '')), '') is not null and btrim(last_contact) !~ '^\d{4}-\d{2}-\d{2}$')
                        or (nullif(btrim(coalesce(first_seen, '')), '') is not null and btrim(first_seen) !~ '^\d{4}-\d{2}-\d{2}$'))
  into v_sum_total, v_sum_vessel, v_sum_program, v_sum_class,
       v_sum_blank_id, v_sum_blank_name, v_sum_bad_level, v_sum_bad_conf, v_sum_bad_date
  from vessels.stg_vessels_summary
  where batch_id = p_batch_id;

  select count(*) into v_sum_dup_id
  from (
    select btrim(vessel_id)
    from vessels.stg_vessels_summary
    where batch_id = p_batch_id and coalesce(btrim(vessel_id), '') <> ''
    group by 1 having count(*) > 1
  ) d;

  -- dropped_entries
  select
    count(*),
    count(*) filter (where btrim(level) = 'customer'),
    count(*) filter (where replace(btrim(level), '-', '_') = 'non_vessel'),
    count(*) filter (where coalesce(btrim(vessel_id), '') = ''),
    count(*) filter (where replace(btrim(coalesce(level, '')), '-', '_') not in ('customer','non_vessel'))
  into v_drop_total, v_drop_customer, v_drop_non_vessel, v_drop_blank_id, v_drop_bad_level
  from vessels.stg_dropped_entries
  where batch_id = p_batch_id;

  select count(*) into v_drop_dup_id
  from (
    select btrim(vessel_id)
    from vessels.stg_dropped_entries
    where batch_id = p_batch_id and coalesce(btrim(vessel_id), '') <> ''
    group by 1 having count(*) > 1
  ) d;

  select count(*) into v_drop_overlap
  from vessels.stg_dropped_entries d
  join vessels.stg_vessels_summary s
    on s.batch_id = p_batch_id and btrim(s.vessel_id) = btrim(d.vessel_id)
  where d.batch_id = p_batch_id;

  -- equipment (main + dropped)
  with all_keys as (
    select btrim(vessel_id) as vk from vessels.stg_vessels_summary where batch_id = p_batch_id
    union
    select btrim(vessel_id) as vk from vessels.stg_dropped_entries where batch_id = p_batch_id
  )
  select
    count(*) filter (where coalesce(e.source_file, 'vessel_equipment.csv') <> 'dropped_equipment.csv'),
    count(*) filter (where e.source_file = 'dropped_equipment.csv'),
    count(*) filter (where k.vk is null),
    count(*) filter (where nullif(btrim(coalesce(e.doc_date, '')), '') is not null and btrim(e.doc_date) !~ '^\d{4}-\d{2}-\d{2}$'),
    count(*) filter (where nullif(btrim(coalesce(e.shared_document_vessels, '')), '') is not null and btrim(e.shared_document_vessels) !~ '^\d+$')
  into v_eq_main, v_eq_dropped, v_eq_orphan, v_eq_bad_date, v_eq_bad_shared
  from vessels.stg_equipment e
  left join all_keys k on k.vk = btrim(coalesce(e.vessel_id, ''))
  where e.batch_id = p_batch_id;

  -- drawings
  with all_keys as (
    select btrim(vessel_id) as vk from vessels.stg_vessels_summary where batch_id = p_batch_id
    union
    select btrim(vessel_id) as vk from vessels.stg_dropped_entries where batch_id = p_batch_id
  )
  select
    count(*),
    count(*) filter (where coalesce(btrim(d.vessel_id), '') <> '' and k.vk is null),
    count(*) filter (where coalesce(btrim(d.drawing_path), '') = ''),
    count(*) filter (where nullif(btrim(coalesce(d.file_date, '')), '') is not null and btrim(d.file_date) !~ '^\d{4}-\d{2}-\d{2}$')
  into v_dr_total, v_dr_orphan, v_dr_blank_path, v_dr_bad_date
  from vessels.stg_drawings d
  left join all_keys k on k.vk = btrim(coalesce(d.vessel_id, ''))
  where d.batch_id = p_batch_id;

  -- emails
  with all_keys as (
    select btrim(vessel_id) as vk from vessels.stg_vessels_summary where batch_id = p_batch_id
    union
    select btrim(vessel_id) as vk from vessels.stg_dropped_entries where batch_id = p_batch_id
  )
  select
    count(*),
    count(*) filter (where coalesce(btrim(em.saved_file_path), '') = ''),
    count(*) filter (where coalesce(btrim(em.saved_file_path), '') <> ''),
    count(*) filter (where coalesce(btrim(em.vessel_id), '') <> '' and k.vk is null),
    count(*) filter (where coalesce(btrim(em.saved_file_path), '') = '' and coalesce(btrim(em.subject), '') = ''),
    count(*) filter (where (nullif(btrim(coalesce(em.last_date, '')), '') is not null and btrim(em.last_date) !~ '^\d{4}-\d{2}-\d{2}$')
                        or (nullif(btrim(coalesce(em.first_date, '')), '') is not null and btrim(em.first_date) !~ '^\d{4}-\d{2}-\d{2}$'))
  into v_em_total, v_em_outlook, v_em_saved, v_em_orphan, v_em_outlook_blank_subj, v_em_bad_date
  from vessels.stg_emails em
  left join all_keys k on k.vk = btrim(coalesce(em.vessel_id, ''))
  where em.batch_id = p_batch_id;

  -- possible_duplicates
  with all_keys as (
    select btrim(vessel_id) as vk from vessels.stg_vessels_summary where batch_id = p_batch_id
    union
    select btrim(vessel_id) as vk from vessels.stg_dropped_entries where batch_id = p_batch_id
  )
  select
    count(*),
    count(*) filter (where ka.vk is null or kb.vk is null),
    count(*) filter (where btrim(coalesce(p.vessel_id_a, '')) = btrim(coalesce(p.vessel_id_b, '')))
  into v_pd_total, v_pd_orphan, v_pd_self
  from vessels.stg_possible_duplicates p
  left join all_keys ka on ka.vk = btrim(coalesce(p.vessel_id_a, ''))
  left join all_keys kb on kb.vk = btrim(coalesce(p.vessel_id_b, ''))
  where p.batch_id = p_batch_id;

  select count(*) into v_cl_total
  from vessels.stg_cleanup_log
  where batch_id = p_batch_id;

  -- contacts check (stripped during apply if email or phone-like)
  with items as (
    select btrim(item) as txt
    from vessels.stg_vessels_summary s,
    lateral regexp_split_to_table(coalesce(s.contacts, ''), '[;|]') as item
    where s.batch_id = p_batch_id and btrim(item) <> ''
  )
  select
    count(*),
    count(*) filter (where normalize(txt, NFKC) ~ '@' or vessels.contact_text_has_phone(txt))
  into v_contacts_total, v_contacts_stripped
  from items;

  if v_sum_blank_id > 0 then v_errors := array_append(v_errors, format('vessels_summary blank vessel_id: %s', v_sum_blank_id)); end if;
  if v_sum_dup_id > 0 then v_errors := array_append(v_errors, format('vessels_summary duplicate vessel_id: %s', v_sum_dup_id)); end if;
  if v_sum_blank_name > 0 then v_errors := array_append(v_errors, format('vessels_summary blank vessel_name: %s', v_sum_blank_name)); end if;
  if v_sum_bad_level > 0 then v_errors := array_append(v_errors, format('vessels_summary invalid level: %s', v_sum_bad_level)); end if;
  if v_sum_bad_conf > 0 then v_errors := array_append(v_errors, format('vessels_summary invalid confidence: %s', v_sum_bad_conf)); end if;
  if v_sum_bad_date > 0 then v_errors := array_append(v_errors, format('vessels_summary invalid date: %s', v_sum_bad_date)); end if;

  if v_drop_blank_id > 0 then v_errors := array_append(v_errors, format('dropped_entries blank vessel_id: %s', v_drop_blank_id)); end if;
  if v_drop_dup_id > 0 then v_errors := array_append(v_errors, format('dropped_entries duplicate vessel_id: %s', v_drop_dup_id)); end if;
  if v_drop_overlap > 0 then v_errors := array_append(v_errors, format('dropped_entries overlaps vessels_summary: %s', v_drop_overlap)); end if;
  if v_drop_bad_level > 0 then v_errors := array_append(v_errors, format('dropped_entries invalid level: %s', v_drop_bad_level)); end if;

  if v_eq_orphan > 0 then v_errors := array_append(v_errors, format('equipment unknown vessel_id: %s', v_eq_orphan)); end if;
  if v_eq_bad_date > 0 then v_errors := array_append(v_errors, format('equipment invalid doc_date: %s', v_eq_bad_date)); end if;
  if v_eq_bad_shared > 0 then v_errors := array_append(v_errors, format('equipment invalid shared_document_vessels: %s', v_eq_bad_shared)); end if;

  if v_dr_orphan > 0 then v_errors := array_append(v_errors, format('drawings unknown vessel_id: %s', v_dr_orphan)); end if;
  if v_dr_blank_path > 0 then v_errors := array_append(v_errors, format('drawings blank drawing_path: %s', v_dr_blank_path)); end if;
  if v_dr_bad_date > 0 then v_errors := array_append(v_errors, format('drawings invalid file_date: %s', v_dr_bad_date)); end if;

  if v_em_orphan > 0 then v_errors := array_append(v_errors, format('emails unknown vessel_id: %s', v_em_orphan)); end if;
  if v_em_outlook_blank_subj > 0 then v_errors := array_append(v_errors, format('outlook_only emails blank subject: %s', v_em_outlook_blank_subj)); end if;
  if v_em_bad_date > 0 then v_errors := array_append(v_errors, format('emails invalid date: %s', v_em_bad_date)); end if;

  if v_pd_orphan > 0 then v_errors := array_append(v_errors, format('possible_duplicates unknown vessel_id: %s', v_pd_orphan)); end if;
  if v_pd_self > 0 then v_errors := array_append(v_errors, format('possible_duplicates self-pair: %s', v_pd_self)); end if;

  v_report := jsonb_build_object(
    'vessels_summary', v_sum_total,
    'vessel', v_sum_vessel,
    'program', v_sum_program,
    'class', v_sum_class,
    'dropped_entries', v_drop_total,
    'dropped_customer', v_drop_customer,
    'dropped_non_vessel', v_drop_non_vessel,
    'vessel_equipment', v_eq_main,
    'dropped_equipment', v_eq_dropped,
    'drawings', v_dr_total,
    'emails', v_em_total,
    'emails_saved', v_em_saved,
    'outlook_only_emails', v_em_outlook,
    'possible_duplicates', v_pd_total,
    'cleanup_log', v_cl_total,
    'contacts_total', v_contacts_total,
    'contacts_stripped', v_contacts_stripped
  );

  if p_expected is not null then
    for v_k, v_want in
      select key, value::integer from jsonb_each_text(p_expected)
    loop
      v_got := (v_report ->> v_k)::integer;
      if v_got is distinct from v_want then
        v_errors := array_append(v_errors, format('count mismatch for %s: expected %s, got %s', v_k, v_want, v_got));
      end if;
    end loop;
  end if;

  if array_length(v_errors, 1) is not null then
    -- No status write here: the raise below rolls back everything in this
    -- transaction, so a 'rejected' status could never be kept.
    raise exception 'Vessels V2 validation failed for batch %: %', p_batch_id, array_to_string(v_errors, '; ');
  end if;

  update vessels.import_batch
     set status = 'validated',
         row_counts = v_report
   where id = p_batch_id;

  return v_report;
end;
$$;

-- ---------------------------------------------------------------------------
-- Apply a validated batch into live vessels.* tables.
-- Idempotent: re-applying the same batch changes 0 rows.
-- Preserves staff-owned rows (origin = 'staff', and staff duplicate decisions).
-- ---------------------------------------------------------------------------
create or replace function vessels.ves2_apply_batch(
  p_batch_id uuid,
  p_expected jsonb default null
)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_val jsonb;
  v_vessels_changed integer := 0;
  v_aliases_changed integer := 0;
  v_aliases_removed integer := 0;
  v_docs_path_changed integer := 0;
  v_docs_outlook_changed integer := 0;
  v_eq_changed integer := 0;
  v_vdoc_inserted integer := 0;
  v_orgs_changed integer := 0;
  v_contacts_inserted integer := 0;
  v_contacts_stripped integer := 0;
  v_dups_changed integer := 0;
  v_redirs_changed integer := 0;
  v_summary jsonb;
begin
  v_val := vessels.ves2_validate_batch(p_batch_id, p_expected);
  v_contacts_stripped := coalesce((v_val ->> 'contacts_stripped')::integer, 0);

  -- 1. Upsert vessels (summary + dropped)
  with src as (
    select
      btrim(vessel_id) as vessel_key,
      btrim(vessel_name) as name,
      btrim(level) as level,
      false as is_dropped,
      nullif(btrim(hull_no), '') as hull_no,
      nullif(btrim(class_type), '') as class_type,
      nullif(btrim(builder_shipyard), '') as builder_shipyard,
      case lower(btrim(coalesce(doc_backed, '')))
        when 'yes' then true when 'true' then true when '1' then true
        when 'no' then false when 'false' then false when '0' then false
        else null
      end as doc_backed,
      nullif(lower(btrim(confidence)), '') as confidence,
      nullif(btrim(last_contact), '')::date as last_contact,
      nullif(btrim(last_contact_basis), '') as last_contact_basis,
      nullif(btrim(first_seen), '')::date as first_seen,
      nullif(btrim(documents_with_contents), '')::integer as documents_with_contents,
      nullif(btrim(drawing_files), '')::integer as drawing_files,
      nullif(btrim(email_threads), '')::integer as email_threads
    from vessels.stg_vessels_summary
    where batch_id = p_batch_id
    union all
    select
      btrim(vessel_id) as vessel_key,
      btrim(vessel_name) as name,
      replace(btrim(level), '-', '_') as level,
      true as is_dropped,
      nullif(btrim(hull_no), '') as hull_no,
      nullif(btrim(class_type), '') as class_type,
      nullif(btrim(builder_shipyard), '') as builder_shipyard,
      case lower(btrim(coalesce(doc_backed, '')))
        when 'yes' then true when 'true' then true when '1' then true
        when 'no' then false when 'false' then false when '0' then false
        else null
      end as doc_backed,
      nullif(lower(btrim(confidence)), '') as confidence,
      nullif(btrim(last_contact), '')::date as last_contact,
      nullif(btrim(last_contact_basis), '') as last_contact_basis,
      nullif(btrim(first_seen), '')::date as first_seen,
      nullif(btrim(documents_with_contents), '')::integer as documents_with_contents,
      nullif(btrim(drawing_files), '')::integer as drawing_files,
      nullif(btrim(email_threads), '')::integer as email_threads
    from vessels.stg_dropped_entries
    where batch_id = p_batch_id
  ),
  upserted as (
    insert into vessels.vessel (
      vessel_key, name, level, is_dropped, is_active, hull_no, class_type,
      builder_shipyard, doc_backed, confidence, last_contact, last_contact_basis,
      first_seen, documents_with_contents, drawing_files, email_threads, batch_id
    )
    select
      vessel_key, name, level, is_dropped, true, hull_no, class_type,
      builder_shipyard, doc_backed, confidence, last_contact, last_contact_basis,
      first_seen, documents_with_contents, drawing_files, email_threads, p_batch_id
    from src
    on conflict (vessel_key) do update
      set name = excluded.name,
          level = excluded.level,
          is_dropped = excluded.is_dropped,
          is_active = true,
          hull_no = excluded.hull_no,
          class_type = excluded.class_type,
          builder_shipyard = excluded.builder_shipyard,
          doc_backed = excluded.doc_backed,
          last_contact = excluded.last_contact,
          last_contact_basis = excluded.last_contact_basis,
          first_seen = excluded.first_seen,
          documents_with_contents = excluded.documents_with_contents,
          drawing_files = excluded.drawing_files,
          email_threads = excluded.email_threads,
          confidence = excluded.confidence,
          batch_id = p_batch_id,
          updated_at = now()
      where vessels.vessel.staff_edited_at is null
        and (
        vessels.vessel.name, vessels.vessel.level, vessels.vessel.is_dropped,
        vessels.vessel.is_active, vessels.vessel.hull_no, vessels.vessel.class_type,
        vessels.vessel.builder_shipyard, vessels.vessel.doc_backed, vessels.vessel.confidence,
        vessels.vessel.last_contact, vessels.vessel.last_contact_basis, vessels.vessel.first_seen,
        vessels.vessel.documents_with_contents, vessels.vessel.drawing_files, vessels.vessel.email_threads
      ) is distinct from (
        excluded.name, excluded.level, excluded.is_dropped,
        excluded.is_active, excluded.hull_no, excluded.class_type,
        excluded.builder_shipyard, excluded.doc_backed, excluded.confidence,
        excluded.last_contact, excluded.last_contact_basis, excluded.first_seen,
        excluded.documents_with_contents, excluded.drawing_files, excluded.email_threads
      )
    returning 1
  )
  select count(*) into v_vessels_changed from upserted;

  -- 2. Rebuild import-owned aliases (staff rows untouched)
  with raw_aliases as (
    select btrim(vessel_id) as vk, btrim(vessel_name) as alias, 'name'::text as alias_kind
    from vessels.stg_vessels_summary where batch_id = p_batch_id
    union all
    select btrim(vessel_id), btrim(vessel_name), 'name'
    from vessels.stg_dropped_entries where batch_id = p_batch_id
    union all
    select btrim(s.vessel_id), btrim(x), 'raw_name'
    from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.raw_names, ''), '\|') x
    where s.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(d.vessel_id), btrim(x), 'raw_name'
    from vessels.stg_dropped_entries d, lateral regexp_split_to_table(coalesce(d.raw_names, ''), '\|') x
    where d.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(s.vessel_id), btrim(x), 'alias'
    from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.aliases, ''), '[;|]') x
    where s.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(s.vessel_id), btrim(x), 'former_name'
    from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.former_names, ''), '[;|]') x
    where s.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(d.vessel_id), btrim(x), 'former_name'
    from vessels.stg_dropped_entries d, lateral regexp_split_to_table(coalesce(d.former_names, ''), '[;|]') x
    where d.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(s.vessel_id), btrim(x), 'merged_from'
    from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.merged_from_keys, ''), '[;|]') x
    where s.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(d.vessel_id), btrim(x), 'merged_from'
    from vessels.stg_dropped_entries d, lateral regexp_split_to_table(coalesce(d.merged_from_keys, ''), '[;|]') x
    where d.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(vessel_id), btrim(hull_no), 'hull_label'
    from vessels.stg_vessels_summary
    where batch_id = p_batch_id and coalesce(btrim(hull_no), '') <> ''
    union all
    select btrim(vessel_id), btrim(hull_no), 'hull_label'
    from vessels.stg_dropped_entries
    where batch_id = p_batch_id and coalesce(btrim(hull_no), '') <> ''
  ),
  dedup as (
    select distinct on (v.id, vessels.ves2_norm_alias(r.alias), r.alias_kind)
      v.id as vessel_id,
      r.alias,
      vessels.ves2_norm_alias(r.alias) as alias_norm,
      r.alias_kind
    from raw_aliases r
    join vessels.vessel v on v.vessel_key = r.vk
    where vessels.ves2_norm_alias(r.alias) <> ''
    order by v.id, vessels.ves2_norm_alias(r.alias), r.alias_kind, length(r.alias) desc, r.alias
  ),
  upserted as (
    insert into vessels.vessel_alias (vessel_id, alias, alias_norm, alias_kind, origin, batch_id)
    select vessel_id, alias, alias_norm, alias_kind, 'import', p_batch_id
    from dedup
    on conflict (vessel_id, alias_norm, alias_kind) do update
      set alias = excluded.alias,
          batch_id = p_batch_id
      where vessels.vessel_alias.origin = 'import'
        and vessels.vessel_alias.alias is distinct from excluded.alias
    returning 1
  )
  select count(*) into v_aliases_changed from upserted;

  -- Remove stale import-owned aliases for vessels present in this batch
  with batch_vessels as (
    select v.id
    from vessels.vessel v
    where v.vessel_key in (
      select btrim(vessel_id) from vessels.stg_vessels_summary where batch_id = p_batch_id
      union
      select btrim(vessel_id) from vessels.stg_dropped_entries where batch_id = p_batch_id
    )
  ),
  desired as materialized (
    select v.id as vessel_id, vessels.ves2_norm_alias(r.alias) as alias_norm, r.alias_kind
    from (
      select btrim(vessel_id) as vk, btrim(vessel_name) as alias, 'name'::text as alias_kind from vessels.stg_vessels_summary where batch_id = p_batch_id
      union all select btrim(vessel_id), btrim(vessel_name), 'name' from vessels.stg_dropped_entries where batch_id = p_batch_id
      union all select btrim(s.vessel_id), btrim(x), 'raw_name' from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.raw_names, ''), '\|') x where s.batch_id = p_batch_id and btrim(x) <> ''
      union all select btrim(d.vessel_id), btrim(x), 'raw_name' from vessels.stg_dropped_entries d, lateral regexp_split_to_table(coalesce(d.raw_names, ''), '\|') x where d.batch_id = p_batch_id and btrim(x) <> ''
      union all select btrim(s.vessel_id), btrim(x), 'alias' from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.aliases, ''), '[;|]') x where s.batch_id = p_batch_id and btrim(x) <> ''
      union all select btrim(s.vessel_id), btrim(x), 'former_name' from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.former_names, ''), '[;|]') x where s.batch_id = p_batch_id and btrim(x) <> ''
      union all select btrim(d.vessel_id), btrim(x), 'former_name' from vessels.stg_dropped_entries d, lateral regexp_split_to_table(coalesce(d.former_names, ''), '[;|]') x where d.batch_id = p_batch_id and btrim(x) <> ''
      union all select btrim(s.vessel_id), btrim(x), 'merged_from' from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.merged_from_keys, ''), '[;|]') x where s.batch_id = p_batch_id and btrim(x) <> ''
      union all select btrim(d.vessel_id), btrim(x), 'merged_from' from vessels.stg_dropped_entries d, lateral regexp_split_to_table(coalesce(d.merged_from_keys, ''), '[;|]') x where d.batch_id = p_batch_id and btrim(x) <> ''
      union all select btrim(vessel_id), btrim(hull_no), 'hull_label' from vessels.stg_vessels_summary where batch_id = p_batch_id and coalesce(btrim(hull_no), '') <> ''
      union all select btrim(vessel_id), btrim(hull_no), 'hull_label' from vessels.stg_dropped_entries where batch_id = p_batch_id and coalesce(btrim(hull_no), '') <> ''
    ) r
    join vessels.vessel v on v.vessel_key = r.vk
    where vessels.ves2_norm_alias(r.alias) <> ''
  ),
  del as (
    delete from vessels.vessel_alias a
    where a.origin = 'import'
      and a.vessel_id in (select id from batch_vessels)
      and not exists (
        select 1 from desired d
        where d.vessel_id = a.vessel_id and d.alias_norm = a.alias_norm and d.alias_kind = a.alias_kind
      )
    returning 1
  )
  select count(*) into v_aliases_removed from del;

  -- 3a. Upsert path-backed documents (equipment source_docs, drawings, saved emails)
  with raw_docs as (
    select
      case
        when btrim(coalesce(source, '')) in ('InMar Logs', 'Toby mailbox') then 'archive_record'
        when lower(btrim(coalesce(doc_type, ''))) = 'quote' then 'quote'
        when lower(btrim(coalesce(doc_type, ''))) = 'invoice' then 'invoice'
        when lower(btrim(coalesce(doc_type, ''))) = 'ack' then 'ack'
        when lower(btrim(coalesce(doc_type, ''))) = 'folder name' then 'folder'
        when lower(btrim(coalesce(doc_type, ''))) = 'email' then 'email'
        else 'other'
      end as doc_kind,
      null::text as doc_number,
      null::text as title,
      nullif(btrim(doc_date), '')::date as doc_date,
      case
        when btrim(source_doc) like 'In-Mar %' then split_part(btrim(source_doc), '/', 1)
        else null
      end as library,
      btrim(source_doc) as path,
      3 as prio
    from vessels.stg_equipment
    where batch_id = p_batch_id and coalesce(btrim(source_doc), '') <> ''
    union all
    select
      'drawing',
      nullif(btrim(drawing_no), ''),
      left(nullif(btrim(title_from_filename), ''), 500),
      nullif(btrim(file_date), '')::date,
      case when btrim(drawing_path) like '%/%' then split_part(btrim(drawing_path), '/', 1) else null end,
      btrim(drawing_path),
      1
    from vessels.stg_drawings
    where batch_id = p_batch_id and coalesce(btrim(drawing_path), '') <> ''
    union all
    select
      'email',
      null,
      left(nullif(btrim(subject), ''), 500),
      coalesce(nullif(btrim(last_date), '')::date, nullif(btrim(first_date), '')::date),
      case when btrim(saved_file_path) like '%/%' then split_part(btrim(saved_file_path), '/', 1) else null end,
      btrim(saved_file_path),
      2
    from vessels.stg_emails
    where batch_id = p_batch_id and coalesce(btrim(saved_file_path), '') <> ''
  ),
  dedup as (
    select distinct on (path)
      doc_kind, doc_number, title, doc_date, library, path
    from raw_docs
    order by path, prio, doc_date desc nulls last
  ),
  upserted as (
    insert into vessels.document (doc_kind, doc_number, title, doc_date, library, path, batch_id)
    select doc_kind, doc_number, title, doc_date, library, path, p_batch_id
    from dedup
    on conflict (path) do update
      set doc_kind = excluded.doc_kind,
          doc_number = coalesce(excluded.doc_number, vessels.document.doc_number),
          title = coalesce(excluded.title, vessels.document.title),
          doc_date = coalesce(excluded.doc_date, vessels.document.doc_date),
          library = coalesce(excluded.library, vessels.document.library),
          batch_id = p_batch_id
      where (
        vessels.document.doc_kind,
        vessels.document.doc_number,
        vessels.document.title,
        vessels.document.doc_date,
        vessels.document.library
      ) is distinct from (
        excluded.doc_kind,
        coalesce(excluded.doc_number, vessels.document.doc_number),
        coalesce(excluded.title, vessels.document.title),
        coalesce(excluded.doc_date, vessels.document.doc_date),
        coalesce(excluded.library, vessels.document.library)
      )
    returning 1
  )
  select count(*) into v_docs_path_changed from upserted;

  -- 3b. Upsert Outlook-only emails (no path, stable source_key)
  with oo as (
    select distinct on (source_key)
      'outlook:' || md5(
        coalesce(btrim(mailbox), '') || '|' ||
        coalesce(btrim(last_date), '') || '|' ||
        coalesce(btrim(first_date), '') || '|' ||
        coalesce(btrim(subject), '') || '|' ||
        coalesce(btrim(vessel_id), '')
      ) as source_key,
      left(btrim(subject), 500) as title,
      coalesce(nullif(btrim(last_date), '')::date, nullif(btrim(first_date), '')::date) as doc_date,
      left(nullif(btrim(sender_company), ''), 300) as sender_company,
      left(nullif(btrim(summary), ''), 4000) as summary,
      left(nullif(btrim(mailbox), ''), 320) as mailbox,
      left(coalesce(nullif(btrim(outlook_query), ''), 'subject:"' || btrim(subject) || '"'), 2000) as outlook_query
    from vessels.stg_emails
    where batch_id = p_batch_id and coalesce(btrim(saved_file_path), '') = ''
    order by source_key, row_no
  ),
  upserted as (
    insert into vessels.document (
      doc_kind, title, doc_date, path, sender_company, summary, mailbox, outlook_query, source_key, batch_id
    )
    select
      'outlook_only', title, doc_date, null, sender_company, summary, mailbox, outlook_query, source_key, p_batch_id
    from oo
    on conflict (source_key) do update
      set title = excluded.title,
          doc_date = excluded.doc_date,
          sender_company = excluded.sender_company,
          summary = coalesce(excluded.summary, vessels.document.summary),
          mailbox = excluded.mailbox,
          outlook_query = excluded.outlook_query,
          batch_id = p_batch_id
      where (
        vessels.document.title,
        vessels.document.doc_date,
        vessels.document.sender_company,
        vessels.document.summary,
        vessels.document.mailbox,
        vessels.document.outlook_query
      ) is distinct from (
        excluded.title,
        excluded.doc_date,
        excluded.sender_company,
        coalesce(excluded.summary, vessels.document.summary),
        excluded.mailbox,
        excluded.outlook_query
      )
    returning 1
  )
  select count(*) into v_docs_outlook_changed from upserted;

  -- 4. Upsert equipment (deterministic row_hash handles exact duplicate lines)
  with ranked as (
    select
      e.*,
      v.id as vessel_uuid,
      d.id as doc_uuid,
      row_number() over (
        partition by
          coalesce(e.source_file, 'vessel_equipment.csv'),
          btrim(e.vessel_id),
          coalesce(btrim(e.brand_manufacturer), ''),
          coalesce(btrim(e.product_family), ''),
          coalesce(btrim(e.equipment_family), ''),
          coalesce(btrim(e.model_or_part_no), ''),
          coalesce(btrim(e.qty), ''),
          coalesce(btrim(e.doc_date), ''),
          coalesce(btrim(e.doc_type), ''),
          coalesce(btrim(e.source_doc), ''),
          coalesce(btrim(e.evidence), ''),
          coalesce(btrim(e.source), '')
        order by e.row_no
      ) as occ_no
    from vessels.stg_equipment e
    join vessels.vessel v on v.vessel_key = btrim(e.vessel_id)
    left join vessels.document d on d.path = btrim(e.source_doc)
    where e.batch_id = p_batch_id
  ),
  shaped as (
    select
      vessel_uuid as vessel_id,
      nullif(btrim(brand_manufacturer), '') as brand_manufacturer,
      nullif(btrim(product_family), '') as product_family,
      nullif(btrim(equipment_family), '') as equipment_family,
      nullif(btrim(brand_confidence), '') as brand_confidence,
      nullif(btrim(classification_signal), '') as classification_signal,
      nullif(btrim(record_type), '') as record_type,
      nullif(btrim(model_or_part_no), '') as model_or_part_no,
      vessels.ves2_norm_part(model_or_part_no) as part_key,
      nullif(btrim(qty), '') as qty,
      nullif(btrim(doc_date), '')::date as doc_date,
      nullif(btrim(doc_type), '') as doc_type,
      nullif(btrim(evidence), '') as evidence,
      nullif(btrim(confidence), '') as confidence,
      nullif(btrim(shared_document_vessels), '')::integer as shared_document_vessels,
      doc_uuid as document_id,
      nullif(btrim(source), '') as source,
      md5(
        coalesce(source_file, 'vessel_equipment.csv') || '|' ||
        btrim(vessel_id) || '|' ||
        coalesce(btrim(brand_manufacturer), '') || '|' ||
        coalesce(btrim(product_family), '') || '|' ||
        coalesce(btrim(equipment_family), '') || '|' ||
        coalesce(btrim(model_or_part_no), '') || '|' ||
        coalesce(btrim(qty), '') || '|' ||
        coalesce(btrim(doc_date), '') || '|' ||
        coalesce(btrim(doc_type), '') || '|' ||
        coalesce(btrim(source_doc), '') || '|' ||
        coalesce(btrim(evidence), '') || '|' ||
        coalesce(btrim(source), '') || '|' ||
        occ_no::text
      ) as row_hash
    from ranked
  ),
  upserted as (
    insert into vessels.equipment (
      vessel_id, brand_manufacturer, product_family, equipment_family,
      brand_confidence, classification_signal, record_type, model_or_part_no,
      part_key, qty, doc_date, doc_type, evidence, confidence,
      shared_document_vessels, document_id, source, row_hash, batch_id
    )
    select
      vessel_id, brand_manufacturer, product_family, equipment_family,
      brand_confidence, classification_signal, record_type, model_or_part_no,
      part_key, qty, doc_date, doc_type, evidence, confidence,
      shared_document_vessels, document_id, source, row_hash, p_batch_id
    from shaped
    on conflict (row_hash) do update
      set brand_confidence = excluded.brand_confidence,
          classification_signal = excluded.classification_signal,
          record_type = excluded.record_type,
          part_key = excluded.part_key,
          confidence = excluded.confidence,
          shared_document_vessels = excluded.shared_document_vessels,
          document_id = excluded.document_id,
          batch_id = p_batch_id
      where (
        vessels.equipment.brand_confidence,
        vessels.equipment.classification_signal,
        vessels.equipment.record_type,
        vessels.equipment.part_key,
        vessels.equipment.confidence,
        vessels.equipment.shared_document_vessels,
        vessels.equipment.document_id
      ) is distinct from (
        excluded.brand_confidence,
        excluded.classification_signal,
        excluded.record_type,
        excluded.part_key,
        excluded.confidence,
        excluded.shared_document_vessels,
        excluded.document_id
      )
    returning 1
  )
  select count(*) into v_eq_changed from upserted;

  -- 5. Link vessels <-> documents
  with links as (
    select distinct v.id as vessel_id, d.id as document_id, 'equipment'::text as link_source
    from vessels.stg_equipment e
    join vessels.vessel v on v.vessel_key = btrim(e.vessel_id)
    join vessels.document d on d.path = btrim(e.source_doc)
    where e.batch_id = p_batch_id and coalesce(btrim(e.source_doc), '') <> ''
    union
    select distinct v.id, d.id, 'drawing'
    from vessels.stg_drawings dr
    join vessels.vessel v on v.vessel_key = btrim(dr.vessel_id)
    join vessels.document d on d.path = btrim(dr.drawing_path)
    where dr.batch_id = p_batch_id and coalesce(btrim(dr.vessel_id), '') <> ''
    union
    select distinct v.id, d.id, 'email'
    from vessels.stg_emails em
    join vessels.vessel v on v.vessel_key = btrim(em.vessel_id)
    join vessels.document d on d.path = btrim(em.saved_file_path)
    where em.batch_id = p_batch_id
      and coalesce(btrim(em.vessel_id), '') <> ''
      and coalesce(btrim(em.saved_file_path), '') <> ''
    union
    select distinct v.id, d.id, 'email'
    from vessels.stg_emails em
    join vessels.vessel v on v.vessel_key = btrim(em.vessel_id)
    join vessels.document d on d.source_key = (
      'outlook:' || md5(
        coalesce(btrim(em.mailbox), '') || '|' ||
        coalesce(btrim(em.last_date), '') || '|' ||
        coalesce(btrim(em.first_date), '') || '|' ||
        coalesce(btrim(em.subject), '') || '|' ||
        coalesce(btrim(em.vessel_id), '')
      )
    )
    where em.batch_id = p_batch_id
      and coalesce(btrim(em.vessel_id), '') <> ''
      and coalesce(btrim(em.saved_file_path), '') = ''
  ),
  ins as (
    insert into vessels.vessel_document (vessel_id, document_id, link_source)
    select vessel_id, document_id, link_source from links
    on conflict (vessel_id, document_id, link_source) do nothing
    returning 1
  )
  select count(*) into v_vdoc_inserted from ins;

  -- 6. Upsert organizations (counterpart + builder)
  with raw_orgs as (
    select btrim(s.vessel_id) as vk, btrim(x) as org_name, 'counterpart'::text as role
    from vessels.stg_vessels_summary s, lateral regexp_split_to_table(coalesce(s.counterpart_organization, ''), ';') x
    where s.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(d.vessel_id), btrim(x), 'counterpart'
    from vessels.stg_dropped_entries d, lateral regexp_split_to_table(coalesce(d.counterpart_organization, ''), ';') x
    where d.batch_id = p_batch_id and btrim(x) <> ''
    union all
    select btrim(vessel_id), btrim(builder_shipyard), 'builder'
    from vessels.stg_vessels_summary
    where batch_id = p_batch_id and coalesce(btrim(builder_shipyard), '') <> ''
    union all
    select btrim(vessel_id), btrim(builder_shipyard), 'builder'
    from vessels.stg_dropped_entries
    where batch_id = p_batch_id and coalesce(btrim(builder_shipyard), '') <> ''
  ),
  dedup as (
    select distinct on (v.id, vessels.ves2_norm_org(r.org_name), r.role)
      v.id as vessel_id,
      r.org_name,
      vessels.ves2_norm_org(r.org_name) as org_norm,
      r.role
    from raw_orgs r
    join vessels.vessel v on v.vessel_key = r.vk
    where vessels.ves2_norm_org(r.org_name) <> ''
    order by v.id, vessels.ves2_norm_org(r.org_name), r.role, length(r.org_name) desc, r.org_name
  ),
  upserted as (
    insert into vessels.vessel_org (vessel_id, org_name, org_norm, role, batch_id)
    select vessel_id, org_name, org_norm, role, p_batch_id
    from dedup
    on conflict (vessel_id, org_norm, role) do update
      set org_name = excluded.org_name,
          batch_id = p_batch_id
      where vessels.vessel_org.org_name is distinct from excluded.org_name
    returning 1
  )
  select count(*) into v_orgs_changed from upserted;

  -- 7. Upsert contacts (strip any item failing the email/phone check)
  with raw_contacts as (
    select distinct v.id as vessel_id, btrim(x) as contact_text
    from vessels.stg_vessels_summary s
    join vessels.vessel v on v.vessel_key = btrim(s.vessel_id)
    cross join lateral regexp_split_to_table(coalesce(s.contacts, ''), '[;|]') x
    where s.batch_id = p_batch_id
      and btrim(x) <> ''
      and normalize(btrim(x), NFKC) !~ '@'
      and vessels.contact_text_has_phone(btrim(x)) = false
  ),
  ins as (
    insert into vessels.vessel_contact (vessel_id, contact_text, batch_id)
    select vessel_id, contact_text, p_batch_id from raw_contacts
    on conflict (vessel_id, contact_text) do nothing
    returning 1
  )
  select count(*) into v_contacts_inserted from ins;

  -- 8. Upsert possible duplicates (information only, never auto-merged, preserves staff decisions)
  with pairs as (
    select distinct on (least(va.id, vb.id), greatest(va.id, vb.id))
      least(va.id, vb.id) as vessel_id_a,
      greatest(va.id, vb.id) as vessel_id_b,
      nullif(btrim(p.reason), '') as reason,
      case lower(btrim(coalesce(p.decision, '')))
        when 'merge' then 'merge'
        when 'keep_separate' then 'keep_separate'
        when 'not_duplicate' then 'not_duplicate'
        else null
      end as decision
    from vessels.stg_possible_duplicates p
    join vessels.vessel va on va.vessel_key = btrim(p.vessel_id_a)
    join vessels.vessel vb on vb.vessel_key = btrim(p.vessel_id_b)
    where p.batch_id = p_batch_id and va.id <> vb.id
    order by least(va.id, vb.id), greatest(va.id, vb.id), p.row_no
  ),
  upserted as (
    insert into vessels.possible_duplicate (vessel_id_a, vessel_id_b, reason, decision, batch_id)
    select vessel_id_a, vessel_id_b, reason, decision, p_batch_id
    from pairs
    on conflict (vessel_id_a, vessel_id_b) do update
      set reason = excluded.reason,
          decision = coalesce(vessels.possible_duplicate.decision, excluded.decision),
          batch_id = p_batch_id
      where (
        vessels.possible_duplicate.reason,
        vessels.possible_duplicate.decision
      ) is distinct from (
        excluded.reason,
        coalesce(vessels.possible_duplicate.decision, excluded.decision)
      )
    returning 1
  )
  select count(*) into v_dups_changed from upserted;

  -- 9. Upsert vessel_key_redirect from cleanup_log
  with redirs as (
    select distinct on (btrim(c.source_id))
      btrim(c.source_id) as old_key,
      v.id as vessel_id,
      case lower(btrim(c.action))
        when 'merge' then 'merge'
        when 'recover-hull' then 'hull_recovery'
        when 'hull_recovery' then 'hull_recovery'
        when 'rename' then 'rename'
        when 'drop' then 'drop'
        else null
      end as action
    from vessels.stg_cleanup_log c
    join vessels.vessel v on v.vessel_key = btrim(c.target_id)
    where c.batch_id = p_batch_id
      and coalesce(btrim(c.source_id), '') <> ''
      and coalesce(btrim(c.target_id), '') <> ''
      and btrim(c.source_id) <> btrim(c.target_id)
      and lower(btrim(coalesce(c.action, ''))) in ('merge','recover-hull','hull_recovery','rename','drop')
    order by btrim(c.source_id), c.row_no desc
  ),
  upserted as (
    insert into vessels.vessel_key_redirect (old_key, vessel_id, action, batch_id)
    select old_key, vessel_id, action, p_batch_id
    from redirs
    on conflict (old_key) do update
      set vessel_id = excluded.vessel_id,
          action = excluded.action,
          batch_id = p_batch_id
      where (vessels.vessel_key_redirect.vessel_id, vessels.vessel_key_redirect.action)
            is distinct from (excluded.vessel_id, excluded.action)
    returning 1
  )
  select count(*) into v_redirs_changed from upserted;

  v_summary := jsonb_build_object(
    'validated', v_val,
    'changes', jsonb_build_object(
      'vessels_changed', v_vessels_changed,
      'aliases_changed', v_aliases_changed,
      'aliases_removed', v_aliases_removed,
      'docs_path_changed', v_docs_path_changed,
      'docs_outlook_changed', v_docs_outlook_changed,
      'equipment_changed', v_eq_changed,
      'vessel_documents_inserted', v_vdoc_inserted,
      'orgs_changed', v_orgs_changed,
      'contacts_inserted', v_contacts_inserted,
      'contacts_stripped', v_contacts_stripped,
      'possible_duplicates_changed', v_dups_changed,
      'redirects_changed', v_redirs_changed
    ),
    'live_counts', jsonb_build_object(
      'vessel', (select count(*) from vessels.vessel),
      'vessel_active', (select count(*) from vessels.vessel where not is_dropped),
      'vessel_dropped', (select count(*) from vessels.vessel where is_dropped),
      'vessel_alias', (select count(*) from vessels.vessel_alias),
      'document', (select count(*) from vessels.document),
      'document_outlook_only', (select count(*) from vessels.document where doc_kind = 'outlook_only'),
      'equipment', (select count(*) from vessels.equipment),
      'vessel_document', (select count(*) from vessels.vessel_document),
      'vessel_org', (select count(*) from vessels.vessel_org),
      'vessel_contact', (select count(*) from vessels.vessel_contact),
      'possible_duplicate', (select count(*) from vessels.possible_duplicate),
      'vessel_key_redirect', (select count(*) from vessels.vessel_key_redirect)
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
-- Roll back one import batch. Preserves staff-owned rows (origin = 'staff'
-- and possible_duplicate rows with a staff decision).
-- ---------------------------------------------------------------------------
create or replace function vessels.ves2_rollback_batch(p_batch_id uuid)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_redirs integer := 0;
  v_dups integer := 0;
  v_contacts integer := 0;
  v_orgs integer := 0;
  v_eq integer := 0;
  v_aliases integer := 0;
  v_docs integer := 0;
  v_vessels integer := 0;
  v_vessels_kept integer := 0;
begin
  if not exists (select 1 from vessels.import_batch where id = p_batch_id) then
    raise exception 'Import batch % not found', p_batch_id;
  end if;

  -- Vessels staff edited (staff_edited_at set) are kept, with their children.
  delete from vessels.vessel_key_redirect r
  where r.batch_id = p_batch_id
    and not exists (select 1 from vessels.vessel v where v.id = r.vessel_id and v.staff_edited_at is not null);
  get diagnostics v_redirs = row_count;

  delete from vessels.possible_duplicate d
  where d.batch_id = p_batch_id and d.decision is null
    and not exists (select 1 from vessels.vessel v where v.id in (d.vessel_id_a, d.vessel_id_b) and v.staff_edited_at is not null);
  get diagnostics v_dups = row_count;

  delete from vessels.vessel_contact c
  where c.batch_id = p_batch_id
    and not exists (select 1 from vessels.vessel v where v.id = c.vessel_id and v.staff_edited_at is not null);
  get diagnostics v_contacts = row_count;

  delete from vessels.vessel_org o
  where o.batch_id = p_batch_id
    and not exists (select 1 from vessels.vessel v where v.id = o.vessel_id and v.staff_edited_at is not null);
  get diagnostics v_orgs = row_count;

  delete from vessels.equipment e
  where e.batch_id = p_batch_id
    and not exists (select 1 from vessels.vessel v where v.id = e.vessel_id and v.staff_edited_at is not null);
  get diagnostics v_eq = row_count;

  delete from vessels.vessel_alias a
  where a.batch_id = p_batch_id and a.origin = 'import'
    and not exists (select 1 from vessels.vessel v where v.id = a.vessel_id and v.staff_edited_at is not null);
  get diagnostics v_aliases = row_count;

  delete from vessels.document d
  where d.batch_id = p_batch_id
    and not exists (select 1 from vessels.equipment e where e.document_id = d.id)
    and not exists (select 1 from vessels.vessel_ref r where r.source_document_id = d.id and r.origin = 'staff')
    and not exists (
      select 1 from vessels.vessel_document vd
      join vessels.vessel v on v.id = vd.vessel_id
      where vd.document_id = d.id and v.staff_edited_at is not null
    );
  get diagnostics v_docs = row_count;

  -- Do not delete a vessel if staff edited it (staff_edited_at set) or staff
-- have attached an alias, ref, or duplicate decision.
  with protected as (
    select vessel_id as id from vessels.vessel_alias where origin = 'staff'
    union select vessel_id from vessels.vessel_ref where origin = 'staff' and vessel_id is not null
    union select vessel_id_a from vessels.possible_duplicate where decision is not null
    union select vessel_id_b from vessels.possible_duplicate where decision is not null
    union select id from vessels.vessel where staff_edited_at is not null
  )
  select count(*) into v_vessels_kept
  from vessels.vessel v
  where v.batch_id = p_batch_id and v.id in (select id from protected);

  with protected as (
    select vessel_id as id from vessels.vessel_alias where origin = 'staff'
    union select vessel_id from vessels.vessel_ref where origin = 'staff' and vessel_id is not null
    union select vessel_id_a from vessels.possible_duplicate where decision is not null
    union select vessel_id_b from vessels.possible_duplicate where decision is not null
    union select id from vessels.vessel where staff_edited_at is not null
  )
  delete from vessels.vessel v
  where v.batch_id = p_batch_id and v.id not in (select id from protected);
  get diagnostics v_vessels = row_count;

  update vessels.import_batch
     set status = 'rolled_back',
         finished_at = now()
   where id = p_batch_id;

  return jsonb_build_object(
    'batch_id', p_batch_id,
    'vessels_deleted', v_vessels,
    'vessels_kept_for_staff_rows', v_vessels_kept,
    'documents_deleted', v_docs,
    'equipment_deleted', v_eq,
    'aliases_deleted', v_aliases,
    'orgs_deleted', v_orgs,
    'contacts_deleted', v_contacts,
    'possible_duplicates_deleted', v_dups,
    'redirects_deleted', v_redirs
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Function permissions: explicit REVOKE from PUBLIC, anon, authenticated.
-- Only service_role (and the owner / SQL editor) may call V2 functions.
-- ---------------------------------------------------------------------------
revoke execute on function vessels.ves2_norm_alias(text) from public, anon, authenticated;
revoke execute on function vessels.ves2_norm_org(text) from public, anon, authenticated;
revoke execute on function vessels.ves2_norm_part(text) from public, anon, authenticated;
revoke execute on function vessels.ves2_validate_batch(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves2_apply_batch(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves2_rollback_batch(uuid) from public, anon, authenticated;

grant execute on function vessels.ves2_norm_alias(text) to service_role;
grant execute on function vessels.ves2_norm_org(text) to service_role;
grant execute on function vessels.ves2_norm_part(text) to service_role;
grant execute on function vessels.ves2_validate_batch(uuid, jsonb) to service_role;
grant execute on function vessels.ves2_apply_batch(uuid, jsonb) to service_role;
grant execute on function vessels.ves2_rollback_batch(uuid) to service_role;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 6 V2 functions, none executable by PUBLIC, anon, or authenticated.
select p.proname as function_name,
       has_function_privilege('anon', p.oid, 'execute') as anon_exec,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated_exec,
       has_function_privilege('service_role', p.oid, 'execute') as service_role_exec
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'vessels' and p.proname like 'ves2_%'
order by p.proname;
