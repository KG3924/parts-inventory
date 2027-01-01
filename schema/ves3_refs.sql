-- =============================================================================
-- VESSELS V3 - Reference index (additive migration on top of V1 + V2).
--
-- Do NOT edit schema/ves1_vessels.sql or schema/ves2_import.sql.
-- Never re-run schema/ves1_vessels.sql after V3. It recreates V1's narrower
-- vessel_ref CHECK constraints and resets V1 permissions.
--
-- Future CHECK changes on populated tables: add the new constraint NOT VALID,
-- commit, then VALIDATE CONSTRAINT in a separate transaction. Validating in
-- the same transaction would keep the original table lock until commit.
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
-- Rollback of V3 schema objects: schema/archive/ves3_refs_rollback.sql
-- Rollback of one V3 batch:      select vessels.ves3_rollback_batch('<uuid>');
-- =============================================================================

begin;

-- ---------------------------------------------------------------------------
-- 1. Widen vessel_ref CHECK constraints (idempotent) + additive columns
-- ---------------------------------------------------------------------------
alter table vessels.vessel_ref add column if not exists part_code text;
alter table vessels.vessel_ref add column if not exists ref_hash text;

alter table vessels.stg_reference_extract add column if not exists part_code text;
alter table vessels.stg_reference_extract add column if not exists confidence text;
alter table vessels.stg_reference_extract add column if not exists vessel_id text;
alter table vessels.stg_reference_extract add column if not exists source_key text;

alter table vessels.vessel_ref drop constraint if exists vessel_ref_type_known;
alter table vessels.vessel_ref add constraint vessel_ref_type_known check (
  ref_type in (
    'quote','invoice','customer_po','ffs_order','vendor_order',
    'project','hull','drawing','nsn','niin','solicitation','serial','other'
  )
);

alter table vessels.vessel_ref drop constraint if exists vessel_ref_source_known;
alter table vessels.vessel_ref add constraint vessel_ref_source_known check (
  source_kind in (
    'source_doc_path','email_subject','file_name','archive_po','folder_path','app',
    'archive_serial','archive_drawing','raw_quote','nsn_crossref'
  )
);

do $$
begin
  if exists (
    select 1 from pg_catalog.pg_indexes
    where schemaname = 'vessels'
      and indexname = 'vessel_ref_import_hash_unique'
      and indexdef not like '%origin%'
  ) then
    drop index vessels.vessel_ref_import_hash_unique;
  end if;
end $$;

create unique index if not exists vessel_ref_import_hash_unique
  on vessels.vessel_ref (ref_hash)
  where ref_hash is not null and origin = 'import';

-- ---------------------------------------------------------------------------
-- 2. vessels.part_reference (NSN/NIIN-to-part pairs, including vessel-less)
-- ---------------------------------------------------------------------------
create table if not exists vessels.part_reference (
  id uuid primary key default gen_random_uuid(),
  ref_type text not null,
  ref_norm text not null,
  part_key text not null,
  part_display text,
  source_key text,
  source_kind text not null,
  conflict boolean not null default false,
  origin text not null default 'import',
  batch_id uuid references vessels.import_batch (id) on delete set null
);

alter table vessels.part_reference drop constraint if exists part_reference_type_known;
alter table vessels.part_reference add constraint part_reference_type_known
  check (ref_type in ('nsn','niin'));

alter table vessels.part_reference drop constraint if exists part_reference_norm_valid;
alter table vessels.part_reference add constraint part_reference_norm_valid
  check (
    (ref_type = 'nsn' and ref_norm ~ '^[0-9]{13}$')
    or (ref_type = 'niin' and ref_norm ~ '^[0-9]{9}$')
  );

alter table vessels.part_reference drop constraint if exists part_reference_part_present;
alter table vessels.part_reference add constraint part_reference_part_present
  check (btrim(part_key) <> '');

alter table vessels.part_reference drop constraint if exists part_reference_source_known;
alter table vessels.part_reference add constraint part_reference_source_known
  check (source_kind in (
    'source_doc_path','email_subject','file_name','archive_po','folder_path','app',
    'archive_serial','archive_drawing','raw_quote','nsn_crossref'
  ));

alter table vessels.part_reference drop constraint if exists part_reference_origin_known;
alter table vessels.part_reference add constraint part_reference_origin_known
  check (origin in ('import','staff'));

create unique index if not exists part_reference_unique
  on vessels.part_reference (ref_type, ref_norm, part_key, source_kind, coalesce(source_key, ''));

