-- VES3 local tests. Throwaway local Postgres only. Do not run on Supabase.
-- The first statement refuses to run unless ves.local_test is 'yes'.
--
-- How to run (throwaway local Postgres only), from the repo root:
--   PGOPTIONS='-c ves.local_test=yes' psql -v ON_ERROR_STOP=1 -f schema/tests/ves3_refs.test.sql -d <db>
-- Requires V1 (schema/ves1_vessels.sql), V2 (schema/ves2_import.sql), and V3 (schema/ves3_refs.sql).

\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- ---------------------------------------------------------------------------
-- 1. V3 function permissions, part_reference RLS/grants, staging lockdown,
--    and text_pattern_ops prefix indexes
-- ---------------------------------------------------------------------------
do $$
declare bad text;
begin
  if exists (
    select 1
    from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace,
    lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where ns.nspname = 'vessels'
      and p.proname like 'ves3_%'
      and (a.grantee = 0 or a.grantee in ('anon'::regrole::oid, 'authenticated'::regrole::oid))
  ) then
    raise exception 'FAIL PUBLIC, anon or authenticated can execute a ves3_* function';
  end if;

  select string_agg(p.proname, ', ') into bad
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname = 'vessels' and p.proname like 'ves3_%'
    and not has_function_privilege('service_role', p.oid, 'execute');
  if bad is not null then
    raise exception 'FAIL service_role lacks execute on: %', bad;
  end if;

  if not (select relrowsecurity from pg_class where oid = 'vessels.part_reference'::regclass)
     or has_table_privilege('anon', 'vessels.part_reference', 'SELECT')
     or not has_table_privilege('authenticated', 'vessels.part_reference', 'SELECT')
     or has_table_privilege('authenticated', 'vessels.part_reference', 'INSERT')
     or has_table_privilege('authenticated', 'vessels.part_reference', 'UPDATE')
     or has_table_privilege('authenticated', 'vessels.part_reference', 'DELETE') then
    raise exception 'FAIL vessels.part_reference RLS or grants are wrong';
  end if;

  if has_table_privilege('authenticated', 'vessels.stg_reference_extract', 'SELECT')
     or has_table_privilege('anon', 'vessels.stg_reference_extract', 'SELECT') then
    raise exception 'FAIL vessels.stg_reference_extract is readable by anon/authenticated';
  end if;

  if to_regclass('vessels.vessel_ref_norm_prefix_idx') is null
     or to_regclass('vessels.equipment_part_key_prefix_idx') is null
     or to_regclass('vessels.part_reference_norm_prefix_idx') is null then
    raise exception 'FAIL V3 prefix indexes missing';
  end if;

  raise notice 'PASS V3 function ACLs, part_reference RLS/grants, staging lockdown, and prefix indexes';
end $$;

-- ---------------------------------------------------------------------------
-- 2. Normalization checks: NSN/NIIN leading zeros, dashed/undashed, FFS suffix
-- ---------------------------------------------------------------------------
do $$
begin
  if vessels.ves3_norm_ref('nsn', '0012-01-520-5522') <> '0012015205522' then
    raise exception 'FAIL NSN leading zeros lost';
  end if;
  if vessels.ves3_norm_ref('nsn', '0012015205522') <> '0012015205522' then
    raise exception 'FAIL undashed NSN mismatch';
  end if;
  if vessels.ves3_norm_ref('niin', '01-618-8813') <> '016188813' then
    raise exception 'FAIL NIIN leading zero lost';
  end if;
  if vessels.ves3_norm_ref('ffs_order', 'FFS Order No:A105024-1') <> 'A105024-1'
     or vessels.ves3_norm_ref('ffs_order', 'a105024 1') <> 'A105024-1'
     or vessels.ves3_ref_base('ffs_order', 'A105024-1') <> 'A105024' then
    raise exception 'FAIL FFS suffix normalization broken';
  end if;
  if vessels.ves3_norm_ref('solicitation', 'SPE7M4-27-T-5357') <> 'SPE7M427T5357' then
    raise exception 'FAIL solicitation normalization broken';
  end if;
  raise notice 'PASS V3 normalization keeps NSN/NIIN leading zeros, dashed/undashed match, and FFS suffixes';
