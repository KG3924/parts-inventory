// Shelf grouping, shelf-card checks, and the Shelves screen.
// Stock changes go through shop_commit_qty. This file never writes qty.

import {
  BIN_ALL,
  BIN_NONE,
  appendBinBulkButtons,
  binFilterValue,
  binHeading,
  binsOn,
  filterPartsByBin,
  normalizeBin,
  removeChangedTicks,
  splitByBin
} from "./bins.js";

export const DEFAULT_GBP_SELL_FACTOR = 2.585;
export const SHELF_TZ = "America/Chicago";
export const SHELF_CODE_MAX = 40;
export const AREA_MAX = 40;
export const VENDOR_PART_MAX = 60;
export const NAME_MAX = 120;
export const PART_MAX = 40;
export const SEED_AREAS = ["Mezzanine", "Parts Room", "Warehouse Rack"];
export const NO_AREA_MARK = "__no_area__";
export const AREA_SCREEN_MARK = "__area__";
export const NO_SHELF_MARK = "__none__";
export const SHELF_SORT_KEY = "inv_shelf_sort";
export const SHELF_SORT_PART = "part";
export const SHELF_SORT_NAME = "name";

export function shelfKey(value) {
  return String(value == null ? "" : value).trim().toLowerCase();
}

export function shelfText(value) {
  const t = String(value == null ? "" : value).trim();
  return t ? t : null;
}

export function naturalShelfCompare(a, b) {
  return String(a).localeCompare(String(b), undefined, { numeric: true, sensitivity: "base" });
}

export function naturalPartCompare(a, b) {
  return String(a == null ? "" : a).localeCompare(String(b == null ? "" : b), undefined, { numeric: true, sensitivity: "base" });
}

export function readShelfSort(storage) {
  try {
    const store = storage || (typeof localStorage !== "undefined" ? localStorage : null);
    const value = store && store.getItem ? store.getItem(SHELF_SORT_KEY) : "";
    return value === SHELF_SORT_NAME ? SHELF_SORT_NAME : SHELF_SORT_PART;
  } catch (e) {
    return SHELF_SORT_PART;
  }
}

export function writeShelfSort(value, storage) {
  const next = value === SHELF_SORT_NAME ? SHELF_SORT_NAME : SHELF_SORT_PART;
  try {
    const store = storage || (typeof localStorage !== "undefined" ? localStorage : null);
    if (store && store.setItem) store.setItem(SHELF_SORT_KEY, next);
  } catch (e) { /* private mode can refuse storage */ }
  return next;
}

function partIsOff(item) {
  return !!(item && item.is_active === false);
}

export function sortShelfParts(parts, sortKey) {
  const key = sortKey === SHELF_SORT_NAME ? SHELF_SORT_NAME : SHELF_SORT_PART;
  return (parts || []).slice().sort((a, b) => {
    const off = (partIsOff(a) ? 1 : 0) - (partIsOff(b) ? 1 : 0);
    if (off) return off;
    if (key === SHELF_SORT_NAME) {
      const byName = String(a && a.name || "").localeCompare(String(b && b.name || ""), undefined, { numeric: true, sensitivity: "base" });
      if (byName) return byName;
      return naturalPartCompare(a && a.part_number, b && b.part_number);
    }
    const byPart = naturalPartCompare(a && a.part_number, b && b.part_number);
    if (byPart) return byPart;
    return String(a && a.name || "").localeCompare(String(b && b.name || ""), undefined, { numeric: true, sensitivity: "base" });
  });
}

export function stableShelfOrder(parts, heldIds, sortKey) {
  const list = parts || [];
  const byId = new Map();
  list.forEach(item => {
    if (item && item.id != null) byId.set(String(item.id), item);
  });
  const ordered = [];
  (heldIds || []).forEach(id => {
    const key = String(id);
    const hit = byId.get(key);
    if (!hit) return;
    ordered.push(hit);
    byId.delete(key);
  });
  return ordered.concat(sortShelfParts([...byId.values()], sortKey));
}

function compactFind(value) {
  return String(value == null ? "" : value).toLowerCase().replace(/[^a-z0-9]+/g, "");
}

export function shelfFindMatch(item, query) {
  const q = String(query == null ? "" : query).trim().toLowerCase();
  if (!q) return true;
  const part = String(item && item.part_number || "").toLowerCase();
  const name = String(item && item.name || "").toLowerCase();
  if (part.includes(q) || name.includes(q)) return true;
  const compact = compactFind(q);
  return !!(compact && (compactFind(part).includes(compact) || compactFind(name).includes(compact)));
}

export const NO_CATEGORY_LABEL = "No category";

function countCategoryText(item) {
  return String(item && item.category != null ? item.category : "").trim();
}

