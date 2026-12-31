-- =============================================================================
-- VESSELS V10 - Refresh procedure, batch report, and delta rollback snapshot
--
-- Additive on top of V1-V9. Does not alter any V1-V9 table definition or
-- V1-V9 function body. V10 migration rollback restores the exact V9 catalog.
--
-- Design for manual refreshes now and scheduled (weekly/nightly) refreshes later:
--   * Single entry point: vessels.ves10_run_refresh(p_batch_id, p_options)
--     Runs advisory-lock -> timeouts -> validate + DB-size preflight ->
--     delta-snapshot -> set-based apply (or atomic reject) -> truncate staging
--     -> report.
--   * Concurrency guard: pg_try_advisory_xact_lock(hashtext('ves10_refresh'))
--     at the start of both ves10_run_refresh and ves10_rollback_refresh
--     (fails fast with SQLSTATE 55P03 if another run is active).
--   * Timeouts: SET LOCAL lock_timeout = '10s', statement_timeout = '120s'
--     (configurable via p_options) inside refresh and rollback.
--   * Storage-safe for Supabase Free plan (500 MB cap):
--       - Delta-only snapshot captures ONLY rows actually inserted, updated, or
--         deleted by the batch (0 rows / ~24 KB on a no-op refresh).
--       - Snapshot pruning uses TRUNCATE (transactional, zero bloat).
--       - Staging tables are TRUNCATEd at the end of apply and reject (skipped
--         on dry_run, which writes nothing).
--       - Preflight pg_database_size guard rejects the batch if projected DB
--         size exceeds max_db_bytes (default 470 MB = 492,830,720 bytes).
--   * Staff-owned rows (staff_edited_at, origin = 'staff', possible_duplicate
--     decisions, saved_document_id links, vessel_org.customer_id) are never
--     deleted or overwritten. ves10_search_term_staff_guard quietly rewrites
--     matching origin = 'import' inserts to origin = 'staff', batch_id = null
--     instead of raising, so refresh/rollback never remove staff aliases.
--   * Import-only checksum (vessels.ves10_state_checksum()) hashes only
--     import-owned rows/columns so later staff edits do not invalidate
--     rollback's checksum_matched.
--   * Missing vessels are never deleted: redirected via cleanup_log
--     (merged_into + vessel_key_redirect) when a single clear active non-cyclic
--     successor exists, otherwise marked inactive (is_active = false), and
--     listed in the batch report.
--   * Staff-only batch report RPC: public.vessel_refresh_report(uuid, integer).
--
-- Security model:
--   * Every function is SECURITY INVOKER with pinned search_path = pg_catalog, pg_temp.
--   * public.vessel_refresh_report: EXECUTE granted only to authenticated,
--     staff-gated via public.profiles + RLS on vessels.refresh_report.
--   * vessels.ves10_* operator functions: EXECUTE revoked from public, anon,
--     authenticated; granted only to service_role (and table owner / SQL Editor).
--
-- Kyle runs this file himself in the Supabase SQL Editor after QA.
-- =============================================================================

begin;

-- ---------------------------------------------------------------------------
-- 1. Batch report table (staff read-only via RLS)
-- ---------------------------------------------------------------------------
create table if not exists vessels.refresh_report (
  batch_id uuid primary key references vessels.import_batch(id) on delete cascade,
  previous_batch_id uuid references vessels.import_batch(id) on delete set null,
  status text not null,
  passed boolean not null,
  thresholds jsonb not null default '{}'::jsonb,
  counts jsonb not null default '{}'::jsonb,
  missing_vessels jsonb not null default '[]'::jsonb,
  validation_failures jsonb not null default '[]'::jsonb,
  before_checksum text,
  after_checksum text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint refresh_report_status_known
    check (status in ('validated', 'applied', 'rejected', 'rolled_back'))
);

create index if not exists refresh_report_created_idx
  on vessels.refresh_report (created_at desc);

alter table vessels.refresh_report enable row level security;
drop policy if exists "staff read refresh_report" on vessels.refresh_report;
create policy "staff read refresh_report" on vessels.refresh_report
  for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = (select auth.uid())));

