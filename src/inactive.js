import { appendBinBulkButtons, removeChangedTicks } from "./bins.js";
// Inactive parts. A row is inactive only when is_active === false.
// Missing column: every part stays active. This file never writes qty.

import { placeText, shelfText, areaText } from "./shelves.js";

export const INACTIVE_HINT = "Inactive parts need the inactive_parts SQL step.";
export const COUNT_START_DEFAULT = "2026-12-21";

const showInactive = {
  inventory: false,
  scan: false,
  quote: false,
  po: false,
  labels: false,
  shelves: false,
  attention: false
};

const review = {
  countStart: COUNT_START_DEFAULT,
  lookback: 12,
  shelf: "none",
  noAreaOnly: false,
  state: "active",
  zeroOnly: false,
  notCounted: false,
  noActivity: false,
  ticks: new Set(),
  rows: [],
  loaded: false,
  loading: false,
  error: "",
  undo: null,
  source: null
};

const listState = {
  query: "",
  sort: "newest",
  ticks: new Set(),
  undo: null
};

export function isPartInactive(item) {
  return !!(item && item.is_active === false);
}

export function isPartActive(item) {
  return !isPartInactive(item);
}

function namedColumns(message) {
  const names = [];
  const text = String(message || "");
  const quoted = text.matchAll(/'([A-Za-z_][A-Za-z0-9_]*)'/g);
  for (const hit of quoted) names.push(hit[1].toLowerCase());
  const bare = text.matchAll(/column\s+(?:[A-Za-z_][A-Za-z0-9_]*\.)?"?([A-Za-z_][A-Za-z0-9_]*)"?/gi);
  for (const hit of bare) names.push(hit[1].toLowerCase());
  return names;
}

export function missingInactiveColumn(error) {
  if (!error) return false;
  const code = String(error.code || "");
  const msg = String(error.message || "");
  const names = namedColumns(msg);
  const namesInactive = names.some(name => name === "is_active" || name === "inactive_at" || name === "inactive_by")
    || /is_active|inactive_at|inactive_by/i.test(msg);
  const namesOther = names.some(name => name !== "is_active" && name !== "inactive_at" && name !== "inactive_by" && name !== "inventory" && name !== "public");
  if (code === "PGRST204" || code === "42703") {
    if (namesOther && !namesInactive) return false;
    return true;
  }
  const missingish = /column|schema cache|does not exist|could not find/i.test(msg);
  return missingish && namesInactive;
}

export function inactiveFeaturesOn() {
  const shop = window.InmarShop || {};
  return shop.hasInactiveColumn === true;
}

export function showInactiveOn(screen) {
  return !!showInactive[screen];
}

export function setShowInactive(screen, on) {
  if (!Object.prototype.hasOwnProperty.call(showInactive, screen)) return;
  showInactive[screen] = !!on;
}

export function visibleParts(items, show) {
  const list = items || [];
  if (show) {
    const active = [];
    const inactive = [];
    list.forEach(item => (isPartInactive(item) ? inactive : active).push(item));
    return active.concat(inactive);
  }
  return list.filter(isPartActive);
}

export function shelfCountText(activeCount, inactiveCount) {
  const base = String(activeCount);
  if (inactiveCount > 0) return base + " +" + inactiveCount + " inactive";
  return base;
}

export function onHand(item) {
  return (Number(item && item.qty) || 0) + (Number(item && item.qty_used) || 0);
}

export function noShelf(item) {
  return !shelfText(item && item.location);
}

export function noArea(item) {
  return !areaText(item && item.area);
}

export function shortDay(value) {
  if (!value) return "";
  const raw = String(value);
  const dateOnly = raw.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (dateOnly) {
    const local = new Date(Number(dateOnly[1]), Number(dateOnly[2]) - 1, Number(dateOnly[3]));
    return local.toLocaleDateString("en-US", { month: "short", day: "numeric" });
  }
  const d = new Date(value);
  if (isNaN(d.getTime())) {
    const m = raw.match(/^(\d{4})-(\d{2})-(\d{2})/);
    if (!m) return "";
    const local = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
    return local.toLocaleDateString("en-US", { month: "short", day: "numeric" });
  }
  return d.toLocaleDateString("en-US", { month: "short", day: "numeric" });
}

export function inactiveSinceText(item) {
  if (!isPartInactive(item)) return "";
  const day = shortDay(item.inactive_at);
  const who = item.inactive_by ? " by " + item.inactive_by : "";
  if (!day) return "Inactive";
  return "Inactive since " + day + who;
}

export function offSinceText(item) {
  const day = shortDay(item && item.inactive_at);
  const who = item && item.inactive_by ? " by " + item.inactive_by : "";
  if (!day) return "Off";
  return "Off since " + day + who;
}

