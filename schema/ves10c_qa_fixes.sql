-- =============================================================================
-- VESSELS V10c - Parked V8b, V9, and V10b QA fixes
--
-- Additive on top of V1-V10b (ves10_refresh, ves10_stage_cleanup, ves10b_labels).
--   * V9-6 + MF-2: saved_document returns its own masked title and
--     missing_since_batch / moved_or_removed flag; enforces same-vessel link.
--   * V9-3 / SF-3: strips internal double quotes in subject:"..." Outlook
--     queries identically in SQL (ves2_apply_batch + vessel_detail) and JS.
--   * SF-2: document_count matches documents_total (distinct visible documents
--     with the same NOT EXISTS filter as the document list).
--   * SF-4 (V9-2): check_saved_document() rejects modifying a referenced target
--     document away from doc_kind = 'email' (or blanking path / changing id).
--   * SF-5: revokes EXECUTE on vessels.ves10_size_headroom(bigint) from
--     service_role, matching V10b's service_role lockdown.
--   * V8b-a/b/c: aligns SQL & JS SharePoint library-map validation (C-collation
--     ASCII case folding, JSON null map, strict prefixes) and fixes the
--     2,000-char raw cut in vessels.mask_contact_text.
-- Rollback: schema/ves10c_qa_fixes_rollback.sql restores V10b exactly.
-- =============================================================================

begin;

set local lock_timeout = '10s';

-- ---------------------------------------------------------------------------
-- 1. SF-5: Revoke EXECUTE on vessels.ves10_size_headroom from service_role
-- ---------------------------------------------------------------------------
revoke execute on function vessels.ves10_size_headroom(bigint) from service_role;

-- ---------------------------------------------------------------------------
-- 2. SF-4 (V9-2) & V9-6: Saved-email target guard and same-vessel invariant
-- ---------------------------------------------------------------------------
create or replace function vessels.check_saved_document()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $chk$
begin
  -- SF-4: Block modifying a document referenced by any saved_document_id away
  -- from a valid saved email target.
  if tg_op = 'UPDATE'
     and exists (select 1 from vessels.document ref where ref.saved_document_id = old.id)
     and (
       new.id is distinct from old.id
       or new.doc_kind is distinct from 'email'
       or new.path is null
       or btrim(new.path) = ''
     ) then
    raise exception 'Cannot modify document referenced by saved_document_id: target must remain a saved email with a path'
      using errcode = '23514';
  end if;

  if new.saved_document_id is not null then
    if not exists (
      select 1 from vessels.document d
      where d.id = new.saved_document_id
        and d.doc_kind = 'email'
        and d.path is not null
        and btrim(d.path) <> ''
    ) then
      raise exception 'saved_document_id must point to a saved email document with a path'
        using errcode = '23514';
    end if;

    -- V9-6: Require the saved email to share a vessel with the Outlook row.
    if not exists (
      select 1
      from vessels.vessel_document vd_out
      join vessels.vessel_document vd_saved
        on vd_saved.vessel_id = vd_out.vessel_id
      where vd_out.document_id = new.id
        and vd_saved.document_id = new.saved_document_id
    ) then
      raise exception 'saved_document_id must point to a saved email linked to the same vessel'
        using errcode = '23514';
    end if;
  end if;
  return new;
end;
$chk$;

revoke execute on function vessels.check_saved_document() from public, anon, authenticated, service_role;

drop trigger if exists document_saved_document_check on vessels.document;
create trigger document_saved_document_check
  before insert or update of id, saved_document_id, doc_kind, path on vessels.document
  for each row execute function vessels.check_saved_document();

create or replace function vessels.guard_saved_document_vessel_link()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $vlg$
declare
  v_bad uuid;
begin
  select od.id into v_bad
  from vessels.document od
  where od.saved_document_id is not null
    and (od.id = old.document_id or od.saved_document_id = old.document_id)
    and not exists (
      select 1
      from (
        select vd.vessel_id, vd.document_id
        from vessels.vessel_document vd
        where vd.document_id = od.id
          and not (vd.vessel_id = old.vessel_id and vd.document_id = old.document_id and vd.link_source = old.link_source)
        union all
        select new.vessel_id, new.document_id
        where tg_op = 'UPDATE' and new.document_id = od.id
      ) out_v
      join (
        select vd.vessel_id, vd.document_id
        from vessels.vessel_document vd
        where vd.document_id = od.saved_document_id
          and not (vd.vessel_id = old.vessel_id and vd.document_id = old.document_id and vd.link_source = old.link_source)
        union all
        select new.vessel_id, new.document_id
        where tg_op = 'UPDATE' and new.document_id = od.saved_document_id
      ) saved_v
        on saved_v.vessel_id = out_v.vessel_id
    )
  limit 1;

  if v_bad is not null then
    raise exception 'Cannot remove or move vessel link: Outlook document % and its saved_document_id must share a vessel', v_bad
      using errcode = '23514';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$vlg$;

revoke execute on function vessels.guard_saved_document_vessel_link() from public, anon, authenticated, service_role;

drop trigger if exists vessel_document_saved_link_guard on vessels.vessel_document;
create trigger vessel_document_saved_link_guard
  before delete or update of vessel_id, document_id on vessels.vessel_document
  for each row execute function vessels.guard_saved_document_vessel_link();

-- ---------------------------------------------------------------------------
-- 3. V9-3 / SF-3: Strip internal double quotes in subject:"..." Outlook queries
-- ---------------------------------------------------------------------------
create or replace function vessels.normalize_outlook_query(
  p_query text,
  p_subject text default null
)
returns text
language plpgsql
immutable
security invoker
set search_path = pg_catalog, pg_temp
as $oq$
declare
  v_q text := nullif(btrim(p_query), '');
  v_s text;
  v_inner text;
