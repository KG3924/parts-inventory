-- =============================================================================
-- DO NOT RUN until website launch.
--
-- This is the only file that lets the public catalog be read with the public key.
-- Running it early would let unsigned visitors read storefront_parts.
-- It still does not grant inventory, quote requests, cost, or stock counts.
--
-- Run this only when the public website is ready to show spare parts.
-- Safe to run more than once.
-- =============================================================================

grant select on table public.storefront_parts to anon;

notify pgrst, 'reload schema';

-- Read-only check: public can read the catalog view, and still cannot read shop tables.
select
  has_table_privilege('anon', 'public.storefront_parts', 'SELECT') as anon_can_read_catalog,
  has_table_privilege('anon', 'public.inventory', 'SELECT') as anon_can_read_inventory,
  has_table_privilege('anon', 'public.web_quote_requests', 'SELECT') as anon_can_read_requests;
