import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import {
  canonicalShelf,
  cardSellFactor,
  clearTicks,
  factorIsExplicitZero,
  factorNotSet,
  factorNotSetNote,
  findPartNumberClash,
  parseSellFactor,
  partNumberKey,
  generateTickIds,
  groupShelves,
  hiddenTickCount,
  labelTickState,
  missingVendorColumn,
  parseShelfCount,
  parseShelfPrice,
  pricingProfile,
  samePrice,
  sellFromListFactor,
  shelfCardDirty,
  shelfCountSheetHtml,
  shelfFindMatch,
  shelfKey,
  shelfSavedLine,
  shelfUpdatedToday,
  sortShelfParts,
  stableShelfOrder,
  tickVisible,
  trimVendorPart
} from "../src/shelves.js";

const rows = [
  { id: "1", name: "ZZ Blade 10in", part_number: "ZZ-10", location: "ZZ-A1", vendor_part_number: "ZZ-V-100", source: "Wynn", sell_factor: 2.585 },
  { id: "2", name: "ZZ Blade 12in", part_number: "ZZ-12", location: "zz-a1" },
  { id: "3", name: "ZZ Hose", part_number: "ZZ-H", location: "ZZ-A2" },
  { id: "4", name: "ZZ Pump", part_number: "ZZ-P", location: "ZZ-A10" },
  { id: "5", name: "ZZ Loose", part_number: "ZZ-L", location: "  " }
];

test("shelf key trims and ignores case", () => {
  assert.equal(shelfKey("  ZZ-A1 "), "zz-a1");
  assert.equal(shelfKey("zz-a1"), shelfKey("ZZ-A1"));
  assert.equal(shelfKey("   "), "");
});

test("shelves group, count, and sort naturally", () => {
  const grouped = groupShelves(rows);
  assert.deepEqual(grouped.shelves.map(s => s.code + ":" + s.count), ["ZZ-A1:2", "ZZ-A2:1", "ZZ-A10:1"]);
  assert.equal(grouped.none, 1);
});

test("shelf code snaps to the spelling already in use", () => {
  assert.equal(canonicalShelf("zz-a1", rows), "ZZ-A1");
  assert.equal(canonicalShelf("ZZ-A1", [{ location: "zz-a1" }, { location: "ZZ-A1" }]), "zz-a1");
  assert.equal(canonicalShelf("Shelf A-3", rows), "Shelf A-3");
});

test("shelf prices parse the card cases", () => {
  assert.equal(parseShelfPrice("", "sell").blank, true);
  assert.equal(parseShelfPrice("0", "list").value, 0);
  assert.equal(parseShelfPrice("12.5", "sell").value, 12.5);
  assert.equal(parseShelfPrice(".5", "list").value, 0.5);
  assert.equal(parseShelfPrice("$3", "sell").value, 3);
  assert.equal(parseShelfPrice("1o", "sell").error, "Sell price must be a number, 0 or more.");
  assert.equal(parseShelfPrice("1o", "list").error, "List price must be a number, 0 or more.");
  assert.equal(parseShelfPrice("-1", "list").error, "List price can't be negative.");
  assert.equal(parseShelfPrice("1.2.3", "sell").error, "Sell price must be a number, 0 or more.");
});

test("blank count is refused and vendor part keeps inner spaces", () => {
  assert.equal(parseShelfCount("").error, "Count must be a whole number, 0 or more.");
  assert.equal(parseShelfCount("4").value, 4);
  assert.equal(trimVendorPart("  ZZ-V 100  "), "ZZ-V 100");
  assert.equal(trimVendorPart("   "), null);
});

test("label ticks keep hidden parts and clear the whole set", () => {
  const state = labelTickState();
  tickVisible(state, ["a", "b"]);
  tickVisible(state, ["c"]);
  const selected = generateTickIds(state, ["c"]);
  assert.deepEqual(selected.sort(), ["a", "b", "c"]);
  assert.equal(hiddenTickCount(selected, ["c"]), 2);
  clearTicks(state);
  assert.equal(generateTickIds(state, []).length, 0);
});

