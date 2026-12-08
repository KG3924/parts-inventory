#!/bin/sh
# PO5 concurrency. Throwaway Postgres only. Drops the database when it finishes.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
DB=po5_conc_$$
PSQL="sudo -u postgres psql -d $DB -v ON_ERROR_STOP=1 -X -q"
cleanup() { sudo -u postgres dropdb --if-exists "$DB" >/dev/null 2>&1 || true; }
trap cleanup EXIT
sudo -u postgres createdb "$DB"
run() { $PSQL -f "$ROOT/$1"; }
run schema/tests/sv1_save_quote.test.sql
run schema/quotes_phase1.sql
run schema/quotes_phase2.sql
run schema/inventory_costing.sql
run schema/auth_lock_after_merge.sql
run schema/archive_v1.sql
run schema/a1_stock_doc_referee.sql
run schema/a2_approve_invoice.sql
run schema/a2_4_void_quote_approve_lock.sql
run schema/a2_4b_void_quote_final.sql
run schema/a2_6_freeze_approved_invoice.sql
run schema/r1_round1_guards.sql
run schema/b038_part_delete_guard.sql
run schema/c1_customer_list.sql
run schema/co1_company_numbering.sql
run schema/vd1_void_invoice.sql
run schema/cl2_customer_carry.sql
run schema/co1_cutover_reset.sql
run schema/bl3a_find_by_part.sql
run schema/ql1_lock_quote_lines.sql
run schema/sv1_save_quote.sql
run schema/po5_saved_pos.sql

UID_VALUE=33333333-3333-4333-8333-333333333333
SAME=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
ONE=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb
TWO=cccccccc-cccc-4ccc-8ccc-cccccccccccc
LINE='[{"name":"ZZ Smoke item","qty":1,"unit_price":1}]'

$PSQL <<SQL
insert into auth.users (id, email) values ('$UID_VALUE', 'zz-staff@example.test');
insert into public.profiles (id, full_name, email)
values ('$UID_VALUE', 'ZZ Staff', 'zz-staff@example.test');
SQL

sql_save() {
  id=$1
  who=$2
  extra=$3
  cat <<SQL
begin;
select set_config('request.jwt.claim.sub', '$UID_VALUE', true);
select public.shop_save_po(
  '$id'::uuid,
  'S',
  jsonb_build_object('po_date', '2026-12-08', 'recipient', '$who'),
  '$LINE'::jsonb);
$extra
commit;
SQL
}

sql_save "$SAME" "ZZ Smoke A" "select pg_sleep(3);" > /tmp/po5_a.sql
sql_save "$SAME" "ZZ Smoke B" "" > /tmp/po5_b.sql
$PSQL -f /tmp/po5_a.sql > /tmp/po5_a.out 2>&1 &
pid_a=$!
sleep 1
$PSQL -f /tmp/po5_b.sql > /tmp/po5_b.out 2>&1 &
pid_b=$!
wait "$pid_a"
wait "$pid_b"

$PSQL <<'SQL'
do $$
declare n integer; v integer; who text;
begin
  select count(*), max(recipient) into n, who from public.purchase_orders;
  select last_value into v from public.shop_counters where counter = 'P-S';
  if n is distinct from 1 or v is distinct from 1 or who is distinct from 'ZZ Smoke B' then
    raise exception 'FAIL same id: rows % counter % recipient %', n, v, who;
  end if;
  raise notice 'PASS same id waited and updated one row';
end $$;
SQL

sql_save "$ONE" "ZZ Smoke One" "" > /tmp/po5_one.sql
sql_save "$TWO" "ZZ Smoke Two" "" > /tmp/po5_two.sql
$PSQL -f /tmp/po5_one.sql > /tmp/po5_one.out 2>&1 &
pid_one=$!
$PSQL -f /tmp/po5_two.sql > /tmp/po5_two.out 2>&1 &
pid_two=$!
wait "$pid_one"
wait "$pid_two"

$PSQL <<'SQL'
do $$
declare n integer; v integer;
begin
  select count(*) into n from public.purchase_orders
    where id in ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc');
  select last_value into v from public.shop_counters where counter = 'P-S';
  if n is distinct from 2 or v is distinct from 3 then
    raise exception 'FAIL two ids: rows % counter %', n, v;
  end if;
  if (select count(distinct number) from public.purchase_orders) is distinct from 3 then
    raise exception 'FAIL duplicate numbers';
  end if;
  raise notice 'PASS two new ids took the next two numbers';
end $$;
SQL

echo PO5_CONCURRENCY_OK
