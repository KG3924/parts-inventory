import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  VALUATION_COLUMNS,
  COLUMNS_KEY,
  defaultColumnIds,
  parseColumnPrefs,
  serializeColumnPrefs,
  isExcludedFromValue,
  partLineValue,
  inventoryAtCost,
  exclusionReasons,
  isStarred,
  partStatusLabel,
  filterValuationItems,
  sortValuationItems,
  buildValuationReport,
  valuationScreenHtml,
  valuationPrintHtml,
  valuationPrintPageCss,
  chicagoPrintedAt
} from "../src/valuation-report.js";

const html = readFileSync(fileURLToPath(new URL("../index.html", import.meta.url)), "utf8");
const labelsSrc = readFileSync(fileURLToPath(new URL("../src/label-css.js", import.meta.url)), "utf8");

const zz = [
  {
    id: "a",
    name: "ZZ Blade 10in",
    part_number: "ZZ-10",
    vendor_part_number: "ZZ-V-10",
    source: "Wynn",
    category: "Blade",
    area: "Mezzanine",
    location: "ZZ-A1",
    qty: 2,
    qty_used: 1,
    list_price: 10,
    buy_price: 6,
    is_active: true,
    exclude_from_valuation: false
  },
  {
    id: "b",
    name: "ZZ Motor 24V",
    part_number: "ZZ-M",
    vendor_part_number: "ZZ-V-M",
    source: "Alu Design",
    category: "Motor",
    area: "Parts Room",
    location: "ZZ-B2",
    qty: 3,
    qty_used: 0,
    list_price: 40,
    buy_price: 12,
    is_active: false,
    exclude_from_valuation: false
  },
  {
    id: "c",
    name: "ZZ Consignment hose",
    part_number: "ZZ-H",
    vendor_part_number: "ZZ-V-H",
    source: "Wynn",
    category: "Hose",
    area: "Mezzanine",
    location: "ZZ-A2",
    qty: 4,
    qty_used: 0,
    list_price: 8,
    buy_price: 5,
    is_active: true,
    exclude_from_valuation: true
  },
  {
    id: "d",
    name: "ZZ No buy",
    part_number: "ZZ-NB",
    vendor_part_number: "",
    source: "FFS",
    category: "Misc",
    area: null,
    location: null,
    qty: 5,
    qty_used: 0,
    list_price: null,
    buy_price: null,
    is_active: true,
    exclude_from_valuation: false
  },
  {
    id: "e",
    name: "ZZ Used only",
    part_number: "ZZ-U",
    vendor_part_number: "ZZ-V-U",
    source: "Wynn",
    category: "Blade",
    area: "Parts Room",
    location: "ZZ-B2",
    qty: 0,
    qty_used: 7,
    list_price: 9,
    buy_price: 4,
    is_active: true,
    exclude_from_valuation: false
  }
];

function existingInventoryAtCost(items) {
  let cost = 0;
  (items || []).forEach(i => {
    if (i && (i.exclude_from_valuation === true || i.exclude_from_valuation === "true")) return;
    cost += (i.qty || 0) * (Number(i.buy_price) || 0);
  });
  return cost;
}

test("default columns include every requested field", () => {
  const ids = defaultColumnIds();
  assert.deepEqual(ids, VALUATION_COLUMNS.map(c => c.id));
  assert.deepEqual(ids, [
    "name",
    "part_number",
    "vendor_part_number",
    "source",
    "category",
    "area",
    "shelf",
    "qty",
    "qty_used",
    "list_price",
    "buy_price",
    "status"
  ]);
});

test("column prefs remember a subset and fall back to all", () => {
  assert.equal(COLUMNS_KEY, "inv_valuation_report_columns");
  assert.deepEqual(parseColumnPrefs(null), defaultColumnIds());
  assert.deepEqual(parseColumnPrefs("not-json"), defaultColumnIds());
  const saved = serializeColumnPrefs(["name", "part_number", "buy_price"]);
  assert.deepEqual(parseColumnPrefs(saved), ["name", "part_number", "buy_price"]);
  assert.deepEqual(parseColumnPrefs(serializeColumnPrefs([])), defaultColumnIds());
});

