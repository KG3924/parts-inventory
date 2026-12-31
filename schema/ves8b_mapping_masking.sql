-- =============================================================================
-- VESSELS V8b - Validate each SharePoint library mapping entry and update masking
--
-- Additive on top of V8. Does not change saved settings or public.vessel_search.
-- Replaces vessels.mask_contact_text(text, integer); public.vessel_detail keeps
-- calling the same function.
-- Kyle runs this file himself in the Supabase SQL Editor after QA.
-- =============================================================================

begin;

create or replace function vessels.valid_sharepoint_library_map(p_map jsonb)
returns boolean
language plpgsql
immutable
security invoker
set search_path = pg_catalog, pg_temp
as $valid$
declare
  e jsonb;
  v_library text;
  v_prefix text;
  v_seen text[] := array[]::text[];
  v_ws text := '[' || chr(9) || '-' || chr(13) || chr(32) || chr(133) || chr(160)
    || chr(5760) || chr(8192) || '-' || chr(8202) || chr(8232) || chr(8233)
    || chr(8239) || chr(8287) || chr(12288) || chr(65279) || ']';
  v_ctrl text := '[' || chr(1) || '-' || chr(31) || chr(127) || '-' || chr(159)
    || chr(8232) || chr(8233) || ']';
begin
  if p_map is null then
    return true;
  end if;
  if jsonb_typeof(p_map) <> 'array' then
    return false;
  end if;
  if jsonb_array_length(p_map) > 50 then
    return false;
  end if;

  for e in select value from jsonb_array_elements(p_map) loop
    if jsonb_typeof(e) <> 'object' then
      return false;
    end if;
    -- Require the exact keys so a misspelled key cannot silently disable a link.
    if not (e ? 'prefix' and e ? 'site_path' and e ? 'library_segment')
       or exists (select 1 from jsonb_object_keys(e) k
                  where k not in ('prefix', 'site_path', 'library_segment')) then
      return false;
    end if;
    if jsonb_typeof(e->'prefix') <> 'string' then
      return false;
    end if;
    v_prefix := e->>'prefix';
    if v_prefix = '' or regexp_replace(v_prefix, v_ws, '', 'g') = ''
       or strpos(v_prefix, '/') > 0 or v_prefix ~ v_ctrl then
      return false;
    end if;
    if lower(v_prefix) = any(v_seen) then
      return false;
    end if;
    v_seen := array_append(v_seen, lower(v_prefix));
    if jsonb_typeof(e->'site_path') <> 'string'
       or (e->>'site_path') !~ '^(sites|teams)/[A-Za-z0-9_-][A-Za-z0-9._-]*$' then
      return false;
    end if;
    if jsonb_typeof(e->'library_segment') = 'string' then
      v_library := e->>'library_segment';
      if v_library = '' or regexp_replace(v_library, v_ws, '', 'g') = ''
         or v_library ~ v_ctrl
         or strpos(v_library, '/') > 0 or strpos(v_library, chr(92)) > 0
         or v_library in ('.', '..') then
        return false;
      end if;
    elsif jsonb_typeof(e->'library_segment') <> 'null' then
      return false;
    end if;
  end loop;
  return true;
end;
$valid$;

revoke execute on function vessels.valid_sharepoint_library_map(jsonb) from public, anon, service_role;
grant execute on function vessels.valid_sharepoint_library_map(jsonb) to authenticated;

-- Adding the constraint validates the existing setting. If it is invalid, the
-- whole transaction fails and the saved setting remains unchanged.
alter table vessels.app_setting drop constraint if exists app_setting_sharepoint_map_entries;
alter table vessels.app_setting add constraint app_setting_sharepoint_map_entries
  check (vessels.valid_sharepoint_library_map(sharepoint_library_map));