function dayValue(value) {
  if (!value) return null;
  const raw = String(value);
  const m = raw.match(/^(\d{4})-(\d{2})-(\d{2})/);
  if (m) return m[1] + "-" + m[2] + "-" + m[3];
  const d = new Date(value);
  if (isNaN(d.getTime())) return null;
  const y = d.getFullYear();
  const mo = String(d.getMonth() + 1).padStart(2, "0");
  const da = String(d.getDate()).padStart(2, "0");
  return y + "-" + mo + "-" + da;
}

export function lookbackStart(months, today) {
  const base = today ? new Date(today + "T12:00:00") : new Date();
  const d = new Date(base.getFullYear(), base.getMonth() - Number(months || 12), base.getDate());
  const y = d.getFullYear();
  const mo = String(d.getMonth() + 1).padStart(2, "0");
  const da = String(d.getDate()).padStart(2, "0");
  return y + "-" + mo + "-" + da;
}

export function inLookback(value, startDay) {
  const day = dayValue(value);
  if (!day || !startDay) return false;
  return day >= startDay;
}

function later(a, b) {
  if (!a) return b || null;
  if (!b) return a;
  return String(a) >= String(b) ? a : b;
}

function approvedInvoice(inv) {
  return !!(inv && (inv.status === "approved" || inv.approved_at));
}

function draftInvoice(inv) {
  return !!(inv && !approvedInvoice(inv) && String(inv.status || "draft") === "draft");
}

export function quoteIsOpen(quote, invoices) {
  if (!quote || String(quote.status || "") === "void") return false;
  return !(invoices || []).some(inv => inv && String(inv.quote_id) === String(quote.id) && approvedInvoice(inv));
}

export function buildReviewRows(input) {
  const items = input.items || [];
  const adjustments = input.adjustments || [];
  const quoteLines = input.quoteLines || [];
  const quotes = input.quotes || [];
  const invoiceLines = input.invoiceLines || [];
  const invoices = input.invoices || [];
  const poLines = input.poLines || [];
  const pos = input.pos || [];
  const countStart = input.countStart || COUNT_START_DEFAULT;
  const lookback = Number(input.lookback) || 12;
  const start = lookbackStart(lookback, input.today);
  const quoteById = new Map(quotes.map(q => [String(q.id), q]));
  const invById = new Map(invoices.map(i => [String(i.id), i]));
  const poById = new Map(pos.map(p => [String(p.id), p]));

  const stockBy = new Map();
  const anyBy = new Map();
  adjustments.forEach(row => {
    if (!row || !row.inventory_id) return;
    const id = String(row.inventory_id);
    anyBy.set(id, later(anyBy.get(id), row.created_at));
    if (row.action === "stock_in" || row.action === "stock_out" || row.action === "set_qty") {
      stockBy.set(id, later(stockBy.get(id), row.created_at));
    }
  });

  const quotesBy = new Map();
  const openQuoteBy = new Map();
  quoteLines.forEach(line => {
    if (!line || !line.inventory_id) return;
    const quote = quoteById.get(String(line.quote_id));
    if (!quote || String(quote.status || "") === "void") return;
    const id = String(line.inventory_id);
    const when = quote.quote_date || quote.created_at;
    const cur = quotesBy.get(id) || { count: 0, last: null };
    if (inLookback(when, start)) {
      cur.count += 1;
      cur.last = later(cur.last, when);
    }
    quotesBy.set(id, cur);
    if (quoteIsOpen(quote, invoices)) openQuoteBy.set(id, true);
  });

  const approvedBy = new Map();
  const draftBy = new Map();
  invoiceLines.forEach(line => {
    if (!line || !line.inventory_id) return;
    const inv = invById.get(String(line.invoice_id));
    if (!inv) return;
    const id = String(line.inventory_id);
    if (approvedInvoice(inv)) {
      const when = inv.approved_at || inv.invoice_date;
      const cur = approvedBy.get(id) || { count: 0, last: null };
      if (inLookback(when, start)) {
        cur.count += 1;
        cur.last = later(cur.last, when);
      }
      approvedBy.set(id, cur);
    } else if (draftInvoice(inv)) {
      draftBy.set(id, true);
      if (inv.quote_id) {
        const quote = quoteById.get(String(inv.quote_id));
        if (quoteIsOpen(quote, invoices)) openQuoteBy.set(id, true);
      }
    }
  });

  const poBy = new Map();
  const openPoBy = new Map();
  poLines.forEach(line => {
    if (!line || !line.inventory_id) return;
    const po = poById.get(String(line.purchase_order_id));
    if (!po) return;
    const id = String(line.inventory_id);
    const cur = poBy.get(id) || { count: 0, last: null };
    if (inLookback(po.po_date, start)) {
      cur.count += 1;
      cur.last = later(cur.last, po.po_date);
    }
    poBy.set(id, cur);
    if (String(po.status || "") === "open") openPoBy.set(id, true);
  });

  return items.map(item => {
    const id = String(item.id);
    const stock = stockBy.get(id) || null;
    const any = later(anyBy.get(id), item.updated_at);
    const q = quotesBy.get(id) || { count: 0, last: null };
    const inv = approvedBy.get(id) || { count: 0, last: null };
    const po = poBy.get(id) || { count: 0, last: null };
    const counted = !!(stock && dayValue(stock) >= countStart);
    const docActivity = q.count + inv.count + po.count > 0;
    const lastDoc = later(later(q.last, inv.last), po.last);
    const lastActivity = later(later(any, stock), lastDoc);
    const tags = [];
    if (noShelf(item)) tags.push("No shelf");
    if (noArea(item)) tags.push("No area");
    if (onHand(item) === 0) tags.push("Zero on hand");
    if (!counted) tags.push("Not counted");
    if (!docActivity) tags.push("No activity " + lookback + " mo");
    return {
      item,
      id,
      place: placeText(item.area, item.location),
      onHand: onHand(item),
      stockAt: stock,
      counted,
      quotes: q,
      invoices: inv,
      pos: po,
      openQuote: !!openQuoteBy.get(id),
      openDraft: !!draftBy.get(id),
      openPo: !!openPoBy.get(id),
      docActivity,
      lastActivity,
      tags,
      inactive: isPartInactive(item)
    };
  });
}

