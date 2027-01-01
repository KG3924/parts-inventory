-- =============================================================================
-- CRM C1b - Set-based follow-up report, and one merge-hop limit for CRM
--
-- Additive on top of schema/crm1_followup.sql and schema/crm3_person_search.sql.
-- Does not edit those files. Safe to re-run.
--
-- What it changes:
--   public.crm_followup_report  same inputs, same output columns, same rows.
--                               Customer names and source tags now come from
--                               joins and grouped lookups, not per-row subqueries.
--                               Only the requested Customers or Vessels view is built.
--   vessels.crm_kept_vessel_id and vessels.crm_kept_customer_id
--                               follow merged_into for up to 20 hops, matching
--                               C1 (crm_kept_vessel / crm_kept_customer and the
--                               report recursive walks). C3 previously stopped at 5.
--
-- No new tables. No new indexes.
-- Rollback: schema/crm1b_followup_perf_rollback.sql
-- After-check: schema/crm1b_followup_perf_after_check.sql
-- =============================================================================

begin;

-- C3 merge helpers: same 20-hop limit as C1.
create or replace function vessels.crm_kept_vessel_id(p_id uuid)
returns uuid
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_id uuid := p_id;
  v_next uuid;
  v_hops integer := 0;
  v_seen uuid[] := array[]::uuid[];
begin
  if v_id is null then
    return null;
  end if;
  while v_hops < 20 loop
    if v_id = any(v_seen) then
      exit;
    end if;
    v_seen := pg_catalog.array_append(v_seen, v_id);
    select v.merged_into into v_next
    from vessels.vessel v
    where v.id = v_id;
    if v_next is null then
      return v_id;
    end if;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return v_id;
end;
$$;

create or replace function vessels.crm_kept_customer_id(p_id uuid)
returns uuid
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_id uuid := p_id;
  v_next uuid;
  v_hops integer := 0;
  v_seen uuid[] := array[]::uuid[];
begin
  if v_id is null then
    return null;
  end if;
  while v_hops < 20 loop
    if v_id = any(v_seen) then
      exit;
    end if;
    v_seen := pg_catalog.array_append(v_seen, v_id);
    select c.merged_into into v_next
    from public.customers c
    where c.id = v_id;
    if v_next is null then
      return v_id;
    end if;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return v_id;
end;
$$;

revoke execute on function vessels.crm_kept_vessel_id(uuid) from public, anon, service_role;
grant execute on function vessels.crm_kept_vessel_id(uuid) to authenticated;
revoke execute on function vessels.crm_kept_customer_id(uuid) from public, anon, service_role;
grant execute on function vessels.crm_kept_customer_id(uuid) to authenticated;

drop function if exists public.crm_followup_report(text, text, text, text, integer, integer);

create function public.crm_followup_report(
  p_view text,
  p_window text,
  p_lookback text,
  p_sort text,
  p_offset integer default 0,
  p_limit integer default 50
)
returns table(
  key text,
  name text,
  level text,
  last_contacted date,
  last_contacted_type text,
  last_activity date,
  sources text[],
  no_date boolean,
  total_count integer,
  vessel_id uuid,
  customer_id uuid,
  last_contact_basis text,
  no_date_count integer,
  is_active boolean
)
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
#variable_conflict use_column
declare
  v_view text := lower(btrim(coalesce(p_view, 'customers')));
  v_window text := lower(btrim(coalesce(p_window, '1y')));
  v_lookback text := lower(btrim(coalesce(p_lookback, '3y')));
  v_sort text := lower(btrim(coalesce(p_sort, 'oldest')));
  v_off integer := greatest(coalesce(p_offset, 0), 0);
  v_lim integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_today date := vessels.crm_chicago_today();
  v_window_cut date;
  v_lookback_cut date;
