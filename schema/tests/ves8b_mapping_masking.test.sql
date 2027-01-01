-- VES8b local tests. Apply over V8 on throwaway local Postgres only.
\set ON_ERROR_STOP on
do $$ begin if current_setting('ves.local_test', true) is distinct from 'yes' then raise exception 'Throwaway local Postgres only. Do not run on Supabase.'; end if; end $$;

-- Synthetic equivalent of the two configured live libraries.
update vessels.app_setting
set sharepoint_base_url = 'https://inmarsystems.sharepoint.com',
    sharepoint_library_map = '[
      {"prefix":"ZZ Alpha - Documents","site_path":"sites/zzalpha","library_segment":"ZZ Shared Documents"},
      {"prefix":"ZZ Beta - Documents","site_path":"sites/zzbeta","library_segment":"ZZ Shared Documents"}
    ]'::jsonb
where id;


create temp table zz_v8_before as
select
 (select md5(prosrc) from pg_proc where oid='public.vessel_detail(uuid)'::regprocedure) as detail,
 (select md5(prosrc) from pg_proc where oid='public.vessel_search(text,integer)'::regprocedure) as search,
 (select md5(prosrc) from pg_proc where oid='vessels.mask_contact_text(text,integer)'::regprocedure) as mask,
 (select proacl::text from pg_proc where oid='vessels.mask_contact_text(text,integer)'::regprocedure) as mask_acl,
 (select to_jsonb(s) from vessels.app_setting s where id) as setting,
 (select string_agg(conname || ':' || pg_get_constraintdef(oid), ',' order by conname)
    from pg_constraint where conrelid='vessels.app_setting'::regclass) as constraints;


\i schema/ves8b_mapping_masking.sql
\i schema/ves8b_mapping_masking.sql

do $$
declare
  e jsonb;
  bad jsonb;
  good jsonb := '{"prefix":"ZZ Alpha - Documents","site_path":"sites/zzalpha","library_segment":"ZZ Shared Documents"}';
  saved jsonb;
  actual text;
  prefix text;
  tail text;
  v_field text;
  v_char integer;
  v_pair jsonb;
  fn regprocedure;
  t0 timestamptz;
  ms numeric;
