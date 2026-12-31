-- =============================================================================
-- VESSELS V10b - Inactive labels, "Moved or removed" document flags, lock hardening
--
-- Add-only on top of V10 (schema/ves10_refresh.sql). Adds one nullable column
-- vessels.document.missing_since_batch and replaces these functions in place:
--   public.vessel_search        adds output column is_active; inactive vessels
--                               sort below active ones inside each tier.
--   public.vessel_detail        adds missing_since_batch / moved_or_removed to
--                               each document; flagged documents sort last.
--   vessels.ves10_run_refresh   flags documents missing from the applied batch.
--   vessels.ves10_rollback_refresh  restores missing_since_batch from the snapshot.
--   vessels.ves10_capture_delta, ves10_state_checksum, ves10_clear_staging.
-- Refresh, rollback and clear_staging now serialize on
--   LOCK TABLE vessels.refresh_snapshot IN EXCLUSIVE MODE NOWAIT
-- instead of an advisory lock. Only the table owner can take that lock, so
-- neither a staff session nor service_role can block a refresh.
-- Rollback: schema/ves10b_labels_rollback.sql restores V10 exactly.
-- =============================================================================

begin;

set local lock_timeout = '10s';

alter table vessels.document add column if not exists missing_since_batch uuid;

do $fk$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'document_missing_since_batch_fkey'
      and conrelid = 'vessels.document'::regclass
  ) then
    alter table vessels.document
      add constraint document_missing_since_batch_fkey
      foreign key (missing_since_batch) references vessels.import_batch (id) on delete set null;
  end if;
end $fk$;

comment on column vessels.document.missing_since_batch is
  'V10b: batch that first found this import document absent from the rebuild (moved or removed). Null = present. Never deletes the row.';

-- V10b: the snapshot tables are only used by the owner's refresh and rollback.
-- No Edge Function or script needs service_role access to them. Save the exact
-- V10 privileges so the migration rollback can restore them.
create table if not exists vessels.ves10b_saved_grant (
  table_name text not null,
  privilege_type text not null,
  column_name text,
  is_grantable boolean not null
);
alter table vessels.ves10b_saved_grant enable row level security;
revoke all on table vessels.ves10b_saved_grant from public, anon, authenticated, service_role;

do $save$
declare
  t text;
begin
  -- A reinstall must not overwrite the grants saved by the first install.
  if pg_catalog.obj_description('vessels.ves10b_saved_grant'::regclass, 'pg_class') is null then
    foreach t in array array['vessels.refresh_snapshot','vessels.refresh_snapshot_row'] loop
      insert into vessels.ves10b_saved_grant (table_name, privilege_type, column_name, is_grantable)
      select t, a.privilege_type, null, a.is_grantable
      from pg_catalog.pg_class c, lateral pg_catalog.aclexplode(c.relacl) a
      where c.oid = t::regclass and a.grantee = 'service_role'::regrole;

      insert into vessels.ves10b_saved_grant (table_name, privilege_type, column_name, is_grantable)
      select t, a.privilege_type, att.attname, a.is_grantable
      from pg_catalog.pg_attribute att, lateral pg_catalog.aclexplode(att.attacl) a
      where att.attrelid = t::regclass and att.attnum > 0 and not att.attisdropped
        and a.grantee = 'service_role'::regrole;
    end loop;
    comment on table vessels.ves10b_saved_grant is 'V10b: V10 service_role grants on snapshot tables, restored by the V10b migration rollback.';
  end if;
end $save$;

revoke select, insert, update, delete, truncate, references, trigger, maintain
  on table vessels.refresh_snapshot, vessels.refresh_snapshot_row from service_role;

do $cols$
declare g record;
begin
  for g in select * from vessels.ves10b_saved_grant where column_name is not null loop
    execute pg_catalog.format('revoke %s (%I) on table %s from service_role', g.privilege_type, g.column_name, g.table_name);
  end loop;
end $cols$;

-- Mutex: EXCLUSIVE NOWAIT lock on vessels.refresh_snapshot. EXCLUSIVE (not ACCESS EXCLUSIVE) lets the
-- rollback function compile: its refresh_snapshot%rowtype declaration takes AccessShareLock,
-- which ACCESS EXCLUSIVE would block before the function body starts. Staff roles have no
-- privilege on that table, so they cannot take this lock.
create or replace function vessels.ves10b_try_refresh_lock()
returns boolean
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
begin
  begin
    lock table vessels.refresh_snapshot in exclusive mode nowait;
  exception
    when lock_not_available then
      return false;
  end;
  return true;
end;
$$;

-- Flag / unflag documents after the V2 apply, while staging rows still exist
-- and delta capture is still on.
create or replace function vessels.ves10b_flag_missing_documents(p_batch_id uuid)
returns integer
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_flagged integer := 0;
begin
  -- Present paths: equipment source docs, drawings, saved email files.
  create temporary table if not exists _ves10b_paths (path text primary key) on commit drop;
  truncate table _ves10b_paths;
  insert into _ves10b_paths
  select distinct btrim(source_doc) from vessels.stg_equipment
   where batch_id = p_batch_id and coalesce(btrim(source_doc), '') <> ''
  union
  select distinct btrim(drawing_path) from vessels.stg_drawings
   where batch_id = p_batch_id and coalesce(btrim(drawing_path), '') <> ''
  union
  select distinct btrim(saved_file_path) from vessels.stg_emails
   where batch_id = p_batch_id and coalesce(btrim(saved_file_path), '') <> '';

  -- Present Outlook-only keys (same formula as ves2_apply_batch step 3b).
  create temporary table if not exists _ves10b_okeys (source_key text primary key) on commit drop;
  truncate table _ves10b_okeys;
  insert into _ves10b_okeys
  select distinct
    'outlook:' || md5(
      coalesce(btrim(mailbox), '') || '|' ||
      coalesce(btrim(last_date), '') || '|' ||
      coalesce(btrim(first_date), '') || '|' ||
      coalesce(btrim(subject), '') || '|' ||
      coalesce(btrim(vessel_id), '')
    )
  from vessels.stg_emails
  where batch_id = p_batch_id and coalesce(btrim(saved_file_path), '') = '';

  analyze _ves10b_paths;
  analyze _ves10b_okeys;

  -- Path documents (SharePoint files). Skip when the batch staged no path rows
  -- at all, so a vessels-only partial load never flags every document.
  if exists (select 1 from _ves10b_paths) then
    update vessels.document d
       set missing_since_batch = p_batch_id
     where d.path is not null
       and d.missing_since_batch is null
       and not exists (select 1 from _ves10b_paths p where p.path = d.path);
    get diagnostics v_flagged = row_count;

    update vessels.document d
       set missing_since_batch = null
     where d.path is not null
       and d.missing_since_batch is not null
       and exists (select 1 from _ves10b_paths p where p.path = d.path);
  end if;

  -- Outlook-only records: flag only when their source_key is absent from the
  -- batch, and only when the batch staged Outlook-only rows at all.
  if exists (select 1 from _ves10b_okeys) then
    update vessels.document d
       set missing_since_batch = p_batch_id
     where d.doc_kind = 'outlook_only'
       and d.missing_since_batch is null
       and not exists (select 1 from _ves10b_okeys k where k.source_key = d.source_key);

    update vessels.document d
       set missing_since_batch = null
     where d.doc_kind = 'outlook_only'
       and d.missing_since_batch is not null
       and exists (select 1 from _ves10b_okeys k where k.source_key = d.source_key);
  end if;

  return v_flagged;
end;
$$;


-- ---------------------------------------------------------------------------
-- Delta capture gate: backend must hold the refresh_snapshot exclusive lock
-- ---------------------------------------------------------------------------

create or replace function vessels.ves10_capture_delta()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_batch_txt text := pg_catalog.current_setting('ves10.capture_batch_id', true);
  v_batch_id uuid;
  v_key text;
  v_op text := lower(tg_op);
  v_before jsonb := null;
  v_row jsonb;
begin
  if v_batch_txt is null or v_batch_txt = '' then
    return null;
  end if;
  -- Unfakeable gate: require table owner AND this backend holding the
  -- exclusive transaction-level ves10_refresh advisory lock.
  if not pg_catalog.pg_has_role(
       current_user,
       (select c.relowner from pg_catalog.pg_class c where c.oid = 'vessels.refresh_snapshot_row'::regclass),
       'USAGE'
     )
     or not exists (
       select 1
       from pg_catalog.pg_locks l
       where l.pid = pg_catalog.pg_backend_pid()
         and l.locktype = 'relation'
         and l.relation = 'vessels.refresh_snapshot'::regclass
         and l.mode in ('ExclusiveLock', 'AccessExclusiveLock')
         and l.granted
     ) then
    return null;
  end if;
  v_batch_id := v_batch_txt::uuid;

  if tg_op = 'INSERT' then
    v_row := to_jsonb(new);
    if tg_table_name in ('vessel_alias', 'vessel_ref', 'part_reference', 'part_index',
                         'vessel_alias_extra', 'platform_map', 'search_term', 'org_alias')
       and coalesce(v_row ->> 'origin', 'import') <> 'import' then
      return null;
    end if;
  else
    v_row := to_jsonb(old);
    if tg_table_name = 'vessel' and (v_row ->> 'staff_edited_at') is not null then
      return null;
    end if;
    if tg_table_name in ('vessel_alias', 'vessel_ref', 'part_reference', 'part_index',
                         'vessel_alias_extra', 'platform_map', 'search_term', 'org_alias')
       and coalesce(v_row ->> 'origin', 'import') <> 'import' then
      return null;
    end if;
    if tg_table_name = 'search_term' then
      v_before := v_row - 'term_tsv';
    else
      v_before := v_row;
    end if;
  end if;

  if tg_table_name = 'vessel_document' then
    v_key := (v_row ->> 'vessel_id') || '|' || (v_row ->> 'document_id') || '|' || (v_row ->> 'link_source');
  elsif tg_table_name = 'vessel_org' then
    v_key := (v_row ->> 'vessel_id') || '|' || (v_row ->> 'org_norm') || '|' || (v_row ->> 'role');
  elsif tg_table_name = 'possible_duplicate' then
    v_key := (v_row ->> 'vessel_id_a') || '|' || (v_row ->> 'vessel_id_b');
  elsif tg_table_name = 'vessel_key_redirect' then
    v_key := v_row ->> 'old_key';
  else
    v_key := v_row ->> 'id';
  end if;

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, op, before_data)
  values (v_batch_id, tg_table_name, v_key, v_op, v_before)
  on conflict (batch_id, table_name, row_key) do nothing;

  return null;
end;
$$;

do $$
declare
  t text;
