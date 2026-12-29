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
  chicagoPrintedAt,
  missingBuyPrice,
  missingListPrice,
  hasStock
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
  assert.deepEqual(ids, VALUATION_COLUMNS.filter(c => !c.defaultOff).map(c => c.id));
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
    "status",
    "line_value"
  ]);
});

test("column prefs remember a subset and fall back to all", () => {
  assert.equal(COLUMNS_KEY, "inv_valuation_report_columns");
  assert.deepEqual(parseColumnPrefs(null), defaultColumnIds());
  assert.deepEqual(parseColumnPrefs("not-json"), defaultColumnIds());
  const saved = serializeColumnPrefs(["name", "part_number", "buy_price"]);
  assert.deepEqual(parseColumnPrefs(saved), ["name", "part_number", "buy_price"]);
  assert.deepEqual(parseColumnPrefs(serializeColumnPrefs([])), defaultColumnIds());
  assert.deepEqual(parseColumnPrefs(["name", "part_number", "buy_price"]), ["name", "part_number", "buy_price"]);
  const missingListKey = parseColumnPrefs({ name: true, part_number: true, buy_price: false });
  assert.equal(missingListKey.includes("list_price"), true);
  assert.equal(missingListKey.includes("buy_price"), false);
  assert.equal(missingListKey.includes("name"), true);
  const missingLineValueKey = parseColumnPrefs({
    name: true,
    part_number: true,
    vendor_part_number: true,
    source: true,
    category: true,
    area: true,
    shelf: true,
    qty: true,
    qty_used: true,
    list_price: true,
    buy_price: true,
    status: true
  });
  assert.equal(missingLineValueKey.includes("line_value"), true);
  const oldSavedArray = parseColumnPrefs(JSON.stringify([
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
  ]));
  assert.equal(oldSavedArray.includes("line_value"), true);
  const lineValueOff = parseColumnPrefs(serializeColumnPrefs(defaultColumnIds().filter(id => id !== "line_value")));
  assert.equal(lineValueOff.includes("line_value"), false);
  assert.equal(lineValueOff.includes("buy_price"), true);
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
  assert.equal(screenHead.includes("Line value"), false);
});

test("line value can be turned off in the column picker", () => {
  const screenAll = valuationScreenHtml(buildValuationReport(zz, { status: "both" }));
  assert.match(screenAll, /data-val-col="line_value"/);
  assert.match(screenAll, /data-val-col="line_value" checked/);
  assert.match(screenAll, /Line value/);
  const shown = buildValuationReport(zz, { status: "both" });
  const shownScreen = valuationScreenHtml(shown);
  const shownPrint = valuationPrintHtml(shown, { printedAt: "2026-12-22T21:05:00.000Z" });
  const shownScreenHead = shownScreen.slice(shownScreen.indexOf("<thead>"), shownScreen.indexOf("</thead>"));
  const shownPrintHead = shownPrint.slice(shownPrint.indexOf("<thead>"), shownPrint.indexOf("</thead>"));
  assert.match(shownScreenHead, /Line value/);
  assert.match(shownPrintHead, /Line value/);
  assert.match(shownScreen, /data-label="Line value"/);
  const report = buildValuationReport(zz, {
    columns: defaultColumnIds().filter(id => id !== "line_value")
  });
  const screen = valuationScreenHtml(report);
  const print = valuationPrintHtml(report, { printedAt: "2026-12-22T21:05:00.000Z" });
  const screenHead = screen.slice(screen.indexOf("<thead>"), screen.indexOf("</thead>"));
  const printHead = print.slice(print.indexOf("<thead>"), print.indexOf("</thead>"));
  assert.equal(screenHead.includes("Line value"), false);
  assert.equal(printHead.includes("Line value"), false);
  assert.equal(screen.includes('data-label="Line value"'), false);
  assert.equal(print.includes('data-label="Line value"'), false);
  assert.match(screen, /data-val-col="line_value"/);
  assert.equal(screen.includes('data-val-col="line_value" checked'), false);
  assert.match(screenHead, /Buy price/);
  assert.match(screen, /Total \$48\.00/);
  assert.match(screen, /<strong>Total<\/strong>/);
  assert.match(print, /This page \$48\.00/);
  assert.match(print, /Inventory at Cost \$48\.00/);
  assert.equal(report.total, existingInventoryAtCost(zz));
  assert.equal(shown.total, report.total);
});

