-- =============================================================================
-- VESSELS V8 - Documents list on the vessel detail page
--
-- Additive on top of V1-V7.
--   1. Adds vessels.app_setting, a one-row table holding sharepoint_base_url.
--      The base is null until a separate approved step sets it. No URL is guessed.
--   2. Replaces public.vessel_detail(uuid) so the payload also returns documents
--      (capped at 500, with documents_total), and sharepoint_base_url.
--      Contact masking is capped at 500 characters and also masks spelled-out
--      emails and comma-separated phone numbers.
-- public.vessel_search is not changed.
-- vessel_detail stays SECURITY INVOKER, search_path = pg_catalog, pg_temp,
-- staff-gated, EXECUTE granted only to authenticated.
-- =============================================================================

begin;

create table if not exists vessels.app_setting (
  id boolean primary key default true,
  sharepoint_base_url text,
  updated_at timestamptz not null default now(),
  constraint app_setting_one_row check (id),
  constraint app_setting_sharepoint_https check (
    sharepoint_base_url is null
    or sharepoint_base_url = 'https://inmarsystems.sharepoint.com'
  )
);

alter table vessels.app_setting drop constraint if exists app_setting_sharepoint_https;
alter table vessels.app_setting add constraint app_setting_sharepoint_https check (
  sharepoint_base_url is null
  or sharepoint_base_url = 'https://inmarsystems.sharepoint.com'
);

-- Generic library mapping, configured later: an array of
-- { "prefix": "...", "site_path": "sites/...", "library_segment": "..." }.
-- Null by default. A null library_segment disables links for that entry.
alter table vessels.app_setting add column if not exists sharepoint_library_map jsonb;
alter table vessels.app_setting drop constraint if exists app_setting_sharepoint_map;
alter table vessels.app_setting add constraint app_setting_sharepoint_map check (
  sharepoint_library_map is null or jsonb_typeof(sharepoint_library_map) = 'array'
);

insert into vessels.app_setting (id, sharepoint_base_url)
values (true, null)
on conflict (id) do nothing;

alter table vessels.app_setting enable row level security;
drop policy if exists "staff read app_setting" on vessels.app_setting;
create policy "staff read app_setting" on vessels.app_setting
  for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = (select auth.uid())));

revoke all on table vessels.app_setting from public, anon, authenticated, service_role;
grant select on table vessels.app_setting to authenticated;

-- Shared masking for contact text and document email metadata.
-- Bound the raw input first, mask, then shorten the masked output only at whitespace.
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
  v_phone_pat constant text := '(?:\+[[:space:]]*\(?)?(?:\()?[0-9]+(?:(?:[[:space:]]*[-./–—_,][[:space:]]*|[[:space:]]+|\)[[:space:]]*\(?[[:space:]]*|[[:space:]]+\([[:space:]]*)[0-9]+)*';
begin
  if p_text is null then
    return null;
  end if;
    v_work := left(p_text, 2000);
    if length(p_text) > 2000 and substr(p_text, 2001, 1) !~ '[[:space:]]' then
      v_work := regexp_replace(v_work, '[^[:space:]]+$', '');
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
    v_rest := coalesce(v_work, '');
    while v_rest <> '' loop
      v_pos := regexp_instr(v_rest, v_phone_pat);
      exit when v_pos = 0;
      v_candidate := substring(v_rest from v_phone_pat);
      v_out := v_out || left(v_rest, v_pos - 1);
      v_before := v_out;
      v_rest := substr(v_rest, v_pos + length(v_candidate));

      -- Split into digit groups while retaining separators.
      v_tokens := array[]::text[];
      v_seps := array[]::text[];
      v_tail := v_candidate;
      while v_tail <> '' loop
        v_digits := substring(v_tail from '[0-9]+');
        exit when v_digits is null;
        v_sep := left(v_tail, regexp_instr(v_tail, '[0-9]') - 1);
        v_seps := array_append(v_seps, v_sep);
        v_tokens := array_append(v_tokens, v_digits);
        v_tail := substr(v_tail, length(v_sep) + length(v_digits) + 1);
      end loop;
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
    v_out := v_out || v_rest;


  if v_out = normalize(p_text, NFKC) then
    v_out := p_text;
  end if;

  if p_limit is not null and length(v_out) > p_limit then
    if substr(v_out, p_limit + 1, 1) ~ '[[:space:]]' then
      v_out := left(v_out, p_limit);
    else
      v_out := regexp_replace(left(v_out, p_limit), '[^[:space:]]+$', '');
    end if;
    v_out := regexp_replace(v_out, '[[:space:]]+$', '');
  end if;
  return v_out;
end;
$mask$;

revoke execute on function vessels.mask_contact_text(text, integer) from public, anon, service_role;
grant execute on function vessels.mask_contact_text(text, integer) to authenticated;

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
  where vd.vessel_id = v_target.id;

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
        'title', doc.title,
        'doc_date', doc.doc_date,
        'library', doc.library,
        'path', doc.path,
        'company', doc.company,
        'sender_company', vessels.mask_contact_text(doc.sender_company, 2000),
        'summary', vessels.mask_contact_text(doc.summary, 2000),
        'mailbox', vessels.mask_contact_text(doc.mailbox, 2000),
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

notify pgrst, 'reload schema';

commit;

-- After-check. Expect vessel_detail: prosecdef false, anon and service_role execute false, authenticated execute true.
-- Expect setting_rows = 1 and base_is_null = true until the later approved step sets the base.
select
  p.proname,
  p.prosecdef,
  has_function_privilege('anon', p.oid, 'execute') as anon_exec,
  has_function_privilege('service_role', p.oid, 'execute') as service_exec,
  has_function_privilege('authenticated', p.oid, 'execute') as auth_exec,
  p.proconfig
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'vessel_detail';

select count(*) as setting_rows, bool_and(sharepoint_base_url is null) as base_is_null,
       bool_and(sharepoint_library_map is null) as library_map_is_null
from vessels.app_setting;
