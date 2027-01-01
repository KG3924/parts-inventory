-- SEC3: staff checks on the 8 authenticated-callable SECURITY DEFINER shop RPCs,
-- and staff-only policies on the private part-photos storage bucket.
-- Additive. Safe to run more than once. Run only after schema/sec2_staff_gate.sql
-- (this file uses public.is_staff()).
--
-- 1. Each of these functions is SECURITY DEFINER and executable by authenticated,
--    and checked only that someone is signed in (shop_next_doc_number checked
--    nothing). A signed-in account that is not staff could call them. Each body
--    below is the current definition, unchanged, plus one staff check:
--      shop_approve_invoice, shop_make_quote_from_web_request,
--      shop_next_doc_number, shop_save_new_quote, shop_save_po,
--      shop_save_quote, shop_set_po_status, shop_commit_qty.
--    The check sits right after the existing "Sign in required" check, so an
--    unsigned caller still gets "Sign in required". shop_next_doc_number had no
--    sign-in check, so its check is the first statement.
--    Inside a SECURITY DEFINER function auth.uid() still reads the caller's JWT.
--    public.is_staff() is SECURITY INVOKER, so it runs as the function owner and
--    reads public.profiles without RLS. No service_role or Edge Function path
--    calls these 8 (EXECUTE is granted to authenticated only), so no bypass is
--    added for service_role.
--    CREATE OR REPLACE keeps each function's owner, grants, SECURITY DEFINER and
--    search_path.
--
-- 2. storage.objects policies for bucket part-photos (from web1_show_on_website.sql)
--    now also require (select public.is_staff()). The bucket stays private and
--    has no anon policy. The public catalog view public.storefront_parts exposes
--    only the photo_on_website flag, never a photo file or URL, so anon photo
--    access is unchanged (none before, none after).
--
-- Rollback: schema/sec3_staff_rpcs_storage_rollback.sql
-- Rollback order: first sec3 (#104), then sec2 (#102, schema/sec2_staff_gate_rollback.sql).
-- After-check: schema/sec3_staff_rpcs_storage_after_check.sql

begin;

CREATE OR REPLACE FUNCTION public.shop_approve_invoice(p_invoice_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_inv public.invoices;
  v_res jsonb;
  v_ship text;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can approve an invoice.';
  end if;
  select * into v_inv from public.invoices where id = p_invoice_id for update;
  -- VD1
  if found and v_inv.status = 'void' then
    raise exception '% is void. It can''t be approved again. Start a new invoice from the quote.',
      coalesce(nullif(btrim(v_inv.number), ''), 'This invoice');
  end if;
  if found and coalesce(v_inv.status, '') <> 'approved' and v_inv.approved_at is null then
    if v_inv.company is null then
      raise exception 'This invoice has no company. Start a new quote for In-Mar Solutions or In-Mar Systems. This invoice stayed a draft.';
    end if;
    if v_inv.number is null then
      perform pg_catalog.set_config('inmar.co1_number', 'on', true);
      update public.invoices set number = public.shop_take_number('I-' || v_inv.company) where id = p_invoice_id;
      perform pg_catalog.set_config('inmar.co1_number', 'off', true);
    end if;
  end if;
  -- VD1: name the invoice so the layer trigger records which layers Approve uses.
  perform pg_catalog.set_config('inmar.take_invoice', p_invoice_id::text, true);
  v_res := public.shop_approve_invoice_r1(p_invoice_id);
  perform pg_catalog.set_config('inmar.take_invoice', '', true);
  -- VD1: one marker row per freshly approved invoice (layer_id empty, qty 0).
  if coalesce(v_res ->> 'already_approved', 'false') = 'false' then
    insert into public.invoice_stock_takes (invoice_id, layer_id, inventory_id, qty)
    values (p_invoice_id, null, null, 0);
  end if;

  -- CL2: write invoice ship-to over the customer's one saved ship-to, only on a
  -- successful first Approve, only when the box was checked and ship-to has text.
  -- A failed Approve never reaches here (r1 raises). A second Approve does not write again.
  v_res := v_res || jsonb_build_object('ship_to_updated', false, 'customer_in_qb', false);
  if coalesce(v_res ->> 'ok', 'false') = 'true'
     and coalesce(v_res ->> 'already_approved', 'false') = 'false' then
    select * into v_inv from public.invoices where id = p_invoice_id;
    v_ship := pg_catalog.btrim(coalesce(v_inv.ship_to, ''));
    if coalesce(v_inv.save_ship_to, false)
       and v_inv.customer_id is not null
       and v_ship <> '' then
      update public.customers
         set ship_to_address = v_ship
       where id = v_inv.customer_id;
      if not found then
        raise exception 'That customer was not found. This invoice stayed a draft.';
      end if;
      v_res := v_res || jsonb_build_object(
        'ship_to_updated', true,
        'customer_in_qb', exists (
          select 1 from public.customers c
          where c.id = v_inv.customer_id
            and case
              when v_inv.company = 'S' then c.qb_status_systems
              else c.qb_status
            end = 'in_qb'
        )
      );
    end if;
  end if;

  return v_res;
end;
$function$;

CREATE OR REPLACE FUNCTION public.shop_make_quote_from_web_request(p_request_id uuid, p_company text, p_quote jsonb, p_lines jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_req public.web_quote_requests%rowtype;
  v_saved jsonb;
  v_quote_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can make a quote from a website request.';
  end if;
  if p_request_id is null then
    raise exception 'Missing website request id';
  end if;

  select * into v_req
  from public.web_quote_requests
  where id = p_request_id
  for update;
  if not found then
    raise exception 'This website request is missing.';
  end if;
  if v_req.quote_id is not null then
    raise exception 'A draft quote is already linked to this request.';
  end if;
  -- quote_id is cleared if the linked quote is deleted, but the marker and the
  -- 'quoted' status stay, so a deleted quote cannot lead to a second draft.
  if v_req.draft_quote_created_at is not null or v_req.status = 'quoted' then
    raise exception 'A draft quote was already made for this request.';
  end if;

  v_saved := public.shop_save_new_quote(p_company, p_quote, p_lines);
  v_quote_id := nullif(v_saved->>'id', '')::uuid;
  if v_quote_id is null then
    raise exception 'Draft quote did not return an id.';
  end if;

  update public.web_quote_requests
  set quote_id = v_quote_id,
      status = 'quoted',
      draft_quote_created_at = now(),
      updated_at = now()
  where id = p_request_id;

  return v_saved;
end;
$function$;

CREATE OR REPLACE FUNCTION public.shop_next_doc_number(doc_type text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can get the next document number.';
  end if;
  if lower(btrim($1)) in ('quote', 'invoice') then
    raise exception 'Quote and invoice numbers now come only from Save and Approve. Hard refresh the app.';
  end if;
  return public.shop_next_doc_number_a1($1);
end;
$function$;

CREATE OR REPLACE FUNCTION public.shop_save_new_quote(p_company text, p_quote jsonb, p_lines jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_q public.quotes;
  v_status text := coalesce(nullif(pg_catalog.btrim(p_quote ->> 'status'), ''), 'draft');
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can save a new quote.';
  end if;
  if p_company is null or p_company not in ('L', 'S') then
    raise exception 'Pick In-Mar Solutions or In-Mar Systems first. The quote was not saved.';
  end if;
  if p_lines is null or pg_catalog.jsonb_typeof(p_lines) <> 'array' or pg_catalog.jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one line before saving';
  end if;
  if exists (select 1 from pg_catalog.jsonb_populate_recordset(null::public.quote_lines, p_lines) l
             where l.inventory_id is not null
               and not exists (select 1 from public.inventory i where i.id = l.inventory_id)) then
    raise exception 'A line points at a part that is no longer on the shelf list. The quote was not saved and no number was used.';
  end if;
  v_q := pg_catalog.jsonb_populate_record(null::public.quotes, p_quote);
  v_q.id := gen_random_uuid();
  v_q.company := p_company;
  v_q.number := public.shop_take_number('Q-' || p_company);
  v_q.status := case when v_status = 'void' then 'draft' else v_status end;
  v_q.created_at := now();
  v_q.updated_at := now();
  perform pg_catalog.set_config('inmar.co1_number', 'on', true);
  insert into public.quotes select v_q.*;
  perform pg_catalog.set_config('inmar.co1_number', 'off', true);
  insert into public.quote_lines (quote_id, line_no, inventory_id, part_number, name, qty, unit_price)
    select v_q.id, coalesce(l.line_no, 1), l.inventory_id, l.part_number, coalesce(l.name, 'Item'),
           coalesce(l.qty, 1), coalesce(l.unit_price, 0)
    from pg_catalog.jsonb_populate_recordset(null::public.quote_lines, p_lines) l;
  if v_status = 'void' then
    update public.quotes set status = 'void' where id = v_q.id;
  end if;
  return pg_catalog.jsonb_build_object('id', v_q.id, 'number', v_q.number, 'company', p_company);
end;
$function$;

CREATE OR REPLACE FUNCTION public.shop_save_po(p_po_id uuid, p_company text, p_po jsonb, p_lines jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can save a PO.';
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
$function$;

CREATE OR REPLACE FUNCTION public.shop_save_quote(p_quote_id uuid, p_quote jsonb, p_lines jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid;
  v_set text;
  v_out jsonb;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can save a quote.';
  end if;
  if p_lines is null
     or pg_catalog.jsonb_typeof(p_lines) <> 'array'
     or pg_catalog.jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one line before saving';
  end if;
  if exists (
    select 1
    from pg_catalog.jsonb_populate_recordset(null::public.quote_lines, p_lines) l
    where l.inventory_id is not null
      and not exists (select 1 from public.inventory i where i.id = l.inventory_id)
  ) then
    raise exception 'A line points at a part that is no longer on the shelf list. The quote was not saved.';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('inmar-quote-sale:' || p_quote_id::text));

  select q.id into v_id
  from public.quotes q
  where q.id = p_quote_id
  for update;
  if not found then
    raise exception 'This quote is missing. It was not saved.';
  end if;

  -- Lines first, then the header. Sealing status void has to write lines
  -- while the quote is not void yet, or a2_4b refuses them.
  delete from public.quote_lines where quote_id = p_quote_id;
  insert into public.quote_lines (quote_id, line_no, inventory_id, part_number, name, qty, unit_price)
    select p_quote_id, coalesce(l.line_no, 1), l.inventory_id, l.part_number, coalesce(l.name, 'Item'),
           coalesce(l.qty, 1), coalesce(l.unit_price, 0)
    from pg_catalog.jsonb_populate_recordset(null::public.quote_lines, p_lines) l;

  select pg_catalog.string_agg(pg_catalog.format('%I = r.%I', a.attname, a.attname), ', ' order by a.attnum)
    into v_set
  from pg_catalog.pg_attribute a
  where a.attrelid = 'public.quotes'::regclass
    and a.attnum > 0
    and not a.attisdropped
    and a.attgenerated = ''
    and a.attname not in ('id', 'number', 'company', 'created_at')
    and pg_catalog.jsonb_exists(p_quote, a.attname);

  if v_set is not null and v_set <> '' then
    execute pg_catalog.format(
      'update public.quotes q set %s from pg_catalog.jsonb_populate_record(null::public.quotes, $1) r where q.id = $2',
      v_set
    ) using p_quote, p_quote_id;
  end if;

  select pg_catalog.jsonb_build_object('id', q.id, 'number', q.number, 'status', q.status)
    into v_out
  from public.quotes q
  where q.id = p_quote_id;
  return v_out;
end;
$function$;

CREATE OR REPLACE FUNCTION public.shop_set_po_status(p_po_id uuid, p_status text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := auth.uid();
  v_old public.purchase_orders%rowtype;
begin
  if v_uid is null then
    raise exception 'Sign in required';
  end if;
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can change a PO status.';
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
$function$;

CREATE OR REPLACE FUNCTION public.shop_commit_qty(p_inventory_id uuid, p_action text, p_qty numeric, p_condition text DEFAULT 'new'::text, p_details text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_action text := lower(btrim(p_action));
  v_cond text := lower(btrim(coalesce(p_condition, 'new')));
  v_amount numeric := coalesce(p_qty, 0);
  v_row public.inventory%rowtype;
  v_before numeric;
  v_after numeric;
  v_delta numeric;
  v_who text;
  v_method text := 'fifo';
  v_adj uuid;
  v_left numeric;
  v_take numeric;
  v_layer record;
  v_log_action text;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;
  -- SEC3: staff only (a row in public.profiles for the caller's auth.uid()).
  if not public.is_staff() then
    raise exception 'Only signed-in staff can change stock.';
  end if;
  if p_inventory_id is null then
    raise exception 'Missing part';
  end if;
  if v_cond not in ('new', 'used') then
    raise exception 'Unknown stock bucket';
  end if;
  if v_action not in ('add', 'remove', 'set', 'in', 'out', 'stock_in', 'stock_out', 'set_qty') then
    raise exception 'Unknown stock action';
  end if;
  if v_action in ('in', 'stock_in') then v_action := 'add'; end if;
  if v_action in ('out', 'stock_out') then v_action := 'remove'; end if;
  if v_action = 'set_qty' then v_action := 'set'; end if;
  if v_amount < 0 or v_amount <> trunc(v_amount) then
    raise exception 'Quantity must be a whole number, zero or more';
  end if;
  -- Round 1 (BUG-022): Remove 0 is refused. Nothing is written.
  if v_action = 'add' and v_amount = 0 then
    raise exception 'Enter how many to add — 1 or more.';
  end if;
  if v_action = 'remove' and v_amount = 0 then
    raise exception 'Enter how many to remove — 1 or more.';
  end if;

  begin
    select full_name into v_who from public.profiles where id = auth.uid();
  exception when undefined_table then
    v_who := null;
  end;
  if v_who is null or btrim(v_who) = '' then
    v_who := coalesce(auth.jwt() ->> 'email', 'signed-in');
  end if;

  select * into v_row from public.inventory where id = p_inventory_id for update;
  if not found then
    raise exception 'Part not found';
  end if;

  if v_cond = 'used' then
    v_before := coalesce(v_row.qty_used, 0);
  else
    v_before := coalesce(v_row.qty, 0);
  end if;

  if v_action = 'add' then
    v_after := v_before + v_amount;
    v_log_action := 'stock_in';
  elsif v_action = 'remove' then
    -- Round 1 (BUG-010): removing more than is on hand is refused everywhere.
    -- Approve keeps its own sentence (it sets inmar.strict_remove). Floor
    -- Commit no longer floors at zero; it refuses and points at Set.
    if v_before < v_amount then
      if coalesce(current_setting('inmar.strict_remove', true), '') = 'on' then
        raise exception 'Not enough on hand for % (have %, need %)',
          coalesce(v_row.part_number, 'part'), v_before, v_amount;
      end if;
      if v_cond = 'used' then
        raise exception 'Only % used on hand. If the shelf has more, use Set to correct the count first.', v_before;
      end if;
      raise exception 'Only % on hand. If the shelf has more, use Set to correct the count first.', v_before;
    end if;
    v_after := v_before - v_amount;
    v_log_action := 'stock_out';
  else
    v_after := v_amount;
    v_log_action := 'set_qty';
  end if;
  v_delta := v_after - v_before;

  perform set_config('inmar.qty_write', 'on', true);

  if v_cond = 'used' then
    update public.inventory
      set qty_used = v_after,
          updated_by = v_who,
          updated_at = now()
      where id = p_inventory_id;
  else
    update public.inventory
      set qty = v_after,
          updated_by = v_who,
          updated_at = now()
      where id = p_inventory_id;
  end if;

  if v_delta <> 0 then
    insert into public.inventory_adjustments (
      inventory_id, part_number, name, action, qty_before, qty_after, changed_by, details
    ) values (
      p_inventory_id, v_row.part_number, v_row.name, v_log_action,
      v_before, v_after, v_who, p_details
    )
    returning id into v_adj;

    begin
      select value into v_method from public.app_settings where key = 'costing_method';
    exception when undefined_table then
      v_method := 'fifo';
    end;
    if v_method is null or lower(v_method) <> 'lifo' then
      v_method := 'fifo';
    else
      v_method := 'lifo';
    end if;

    begin
      if v_delta > 0 then
        insert into public.inventory_cost_layers (
          inventory_id, part_number, unit_cost, qty_original, qty_remaining,
          condition, source, changed_by
        ) values (
          p_inventory_id,
          v_row.part_number,
          case when v_cond = 'used' then 0 else coalesce(v_row.buy_price, 0) end,
          v_delta,
          v_delta,
          v_cond,
          'commit',
          v_who
        );
      else
        v_left := -v_delta;
        if v_method = 'lifo' then
          for v_layer in
            select id, qty_remaining
            from public.inventory_cost_layers
            where inventory_id = p_inventory_id
              and condition = v_cond
              and qty_remaining > 0
            order by acquired_at desc nulls last, id desc
            for update
          loop
            exit when v_left <= 0;
            v_take := least(v_layer.qty_remaining, v_left);
            update public.inventory_cost_layers
              set qty_remaining = qty_remaining - v_take
              where id = v_layer.id;
            v_left := v_left - v_take;
          end loop;
        else
          for v_layer in
            select id, qty_remaining
            from public.inventory_cost_layers
            where inventory_id = p_inventory_id
              and condition = v_cond
              and qty_remaining > 0
            order by acquired_at asc nulls last, id asc
            for update
          loop
            exit when v_left <= 0;
            v_take := least(v_layer.qty_remaining, v_left);
            update public.inventory_cost_layers
              set qty_remaining = qty_remaining - v_take
              where id = v_layer.id;
            v_left := v_left - v_take;
          end loop;
        end if;
      end if;
    exception when undefined_table then
      null;
    end;
  end if;

  return jsonb_build_object(
    'ok', true,
    'inventory_id', p_inventory_id,
    'condition', v_cond,
    'action', v_log_action,
    'qty_before', v_before,
    'qty_after', v_after,
    'qty', case when v_cond = 'used' then coalesce(v_row.qty, 0) else v_after end,
    'qty_used', case when v_cond = 'used' then v_after else coalesce(v_row.qty_used, 0) end,
    'adjustment_id', v_adj
  );
end;
$function$;

-- part-photos: staff only.
drop policy if exists "shop read part photos" on storage.objects;
drop policy if exists "shop insert part photos" on storage.objects;
drop policy if exists "shop update part photos" on storage.objects;
drop policy if exists "shop delete part photos" on storage.objects;

create policy "shop read part photos"
  on storage.objects for select to authenticated
  using (bucket_id = 'part-photos' and (select public.is_staff()));

create policy "shop insert part photos"
  on storage.objects for insert to authenticated
  with check (bucket_id = 'part-photos' and (select public.is_staff()));

create policy "shop update part photos"
  on storage.objects for update to authenticated
  using (bucket_id = 'part-photos' and (select public.is_staff()))
  with check (bucket_id = 'part-photos' and (select public.is_staff()));

create policy "shop delete part photos"
  on storage.objects for delete to authenticated
  using (bucket_id = 'part-photos' and (select public.is_staff()));

commit;

notify pgrst, 'reload schema';
