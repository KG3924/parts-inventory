-- PO4 PO-number tests. Throwaway Postgres only. No live Supabase.
--
-- Load order: the same order listed at the top of schema/tests/sv1_save_quote.test.sql
-- (its stubs first, then through schema/sv1_save_quote.sql), then
-- schema/po4_po_numbers.sql twice (re-run must be safe), then this file.
--
-- This file runs inside begin; ... rollback; so nothing it writes is kept.
-- The counter-not-reset check re-applies the statements from
-- schema/po4_po_numbers.sql without that file's begin/commit, because a
-- commit here would end the throwaway transaction. The harness still runs
-- the file itself twice before this test.

begin;

create temp table po4_qi_before as
  select counter, last_value
  from public.shop_counters
  where counter in ('Q-L', 'I-L', 'Q-S', 'I-S');

do $$
declare
  v_uid uuid := '11111111-1111-4111-8111-111111111111';
  v_num text;
  v_value integer;
  v_msg text;
begin
  if to_regprocedure('public.shop_take_po_number()') is null then
    raise exception 'FAIL shop_take_po_number is missing';
  end if;

  perform pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);

  v_num := public.shop_take_po_number();
  if v_num is distinct from 'P-S00001' then
    raise exception 'FAIL first number: %', v_num;
  end if;
  select last_value into v_value from public.shop_counters where counter = 'P-S';
  if v_value is distinct from 1 then
    raise exception 'FAIL P-S row was not created at 1: %', v_value;
  end if;
  raise notice 'PASS first number P-S00001';

  v_num := public.shop_take_po_number();
  if v_num is distinct from 'P-S00002' then
    raise exception 'FAIL second number: %', v_num;
  end if;
  raise notice 'PASS second number P-S00002';

  perform pg_catalog.set_config('request.jwt.claim.sub', '', true);
  begin
    perform public.shop_take_po_number();
    raise exception 'FAIL signed-out call was allowed';
  exception when others then
    v_msg := sqlerrm;
    if v_msg is distinct from 'Sign in required' then
      raise exception 'FAIL sign-in sentence: %', v_msg;
    end if;
  end;
  select last_value into v_value from public.shop_counters where counter = 'P-S';
  if v_value is distinct from 2 then
    raise exception 'FAIL signed-out call moved the counter to %', v_value;
  end if;
  raise notice 'PASS signed-out call refused and the counter stayed';

  perform pg_catalog.set_config('request.jwt.claim.sub', v_uid::text, true);

  if pg_catalog.has_function_privilege('anon', 'public.shop_take_po_number()', 'execute') then
    raise exception 'FAIL anon can execute shop_take_po_number';
  end if;
  if not pg_catalog.has_function_privilege('authenticated', 'public.shop_take_po_number()', 'execute') then
    raise exception 'FAIL authenticated cannot execute shop_take_po_number';
  end if;
  if pg_catalog.has_function_privilege('authenticated', 'public.shop_take_number(text)', 'execute') then
    raise exception 'FAIL authenticated can execute shop_take_number';
  end if;
  raise notice 'PASS privileges';

  begin
    insert into public.shop_counters (counter) values ('x-s');
    raise exception 'FAIL lowercase counter was accepted';
  exception
    when check_violation then
      null;
  end;
  begin
    insert into public.shop_counters (counter) values ('1ABC');
    raise exception 'FAIL 1ABC was accepted';
  exception
    when check_violation then
      null;
  end;
  begin
    insert into public.shop_counters (counter) values ('ABCDEFGHIJKLM');
    raise exception 'FAIL 13-character counter was accepted';
  exception
    when check_violation then
      null;
  end;
  raise notice 'PASS check refuses lowercase, a leading digit, and 13 characters';
end $$;

savepoint po4_gap;

do $$
declare v_num text;
begin
  v_num := public.shop_take_po_number();
  if v_num is distinct from 'P-S00003' then
    raise exception 'FAIL number inside savepoint: %', v_num;
  end if;
end $$;

rollback to savepoint po4_gap;

do $$
declare v_num text;
begin
  v_num := public.shop_take_po_number();
  if v_num is distinct from 'P-S00003' then
    raise exception 'FAIL rolled-back take did not come back: %', v_num;
  end if;
  raise notice 'PASS rolled-back take returned the same number';
end $$;

-- Move the counter on, then re-apply the PO4 statements. The value must stay.
update public.shop_counters set last_value = 9 where counter = 'P-S';

do $$
declare c record;
begin
  for c in
    select conname from pg_catalog.pg_constraint
    where conrelid = 'public.shop_counters'::regclass
      and contype = 'c'
      and pg_catalog.pg_get_constraintdef(oid) like '%''Q-L''%'
  loop
    execute pg_catalog.format('alter table public.shop_counters drop constraint %I', c.conname);
  end loop;
end $$;
alter table public.shop_counters drop constraint if exists shop_counters_counter_known;
alter table public.shop_counters add constraint shop_counters_counter_known
  check (
    counter in ('Q-L', 'I-L', 'Q-S', 'I-S')
    or counter ~ '^[A-Z][A-Z0-9-]{1,11}$'
  );

create or replace function public.shop_take_po_number()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_po_prefix constant text := 'P-S';
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;
  insert into public.shop_counters (counter) values (v_po_prefix) on conflict (counter) do nothing;
  return public.shop_take_number(v_po_prefix);
end;
$$;
revoke all on function public.shop_take_po_number() from public, anon;
grant execute on function public.shop_take_po_number() to authenticated;

do $$
declare v_value integer;
begin
  select last_value into v_value from public.shop_counters where counter = 'P-S';
  if v_value is distinct from 9 then
    raise exception 'FAIL re-run reset the counter to %', v_value;
  end if;
  raise notice 'PASS re-applied PO4 SQL and P-S stayed at 9';
end $$;

-- A different prefix, in this test database only. rollback undoes it.
create or replace function public.shop_take_po_number()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_po_prefix constant text := 'PO';
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;
  insert into public.shop_counters (counter) values (v_po_prefix) on conflict (counter) do nothing;
  return public.shop_take_number(v_po_prefix);
end;
$$;

do $$
declare
  v_num text;
  v_value integer;
begin
  v_num := public.shop_take_po_number();
  if v_num is distinct from 'PO00001' then
    raise exception 'FAIL prefix PO returned %', v_num;
  end if;
  select last_value into v_value from public.shop_counters where counter = 'PO';
  if v_value is distinct from 1 then
    raise exception 'FAIL PO row was not created: %', v_value;
  end if;
  if (select count(*) from public.shop_counters c
      join po4_qi_before b on b.counter = c.counter and c.last_value is not distinct from b.last_value
     ) is distinct from 4 then
    raise exception 'FAIL a quote or invoice counter changed';
  end if;
  raise notice 'PASS prefix PO00001 and Q/I counters unchanged';
end $$;

rollback;