test("old saved column choices still show line value by default", () => {
  const oldMap = {
    name: true,
    part_number: true,
    vendor_part_number: false,
    source: true,
    category: true,
    area: true,
    shelf: true,
    qty: true,
    qty_used: true,
    list_price: false,
    buy_price: true,
    status: true
  };
  const fromMap = buildValuationReport(zz, { columns: oldMap });
  assert.equal(fromMap.columns.includes("line_value"), true);
  assert.equal(fromMap.columns.includes("list_price"), false);
  const mapScreen = valuationScreenHtml(fromMap);
  const mapHead = mapScreen.slice(mapScreen.indexOf("<thead>"), mapScreen.indexOf("</thead>"));
  assert.match(mapHead, /Line value/);
  assert.equal(mapHead.includes("List price"), false);
  const oldArray = JSON.stringify([
    "name",
    "part_number",
    "source",
    "qty",
    "buy_price",
    "status"
  ]);
  const fromArray = buildValuationReport(zz, { columns: oldArray });
  assert.equal(fromArray.columns.includes("line_value"), true);
  const arrayScreen = valuationScreenHtml(fromArray);
  const arrayHead = arrayScreen.slice(arrayScreen.indexOf("<thead>"), arrayScreen.indexOf("</thead>"));
  assert.match(arrayHead, /Line value/);
  assert.equal(fromArray.total, existingInventoryAtCost(zz));
});

