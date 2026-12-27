
-- =============================================================================
-- PO4 + PO5 — Saved purchase orders (PR #56). This one file is the only SQL
-- step. Counters P-L and P-S, PO numbers taken at the first Save, open/closed
-- status, and PO links to one quote and one invoice.
--
-- DO NOT RUN until this build is on Pages and every phone has
-- hard-refreshed. Order: merge, wait for Pages green, hard-refresh phones
-- once, run this file once in the Supabase SQL editor, then run the checks.
-- Safe to re-run: it never resets a counter and never touches a saved PO.
-- Until it is run, Save PO and Print PO say "Saving POs needs the PO5 SQL
-- step. Nothing was saved or printed."
--
-- Adds two tables (purchase_orders, purchase_order_lines), one lock trigger,
-- two functions (shop_save_po, shop_set_po_status), the P-L and P-S counter
-- rows, and the exact six-counter CHECK. There is no function that takes a PO
-- number on its own: a PO number comes only from the first shop_save_po call.
-- Does not change any quote, invoice, stock, or cost-layer table or function.
-- Never writes stock.
-- schema/co1_cutover_reset.sql must never run once a real PO has gone out:
-- it deletes every saved PO and sets every counter, including P-L and P-S, back to 0.
-- =============================================================================

begin;

-- 1. Counters: exactly the six known counters. Finds the old CHECK by what it says,
--    so it works on the co1 inline check and on a re-run. Quote and invoice counters are not touched.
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
  check (counter in ('Q-L', 'I-L', 'Q-S', 'I-S', 'P-L', 'P-S'));
insert into public.shop_counters (counter) values ('P-L'), ('P-S')
  on conflict (counter) do nothing;
-- No other PO number path: drop PO4's print-time number function if a test database ever ran PO4.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'shop\_take\_po%'
  loop
    execute pg_catalog.format('drop function %s', f.sig);
  end loop;
end $$;

-- 2. Tables.
create table if not exists public.purchase_orders (
  id uuid primary key default gen_random_uuid(),
  company text not null check (company in ('L', 'S')),
  number text not null unique,
  status text not null default 'open' check (status in ('open', 'closed')),
  po_date date not null,
  recipient text not null default '',
  attn text not null default '',
  ship_to text not null default '',
  project text not null default '',
  invoice_to text not null default '',
  customer_po text not null default '',
  delivery_time text not null default '',
  thanks_name text not null default '',
  notes text not null default '',
  quote_id uuid references public.quotes(id) on delete set null,
  invoice_id uuid references public.invoices(id) on delete set null,
  created_by uuid,
  updated_by uuid,
  closed_at timestamptz,
  closed_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint purchase_orders_number_matches_company
    check (number ~ ('^P-' || company || '[0-9]{5}$')),
  constraint purchase_orders_closed_stamp
    check ((status = 'closed') = (closed_at is not null))
);
create index if not exists purchase_orders_quote_id_idx on public.purchase_orders (quote_id);
create index if not exists purchase_orders_invoice_id_idx on public.purchase_orders (invoice_id);
create index if not exists purchase_orders_po_date_idx on public.purchase_orders (po_date);

create table if not exists public.purchase_order_lines (
  id uuid primary key default gen_random_uuid(),
  purchase_order_id uuid not null references public.purchase_orders(id) on delete cascade,
  line_no integer not null check (line_no >= 1),
  inventory_id uuid references public.inventory(id) on delete set null,
  part_number text,
  name text not null check (pg_catalog.btrim(name) <> ''),
  qty integer not null check (qty > 0),
  unit_price numeric(12,2) not null check (unit_price >= 0),
  vendor_part_number text,
  constraint purchase_order_lines_line_no_unique unique (purchase_order_id, line_no),
  constraint purchase_order_lines_vendor_len
    check (vendor_part_number is null or char_length(vendor_part_number) <= 60)
);
create index if not exists purchase_order_lines_inventory_id_idx on public.purchase_order_lines (inventory_id);
alter table public.purchase_order_lines drop constraint if exists purchase_order_lines_vendor_only_one_off;
alter table public.purchase_order_lines drop constraint if exists purchase_order_lines_vendor_len;
alter table public.purchase_order_lines add constraint purchase_order_lines_vendor_len
  check (vendor_part_number is null or char_length(vendor_part_number) <= 60);

-- 3. Read for signed-in users only. All writes go through the two RPCs below.
--    Supabase grants new tables to anon and authenticated by default; take that back.
alter table public.purchase_orders enable row level security;
alter table public.purchase_order_lines enable row level security;
revoke all on table public.purchase_orders, public.purchase_order_lines from public, anon, authenticated;
grant select on table public.purchase_orders, public.purchase_order_lines to authenticated;
drop policy if exists purchase_orders_read on public.purchase_orders;
create policy purchase_orders_read on public.purchase_orders
  for select to authenticated using (true);
drop policy if exists purchase_order_lines_read on public.purchase_order_lines;
create policy purchase_order_lines_read on public.purchase_order_lines
  for select to authenticated using (true);

-- 4. A saved PO keeps its id, number and company, and is never deleted.
create or replace function public.purchase_orders_po5_lock()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Purchase orders are never deleted. Close it instead.';
  end if;
  if new.id is distinct from old.id
     or new.number is distinct from old.number
     or new.company is distinct from old.company then
    raise exception 'A saved PO keeps its number and company.';
  end if;
  return new;
end;
$$;
revoke all on function public.purchase_orders_po5_lock() from public, anon, authenticated;
drop trigger if exists purchase_orders_po5_lock on public.purchase_orders;
create trigger purchase_orders_po5_lock before update or delete on public.purchase_orders
  for each row execute function public.purchase_orders_po5_lock();

-- 5. Save a PO in one call. The client makes the PO id once (crypto.randomUUID)
--    and sends the same id on every Save, so a double tap or a retry can never
--    take a second number. Number is taken only when that id is not saved yet.
create or replace function public.shop_save_po(p_po_id uuid, p_company text, p_po jsonb, p_lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_po_prefix constant text := 'P-';   -- PO counter = 'P-' || company. The one place.
  v_uid uuid := auth.uid();
  v_old public.purchase_orders%rowtype;
  v_new boolean;
  v_company text;
  v_number text;
  v_status text;
  v_date date;
  v_quote_id uuid;
  v_invoice_id uuid;
  v_q_number text;
  v_q_status text;
  v_i_number text;
  v_i_status text;
  v_i_quote uuid;
  r record;
  v_part text;
  v_vendor text;
begin
  if v_uid is null then
    raise exception 'Sign in required';
  end if;
  if p_po_id is null then
    raise exception 'This PO has no id. Hard refresh the app.';
  end if;
  if p_po is null or pg_catalog.jsonb_typeof(p_po) <> 'object' then
    raise exception 'This PO is missing its details. It was not saved.';
  end if;
  if p_lines is null
     or pg_catalog.jsonb_typeof(p_lines) <> 'array'
     or pg_catalog.jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one line before saving';
  end if;

  begin
    v_date := nullif(pg_catalog.btrim(p_po->>'po_date'), '')::date;
    v_quote_id := nullif(pg_catalog.btrim(p_po->>'quote_id'), '')::uuid;
    v_invoice_id := nullif(pg_catalog.btrim(p_po->>'invoice_id'), '')::uuid;
  exception when others then
    raise exception 'This PO has a bad date or link. Hard refresh the app.';
  end;
  if v_date is null then
    raise exception 'Pick a PO date';
  end if;

  -- Same id, one at a time.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('inmar-po:' || p_po_id::text));
  select * into v_old from public.purchase_orders po where po.id = p_po_id for update;
  v_new := not found;

  if v_new then
    if p_company is null or p_company not in ('L', 'S') then
      raise exception 'Pick In-Mar Solutions or In-Mar Systems';
    end if;
    v_company := p_company;
  else
    if p_company is not null and p_company is distinct from v_old.company then
      raise exception 'A saved PO keeps its company.';
    end if;
    if v_old.status = 'closed' then
      raise exception '% is closed. Reopen it to change it.', v_old.number;
    end if;
    v_company := v_old.company;
  end if;

  -- Links. A new or changed link must point at a live document picked from the list.
  -- A link that was already saved stays, even if that quote was cancelled or that
  -- invoice was voided since.
  if v_quote_id is not null and (v_new or v_quote_id is distinct from v_old.quote_id) then
    select q.number, q.status into v_q_number, v_q_status from public.quotes q where q.id = v_quote_id;
    if not found then
      raise exception 'That quote is missing. Pick it again from the list.';
    end if;
    if v_q_status = 'void' then
      raise exception '% is cancelled. Pick another quote.', coalesce(v_q_number, 'That quote');
    end if;
  end if;
  if v_invoice_id is not null and (v_new or v_invoice_id is distinct from v_old.invoice_id) then
    select i.number, i.status into v_i_number, v_i_status from public.invoices i where i.id = v_invoice_id;
    if not found then
      raise exception 'That invoice is missing. Pick it again from the list.';
    end if;
    if v_i_status = 'void' then
      raise exception '% is void. Pick another invoice.', coalesce(v_i_number, 'That invoice');
    end if;
    if v_i_status is distinct from 'approved' or v_i_number is null then
      raise exception 'Only an approved invoice can be linked.';
    end if;
  end if;
  if v_quote_id is not null and v_invoice_id is not null
     and (v_new or v_quote_id is distinct from v_old.quote_id or v_invoice_id is distinct from v_old.invoice_id) then
    select i.number, i.quote_id into v_i_number, v_i_quote from public.invoices i where i.id = v_invoice_id;
    if v_i_quote is not null and v_i_quote is distinct from v_quote_id then
      raise exception '% is from a different quote. Link its own quote, or unlink the quote.', coalesce(v_i_number, 'That invoice');
    end if;
  end if;

  -- Lines: checked before anything is written. Array order is line order.
  for r in
    select l.ord::integer as n, l.inventory_id, l.part_number, l.name, l.qty, l.unit_price, l.vendor_part_number
    from rows from (pg_catalog.jsonb_to_recordset(p_lines)
      as (inventory_id uuid, part_number text, name text, qty numeric, unit_price numeric, vendor_part_number text))
      with ordinality as l(inventory_id, part_number, name, qty, unit_price, vendor_part_number, ord)
  loop
    v_part := nullif(pg_catalog.btrim(r.part_number), '');
    v_vendor := nullif(pg_catalog.btrim(r.vendor_part_number), '');
    if coalesce(pg_catalog.btrim(r.name), '') = '' then
      raise exception 'Line %: add a description.', r.n;
    end if;
    if r.qty is null or r.qty <= 0 or r.qty <> pg_catalog.trunc(r.qty) then
      raise exception 'Line %: quantity must be a whole number above 0.', r.n;
    end if;
    if r.unit_price is null then
      raise exception 'Line %: add a price.', r.n;
    end if;
    if r.unit_price = 'NaN'::numeric or r.unit_price < 0 or r.unit_price <> pg_catalog.round(r.unit_price, 2) then
      raise exception 'Line %: price must be 0 or more, in dollars and cents.', r.n;
    end if;
    if r.inventory_id is not null and v_part is null then
      raise exception 'Line %: this stock line lost its part number. Pick the part again.', r.n;
    end if;
    if r.inventory_id is not null
       and not exists (select 1 from public.inventory i where i.id = r.inventory_id) then
      raise exception 'Line %: that part is no longer on the shelf list. The PO was not saved.', r.n;
    end if;
    if v_vendor is not null and pg_catalog.char_length(v_vendor) > 60 then
      raise exception 'Line %: vendor part # must be 60 characters or fewer.', r.n;
    end if;
  end loop;

  -- Header.
  if v_new then
    v_number := public.shop_take_number(v_po_prefix || v_company);
    insert into public.purchase_orders (
      id, company, number, status, po_date, recipient, attn, ship_to, project, invoice_to,
      customer_po, delivery_time, thanks_name, notes, quote_id, invoice_id, created_by, updated_by)
    values (
      p_po_id, v_company, v_number, 'open', v_date,
      coalesce(p_po->>'recipient', ''), coalesce(p_po->>'attn', ''), coalesce(p_po->>'ship_to', ''),
      coalesce(p_po->>'project', ''), coalesce(p_po->>'invoice_to', ''), coalesce(p_po->>'customer_po', ''),
      coalesce(p_po->>'delivery_time', ''), coalesce(p_po->>'thanks_name', ''), coalesce(p_po->>'notes', ''),
      v_quote_id, v_invoice_id, v_uid, v_uid);
    v_status := 'open';
  else
    update public.purchase_orders set
      po_date = v_date,
      recipient = coalesce(p_po->>'recipient', ''),
      attn = coalesce(p_po->>'attn', ''),
      ship_to = coalesce(p_po->>'ship_to', ''),
      project = coalesce(p_po->>'project', ''),
      invoice_to = coalesce(p_po->>'invoice_to', ''),
      customer_po = coalesce(p_po->>'customer_po', ''),
      delivery_time = coalesce(p_po->>'delivery_time', ''),
      thanks_name = coalesce(p_po->>'thanks_name', ''),
      notes = coalesce(p_po->>'notes', ''),
      quote_id = v_quote_id,
      invoice_id = v_invoice_id,
      updated_by = v_uid,
      updated_at = now()
    where id = p_po_id;
    v_number := v_old.number;
    v_status := v_old.status;
  end if;

  -- Lines: replace in one go.
  delete from public.purchase_order_lines where purchase_order_id = p_po_id;
  insert into public.purchase_order_lines (
    purchase_order_id, line_no, inventory_id, part_number, name, qty, unit_price, vendor_part_number)
  select p_po_id, l.ord::integer, l.inventory_id, nullif(pg_catalog.btrim(l.part_number), ''),
         pg_catalog.btrim(l.name), l.qty::integer, l.unit_price,
         nullif(pg_catalog.btrim(l.vendor_part_number), '')
  from rows from (pg_catalog.jsonb_to_recordset(p_lines)
    as (inventory_id uuid, part_number text, name text, qty numeric, unit_price numeric, vendor_part_number text))
    with ordinality as l(inventory_id, part_number, name, qty, unit_price, vendor_part_number, ord);

  return pg_catalog.jsonb_build_object(
    'id', p_po_id, 'number', v_number, 'company', v_company, 'status', v_status, 'created', v_new);
end;
$$;
revoke all on function public.shop_save_po(uuid, text, jsonb, jsonb) from public, anon;
grant execute on function public.shop_save_po(uuid, text, jsonb, jsonb) to authenticated;

-- 6. Close and reopen. Same status twice is a no-op, not an error.
create or replace function public.shop_set_po_status(p_po_id uuid, p_status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_old public.purchase_orders%rowtype;
begin
  if v_uid is null then
    raise exception 'Sign in required';
  end if;
  if p_status is null or p_status not in ('open', 'closed') then
    raise exception 'A PO is either open or closed.';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('inmar-po:' || p_po_id::text));
  select * into v_old from public.purchase_orders po where po.id = p_po_id for update;
  if not found then
    raise exception 'This PO is missing.';
  end if;
  if v_old.status <> p_status then
    update public.purchase_orders set
      status = p_status,
      closed_at = case when p_status = 'closed' then now() else null end,
      closed_by = case when p_status = 'closed' then v_uid else null end,
      updated_by = v_uid,
      updated_at = now()
    where id = p_po_id;
  end if;
  return pg_catalog.jsonb_build_object('id', p_po_id, 'number', v_old.number, 'status', p_status);
end;
$$;
revoke all on function public.shop_set_po_status(uuid, text) from public, anon;
grant execute on function public.shop_set_po_status(uuid, text) to authenticated;

notify pgrst, 'reload schema';
commit;