export function filterReviewRows(rows, filters) {
  const f = filters || {};
  return (rows || []).filter(row => {
    const item = row.item;
    if (f.shelf === "none" && !noShelf(item)) return false;
    if (f.shelf === "shelved" && noShelf(item)) return false;
    if (f.noAreaOnly && !noArea(item)) return false;
    if (f.state === "active" && row.inactive) return false;
    if (f.state === "inactive" && !row.inactive) return false;
    if (f.zeroOnly && row.onHand !== 0) return false;
    if (f.notCounted && row.counted) return false;
    if (f.noActivity && row.docActivity) return false;
    return true;
  });
}

export function sortReviewRows(rows) {
  return (rows || []).slice().sort((a, b) => {
    const shelf = (noShelf(a.item) ? 0 : 1) - (noShelf(b.item) ? 0 : 1);
    if (shelf) return shelf;
    const zero = (a.onHand === 0 ? 0 : 1) - (b.onHand === 0 ? 0 : 1);
    if (zero) return zero;
    const counted = (a.counted ? 1 : 0) - (b.counted ? 1 : 0);
    if (counted) return counted;
    const act = (a.docActivity ? 1 : 0) - (b.docActivity ? 1 : 0);
    if (act) return act;
    if (!a.lastActivity && b.lastActivity) return -1;
    if (a.lastActivity && !b.lastActivity) return 1;
    if (a.lastActivity && b.lastActivity && String(a.lastActivity) !== String(b.lastActivity)) {
      return String(a.lastActivity) < String(b.lastActivity) ? -1 : 1;
    }
    return String(a.item.name || "").localeCompare(String(b.item.name || ""));
  });
}

export function undoIds(changedIds, items, wantInactive) {
  const want = !!wantInactive;
  const set = new Set((changedIds || []).map(String));
  return (items || []).filter(item => set.has(String(item.id)) && isPartInactive(item) === want).map(item => item.id);
}

export function printableLabelIds(ids, items) {
  const byId = new Map((items || []).map(item => [String(item.id), item]));
  return (ids || []).filter(id => {
    const item = byId.get(String(id));
    return item && !isPartInactive(item);
  });
}

function shop() {
  return window.InmarShop || {};
}

