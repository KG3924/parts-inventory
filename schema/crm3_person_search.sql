-- =============================================================================
-- CRM C3 - Find by person SQL (public.crm_person_search)
--
-- Additive on top of Vessels V10b, archive V1, customer list, and CL2.
-- No new tables. No stored report. Optional trigram indexes are not created
-- here; try this file without them first.
--
-- Security:
--   SECURITY INVOKER, search_path = pg_catalog, pg_temp
--   Staff gate: auth.uid() and a public.profiles row (same as vessel_search)
--   EXECUTE revoked from PUBLIC, anon, and service_role; granted to authenticated
--   Match on stored text. Mask returned contact, sender, and subject text with
--   vessels.mask_contact_text. Names stay readable.
--
-- Sources: vessel contacts, archive quote contacts, app customer/quote/invoice
-- contact names, Outlook-only sender companies.
-- Follows vessels.vessel.merged_into and public.customers.merged_into.
--
-- Run once in the Supabase SQL editor after QA passes and Kyle approves.
-- Safe to re-run. Rollback: schema/crm3_person_search_rollback.sql
-- After-check: schema/crm3_person_search_after_check.sql
-- =============================================================================

begin;

-- Lower case, NFKC, punctuation to spaces, collapse spaces.
create or replace function vessels.crm_person_norm(p_text text)
returns text
language sql
immutable
parallel safe
security invoker
set search_path = pg_catalog, pg_temp
as $$
  select pg_catalog.btrim(
    pg_catalog.regexp_replace(
      pg_catalog.lower(pg_catalog.normalize(coalesce(p_text, ''), 'NFKC')),
      '[^a-z0-9]+',
      ' ',
      'g'
    )
  )
$$;

-- "Name (Company)" -> name part. Otherwise the whole text.
create or replace function vessels.crm_person_name_part(p_text text)
returns text
language sql
immutable
parallel safe
security invoker
set search_path = pg_catalog, pg_temp
as $$
  select case
    when pg_catalog.btrim(coalesce(p_text, '')) ~ '\([^)]+\)[[:space:]]*$'
      then pg_catalog.btrim(pg_catalog.regexp_replace(p_text, '[[:space:]]*\([^)]*\)[[:space:]]*$', ''))
    else pg_catalog.btrim(coalesce(p_text, ''))
  end
$$;

-- "Name (Company)" -> company part. Otherwise empty.
create or replace function vessels.crm_person_company_part(p_text text)
returns text
language sql
immutable
parallel safe
security invoker
set search_path = pg_catalog, pg_temp
as $$
  select case
    when pg_catalog.btrim(coalesce(p_text, '')) ~ '\([^)]+\)[[:space:]]*$'
      then pg_catalog.btrim(substring(p_text from '\(([^)]+)\)[[:space:]]*$'))
    else ''
  end
$$;

-- Match stored text. Returns exact | prefix | substring | similar, or null.
-- Prefix requires every typed word to be 3+ letters and to match a word start.
create or replace function vessels.crm_person_match_kind(p_q_norm text, p_cand_norm text)
returns text
language plpgsql
immutable
parallel safe
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_q text := pg_catalog.btrim(coalesce(p_q_norm, ''));
  v_c text := pg_catalog.btrim(coalesce(p_cand_norm, ''));
  v_qwords text[];
  v_cwords text[];
  v_qw text;
  v_ok boolean;
  v_short boolean := false;
begin
  if v_q = '' or v_c = '' then
    return null;
  end if;
  if v_q = v_c then
    return 'exact';
  end if;

  v_qwords := pg_catalog.string_to_array(v_q, ' ');
  v_cwords := pg_catalog.string_to_array(v_c, ' ');
  v_ok := true;
  foreach v_qw in array v_qwords loop
    if pg_catalog.length(v_qw) < 3 then
      v_short := true;
    end if;
    if not exists (
      select 1
      from pg_catalog.unnest(v_cwords) as cw
      where cw like v_qw || '%'
    ) then
      v_ok := false;
    end if;
  end loop;
  if v_ok and not v_short then
    return 'prefix';
  end if;

  if pg_catalog.strpos(v_c, v_q) > 0 then
    return 'substring';
  end if;

  -- Cheap reject before trigram: a 3+ letter query word must share a
  -- 2-letter start with some stored word. Stops unrelated names from
  -- paying for similarity on every archive row.
  if exists (
    select 1 from pg_catalog.unnest(v_qwords) qw where pg_catalog.length(qw) >= 3
  ) and not exists (
    select 1
    from pg_catalog.unnest(v_qwords) qw
    join pg_catalog.unnest(v_cwords) cw
      on pg_catalog.left(cw, 2) = pg_catalog.left(qw, 2)
    where pg_catalog.length(qw) >= 3
      and pg_catalog.length(cw) >= 2
  ) then
    return null;
  end if;

  if extensions.similarity(v_q, v_c) >= 0.4 then
    return 'similar';
  end if;
  return null;
