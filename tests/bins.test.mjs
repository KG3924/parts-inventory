import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import {
  countSheetGroups,
  groupCountSheetByCategory,
  orderShelfPartsByBin,
  shelfCountSheetHtml,
  sortShelfParts,
  stableShelfOrder
} from "../src/shelves.js";
import {
  binFormPayload,
  binSuggestions,
  buildBulkBinUpdate,
  bulkBinConfirmText,
  detectBinColumn,
  filterPartsByBin,
  missingBinColumn,
  normalizeBin,
  writeBulkBinUpdate
} from "../src/bins.js";
import { buildValuationReport, defaultColumnIds, parseColumnPrefs, VALUATION_COLUMNS } from "../src/valuation-report.js";

const loose = [
  { id: "u1", name: "ZZ Loose zeta", part_number: "ZZ-10", category: "ZZ Tools", bin: null },
  { id: "u2", name: "ZZ Loose alpha", part_number: "ZZ-2", category: "zz tools", bin: "" },
  { id: "u3", name: "ZZ Loose none", part_number: "ZZ-1", category: null },
  { id: "u4", name: "ZZ Loose adhesive", part_number: "ZZ-7", category: "ZZ Adhesives", bin: "   " }
];
const boxed = [
  { id: "b1", name: "ZZ Screw 10", part_number: "ZZ-10", category: "ZZ Tools", bin: "ZZ Screws" },
  { id: "b2", name: "ZZ Screw 2", part_number: "ZZ-2", category: "ZZ Adhesives", bin: "zz screws" },
  { id: "b3", name: "ZZ O-ring large", part_number: "ZZ-30", category: null, bin: "ZZ O-rings" },
  { id: "b4", name: "ZZ O-ring small", part_number: "ZZ-3", category: "ZZ Tools", bin: "ZZ O-rings" },
  { id: "b5", name: "ZZ Box ten", part_number: "ZZ-5", category: "ZZ Tools", bin: "ZZ Box 10" },
  { id: "b6", name: "ZZ Box two", part_number: "ZZ-6", category: "ZZ Tools", bin: "ZZ Box 2" },
  { id: "off", name: "ZZ Inactive", part_number: "ZZ-0", category: "ZZ Tools", bin: "ZZ O-rings", is_active: false }
];
const all = [boxed[0], loose[0], boxed[2], loose[1], boxed[1], loose[2], boxed[4], boxed[3], loose[3], boxed[5], boxed[6]];
const ids = list => list.map(item => item.id);
const render = (parts, extra = {}) => shelfCountSheetHtml({ area: "ZZ Area", shelf: "ZZ-S1", printedAt: "2026-12-29T14:00:00Z", parts, ...extra });

test("unboxed parts keep the existing order on the count sheet and shelf", () => {
  for (const sort of ["part", "name"]) {
    const grouped = countSheetGroups(all, sort);
    assert.deepEqual(grouped.categories, groupCountSheetByCategory(loose, sort));
    assert.deepEqual(grouped.categories.map(g => g.label), ["ZZ Adhesives", "ZZ Tools", "No category"]);
    const screen = orderShelfPartsByBin(sortShelfParts(all, sort), sort);
    assert.deepEqual(ids(screen.filter(item => !normalizeBin(item.bin))), ids(sortShelfParts(loose, sort)));
    const held = stableShelfOrder(all, ["u3", "u1", "u4", "u2", ...ids(boxed)], sort);
    const stable = orderShelfPartsByBin(held, sort);
    assert.deepEqual(ids(stable.slice(0, 4)), ["u3", "u1", "u4", "u2"]);
    assert.deepEqual(orderShelfPartsByBin(sortShelfParts(loose, sort), sort), sortShelfParts(loose, sort));
  }
});

test("boxes come after unboxed parts, A-Z ignoring case, and keep a box together", () => {
  const byPart = countSheetGroups(all, "part");
  assert.deepEqual(byPart.boxes.map(b => b.label), ["ZZ Box 2", "ZZ Box 10", "ZZ O-rings", "ZZ Screws"]);
  assert.deepEqual(ids(byPart.boxes[2].parts), ["b4", "b3"]);
  assert.deepEqual(ids(byPart.boxes[3].parts), ["b2", "b1"]);
  const byName = countSheetGroups(all, "name");
  assert.deepEqual(byName.boxes[2].parts.map(p => p.name), ["ZZ O-ring large", "ZZ O-ring small"]);
  assert.deepEqual(byName.boxes[3].parts.map(p => p.name), ["ZZ Screw 2", "ZZ Screw 10"]);
  for (const sort of ["part", "name"]) {
    const screen = orderShelfPartsByBin(sortShelfParts(all, sort), sort);
    assert.deepEqual(ids(screen.filter(item => item.is_active !== false)).slice(4),
      countSheetGroups(all, sort).boxes.flatMap(b => ids(b.parts)));
  }
});

