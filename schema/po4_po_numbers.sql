-- =============================================================================
-- PO4 — Take the next purchase-order number.
--
-- DO NOT RUN until this build is on Pages and every phone has
-- hard-refreshed. Order: merge, wait for Pages green, hard-refresh phones,
-- run this SQL once in the Supabase SQL editor, then run the checks.
-- Safe to re-run. Until it is run, Print PO shows
-- "PO numbers need the PO SQL step. Nothing was printed."
--
-- The merge does not apply this SQL.
-- Adds one function and widens one CHECK. The PO counter row is created
-- the first time the function runs. No new table, no new column, and no
-- change to any quote, invoice, or stock function.
-- The only PO prefix is v_po_prefix inside shop_take_po_number.
-- schema/co1_cutover_reset.sql is unchanged. Do not run that reset once a
-- real PO has gone out: it sets every counter, including this one, back to 0.
-- =============================================================================

begin;

-- 1. Widen the counter table's CHECK so it can hold a PO counter, without naming the PO prefix.
--    Quote and invoice counters stay exactly as they were. Find the old check by what it says.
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

-- 2. One call that takes the next PO number. The PO screen is In-Mar Systems only.
--    PO PREFIX: the one constant below. To change the PO number format, edit only this value.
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
  -- Make the counter row if it is missing. Never resets a counter that exists.
  insert into public.shop_counters (counter) values (v_po_prefix) on conflict (counter) do nothing;
  return public.shop_take_number(v_po_prefix);
end;
$$;
revoke all on function public.shop_take_po_number() from public, anon;
grant execute on function public.shop_take_po_number() to authenticated;

notify pgrst, 'reload schema';
commit;