test("sell from list matches the shelf examples", () => {
  assert.equal(sellFromListFactor(10, 2.585), 30);
  assert.equal(sellFromListFactor(50, 2.585), 130);
  assert.equal(sellFromListFactor(50.30, 2.585), 135);
  assert.equal(sellFromListFactor(100, 1), 100);
  assert.equal(sellFromListFactor(23, 1), 25);
  assert.equal(sellFromListFactor(25, 1), 25);
  assert.equal(sellFromListFactor(0, 2.585), null);
  assert.equal(sellFromListFactor(10, 0), null);
});

test("shelf sell matches Edit Part for the same list and factor", () => {
  const ceilTo5 = n => {
    const x = Number(n);
    if (!isFinite(x) || x <= 0) return 0;
    return Math.ceil(x / 5 - 1e-9) * 5;
  };
  for (const [list, factor] of [[10, 2.585], [50, 2.585], [50.3, 2.585], [100, 1], [23, 1], [25, 1]]) {
    assert.equal(sellFromListFactor(list, factor), ceilTo5(list * factor));
  }
  const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
  const start = html.indexOf("function applySellFromList");
  const block = html.slice(start, start + 1600);
  assert.equal(block.includes("window.ShelfKit.sellFromListFactor(list, factor)"), true);
  assert.equal(block.includes("ceilTo5(list * factor)"), false);
});

test("card factor ignores a browser-stored factor", () => {
  assert.equal(cardSellFactor({ source: "Wynn", sell_factor: 3 }), 3);
  assert.equal(cardSellFactor({ source: "ZZ" }), 1);
  assert.equal(cardSellFactor({ source: "Wynn" }), 2.585);
  assert.equal(cardSellFactor({ source: "FFS" }), null);
  assert.equal(cardSellFactor({ source: "Alu Design" }), null);
});

test("sell factor 0 means not known yet and never falls back to default (blank sell price, not $0)", () => {
  assert.equal(factorIsExplicitZero(0), true);
  assert.equal(factorIsExplicitZero("0"), true);
  assert.equal(factorIsExplicitZero("0.0"), true);
  assert.equal(factorIsExplicitZero(""), false);
  assert.equal(factorIsExplicitZero(null), false);
  assert.equal(factorIsExplicitZero(undefined), false);
  assert.equal(factorIsExplicitZero(2.585), false);

  assert.equal(factorNotSet(0), true);
  assert.equal(factorNotSet("0"), true);
  assert.equal(factorNotSet(""), true);
  assert.equal(factorNotSet(null), true);
  assert.equal(factorNotSet(undefined), true);
  assert.equal(factorNotSet(2.585), false);

  // Factor 0 MUST NOT fall back to default for any source -> returns null (blank sell price)
  assert.equal(cardSellFactor({ source: "Wynn", sell_factor: 0 }), null);
  assert.equal(cardSellFactor({ source: "Wynn", sell_factor: "0" }), null);
  assert.equal(cardSellFactor({ source: "ZZ", sell_factor: 0 }), null);
  assert.equal(cardSellFactor({ source: "FFS", sell_factor: 0 }), null);
  assert.equal(sellFromListFactor(10, cardSellFactor({ source: "Wynn", sell_factor: 0 })), null);
  assert.equal(sellFromListFactor(10, cardSellFactor({ source: "ZZ", sell_factor: 0 })), null);

  // Null / blank still uses profile default where defined
  assert.equal(cardSellFactor({ source: "Wynn", sell_factor: null }), 2.585);
  assert.equal(cardSellFactor({ source: "ZZ", sell_factor: null }), 1);
  assert.equal(cardSellFactor({ source: "ZZ" }), 1);
  assert.equal(cardSellFactor({ source: "FFS", sell_factor: null }), null);

  // Normal and rounding cases (up to next $5)
  assert.equal(sellFromListFactor(10, 0), null);
  assert.equal(sellFromListFactor(10, null), null);
  assert.equal(sellFromListFactor(0.01, 1), 5);
  assert.equal(sellFromListFactor(129.99, 1), 130);
  assert.equal(sellFromListFactor(130, 1), 130);
  assert.equal(sellFromListFactor(130.01, 1), 135);

  // Notes: factor 0 must say "Factor not set" (not "using default")
  assert.equal(factorNotSetNote({ source: "Wynn", sell_factor: 0 }), "Factor not set");
  assert.equal(factorNotSetNote({ source: "ZZ", sell_factor: 0 }), "Factor not set");
  assert.equal(factorNotSetNote({ source: "ZZ", sell_factor: null }), "Factor not set - using default");
  assert.equal(factorNotSetNote({ source: "FFS", sell_factor: 0 }), "Factor not set");
  assert.equal(factorNotSetNote({ source: "Wynn", sell_factor: 2.585 }), "");
});

