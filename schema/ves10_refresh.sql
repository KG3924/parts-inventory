-- =============================================================================
-- VESSELS V10 - Refresh procedure, batch report, and rollback snapshot
--
-- Additive on top of V1-V9. Does not alter any V1-V9 table or function.
--
-- Design for manual refreshes now and scheduled (weekly/nightly) refreshes later:
--   * Single entry point: vessels.ves10_run_refresh(p_batch_id, p_options)
--     Runs validate -> snapshot -> apply (or reject) -> report.
--   * Machine-readable pass/fail result (passed: boolean, status, counts,
--     missing_vessels, validation_failures, thresholds, before/after checksums).
--   * Threshold guards stop an automated or manual refresh if too many active
--     vessels go missing (default max_missing_fraction = 0.10, min_vessels = 1,
--     optional max_missing_count).
--   * Import-owned rows are replaced or upserted by stable keys.
--   * Staff-owned rows (staff_edited_at, origin = 'staff', possible_duplicate
--     decisions, saved_document_id links, vessel_org.customer_id) are never
--     deleted or overwritten.
--   * Missing vessels are never deleted: redirected via cleanup_log
--     (merged_into + vessel_key_redirect) when there is a single clear active
--     successor, otherwise marked inactive (is_active = false), and listed in
--     the batch report.
--   * Re-applying the same batch is a no-op (verified by row counts and
--     vessels.ves10_state_checksum()).
--   * Previous batch's import-owned rows are snapshotted in
--     vessels.refresh_snapshot / vessels.refresh_snapshot_row so one call to
--     vessels.ves10_rollback_refresh() restores them atomically.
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
-- 2. Previous-batch snapshot tables (operator / service_role only)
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
  row_data jsonb not null,
  primary key (batch_id, table_name, row_key)
);

alter table vessels.refresh_snapshot enable row level security;
alter table vessels.refresh_snapshot_row enable row level security;

revoke all on table vessels.refresh_snapshot from public, anon, authenticated;
revoke all on table vessels.refresh_snapshot_row from public, anon, authenticated;
grant select, insert, update, delete on table vessels.refresh_snapshot to service_role;
grant select, insert, update, delete on table vessels.refresh_snapshot_row to service_role;