revoke all on table vessels.refresh_report from public, anon, authenticated;
grant select on table vessels.refresh_report to authenticated;
grant select, insert, update, delete on table vessels.refresh_report to service_role;

-- ---------------------------------------------------------------------------
-- 2. Delta-only previous-batch snapshot tables (operator / service_role only)
--    Pruned via TRUNCATE (transactional, zero dead-tuple bloat).
-- ---------------------------------------------------------------------------
create table if not exists vessels.refresh_snapshot (
  batch_id uuid primary key references vessels.import_batch(id) on delete cascade,
  previous_batch_id uuid references vessels.import_batch(id) on delete set null,
  before_checksum text not null,
  row_counts jsonb not null default '{}'::jsonb,
  captured_at timestamptz not null default now()
);

create table if not exists vessels.refresh_snapshot_row (
  batch_id uuid not null references vessels.refresh_snapshot(batch_id) on delete cascade,
  table_name text not null,
  row_key text not null,
  op text not null check (op in ('insert', 'update', 'delete')),
  before_data jsonb,
  primary key (batch_id, table_name, row_key)
);

-- Upgrade path if re-run over an earlier V10 draft table shape
alter table vessels.refresh_snapshot_row add column if not exists op text;
alter table vessels.refresh_snapshot_row add column if not exists before_data jsonb;

alter table vessels.refresh_snapshot enable row level security;
alter table vessels.refresh_snapshot_row enable row level security;

revoke all on table vessels.refresh_snapshot from public, anon, authenticated;
revoke all on table vessels.refresh_snapshot_row from public, anon, authenticated;
grant select, insert, update, delete on table vessels.refresh_snapshot to service_role;
grant select, insert, update, delete on table vessels.refresh_snapshot_row to service_role;

-- ---------------------------------------------------------------------------
-- 3. Staff-alias protection on vessels.search_term
--    Prevents V4 search_term rebuilds from tagging staff-only aliases as
--    origin = 'import', so refresh and rollback never remove staff-alias hits.
-- ---------------------------------------------------------------------------
create or replace function vessels.ves10_protect_staff_search_term()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
begin
  if new.origin = 'import' and new.term_kind = 'name' then
    if (
      exists (
        select 1 from vessels.vessel_alias a
        where a.vessel_id = new.vessel_id
          and a.origin = 'staff'
          and left(btrim(a.alias), 400) = new.term_text
      )
      or exists (
        select 1 from vessels.vessel_alias_extra ae
        where ae.vessel_id = new.vessel_id
          and ae.origin = 'staff'
          and ae.review_state <> 'rejected'
          and left(btrim(ae.alias), 400) = new.term_text
      )
    )
    and not exists (
      select 1 from vessels.vessel v
      where v.id = new.vessel_id and left(btrim(v.name), 400) = new.term_text
    )
    and not exists (
      select 1 from vessels.vessel_alias a
      where a.vessel_id = new.vessel_id
        and a.origin = 'import'
        and left(btrim(a.alias), 400) = new.term_text
    )
    and not exists (
      select 1 from vessels.vessel_alias_extra ae
      where ae.vessel_id = new.vessel_id
        and ae.origin = 'import'
        and ae.review_state <> 'rejected'
        and left(btrim(ae.alias), 400) = new.term_text
    ) then
      new.origin := 'staff';
      new.batch_id := null;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists ves10_search_term_staff_guard on vessels.search_term;
create trigger ves10_search_term_staff_guard
  before insert on vessels.search_term
  for each row
  execute function vessels.ves10_protect_staff_search_term();