end;
$$;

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
  while v_hops < 5 loop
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
  while v_hops < 5 loop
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

create or replace function public.crm_person_search(
  p_q text,
  p_limit integer default 20
)
returns table (
  result_group text,
  id text,
  title text,
  hit_date date,
  matched_on text,
  tier text,
  vessel_id uuid,
  vessel_key text,
  job_kind text,
  company text,
  old_id integer,
  app_id uuid,
  doc_kind text,
  outlook_query text,
  subtitle text
)
language plpgsql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $$
#variable_conflict use_column
declare
  v_uid uuid;
  v_lim integer := least(greatest(coalesce(p_limit, 20), 1), 50);
  v_raw text := pg_catalog.btrim(coalesce(p_q, ''));
  v_q text;
  v_hits integer := 0;
begin
  v_uid := (select auth.uid());
  if v_uid is null or not exists (
    select 1 from public.profiles p where p.id = v_uid
  ) then
    return;
  end if;

  if pg_catalog.length(v_raw) > 100 then
    return query select
      null::text, null::text, null::text, null::date,
      'Search text is too long; use 100 characters or fewer'::text,
      'no_match'::text,
      null::uuid, null::text, null::text, null::text, null::integer,
      null::uuid, null::text, null::text, null::text;
    return;
  end if;

  v_q := vessels.crm_person_norm(v_raw);
  if pg_catalog.length(v_q) < 2 then
    return;
  end if;

  return query
  with vessel_raw as (
    select
      vessels.crm_kept_vessel_id(vc.vessel_id) as kept_id,
      vc.contact_text,
      vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(vessels.crm_person_name_part(vc.contact_text))) as name_kind,
      vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(vessels.crm_person_company_part(vc.contact_text))) as company_kind,
      vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(vc.contact_text)) as full_kind
    from vessels.vessel_contact vc
  ),
  vessel_scored as (
    select
      r.kept_id,
      r.contact_text,
      case
        when r.name_kind in ('exact', 'prefix', 'substring') then r.name_kind
        when r.company_kind in ('exact', 'prefix', 'substring') then r.company_kind
        when r.full_kind in ('exact', 'prefix', 'substring') then r.full_kind
        when r.name_kind = 'similar' or r.company_kind = 'similar' or r.full_kind = 'similar' then 'similar'
        else null
      end as match_kind,
      case
        when r.name_kind in ('exact', 'prefix', 'substring') then 'Matched on contact name'
        when r.company_kind in ('exact', 'prefix', 'substring') then 'Matched on contact company'
        when r.full_kind in ('exact', 'prefix', 'substring') then 'Matched on contact name'
        else 'Did you mean — similar name'
      end as reason
    from vessel_raw r
  ),
  vessel_best as (
    select distinct on (s.kept_id)
      s.kept_id,
      s.contact_text,
      s.match_kind,
      s.reason
    from vessel_scored s
    where s.kept_id is not null
      and s.match_kind is not null
    order by s.kept_id,
      case s.match_kind
        when 'exact' then 1
        when 'prefix' then 2
        when 'substring' then 3
        else 4
      end,
      s.contact_text
  ),
  vessel_hits as (
    select
      'vessel'::text as result_group,
      v.id::text as id,
      v.name as title,
      v.last_contact as hit_date,
      case when b.match_kind = 'similar' then 'Did you mean — similar name' else b.reason end as matched_on,
      case when b.match_kind = 'similar' then 'did_you_mean' else 'match' end as tier,
      v.id as vessel_id,
      v.vessel_key,
      null::text as job_kind,
      null::text as company,
      null::integer as old_id,
      null::uuid as app_id,
      null::text as doc_kind,
      null::text as outlook_query,
      b.contact_text as subtitle
    from vessel_best b
    join vessels.vessel v on v.id = b.kept_id
  ),
  archive_sys as (
    select
      'job'::text as result_group,
      ('archive:systems:quote:' || q.old_id::text) as id,
      pg_catalog.concat_ws(' · ', 'Systems quote ' || coalesce(q.quote_number, q.old_id::text), q.customer) as title,
      q.quote_day as hit_date,
      case when m.match_kind = 'similar' then 'Did you mean — similar name' else 'Matched on quote contact (archive)' end as matched_on,
      case when m.match_kind = 'similar' then 'did_you_mean' else 'match' end as tier,
      null::uuid as vessel_id,
      null::text as vessel_key,
      'archive_quote'::text as job_kind,
      'systems'::text as company,
      q.old_id,
      null::uuid as app_id,
      null::text as doc_kind,
      null::text as outlook_query,
      q.contact as subtitle,
      m.match_kind
    from archive.sys_quotes q
    cross join lateral (
      select vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(q.contact)) as match_kind
    ) m
    where q.contact is not null
      and m.match_kind is not null
  ),
  archive_sol as (
    select
      'job'::text as result_group,
      ('archive:solutions:quote:' || q.old_id::text) as id,
      pg_catalog.concat_ws(' · ', 'Solutions quote ' || coalesce(q.quote_number, q.old_id::text), q.customer) as title,
      q.quote_day as hit_date,
      case when m.match_kind = 'similar' then 'Did you mean — similar name' else 'Matched on quote contact (archive)' end as matched_on,
      case when m.match_kind = 'similar' then 'did_you_mean' else 'match' end as tier,
      null::uuid as vessel_id,
      null::text as vessel_key,
      'archive_quote'::text as job_kind,
      'solutions'::text as company,
      q.old_id,
      null::uuid as app_id,
      null::text as doc_kind,
      null::text as outlook_query,
      q.contact as subtitle,
      m.match_kind
    from archive.sol_quotes q
    cross join lateral (
      select vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(q.contact)) as match_kind
    ) m
    where q.contact is not null
      and m.match_kind is not null
  ),
  app_customers as (
    select
      'job'::text as result_group,
      ('customer:' || k.id::text) as id,
      k.name as title,
      (k.updated_at at time zone 'America/Chicago')::date as hit_date,
      case when m.match_kind = 'similar' then 'Did you mean — similar name' else 'Matched on app contact name' end as matched_on,
      case when m.match_kind = 'similar' then 'did_you_mean' else 'match' end as tier,
      null::uuid as vessel_id,
      null::text as vessel_key,
      'app_customer'::text as job_kind,
      null::text as company,
      null::integer as old_id,
      k.id as app_id,
      null::text as doc_kind,
      null::text as outlook_query,
      c.contact_name as subtitle,
      m.match_kind
    from public.customers c
    join public.customers k on k.id = vessels.crm_kept_customer_id(c.id)
    cross join lateral (
      select vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(c.contact_name)) as match_kind
    ) m
    where c.contact_name is not null
      and m.match_kind is not null
  ),
  app_quotes as (
    select
      'job'::text as result_group,
      ('quote:' || q.id::text) as id,
      pg_catalog.concat_ws(' · ', 'Quote ' || coalesce(q.number, ''), q.customer_name) as title,
      coalesce(q.quote_date, (q.created_at at time zone 'America/Chicago')::date) as hit_date,
      case when m.match_kind = 'similar' then 'Did you mean — similar name' else 'Matched on quote contact (app)' end as matched_on,
      case when m.match_kind = 'similar' then 'did_you_mean' else 'match' end as tier,
      null::uuid as vessel_id,
      null::text as vessel_key,
      'app_quote'::text as job_kind,
      null::text as company,
      null::integer as old_id,
      q.id as app_id,
      null::text as doc_kind,
      null::text as outlook_query,
      q.contact_name as subtitle,
      m.match_kind
    from public.quotes q
    cross join lateral (
      select vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(q.contact_name)) as match_kind
    ) m
    where q.contact_name is not null
      and m.match_kind is not null
  ),
  app_invoices as (
    select
      'job'::text as result_group,
      ('invoice:' || i.id::text) as id,
      pg_catalog.concat_ws(' · ', 'Invoice ' || coalesce(i.number, ''), i.customer_name) as title,
      coalesce(i.invoice_date, (i.approved_at at time zone 'America/Chicago')::date) as hit_date,
      case when m.match_kind = 'similar' then 'Did you mean — similar name' else 'Matched on invoice contact (app)' end as matched_on,
      case when m.match_kind = 'similar' then 'did_you_mean' else 'match' end as tier,
      null::uuid as vessel_id,
      null::text as vessel_key,
      'app_invoice'::text as job_kind,
      null::text as company,
      null::integer as old_id,
      coalesce(i.quote_id, i.id) as app_id,
      null::text as doc_kind,
      null::text as outlook_query,
      i.contact_name as subtitle,
      m.match_kind
    from public.invoices i
    cross join lateral (
      select vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(i.contact_name)) as match_kind
    ) m
    where i.contact_name is not null
      and m.match_kind is not null
  ),
  job_hits as (
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle, match_kind
    from archive_sys
    union all
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle, match_kind
    from archive_sol
    union all
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle, match_kind
    from app_customers
    union all
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle, match_kind
    from app_quotes
    union all
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle, match_kind
    from app_invoices
  ),
  email_hits as (
    select
      'email'::text as result_group,
      d.id::text as id,
      coalesce(d.title, 'Outlook email') as title,
      d.doc_date as hit_date,
      case when m.match_kind = 'similar' then 'Did you mean — similar name' else 'Matched on sender company' end as matched_on,
      case when m.match_kind = 'similar' then 'did_you_mean' else 'match' end as tier,
      vessels.crm_kept_vessel_id(vd.vessel_id) as vessel_id,
      kv.vessel_key,
      null::text as job_kind,
      null::text as company,
      null::integer as old_id,
      d.id as app_id,
      d.doc_kind,
      d.outlook_query as outlook_query,
      d.sender_company as subtitle,
      m.match_kind
    from vessels.document d
    cross join lateral (
      select vessels.crm_person_match_kind(v_q, vessels.crm_person_norm(d.sender_company)) as match_kind
    ) m
    left join lateral (
      select x.vessel_id
      from vessels.vessel_document x
      where x.document_id = d.id
      order by x.vessel_id
      limit 1
    ) vd on true
    left join vessels.vessel kv on kv.id = vessels.crm_kept_vessel_id(vd.vessel_id)
    where d.doc_kind = 'outlook_only'
      and d.sender_company is not null
      and m.match_kind is not null
  ),
  all_hits as (
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle,
           case
             when tier = 'did_you_mean' then 4
             else 1
           end as tier_rank
    from vessel_hits
    union all
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle,
           case match_kind
             when 'exact' then 1
             when 'prefix' then 2
             when 'substring' then 3
             else 4
           end as tier_rank
    from job_hits
    union all
    select result_group, id, title, hit_date, matched_on, tier, vessel_id, vessel_key,
           job_kind, company, old_id, app_id, doc_kind, outlook_query, subtitle,
           case match_kind
             when 'exact' then 1
             when 'prefix' then 2
             when 'substring' then 3
             else 4
           end as tier_rank
    from email_hits
  ),
  ranked as (
    select
      h.*,
      pg_catalog.row_number() over (
        partition by h.result_group, h.tier
        order by h.tier_rank, h.hit_date desc nulls last, h.title, h.id
      ) as rn
    from all_hits h
  )
  select
    r.result_group, r.id,
    vessels.mask_contact_text(r.title, 2000) as title,
    r.hit_date, r.matched_on, r.tier,
    r.vessel_id, r.vessel_key, r.job_kind, r.company, r.old_id, r.app_id,
    r.doc_kind,
    vessels.mask_contact_text(r.outlook_query, 2000) as outlook_query,
    vessels.mask_contact_text(r.subtitle, 2000) as subtitle
  from ranked r
  where r.rn <= v_lim
  order by
    case r.tier when 'match' then 0 else 1 end,
    case r.result_group when 'vessel' then 1 when 'job' then 2 when 'email' then 3 else 4 end,
    r.tier_rank,
    r.hit_date desc nulls last,
    r.title,
    r.id;

  get diagnostics v_hits = row_count;
  if v_hits = 0 then
    return query select
      null::text, null::text, null::text, null::date,
      'No match'::text,
      'no_match'::text,
      null::uuid, null::text, null::text, null::text, null::integer,
      null::uuid, null::text, null::text, null::text;
  end if;