begin
  if v_q is not null then
    if v_q ~* '^subject:".*"$' then
      v_inner := substr(v_q, 10, length(v_q) - 10);
      return 'subject:"' || replace(v_inner, '"', '') || '"';
    end if;
    return v_q;
  end if;
  v_s := nullif(btrim(p_subject), '');
  if v_s is null then
    return null;
  end if;
  return 'subject:"' || replace(v_s, '"', '') || '"';
end;
$oq$;

revoke execute on function vessels.normalize_outlook_query(text, text) from public, anon, service_role;
grant execute on function vessels.normalize_outlook_query(text, text) to authenticated;

-- Redefine ves2_apply_batch in place (without editing historical ves2_import.sql)
-- so newly imported Outlook-only rows store quote-stripped subject:"..." queries.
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
      left(vessels.normalize_outlook_query(outlook_query, subject), 2000) as outlook_query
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

revoke execute on function vessels.ves2_apply_batch(uuid, jsonb) from public, anon, authenticated;
grant execute on function vessels.ves2_apply_batch(uuid, jsonb) to service_role;

-- ---------------------------------------------------------------------------
-- 4. V8b-a & V8b-b: SharePoint library map validation (C collation, JSON null,
--    strict prefix checks)
-- ---------------------------------------------------------------------------
create or replace function vessels.valid_sharepoint_library_map(p_map jsonb)
returns boolean
language plpgsql
immutable
security invoker
set search_path = pg_catalog, pg_temp
as $valid$
declare
  e jsonb;
  v_library text;
  v_prefix text;
  v_folded text;
  v_seen text[] := array[]::text[];
  v_ws text := '[' || chr(9) || '-' || chr(13) || chr(32) || chr(133) || chr(160)
    || chr(5760) || chr(8192) || '-' || chr(8202) || chr(8232) || chr(8233)
    || chr(8239) || chr(8287) || chr(12288) || chr(65279) || ']';
  v_ctrl text := '[' || chr(1) || '-' || chr(31) || chr(127) || '-' || chr(159)
    || chr(8232) || chr(8233) || ']';
begin
  if p_map is null or jsonb_typeof(p_map) = 'null' then
    return true;
  end if;
  if jsonb_typeof(p_map) <> 'array' then
    return false;
  end if;
  if jsonb_array_length(p_map) > 50 then
    return false;
  end if;

  for e in select value from jsonb_array_elements(p_map) loop
    if jsonb_typeof(e) <> 'object' then
      return false;
    end if;
    -- Require the exact keys so a misspelled key cannot silently disable a link.
    if not (e ? 'prefix' and e ? 'site_path' and e ? 'library_segment')
       or exists (select 1 from jsonb_object_keys(e) k
                  where k not in ('prefix', 'site_path', 'library_segment')) then
      return false;
    end if;
    if jsonb_typeof(e->'prefix') <> 'string' then
      return false;
    end if;
    v_prefix := e->>'prefix';
    if v_prefix = '' or regexp_replace(v_prefix, v_ws, '', 'g') = ''
       or v_prefix ~ ('^' || v_ws) or v_prefix ~ (v_ws || '$')
       or strpos(v_prefix, '/') > 0 or strpos(v_prefix, chr(92)) > 0
       or v_prefix in ('.', '..')
       or v_prefix ~ '^[A-Za-z][A-Za-z0-9+.-]*:'
       or v_prefix ~ v_ctrl then
      return false;
    end if;
    -- ASCII-only case folding (C collation) matches JS so non-ASCII pairs like
    -- Turkish İ and i̇ are handled identically on both sides.
    v_folded := lower(v_prefix collate "C");
    if v_folded = any(v_seen) then
      return false;
    end if;
    v_seen := array_append(v_seen, v_folded);
    if jsonb_typeof(e->'site_path') <> 'string'
       or (e->>'site_path') !~ '^(sites|teams)/[A-Za-z0-9_-][A-Za-z0-9._-]*$' then
      return false;
    end if;
    if jsonb_typeof(e->'library_segment') = 'string' then
      v_library := e->>'library_segment';
      if v_library = '' or regexp_replace(v_library, v_ws, '', 'g') = ''
         or v_library ~ v_ctrl
         or strpos(v_library, '/') > 0 or strpos(v_library, chr(92)) > 0
         or v_library in ('.', '..') then
        return false;
      end if;
    elsif jsonb_typeof(e->'library_segment') <> 'null' then
      return false;
    end if;
  end loop;
  return true;
end;
$valid$;

revoke execute on function vessels.valid_sharepoint_library_map(jsonb) from public, anon, service_role;
grant execute on function vessels.valid_sharepoint_library_map(jsonb) to authenticated;

alter table vessels.app_setting drop constraint if exists app_setting_sharepoint_map;
alter table vessels.app_setting add constraint app_setting_sharepoint_map check (
  sharepoint_library_map is null or jsonb_typeof(sharepoint_library_map) in ('array', 'null')
);

alter table vessels.app_setting drop constraint if exists app_setting_sharepoint_map_entries;
alter table vessels.app_setting add constraint app_setting_sharepoint_map_entries
  check (vessels.valid_sharepoint_library_map(sharepoint_library_map));