-- ---------------------------------------------------------------------------
-- 4. Delta-capture trigger (active ONLY when ves10.capture_batch_id is set)
--    Records only rows actually inserted, updated, or deleted during a refresh.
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
         and l.locktype = 'advisory'
         and l.objsubid = 1
         and l.mode = 'ExclusiveLock'
         and l.granted
         and ((l.classid::bigint << 32) | (l.objid::bigint & x'ffffffff'::bigint))
               = pg_catalog.hashtext('ves10_refresh')::bigint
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
-- ---------------------------------------------------------------------------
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
      coalesce(doc_date::text, ''), coalesce(library, ''), coalesce(path, ''),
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
-- 6. Validate a staged refresh batch + DB size preflight (non-destructive)
--    Returns machine-readable pass/fail, missing vessel plan, storage
--    preflight estimate, and validation failures.
-- ---------------------------------------------------------------------------
create or replace function vessels.ves10_validate_refresh(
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
  v_max_missing_fraction numeric := coalesce((v_opts ->> 'max_missing_fraction')::numeric, 0.10);
  v_max_missing_count integer := case
    when v_opts ? 'max_missing_count' and jsonb_typeof(v_opts -> 'max_missing_count') <> 'null'
      then (v_opts ->> 'max_missing_count')::integer
    else null
  end;
  v_min_vessels integer := coalesce((v_opts ->> 'min_vessels')::integer, 1);
  v_max_db_bytes bigint := coalesce((v_opts ->> 'max_db_bytes')::bigint, 492830720); -- 470 MB default
  v_apply_v3 boolean := coalesce((v_opts ->> 'apply_v3')::boolean, true);
  v_apply_v4 boolean := coalesce((v_opts ->> 'apply_v4')::boolean, true);
  v_expected jsonb := case when v_opts ? 'expected' then v_opts -> 'expected' else null end;
  v_expected_v3 jsonb := case when v_opts ? 'expected_v3' then v_opts -> 'expected_v3' else null end;
  v_expected_v4 jsonb := case when v_opts ? 'expected_v4' then v_opts -> 'expected_v4' else null end;
  v_failures jsonb := '[]'::jsonb;
  v_v2_val jsonb := null;
  v_v3_val jsonb := null;
  v_v4_val jsonb := null;
  v_staged_summary integer := 0;
  v_staged_dropped integer := 0;
  v_staged_v3 integer := 0;
  v_staged_v4 integer := 0;
  v_active_before integer := 0;
  v_missing_total integer := 0;
  v_missing_redirected integer := 0;
  v_missing_inactivated integer := 0;
  v_missing_fraction numeric := 0;
  v_missing_vessels jsonb := '[]'::jsonb;
  v_est_vessel_changes integer := 0;
  v_current_db_bytes bigint := 0;
  v_staged_bytes bigint := 0;
  v_est_added_bytes bigint := 0;
  v_projected_db_bytes bigint := 0;
  v_thresholds jsonb;
  v_storage jsonb;
  v_passed boolean;
  v_err text;
begin
  if v_max_missing_fraction < 0 or v_max_missing_fraction > 1 then
    v_failures := v_failures || jsonb_build_array('invalid_option: max_missing_fraction must be between 0 and 1');
  end if;
  if v_max_missing_count is not null and v_max_missing_count < 0 then
    v_failures := v_failures || jsonb_build_array('invalid_option: max_missing_count must be >= 0');
  end if;
  if v_min_vessels < 0 then
    v_failures := v_failures || jsonb_build_array('invalid_option: min_vessels must be >= 0');
  end if;
  if v_max_db_bytes <= 0 then
    v_failures := v_failures || jsonb_build_array('invalid_option: max_db_bytes must be > 0');
  end if;

  if not exists (select 1 from vessels.import_batch where id = p_batch_id) then
    v_failures := v_failures || jsonb_build_array(format('batch_not_found: %s', p_batch_id));
  else
    select count(*) into v_staged_summary
    from vessels.stg_vessels_summary where batch_id = p_batch_id;

    select count(*) into v_staged_dropped
    from vessels.stg_dropped_entries where batch_id = p_batch_id;

    if v_staged_summary < v_min_vessels then
      v_failures := v_failures || jsonb_build_array(
        format('min_vessels_not_met: staged_summary=%s < min_vessels=%s', v_staged_summary, v_min_vessels)
      );
    end if;

    -- Run V2 validation inside a subtransaction so rejection exceptions are captured cleanly
    -- without mutating import_batch during validate/dry_run.
    begin
      v_v2_val := vessels.ves2_validate_batch(p_batch_id, v_expected);
      raise exception '__ves10_val_ok__';
    exception when others then
      get stacked diagnostics v_err = message_text;
      if v_err <> '__ves10_val_ok__' then
        v_failures := v_failures || jsonb_build_array('v2_validation_failed: ' || v_err);
      end if;
    end;

    -- Optional V3 validation
    select count(*) into v_staged_v3
    from vessels.stg_reference_extract where batch_id = p_batch_id;
    if v_apply_v3 and v_staged_v3 > 0 then
      begin
        v_v3_val := vessels.ves3_validate_ref_batch(p_batch_id, v_expected_v3);
        raise exception '__ves10_val_ok__';
      exception when others then
        get stacked diagnostics v_err = message_text;
        if v_err <> '__ves10_val_ok__' then
          v_failures := v_failures || jsonb_build_array('v3_validation_failed: ' || v_err);
        end if;
      end;
    end if;

    -- Optional V4 validation
    select (
      (select count(*) from vessels.stg_v4_alias_extra where batch_id = p_batch_id)
      + (select count(*) from vessels.stg_v4_org_alias where batch_id = p_batch_id)
    ) into v_staged_v4;
    if v_apply_v4 and v_staged_v4 > 0 then
      begin
        v_v4_val := vessels.ves4_validate_batch(p_batch_id, v_expected_v4);
        raise exception '__ves10_val_ok__';
      exception when others then
        get stacked diagnostics v_err = message_text;
        if v_err <> '__ves10_val_ok__' then
          v_failures := v_failures || jsonb_build_array('v4_validation_failed: ' || v_err);
        end if;
      end;
    end if;

    select count(*) into v_active_before
    from vessels.vessel v
    where v.is_active = true
      and v.merged_into is null
      and v.staff_edited_at is null;

    -- Set-based missing-vessel plan with strict cleanup_log validation:
    --   * 0 targets -> inactivated
    --   * 2+ distinct targets -> inactivated (ambiguous)
    --   * target missing from new batch, inactive/redirected, self, or cycle -> inactivated
    --   * single unique target present in staged active batch -> redirected
    with staged_keys as (
      select btrim(vessel_id) as vessel_key
      from vessels.stg_vessels_summary
      where batch_id = p_batch_id and coalesce(btrim(vessel_id), '') <> ''
      union
      select btrim(vessel_id) as vessel_key
      from vessels.stg_dropped_entries
      where batch_id = p_batch_id and coalesce(btrim(vessel_id), '') <> ''
    ),
    missing as (
      select v.id, v.vessel_key, v.name, v.level, v.is_dropped
      from vessels.vessel v
      where v.is_active = true
        and v.merged_into is null
        and v.staff_edited_at is null
        and not exists (select 1 from staged_keys sk where sk.vessel_key = v.vessel_key)
    ),
    cleanup_candidates as (
      select
        btrim(c.source_id) as source_key,
        btrim(c.target_id) as target_key,
        case
          when lower(btrim(coalesce(c.action, ''))) like '%merge%' then 'merge'
          when lower(btrim(coalesce(c.action, ''))) like '%rename%' then 'rename'
          when lower(btrim(coalesce(c.action, ''))) like '%drop%' then 'drop'
          when lower(btrim(coalesce(c.action, ''))) like '%hull%' then 'hull_recovery'
          else 'merge'
        end as norm_action
      from vessels.stg_cleanup_log c
      where c.batch_id = p_batch_id
        and coalesce(btrim(c.source_id), '') <> ''
        and coalesce(btrim(c.target_id), '') <> ''
        and btrim(c.source_id) <> btrim(c.target_id)
    ),
    unique_cleanup as (
      select
        source_key,
        min(target_key) as target_key,
        min(norm_action) as norm_action
      from cleanup_candidates
      group by source_key
      having count(distinct target_key) = 1
    ),
    -- Detect any cycle in cleanup_log (e.g. A->B->A) or target already pointing back
    valid_cleanup as (
      select uc.source_key, uc.target_key, uc.norm_action
      from unique_cleanup uc
      join staged_keys sk on sk.vessel_key = uc.target_key
      where not exists (
        select 1 from unique_cleanup rev
        where rev.source_key = uc.target_key and rev.target_key = uc.source_key
      )
      -- Exclude targets that are staff-edited inactive/merged (cannot become active)
      and not exists (
        select 1 from vessels.vessel tv
        where tv.vessel_key = uc.target_key
          and tv.staff_edited_at is not null
          and (tv.is_active = false or tv.merged_into is not null)
      )
    ),
    plan as (
      select
        m.id as vessel_id,
        m.vessel_key,
        m.name,
        m.level,
        m.is_dropped,
        case when vc.target_key is not null then 'redirected' else 'inactivated' end as planned_action,
        vc.target_key as target_vessel_key,
        vc.norm_action as cleanup_action
      from missing m
      left join valid_cleanup vc on vc.source_key = m.vessel_key
    )
    select
      count(*),
      count(*) filter (where planned_action = 'redirected'),
      count(*) filter (where planned_action = 'inactivated'),
      coalesce(jsonb_agg(
        jsonb_build_object(
          'vessel_id', vessel_id,
          'vessel_key', vessel_key,
          'name', name,
          'level', level,
          'is_dropped', is_dropped,
          'action', planned_action,
          'target_vessel_key', target_vessel_key,
          'cleanup_action', cleanup_action
        ) order by vessel_key
      ), '[]'::jsonb)
    into v_missing_total, v_missing_redirected, v_missing_inactivated, v_missing_vessels
    from plan;

    if v_active_before > 0 then
      v_missing_fraction := round((v_missing_total::numeric / v_active_before::numeric), 6);
      if v_max_missing_fraction >= 0 and v_max_missing_fraction <= 1
         and v_missing_fraction > v_max_missing_fraction then
        v_failures := v_failures || jsonb_build_array(
          format(
            'missing_vessel_fraction_exceeded: missing=%s of active_before=%s (fraction=%s > max_missing_fraction=%s)',
            v_missing_total, v_active_before, v_missing_fraction, v_max_missing_fraction
          )
        );
      end if;
      if v_max_missing_count is not null and v_missing_total > v_max_missing_count then
        v_failures := v_failures || jsonb_build_array(
          format(
            'missing_vessel_count_exceeded: missing=%s > max_missing_count=%s',
            v_missing_total, v_max_missing_count
          )
        );
      end if;
    end if;

    -- Estimate delta snapshot + tuple overhead for DB size preflight guard
    with staged_v as (
      select btrim(vessel_id) as vk, btrim(vessel_name) as name, nullif(btrim(hull_no), '') as hull_no,
             nullif(btrim(builder_shipyard), '') as builder
      from vessels.stg_vessels_summary where batch_id = p_batch_id
      union all
      select btrim(vessel_id), btrim(vessel_name), nullif(btrim(hull_no), ''), nullif(btrim(builder_shipyard), '')
      from vessels.stg_dropped_entries where batch_id = p_batch_id
    )
    select count(*) into v_est_vessel_changes
    from staged_v s
    left join vessels.vessel v on v.vessel_key = s.vk
    where v.id is null
       or (v.staff_edited_at is null and (v.name, v.hull_no, v.builder_shipyard) is distinct from (s.name, s.hull_no, s.builder));

    v_current_db_bytes := pg_catalog.pg_database_size(pg_catalog.current_database());
    select coalesce(sum(pg_catalog.pg_total_relation_size(c.oid)), 0)
    into v_staged_bytes
    from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relkind = 'r' and c.relname like 'stg_%';

    -- Conservative estimate: ~2.5 KB per changed/missing vessel (delta JSONB + PK index + WAL/tuple headroom)
    -- plus ~256 bytes per staged V3/V4 row when staged.
    v_est_added_bytes := ((v_missing_total + v_est_vessel_changes)::bigint * 2560)
                       + ((v_staged_v3 + v_staged_v4)::bigint * 256);
    v_projected_db_bytes := v_current_db_bytes + v_est_added_bytes;

    if v_max_db_bytes > 0 and v_projected_db_bytes > v_max_db_bytes then
      v_failures := v_failures || jsonb_build_array(
        format(
          'db_size_limit_exceeded: current_db_bytes=%s + estimated_added_bytes=%s = projected_db_bytes=%s > max_db_bytes=%s',
          v_current_db_bytes, v_est_added_bytes, v_projected_db_bytes, v_max_db_bytes
        )
      );
    end if;
  end if;

  v_thresholds := jsonb_build_object(
    'max_missing_fraction', v_max_missing_fraction,
    'max_missing_count', v_max_missing_count,
    'min_vessels', v_min_vessels,
    'max_db_bytes', v_max_db_bytes
  );
  v_storage := jsonb_build_object(
    'current_db_bytes', v_current_db_bytes,
    'staged_bytes', v_staged_bytes,
    'estimated_added_bytes', v_est_added_bytes,
    'projected_db_bytes', v_projected_db_bytes,
    'max_db_bytes', v_max_db_bytes
  );
  v_passed := (jsonb_array_length(v_failures) = 0);

  return jsonb_build_object(
    'batch_id', p_batch_id,
    'passed', v_passed,
    'status', case when v_passed then 'validated' else 'rejected' end,
    'thresholds', v_thresholds,
    'storage', v_storage,
    'counts', jsonb_build_object(
      'active_before', v_active_before,
      'staged_summary', v_staged_summary,
      'staged_dropped', v_staged_dropped,
      'staged_v3', v_staged_v3,
      'staged_v4', v_staged_v4,
      'missing_total', v_missing_total,
      'missing_redirected', v_missing_redirected,
      'missing_inactivated', v_missing_inactivated,
      'missing_fraction', v_missing_fraction
    ),
    'missing_vessels', v_missing_vessels,
    'validation_failures', v_failures,
    'sub_validation', jsonb_build_object(
      'v2', v_v2_val,
      'v3', v_v3_val,
      'v4', v_v4_val
    )
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Helper: TRUNCATE all staging tables (reclaims disk immediately, zero bloat)
-- ---------------------------------------------------------------------------
create or replace function vessels.ves10_truncate_staging()
returns void
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
begin
  truncate table
    vessels.stg_vessels_summary,
    vessels.stg_dropped_entries,
    vessels.stg_equipment,
    vessels.stg_drawings,
    vessels.stg_emails,
    vessels.stg_possible_duplicates,
    vessels.stg_cleanup_log,
    vessels.stg_reference_extract,
    vessels.stg_v4_alias_extra,
    vessels.stg_v4_org_alias;
end;
$$;

-- Operator cleanup helper: TRUNCATE all staging tables after inspecting a
-- rejected batch (or any leftover staging rows), returning bytes reclaimed.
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
  if not pg_try_advisory_xact_lock(hashtext('ves10_refresh')) then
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
-- ---------------------------------------------------------------------------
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
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('ves10_refresh')) then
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
    analyze
      vessels.stg_vessels_summary,
      vessels.stg_dropped_entries,
      vessels.stg_equipment,
      vessels.stg_drawings,
      vessels.stg_emails,
      vessels.stg_possible_duplicates,
      vessels.stg_cleanup_log,
      vessels.stg_reference_extract,
      vessels.stg_v4_alias_extra,
      vessels.stg_v4_org_alias;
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
      );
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
    );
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
    );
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

  return v_report;
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. One-step delta rollback: restore ONLY changed/deleted/inserted import rows
--    Staff-owned rows are never deleted or overwritten.
-- ---------------------------------------------------------------------------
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
  v_snap vessels.refresh_snapshot%rowtype;
  v_rep vessels.refresh_report%rowtype;
  v_after_checksum text;
  v_vessels_kept_for_staff integer := 0;
  v_vessels_deleted integer := 0;
  v_restored jsonb := '{}'::jsonb;
  v_n integer;