test("printed boxes have their own headings, active item counts and tables", () => {
  const html = render(all);
  const headings = [...html.matchAll(/<tr class="count-box"><th colspan="8">([^<]*)<\/th><\/tr>/g)].map(m => m[1]);
  assert.deepEqual(headings, [
    "Box: ZZ Box 2 (1 item)",
    "Box: ZZ Box 10 (1 item)",
    "Box: ZZ O-rings (2 items)",
    "Box: ZZ Screws (2 items)"
  ]);
  assert.equal(html.includes("ZZ Inactive"), false);
  assert.equal((html.match(/<table class="shelf-count-table count-fixed count-box-table/g) || []).length, 4);
  for (const section of html.split("<table").slice(2)) {
    assert.match(section, /<thead>\s*<tr class="count-box">[\s\S]*Part #[\s\S]*<\/thead>\s*<tbody>/);
  }
  assert.match(html, /count-box-table \{[^}]*break-inside: avoid/);
  assert.match(html, /Item count:<\/strong> 10</);
  const nums = [...html.matchAll(/class="count-num">(\d+)</g)].map(m => Number(m[1]));
  assert.deepEqual(nums, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
  const long = Array.from({ length: 24 }, (_, i) => ({ id: "l" + i, name: "ZZ Long " + i, part_number: "ZZ-" + i, bin: "ZZ <Long>" }));
  const longHtml = render(long);
  assert.match(longHtml, /count-box-long/);
  assert.match(longHtml, /Box: ZZ &lt;Long&gt; \(24 items\)/);
  assert.equal(longHtml.includes("ZZ <Long>"), false);
});

test("count sheet Box filter prints all, one box, or only parts with no box", () => {
  const names = html => [...html.matchAll(/<td class="count-name">([^<]*)<\/td>/g)].map(m => m[1]).sort();
  assert.equal(names(render(all, { binFilter: "all" })).length, 10);
  const one = render(all, { binFilter: "box:zz o-rings" });
  assert.deepEqual(names(one), ["ZZ O-ring large", "ZZ O-ring small"]);
  assert.match(one, /Item count:<\/strong> 2</);
  assert.match(one, /Printed:<\/strong> Box: ZZ O-rings</);
  assert.equal(one.includes('class="count-category"'), false);
  const none = render(all, { binFilter: "none" });
  assert.deepEqual(names(none), loose.map(p => p.name).sort());
  assert.equal(none.includes('class="count-box"'), false);
  const missing = render(all, { binFilter: "box:zz missing" });
  assert.match(missing, /No active parts match this Box filter\./);
  assert.deepEqual(filterPartsByBin(loose, "all"), loose);
});

test("bin values are trimmed, blank becomes null, and suggestions stay on the same shelf", () => {
  assert.equal(normalizeBin("  ZZ O-rings  "), "ZZ O-rings");
  assert.equal(normalizeBin("   "), null);
  assert.equal(normalizeBin(null), null);
  assert.deepEqual(binFormPayload({}, "  ZZ Box ", true), { bin: "ZZ Box" });
  assert.deepEqual(binFormPayload({}, " ", true, "ZZ Box"), { bin: null });
  assert.deepEqual(binFormPayload({}, "ZZ Box", true, "ZZ Box"), {});
  const items = [
    { location: "ZZ-A", area: "ZZ North", bin: "ZZ Two" },
    { location: "zz-a", area: "ZZ North", bin: "zz two" },
    { location: "ZZ-A", area: "ZZ North", bin: "ZZ One" },
    { location: "ZZ-B", area: "ZZ North", bin: "ZZ Other shelf" },
    { location: "ZZ-A", area: "ZZ South", bin: "ZZ Other area" }
  ];
  assert.deepEqual(binSuggestions(items, "ZZ-A", "ZZ North", true), ["ZZ One", "ZZ Two"]);
});

test("missing bin column falls back and never adds bin to a save", async () => {
  const calls = [];
  const client = error => ({
    from(table) {
      return {
        select(cols) {
          calls.push([table, cols]);
          return { limit: async () => ({ data: error ? null : [], error }) };
        }
      };
    }
  });
  assert.equal(await detectBinColumn(client(null), [{ id: "1", name: "ZZ Part" }]), false);
  assert.equal(await detectBinColumn(client(null), [{ id: "1", name: "ZZ Part", bin: null }]), true);
  assert.equal(calls.length, 0);
  for (const error of [
    { code: "42703", message: "column inventory.bin does not exist" },
    { code: "PGRST204", message: "Could not find the 'bin' column of 'inventory' in the schema cache" }
  ]) {
    assert.equal(missingBinColumn(error), true);
    assert.equal(await detectBinColumn(client(error), []), false);
  }
  assert.equal(await detectBinColumn(client(null), []), true);
  assert.equal(missingBinColumn({ code: "42703", message: "column inventory.area does not exist" }), false);
  assert.equal(missingBinColumn({ code: "42501", message: "permission denied for bin" }), false);
  assert.deepEqual(binFormPayload({ name: "ZZ Part" }, "ZZ Box", false), { name: "ZZ Part" });

  const legacy = loose.map(({ bin, ...rest }) => rest);
  const html = render(legacy);
  assert.equal(html.includes("count-box-table\""), false);
  assert.equal(html.includes('<tr class="count-box">'), false);
  assert.match(html, /Item count:<\/strong> 4</);

  const source = readFileSync(new URL("../index.html", import.meta.url), "utf8");
  assert.match(source, /from\('inventory'\)\.select\('\*'\)\.order\('name'\)/);
  assert.match(source, /id="item-bin-wrap" hidden/);
  assert.match(source, /if \(hasBinColumn && window\.BinKit\)/);
  assert.ok(source.indexOf("window.BinKit.missingBinColumn(error)") < source.indexOf("if (error && window.missingInactiveColumn && window.missingInactiveColumn(error))"));
});

test("bulk set and clear build payloads for only the selected parts", async () => {
  const audit = { user: "ZZ Staff", at: "2026-12-29T14:00:00Z" };
  const set = buildBulkBinUpdate(["a", "b", "a"], "set", "  ZZ O-rings  ", audit);
  assert.deepEqual(set, { ids: ["a", "b"], payload: { bin: "ZZ O-rings", updated_by: "ZZ Staff", updated_at: audit.at } });
  const clear = buildBulkBinUpdate(["b"], "clear", "ZZ ignored", audit);
  assert.deepEqual(clear, { ids: ["b"], payload: { bin: null, updated_by: "ZZ Staff", updated_at: audit.at } });
  assert.equal(buildBulkBinUpdate([], "set", "ZZ Box", audit).error, "Tick at least one part");
  assert.ok(buildBulkBinUpdate(["a"], "set", "   ", audit).error);
  assert.ok(buildBulkBinUpdate(["a"], "unknown", "ZZ Box", audit).error);
  assert.equal(bulkBinConfirmText(clear), "Clear the Bin / Box for 1 part?");

  const writes = [];
  const client = {
    from(table) {
      return {
        update(payload) {
          return {
            in(column, values) {
              writes.push({ table, payload, column, values });
              return { select: async () => ({ data: values.map(id => ({ id })), error: null }) };
            }
          };
        }
      };
    }
  };
  await writeBulkBinUpdate(client, set);
  await writeBulkBinUpdate(client, clear);
  const refused = await writeBulkBinUpdate(client, { ids: [], payload: { bin: "ZZ Box" } });
  assert.ok(refused.error);
  assert.deepEqual(writes, [
    { table: "inventory", payload: set.payload, column: "id", values: ["a", "b"] },
    { table: "inventory", payload: clear.payload, column: "id", values: ["b"] }
  ]);
});

test("valuation report offers Bin / Box as an optional column, off by default", () => {
  assert.ok(VALUATION_COLUMNS.some(col => col.id === "bin"));
  assert.equal(defaultColumnIds().includes("bin"), false);
  assert.equal(parseColumnPrefs(JSON.stringify({ name: true, shelf: true })).includes("bin"), false);
  assert.equal(parseColumnPrefs(JSON.stringify(["name"])).includes("bin"), false);
  assert.equal(parseColumnPrefs(JSON.stringify({ name: true, bin: true })).includes("bin"), true);
  const report = buildValuationReport([{ id: "1", name: "ZZ Part", part_number: "ZZ-1", qty: 1, bin: "ZZ Box" }], { columns: ["name", "bin"] });
  assert.equal(report.rows[0].bin, "ZZ Box");
  assert.deepEqual(report.columns, ["name", "bin"]);
});