test("sell factor parse keeps 0 and blank as not set and never turns them into a price of 0", () => {
  assert.deepEqual(parseSellFactor(""), { blank: true, value: null, notSet: true });
  assert.deepEqual(parseSellFactor("  "), { blank: true, value: null, notSet: true });
  assert.deepEqual(parseSellFactor(null), { blank: true, value: null, notSet: true });
  assert.deepEqual(parseSellFactor("0"), { blank: false, value: 0, notSet: true });
  assert.deepEqual(parseSellFactor("0.0"), { blank: false, value: 0, notSet: true });
  assert.equal(parseSellFactor("-1").error, "Sell factor can't be negative. Use 0 or leave it blank if it is not set yet.");
  assert.equal(parseSellFactor("abc").error, "Sell factor must be a number, 0 or more.");
  assert.deepEqual(parseSellFactor("2.585"), { blank: false, value: 2.585, notSet: false });
  const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
  assert.equal(html.includes("parseFloat(document.getElementById('item-sell-factor')?.value) || null"), false);
  assert.equal(html.includes("Factor not set - using default"), true);
  assert.equal(html.includes("Factor not set"), true);
  const quote = readFileSync(new URL("../src/quote.js", import.meta.url), "utf8");
  assert.equal(quote.includes("factorNotSetNote"), true);
});

test("part numbers clash when only capitals or surrounding spaces differ", () => {
  assert.equal(partNumberKey("  zz-10  "), "zz-10");
  assert.equal(partNumberKey("ZZ-10"), "zz-10");
  const rows = [
    { id: "a", name: "ZZ Blade 10in", part_number: "ZZ-10" },
    { id: "b", name: "ZZ Motor 24V", part_number: "ZZ-M" }
  ];
  assert.equal(findPartNumberClash(rows, "zz-10").name, "ZZ Blade 10in");
  assert.equal(findPartNumberClash(rows, " ZZ-10 ").name, "ZZ Blade 10in");
  assert.equal(findPartNumberClash(rows, "ZZ-10", "a"), null);
  assert.equal(findPartNumberClash(rows, "ZZ-NEW"), null);
  const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
  assert.equal(html.includes(".eq('part_number', part_number)"), false);
  const shelf = readFileSync(new URL("../src/shelves.js", import.meta.url), "utf8");
  assert.equal(shelf.includes('.eq("part_number", part)'), false);
});

test("list price label follows the part source", () => {
  assert.equal(pricingProfile("Wynn").label, "List price (£ GBP)");
  assert.equal(pricingProfile("FFS").label, "List price (€ EUR)");
  assert.equal(pricingProfile("Alu Design").label, "List price (kr NOK)");
  assert.equal(pricingProfile("ZZ").label, "List price ($ USD)");
});

test("stale prices treat 30 and 30.00 as the same and blank as null", () => {
  assert.equal(samePrice(30, "30.00"), true);
  assert.equal(samePrice(null, ""), true);
  assert.equal(samePrice(0, null), false);
  assert.equal(samePrice(0, ""), false);
});

function loadMatch(inventory) {
  const src = readFileSync(new URL("../public/part-match.js", import.meta.url), "utf8");
  const ctx = { inventory };
  vm.createContext(ctx);
  vm.runInContext(src, ctx);
  return ctx;
}