begin
  -- Concurrency guard: fail fast if another V10 refresh or rollback holds the lock.
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('ves10_refresh')) then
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

  select * into v_snap from vessels.refresh_snapshot where batch_id = v_batch_id;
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
    batch_id, created_at, source_key, saved_document_id
  )
  select
    r.id, r.doc_kind, r.company, r.doc_number, r.title, r.doc_date, r.library, r.path, r.web_url,
    r.sp_drive_id, r.sp_item_id, r.sender_company, r.summary, r.mailbox, r.outlook_query,
    r.batch_id, r.created_at, r.source_key, null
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
        source_key = excluded.source_key;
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
    'restored_previous_batch_id', v_snap.previous_batch_id,
    'status', 'rolled_back',
    'before_checksum', v_snap.before_checksum,
    'after_checksum', v_after_checksum,
    'checksum_matched', (v_after_checksum = v_snap.before_checksum),
    'vessels_deleted', v_vessels_deleted,
    'vessels_kept_for_staff_rows', v_vessels_kept_for_staff,
    'restored_counts', v_restored
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. Operator report reader (service_role / SQL Editor)
-- ---------------------------------------------------------------------------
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
    return v_one;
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
    'recent', v_recent
  );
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
    return v_one;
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
    'recent', v_recent
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 12. Function permissions
-- ---------------------------------------------------------------------------
revoke execute on function vessels.ves10_protect_staff_search_term() from public, anon, authenticated;
revoke execute on function vessels.ves10_capture_delta() from public, anon, authenticated;
revoke execute on function vessels.ves10_state_checksum() from public, anon, authenticated;
revoke execute on function vessels.ves10_validate_refresh(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves10_truncate_staging() from public, anon, authenticated;
revoke execute on function vessels.ves10_clear_staging() from public, anon, authenticated;
revoke execute on function vessels.ves10_run_refresh(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves10_rollback_refresh(uuid) from public, anon, authenticated;
revoke execute on function vessels.ves10_get_report(uuid, integer) from public, anon, authenticated;

grant execute on function vessels.ves10_protect_staff_search_term() to service_role;
grant execute on function vessels.ves10_capture_delta() to service_role;
grant execute on function vessels.ves10_state_checksum() to service_role;
grant execute on function vessels.ves10_validate_refresh(uuid, jsonb) to service_role;
grant execute on function vessels.ves10_truncate_staging() to service_role;
grant execute on function vessels.ves10_clear_staging() to service_role;
grant execute on function vessels.ves10_run_refresh(uuid, jsonb) to service_role;
grant execute on function vessels.ves10_rollback_refresh(uuid) to service_role;
grant execute on function vessels.ves10_get_report(uuid, integer) to service_role;

revoke execute on function public.vessel_refresh_report(uuid, integer) from public, anon, service_role;
grant execute on function public.vessel_refresh_report(uuid, integer) to authenticated;

-- Drop legacy helper from earlier V10 draft if present
drop function if exists vessels.ves10_capture_snapshot(uuid, uuid, text);

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect:
--   v10_tables = 3 (refresh_report, refresh_snapshot, refresh_snapshot_row)
--   v10_functions = 10 (9 vessels.ves10_* + public.vessel_refresh_report)
--   v10_triggers = 17 (16 ves10_delta_* + ves10_search_term_staff_guard)
--   report_rpc_auth_only = true (authenticated yes, anon/service_role no)
--   refresh_report_rls = true
select
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relkind = 'r'
      and c.relname in ('refresh_report', 'refresh_snapshot', 'refresh_snapshot_row')) as v10_tables,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and p.proname like 'ves10_%')
       or (n.nspname = 'public' and p.proname = 'vessel_refresh_report')) as v10_functions,
  (select count(*) from pg_trigger tg join pg_class c on c.oid = tg.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and not tg.tgisinternal
      and (tg.tgname like 'ves10_delta_%' or tg.tgname = 'ves10_search_term_staff_guard')) as v10_triggers,
  (
    has_function_privilege('authenticated', 'public.vessel_refresh_report(uuid, integer)', 'execute')
    and not has_function_privilege('anon', 'public.vessel_refresh_report(uuid, integer)', 'execute')
    and not has_function_privilege('service_role', 'public.vessel_refresh_report(uuid, integer)', 'execute')
  ) as report_rpc_auth_only,
  (select c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relname = 'refresh_report') as refresh_report_rls;