end $$;

-- ---------------------------------------------------------------------------
-- 3. Validation rejects bad NSN, bad company, and email/phone text
-- ---------------------------------------------------------------------------
do $$
declare b_bad uuid := '77777777-0000-4000-8000-000000000001';
begin
  insert into vessels.import_batch (id, source_label, status) values (b_bad, 'ZZ V3 bad batch', 'staged');
  insert into vessels.stg_reference_extract (batch_id, row_no, path, ref_type, ref_value, company, source_kind, part_code)
  values (b_bad, 1, 'ZZ/a.pdf', 'nsn', '12345', 'X', 'raw_quote', 'bad@example.test');

  begin
    perform vessels.ves3_validate_ref_batch(b_bad);
    raise exception 'FAIL bad V3 batch was accepted';
  exception when raise_exception then
    if sqlerrm not like '%Vessels V3 validation failed%' then raise; end if;
  end;
  raise notice 'PASS V3 validation rejects invalid NSN, invalid company, and email text';
end $$;

-- ---------------------------------------------------------------------------
-- 4. Full ZZ reference apply, conflict marking, 0-change re-apply, staff
--    preservation, archive extraction (ZZ archive rows), and batch rollback
-- ---------------------------------------------------------------------------
do $$
declare
  b_v2 uuid := '77777777-0000-4000-8000-000000000010';
  b_v3 uuid := '77777777-0000-4000-8000-000000000020';
  b_ar uuid := '77777777-0000-4000-8000-000000000030';
  v_id uuid;
  d_id uuid;
  r1 jsonb;
  r2 jsonb;
  ra1 jsonb;
  ra2 jsonb;
  rb jsonb;