begin
  if not vessels.crm_staff_ok() then
    return;
  end if;

  if v_view not in ('customers', 'vessels') then
    v_view := 'customers';
  end if;
  if v_window not in ('90d', '6m', '1y') then
    v_window := '1y';
  end if;
  if v_lookback not in ('3y', '5y', 'any') then
    v_lookback := '3y';
  end if;
  if v_sort not in ('oldest', 'newest', 'name') then
    v_sort := 'oldest';
  end if;

  v_window_cut := case v_window
    when '90d' then v_today - 90
    when '6m' then (v_today - interval '6 months')::date
    else (v_today - interval '1 year')::date
  end;
  v_lookback_cut := case v_lookback
    when '5y' then (v_today - interval '5 years')::date
    when 'any' then null
    else (v_today - interval '3 years')::date
  end;

  if v_view = 'customers' then
    return query
    with recursive
    cust_walk as (
      select c.id as src, c.id as cur, c.merged_into, 0 as hops
        from public.customers c
      union all
      select w.src, n.id, n.merged_into, w.hops + 1
        from cust_walk w
        join public.customers n on n.id = w.merged_into
       where w.merged_into is not null and w.hops < 20
    ),
    cust_kept as (
      select distinct on (src) src, cur as kept_id
        from cust_walk
       order by src, hops desc
    ),
    ves_walk as (
      select v.id as src, v.id as cur, v.merged_into, 0 as hops
        from vessels.vessel v
      union all
      select w.src, n.id, n.merged_into, w.hops + 1
        from ves_walk w
        join vessels.vessel n on n.id = w.merged_into
       where w.merged_into is not null and w.hops < 20
    ),
    ves_kept as (
      select distinct on (src) src, cur as kept_id
        from ves_walk
       order by src, hops desc
    ),
    kept_customers as (
      select c.id, c.name, vessels.crm_org_key(c.name) as org_key,
             (c.updated_at at time zone 'America/Chicago')::date as activity_day
        from public.customers c
       where c.merged_into is null
         and vessels.crm_org_key(c.name) <> ''
         and vessels.crm_org_key(c.name) <> 'cash sale'
    ),
    app_quote_signals as (
      select
        vessels.crm_org_key(coalesce(kc.name, q.customer_name)) as org_key,
        coalesce(q.quote_date, (q.created_at at time zone 'America/Chicago')::date) as contact_day,
        ('Quote ' || coalesce(nullif(btrim(q.number), ''), '') || ' (app)') as contact_type,
        (q.updated_at at time zone 'America/Chicago')::date as activity_day
      from public.quotes q
      left join cust_kept ck on ck.src = q.customer_id
      left join kept_customers kc on kc.id = ck.kept_id
      where lower(coalesce(q.status, '')) <> 'void'
        and vessels.crm_org_key(coalesce(kc.name, q.customer_name)) <> ''
        and vessels.crm_org_key(coalesce(kc.name, q.customer_name)) <> 'cash sale'
    ),
    app_invoice_signals as (
      select
        vessels.crm_org_key(coalesce(kc.name, i.customer_name)) as org_key,
        coalesce(i.invoice_date, (i.approved_at at time zone 'America/Chicago')::date) as contact_day,
        ('Invoice ' || coalesce(nullif(btrim(i.number), ''), '') || ' (app)') as contact_type,
        (i.updated_at at time zone 'America/Chicago')::date as activity_day
      from public.invoices i
      left join cust_kept ck on ck.src = i.customer_id
      left join kept_customers kc on kc.id = ck.kept_id
      where lower(coalesce(i.status, '')) = 'approved'
        and i.approved_at is not null
        and vessels.crm_org_key(coalesce(kc.name, i.customer_name)) <> ''
        and vessels.crm_org_key(coalesce(kc.name, i.customer_name)) <> 'cash sale'
    ),
    archive_quote_signals as (
      select vessels.crm_org_key(q.customer) as org_key,
             q.quote_day as contact_day,
             'Quote (archive)'::text as contact_type,
             q.customer as raw_name
        from archive.sys_quotes q
       where vessels.crm_org_key(q.customer) <> ''
      union all
      select vessels.crm_org_key(q.customer),
             q.quote_day,
             'Quote (archive)',
             q.customer
        from archive.sol_quotes q
       where vessels.crm_org_key(q.customer) <> ''
    ),
    archive_invoice_signals as (
      select vessels.crm_org_key(i.customer) as org_key,
             i.invoice_day as contact_day,
             'Invoice (archive)'::text as contact_type,
             i.customer as raw_name
        from archive.sys_invoices i
       where vessels.crm_org_key(i.customer) <> ''
      union all
      select vessels.crm_org_key(i.customer),
             i.invoice_day,
             'Invoice (archive)',
             i.customer
        from archive.sol_invoices i
       where vessels.crm_org_key(i.customer) <> ''
    ),
    vessel_docs as (
      select
        vk.kept_id as vessel_id,
        d.doc_date as contact_day,
        case d.doc_kind
          when 'email' then 'Email (saved)'
          when 'outlook_only' then 'Email (Outlook)'
          when 'quote' then 'Quote (SharePoint)'
          when 'invoice' then 'Invoice (SharePoint)'
          when 'ack' then 'Order acknowledgement'
          else d.doc_kind
        end as contact_type
      from vessels.vessel_document vd
      join ves_kept vk on vk.src = vd.vessel_id
      join vessels.document d on d.id = vd.document_id
      where d.doc_kind in ('email', 'outlook_only', 'quote', 'invoice', 'ack')
        and d.doc_date is not null
    ),
    vessel_org_keys as (
      select
        vk.kept_id as vessel_id,
        case
          when kc.id is not null then kc.org_key
          else vessels.crm_org_key(o.org_name)
        end as org_key,
        o.org_name
      from vessels.vessel_org o
      join ves_kept vk on vk.src = o.vessel_id
      left join cust_kept ck on ck.src = o.customer_id
      left join kept_customers kc on kc.id = ck.kept_id
      where o.role = 'counterpart'
        and (
          kc.id is not null
          or vessels.crm_org_key(o.org_name) <> ''
        )
    ),
    customer_vessel_signals as (
      select vok.org_key, vd.contact_day, vd.contact_type
        from vessel_org_keys vok
        join vessel_docs vd on vd.vessel_id = vok.vessel_id
       where vok.org_key <> '' and vok.org_key <> 'cash sale'
    ),
    customer_signals as (
      select org_key, contact_day, contact_type from app_quote_signals where contact_day is not null
      union all
      select org_key, contact_day, contact_type from app_invoice_signals where contact_day is not null
      union all
      select org_key, contact_day, contact_type from archive_quote_signals where contact_day is not null
      union all
      select org_key, contact_day, contact_type from archive_invoice_signals where contact_day is not null
      union all
      select org_key, contact_day, contact_type from customer_vessel_signals
    ),
    customer_last as (
      select distinct on (org_key)
             org_key, contact_day, contact_type
        from customer_signals
       order by org_key, contact_day desc, contact_type
    ),
    customer_activity as (
      select org_key, max(activity_day) as activity_day
        from (
          select kc.org_key, kc.activity_day from kept_customers kc
          union all
          select s.org_key, s.activity_day from app_quote_signals s
          union all
          select s.org_key, s.activity_day from app_invoice_signals s
        ) a
       where activity_day is not null
       group by org_key
    ),
    customer_keys as (
      select org_key from kept_customers
      union
      select org_key from archive_quote_signals
      union
      select org_key from archive_invoice_signals
      union
      select org_key from vessel_org_keys where org_key <> '' and org_key <> 'cash sale'
      union
      select org_key from app_quote_signals
      union
      select org_key from app_invoice_signals
    ),
    kept_pick as (
      select distinct on (org_key) org_key, name, id
        from kept_customers
       order by org_key, name
    ),
    archive_quote_pick as (
      select distinct on (org_key) org_key, raw_name
        from archive_quote_signals
       where raw_name is not null
       order by org_key, raw_name
    ),
    archive_invoice_pick as (
      select distinct on (org_key) org_key, raw_name
        from archive_invoice_signals
       where raw_name is not null
       order by org_key, raw_name
    ),
    vessel_org_pick as (
      select distinct on (org_key) org_key, org_name
        from vessel_org_keys
       order by org_key, org_name
    ),
    app_keys as (
      select org_key from kept_customers
      union
      select org_key from app_quote_signals
      union
      select org_key from app_invoice_signals
    ),
    archive_keys as (
      select org_key from archive_quote_signals
      union
      select org_key from archive_invoice_signals
    ),
    vessel_keys as (
      select distinct org_key from vessel_org_keys
    ),
    customer_rows as (
      select
        k.org_key as key,
        coalesce(kp.name, aq.raw_name, ai.raw_name, vo.org_name, k.org_key) as name,
        null::text as level,
        cl.contact_day as last_contacted,
        cl.contact_type as last_contacted_type,
        ca.activity_day as last_activity,
        array_remove(array[
          case when ak.org_key is not null then 'App customer' end,
          case when rk.org_key is not null then 'Archive' end,
          case when vk.org_key is not null then 'Vessel records' end
        ], null) as sources,
        (cl.contact_day is null) as no_date,
        kp.id as customer_id,
        null::uuid as vessel_id,
        null::text as last_contact_basis,
        null::boolean as is_active
      from customer_keys k
      left join kept_pick kp on kp.org_key = k.org_key
      left join archive_quote_pick aq on aq.org_key = k.org_key
      left join archive_invoice_pick ai on ai.org_key = k.org_key
      left join vessel_org_pick vo on vo.org_key = k.org_key
      left join app_keys ak on ak.org_key = k.org_key
      left join archive_keys rk on rk.org_key = k.org_key
      left join vessel_keys vk on vk.org_key = k.org_key
      left join customer_last cl on cl.org_key = k.org_key
      left join customer_activity ca on ca.org_key = k.org_key
    ),
    filtered as (
      select *
        from customer_rows c
       where c.no_date
          or (
            c.last_contacted < v_window_cut
            and (v_lookback_cut is null or c.last_contacted >= v_lookback_cut)
          )
    ),
    counted as (
      select f.*,
             count(*) over () as total_count,
             count(*) filter (where f.no_date) over () as no_date_count
        from filtered f
    )
    select
      o.key,
      o.name,
      o.level,
      o.last_contacted,
      o.last_contacted_type,
      o.last_activity,
      o.sources,
      o.no_date,
      o.total_count::integer,
      o.vessel_id,
      o.customer_id,
      o.last_contact_basis,
      o.no_date_count::integer,
      o.is_active
    from counted o
    order by
      o.no_date asc,
      case when v_sort = 'oldest' and not o.no_date then o.last_contacted end asc nulls last,
      case when v_sort = 'newest' and not o.no_date then o.last_contacted end desc nulls last,
      case when v_sort = 'name' then lower(o.name) end asc,
      lower(o.name) asc,
      o.key asc
    offset v_off
    limit v_lim;
    return;
  end if;

  return query
  with recursive
  ves_walk as (
    select v.id as src, v.id as cur, v.merged_into, 0 as hops
      from vessels.vessel v
    union all
    select w.src, n.id, n.merged_into, w.hops + 1
      from ves_walk w
      join vessels.vessel n on n.id = w.merged_into
     where w.merged_into is not null and w.hops < 20
  ),
  ves_kept as (
    select distinct on (src) src, cur as kept_id
      from ves_walk
     order by src, hops desc
  ),
  vessel_docs as (
    select
      vk.kept_id as vessel_id,
      d.doc_date as contact_day,
      case d.doc_kind
        when 'email' then 'Email (saved)'
        when 'outlook_only' then 'Email (Outlook)'
        when 'quote' then 'Quote (SharePoint)'
        when 'invoice' then 'Invoice (SharePoint)'
        when 'ack' then 'Order acknowledgement'
        else d.doc_kind
      end as contact_type
    from vessels.vessel_document vd
    join ves_kept vk on vk.src = vd.vessel_id
    join vessels.document d on d.id = vd.document_id
    where d.doc_kind in ('email', 'outlook_only', 'quote', 'invoice', 'ack')
      and d.doc_date is not null
  ),
  kept_vessels as (
    select v.id, v.name, v.level, v.last_contact_basis, v.is_active
      from vessels.vessel v
     where v.merged_into is null
       and coalesce(v.is_dropped, false) = false
       and v.level in ('vessel', 'class', 'program', 'customer')
  ),
  vessel_last as (
    select distinct on (vessel_id)
           vessel_id, contact_day, contact_type
      from vessel_docs
     order by vessel_id, contact_day desc, contact_type
  ),
  vessel_activity as (
    select vk.kept_id as vessel_id,
           max((v.staff_edited_at at time zone 'America/Chicago')::date) as activity_day
      from ves_kept vk
      join vessels.vessel v on v.id = vk.src
     where v.staff_edited_at is not null
     group by vk.kept_id
  ),
  vessel_rows as (
    select
      kv.id::text as key,
      kv.name,
      kv.level,
      vl.contact_day as last_contacted,
      vl.contact_type as last_contacted_type,
      va.activity_day as last_activity,
      array['Vessel records']::text[] as sources,
      (vl.contact_day is null) as no_date,
      null::uuid as customer_id,
      kv.id as vessel_id,
      kv.last_contact_basis,
      kv.is_active
    from kept_vessels kv
    left join vessel_last vl on vl.vessel_id = kv.id
    left join vessel_activity va on va.vessel_id = kv.id
  ),
  filtered as (
    select *
      from vessel_rows c
     where c.no_date
        or (
          c.last_contacted < v_window_cut
          and (v_lookback_cut is null or c.last_contacted >= v_lookback_cut)
        )
  ),
  counted as (
    select f.*,
           count(*) over () as total_count,
           count(*) filter (where f.no_date) over () as no_date_count
      from filtered f
  )
  select
    o.key,
    o.name,
    o.level,
    o.last_contacted,
    o.last_contacted_type,
    o.last_activity,
    o.sources,
    o.no_date,
    o.total_count::integer,
    o.vessel_id,
    o.customer_id,
    o.last_contact_basis,
    o.no_date_count::integer,
    o.is_active
  from counted o
  order by
    o.no_date asc,
    case when v_sort = 'oldest' and not o.no_date then o.last_contacted end asc nulls last,
    case when v_sort = 'newest' and not o.no_date then o.last_contacted end desc nulls last,
    case when v_sort = 'name' then lower(o.name) end asc,
    lower(o.name) asc,
    o.key asc
  offset v_off
  limit v_lim;
end;
$$;

revoke execute on function public.crm_followup_report(text, text, text, text, integer, integer) from public, anon, service_role;
grant execute on function public.crm_followup_report(text, text, text, text, integer, integer) to authenticated;

notify pgrst, 'reload schema';

commit;
