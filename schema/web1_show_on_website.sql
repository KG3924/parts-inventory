-- Website prep on parts. Additive only. Safe to run more than once.
-- Adds staff-only columns, a private photo bucket, and signed-in storage policies.
-- Does not grant anon, does not make a public view, and does not change stock, prices, labels, or inactive parts.
-- Run once after this build is on Pages and every phone has hard-refreshed.

begin;

alter table public.inventory add column if not exists show_on_website boolean not null default false;
alter table public.inventory add column if not exists web_description text;
alter table public.inventory add column if not exists web_fits text;
alter table public.inventory add column if not exists web_lead_time text;
alter table public.inventory add column if not exists web_photo_path text;
alter table public.inventory add column if not exists show_photo_on_website boolean not null default false;

comment on column public.inventory.show_on_website is
  'Staff tick: prepare this part for the future website. Off by default. Nothing is public yet.';
comment on column public.inventory.web_description is
  'Customer-facing website description. Separate from internal notes.';
comment on column public.inventory.web_fits is
  'Machine models this part fits, free text for the future website.';
comment on column public.inventory.web_lead_time is
  'Typical supplier lead time for the future website, for example 4 weeks.';
comment on column public.inventory.web_photo_path is
  'Path of the part photo in the private part-photos storage bucket.';
comment on column public.inventory.show_photo_on_website is
  'Staff tick: show this part photo on the future website. Off by default. A saved photo can stay staff-only.';

create index if not exists inventory_show_on_website_idx
  on public.inventory (show_on_website)
  where show_on_website = true;

-- Existing inventory grants stay as they are. New columns inherit the table grants.
-- Confirm anon still has no grant on inventory.
revoke all on table public.inventory from anon;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'part-photos',
  'part-photos',
  false,
  5242880,
  array['image/jpeg']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "shop read part photos" on storage.objects;
drop policy if exists "shop insert part photos" on storage.objects;
drop policy if exists "shop update part photos" on storage.objects;
drop policy if exists "shop delete part photos" on storage.objects;

create policy "shop read part photos"
  on storage.objects for select to authenticated
  using (bucket_id = 'part-photos');

create policy "shop insert part photos"
  on storage.objects for insert to authenticated
  with check (bucket_id = 'part-photos');

create policy "shop update part photos"
  on storage.objects for update to authenticated
  using (bucket_id = 'part-photos')
  with check (bucket_id = 'part-photos');

create policy "shop delete part photos"
  on storage.objects for delete to authenticated
  using (bucket_id = 'part-photos');

-- No anon policies on part photos. The bucket stays private.

commit;
notify pgrst, 'reload schema';

-- Read-only checks
select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public' and table_name = 'inventory'
  and column_name in ('show_on_website', 'show_photo_on_website', 'web_description', 'web_fits', 'web_lead_time', 'web_photo_path')
order by column_name;

select show_on_website, count(*) as parts
from public.inventory
group by show_on_website
order by show_on_website;

select show_photo_on_website, count(*) as parts
from public.inventory
group by show_photo_on_website
order by show_photo_on_website;

select id, name, public, file_size_limit, allowed_mime_types
from storage.buckets
where id = 'part-photos';

select policyname, cmd, roles
from pg_policies
where schemaname = 'storage' and tablename = 'objects'
  and policyname like 'shop % part photos'
order by policyname;

select grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public' and table_name = 'inventory'
order by grantee, privilege_type;
