-- =============================================================================
-- VESSELS V1 - schema, indexes, row security and grants for the Vessels data.
--
-- Schema and RLS only. No app code, no import, no search functions yet.
-- Run once in the Supabase SQL editor, only after QA passes this PR and Kyle
-- approves this exact step. Safe to re-run.
--
-- No customer data in this file. Every table starts empty except ref_type,
-- which is filled with the list of reference types.
-- The prepared vessel data is loaded later, separately, outside the repo.
--
-- What it adds, in a new schema "vessels" kept apart from the shop tables:
--   import_batch          one row per manual import / rebuild
--   vessel                vessels, classes, programs, and kept dropped labels
--   vessel_alias          every searchable name of a vessel
--   vessel_ref            reference numbers (quote, invoice, PO, FFS, ...)
--   equipment             equipment rows per vessel
--   document              SharePoint files, archive records, Outlook-only emails
--   vessel_document       which vessels a document belongs to
--   vessel_org            customers / builders / operators named on records
--   vessel_contact        contact names and companies only (no email or phone)
--   possible_duplicate    pairs for the duplicates review, information only
--   vessel_key_redirect   old vessel keys -> current vessel
--   stg_*                 empty staging tables for the import (V2)
--   ref_type              lookup of reference types (nsn, niin, solicitation, ...)
--   part                  canonical part keys, configuration suffix separate
--   part_variant          part-number variants (IM-, SP, platform prefixes)
--   part_platform         part-to-platform map (platform code, type, class)
--
-- Outlook-only emails are rows in vessels.document with doc_kind =
-- 'outlook_only' and no path. Emails saved on SharePoint are doc_kind 'email'
-- and need a path, like every other SharePoint document.
--
-- Who may read: a signed-in staff member (a row in public.profiles), read only.
-- No insert/update/delete policy and no write grant for authenticated or anon.
-- Imports run as the SQL editor role or the service role.
-- The "vessels" schema is NOT added to the API's exposed schemas. Later PRs
-- reach it only through public functions.
--
-- Rule for later changes: every function added to the vessels schema must
-- carry its own REVOKE EXECUTE ... FROM PUBLIC. PostgreSQL does not let a
-- schema-specific default privilege remove the global grant of EXECUTE to
-- PUBLIC on new functions. This file does not change global default privileges.
--
-- Rollback: schema/ves1_vessels_rollback.sql
-- =============================================================================

begin;

create extension if not exists pg_trgm with schema extensions;

create schema if not exists vessels;

-- ---------------------------------------------------------------------------
-- Import batches
-- ---------------------------------------------------------------------------
create table if not exists vessels.import_batch (
  id uuid primary key default gen_random_uuid(),
  source_label text not null,
  file_hashes jsonb not null default '{}'::jsonb,
  row_counts jsonb not null default '{}'::jsonb,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  status text not null default 'staged',
  notes text
);