begin
  foreach t in array array[
    'vessel', 'vessel_alias', 'document', 'equipment', 'vessel_document',
    'vessel_org', 'vessel_contact', 'possible_duplicate', 'vessel_key_redirect',
    'vessel_ref', 'part_reference', 'part_index', 'vessel_alias_extra',
    'platform_map', 'search_term', 'org_alias'
  ]
  loop
    execute format('drop trigger if exists ves10_delta_%1$s on vessels.%1$I', t);
    execute format(
      'create trigger ves10_delta_%1$s '
      'after insert or update or delete on vessels.%1$I '
      'for each row '
      'when (pg_catalog.current_setting(''ves10.capture_batch_id'', true) is not null '
      '  and pg_catalog.current_setting(''ves10.capture_batch_id'', true) <> '''') '
      'execute function vessels.ves10_capture_delta()',
      t
    );
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 5. Deterministic IMPORT-ONLY checksum over live vessel data
--    Hashes only import-owned rows and columns so later staff edits do not
--    invalidate rollback checksum_matched.

create or replace function vessels.ves10_state_checksum()
returns text
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_h_vessel text;
  v_h_alias text;
  v_h_doc text;
  v_h_eq text;
  v_h_vdoc text;
  v_h_org text;
  v_h_contact text;
  v_h_dup text;
  v_h_redir text;
  v_h_ref text;
  v_h_pref text;
  v_h_pidx text;
  v_h_aext text;
  v_h_pmap text;
  v_h_sterm text;
  v_h_oalias text;
begin
  -- Import-owned vessels only (exclude staff-edited vessels)
  select md5(coalesce(string_agg(
    concat_ws('|',
      vessel_key, name, level, is_dropped::text, is_active::text,
      coalesce(hull_no, ''), coalesce(class_type, ''), coalesce(builder_shipyard, ''),
      coalesce(doc_backed::text, ''), coalesce(confidence, ''),
      coalesce(last_contact::text, ''), coalesce(last_contact_basis, ''),
      coalesce(first_seen::text, ''), coalesce(documents_with_contents::text, ''),
      coalesce(drawing_files::text, ''), coalesce(email_threads::text, ''),
      coalesce(merged_into::text, '')
    ),
    E'\n' order by vessel_key
  ), ''))
  into v_h_vessel
  from vessels.vessel
  where staff_edited_at is null;

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, alias, alias_norm, alias_kind),
    E'\n' order by vessel_id, alias_norm, alias_kind
  ), ''))
  into v_h_alias
  from vessels.vessel_alias
  where origin = 'import';

  -- Exclude staff-owned saved_document_id from import checksum
  select md5(coalesce(string_agg(
    concat_ws('|',
      doc_kind, coalesce(company, ''), coalesce(doc_number, ''), coalesce(title, ''),
      coalesce(doc_date::text, ''), coalesce(library, ''), coalesce(path, ''), coalesce(missing_since_batch::text, ''),
      coalesce(source_key, ''), coalesce(sender_company, ''), coalesce(summary, ''),
      coalesce(mailbox, ''), coalesce(outlook_query, '')
    ),
    E'\n' order by coalesce(path, ''), coalesce(source_key, ''), id
  ), ''))
  into v_h_doc
  from vessels.document;

  select md5(coalesce(string_agg(
    concat_ws('|',
      row_hash, vessel_id::text, coalesce(brand_manufacturer, ''),
      coalesce(product_family, ''), coalesce(equipment_family, ''),
      coalesce(brand_confidence, ''), coalesce(classification_signal, ''),
      coalesce(record_type, ''), coalesce(model_or_part_no, ''), coalesce(part_key, ''),
      coalesce(qty, ''), coalesce(doc_date::text, ''), coalesce(doc_type, ''),
      coalesce(evidence, ''), coalesce(confidence, ''),
      coalesce(shared_document_vessels::text, ''), coalesce(document_id::text, ''),
      coalesce(source, '')
    ),
    E'\n' order by row_hash
  ), ''))
  into v_h_eq
  from vessels.equipment;

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, document_id::text, link_source),
    E'\n' order by vessel_id, document_id, link_source
  ), ''))
  into v_h_vdoc
  from vessels.vessel_document;

  -- Exclude staff-linked customer_id from import checksum
  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, org_name, org_norm, role, coalesce(doc_count::text, '')),
    E'\n' order by vessel_id, org_norm, role
  ), ''))
  into v_h_org
  from vessels.vessel_org;

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, contact_text),
    E'\n' order by vessel_id, contact_text
  ), ''))
  into v_h_contact
  from vessels.vessel_contact;

  -- Exclude staff decision from import checksum
  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id_a::text, vessel_id_b::text, coalesce(reason, '')),
    E'\n' order by vessel_id_a, vessel_id_b
  ), ''))
  into v_h_dup
  from vessels.possible_duplicate;

  select md5(coalesce(string_agg(
    concat_ws('|', old_key, vessel_id::text, coalesce(action, '')),
    E'\n' order by old_key
  ), ''))
  into v_h_redir
  from vessels.vessel_key_redirect;

  select md5(coalesce(string_agg(
    concat_ws('|',
      coalesce(ref_hash, id::text), coalesce(vessel_id::text, ''),
      ref_type, coalesce(company, ''), ref_value, ref_norm, coalesce(ref_base, ''),
      source_kind, coalesce(source_document_id::text, ''), confidence, coalesce(part_code, '')
    ),
    E'\n' order by coalesce(ref_hash, id::text)
  ), ''))
  into v_h_ref
  from vessels.vessel_ref
  where origin = 'import';

  select md5(coalesce(string_agg(
    concat_ws('|', ref_type, ref_norm, part_key, coalesce(part_display, ''), source_kind, coalesce(source_key, ''), conflict::text),
    E'\n' order by ref_type, ref_norm, part_key, source_kind, coalesce(source_key, '')
  ), ''))
  into v_h_pref
  from vessels.part_reference
  where origin = 'import';

  select md5(coalesce(string_agg(
    concat_ws('|', equipment_id::text, vessel_id::text, part_display, part_key, variant_key, variant_kind, coalesce(description, '')),
    E'\n' order by equipment_id, variant_key, variant_kind
  ), ''))
  into v_h_pidx
  from vessels.part_index
  where origin = 'import';

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, alias, alias_norm, source_kind, coalesce(source_key, ''), confidence, review_state),
    E'\n' order by vessel_id, alias_norm, source_kind
  ), ''))
  into v_h_aext
  from vessels.vessel_alias_extra
  where origin = 'import';

  select md5(coalesce(string_agg(
    concat_ws('|', platform_code, platform_id::text, vessel_id::text, relation, confidence, coalesce(source_key, '')),
    E'\n' order by platform_id, vessel_id, relation
  ), ''))
  into v_h_pmap
  from vessels.platform_map
  where origin = 'import';

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, term_kind, term_text),
    E'\n' order by vessel_id, term_kind, term_text
  ), ''))
  into v_h_sterm
  from vessels.search_term
  where origin = 'import';

  select md5(coalesce(string_agg(
    concat_ws('|', org_norm, canonical_org, alias, source_kind),
    E'\n' order by org_norm, canonical_org
  ), ''))
  into v_h_oalias
  from vessels.org_alias
  where origin = 'import';

  return md5(concat_ws(':',
    v_h_vessel, v_h_alias, v_h_doc, v_h_eq, v_h_vdoc, v_h_org, v_h_contact,
    v_h_dup, v_h_redir, v_h_ref, v_h_pref, v_h_pidx, v_h_aext, v_h_pmap,
    v_h_sterm, v_h_oalias
  ));
end;
$$;

-- ---------------------------------------------------------------------------

create or replace function vessels.ves10_clear_staging()
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_tables text[] := array[
    'stg_vessels_summary', 'stg_dropped_entries', 'stg_equipment',
    'stg_drawings', 'stg_emails', 'stg_possible_duplicates',
    'stg_cleanup_log', 'stg_reference_extract',
    'stg_v4_alias_extra', 'stg_v4_org_alias'
  ];
  v_t text;
  v_cnt bigint;
  v_sz bigint;
  v_before jsonb := '{}'::jsonb;
  v_bytes_before bigint := 0;
  v_bytes_after bigint := 0;
begin
  if not vessels.ves10b_try_refresh_lock() then
    raise exception 'ves10_refresh_locked: another vessels refresh or rollback is already running'
      using errcode = '55P03';
  end if;

  execute 'set local lock_timeout = ''10s''';

  foreach v_t in array v_tables loop
    execute format('select count(*) from vessels.%I', v_t) into v_cnt;
    v_sz := coalesce(pg_total_relation_size(format('vessels.%I', v_t)::regclass), 0);
    v_bytes_before := v_bytes_before + v_sz;
    v_before := v_before || jsonb_build_object(
      v_t, jsonb_build_object('rows_before', v_cnt, 'bytes_before', v_sz)
    );
  end loop;

  perform vessels.ves10_truncate_staging();

  foreach v_t in array v_tables loop
    v_bytes_after := v_bytes_after + coalesce(pg_total_relation_size(format('vessels.%I', v_t)::regclass), 0);
  end loop;

  return jsonb_build_object(
    'status', 'cleared',
    'bytes_before', v_bytes_before,
    'bytes_after', v_bytes_after,
    'bytes_reclaimed', greatest(v_bytes_before - v_bytes_after, 0),
    'tables', v_before
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Single entry point: lock -> timeouts -> validate -> delta-snapshot ->
--    set-based apply (or atomic reject) -> truncate staging -> report

create or replace function vessels.ves10_run_refresh(
  p_batch_id uuid,
  p_options jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_opts jsonb := coalesce(p_options, '{}'::jsonb);
  v_dry_run boolean := coalesce((v_opts ->> 'dry_run')::boolean, false);
  v_truncate_staging boolean := coalesce((v_opts ->> 'truncate_staging')::boolean, true);
  v_lock_timeout text := coalesce(nullif(btrim(v_opts ->> 'lock_timeout'), ''), '10s');
  v_stmt_timeout text := coalesce(nullif(btrim(v_opts ->> 'statement_timeout'), ''), '120s');
  v_apply_v3 boolean := coalesce((v_opts ->> 'apply_v3')::boolean, true);
  v_apply_v4 boolean := coalesce((v_opts ->> 'apply_v4')::boolean, true);
  v_expected jsonb := case when v_opts ? 'expected' then v_opts -> 'expected' else null end;
  v_expected_v3 jsonb := case when v_opts ? 'expected_v3' then v_opts -> 'expected_v3' else null end;
  v_expected_v4 jsonb := case when v_opts ? 'expected_v4' then v_opts -> 'expected_v4' else null end;
  v_batch_status text;
  v_existing_report vessels.refresh_report%rowtype;
  v_val jsonb;
  v_passed boolean;
  v_before_checksum text;
  v_after_checksum text;
  v_prev_batch_id uuid;
  v_v2_res jsonb := null;
  v_v3_res jsonb := null;
  v_v4_res jsonb := null;
  v_added integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_reactivated integer := 0;
  v_redirected integer := 0;
  v_inactivated integer := 0;
  v_rejected integer := 0;
  v_total_before integer := 0;
  v_total_after integer := 0;
  v_staff_vessels integer := 0;
  v_staff_aliases integer := 0;
  v_staff_refs integer := 0;
  v_staff_decisions integer := 0;
  v_staff_saved_links integer := 0;
  v_snap_rows bigint := 0;
  v_snap_bytes bigint := 0;
  v_snap_counts jsonb := '{}'::jsonb;
  v_missing_applied jsonb := '[]'::jsonb;
  v_counts jsonb;
  v_storage jsonb;
  v_report jsonb;
begin
  -- Concurrency guard: fail fast if another V10 refresh or rollback holds the lock.
  if not vessels.ves10b_try_refresh_lock() then
    raise exception 'ves10_refresh_locked: another Vessels V10 refresh or rollback is already running'
      using errcode = '55P03';
  end if;

  -- Lock timeout applies to subsequent lock acquisitions inside this call.
  -- Callers must set statement_timeout and lock_timeout as separate statements
  -- BEFORE calling ves10_run_refresh (set_config('statement_timeout', ...)
  -- inside a function does not cap the already-running outer statement).
  perform pg_catalog.set_config('lock_timeout', v_lock_timeout, true);

  -- Refresh planner statistics on staging tables before validate/apply so
  -- newly staged batch_id UUIDs never misestimate rows=1 -> Nested Loop stalls.
  if not v_dry_run and pg_catalog.pg_has_role(
       current_user,
       (select c.relowner from pg_catalog.pg_class c where c.oid = 'vessels.stg_vessels_summary'::regclass),
       'USAGE'
     ) then
    declare
      v_analyze_table text;
    begin
      foreach v_analyze_table in array array[
          'stg_vessels_summary',
          'stg_dropped_entries',
          'stg_equipment',
          'stg_drawings',
          'stg_emails',
          'stg_possible_duplicates',
          'stg_cleanup_log',
          'stg_reference_extract',
          'stg_v4_alias_extra',
          'stg_v4_org_alias'] loop
        if pg_catalog.to_regclass('vessels.' || v_analyze_table) is not null then
          execute pg_catalog.format('analyze vessels.%I', v_analyze_table);
        end if;
      end loop;
    end;
  end if;

  -- Fast idempotent path: re-applying an already-applied batch_id changes nothing.
  select status into v_batch_status
  from vessels.import_batch
  where id = p_batch_id;

  if v_batch_status = 'applied' then
    select * into v_existing_report
    from vessels.refresh_report
    where batch_id = p_batch_id;

    if found then
      return jsonb_build_object(
        'batch_id', v_existing_report.batch_id,
        'previous_batch_id', v_existing_report.previous_batch_id,
        'status', v_existing_report.status,
        'passed', v_existing_report.passed,
        'applied', true,
        'already_applied', true,
        'changes_made', false,
        'thresholds', v_existing_report.thresholds,
        'counts', v_existing_report.counts,
        'missing_vessels', v_existing_report.missing_vessels,
        'validation_failures', v_existing_report.validation_failures,
        'before_checksum', v_existing_report.before_checksum,
        'after_checksum', v_existing_report.after_checksum
      ) || jsonb_build_object('size_headroom', vessels.ves10_size_headroom(case when (p_options ->> 'max_db_bytes') ~ '^[0-9]{1,18}$' then (p_options ->> 'max_db_bytes')::bigint else 492830720::bigint end)) || vessels.ves10_size_headroom(case when (p_options ->> 'max_db_bytes') ~ '^[0-9]{1,18}$' then (p_options ->> 'max_db_bytes')::bigint else 492830720::bigint end);
    end if;
  end if;

  -- Step 1: Validate + storage preflight (non-destructive)
  v_val := vessels.ves10_validate_refresh(p_batch_id, v_opts);
  v_passed := coalesce((v_val ->> 'passed')::boolean, false);
  v_before_checksum := vessels.ves10_state_checksum();

  select id into v_prev_batch_id
  from vessels.import_batch
  where status = 'applied' and id <> p_batch_id
  order by coalesce(finished_at, started_at) desc, started_at desc
  limit 1;

  -- Dry-run path: writes NOTHING (no import_batch update, no refresh_report row, no truncate).
  if v_dry_run then
    v_counts := jsonb_build_object(
      'vessels_added', 0,
      'vessels_updated', 0,
      'vessels_unchanged', 0,
      'vessels_reactivated', 0,
      'vessels_redirected', coalesce((v_val -> 'counts' ->> 'missing_redirected')::integer, 0),
      'vessels_inactivated', coalesce((v_val -> 'counts' ->> 'missing_inactivated')::integer, 0),
      'vessels_rejected', case when v_passed then 0
        else coalesce((v_val -> 'counts' ->> 'staged_summary')::integer, 0)
           + coalesce((v_val -> 'counts' ->> 'staged_dropped')::integer, 0)
      end,
      'total_before', (select count(*) from vessels.vessel),
      'total_after', (select count(*) from vessels.vessel),
      'active_before', coalesce((v_val -> 'counts' ->> 'active_before')::integer, 0),
      'missing_total', coalesce((v_val -> 'counts' ->> 'missing_total')::integer, 0),
      'missing_fraction', coalesce((v_val -> 'counts' ->> 'missing_fraction')::numeric, 0)
    );
    return jsonb_build_object(
      'batch_id', p_batch_id,
      'previous_batch_id', v_prev_batch_id,
      'status', case when v_passed then 'validated' else 'rejected' end,
      'passed', v_passed,
      'applied', false,
      'dry_run', true,
      'already_applied', false,
      'changes_made', false,
      'thresholds', v_val -> 'thresholds',
      'storage', (v_val -> 'storage') || jsonb_build_object(
        'snapshot_rows', 0, 'snapshot_bytes', 0, 'staging_truncated', false
      ),
      'counts', v_counts,
      'missing_vessels', v_val -> 'missing_vessels',
      'validation_failures', v_val -> 'validation_failures',
      'before_checksum', v_before_checksum,
      'after_checksum', v_before_checksum
    ) || jsonb_build_object('size_headroom', vessels.ves10_size_headroom(coalesce((v_val -> 'storage' ->> 'max_db_bytes')::bigint, 492830720::bigint))) || vessels.ves10_size_headroom(coalesce((v_val -> 'storage' ->> 'max_db_bytes')::bigint, 492830720::bigint));
  end if;

  -- Reject path: nothing applied, reasons recorded durably, staging truncated to free disk.
  if not v_passed then
    v_rejected := coalesce((v_val -> 'counts' ->> 'staged_summary')::integer, 0)
                + coalesce((v_val -> 'counts' ->> 'staged_dropped')::integer, 0);

    -- Keep staging rows intact on reject so the operator can inspect them;
    -- call vessels.ves10_clear_staging() when finished inspecting.
    v_storage := (v_val -> 'storage') || jsonb_build_object(
      'snapshot_rows', 0,
      'snapshot_bytes', 0,
      'staging_truncated', false
    );

    v_counts := jsonb_build_object(
      'vessels_added', 0,
      'vessels_updated', 0,
      'vessels_unchanged', 0,
      'vessels_reactivated', 0,
      'vessels_redirected', 0,
      'vessels_inactivated', 0,
      'vessels_rejected', v_rejected,
      'total_before', (select count(*) from vessels.vessel),
      'total_after', (select count(*) from vessels.vessel),
      'active_before', coalesce((v_val -> 'counts' ->> 'active_before')::integer, 0),
      'missing_total', coalesce((v_val -> 'counts' ->> 'missing_total')::integer, 0),
      'missing_fraction', coalesce((v_val -> 'counts' ->> 'missing_fraction')::numeric, 0)
    );

    if v_batch_status is not null then
      update vessels.import_batch
         set status = 'rejected',
             finished_at = now(),
             notes = left('V10 rejected: ' || (v_val ->> 'validation_failures'), 2000)
       where id = p_batch_id;

      insert into vessels.refresh_report (
        batch_id, previous_batch_id, status, passed, thresholds, counts,
        missing_vessels, validation_failures, before_checksum, after_checksum, updated_at
      )
      values (
        p_batch_id, v_prev_batch_id, 'rejected', false,
        v_val -> 'thresholds', v_counts,
        v_val -> 'missing_vessels', v_val -> 'validation_failures',
        v_before_checksum, v_before_checksum, now()
      )
      on conflict (batch_id) do update
        set previous_batch_id = excluded.previous_batch_id,
            status = excluded.status,
            passed = excluded.passed,
            thresholds = excluded.thresholds,
            counts = excluded.counts,
            missing_vessels = excluded.missing_vessels,
            validation_failures = excluded.validation_failures,
            before_checksum = excluded.before_checksum,
            after_checksum = excluded.after_checksum,
            updated_at = now();
    end if;

    return jsonb_build_object(
      'batch_id', p_batch_id,
      'previous_batch_id', v_prev_batch_id,
      'status', 'rejected',
      'passed', false,
      'applied', false,
      'already_applied', false,
      'changes_made', false,
      'thresholds', v_val -> 'thresholds',
      'storage', v_storage,
      'counts', v_counts,
      'missing_vessels', v_val -> 'missing_vessels',
      'validation_failures', v_val -> 'validation_failures',
      'before_checksum', v_before_checksum,
      'after_checksum', v_before_checksum
    ) || jsonb_build_object('size_headroom', vessels.ves10_size_headroom(coalesce((v_val -> 'storage' ->> 'max_db_bytes')::bigint, 492830720::bigint))) || vessels.ves10_size_headroom(coalesce((v_val -> 'storage' ->> 'max_db_bytes')::bigint, 492830720::bigint));
  end if;

  -- Step 2: Transactional TRUNCATE of prior snapshot (zero bloat; rolls back if apply fails)
  -- and enable delta-capture trigger for this transaction.
  truncate table vessels.refresh_snapshot_row, vessels.refresh_snapshot;

  insert into vessels.refresh_snapshot (batch_id, previous_batch_id, before_checksum)
  values (p_batch_id, v_prev_batch_id, v_before_checksum);

  select count(*) into v_total_before from vessels.vessel;

  create temporary table if not exists _ves10_pre_vessel (
    vessel_key text primary key,
    id uuid not null,
    is_active boolean not null,
    merged_into uuid,
    staff_edited_at timestamptz,
    sig text not null
  ) on commit drop;
  truncate table _ves10_pre_vessel;

  insert into _ves10_pre_vessel (vessel_key, id, is_active, merged_into, staff_edited_at, sig)
  select
    v.vessel_key, v.id, v.is_active, v.merged_into, v.staff_edited_at,
    md5(concat_ws('|',
      v.name, v.level, v.is_dropped::text, v.is_active::text,
      coalesce(v.hull_no, ''), coalesce(v.class_type, ''), coalesce(v.builder_shipyard, ''),
      coalesce(v.doc_backed::text, ''), coalesce(v.confidence, ''),
      coalesce(v.last_contact::text, ''), coalesce(v.last_contact_basis, ''),
      coalesce(v.first_seen::text, ''), coalesce(v.documents_with_contents::text, ''),
      coalesce(v.drawing_files::text, ''), coalesce(v.email_threads::text, ''),
      coalesce(v.merged_into::text, '')
    ))
  from vessels.vessel v;

  -- Enable delta capture for live mutations
  perform pg_catalog.set_config('ves10.capture_batch_id', p_batch_id::text, true);

  -- Step 3: Apply V2 base upsert (preserves staff rows; WHERE ... IS DISTINCT FROM skips unchanged rows).
  v_v2_res := vessels.ves2_apply_batch(p_batch_id, v_expected);

  -- If a previously redirected/inactive vessel reappears in the new rebuild (and not staff-edited),
  -- clear merged_into and reactivate it (set-based).
  with staged_keys as (
    select btrim(vessel_id) as vessel_key from vessels.stg_vessels_summary where batch_id = p_batch_id
    union
    select btrim(vessel_id) as vessel_key from vessels.stg_dropped_entries where batch_id = p_batch_id
  )
  update vessels.vessel v
     set merged_into = null,
         is_active = true,
         batch_id = p_batch_id,
         updated_at = now()
    from staged_keys sk
   where v.vessel_key = sk.vessel_key
     and v.staff_edited_at is null
     and (v.merged_into is not null or v.is_active = false);

  -- Step 4: Set-based handling of missing vessels (never delete; redirect or inactivate).
  create temporary table if not exists _ves10_missing_exec (
    vessel_id uuid primary key,
    vessel_key text not null,
    name text not null,
    level text not null,
    is_dropped boolean not null,
    final_action text not null,
    target_vessel_id uuid,
    target_vessel_key text,
    cleanup_action text
  ) on commit drop;
  truncate table _ves10_missing_exec;

  insert into _ves10_missing_exec (
    vessel_id, vessel_key, name, level, is_dropped,
    final_action, target_vessel_id, target_vessel_key, cleanup_action
  )
  select
    (elem ->> 'vessel_id')::uuid as vessel_id,
    elem ->> 'vessel_key' as vessel_key,
    elem ->> 'name' as name,
    elem ->> 'level' as level,
    (elem ->> 'is_dropped')::boolean as is_dropped,
    case when tv.id is not null then 'redirected' else 'inactivated' end as final_action,
    tv.id as target_vessel_id,
    case when tv.id is not null then elem ->> 'target_vessel_key' else null end as target_vessel_key,
    case when tv.id is not null then coalesce(elem ->> 'cleanup_action', 'merge') else null end as cleanup_action
  from jsonb_array_elements(v_val -> 'missing_vessels') elem
  left join vessels.vessel tv
    on (elem ->> 'action') = 'redirected'
   and tv.vessel_key = (elem ->> 'target_vessel_key')
   and tv.id <> (elem ->> 'vessel_id')::uuid
   and tv.is_active = true
   and tv.merged_into is null;

  -- Set-based redirect updates
  update vessels.vessel v
     set merged_into = me.target_vessel_id,
         is_active = false,
         batch_id = p_batch_id,
         updated_at = now()
    from _ves10_missing_exec me
   where v.id = me.vessel_id
     and me.final_action = 'redirected'
     and v.staff_edited_at is null
     and (v.merged_into is distinct from me.target_vessel_id or v.is_active = true);

  insert into vessels.vessel_key_redirect (old_key, vessel_id, action, batch_id)
  select me.vessel_key, me.target_vessel_id, me.cleanup_action, p_batch_id
  from _ves10_missing_exec me
  where me.final_action = 'redirected'
  on conflict (old_key) do update
    set vessel_id = excluded.vessel_id,
        action = excluded.action,
        batch_id = excluded.batch_id
    where (vessels.vessel_key_redirect.vessel_id, vessels.vessel_key_redirect.action)
          is distinct from (excluded.vessel_id, excluded.action);

  -- Set-based inactivation updates
  update vessels.vessel v
     set is_active = false,
         batch_id = p_batch_id,
         updated_at = now()
    from _ves10_missing_exec me
   where v.id = me.vessel_id
     and me.final_action = 'inactivated'
     and v.staff_edited_at is null
     and v.is_active = true;

  select
    count(*) filter (where final_action = 'redirected'),
    count(*) filter (where final_action = 'inactivated'),
    coalesce(jsonb_agg(
      jsonb_build_object(
        'vessel_id', vessel_id,
        'vessel_key', vessel_key,
        'name', name,
        'level', level,
        'is_dropped', is_dropped,
        'action', final_action,
        'target_vessel_id', target_vessel_id,
        'target_vessel_key', target_vessel_key,
        'cleanup_action', cleanup_action
      ) order by vessel_key
    ), '[]'::jsonb)
  into v_redirected, v_inactivated, v_missing_applied
  from _ves10_missing_exec;

  -- Step 5: Optional V3 and V4 sub-applies if staged in the same batch.
  -- Analyze touched live tables between phases so V3/V4 joins plan with fresh stats.
  if v_apply_v3 and coalesce((v_val -> 'counts' ->> 'staged_v3')::integer, 0) > 0 then
    if pg_catalog.pg_has_role(
         current_user,
         (select c.relowner from pg_catalog.pg_class c where c.oid = 'vessels.vessel'::regclass),
         'USAGE'
       ) then
      analyze
        vessels.vessel,
        vessels.vessel_alias,
        vessels.document,
        vessels.vessel_document,
        vessels.vessel_key_redirect,
        vessels.equipment,
        vessels.vessel_org;
    end if;
    v_v3_res := vessels.ves3_apply_ref_batch(p_batch_id, v_expected_v3);
  end if;
  if v_apply_v4 and coalesce((v_val -> 'counts' ->> 'staged_v4')::integer, 0) > 0 then
    if pg_catalog.pg_has_role(
         current_user,
         (select c.relowner from pg_catalog.pg_class c where c.oid = 'vessels.vessel_ref'::regclass),
         'USAGE'
       ) then
      analyze
        vessels.vessel,
        vessels.vessel_alias,
        vessels.equipment,
        vessels.vessel_org,
        vessels.vessel_ref,
        vessels.part_reference;
    end if;
    v_v4_res := vessels.ves4_apply_batch(p_batch_id, v_expected_v4);
  end if;

  -- V10b: flag import documents missing from this batch (captured in the delta snapshot).
  perform vessels.ves10b_flag_missing_documents(p_batch_id);

  -- Disable delta capture
  perform pg_catalog.set_config('ves10.capture_batch_id', '', true);

  -- Step 6: Compute exact added / updated / unchanged / reactivated / staff-preserved counts.
  with staged_keys as (
    select btrim(vessel_id) as vessel_key from vessels.stg_vessels_summary where batch_id = p_batch_id
    union
    select btrim(vessel_id) as vessel_key from vessels.stg_dropped_entries where batch_id = p_batch_id
  ),
  post as (
    select
      v.vessel_key,
      v.is_active,
      v.merged_into,
      md5(concat_ws('|',
        v.name, v.level, v.is_dropped::text, v.is_active::text,
        coalesce(v.hull_no, ''), coalesce(v.class_type, ''), coalesce(v.builder_shipyard, ''),
        coalesce(v.doc_backed::text, ''), coalesce(v.confidence, ''),
        coalesce(v.last_contact::text, ''), coalesce(v.last_contact_basis, ''),
        coalesce(v.first_seen::text, ''), coalesce(v.documents_with_contents::text, ''),
        coalesce(v.drawing_files::text, ''), coalesce(v.email_threads::text, ''),
        coalesce(v.merged_into::text, '')
      )) as sig
    from vessels.vessel v
    join staged_keys sk on sk.vessel_key = v.vessel_key
  )
  select
    count(*) filter (where pre.vessel_key is null),
    count(*) filter (where pre.vessel_key is not null and pre.sig <> post.sig and (pre.is_active = true and pre.merged_into is null)),
    count(*) filter (where pre.vessel_key is not null and pre.sig = post.sig),
    count(*) filter (where pre.vessel_key is not null and (pre.is_active = false or pre.merged_into is not null) and post.is_active = true and post.merged_into is null)
  into v_added, v_updated, v_unchanged, v_reactivated
  from post
  left join _ves10_pre_vessel pre on pre.vessel_key = post.vessel_key;

  select count(*) into v_total_after from vessels.vessel;
  select count(*) into v_staff_vessels from vessels.vessel where staff_edited_at is not null;
  select count(*) into v_staff_aliases from vessels.vessel_alias where origin = 'staff';
  select count(*) into v_staff_refs from vessels.vessel_ref where origin = 'staff';
  select count(*) into v_staff_decisions from vessels.possible_duplicate where decision is not null;
  select count(*) into v_staff_saved_links from vessels.document where saved_document_id is not null;

  -- Record snapshot stats
  select
    count(*),
    coalesce(jsonb_object_agg(table_name, cnt), '{}'::jsonb)
  into v_snap_rows, v_snap_counts
  from (
    select table_name, count(*) as cnt
    from vessels.refresh_snapshot_row
    where batch_id = p_batch_id
    group by table_name
  ) sub;

  update vessels.refresh_snapshot
     set row_counts = v_snap_counts
   where batch_id = p_batch_id;

  v_snap_bytes := pg_catalog.pg_total_relation_size('vessels.refresh_snapshot_row')
                + pg_catalog.pg_total_relation_size('vessels.refresh_snapshot');

  -- Truncate staging tables to return disk immediately on Free plan
  if v_truncate_staging then
    perform vessels.ves10_truncate_staging();
  end if;

  v_after_checksum := vessels.ves10_state_checksum();

  v_storage := (v_val -> 'storage') || jsonb_build_object(
    'snapshot_rows', v_snap_rows,
    'snapshot_bytes', v_snap_bytes,
    'snapshot_counts', v_snap_counts,
    'staging_truncated', v_truncate_staging,
    'post_db_bytes', pg_catalog.pg_database_size(pg_catalog.current_database())
  );

  v_counts := jsonb_build_object(
    'vessels_added', v_added,
    'vessels_updated', v_updated,
    'vessels_unchanged', v_unchanged,
    'vessels_reactivated', v_reactivated,
    'vessels_redirected', v_redirected,
    'vessels_inactivated', v_inactivated,
    'vessels_rejected', 0,
    'total_before', v_total_before,
    'total_after', v_total_after,
    'active_before', coalesce((v_val -> 'counts' ->> 'active_before')::integer, 0),
    'missing_total', v_redirected + v_inactivated,
    'missing_fraction', coalesce((v_val -> 'counts' ->> 'missing_fraction')::numeric, 0),
    'staff_vessels_preserved', v_staff_vessels,
    'staff_aliases_preserved', v_staff_aliases,
    'staff_refs_preserved', v_staff_refs,
    'staff_decisions_preserved', v_staff_decisions,
    'staff_saved_links_preserved', v_staff_saved_links,
    'documents_moved_or_removed', (select count(*) from vessels.document where missing_since_batch is not null),
    'sub_batches', jsonb_build_object(
      'v2', v_v2_res,
      'v3', v_v3_res,
      'v4', v_v4_res
    )
  );

  update vessels.import_batch
     set status = 'applied',
         finished_at = now()
   where id = p_batch_id;

  insert into vessels.refresh_report (
    batch_id, previous_batch_id, status, passed, thresholds, counts,
    missing_vessels, validation_failures, before_checksum, after_checksum, updated_at
  )
  values (
    p_batch_id, v_prev_batch_id, 'applied', true,
    v_val -> 'thresholds', v_counts,
    v_missing_applied, '[]'::jsonb,
    v_before_checksum, v_after_checksum, now()
  )
  on conflict (batch_id) do update
    set previous_batch_id = excluded.previous_batch_id,
        status = excluded.status,
        passed = excluded.passed,
        thresholds = excluded.thresholds,
        counts = excluded.counts,
        missing_vessels = excluded.missing_vessels,
        validation_failures = excluded.validation_failures,
        before_checksum = excluded.before_checksum,
        after_checksum = excluded.after_checksum,
        updated_at = now();

  v_report := jsonb_build_object(
    'batch_id', p_batch_id,
    'previous_batch_id', v_prev_batch_id,
    'status', 'applied',
    'passed', true,
    'applied', true,
    'already_applied', false,
    'changes_made', (v_before_checksum is distinct from v_after_checksum),
    'thresholds', v_val -> 'thresholds',
    'storage', v_storage,
    'counts', v_counts,
    'missing_vessels', v_missing_applied,
    'validation_failures', '[]'::jsonb,
    'before_checksum', v_before_checksum,
    'after_checksum', v_after_checksum
  );

  v_report := v_report || jsonb_build_object('size_headroom', vessels.ves10_size_headroom(coalesce((v_val -> 'storage' ->> 'max_db_bytes')::bigint, 492830720::bigint)))
              || vessels.ves10_size_headroom(coalesce((v_val -> 'storage' ->> 'max_db_bytes')::bigint, 492830720::bigint));
  return v_report;
end;
$$;

create or replace function vessels.ves10_rollback_refresh(
  p_batch_id uuid default null
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_batch_id uuid := p_batch_id;
  v_snap jsonb;  -- V10b: jsonb, not %rowtype, so compiling rollback takes no lock on refresh_snapshot
  v_rep vessels.refresh_report%rowtype;
  v_after_checksum text;
  v_vessels_kept_for_staff integer := 0;
  v_vessels_deleted integer := 0;
  v_restored jsonb := '{}'::jsonb;
  v_n integer;
begin
  -- Concurrency guard: fail fast if another V10 refresh or rollback holds the lock.
  if not vessels.ves10b_try_refresh_lock() then
    raise exception 'ves10_refresh_locked: another Vessels V10 refresh or rollback is already running'
      using errcode = '55P03';
  end if;

  perform pg_catalog.set_config('lock_timeout', '10s', true);
  perform pg_catalog.set_config('ves10.capture_batch_id', '', true);

  if v_batch_id is null then
    select batch_id into v_batch_id
    from vessels.refresh_report
    where status = 'applied'
    order by updated_at desc, created_at desc
    limit 1;
  end if;

  if v_batch_id is null then
    raise exception 'No applied refresh batch found to roll back';
  end if;

  select * into v_rep from vessels.refresh_report where batch_id = v_batch_id;
  if not found then
    raise exception 'Refresh report for batch % not found', v_batch_id;
  end if;
  if v_rep.status <> 'applied' then
    raise exception 'Batch % cannot be rolled back (status is %)', v_batch_id, v_rep.status;
  end if;

  select to_jsonb(rs) into v_snap from vessels.refresh_snapshot rs where rs.batch_id = v_batch_id;
  if not found then
    raise exception 'No snapshot retained for batch %', v_batch_id;
  end if;

  -- 1. Restore updated/deleted parent vessels first (pass 1 without merged_into; skip staff_edited_at).
  insert into vessels.vessel (
    id, vessel_key, name, level, is_dropped, is_active, hull_no, class_type,
    builder_shipyard, doc_backed, confidence, last_contact, last_contact_basis,
    first_seen, documents_with_contents, drawing_files, email_threads,
    merged_into, batch_id, created_at, updated_at, staff_edited_at
  )
  select
    r.id, r.vessel_key, r.name, r.level, r.is_dropped, r.is_active, r.hull_no, r.class_type,
    r.builder_shipyard, r.doc_backed, r.confidence, r.last_contact, r.last_contact_basis,
    r.first_seen, r.documents_with_contents, r.drawing_files, r.email_threads,
    null, r.batch_id, r.created_at, r.updated_at, r.staff_edited_at
  from vessels.refresh_snapshot_row sr,
       lateral jsonb_populate_record(null::vessels.vessel, sr.before_data) r
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel' and sr.op in ('update', 'delete')
  on conflict (id) do update
    set vessel_key = excluded.vessel_key,
        name = excluded.name,
        level = excluded.level,
        is_dropped = excluded.is_dropped,
        is_active = excluded.is_active,
        hull_no = excluded.hull_no,
        class_type = excluded.class_type,
        builder_shipyard = excluded.builder_shipyard,
        doc_backed = excluded.doc_backed,
        confidence = excluded.confidence,
        last_contact = excluded.last_contact,
        last_contact_basis = excluded.last_contact_basis,
        first_seen = excluded.first_seen,
        documents_with_contents = excluded.documents_with_contents,
        drawing_files = excluded.drawing_files,
        email_threads = excluded.email_threads,
        batch_id = excluded.batch_id,
        updated_at = excluded.updated_at
    where vessels.vessel.staff_edited_at is null;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel', v_n);

  -- Pass 2: restore merged_into on updated/deleted vessels (skip staff_edited_at)
  update vessels.vessel v
     set merged_into = r.merged_into
    from vessels.refresh_snapshot_row sr,
         lateral jsonb_populate_record(null::vessels.vessel, sr.before_data) r
   where sr.batch_id = v_batch_id
     and sr.table_name = 'vessel'
     and sr.op in ('update', 'delete')
     and v.id = r.id
     and v.staff_edited_at is null;

  -- 2. Restore updated/deleted documents (preserve any live staff saved_document_id).
  insert into vessels.document (
    id, doc_kind, company, doc_number, title, doc_date, library, path, web_url,
    sp_drive_id, sp_item_id, sender_company, summary, mailbox, outlook_query,
    batch_id, created_at, source_key, saved_document_id, missing_since_batch
  )
  select
    r.id, r.doc_kind, r.company, r.doc_number, r.title, r.doc_date, r.library, r.path, r.web_url,
    r.sp_drive_id, r.sp_item_id, r.sender_company, r.summary, r.mailbox, r.outlook_query,
    r.batch_id, r.created_at, r.source_key, null, r.missing_since_batch
  from vessels.refresh_snapshot_row sr,
       lateral jsonb_populate_record(null::vessels.document, sr.before_data) r
  where sr.batch_id = v_batch_id and sr.table_name = 'document' and sr.op in ('update', 'delete')
  on conflict (id) do update
    set doc_kind = excluded.doc_kind,
        company = excluded.company,
        doc_number = excluded.doc_number,
        title = excluded.title,
        doc_date = excluded.doc_date,
        library = excluded.library,
        path = excluded.path,
        web_url = excluded.web_url,
        sp_drive_id = excluded.sp_drive_id,
        sp_item_id = excluded.sp_item_id,
        sender_company = excluded.sender_company,
        summary = excluded.summary,
        mailbox = excluded.mailbox,
        outlook_query = excluded.outlook_query,
        batch_id = excluded.batch_id,
        source_key = excluded.source_key,
        missing_since_batch = excluded.missing_since_batch;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('document', v_n);

  -- 3. Replay child table deltas (delete 'insert' rows, restore 'update'/'delete' rows; staff untouched).
  -- part_index
  delete from vessels.part_index pi
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'part_index' and sr.op = 'insert'
    and pi.id = sr.row_key::uuid and pi.origin = 'import';
  insert into vessels.part_index
  select (jsonb_populate_record(null::vessels.part_index, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'part_index' and sr.op in ('update', 'delete')
  on conflict (id) do update
    set part_display = excluded.part_display, part_key = excluded.part_key,
        variant_key = excluded.variant_key, variant_kind = excluded.variant_kind,
        description = excluded.description, batch_id = excluded.batch_id
    where vessels.part_index.origin = 'import';

  -- equipment
  delete from vessels.equipment e
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'equipment' and sr.op = 'insert'
    and e.id = sr.row_key::uuid;
  insert into vessels.equipment
  select (jsonb_populate_record(null::vessels.equipment, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'equipment' and sr.op in ('update', 'delete')
  on conflict (id) do update
    set vessel_id = excluded.vessel_id, brand_manufacturer = excluded.brand_manufacturer,
        product_family = excluded.product_family, equipment_family = excluded.equipment_family,
        brand_confidence = excluded.brand_confidence, classification_signal = excluded.classification_signal,
        record_type = excluded.record_type, model_or_part_no = excluded.model_or_part_no,
        part_key = excluded.part_key, qty = excluded.qty, doc_date = excluded.doc_date,
        doc_type = excluded.doc_type, evidence = excluded.evidence, confidence = excluded.confidence,
        shared_document_vessels = excluded.shared_document_vessels, document_id = excluded.document_id,
        source = excluded.source, row_hash = excluded.row_hash, batch_id = excluded.batch_id;

  -- vessel_alias (origin = 'import' only)
  delete from vessels.vessel_alias a
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_alias' and sr.op = 'insert'
    and a.id = sr.row_key::uuid and a.origin = 'import';
  insert into vessels.vessel_alias
  select (jsonb_populate_record(null::vessels.vessel_alias, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_alias' and sr.op in ('update', 'delete')
  on conflict (vessel_id, alias_norm, alias_kind) do update
    set alias = excluded.alias, batch_id = excluded.batch_id
    where vessels.vessel_alias.origin = 'import';

  -- vessel_alias_extra (origin = 'import' only)
  delete from vessels.vessel_alias_extra ae
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_alias_extra' and sr.op = 'insert'
    and ae.id = sr.row_key::uuid and ae.origin = 'import';
  insert into vessels.vessel_alias_extra
  select (jsonb_populate_record(null::vessels.vessel_alias_extra, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_alias_extra' and sr.op in ('update', 'delete')
  on conflict (vessel_id, alias_norm, source_kind) do update
    set alias = excluded.alias, source_key = excluded.source_key, confidence = excluded.confidence,
        review_state = excluded.review_state, batch_id = excluded.batch_id
    where vessels.vessel_alias_extra.origin = 'import';

  -- vessel_ref (origin = 'import' only)
  delete from vessels.vessel_ref r
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_ref' and sr.op = 'insert'
    and r.id = sr.row_key::uuid and r.origin = 'import';
  insert into vessels.vessel_ref
  select (jsonb_populate_record(null::vessels.vessel_ref, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_ref' and sr.op in ('update', 'delete')
  on conflict (id) do update
    set vessel_id = excluded.vessel_id, ref_type = excluded.ref_type, company = excluded.company,
        ref_value = excluded.ref_value, ref_norm = excluded.ref_norm, ref_base = excluded.ref_base,
        source_kind = excluded.source_kind, source_document_id = excluded.source_document_id,
        confidence = excluded.confidence, part_code = excluded.part_code, ref_hash = excluded.ref_hash,
        batch_id = excluded.batch_id
    where vessels.vessel_ref.origin = 'import';

  -- part_reference (origin = 'import' only)
  delete from vessels.part_reference pr
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'part_reference' and sr.op = 'insert'
    and pr.id = sr.row_key::uuid and pr.origin = 'import';
  insert into vessels.part_reference
  select (jsonb_populate_record(null::vessels.part_reference, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'part_reference' and sr.op in ('update', 'delete')
  on conflict (id) do update
    set part_display = excluded.part_display, conflict = excluded.conflict, batch_id = excluded.batch_id
    where vessels.part_reference.origin = 'import';

  -- vessel_document
  delete from vessels.vessel_document vd
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_document' and sr.op = 'insert'
    and (vd.vessel_id::text || '|' || vd.document_id::text || '|' || vd.link_source) = sr.row_key;
  insert into vessels.vessel_document
  select (jsonb_populate_record(null::vessels.vessel_document, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_document' and sr.op in ('update', 'delete')
  on conflict (vessel_id, document_id, link_source) do nothing;

  -- vessel_org (preserve staff customer_id links)
  delete from vessels.vessel_org o
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_org' and sr.op = 'insert'
    and (o.vessel_id::text || '|' || o.org_norm || '|' || o.role) = sr.row_key
    and o.customer_id is null;
  insert into vessels.vessel_org
  select (jsonb_populate_record(null::vessels.vessel_org, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_org' and sr.op in ('update', 'delete')
  on conflict (vessel_id, org_norm, role) do update
    set org_name = excluded.org_name, doc_count = excluded.doc_count,
        customer_id = coalesce(vessels.vessel_org.customer_id, excluded.customer_id),
        batch_id = excluded.batch_id;

  -- vessel_contact
  delete from vessels.vessel_contact c
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_contact' and sr.op = 'insert'
    and c.id = sr.row_key::uuid;
  insert into vessels.vessel_contact
  select (jsonb_populate_record(null::vessels.vessel_contact, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_contact' and sr.op in ('update', 'delete')
  on conflict do nothing;

  -- possible_duplicate (preserve staff decision)
  delete from vessels.possible_duplicate d
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'possible_duplicate' and sr.op = 'insert'
    and (d.vessel_id_a::text || '|' || d.vessel_id_b::text) = sr.row_key
    and d.decision is null;
  insert into vessels.possible_duplicate
  select (jsonb_populate_record(null::vessels.possible_duplicate, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'possible_duplicate' and sr.op in ('update', 'delete')
  on conflict (vessel_id_a, vessel_id_b) do update
    set reason = excluded.reason,
        decision = coalesce(vessels.possible_duplicate.decision, excluded.decision),
        batch_id = excluded.batch_id;

  -- vessel_key_redirect
  delete from vessels.vessel_key_redirect r
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_key_redirect' and sr.op = 'insert'
    and r.old_key = sr.row_key;
  insert into vessels.vessel_key_redirect
  select (jsonb_populate_record(null::vessels.vessel_key_redirect, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_key_redirect' and sr.op in ('update', 'delete')
  on conflict (old_key) do update
    set vessel_id = excluded.vessel_id, action = excluded.action, batch_id = excluded.batch_id;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_key_redirect', v_n);

  -- platform_map (origin = 'import' only)
  delete from vessels.platform_map pm
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'platform_map' and sr.op = 'insert'
    and pm.id = sr.row_key::uuid and pm.origin = 'import';
  insert into vessels.platform_map
  select (jsonb_populate_record(null::vessels.platform_map, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'platform_map' and sr.op in ('update', 'delete')
  on conflict (platform_id, vessel_id, relation) do update
    set platform_code = excluded.platform_code, confidence = excluded.confidence,
        source_key = excluded.source_key, batch_id = excluded.batch_id
    where vessels.platform_map.origin = 'import';

  -- search_term (origin = 'import' only; generated term_tsv omitted)
  delete from vessels.search_term st
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'search_term' and sr.op = 'insert'
    and st.id = sr.row_key::uuid and st.origin = 'import';
  insert into vessels.search_term (id, vessel_id, term_kind, term_text, origin, batch_id)
  select
    (sr.before_data ->> 'id')::uuid,
    (sr.before_data ->> 'vessel_id')::uuid,
    sr.before_data ->> 'term_kind',
    sr.before_data ->> 'term_text',
    coalesce(sr.before_data ->> 'origin', 'import'),
    nullif(sr.before_data ->> 'batch_id', '')::uuid
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'search_term' and sr.op in ('update', 'delete')
  on conflict (vessel_id, term_kind, term_text) do nothing;

  -- org_alias (origin = 'import' only)
  delete from vessels.org_alias oa
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'org_alias' and sr.op = 'insert'
    and oa.id = sr.row_key::uuid and oa.origin = 'import';
  insert into vessels.org_alias
  select (jsonb_populate_record(null::vessels.org_alias, sr.before_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'org_alias' and sr.op in ('update', 'delete')
  on conflict (org_norm, canonical_org) do update
    set alias = excluded.alias, source_kind = excluded.source_kind, batch_id = excluded.batch_id
    where vessels.org_alias.origin = 'import';

  -- 4. Remove documents inserted by the rolled-back batch (unless staff-referenced).
  delete from vessels.document d
  using vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'document' and sr.op = 'insert'
    and d.id = sr.row_key::uuid
    and d.saved_document_id is null
    and not exists (select 1 from vessels.document d2 where d2.saved_document_id = d.id)
    and not exists (select 1 from vessels.vessel_ref r where r.source_document_id = d.id and r.origin = 'staff')
    and not exists (select 1 from vessels.equipment e where e.document_id = d.id);

  -- 5. Remove vessels inserted by the rolled-back batch, unless protected by staff rows.
  with inserted_v as (
    select sr.row_key::uuid as id
    from vessels.refresh_snapshot_row sr
    where sr.batch_id = v_batch_id and sr.table_name = 'vessel' and sr.op = 'insert'
  ),
  protected as (
    select id from vessels.vessel where staff_edited_at is not null
    union select vessel_id from vessels.vessel_alias where origin = 'staff'
    union select vessel_id from vessels.vessel_ref where origin = 'staff' and vessel_id is not null
    union select vessel_id from vessels.vessel_alias_extra where origin = 'staff'
    union select vessel_id from vessels.search_term where origin = 'staff'
    union select vessel_id_a from vessels.possible_duplicate where decision is not null
    union select vessel_id_b from vessels.possible_duplicate where decision is not null
  )
  select count(*) into v_vessels_kept_for_staff
  from vessels.vessel v
  join inserted_v iv on iv.id = v.id
  where v.id in (select id from protected);

  with inserted_v as (
    select sr.row_key::uuid as id
    from vessels.refresh_snapshot_row sr
    where sr.batch_id = v_batch_id and sr.table_name = 'vessel' and sr.op = 'insert'
  ),
  protected as (
    select id from vessels.vessel where staff_edited_at is not null
    union select vessel_id from vessels.vessel_alias where origin = 'staff'
    union select vessel_id from vessels.vessel_ref where origin = 'staff' and vessel_id is not null
    union select vessel_id from vessels.vessel_alias_extra where origin = 'staff'
    union select vessel_id from vessels.search_term where origin = 'staff'
    union select vessel_id_a from vessels.possible_duplicate where decision is not null
    union select vessel_id_b from vessels.possible_duplicate where decision is not null
  )
  delete from vessels.vessel v
  using inserted_v iv
  where v.id = iv.id
    and v.id not in (select id from protected);
  get diagnostics v_vessels_deleted = row_count;

  -- V10b: any kept document still flagged by the rolled-back batch loses that flag.
  update vessels.document
     set missing_since_batch = null
   where missing_since_batch = v_batch_id;

  -- Reclaim snapshot disk immediately with TRUNCATE (zero bloat).
  truncate table vessels.refresh_snapshot_row, vessels.refresh_snapshot;

  update vessels.import_batch
     set status = 'rolled_back',
         finished_at = now()
   where id = v_batch_id;

  update vessels.refresh_report
     set status = 'rolled_back',
         updated_at = now()
   where batch_id = v_batch_id;

  v_after_checksum := vessels.ves10_state_checksum();

  return jsonb_build_object(
    'rolled_back_batch_id', v_batch_id,
    'restored_previous_batch_id', v_snap ->> 'previous_batch_id',
    'status', 'rolled_back',
    'before_checksum', v_snap ->> 'before_checksum',
    'after_checksum', v_after_checksum,
    'checksum_matched', (v_after_checksum = v_snap ->> 'before_checksum'),
    'vessels_deleted', v_vessels_deleted,
    'vessels_kept_for_staff_rows', v_vessels_kept_for_staff,
    'restored_counts', v_restored
  );
end;
$$;


-- Read-only size check. Headroom is negative if the database is over the cap.
create or replace function vessels.ves10_size_headroom(p_max_db_bytes bigint default 492830720)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_db bigint;
  v_max bigint := coalesce(p_max_db_bytes, 492830720);
begin
  if not (
       pg_catalog.pg_has_role(current_user, (select c.relowner from pg_catalog.pg_class c where c.oid = 'vessels.document'::regclass), 'USAGE')
       or current_user = 'service_role'
       or exists (select 1 from public.profiles pr where pr.id = (select auth.uid()))
     ) then
    return null;
  end if;
  v_db := pg_catalog.pg_database_size(pg_catalog.current_database());
  return jsonb_build_object(
    'db_bytes', v_db,
    'max_db_bytes', v_max,
    'headroom_bytes', v_max - v_db,
    'db_size', pg_catalog.pg_size_pretty(v_db),
    'max_db_size', pg_catalog.pg_size_pretty(v_max),
    'headroom_size', pg_catalog.pg_size_pretty(v_max - v_db)
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- public.vessel_search: adds is_active, inactive sorted last within each tier
-- ---------------------------------------------------------------------------

drop function if exists public.vessel_search(text, integer);

create function public.vessel_search(
  p_q text,
  p_limit integer default 20
)
returns table(
  vessel_id uuid,
  vessel_key text,
  name text,
  level text,
  is_dropped boolean,
  hull_no text,
  builder text,
  last_contact date,
  match_tier text,
  match_kind text,
  matched_on text,
  original_value text,
  score numeric,
  is_suggestion boolean,
  is_active boolean
)
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_uid uuid;
  v_lim integer := least(greatest(coalesce(p_limit, 20), 1), 100);
  v_raw text := btrim(coalesce(p_q, ''));
  v_norm_dash text;
  v_target text;
  v_customer_hint text := null;
  v_customer_norm text := null;
  v_clean text;
  v_clean_no_type text;
  v_code text;
  v_code_like text;
  v_clean_like text;
  v_ref_base text;
  v_words text[];
  v_word_count integer := 0;
  v_has_digit boolean := false;
  v_is_code_like boolean := false;
  v_is_unidentified_nums boolean := false;
  v_tsq tsquery := null;
  v_tsq_prefix tsquery := null;
  v_platform_downgrade uuid[] := array[]::uuid[];
  v_m text[];
  v_plat_code text := null;
  v_plat_found text[] := array[]::text[];
  v_plat_rest text[] := array[]::text[];
  v_plat_candidate text;
  v_plat_add_root boolean := false;
  v_plat_expand boolean := false;
  v_platform_exempt uuid[] := array[]::uuid[];
  v_plat_labels text[] := array[]::text[];
  v_plat_span integer := 0;
  v_plat_without text;
  v_hull_lo integer := null;
  v_hull_hi integer := null;
  v_found integer := 0;
  v_cust_orgs text[] := array[]::text[];
  v_rec record;
  v_stripped text;
  -- Fuzzy Damerau-Levenshtein variables
  v_cand record;
  v_cwords text[];
  v_used boolean[];
  v_qw text;
  v_cw text;
  v_qi integer;
  v_ci integer;
  v_best_ci integer;
  v_best_sim double precision;
  v_sim double precision;
  v_dist integer;
  v_max_dist integer;
  v_all_ok boolean;
  v_sum_sim double precision;
  v_la integer;
  v_lb integer;
  v_i integer;
  v_j integer;
  v_cost integer;
  v_dp integer[];
  v_stride integer;
  v_fuzz_count integer := 0;
begin
  -- -------------------------------------------------------------------------
  -- 0. Staff gate: authenticated staff only (row in public.profiles).
  --    Non-staff authenticated users receive 0 rows (nothing).
  -- -------------------------------------------------------------------------
  v_uid := (select auth.uid());
  if v_uid is null or not exists (
    select 1 from public.profiles p where p.id = v_uid
  ) then
    return;
  end if;

  -- Reject oversized input instead of searching a truncated query, which
  -- could return results for something different from what the user typed.
  if length(coalesce(p_q, '')) > 100 then
    return query select
      null::uuid, null::text, null::text, null::text, null::boolean,
      null::text, null::text, null::date,
      'no_match'::text, 'no_match'::text,
      'Search text is too long; use 100 characters or fewer'::text,
      null::text,
      0::numeric,
      false,
      null::boolean;
    return;
  end if;

  -- -------------------------------------------------------------------------
  -- 1. Handle empty, whitespace-only, punctuation-only, or 1-char input
  -- -------------------------------------------------------------------------
  -- Fold common Latin accents in typed input; no additional extension needed.
  -- Stored values are not rewritten, so an accent stored in the data itself
  -- is still not folded.
  v_raw := regexp_replace(translate(
    v_raw,
    'ÀÁÂÃÄÅÇÈÉÊËÌÍÎÏÑÒÓÔÕÖÙÚÛÜÝàáâãäåçèéêëìíîïñòóôõöùúûüýÿĀāĂăĄąĆćĈĉĊċČčĎďĒēĔĕĖėĘęĚěĜĝĞğĠġĢģĤĥĨĩĪīĬĭĮįİĴĵĶķĹĺĻļĽľŃńŅņŇňŌōŎŏŐőŔŕŖŗŘřŚśŜŝŞşŠšŢţŤťŨũŪūŬŭŮůŰűŲųŴŵŶŷŸŹźŻżŽžØøŁłĐđ',
    'AAAAAACEEEEIIIINOOOOOUUUUYaaaaaaceeeeiiiinooooouuuuyyAaAaAaCcCcCcCcDdEeEeEeEeEeGgGgGgGgHhIiIiIiIiIJjKkLlLlLlNnNnNnOoOoOoRrRrRrSsSsSsSsTtTtUuUuUuUuUuUuWwYyYZzZzZzOoLlDd'
  ), '[' || chr(768) || '-' || chr(879) || ']', '', 'g');

  v_norm_dash := translate(
    v_raw,
    chr(8208) || chr(8209) || chr(8210) || chr(8211) || chr(8212) || chr(8213) ||
    chr(8722) || chr(65112) || chr(65187) || chr(65293),
    '----------'
  );

  if v_norm_dash = '' or length(regexp_replace(v_norm_dash, '[^A-Za-z0-9]', '', 'g')) < 2 then
    return query select
      null::uuid, null::text, null::text, null::text, null::boolean,
      null::text, null::text, null::date,
      'no_match'::text, 'no_match'::text,
      'Type 2 or more characters'::text,
      nullif(v_raw, ''),
      0::numeric,
      false,
      null::boolean;
    return;
  end if;

  -- -------------------------------------------------------------------------
  -- 2. Typed pattern recognition ("X FOR Y", "X on behalf of Y", "vessel: Y")
  -- -------------------------------------------------------------------------
  v_target := v_norm_dash;

  v_m := regexp_match(v_norm_dash, '^\s*(.*?)\s*(?:vessel|project|m/?v)\s*:\s*(.+?)\s*$', 'i');
  if v_m is not null and btrim(v_m[2]) <> '' then
    v_customer_hint := nullif(btrim(v_m[1]), '');
    v_target := btrim(v_m[2]);
  else
    v_m := regexp_match(v_norm_dash, '^\s*(.+?)\s+(?:for|on\s+behalf\s+of)\s+(.+?)\s*$', 'i');
    if v_m is not null and btrim(v_m[1]) <> '' and btrim(v_m[2]) <> '' then
      if not exists (
        select 1 from vessels.vessel_alias a
        where a.alias_norm = lower(btrim(regexp_replace(v_norm_dash, '[^a-zA-Z0-9]+', ' ', 'g')))
      ) then
        v_customer_hint := btrim(v_m[1]);
        v_target := btrim(v_m[2]);
      end if;
    end if;
  end if;

  -- Resolve customer boost orgs when customer hint is present
  if v_customer_hint is not null then
    v_customer_norm := lower(btrim(regexp_replace(
      regexp_replace(
        v_customer_hint,
        '(?:,?\s+(?:l\.?l\.?c\.?|inc\.?|incorporated|corp\.?|corporation|ltd\.?|limited|co\.?|company|l\.?p\.?))+\s*$',
        '',
        'i'
      ),
      '[^a-zA-Z0-9]+', ' ', 'g'
    )));
    if length(v_customer_norm) >= 2 then
      select coalesce(array_agg(distinct o), array[]::text[])
        into v_cust_orgs
      from (
        select v_customer_norm as o
        union
        select oa.canonical_org from vessels.org_alias oa where oa.org_norm = v_customer_norm
        union
        select oa.org_norm from vessels.org_alias oa where oa.canonical_org = v_customer_norm
      ) s;
    end if;
  end if;

  -- -------------------------------------------------------------------------
  -- 3. Clean query text and build normalized forms
  -- -------------------------------------------------------------------------
  v_clean := lower(btrim(regexp_replace(v_target, '[^a-zA-Z0-9]+', ' ', 'g')));

  -- Strip label prefixes and filler words (only if something remains)
  v_stripped := v_clean;
  v_stripped := regexp_replace(v_stripped, '^(ffs\s+order\s+no|order\s+no|po|p\s+o|quote|invoice|ref|rfq)\s+', '', 'g');
  v_stripped := regexp_replace(v_stripped, '\mqty\s+[0-9]+\M', '', 'g');
  v_stripped := regexp_replace(v_stripped, '\m(spares\s+required|spares|required|please)\M', '', 'g');
  v_stripped := btrim(regexp_replace(v_stripped, '\s+', ' ', 'g'));
  if v_stripped <> '' then
    v_clean := v_stripped;
  end if;

  -- Optional form with leading vessel-type word removed
  v_clean_no_type := btrim(regexp_replace(v_clean, '^(m\s+v|mv|usns|uss|uscgc|tug|fireboat|fire\s+boat|r\s+v|rv|s\s+v|sv)\s+', '', ''));
  if v_clean_no_type = '' then
    v_clean_no_type := v_clean;
  end if;

  -- Compact alphanumeric code for parts and references
  v_code := upper(regexp_replace(
    regexp_replace(v_target, '^(?:ffs\s+order\s+no|order\s+no|po\s*#?|p\.?o\.?|quote|invoice|ref|rfq)\s*[:#]?\s*', '', 'i'),
    '[^A-Za-z0-9]', '', 'g'
  ));
  if v_code = '' then
    v_code := upper(regexp_replace(v_clean, '[^a-z0-9]', '', 'g'));
  end if;

  -- Escape LIKE metacharacters (%, _, \)
  v_code_like := replace(replace(replace(v_code, '\', '\\'), '%', '\%'), '_', '\_');
  v_clean_like := replace(replace(replace(v_clean, '\', '\\'), '%', '\%'), '_', '\_');

  -- FFS base ref (drop trailing -N on A105024-1 style refs)
  v_ref_base := upper(btrim(regexp_replace(
    regexp_replace(v_target, '^(?:ffs\s+order\s+no|order\s+no|ref)\s*[:#]?\s*', '', 'i'),
    '-[0-9]{1,2}$', ''
  )));
  v_ref_base := regexp_replace(v_ref_base, '[^A-Z0-9]', '', 'g');

  v_words := array(
    select w from unnest(regexp_split_to_array(v_clean, '\s+')) as w
    where w <> ''
  );
  v_word_count := coalesce(array_length(v_words, 1), 0);
  v_has_digit := (v_clean ~ '[0-9]');
  v_is_code_like := (v_has_digit and v_word_count <= 2) or (v_target ~ '[-/]' and v_has_digit);

  -- Detect several unidentified bare numbers typed together (e.g. "480 2105704")
  v_is_unidentified_nums := (v_target ~ '^\s*[0-9]+(\s+[0-9]+)+\s*$');

  -- Detect platform code or hull range query (e.g. "FRC", "DDG 86-106")
  v_m := regexp_match(upper(v_target), '^\s*(FRC|DDG|CVN|LPD|NSC|T-?AKE|T-?AO|LCS|LHA|LHD|LSD|WMEC|WLB|WLM|WPB|OPC|LCC)\s+([0-9]{1,4})\s*-\s*([0-9]{1,4})\s*$');
  if v_m is not null then
    v_plat_code := case
      when v_m[1] = 'TAKE' then 'T-AKE'
      when v_m[1] = 'TAO' then 'T-AO'
      else v_m[1]
    end;
    v_hull_lo := least(v_m[2]::int, v_m[3]::int);
    v_hull_hi := greatest(v_m[2]::int, v_m[3]::int);
    v_plat_expand := true;
  else
    -- Detect one platform code among cleaned tokens, including hyphenless
    -- TAKE and TAO. Keep the member downgrade active even when digits or
    -- extra words are present, and exempt only the specific vessel(s)
    -- actually identified.
    v_i := 1;
    while v_i <= v_word_count loop
      v_plat_candidate := null;
      if v_words[v_i] = 't' and coalesce(v_words[v_i + 1], '') in ('ake', 'ao') then
        v_plat_candidate := 'T-' || upper(v_words[v_i + 1]);
        v_i := v_i + 1;
      elsif upper(v_words[v_i]) = 'TAKE' then
        v_plat_candidate := 'T-AKE';
      elsif upper(v_words[v_i]) = 'TAO' then
        v_plat_candidate := 'T-AO';
      elsif upper(v_words[v_i]) in ('FRC','DDG','CVN','LPD','NSC','LCS','LHA','LHD','LSD','WMEC','WLB','WLM','WPB','OPC','LCC') then
        v_plat_candidate := upper(v_words[v_i]);
      end if;

      v_plat_span := case
        when v_plat_candidate is null then 0
        when v_i > 1 and v_words[v_i - 1] = 't'
             and v_words[v_i] in ('ake','ao') then 2
        else 1
      end;

      if v_plat_candidate is not null then
        -- Remove only one occurrence of the search's platform code. The
        -- vessel's own name or alias may itself contain that code.
        if v_i - v_plat_span >= 0 then
          v_plat_without := btrim(array_to_string(
            coalesce(v_words[1:v_i - v_plat_span], array[]::text[])
            || coalesce(v_words[v_i + 1:v_word_count], array[]::text[]), ' '));
          if v_plat_without <> '' then
            v_plat_labels := array_append(v_plat_labels, v_plat_without);
          end if;
        end if;

        if not (v_plat_candidate = any(v_plat_found)) then
          v_plat_found := array_append(v_plat_found, v_plat_candidate);
        end if;
      else
        v_plat_rest := array_append(v_plat_rest, v_words[v_i]);
      end if;
      v_i := v_i + 1;
    end loop;

    if cardinality(v_plat_found) >= 1 then
      if cardinality(v_plat_found) = 1 then
        v_plat_code := v_plat_found[1];
      end if;

      -- Exempt only the vessels and programs whose own name or alias
      -- matches the full query or the remaining words. The remaining words
      -- can themselves contain a platform code.
      if cardinality(v_plat_rest) > 0 then
        v_plat_labels := array_cat(v_plat_labels,
          array[array_to_string(v_plat_rest, ' '), v_clean, v_clean_no_type]);

        select coalesce(array_agg(distinct nv.id), array[]::uuid[])
          into v_platform_exempt
        from (
          select v.id
          from vessels.vessel v
          where v.level in ('vessel','program') and v.merged_into is null
            and lower(btrim(regexp_replace(v.name, '[^a-zA-Z0-9]+', ' ', 'g'))) = any(v_plat_labels)
          union all
          select a.vessel_id
          from vessels.vessel_alias a
          where a.alias_norm = any(v_plat_labels)
          union all
          select ae.vessel_id
          from vessels.vessel_alias_extra ae
          where ae.review_state <> 'rejected'
            and ae.alias_norm = any(v_plat_labels)
          union all
          select vh.id
          from vessels.vessel vh
          cross join lateral unnest(string_to_array(vh.hull_no, ';')) as h
          where v_has_digit
            and vh.level in ('vessel','program') and vh.merged_into is null
            and vh.hull_no is not null
            and length(v_code) >= 2
            and upper(regexp_replace(btrim(h), '[^A-Za-z0-9]', '', 'g')) = v_code
            and v_hull_lo is null
        ) named
        join vessels.vessel nv on nv.id = named.id
        where nv.level in ('vessel','program') and nv.merged_into is null
          and not exists (
            select 1 from vessels.platform_map root
            where root.platform_code = any(v_plat_found) and root.platform_id = nv.id
          );
      end if;

      -- Expand platform members via c_platform only for single-platform
      -- non-digit queries (hull ranges set v_plat_expand above). Ensure the
      -- platform class/program root is present as exact when extra plain words
      -- or hyphenless spellings (TAKE, TAO) are used.
      if cardinality(v_plat_found) = 1 and not v_has_digit then
        v_plat_expand := true;
        if cardinality(v_plat_rest) > 0
           or v_clean <> lower(replace(v_plat_code, '-', ' ')) then
          v_plat_add_root := true;
        end if;
      end if;
    end if;
  end if;

  -- Build simple AND tsquery for direct keyword search
  if v_word_count >= 1 and not v_is_unidentified_nums then
    select to_tsquery('simple', string_agg(
      regexp_replace(w, '[^a-z0-9]', '', 'g'),
      ' & '
    ))
    into v_tsq
    from unnest(v_words) w
    where length(regexp_replace(w, '[^a-z0-9]', '', 'g')) >= 2;
  end if;

  -- Prefix keyword suggestions: a word needs at least 3 letters to be a prefix.
  if v_tsq is not null and length(v_clean) >= 3 and not v_is_unidentified_nums
     and exists (select 1 from unnest(v_words) w where w ~ '^[a-z]{3,}$') then
    select to_tsquery('simple', string_agg(
      w || case when w ~ '^[a-z]{3,}$' then ':*' else '' end,
      ' & '
    ))
    into v_tsq_prefix
    from unnest(v_words) w
    where length(w) >= 2;
  end if;

  -- Platform codes (single or multiple) must not present member rows as exact matches.
  if cardinality(v_plat_found) >= 1 and v_hull_lo is null then
    select coalesce(array_agg(distinct pm.vessel_id), array[]::uuid[])
      into v_platform_downgrade
    from vessels.platform_map pm
    where pm.platform_code = any(v_plat_found)
      and not (pm.vessel_id = any(v_platform_exempt))
      and not exists (
        select 1 from vessels.platform_map root
        where root.platform_code = any(v_plat_found)
          and root.platform_id = pm.vessel_id
      );
  end if;

  -- -------------------------------------------------------------------------
  -- 4. Ranked direct, same-base-part, partial, platform, prefix, and org hits
  -- -------------------------------------------------------------------------
  for v_rec in
    with
    cust_boost as (
      select
        vo.vessel_id,
        max(case when vo.role in ('owner', 'operator') then 15 else 8 end) as boost
      from vessels.vessel_org vo
      where cardinality(v_cust_orgs) > 0
        and vo.org_norm = any(v_cust_orgs)
      group by vo.vessel_id
    ),

    -- TIER 1: Exact reference (ref_norm or ref_base)
    c_ref_exact as (
      select
        r.vessel_id,
        'exact'::text as match_tier,
        'ref_exact'::text as match_kind,
        'Matched on ' ||
          case r.ref_type
            when 'ffs_order' then 'FFS ref'
            when 'customer_po' then 'PO'
            when 'nsn' then 'NSN'
            when 'niin' then 'NIIN'
            else replace(r.ref_type, '_', ' ')
          end || ': ' || r.ref_value ||
          case when coalesce(r.part_code, '') <> '' then ' (part ' || r.part_code || ')' else '' end ||
          case when coalesce(r.company, '') <> '' and r.ref_type in ('quote', 'invoice') then ' [' || r.company || ']' else '' end as matched_on,
        coalesce(nullif(r.part_code, ''), r.ref_value) as original_value,
        (case when r.ref_norm = v_code then 1000 else 960 end)::numeric as base_score,
        false as is_suggestion
      from vessels.vessel_ref r
      where r.vessel_id is not null
        and length(v_code) >= 3
        and (
          r.ref_norm = v_code
          or (v_ref_base <> '' and r.ref_base = v_ref_base)
          or (length(v_code) = 13 and v_code ~ '^[0-9]{13}$' and r.ref_type = 'niin' and r.ref_norm = right(v_code, 9))
        )
    ),

    -- TIER 1: Exact vessel name or alias
    c_name_alias_exact as (
      select
        v.id as vessel_id,
        'exact'::text as match_tier,
        'name_exact'::text as match_kind,
        'Matched on vessel name: ' || v.name as matched_on,
        v.name as original_value,
        (case when v.level in ('class', 'program') then 955 else 950 end)::numeric as base_score,
        false as is_suggestion
      from vessels.vessel v
      where v.merged_into is null
        and (
          lower(btrim(regexp_replace(v.name, '[^a-zA-Z0-9]+', ' ', 'g'))) = v_clean
          or (v_clean_no_type <> v_clean and lower(btrim(regexp_replace(v.name, '[^a-zA-Z0-9]+', ' ', 'g'))) = v_clean_no_type)
        )
      union all
      select
        a.vessel_id,
        'exact'::text as match_tier,
        'alias_exact'::text as match_kind,
        'Matched on alias: ' || a.alias as matched_on,
        a.alias as original_value,
        940::numeric as base_score,
        false as is_suggestion
      from vessels.vessel_alias a
      where a.alias_norm = v_clean
         or (v_clean_no_type <> v_clean and a.alias_norm = v_clean_no_type)
      union all
      select
        ae.vessel_id,
        case when ae.review_state = 'approved' and ae.confidence = 'high' then 'exact' else 'did_you_mean' end as match_tier,
        'derived_alias'::text as match_kind,
        case when ae.review_state = 'approved' and ae.confidence = 'high'
             then 'Matched on ' || replace(ae.source_kind, '_', ' ') || ' alias: ' || ae.alias
             else 'Did you mean — ' || replace(ae.source_kind, '_', ' ') || ' alias: ' || ae.alias
        end as matched_on,
        ae.alias as original_value,
        (case when ae.review_state = 'approved' and ae.confidence = 'high' then 930 else 480 end)::numeric as base_score,
        not (ae.review_state = 'approved' and ae.confidence = 'high') as is_suggestion
      from vessels.vessel_alias_extra ae
      where ae.review_state <> 'rejected'
        and (
          ae.alias_norm = v_clean
          or (v_clean_no_type <> v_clean and ae.alias_norm = v_clean_no_type)
        )
    ),

    -- TIER 1: Exact hull number
    c_hull_exact as (
      select
        v.id as vessel_id,
        'exact'::text as match_tier,
        'hull_exact'::text as match_kind,
        'Matched on hull ' || btrim(h) || coalesce(' (' || nullif(v.builder_shipyard, '') || ')', '') as matched_on,
        btrim(h) as original_value,
        920::numeric as base_score,
        false as is_suggestion
      from vessels.vessel v,
      lateral unnest(string_to_array(v.hull_no, ';')) as h
      where v.merged_into is null
        and v.hull_no is not null
        and not v_is_unidentified_nums
        and length(v_code) >= 2
        and upper(regexp_replace(btrim(h), '[^A-Za-z0-9]', '', 'g')) = v_code
    ),

    -- TIER 1 / 2 / 3: Part index matches
    c_part as (
      select
        pi.vessel_id,
        case pi.variant_kind
          when 'full' then 'exact'
          when 'no_prefix' then 'same_base_part'
          else 'did_you_mean'
        end as match_tier,
        case pi.variant_kind
          when 'full' then 'part_exact'
          when 'no_prefix' then 'part_same_base'
          else 'part_partial'
        end as match_kind,
        case pi.variant_kind
          when 'full' then 'Matched on exact part: ' || pi.part_display
          when 'no_prefix' then 'Same base part: ' || pi.part_display
          when 'base_stem' then 'Did you mean — part base stem: ' || pi.part_display
          else 'Did you mean — part segment: ' || pi.part_display
        end as matched_on,
        pi.part_display as original_value,
        (case pi.variant_kind
          when 'full' then 910
          when 'no_prefix' then 750
          when 'base_stem' then 460
          else 440
        end)::numeric as base_score,
        (pi.variant_kind not in ('full', 'no_prefix')) as is_suggestion
      from vessels.part_index pi
      where length(v_code) >= 3
        and not v_is_unidentified_nums
        and pi.variant_key = v_code

      union all

      select
        pi.vessel_id,
        'did_you_mean'::text as match_tier,
        'part_partial'::text as match_kind,
        'Did you mean — part prefix (' || pi.variant_kind || '): ' || pi.part_display as matched_on,
        pi.part_display as original_value,
        (case pi.variant_kind
          when 'full' then 430
          when 'no_prefix' then 420
          else 400
        end)::numeric as base_score,
        true as is_suggestion
      from vessels.part_index pi
      where length(v_code) >= 3
        and not v_is_unidentified_nums
        and pi.variant_key like (v_code_like || '%') escape '\'
        and pi.variant_key <> v_code

      union all

      select
        pi.vessel_id,
        'did_you_mean'::text as match_tier,
        'part_partial'::text as match_kind,
        'Did you mean — part contains ' || v_code || ': ' || pi.part_display as matched_on,
        pi.part_display as original_value,
        380::numeric as base_score,
        true as is_suggestion
      from vessels.part_index pi
      where length(v_code) >= 4
        and v_is_code_like
        and not v_is_unidentified_nums
        and pi.variant_key like ('%' || v_code_like || '%') escape '\'
        and pi.variant_key <> v_code
        and pi.variant_key not like (v_code_like || '%') escape '\'
    ),

    -- TIER 3: Platform map expansion (never presented as exact; excludes non_vessel on part_code)
    c_platform as (
      select
        pm.vessel_id,
        'did_you_mean'::text as match_tier,
        'platform'::text as match_kind,
        'Did you mean — ' || pm.platform_code || ' platform member (' || pm.relation || ')' as matched_on,
        pm.platform_code as original_value,
        (case when pm.confidence = 'high' then 470 else 410 end)::numeric as base_score,
        true as is_suggestion
      from vessels.platform_map pm
      join vessels.vessel mv on mv.id = pm.vessel_id
      where v_plat_code is not null
        and v_plat_expand
        and pm.platform_code = v_plat_code
        and mv.merged_into is null
        and not (pm.relation = 'part_code' and (mv.level = 'non_vessel' or mv.is_dropped))
        and (
          v_hull_lo is null
          or exists (
            select 1
            from unnest(string_to_array(coalesce(mv.hull_no, '') || ';' || coalesce(mv.name, ''), ';')) as hh
            where regexp_replace(btrim(hh), '[^0-9]', '', 'g') ~ '^[0-9]{1,5}$'
              and regexp_replace(btrim(hh), '[^0-9]', '', 'g')::int between v_hull_lo and v_hull_hi
          )
        )
    ),

    -- TIER 1: Direct whole-word keyword match via search_term GIN
    c_keyword as (
      select
        st.vessel_id,
        'exact'::text as match_tier,
        'keyword'::text as match_kind,
        'Matched on ' || st.term_kind || ': ' || st.term_text as matched_on,
        st.term_text as original_value,
        (case st.term_kind
          when 'name' then 880
          when 'class' then 870
          when 'program' then 865
          when 'project' then 860
          when 'organization' then 840
          else 820
        end)::numeric as base_score,
        false as is_suggestion
      from vessels.search_term st
      where v_tsq is not null
        and length(v_clean) >= 3
        and not v_is_unidentified_nums
        and v_hull_lo is null
        and st.term_tsv @@ v_tsq
    ),

    -- TIER 3: Keyword prefix suggestions via search_term GIN
    c_keyword_prefix as (
      select
        st.vessel_id,
        'did_you_mean'::text as match_tier,
        'keyword'::text as match_kind,
        'Did you mean — ' || st.term_kind || ' keyword prefix: ' || st.term_text as matched_on,
        st.term_text as original_value,
        (case st.term_kind
          when 'name' then 490
          when 'class' then 485
          when 'program' then 485
          when 'project' then 480
          when 'organization' then 475
          else 470
        end)::numeric as base_score,
        true as is_suggestion
      from vessels.search_term st
      where v_tsq_prefix is not null
        and not v_is_unidentified_nums
        and v_hull_lo is null
        and st.term_tsv @@ v_tsq_prefix
        and not (st.term_tsv @@ v_tsq)
    ),

    -- TIER 3: Alias prefix
    c_prefix as (
      select
        a.vessel_id,
        'did_you_mean'::text as match_tier,
        'name_prefix'::text as match_kind,
        'Did you mean — alias prefix: ' || a.alias as matched_on,
        a.alias as original_value,
        450::numeric as base_score,
        true as is_suggestion
      from vessels.vessel_alias a
      where length(v_clean) >= 3
        and not v_is_unidentified_nums
        and a.alias_norm like (v_clean_like || '%') escape '\'
        and a.alias_norm <> v_clean
      union all
      select
        ae.vessel_id,
        'did_you_mean'::text as match_tier,
        'name_prefix'::text as match_kind,
        'Did you mean — derived alias prefix: ' || ae.alias as matched_on,
        ae.alias as original_value,
        445::numeric as base_score,
        true as is_suggestion
      from vessels.vessel_alias_extra ae
      where ae.review_state <> 'rejected'
        and length(v_clean) >= 3
        and not v_is_unidentified_nums
        and ae.alias_norm like (v_clean_like || '%') escape '\'
        and ae.alias_norm <> v_clean
    ),

    -- TIER 3: Organization / customer alias match
    c_org as (
      select
        vo.vessel_id,
        'did_you_mean'::text as match_tier,
        'org'::text as match_kind,
        'Did you mean — customer/org: ' || vo.org_name as matched_on,
        vo.org_name as original_value,
        (case when vo.role in ('owner', 'operator') then 435 else 415 end)::numeric as base_score,
        true as is_suggestion
      from vessels.org_alias oa
      join vessels.vessel_org vo
        on vo.org_norm = oa.canonical_org or vo.org_norm = oa.org_norm
      where v_customer_hint is null
        and length(v_clean) >= 3
        and not v_is_code_like
        and not v_is_unidentified_nums
        and (oa.org_norm = v_clean or oa.canonical_org = v_clean)
    ),

    -- A platform code with extra plain words still returns its own class
    -- or program row as an exact match.
    c_platform_root as (
      select
        v.id as vessel_id,
        'exact'::text as match_tier,
        'name_exact'::text as match_kind,
        'Matched on vessel name: ' || v.name as matched_on,
        v.name as original_value,
        955::numeric as base_score,
        false as is_suggestion
      from vessels.vessel v
      where v_plat_add_root
        and v.merged_into is null
        and v.id in (
          select pm.platform_id from vessels.platform_map pm
          where pm.platform_code = v_plat_code
        )
    ),

    all_cands as (
      select * from c_ref_exact
      union all select * from c_name_alias_exact
      union all select * from c_hull_exact
      union all select * from c_part
      union all select * from c_platform
      union all select * from c_keyword
      union all select * from c_keyword_prefix
      union all select * from c_prefix
      union all select * from c_org
      union all select * from c_platform_root
    ),

    -- Adjust platform members before choosing the best candidate per vessel.
    tiered_cands as (
      select
        c.vessel_id,
        case when c.downgrade then 'did_you_mean' else c.match_tier end as match_tier,
        case when c.downgrade then 'platform' else c.match_kind end as match_kind,
        case when c.downgrade
             then 'Did you mean — ' || coalesce(v_plat_code, array_to_string(v_plat_found, '/')) || ' platform member; ' || regexp_replace(c.matched_on, '^Matched on ', '')
             else c.matched_on end as matched_on,
        c.original_value,
        case when c.downgrade then 500 else c.base_score end::numeric as base_score,
        case when c.downgrade then true else c.is_suggestion end as is_suggestion
      from (
        select
          a.*,
          (
            a.match_tier = 'exact'
            and a.match_kind in ('keyword', 'name_exact', 'alias_exact', 'derived_alias')
            and a.vessel_id = any(v_platform_downgrade)
          ) as downgrade
        from all_cands a
      ) c
    ),

    ranked_per_vessel as (
      select distinct on (ac.vessel_id)
        ac.vessel_id,
        ac.match_tier,
        ac.match_kind,
        ac.matched_on ||
          case when cb.boost is not null and v_customer_hint is not null
               then '; Customer: ' || v_customer_hint
               else '' end as matched_on,
        ac.original_value,
        ac.base_score + coalesce(cb.boost, 0) as final_score,
        ac.is_suggestion,
        case ac.match_tier
          when 'exact' then 1
          when 'same_base_part' then 2
          else 3
        end as tier_ord
      from tiered_cands ac
      left join cust_boost cb on cb.vessel_id = ac.vessel_id
      order by ac.vessel_id,
        case ac.match_tier when 'exact' then 1 when 'same_base_part' then 2 else 3 end,
        (ac.base_score + coalesce(cb.boost, 0)) desc,
        ac.original_value
    )
    select
      v.id as vessel_id,
      v.vessel_key,
      v.name,
      v.level,
      v.is_dropped,
      v.hull_no,
      v.builder_shipyard as builder,
      v.last_contact,
      r.match_tier,
      r.match_kind,
      r.matched_on,
      r.original_value,
      r.final_score as score,
      r.is_suggestion,
      v.is_active
    from ranked_per_vessel r
    join vessels.vessel v on v.id = r.vessel_id
    where v.merged_into is null
    order by
      r.tier_ord,
      v.is_active desc,
      r.final_score desc,
      v.is_dropped asc,
      coalesce(v.documents_with_contents, 0) desc,
      v.last_contact desc nulls last,
      v.name asc
    limit v_lim
  loop
    is_active      := v_rec.is_active;
    vessel_id      := v_rec.vessel_id;
    vessel_key     := v_rec.vessel_key;
    name           := v_rec.name;
    level          := v_rec.level;
    is_dropped     := v_rec.is_dropped;
    hull_no        := v_rec.hull_no;
    builder        := v_rec.builder;
    last_contact   := v_rec.last_contact;
    match_tier     := v_rec.match_tier;
    match_kind     := v_rec.match_kind;
    matched_on     := v_rec.matched_on;
    original_value := v_rec.original_value;
    score          := v_rec.score;
    is_suggestion  := v_rec.is_suggestion;
    v_found        := v_found + 1;
    return next;
  end loop;

  -- -------------------------------------------------------------------------
  -- 5. Strict 100%-word-coverage fuzzy "Did you mean" (Section 5.3)
  --    Only runs for alphabetic queries (never numbers/parts/serials) when
  --    no direct matches were found.
  -- -------------------------------------------------------------------------
  if v_found = 0 and not v_has_digit and v_word_count between 1 and 6 and length(v_clean) >= 3 then
    for v_cand in
      with trig_pool as (
        select
          a.vessel_id,
          a.alias as cand_display,
          a.alias_norm as cand_norm,
          extensions.similarity(v_clean, a.alias_norm) as whole_sim
        from vessels.vessel_alias a
        where a.alias_norm operator(extensions.%) v_clean
        union all
        select
          ae.vessel_id,
          ae.alias as cand_display,
          ae.alias_norm as cand_norm,
          extensions.similarity(v_clean, ae.alias_norm) as whole_sim
        from vessels.vessel_alias_extra ae
        where ae.review_state <> 'rejected'
          and ae.alias_norm operator(extensions.%) v_clean
      ),
      top_pool as (
        select distinct on (tp.vessel_id)
          tp.vessel_id,
          tp.cand_display,
          tp.cand_norm,
          tp.whole_sim
        from trig_pool tp
        order by tp.vessel_id, tp.whole_sim desc
      )
      select
        v.id as vessel_id,
        v.vessel_key,
        v.name,
        v.level,
        v.is_dropped,
        v.hull_no,
        v.builder_shipyard as builder,
        v.last_contact,
        v.documents_with_contents,
        v.is_active,
        tp.cand_display,
        tp.cand_norm
      from top_pool tp
      join vessels.vessel v on v.id = tp.vessel_id
      where v.merged_into is null
      order by v.is_active desc, tp.whole_sim desc, coalesce(v.documents_with_contents, 0) desc, v.last_contact desc nulls last
      limit 60
    loop
      v_cwords := array(
        select w from unnest(regexp_split_to_array(v_cand.cand_norm, '\s+')) as w
        where w <> ''
      );
      if coalesce(array_length(v_cwords, 1), 0) < v_word_count then
        continue;
      end if;

      v_used := array_fill(false, array[array_length(v_cwords, 1)]);
      v_all_ok := true;
      v_sum_sim := 0;

      for v_qi in 1..v_word_count loop
        v_qw := v_words[v_qi];
        v_best_ci := 0;
        v_best_sim := -1;

        for v_ci in 1..array_length(v_cwords, 1) loop
          if v_used[v_ci] then
            continue;
          end if;
          v_cw := v_cwords[v_ci];

          if v_qw = v_cw then
            v_best_ci := v_ci;
            v_best_sim := 1.0;
            exit;
          end if;

          if length(v_qw) >= 4 and left(v_cw, length(v_qw)) = v_qw then
            v_sim := greatest(extensions.similarity(v_qw, v_cw), 0.75);
            if v_sim > v_best_sim then
              v_best_sim := v_sim;
              v_best_ci := v_ci;
            end if;
            continue;
          end if;

          if length(v_qw) <= 3 then
            continue;
          end if;
          if length(v_cw) <= 3 and not (length(v_qw) = 4 and length(v_cw) = 3) then
            continue;
          end if;

          v_sim := extensions.similarity(v_qw, v_cw);
          if v_sim < 0.50 then
            continue;
          end if;

          v_max_dist := case when length(v_qw) >= 7 then 2 else 1 end;
          if abs(length(v_qw) - length(v_cw)) > v_max_dist then
            continue;
          end if;

          v_la := length(v_qw);
          v_lb := length(v_cw);
          v_stride := v_lb + 1;
          v_dp := array_fill(0, array[(v_la + 1) * v_stride]);
          for v_i in 0..v_la loop
            v_dp[v_i * v_stride + 1] := v_i;
          end loop;
          for v_j in 0..v_lb loop
            v_dp[v_j + 1] := v_j;
          end loop;
          for v_i in 1..v_la loop
            for v_j in 1..v_lb loop
              v_cost := case when substr(v_qw, v_i, 1) = substr(v_cw, v_j, 1) then 0 else 1 end;
              v_dist := least(
                v_dp[(v_i - 1) * v_stride + v_j + 1] + 1,
                v_dp[v_i * v_stride + v_j] + 1,
                v_dp[(v_i - 1) * v_stride + v_j] + v_cost
              );
              if v_i > 1 and v_j > 1
                 and substr(v_qw, v_i, 1) = substr(v_cw, v_j - 1, 1)
                 and substr(v_qw, v_i - 1, 1) = substr(v_cw, v_j, 1) then
                v_dist := least(v_dist, v_dp[(v_i - 2) * v_stride + (v_j - 1)] + 1);
              end if;
              v_dp[v_i * v_stride + v_j + 1] := v_dist;
            end loop;
          end loop;
          v_dist := v_dp[v_la * v_stride + v_lb + 1];

          if v_dist <= v_max_dist and v_sim > v_best_sim then
            v_best_sim := v_sim;
            v_best_ci := v_ci;
          end if;
        end loop;

        if v_best_ci = 0 then
          v_all_ok := false;
          exit;
        end if;
        v_used[v_best_ci] := true;
        v_sum_sim := v_sum_sim + v_best_sim;
      end loop;

      if v_all_ok then
        is_active      := v_cand.is_active;
        vessel_id      := v_cand.vessel_id;
        vessel_key     := v_cand.vessel_key;
        name           := v_cand.name;
        level          := v_cand.level;
        is_dropped     := v_cand.is_dropped;
        hull_no        := v_cand.hull_no;
        builder        := v_cand.builder;
        last_contact   := v_cand.last_contact;
        match_tier     := 'did_you_mean';
        match_kind     := 'fuzzy';
        matched_on     := 'Did you mean — close spelling match: ' || v_cand.cand_display;
        original_value := v_cand.cand_display;
        score          := round((300 + (v_sum_sim / v_word_count) * 100)::numeric, 2);
        is_suggestion  := true;
        v_found        := v_found + 1;
        v_fuzz_count   := v_fuzz_count + 1;
        return next;
        exit when v_fuzz_count >= least(5, v_lim);
      end if;
    end loop;
  end if;

  -- -------------------------------------------------------------------------
  -- 6. Explicit No match / unknown vessel
  -- -------------------------------------------------------------------------
  if v_found = 0 then
    return query select
      null::uuid, null::text, null::text, null::text, null::boolean,
      null::text, null::text, null::date,
      'no_match'::text, 'no_match'::text,
      'No match / unknown vessel'::text,
      v_clean,
      0::numeric,
      false,
      null::boolean;
  end if;
end;
$$;

revoke execute on function public.vessel_search(text, integer) from public, anon, service_role;
grant execute on function public.vessel_search(text, integer) to authenticated;

-- ---------------------------------------------------------------------------
-- public.vessel_detail: moved_or_removed flag, flagged documents last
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
        'outlook_query', case when doc.doc_kind = 'outlook_only'
                              then vessels.mask_contact_text(doc.outlook_query, 2000) end,
        'saved_document', case when doc.doc_kind = 'outlook_only' then (
          select jsonb_build_object(
            'id', sd.id,
            'doc_kind', sd.doc_kind,
            'title', sd.title,
            'path', sd.path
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

  -- Document count (document list & SharePoint links are V8)
  select count(*) into v_doc_count
  from vessels.vessel_document vd
  where vd.vessel_id = v_target.id;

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



create or replace function vessels.ves10_get_report(
  p_batch_id uuid default null,
  p_limit integer default 20
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_lim integer := least(greatest(coalesce(p_limit, 20), 1), 100);
  v_one jsonb;
  v_recent jsonb;
begin
  if p_batch_id is not null then
    select jsonb_build_object(
      'batch_id', r.batch_id,
      'source_label', b.source_label,
      'file_hashes', b.file_hashes,
      'previous_batch_id', r.previous_batch_id,
      'status', r.status,
      'passed', r.passed,
      'thresholds', r.thresholds,
      'counts', r.counts,
      'missing_vessels', r.missing_vessels,
      'validation_failures', r.validation_failures,
      'before_checksum', r.before_checksum,
      'after_checksum', r.after_checksum,
      'created_at', r.created_at,
      'updated_at', r.updated_at
    )
    into v_one
    from vessels.refresh_report r
    join vessels.import_batch b on b.id = r.batch_id
    where r.batch_id = p_batch_id;
    return case when v_one is null then null else v_one || jsonb_build_object('size_headroom', vessels.ves10_size_headroom()) || vessels.ves10_size_headroom() end;
  end if;

  select coalesce(jsonb_agg(item order by created_at desc), '[]'::jsonb)
  into v_recent
  from (
    select
      r.created_at,
      jsonb_build_object(
        'batch_id', r.batch_id,
        'source_label', b.source_label,
        'previous_batch_id', r.previous_batch_id,
        'status', r.status,
        'passed', r.passed,
        'thresholds', r.thresholds,
        'counts', r.counts,
        'missing_vessels', r.missing_vessels,
        'validation_failures', r.validation_failures,
        'before_checksum', r.before_checksum,
        'after_checksum', r.after_checksum,
        'created_at', r.created_at,
        'updated_at', r.updated_at
      ) as item
    from vessels.refresh_report r
    join vessels.import_batch b on b.id = r.batch_id
    order by r.created_at desc
    limit v_lim
  ) sub;

  return jsonb_build_object(
    'latest', case when jsonb_array_length(v_recent) > 0 then v_recent -> 0 else null end,
    'recent', v_recent,
    'size_headroom', vessels.ves10_size_headroom()
  ) || vessels.ves10_size_headroom();
end;
$$;

-- ---------------------------------------------------------------------------
-- 11. Staff-only batch report RPC in public
--     SECURITY INVOKER, pinned search_path, authenticated staff only.
--     anon and non-staff authenticated callers are denied (NULL / no EXECUTE).
-- ---------------------------------------------------------------------------
create or replace function public.vessel_refresh_report(
  p_batch_id uuid default null,
  p_limit integer default 20
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_lim integer := least(greatest(coalesce(p_limit, 20), 1), 100);
  v_one jsonb;
  v_recent jsonb;
begin
  if (select auth.uid()) is null
     or not exists (select 1 from public.profiles p where p.id = (select auth.uid())) then
    return null;
  end if;

  if p_batch_id is not null then
    select jsonb_build_object(
      'batch_id', r.batch_id,
      'source_label', b.source_label,
      'file_hashes', b.file_hashes,
      'previous_batch_id', r.previous_batch_id,
      'status', r.status,
      'passed', r.passed,
      'thresholds', r.thresholds,
      'counts', r.counts,
      'missing_vessels', r.missing_vessels,
      'validation_failures', r.validation_failures,
      'before_checksum', r.before_checksum,
      'after_checksum', r.after_checksum,
      'created_at', r.created_at,
      'updated_at', r.updated_at
    )
    into v_one
    from vessels.refresh_report r
    join vessels.import_batch b on b.id = r.batch_id
    where r.batch_id = p_batch_id;
    return case when v_one is null then null else v_one || jsonb_build_object('size_headroom', vessels.ves10_size_headroom()) || vessels.ves10_size_headroom() end;
  end if;

  select coalesce(jsonb_agg(item order by created_at desc), '[]'::jsonb)
  into v_recent
  from (
    select
      r.created_at,
      jsonb_build_object(
        'batch_id', r.batch_id,
        'source_label', b.source_label,
        'previous_batch_id', r.previous_batch_id,
        'status', r.status,
        'passed', r.passed,
        'thresholds', r.thresholds,
        'counts', r.counts,
        'missing_vessels', r.missing_vessels,
        'validation_failures', r.validation_failures,
        'before_checksum', r.before_checksum,
        'after_checksum', r.after_checksum,
        'created_at', r.created_at,
        'updated_at', r.updated_at
      ) as item
    from vessels.refresh_report r
    join vessels.import_batch b on b.id = r.batch_id
    order by r.created_at desc
    limit v_lim
  ) sub;

  return jsonb_build_object(
    'latest', case when jsonb_array_length(v_recent) > 0 then v_recent -> 0 else null end,
    'recent', v_recent,
    'size_headroom', vessels.ves10_size_headroom()
  ) || vessels.ves10_size_headroom();
end;
$$;

revoke execute on function vessels.ves10_size_headroom(bigint) from public, anon, authenticated, service_role;
grant execute on function vessels.ves10_size_headroom(bigint) to authenticated, service_role;

revoke execute on function vessels.ves10b_try_refresh_lock() from public, anon, authenticated;
revoke execute on function vessels.ves10b_flag_missing_documents(uuid) from public, anon, authenticated;
grant execute on function vessels.ves10b_try_refresh_lock() to service_role;
grant execute on function vessels.ves10b_flag_missing_documents(uuid) to service_role;

revoke execute on function public.vessel_search(text, integer) from public, anon, service_role;
grant execute on function public.vessel_search(text, integer) to authenticated;
revoke execute on function public.vessel_detail(uuid) from public, anon, service_role;
grant execute on function public.vessel_detail(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect:
--   missing_col = 1, v10b_functions = 2,
--   search_has_is_active = true, detail_has_moved_flag = true,
--   search_auth_only = true, detail_auth_only = true,
--   search_invoker_pinned = true, detail_invoker_pinned = true
select
  (select count(*) from information_schema.columns
    where table_schema = 'vessels' and table_name = 'document' and column_name = 'missing_since_batch') as missing_col,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'vessels' and p.proname like 'ves10b_%') as v10b_functions,
  (pg_get_function_result('public.vessel_search(text,integer)'::regprocedure) like '%is_active boolean%') as search_has_is_active,
  (pg_get_functiondef('public.vessel_detail(uuid)'::regprocedure) like '%moved_or_removed%') as detail_has_moved_flag,
  (has_function_privilege('authenticated', 'public.vessel_search(text,integer)', 'execute')
    and not has_function_privilege('anon', 'public.vessel_search(text,integer)', 'execute')) as search_auth_only,
  (has_function_privilege('authenticated', 'public.vessel_detail(uuid)', 'execute')
    and not has_function_privilege('anon', 'public.vessel_detail(uuid)', 'execute')) as detail_auth_only,
  (select not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%'
     from pg_proc p where p.oid = 'public.vessel_search(text,integer)'::regprocedure) as search_invoker_pinned,
  (select not p.prosecdef and array_to_string(p.proconfig, ',') like '%search_path=pg_catalog, pg_temp%'
     from pg_proc p where p.oid = 'public.vessel_detail(uuid)'::regprocedure) as detail_invoker_pinned;