test("turning a column off hides it on screen and in print", () => {
  const report = buildValuationReport(zz, { columns: ["name", "part_number", "status"] });
  const screen = valuationScreenHtml(report);
  const print = valuationPrintHtml(report, { printedAt: "2026-12-22T21:05:00.000Z" });
  const screenHead = screen.slice(screen.indexOf("<thead>"), screen.indexOf("</thead>"));
  const printHead = print.slice(print.indexOf("<thead>"), print.indexOf("</thead>"));
  assert.match(screenHead, /Part name/);
  assert.match(screenHead, /Part #/);
  assert.equal(screenHead.includes("Vendor part #"), false);
  assert.equal(screenHead.includes("Buy price"), false);
  assert.match(printHead, /Part name/);
  assert.equal(printHead.includes("Vendor part #"), false);
  assert.match(screen, /ZZ Blade 10in/);
  assert.match(screen, /Line value/);
});

test("active, inactive, and both filters keep one line per part", () => {
  const both = filterValuationItems(zz, { status: "both" });
  const active = filterValuationItems(zz, { status: "active" });
  const inactive = filterValuationItems(zz, { status: "inactive" });
  assert.equal(both.length, 5);
  assert.deepEqual(active.map(i => i.id), ["a", "c", "d", "e"]);
  assert.deepEqual(inactive.map(i => i.id), ["b"]);
  const report = buildValuationReport(zz, { status: "both" });
  assert.equal(report.rows.length, 5);
  assert.equal(new Set(report.rows.map(r => r.id)).size, 5);
  assert.equal(partStatusLabel(zz[0]), "Active");
  assert.equal(partStatusLabel(zz[1]), "Inactive");
});

test("inactive parts with stock stay in the valuation total", () => {
  const report = buildValuationReport(zz, { status: "both" });
  const motor = report.rows.find(r => r.id === "b");
  assert.equal(motor.status, "Inactive");
  assert.equal(motor.lineValue, 36);
  assert.equal(motor.starred, false);
  assert.equal(report.total, existingInventoryAtCost(zz));
});

test("excluded and $0 parts get an asterisk with the reason", () => {
  assert.equal(isExcludedFromValue(zz[2]), true);
  assert.deepEqual(exclusionReasons(zz[2]), ["Excluded from valuation"]);
  assert.equal(isStarred(zz[2]), true);
  assert.equal(partLineValue(zz[2]), 0);
  assert.deepEqual(exclusionReasons(zz[3]), ["No buy price"]);
  assert.equal(isStarred(zz[3]), true);
  assert.equal(partLineValue(zz[3]), 0);
  assert.deepEqual(exclusionReasons(zz[4]), ["No new stock"]);
  assert.equal(isStarred(zz[4]), true);
  assert.equal(partLineValue(zz[4]), 0);
  assert.equal(isStarred(zz[0]), false);
  const report = buildValuationReport(zz, { status: "both" });
  const screen = valuationScreenHtml(report);
  assert.match(screen, /ZZ Consignment hose \*/);
  assert.match(screen, /ZZ No buy \*/);
  assert.match(screen, /ZZ Used only \*/);
  assert.equal(screen.includes("ZZ Blade 10in *"), false);
  assert.match(screen, /\* Not in the Inventory at Cost total/);
  assert.match(screen, /Excluded from valuation/);
  assert.match(screen, /No buy price/);
  assert.match(screen, /No new stock/);
});

test("unfiltered total matches the existing Inventory at Cost number", () => {
  const report = buildValuationReport(zz, { status: "both" });
  assert.equal(inventoryAtCost(zz), existingInventoryAtCost(zz));
  assert.equal(report.total, existingInventoryAtCost(zz));
  assert.equal(report.shopTotal, existingInventoryAtCost(zz));
  assert.equal(report.total, 2 * 6 + 3 * 12);
});

test("source and area filters keep the same line math", () => {
  const wynn = buildValuationReport(zz, { status: "both", source: "Wynn" });
  assert.deepEqual(wynn.rows.map(r => r.id).sort(), ["a", "c", "e"]);
  assert.equal(wynn.total, 12);
  assert.equal(wynn.shopTotal, existingInventoryAtCost(zz));
  const room = buildValuationReport(zz, { status: "both", area: "Parts Room" });
  assert.deepEqual(room.rows.map(r => r.id).sort(), ["b", "e"]);
  const shelf = buildValuationReport(zz, { status: "both", area: "Parts Room", shelf: "ZZ-B2" });
  assert.deepEqual(shelf.rows.map(r => r.id).sort(), ["b", "e"]);
});

test("sort by source, area, and shelf", () => {
  const bySource = sortValuationItems(zz, "source").map(i => i.source + ":" + i.part_number);
  assert.deepEqual(bySource, [
    "Alu Design:ZZ-M",
    "FFS:ZZ-NB",
    "Wynn:ZZ-10",
    "Wynn:ZZ-H",
    "Wynn:ZZ-U"
  ]);
  const byArea = sortValuationItems(zz, "area").map(i => (i.area || "") + ":" + i.part_number);
  assert.equal(byArea[0].startsWith("Mezzanine:"), true);
  assert.equal(byArea[byArea.length - 1], ":ZZ-NB");
  const byShelf = sortValuationItems(zz, "shelf").map(i => i.location || "");
  assert.equal(byShelf[byShelf.length - 1], "");
});

test("print layout is landscape, repeats the header, and stamps US Central", () => {
  const report = buildValuationReport(zz, { status: "both", source: "Wynn" });
  const printedAt = "2026-12-22T21:05:00.000Z";
  const print = valuationPrintHtml(report, { printedAt });
  assert.equal(chicagoPrintedAt(printedAt), "Dec 22, 2026 3:05 PM CT");
  assert.match(print, /Total inventory valuation/);
  assert.match(print, /Dec 22, 2026 3:05 PM CT/);
  assert.match(print, /Source: Wynn/);
  assert.match(print, /Status: Active and inactive/);
  assert.match(print, /thead/);
  assert.match(print, /table-header-group/);
  assert.match(print, /Inventory at Cost/);
  assert.match(valuationPrintPageCss(), /landscape/);
  assert.match(print, /\*/);
});

test("reports panel hosts the new valuation report and labels stay vendor-free", () => {
  const reportsStart = html.indexOf('<div id="reports" class="panel">');
  const reportsEnd = html.indexOf("<!-- INACTIVE PARTS -->");
  assert.ok(reportsStart >= 0 && reportsEnd > reportsStart);
  const reports = html.slice(reportsStart, reportsEnd);
  assert.match(reports, /id="valuation-report-root"/);
  assert.match(reports, /Total inventory valuation/);
  const labelFn = html.slice(html.indexOf("async function openLabelPrintWindow"), html.indexOf("function priceHistoryVisibleRows"));
  assert.equal(labelFn.includes("vendor_part_number"), false);
  assert.equal(labelsSrc.includes("vendor_part_number"), false);
});