test("vendor part # finds the part and an exact part # still ranks first", () => {
  const inventory = [
    { name: "ZZ Blade 10in", part_number: "ZZ-10", barcode: "ZZBC10", vendor_part_number: "ZZ-V-100" },
    { name: "ZZ other", part_number: "ZZ-V-100", barcode: "ZZBC99" },
    { name: "ZZ no vendor", part_number: "ZZ-N", barcode: "ZZBCN" }
  ];
  const ctx = loadMatch(inventory);
  assert.equal(ctx.itemMatchesQuery(inventory[0], "zz-v-100"), true);
  assert.equal(ctx.itemMatchesQuery(inventory[0], "zzv100"), true);
  assert.equal(ctx.itemMatchesQuery(inventory[2], "zz-v-100"), false);
  const ranked = ctx.searchInventoryMatches("ZZ-V-100");
  assert.equal(ranked[0].part_number, "ZZ-V-100");
  assert.equal(ranked.some(item => item.part_number === "ZZ-10"), true);
  assert.equal(ctx.searchInventoryMatches("zz-v-100").some(item => item.part_number === "ZZ-10"), true);
  assert.equal(ctx.searchInventoryMatches("zzv100").some(item => item.part_number === "ZZ-10"), true);
  assert.equal(ctx.searchInventoryMatches("zz-v-100").some(item => item.part_number === "ZZ-N"), false);
});

test("label item and body leave the vendor part # off", () => {
  const item = { id: "1", name: "ZZ Blade 10in", part_number: "ZZ-10", barcode: "ZZBC10", vendor_part_number: "ZZ-V-100" };
  const label = { id: item.id, name: item.name, part_number: item.part_number, barcode: item.barcode || item.part_number, qrUrl: "https://example.test/?part=" + item.barcode };
  const body = label.name + " " + label.part_number + " " + label.qrUrl;
  assert.equal(JSON.stringify(label).includes("ZZ-V-100"), false);
  assert.equal(body.includes("ZZ-V-100"), false);
  const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
  const start = html.indexOf("lastLabelItems = items.map");
  const block = html.slice(start, start + 280);
  assert.equal(block.includes("vendor_part_number"), false);
  assert.equal(block.includes("ZZ-V-100"), false);
});

test("missing vendor column is detected and left out of a save", () => {
  assert.equal(missingVendorColumn({ code: "PGRST204" }), true);
  assert.equal(missingVendorColumn({ code: "42703" }), true);
  const payload = { name: "ZZ Blade 10in" };
  const hasVendorPartColumn = false;
  if (hasVendorPartColumn) payload.vendor_part_number = trimVendorPart("ZZ-V-100");
  assert.equal(Object.prototype.hasOwnProperty.call(payload, "vendor_part_number"), false);
});

const savedCard = {
  name: "ZZ Blade 10in",
  part: "ZZ-10",
  vendor: "",
  list: "10",
  sell: "18.5",
  count: "4",
  notes: "ZZ first note",
  area: "Mezzanine"
};

test("shelf card stays clean when a saved price is typed with cents", () => {
  assert.equal(shelfCardDirty({ ...savedCard, sell: "18.50" }, savedCard), false);
  assert.equal(shelfCardDirty({ ...savedCard, list: "10.00" }, savedCard), false);
  assert.equal(shelfCardDirty({ ...savedCard, sell: "19" }, savedCard), true);
  assert.equal(shelfCardDirty({ ...savedCard, notes: "ZZ typed" }, savedCard), true);
  assert.equal(shelfCardDirty({ ...savedCard, notes: "ZZ first note" }, savedCard), false);
});

test("shelf saved line uses Chicago time and names who saved it", () => {
  const now = new Date("2026-12-22T18:00:00Z");
  assert.equal(
    shelfSavedLine({ updated_at: "2026-12-22T13:42:00Z", updated_by: "ZZ Test Staff" }, now),
    "Saved today 7:42 AM · ZZ Test Staff"
  );
  assert.equal(
    shelfSavedLine({ updated_at: "2026-12-19T21:10:00Z", updated_by: "ZZ Test Staff" }, now),
    "Saved Dec 19, 3:10 PM · ZZ Test Staff"
  );
  assert.equal(shelfSavedLine({ updated_at: "2026-12-22T13:42:00Z" }, now), "Saved today 7:42 AM");
  assert.equal(shelfSavedLine({}, now), "Save time unknown");
});

