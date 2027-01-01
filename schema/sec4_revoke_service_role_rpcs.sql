-- SEC4: revoke service_role EXECUTE on the 8 shop RPCs guarded by sec3.
-- Supabase grants service_role EXECUTE on new public functions by default.
-- The original migrations revoked PUBLIC and anon only.
-- Run after schema/sec3_staff_rpcs_storage.sql. Safe to run more than once.
-- Changes only these 8 grants. Authenticated staff keep EXECUTE.
-- After-check: schema/sec3_staff_rpcs_storage_after_check.sql (read-only).
--   Before sec4: 8|8|0|4|4|0|t|t
--   After sec4:  8|8|8|4|4|0|t|t
-- Rollback: schema/sec4_revoke_service_role_rpcs_rollback.sql (sec4 first, then sec3, then sec2).

begin;

revoke execute on function
  public.shop_approve_invoice(uuid),
  public.shop_make_quote_from_web_request(uuid, text, jsonb, jsonb),
  public.shop_next_doc_number(text),
  public.shop_save_new_quote(text, jsonb, jsonb),
  public.shop_save_po(uuid, text, jsonb, jsonb),
  public.shop_save_quote(uuid, jsonb, jsonb),
  public.shop_set_po_status(uuid, text),
  public.shop_commit_qty(uuid, text, numeric, text, text)
from service_role;

commit;