begin
  -- Seed one ZZ vessel + one ZZ SharePoint doc + one ZZ archive doc
  insert into vessels.import_batch (id, source_label, status) values (b_v2, 'ZZ V2 seed for V3', 'applied');
  insert into vessels.vessel (vessel_key, name, level, batch_id)
  values ('ZZ-V3-01', 'M/V ZZ Ref Boat', 'vessel', b_v2) returning id into v_id;
  insert into vessels.document (doc_kind, company, path, batch_id)
  values ('quote', 'S', 'In-Mar Systems - Documents/Quotes/ZZ-Q100.pdf', b_v2) returning id into d_id;
  insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_id, d_id, 'equipment');

  -- Stage V3 refs covering NSN (with leading zero + conflicting part mapping), FFS suffix, solicitation, drawing, quote
  insert into vessels.import_batch (id, source_label, status) values (b_v3, 'ZZ V3 ref batch', 'staged');
  insert into vessels.stg_reference_extract (batch_id, row_no, path, ref_type, ref_value, company, vessel_hint, source_kind, part_code, confidence, vessel_id)
  values
    (b_v3, 1, 'In-Mar Systems - Documents/Quotes/ZZ-Q100.pdf', 'nsn', '3020-01-618-8813', 'S', '', 'raw_quote', 'ZZ-PULLEY-1', 'high', 'ZZ-V3-01'),
    (b_v3, 2, 'In-Mar Solutions - Documents/Quotes/ZZ-Q200.pdf', 'nsn', '6105-01-505-7609', 'L', '', 'raw_quote', 'ZZ-MOTOR-A', 'high', ''),
    (b_v3, 3, 'In-Mar Solutions - Documents/Quotes/ZZ-Q201.pdf', 'niin', '01-505-7609', 'L', '', 'nsn_crossref', 'ZZ-MOTOR-B', 'high', ''),
    (b_v3, 4, 'In-Mar Systems - Documents/Quotes/ZZ-Q100.pdf', 'ffs_order', 'FFS Order No:A105024-1', 'S', '', 'file_name', '', 'high', 'ZZ-V3-01'),
    (b_v3, 5, 'In-Mar Systems - Documents/Quotes/ZZ-Q100.pdf', 'solicitation', 'SPE7M4-27-T-9999', 'L', '', 'raw_quote', '', 'high', 'ZZ-V3-01'),
    (b_v3, 6, 'In-Mar Systems - Documents/Quotes/ZZ-Q100.pdf', 'drawing', '140-08D', 'S', '', 'file_name', '', 'high', 'ZZ-V3-01');

  r1 := vessels.ves3_apply_ref_batch(b_v3, '{"reference_extract": 6, "nsn": 2, "niin": 1, "ffs_order": 1, "solicitation": 1, "drawing": 1}'::jsonb);

  -- Both NSN and NIIN must be stored for 3020-01-618-8813
  if not exists (select 1 from vessels.vessel_ref where ref_type = 'nsn' and ref_norm = '3020016188813' and company = 'S' and part_code = 'ZZ-PULLEY-1')
     or not exists (select 1 from vessels.vessel_ref where ref_type = 'niin' and ref_norm = '016188813' and company = 'S') then
    raise exception 'FAIL NSN/NIIN pair not stored properly';
  end if;
  -- FFS suffix kept
  if not exists (select 1 from vessels.vessel_ref where ref_type = 'ffs_order' and ref_norm = 'A105024-1' and ref_base = 'A105024') then
    raise exception 'FAIL FFS suffix not kept';
  end if;
  -- Conflicting NIIN 015057609 marked conflict = true; non-conflicting 016188813 marked conflict = false
  if (select count(*) from vessels.part_reference where ref_norm in ('6105015057609','015057609') and conflict = true) <> 3 then
    raise exception 'FAIL conflicting NSN/NIIN rows not marked conflict = true';
  end if;
  if exists (select 1 from vessels.part_reference where ref_norm in ('3020016188813','016188813') and conflict = true) then
    raise exception 'FAIL non-conflicting NSN was marked conflict = true';
  end if;
  raise notice 'PASS V3 apply loaded all ref types, kept leading zeros & FFS suffix, stored company, and marked NSN conflict';

  -- Re-apply same batch: 0 changes
  r2 := vessels.ves3_apply_ref_batch(b_v3);
  if (r2 -> 'changes' ->> 'vessel_refs_changed')::int <> 0
     or (r2 -> 'changes' ->> 'part_references_changed')::int <> 0
     or (r2 -> 'changes' ->> 'conflicts_updated')::int <> 0 then
    raise exception 'FAIL second V3 apply changed rows: %', r2 -> 'changes';
  end if;
  raise notice 'PASS second V3 apply changed 0 rows';

  -- Staff-owned ref survives reload and batch rollback
  insert into vessels.vessel_ref (vessel_id, ref_type, company, ref_value, ref_norm, source_kind, confidence, origin)
  values (v_id, 'customer_po', 'S', 'ZZ-STAFF-PO-1', 'ZZ-STAFF-PO-1', 'app', 'high', 'staff');

  -- Separate archive extraction on ZZ archive rows (if archive tables exist in test DB)
  if to_regclass('archive.sys_quotes') is not null then
    declare ad_q uuid; ad_i uuid;
    begin
      insert into vessels.document (doc_kind, company, path, batch_id)
      values ('archive_record', 'S', 'InMar Logs Systems Quote ZZ-9001', b_v2) returning id into ad_q;
      insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_id, ad_q, 'equipment');
      insert into vessels.document (doc_kind, company, path, batch_id)
      values ('archive_record', 'L', 'InMar Logs Solutions Invoice ZZ-8001', b_v2) returning id into ad_i;
      insert into vessels.vessel_document (vessel_id, document_id, link_source) values (v_id, ad_i, 'equipment');

      insert into archive.sys_quotes (old_id, quote_number, customer_po, mfg_drawing_no, part_number, snapshot_date)
      values (999001, 'ZZ-9001', 'ZZ-PO-9001', 'ZZ-DWG-9001', 'ZZ-PART-9001', current_date);
      insert into archive.sol_invoices (old_id, invoice_number, po_number, serial_number, snapshot_date)
      values (999002, 'ZZ-8001', 'ZZ-PO-8001', 'ZZ-SER-8001', current_date);

      ra1 := vessels.ves3_extract_from_archive(b_ar);
      if not exists (select 1 from vessels.vessel_ref where ref_type = 'serial' and ref_norm = 'ZZSER8001' and source_kind = 'archive_serial' and company = 'L' and vessel_id = v_id)
         or not exists (select 1 from vessels.vessel_ref where ref_type = 'drawing' and ref_norm = 'ZZ-DWG-9001' and source_kind = 'archive_drawing' and company = 'S' and vessel_id = v_id)
         or not exists (select 1 from vessels.vessel_ref where ref_type = 'customer_po' and ref_norm = 'ZZ-PO-9001' and source_kind = 'archive_po' and company = 'S' and vessel_id = v_id) then
        raise exception 'FAIL archive extraction missed ZZ serial/drawing/PO';
      end if;
      ra2 := vessels.ves3_extract_from_archive(b_ar);
      if (ra2 ->> 'archive_refs_changed')::int <> 0 then
        raise exception 'FAIL second archive extraction changed rows: %', ra2;
      end if;
      raise notice 'PASS archive extraction resolved ZZ serial, drawing, and PO with company, and re-run changed 0 rows';
    end;
  end if;

  -- Batch rollback deletes import rows and preserves staff row
  rb := vessels.ves3_rollback_batch(b_v3);
  if (rb ->> 'vessel_refs_deleted')::int = 0 or (rb ->> 'part_references_deleted')::int = 0 then
    raise exception 'FAIL V3 batch rollback deleted nothing: %', rb;
  end if;
  if not exists (select 1 from vessels.vessel_ref where ref_norm = 'ZZ-STAFF-PO-1' and origin = 'staff') then
    raise exception 'FAIL V3 batch rollback deleted staff ref';
  end if;
  if to_regclass('archive.sys_quotes') is not null then
    perform vessels.ves3_rollback_batch(b_ar);
  end if;
  raise notice 'PASS V3 batch rollback removed import rows and preserved staff ref';