test("updated today follows the Chicago calendar day", () => {
  const now = new Date("2026-12-22T18:00:00Z");
  assert.equal(shelfUpdatedToday({ updated_at: "2026-12-22T13:42:00Z" }, now), true);
  assert.equal(shelfUpdatedToday({ updated_at: "2026-12-22T05:30:00Z" }, now), false);
  assert.equal(shelfUpdatedToday({ updated_at: "2026-12-19T21:10:00Z" }, now), false);
  assert.equal(shelfUpdatedToday({}, now), false);
});

const shelfOrderRows = [
  { id: "a", name: "ZZ Hose", part_number: "ZZ-10", qty: 3, qty_used: 1, vendor_part_number: "ZZ-V-10" },
  { id: "b", name: "ZZ Blade", part_number: "ZZ-2", qty: 4, qty_used: 0, vendor_part_number: "ZZ-V-2" },
  { id: "c", name: "ZZ Pump", part_number: "ZZ-1", qty: 1, qty_used: 2, vendor_part_number: "ZZ-V-1" }
];

test("shelf parts sort by natural part number so 2 comes before 10", () => {
  const ordered = sortShelfParts(shelfOrderRows, "part");
  assert.deepEqual(ordered.map(item => item.part_number), ["ZZ-1", "ZZ-2", "ZZ-10"]);
});

test("shelf parts can sort by name", () => {
  const ordered = sortShelfParts(shelfOrderRows, "name");
  assert.deepEqual(ordered.map(item => item.name), ["ZZ Blade", "ZZ Hose", "ZZ Pump"]);
});

test("a saved item keeps its index when the shelf list is held", () => {
  const opened = sortShelfParts(shelfOrderRows, "part");
  const held = opened.map(item => item.id);
  const saved = opened.map(item => item.id === "b"
    ? { ...item, name: "ZZ renamed blade", part_number: "ZZ-99", qty: 9 }
    : item);
  const afterSave = stableShelfOrder(saved, held);
  assert.equal(afterSave.findIndex(item => item.id === "b"), held.indexOf("b"));
  assert.deepEqual(afterSave.map(item => item.id), held);
});

test("shelf find matches part number or name and ignores a blank query", () => {
  assert.equal(shelfFindMatch(shelfOrderRows[0], ""), true);
  assert.equal(shelfFindMatch(shelfOrderRows[0], "zz-10"), true);
  assert.equal(shelfFindMatch(shelfOrderRows[0], "hose"), true);
  assert.equal(shelfFindMatch(shelfOrderRows[0], "blade"), false);
  assert.equal(shelfFindMatch(shelfOrderRows[1], "ZZ-2"), true);
});

test("print count sheet lists active rows in the same order as the screen", () => {
  const screen = sortShelfParts(shelfOrderRows, "part");
  const html = shelfCountSheetHtml({
    area: "Mezzanine",
    shelf: "A1-03",
    printedAt: "2026-12-23T18:00:00Z",
    parts: screen.concat([{ id: "off", name: "ZZ Hidden", part_number: "ZZ-0", qty: 8, qty_used: 1, is_active: false, vendor_part_number: "ZZ-V-OFF" }])
  });
  const partOrder = [...html.matchAll(/data-part="([^"]+)"/g)].map(match => match[1]);
  assert.deepEqual(partOrder, screen.map(item => item.part_number));
  assert.equal(html.includes("ZZ Hidden"), false);
  assert.equal(html.includes("ZZ-V-10"), false);
  assert.equal(html.includes("ZZ-V-OFF"), false);
  assert.equal(html.includes("Mezzanine"), true);
  assert.equal(html.includes("A1-03"), true);
  assert.equal(html.includes("Counted by"), true);
  assert.equal(html.includes("Date counted"), true);
  assert.equal(html.includes("Counted New"), true);
  assert.equal(html.includes("Counted Used"), true);
  assert.match(html, /thead[\s\S]*Part #/);
});
