import assert from "node:assert/strict";
import test from "node:test";
import { groupCountSheetByCategory, shelfCountSheetHtml } from "../src/shelves.js";

const countRows = [
  { id: "1", name: "ZZ Hose clamp", part_number: "ZZ-10", category: "Hoses", qty: 2, qty_used: 0 },
  { id: "2", name: "ZZ Angle blade", part_number: "ZZ-2", category: "blades", qty: 1, qty_used: 0 },
  { id: "3", name: "ZZ Belt", part_number: "ZZ-3", category: null, qty: 5, qty_used: 1 },
  { id: "4", name: "ZZ Hose 2in", part_number: "ZZ-2", category: "hoses", qty: 3, qty_used: 0 },
  { id: "5", name: "ZZ Blade 10in", part_number: "ZZ-10", category: "Blades", qty: 4, qty_used: 0 },
  { id: "6", name: "ZZ Adapter", part_number: "ZZ-1", category: "  ", qty: 1, qty_used: 0 },
  { id: "7", name: "ZZ Coupler", part_number: "ZZ-7", qty: 1, qty_used: 0 },
  { id: "8", name: "ZZ Air filter", part_number: "ZZ-4", category: "Filters", qty: 6, qty_used: 2 },
  { id: "9", name: "ZZ Old blade", part_number: "ZZ-0", category: "Blades", qty: 8, qty_used: 1, is_active: false }
];

function shape(groups) {
  return groups.map(g => g.label + ": " + g.parts.map(p => p.part_number + " " + p.name).join(", "));
}

test("count sheet groups by category A-Z with blank or null categories last", () => {
  const groups = groupCountSheetByCategory(countRows, "part");
  assert.deepEqual(groups.map(g => g.label), ["Blades", "Filters", "Hoses", "No category"]);
  assert.deepEqual(groups[3].parts.map(p => p.id).sort(), ["3", "6", "7"]);
});

test("count sheet categories ignore case and surrounding spaces", () => {
  const groups = groupCountSheetByCategory(countRows, "part");
  const blades = groups.find(g => g.label === "Blades");
  const hoses = groups.find(g => g.label === "Hoses");
  assert.deepEqual(blades.parts.map(p => p.id).sort(), ["2", "5"]);
  assert.deepEqual(hoses.parts.map(p => p.id).sort(), ["1", "4"]);
  const mixed = groupCountSheetByCategory([
    { id: "a", name: "ZZ One", part_number: "ZZ-1", category: "SEALS" },
    { id: "b", name: "ZZ Two", part_number: "ZZ-2", category: " seals " }
  ], "part");
  assert.equal(mixed.length, 1);
});

test("within a category, part # sort is numeric so 2 comes before 10", () => {
  const groups = groupCountSheetByCategory(countRows, "part");
  assert.deepEqual(shape(groups), [
    "Blades: ZZ-2 ZZ Angle blade, ZZ-10 ZZ Blade 10in",
    "Filters: ZZ-4 ZZ Air filter",
    "Hoses: ZZ-2 ZZ Hose 2in, ZZ-10 ZZ Hose clamp",
    "No category: ZZ-1 ZZ Adapter, ZZ-3 ZZ Belt, ZZ-7 ZZ Coupler"
  ]);
  const plain = groupCountSheetByCategory([
    { id: "a", name: "ZZ Ten", part_number: "10", category: "ZZ Cat" },
    { id: "b", name: "ZZ Two", part_number: "2", category: "ZZ Cat" },
    { id: "c", name: "ZZ One", part_number: "1", category: "ZZ Cat" }
  ], "part");
  assert.deepEqual(plain[0].parts.map(p => p.part_number), ["1", "2", "10"]);
});

test("within a category, name sort orders by name", () => {
  const groups = groupCountSheetByCategory(countRows, "name");
  assert.deepEqual(shape(groups), [
    "Blades: ZZ-2 ZZ Angle blade, ZZ-10 ZZ Blade 10in",
    "Filters: ZZ-4 ZZ Air filter",
    "Hoses: ZZ-2 ZZ Hose 2in, ZZ-10 ZZ Hose clamp",
    "No category: ZZ-1 ZZ Adapter, ZZ-3 ZZ Belt, ZZ-7 ZZ Coupler"
  ]);
  const byName = groupCountSheetByCategory([
    { id: "a", name: "ZZ Zinc plate", part_number: "ZZ-1", category: "ZZ Cat" },
    { id: "b", name: "zz apple ring", part_number: "ZZ-9", category: "ZZ Cat" },
    { id: "c", name: "ZZ Bolt 10", part_number: "ZZ-3", category: "ZZ Cat" },
    { id: "d", name: "ZZ Bolt 2", part_number: "ZZ-4", category: "ZZ Cat" }
  ], "name");
  assert.deepEqual(byName[0].parts.map(p => p.name), ["zz apple ring", "ZZ Bolt 2", "ZZ Bolt 10", "ZZ Zinc plate"]);
});

test("count sheet grouping leaves out inactive parts, as before", () => {
  const groups = groupCountSheetByCategory(countRows, "part");
  assert.equal(groups.flatMap(g => g.parts).some(p => p.id === "9"), false);
  const html = shelfCountSheetHtml({ area: "ZZ Area", shelf: "ZZ-S1", printedAt: "2026-12-23T18:00:00Z", parts: countRows, sortKey: "part" });
  assert.equal(html.includes("ZZ Old blade"), false);
  assert.equal(html.includes("ZZ-0<"), false);
  assert.match(html, /Item count:<\/strong> 8</);
});

test("printed count sheet shows category headers in order with sorted parts under each", () => {
  for (const sortKey of ["part", "name"]) {
    const html = shelfCountSheetHtml({ area: "ZZ Area", shelf: "ZZ-S1", printedAt: "2026-12-23T18:00:00Z", parts: countRows, sortKey });
    const headers = [...html.matchAll(/data-category="([^"]+)"/g)].map(m => m[1]);
    assert.deepEqual(headers, ["Blades", "Filters", "Hoses", "No category"]);
    const seq = [...html.matchAll(/data-category="([^"]+)"|data-part="([^"]+)"/g)].map(m => m[1] ? "[" + m[1] + "]" : m[2]);
    assert.deepEqual(seq, ["[Blades]", "ZZ-2", "ZZ-10", "[Filters]", "ZZ-4", "[Hoses]", "ZZ-2", "ZZ-10", "[No category]", "ZZ-1", "ZZ-3", "ZZ-7"]);
    const nums = [...html.matchAll(/class="count-num">(\d+)</g)].map(m => m[1]);
    assert.deepEqual(nums, ["1", "2", "3", "4", "5", "6", "7", "8"]);
  }
});
