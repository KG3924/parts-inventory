-- =============================================================================
-- VESSELS V9 - Outlook-only email records
--
-- Additive on top of V1-V8b.
--   * Uses the existing vessels.document rows with doc_kind = 'outlook_only'.
--     No separate email table (scope 4.4).
--   * source_key already exists from V2 and is unique when present. V9 keeps it.
--   * Adds optional saved_document_id, linking an Outlook record to the saved
--     email file when one exists.
--   * Replaces public.vessel_detail(uuid) so Outlook records also return the
--     masked subject, masked Outlook search query, and the saved document.
-- public.vessel_search is not changed.
-- Kyle runs this file himself in the Supabase SQL Editor after QA.
-- =============================================================================

begin;

alter table vessels.document add column if not exists saved_document_id uuid;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'vessels.document'::regclass
      and conname = 'document_saved_document_fkey'
  ) then
    alter table vessels.document
      add constraint document_saved_document_fkey
      foreign key (saved_document_id) references vessels.document(id);
  end if;
end $$;

alter table vessels.document drop constraint if exists document_saved_document_outlook;
alter table vessels.document add constraint document_saved_document_outlook check (
  saved_document_id is null
  or (doc_kind = 'outlook_only' and saved_document_id <> id)
);

create index if not exists document_saved_document_idx
  on vessels.document (saved_document_id)
  where saved_document_id is not null;

-- The saved document must be a saved email file, not another Outlook record.
create or replace function vessels.check_saved_document()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $chk$
begin
  if new.saved_document_id is not null and not exists (
    select 1 from vessels.document d
    where d.id = new.saved_document_id and d.doc_kind = 'email'
  ) then
    raise exception 'saved_document_id must point to a saved email document'
      using errcode = '23514';
  end if;
  return new;
end;
$chk$;

revoke execute on function vessels.check_saved_document() from public, anon, authenticated, service_role;

drop trigger if exists document_saved_document_check on vessels.document;
create trigger document_saved_document_check
  before insert or update of saved_document_id, doc_kind on vessels.document
  for each row execute function vessels.check_saved_document();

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

  select coalesce(jsonb_agg(d.obj order by d.doc_date desc nulls last, d.sort_title, d.id), '[]'::jsonb)
    into v_documents
  from (
    select
      doc.id,
      doc.doc_date,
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
    order by doc.doc_date desc nulls last, sort_title, doc.id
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


revoke execute on function public.vessel_detail(uuid) from public, anon, service_role;
grant execute on function public.vessel_detail(uuid) to authenticated;


commit;

-- After-check. Expect outlook_only = 47, distinct_source_keys = 47,
-- saved_document_links = 0 for the current data, and saved_column = true.
select
  count(*) filter (where doc_kind = 'outlook_only') as outlook_only,
  count(distinct source_key) filter (where doc_kind = 'outlook_only') as distinct_source_keys,
  count(saved_document_id) filter (where doc_kind = 'outlook_only') as saved_document_links,
  exists (
    select 1 from information_schema.columns
    where table_schema = 'vessels' and table_name = 'document' and column_name = 'saved_document_id'
  ) as saved_column
from vessels.document;