-- ---------------------------------------------------------------------------
-- 5. V8b-c: Contact masking fix at the 2,000-character raw cut
-- ---------------------------------------------------------------------------
create or replace function vessels.mask_contact_text(
  p_text text,
  p_limit integer default 500
)
returns text
language plpgsql
immutable
security invoker
set search_path = pg_catalog, pg_temp
as $mask$
declare
  v_work text;
  v_out text;
  v_rest text;
  v_pos integer;
  v_candidate text;
  v_before text;
  v_tokens text[];
  v_seps text[];
  v_tail text;
  v_digits text;
  v_pending text;
  v_sep text;
  v_i integer;
  v_j integer;
  v_n integer;
  v_count integer;
  v_keep boolean;
  v_whole_phone boolean;
  v_parts text[];
  v_delim text;
  v_dcode integer;
  v_k integer;
  v_cut text;
  v_removed text := '';
  v_cross text;
  v_after text := '';
  v_unbroken boolean := false;
  v_phone_pat constant text := '(?:\+[[:space:]]*\(?)?(?:\()?[0-9]+(?:(?:[[:space:]]*[-./–—_,][[:space:]]*|[[:space:]]+|\)[[:space:]]*\(?[[:space:]]*|[[:space:]]+\([[:space:]]*)[0-9]+)*';
