-- VESSELS V8b ROLLBACK - Restore the V8 masking function and remove per-entry validation.
-- Run before rolling back V8. Saved SharePoint settings are preserved.
begin;

alter table vessels.app_setting drop constraint if exists app_setting_sharepoint_map_entries;
drop function if exists vessels.valid_sharepoint_library_map(jsonb);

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

commit;