begin
  select sharepoint_library_map into saved from vessels.app_setting where id;
  if jsonb_array_length(saved) <> 2 or not vessels.valid_sharepoint_library_map(saved) then
    raise exception 'FAIL existing two-library mapping was not preserved';
  end if;

  begin
    update vessels.app_setting set sharepoint_library_map = null where id;
    update vessels.app_setting set sharepoint_library_map = '[]'::jsonb where id;
    update vessels.app_setting set sharepoint_library_map = jsonb_build_array(
      good,
      '{"prefix":"ZZ Beta - Documents","site_path":"teams/zzbeta","library_segment":null}'::jsonb
    ) where id;
    raise exception 'ZZ restore' using errcode = 'Z0001';
  exception when sqlstate 'Z0001' then null;
  end;

  foreach bad in array array[
    '{}'::jsonb,
    'null'::jsonb,
    '"ZZ"'::jsonb,
    '[null]'::jsonb,
    '["ZZ"]'::jsonb,
    '[[]]'::jsonb,
    '[{}]'::jsonb
  ] loop
    begin
      update vessels.app_setting set sharepoint_library_map = bad where id;
      raise exception 'FAIL invalid mapping accepted: %', bad;
    exception when check_violation then null;
    end;
  end loop;

  for bad in select jsonb_build_array(good, x) from (values
    (good - 'prefix'),
    (good - 'site_path'),
    (good - 'library_segment'),
    ((good - 'library_segment') || '{"libary_segment":"ZZ"}'::jsonb),
    (good || '{"prefix":null}'::jsonb),
    (good || '{"prefix":12}'::jsonb),
    (good || '{"prefix":""}'::jsonb),
    (good || '{"site_path":null}'::jsonb),
    (good || '{"site_path":12}'::jsonb),
    (good || '{"site_path":"site/zzalpha"}'::jsonb),
    (good || '{"site_path":"sites/"}'::jsonb),
    (good || '{"site_path":"sites/.."}'::jsonb),
    (good || '{"site_path":"sites/zz/other"}'::jsonb),
    (good || '{"site_path":"https://other.example.test"}'::jsonb),
    (good || '{"library_segment":12}'::jsonb),
    (good || '{"library_segment":false}'::jsonb),
    (good || '{"library_segment":[]}'::jsonb),
    (good || '{"library_segment":""}'::jsonb),
    (good || '{"library_segment":"ZZ/Other"}'::jsonb),
    (good || jsonb_build_object('library_segment','ZZ' || chr(92) || 'Other')),
    (good || '{"library_segment":"."}'::jsonb),
    (good || '{"library_segment":".."}'::jsonb)
  ) v(x) loop
    begin
      update vessels.app_setting set sharepoint_library_map = bad where id;
      raise exception 'FAIL invalid mapping entry accepted: %', bad;
    exception when check_violation then null;
    end;
  end loop;

  if (select sharepoint_library_map from vessels.app_setting where id) is distinct from saved then
    raise exception 'FAIL rejected mapping changed saved setting';
  end if;

  -- Live-shaped mapping, using synthetic library and site names.
  if not vessels.valid_sharepoint_library_map('[
    {"prefix":"ZZ Alpha - Documents","site_path":"sites/zzalpha","library_segment":"ZZ Shared Documents"},
    {"prefix":"ZZ Beta - Documents","site_path":"sites/zzbeta","library_segment":"ZZ Shared Documents"}
  ]'::jsonb) then
    raise exception 'FAIL live-shaped mapping rejected';
  end if;

  for v_pair in
    select value from jsonb_array_elements(jsonb_build_array(
      jsonb_build_object('name','duplicate prefix','map',jsonb_build_array(good, good || '{"prefix":"zz alpha - documents"}'::jsonb)),
      jsonb_build_object('name','Unicode duplicate prefix','map',jsonb_build_array(good || '{"prefix":"ZZ Ä - Documents"}'::jsonb, good || '{"prefix":"zz ä - documents"}'::jsonb)),
      jsonb_build_object('name','slash in prefix','map',jsonb_build_array(good || '{"prefix":"ZZ/Other"}'::jsonb)),
      jsonb_build_object('name','extra key','map',jsonb_build_array(good || '{"extra":"ZZ"}'::jsonb)),
      jsonb_build_object('name','51 entries','map',(select jsonb_agg(good || jsonb_build_object('prefix','ZZ Library ' || n)) from generate_series(1,51) n))
    ))
  loop
    begin
      update vessels.app_setting set sharepoint_library_map=v_pair->'map' where id;
      raise exception 'FAIL accepted %',v_pair->>'name';
    exception when check_violation then null;
    end;
  end loop;

  foreach v_field in array array['prefix','library_segment'] loop
    foreach v_char in array array[1,9,10,13,31,127,133,159,8232,8233] loop
      begin
        update vessels.app_setting
        set sharepoint_library_map=jsonb_build_array(good || jsonb_build_object(v_field,'ZZ'||chr(v_char)||'Other'))
        where id;
        raise exception 'FAIL accepted control character % in %',v_char,v_field;
      exception when check_violation then null;
      end;
    end loop;
    foreach v_char in array array[9,32,133,160,5760,8192,8202,8232,8233,8239,8287,12288,65279] loop
      begin
        update vessels.app_setting
        set sharepoint_library_map=jsonb_build_array(good || jsonb_build_object(v_field,chr(v_char)||chr(v_char)))
        where id;
        raise exception 'FAIL accepted whitespace % in %',v_char,v_field;
      exception when check_violation then null;
      end;
    end loop;
  end loop;

  begin
    update vessels.app_setting
    set sharepoint_library_map=(select jsonb_agg(good || jsonb_build_object('prefix','ZZ Library ' || n)) from generate_series(1,50) n)
    where id;
    raise exception 'ZZ restore' using errcode='Z0001';
  exception when sqlstate 'Z0001' then null;
  end;
  if (select sharepoint_library_map from vessels.app_setting where id) is distinct from saved then
    raise exception 'FAIL additional validation changed saved setting';
  end if;
  raise notice 'PASS duplicate prefixes, slashes, control characters, Unicode whitespace, extra keys, and map size rejected';


  foreach tail in array array['john at','john a','john'] loop
    prefix := left(repeat('word ',400),1990);
    prefix := prefix || repeat(' ',2000-length(prefix)-length(tail));
    if tail = 'john at' then
      actual := vessels.mask_contact_text(prefix || tail || ' XYZ continuation',2000);
      if actual is distinct from rtrim(prefix) then
        raise exception 'FAIL name before at, got %',right(actual,60);
      end if;
      actual := vessels.mask_contact_text(prefix || tail || 'XYZ continuation',2000);
    elsif tail = 'john a' then
      actual := vessels.mask_contact_text(prefix || tail || 't example dot com',2000);
    else
      actual := vessels.mask_contact_text(prefix || tail || ' at example dot com',2000);
    end if;
    if actual is distinct from rtrim(prefix) then
      raise exception 'FAIL bare name before email marker %, got %',tail,right(actual,60);
    end if;
  end loop;

  prefix := repeat('word ',398) || '    '; -- 1,994 characters
  actual := vessels.mask_contact_text(prefix || 'john a' || 'pple continuation',2000);
  if actual is distinct from prefix || 'john' then
    raise exception 'FAIL ordinary word changed: %',right(actual,60);
  end if;

  if vessels.mask_contact_text(repeat('a',2500)) is distinct from repeat('a',499)||'…'
     or vessels.mask_contact_text(repeat('a',2500),2000) is distinct from repeat('a',1999)||'…'
     or vessels.mask_contact_text(repeat('a',2500),null) is distinct from repeat('a',2000)||'…'
     or vessels.mask_contact_text(repeat('1',20000)) is distinct from '[phone]…'
     or vessels.mask_contact_text(repeat('a',1995)||'555123456789',2000) is distinct from repeat('a',1995)||'…'
     or vessels.mask_contact_text('zz@'||repeat('a',2500),2000) is distinct from '[email]…' then
    raise exception 'FAIL unbroken text over 2000 characters';
  end if;
  raise notice 'PASS bare names at raw cut and unbroken text over 2000 characters';

  raise notice 'PASS valid library mappings accepted and invalid entries rejected';

  foreach fn in array array[
    'vessels.valid_sharepoint_library_map(jsonb)'::regprocedure,
    'vessels.mask_contact_text(text,integer)'::regprocedure
  ] loop
    if not exists (select 1 from pg_proc where oid=fn and not prosecdef
                   and 'search_path=pg_catalog, pg_temp'=any(proconfig))
       or has_function_privilege('public',fn,'execute')
       or has_function_privilege('anon',fn,'execute')
       or has_function_privilege('service_role',fn,'execute')
       or not has_function_privilege('authenticated',fn,'execute') then
      raise exception 'FAIL function security: %',fn;
    end if;
  end loop;
  raise notice 'PASS V8b functions are security invoker with pinned search paths and authenticated-only execution';

  foreach tail in array array[
    'john at', 'john at example', 'john at example dot',
    'john [at]', 'john [at] example', 'john (at) example',
    '+1 (555)', '555,123,', '+', '555-'
  ] loop
    prefix := left(repeat('word ',400),2000-length(tail));
    if right(prefix,1) <> ' ' then
      while right(prefix,1) <> ' ' loop
        prefix := left(prefix,length(prefix)-1);
      end loop;
      -- Fill removed characters while keeping the boundary at whitespace before the tail.
      prefix := prefix || repeat(' ',2000-length(tail)-length(prefix));
    end if;
    -- Cut exactly after the fragment, before whitespace.
    actual := vessels.mask_contact_text(prefix || tail || ' continuation and more',2000);
    if actual is distinct from rtrim(prefix) then
      raise exception 'FAIL raw boundary fragment %, got %',tail,right(actual,80);
    end if;
    -- Cut in the middle of the following word.
    actual := vessels.mask_contact_text(prefix || tail || 'XYZ continuation',2000);
    -- A lone word such as "john" is fine; no contact fragment may remain.
    if actual is null or left(actual, length(rtrim(prefix))) <> rtrim(prefix)
       or substr(actual, length(rtrim(prefix)) + 1) ~* '(^|[^[:alnum:]])(at|dot|example|com)([^[:alnum:]]|$)|[@+0-9().,-]' then
      raise exception 'FAIL raw boundary partial word %, got %',tail,right(actual,80);
    end if;
  end loop;

  if vessels.mask_contact_text('John at Alpha.Marine',2000) is distinct from 'John at Alpha.Marine'
     or vessels.mask_contact_text(repeat('a',500),500) is distinct from repeat('a',500)
     or vessels.mask_contact_text('Part 555-123-4567') is distinct from 'Part 555-123-4567'
     or vessels.mask_contact_text('PO 555-123-4567') is distinct from 'PO 555-123-4567' then
    raise exception 'FAIL unchanged text or accepted identifier exception';
  end if;
  raise notice 'PASS partial contact fragments removed at the 2000-character raw cut';

  actual := vessels.mask_contact_text(repeat('a',600));
  if actual is distinct from repeat('a',499) || '…' then
    raise exception 'FAIL unbroken contact hard cut: %',right(actual,20);
  end if;
  actual := vessels.mask_contact_text(repeat('a',496) || ';5551234567;' || repeat('b',20));
  if actual is distinct from repeat('a',496) || ';…' then
    raise exception 'FAIL hard cut split a masking token: %',right(actual,30);
  end if;
  actual := vessels.mask_contact_text('5551234567;' || repeat('b',600));
  if actual is distinct from '[phone];' || repeat('b',491) || '…' then
    raise exception 'FAIL unbroken phone contact: %',left(actual,30);
  end if;
  actual := vessels.mask_contact_text('zz@example.test;' || repeat('b',600));
  if actual is distinct from '[email];' || repeat('b',491) || '…' then
    raise exception 'FAIL unbroken email contact: %',left(actual,30);
  end if;
  actual := vessels.mask_contact_text(repeat('b',501) || ' later');
  if length(actual) <> 500 or right(actual,1) <> '…' then
    raise exception 'FAIL first word longer than limit';
  end if;
  raise notice 'PASS unbroken contacts are masked and hard cut with an ellipsis';

  t0 := clock_timestamp();
  perform vessels.mask_contact_text(repeat('1;',1000),2000);
  perform vessels.mask_contact_text(repeat('1 2 ',500),2000);
  ms := extract(epoch from clock_timestamp()-t0)*1000;
  if ms >= 1000 then raise exception 'FAIL numeric masking too slow: % ms',ms; end if;
  raise notice 'PASS numeric-heavy masking finished in % ms',round(ms,2);