-- RLS and grants on vessels.part_reference (same tighter pattern as V1)
alter table vessels.part_reference enable row level security;
revoke all on vessels.part_reference from public, anon, authenticated;
grant select on vessels.part_reference to authenticated;
grant select, insert, update, delete on vessels.part_reference to service_role;

drop policy if exists "staff read part_reference" on vessels.part_reference;
create policy "staff read part_reference" on vessels.part_reference
  for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = (select auth.uid())));

-- Staging table stays locked down (no authenticated/anon grant)
alter table vessels.stg_reference_extract enable row level security;
revoke all on vessels.stg_reference_extract from public, anon, authenticated;
grant select, insert, update, delete on vessels.stg_reference_extract, vessels.vessel_ref to service_role;

-- ---------------------------------------------------------------------------
-- 3. Prefix indexes (btree text_pattern_ops)
-- ---------------------------------------------------------------------------
create index if not exists vessel_ref_norm_prefix_idx
  on vessels.vessel_ref (ref_norm text_pattern_ops);

create index if not exists vessel_ref_base_prefix_idx
  on vessels.vessel_ref (ref_base text_pattern_ops);

create index if not exists equipment_part_key_prefix_idx
  on vessels.equipment (part_key text_pattern_ops);

create index if not exists part_reference_norm_prefix_idx
  on vessels.part_reference (ref_norm text_pattern_ops);

create index if not exists part_reference_part_prefix_idx
  on vessels.part_reference (part_key text_pattern_ops);

create index if not exists part_reference_batch_idx
  on vessels.part_reference (batch_id);

-- ---------------------------------------------------------------------------
-- 4. Reference normalization helpers
-- ---------------------------------------------------------------------------
create or replace function vessels.ves3_norm_ref(p_ref_type text, p_raw text)
returns text
language plpgsql
immutable
set search_path = pg_catalog, pg_temp
as $$
declare
  v_type text := lower(btrim(coalesce(p_ref_type, '')));
  v_s text := upper(btrim(coalesce(p_raw, '')));
  v_digits text;
begin
  if v_s = '' then
    return '';
  end if;

  if v_type = 'nsn' then
    v_digits := regexp_replace(v_s, '[^0-9]', '', 'g');
    if length(v_digits) = 13 then
      return v_digits;
    end if;
    return '';
  end if;

  if v_type = 'niin' then
    v_digits := regexp_replace(v_s, '[^0-9]', '', 'g');
    if length(v_digits) = 9 then
      return v_digits;
    elsif length(v_digits) = 13 then
      return right(v_digits, 9);
    end if;
    return '';
  end if;

  if v_type = 'ffs_order' then
    -- Strip common prefixes ("FFS Order No:", "FFS No:", "FFS:") and normalize
    -- separators to '-' while keeping the suffix (e.g. A105024-1).
    v_s := regexp_replace(v_s, '^FFS(\s+ORDER)?(\s+NO\.?)?\s*[:#-]?\s*', '');
    v_s := regexp_replace(v_s, '[^A-Z0-9]+', '-', 'g');
    v_s := regexp_replace(v_s, '^-+|-+$', '', 'g');
    return v_s;
  end if;

  if v_type in ('solicitation', 'serial') then
    return regexp_replace(v_s, '[^A-Z0-9]', '', 'g');
  end if;

  -- quote, invoice, customer_po, vendor_order, drawing, project, hull, other
  v_s := regexp_replace(v_s, '[^A-Z0-9]+', '-', 'g');
  v_s := regexp_replace(v_s, '^-+|-+$', '', 'g');
  return v_s;
end;
$$;

create or replace function vessels.ves3_ref_base(p_ref_type text, p_norm text)
returns text
language plpgsql
immutable
set search_path = pg_catalog, pg_temp
as $$
declare
  v_type text := lower(btrim(coalesce(p_ref_type, '')));
  v_n text := btrim(coalesce(p_norm, ''));
begin
  if v_n = '' then
    return null;
  end if;

  if v_type = 'nsn' and length(v_n) = 13 then
    return right(v_n, 9);
  end if;

  if v_type = 'ffs_order' and v_n ~ '-[0-9A-Z]+$' then
    return regexp_replace(v_n, '-[0-9A-Z]+$', '');
  end if;

  if v_type in ('quote','invoice','drawing') and v_n ~ '-[0-9A-Z]{1,3}$' then
    return regexp_replace(v_n, '-[0-9A-Z]{1,3}$', '');
  end if;

  return null;
end;
$$;