begin
  if p_text is null then
    return null;
  end if;
    v_work := left(p_text, 2000);
    if length(p_text) > 2000 then
      v_after := substr(p_text, 2001, 200);
      if regexp_replace(v_work, '^[[:space:]]+', '') !~ '[[:space:]]'
         and regexp_replace(v_work, '^[[:space:]]+', '') <> '' then
        -- Retain one bounded unbroken token; it is masked below and ends in an ellipsis.
        v_unbroken := true;
        v_work := regexp_replace(v_work, '^[[:space:]]+', '');
      elsif substr(p_text, 2001, 1) !~ '[[:space:]]' then
        v_removed := coalesce(substring(v_work from '([^[:space:]]+)$'), '');
        v_work := regexp_replace(v_work, '[^[:space:]]+$', '');
      end if;
    end if;
    v_work := normalize(v_work, NFKC);
    v_work := regexp_replace(v_work,
      '[^[:space:]<>(),;:@"\[\]]+@[[:alnum:]_-]+(?:[.][[:alnum:]_-]+)+',
      '[email]', 'g');
    -- Spelled-out emails need a written "dot <tld>" or a common TLD after a literal dot.
    v_work := regexp_replace(v_work,
      '[[:alnum:]._%+-]+[[:space:]]*(?:\(at\)|\[at\]|[[:space:]]at[[:space:]])[[:space:]]*[[:alnum:]-]+(?:[[:space:]]*(?:\(dot\)|\[dot\]|[[:space:]]dot[[:space:]]|[.])[[:space:]]*[[:alnum:]-]+)*?[[:space:]]*(?:\(dot\)|\[dot\]|[[:space:]]dot[[:space:]])[[:space:]]*[A-Za-z]{2,24}\M(?:[[:space:]]*(?:\(dot\)|\[dot\]|[[:space:]]dot[[:space:]]|[.])[[:space:]]*[A-Za-z]{2,24}\M)*',
      '[email]', 'gi');
    v_work := regexp_replace(v_work,
      '[[:alnum:]._%+-]+[[:space:]]*(?:\(at\)|\[at\]|[[:space:]]at[[:space:]])[[:space:]]*[[:alnum:]-]+(?:[.][[:alnum:]-]+)*[.](?:com|org|net|edu|gov|mil|int|info|biz|io|co|us|uk|ca|au|de|fr|es|it|nl|be|ch|se|no|dk|fi|jp|cn|in|br|mx|sg|hk|nz|ie|lu|pl|pt|gr|tr|ae|sa|za|kr|tw|ru|ua|il|app|dev|email|online|site|tech|xyz|me|tv|eu|at|ly|io)\M',
      '[email]', 'gi');
    v_out := '';
    -- Mark every candidate once, using a character absent from this input.
    -- The resulting array alternates between unchanged text and numeric candidates.
    if v_work ~ '[0-9]' then
      v_dcode := 1;
      v_delim := chr(v_dcode);
      while strpos(v_work, v_delim) > 0 or v_delim = ',' loop
        v_dcode := v_dcode + 1;
        v_delim := chr(v_dcode);
      end loop;
      v_parts := string_to_array(
        regexp_replace(v_work, '(' || v_phone_pat || ')', v_delim || '\1' || v_delim, 'g'),
        v_delim);
    end if;
    for v_k in 1 .. coalesce(cardinality(v_parts), 0) / 2 loop
      v_candidate := v_parts[2 * v_k];
      v_out := v_out || v_parts[2 * v_k - 1];
      v_before := v_out;
      -- Split into digit groups while retaining separators, without a loop per group.
      if v_candidate !~ '[^0-9]' then
        v_tokens := array[v_candidate];
        v_seps := array[''];
      else
        select array_agg(m[1] order by ord), array_agg(m[2] order by ord)
          into v_seps, v_tokens
          from regexp_matches(v_candidate, '([^0-9]*)([0-9]+)', 'g') with ordinality as q(m, ord);
      end if;
      v_n := cardinality(v_tokens);
      v_whole_phone := coalesce(
        v_candidate ~ '^\+'
        or v_candidate ~ '^\([0-9]{2,4}\)'
        or v_candidate ~ '^[0-9]{3}[-. /]?[0-9]{3}[-. /][0-9]{4}$'
        or v_candidate ~ '^1[-. ][0-9]{3}[-. ][0-9]{3}[-. ][0-9]{4}$', false);

      v_pending := '';
      v_i := 1;
      while v_i <= v_n + 1 loop
        v_keep := false;
        v_count := 1;
        if v_i <= v_n and (not v_whole_phone or v_candidate !~ '^[+(]') then
          if v_i = 1 and v_seps[1] = ''
             and right(v_before, 40) ~* '(^|[^[:alnum:]])(?:P/N|PO|PN|NSN|Part|Invoice|Inv|Quote|Drawing)[[:space:]]*(?:[#:][[:space:]]*)?$' then
            v_keep := true;
            v_count := 1;
            while v_count < v_n
                  and v_seps[v_count+1] !~ '[[:space:]()]' loop
              -- Stop at a comma unless this is a thousands-formatted number.
              exit when v_seps[v_count+1] = ','
                   and not (length(v_tokens[1]) <= 3 and length(v_tokens[v_count+1]) = 3);
              v_count := v_count + 1;
            end loop;
          elsif v_i + 2 <= v_n
             and v_seps[v_i+1] in ('.', '/', '-')
             and v_seps[v_i+2] = v_seps[v_i+1]
             and (
               (length(v_tokens[v_i]) = 4 and v_tokens[v_i] ~ '^(19|20)'
                and length(v_tokens[v_i+1]) between 1 and 2
                and length(v_tokens[v_i+2]) between 1 and 2
                and v_tokens[v_i+1]::integer between 1 and 12
                and v_tokens[v_i+2]::integer between 1 and 31)
               or
               (length(v_tokens[v_i]) between 1 and 2
                and length(v_tokens[v_i+1]) between 1 and 2
                and length(v_tokens[v_i+2]) = 4 and v_tokens[v_i+2] ~ '^(19|20)'
                and (
                  (v_tokens[v_i]::integer between 1 and 31
                   and v_tokens[v_i+1]::integer between 1 and 12)
                  or
                  (v_tokens[v_i]::integer between 1 and 12
                   and v_tokens[v_i+1]::integer between 1 and 31)
                ))
             ) then
            v_keep := true;
            v_count := 3;
          elsif v_i = 1 and length(v_tokens[1]) = 7
             and v_before ~* '(^|[^[:alnum:]])(?:IMO|hull)[[:space:]_:#.\-]*(?:no\.?|number|num\.?)?[[:space:]_:#.]*$' then
            v_keep := true;
          elsif v_i < v_n
             and v_tokens[v_i] ~ '^(19|20)[0-9]{2}$'
             and (
               (v_tokens[v_i+1] ~ '^(19|20)[0-9]{2}$'
                and v_seps[v_i+1] ~ '^([[:space:]]*[-–—/][[:space:]]*|[[:space:]]+)$')
               or
               (v_tokens[v_i+1] ~ '^[0-9]{2}$'
                and v_seps[v_i+1] ~ '^[[:space:]]*[-–—][[:space:]]*$')
             ) then
            v_keep := true;
            v_count := 2;
          end if;
        end if;

        if v_i = v_n + 1 or v_keep then
          if v_pending <> '' then
            v_digits := regexp_replace(v_pending, '[^0-9]', '', 'g');
            if length(v_digits) >= 10
               or length(v_digits) = 7
               or (length(v_digits) >= 7 and v_pending ~ '[^0-9]') then
              v_out := v_out || '[phone]';
            else
              v_out := v_out || v_pending;
            end if;
            v_pending := '';
          end if;
          exit when v_i = v_n + 1;
          for v_j in v_i .. v_i + v_count - 1 loop
            v_out := v_out || v_seps[v_j] || v_tokens[v_j];
          end loop;
          v_i := v_i + v_count;
          continue;
        end if;

        if v_pending = '' then
          v_sep := v_seps[v_i];
          if left(v_sep, 1) = '+'
             or (v_sep = '(' and v_i < v_n and left(v_seps[v_i+1], 1) = ')') then
            v_pending := v_sep || v_tokens[v_i];
          else
            v_out := v_out || v_sep;
            v_pending := v_tokens[v_i];
          end if;
        else
          v_pending := v_pending || v_seps[v_i] || v_tokens[v_i];
        end if;
        v_i := v_i + 1;
      end loop;
    end loop;
    v_out := v_out || case when v_parts is null then v_work else v_parts[cardinality(v_parts)] end;

  -- At the 2,000-character raw cut, the remaining tail may still be part of
  -- a multiword email or phone number. Complete contacts are already masked.
  if length(p_text) > 2000 then
    v_out := regexp_replace(v_out, '[[:space:]]+$', '');

    -- Remove the preceding name when the discarded boundary starts an email marker.
    if not v_unbroken then
      v_cross := normalize(v_removed || coalesce(substring(v_after from '^([^[:space:]]+)'), ''), NFKC);
      if (v_removed <> '' and (
           v_cross ~* '^at$'
           or lower(v_removed) = 'at'
           or v_cross ~* '^(?:@|[\[(]at[\])])'
         ))
         or (v_removed = ''
             and normalize(v_after, NFKC) ~* '^[[:space:]]*(?:at(?:[[:space:]]|$)|[\[(]at[\])]|@)')
      then
        v_out := regexp_replace(v_out, '[[:alnum:]._%+-]+$', '');
        v_out := regexp_replace(v_out, '[[:space:]]+$', '');
      end if;
    else
      -- Mask an unfinished email at the end of an unbroken token.
      v_out := regexp_replace(v_out,
        '[[:alnum:]._%+-]*(?:@|[(]at[)]|[[]at[]]).*$', '[email]', 'i');
    end if;
    v_out := regexp_replace(v_out,
      '[[:alnum:]._%+-]+(?:[[:space:]]*(?:[(]at[)]|[[]at[]])|[[:space:]]+at(?=[[:space:]]|$))[[:space:]]*(?:[[:alnum:]_-]+[.]?(?:(?:[[:space:]]*(?:[.]|[(]dot[)]|[[]dot[]])|[[:space:]]+dot)[[:space:]]*[[:alnum:]_-]*)*)?[[:space:]]*$',
      '', 'gi');
    -- Preserve the accepted exception for a labeled identifier at the boundary.
    if v_out !~* '(^|[^[:alnum:]])(?:P/N|PO|PN|NSN|Part|Invoice|Inv|Quote|Drawing)[[:space:]]*(?:[#:][[:space:]]*)?[0-9][0-9.,/-]*$' then
      v_out := regexp_replace(v_out,
        '(?:[+][[:space:]]*)?[(]?[0-9][0-9[:space:].,/–—_(),-]*$|[+][[:space:]]*$|[(][[:space:]]*$',
        '', 'g');
    end if;
    v_out := regexp_replace(v_out, '[[:space:]]+$', '');
    if v_unbroken and v_out = '' then
      v_out := '[phone]';
    end if;
  end if;

  if length(p_text) <= 2000 and v_out = normalize(p_text, NFKC) then
    v_out := p_text;
  end if;

  if v_unbroken and (p_limit is null or length(v_out) <= p_limit) then
    if p_limit is not null and length(v_out) = p_limit then
      if p_limit <= 0 then
        v_out := '';
      elsif p_limit = 1 then
        v_out := '…';
      else
        v_cut := left(v_out, p_limit - 1);
        -- Do not leave a partial masking token.
        if v_cut ~ '[[][a-z]*$' then
          v_cut := regexp_replace(v_cut, '[[][a-z]*$', '');
        end if;
        v_out := v_cut || '…';
      end if;
    else
      v_out := v_out || '…';
    end if;
  elsif p_limit is not null and length(v_out) > p_limit then
    if substr(v_out, p_limit + 1, 1) ~ '[[:space:]]' then
      v_cut := left(v_out, p_limit);
    else
      v_cut := regexp_replace(left(v_out, p_limit), '[^[:space:]]+$', '');
    end if;
    v_cut := regexp_replace(v_cut, '[[:space:]]+$', '');

    -- No usable whitespace: shorten the already-masked text and mark the cut.
    if v_cut = '' and p_limit > 0 then
      v_cut := ltrim(v_out);
      if p_limit = 1 then
        v_cut := '…';
      else
        v_cut := left(v_cut, p_limit - 1);
        -- Do not leave half of a masking token at the end.
        if v_cut ~ '[[][a-z]*$' and
           (left('[email]', length(substring(v_cut from '[[][a-z]*$'))) = substring(v_cut from '[[][a-z]*$')
            or left('[phone]', length(substring(v_cut from '[[][a-z]*$'))) = substring(v_cut from '[[][a-z]*$')) then
          v_cut := regexp_replace(v_cut, '[[][a-z]*$', '');
        end if;
        v_cut := rtrim(v_cut) || '…';
      end if;
    end if;
    v_out := v_cut;
  end if;
  return v_out;
