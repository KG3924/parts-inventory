import assert from "node:assert/strict";
import test from "node:test";
import {
  buildReviewRows,
  filterReviewRows,
  isPartActive,
  isPartInactive,
  lookbackStart,
  missingInactiveColumn,
  printableLabelIds,
  shelfCountText,
  shortDay,
  sortReviewRows,
  undoIds,
  visibleParts
} from "../src/inactive.js";
import { groupByAreaThenShelf } from "../src/shelves.js";

const zz = [
  { id: "a", name: "ZZ Blade 10in", part_number: "ZZ-10", area: null, location: null, qty: 0, qty_used: 0, is_active: true },
  { id: "b", name: "ZZ Blade 12in", part_number: "ZZ-12", area: "Parts Room", location: "ZZ-A1", qty: 2, qty_used: 0, is_active: true },
  { id: "c", name: "ZZ Motor 24V", part_number: "ZZ-M", area: "Mezzanine", location: null, qty: 1, qty_used: 0, is_active: true },
  { id: "d", name: "ZZ Off shelf", part_number: "ZZ-OFF", area: "Parts Room", location: "ZZ-A1", qty: 0, qty_used: 0, is_active: false }
];

test("a missing is_active property is active, and only false is inactive", () => {
  assert.equal(isPartActive({ name: "ZZ Blade 10in" }), true);
  assert.equal(isPartActive({ is_active: true }), true);
  assert.equal(isPartInactive({ is_active: false }), true);
  assert.equal(isPartActive({ is_active: false }), false);
});

test("hidden by default, and shown inactive parts come last", () => {
  const hidden = visibleParts(zz, false).map(row => row.id);
  assert.deepEqual(hidden, ["a", "b", "c"]);
  const shown = visibleParts(zz, true).map(row => row.id);
  assert.deepEqual(shown, ["a", "b", "c", "d"]);
});

test("shelf and no-shelf counts leave inactive parts out", () => {
  const active = zz.filter(isPartActive);
  const grouped = groupByAreaThenShelf(active);
  const room = grouped.areas.find(area => area.name === "Parts Room");
  assert.equal(room.shelves.find(shelf => shelf.code === "ZZ-A1").count, 1);
  const mez = grouped.areas.find(area => area.name === "Mezzanine");
  assert.equal(mez.none, 1);
  const none = grouped.areas.find(area => area.name === "No area");
  assert.equal(none.none, 1);
  assert.equal(shelfCountText(1, 1), "1 +1 inactive");
  assert.equal(shelfCountText(2, 0), "2");
});

test("default review lists no-shelf active parts and not the shelved part", () => {
  const rows = buildReviewRows({ items: zz, countStart: "2026-12-21", lookback: 12, today: "2026-12-23" });
  const shown = sortReviewRows(filterReviewRows(rows, { shelf: "none", state: "active", noAreaOnly: false }));
  assert.deepEqual(shown.map(row => row.item.name), ["ZZ Blade 10in", "ZZ Motor 24V"]);
  const both = sortReviewRows(filterReviewRows(rows, { shelf: "both", state: "active" }));
  assert.equal(both[both.length - 1].item.name, "ZZ Blade 12in");
  const noArea = filterReviewRows(rows, { shelf: "both", state: "all", noAreaOnly: true });
  assert.deepEqual(noArea.map(row => row.item.name), ["ZZ Blade 10in"]);
});

test("review order and reason tags", () => {
  const rows = sortReviewRows(buildReviewRows({
    items: zz.filter(isPartActive),
    adjustments: [{ inventory_id: "b", action: "set_qty", created_at: "2026-12-22T12:00:00Z" }],
    countStart: "2026-12-21",
    lookback: 12,
    today: "2026-12-23"
  }));
  assert.equal(rows[0].item.name, "ZZ Blade 10in");
  assert.ok(rows[0].tags.includes("No shelf"));
  assert.ok(rows[0].tags.includes("No area"));
  assert.ok(rows[0].tags.includes("Zero on hand"));
  assert.ok(rows[0].tags.includes("Not counted"));
  assert.ok(rows[0].tags.includes("No activity 12 mo"));
  const motor = rows.find(row => row.item.name === "ZZ Motor 24V");
  assert.ok(motor.tags.includes("No shelf"));
  assert.equal(motor.tags.includes("No area"), false);
});

test("lookback boundary counts the start day and skips the day before", () => {
  const start = lookbackStart(12, "2026-12-23");
  assert.equal(start, "2025-12-23");
  const rows = buildReviewRows({
    items: [zz[0]],
    quotes: [
      { id: "q1", status: "sent", quote_date: "2025-12-23" },
      { id: "q2", status: "sent", quote_date: "2025-12-22" },
      { id: "q3", status: "void", quote_date: "2026-12-01" }
    ],
    quoteLines: [
      { inventory_id: "a", quote_id: "q1" },
      { inventory_id: "a", quote_id: "q2" },
      { inventory_id: "a", quote_id: "q3" }
    ],
    lookback: 12,
    today: "2026-12-23",
    countStart: "2026-12-21"
  });
  assert.equal(rows[0].quotes.count, 1);
});

test("a date-only count start stays on that calendar day", () => {
  assert.equal(shortDay("2026-12-21"), "Dec 21");
});

test("missingInactiveColumn ignores an error that names another column", () => {
  assert.equal(missingInactiveColumn({ code: "PGRST204", message: "Could not find the 'is_active' column" }), true);
  assert.equal(missingInactiveColumn({ code: "42703", message: "column inventory.inactive_at does not exist" }), true);
  assert.equal(missingInactiveColumn({ code: "PGRST204", message: "Could not find the 'area' column" }), false);
  assert.equal(missingInactiveColumn({ code: "PGRST204", message: "Could not find the 'vendor_part_number' column" }), false);
  assert.equal(missingInactiveColumn({ code: "PGRST204", message: "Could not find the 'notes' column" }), false);
  assert.equal(missingInactiveColumn({ message: "network down" }), false);
});

test("undo changes only ids that action changed and that are still in that state", () => {
  const items = [
    { id: "1", is_active: false },
    { id: "2", is_active: true },
    { id: "3", is_active: false }
  ];
  assert.deepEqual(undoIds(["1", "2"], items, true), ["1"]);
  assert.deepEqual(undoIds(["1"], items, false), []);
});

test("printed labels leave inactive parts out", () => {
  assert.deepEqual(printableLabelIds(["a", "d"], zz), ["a"]);
});