end $$;

-- ---------------------------------------------------------------------------
-- 5. V3 schema rollback: refuse with data, drop with override, clean drop,
--    and safe re-run
-- ---------------------------------------------------------------------------
-- Seed one V3 part_reference row so rollback must refuse first
insert into vessels.part_reference (ref_type, ref_norm, part_key, source_kind)
values ('niin', '016188813', 'ZZ-PULLEY-1', 'nsn_crossref');

select set_config('vessels.allow_drop_v3', 'no', false);
\set ON_ERROR_STOP 0
\i schema/ves3_refs_rollback.sql
rollback;
\set ON_ERROR_STOP on

do $$
begin
  if to_regclass('vessels.part_reference') is null
     or to_regprocedure('vessels.ves3_apply_ref_batch(uuid,jsonb)') is null then
    raise exception 'FAIL refused V3 rollback dropped objects';
  end if;
  raise notice 'PASS V3 schema rollback refuses when V3 data exists and changes nothing';
end $$;

select set_config('vessels.allow_drop_v3', 'yes', false);
\i schema/ves3_refs_rollback.sql
select set_config('vessels.allow_drop_v3', 'no', false);

do $$
begin
  if to_regclass('vessels.part_reference') is not null
     or to_regprocedure('vessels.ves3_apply_ref_batch(uuid,jsonb)') is not null then
    raise exception 'FAIL V3 schema rollback with override did not drop V3 objects';
  end if;
  raise notice 'PASS V3 schema rollback drops V3 objects with vessels.allow_drop_v3 = yes';
end $$;

-- Re-apply V3, then test clean drop (empty) + re-run
\i schema/ves3_refs.sql
\i schema/ves3_refs_rollback.sql
\i schema/ves3_refs_rollback.sql

do $$
begin
  if to_regclass('vessels.part_reference') is not null
     or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'vessels' and p.proname like 'ves3_%') then
    raise exception 'FAIL clean V3 schema rollback left objects behind';
  end if;
  raise notice 'PASS clean V3 schema rollback removed all V3 objects and is safe to re-run';
end $$;

\echo VES3 tests finished
