-- =============================================================================
-- VESSELS V7 - Vessel detail RPC (public.vessel_detail) + multi-platform search fix
--
-- Additive migration on top of V1-V6 (schema/ves1_vessels.sql through
-- schema/ves6_search_fixes.sql).
--   1. Updates public.vessel_search(text, integer) so queries with two or more
--      platform codes (e.g. 'CVN DDG') still downgrade member rows of any
--      mentioned platform unless specifically identified by name or alias.
--   2. Adds public.vessel_detail(p_vessel_id uuid) returning jsonb for the V7
--      detail screen (header, aliases, platform links, equipment, refs, orgs,
--      contacts, possible duplicates, redirects, and dropped-entry suggestions).
-- Both functions are SECURITY INVOKER, pinned search_path = pg_catalog, pg_temp,
-- explicit public.profiles staff gate, EXECUTE revoked from PUBLIC, anon, and
-- service_role, granted only to authenticated. Do not re-run V1 after V7.
--
-- Security model:
--   - SECURITY INVOKER with pinned search_path = pg_catalog, pg_temp.
--   - Relies on V1-V4 RLS (staff read-only via public.profiles) AND checks
--     staff membership explicitly so authenticated non-staff get 0 rows
--     (not even a no_match row).
--   - EXECUTE revoked from PUBLIC, anon, and service_role; granted only to authenticated.
--
-- Match tiers:
--   1. 'exact'          : part_index full, exact vessel name/alias/hull,
--                         exact vessel_ref (ref_norm or ref_base), or direct
--                         all-word keyword match.
--   2. 'same_base_part' : part_index no_prefix (labeled "Same base part").
--   3. 'did_you_mean'   : base_stem, segment, prefix/substring part hits,
--                         name/alias prefix, platform_map member expansion,
--                         org matches, and strict 100%-word-coverage fuzzy
--                         suggestions (is_suggestion = true).
--   4. 'no_match'       : explicit No match / unknown vessel when nothing
--                         solid matches (never falls back to weak guesses).
-- =============================================================================

begin;

create or replace function public.vessel_search(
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
  is_suggestion boolean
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
      false;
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
      false;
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
      r.is_suggestion
    from ranked_per_vessel r
    join vessels.vessel v on v.id = r.vessel_id
    where v.merged_into is null
    order by
      r.tier_ord,
      r.final_score desc,
      v.is_dropped asc,
      coalesce(v.documents_with_contents, 0) desc,
      v.last_contact desc nulls last,
      v.name asc
    limit v_lim
  loop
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
        tp.cand_display,
        tp.cand_norm
      from top_pool tp
      join vessels.vessel v on v.id = tp.vessel_id
      where v.merged_into is null
      order by tp.whole_sim desc, coalesce(v.documents_with_contents, 0) desc, v.last_contact desc nulls last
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
      false;
  end if;
end;
$$;

revoke execute on function public.vessel_search(text, integer) from public, anon, service_role;
grant execute on function public.vessel_search(text, integer) to authenticated;

notify pgrst, 'reload schema';


-- =============================================================================
-- public.vessel_detail(p_vessel_id uuid) -> jsonb
-- =============================================================================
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
  v_phone_pat constant text := '(?:\+[[:space:]]*\(?)?(?:\()?[0-9]+(?:(?:[[:space:]]*[-./–—_][[:space:]]*|[[:space:]]+|\)[[:space:]]*)[0-9]+)*';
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

  -- Contacts (names and companies only). Mask legacy email/phone substrings
  -- in the payload only; stored rows are unchanged.
  -- Detection follows V1 vessels.contact_text_has_phone, preserving labeled
  -- 7-digit IMO/hull identifiers and year ranges.
  v_contacts := '[]'::jsonb;
  for v_contact in
    select vc.contact_text from vessels.vessel_contact vc
    where vc.vessel_id = v_target.id
    order by vc.contact_text asc
  loop
    v_work := regexp_replace(normalize(v_contact.contact_text, NFKC),
      '[^[:space:]<>(),;:@"\[\]]+@[[:alnum:]_-]+(?:[.][[:alnum:]_-]+)+',
      '[email]', 'g');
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
        if v_i <= v_n and not v_whole_phone then
          if v_i = 1 and length(v_tokens[1]) = 7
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
          v_out := v_out || v_seps[v_i] || v_tokens[v_i];
          if v_count = 2 then
            v_out := v_out || v_seps[v_i+1] || v_tokens[v_i+1];
          end if;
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

    v_contacts := v_contacts || jsonb_build_array(jsonb_build_object('contact_text',
      case when v_out is distinct from normalize(v_contact.contact_text, NFKC)
           then v_out else v_contact.contact_text end));
  end loop;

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
    'document_count', v_doc_count
  );
end;
$$;

revoke execute on function public.vessel_detail(uuid) from public, anon, service_role;
grant execute on function public.vessel_detail(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;

-- After-check (expected: 2 rows, vessel_detail and vessel_search, prosecdef = false, anon_exec = false, service_exec = false, auth_exec = true)
select
  p.proname,
  p.prosecdef,
  has_function_privilege('anon', p.oid, 'execute') as anon_exec,
  has_function_privilege('service_role', p.oid, 'execute') as service_exec,
  has_function_privilege('authenticated', p.oid, 'execute') as auth_exec,
  p.proconfig
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('vessel_search', 'vessel_detail')
order by p.proname;