end;
$mask$;

revoke execute on function vessels.mask_contact_text(text, integer) from public, anon, service_role;
grant execute on function vessels.mask_contact_text(text, integer) to authenticated;

-- ---------------------------------------------------------------------------
-- 6. public.vessel_detail: MF-2 saved_document moved_or_removed + masked title,
--    SF-2 consistent document_count, V9-3/SF-3 normalized Outlook query
-- ---------------------------------------------------------------------------
create or replace function public.vessel_detail(
  p_vessel_id uuid
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_uid uuid;
  v_cur record;
  v_target record;
  v_redirected_from jsonb := null;
  v_hops integer := 0;
  v_redirect_incomplete boolean := false;
  v_contact record;
  v_work text;
  v_out text;
  v_rest text;
  v_pos integer;
  v_candidate text;
  v_before text;
  v_tokens text[];
  v_seps text[];
  v_tail text;
  v_digits text;
  v_pending text;
  v_sep text;
  v_i integer;
  v_n integer;
  v_count integer;
  v_keep boolean;
  v_whole_phone boolean;
  v_phone_pat constant text := '(?:\+[[:space:]]*\(?)?(?:\()?[0-9]+(?:(?:[[:space:]]*[-./–—_,][[:space:]]*|[[:space:]]+|\)[[:space:]]*\(?[[:space:]]*|[[:space:]]+\([[:space:]]*)[0-9]+)*';
  v_seen uuid[] := array[]::uuid[];
  v_aliases jsonb;
  v_parent_platforms jsonb;
  v_members jsonb;
  v_members_total integer := 0;
  v_equipment jsonb;
  v_equipment_total integer := 0;
  v_refs jsonb;
  v_refs_total integer := 0;
  v_orgs jsonb;
  v_contacts jsonb;
  v_duplicates jsonb;
  v_redirects jsonb;
  v_suggested jsonb := '[]'::jsonb;
  v_doc_count integer := 0;
  v_documents jsonb;
  v_documents_total integer := 0;
  v_sp_base text;
  v_sp_map jsonb;
begin
  -- Staff gate: authenticated staff only (row in public.profiles).
  -- Non-staff receive NULL (nothing).
  v_uid := (select auth.uid());
  if v_uid is null or not exists (select 1 from public.profiles p where p.id = v_uid) then
    return null;
  end if;

  if p_vessel_id is null then
    return jsonb_build_object('found', false);
  end if;

  select v.* into v_cur from vessels.vessel v where v.id = p_vessel_id;
  if not found then
    return jsonb_build_object('found', false);
  end if;

  -- Follow merged_into redirects safely (max 5 hops, cycle-guarded)
  v_target := v_cur;
  v_seen := array[v_cur.id];
  while v_target.merged_into is not null and v_hops < 5 loop
    if v_target.merged_into = any(v_seen) then
      exit;
    end if;
    if v_redirected_from is null then
      v_redirected_from := jsonb_build_object(
        'id', v_cur.id,
        'vessel_key', v_cur.vessel_key,
        'name', v_cur.name
      );
    end if;
    select v.* into v_target from vessels.vessel v where v.id = v_target.merged_into;
    if not found then
      return jsonb_build_object('found', false, 'redirected_from', v_redirected_from, 'redirect_incomplete', true);
    end if;
    v_seen := array_append(v_seen, v_target.id);
    v_hops := v_hops + 1;
  end loop;
  -- Any remaining link means the chain exceeded 5 hops or entered a cycle.
  v_redirect_incomplete := v_target.merged_into is not null;

  -- Aliases (V1 vessel_alias + non-rejected V4 vessel_alias_extra, deduplicated)
  select coalesce(jsonb_agg(x.obj order by x.ord, x.alias_txt), '[]'::jsonb)
    into v_aliases
  from (
    select distinct on (lower(btrim(a.alias)))
      a.alias as alias_txt,
      a.ord,
      jsonb_build_object(
        'alias', a.alias,
        'kind', a.kind,
        'confidence', a.confidence
      ) as obj
    from (
      select va.alias, va.alias_kind as kind, 'high'::text as confidence, 1 as ord
      from vessels.vessel_alias va
      where va.vessel_id = v_target.id
        and lower(btrim(va.alias)) <> lower(btrim(v_target.name))
      union all
      select ae.alias, ae.source_kind as kind, ae.confidence, 2 as ord
      from vessels.vessel_alias_extra ae
      where ae.vessel_id = v_target.id
        and ae.review_state <> 'rejected'
        and lower(btrim(ae.alias)) <> lower(btrim(v_target.name))
    ) a
    order by lower(btrim(a.alias)), a.ord
  ) x;

  -- Parent platforms (classes / programs this vessel belongs to)
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'platform_code', pm.platform_code,
      'platform_id', pv.id,
      'platform_key', pv.vessel_key,
      'platform_name', pv.name,
      'platform_level', pv.level,
      'relation', pm.relation,
      'confidence', pm.confidence
    ) order by pm.platform_code, pv.name
  ), '[]'::jsonb)
    into v_parent_platforms
  from vessels.platform_map pm
  join vessels.vessel pv on pv.id = pm.platform_id
  where pm.vessel_id = v_target.id
    and pv.merged_into is null;

  -- Platform members (when this vessel is a class/program root)
  select count(distinct pm.vessel_id)
    into v_members_total
  from vessels.platform_map pm
  join vessels.vessel mv on mv.id = pm.vessel_id
  where pm.platform_id = v_target.id
    and mv.merged_into is null
    and not (pm.relation = 'part_code' and (mv.level = 'non_vessel' or mv.is_dropped));

  select coalesce(jsonb_agg(m.obj order by m.name_txt), '[]'::jsonb)
    into v_members
  from (
    select
      mv.name as name_txt,
      jsonb_build_object(
        'vessel_id', mv.id,
        'vessel_key', mv.vessel_key,
        'name', mv.name,
        'level', mv.level,
        'hull_no', mv.hull_no,
        'builder', mv.builder_shipyard,
        'relation', pm.relation,
        'confidence', pm.confidence
      ) as obj
    from (
      select distinct on (pm2.vessel_id) pm2.vessel_id, pm2.relation, pm2.confidence
      from vessels.platform_map pm2
      join vessels.vessel mv2 on mv2.id = pm2.vessel_id
      where pm2.platform_id = v_target.id
        and mv2.merged_into is null
        and not (pm2.relation = 'part_code' and (mv2.level = 'non_vessel' or mv2.is_dropped))
      order by pm2.vessel_id, case pm2.confidence when 'high' then 1 when 'medium' then 2 else 3 end
    ) pm
    join vessels.vessel mv on mv.id = pm.vessel_id
    order by mv.name asc
    limit 500
  ) m;

  -- Equipment (capped at 1000 rows; total count returned)
  select count(*) into v_equipment_total
  from vessels.equipment e
  where e.vessel_id = v_target.id;

  select coalesce(jsonb_agg(eq.obj), '[]'::jsonb)
    into v_equipment
  from (
    select jsonb_build_object(
      'id', e.id,
      'brand_manufacturer', e.brand_manufacturer,
      'product_family', e.product_family,
      'equipment_family', e.equipment_family,
      'brand_confidence', e.brand_confidence,
      'record_type', e.record_type,
      'model_or_part_no', e.model_or_part_no,
      'part_key', e.part_key,
      'qty', e.qty,
      'doc_date', coalesce(e.doc_date, d.doc_date),
      'doc_type', coalesce(nullif(e.doc_type, ''), d.doc_kind),
      'doc_number', d.doc_number,
      'shared_document_vessels', e.shared_document_vessels,
      'confidence', e.confidence
    ) as obj
    from vessels.equipment e
    left join vessels.document d on d.id = e.document_id
    where e.vessel_id = v_target.id
    order by coalesce(e.doc_date, d.doc_date) desc nulls last, e.model_or_part_no asc nulls last, e.id
    limit 1000
  ) eq;

  -- References (capped at 200; total count returned)
  select count(*) into v_refs_total
  from vessels.vessel_ref r
  where r.vessel_id = v_target.id;

  select coalesce(jsonb_agg(rf.obj), '[]'::jsonb)
    into v_refs
  from (
    select jsonb_build_object(
      'ref_type', r.ref_type,
      'company', r.company,
      'ref_value', r.ref_value,
      'source_kind', r.source_kind,
      'confidence', r.confidence
    ) as obj
    from vessels.vessel_ref r
    where r.vessel_id = v_target.id
    order by r.ref_type asc, r.ref_value asc, r.id
    limit 200
  ) rf;

  -- Organizations
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'org_name', vo.org_name,
      'role', vo.role,
      'doc_count', vo.doc_count
    ) order by vo.doc_count desc nulls last, vo.org_name asc
  ), '[]'::jsonb)
    into v_orgs
  from vessels.vessel_org vo
  where vo.vessel_id = v_target.id;

  -- Contacts (names and companies only). Masked in the payload only.
  select coalesce(jsonb_agg(
    jsonb_build_object('contact_text', vessels.mask_contact_text(vc.contact_text))
    order by vc.contact_text asc
  ), '[]'::jsonb)
    into v_contacts
  from vessels.vessel_contact vc
  where vc.vessel_id = v_target.id;

  -- Possible duplicates
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'other_id', ov.id,
      'other_key', ov.vessel_key,
      'other_name', ov.name,
      'other_hull_no', ov.hull_no,
      'reason', pd.reason,
      'decision', pd.decision
    ) order by ov.name asc
  ), '[]'::jsonb)
    into v_duplicates
  from vessels.possible_duplicate pd
  join vessels.vessel ov
    on ov.id = case when pd.vessel_id_a = v_target.id then pd.vessel_id_b else pd.vessel_id_a end
  where (pd.vessel_id_a = v_target.id or pd.vessel_id_b = v_target.id)
    and ov.merged_into is null;

  -- Historical key redirects pointing to this vessel
  select coalesce(jsonb_agg(
    jsonb_build_object('old_key', kr.old_key, 'action', kr.action)
    order by kr.old_key asc
  ), '[]'::jsonb)
    into v_redirects
  from vessels.vessel_key_redirect kr
  where kr.vessel_id = v_target.id;

  -- Documents (V8). Distinct documents linked to this vessel, newest first.
  -- Server cap 500; documents_total is the exact distinct count.
  -- sharepoint_base_url is the configured https base, or null when unset.
  select s.sharepoint_base_url, s.sharepoint_library_map into v_sp_base, v_sp_map
  from vessels.app_setting s
  where s.id = true;

  select count(distinct vd.document_id) into v_documents_total
  from vessels.vessel_document vd
  where vd.vessel_id = v_target.id
    and not exists (
      select 1
      from vessels.document od
      join vessels.vessel_document ovd on ovd.document_id = od.id
      where ovd.vessel_id = v_target.id
        and od.doc_kind = 'outlook_only'
        and od.saved_document_id = vd.document_id
    );

  select coalesce(jsonb_agg(d.obj order by d.missing_flag, d.doc_date desc nulls last, d.sort_title, d.id), '[]'::jsonb)
    into v_documents
  from (
    select
      doc.id,
      doc.doc_date,
      (doc.missing_since_batch is not null) as missing_flag,
      lower(coalesce(nullif(btrim(doc.title), ''), nullif(btrim(doc.doc_number), ''), doc.path, '')) as sort_title,
      jsonb_build_object(
        'id', doc.id,
        'doc_kind', doc.doc_kind,
        'doc_number', doc.doc_number,
        'title', case when doc.doc_kind = 'outlook_only'
                      then vessels.mask_contact_text(doc.title, 2000) else doc.title end,
        'doc_date', doc.doc_date,
        'library', doc.library,
        'path', doc.path,
        'missing_since_batch', doc.missing_since_batch,
        'moved_or_removed', doc.missing_since_batch is not null,
        'company', doc.company,
        'sender_company', vessels.mask_contact_text(doc.sender_company, 2000),
        'summary', vessels.mask_contact_text(doc.summary, 2000),
        'mailbox', vessels.mask_contact_text(doc.mailbox, 2000),
        -- Accepted tradeoff (V9-4): 2 real Outlook subjects contain identifier-like
        -- numbers that mask_contact_text masks as [phone], so copied searches for
        -- those two subjects will not match verbatim.
        'outlook_query', case when doc.doc_kind = 'outlook_only'
                              then vessels.normalize_outlook_query(
                                vessels.mask_contact_text(doc.outlook_query, 2000),
                                vessels.mask_contact_text(doc.title, 2000)
                              ) end,
        'saved_document', case when doc.doc_kind = 'outlook_only' then (
          select jsonb_build_object(
            'id', sd.id,
            'doc_kind', sd.doc_kind,
            'title', vessels.mask_contact_text(sd.title, 2000),
            'path', sd.path,
            'missing_since_batch', sd.missing_since_batch,
            'moved_or_removed', sd.missing_since_batch is not null
          )
          from vessels.document sd
          where sd.id = doc.saved_document_id
        ) end,
        'link_sources', (
          select coalesce(jsonb_agg(src.link_source order by src.link_source), '[]'::jsonb)
          from (
            select distinct vd2.link_source
            from vessels.vessel_document vd2
            where vd2.vessel_id = v_target.id and vd2.document_id = doc.id
          ) src
        )
      ) as obj
    from vessels.document doc
    where exists (
      select 1 from vessels.vessel_document vd
      where vd.vessel_id = v_target.id and vd.document_id = doc.id
    )
    -- One email, not two: hide a saved email that an Outlook record on this vessel points to.
    and not exists (
      select 1
      from vessels.document od
      join vessels.vessel_document ovd on ovd.document_id = od.id
      where ovd.vessel_id = v_target.id
        and od.doc_kind = 'outlook_only'
        and od.saved_document_id = doc.id
    )
    order by missing_flag, doc.doc_date desc nulls last, sort_title, doc.id
    limit 500
  ) d;

  -- SF-2: document_count and documents_total both count distinct visible
  -- documents for this vessel (same NOT EXISTS filter as the document list,
  -- counting each linked Outlook + saved-email pair once).
  v_doc_count := v_documents_total;

  -- Dropped / non-vessel suggested vessels (based on shared refs or hulls)
  if v_target.is_dropped or v_target.level = 'non_vessel' then
    select coalesce(jsonb_agg(sv.obj), '[]'::jsonb)
      into v_suggested
    from (
      select distinct on (ov.id)
        jsonb_build_object(
          'vessel_id', ov.id,
          'vessel_key', ov.vessel_key,
          'name', ov.name,
          'hull_no', ov.hull_no,
          'builder', ov.builder_shipyard,
          'reason', s.reason
        ) as obj
      from (
        select r2.vessel_id, 'Shares ' || replace(r1.ref_type, '_', ' ') || ' ' || r1.ref_value as reason, 1 as prio
        from vessels.vessel_ref r1
        join vessels.vessel_ref r2 on r2.ref_norm = r1.ref_norm and r2.vessel_id <> v_target.id
        where r1.vessel_id = v_target.id
        union all
        select v2.id, 'Shares hull ' || btrim(h1) as reason, 2 as prio
        from unnest(string_to_array(coalesce(v_target.hull_no, ''), ';')) as h1
        join vessels.vessel v2 on v2.id <> v_target.id and v2.hull_no is not null
        cross join lateral unnest(string_to_array(v2.hull_no, ';')) as h2
        where length(regexp_replace(btrim(h1), '[^A-Za-z0-9]', '', 'g')) >= 2
          and upper(regexp_replace(btrim(h1), '[^A-Za-z0-9]', '', 'g'))
            = upper(regexp_replace(btrim(h2), '[^A-Za-z0-9]', '', 'g'))
      ) s
      join vessels.vessel ov on ov.id = s.vessel_id
      where ov.merged_into is null
        and not ov.is_dropped
        and ov.level <> 'non_vessel'
      order by ov.id, s.prio
      limit 10
    ) sv;
  end if;

  return jsonb_build_object(
    'found', true,
    'redirected_from', v_redirected_from,
    'redirect_incomplete', v_redirect_incomplete,
    'vessel', jsonb_build_object(
      'id', v_target.id,
      'vessel_key', v_target.vessel_key,
      'name', v_target.name,
      'level', v_target.level,
      'is_dropped', v_target.is_dropped,
      'is_active', v_target.is_active,
      'hull_no', v_target.hull_no,
      'class_type', v_target.class_type,
      'builder', v_target.builder_shipyard,
      'doc_backed', v_target.doc_backed,
      'confidence', v_target.confidence,
      'last_contact', v_target.last_contact,
      'last_contact_basis', v_target.last_contact_basis,
      'first_seen', v_target.first_seen,
      'documents_with_contents', v_target.documents_with_contents,
      'drawing_files', v_target.drawing_files,
      'email_threads', v_target.email_threads
    ),
    'aliases', v_aliases,
    'parent_platforms', v_parent_platforms,
    'members', v_members,
    'members_total', v_members_total,
    'equipment', v_equipment,
    'equipment_total', v_equipment_total,
    'refs', v_refs,
    'refs_total', v_refs_total,
    'orgs', v_orgs,
    'contacts', v_contacts,
    'possible_duplicates', v_duplicates,
    'redirects', v_redirects,
    'suggested_vessels', v_suggested,
    'document_count', v_doc_count,
    'documents', v_documents,
    'documents_total', v_documents_total,
    'sharepoint_base_url', v_sp_base,
    'sharepoint_library_map', v_sp_map
  );
