#!/bin/sh
# Throwaway local Postgres only. Builds a database from the repo schema files
# and runs the CRM C1 tests. Does not connect to Supabase.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
DB=${CRM1_TEST_DB:-zz_crm1_test}
PORT=${PGPORT:-5432}

cd "$ROOT"
dropdb --if-exists -p "$PORT" "$DB"
createdb -p "$PORT" "$DB"
psql -p "$PORT" -v ON_ERROR_STOP=1 -d "$DB" -f schema/tests/crm1_bootstrap.sql >/dev/null

for f in \
  schema/quotes_phase1.sql \
  schema/quotes_phase2.sql \
  schema/inventory_costing.sql \
  schema/auth_lock_after_merge.sql \
  schema/a1_stock_doc_referee.sql \
  schema/a2_approve_invoice.sql \
  schema/c1_customer_list.sql \
  schema/vd1_void_invoice.sql \
  schema/cl2_customer_carry.sql \
  schema/co1_company_numbering.sql \
  schema/po5_saved_pos.sql \
  schema/archive_v1.sql \
  schema/ves1_vessels.sql \
  schema/ves2_import.sql \
  schema/ves3_refs.sql \
  schema/ves4_aliases_parts.sql \
  schema/ves5_search.sql \
  schema/ves6_search_fixes.sql \
  schema/ves7_detail.sql \
  schema/ves8_documents.sql \
  schema/ves8b_mapping_masking.sql \
  schema/ves9_outlook.sql \
  schema/ves10_refresh.sql \
  schema/ves10b_labels.sql \
  schema/crm1_followup.sql
do
  psql -p "$PORT" -v ON_ERROR_STOP=1 -d "$DB" -f "$f" >/dev/null
done

PGOPTIONS='-c ves.local_test=yes' psql -p "$PORT" -v ON_ERROR_STOP=1 -d "$DB" -f schema/crm1_followup_after_check.sql
PGOPTIONS='-c ves.local_test=yes' psql -p "$PORT" -v ON_ERROR_STOP=1 -d "$DB" -f schema/tests/crm1_followup.test.sql
echo "CRM C1 local tests finished."
