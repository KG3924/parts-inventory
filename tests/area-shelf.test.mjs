import assert from "node:assert/strict";
import test from "node:test";
import {
  areaKey,
  areaList,
  areaText,
  canonicalArea,
  canonicalShelfInArea,
  groupByAreaThenShelf,
  missingAreaColumn,
  oldExportPlace,
  partsOnAreaShelf,
  placeText,
  removeFromShelfPayload,
  SEED_AREAS
} from "../src/shelves.js";

const zz = [
  { id: "1", name: "ZZ Blade 10in", part_number: "ZZ-10", area: "Mezzanine", location: "ZZ-A1" },
  { id: "2", name: "ZZ Blade 12in", part_number: "ZZ-12", area: "Parts Room", location: "ZZ-A1" },
  { id: "3", name: "ZZ Hose", part_number: "ZZ-H", area: "Mezzanine", location: "ZZ-A2" },
  { id: "4", name: "ZZ Pump", part_number: "ZZ-P", area: "Mezzanine", location: "ZZ-A10" },
  { id: "5", name: "ZZ Loose", part_number: "ZZ-L", area: "Mezzanine", location: "  " },
  { id: "6", name: "ZZ Spare", part_number: "ZZ-S", area: null, location: "ZZ-B2" },
  { id: "7", name: "ZZ Binless", part_number: "ZZ-N", area: null, location: null },
  { id: "8", name: "ZZ Named", part_number: "ZZ-M", area: null, location: "Mezzanine A1" },
  { id: "9", name: "ZZ Loft part", part_number: "ZZ-F", area: "ZZ Loft", location: "ZZ-C1" }
];

test("area key trims and ignores case", () => {
  assert.equal(areaKey("  Mezzanine "), "mezzanine");
  assert.equal(areaKey("MEZZANINE"), areaKey("mezzanine"));
  assert.equal(areaKey("   "), "");
  assert.equal(areaText("  Parts Room "), "Parts Room");
  assert.equal(areaText("   "), null);
});

test("area order is seeds, team-added A-Z, No area last, seeds listed at 0 parts", () => {
  const names = areaList(zz).map(a => a.name);
  assert.deepEqual(names, ["Mezzanine", "Parts Room", "Warehouse Rack", "ZZ Loft", "No area"]);
  const empty = areaList([]).map(a => a.name);
  assert.deepEqual(empty, ["Mezzanine", "Parts Room", "Warehouse Rack", "No area"]);
  assert.deepEqual(SEED_AREAS, ["Mezzanine", "Parts Room", "Warehouse Rack"]);
  const grouped = groupByAreaThenShelf([]);
  assert.deepEqual(grouped.areas.map(a => a.name + ":" + a.count), [
    "Mezzanine:0", "Parts Room:0", "Warehouse Rack:0", "No area:0"
  ]);
});

test("grouping by area then shelf keeps the same code in two areas apart", () => {
  const grouped = groupByAreaThenShelf(zz);
  const mezz = grouped.areas.find(a => a.name === "Mezzanine");
  const room = grouped.areas.find(a => a.name === "Parts Room");
  assert.deepEqual(mezz.shelves.map(s => s.code + ":" + s.count), ["ZZ-A1:1", "ZZ-A2:1", "ZZ-A10:1"]);
  assert.deepEqual(room.shelves.map(s => s.code + ":" + s.count), ["ZZ-A1:1"]);
  assert.equal(partsOnAreaShelf(zz, "Mezzanine", "ZZ-A1").map(p => p.id).join(","), "1");
  assert.equal(partsOnAreaShelf(zz, "Parts Room", "zz-a1").map(p => p.id).join(","), "2");
});

test("decision 1A puts area with no shelf in that area, not No area / no shelf", () => {
  const grouped = groupByAreaThenShelf(zz);
  const mezz = grouped.areas.find(a => a.name === "Mezzanine");
  const none = grouped.areas.find(a => a.name === "No area");
  assert.equal(mezz.none, 1);
  assert.equal(none.none, 1);
  assert.equal(mezz.count, 4);
});

test("decision 2A leaves Mezzanine A1 as a shelf under No area", () => {
  const grouped = groupByAreaThenShelf(zz);
  const none = grouped.areas.find(a => a.name === "No area");
  assert.equal(none.shelves.some(s => s.code === "Mezzanine A1" && s.count === 1), true);
  assert.equal(placeText(null, "Mezzanine A1"), "No area · Mezzanine A1");
});

test("place text covers all four Area · Shelf cases", () => {
  assert.equal(placeText("Mezzanine", "ZZ-A1"), "Mezzanine · ZZ-A1");
  assert.equal(placeText("Mezzanine", ""), "Mezzanine · No shelf");
  assert.equal(placeText("", "ZZ-A1"), "No area · ZZ-A1");
  assert.equal(placeText(null, null), "No area · No shelf");
});

test("shelf spelling snaps within the area first", () => {
  const rows = [
    { area: "Parts Room", location: "zz-a1" },
    { area: "Mezzanine", location: "ZZ-A1" }
  ];
  assert.equal(canonicalShelfInArea("ZZ-A1", rows, "Parts Room"), "zz-a1");
  assert.equal(canonicalShelfInArea("zz-a1", rows, "Mezzanine"), "ZZ-A1");
  assert.equal(canonicalShelfInArea("Shelf A-3", rows, "Mezzanine"), "Shelf A-3");
  assert.equal(canonicalArea("mezzanine", rows), "Mezzanine");
  assert.equal(canonicalArea("  zz loft ", [{ area: "ZZ Loft" }]), "ZZ Loft");
});

test("remove from shelf clears location only", () => {
  const payload = removeFromShelfPayload();
  assert.deepEqual(payload, { location: null });
  assert.equal(Object.prototype.hasOwnProperty.call(payload, "area"), false);
  assert.equal(Object.prototype.hasOwnProperty.call(payload, "qty"), false);
});

test("old-export import maps exact area names and leaves other shelves", () => {
  assert.deepEqual(oldExportPlace({ location: "mezzanine " }), { area: "Mezzanine", location: null });
  assert.deepEqual(oldExportPlace({ location: "PARTS ROOM" }), { area: "Parts Room", location: null });
  assert.deepEqual(oldExportPlace({ location: "Mezzanine A1" }), { area: null, location: "Mezzanine A1" });
  assert.deepEqual(oldExportPlace({ area: "Parts Room", location: "Mezzanine" }), { area: "Parts Room", location: "Mezzanine" });
});

test("missingAreaColumn tells missing-column errors from unrelated ones", () => {
  assert.equal(missingAreaColumn({ code: "PGRST204" }), true);
  assert.equal(missingAreaColumn({ code: "42703" }), true);
  assert.equal(missingAreaColumn({ message: "Could not find the 'area' column of 'inventory' in the schema cache" }), true);
  assert.equal(missingAreaColumn({ message: "column inventory.area does not exist" }), true);
  assert.equal(missingAreaColumn({ message: "new row violates row-level security policy for table inventory" }), false);
  assert.equal(missingAreaColumn({ message: "Area is required for this part" }), false);
  assert.equal(missingAreaColumn({ code: "PGRST204", message: "Could not find the 'vendor_part_number' column" }), false);
});
