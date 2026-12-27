-- =============================================================================
-- WEB3 — Storefront hardening. Additive and idempotent. Safe to re-run.
--
-- Adds:
--   1. web_quote_request_lines.is_manual (+ check: manual lines have no inventory_id)
--   2. web_quote_requests.client_request_id (unique partial index for idempotent retries)
--   3. web_quote_requests email tracking: email_status, email_error, email_attempted_at
--   4. Unique partial index on web_quote_requests(quote_id) where quote_id is not null
--   5. app_settings seed: web_quotes_enabled = 'false' (kill switch, OFF until turned on)
--   5b. web_quote_requests.content_hash (sha256 of normalized email + lines, bound to client_request_id)
--   5c. web_quote_requests.draft_quote_created_at (set when a draft quote is made; survives quote deletion)
--   5d. storefront_parts recreated without photo_path; anon and authenticated get SELECT only
--   6. Service-role-only RPCs:
--        - web_quote_check_and_record_rate (atomic locked count + insert)
--        - web_quote_submit_request (atomic request + lines insert + idempotency)
--        - web_quote_record_email_result (records sent / skipped / failed + error)
--   7. Staff-only RPC:
--        - shop_make_quote_from_web_request (locks request, refuses if already linked
--          or if a draft was already made, reuses shop_save_new_quote numbering,
--          and links quote_id in one transaction)
--
-- Grants: anon and public get NOTHING. RLS stays enabled on all tables.
-- Run once after this build is on Pages and every phone has hard-refreshed.
-- Needs schema/web2_storefront_pilot.sql already applied.
-- =============================================================================

begin;

-- 1. Manual (customer typed-in) lines: never tied to an inventory row.
alter table public.web_quote_request_lines
  add column if not exists is_manual boolean not null default false;

alter table public.web_quote_request_lines
  drop constraint if exists web_quote_request_lines_manual_no_inventory;
alter table public.web_quote_request_lines
  add constraint web_quote_request_lines_manual_no_inventory
  check (not is_manual or inventory_id is null);

-- 2. Idempotency key + email tracking on web_quote_requests.
alter table public.web_quote_requests
  add column if not exists client_request_id uuid;
alter table public.web_quote_requests
  add column if not exists email_status text;
alter table public.web_quote_requests
  add column if not exists email_error text;
alter table public.web_quote_requests
  add column if not exists email_attempted_at timestamptz;

-- Content fingerprint for idempotent retries. Same client_request_id with a
-- different fingerprint is refused (conflict) instead of returning the old request.
alter table public.web_quote_requests
  add column if not exists content_hash text;

-- Set when shop_make_quote_from_web_request creates a draft. quote_id is
-- "on delete set null", so deleting the quote clears quote_id but not this marker.
alter table public.web_quote_requests
  add column if not exists draft_quote_created_at timestamptz;

-- Requests that already have a linked quote, or that were marked quoted, count
-- as having had a draft. Only fills rows where the marker is still empty.
update public.web_quote_requests
set draft_quote_created_at = coalesce(updated_at, created_at, now())
where draft_quote_created_at is null
  and (quote_id is not null or status = 'quoted');

alter table public.web_quote_requests
  drop constraint if exists web_quote_requests_email_status_known;
alter table public.web_quote_requests
  add constraint web_quote_requests_email_status_known
  check (email_status is null or email_status in ('sent', 'skipped', 'failed'));

create unique index if not exists web_quote_requests_client_request_id_uidx
  on public.web_quote_requests (client_request_id)
  where client_request_id is not null;

-- 3. One draft quote per request (also enforced by row lock in shop_make_quote_from_web_request).
create unique index if not exists web_quote_requests_quote_id_uidx
  on public.web_quote_requests (quote_id)
  where quote_id is not null;

-- 4. Kill switch setting. Seeded OFF ('false'). An existing value is left as it is.
-- Only an explicit 'true' turns submissions on; blank or unknown is treated as OFF.
insert into public.app_settings (key, value, updated_at)
values ('web_quotes_enabled', 'false', now())
on conflict (key) do nothing;

-- Keep anon locked out of all request and rate tables.
revoke all on table public.web_quote_requests from public, anon;
revoke all on table public.web_quote_request_lines from public, anon;
revoke all on table public.web_quote_rate_events from public, anon, authenticated;