end;
$$;

revoke execute on function vessels.crm_person_norm(text) from public, anon, service_role;
grant execute on function vessels.crm_person_norm(text) to authenticated;
revoke execute on function vessels.crm_person_name_part(text) from public, anon, service_role;
grant execute on function vessels.crm_person_name_part(text) to authenticated;
revoke execute on function vessels.crm_person_company_part(text) from public, anon, service_role;
grant execute on function vessels.crm_person_company_part(text) to authenticated;
revoke execute on function vessels.crm_person_match_kind(text, text) from public, anon, service_role;
grant execute on function vessels.crm_person_match_kind(text, text) to authenticated;
revoke execute on function vessels.crm_kept_vessel_id(uuid) from public, anon, service_role;
grant execute on function vessels.crm_kept_vessel_id(uuid) to authenticated;
revoke execute on function vessels.crm_kept_customer_id(uuid) from public, anon, service_role;
grant execute on function vessels.crm_kept_customer_id(uuid) to authenticated;

revoke execute on function public.crm_person_search(text, integer) from public, anon, service_role;
grant execute on function public.crm_person_search(text, integer) to authenticated;

notify pgrst, 'reload schema';

commit;

-- Read-only after-check. Expect 1 row:
--   crm_person_search, prosecdef=false, anon=false, service_role=false,
--   authenticated=true, search_path=pg_catalog, pg_temp, new_tables=0
select
  p.proname,
  p.prosecdef,
  has_function_privilege('anon', p.oid, 'execute') as anon_exec,
  has_function_privilege('service_role', p.oid, 'execute') as service_exec,
  has_function_privilege('authenticated', p.oid, 'execute') as auth_exec,
  p.proconfig,
  (select count(*) from pg_catalog.pg_class c
     join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'r' and c.relname like 'crm_%') as new_tables
from pg_catalog.pg_proc p
join pg_catalog.pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'crm_person_search';