-- ---------------------------------------------------------------------------
-- 3. Deterministic checksum over live vessel data
--    Proves no-op re-apply and exact rollback restoration.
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
  select md5(coalesce(string_agg(
    concat_ws('|',
      vessel_key, name, level, is_dropped::text, is_active::text,
      coalesce(hull_no, ''), coalesce(class_type, ''), coalesce(builder_shipyard, ''),
      coalesce(doc_backed::text, ''), coalesce(confidence, ''),
      coalesce(last_contact::text, ''), coalesce(last_contact_basis, ''),
      coalesce(first_seen::text, ''), coalesce(documents_with_contents::text, ''),
      coalesce(drawing_files::text, ''), coalesce(email_threads::text, ''),
      coalesce(merged_into::text, ''), coalesce((staff_edited_at is not null)::text, 'false')
    ),
    E'\n' order by vessel_key
  ), ''))
  into v_h_vessel
  from vessels.vessel;

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, alias, alias_norm, alias_kind, origin),
    E'\n' order by vessel_id, alias_norm, alias_kind
  ), ''))
  into v_h_alias
  from vessels.vessel_alias;

  select md5(coalesce(string_agg(
    concat_ws('|',
      doc_kind, coalesce(company, ''), coalesce(doc_number, ''), coalesce(title, ''),
      coalesce(doc_date::text, ''), coalesce(library, ''), coalesce(path, ''),
      coalesce(source_key, ''), coalesce(sender_company, ''), coalesce(summary, ''),
      coalesce(mailbox, ''), coalesce(outlook_query, ''), coalesce(saved_document_id::text, '')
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

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, org_name, org_norm, role, coalesce(doc_count::text, ''), coalesce(customer_id::text, '')),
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

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id_a::text, vessel_id_b::text, coalesce(reason, ''), coalesce(decision, '')),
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
      origin, coalesce(ref_hash, id::text), coalesce(vessel_id::text, ''),
      ref_type, coalesce(company, ''), ref_value, ref_norm, coalesce(ref_base, ''),
      source_kind, coalesce(source_document_id::text, ''), confidence, coalesce(part_code, '')
    ),
    E'\n' order by origin, coalesce(ref_hash, id::text)
  ), ''))
  into v_h_ref
  from vessels.vessel_ref;

  select md5(coalesce(string_agg(
    concat_ws('|', ref_type, ref_norm, part_key, coalesce(part_display, ''), source_kind, coalesce(source_key, ''), conflict::text, origin),
    E'\n' order by ref_type, ref_norm, part_key, source_kind, coalesce(source_key, '')
  ), ''))
  into v_h_pref
  from vessels.part_reference;

  select md5(coalesce(string_agg(
    concat_ws('|', equipment_id::text, vessel_id::text, part_display, part_key, variant_key, variant_kind, coalesce(description, '')),
    E'\n' order by equipment_id, variant_key, variant_kind
  ), ''))
  into v_h_pidx
  from vessels.part_index;

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, alias, alias_norm, source_kind, coalesce(source_key, ''), confidence, review_state, origin),
    E'\n' order by vessel_id, alias_norm, source_kind
  ), ''))
  into v_h_aext
  from vessels.vessel_alias_extra;

  select md5(coalesce(string_agg(
    concat_ws('|', platform_code, platform_id::text, vessel_id::text, relation, confidence, coalesce(source_key, ''), origin),
    E'\n' order by platform_id, vessel_id, relation
  ), ''))
  into v_h_pmap
  from vessels.platform_map;

  select md5(coalesce(string_agg(
    concat_ws('|', vessel_id::text, term_kind, term_text, origin),
    E'\n' order by vessel_id, term_kind, term_text
  ), ''))
  into v_h_sterm
  from vessels.search_term;

  select md5(coalesce(string_agg(
    concat_ws('|', org_norm, canonical_org, alias, source_kind, origin),
    E'\n' order by org_norm, canonical_org
  ), ''))
  into v_h_oalias
  from vessels.org_alias;

  return md5(concat_ws(':',
    v_h_vessel, v_h_alias, v_h_doc, v_h_eq, v_h_vdoc, v_h_org, v_h_contact,
    v_h_dup, v_h_redir, v_h_ref, v_h_pref, v_h_pidx, v_h_aext, v_h_pmap,
    v_h_sterm, v_h_oalias
  ));
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Validate a staged refresh batch (non-destructive)
--    Returns machine-readable pass/fail, missing vessel plan, and failures.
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
  v_thresholds jsonb;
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

    -- Run V2 validation inside a subtransaction so any rejection exception is captured cleanly.
    begin
      v_v2_val := vessels.ves2_validate_batch(p_batch_id, v_expected);
    exception when others then
      get stacked diagnostics v_err = message_text;
      v_failures := v_failures || jsonb_build_array('v2_validation_failed: ' || v_err);
    end;

    -- Optional V3 validation when reference extract rows are staged for this batch.
    select count(*) into v_staged_v3
    from vessels.stg_reference_extract where batch_id = p_batch_id;
    if v_apply_v3 and v_staged_v3 > 0 then
      begin
        v_v3_val := vessels.ves3_validate_ref_batch(p_batch_id, v_expected_v3);
      exception when others then
        get stacked diagnostics v_err = message_text;
        v_failures := v_failures || jsonb_build_array('v3_validation_failed: ' || v_err);
      end;
    end if;

    -- Optional V4 validation when V4 alias/org rows are staged for this batch.
    select (
      (select count(*) from vessels.stg_v4_alias_extra where batch_id = p_batch_id)
      + (select count(*) from vessels.stg_v4_org_alias where batch_id = p_batch_id)
    ) into v_staged_v4;
    if v_apply_v4 and v_staged_v4 > 0 then
      begin
        v_v4_val := vessels.ves4_validate_batch(p_batch_id, v_expected_v4);
      exception when others then
        get stacked diagnostics v_err = message_text;
        v_failures := v_failures || jsonb_build_array('v4_validation_failed: ' || v_err);
      end;
    end if;

    -- Compute currently active, non-merged, non-staff-edited vessels and which ones are missing.
    select count(*) into v_active_before
    from vessels.vessel v
    where v.is_active = true
      and v.merged_into is null
      and v.staff_edited_at is null;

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
    plan as (
      select
        m.id as vessel_id,
        m.vessel_key,
        m.name,
        m.level,
        m.is_dropped,
        case
          when uc.target_key is not null and exists (
            select 1 from staged_keys sk where sk.vessel_key = uc.target_key
          ) then 'redirected'
          else 'inactivated'
        end as planned_action,
        case
          when uc.target_key is not null and exists (
            select 1 from staged_keys sk where sk.vessel_key = uc.target_key
          ) then uc.target_key
          else null
        end as target_vessel_key,
        case
          when uc.target_key is not null and exists (
            select 1 from staged_keys sk where sk.vessel_key = uc.target_key
          ) then uc.norm_action
          else null
        end as cleanup_action
      from missing m
      left join unique_cleanup uc on uc.source_key = m.vessel_key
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
  end if;

  v_thresholds := jsonb_build_object(
    'max_missing_fraction', v_max_missing_fraction,
    'max_missing_count', v_max_missing_count,
    'min_vessels', v_min_vessels
  );
  v_passed := (jsonb_array_length(v_failures) = 0);

  return jsonb_build_object(
    'batch_id', p_batch_id,
    'passed', v_passed,
    'status', case when v_passed then 'validated' else 'rejected' end,
    'thresholds', v_thresholds,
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
-- 5. Capture pre-apply snapshot of import-owned rows for one-step rollback
-- ---------------------------------------------------------------------------
create or replace function vessels.ves10_capture_snapshot(
  p_batch_id uuid,
  p_previous_batch_id uuid,
  p_before_checksum text
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_counts jsonb := '{}'::jsonb;
  v_n integer;
begin
  delete from vessels.refresh_snapshot where batch_id = p_batch_id;

  insert into vessels.refresh_snapshot (batch_id, previous_batch_id, before_checksum)
  values (p_batch_id, p_previous_batch_id, p_before_checksum);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel', v.id::text, to_jsonb(v)
  from vessels.vessel v;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel_alias', a.id::text, to_jsonb(a)
  from vessels.vessel_alias a where a.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel_alias', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'document', d.id::text, to_jsonb(d)
  from vessels.document d;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('document', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'equipment', e.id::text, to_jsonb(e)
  from vessels.equipment e;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('equipment', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel_document', vd.vessel_id::text || '|' || vd.document_id::text || '|' || vd.link_source, to_jsonb(vd)
  from vessels.vessel_document vd;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel_document', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel_org', o.vessel_id::text || '|' || o.org_norm || '|' || o.role, to_jsonb(o)
  from vessels.vessel_org o;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel_org', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel_contact', c.id::text, to_jsonb(c)
  from vessels.vessel_contact c;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel_contact', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'possible_duplicate', d.vessel_id_a::text || '|' || d.vessel_id_b::text, to_jsonb(d)
  from vessels.possible_duplicate d where d.decision is null;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('possible_duplicate', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel_key_redirect', r.old_key, to_jsonb(r)
  from vessels.vessel_key_redirect r;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel_key_redirect', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel_ref', r.id::text, to_jsonb(r)
  from vessels.vessel_ref r where r.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel_ref', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'part_reference', pr.id::text, to_jsonb(pr)
  from vessels.part_reference pr where pr.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('part_reference', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'part_index', pi.id::text, to_jsonb(pi)
  from vessels.part_index pi where pi.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('part_index', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'vessel_alias_extra', ae.id::text, to_jsonb(ae)
  from vessels.vessel_alias_extra ae where ae.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('vessel_alias_extra', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'platform_map', pm.id::text, to_jsonb(pm)
  from vessels.platform_map pm where pm.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('platform_map', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'search_term', st.id::text,
         jsonb_build_object('id', st.id, 'vessel_id', st.vessel_id, 'term_kind', st.term_kind,
                            'term_text', st.term_text, 'origin', st.origin, 'batch_id', st.batch_id)
  from vessels.search_term st where st.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('search_term', v_n);

  insert into vessels.refresh_snapshot_row (batch_id, table_name, row_key, row_data)
  select p_batch_id, 'org_alias', oa.id::text, to_jsonb(oa)
  from vessels.org_alias oa where oa.origin = 'import';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('org_alias', v_n);

  update vessels.refresh_snapshot
     set row_counts = v_counts
   where batch_id = p_batch_id;

  return v_counts;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Single entry point: validate -> snapshot -> apply (or reject) -> report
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
  v_missing_applied jsonb := '[]'::jsonb;
  v_counts jsonb;
  v_rec record;
  v_target_id uuid;
  v_report jsonb;
begin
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

  -- Step 1: Validate (non-destructive)
  v_val := vessels.ves10_validate_refresh(p_batch_id, v_opts);
  v_passed := coalesce((v_val ->> 'passed')::boolean, false);
  v_before_checksum := vessels.ves10_state_checksum();

  select id into v_prev_batch_id
  from vessels.import_batch
  where status = 'applied' and id <> p_batch_id
  order by coalesce(finished_at, started_at) desc, started_at desc
  limit 1;

  -- Reject path: nothing applied, reasons recorded durably.
  if not v_passed then
    v_rejected := coalesce((v_val -> 'counts' ->> 'staged_summary')::integer, 0)
                + coalesce((v_val -> 'counts' ->> 'staged_dropped')::integer, 0);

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
      'counts', v_counts,
      'missing_vessels', v_val -> 'missing_vessels',
      'validation_failures', v_val -> 'validation_failures',
      'before_checksum', v_before_checksum,
      'after_checksum', v_before_checksum
    );
  end if;

  -- Dry-run path: record validated report without touching live tables.
  if v_dry_run then
    v_counts := jsonb_build_object(
      'vessels_added', 0,
      'vessels_updated', 0,
      'vessels_unchanged', 0,
      'vessels_reactivated', 0,
      'vessels_redirected', coalesce((v_val -> 'counts' ->> 'missing_redirected')::integer, 0),
      'vessels_inactivated', coalesce((v_val -> 'counts' ->> 'missing_inactivated')::integer, 0),
      'vessels_rejected', 0,
      'total_before', (select count(*) from vessels.vessel),
      'total_after', (select count(*) from vessels.vessel),
      'active_before', coalesce((v_val -> 'counts' ->> 'active_before')::integer, 0),
      'missing_total', coalesce((v_val -> 'counts' ->> 'missing_total')::integer, 0),
      'missing_fraction', coalesce((v_val -> 'counts' ->> 'missing_fraction')::numeric, 0)
    );

    update vessels.import_batch
       set status = 'validated'
     where id = p_batch_id;

    insert into vessels.refresh_report (
      batch_id, previous_batch_id, status, passed, thresholds, counts,
      missing_vessels, validation_failures, before_checksum, after_checksum, updated_at
    )
    values (
      p_batch_id, v_prev_batch_id, 'validated', true,
      v_val -> 'thresholds', v_counts,
      v_val -> 'missing_vessels', '[]'::jsonb,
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

    return jsonb_build_object(
      'batch_id', p_batch_id,
      'previous_batch_id', v_prev_batch_id,
      'status', 'validated',
      'passed', true,
      'applied', false,
      'dry_run', true,
      'already_applied', false,
      'changes_made', false,
      'thresholds', v_val -> 'thresholds',
      'counts', v_counts,
      'missing_vessels', v_val -> 'missing_vessels',
      'validation_failures', '[]'::jsonb,
      'before_checksum', v_before_checksum,
      'after_checksum', v_before_checksum
    );
  end if;

  -- Step 2: Capture pre-apply snapshot so one rollback restores the previous batch.
  perform vessels.ves10_capture_snapshot(p_batch_id, v_prev_batch_id, v_before_checksum);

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

  -- Step 3: Apply V2 base upsert (preserves staff rows; idempotent on unchanged rows).
  v_v2_res := vessels.ves2_apply_batch(p_batch_id, v_expected);

  -- If a previously redirected vessel reappears in the new rebuild and was not staff-edited,
  -- clear merged_into so it is active again.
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
   where v.vessel_key in (select vessel_key from staged_keys)
     and v.staff_edited_at is null
     and (v.merged_into is not null or v.is_active = false);

  -- Step 4: Handle vessels missing from the new rebuild (never delete; redirect or inactivate).
  for v_rec in
    select
      (elem ->> 'vessel_id')::uuid as vessel_id,
      elem ->> 'vessel_key' as vessel_key,
      elem ->> 'name' as name,
      elem ->> 'level' as level,
      (elem ->> 'is_dropped')::boolean as is_dropped,
      elem ->> 'action' as planned_action,
      elem ->> 'target_vessel_key' as target_vessel_key,
      elem ->> 'cleanup_action' as cleanup_action
    from jsonb_array_elements(v_val -> 'missing_vessels') elem
  loop
    v_target_id := null;
    if v_rec.planned_action = 'redirected' and v_rec.target_vessel_key is not null then
      select v.id into v_target_id
      from vessels.vessel v
      where v.vessel_key = v_rec.target_vessel_key
        and v.id <> v_rec.vessel_id
        and v.is_active = true
        and v.merged_into is null;
    end if;

    if v_target_id is not null then
      update vessels.vessel
         set merged_into = v_target_id,
             is_active = false,
             batch_id = p_batch_id,
             updated_at = now()
       where id = v_rec.vessel_id
         and staff_edited_at is null;

      insert into vessels.vessel_key_redirect (old_key, vessel_id, action, batch_id)
      values (v_rec.vessel_key, v_target_id, coalesce(v_rec.cleanup_action, 'merge'), p_batch_id)
      on conflict (old_key) do update
        set vessel_id = excluded.vessel_id,
            action = excluded.action,
            batch_id = excluded.batch_id
        where (vessels.vessel_key_redirect.vessel_id, vessels.vessel_key_redirect.action)
              is distinct from (excluded.vessel_id, excluded.action);

      v_redirected := v_redirected + 1;
      v_missing_applied := v_missing_applied || jsonb_build_array(jsonb_build_object(
        'vessel_id', v_rec.vessel_id,
        'vessel_key', v_rec.vessel_key,
        'name', v_rec.name,
        'level', v_rec.level,
        'is_dropped', v_rec.is_dropped,
        'action', 'redirected',
        'target_vessel_id', v_target_id,
        'target_vessel_key', v_rec.target_vessel_key,
        'cleanup_action', coalesce(v_rec.cleanup_action, 'merge')
      ));
    else
      update vessels.vessel
         set is_active = false,
             batch_id = p_batch_id,
             updated_at = now()
       where id = v_rec.vessel_id
         and staff_edited_at is null;

      v_inactivated := v_inactivated + 1;
      v_missing_applied := v_missing_applied || jsonb_build_array(jsonb_build_object(
        'vessel_id', v_rec.vessel_id,
        'vessel_key', v_rec.vessel_key,
        'name', v_rec.name,
        'level', v_rec.level,
        'is_dropped', v_rec.is_dropped,
        'action', 'inactivated',
        'target_vessel_id', null,
        'target_vessel_key', null,
        'cleanup_action', null
      ));
    end if;
  end loop;

  -- Step 5: Optional V3 and V4 sub-applies if staged in the same batch.
  if v_apply_v3 and coalesce((v_val -> 'counts' ->> 'staged_v3')::integer, 0) > 0 then
    v_v3_res := vessels.ves3_apply_ref_batch(p_batch_id, v_expected_v3);
  end if;
  if v_apply_v4 and coalesce((v_val -> 'counts' ->> 'staged_v4')::integer, 0) > 0 then
    v_v4_res := vessels.ves4_apply_batch(p_batch_id, v_expected_v4);
  end if;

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

  v_after_checksum := vessels.ves10_state_checksum();

  -- Keep only the snapshot for this batch (which holds the previous batch's rows)
  -- until the next successful batch.
  delete from vessels.refresh_snapshot where batch_id <> p_batch_id;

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
-- 7. One-step rollback: restore previous batch's import-owned rows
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

  -- Preserve staff-linked vessel_org.customer_id values across restore.
  create temporary table if not exists _ves10_staff_org_links (
    vessel_id uuid not null,
    org_norm text not null,
    role text not null,
    customer_id uuid not null,
    primary key (vessel_id, org_norm, role)
  ) on commit drop;
  truncate table _ves10_staff_org_links;

  insert into _ves10_staff_org_links (vessel_id, org_norm, role, customer_id)
  select vessel_id, org_norm, role, customer_id
  from vessels.vessel_org
  where customer_id is not null;

  -- 1. Restore vessels (pass 1: without merged_into to satisfy self-FK; never overwrite staff_edited_at rows).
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
       lateral jsonb_populate_record(null::vessels.vessel, sr.row_data) r
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel'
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

  -- Pass 2: restore merged_into pointers (skipping staff_edited_at rows).
  update vessels.vessel v
     set merged_into = r.merged_into
    from vessels.refresh_snapshot_row sr,
         lateral jsonb_populate_record(null::vessels.vessel, sr.row_data) r
   where sr.batch_id = v_batch_id
     and sr.table_name = 'vessel'
     and v.id = r.id
     and v.staff_edited_at is null;

  -- 2. Restore documents (pass 1: without saved_document_id, preserving any live staff saved_document_id).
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
       lateral jsonb_populate_record(null::vessels.document, sr.row_data) r
  where sr.batch_id = v_batch_id and sr.table_name = 'document'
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

  -- Pass 2: restore snapshotted saved_document_id when live row doesn't already have one.
  update vessels.document d
     set saved_document_id = coalesce(d.saved_document_id, r.saved_document_id)
    from vessels.refresh_snapshot_row sr,
         lateral jsonb_populate_record(null::vessels.document, sr.row_data) r
   where sr.batch_id = v_batch_id
     and sr.table_name = 'document'
     and d.id = r.id
     and r.saved_document_id is not null
     and d.saved_document_id is null;

  -- 3. Restore import-owned child tables (staff rows untouched).
  delete from vessels.vessel_alias where origin = 'import';
  insert into vessels.vessel_alias
  select (jsonb_populate_record(null::vessels.vessel_alias, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_alias'
  on conflict (vessel_id, alias_norm, alias_kind) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_alias', v_n);

  delete from vessels.vessel_ref where origin = 'import';
  insert into vessels.vessel_ref
  select (jsonb_populate_record(null::vessels.vessel_ref, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_ref'
  on conflict do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_ref', v_n);

  delete from vessels.vessel_alias_extra where origin = 'import';
  insert into vessels.vessel_alias_extra
  select (jsonb_populate_record(null::vessels.vessel_alias_extra, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_alias_extra'
  on conflict (vessel_id, alias_norm, source_kind) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_alias_extra', v_n);

  delete from vessels.part_index;
  delete from vessels.equipment;
  insert into vessels.equipment
  select (jsonb_populate_record(null::vessels.equipment, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'equipment'
  on conflict (row_hash) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('equipment', v_n);

  insert into vessels.part_index
  select (jsonb_populate_record(null::vessels.part_index, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'part_index'
  on conflict (equipment_id, variant_key, variant_kind) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('part_index', v_n);

  delete from vessels.vessel_document;
  insert into vessels.vessel_document
  select (jsonb_populate_record(null::vessels.vessel_document, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_document'
  on conflict (vessel_id, document_id, link_source) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_document', v_n);

  delete from vessels.vessel_org;
  insert into vessels.vessel_org
  select (jsonb_populate_record(null::vessels.vessel_org, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_org'
  on conflict (vessel_id, org_norm, role) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_org', v_n);

  -- Re-apply any staff customer_id links that existed before rollback.
  update vessels.vessel_org o
     set customer_id = coalesce(o.customer_id, l.customer_id)
    from _ves10_staff_org_links l
   where o.vessel_id = l.vessel_id and o.org_norm = l.org_norm and o.role = l.role;

  delete from vessels.vessel_contact;
  insert into vessels.vessel_contact
  select (jsonb_populate_record(null::vessels.vessel_contact, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_contact'
  on conflict do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_contact', v_n);

  delete from vessels.possible_duplicate where decision is null;
  insert into vessels.possible_duplicate
  select (jsonb_populate_record(null::vessels.possible_duplicate, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'possible_duplicate'
  on conflict (vessel_id_a, vessel_id_b) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('possible_duplicate', v_n);

  delete from vessels.vessel_key_redirect;
  insert into vessels.vessel_key_redirect
  select (jsonb_populate_record(null::vessels.vessel_key_redirect, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'vessel_key_redirect'
  on conflict (old_key) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('vessel_key_redirect', v_n);

  delete from vessels.part_reference where origin = 'import';
  insert into vessels.part_reference
  select (jsonb_populate_record(null::vessels.part_reference, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'part_reference'
  on conflict do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('part_reference', v_n);

  delete from vessels.platform_map where origin = 'import';
  insert into vessels.platform_map
  select (jsonb_populate_record(null::vessels.platform_map, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'platform_map'
  on conflict (platform_id, vessel_id, relation) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('platform_map', v_n);

  delete from vessels.search_term where origin = 'import';
  insert into vessels.search_term (id, vessel_id, term_kind, term_text, origin, batch_id)
  select
    (sr.row_data ->> 'id')::uuid,
    (sr.row_data ->> 'vessel_id')::uuid,
    sr.row_data ->> 'term_kind',
    sr.row_data ->> 'term_text',
    coalesce(sr.row_data ->> 'origin', 'import'),
    nullif(sr.row_data ->> 'batch_id', '')::uuid
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'search_term'
  on conflict (vessel_id, term_kind, term_text) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('search_term', v_n);

  delete from vessels.org_alias where origin = 'import';
  insert into vessels.org_alias
  select (jsonb_populate_record(null::vessels.org_alias, sr.row_data)).*
  from vessels.refresh_snapshot_row sr
  where sr.batch_id = v_batch_id and sr.table_name = 'org_alias'
  on conflict (org_norm, canonical_org) do nothing;
  get diagnostics v_n = row_count;
  v_restored := v_restored || jsonb_build_object('org_alias', v_n);

  -- 4. Remove documents added only by the rolled-back batch (unless referenced by staff).
  delete from vessels.document d
  where not exists (
    select 1 from vessels.refresh_snapshot_row sr
    where sr.batch_id = v_batch_id and sr.table_name = 'document' and sr.row_key = d.id::text
  )
    and d.saved_document_id is null
    and not exists (select 1 from vessels.document d2 where d2.saved_document_id = d.id)
    and not exists (select 1 from vessels.vessel_ref r where r.source_document_id = d.id and r.origin = 'staff')
    and not exists (select 1 from vessels.equipment e where e.document_id = d.id);

  -- 5. Remove vessels added only by the rolled-back batch, unless protected by staff rows.
  with protected as (
    select id from vessels.vessel where staff_edited_at is not null
    union select vessel_id from vessels.vessel_alias where origin = 'staff'
    union select vessel_id from vessels.vessel_ref where origin = 'staff' and vessel_id is not null
    union select vessel_id from vessels.vessel_alias_extra where origin = 'staff'
    union select vessel_id_a from vessels.possible_duplicate where decision is not null
    union select vessel_id_b from vessels.possible_duplicate where decision is not null
  )
  select count(*) into v_vessels_kept_for_staff
  from vessels.vessel v
  where not exists (
    select 1 from vessels.refresh_snapshot_row sr
    where sr.batch_id = v_batch_id and sr.table_name = 'vessel' and sr.row_key = v.id::text
  )
    and v.id in (select id from protected);

  with protected as (
    select id from vessels.vessel where staff_edited_at is not null
    union select vessel_id from vessels.vessel_alias where origin = 'staff'
    union select vessel_id from vessels.vessel_ref where origin = 'staff' and vessel_id is not null
    union select vessel_id from vessels.vessel_alias_extra where origin = 'staff'
    union select vessel_id_a from vessels.possible_duplicate where decision is not null
    union select vessel_id_b from vessels.possible_duplicate where decision is not null
  )
  delete from vessels.vessel v
  where not exists (
    select 1 from vessels.refresh_snapshot_row sr
    where sr.batch_id = v_batch_id and sr.table_name = 'vessel' and sr.row_key = v.id::text
  )
    and v.id not in (select id from protected);
  get diagnostics v_vessels_deleted = row_count;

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
-- 8. Operator report reader (service_role / SQL Editor)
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
-- 9. Staff-only batch report RPC in public
--    SECURITY INVOKER, pinned search_path, authenticated staff only.
--    anon and non-staff authenticated callers are denied (NULL / no EXECUTE).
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
-- 10. Function permissions
-- ---------------------------------------------------------------------------
revoke execute on function vessels.ves10_state_checksum() from public, anon, authenticated;
revoke execute on function vessels.ves10_validate_refresh(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves10_capture_snapshot(uuid, uuid, text) from public, anon, authenticated;
revoke execute on function vessels.ves10_run_refresh(uuid, jsonb) from public, anon, authenticated;
revoke execute on function vessels.ves10_rollback_refresh(uuid) from public, anon, authenticated;
revoke execute on function vessels.ves10_get_report(uuid, integer) from public, anon, authenticated;

grant execute on function vessels.ves10_state_checksum() to service_role;
grant execute on function vessels.ves10_validate_refresh(uuid, jsonb) to service_role;
grant execute on function vessels.ves10_capture_snapshot(uuid, uuid, text) to service_role;
grant execute on function vessels.ves10_run_refresh(uuid, jsonb) to service_role;
grant execute on function vessels.ves10_rollback_refresh(uuid) to service_role;
grant execute on function vessels.ves10_get_report(uuid, integer) to service_role;

revoke execute on function public.vessel_refresh_report(uuid, integer) from public, anon, service_role;
grant execute on function public.vessel_refresh_report(uuid, integer) to authenticated;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect:
--   v10_tables = 3 (refresh_report, refresh_snapshot, refresh_snapshot_row)
--   v10_functions = 7 (6 vessels.ves10_* + public.vessel_refresh_report)
--   report_rpc_auth_only = true (authenticated yes, anon/service_role no)
--   refresh_report_rls = true
select
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relkind = 'r'
      and c.relname in ('refresh_report', 'refresh_snapshot', 'refresh_snapshot_row')) as v10_tables,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'vessels' and p.proname like 'ves10_%')
       or (n.nspname = 'public' and p.proname = 'vessel_refresh_report')) as v10_functions,
  (
    has_function_privilege('authenticated', 'public.vessel_refresh_report(uuid, integer)', 'execute')
    and not has_function_privilege('anon', 'public.vessel_refresh_report(uuid, integer)', 'execute')
    and not has_function_privilege('service_role', 'public.vessel_refresh_report(uuid, integer)', 'execute')
  ) as report_rpc_auth_only,
  (select c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'vessels' and c.relname = 'refresh_report') as refresh_report_rls;