function esc(value) {
  if (typeof shop().escapeHtml === "function") return shop().escapeHtml(value);
  return String(value == null ? "" : value).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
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

async function readAll(table, columns) {
  const client = shop().supabaseClient;
  const pageSize = 1000;
  let from = 0;
  const all = [];
  for (;;) {
    const base = client.from(table).select(columns);
    const paged = typeof base.range === "function";
    const q = paged ? base.range(from, from + pageSize - 1) : base;
    const { data, error } = await q;
    if (error) return { error };
    const rows = data || [];
    all.push.apply(all, rows);
    if (!paged || rows.length < pageSize) break;
    from += pageSize;
  }
  return { data: all };
}

function markMissing() {
  if (typeof window.shopMarkInactiveMissing === "function") window.shopMarkInactiveMissing();
}

async function writeActive(ids, turnOn, details) {
  if (!shop().requireUser || !shop().requireUser(turnOn ? "turning parts back on" : "marking parts inactive")) return [];
  if (!inactiveFeaturesOn()) {
    shop().showStatus(INACTIVE_HINT, "error");
    return [];
  }
  const client = shop().supabaseClient;
  if (!client || !ids.length) return [];
  const now = new Date().toISOString();
  const payload = turnOn
    ? { is_active: true, inactive_at: null, inactive_by: null, updated_by: shop().currentUser(), updated_at: now }
    : { is_active: false, inactive_at: now, inactive_by: shop().currentUser(), updated_by: shop().currentUser(), updated_at: now };
  let wrote = await client.from("inventory").update(payload).in("id", ids).eq("is_active", turnOn ? false : true).select("id");
  if (wrote.error && missingInactiveColumn(wrote.error)) {
    markMissing();
    shop().showStatus(INACTIVE_HINT, "error");
    return [];
  }
  if (wrote.error) {
    shop().showStatus(shop().plainDbError(wrote.error, "save"), "error");
    return [];
  }
  const changed = (wrote.data || []).map(row => row.id);
  const byId = new Map((shop().inventory || []).map(item => [String(item.id), item]));
  for (const id of changed) {
    const item = byId.get(String(id)) || {};
    if (typeof window.shopLogAdjustment === "function") {
      await window.shopLogAdjustment({
        inventory_id: id,
        part_number: item.part_number,
        name: item.name,
        action: "update",
        qty_before: item.qty,
        qty_after: item.qty,
        details
      });
    }
  }
  if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
  return changed;
}

function undoBar(host, message, undo) {
  if (!host) return;
  host.replaceChildren();
  const line = el("p", { className: "hint inactive-undo" });
  line.appendChild(document.createTextNode(message + " "));
  const btn = el("button", { type: "button", className: "secondary tap", text: "Undo" });
  btn.addEventListener("click", () => undo());
  line.appendChild(btn);
  host.appendChild(line);
}

export async function setPartsInactive(ids, opts) {
  const options = opts || {};
  const changed = await writeActive(ids, false, options.review ? "Marked inactive (review)" : "Marked inactive");
  return changed;
}

export async function setPartsActive(ids) {
  return writeActive(ids, true, "Reactivated");
}

export async function reactivatePart(id) {
  const item = (shop().inventory || []).find(row => String(row.id) === String(id));
  const changed = await setPartsActive([id]);
  if (!changed.length) return;
  const name = item ? item.name : "Part";
  shop().showStatus(name + " is back on.", "success");
  listState.undo = { ids: changed.slice(), turnOn: true };
  if (typeof window.renderScanFoundCard === "function" && window.pendingScanItemId && String(window.pendingScanItemId) === String(id)) {
    const again = (shop().inventory || []).find(row => String(row.id) === String(id));
    if (again) window.renderScanFoundCard(again);
  }
}

function showBox(screen, onChange) {
  const wrap = el("label", { className: "inactive-show" });
  const box = el("input", { type: "checkbox", id: screen + "-show-inactive" });
  box.checked = showInactiveOn(screen);
  box.addEventListener("change", () => {
    setShowInactive(screen, box.checked);
    onChange();
  });
  wrap.appendChild(box);
  wrap.appendChild(document.createTextNode(" Show inactive"));
  wrap.hidden = !inactiveFeaturesOn();
  return wrap;
}

function hintNode() {
  const p = el("p", { className: "hint inactive-missing-hint", text: INACTIVE_HINT });
  p.hidden = inactiveFeaturesOn();
  return p;
}

function syncStaticControls() {
  const on = inactiveFeaturesOn();
  document.querySelectorAll(".inactive-show").forEach(node => { node.hidden = !on; });
  document.querySelectorAll(".inactive-missing-hint").forEach(node => { node.hidden = on; });
  document.querySelectorAll(".inactive-feature").forEach(node => { node.hidden = !on; });
  const link = document.getElementById("inventory-inactive-link");
  if (link) {
    const n = (shop().inventory || []).filter(isPartInactive).length;
    link.hidden = !on;
    link.textContent = n + " inactive parts";
  }
  const edit = document.getElementById("item-active-wrap");
  if (edit) edit.hidden = !on || !document.getElementById("edit-id") || !document.getElementById("edit-id").value;
  paintEditActive();
}

function paintEditActive() {
  const wrap = document.getElementById("item-active-wrap");
  if (!wrap) return;
  const id = document.getElementById("edit-id") && document.getElementById("edit-id").value;
  const item = (shop().inventory || []).find(row => String(row.id) === String(id));
  const btn = document.getElementById("item-active-btn");
  const since = document.getElementById("item-inactive-since");
  if (!btn || !item) return;
  const off = isPartInactive(item);
  btn.textContent = off ? "Inactive" : "Active";
  btn.setAttribute("aria-pressed", off ? "false" : "true");
  if (since) {
    since.hidden = !off;
    since.textContent = off ? inactiveSinceText(item) : "";
  }
}

async function toggleEditActive() {
  const id = document.getElementById("edit-id") && document.getElementById("edit-id").value;
  const item = (shop().inventory || []).find(row => String(row.id) === String(id));
  if (!item) return;
  if (isPartInactive(item)) await setPartsActive([item.id]);
  else await setPartsInactive([item.id], { review: false });
  paintEditActive();
}

function placeShow(parent, screen, redraw) {
  if (!parent || parent.querySelector("[data-inactive-screen='" + screen + "']")) return;
  const box = showBox(screen, redraw);
  box.setAttribute("data-inactive-screen", screen);
  const hint = hintNode();
  parent.appendChild(box);
  parent.appendChild(hint);
}

function bindShow(box, screen, redraw) {
  if (!box || box.dataset.inactiveBound === "1") return;
  box.dataset.inactiveBound = "1";
  box.checked = showInactiveOn(screen);
  box.addEventListener("change", () => {
    setShowInactive(screen, box.checked);
    redraw();
  });
}

function ensurePickers() {
  const quoteBox = document.getElementById("quote-show-inactive");
  if (quoteBox) {
    const lab = quoteBox.closest(".inactive-show");
    if (lab) lab.hidden = !inactiveFeaturesOn();
    bindShow(quoteBox, "quote", () => {
      const input = document.getElementById("quote-part-search");
      if (input) input.dispatchEvent(new Event("input", { bubbles: true }));
    });
  }
  const poBox = document.getElementById("po-show-inactive");
  if (poBox) {
    const lab = poBox.closest(".inactive-show");
    if (lab) lab.hidden = !inactiveFeaturesOn();
    bindShow(poBox, "po", () => {
      const input = document.getElementById("po-search");
      if (input) input.dispatchEvent(new Event("input", { bubbles: true }));
    });
  }
}

function countLine(label, info) {
  if (!info || !info.count) return label + ": 0";
  return label + ": " + info.count + (info.last ? " · " + shortDay(info.last) : "");
}

function reviewFilters() {
  return {
    shelf: review.shelf,
    noAreaOnly: review.noAreaOnly,
    state: review.state,
    zeroOnly: review.zeroOnly,
    notCounted: review.notCounted,
    noActivity: review.noActivity
  };
}

function shownReviewRows() {
  return sortReviewRows(filterReviewRows(review.rows, reviewFilters()));
}

function rebuildReviewRows() {
  if (!review.source) return;
  review.rows = buildReviewRows({
    items: shop().inventory || [],
    adjustments: review.source.adjustments,
    quoteLines: review.source.quoteLines,
    quotes: review.source.quotes,
    invoiceLines: review.source.invoiceLines,
    invoices: review.source.invoices,
    poLines: review.source.poLines,
    pos: review.source.pos,
    countStart: review.countStart,
    lookback: review.lookback
  });
}

async function loadReview() {
  review.error = "";
  review.loaded = false;
  review.loading = true;
  const reads = await Promise.all([
    readAll("inventory_adjustments", "inventory_id,action,created_at"),
    readAll("quote_lines", "inventory_id,quote_id"),
    readAll("quotes", "id,status,quote_date,created_at"),
    readAll("invoice_lines", "inventory_id,invoice_id"),
    readAll("invoices", "id,status,quote_id,approved_at,invoice_date"),
    readAll("purchase_order_lines", "inventory_id,purchase_order_id"),
    readAll("purchase_orders", "id,status,po_date")
  ]);
  review.loading = false;
  if (reads.some(r => r.error)) {
    review.error = "Couldn't load — try again";
    review.rows = [];
    review.source = null;
    review.loaded = false;
    return;
  }
  review.source = {
    adjustments: reads[0].data,
    quoteLines: reads[1].data,
    quotes: reads[2].data,
    invoiceLines: reads[3].data,
    invoices: reads[4].data,
    poLines: reads[5].data,
    pos: reads[6].data
  };
  rebuildReviewRows();
  review.loaded = true;
}

export function resetInactiveReview() {
  review.loaded = false;
  review.loading = false;
  review.error = "";
  review.rows = [];
  review.ticks = new Set();
  review.undo = null;
  review.source = null;
}

export async function openInactiveReview() {
  if (!inactiveFeaturesOn()) {
    renderReview();
    return;
  }
  if (review.loaded) rebuildReviewRows();
  renderReview();
}

function renderReview() {
  const root = document.getElementById("inactive-review-root");
  if (!root) return;
  root.replaceChildren();
  if (!inactiveFeaturesOn()) {
    root.appendChild(hintNode());
    return;
  }
  const card = el("div", { className: "card inactive-review" });
  card.appendChild(el("h2", { text: "Inactive review" }));
  const countLab = el("label", { for: "inactive-count-start", text: "Count started" });
  const count = el("input", { id: "inactive-count-start", type: "text", inputmode: "numeric", autocomplete: "off" });
  count.value = review.countStart;
  count.addEventListener("change", async () => {
    review.countStart = count.value.trim() || COUNT_START_DEFAULT;
    if (review.loaded) await loadReview();
    renderReview();
  });
  card.appendChild(countLab);
  card.appendChild(count);

  const lookLab = el("label", { for: "inactive-lookback", text: "Lookback" });
  const look = el("select", { id: "inactive-lookback" });
  [6, 12, 24].forEach(n => {
    const opt = el("option", { value: String(n) });
    opt.textContent = n + " months";
    if (n === review.lookback) opt.selected = true;
    look.appendChild(opt);
  });
  look.addEventListener("change", async () => {
    review.lookback = Number(look.value) || 12;
    if (review.loaded) await loadReview();
    renderReview();
  });
  card.appendChild(lookLab);
  card.appendChild(look);

  const shelfLab = el("label", { for: "inactive-shelf-filter", text: "Shelf" });
  const shelf = el("select", { id: "inactive-shelf-filter" });
  [["none", "No shelf"], ["both", "No shelf or shelved"], ["shelved", "Shelved only"]].forEach(pair => {
    const opt = el("option", { value: pair[0] });
    opt.textContent = pair[1];
    if (pair[0] === review.shelf) opt.selected = true;
    shelf.appendChild(opt);
  });
  shelf.addEventListener("change", () => { review.shelf = shelf.value; renderReview(); });
  card.appendChild(shelfLab);
  card.appendChild(shelf);

  const areaLab = el("label", { className: "inactive-show" });
  const areaBox = el("input", { type: "checkbox", id: "inactive-no-area" });
  areaBox.checked = review.noAreaOnly;
  areaBox.addEventListener("change", () => { review.noAreaOnly = areaBox.checked; renderReview(); });
  areaLab.appendChild(areaBox);
  areaLab.appendChild(document.createTextNode(" No area only"));
  card.appendChild(areaLab);

  const stateLab = el("label", { for: "inactive-state-filter", text: "State" });
  const state = el("select", { id: "inactive-state-filter" });
  [["active", "Active only"], ["inactive", "Inactive only"], ["all", "All"]].forEach(pair => {
    const opt = el("option", { value: pair[0] });
    opt.textContent = pair[1];
    if (pair[0] === review.state) opt.selected = true;
    state.appendChild(opt);
  });
  state.addEventListener("change", () => { review.state = state.value; renderReview(); });
  card.appendChild(stateLab);
  card.appendChild(state);

  [["inactive-zero", "Zero on hand only", "zeroOnly"], ["inactive-not-counted", "Not counted since the count start", "notCounted"], ["inactive-no-activity", "No document activity in the lookback", "noActivity"]].forEach(row => {
    const lab = el("label", { className: "inactive-show" });
    const box = el("input", { type: "checkbox", id: row[0] });
    box.checked = !!review[row[2]];
    box.addEventListener("change", () => { review[row[2]] = box.checked; renderReview(); });
    lab.appendChild(box);
    lab.appendChild(document.createTextNode(" " + row[1]));
    card.appendChild(lab);
  });

  const loadBtn = el("button", { type: "button", className: "tap", text: "Show review" });
  loadBtn.addEventListener("click", async () => {
    await loadReview();
    renderReview();
  });
  card.appendChild(loadBtn);
  const status = el("p", { className: "hint", id: "inactive-review-status" });
  if (review.error) status.textContent = review.error;
  else if (!review.loaded) status.textContent = "Show the review to load activity.";
  card.appendChild(status);
  root.appendChild(card);
  if (review.error || !review.loaded) return;

  const shown = shownReviewRows();
  const tools = el("div", { className: "card" });
  const selectBtn = el("button", { type: "button", className: "secondary tap", text: "Select all shown" });
  selectBtn.addEventListener("click", () => {
    shown.forEach(row => review.ticks.add(row.id));
    renderReview();
  });
  tools.appendChild(selectBtn);
  const action = el("button", { type: "button", className: "tap", id: "inactive-review-action" });
  const ticked = [...review.ticks];
  action.textContent = review.state === "inactive" ? ("Reactivate (" + ticked.length + ")") : ("Mark inactive (" + ticked.length + ")");
  action.addEventListener("click", () => runReviewAction(shown));
  tools.appendChild(action);
  appendBinBulkButtons(tools, "inactive-review", () => [...review.ticks], changed => {
    removeChangedTicks(review.ticks, changed);
    renderReview();
  });
  const undoHost = el("div", { id: "inactive-review-undo" });
  tools.appendChild(undoHost);
  root.appendChild(tools);
  if (review.undo) {
    undoBar(undoHost, review.undo.message, async () => {
      const ids = undoIds(review.undo.ids, shop().inventory || [], review.undo.leftInactive);
      if (review.undo.leftInactive) await setPartsActive(ids);
      else await setPartsInactive(ids, { review: true });
      review.undo = null;
      await loadReview();
      renderReview();
    });
  }

  shown.forEach(row => {
    const item = row.item;
    const cardRow = el("div", { className: "card inactive-review-row" });
    const lab = el("label", { className: "inactive-show" });
    const box = el("input", { type: "checkbox", className: "inactive-review-tick" });
    box.checked = review.ticks.has(row.id);
    box.addEventListener("change", () => {
      if (box.checked) review.ticks.add(row.id);
      else review.ticks.delete(row.id);
      const btn = document.getElementById("inactive-review-action");
      if (btn) btn.textContent = (review.state === "inactive" ? "Reactivate (" : "Mark inactive (") + review.ticks.size + ")";
    });
    lab.appendChild(box);
    lab.appendChild(document.createTextNode(" " + (item.name || "")));
    cardRow.appendChild(lab);
    if (row.inactive) cardRow.appendChild(el("span", { className: "badge inactive", text: "Inactive" }));
    cardRow.appendChild(el("div", { className: "item-meta", text: item.part_number || "" }));
    cardRow.appendChild(el("div", { className: "item-meta", text: row.place }));
    const used = Number(item.qty_used) || 0;
    cardRow.appendChild(el("div", { text: "On hand: " + (item.qty || 0) + (used ? " · used " + used : "") }));
    const stockLine = row.counted && row.stockAt
      ? "Last stock change " + shortDay(row.stockAt)
      : "Not counted since " + shortDay(review.countStart);
    cardRow.appendChild(el("div", { className: "hint", text: stockLine }));
    cardRow.appendChild(el("div", { className: "hint", text: countLine("Quotes", row.quotes) }));
    cardRow.appendChild(el("div", { className: "hint", text: countLine("Approved invoices", row.invoices) }));
    cardRow.appendChild(el("div", { className: "hint", text: countLine("POs", row.pos) }));
    const openBits = [];
    if (row.openDraft) openBits.push("on open draft");
    if (row.openQuote) openBits.push("on open quote");
    if (row.openPo) openBits.push("on open PO");
    if (openBits.length) cardRow.appendChild(el("div", { className: "hint", text: openBits.join(", ") }));
    cardRow.appendChild(el("div", { className: "hint", text: row.inactive ? inactiveSinceText(item) : "Active" }));
    cardRow.appendChild(el("div", { className: "hint", text: row.tags.join(" · ") }));
    root.appendChild(cardRow);
  });
}

async function runReviewAction(shown) {
  const ids = [...review.ticks];
  if (!ids.length) { shop().showStatus("Tick at least one part", "error"); return; }
  const shownIds = new Set(shown.map(row => row.id));
  const hidden = ids.filter(id => !shownIds.has(id));
  const byId = new Map((shop().inventory || []).map(item => [String(item.id), item]));
  const picked = ids.map(id => byId.get(String(id))).filter(Boolean);
  const risky = review.rows.filter(row => ids.includes(row.id) && (row.openQuote || row.openDraft || row.openPo || row.onHand > 0));
  const turnOn = review.state === "inactive";
  let msg = turnOn
    ? ("Turn " + ids.length + " parts back on?")
    : ("Mark " + ids.length + " parts inactive? They'll be hidden from lists and pickers. Nothing is deleted, and you can turn them back on.");
  if (!turnOn && risky.length) {
    msg += " " + risky.length + " are on open quotes or have stock: " + risky.map(row => row.item.name).join(", ") + ".";
  }
  if (hidden.length) msg += " " + hidden.length + " ticked parts are not shown.";
  if (!confirm(msg)) return;
  const changed = turnOn ? await setPartsActive(ids) : await setPartsInactive(ids, { review: true });
  review.undo = {
    ids: changed.slice(),
    leftInactive: !turnOn,
    message: changed.length + (turnOn ? " parts back on." : " parts marked inactive.")
  };
  changed.forEach(id => review.ticks.delete(String(id)));
  await loadReview();
  renderReview();
}

function listRows() {
  const q = listState.query.trim().toLowerCase();
  let rows = (shop().inventory || []).filter(isPartInactive);
  if (q) {
    rows = rows.filter(item => {
      const vendor = String(item.vendor_part_number || "").toLowerCase();
      return String(item.part_number || "").toLowerCase().includes(q)
        || String(item.name || "").toLowerCase().includes(q)
        || (vendor && vendor.includes(q));
    });
  }
  rows.sort((a, b) => {
    if (listState.sort === "az") return String(a.name || "").localeCompare(String(b.name || ""));
    return String(b.inactive_at || "").localeCompare(String(a.inactive_at || ""));
  });
  return rows;
}

function renderInactiveList() {
  const root = document.getElementById("inactive-parts-root");
  if (!root) return;
  const keep = listState.query;
  root.replaceChildren();
  if (!inactiveFeaturesOn()) {
    root.appendChild(hintNode());
    return;
  }
  const card = el("div", { className: "card" });
  card.appendChild(el("h2", { text: "Inactive parts" }));
  const search = el("input", {
    id: "inactive-parts-search",
    type: "text",
    name: "inactive-parts-lookup",
    autocomplete: "off",
    autocorrect: "off",
    autocapitalize: "off",
    spellcheck: "false",
    enterkeyhint: "search"
  });
  search.placeholder = "Part #, name, or vendor part #";
  search.value = keep;
  search.addEventListener("input", () => {
    listState.query = search.value;
    renderInactiveList();
    const again = document.getElementById("inactive-parts-search");
    if (again) {
      again.focus();
      again.setSelectionRange(again.value.length, again.value.length);
    }
  });
  card.appendChild(search);
  const sort = el("button", { type: "button", className: "secondary tap", text: listState.sort === "az" ? "Newest off first" : "A–Z" });
  sort.addEventListener("click", () => {
    listState.sort = listState.sort === "az" ? "newest" : "az";
    renderInactiveList();
  });
  card.appendChild(sort);
  const bulk = el("button", { type: "button", className: "tap", id: "inactive-bulk-on", text: "Turn on (" + listState.ticks.size + ")" });
  bulk.addEventListener("click", bulkTurnOn);
  card.appendChild(bulk);
  appendBinBulkButtons(card, "inactive-list", () => [...listState.ticks], changed => {
    removeChangedTicks(listState.ticks, changed);
    renderInactiveList();
  });
  const undoHost = el("div", { id: "inactive-list-undo" });
  card.appendChild(undoHost);
  root.appendChild(card);
  if (listState.undo) {
    undoBar(undoHost, listState.undo.message, async () => {
      const ids = undoIds(listState.undo.ids, shop().inventory || [], false);
      await setPartsInactive(ids, { review: false });
      listState.undo = null;
      renderInactiveList();
    });
  }
  const rows = listRows();
  if (!rows.length) {
    root.appendChild(el("p", { className: "hint", text: "No inactive parts." }));
    return;
  }
  rows.forEach(item => {
    const row = el("div", { className: "card inactive-part-row" });
    const lab = el("label", { className: "inactive-show" });
    const box = el("input", { type: "checkbox" });
    box.checked = listState.ticks.has(String(item.id));
    box.addEventListener("change", () => {
      if (box.checked) listState.ticks.add(String(item.id));
      else listState.ticks.delete(String(item.id));
      const btn = document.getElementById("inactive-bulk-on");
      if (btn) btn.textContent = "Turn on (" + listState.ticks.size + ")";
    });
    lab.appendChild(box);
    lab.appendChild(document.createTextNode(" " + (item.name || "")));
    row.appendChild(lab);
    row.appendChild(el("span", { className: "badge inactive", text: "Inactive" }));
    row.appendChild(el("div", { className: "item-meta", text: item.part_number || "" }));
    if (shop().hasVendorPartColumn && item.vendor_part_number) row.appendChild(el("div", { className: "item-meta", text: item.vendor_part_number }));
    const used = Number(item.qty_used) || 0;
    row.appendChild(el("div", { text: "On hand: " + (item.qty || 0) + (used ? " · used " + used : "") }));
    row.appendChild(el("div", { className: "item-meta", text: placeText(item.area, item.location) }));
    row.appendChild(el("div", { className: "hint", text: offSinceText(item) }));
    const on = el("button", { type: "button", className: "tap", text: "Turn on" });
    on.addEventListener("click", async () => {
      const changed = await setPartsActive([item.id]);
      if (!changed.length) return;
      listState.ticks.delete(String(item.id));
      listState.undo = { ids: changed.slice(), message: (item.name || "Part") + " is back on." };
      renderInactiveList();
    });
    row.appendChild(on);
    root.appendChild(row);
  });
}

async function bulkTurnOn() {
  const ids = [...listState.ticks];
  if (!ids.length) { shop().showStatus("Tick at least one part", "error"); return; }
  if (!confirm("Turn " + ids.length + " parts back on?")) return;
  const changed = await setPartsActive(ids);
  listState.undo = { ids: changed.slice(), message: changed.length + " parts back on." };
  changed.forEach(id => listState.ticks.delete(String(id)));
  renderInactiveList();
}

export function refreshInactiveUi() {
  syncStaticControls();
  ensurePickers();
  if (window.currentPanelName && window.currentPanelName() === "reports") {
    const section = document.querySelector('[data-report="inactive-review"]');
    if (section && !section.hidden) {
      if (review.loaded) rebuildReviewRows();
      renderReview();
    }
  }
  if (typeof window.syncReportPicker === "function") window.syncReportPicker();
  if (window.currentPanelName && window.currentPanelName() === "inactive") renderInactiveList();
}

export function installInactive() {
  window.isPartInactive = isPartInactive;
  window.inactiveFeaturesOn = inactiveFeaturesOn;
  window.showInactiveOn = showInactiveOn;
  window.setShowInactive = setShowInactive;
  window.visibleParts = visibleParts;
  window.shelfCountText = shelfCountText;
  window.printableLabelIds = printableLabelIds;
  window.missingInactiveColumn = missingInactiveColumn;
  window.reactivatePart = reactivatePart;
  window.setPartsInactive = setPartsInactive;
  window.setPartsActive = setPartsActive;
  window.renderInactiveReview = renderReview;
  window.openInactiveReview = openInactiveReview;
  window.resetInactiveReview = resetInactiveReview;
  window.renderInactiveParts = renderInactiveList;
  window.refreshInactiveUi = refreshInactiveUi;
  window.inactiveSinceText = inactiveSinceText;
  window.toggleEditActive = toggleEditActive;
  window.paintEditActive = paintEditActive;

  syncStaticControls();
}