end $$;


\i schema/archive/ves8b_mapping_masking_rollback.sql

do $$
declare b record;
begin
  select * into b from zz_v8_before;
  if to_regprocedure('vessels.valid_sharepoint_library_map(jsonb)') is not null
     or b.mask is distinct from (select md5(prosrc) from pg_proc where oid='vessels.mask_contact_text(text,integer)'::regprocedure)
     or b.mask_acl is distinct from (select proacl::text from pg_proc where oid='vessels.mask_contact_text(text,integer)'::regprocedure)
     or b.detail is distinct from (select md5(prosrc) from pg_proc where oid='public.vessel_detail(uuid)'::regprocedure)
     or b.search is distinct from (select md5(prosrc) from pg_proc where oid='public.vessel_search(text,integer)'::regprocedure)
     or b.setting is distinct from (select to_jsonb(s) from vessels.app_setting s where id)
     or b.constraints is distinct from (select string_agg(conname || ':' || pg_get_constraintdef(oid), ',' order by conname)
          from pg_constraint where conrelid='vessels.app_setting'::regclass) then
    raise exception 'FAIL rollback did not restore V8 state';
  end if;
  raise notice 'PASS V8b rollback restored V8 functions, permissions, constraints, and saved settings';
end $$;

-- An invalid existing value must stop the migration without changing anything.
update vessels.app_setting set sharepoint_library_map='[{"prefix":"ZZ invalid"}]'::jsonb where id;
\set ON_ERROR_STOP off
\i schema/ves8b_mapping_masking.sql
\set ON_ERROR_STOP on
rollback;

do $$
begin
  if to_regprocedure('vessels.valid_sharepoint_library_map(jsonb)') is not null
     or (select mask from zz_v8_before) is distinct from
        (select md5(prosrc) from pg_proc where oid='vessels.mask_contact_text(text,integer)'::regprocedure)
     or (select sharepoint_library_map from vessels.app_setting where id) is distinct from '[{"prefix":"ZZ invalid"}]'::jsonb then
    raise exception 'FAIL migration over invalid existing mapping was not atomic';
  end if;
  raise notice 'PASS migration rejects invalid existing data atomically';
end $$;

do $$
declare b jsonb;
begin
 select setting into b from zz_v8_before;
 update vessels.app_setting
 set sharepoint_base_url=b->>'sharepoint_base_url',
     sharepoint_library_map=b->'sharepoint_library_map',
     updated_at=(b->>'updated_at')::timestamptz
 where id;
end $$;

\i schema/ves8b_mapping_masking.sql

update vessels.app_setting
set sharepoint_base_url=null, sharepoint_library_map=null, updated_at=now()
where id;
drop table zz_v8_before;
\echo VES8b tests finished