end;
$$;

revoke execute on function public.vessel_detail(uuid) from public, anon, service_role;
grant execute on function public.vessel_detail(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect:
--   v10c_functions = 2, v10c_triggers = 1,
--   headroom_service_denied = true, library_map_valid = true,
--   detail_auth_only = true, detail_invoker_pinned = true,
--   v10c_all_invoker_pinned = true, anon_denied = true
select
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'vessels'
      and p.proname in (
        'guard_saved_document_vessel_link',
        'normalize_outlook_query'
      )) as v10c_functions,
  (select count(*) from pg_trigger t join pg_class c on c.oid = t.tgrelid
    where c.relnamespace = 'vessels'::regnamespace
      and not t.tgisinternal
      and t.tgname = 'vessel_document_saved_link_guard') as v10c_triggers,
  (not has_function_privilege('service_role', 'vessels.ves10_size_headroom(bigint)', 'execute')
    and has_function_privilege('authenticated', 'vessels.ves10_size_headroom(bigint)', 'execute')) as headroom_service_denied,
  (select bool_and(vessels.valid_sharepoint_library_map(sharepoint_library_map))
     from vessels.app_setting where id) as library_map_valid,
  (has_function_privilege('authenticated', 'public.vessel_detail(uuid)', 'execute')
    and not has_function_privilege('anon', 'public.vessel_detail(uuid)', 'execute')
    and not has_function_privilege('service_role', 'public.vessel_detail(uuid)', 'execute')) as detail_auth_only,
  (select not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%'
     from pg_proc p where p.oid = 'public.vessel_detail(uuid)'::regprocedure) as detail_invoker_pinned,
  (select bool_and(not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%')
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and p.proname in (
            'check_saved_document', 'guard_saved_document_vessel_link',
            'normalize_outlook_query', 'ves2_apply_batch',
            'valid_sharepoint_library_map', 'mask_contact_text'
          ))
       or (n.nspname = 'public' and p.proname = 'vessel_detail')) as v10c_all_invoker_pinned,
  (not has_function_privilege('anon', 'vessels.normalize_outlook_query(text,text)', 'execute')
    and not has_function_privilege('anon', 'vessels.valid_sharepoint_library_map(jsonb)', 'execute')
    and not has_function_privilege('anon', 'vessels.mask_contact_text(text,integer)', 'execute')
    and not has_function_privilege('anon', 'vessels.ves10_size_headroom(bigint)', 'execute')) as anon_denied;
