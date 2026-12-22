// Read-only inventory valuation report. Uses the same Inventory at Cost math
// as calcTotals: new qty × buy, used qty excluded, exclude_from_valuation skipped.
// Inactive parts with stock stay in the total. This file never writes stock.

import { formatChicagoStamp } from "./version-stamp.js";
import { areaText, shelfText } from "./shelves.js";

export const COLUMNS_KEY = "inv_valuation_report_columns";
export const SHOP_TZ = "America/Chicago";

export const VALUATION_COLUMNS = [
  { id: "name", label: "Part name" },
  { id: "part_number", label: "Part #" },
  { id: "vendor_part_number", label: "Vendor part #" },
  { id: "source", label: "Source" },
  { id: "category", label: "Category" },
  { id: "area", label: "Area" },
  { id: "shelf", label: "Shelf" },
  { id: "qty", label: "New qty" },
  { id: "qty_used", label: "Used qty" },
  { id: "list_price", label: "List price" },
  { id: "buy_price", label: "Buy price" },
  { id: "status", label: "Status" }
];

const COLUMN_IDS = VALUATION_COLUMNS.map(col => col.id);

const ui = {
  columns: null,
  status: "both",
  source: "",
  area: "",
  shelf: "",
  sort: "name"
};

export function defaultColumnIds() {
  return COLUMN_IDS.slice();
}

export function parseColumnPrefs(raw) {
  if (raw == null || raw === "") return defaultColumnIds();
  let parsed = raw;
  if (typeof raw === "string") {
    try { parsed = JSON.parse(raw); }
    catch (e) { return defaultColumnIds(); }
  }
  if (!Array.isArray(parsed)) return defaultColumnIds();
  const ids = [];
  parsed.forEach(id => {
    if (COLUMN_IDS.includes(id) && !ids.includes(id)) ids.push(id);
  });
  return ids.length ? ids : defaultColumnIds();
}

export function serializeColumnPrefs(ids) {
  return JSON.stringify(parseColumnPrefs(ids));
}

export function isExcludedFromValue(item) {
  return !!(item && (item.exclude_from_valuation === true || item.exclude_from_valuation === "true"));
}

export function partIsInactive(item) {
  return !!(item && item.is_active === false);
}

export function partStatusLabel(item) {
  return partIsInactive(item) ? "Inactive" : "Active";
}

export function newQtyOf(item) {
  return Number(item && item.qty) || 0;
}

export function usedQtyOf(item) {
  return Number(item && item.qty_used) || 0;
}

export function buyPriceOf(item) {
  return Number(item && item.buy_price) || 0;
}

export function partLineValue(item) {
  if (isExcludedFromValue(item)) return 0;
  return newQtyOf(item) * buyPriceOf(item);
}

export function inventoryAtCost(items) {
  let cost = 0;
  (items || []).forEach(item => {
    cost += partLineValue(item);
  });
  return cost;
}

export function exclusionReasons(item) {
  if (isExcludedFromValue(item)) return ["Excluded from valuation"];
  const reasons = [];
  if (newQtyOf(item) <= 0) reasons.push("No new stock");
  if (!(Number(item && item.buy_price) > 0)) reasons.push("No buy price");
  return reasons;
}

export function isStarred(item) {
  return exclusionReasons(item).length > 0;
}

function textOf(value) {
  const t = String(value == null ? "" : value).trim();
  return t;
}

function compareText(a, b) {
  return String(a || "").localeCompare(String(b || ""), undefined, { numeric: true, sensitivity: "base" });
}

function compareBlankLast(a, b) {
  const left = textOf(a);
  const right = textOf(b);
  if (!left && right) return 1;
  if (left && !right) return -1;
  return compareText(left, right);
}

