-- =============================================================================
-- VESSELS V1 - schema, indexes, row security and grants for the Vessels data.
--
-- Schema and RLS only. No app code, no import, no search functions yet.
-- Run once in the Supabase SQL editor, only after QA passes this PR and Kyle
-- approves this exact step. Safe to re-run.
--
-- No records and no customer data in this file. Every table is created empty.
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
--
-- Outlook-only emails are rows in vessels.document with doc_kind =
-- 'outlook_only' and no path. Emails saved on SharePoint are doc_kind 'email'
-- and need a path, like every other SharePoint document.
--
-- Who may read: a signed-in staff member (a row in public.profiles), read only.
-- No insert/update/delete policy and no write grant for authenticated or anon.
-- The eight stg_* tables give authenticated no access at all; only the service role
-- and the owner can use them.
-- Imports run as the SQL editor role or the service role.
-- The "vessels" schema is NOT added to the API's exposed schemas. Later PRs
-- reach it only through public functions.
--
-- Rule for later changes: every function added to the vessels schema must
-- carry its own REVOKE EXECUTE ... FROM PUBLIC. PostgreSQL does not let a
-- schema-specific default privilege remove the global grant of EXECUTE to
-- PUBLIC on new functions. This file does not change global default privileges.
--
-- Rollback: schema/archive/ves1_vessels_rollback.sql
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
  -- Keep the original V1 phone pattern, which also covers other separators.
  if x ~ '[0-9]{3}[^0-9A-Za-z]?[0-9]{3}[^0-9A-Za-z]?[0-9]{4}' then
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
-- Who may read: a signed-in staff member. Read only.
-- ---------------------------------------------------------------------------
revoke all on schema vessels from public, anon, authenticated;
revoke all on all tables in schema vessels from public, anon, authenticated;
revoke all on all sequences in schema vessels from public, anon, authenticated;
revoke all on all functions in schema vessels from public, anon, authenticated;
revoke execute on function vessels.contact_text_has_phone(text) from public, anon, authenticated;
-- The contact check calls this function, and checks run as the writer.
grant execute on function vessels.contact_text_has_phone(text) to service_role;

grant usage on schema vessels to authenticated, service_role;
grant select on all tables in schema vessels to authenticated;
-- Trigram operators live in extensions. Supabase grants this already; repeated here for invoker searches.
grant usage on schema extensions to authenticated;
grant select, insert, update, delete on all tables in schema vessels to service_role;

-- Staging tables: only service_role (and the owner) has access.
revoke all on table
  vessels.stg_vessels_summary,
  vessels.stg_dropped_entries,
  vessels.stg_equipment,
  vessels.stg_drawings,
  vessels.stg_emails,
  vessels.stg_possible_duplicates,
  vessels.stg_cleanup_log,
  vessels.stg_reference_extract
from public, anon, authenticated;

-- Future tables in this schema start locked the same way.
alter default privileges in schema vessels revoke all on tables from public, anon;
alter default privileges in schema vessels revoke insert, update, delete, truncate, references, trigger on tables from authenticated;

do $$
declare t text;
begin
  foreach t in array array[
    'import_batch','vessel','vessel_alias','vessel_ref','equipment','document',
    'vessel_document','vessel_org','vessel_contact','possible_duplicate',
    'vessel_key_redirect',
    'stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings',
    'stg_emails','stg_possible_duplicates','stg_cleanup_log','stg_reference_extract'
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

-- Read-only after-check. Expect one row per vessels table (19), each with
-- rls_on = true, staff_read_policies = 1, write_policies = 0,
-- anon_select = false, authenticated_select = true for the 11 non-staging tables,
-- authenticated_select = false for the 8 stg_* tables,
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