-- 5. Atomic rate-limit check and record (service_role only).
-- Acquires per-key advisory locks in sorted order to avoid deadlocks under concurrency.
create or replace function public.web_quote_check_and_record_rate(
  p_email_key text,
  p_ip_hash text,
  p_window_seconds integer default 900,
  p_email_limit integer default 5,
  p_ip_limit integer default 8
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := pg_catalog.lower(pg_catalog.btrim(coalesce(p_email_key, '')));
  v_ip text := pg_catalog.btrim(coalesce(p_ip_hash, ''));
  v_k1 text;
  v_k2 text;
  v_since timestamptz := now() - pg_catalog.make_interval(secs => greatest(coalesce(p_window_seconds, 900), 1));
  v_email_count integer;
  v_ip_count integer;
begin
  if v_email = '' or v_ip = '' then
    raise exception 'Missing rate-limit key';
  end if;

  v_k1 := 'web-quote-rate:email:' || v_email;
  v_k2 := 'web-quote-rate:ip:' || v_ip;
  if v_k1 <= v_k2 then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_k1));
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_k2));
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_k2));
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_k1));
  end if;

  select count(*)::integer into v_email_count
  from public.web_quote_rate_events
  where email_key = v_email and created_at >= v_since;

  select count(*)::integer into v_ip_count
  from public.web_quote_rate_events
  where ip_hash = v_ip and created_at >= v_since;

  if v_email_count >= coalesce(p_email_limit, 5) or v_ip_count >= coalesce(p_ip_limit, 8) then
    return pg_catalog.jsonb_build_object(
      'allowed', false,
      'email_count', v_email_count,
      'ip_count', v_ip_count
    );
  end if;

  insert into public.web_quote_rate_events (email_key, ip_hash)
  values (v_email, v_ip);

  return pg_catalog.jsonb_build_object(
    'allowed', true,
    'email_count', v_email_count + 1,
    'ip_count', v_ip_count + 1
  );
end;
$$;

revoke all on function public.web_quote_check_and_record_rate(text, text, integer, integer, integer) from public, anon, authenticated;
grant execute on function public.web_quote_check_and_record_rate(text, text, integer, integer, integer) to service_role;

-- 6. Atomic request + lines insert with client_request_id idempotency (service_role only).
create or replace function public.web_quote_submit_request(
  p_client_request_id uuid,
  p_request jsonb,
  p_lines jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing_id uuid;
  v_existing_hash text;
  v_content_hash text;
  v_id uuid;
  v_name text;
  v_email text;
  r record;
  v_pn text;
  v_manual boolean;
begin
  if p_request is null or pg_catalog.jsonb_typeof(p_request) <> 'object' then
    raise exception 'Missing request payload';
  end if;
  if p_lines is null
     or pg_catalog.jsonb_typeof(p_lines) <> 'array'
     or pg_catalog.jsonb_array_length(p_lines) = 0 then
    raise exception 'At least one line is required';
  end if;

  if p_client_request_id is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('web-quote-req:' || p_client_request_id::text));
    select id, content_hash into v_existing_id, v_existing_hash
    from public.web_quote_requests
    where client_request_id = p_client_request_id;
    if found then
      v_content_hash := nullif(pg_catalog.btrim(p_request->>'content_hash'), '');
      -- A stored hash that differs from the incoming one means the same id was
      -- reused for different content. Rows saved before content_hash existed
      -- have a null hash and are treated as an exact replay.
      if v_existing_hash is not null and v_existing_hash is distinct from v_content_hash then
        return pg_catalog.jsonb_build_object('id', v_existing_id, 'duplicate', false, 'conflict', true);
      end if;
      return pg_catalog.jsonb_build_object('id', v_existing_id, 'duplicate', true, 'conflict', false);
    end if;
  end if;

  v_content_hash := nullif(pg_catalog.btrim(p_request->>'content_hash'), '');

  v_name := nullif(pg_catalog.btrim(p_request->>'name'), '');
  v_email := nullif(pg_catalog.btrim(p_request->>'email'), '');
  if v_name is null then
    raise exception 'Name is required';
  end if;
  if v_email is null then
    raise exception 'Email is required';
  end if;

  -- Validate every line before writing anything.
  for r in
    select l.ord::integer as n, l.inventory_id, l.part_number, l.qty, l.is_manual
    from rows from (pg_catalog.jsonb_to_recordset(p_lines)
      as (inventory_id uuid, part_number text, qty numeric, is_manual boolean))
      with ordinality as l(inventory_id, part_number, qty, is_manual, ord)
  loop
    v_pn := nullif(pg_catalog.btrim(r.part_number), '');
    v_manual := coalesce(r.is_manual, false);
    if v_pn is null then
      raise exception 'Line %: missing part number', r.n;
    end if;
    if r.qty is null or r.qty < 1 or r.qty > 9999 or r.qty <> pg_catalog.trunc(r.qty) then
      raise exception 'Line %: invalid quantity', r.n;
    end if;
    if v_manual and r.inventory_id is not null then
      raise exception 'Line %: manual line cannot link to inventory', r.n;
    end if;
  end loop;

  insert into public.web_quote_requests (
    client_request_id, content_hash, name, company, email, phone,
    vessel_model, serial_number, tax_exempt_number, notes, status
  )
  values (
    p_client_request_id,
    v_content_hash,
    v_name,
    nullif(pg_catalog.btrim(p_request->>'company'), ''),
    v_email,
    nullif(pg_catalog.btrim(p_request->>'phone'), ''),
    nullif(pg_catalog.btrim(p_request->>'vessel_model'), ''),
    nullif(pg_catalog.btrim(p_request->>'serial_number'), ''),
    nullif(pg_catalog.btrim(p_request->>'tax_exempt_number'), ''),
    nullif(pg_catalog.btrim(p_request->>'notes'), ''),
    'new'
  )
  returning id into v_id;

  insert into public.web_quote_request_lines (
    request_id, line_no, inventory_id, part_number, qty, is_manual
  )
  select
    v_id,
    l.ord::integer,
    case when coalesce(l.is_manual, false) then null else l.inventory_id end,
    pg_catalog.btrim(l.part_number),
    l.qty::integer,
    coalesce(l.is_manual, false)
  from rows from (pg_catalog.jsonb_to_recordset(p_lines)
    as (inventory_id uuid, part_number text, qty numeric, is_manual boolean))
    with ordinality as l(inventory_id, part_number, qty, is_manual, ord);

  return pg_catalog.jsonb_build_object('id', v_id, 'duplicate', false, 'conflict', false);