-- Accepted tradeoff: a phone-shaped number labeled as an identifier, such as
-- "Part 555-123-4567" or "PO 555-123-4567", remains visible so that part and
-- purchase-order numbers are not hidden.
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
  v_parts text[];
  v_delim text;
  v_dcode integer;
  v_k integer;
  v_cut text;
  v_removed text := '';
  v_cross text;
  v_after text := '';
  v_unbroken boolean := false;
  v_phone_pat constant text := '(?:\+[[:space:]]*\(?)?(?:\()?[0-9]+(?:(?:[[:space:]]*[-./–—_,][[:space:]]*|[[:space:]]+|\)[[:space:]]*\(?[[:space:]]*|[[:space:]]+\([[:space:]]*)[0-9]+)*';
begin
  if p_text is null then
    return null;
  end if;
    v_work := left(p_text, 2000);
    if length(p_text) > 2000 then
      v_after := substr(p_text, 2001, 200);
      if regexp_replace(v_work, '^[[:space:]]+', '') !~ '[[:space:]]'
         and regexp_replace(v_work, '^[[:space:]]+', '') <> '' then
        -- Retain one bounded unbroken token; it is masked below and ends in an ellipsis.
        v_unbroken := true;
        v_work := regexp_replace(v_work, '^[[:space:]]+', '');
      elsif substr(p_text, 2001, 1) !~ '[[:space:]]' then
        v_removed := coalesce(substring(v_work from '([^[:space:]]+)$'), '');
        v_work := regexp_replace(v_work, '[^[:space:]]+$', '');
      end if;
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
    -- Mark every candidate once, using a character absent from this input.
    -- The resulting array alternates between unchanged text and numeric candidates.
    if v_work ~ '[0-9]' then
      v_dcode := 1;
      v_delim := chr(v_dcode);
      while strpos(v_work, v_delim) > 0 or v_delim = ',' loop
        v_dcode := v_dcode + 1;
        v_delim := chr(v_dcode);
      end loop;
      v_parts := string_to_array(
        regexp_replace(v_work, '(' || v_phone_pat || ')', v_delim || '\1' || v_delim, 'g'),
        v_delim);
    end if;
    for v_k in 1 .. coalesce(cardinality(v_parts), 0) / 2 loop
      v_candidate := v_parts[2 * v_k];
      v_out := v_out || v_parts[2 * v_k - 1];
      v_before := v_out;
      -- Split into digit groups while retaining separators, without a loop per group.
      if v_candidate !~ '[^0-9]' then
        v_tokens := array[v_candidate];
        v_seps := array[''];
      else
        select array_agg(m[1] order by ord), array_agg(m[2] order by ord)
          into v_seps, v_tokens
          from regexp_matches(v_candidate, '([^0-9]*)([0-9]+)', 'g') with ordinality as q(m, ord);
      end if;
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
    v_out := v_out || case when v_parts is null then v_work else v_parts[cardinality(v_parts)] end;

  -- At the 2,000-character raw cut, the remaining tail may still be part of
  -- a multiword email or phone number. Complete contacts are already masked.
  if length(p_text) > 2000 then
    v_out := regexp_replace(v_out, '[[:space:]]+$', '');

    -- Remove the preceding name when the discarded boundary starts an email marker.
    if not v_unbroken then
      v_cross := normalize(v_removed || coalesce(substring(v_after from '^([^[:space:]]+)'), ''), NFKC);
      if v_removed <> '' and (
           v_cross ~* '^at$'
           or lower(v_removed) = 'at'
           or v_cross ~* '^(?:@|[\[(]at[\])])'
         )
         or (substr(p_text, 2001, 1) ~ '[[:space:]]'
             and v_after ~* '^[[:space:]]+(?:at(?:[[:space:]]|$)|[\[(]at[\])]|@)')
      then
        v_out := regexp_replace(v_out, '[[:alnum:]._%+-]+$', '');
        v_out := regexp_replace(v_out, '[[:space:]]+$', '');
      end if;
    else
      -- Mask an unfinished email at the end of an unbroken token.
      v_out := regexp_replace(v_out,
        '[[:alnum:]._%+-]*(?:@|[(]at[)]|[[]at[]]).*$', '[email]', 'i');
    end if;
    v_out := regexp_replace(v_out,
      '[[:alnum:]._%+-]+(?:[[:space:]]*(?:[(]at[)]|[[]at[]])|[[:space:]]+at(?=[[:space:]]|$))[[:space:]]*(?:[[:alnum:]_-]+[.]?(?:(?:[[:space:]]*(?:[.]|[(]dot[)]|[[]dot[]])|[[:space:]]+dot)[[:space:]]*[[:alnum:]_-]*)*)?[[:space:]]*$',
      '', 'gi');
    -- Preserve the accepted exception for a labeled identifier at the boundary.
    if v_out !~* '(^|[^[:alnum:]])(?:P/N|PO|PN|NSN|Part|Invoice|Inv|Quote|Drawing)[[:space:]]*(?:[#:][[:space:]]*)?[0-9][0-9.,/-]*$' then
      v_out := regexp_replace(v_out,
        '(?:[+][[:space:]]*)?[(]?[0-9][0-9[:space:].,/–—_(),-]*$|[+][[:space:]]*$|[(][[:space:]]*$',
        '', 'g');
    end if;
    v_out := regexp_replace(v_out, '[[:space:]]+$', '');
    if v_unbroken and v_out = '' then
      v_out := '[phone]';
    end if;
  end if;

  if length(p_text) <= 2000 and v_out = normalize(p_text, NFKC) then
    v_out := p_text;
  end if;

  if v_unbroken and (p_limit is null or length(v_out) <= p_limit) then
    if p_limit is not null and length(v_out) = p_limit then
      if p_limit <= 0 then
        v_out := '';
      elsif p_limit = 1 then
        v_out := '…';
      else
        v_cut := left(v_out, p_limit - 1);
        -- Do not leave a partial masking token.
        if v_cut ~ '[[][a-z]*$' then
          v_cut := regexp_replace(v_cut, '[[][a-z]*$', '');
        end if;
        v_out := v_cut || '…';
      end if;
    else
      v_out := v_out || '…';
    end if;
  elsif p_limit is not null and length(v_out) > p_limit then
    if substr(v_out, p_limit + 1, 1) ~ '[[:space:]]' then
      v_cut := left(v_out, p_limit);
    else
      v_cut := regexp_replace(left(v_out, p_limit), '[^[:space:]]+$', '');
    end if;
    v_cut := regexp_replace(v_cut, '[[:space:]]+$', '');

    -- No usable whitespace: shorten the already-masked text and mark the cut.
    if v_cut = '' and p_limit > 0 then
      v_cut := ltrim(v_out);
      if p_limit = 1 then
        v_cut := '…';
      else
        v_cut := left(v_cut, p_limit - 1);
        -- Do not leave half of a masking token at the end.
        if v_cut ~ '[[][a-z]*$' and
           (left('[email]', length(substring(v_cut from '[[][a-z]*$'))) = substring(v_cut from '[[][a-z]*$')
            or left('[phone]', length(substring(v_cut from '[[][a-z]*$'))) = substring(v_cut from '[[][a-z]*$')) then
          v_cut := regexp_replace(v_cut, '[[][a-z]*$', '');
        end if;
        v_cut := rtrim(v_cut) || '…';
      end if;
    end if;
    v_out := v_cut;
  end if;
  return v_out;
end;
$mask$;

revoke execute on function vessels.mask_contact_text(text, integer) from public, anon, service_role;
grant execute on function vessels.mask_contact_text(text, integer) to authenticated;

commit;

select to_regprocedure('vessels.valid_sharepoint_library_map(jsonb)') is not null as validator_exists,
       vessels.valid_sharepoint_library_map(sharepoint_library_map) as library_map_valid
from vessels.app_setting
where id;