-- Recompute conflict flag on vessels.part_reference: any NIIN (9 digits, or
-- last 9 digits of an NSN) mapped to more than one distinct part_key is
-- marked conflict = true.
create or replace function vessels.ves3_recompute_nsn_conflicts()
returns integer
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_changed integer := 0;
begin
  with by_niin as (
    select
      case when ref_type = 'nsn' then right(ref_norm, 9) else ref_norm end as niin_key,
      (count(distinct part_key) > 1) as has_conflict
    from vessels.part_reference
    group by 1
  ),
  upd as (
    update vessels.part_reference pr
       set conflict = bn.has_conflict
      from by_niin bn
     where (case when pr.ref_type = 'nsn' then right(pr.ref_norm, 9) else pr.ref_norm end) = bn.niin_key
       and pr.conflict is distinct from bn.has_conflict
    returning 1
  )
  select count(*) into v_changed from upd;
  return v_changed;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Validate a staged V3 reference extract batch
-- ---------------------------------------------------------------------------
create or replace function vessels.ves3_validate_ref_batch(
  p_batch_id uuid,
  p_expected jsonb default null
)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_total integer;
  v_bad_type integer;
  v_bad_source integer;
  v_bad_company integer;
  v_blank_val integer;
  v_bad_nsn integer;
  v_bad_niin integer;
  v_bad_contact integer;
  v_nsn_count integer;
  v_niin_count integer;
  v_sol_count integer;
  v_ffs_count integer;
  v_draw_count integer;
  v_quote_count integer;
  v_inv_count integer;
  v_po_count integer;
  v_serial_count integer;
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
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) not in (
      'quote','invoice','customer_po','ffs_order','vendor_order',
      'project','hull','drawing','nsn','niin','solicitation','serial','other'
    )),
    count(*) filter (where lower(btrim(coalesce(source_kind, ''))) not in (
      'source_doc_path','email_subject','file_name','archive_po','folder_path','app',
      'archive_serial','archive_drawing','raw_quote','nsn_crossref'
    )),
    count(*) filter (where nullif(upper(btrim(coalesce(company, ''))), '') is not null
                       and upper(btrim(company)) not in ('L','S')),
    count(*) filter (where coalesce(btrim(ref_value), '') = ''
                       or vessels.ves3_norm_ref(ref_type, ref_value) = ''),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'nsn'
                       and vessels.ves3_norm_ref('nsn', ref_value) !~ '^[0-9]{13}$'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'niin'
                       and vessels.ves3_norm_ref('niin', ref_value) !~ '^[0-9]{9}$'),
    count(*) filter (where normalize(coalesce(ref_value, ''), NFKC) ~ '@'
                       or normalize(coalesce(part_code, ''), NFKC) ~ '@'
                       or vessels.contact_text_has_phone(coalesce(part_code, ''))),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'nsn'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'niin'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'solicitation'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'ffs_order'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'drawing'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'quote'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'invoice'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'customer_po'),
    count(*) filter (where lower(btrim(coalesce(ref_type, ''))) = 'serial')
  into
    v_total, v_bad_type, v_bad_source, v_bad_company, v_blank_val,
    v_bad_nsn, v_bad_niin, v_bad_contact,
    v_nsn_count, v_niin_count, v_sol_count, v_ffs_count, v_draw_count,
    v_quote_count, v_inv_count, v_po_count, v_serial_count
  from vessels.stg_reference_extract
  where batch_id = p_batch_id;

  if v_bad_type > 0 then v_errors := array_append(v_errors, format('invalid ref_type: %s', v_bad_type)); end if;
  if v_bad_source > 0 then v_errors := array_append(v_errors, format('invalid source_kind: %s', v_bad_source)); end if;
  if v_bad_company > 0 then v_errors := array_append(v_errors, format('invalid company (must be L, S, or blank): %s', v_bad_company)); end if;
  if v_blank_val > 0 then v_errors := array_append(v_errors, format('blank or unnormalizable ref_value: %s', v_blank_val)); end if;
  if v_bad_nsn > 0 then v_errors := array_append(v_errors, format('invalid NSN (must be 13 digits): %s', v_bad_nsn)); end if;
  if v_bad_niin > 0 then v_errors := array_append(v_errors, format('invalid NIIN (must be 9 digits): %s', v_bad_niin)); end if;
  if v_bad_contact > 0 then v_errors := array_append(v_errors, format('email or phone-like text in ref_value/part_code: %s', v_bad_contact)); end if;

  v_report := jsonb_build_object(
    'reference_extract', v_total,
    'nsn', v_nsn_count,
    'niin', v_niin_count,
    'solicitation', v_sol_count,
    'ffs_order', v_ffs_count,
    'drawing', v_draw_count,
    'quote', v_quote_count,
    'invoice', v_inv_count,
    'customer_po', v_po_count,
    'serial', v_serial_count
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
    raise exception 'Vessels V3 validation failed for batch %: %', p_batch_id, array_to_string(v_errors, '; ');
  end if;

  update vessels.import_batch
     set status = 'validated',
         row_counts = v_report
   where id = p_batch_id;

  return v_report;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Apply a validated V3 reference extract batch into vessel_ref & part_reference
-- ---------------------------------------------------------------------------
create or replace function vessels.ves3_apply_ref_batch(
  p_batch_id uuid,
  p_expected jsonb default null
)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_val jsonb;
  v_refs_changed integer := 0;
  v_part_refs_changed integer := 0;
  v_conflicts_changed integer := 0;
  v_summary jsonb;
begin
  v_val := vessels.ves3_validate_ref_batch(p_batch_id, p_expected);

  -- Resolve staging rows to vessel_id and source_document_id, expanding every
  -- NSN into both an 'nsn' row (13 digits) and a 'niin' row (last 9 digits).
  with unique_alias as (
    select alias_norm, min(vessel_id::text)::uuid as vessel_id
    from vessels.vessel_alias
    group by alias_norm
    having count(distinct vessel_id) = 1
  ),
  unique_doc_vessel as (
    select document_id, min(vessel_id::text)::uuid as vessel_id
    from vessels.vessel_document
    group by document_id
    having count(distinct vessel_id) = 1
  ),
  resolved as materialized (
    select
      s.row_no,
      lower(btrim(s.ref_type)) as ref_type,
      nullif(upper(btrim(coalesce(s.company, ''))), '') as company,
      btrim(s.ref_value) as ref_value,
      vessels.ves3_norm_ref(s.ref_type, s.ref_value) as ref_norm,
      lower(btrim(s.source_kind)) as source_kind,
      nullif(btrim(coalesce(s.part_code, '')), '') as part_code,
      coalesce(nullif(lower(btrim(coalesce(s.confidence, ''))), ''), 'medium') as confidence,
      coalesce(nullif(btrim(coalesce(s.path, '')), ''), nullif(btrim(coalesce(s.source_key, '')), '')) as source_key,
      coalesce(
        v_direct.id,
        vr.vessel_id,
        udv.vessel_id,
        ua.vessel_id
      ) as vessel_id,
      coalesce(d_path.id, d_key.id) as source_document_id
    from vessels.stg_reference_extract s
    left join vessels.vessel v_direct
      on coalesce(btrim(s.vessel_id), '') <> '' and v_direct.vessel_key = btrim(s.vessel_id)
    left join vessels.vessel_key_redirect vr
      on coalesce(btrim(s.vessel_id), '') <> '' and v_direct.id is null and vr.old_key = btrim(s.vessel_id)
    left join vessels.document d_path
      on coalesce(btrim(s.path), '') <> '' and d_path.path = btrim(s.path)
    left join vessels.document d_key
      on coalesce(btrim(s.source_key), '') <> '' and d_path.id is null and d_key.source_key = btrim(s.source_key)
    left join unique_doc_vessel udv
      on udv.document_id = coalesce(d_path.id, d_key.id)
    left join unique_alias ua
      on coalesce(btrim(s.vessel_hint), '') <> ''
     and ua.alias_norm = vessels.ves2_norm_alias(s.vessel_hint)
    where s.batch_id = p_batch_id
  ),
  expanded as materialized (
    select
      ref_type, company, ref_value, ref_norm,
      vessels.ves3_ref_base(ref_type, ref_norm) as ref_base,
      source_kind, part_code, confidence, source_key, vessel_id, source_document_id
    from resolved
    union all
    -- Store NIIN (last 9 digits, leading zeros kept) for every NSN
    select
      'niin'::text as ref_type, company, right(ref_norm, 9) as ref_value, right(ref_norm, 9) as ref_norm,
      null::text as ref_base,
      source_kind, part_code, confidence, source_key, vessel_id, source_document_id
    from resolved
    where ref_type = 'nsn' and length(ref_norm) = 13
  ),
  dedup_refs as (
    select distinct on (ref_hash)
      vessel_id, ref_type, company, ref_value, ref_norm, ref_base,
      source_kind, source_document_id, confidence, part_code, ref_hash
    from (
      select
        e.*,
        md5(
          coalesce(e.vessel_id::text, '') || '|' ||
          coalesce(e.source_document_id::text, '') || '|' ||
          e.ref_type || '|' ||
          coalesce(e.company, '') || '|' ||
          e.ref_norm || '|' ||
          e.source_kind || '|' ||
          coalesce(vessels.ves2_norm_part(e.part_code), '')
        ) as ref_hash
      from expanded e
      where e.vessel_id is not null or e.source_document_id is not null
    ) t
    order by ref_hash, length(ref_value) desc
  ),
  upserted_refs as (
    insert into vessels.vessel_ref (
      vessel_id, ref_type, company, ref_value, ref_norm, ref_base,
      source_kind, source_document_id, confidence, origin, part_code, ref_hash, batch_id
    )
    select
      vessel_id, ref_type, company, ref_value, ref_norm, ref_base,
      source_kind, source_document_id, confidence, 'import', part_code, ref_hash, p_batch_id
    from dedup_refs
    where not exists (
      select 1 from vessels.vessel_ref staff
      where staff.ref_hash = dedup_refs.ref_hash and staff.origin <> 'import'
    )
    on conflict (ref_hash) where ref_hash is not null and origin = 'import' do update
      set ref_value = excluded.ref_value,
          ref_base = excluded.ref_base,
          confidence = excluded.confidence,
          part_code = excluded.part_code,
          batch_id = p_batch_id
      where vessels.vessel_ref.origin = 'import'
        and (
          vessels.vessel_ref.ref_value,
          vessels.vessel_ref.ref_base,
          vessels.vessel_ref.confidence,
          vessels.vessel_ref.part_code
        ) is distinct from (
          excluded.ref_value,
          excluded.ref_base,
          excluded.confidence,
          excluded.part_code
        )
    returning 1
  )
  select count(*) into v_refs_changed from upserted_refs;

  -- Populate vessels.part_reference for all NSN/NIIN-to-part pairs (including vessel-less)
  with raw_nsn as (
    select
      lower(btrim(s.ref_type)) as ref_type,
      vessels.ves3_norm_ref(s.ref_type, s.ref_value) as ref_norm,
      vessels.ves2_norm_part(s.part_code) as part_key,
      btrim(s.part_code) as part_display,
      coalesce(nullif(btrim(coalesce(s.path, '')), ''), nullif(btrim(coalesce(s.source_key, '')), '')) as source_key,
      lower(btrim(s.source_kind)) as source_kind
    from vessels.stg_reference_extract s
    where s.batch_id = p_batch_id
      and lower(btrim(s.ref_type)) in ('nsn','niin')
      and coalesce(btrim(s.part_code), '') <> ''
      and coalesce(vessels.ves2_norm_part(s.part_code), '') <> ''
  ),
  expanded_pr as (
    select ref_type, ref_norm, part_key, part_display, source_key, source_kind
    from raw_nsn
    union all
    select 'niin'::text, right(ref_norm, 9), part_key, part_display, source_key, source_kind
    from raw_nsn
    where ref_type = 'nsn' and length(ref_norm) = 13
  ),
  dedup_pr as (
    select distinct on (ref_type, ref_norm, part_key, source_kind, coalesce(source_key, ''))
      ref_type, ref_norm, part_key, part_display, source_key, source_kind
    from expanded_pr
    order by ref_type, ref_norm, part_key, source_kind, coalesce(source_key, ''), length(part_display) desc
  ),
  upserted_pr as (
    insert into vessels.part_reference (
      ref_type, ref_norm, part_key, part_display, source_key, source_kind, origin, batch_id
    )
    select ref_type, ref_norm, part_key, part_display, source_key, source_kind, 'import', p_batch_id
    from dedup_pr
    on conflict (ref_type, ref_norm, part_key, source_kind, coalesce(source_key, '')) do update
      set part_display = excluded.part_display,
          batch_id = p_batch_id
      where vessels.part_reference.origin = 'import'
        and vessels.part_reference.part_display is distinct from excluded.part_display
    returning 1
  )
  select count(*) into v_part_refs_changed from upserted_pr;

  v_conflicts_changed := vessels.ves3_recompute_nsn_conflicts();

  v_summary := jsonb_build_object(
    'validated', v_val,
    'changes', jsonb_build_object(
      'vessel_refs_changed', v_refs_changed,
      'part_references_changed', v_part_refs_changed,
      'conflicts_updated', v_conflicts_changed
    ),
    'live_counts', jsonb_build_object(
      'vessel_ref', (select count(*) from vessels.vessel_ref),
      'vessel_ref_by_type', coalesce((select jsonb_object_agg(ref_type, c) from (select ref_type, count(*) c from vessels.vessel_ref group by ref_type) t), '{}'::jsonb),
      'part_reference', (select count(*) from vessels.part_reference),
      'part_reference_conflicts', (select count(*) from vessels.part_reference where conflict)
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
-- 7. Separate in-database archive extraction step (Kyle approves on its own).
--    Reads archive.sys_quotes, archive.sol_quotes, archive.sys_invoices,
--    archive.sol_invoices and links PO, serial, drawing, quote, and invoice
--    references to existing vessels.document ('archive_record') and vessels.
--    Idempotent: re-running changes 0 rows. Never touches staff rows.
-- ---------------------------------------------------------------------------
create or replace function vessels.ves3_extract_from_archive(
  p_batch_id uuid default null
)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_batch_id uuid := coalesce(p_batch_id, gen_random_uuid());
  v_refs_changed integer := 0;
  v_summary jsonb;
begin
  if to_regclass('archive.sys_quotes') is null
     or to_regclass('archive.sol_quotes') is null
     or to_regclass('archive.sys_invoices') is null
     or to_regclass('archive.sol_invoices') is null then
    raise exception 'Archive tables (archive.sys_quotes/sol_quotes/sys_invoices/sol_invoices) are not present in this database.';
  end if;

  insert into vessels.import_batch (id, source_label, status)
  values (v_batch_id, 'Archive V3 reference extract', 'staged')
  on conflict (id) do nothing;

  with doc_vessel as materialized (
    select dv.document_id, min(dv.vessel_id::text)::uuid as vessel_id
    from (
      select vd.document_id, vd.vessel_id
      from vessels.vessel_document vd
      join vessels.document d on d.id = vd.document_id
      where d.doc_kind = 'archive_record'
      union
      select e.document_id, e.vessel_id
      from vessels.equipment e
      join vessels.document d on d.id = e.document_id
      where d.doc_kind = 'archive_record'
    ) dv
    group by dv.document_id
    having min(dv.vessel_id::text) = max(dv.vessel_id::text)
  ),
  arch_docs as materialized (
    -- V2 stores: InMar Logs - In-Mar Systems/Solutions quote/invoice <number>.
    -- Keep accepting the earlier synthetic fixture format as well.
    select d.id as doc_id,
           case
             when starts_with(d.path, 'InMar Logs - In-Mar Systems quote ')
               then 'InMar Logs Systems Quote ' || substr(d.path, length('InMar Logs - In-Mar Systems quote ') + 1)
             when starts_with(d.path, 'InMar Logs - In-Mar Solutions quote ')
               then 'InMar Logs Solutions Quote ' || substr(d.path, length('InMar Logs - In-Mar Solutions quote ') + 1)
             when starts_with(d.path, 'InMar Logs - In-Mar Systems invoice ')
               then 'InMar Logs Systems Invoice ' || substr(d.path, length('InMar Logs - In-Mar Systems invoice ') + 1)
             when starts_with(d.path, 'InMar Logs - In-Mar Solutions invoice ')
               then 'InMar Logs Solutions Invoice ' || substr(d.path, length('InMar Logs - In-Mar Solutions invoice ') + 1)
             else d.path
           end as path,
           dv.vessel_id
    from vessels.document d
    left join doc_vessel dv on dv.document_id = d.id
    where d.doc_kind = 'archive_record' and d.path is not null
  ),
  raw_arch as (
    -- Systems quotes (company = 'S')
    select ad.vessel_id, ad.doc_id, 'S'::text as company, 'quote'::text as ref_type, btrim(q.quote_number) as ref_value, 'archive_po'::text as source_kind, nullif(btrim(q.part_number), '') as part_code
    from archive.sys_quotes q
    join arch_docs ad on ad.path = 'InMar Logs Systems Quote ' || btrim(q.quote_number)
    where coalesce(btrim(q.quote_number), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'S', 'customer_po', btrim(q.customer_po), 'archive_po', nullif(btrim(q.part_number), '')
    from archive.sys_quotes q
    join arch_docs ad on ad.path = 'InMar Logs Systems Quote ' || btrim(q.quote_number)
    where coalesce(btrim(q.customer_po), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'S', 'drawing', btrim(q.mfg_drawing_no), 'archive_drawing', nullif(btrim(q.part_number), '')
    from archive.sys_quotes q
    join arch_docs ad on ad.path = 'InMar Logs Systems Quote ' || btrim(q.quote_number)
    where coalesce(btrim(q.mfg_drawing_no), '') <> ''
    union all
    -- Solutions quotes (company = 'L')
    select ad.vessel_id, ad.doc_id, 'L', 'quote', btrim(q.quote_number), 'archive_po', nullif(btrim(q.part_number), '')
    from archive.sol_quotes q
    join arch_docs ad on ad.path = 'InMar Logs Solutions Quote ' || btrim(q.quote_number)
    where coalesce(btrim(q.quote_number), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'L', 'customer_po', btrim(q.customer_po), 'archive_po', nullif(btrim(q.part_number), '')
    from archive.sol_quotes q
    join arch_docs ad on ad.path = 'InMar Logs Solutions Quote ' || btrim(q.quote_number)
    where coalesce(btrim(q.customer_po), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'L', 'drawing', btrim(q.mfg_drawing_no), 'archive_drawing', nullif(btrim(q.part_number), '')
    from archive.sol_quotes q
    join arch_docs ad on ad.path = 'InMar Logs Solutions Quote ' || btrim(q.quote_number)
    where coalesce(btrim(q.mfg_drawing_no), '') <> ''
    union all
    -- Systems invoices (company = 'S')
    select ad.vessel_id, ad.doc_id, 'S', 'invoice', btrim(i.invoice_number), 'archive_po', null::text
    from archive.sys_invoices i
    join arch_docs ad on ad.path = 'InMar Logs Systems Invoice ' || btrim(i.invoice_number)
    where coalesce(btrim(i.invoice_number), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'S', 'customer_po', btrim(i.po_number), 'archive_po', null::text
    from archive.sys_invoices i
    join arch_docs ad on ad.path = 'InMar Logs Systems Invoice ' || btrim(i.invoice_number)
    where coalesce(btrim(i.po_number), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'S', 'serial', btrim(i.serial_number), 'archive_serial', null::text
    from archive.sys_invoices i
    join arch_docs ad on ad.path = 'InMar Logs Systems Invoice ' || btrim(i.invoice_number)
    where coalesce(btrim(i.serial_number), '') <> ''
    union all
    -- Solutions invoices (company = 'L')
    select ad.vessel_id, ad.doc_id, 'L', 'invoice', btrim(i.invoice_number), 'archive_po', null::text
    from archive.sol_invoices i
    join arch_docs ad on ad.path = 'InMar Logs Solutions Invoice ' || btrim(i.invoice_number)
    where coalesce(btrim(i.invoice_number), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'L', 'customer_po', btrim(i.po_number), 'archive_po', null::text
    from archive.sol_invoices i
    join arch_docs ad on ad.path = 'InMar Logs Solutions Invoice ' || btrim(i.invoice_number)
    where coalesce(btrim(i.po_number), '') <> ''
    union all
    select ad.vessel_id, ad.doc_id, 'L', 'serial', btrim(i.serial_number), 'archive_serial', null::text
    from archive.sol_invoices i
    join arch_docs ad on ad.path = 'InMar Logs Solutions Invoice ' || btrim(i.invoice_number)
    where coalesce(btrim(i.serial_number), '') <> ''
  ),
  shaped as (
    select
      vessel_id, doc_id as source_document_id, ref_type, company, ref_value,
      vessels.ves3_norm_ref(ref_type, ref_value) as ref_norm,
      source_kind, part_code
    from raw_arch
    where vessels.ves3_norm_ref(ref_type, ref_value) <> ''
      and normalize(ref_value, NFKC) !~ '@'
      and (vessel_id is not null or doc_id is not null)
  ),
  dedup as (
    select distinct on (ref_hash)
      vessel_id, source_document_id, ref_type, company, ref_value, ref_norm,
      vessels.ves3_ref_base(ref_type, ref_norm) as ref_base,
      source_kind, part_code, ref_hash
    from (
      select
        s.*,
        md5(
          coalesce(s.vessel_id::text, '') || '|' ||
          coalesce(s.source_document_id::text, '') || '|' ||
          s.ref_type || '|' ||
          coalesce(s.company, '') || '|' ||
          s.ref_norm || '|' ||
          s.source_kind || '|' ||
          coalesce(vessels.ves2_norm_part(s.part_code), '')
        ) as ref_hash
      from shaped s
    ) t
    order by ref_hash, length(ref_value) desc
  ),
  upserted as (
    insert into vessels.vessel_ref (
      vessel_id, ref_type, company, ref_value, ref_norm, ref_base,
      source_kind, source_document_id, confidence, origin, part_code, ref_hash, batch_id
    )
    select
      vessel_id, ref_type, company, ref_value, ref_norm, ref_base,
      source_kind, source_document_id, 'high', 'import', part_code, ref_hash, v_batch_id
    from dedup
    where not exists (
      select 1 from vessels.vessel_ref staff
      where staff.ref_hash = dedup.ref_hash and staff.origin <> 'import'
    )
    on conflict (ref_hash) where ref_hash is not null and origin = 'import' do update
      set ref_value = excluded.ref_value,
          ref_base = excluded.ref_base,
          part_code = excluded.part_code,
          batch_id = v_batch_id
      where vessels.vessel_ref.origin = 'import'
        and (
          vessels.vessel_ref.ref_value,
          vessels.vessel_ref.ref_base,
          vessels.vessel_ref.part_code
        ) is distinct from (
          excluded.ref_value,
          excluded.ref_base,
          excluded.part_code
        )
    returning 1
  )
  select count(*) into v_refs_changed from upserted;

  v_summary := jsonb_build_object(
    'batch_id', v_batch_id,
    'archive_refs_changed', v_refs_changed,
    'live_counts', jsonb_build_object(
      'vessel_ref', (select count(*) from vessels.vessel_ref),
      'archive_serial', (select count(*) from vessels.vessel_ref where source_kind = 'archive_serial'),
      'archive_drawing', (select count(*) from vessels.vessel_ref where source_kind = 'archive_drawing'),
      'archive_po', (select count(*) from vessels.vessel_ref where source_kind = 'archive_po')
    )
  );

  update vessels.import_batch
     set status = 'applied',
         finished_at = now(),
         row_counts = v_summary
   where id = v_batch_id;

  return v_summary;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Roll back one V3 batch (import-owned rows only; preserves staff rows)
-- ---------------------------------------------------------------------------
create or replace function vessels.ves3_rollback_batch(p_batch_id uuid)
returns jsonb
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_refs_deleted integer := 0;
  v_pr_deleted integer := 0;
  v_conflicts_updated integer := 0;
begin
  if not exists (select 1 from vessels.import_batch where id = p_batch_id) then
    raise exception 'Import batch % not found', p_batch_id;
  end if;

  delete from vessels.vessel_ref where batch_id = p_batch_id and origin = 'import';
  get diagnostics v_refs_deleted = row_count;

  delete from vessels.part_reference where batch_id = p_batch_id and origin = 'import';
  get diagnostics v_pr_deleted = row_count;

  v_conflicts_updated := vessels.ves3_recompute_nsn_conflicts();

  update vessels.import_batch
     set status = 'rolled_back',
         finished_at = now()
   where id = p_batch_id;

  return jsonb_build_object(
    'batch_id', p_batch_id,
    'vessel_refs_deleted', v_refs_deleted,
    'part_references_deleted', v_pr_deleted,
    'conflicts_updated', v_conflicts_updated
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. Function permissions: explicit REVOKE from PUBLIC, anon, authenticated.
--    Only service_role (and the owner / SQL editor) may execute V3 functions.
-- ---------------------------------------------------------------------------
revoke execute on function vessels.ves3_norm_ref(text, text) from public, anon, authenticated;
revoke execute on function vessels.ves3_ref_base(text, text) from public, anon, authenticated;
revoke execute on function vessels.ves3_recompute_nsn_conflicts() from public, anon, authenticated;
revoke execute on function vessels.ves3_validate_ref_batch(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves3_apply_ref_batch(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves3_extract_from_archive(uuid) from public, anon, authenticated;
revoke execute on function vessels.ves3_rollback_batch(uuid) from public, anon, authenticated;

grant execute on function vessels.ves3_norm_ref(text, text) to service_role;
grant execute on function vessels.ves3_ref_base(text, text) to service_role;
grant execute on function vessels.ves3_recompute_nsn_conflicts() to service_role;
grant execute on function vessels.ves3_validate_ref_batch(uuid, jsonb) to service_role;
grant execute on function vessels.ves3_apply_ref_batch(uuid, jsonb) to service_role;
grant execute on function vessels.ves3_extract_from_archive(uuid) to service_role;
grant execute on function vessels.ves3_rollback_batch(uuid) to service_role;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 7 V3 functions (none executable by anon/authenticated)
-- and vessels.part_reference with RLS enabled.
select p.proname as function_name,
       has_function_privilege('anon', p.oid, 'execute') as anon_exec,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated_exec,
       has_function_privilege('service_role', p.oid, 'execute') as service_role_exec
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'vessels' and p.proname like 'ves3_%'
order by p.proname;
