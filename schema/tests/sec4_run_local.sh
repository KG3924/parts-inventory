#!/usr/bin/env bash
# Throwaway local Postgres only. Does not connect to Supabase.
# Usage: PGHOST=... PGUSER=... bash schema/tests/sec4_run_local.sh
# Creates sec4_local_sec3 and sec4_local_sec4 and drops only the databases it created.
set -euo pipefail
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

PRE=(schema/tests/sec_bootstrap.sql schema/quotes_phase1.sql schema/quotes_phase2.sql schema/inventory_costing.sql schema/inactive_parts.sql schema/pn1_part_number_unique.sql schema/sg1_vendor_part_number.sql schema/sg2_area_shelf.sql schema/bin1_inventory_bin.sql schema/auth_lock_after_merge.sql schema/sec1_sign_in_lookup.sql schema/set_staff_password.sql schema/archive_v1.sql schema/a1_stock_doc_referee.sql schema/a2_approve_invoice.sql schema/a2_4_void_quote_approve_lock.sql schema/a2_4b_void_quote_final.sql schema/a2_6_freeze_approved_invoice.sql schema/r1_round1_guards.sql schema/b038_part_delete_guard.sql schema/c1_customer_list.sql schema/co1_company_numbering.sql schema/vd1_void_invoice.sql schema/cl2_customer_carry.sql schema/co1_cutover_reset.sql schema/bl3a_find_by_part.sql schema/ql1_lock_quote_lines.sql schema/sv1_save_quote.sql schema/po5_saved_pos.sql schema/po7_stock_line_vendor.sql schema/web1_show_on_website.sql schema/web2_storefront_pilot.sql schema/web3_storefront_hardening.sql schema/ves1_vessels.sql schema/ves2_import.sql schema/ves3_refs.sql schema/ves4_aliases_parts.sql schema/ves5_search.sql schema/ves6_search_fixes.sql schema/ves7_detail.sql schema/ves8_documents.sql schema/ves8b_mapping_masking.sql schema/ves9_outlook.sql schema/ves10_refresh.sql schema/ves10b_labels.sql schema/ves10c_qa_fixes.sql schema/ves10d_retire_legacy.sql schema/ves10e_drop_unused_indexes.sql schema/sec2_staff_gate.sql)
POST=(schema/sec3_staff_rpcs_storage.sql schema/crm1_followup.sql schema/crm3_person_search.sql schema/crm1b_followup_perf.sql)

CURRENT_DB=""
ERR_FILE=$(mktemp)
cleanup() {
  if [ -n "$CURRENT_DB" ]; then dropdb "$CURRENT_DB"; CURRENT_DB=""; fi
  rm -f "$ERR_FILE"
}
trap cleanup EXIT

load() {
  local f
  for f in "$@"; do
    if ! psql -d "$CURRENT_DB" -X -q -v ON_ERROR_STOP=1 -f "$f" >/dev/null 2>"$ERR_FILE"; then
      cat "$ERR_FILE" >&2
      echo "Failed loading $f" >&2
      return 1
    fi
  done
}

for test in sec3 sec4; do
  db="sec4_local_$test"
  createdb "$db"
  CURRENT_DB="$db"
  load "${PRE[@]}"
  if [ "$test" = sec4 ]; then
    load "${POST[@]}"
    sql=schema/tests/sec4_revoke_service_role_rpcs.test.sql
  else
    sql=schema/tests/sec3_staff_rpcs_storage.test.sql
  fi
  echo "Running $sql on $db"
  psql -d "$db" -X -q -v ON_ERROR_STOP=1 -f "$sql" >/dev/null
  dropdb "$CURRENT_DB"
  CURRENT_DB=""
done
