-- =============================================================================
-- PO7 — Stock PO lines can hold a vendor part #.
-- Run once in the Supabase SQL editor after this build is on Pages and every
-- phone has hard-refreshed. Safe to re-run. Does not change saved PO prices,
-- quote documents, labels, or stock.
--
-- Drops the old rule that vendor part # was only for one-off lines.
-- shop_save_po still requires sign-in. anon stays revoked.
-- =============================================================================

begin;

alter table public.purchase_order_lines drop constraint if exists purchase_order_lines_vendor_only_one_off;
alter table public.purchase_order_lines drop constraint if exists purchase_order_lines_vendor_len;
alter table public.purchase_order_lines add constraint purchase_order_lines_vendor_len
  check (vendor_part_number is null or char_length(vendor_part_number) <= 60);

create or replace function public.shop_save_po(p_po_id uuid, p_company text, p_po jsonb, p_lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_po_prefix constant text := 'P-';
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

notify pgrst, 'reload schema';
commit;

-- Read-only check: the old one-off-only rule is gone, and anon still cannot run shop_save_po.
select conname
from pg_constraint
where conrelid = 'public.purchase_order_lines'::regclass
  and conname in ('purchase_order_lines_vendor_only_one_off', 'purchase_order_lines_vendor_len')
order by conname;
select has_function_privilege('anon', 'public.shop_save_po(uuid, text, jsonb, jsonb)', 'execute') as anon_can_save_po;
select has_function_privilege('authenticated', 'public.shop_save_po(uuid, text, jsonb, jsonb)', 'execute') as staff_can_save_po;
