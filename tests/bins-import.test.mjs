import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
import { normalizeBin, missingBinColumn } from "../src/bins.js";

const html = fs.readFileSync(new URL("../index.html", import.meta.url), "utf8");
const start = html.indexOf("    async function importData(e) {");
const end = html.indexOf("    bindCombos();", start);
assert.ok(start >= 0 && end > start);
const source = html.slice(start, end);

async function restore(rows, options = {}) {
  const missing = new Set(options.missing || []);
  const attempts = [];
  const saved = [];
  const statuses = [];
  let reader;
  const state = { binMarkedMissing: false, area: true, inactive: true };
  const context = {
    supabaseClient: {
      from(table) {
        assert.equal(table, "inventory");
        return {
          insert(payload) {
            const copy = JSON.parse(JSON.stringify(payload));
            attempts.push(copy);
            return {
              select() {
                return {
                  async maybeSingle() {
                    if (options.failWith) return { data: null, error: options.failWith };
                    const bad = [...missing].find(col => Object.prototype.hasOwnProperty.call(copy, col));
                    if (bad) {
                      return { data: null, error: { code: "PGRST204", message: "Could not find the '" + bad + "' column of 'inventory' in the schema cache" } };
                    }
                    saved.push(copy);
                    return { data: { id: "ZZ-id-" + saved.length }, error: null };
                  }
                };
              }
            };
          }
        };
      }
    },
    requireUser: () => true,
    currentUser: () => "ZZ Tester",
    confirm: () => true,
    findSavedPartNumberClash: async () => ({ row: null }),
    generateBarcode: () => "ZZ-BARCODE",
    logAdjustment: async () => {},
    loadInventory: async () => {},
    showStatus: (message, kind) => statuses.push({ message, kind }),
    plainDbError: err => String(err && err.message || err),
    syncAreaUi: () => {},
    inventory: [],
    hasCategoryColumn: true,
    hasQtyUsedColumn: true,
    hasExcludeValueColumn: true,
    hasListPriceColumn: true,
    hasBarcodeColumn: true,
    hasInactiveColumn: true,
    hasAreaColumn: true,
    hasBinColumn: options.hasBinColumn ?? !missing.has("bin"),
    console: { error() {} },
    FileReader: class {
      constructor() { reader = this; }
      readAsText() {}
    },
    window: {
      BinKit: { normalizeBin, missingBinColumn },
      ShelfKit: {
        missingAreaColumn: error => /PGRST204|42703/.test(String(error.code)) && !/vendor_part_number|qty_used|exclude_from_valuation|list_price|list_currency|sell_factor|\blocation\b|\bcategory\b|\bbarcode\b/i.test(error.message)
      },
      missingInactiveColumn: error => /is_active|inactive_at|inactive_by/.test(error.message || ""),
      shopMarkBinMissing() { state.binMarkedMissing = true; context.hasBinColumn = false; }
    }
  };
  vm.createContext(context);
  vm.runInContext(source + "\nthis.importData = importData;", context);
  await context.importData({ target: { files: [{}], value: "ZZ.json" } });
  reader.result = JSON.stringify(rows);
  await reader.onload();
  return { attempts, saved, statuses, state, context };
}

const part = (n, extra = {}) => ({
  part_number: "ZZ-" + n,
  name: "ZZ Part " + n,
  barcode: "ZZ-BC-" + n,
  qty: 3,
  qty_used: 1,
  category: "ZZ Category",
  area: "ZZ Area",
  location: "ZZ Shelf",
  notes: "ZZ note",
  ...extra
});

test("JSON restore keeps and trims bin", async () => {
  const r = await restore([part(1, { bin: "  ZZ O-rings  " })]);
  assert.equal(r.saved.length, 1);
  assert.equal(r.saved[0].bin, "ZZ O-rings");
  assert.equal(r.saved[0].qty, 3);
  assert.equal(r.saved[0].location, "ZZ Shelf");
  assert.match(r.statuses.at(-1).message, /Import done: 1 added, 0 skipped \(/);
});

test("JSON restore of an old backup without bin sends the unchanged payload", async () => {
  for (const missing of [[], ["bin"]]) {
    const r = await restore([part(2)], { missing });
    const expected = {
      part_number: "ZZ-2",
      name: "ZZ Part 2",
      qty: 3,
      qty_used: 1,
      reorder_level: 0,
      buy_price: null,
      sell_price: null,
      source: null,
      category: "ZZ Category",
      exclude_from_valuation: false,
      list_price: null,
      list_currency: null,
      sell_factor: null,
      location: "ZZ Shelf",
      notes: "ZZ note",
      open_order: false,
      date_ordered: null,
      estimated_delivery: null,
      ordered_qty: null,
      updated_by: "ZZ Tester",
      barcode: "ZZ-BC-2",
      area: "ZZ Area"
    };
    assert.deepEqual(r.attempts, [expected]);
    assert.deepEqual(r.saved, [expected]);
  }
});

test("JSON restore drops only bin when the bin column is missing", async () => {
  for (const hasBinColumn of [false, true]) {
    const rows = [part(3, { bin: "ZZ Box", is_active: false, inactive_at: "2026-12-01", inactive_by: "ZZ Tester" }), part(4, { bin: "ZZ Other" })];
    const r = await restore(rows, { missing: ["bin"], hasBinColumn });
    const old = await restore(rows.map(({ bin, ...rest }) => rest), { missing: ["bin"] });
    assert.deepEqual(r.saved, old.saved);
    assert.equal(r.saved.length, 2);
    assert.equal(r.attempts.length, 3);
    assert.equal(r.state.binMarkedMissing, true);
    assert.equal(r.context.hasAreaColumn, true);
    assert.equal(r.context.hasInactiveColumn, true);
    assert.match(r.statuses.at(-1).message, /Import done: 2 added, 0 skipped \(/);
  }
});

test("JSON restore saves blank and whitespace bin values as null", async () => {
  const r = await restore([part(5, { bin: "   \t\n " }), part(6, { bin: "" }), part(7, { bin: null })]);
  assert.equal(r.saved.length, 3);
  for (const row of r.saved) {
    assert.equal(Object.prototype.hasOwnProperty.call(row, "bin"), true);
    assert.equal(row.bin, null);
  }
});

test("JSON restore still handles other missing columns alongside bin", async () => {
  const rows = [part(8, { bin: "ZZ Box", is_active: false })];
  const areaOnly = await restore(rows, { missing: ["area"] });
  assert.equal(areaOnly.saved.length, 1);
  assert.equal(areaOnly.saved[0].bin, "ZZ Box");
  assert.equal("area" in areaOnly.saved[0], false);

  const both = await restore(rows, { missing: ["is_active", "bin"] });
  assert.equal(both.saved.length, 1);
  assert.equal("bin" in both.saved[0], false);
  assert.equal("is_active" in both.saved[0], false);
  assert.equal(both.saved[0].area, "ZZ Area");

  const category = await restore(rows, { missing: ["category", "bin"] });
  assert.equal(category.saved.length, 1);
  assert.equal("bin" in category.saved[0], false);
  assert.match(category.statuses.at(-1).message, /Import done: 1 added, 0 skipped \(/);
});

test("JSON restore does not treat other errors as a missing bin column", async () => {
  const r = await restore([part(9, { bin: "ZZ Box" })], { failWith: { code: "42501", message: "permission denied" } });
  assert.equal(r.saved.length, 0);
  assert.equal(r.state.binMarkedMissing, false);
  assert.match(r.statuses.at(-1).message, /1 failed/);
});