-- ---------------------------------------------------------------------------
-- Vessels
-- ---------------------------------------------------------------------------
create table if not exists vessels.vessel (
  id uuid primary key default gen_random_uuid(),
  vessel_key text not null,
  name text not null,
  level text not null,
  is_dropped boolean not null default false,
  is_active boolean not null default true,
  hull_no text,
  class_type text,
  builder_shipyard text,
  doc_backed boolean,
  confidence text,
  last_contact date,
  last_contact_basis text,
  first_seen date,
  documents_with_contents integer,
  drawing_files integer,
  email_threads integer,
  merged_into uuid,
  batch_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists vessels.vessel_alias (
  id uuid primary key default gen_random_uuid(),
  vessel_id uuid not null,
  alias text not null,
  alias_norm text not null,
  alias_kind text not null,
  origin text not null default 'import',
  batch_id uuid
);

create table if not exists vessels.document (
  id uuid primary key default gen_random_uuid(),
  doc_kind text not null,
  company text,
  doc_number text,
  title text,
  doc_date date,
  library text,
  path text,
  web_url text,
  sp_drive_id text,
  sp_item_id text,
  sender_company text,
  summary text,
  mailbox text,
  outlook_query text,
  batch_id uuid,
  created_at timestamptz not null default now()
);

create table if not exists vessels.vessel_ref (
  id uuid primary key default gen_random_uuid(),
  vessel_id uuid,
  ref_type text not null,
  company text,
  ref_value text not null,
  ref_norm text not null,
  ref_base text,
  source_kind text not null,
  source_document_id uuid,
  confidence text not null default 'medium',
  origin text not null default 'import',
  batch_id uuid
);

create table if not exists vessels.equipment (
  id uuid primary key default gen_random_uuid(),
  vessel_id uuid not null,
  brand_manufacturer text,
  product_family text,
  equipment_family text,
  brand_confidence text,
  classification_signal text,
  record_type text,
  model_or_part_no text,
  part_key text,
  qty text,
  doc_date date,
  doc_type text,
  evidence text,
  confidence text,
  shared_document_vessels integer,
  document_id uuid,
  source text,
  row_hash text not null,
  batch_id uuid
);

create table if not exists vessels.vessel_document (
  vessel_id uuid not null,
  document_id uuid not null,
  link_source text not null,
  primary key (vessel_id, document_id, link_source)
);

create table if not exists vessels.vessel_org (
  vessel_id uuid not null,
  org_name text not null,
  org_norm text not null,
  role text not null default 'counterpart',
  doc_count integer,
  customer_id uuid,
  batch_id uuid,
  primary key (vessel_id, org_norm, role)
);

create table if not exists vessels.vessel_contact (
  id uuid primary key default gen_random_uuid(),
  vessel_id uuid not null,
  contact_text text not null,
  batch_id uuid
);

create table if not exists vessels.possible_duplicate (
  vessel_id_a uuid not null,
  vessel_id_b uuid not null,
  reason text,
  decision text,
  batch_id uuid,
  primary key (vessel_id_a, vessel_id_b)
);

create table if not exists vessels.vessel_key_redirect (
  old_key text primary key,
  vessel_id uuid not null,
  action text,
  batch_id uuid
);

-- ---------------------------------------------------------------------------
-- Staging tables for the import. All source columns are text.
-- ---------------------------------------------------------------------------
create table if not exists vessels.stg_vessels_summary (
  batch_id uuid not null,
  row_no integer not null,
  vessel_id text, vessel_name text, level text, hull_no text, class_type text,
  builder_shipyard text, last_contact text, last_contact_basis text, confidence text,
  doc_backed text, first_seen text, documents_with_contents text, drawing_files text,
  email_threads text, raw_names text, aliases text, former_names text,
  merged_from_keys text, counterpart_organization text, contacts text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_dropped_entries (
  batch_id uuid not null,
  row_no integer not null,
  vessel_id text, vessel_name text, level text, hull_no text, class_type text,
  builder_shipyard text, last_contact text, last_contact_basis text, confidence text,
  doc_backed text, first_seen text, documents_with_contents text, drawing_files text,
  email_threads text, raw_names text, counterpart_organization text, drop_reason text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_equipment (
  batch_id uuid not null,
  row_no integer not null,
  source_file text,
  vessel_id text, brand_manufacturer text, product_family text, equipment_family text,
  brand_confidence text, classification_signal text, record_type text,
  model_or_part_no text, qty text, doc_date text, doc_type text, evidence text,
  confidence text, shared_document_vessels text, source_doc text, source text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_drawings (
  batch_id uuid not null,
  row_no integer not null,
  vessel_id text, drawing_no text, title_from_filename text, file_date text, drawing_path text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_emails (
  batch_id uuid not null,
  row_no integer not null,
  vessel_id text, subject text, first_date text, last_date text, saved_file_path text,
  mailbox text, sender_company text, summary text, outlook_query text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_possible_duplicates (
  batch_id uuid not null,
  row_no integer not null,
  vessel_id_a text, vessel_id_b text, reason text, confidence text, decision text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_cleanup_log (
  batch_id uuid not null,
  row_no integer not null,
  source_id text, target_id text, action text,
  primary key (batch_id, row_no)
);

create table if not exists vessels.stg_reference_extract (
  batch_id uuid not null,
  row_no integer not null,
  path text, ref_type text, ref_value text, company text, vessel_hint text, source_kind text,
  primary key (batch_id, row_no)
);

-- ---------------------------------------------------------------------------

-- Normalized search form: NFKC, uppercase, and dashes, spaces and dots removed.
-- "1279-233" and "1279 233" both become "1279233".
create or replace function vessels.normalize_identifier(raw text)
returns text
language sql
immutable
parallel safe
set search_path = pg_catalog, pg_temp
as $$
  select upper(regexp_replace(normalize(coalesce(raw, ''), NFKC), '[-.[:space:]]', '', 'g'))
$$;

-- Phone-shaped text in a contact. Runs on the NFKC form.
-- Rejects + followed by a digit, a (area code) followed by a digit,
-- 7 or more digits written in groups separated by spaces, dots or dashes,
-- a standalone 7-digit number, and any unbroken run of 10 or more digits.
-- An 8-digit run, such as Hull 12345678, and a short number such as
-- Inmar 2000 Ltd, stay allowed.
create or replace function vessels.contact_text_has_phone(raw text)
returns boolean
language plpgsql
immutable
parallel safe
set search_path = pg_catalog, pg_temp
as $$
declare
  x text := normalize(raw, NFKC);
  m text[];
begin
  if x is null then
    return false;
  end if;
  if x ~ '\+\s*\d' then
    return true;
  end if;
  if x ~ '\(\d{2,4}\)\s*\d' then
    return true;
  end if;
  if x ~ '(^|[^0-9])[0-9]{7}([^0-9]|$)' then
    return true;
  end if;
  if x ~ '[0-9]{10,}' then
    return true;
  end if;
  for m in
    select regexp_matches(x, '([0-9]+(?:[ .-]+[0-9]+)+)', 'g')
  loop
    if length(regexp_replace(m[1], '[^0-9]', '', 'g')) >= 7 then
      return true;
    end if;
  end loop;
  return false;
end;
$$;

-- Constraints. Dropped and re-added so a re-run ends with the same rules.
-- ---------------------------------------------------------------------------
do $$
declare
  c record;
begin
  for c in
    select * from (values
      ('import_batch', 'import_batch_status_known',
        $c$check (status in ('staged','validated','applied','rejected','rolled_back'))$c$),
      ('import_batch', 'import_batch_label_present',
        $c$check (btrim(source_label) <> '')$c$),

      ('vessel', 'vessel_vessel_key_unique', $c$unique (vessel_key)$c$),
      ('vessel', 'vessel_key_present', $c$check (btrim(vessel_key) <> '')$c$),
      ('vessel', 'vessel_name_present', $c$check (btrim(name) <> '')$c$),
      ('vessel', 'vessel_level_known',
        $c$check (level in ('vessel','class','program','customer','non_vessel'))$c$),
      ('vessel', 'vessel_confidence_known',
        $c$check (confidence is null or confidence in ('high','medium','low','n/a'))$c$),
      ('vessel', 'vessel_not_merged_into_self', $c$check (merged_into is distinct from id)$c$),
      ('vessel', 'vessel_merged_into_fkey',
        $c$foreign key (merged_into) references vessels.vessel (id) on delete set null$c$),
      ('vessel', 'vessel_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('vessel_alias', 'vessel_alias_unique', $c$unique (vessel_id, alias_norm, alias_kind)$c$),
      ('vessel_alias', 'vessel_alias_present',
        $c$check (btrim(alias) <> '' and btrim(alias_norm) <> '')$c$),
      ('vessel_alias', 'vessel_alias_kind_known',
        $c$check (alias_kind in ('name','raw_name','alias','former_name','merged_from','hull_label','staff'))$c$),
      ('vessel_alias', 'vessel_alias_origin_known', $c$check (origin in ('import','staff'))$c$),
      ('vessel_alias', 'vessel_alias_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete cascade$c$),
      ('vessel_alias', 'vessel_alias_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('document', 'document_kind_known',
        $c$check (doc_kind in ('quote','invoice','ack','drawing','email','outlook_only','folder','archive_record','other'))$c$),
      ('document', 'document_company_known', $c$check (company is null or company in ('L','S'))$c$),
      ('document', 'document_path_unique', $c$unique (path)$c$),
      -- Outlook-only emails have no file. Archive records may have none.
      -- Every SharePoint document, including saved emails, needs its path.
      ('document', 'document_path_by_kind',
        $c$check (case
             when doc_kind = 'outlook_only' then path is null
             when doc_kind = 'archive_record' then path is null or btrim(path) <> ''
             else path is not null and btrim(path) <> ''
           end)$c$),
      ('document', 'document_outlook_fields_only',
        $c$check (doc_kind = 'outlook_only'
             or (sender_company is null and summary is null and mailbox is null and outlook_query is null))$c$),
      ('document', 'document_outlook_no_link',
        $c$check (doc_kind <> 'outlook_only'
             or (web_url is null and sp_drive_id is null and sp_item_id is null and library is null))$c$),
      ('document', 'document_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('vessel_ref', 'vessel_ref_type_known',
        $c$check (ref_type in ('quote','invoice','customer_po','ffs_order','vendor_order','project','hull','drawing','other'))$c$),
      ('vessel_ref', 'vessel_ref_company_known', $c$check (company is null or company in ('L','S'))$c$),
      ('vessel_ref', 'vessel_ref_present',
        $c$check (btrim(ref_value) <> '' and btrim(ref_norm) <> '')$c$),
      ('vessel_ref', 'vessel_ref_source_known',
        $c$check (source_kind in ('source_doc_path','email_subject','file_name','archive_po','folder_path','app'))$c$),
      ('vessel_ref', 'vessel_ref_confidence_known', $c$check (confidence in ('high','medium','low'))$c$),
      ('vessel_ref', 'vessel_ref_origin_known', $c$check (origin in ('import','staff'))$c$),
      ('vessel_ref', 'vessel_ref_has_target',
        $c$check (vessel_id is not null or source_document_id is not null)$c$),
      ('vessel_ref', 'vessel_ref_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete cascade$c$),
      ('vessel_ref', 'vessel_ref_document_fkey',
        $c$foreign key (source_document_id) references vessels.document (id) on delete cascade$c$),
      ('vessel_ref', 'vessel_ref_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('equipment', 'equipment_row_hash_unique', $c$unique (row_hash)$c$),
      ('equipment', 'equipment_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete cascade$c$),
      ('equipment', 'equipment_document_fkey',
        $c$foreign key (document_id) references vessels.document (id) on delete set null$c$),
      ('equipment', 'equipment_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('vessel_document', 'vessel_document_link_present', $c$check (btrim(link_source) <> '')$c$),
      ('vessel_document', 'vessel_document_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete cascade$c$),
      ('vessel_document', 'vessel_document_document_fkey',
        $c$foreign key (document_id) references vessels.document (id) on delete cascade$c$),

      ('vessel_org', 'vessel_org_present',
        $c$check (btrim(org_name) <> '' and btrim(org_norm) <> '')$c$),
      ('vessel_org', 'vessel_org_role_known', $c$check (role in ('counterpart','builder','operator'))$c$),
      ('vessel_org', 'vessel_org_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete cascade$c$),
      ('vessel_org', 'vessel_org_customer_fkey',
        $c$foreign key (customer_id) references public.customers (id) on delete set null$c$),
      ('vessel_org', 'vessel_org_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('vessel_contact', 'vessel_contact_present', $c$check (btrim(contact_text) <> '')$c$),
      -- Names and companies only: no email addresses, no phone numbers.
      -- Checked on the NFKC form, so full-width digits and a full-width @ count.
      ('vessel_contact', 'vessel_contact_no_email',
        $c$check (normalize(contact_text, NFKC) !~ '@')$c$),
      ('vessel_contact', 'vessel_contact_no_phone',
        $c$check (vessels.contact_text_has_phone(contact_text) = false)$c$),
      ('vessel_contact', 'vessel_contact_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete cascade$c$),
      ('vessel_contact', 'vessel_contact_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('possible_duplicate', 'possible_duplicate_ordered_pair', $c$check (vessel_id_a < vessel_id_b)$c$),
      ('possible_duplicate', 'possible_duplicate_decision_known',
        $c$check (decision is null or decision in ('merge','keep_separate','not_duplicate'))$c$),
      ('possible_duplicate', 'possible_duplicate_a_fkey',
        $c$foreign key (vessel_id_a) references vessels.vessel (id) on delete cascade$c$),
      ('possible_duplicate', 'possible_duplicate_b_fkey',
        $c$foreign key (vessel_id_b) references vessels.vessel (id) on delete cascade$c$),
      ('possible_duplicate', 'possible_duplicate_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('vessel_key_redirect', 'vessel_key_redirect_key_present', $c$check (btrim(old_key) <> '')$c$),
      ('vessel_key_redirect', 'vessel_key_redirect_action_known',
        $c$check (action is null or action in ('merge','rename','drop','hull_recovery'))$c$),
      ('vessel_key_redirect', 'vessel_key_redirect_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete cascade$c$),
      ('vessel_key_redirect', 'vessel_key_redirect_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$)
    ) as v(tbl, name, def)
  loop
    execute format('alter table vessels.%I drop constraint if exists %I', c.tbl, c.name);
    execute format('alter table vessels.%I add constraint %I %s', c.tbl, c.name, c.def);
  end loop;
end $$;

do $$
declare t text;
begin
  foreach t in array array[
    'stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings',
    'stg_emails','stg_possible_duplicates','stg_cleanup_log','stg_reference_extract'
  ]
  loop
    execute format('alter table vessels.%I drop constraint if exists %I', t, t || '_batch_fkey');
    execute format('alter table vessels.%I add constraint %I foreign key (batch_id) references vessels.import_batch (id) on delete cascade', t, t || '_batch_fkey');
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Indexes
-- ---------------------------------------------------------------------------
create index if not exists vessel_name_trgm on vessels.vessel using gin (name extensions.gin_trgm_ops);
create index if not exists vessel_hull_idx on vessels.vessel (hull_no);
create index if not exists vessel_level_idx on vessels.vessel (level, is_dropped);
create index if not exists vessel_merged_into_idx on vessels.vessel (merged_into);
create index if not exists vessel_batch_idx on vessels.vessel (batch_id);

create index if not exists vessel_alias_trgm on vessels.vessel_alias using gin (alias_norm extensions.gin_trgm_ops);
create index if not exists vessel_alias_norm_idx on vessels.vessel_alias (alias_norm);
create index if not exists vessel_alias_batch_idx on vessels.vessel_alias (batch_id);

create index if not exists vessel_ref_norm_idx on vessels.vessel_ref (ref_norm);
create index if not exists vessel_ref_base_idx on vessels.vessel_ref (ref_base);
create index if not exists vessel_ref_norm_trgm on vessels.vessel_ref using gin (ref_norm extensions.gin_trgm_ops);
create index if not exists vessel_ref_vessel_idx on vessels.vessel_ref (vessel_id);
create index if not exists vessel_ref_document_idx on vessels.vessel_ref (source_document_id);

create index if not exists equipment_part_trgm on vessels.equipment using gin (part_key extensions.gin_trgm_ops);
create index if not exists equipment_part_key_idx on vessels.equipment (part_key);
create index if not exists equipment_vessel_idx on vessels.equipment (vessel_id);
create index if not exists equipment_document_idx on vessels.equipment (document_id);

create index if not exists document_kind_idx on vessels.document (doc_kind, doc_date desc);
create index if not exists document_number_idx on vessels.document (doc_number);
create index if not exists vessel_document_document_idx on vessels.vessel_document (document_id);

create index if not exists vessel_org_trgm on vessels.vessel_org using gin (org_norm extensions.gin_trgm_ops);
create index if not exists vessel_org_customer_idx on vessels.vessel_org (customer_id);
create index if not exists vessel_contact_vessel_idx on vessels.vessel_contact (vessel_id);
create index if not exists possible_duplicate_b_idx on vessels.possible_duplicate (vessel_id_b);
create index if not exists vessel_key_redirect_vessel_idx on vessels.vessel_key_redirect (vessel_id);



-- ---------------------------------------------------------------------------
-- V1 addendum: reference types, part-number variants, platforms,
-- and alias sources, so later search work needs no further migration.
-- ---------------------------------------------------------------------------

-- Earlier drafts of this branch had web-request tables. They are not part of V1.
-- Drop them if a local re-run still has them. Safe when they were never created.
drop table if exists vessels.web_request_identifier;
drop table if exists vessels.web_request_vessel;
alter table vessels.vessel_ref drop column if exists request_id;

-- Reference types live in a lookup table, so a new type is one inserted row.
create table if not exists vessels.ref_type (
  code text primary key,
  label text not null,
  normalize_as text not null default 'alnum',
  description text
);

alter table vessels.vessel_alias add column if not exists source_kind text;
alter table vessels.vessel_alias add column if not exists source_detail text;

create table if not exists vessels.part (
  id uuid primary key default gen_random_uuid(),
  canonical_key text not null,
  display_part_no text not null,
  config_suffix text,
  description text,
  inventory_part_key text,
  origin text not null default 'import',
  batch_id uuid,
  created_at timestamptz not null default now()
);

create table if not exists vessels.part_variant (
  id uuid primary key default gen_random_uuid(),
  part_id uuid not null,
  variant text not null,
  variant_key text not null,
  variant_kind text not null,
  prefix text,
  config_suffix text,
  source_kind text,
  source_detail text,
  batch_id uuid
);

create table if not exists vessels.part_platform (
  id uuid primary key default gen_random_uuid(),
  part_id uuid not null,
  platform_code text not null,
  platform_type text not null,
  platform_class text,
  vessel_id uuid,
  hull_from integer,
  hull_to integer,
  confidence text not null default 'medium',
  source_kind text,
  source_detail text,
  batch_id uuid
);

alter table vessels.equipment add column if not exists part_id uuid;

alter table vessels.vessel_ref add column if not exists part_id uuid;

insert into vessels.ref_type (code, label, normalize_as, description) values
  ('quote', 'Quote number', 'alnum', 'Quote number. Store the company, because numbers repeat across companies.'),
  ('invoice', 'Invoice number', 'alnum', 'Invoice number. Store the company.'),
  ('po', 'Purchase order', 'alnum', 'Purchase order number.'),
  ('customer_po', 'Customer PO', 'alnum', 'Customer PO number, kept from the original V1 list.'),
  ('ffs_ref', 'FFS reference', 'alnum', 'FFS reference such as A105024-1. Keep the suffix in ref_norm and the base in ref_base.'),
  ('ffs_order', 'FFS order', 'alnum', 'FFS order number, kept from the original V1 list.'),
  ('vendor_order', 'Vendor order', 'alnum', 'Vendor order number.'),
  ('solicitation', 'Solicitation / RFQ', 'alnum', 'Solicitation or RFQ number, such as SPE... or 70Z..., with or without dashes.'),
  ('nsn', 'NSN', 'digits', 'National stock number. ref_norm is digits only, so dashed and undashed forms match.'),
  ('niin', 'NIIN', 'digits', 'National item identification number, the last 9 digits of an NSN. ref_norm is digits only; keep leading zeros.'),
  ('serial', 'Serial number', 'alnum', 'Equipment serial number, such as a 7-digit Wynn serial.'),
  ('project', 'Project', 'alnum', 'Project number or name.'),
  ('hull', 'Hull number', 'alnum', 'Hull number.'),
  ('drawing', 'Drawing number', 'alnum', 'Drawing number.'),
  ('part', 'Part number', 'alnum', 'Part number recorded as a reference.'),
  ('other', 'Other reference', 'alnum', 'Any other reference number.')
on conflict (code) do nothing;

do $$
declare
  c record;
begin
  for c in
    select * from (values
      ('ref_type', 'ref_type_code_format', $c$check (code ~ '^[a-z][a-z0-9_]*$')$c$),
      ('ref_type', 'ref_type_normalize_known', $c$check (normalize_as in ('alnum','digits'))$c$),

      ('vessel_alias', 'vessel_alias_source_known',
        $c$check (source_kind is null or source_kind in
          ('vessel_name','raw_vessel_string','equipment_record','file_name','folder_path','email_subject',
           'toby_mailbox','quote_reference','curated_list','manual'))$c$),

      ('part', 'part_canonical_unique', $c$unique (canonical_key)$c$),
      ('part', 'part_canonical_format', $c$check (canonical_key ~ '^[A-Z0-9]+$')$c$),
      ('part', 'part_display_present', $c$check (btrim(display_part_no) <> '')$c$),
      ('part', 'part_config_format', $c$check (config_suffix is null or config_suffix ~ '^[A-Z0-9]+$')$c$),
      ('part', 'part_origin_known', $c$check (origin in ('import','staff'))$c$),
      ('part', 'part_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('part_variant', 'part_variant_unique', $c$unique (variant_key, part_id)$c$),
      ('part_variant', 'part_variant_format', $c$check (variant_key ~ '^[A-Z0-9]+$' and btrim(variant) <> '')$c$),
      ('part_variant', 'part_variant_kind_known',
        $c$check (variant_kind in ('as_written','no_im_prefix','no_sp_prefix','no_platform_prefix','base_without_config','revision_stripped','wildcard_family','other'))$c$),
      ('part_variant', 'part_variant_part_fkey',
        $c$foreign key (part_id) references vessels.part (id) on delete cascade$c$),
      ('part_variant', 'part_variant_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('part_platform', 'part_platform_unique', $c$unique nulls not distinct (part_id, platform_code, vessel_id)$c$),
      ('part_platform', 'part_platform_code_format', $c$check (platform_code ~ '^[A-Z0-9-]+$')$c$),
      ('part_platform', 'part_platform_type_known',
        $c$check (platform_type in ('class','program','hull','platform','other'))$c$),
      ('part_platform', 'part_platform_hull_range',
        $c$check (hull_from is null or hull_to is null or hull_from <= hull_to)$c$),
      ('part_platform', 'part_platform_confidence_known', $c$check (confidence in ('high','medium','low'))$c$),
      ('part_platform', 'part_platform_part_fkey',
        $c$foreign key (part_id) references vessels.part (id) on delete cascade$c$),
      ('part_platform', 'part_platform_vessel_fkey',
        $c$foreign key (vessel_id) references vessels.vessel (id) on delete set null$c$),
      ('part_platform', 'part_platform_batch_fkey',
        $c$foreign key (batch_id) references vessels.import_batch (id) on delete set null$c$),

      ('equipment', 'equipment_part_fkey',
        $c$foreign key (part_id) references vessels.part (id) on delete set null$c$),

      ('vessel_ref', 'vessel_ref_type_fkey',
        $c$foreign key (ref_type) references vessels.ref_type (code) on update cascade$c$),
      ('vessel_ref', 'vessel_ref_digits_normalized',
        $c$check (ref_type not in ('nsn','niin') or ref_norm ~ '^[0-9]+$')$c$),
      ('vessel_ref', 'vessel_ref_nsn_length',
        $c$check (ref_type <> 'nsn' or length(ref_norm) = 13)$c$),
      ('vessel_ref', 'vessel_ref_niin_length',
        $c$check (ref_type <> 'niin' or length(ref_norm) = 9)$c$),
      ('vessel_ref', 'vessel_ref_part_fkey',
        $c$foreign key (part_id) references vessels.part (id) on delete set null$c$)
    ) as v(tbl, name, def)
  loop
    execute format('alter table vessels.%I drop constraint if exists %I', c.tbl, c.name);
    execute format('alter table vessels.%I add constraint %I %s', c.tbl, c.name, c.def);
  end loop;
end $$;

-- The old fixed list of reference types is replaced by the lookup table.
alter table vessels.vessel_ref drop constraint if exists vessel_ref_type_known;

-- A reference may now point at a part as well as a vessel or a document.
alter table vessels.vessel_ref drop constraint if exists vessel_ref_has_target;
alter table vessels.vessel_ref add constraint vessel_ref_has_target
  check (vessel_id is not null or source_document_id is not null or part_id is not null);

alter table vessels.vessel_ref drop constraint if exists vessel_ref_source_known;
alter table vessels.vessel_ref add constraint vessel_ref_source_known
  check (source_kind in ('source_doc_path','email_subject','file_name','archive_po','folder_path','app',
                         'raw_quote','nsn_crossref'));

create index if not exists vessel_ref_type_norm_idx on vessels.vessel_ref (ref_type, ref_norm);
create index if not exists vessel_ref_part_idx on vessels.vessel_ref (part_id);
create index if not exists vessel_alias_source_idx on vessels.vessel_alias (source_kind);

create index if not exists part_canonical_prefix_idx on vessels.part (canonical_key text_pattern_ops);
create index if not exists part_canonical_trgm on vessels.part using gin (canonical_key extensions.gin_trgm_ops);
create index if not exists part_inventory_key_idx on vessels.part (inventory_part_key);
create index if not exists part_variant_prefix_idx on vessels.part_variant (variant_key text_pattern_ops);
create index if not exists part_variant_trgm on vessels.part_variant using gin (variant_key extensions.gin_trgm_ops);
create index if not exists part_variant_part_idx on vessels.part_variant (part_id);
create index if not exists part_platform_code_idx on vessels.part_platform (platform_code);
create index if not exists part_platform_vessel_idx on vessels.part_platform (vessel_id);
create index if not exists equipment_part_id_idx on vessels.equipment (part_id);



-- Length caps on free-text document fields. Generous, so real titles and summaries fit.
do $$
declare c record;
begin
  for c in
    select * from (values
      ('document', 'document_title_len', $c$check (title is null or length(title) <= 500)$c$),
      ('document', 'document_summary_len', $c$check (summary is null or length(summary) <= 4000)$c$),
      ('document', 'document_mailbox_len', $c$check (mailbox is null or length(mailbox) <= 320)$c$),
      ('document', 'document_outlook_query_len', $c$check (outlook_query is null or length(outlook_query) <= 2000)$c$),
      ('document', 'document_sender_company_len', $c$check (sender_company is null or length(sender_company) <= 300)$c$)
    ) as v(tbl, name, def)
  loop
    execute format('alter table vessels.%I drop constraint if exists %I', c.tbl, c.name);
    execute format('alter table vessels.%I add constraint %I %s', c.tbl, c.name, c.def);
  end loop;
end $$;

-- ---------------------------------------------------------------------------

-- Stored identifier keys must already be in the normalized search form.
do $$
declare c record;
begin
  for c in
    select * from (values
      ('vessel_ref', 'vessel_ref_norm_normalized',
        $c$check (ref_norm = vessels.normalize_identifier(ref_norm) and ref_norm <> '')$c$),
      ('vessel_ref', 'vessel_ref_base_normalized',
        $c$check (ref_base is null or (ref_base = vessels.normalize_identifier(ref_base) and ref_base <> ''))$c$),
      ('part', 'part_canonical_normalized',
        $c$check (canonical_key = vessels.normalize_identifier(canonical_key))$c$),
      ('part_variant', 'part_variant_normalized',
        $c$check (variant_key = vessels.normalize_identifier(variant_key))$c$),
      ('equipment', 'equipment_part_key_normalized',
        $c$check (part_key is null or part_key = vessels.normalize_identifier(part_key))$c$)
    ) as v(tbl, name, def)
  loop
    execute format('alter table vessels.%I drop constraint if exists %I', c.tbl, c.name);
    execute format('alter table vessels.%I add constraint %I %s', c.tbl, c.name, c.def);
  end loop;
end $$;


-- Prefix search (LIKE 'abc%') and substring search (ILIKE '%abc%') on identifiers.
create index if not exists vessel_ref_norm_prefix_idx on vessels.vessel_ref (ref_norm text_pattern_ops);
create index if not exists vessel_ref_base_prefix_idx on vessels.vessel_ref (ref_base text_pattern_ops);
create index if not exists vessel_ref_base_trgm on vessels.vessel_ref using gin (ref_base extensions.gin_trgm_ops);
create index if not exists equipment_part_key_prefix_idx on vessels.equipment (part_key text_pattern_ops);
create index if not exists vessel_alias_norm_prefix_idx on vessels.vessel_alias (alias_norm text_pattern_ops);
create index if not exists vessel_name_prefix_idx on vessels.vessel (name text_pattern_ops);
create index if not exists part_platform_code_prefix_idx on vessels.part_platform (platform_code text_pattern_ops);
create index if not exists part_platform_code_trgm on vessels.part_platform using gin (platform_code extensions.gin_trgm_ops);

-- Who may read: a signed-in staff member. Read only.
-- ---------------------------------------------------------------------------
revoke all on schema vessels from public, anon, authenticated;
revoke all on all tables in schema vessels from public, anon, authenticated;
revoke all on all sequences in schema vessels from public, anon, authenticated;
revoke all on all functions in schema vessels from public, anon, authenticated;
revoke execute on all functions in schema vessels from public;
-- The contact check calls this function, and checks run as the writer.
grant execute on function vessels.contact_text_has_phone(text) to service_role;
grant execute on function vessels.normalize_identifier(text) to service_role;

grant usage on schema vessels to authenticated, service_role;
grant select on all tables in schema vessels to authenticated;
-- Trigram operators live in extensions. Supabase grants this already; repeated here for invoker searches.
grant usage on schema extensions to authenticated;
grant select, insert, update, delete on all tables in schema vessels to service_role;

-- Future tables in this schema start locked the same way.
alter default privileges in schema vessels revoke all on tables from public, anon;
alter default privileges in schema vessels revoke insert, update, delete, truncate, references, trigger on tables from authenticated;
alter default privileges in schema vessels revoke execute on functions from public;

do $$
declare t text;
begin
  foreach t in array array[
    'import_batch','vessel','vessel_alias','vessel_ref','equipment','document',
    'vessel_document','vessel_org','vessel_contact','possible_duplicate',
    'vessel_key_redirect',
    'stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings',
    'stg_emails','stg_possible_duplicates','stg_cleanup_log','stg_reference_extract',
    'ref_type','part','part_variant','part_platform'
  ]
  loop
    execute format('alter table vessels.%I enable row level security', t);
    execute format('drop policy if exists "staff read %1$s" on vessels.%1$I', t);
    execute format('create policy "staff read %1$s" on vessels.%1$I for select to authenticated '
                   'using (exists (select 1 from public.profiles p where p.id = (select auth.uid())))', t);
  end loop;
end $$;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect one row per vessels table (23), each with
-- rls_on = true, staff_read_policies = 1, write_policies = 0,
-- anon_select = false, authenticated_select = true,
-- authenticated_insert / update / delete = false.
select c.relname as table_name,
       c.relrowsecurity as rls_on,
       (select count(*) from pg_policies p
         where p.schemaname = 'vessels' and p.tablename = c.relname and p.cmd = 'SELECT') as staff_read_policies,
       (select count(*) from pg_policies p
         where p.schemaname = 'vessels' and p.tablename = c.relname and p.cmd <> 'SELECT') as write_policies,
       has_table_privilege('anon', c.oid, 'SELECT') as anon_select,
       has_table_privilege('authenticated', c.oid, 'SELECT') as authenticated_select,
       has_table_privilege('authenticated', c.oid, 'INSERT') as authenticated_insert,
       has_table_privilege('authenticated', c.oid, 'UPDATE') as authenticated_update,
       has_table_privilege('authenticated', c.oid, 'DELETE') as authenticated_delete
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'vessels' and c.relkind = 'r'
order by c.relname;