export function filterValuationItems(items, filters) {
  const opts = filters || {};
  const status = opts.status || "both";
  const source = textOf(opts.source);
  const area = textOf(opts.area);
  const shelf = textOf(opts.shelf);
  return (items || []).filter(item => {
    if (status === "active" && partIsInactive(item)) return false;
    if (status === "inactive" && !partIsInactive(item)) return false;
    if (source && textOf(item.source) !== source) return false;
    if (area === "__none__") {
      if (areaText(item.area)) return false;
    } else if (area && textOf(item.area) !== area) return false;
    if (shelf === "__none__") {
      if (shelfText(item.location)) return false;
    } else if (shelf && textOf(item.location).toLowerCase() !== shelf.toLowerCase()) return false;
    return true;
  });
}

export function sortValuationItems(items, sortKey) {
  const key = sortKey || "name";
  const rows = (items || []).slice();
  rows.sort((a, b) => {
    let cmp = 0;
    if (key === "source") cmp = compareBlankLast(a.source, b.source);
    else if (key === "area") cmp = compareBlankLast(areaText(a.area), areaText(b.area));
    else if (key === "shelf") cmp = compareBlankLast(shelfText(a.location), shelfText(b.location));
    else if (key === "part_number") cmp = compareText(a.part_number, b.part_number);
    else cmp = compareText(a.name, b.name);
    if (cmp) return cmp;
    return compareText(a.part_number, b.part_number);
  });
  return rows;
}

function uniqueSorted(values) {
  const seen = new Map();
  (values || []).forEach(value => {
    const t = textOf(value);
    if (!t) return;
    const key = t.toLowerCase();
    if (!seen.has(key)) seen.set(key, t);
  });
  return [...seen.values()].sort(compareText);
}

export function valuationFilterChoices(items) {
  return {
    sources: uniqueSorted((items || []).map(item => item.source)),
    areas: uniqueSorted((items || []).map(item => item.area)),
    shelves: uniqueSorted((items || []).map(item => item.location))
  };
}

function rowFromItem(item) {
  const reasons = exclusionReasons(item);
  return {
    id: item.id,
    name: item.name || "",
    part_number: item.part_number || "",
    vendor_part_number: item.vendor_part_number || "",
    source: item.source || "",
    category: item.category || "",
    area: areaText(item.area) || "",
    shelf: shelfText(item.location) || "",
    qty: newQtyOf(item),
    qty_used: usedQtyOf(item),
    list_price: item.list_price,
    list_currency: item.list_currency || "",
    buy_price: item.buy_price,
    status: partStatusLabel(item),
    inactive: partIsInactive(item),
    lineValue: partLineValue(item),
    starred: reasons.length > 0,
    reasons
  };
}

export function buildValuationReport(items, options) {
  const opts = options || {};
  const columns = parseColumnPrefs(opts.columns || defaultColumnIds());
  const filters = {
    status: opts.status || "both",
    source: opts.source || "",
    area: opts.area || "",
    shelf: opts.shelf || ""
  };
  const filtered = sortValuationItems(filterValuationItems(items, filters), opts.sort || "name");
  const rows = filtered.map(rowFromItem);
  const total = rows.reduce((sum, row) => sum + row.lineValue, 0);
  return {
    columns,
    filters,
    sort: opts.sort || "name",
    rows,
    total,
    shopTotal: inventoryAtCost(items),
    starredCount: rows.filter(row => row.starred).length,
    choices: valuationFilterChoices(items)
  };
}

export function chicagoPrintedAt(iso) {
  return formatChicagoStamp(iso || new Date().toISOString());
}