// Groups count sheet parts by category (A-Z, ignoring case). Blank or null
// categories go in one last group. Within each group, parts follow the shelf
// Sort choice (part # or name). Inactive parts are left out, as before.
export function groupCountSheetByCategory(parts, sortKey) {
  const groups = new Map();
  (parts || []).forEach(item => {
    if (!item || item.is_active === false) return;
    const text = countCategoryText(item);
    const key = text.toLowerCase();
    let group = groups.get(key);
    if (!group) {
      group = { key, label: text || NO_CATEGORY_LABEL, spellings: new Map(), parts: [] };
      groups.set(key, group);
    }
    if (text) group.spellings.set(text, (group.spellings.get(text) || 0) + 1);
    group.parts.push(item);
  });
  const list = [...groups.values()];
  list.forEach(group => {
    // Mixed spellings of one category: show the most common one, then the first A-Z.
    const spellings = [...group.spellings.entries()].sort((a, b) => (b[1] - a[1]) || (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
    if (spellings.length) group.label = spellings[0][0];
    group.parts = sortShelfParts(group.parts, sortKey);
    delete group.spellings;
  });
  list.sort((a, b) => {
    if (!a.key !== !b.key) return a.key ? -1 : 1;
    return a.key.localeCompare(b.key, undefined, { numeric: true, sensitivity: "base" })
      || (a.label < b.label ? -1 : a.label > b.label ? 1 : 0);
  });
  return list;
}

function escapeShelfHtml(value) {
  return String(value == null ? "" : value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function chicagoPrintDate(value) {
  const stamp = chicagoParts(value || new Date());
  if (!stamp) return "";
  return stamp.month + " " + stamp.day + ", " + stamp.year;
}

function qtyText(value) {
  const n = Number(value);
  return isFinite(n) ? String(n) : "0";
}

// Unboxed parts keep the category grouping. Boxes follow, one list per box.
export function countSheetGroups(parts, sortKey, binFilter) {
  const list = filterPartsByBin(parts || [], binFilter);
  const unboxed = list.filter(item => !normalizeBin(item && item.bin));
  const boxed = list.filter(item => item && item.is_active !== false && normalizeBin(item.bin));
  const boxes = splitByBin(boxed).boxes.map(box => ({ ...box, parts: sortShelfParts(box.parts, sortKey) }));
  return { categories: groupCountSheetByCategory(unboxed, sortKey), boxes };
}

// Shelf screen: unboxed parts keep their existing (possibly held) order.
export function orderShelfPartsByBin(ordered, sortKey) {
  const split = splitByBin(ordered);
  if (!split.boxes.length) return ordered;
  return split.unboxed.concat(...split.boxes.map(box => sortShelfParts(box.parts, sortKey)));
}

export function shelfCountSheetHtml(opts) {
  const options = opts || {};
  const area = areaText(options.area) || "No area";
  const shelf = shelfText(options.shelf) || "No shelf";
  const printed = chicagoPrintDate(options.printedAt);
  const grouped = countSheetGroups(options.parts, options.sortKey, options.binFilter);
  const groups = grouped.categories;
  const boxes = grouped.boxes;
  const parts = groups.flatMap(group => group.parts).concat(boxes.flatMap(box => box.parts));
  let index = 0;
  const partRow = item => {
    const part = item.part_number || "";
    const row = `<tr data-part="${escapeShelfHtml(part)}">`
      + `<td class="count-num">${index + 1}</td>`
      + `<td class="count-part">${escapeShelfHtml(part)}</td>`
      + `<td class="count-name">${escapeShelfHtml(item.name || "")}</td>`
      + `<td class="count-qty">${escapeShelfHtml(qtyText(item.qty))}</td>`
      + `<td class="count-qty">${escapeShelfHtml(qtyText(item.qty_used))}</td>`
      + `<td class="count-write"></td>`
      + `<td class="count-write"></td>`
      + `<td class="count-notes"></td>`
      + `</tr>`;
    index++;
    return row;
  };
  const rows = groups.map(group => {
    const header = `<tr class="count-category" data-category="${escapeShelfHtml(group.label)}"><th colspan="8">${escapeShelfHtml(group.label)} (${group.parts.length})</th></tr>`;
    return header + group.parts.map(partRow).join("");
  }).join("");
  const filtered = !!(options.binFilter && options.binFilter !== BIN_ALL);
  const emptyText = filtered ? "No active parts match this Box filter." : "No active parts on this shelf.";
  const empty = parts.length ? "" : `<tr><td colspan="8">${emptyText}</td></tr>`;
  const columnHead = `<tr>
          <th>#</th>
          <th>Part #</th>
          <th>Name</th>
          <th>New qty</th>
          <th>Used qty</th>
          <th>Counted New</th>
          <th>Counted Used</th>
          <th>Notes</th>
        </tr>`;
  const fixedCols = `<colgroup><col style="width:5%"><col style="width:17%"><col style="width:25%"><col style="width:8%"><col style="width:8%"><col style="width:10%"><col style="width:10%"><col style="width:17%"></colgroup>`;
  const separated = boxes.length > 0;
  const mainTable = !separated || groups.length ? `<table class="shelf-count-table${separated ? " count-fixed" : ""}">
      ${separated ? fixedCols : ""}<thead>
        ${columnHead}
      </thead>
      <tbody>${rows || empty}</tbody>
    </table>` : "";
  const boxTables = boxes.map(box => {
    // Long boxes must split across pages. Their thead repeats the box heading.
    const long = box.parts.length > 10;
    return `<table class="shelf-count-table count-fixed count-box-table${long ? " count-box-long" : ""}" data-box="${escapeShelfHtml(box.label)}">
      ${fixedCols}<thead>
        <tr class="count-box"><th colspan="8">${escapeShelfHtml(binHeading(box))}</th></tr>
        ${columnHead}
      </thead>
      <tbody>${box.parts.map(partRow).join("")}</tbody>
    </table>`;
  }).join("\n    ");
  let filterLine = "";
  if (filtered) {
    const label = options.binFilter === BIN_NONE ? "No box" : "Box: " + (boxes.length ? boxes[0].label : String(options.binFilter).replace(/^box:/, ""));
    filterLine = `<p class="shelf-count-meta"><strong>Printed:</strong> ${escapeShelfHtml(label)}</p>`;
  }
  return `<style>
    .shelf-count-sheet { font-family: system-ui, sans-serif; color: #111; font-size: 12px; }
    .shelf-count-sheet h1 { font-size: 18px; margin: 0 0 8px; }
    .shelf-count-meta { margin: 0 0 6px; }
    .shelf-count-writein { margin: 0 0 10px; }
    .shelf-count-writein span { display: inline-block; min-width: 12rem; border-bottom: 1px solid #111; margin-right: 1.25rem; }
    table.shelf-count-table { width: 100%; min-width: 720px; border-collapse: collapse; }
    table.shelf-count-table thead { display: table-header-group; }
    table.shelf-count-table th, table.shelf-count-table td { border: 1px solid #111; padding: 8px 6px; text-align: left; vertical-align: top; }
    table.shelf-count-table th { font-size: 11px; }
    table.shelf-count-table tr { break-inside: avoid; page-break-inside: avoid; }
    table.shelf-count-table .count-num, table.shelf-count-table .count-qty { width: 3.2rem; text-align: center; }
    table.shelf-count-table .count-write, table.shelf-count-table .count-notes { height: 2.1rem; min-width: 4.5rem; }
    table.shelf-count-table .count-notes { min-width: 7rem; }
    table.shelf-count-table tr.count-category th { background: #e6e6e6; font-size: 12px; font-weight: 700; padding: 6px; break-after: avoid; page-break-after: avoid; }
    table.shelf-count-table.count-fixed { table-layout: fixed; }
    table.shelf-count-table.count-fixed .count-num, table.shelf-count-table.count-fixed .count-qty { width: auto; }
    table.shelf-count-table.count-fixed .count-write, table.shelf-count-table.count-fixed .count-notes { min-width: 0; }
    table.shelf-count-table.count-fixed th, table.shelf-count-table.count-fixed td { overflow-wrap: anywhere; }
    table.shelf-count-table.count-box-table { margin-top: 14px; break-inside: avoid; page-break-inside: avoid; }
    table.shelf-count-table.count-box-long { break-inside: auto; page-break-inside: auto; }
    table.shelf-count-table tr.count-box th { background: #d9d9d9; border-top: 2px solid #111; font-size: 14px; font-weight: 700; break-after: avoid; page-break-after: avoid; }
    @media print { table.shelf-count-table { min-width: 0; } }
  </style>
  <div class="shelf-count-sheet">
    <h1>Shelf count sheet</h1>
    <p class="shelf-count-meta"><strong>Area:</strong> ${escapeShelfHtml(area)}</p>
    <p class="shelf-count-meta"><strong>Shelf:</strong> ${escapeShelfHtml(shelf)}</p>
    <p class="shelf-count-meta"><strong>Date printed:</strong> ${escapeShelfHtml(printed)}</p>
    <p class="shelf-count-meta"><strong>Item count:</strong> ${parts.length}</p>
    ${filterLine}
    <p class="shelf-count-writein"><strong>Counted by:</strong> <span></span></p>
    <p class="shelf-count-writein"><strong>Date counted:</strong> <span></span></p>
    ${mainTable}
    ${boxTables}
  </div>`;
}

export function shelfCountPrintPageCss() {
  return "@media print { @page { size: letter landscape; margin: 0.45in; } }";
}

export function canonicalShelf(typed, items) {
  const t = String(typed == null ? "" : typed).trim();
  if (!t) return "";
  const key = t.toLowerCase();
  const list = items || [];
  for (let i = 0; i < list.length; i++) {
    const loc = shelfText(list[i] && list[i].location);
    if (loc && loc.toLowerCase() === key) return loc;
  }
  return t;
}

export function shelfCodeProblem(typed) {
  const t = String(typed == null ? "" : typed).trim();
  if (!t) return "Enter a shelf code.";
  if (t.length > SHELF_CODE_MAX) return "Shelf code must be 40 characters or fewer.";
  return "";
}

export function groupShelves(items) {
  const map = new Map();
  let none = 0;
  (items || []).forEach(item => {
    const loc = shelfText(item && item.location);
    if (!loc) { none++; return; }
    const key = loc.toLowerCase();
    const hit = map.get(key);
    if (hit) hit.count++;
    else map.set(key, { code: loc, count: 1 });
  });
  const shelves = [...map.values()].sort((a, b) => naturalShelfCompare(a.code, b.code));
  return { shelves, none };
}

export function partsOnShelf(items, code) {
  const key = shelfKey(code);
  if (!key) return [];
  return (items || []).filter(item => shelfKey(item && item.location) === key);
}

export function partsWithNoShelf(items) {
  return (items || []).filter(item => !shelfText(item && item.location));
}

export function ceilTo5(n) {
  const x = Number(n);
  if (!isFinite(x) || x <= 0) return 0;
  return Math.ceil(x / 5 - 1e-9) * 5;
}

export function sellFromListFactor(list, factor) {
  const l = Number(list), f = Number(factor);
  if (!(isFinite(l) && l > 0 && isFinite(f) && f > 0)) return null;
  return ceilTo5(l * f);
}

export function pricingProfile(source) {
  const s = String(source || "").trim().toLowerCase();
  if (s === "wynn" || s.startsWith("wynn ") || s === "hepworth") {
    return { code: "GBP", symbol: "£", label: "List price (£ GBP)", factorLabel: "GBP → sell factor", defaultFactor: DEFAULT_GBP_SELL_FACTOR, usesFx: true };
  }
  if (s === "ffs" || s.includes("fluid")) {
    return { code: "EUR", symbol: "€", label: "List price (€ EUR)", factorLabel: "EUR → sell factor", defaultFactor: null, usesFx: true };
  }
  if (s === "alu" || s.startsWith("alu ")) {
    return { code: "NOK", symbol: "kr", label: "List price (kr NOK)", factorLabel: "NOK → sell factor", defaultFactor: null, usesFx: true };
  }
  return { code: "USD", symbol: "$", label: "List price ($ USD)", factorLabel: "USD sell factor (optional)", defaultFactor: 1, usesFx: false };
}

export function factorIsExplicitZero(value) {
  if (value == null) return false;
  const t = String(value).trim();
  if (t === "") return false;
  const n = Number(t);
  return isFinite(n) && n === 0;
}

export function factorNotSet(value) {
  if (value == null || value === "") return true;
  const n = Number(value);
  return !isFinite(n) || n <= 0;
}

export function cardSellFactor(item) {
  const raw = item && item.sell_factor;
  if (factorIsExplicitZero(raw)) return null;
  const saved = Number(raw);
  if (isFinite(saved) && saved > 0) return saved;
  const profile = pricingProfile(item && item.source);
  return profile.defaultFactor != null ? profile.defaultFactor : null;
}

export function factorNotSetNote(item) {
  const raw = item && item.sell_factor;
  if (!factorNotSet(raw)) return "";
  if (factorIsExplicitZero(raw)) return "Factor not set";
  const profile = pricingProfile(item && item.source);
  return profile.defaultFactor != null ? "Factor not set - using default" : "Factor not set";
}

export function parseSellFactor(raw) {
  const t = String(raw == null ? "" : raw).trim();
  if (t === "") return { blank: true, value: null, notSet: true };
  if (!/^\d+(\.\d+)?$|^\.\d+$/.test(t)) {
    if (/^-\d/.test(t) || t === "-") {
      return { error: "Sell factor can't be negative. Use 0 or leave it blank if it is not set yet." };
    }
    return { error: "Sell factor must be a number, 0 or more." };
  }
  const n = Number(t);
  if (!isFinite(n)) return { error: "Sell factor must be a number, 0 or more." };
  return { blank: false, value: n, notSet: n <= 0 };
}

export function partNumberKey(value) {
  return String(value == null ? "" : value).trim().toLowerCase();
}

export function findPartNumberClash(rows, partNumber, exceptId) {
  const key = partNumberKey(partNumber);
  if (!key) return null;
  return (rows || []).find(row => row && row.id !== exceptId && partNumberKey(row.part_number) === key) || null;
}

export function escapeLikeExact(value) {
  return String(value == null ? "" : value).replace(/\\/g, "\\\\").replace(/%/g, "\\%").replace(/_/g, "\\_");
}

export function parseShelfPrice(raw, kind) {
  const label = kind === "list" ? "List" : "Sell";
  let t = String(raw == null ? "" : raw).trim();
  if (t.startsWith("$")) t = t.slice(1).trim();
  if (t === "") return { blank: true, value: null };
  if (/^-\d/.test(t) || t === "-") {
    return { error: label === "List" ? "List price can't be negative." : "Sell price can't be negative." };
  }
  if (!/^\d+(\.\d+)?$|^\.\d+$/.test(t)) {
    return { error: label + " price must be a number, 0 or more." };
  }
  return { blank: false, value: Number(t) };
}

export function parseShelfCount(raw) {
  const t = String(raw == null ? "" : raw).trim();
  if (!/^\d+$/.test(t)) return { error: "Count must be a whole number, 0 or more." };
  return { value: Number(t) };
}

export function trimVendorPart(raw) {
  const t = String(raw == null ? "" : raw).trim();
  return t ? t : null;
}

export function vendorPartProblem(raw) {
  const t = String(raw == null ? "" : raw).trim();
  if (t.length > VENDOR_PART_MAX) return "Vendor part # must be 60 characters or fewer.";
  return "";
}

export function priceNumber(value) {
  if (value == null || value === "") return null;
  const n = Number(value);
  return isFinite(n) ? n : null;
}

export function samePrice(a, b) {
  const na = priceNumber(a);
  const nb = priceNumber(b);
  if (na == null && nb == null) return true;
  if (na == null || nb == null) return false;
  return na === nb;
}

export function sameText(a, b) {
  return String(a == null ? "" : a) === String(b == null ? "" : b);
}

function sameCount(a, b) {
  const left = String(a == null ? "" : a).trim();
  const right = String(b == null ? "" : b).trim();
  if (/^\d+$/.test(left) && /^\d+$/.test(right)) return Number(left) === Number(right);
  return left === right;
}

export function shelfCardDirty(draft, shown) {
  if (!draft || !shown) return false;
  return !(sameText(draft.name, shown.name) && sameText(draft.part, shown.part) && sameText(draft.vendor, shown.vendor)
    && samePrice(draft.list, shown.list) && samePrice(draft.sell, shown.sell) && sameCount(draft.count, shown.count)
    && sameText(draft.notes, shown.notes) && sameText(draft.area, shown.area));
}

function chicagoParts(value) {
  const date = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(date.getTime())) return null;
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: SHELF_TZ,
    month: "short",
    day: "numeric",
    year: "numeric",
    hour: "numeric",
    minute: "2-digit",
    hour12: true
  }).formatToParts(date);
  const get = type => (parts.find(part => part.type === type) || {}).value || "";
  return {
    ymd: new Intl.DateTimeFormat("en-CA", { timeZone: SHELF_TZ, year: "numeric", month: "2-digit", day: "2-digit" }).format(date),
    year: get("year"),
    month: get("month"),
    day: get("day"),
    hour: get("hour"),
    minute: get("minute"),
    dayPeriod: get("dayPeriod")
  };
}

export function shelfUpdatedToday(item, now) {
  const stamp = chicagoParts(item && item.updated_at);
  const today = chicagoParts(now || new Date());
  return !!(stamp && today && stamp.ymd === today.ymd);
}

export function shelfSavedLine(item, now) {
  const stamp = chicagoParts(item && item.updated_at);
  if (!stamp) return "Save time unknown";
  const today = chicagoParts(now || new Date());
  const time = stamp.hour + ":" + stamp.minute + " " + stamp.dayPeriod;
  const when = today && stamp.ymd === today.ymd ? ("Saved today " + time) : ("Saved " + stamp.month + " " + stamp.day + ", " + time);
  const who = String(item && item.updated_by || "").trim();
  return who ? (when + " · " + who) : when;
}

export function shelfUpdatedMark(item, now) {
  return shelfUpdatedToday(item, now) ? "Updated today" : "Not updated today";
}

export function missingVendorColumn(error) {
  if (!error) return false;
  const code = String(error.code || "");
  if (code === "PGRST204" || code === "42703") return true;
  return /vendor_part_number/i.test(String(error.message || ""));
}

export function areaKey(value) {
  return String(value == null ? "" : value).trim().toLowerCase();
}

export function areaText(value) {
  const t = String(value == null ? "" : value).trim();
  return t ? t : null;
}

export function trimAreaEnds(value) {
  return String(value == null ? "" : value).replace(/^[ \t\n\r]+|[ \t\n\r]+$/g, "");
}

export function areaProblem(typed) {
  const t = String(typed == null ? "" : typed).trim();
  if (t.length > AREA_MAX) return "Area must be 40 characters or fewer.";
  return "";
}

function seedSpelling(key) {
  for (let i = 0; i < SEED_AREAS.length; i++) {
    if (areaKey(SEED_AREAS[i]) === key) return SEED_AREAS[i];
  }
  return "";
}

export function firstAreaSpelling(items) {
  const map = new Map();
  SEED_AREAS.forEach(name => map.set(areaKey(name), name));
  (items || []).forEach(item => {
    const text = areaText(item && item.area);
    if (!text) return;
    const key = areaKey(text);
    if (!map.has(key)) map.set(key, seedSpelling(key) || text);
  });
  return map;
}

export function canonicalArea(typed, items) {
  const t = String(typed == null ? "" : typed).trim();
  if (!t) return "";
  const key = t.toLowerCase();
  const seed = seedSpelling(key);
  if (seed) return seed;
  const hit = firstAreaSpelling(items).get(key);
  return hit || t;
}

export function areaList(items) {
  const spellings = firstAreaSpelling(items);
  const extras = [];
  spellings.forEach((name, key) => {
    if (!seedSpelling(key)) extras.push(name);
  });
  extras.sort((a, b) => a.localeCompare(b, undefined, { sensitivity: "base" }));
  const list = SEED_AREAS.map(name => ({ name, key: areaKey(name) }));
  extras.forEach(name => list.push({ name, key: areaKey(name) }));
  list.push({ name: "No area", key: "" });
  return list;
}

export function canonicalShelfInArea(typed, items, area) {
  const t = String(typed == null ? "" : typed).trim();
  if (!t) return "";
  const key = t.toLowerCase();
  const want = areaKey(area);
  const list = items || [];
  for (let i = 0; i < list.length; i++) {
    if (areaKey(list[i] && list[i].area) !== want) continue;
    const loc = shelfText(list[i] && list[i].location);
    if (loc && loc.toLowerCase() === key) return loc;
  }
  return canonicalShelf(t, list);
}

export function partsOnAreaShelf(items, area, code) {
  const wantArea = areaKey(area);
  const wantShelf = shelfKey(code);
  if (!wantShelf) return [];
  return (items || []).filter(item => areaKey(item && item.area) === wantArea && shelfKey(item && item.location) === wantShelf);
}

export function partsOnAreaNoShelf(items, area) {
  const wantArea = areaKey(area);
  return (items || []).filter(item => areaKey(item && item.area) === wantArea && !shelfText(item && item.location));
}

export function placeText(area, shelf) {
  const a = areaText(area) || "No area";
  const s = shelfText(shelf) || "No shelf";
  return a + " · " + s;
}

export function groupByAreaThenShelf(items) {
  const buckets = new Map();
  areaList(items).forEach(entry => {
    buckets.set(entry.key, { name: entry.name, key: entry.key, count: 0, shelves: [], none: 0 });
  });
  (items || []).forEach(item => {
    const key = areaKey(item && item.area);
    let bucket = buckets.get(key);
    if (!bucket) {
      const name = canonicalArea(item && item.area, items) || areaText(item && item.area) || "No area";
      bucket = { name, key, count: 0, shelves: [], none: 0 };
      buckets.set(key, bucket);
    }
    bucket.count++;
    const loc = shelfText(item && item.location);
    if (!loc) { bucket.none++; return; }
    const shelfHit = bucket.shelves.find(s => s.code.toLowerCase() === loc.toLowerCase());
    if (shelfHit) shelfHit.count++;
    else bucket.shelves.push({ code: loc, count: 1 });
  });
  const areas = areaList(items).map(entry => {
    const bucket = buckets.get(entry.key);
    bucket.shelves.sort((a, b) => naturalShelfCompare(a.code, b.code));
    return bucket;
  });
  return { areas };
}

export function seedAreaFromLocation(location) {
  const key = trimAreaEnds(location).toLowerCase();
  return seedSpelling(key) || null;
}

export function oldExportPlace(row) {
  const hasArea = row && Object.prototype.hasOwnProperty.call(row, "area") && areaText(row.area);
  if (hasArea) {
    return { area: areaText(row.area), location: row.location == null || row.location === "" ? null : row.location };
  }
  const moved = seedAreaFromLocation(row && row.location);
  if (moved) return { area: moved, location: null };
  return { area: null, location: row && row.location ? row.location : null };
}

export function removeFromShelfPayload() {
  return { location: null };
}

export function missingAreaColumn(error) {
  if (!error) return false;
  const code = String(error.code || "");
  const msg = String(error.message || "");
  const namesOther = /vendor_part_number|qty_used|exclude_from_valuation|list_price|list_currency|sell_factor|\blocation\b|\bcategory\b|\bbarcode\b/i.test(msg);
  const namesArea = /(^|[^a-z_])area([^a-z_]|$)/i.test(msg);
  if (code === "PGRST204" || code === "42703") {
    if (namesOther && !namesArea) return false;
    return true;
  }
  const missingish = /column|schema cache|does not exist|could not find/i.test(msg);
  return missingish && namesArea;
}

export function labelShelfFilterValue(area, shelf, none) {
  const a = areaKey(area) ? encodeURIComponent(areaText(area) || "") : NO_AREA_MARK;
  const s = none || !shelfKey(shelf) ? NO_SHELF_MARK : encodeURIComponent(shelfText(shelf) || "");
  return a + "\t" + s;
}

export function parseLabelShelfFilter(value) {
  const raw = String(value || "");
  if (!raw) return { all: true };
  const tab = raw.indexOf("\t");
  if (tab < 0) return { legacy: true, shelf: raw };
  const areaPart = raw.slice(0, tab);
  const shelfPart = raw.slice(tab + 1);
  const area = areaPart === NO_AREA_MARK ? "" : decodeURIComponent(areaPart);
  const none = shelfPart === NO_SHELF_MARK;
  const shelf = none ? "" : decodeURIComponent(shelfPart);
  return { all: false, area, shelf, none };
}

export function historyAreaValue(area) {
  const text = areaText(area);
  return text ? text : NO_AREA_MARK;
}

export function areaFromHistory(mark) {
  if (mark == null || mark === "" || mark === NO_AREA_MARK) return "";
  return String(mark);
}

export function labelTickState() {
  return { ids: new Set() };
}

export function tickVisible(state, ids) {
  (ids || []).forEach(id => { if (id) state.ids.add(String(id)); });
  return state;
}

export function clearTicks(state) {
  state.ids.clear();
  return state;
}

export function generateTickIds(state, visibleCheckedIds) {
  (visibleCheckedIds || []).forEach(id => { if (id) state.ids.add(String(id)); });
  return [...state.ids];
}

export function hiddenTickCount(selectedIds, visibleIds) {
  const vis = new Set((visibleIds || []).map(String));
  return (selectedIds || []).filter(id => !vis.has(String(id))).length;
}

function shop() {
  return window.InmarShop || {};
}

function inventoryRows() {
  return shop().inventory || [];
}

function partOff(item) {
  return !!(window.isPartInactive && window.isPartInactive(item));
}

function activeRows() {
  return inventoryRows().filter(item => !partOff(item));
}

function inactiveCount(pred) {
  return inventoryRows().filter(item => partOff(item) && pred(item)).length;
}

function countText(active, inactive) {
  if (window.shelfCountText) return window.shelfCountText(active, inactive);
  return inactive ? (active + " +" + inactive + " inactive") : String(active);
}

function shelfShowInactive() {
  return !!(window.showInactiveOn && window.showInactiveOn("shelves"));
}

function shownParts(parts) {
  const active = parts.filter(item => !partOff(item));
  const inactive = parts.filter(item => partOff(item));
  if (shelfShowInactive()) return active.concat(inactive);
  return active.concat(inactive.filter(item => {
    const card = document.querySelector('.shelf-card[data-id="' + item.id + '"]');
    return !!(card && state.drafts.has(item.id) && state.shown.get(item.id) && shelfCardDirty(state.drafts.get(item.id), state.shown.get(item.id)));
  }));
}

function el(tag, attrs, text) {
  const node = document.createElement(tag);
  if (attrs) {
    Object.keys(attrs).forEach(key => {
      if (key === "className") node.className = attrs[key];
      else if (key === "text") node.textContent = attrs[key];
      else node.setAttribute(key, attrs[key]);
    });
  }
  if (text != null) node.textContent = text;
  return node;
}

const state = {
  open: null,
  openArea: "",
  areaView: false,
  noneView: false,
  addQuery: "",
  addTicks: new Set(),
  drafts: new Map(),
  shown: new Map(),
  noneShelfCode: "",
  notUpdatedOnly: false,
  findQuery: "",
  sortKey: SHELF_SORT_PART,
  heldIds: [],
  listScroll: 0,
  findFocus: false,
  printBox: "all",
  printBoxPlace: "",
  binSelecting: false,
  binTicksPlace: "",
  binTicks: new Set()
};

export function shelfScreenDirty() {
  if (shopPanelName() !== "shelves") return false;
  let dirty = false;
  state.drafts.forEach((draft, id) => {
    const shown = state.shown.get(id);
    if (!shown) return;
    if (shelfCardDirty(draft, shown)) dirty = true;
  });
  return dirty;
}

export function discardShelfDrafts() {
  state.drafts = new Map();
  state.addTicks = new Set();
}

function shopPanelName() {
  return typeof window.currentPanelName === "function" ? window.currentPanelName() : "";
}

function sameDraft(a, b) {
  return !shelfCardDirty(a, b);
}

function moneyText(value) {
  if (value == null || value === "") return "";
  const n = Number(value);
  return isFinite(n) ? n.toFixed(2) : String(value);
}

function snapshotFromItem(item) {
  return {
    name: item.name || "",
    part: item.part_number || "",
    vendor: item.vendor_part_number || "",
    list: item.list_price == null ? "" : String(item.list_price),
    sell: item.sell_price == null ? "" : String(item.sell_price),
    count: String(item.qty || 0),
    notes: item.notes || "",
    area: item.area || "",
    listPrice: item.list_price == null ? null : item.list_price,
    sellPrice: item.sell_price == null ? null : item.sell_price,
    qty: item.qty || 0
  };
}

function readCard(card) {
  return {
    name: card.querySelector("[data-f=name]").value,
    part: card.querySelector("[data-f=part]").value,
    vendor: card.querySelector("[data-f=vendor]") ? card.querySelector("[data-f=vendor]").value : "",
    list: card.querySelector("[data-f=list]").value,
    sell: card.querySelector("[data-f=sell]").value,
    count: card.querySelector("[data-f=count]").value,
    notes: card.querySelector("[data-f=notes]").value,
    area: card.querySelector("[data-f=area]") ? card.querySelector("[data-f=area]").value : ""
  };
}

function markUnsaved(card) {
  const id = card.getAttribute("data-id");
  const shown = state.shown.get(id);
  const draft = readCard(card);
  state.drafts.set(id, draft);
  const mark = card.querySelector(".shelf-unsaved");
  if (mark) mark.hidden = !shown || sameDraft(draft, shown);
}

function hasLocation() {
  return shop().hasLocationColumn !== false;
}

function hasVendor() {
  return shop().hasVendorPartColumn !== false;
}

function hasArea() {
  return shop().hasAreaColumn === true;
}

function currentArea() {
  return state.openArea || "";
}

function shelfPlaceTitle(area, code, none) {
  if (!hasArea()) return none ? "No shelf yet" : code;
  return placeText(area, none ? "" : code);
}

function onThisPlace(item, area, code, none) {
  if (hasArea()) {
    if (areaKey(item && item.area) !== areaKey(area)) return false;
    if (none) return !shelfText(item && item.location);
    return shelfKey(item && item.location) === shelfKey(code);
  }
  if (none) return !shelfText(item && item.location);
  return shelfKey(item && item.location) === shelfKey(code);
}

function partsHere() {
  const rows = inventoryRows();
  let parts;
  if (!hasArea()) {
    parts = state.noneView ? partsWithNoShelf(rows) : partsOnShelf(rows, state.open);
  } else if (state.noneView) {
    parts = partsOnAreaNoShelf(rows, currentArea());
  } else {
    parts = partsOnAreaShelf(rows, currentArea(), state.open);
  }
  return shownParts(parts);
}

export function renderShelves(opts) {
  const root = document.getElementById("shelves-root");
  if (!root) return;
  const preserve = !!(opts && opts.preserve);
  if (!preserve) {
    const st = history.state || {};
    if (st.panel === "shelves" && st.shelf) {
      restoreFromHistory(st);
    } else if (st.panel === "shelves" && !st.shelf) {
      state.open = null;
      state.openArea = "";
      state.areaView = false;
      state.noneView = false;
    }
  } else {
    root.querySelectorAll(".shelf-card").forEach(card => {
      state.drafts.set(card.getAttribute("data-id"), readCard(card));
    });
    const search = document.getElementById("shelf-add-search");
    if (search) state.addQuery = search.value;
    const find = document.getElementById("shelf-find");
    if (find) {
      state.findQuery = find.value;
      state.findFocus = document.activeElement === find;
    }
    const sort = document.getElementById("shelf-sort");
    if (sort) state.sortKey = sort.value === SHELF_SORT_NAME ? SHELF_SORT_NAME : SHELF_SORT_PART;
    state.listScroll = window.scrollY || document.documentElement.scrollTop || 0;
    root.querySelectorAll(".shelf-add-tick").forEach(box => {
      if (box.checked) state.addTicks.add(box.value);
      else state.addTicks.delete(box.value);
    });
  }
  root.replaceChildren();
  if (!hasLocation()) {
    root.appendChild(el("p", { className: "hint", text: "Shelf field missing. Tell Kyle." }));
    return;
  }
  if (!hasArea()) root.appendChild(el("p", { className: "hint", id: "area-missing-hint", text: "Area needs the sg2_area_shelf SQL step." }));
  if (state.areaView) renderAreaScreen(root);
  else if (!state.open && !state.noneView) renderShelfList(root);
  else renderShelfDetail(root);
}

function restoreFromHistory(st) {
  state.areaView = false;
  state.noneView = false;
  state.open = null;
  state.openArea = "";
  if (hasArea() && st.area) {
    state.openArea = areaFromHistory(st.area);
    if (st.shelf === AREA_SCREEN_MARK) {
      state.areaView = true;
      return;
    }
    if (st.shelf === NO_SHELF_MARK) {
      state.noneView = true;
      return;
    }
    state.open = st.shelf;
    return;
  }
  state.open = st.shelf === NO_SHELF_MARK ? null : st.shelf;
  state.noneView = st.shelf === NO_SHELF_MARK;
}

function shelfListSource() {
  return shelfShowInactive() ? inventoryRows() : activeRows();
}

function renderShelfList(root) {
  const card = el("div", { className: "card" });
  card.appendChild(el("h2", { text: "Shelves" }));
  if (!hasArea()) {
    const grouped = groupShelves(activeRows());
    const listed = groupShelves(shelfListSource());
    listed.shelves.forEach(shelf => {
      const btn = el("button", { type: "button", className: "secondary tap shelf-row" });
      const active = (grouped.shelves.find(row => shelfKey(row.code) === shelfKey(shelf.code)) || { count: 0 }).count;
      const extra = inactiveCount(item => shelfKey(item.location) === shelfKey(shelf.code));
      btn.textContent = shelf.code + " (" + countText(active, extra) + ")";
      btn.addEventListener("click", () => openShelf(shelf.code));
      card.appendChild(btn);
    });
    const none = el("button", { type: "button", className: "secondary tap shelf-row" });
    none.textContent = "No shelf yet (" + countText(grouped.none, inactiveCount(item => !shelfText(item.location))) + ")";
    none.addEventListener("click", () => openShelf("__none__"));
    card.appendChild(none);
    const label = el("label", { for: "shelf-code", text: "New shelf code" });
    const input = el("input", { id: "shelf-code", type: "text", maxlength: "40", autocomplete: "off" });
    input.placeholder = "e.g. A1-03";
    const hint = el("p", { className: "hint", text: "e.g. A1-03" });
    const openBtn = el("button", { type: "button", className: "tap", text: "Open shelf" });
    openBtn.addEventListener("click", () => {
      const problem = shelfCodeProblem(input.value);
      if (problem) { shop().showStatus(problem, "error"); return; }
      const code = canonicalShelf(input.value, inventoryRows());
      openShelf(code);
    });
    card.appendChild(label);
    card.appendChild(input);
    card.appendChild(hint);
    card.appendChild(openBtn);
    appendShelfShow(card);
    root.appendChild(card);
    return;
  }

  const grouped = groupByAreaThenShelf(activeRows());
  const listed = groupByAreaThenShelf(shelfListSource());
  listed.areas.forEach(area => {
    const activeArea = grouped.areas.find(row => areaKey(row.key ? row.name : "") === areaKey(area.key ? area.name : "")) || { count: 0, shelves: [], none: 0 };
    const heading = el("button", { type: "button", className: "secondary tap area-heading" });
    const areaExtra = inactiveCount(item => areaKey(item.area) === areaKey(area.key ? area.name : ""));
    heading.textContent = area.name + " (" + countText(activeArea.count, areaExtra) + ")";
    heading.addEventListener("click", () => openAreaScreen(area.key ? area.name : ""));
    card.appendChild(heading);
    area.shelves.forEach(shelf => {
      const btn = el("button", { type: "button", className: "secondary tap shelf-row" });
      const active = (activeArea.shelves.find(row => shelfKey(row.code) === shelfKey(shelf.code)) || { count: 0 }).count;
      const extra = inactiveCount(item => areaKey(item.area) === areaKey(area.key ? area.name : "") && shelfKey(item.location) === shelfKey(shelf.code));
      btn.textContent = shelf.code + " (" + countText(active, extra) + ")";
      btn.addEventListener("click", () => openShelf(shelf.code, area.key ? area.name : ""));
      card.appendChild(btn);
    });
    const noneExtra = inactiveCount(item => areaKey(item.area) === areaKey(area.key ? area.name : "") && !shelfText(item.location));
    if (activeArea.none > 0 || (shelfShowInactive() && noneExtra > 0)) {
      const none = el("button", { type: "button", className: "secondary tap area-none-row" });
      none.textContent = area.key ? ("No shelf (" + countText(activeArea.none, noneExtra) + ")") : ("No area / no shelf (" + countText(activeArea.none, noneExtra) + ")");
      none.addEventListener("click", () => openShelf("__none__", area.key ? area.name : ""));
      card.appendChild(none);
    }
  });

  card.appendChild(el("label", { for: "shelf-area", text: "Area" }));
  const areaPick = el("select", { id: "shelf-area" });
  areaList(inventoryRows()).forEach(entry => {
    const opt = el("option");
    opt.value = entry.key ? entry.name : NO_AREA_MARK;
    opt.textContent = entry.name;
    areaPick.appendChild(opt);
  });
  card.appendChild(areaPick);
  const label = el("label", { for: "shelf-code", text: "Shelf code" });
  const input = el("input", { id: "shelf-code", type: "text", maxlength: "40", autocomplete: "off" });
  input.placeholder = "e.g. A1-03";
  const hint = el("p", { className: "hint", text: "e.g. A1-03" });
  const openBtn = el("button", { type: "button", className: "tap", text: "Open shelf" });
  openBtn.addEventListener("click", () => {
    const problem = shelfCodeProblem(input.value);
    if (problem) { shop().showStatus(problem, "error"); return; }
    const areaName = areaPick.value === NO_AREA_MARK ? "" : areaPick.value;
    const code = canonicalShelfInArea(input.value, inventoryRows(), areaName);
    openShelf(code, areaName);
  });
  card.appendChild(label);
  card.appendChild(input);
  card.appendChild(hint);
  card.appendChild(openBtn);
  appendShelfShow(card);
  root.appendChild(card);
}

function appendShelfShow(card) {
  if (!(window.inactiveFeaturesOn && window.inactiveFeaturesOn())) {
    if (window.inactiveFeaturesOn) card.appendChild(el("p", { className: "hint", text: "Inactive parts need the inactive_parts SQL step." }));
    return;
  }
  const lab = el("label", { className: "inactive-show" });
  const box = el("input", { type: "checkbox", id: "shelves-show-inactive" });
  box.checked = shelfShowInactive();
  box.addEventListener("change", () => {
    if (window.setShowInactive) window.setShowInactive("shelves", box.checked);
    renderShelves({ preserve: true });
  });
  lab.appendChild(box);
  lab.appendChild(document.createTextNode(" Show inactive"));
  card.appendChild(lab);
}

function pushShelfHistory(shelfMark, areaName) {
  const st = history.state || {};
  const next = { panel: "shelves", depth: (st.depth || 0) + 1, shelf: shelfMark };
  if (hasArea()) next.area = historyAreaValue(areaName);
  history.pushState(next, "", window.viewUrl ? window.viewUrl("shelves") : location.href);
  if (typeof window.noteShopHistory === "function") window.noteShopHistory(next);
}

function openAreaScreen(areaName) {
  if (shelfScreenDirty() && !confirm("Leave without saving? Your changes will be lost.")) return;
  state.areaView = true;
  state.open = null;
  state.noneView = false;
  state.openArea = areaName || "";
  state.addQuery = "";
  state.addTicks = new Set();
  state.drafts = new Map();
  pushShelfHistory(AREA_SCREEN_MARK, state.openArea);
  renderShelves({ preserve: false });
}

function openShelf(code, areaName) {
  if (shelfScreenDirty() && !confirm("Leave without saving? Your changes will be lost.")) return;
  state.areaView = false;
  state.open = code === "__none__" ? null : code;
  state.noneView = code === "__none__";
  if (hasArea()) state.openArea = areaName == null ? currentArea() : (areaName || "");
  else state.openArea = "";
  state.addQuery = "";
  state.addTicks = new Set();
  state.drafts = new Map();
  state.noneShelfCode = "";
  state.notUpdatedOnly = false;
  state.findQuery = "";
  state.heldIds = [];
  state.listScroll = 0;
  state.findFocus = false;
  state.sortKey = readShelfSort();
  pushShelfHistory(code, state.openArea);
  renderShelves({ preserve: false });
}

function renderAreaScreen(root) {
  const areaName = currentArea();
  const title = areaName || "No area";
  const grouped = groupByAreaThenShelf(activeRows());
  const listed = groupByAreaThenShelf(shelfListSource());
  const bucket = grouped.areas.find(a => areaKey(a.key ? a.name : "") === areaKey(areaName)) || { shelves: [], none: 0, name: title };
  const listedBucket = listed.areas.find(a => areaKey(a.key ? a.name : "") === areaKey(areaName)) || bucket;
  const card = el("div", { className: "card" });
  const heading = el("h2");
  heading.textContent = title;
  card.appendChild(heading);
  listedBucket.shelves.forEach(shelf => {
    const btn = el("button", { type: "button", className: "secondary tap shelf-row" });
    const active = (bucket.shelves.find(row => shelfKey(row.code) === shelfKey(shelf.code)) || { count: 0 }).count;
    const extra = inactiveCount(item => areaKey(item.area) === areaKey(areaName) && shelfKey(item.location) === shelfKey(shelf.code));
    btn.textContent = shelf.code + " (" + countText(active, extra) + ")";
    btn.addEventListener("click", () => openShelf(shelf.code, areaName));
    card.appendChild(btn);
  });
  const noneExtra = inactiveCount(item => areaKey(item.area) === areaKey(areaName) && !shelfText(item.location));
  if (bucket.none > 0 || (shelfShowInactive() && noneExtra > 0)) {
    const none = el("button", { type: "button", className: "secondary tap area-none-row" });
    none.textContent = areaName ? ("No shelf (" + countText(bucket.none, noneExtra) + ")") : ("No area / no shelf (" + countText(bucket.none, noneExtra) + ")");
    none.addEventListener("click", () => openShelf("__none__", areaName));
    card.appendChild(none);
  }
  card.appendChild(addToAreaBlock(areaName));
  appendShelfShow(card);
  root.appendChild(card);
}

function addToAreaBlock(areaName) {
  const wrap = el("div", { className: "shelf-add" });
  const label = el("label", { for: "shelf-add-search", text: "Add parts to this area" });
  const input = el("input", {
    id: "shelf-add-search",
    type: "search",
    name: "shelf-add-lookup",
    autocomplete: "off",
    autocorrect: "off",
    autocapitalize: "off",
    spellcheck: "false",
    enterkeyhint: "search"
  });
  input.value = state.addQuery;
  const results = el("div", { id: "shelf-add-results" });
  const addBtn = el("button", { type: "button", className: "tap", id: "shelf-add-btn" });
  const paint = () => {
    state.addQuery = input.value;
    paintAreaAddResults(results, areaName, addBtn);
  };
  input.addEventListener("input", paint);
  wrap.appendChild(label);
  wrap.appendChild(input);
  wrap.appendChild(results);
  wrap.appendChild(addBtn);
  appendBinBulkButtons(wrap, "area-add", () => selectedAreaAddIds(areaName), changed => {
    removeChangedTicks(state.addTicks, changed);
    renderShelves({ preserve: true });
  });
  paintAreaAddResults(results, areaName, addBtn);
  return wrap;
}

function renderShelfDetail(root) {
  const code = state.noneView ? null : state.open;
  const areaName = currentArea();
  const title = shelfPlaceTitle(areaName, code, state.noneView);
  const parts = partsHere();
  const card = el("div", { className: "card" });
  const heading = el("h2");
  heading.textContent = title;
  card.appendChild(heading);
  if (!hasVendor()) card.appendChild(el("p", { className: "hint", text: "Vendor part # needs the sg1_vendor_part_number SQL step." }));
  const printable = parts.filter(item => !partOff(item));
  const countBtn = el("button", { type: "button", className: "tap", id: "shelf-count-print-btn" });
  const printFilter = currentPrintBox(printable);
  const printCount = filterPartsByBin(printable, printFilter).length;
  countBtn.textContent = "Print count sheet (" + printCount + ")";
  countBtn.addEventListener("click", () => printCountSheet(code, areaName));
  if (binsOn()) {
    const wrap = el("div", { className: "shelf-print-box", id: "shelf-print-box-wrap" });
    wrap.style.cssText = "display:flex;flex-wrap:wrap;align-items:center;gap:0.5rem;margin:0.5rem 0;";
    wrap.appendChild(el("label", { for: "shelf-print-box", text: "Count sheet Box" }));
    const pick = el("select", { id: "shelf-print-box" });
    pick.style.cssText = "width:auto;max-width:100%;min-height:44px;";
    const split = splitByBin(printable);
    const choices = [[BIN_ALL, "All (" + printable.length + ")"]];
    split.boxes.forEach(box => choices.push([binFilterValue(box), "Box: " + box.label + " (" + box.parts.length + ")"]));
    choices.push([BIN_NONE, "No box (" + split.unboxed.length + ")"]);
    choices.forEach(pair => {
      const opt = el("option", { value: pair[0], text: pair[1] });
      if (pair[0] === printFilter) opt.selected = true;
      pick.appendChild(opt);
    });
    pick.addEventListener("change", () => {
      state.printBox = pick.value;
      state.printBoxPlace = shelfPlaceMark();
      countBtn.textContent = "Print count sheet (" + filterPartsByBin(printable, pick.value).length + ")";
    });
    pick.value = printFilter;
    wrap.appendChild(pick);
    wrap.appendChild(countBtn);
    card.appendChild(wrap);
  } else {
    card.appendChild(countBtn);
  }
  if (!state.noneView) {
    const printBtn = el("button", { type: "button", className: "tap", id: "shelf-print-btn" });
    printBtn.textContent = "Print labels for this shelf (" + printable.length + ")";
    printBtn.addEventListener("click", () => printThisShelf(code, printable, areaName));
    card.appendChild(printBtn);
  }
  card.appendChild(el("label", { for: "shelf-sort", text: "Sort" }));
  const sort = el("select", { id: "shelf-sort" });
  [["part", "Part #"], ["name", "Name"]].forEach(pair => {
    const opt = el("option");
    opt.value = pair[0];
    opt.textContent = pair[1];
    if ((state.sortKey || readShelfSort()) === pair[0]) opt.selected = true;
    sort.appendChild(opt);
  });
  sort.addEventListener("change", () => {
    state.sortKey = writeShelfSort(sort.value);
    state.heldIds = [];
    renderShelves({ preserve: true });
  });
  card.appendChild(sort);
  card.appendChild(el("label", { for: "shelf-find", text: "Find on this shelf" }));
  const find = el("input", {
    id: "shelf-find",
    type: "search",
    name: "shelf-find-lookup",
    autocomplete: "off",
    autocorrect: "off",
    autocapitalize: "off",
    spellcheck: "false",
    enterkeyhint: "search",
    placeholder: "Part # or name"
  });
  find.value = state.findQuery || "";
  find.addEventListener("input", () => {
    const next = find.value;
    if (!String(state.findQuery || "").trim() && String(next || "").trim()) {
      state.listScroll = window.scrollY || document.documentElement.scrollTop || 0;
    }
    const clearing = !!String(state.findQuery || "").trim() && !String(next || "").trim();
    state.findQuery = next;
    if (clearing) {
      const shownCards = document.querySelectorAll(".shelf-card").length;
      const expected = shelfCardsForCurrentFilters(false).length;
      if (shownCards < expected) {
        state.findFocus = true;
        renderShelves({ preserve: true });
      } else {
        applyShelfFindVisibility();
      }
      window.scrollTo(0, state.listScroll || 0);
      return;
    }
    applyShelfFindVisibility();
  });
  card.appendChild(find);
  const notUpdated = parts.filter(item => !shelfUpdatedToday(item)).length;
  const filterBtn = el("button", { type: "button", className: "secondary tap", id: "shelf-not-updated-btn" });
  filterBtn.textContent = state.notUpdatedOnly
    ? ("Show all parts (" + parts.length + ")")
    : ("Not updated today (" + notUpdated + ")");
  filterBtn.addEventListener("click", () => {
    state.notUpdatedOnly = !state.notUpdatedOnly;
    renderShelves({ preserve: true });
  });
  card.appendChild(filterBtn);
  card.appendChild(el("p", { className: "hint", id: "shelf-updated-rule", text: "Updated today means this part was saved today in US Central time." }));
  if (!state.noneView) {
    card.appendChild(addPartsBlock(code, areaName, false));
  } else if (hasArea()) {
    card.appendChild(el("label", { for: "shelf-none-code", text: "Shelf code" }));
    const noneCode = el("input", { id: "shelf-none-code", type: "text", maxlength: "40", autocomplete: "off" });
    noneCode.placeholder = "e.g. A1-03";
    noneCode.value = state.noneShelfCode;
    noneCode.addEventListener("input", () => { state.noneShelfCode = noneCode.value; });
    card.appendChild(noneCode);
    card.appendChild(addPartsBlock(code, areaName, true));
  }
  appendShelfShow(card);
  const selectingBins = binsOn() && state.binSelecting && state.binTicksPlace === shelfPlaceMark();
  if (!selectingBins) {
    state.binSelecting = false;
    state.binTicks = new Set();
  }
  if (binsOn() && parts.length) {
    const bar = el("div", { className: "shelf-bin-select" });
    bar.style.cssText = "display:flex;flex-wrap:wrap;align-items:center;gap:0.5rem;margin-top:0.5rem;";
    const toggle = el("button", { type: "button", className: "secondary tap", id: "shelf-bin-select", text: selectingBins ? "Done selecting for Bin / Box" : "Select parts for Bin / Box" });
    toggle.addEventListener("click", () => {
      state.binSelecting = !state.binSelecting;
      state.binTicksPlace = shelfPlaceMark();
      state.binTicks = new Set();
      renderShelves({ preserve: true });
    });
    bar.appendChild(toggle);
    if (selectingBins) {
      const count = el("span", { className: "hint", id: "shelf-bin-count", text: state.binTicks.size + " selected" });
      appendBinBulkButtons(bar, "shelf", () => {
        const here = new Set(partsHere().map(item => String(item.id)));
        return [...state.binTicks].filter(id => here.has(String(id)));
      }, changed => {
        removeChangedTicks(state.binTicks, changed);
        renderShelves({ preserve: true });
      });
      bar.appendChild(count);
    }
    card.appendChild(bar);
  }
  root.appendChild(card);
  const ordered = orderedShelfParts(parts);
  let visible = state.notUpdatedOnly
    ? ordered.filter(item => {
      if (!shelfUpdatedToday(item)) return true;
      const draft = state.drafts.get(item.id);
      const shown = state.shown.get(item.id);
      return !!(draft && shown && shelfCardDirty(draft, shown));
    })
    : ordered;
  if (String(state.findQuery || "").trim()) {
    visible = visible.filter(item => shelfFindMatch(item, state.findQuery));
  }
  const boxLabels = new Map(splitByBin(ordered).boxes.map(box => [box.key, box.label]));
  let lastBox = "";
  visible.forEach(item => {
    const name = binsOn() ? normalizeBin(item.bin) : null;
    if (name && name.toLowerCase() !== lastBox) {
      lastBox = name.toLowerCase();
      const h = el("h3", { className: "shelf-box-heading", "data-box": lastBox, text: "Box: " + (boxLabels.get(lastBox) || name) });
      h.style.cssText = "font-size:0.95rem;font-weight:700;margin:1rem 0 0.4rem;overflow-wrap:anywhere;";
      root.appendChild(h);
    }
    const partCard = shelfCard(item, code);
    if (selectingBins) {
      const lab = el("label", { className: "shelf-bin-tick" });
      lab.style.cssText = "display:flex;align-items:center;gap:0.5rem;min-height:44px;";
      const tick = el("input", { type: "checkbox" });
      tick.style.width = "auto";
      tick.checked = state.binTicks.has(item.id);
      tick.setAttribute("aria-label", "Select " + (item.name || "part"));
      tick.addEventListener("change", () => {
        if (tick.checked) state.binTicks.add(item.id);
        else state.binTicks.delete(item.id);
        const count = document.getElementById("shelf-bin-count");
        if (count) count.textContent = state.binTicks.size + " selected";
      });
      lab.appendChild(tick);
      lab.appendChild(document.createTextNode("Select"));
      partCard.insertBefore(lab, partCard.firstChild);
    }
    root.appendChild(partCard);
  });
  if (!parts.length) root.appendChild(el("p", { className: "hint", text: state.noneView ? (hasArea() ? "No parts with no shelf in this area." : "Every part has a shelf.") : "No parts on this shelf yet." }));
  else if (!visible.length && String(state.findQuery || "").trim()) root.appendChild(el("p", { className: "hint", id: "shelf-find-empty", text: "No parts on this shelf match." }));
  else if (!visible.length) root.appendChild(el("p", { className: "hint", text: "Every part on this shelf was updated today." }));
  restoreShelfView();
}

function shelfCardsForCurrentFilters(applyFind) {
  const ordered = orderedShelfParts(partsHere());
  let visible = state.notUpdatedOnly
    ? ordered.filter(item => {
      if (!shelfUpdatedToday(item)) return true;
      const draft = state.drafts.get(item.id);
      const shown = state.shown.get(item.id);
      return !!(draft && shown && shelfCardDirty(draft, shown));
    })
    : ordered;
  if (applyFind && String(state.findQuery || "").trim()) {
    visible = visible.filter(item => shelfFindMatch(item, state.findQuery));
  }
  return visible;
}

function applyShelfFindVisibility() {
  const q = String(state.findQuery || "").trim();
  let shown = 0;
  document.querySelectorAll(".shelf-card").forEach(card => {
    const id = card.getAttribute("data-id");
    const item = inventoryRows().find(row => String(row.id) === String(id));
    const visible = !q || !!(item && shelfFindMatch(item, q));
    card.hidden = !visible;
    if (visible) shown++;
  });
  let heading = null;
  document.querySelectorAll("#shelves-root > .shelf-box-heading, #shelves-root > .shelf-card").forEach(node => {
    if (node.classList.contains("shelf-box-heading")) {
      heading = node;
      heading.hidden = true;
    } else if (heading && !node.hidden) {
      heading.hidden = false;
    }
  });
  const root = document.getElementById("shelves-root");
  let empty = document.getElementById("shelf-find-empty");
  if (q && shown === 0) {
    if (!empty && root) {
      empty = el("p", { className: "hint", id: "shelf-find-empty", text: "No parts on this shelf match." });
      root.appendChild(empty);
    }
  } else if (empty) empty.remove();
}

function orderedShelfParts(parts) {
  const sortKey = state.sortKey || readShelfSort();
  const ordered = state.heldIds && state.heldIds.length
    ? stableShelfOrder(parts, state.heldIds, sortKey)
    : sortShelfParts(parts, sortKey);
  const withBins = orderShelfPartsByBin(ordered, sortKey);
  state.heldIds = withBins.map(item => item.id);
  return withBins;
}

function shelfPlaceMark() {
  return JSON.stringify([state.open, state.openArea, state.noneView]);
}

function currentPrintBox(printable) {
  if (!binsOn()) return BIN_ALL;
  if (state.printBoxPlace !== shelfPlaceMark()) {
    state.printBox = BIN_ALL;
    state.printBoxPlace = shelfPlaceMark();
  }
  const value = state.printBox || BIN_ALL;
  if (value.startsWith("box:") && !splitByBin(printable).boxes.some(box => binFilterValue(box) === value)) {
    state.printBox = BIN_ALL;
    return BIN_ALL;
  }
  return value;
}

function restoreShelfView() {
  const find = document.getElementById("shelf-find");
  if (find && state.findFocus) {
    find.focus();
    const end = find.value.length;
    try { find.setSelectionRange(end, end); } catch (e) { /* search inputs on some phones */ }
  }
  if (state.listScroll) window.scrollTo(0, state.listScroll);
}

function addPartsBlock(code, areaName, noneTarget) {
  const wrap = el("div", { className: "shelf-add" });
  const label = el("label", { for: "shelf-add-search", text: "Add parts" });
  const input = el("input", {
    id: "shelf-add-search",
    type: "search",
    name: "shelf-add-lookup",
    autocomplete: "off",
    autocorrect: "off",
    autocapitalize: "off",
    spellcheck: "false",
    enterkeyhint: "search"
  });
  input.value = state.addQuery;
  const results = el("div", { id: "shelf-add-results" });
  const addBtn = el("button", { type: "button", className: "tap", id: "shelf-add-btn" });
  const paint = () => {
    state.addQuery = input.value;
    paintAddResults(results, code, addBtn, areaName, noneTarget);
  };
  input.addEventListener("input", paint);
  wrap.appendChild(label);
  wrap.appendChild(input);
  wrap.appendChild(results);
  wrap.appendChild(addBtn);
  appendBinBulkButtons(wrap, "shelf-add", () => selectedAddIds(code, areaName, noneTarget), changed => {
    removeChangedTicks(state.addTicks, changed);
    renderShelves({ preserve: true });
  });
  paintAddResults(results, code, addBtn, areaName, noneTarget);
  return wrap;
}

function addMatches(query) {
  const q = String(query || "").trim();
  if (!q) return [];
  const ql = q.toLowerCase();
  return inventoryRows().filter(item => {
    if (partOff(item) && !shelfShowInactive()) return false;
    if (typeof window.itemMatchesQuery === "function" && window.itemMatchesQuery(item, q, { includeInactive: shelfShowInactive() })) return true;
    return (item.source || "").toLowerCase().includes(ql)
      || (item.category || "").toLowerCase().includes(ql)
      || (item.location || "").toLowerCase().includes(ql)
      || (hasArea() && (item.area || "").toLowerCase().includes(ql))
      || (item.notes || "").toLowerCase().includes(ql);
  }).sort((a, b) => (partOff(a) ? 1 : 0) - (partOff(b) ? 1 : 0));
}

function paintAddResults(results, code, addBtn, areaName, noneTarget) {
  results.replaceChildren();
  const matches = addMatches(state.addQuery);
  matches.forEach(item => {
    const onThis = onThisPlace(item, areaName, code, noneTarget);
    const row = el("label", { className: "shelf-add-row" + (onThis ? " on-shelf" : "") });
    const box = el("input", { type: "checkbox", className: "shelf-add-tick", value: item.id });
    if (onThis) {
      box.checked = true;
      box.disabled = true;
    } else if (state.addTicks.has(item.id)) box.checked = true;
    box.addEventListener("change", () => {
      if (box.checked) state.addTicks.add(item.id);
      else state.addTicks.delete(item.id);
      updateAddButton(addBtn, code, areaName, noneTarget);
    });
    const text = el("span", { className: "shelf-add-text" });
    const name = el("strong");
    name.textContent = item.name || "";
    text.appendChild(name);
    if (partOff(item)) text.appendChild(el("span", { className: "badge inactive", text: "Inactive" }));
    const pn = el("span", { className: "item-meta" });
    pn.textContent = item.part_number || "";
    text.appendChild(pn);
    if (hasVendor() && item.vendor_part_number) {
      const vp = el("span", { className: "item-meta" });
      vp.textContent = item.vendor_part_number;
      text.appendChild(vp);
    }
    const shelf = shelfText(item.location);
    if (onThis) text.appendChild(el("span", { className: "item-meta", text: "on this shelf" }));
    else if (hasArea() && (areaText(item.area) || shelf)) text.appendChild(el("span", { className: "item-meta", text: "on " + placeText(item.area, item.location) }));
    else if (shelf) text.appendChild(el("span", { className: "item-meta", text: "on " + shelf }));
    row.appendChild(box);
    row.appendChild(text);
    results.appendChild(row);
  });
  updateAddButton(addBtn, code, areaName, noneTarget);
}

function selectedAddIds(code, areaName, noneTarget) {
  return [...state.addTicks].filter(id => {
    const item = inventoryRows().find(row => row.id === id);
    return item && !onThisPlace(item, areaName, code, noneTarget);
  });
}

function updateAddButton(addBtn, code, areaName, noneTarget) {
  const n = selectedAddIds(code, areaName, noneTarget).length;
  const dest = noneTarget ? (canonicalShelfInArea(state.noneShelfCode, inventoryRows(), areaName) || state.noneShelfCode) : code;
  const label = hasArea() ? placeText(areaName, dest) : (dest || code);
  addBtn.textContent = "Add selected to " + label + " (" + n + ")";
  addBtn.onclick = () => addSelected(code, areaName, noneTarget);
}

function isOnAnotherPlace(row, areaName, code) {
  const loc = shelfText(row.location);
  const area = areaText(row.area);
  if (!loc && !area) return false;
  if (!loc && areaKey(area) === areaKey(areaName)) return false;
  if (areaKey(area) === areaKey(areaName) && shelfKey(loc) === shelfKey(code)) return false;
  return true;
}

async function readMoveRows(client, ids) {
  if (!hasArea()) return client.from("inventory").select("id,location").in("id", ids);
  let res = await client.from("inventory").select("id,area,location").in("id", ids);
  if (res.error && missingAreaColumn(res.error)) {
    if (typeof window.shopMarkAreaMissing === "function") window.shopMarkAreaMissing();
    res = await client.from("inventory").select("id,location").in("id", ids);
  }
  return res;
}

async function writeShelfPayload(client, ids, payload) {
  let wrote = await client.from("inventory").update(payload).in("id", ids);
  if (wrote.error && payload.area !== undefined && missingAreaColumn(wrote.error)) {
    if (typeof window.shopMarkAreaMissing === "function") window.shopMarkAreaMissing();
    delete payload.area;
    wrote = await client.from("inventory").update(payload).in("id", ids);
  }
  return wrote;
}

async function addSelected(code, areaName, noneTarget) {
  if (!shop().requireUser || !shop().requireUser("changing shelves")) return;
  let targetCode = code;
  if (noneTarget) {
    const problem = shelfCodeProblem(state.noneShelfCode);
    if (problem) { shop().showStatus(problem, "error"); return; }
    targetCode = canonicalShelfInArea(state.noneShelfCode, inventoryRows(), areaName);
  }
  const ids = selectedAddIds(code, areaName, noneTarget);
  if (!ids.length) { shop().showStatus("Tick at least one part", "error"); return; }
  const client = shop().supabaseClient;
  if (!client) return;
  const { data, error } = await readMoveRows(client, ids);
  if (error || !data) { shop().showStatus("Couldn't check the shelf. Try again.", "error"); return; }
  const moving = data.filter(row => {
    if (hasArea()) return isOnAnotherPlace(row, areaName, targetCode);
    const loc = shelfText(row.location);
    return loc && shelfKey(loc) !== shelfKey(targetCode);
  });
  if (moving.length) {
    const dest = hasArea() ? placeText(areaName, targetCode) : targetCode;
    const ok = await askMove(moving.length, dest, hasArea());
    if (!ok) return;
  }
  const spelling = (hasArea() ? canonicalShelfInArea(targetCode, inventoryRows(), areaName) : canonicalShelf(targetCode, inventoryRows())) || targetCode;
  const payload = { location: spelling, updated_by: shop().currentUser(), updated_at: new Date().toISOString() };
  if (hasArea()) payload.area = areaText(canonicalArea(areaName, inventoryRows())) ;
  const wrote = await writeShelfPayload(client, ids, payload);
  if (wrote.error) { shop().showStatus(shop().plainDbError(wrote.error, "save"), "error"); return; }
  if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
  state.heldIds = [];
  renderShelves({ preserve: true });
}

function paintAreaAddResults(results, areaName, addBtn) {
  results.replaceChildren();
  const matches = addMatches(state.addQuery);
  matches.forEach(item => {
    const onThis = areaKey(item.area) === areaKey(areaName);
    const row = el("label", { className: "shelf-add-row" + (onThis ? " on-shelf" : "") });
    const box = el("input", { type: "checkbox", className: "shelf-add-tick", value: item.id });
    if (onThis) {
      box.checked = true;
      box.disabled = true;
    } else if (state.addTicks.has(item.id)) box.checked = true;
    box.addEventListener("change", () => {
      if (box.checked) state.addTicks.add(item.id);
      else state.addTicks.delete(item.id);
      updateAreaAddButton(addBtn, areaName);
    });
    const text = el("span", { className: "shelf-add-text" });
    const name = el("strong");
    name.textContent = item.name || "";
    text.appendChild(name);
    if (partOff(item)) text.appendChild(el("span", { className: "badge inactive", text: "Inactive" }));
    const pn = el("span", { className: "item-meta" });
    pn.textContent = item.part_number || "";
    text.appendChild(pn);
    if (areaText(item.area) || shelfText(item.location)) {
      text.appendChild(el("span", { className: "item-meta", text: "on " + placeText(item.area, item.location) }));
    }
    row.appendChild(box);
    row.appendChild(text);
    results.appendChild(row);
  });
  updateAreaAddButton(addBtn, areaName);
}

function selectedAreaAddIds(areaName) {
  return [...state.addTicks].filter(id => {
    const item = inventoryRows().find(row => row.id === id);
    return item && areaKey(item.area) !== areaKey(areaName);
  });
}

function updateAreaAddButton(addBtn, areaName) {
  const n = selectedAreaAddIds(areaName).length;
  addBtn.textContent = "Add selected to " + (areaName || "No area") + " (" + n + ")";
  addBtn.onclick = () => addSelectedToArea(areaName);
}

async function addSelectedToArea(areaName) {
  if (!shop().requireUser || !shop().requireUser("changing shelves")) return;
  const ids = selectedAreaAddIds(areaName);
  if (!ids.length) { shop().showStatus("Tick at least one part", "error"); return; }
  const client = shop().supabaseClient;
  if (!client) return;
  const { data, error } = await readMoveRows(client, ids);
  if (error || !data) { shop().showStatus("Couldn't check the area. Try again.", "error"); return; }
  const moving = data.filter(row => areaText(row.area) && areaKey(row.area) !== areaKey(areaName));
  if (moving.length) {
    const ok = await askAreaMove(moving.length, areaName || "No area");
    if (!ok) return;
  }
  const payload = {
    area: areaName ? canonicalArea(areaName, inventoryRows()) : null,
    updated_by: shop().currentUser(),
    updated_at: new Date().toISOString()
  };
  if (!hasArea()) delete payload.area;
  const wrote = await writeShelfPayload(client, ids, payload);
  if (wrote.error) { shop().showStatus(shop().plainDbError(wrote.error, "save"), "error"); return; }
  if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
  state.heldIds = [];
  renderShelves({ preserve: true });
}

function shelfCard(item, code) {
  const card = el("div", { className: "card shelf-card", "data-id": item.id });
  const fresh = snapshotFromItem(item);
  const prev = state.shown.get(item.id);
  const held = state.drafts.get(item.id);
  const dirty = !!(prev && held && !sameDraft(held, prev));
  if (!dirty) state.shown.set(item.id, fresh);
  const shown = state.shown.get(item.id) || fresh;
  const draft = dirty ? held : fresh;
  const unsaved = el("p", { className: "shelf-unsaved hint", text: "Unsaved" });
  unsaved.hidden = sameDraft(draft, shown);
  card.appendChild(unsaved);
  const updated = shelfUpdatedToday(item);
  const mark = el("p", {
    className: "shelf-updated-mark" + (updated ? " is-updated" : " is-stale"),
    text: (updated ? "✓ " : "○ ") + shelfUpdatedMark(item)
  });
  card.appendChild(mark);
  card.appendChild(el("p", { className: "hint shelf-saved-when", text: shelfSavedLine(item) }));
  if (partOff(item)) {
    card.appendChild(el("span", { className: "badge inactive", text: "Inactive" }));
    if (window.inactiveSinceText) card.appendChild(el("p", { className: "hint", text: window.inactiveSinceText(item) }));
  }
  if (window.inactiveFeaturesOn && window.inactiveFeaturesOn()) {
    const toggle = el("button", { type: "button", className: "secondary tap shelf-active-toggle", text: partOff(item) ? "Inactive" : "Active" });
    toggle.addEventListener("click", async () => {
      if (partOff(item) && window.setPartsActive) await window.setPartsActive([item.id]);
      else if (window.setPartsInactive) await window.setPartsInactive([item.id], { review: false });
      renderShelves({ preserve: true });
    });
    card.appendChild(toggle);
  }

  if (hasArea()) {
    const place = el("p", { className: "shelf-place hint" });
    place.textContent = placeText(item.area, item.location);
    card.appendChild(place);
    card.appendChild(areaComboField(draft.area));
  }

  if (binsOn() && normalizeBin(item.bin)) {
    card.appendChild(el("p", { className: "shelf-box hint", text: "Bin / Box: " + normalizeBin(item.bin) }));
  }

  card.appendChild(field("Name", "name", draft.name, { maxlength: "120" }));
  const nameHint = el("p", { className: "hint shelf-name-hint", text: "Keep names ≤ 32 characters so the label stays large." });
  nameHint.hidden = String(draft.name || "").length <= 32;
  card.appendChild(nameHint);
  card.appendChild(field("Part #", "part", draft.part, { maxlength: "40" }));
  if (hasVendor()) {
    card.appendChild(field("Vendor part #", "vendor", draft.vendor, { maxlength: "60" }));
    card.appendChild(el("p", { className: "hint", text: "Vendor's number. Not printed on labels." }));
  }
  const prices = el("div", { className: "shelf-prices" });
  const profile = pricingProfile(item.source);
  prices.appendChild(priceField(profile.label, "list", draft.list));
  prices.appendChild(priceField("Sell price ($)", "sell", draft.sell));
  card.appendChild(prices);
  const factor = cardSellFactor(item);
  if (factor != null) {
    const line = el("p", { className: "hint shelf-factor" });
    line.textContent = "Sell = list × " + factor + ", up to $5.";
    card.appendChild(line);
  }
  const factorNote = factorNotSetNote(item);
  if (factorNote) card.appendChild(el("p", { className: "hint shelf-factor-note", text: factorNote }));
  card.appendChild(field("Count", "count", draft.count, { inputmode: "numeric" }));
  const notesLab = el("label", { text: "Notes" });
  const notes = el("textarea", { "data-f": "notes", rows: "2" });
  notes.value = draft.notes || "";
  card.appendChild(notesLab);
  card.appendChild(notes);

  card.querySelectorAll("input, textarea").forEach(input => {
    input.addEventListener("input", () => {
      if (input.getAttribute("data-f") === "name") nameHint.hidden = input.value.length <= 32;
      if (input.getAttribute("data-f") === "list") recalcSell(card, item);
      markUnsaved(card);
    });
  });

  const save = el("button", { type: "button", className: "tap", text: "Save" });
  save.addEventListener("click", () => saveShelfCard(card, item));
  const edit = el("button", { type: "button", className: "secondary tap", text: "Edit part" });
  edit.addEventListener("click", () => { if (typeof window.editItem === "function") window.editItem(item.id); });
  card.appendChild(save);
  card.appendChild(edit);
  if (!state.noneView) {
    const remove = el("button", { type: "button", className: "secondary tap", text: "Remove from shelf" });
    remove.addEventListener("click", () => removeFromShelf(item, code));
    card.appendChild(remove);
  }
  const saved = el("p", { className: "hint shelf-saved", text: "Saved" });
  saved.hidden = true;
  card.appendChild(saved);
  return card;
}

function areaComboField(value) {
  const wrap = el("div", { className: "combo shelf-area-combo" });
  wrap.appendChild(el("label", { text: "Area" }));
  const input = el("input", { type: "text", "data-f": "area", maxlength: "40", autocomplete: "off", autocorrect: "off", autocapitalize: "off", spellcheck: "false" });
  input.value = value == null ? "" : value;
  input.placeholder = "Pick or type";
  const menu = el("div", { className: "combo-menu shelf-area-menu" });
  const paint = showAll => {
    menu.replaceChildren();
    const q = (input.value || "").trim().toLowerCase();
    const all = areaList(inventoryRows()).filter(a => a.key).map(a => a.name);
    const matches = showAll || !q ? all : all.filter(v => v.toLowerCase().includes(q));
    matches.slice(0, 80).forEach(name => {
      const btn = el("button", { type: "button", className: "combo-opt tap" });
      btn.textContent = name;
      btn.addEventListener("mousedown", e => {
        e.preventDefault();
        input.value = name;
        menu.classList.remove("open");
        input.dispatchEvent(new Event("input", { bubbles: true }));
      });
      menu.appendChild(btn);
    });
    menu.classList.add("open");
  };
  input.addEventListener("focus", () => paint(!(input.value || "").trim()));
  input.addEventListener("input", () => paint(false));
  input.addEventListener("blur", () => {
    setTimeout(() => {
      input.value = canonicalArea(input.value, inventoryRows());
      menu.classList.remove("open");
      input.dispatchEvent(new Event("input", { bubbles: true }));
    }, 180);
  });
  wrap.appendChild(input);
  wrap.appendChild(menu);
  return wrap;
}

function field(label, key, value, attrs) {
  const wrap = el("div");
  wrap.appendChild(el("label", { text: label }));
  const input = el("input", Object.assign({ type: "text", "data-f": key }, attrs || {}));
  input.value = value == null ? "" : value;
  wrap.appendChild(input);
  return wrap;
}

function priceField(label, key, value) {
  const wrap = el("div", { className: "shelf-price" });
  const lab = el("label");
  lab.textContent = label;
  const input = el("input", { type: "text", inputmode: "decimal", "data-f": key });
  input.value = value == null ? "" : value;
  wrap.appendChild(lab);
  wrap.appendChild(input);
  return wrap;
}

function recalcSell(card, item) {
  const listRaw = card.querySelector("[data-f=list]").value;
  const parsed = parseShelfPrice(listRaw, "list");
  if (parsed.blank || parsed.error || !(parsed.value > 0)) return;
  const factor = cardSellFactor(item);
  if (factor == null) return;
  const sell = sellFromListFactor(parsed.value, factor);
  if (sell == null) return;
  card.querySelector("[data-f=sell]").value = sell.toFixed(2);
}

async function removeFromShelf(item, code) {
  if (!shop().requireUser || !shop().requireUser("changing shelves")) return;
  const place = hasArea() ? placeText(item.area, code) : code;
  if (!confirm("Remove " + (item.name || "") + " from " + place + "?")) return;
  const client = shop().supabaseClient;
  const payload = Object.assign(removeFromShelfPayload(), { updated_by: shop().currentUser(), updated_at: new Date().toISOString() });
  const { error } = await client.from("inventory").update(payload).eq("id", item.id);
  if (error) { shop().showStatus(shop().plainDbError(error, "save"), "error"); return; }
  state.drafts.delete(item.id);
  if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
  state.heldIds = [];
  renderShelves({ preserve: true });
}

function askMove(count, code, areaMode) {
  return new Promise(resolve => {
    const root = document.getElementById("shelves-root");
    const old = document.getElementById("shelf-move-ask");
    if (old) old.remove();
    const box = el("div", { className: "card shelf-ask", id: "shelf-move-ask" });
    const text = el("p");
    text.textContent = areaMode
      ? (count + " of these are on another shelf or in another area. Move them to " + code + "?")
      : (count + " of these are on another shelf. Move them to " + code + "?");
    const move = el("button", { type: "button", className: "tap", text: "Move" });
    const cancel = el("button", { type: "button", className: "secondary tap", text: "Cancel" });
    const finish = ok => { box.remove(); resolve(ok); };
    move.addEventListener("click", () => finish(true));
    cancel.addEventListener("click", () => finish(false));
    box.appendChild(text);
    box.appendChild(move);
    box.appendChild(cancel);
    if (root) root.insertBefore(box, root.firstChild);
    else document.body.appendChild(box);
    move.focus();
  });
}

function askAreaMove(count, areaName) {
  return new Promise(resolve => {
    const root = document.getElementById("shelves-root");
    const old = document.getElementById("shelf-move-ask");
    if (old) old.remove();
    const box = el("div", { className: "card shelf-ask", id: "shelf-move-ask" });
    const text = el("p");
    text.textContent = count + " of these are in another area. Move them to " + areaName + "?";
    const move = el("button", { type: "button", className: "tap", text: "Move" });
    const cancel = el("button", { type: "button", className: "secondary tap", text: "Cancel" });
    const finish = ok => { box.remove(); resolve(ok); };
    move.addEventListener("click", () => finish(true));
    cancel.addEventListener("click", () => finish(false));
    box.appendChild(text);
    box.appendChild(move);
    box.appendChild(cancel);
    if (root) root.insertBefore(box, root.firstChild);
    else document.body.appendChild(box);
    move.focus();
  });
}

function rememberShownCard(id, shown, saved) {
  shown.name = saved.name;
  shown.part = saved.part;
  shown.vendor = saved.vendor;
  shown.list = saved.list;
  shown.sell = saved.sell;
  shown.notes = saved.notes;
  shown.listPrice = saved.listPrice;
  shown.sellPrice = saved.sellPrice;
  shown.area = saved.area;
  if (saved.qty != null) {
    shown.qty = saved.qty;
    shown.count = String(saved.qty);
  }
  state.shown.set(id, shown);
}

function cardError(card, msg) {
  let err = card.querySelector(".shelf-card-error");
  if (!err) {
    err = el("p", { className: "status error shelf-card-error" });
    card.appendChild(err);
  }
  err.textContent = msg;
  shop().showStatus(msg, "error");
}

async function saveShelfCard(card, item) {
  if (!shop().requireUser || !shop().requireUser("saving parts")) return;
  const draft = readCard(card);
  const shown = state.shown.get(item.id) || snapshotFromItem(item);
  if (sameDraft(draft, shown)) return;

  const name = String(draft.name || "").trim();
  const partRaw = String(draft.part || "");
  let part = partRaw.trim().replace(/\s+/g, "");
  if (!name) { cardError(card, "Name is required."); return; }
  if (name.length > NAME_MAX) { cardError(card, "Name must be 120 characters or fewer."); return; }
  if (!part) { cardError(card, "Part # is required."); return; }
  if (part.length > PART_MAX) { cardError(card, "Part # must be 40 characters or fewer."); return; }
  if (/\s/.test(partRaw)) {
    if (!confirm('Part # can\'t have spaces. Save it as "' + part + '"?')) return;
  }
  const vendorProblem = hasVendor() ? vendorPartProblem(draft.vendor) : "";
  if (vendorProblem) { cardError(card, vendorProblem); return; }
  const list = parseShelfPrice(draft.list, "list");
  if (list.error) { cardError(card, list.error); return; }
  const sell = parseShelfPrice(draft.sell, "sell");
  if (sell.error) { cardError(card, sell.error); return; }
  const count = parseShelfCount(draft.count);
  if (count.error) { cardError(card, count.error); return; }

  const client = shop().supabaseClient;
  const cols = "id,name,part_number,list_price,sell_price,notes,qty,location,source,sell_factor,buy_price,list_currency" + (hasVendor() ? ",vendor_part_number" : "") + (hasArea() ? ",area" : "");
  let liveRes = await client.from("inventory").select(cols).eq("id", item.id).maybeSingle();
  if (liveRes.error && hasVendor() && missingVendorColumn(liveRes.error)) {
    if (typeof window.shopMarkVendorMissing === "function") window.shopMarkVendorMissing();
    liveRes = await client.from("inventory").select("id,name,part_number,list_price,sell_price,notes,qty,location,source,sell_factor,buy_price,list_currency" + (hasArea() ? ",area" : "")).eq("id", item.id).maybeSingle();
  }
  if (liveRes.error && hasArea() && missingAreaColumn(liveRes.error)) {
    if (typeof window.shopMarkAreaMissing === "function") window.shopMarkAreaMissing();
    liveRes = await client.from("inventory").select("id,name,part_number,list_price,sell_price,notes,qty,location,source,sell_factor,buy_price,list_currency" + (hasVendor() ? ",vendor_part_number" : "")).eq("id", item.id).maybeSingle();
  }
  if (liveRes.error || !liveRes.data) { cardError(card, "Couldn't load — try again."); return; }
  const live = liveRes.data;
  const vendorShown = hasVendor() ? (shown.vendor || "") : "";
  const vendorLive = hasVendor() ? (live.vendor_part_number || "") : "";
  if (!sameText(live.name || "", shown.name) || !sameText(live.part_number || "", shown.part)
    || (hasVendor() && !sameText(vendorLive, vendorShown))
    || (hasArea() && !sameText(live.area || "", shown.area || ""))
    || !samePrice(live.list_price, shown.listPrice) || !samePrice(live.sell_price, shown.sellPrice)
    || !sameText(live.notes || "", shown.notes)) {
    cardError(card, "This part was changed on another phone. Reopen it.");
    return;
  }

  if (part !== String(shown.part || "").trim().replace(/\s+/g, "")) {
    const localClash = findPartNumberClash(inventoryRows(), part, item.id);
    if (localClash) {
      cardError(card, "Part # " + part + " is already used by " + (localClash.name || "") + ".");
      return;
    }
    const clash = await client.from("inventory").select("id,name,part_number").ilike("part_number", escapeLikeExact(part)).neq("id", item.id).limit(8);
    if (clash.error) { cardError(card, "Couldn't check the part #. Try again."); return; }
    const remoteClash = findPartNumberClash(clash.data || [], part, item.id);
    if (remoteClash) {
      cardError(card, "Part # " + part + " is already used by " + (remoteClash.name || "") + ".");
      return;
    }
  }

  const payload = { updated_by: shop().currentUser(), updated_at: new Date().toISOString() };
  let detailsChanged = false;
  if (name !== (live.name || "")) { payload.name = name; detailsChanged = true; }
  if (part !== (live.part_number || "")) { payload.part_number = part; detailsChanged = true; }
  const vendor = hasVendor() ? trimVendorPart(draft.vendor) : null;
  if (hasVendor() && (vendor || "") !== (live.vendor_part_number || "")) { payload.vendor_part_number = vendor; detailsChanged = true; }
  const listSaved = list.blank ? null : list.value;
  const sellSaved = sell.blank ? null : (shop().toCents ? shop().toCents(sell.value) : sell.value);
  const listChanged = !samePrice(listSaved, live.list_price);
  const sellChanged = !samePrice(sellSaved, live.sell_price);
  if (listChanged) payload.list_price = listSaved;
  if (sellChanged) payload.sell_price = sellSaved;
  const notes = String(draft.notes || "").trim() || null;
  if ((notes || "") !== (live.notes || "")) { payload.notes = notes; detailsChanged = true; }
  if (hasArea() && !sameText(draft.area, shown.area)) {
    const areaProblemText = areaProblem(draft.area);
    if (areaProblemText) { cardError(card, areaProblemText); return; }
    payload.area = areaText(canonicalArea(draft.area, inventoryRows()));
    detailsChanged = true;
  }

  const detailKeys = Object.keys(payload).filter(k => k !== "updated_by" && k !== "updated_at");
  if (detailKeys.length) {
    let wrote = await client.from("inventory").update(payload).eq("id", item.id);
    if (wrote.error && payload.vendor_part_number !== undefined && missingVendorColumn(wrote.error)) {
      if (typeof window.shopMarkVendorMissing === "function") window.shopMarkVendorMissing();
      delete payload.vendor_part_number;
      wrote = await client.from("inventory").update(payload).eq("id", item.id);
    }
    if (wrote.error && payload.area !== undefined && missingAreaColumn(wrote.error)) {
      if (typeof window.shopMarkAreaMissing === "function") window.shopMarkAreaMissing();
      delete payload.area;
      wrote = await client.from("inventory").update(payload).eq("id", item.id);
    }
    if (wrote.error) { cardError(card, shop().plainDbError(wrote.error, "save")); return; }
  }

  if (listChanged || sellChanged) {
    await window.shopLogPrice(live, { list_price: listSaved, sell_price: sellSaved, list_currency: live.list_currency }, "Shelf edit");
  }
  if (detailsChanged) {
    await window.shopLogAdjustment({
      inventory_id: item.id,
      part_number: part,
      name: name,
      action: "update",
      qty_before: live.qty,
      qty_after: live.qty,
      details: "Part details updated (shelf)"
    });
  }

  let countFailed = "";
  if (count.value !== Number(shown.qty || 0)) {
    const liveQtyRes = await client.from("inventory").select("qty").eq("id", item.id).maybeSingle();
    if (liveQtyRes.error || !liveQtyRes.data) { cardError(card, "Couldn't check stock. Try again."); return; }
    if (Number(liveQtyRes.data.qty || 0) !== Number(shown.qty || 0)) {
      countFailed = "Stock changed since you opened this part. Reopen it.";
    } else {
      const res = await window.shopCommitQty({ id: item.id, action: "set", qty: count.value, condition: "new", details: "Shelf count" });
      if (!res) countFailed = "Count was not saved.";
    }
  }

  if (countFailed) {
    if (detailKeys.length) {
      rememberShownCard(item.id, shown, {
        name,
        part,
        vendor: hasVendor() ? (vendor || "") : shown.vendor,
        list: list.blank ? "" : String(listSaved),
        sell: sell.blank ? "" : String(sellSaved),
        notes: notes || "",
        listPrice: listSaved,
        sellPrice: sellSaved,
        area: hasArea() ? ((payload.area !== undefined ? payload.area : live.area) || "") : shown.area
      });
    }
    const savedBit = detailKeys.length ? name + " details saved. " : "";
    cardError(card, savedBit + "Count was not saved. " + countFailed);
    if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
    return;
  }
  rememberShownCard(item.id, shown, {
    name,
    part,
    vendor: hasVendor() ? (vendor || "") : shown.vendor,
    list: list.blank ? "" : String(listSaved),
    sell: sell.blank ? "" : String(sellSaved),
    notes: notes || "",
    listPrice: listSaved,
    sellPrice: sellSaved,
    area: hasArea() ? ((payload.area !== undefined ? payload.area : live.area) || "") : shown.area,
    qty: count.value
  });
  state.drafts.delete(item.id);
  if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
  renderShelves({ preserve: true });
  const again = document.querySelector('.shelf-card[data-id="' + item.id + '"] .shelf-saved');
  if (again) again.hidden = false;
  shop().showStatus("Saved", "success");
}

function printThisShelf(code, parts, areaName) {
  if (typeof window.shopPrintShelfLabels !== "function") return;
  const filter = hasArea() ? labelShelfFilterValue(areaName, code, false) : code;
  window.shopPrintShelfLabels(filter, parts.map(p => p.id));
}

function printCountSheet(code, areaName) {
  const parts = orderedShelfParts(partsHere()).filter(item => !partOff(item));
  const binFilter = currentPrintBox(parts);
  const html = shelfCountSheetHtml({
    binFilter,
    area: hasArea() ? areaName : "",
    shelf: state.noneView ? "" : code,
    printedAt: new Date().toISOString(),
    parts,
    sortKey: state.sortKey || readShelfSort()
  });
  if (typeof window.openPrintSheet === "function") {
    window.openPrintSheet("Shelf count sheet", html, {
      kind: "document",
      plain: true,
      share: false,
      pageCss: shelfCountPrintPageCss()
    });
    return;
  }
  if (typeof window.printDocWindow === "function") {
    window.printDocWindow("Shelf count sheet", html, { plain: true });
  }
}

export function installShelves() {
  state.sortKey = readShelfSort();
  window.renderShelves = renderShelves;
  window.shelfScreenDirty = shelfScreenDirty;
  window.discardShelfDrafts = discardShelfDrafts;
  window.openShelfCode = openShelf;
}
