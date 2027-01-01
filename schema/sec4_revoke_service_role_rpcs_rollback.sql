-- Rollback of schema/sec4_revoke_service_role_rpcs.sql.
-- Restores service_role EXECUTE on the 8 shop RPCs. Safe to run more than once.
-- The sec3 staff checks remain. After-check returns to 8|8|0|4|4|0|t|t.
-- Rollback order: sec4, then sec3, then sec2.

begin;

grant execute on function
  public.shop_approve_invoice(uuid),
  public.shop_make_quote_from_web_request(uuid, text, jsonb, jsonb),
  public.shop_next_doc_number(text),
  public.shop_save_new_quote(text, jsonb, jsonb),
  public.shop_save_po(uuid, text, jsonb, jsonb),
  public.shop_save_quote(uuid, jsonb, jsonb),
  public.shop_set_po_status(uuid, text),
  public.shop_commit_qty(uuid, text, numeric, text, text)
to service_role;

commit;