function escapeHtml(value) {
  return String(value == null ? "" : value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function moneyUsd(n) {
  if (n == null || n === "" || Number.isNaN(Number(n))) return "—";
  return "$" + Number(n).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}

function listPriceText(row) {
  if (row.list_price == null || row.list_price === "" || Number.isNaN(Number(row.list_price))) return "—";
  const amount = Number(row.list_price).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const code = textOf(row.list_currency).toUpperCase();
  if (code === "GBP") return "£" + amount;
  if (code === "EUR") return "€" + amount;
  if (code === "NOK") return amount + " kr";
  return "$" + amount;
}

function dash(value) {
  const t = textOf(value);
  return t ? escapeHtml(t) : "—";
}

function cellValue(row, columnId) {
  if (columnId === "name") {
    const star = row.starred ? " *" : "";
    return escapeHtml(row.name) + star;
  }
  if (columnId === "part_number") return dash(row.part_number);
  if (columnId === "vendor_part_number") return dash(row.vendor_part_number);
  if (columnId === "source") return dash(row.source);
  if (columnId === "category") return dash(row.category);
  if (columnId === "area") return row.area ? escapeHtml(row.area) : "No area";
  if (columnId === "shelf") return row.shelf ? escapeHtml(row.shelf) : "No shelf";
  if (columnId === "qty") return String(row.qty);
  if (columnId === "qty_used") return String(row.qty_used);
  if (columnId === "list_price") return listPriceText(row);
  if (columnId === "buy_price") return moneyUsd(row.buy_price);
  if (columnId === "status") return escapeHtml(row.status);
  return "";
}

function columnLabel(id) {
  const hit = VALUATION_COLUMNS.find(col => col.id === id);
  return hit ? hit.label : id;
}

function statusFilterLabel(status) {
  if (status === "active") return "Active only";
  if (status === "inactive") return "Inactive only";
  return "Active and inactive";
}

export function activeFilterLines(report) {
  const filters = (report && report.filters) || {};
  const lines = ["Status: " + statusFilterLabel(filters.status || "both")];
  if (filters.source) lines.push("Source: " + filters.source);
  if (filters.area === "__none__") lines.push("Area: No area");
  else if (filters.area) lines.push("Area: " + filters.area);
  if (filters.shelf === "__none__") lines.push("Shelf: No shelf");
  else if (filters.shelf) lines.push("Shelf: " + filters.shelf);
  const sort = (report && report.sort) || "name";
  const sortLabels = { name: "Part name", source: "Source", area: "Area", shelf: "Shelf", part_number: "Part #" };
  lines.push("Sort: " + (sortLabels[sort] || sort));
  return lines;
}

function footnoteHtml(report) {
  const reasons = new Set();
  (report.rows || []).forEach(row => (row.reasons || []).forEach(reason => reasons.add(reason)));
  const extra = [...reasons];
  const reasonText = extra.length ? " Reasons on this page: " + extra.join("; ") + "." : "";
  return `<p class="val-footnote">* Not in the Inventory at Cost total, or counted as $0. Used qty is never valued.${reasonText} Inactive parts with stock stay in the total.</p>`;
}

function groupKey(row, sort) {
  if (sort === "source") return row.source || "No source";
  if (sort === "area") return row.area || "No area";
  if (sort === "shelf") return row.shelf || "No shelf";
  return "";
}

function tableHtml(report, forPrint) {
  const cols = report.columns || defaultColumnIds();
  const head = cols.map(id => `<th>${escapeHtml(columnLabel(id))}</th>`).join("") + "<th>Line value</th>";
  const body = [];
  let lastGroup = null;
  (report.rows || []).forEach(row => {
    const group = groupKey(row, report.sort);
    if (group && group !== lastGroup) {
      lastGroup = group;
      body.push(`<tr class="val-group"><td colspan="${cols.length + 1}">${escapeHtml(group)}</td></tr>`);
    }
    const cells = cols.map(id => {
      const label = columnLabel(id);
      return `<td data-label="${escapeHtml(label)}">${cellValue(row, id)}</td>`;
    }).join("");
    body.push(`<tr class="val-row${row.starred ? " val-starred" : ""}">${cells}<td data-label="Line value">${moneyUsd(row.lineValue)}</td></tr>`);
  });
  if (!body.length) {
    body.push(`<tr><td colspan="${cols.length + 1}">No parts match these filters.</td></tr>`);
  }
  const tableClass = forPrint ? "val-print-table" : "val-table";
  return `<table class="${tableClass}"><thead><tr>${head}</tr></thead><tbody>${body.join("")}</tbody><tfoot><tr><td colspan="${cols.length}"><strong>Total</strong></td><td><strong>${moneyUsd(report.total)}</strong></td></tr></tfoot></table>`;
}

function optionList(values, selected, blankLabel, noneValue, noneLabel) {
  const opts = [`<option value="">${escapeHtml(blankLabel)}</option>`];
  if (noneValue) opts.push(`<option value="${noneValue}"${selected === noneValue ? " selected" : ""}>${escapeHtml(noneLabel)}</option>`);
  values.forEach(value => {
    opts.push(`<option value="${escapeHtml(value)}"${selected === value ? " selected" : ""}>${escapeHtml(value)}</option>`);
  });
  return opts.join("");
}

export function valuationScreenHtml(report) {
  const cols = report.columns || defaultColumnIds();
  const checks = VALUATION_COLUMNS.map(col => {
    const on = cols.includes(col.id);
    return `<label class="val-col"><input type="checkbox" data-val-col="${col.id}"${on ? " checked" : ""}> ${escapeHtml(col.label)}</label>`;
  }).join("");
  const filters = report.filters || {};
  const choices = report.choices || { sources: [], areas: [], shelves: [] };
  const shopNote = report.total === report.shopTotal
    ? ""
    : `<div class="hint">Shop Inventory at Cost ${moneyUsd(report.shopTotal)}. This page total follows the filters.</div>`;
  return `
    <p class="hint">One line per part. New qty × buy. Used qty is excluded. Same total as Inventory at Cost when every part is shown.</p>
    <div class="val-status-row" role="group" aria-label="Active and inactive">
      <button type="button" class="filter-chip${filters.status === "both" || !filters.status ? " active" : ""}" data-val-status="both">Active and inactive</button>
      <button type="button" class="filter-chip${filters.status === "active" ? " active" : ""}" data-val-status="active">Active</button>
      <button type="button" class="filter-chip${filters.status === "inactive" ? " active" : ""}" data-val-status="inactive">Inactive</button>
    </div>
    <div class="adj-filters val-filters">
      <div>
        <label for="val-source">Source</label>
        <select id="val-source">${optionList(choices.sources, filters.source, "All sources")}</select>
      </div>
      <div>
        <label for="val-area">Area</label>
        <select id="val-area">${optionList(choices.areas, filters.area, "All areas", "__none__", "No area")}</select>
      </div>
      <div>
        <label for="val-shelf">Shelf</label>
        <select id="val-shelf">${optionList(choices.shelves, filters.shelf, "All shelves", "__none__", "No shelf")}</select>
      </div>
      <div>
        <label for="val-sort">Sort</label>
        <select id="val-sort">
          <option value="name"${report.sort === "name" ? " selected" : ""}>Part name</option>
          <option value="part_number"${report.sort === "part_number" ? " selected" : ""}>Part #</option>
          <option value="source"${report.sort === "source" ? " selected" : ""}>Source</option>
          <option value="area"${report.sort === "area" ? " selected" : ""}>Area</option>
          <option value="shelf"${report.sort === "shelf" ? " selected" : ""}>Shelf</option>
        </select>
      </div>
    </div>
    <details class="val-columns">
      <summary>Columns</summary>
      <div class="val-col-grid">${checks}</div>
    </details>
    <div class="btn-group" style="margin-bottom:0.75rem;">
      <button type="button" class="secondary" id="val-print-btn">Print</button>
    </div>
    <div class="val-total"><strong>Total ${moneyUsd(report.total)}</strong> · ${report.rows.length} part${report.rows.length === 1 ? "" : "s"}${report.starredCount ? " · " + report.starredCount + " marked *" : ""}</div>
    ${shopNote}
    <div class="val-table-wrap">${tableHtml(report, false)}</div>
    ${footnoteHtml(report)}
  `;
}

export function valuationPrintPageCss() {
  return "@media print { @page { size: letter landscape; margin: 0.4in; } }";
}

export function valuationPrintHtml(report, options) {
  const opts = options || {};
  const printedAt = chicagoPrintedAt(opts.printedAt);
  const filters = activeFilterLines(report).map(line => escapeHtml(line)).join(" · ");
  return `<style>
    body, .doc-wrap { font-family: system-ui, sans-serif; font-size: 10px; color: #111; padding: 8px; }
    h1 { font-size: 16px; margin: 0 0 4px; }
    .val-print-meta { margin: 0 0 8px; }
    table { width: 100%; border-collapse: collapse; }
    thead { display: table-header-group; }
    tfoot { display: table-footer-group; }
    th, td { border: 1px solid #444; padding: 3px 4px; text-align: left; vertical-align: top; }
    th { background: #eee; font-size: 9px; }
    tr { break-inside: avoid; page-break-inside: avoid; }
    .val-group td { font-weight: 700; background: #f3f3f3; }
    .val-footnote { margin-top: 8px; }
    .val-print-total { margin: 8px 0 0; font-weight: 700; }
  </style>
  <h1>Total inventory valuation</h1>
  <p class="val-print-meta">Printed ${escapeHtml(printedAt)} · ${filters}</p>
  <p class="val-print-total">Inventory at Cost ${moneyUsd(report.shopTotal)} · This page ${moneyUsd(report.total)} · ${report.rows.length} parts</p>
  ${tableHtml(report, true)}
  ${footnoteHtml(report)}`;
}

function shopInventory() {
  const shop = window.InmarShop || {};
  return Array.isArray(shop.inventory) ? shop.inventory : [];
}

function readSavedColumns() {
  try { return parseColumnPrefs(localStorage.getItem(COLUMNS_KEY)); }
  catch (e) { return defaultColumnIds(); }
}

function saveColumns(ids) {
  ui.columns = parseColumnPrefs(ids);
  try { localStorage.setItem(COLUMNS_KEY, serializeColumnPrefs(ui.columns)); }
  catch (e) { /* ignore */ }
}

function currentReport() {
  if (!ui.columns) ui.columns = readSavedColumns();
  return buildValuationReport(shopInventory(), {
    columns: ui.columns,
    status: ui.status,
    source: ui.source,
    area: ui.area,
    shelf: ui.shelf,
    sort: ui.sort
  });
}

function bindRoot(root) {
  if (!root || root.dataset.bound === "1") return;
  root.dataset.bound = "1";
  root.addEventListener("click", event => {
    const statusBtn = event.target.closest("[data-val-status]");
    if (statusBtn) {
      ui.status = statusBtn.getAttribute("data-val-status") || "both";
      renderValuationReport();
      return;
    }
    if (event.target && event.target.id === "val-print-btn") printValuationReport();
  });
  root.addEventListener("change", event => {
    const target = event.target;
    if (!target) return;
    if (target.id === "val-source") ui.source = target.value;
    else if (target.id === "val-area") ui.area = target.value;
    else if (target.id === "val-shelf") ui.shelf = target.value;
    else if (target.id === "val-sort") ui.sort = target.value || "name";
    else if (target.matches("[data-val-col]")) {
      const next = [];
      root.querySelectorAll("[data-val-col]").forEach(box => {
        if (box.checked) next.push(box.getAttribute("data-val-col"));
      });
      saveColumns(next);
    } else return;
    renderValuationReport();
  });
}

export function renderValuationReport() {
  const root = document.getElementById("valuation-report-root");
  if (!root) return;
  bindRoot(root);
  const columnsOpen = !!(root.querySelector(".val-columns") && root.querySelector(".val-columns").open);
  root.innerHTML = valuationScreenHtml(currentReport());
  const details = root.querySelector(".val-columns");
  if (details && columnsOpen) details.open = true;
}

export function printValuationReport() {
  const report = currentReport();
  const body = valuationPrintHtml(report, { printedAt: new Date().toISOString() });
  if (typeof window.openPrintSheet === "function") {
    window.openPrintSheet("Total inventory valuation", body, {
      kind: "document",
      plain: true,
      share: true,
      pageCss: valuationPrintPageCss()
    });
    return;
  }
  if (typeof window.printDocWindow === "function") {
    window.printDocWindow("Total inventory valuation", body, { plain: true });
  }
}

export function installValuationReport() {
  window.renderValuationReport = renderValuationReport;
  window.printValuationReport = printValuationReport;
}