end;
$$;

revoke all on function public.web_quote_submit_request(uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.web_quote_submit_request(uuid, jsonb, jsonb) to service_role;

-- 7. Record email delivery outcome on the request (service_role only).
create or replace function public.web_quote_record_email_result(
  p_request_id uuid,
  p_status text,
  p_error text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_request_id is null then
    raise exception 'Missing request id';
  end if;
  if p_status not in ('sent', 'skipped', 'failed') then
    raise exception 'Invalid email status';
  end if;

  update public.web_quote_requests
  set email_status = p_status,
      email_error = nullif(pg_catalog.left(pg_catalog.btrim(coalesce(p_error, '')), 500), ''),
      email_attempted_at = now(),
      updated_at = now()
  where id = p_request_id;
end;
$$;

revoke all on function public.web_quote_record_email_result(uuid, text, text) from public, anon, authenticated;
grant execute on function public.web_quote_record_email_result(uuid, text, text) to service_role;

-- 8. Staff-only atomic draft quote creation from a web request.
-- Locks the request row, refuses if quote_id is already set or a draft was
-- already made (draft_quote_created_at set, or status 'quoted'), reuses
-- shop_save_new_quote for numbering and validation, and links quote_id in one transaction.
create or replace function public.shop_make_quote_from_web_request(
  p_request_id uuid,
  p_company text,
  p_quote jsonb,
  p_lines jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req public.web_quote_requests%rowtype;
  v_saved jsonb;
  v_quote_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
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
$$;

revoke all on function public.shop_make_quote_from_web_request(uuid, text, jsonb, jsonb) from public, anon;
grant execute on function public.shop_make_quote_from_web_request(uuid, text, jsonb, jsonb) to authenticated;

-- 9. storefront_parts: drop photo_path, and make authenticated SELECT-only.
-- CREATE OR REPLACE VIEW cannot drop a column, so the view is dropped and
-- recreated in this same transaction. Same definition and option as web2
-- (security_barrier = true, not security_invoker), minus photo_path.
-- Dropping the view drops its grants, so every grant is re-applied below.
-- Nothing in this repo depends on the view except reads of its columns
-- (the site, and submit-web-quote-request which reads part_number and web_description).
drop view if exists public.storefront_parts;
create view public.storefront_parts
with (security_barrier = true)
as
select
  i.part_number,
  i.web_description,
  i.web_fits as fits,
  i.category,
  i.web_lead_time as lead_time,
  case
    when coalesce(i.qty, 0) > 0 then 'In stock'
    else 'Call for availability'
  end as stock_band,
  (
    i.show_photo_on_website is true
    and nullif(btrim(i.web_photo_path), '') is not null
  ) as photo_on_website
from public.inventory i
where i.show_on_website is true
  and coalesce(i.is_active, true) is true
  and i.category is not null
  and btrim(i.category) <> ''
  and exists (
    select 1
    from public.app_settings s
    cross join lateral jsonb_array_elements_text(
      case
        when s.value is null or btrim(s.value) = '' then '[]'::jsonb
        when left(btrim(s.value), 1) = '[' then
          case
            when s.value ~ '^\s*\[' then s.value::jsonb
            else '[]'::jsonb
          end
        else to_jsonb(string_to_array(s.value, ','))
      end
    ) as cat(name)
    where s.key = 'web_storefront_categories'
      and regexp_replace(lower(btrim(cat.name)), 's$', '')
        = regexp_replace(lower(btrim(i.category)), 's$', '')
  );

comment on view public.storefront_parts is
  'Public spare-parts catalog. Quote only. No prices, no stock counts. Filtered by the web_storefront_categories setting.';

revoke all on table public.storefront_parts from public, anon, authenticated;
grant select on table public.storefront_parts to anon, authenticated, service_role;

commit;
notify pgrst, 'reload schema';