test("list price can be turned off in the column picker", () => {
  const screenAll = valuationScreenHtml(buildValuationReport(zz, { status: "both" }));
  assert.match(screenAll, /data-val-col="list_price"/);
  assert.match(screenAll, /List price/);
  const report = buildValuationReport(zz, {
    columns: defaultColumnIds().filter(id => id !== "list_price")
  });
  const screen = valuationScreenHtml(report);
  const print = valuationPrintHtml(report, { printedAt: "2026-12-22T21:05:00.000Z" });
  const screenHead = screen.slice(screen.indexOf("<thead>"), screen.indexOf("</thead>"));
  const printHead = print.slice(print.indexOf("<thead>"), print.indexOf("</thead>"));
  assert.equal(screenHead.includes("List price"), false);
  assert.equal(printHead.includes("List price"), false);
  assert.match(screen, /data-val-col="list_price"/);
  assert.equal(screen.includes('data-val-col="list_price" checked'), false);
  assert.match(screenHead, /Buy price/);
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

test("asterisk marks only parts excluded from valuation", () => {
  assert.equal(isExcludedFromValue(zz[2]), true);
  assert.deepEqual(exclusionReasons(zz[2]), ["Excluded from valuation"]);
  assert.equal(isStarred(zz[2]), true);
  assert.equal(partLineValue(zz[2]), 0);
  assert.deepEqual(exclusionReasons(zz[3]), []);
  assert.equal(isStarred(zz[3]), false);
  assert.equal(partLineValue(zz[3]), 0);
  assert.deepEqual(exclusionReasons(zz[4]), []);
  assert.equal(isStarred(zz[4]), false);
  assert.equal(partLineValue(zz[4]), 0);
  assert.equal(isStarred(zz[0]), false);
  const report = buildValuationReport(zz, { status: "both" });
  const screen = valuationScreenHtml(report);
  const print = valuationPrintHtml(report, { printedAt: "2026-12-22T21:05:00.000Z" });
  assert.match(screen, /ZZ Consignment hose \*/);
  assert.equal(screen.includes("ZZ No buy *"), false);
  assert.equal(screen.includes("ZZ Used only *"), false);
  assert.equal(screen.includes("ZZ Blade 10in *"), false);
  assert.match(screen, /\* Asterisked parts are excluded from inventory valuation\./);
  assert.equal(screen.includes("No buy price"), false);
  assert.equal(screen.includes("No new stock"), false);
  assert.equal(screen.includes("Not in the Inventory at Cost total"), false);
  assert.match(print, /\* Asterisked parts are excluded from inventory valuation\./);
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

test("has stock missing price keeps supplier filters and source then name sort", () => {
  const extra = zz.concat([
    {
      id: "f",
      name: "ZZ Alpha no price",
      part_number: "ZZ-Z",
      vendor_part_number: "ZZ-V-Z",
      source: "Wynn",
      category: "Misc",
      area: "Mezzanine",
      location: "ZZ-A1",
      qty: 0,
      qty_used: 2,
      list_price: 11,
      buy_price: null,
      is_active: true,
      exclude_from_valuation: false
    },
    {
      id: "g",
      name: "ZZ Zero stock no price",
      part_number: "ZZ-0",
      source: "Wynn",
      qty: 0,
      qty_used: 0,
      list_price: null,
      buy_price: null,
      is_active: true,
      exclude_from_valuation: false
    }
  ]);
  assert.equal(hasStock(extra[3]), true);
  assert.equal(missingBuyPrice(extra[3]), true);
  assert.equal(missingListPrice(extra[3]), true);
  assert.equal(missingListPrice(extra[5]), false);
  const needed = filterValuationItems(extra, { status: "both", missingPrice: true });
  assert.deepEqual(needed.map(i => i.id).sort(), ["d", "f"]);
  const wynn = buildValuationReport(extra, { status: "both", missingPrice: true, source: "Wynn" });
  assert.deepEqual(wynn.rows.map(r => r.id), ["f"]);
  assert.equal(wynn.sort, "source");
  const area = buildValuationReport(extra, { status: "both", missingPrice: true, area: "Mezzanine" });
  assert.deepEqual(area.rows.map(r => r.id), ["f"]);
  const report = buildValuationReport(extra, { status: "both", missingPrice: true });
  assert.deepEqual(report.rows.map(r => r.name), ["ZZ No buy", "ZZ Alpha no price"]);
  assert.equal(report.rows[0].priceNotes.includes("Buy price missing"), true);
  assert.equal(report.rows[0].priceNotes.includes("List price missing"), true);
  assert.equal(report.rows[1].priceNotes.includes("List price on file"), true);
  assert.equal(report.total, 0);
  assert.equal(report.shopTotal, existingInventoryAtCost(extra));
  const screen = valuationScreenHtml(report);
  assert.match(screen, /Has stock, missing price/);
  assert.match(screen, /Prices needed/);
  assert.match(screen, /Price needed/);
  assert.equal(screen.includes("<th>Line value</th>"), false);
  assert.match(screen, /List price missing/);
  assert.match(screen, /List price on file/);
  const print = valuationPrintHtml(report, { printedAt: "2026-12-22T21:05:00.000Z" });
  assert.match(print, /Prices needed/);
  assert.match(print, /Has stock, missing price/);
  assert.match(print, /Sort: Source/);
  assert.match(print, /Price needed/);
  assert.match(print, /thead/);
  assert.equal(print.includes("ZZ Zero stock no price"), false);
  assert.equal(print.includes("ZZ Blade 10in"), false);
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

test("valuation screen waits for Generate before showing rows", () => {
  const report = buildValuationReport(zz, { status: "both" });
  const waiting = valuationScreenHtml(report, { generated: false });
  assert.match(waiting, /id="val-generate-btn"/);
  assert.match(waiting, /Set the options, then tap Generate/);
  assert.equal(waiting.includes("<table"), false);
  assert.equal(waiting.includes("ZZ Blade 10in"), false);
  const shown = valuationScreenHtml(report, { generated: true });
  assert.match(shown, /ZZ Blade 10in/);
  assert.match(shown, /id="val-print-btn"/);
});

test("reports panel hosts the new valuation report and labels stay vendor-free", () => {
  const reportsStart = html.indexOf('<div id="reports" class="panel">');
  const reportsEnd = html.indexOf("<!-- INACTIVE PARTS -->");
  assert.ok(reportsStart >= 0 && reportsEnd > reportsStart);
  const reports = html.slice(reportsStart, reportsEnd);
  assert.match(reports, /id="report-picker"/);
  assert.match(reports, /id="valuation-report-root"/);
  assert.match(reports, /Total inventory valuation/);
  assert.match(reports, /Choose a report, then set its options and tap Generate/);
  const labelFn = html.slice(html.indexOf("async function openLabelPrintWindow"), html.indexOf("function priceHistoryVisibleRows"));
  assert.equal(labelFn.includes("vendor_part_number"), false);
  assert.equal(labelsSrc.includes("vendor_part_number"), false);
});
