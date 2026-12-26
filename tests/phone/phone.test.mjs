import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { webkit } from "playwright";

const root = join(fileURLToPath(new URL("../..", import.meta.url)));
const dist = join(root, "dist");
const MIME = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".webmanifest": "application/manifest+json", ".svg": "image/svg+xml", ".jpg": "image/jpeg" };

const Q1 = "11111111-1111-4111-8111-111111111111";
const Q2 = "22222222-2222-4222-8222-222222222222";
const I1 = "33333333-3333-4333-8333-333333333333";
const I2 = "44444444-4444-4444-8444-444444444444";
const I3 = "55555555-5555-4555-8555-555555555555";
const P1 = "66666666-6666-4666-8666-666666666666";
const USER = "88888888-8888-4888-8888-888888888888";
const LONG = "ZZ" + "A".repeat(60);

function serve() {
  return new Promise(resolve => {
    const server = createServer((req, res) => {
      const url = new URL(req.url, "http://127.0.0.1");
      let path = decodeURIComponent(url.pathname);
      if (path === "/") path = "/index.html";
      const file = normalize(join(dist, path));
      if (!file.startsWith(dist)) { res.writeHead(403); res.end(); return; }
      try {
        const body = readFileSync(file);
        res.writeHead(200, { "content-type": MIME[extname(file)] || "application/octet-stream" });
        res.end(body);
      } catch (e) {
        res.writeHead(404); res.end("missing");
      }
    });
    server.listen(0, "127.0.0.1", () => resolve(server));
  });
}

const failures = [];
function check(cond, msg) { if (!cond) failures.push(msg); }

async function boot(context, path, zoom, withVendor, withArea, withInactive) {
  const page = await context.newPage();
  const aborted = [];
  await page.addInitScript(init => {
    try { localStorage.setItem("inmar_shift_expires_at", String(Date.now() + 12 * 60 * 60 * 1000)); } catch (e) {}
    try { localStorage.setItem("parts-text-size", init.zoom); } catch (e) {}
    const png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    window.QRCode = { toDataURL: () => Promise.resolve(png), toCanvas: () => Promise.resolve() };
    window.Html5Qrcode = function () { this.start = () => Promise.resolve(); this.stop = () => Promise.resolve(); };
    window.open = function () { throw new Error("window.open blocked"); };
    const DB = init.db;
    window.__phoneDb = DB;
    function rowsOf(state) {
      let rows = (DB[state.table] || []).map(row => Object.assign({}, row));
      for (const f of state.filters) {
        if (f.op === "eq") rows = rows.filter(r => String(r[f.c]) === String(f.v));
        else if (f.op === "neq") rows = rows.filter(r => String(r[f.c]) !== String(f.v));
        else if (f.op === "in") rows = rows.filter(r => f.v.map(String).includes(String(r[f.c])));
        else if (f.op === "is") rows = rows.filter(r => f.v == null ? r[f.c] == null : r[f.c] === f.v);
        else if (f.op === "not" && f.cmp === "is" && f.v == null) rows = rows.filter(r => r[f.c] != null);
        else if (f.op === "ilike") {
          const needle = String(f.v || "").replace(/%/g, "").toLowerCase();
          rows = rows.filter(r => String(r[f.c] == null ? "" : r[f.c]).toLowerCase().includes(needle));
        }
      }
      if (state.rangeFrom != null) rows = rows.slice(state.rangeFrom, state.rangeTo + 1);
      if (state.limit) rows = rows.slice(0, state.limit);
      return rows;
    }
    function query(table) {
      const state = { table, filters: [], limit: 0, single: false };
      const api = {
        select() { state.op = state.op || "select"; return api; },
        insert(payload) { state.op = "insert"; state.payload = payload; return api; },
        update(payload) { state.op = "update"; state.payload = payload; return api; },
        delete() { state.op = "delete"; return api; },
        upsert() { return api; },
        eq(c, v) { state.filters.push({ op: "eq", c, v }); return api; },
        neq(c, v) { state.filters.push({ op: "neq", c, v }); return api; },
        in(c, v) { state.filters.push({ op: "in", c, v }); return api; },
        is(c, v) { state.filters.push({ op: "is", c, v }); return api; },
        not(c, cmp, v) { state.filters.push({ op: "not", c, cmp, v }); return api; },
        ilike(c, v) { state.filters.push({ op: "ilike", c, v }); return api; },
        gte() { return api; }, lte() { return api; }, lt() { return api; }, gt() { return api; },
        order() { return api; },
        range(from, to) { state.rangeFrom = from; state.rangeTo = to; return api; },
        limit(n) { state.limit = n; return api; },
        maybeSingle() { state.single = true; return api; },
        then(ok, bad) {
          try {
            const tableRows = DB[state.table] || (DB[state.table] = []);
            if (state.op === "update" || state.op === "insert") {
              const payload = state.payload || {};
              window.__writes = window.__writes || [];
              window.__writes.push({ table: state.table, op: state.op, payload: Object.assign({}, payload) });
              if (state.table === "inventory" && Object.prototype.hasOwnProperty.call(payload, "vendor_part_number")) {
                const missing = !(DB.inventory || []).some(row => Object.prototype.hasOwnProperty.call(row, "vendor_part_number"));
                if (missing) { ok({ data: null, error: { code: "PGRST204", message: "Could not find the 'vendor_part_number' column" } }); return; }
              }
              if (state.table === "inventory" && (Object.prototype.hasOwnProperty.call(payload, "is_active") || Object.prototype.hasOwnProperty.call(payload, "inactive_at") || Object.prototype.hasOwnProperty.call(payload, "inactive_by"))) {
                const missing = !(DB.inventory || []).some(row => Object.prototype.hasOwnProperty.call(row, "is_active"));
                if (missing) { ok({ data: null, error: { code: "PGRST204", message: "Could not find the 'is_active' column" } }); return; }
              }
            }
            if (state.op === "update") {
              const rows = rowsOf(state);
              rows.forEach(row => {
                const live = tableRows.find(r => r.id === row.id);
                if (live) Object.assign(live, state.payload || {});
              });
              ok({ data: state.single ? (rows[0] || null) : rows, error: null });
              return;
            }
            if (state.op === "insert") {
              const added = Object.assign({ id: "ins-" + (tableRows.length + 1) }, state.payload || {});
              tableRows.push(added);
              ok({ data: state.single ? added : [added], error: null });
              return;
            }
            const rows = rowsOf(state);
            ok({ data: state.single ? (rows[0] || null) : rows, error: null });
          } catch (e) { if (bad) bad(e); }
        }
      };
      return api;
    }
    const client = {
      auth: {
        getSession: async () => ({ data: { session: { user: { id: init.user } } } }),
        signOut: async () => ({}),
        setSession: async () => ({ data: { session: { user: { id: init.user } } }, error: null })
      },
      from: query,
      rpc: async (name, args) => {
        if (name === "shop_save_po") {
          if (window.__saveDelay) await new Promise(r => setTimeout(r, window.__saveDelay));
          return { data: { number: "P-L00001", company: args && args.p_company, status: "open" }, error: null };
        }
        if (name === "shop_customer_suggest") return { data: DB.customers || [], error: null };
        if (name === "shop_find_docs_by_part") return { data: [], error: null };
        if (name === "shop_set_po_status") return { data: { ok: true }, error: null };
        if (name === "shop_commit_qty") {
          if (window.__failCommit) return { data: null, error: { message: "commit failed" } };
          const row = (DB.inventory || []).find(r => r.id === args.p_inventory_id);
          if (row && args.p_action === "set" && (args.p_condition || "new") === "new") {
            row.qty = args.p_qty;
            row.updated_at = new Date().toISOString();
            row.updated_by = "ZZ Test Staff";
          }
          window.__commits = window.__commits || [];
          window.__commits.push(args);
          return { data: { ok: true }, error: null };
        }
        return { data: null, error: null };
      },
      channel() { return { on() { return this; }, subscribe() { return this; } }; },
      functions: { invoke: async () => ({ data: {}, error: null }) }
    };
    window.supabase = { createClient: () => client };
  }, { zoom, user: USER, db: seed(withVendor, withArea, withInactive) });
  await page.route("**/*", route => {
    const url = route.request().url();
    if (url.startsWith("http://127.0.0.1") || url.startsWith("http://localhost")) return route.continue();
    if (/cdn\.jsdelivr\.net|unpkg\.com/.test(url)) {
      return route.fulfill({ status: 200, contentType: "text/javascript", body: "/* local stub */" });
    }
    aborted.push(url);
    return route.abort();
  });
  const errors = [];
  page.on("pageerror", err => errors.push(String(err)));
  await page.goto(path, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(400);
  return { page, aborted, errors };
}

function seed(withVendor, withArea, withInactive) {
  const parts = [];
  for (let i = 0; i < 10; i++) {
    parts.push({
      id: "77777777-7777-4777-8777-77777777777" + i,
      name: i === 0 ? LONG : "ZZ widget " + i + " with a long description for the card",
      part_number: "ZZ-PART-" + i,
      barcode: "ZZBC" + i,
      category: "ZZ",
      source: "ZZ",
      qty: 4,
      qty_used: 0,
      sell_price: 12.5,
      buy_price: 6,
      location: "ZZ bin",
      notes: "",
      open_order: false,
      reorder_level: 0,
      exclude_from_valuation: false,
      list_price: 10,
      updated_at: i === 0 ? "2026-12-19T21:10:00Z" : "2026-12-22T13:42:00Z",
      updated_by: "ZZ Test Staff"
    });
  }
  parts.push({
    id: "77777777-7777-4777-8777-777777777780",
    name: "ZZ Wynn blade with a long shelf name",
    part_number: "ZZ-WYNN-1",
    barcode: "ZZBCW1",
    category: "ZZ",
    source: "Wynn",
    qty: 2,
    qty_used: 0,
    sell_price: 30,
    buy_price: 6,
    location: "ZZ-A1",
    notes: "",
    open_order: false,
    reorder_level: 0,
    exclude_from_valuation: false,
    list_price: 10,
    sell_factor: 2.585,
    updated_at: "2026-12-19T21:10:00Z",
    updated_by: "ZZ Test Staff"
  });
  parts.push({
    id: "77777777-7777-4777-8777-777777777781",
    name: "ZZ dollar part",
    part_number: "ZZ-USD-1",
    barcode: "ZZBCU1",
    category: "ZZ",
    source: "ZZ",
    qty: 1,
    qty_used: 0,
    sell_price: 15,
    buy_price: 6,
    location: "ZZ-A1",
    notes: "",
    open_order: false,
    reorder_level: 0,
    exclude_from_valuation: false,
    list_price: 10
  });
  if (withVendor) parts.forEach(part => { part.vendor_part_number = part.part_number === "ZZ-WYNN-1" ? "ZZ-V-100" : ""; });
  if (withArea) {
    parts.forEach(part => { part.area = null; });
    parts[0].area = "Mezzanine";
    parts[0].location = "ZZ-A1";
    parts[0].name = "ZZ Blade 10in";
    parts[1].area = "Parts Room";
    parts[1].location = "ZZ-A1";
    parts[2].area = "Mezzanine";
    parts[2].location = "";
    parts[3].area = "Mezzanine";
    parts[3].location = "ZZ-B2";
  }
  if (withInactive) {
    parts.forEach(part => { part.is_active = true; part.inactive_at = null; part.inactive_by = null; });
    if (withArea) {
      parts[4].area = "Parts Room";
      parts[4].location = "ZZ-A1";
    }
    parts[1].is_active = false;
    parts[1].inactive_at = "2026-12-23T12:00:00Z";
    parts[1].inactive_by = "ZZ Test Staff";
    parts[1].location = "ZZ-A1";
    parts[1].area = withArea ? "Parts Room" : parts[1].area;
    parts[2].is_active = false;
    parts[2].inactive_at = "2026-12-22T12:00:00Z";
    parts[2].inactive_by = "ZZ Test Staff";
    parts[2].location = "";
    parts[2].area = withArea ? "Mezzanine" : parts[2].area;
    parts[2].name = "ZZ Motor 24V";
    parts[2].part_number = "ZZ-MOTOR";
  }
  const line = (n) => ({ line_no: n, part_number: "ZZ-PART-" + n, name: "ZZ line " + n + " " + LONG, qty: 2, unit_price: 12.5, inventory_id: parts[0].id, vendor_part_number: "" });
  const lines = [0, 1, 2].map(line);
  return {
    inventory: parts,
    profiles: [{ id: USER, full_name: "ZZ Test Staff" }],
    customers: [{ id: "99999999-9999-4999-8999-999999999999", name: "ZZ Customer", qb_status: "new_not_in_qb" }],
    quotes: [
      { id: Q1, number: "Q-L00042", status: "sent", customer_name: "ZZ Customer", quote_date: "2026-12-01", created_at: "2026-12-01T12:00:00Z", company: "S" },
      { id: Q2, number: "Q-L00099", status: "accepted", customer_name: "ZZ Other", quote_date: "2026-12-02", created_at: "2026-12-02T12:00:00Z", company: "S" }
    ],
    quote_lines: lines.map(l => Object.assign({ quote_id: Q1 }, l)),
    invoices: [
      { id: I1, number: "I-L00042", status: "approved", customer_name: "ZZ Customer", quote_id: Q1, invoice_date: "2026-12-03", created_at: "2026-12-03T12:00:00Z", total: 25, company: "S" },
      { id: I2, number: "I-L00077", status: "approved", customer_name: "ZZ Loose", quote_id: null, invoice_date: "2026-12-04", created_at: "2026-12-04T12:00:00Z", total: 10, company: "S" },
      { id: I3, number: "I-L00099", status: "approved", customer_name: "ZZ Other", quote_id: Q2, invoice_date: "2026-12-05", created_at: "2026-12-05T12:00:00Z", total: 10, company: "S" }
    ],
    invoice_lines: lines.map(l => Object.assign({ invoice_id: I1 }, l)),
    purchase_orders: [{ id: P1, number: "P-L00042", status: "open", recipient: "ZZ Recipient", customer_po: "ZZ-PO", po_date: "2026-12-06", company: "S", quote_id: Q1, invoice_id: I1, ship_to: "ZZ ship", invoice_to: "ZZ invoice", notes: "ZZ-NOTE-MARKER" }],
    purchase_order_lines: lines.map(l => Object.assign({ purchase_order_id: P1 }, l)),
    app_settings: [],
    inventory_adjustments: [{ id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", created_at: "2026-12-01T12:00:00Z", changed_by: "ZZ Test Staff", action: "set_qty", name: "ZZ widget", part_number: "ZZ-PART-0", qty_before: 1, qty_after: 2, details: "ZZ adjust" }]
  };
}

async function ready(page) {
  await page.waitForFunction(() => document.body && !document.body.classList.contains("auth-locked") && document.querySelectorAll("#inventory-body tr").length >= 10, null, { timeout: 15000 });
}

async function overflowReport(page) {
  return page.evaluate(() => {
    const vw = document.documentElement.clientWidth;
    const bad = [];
    if (document.documentElement.scrollWidth > vw + 1) bad.push("page " + document.documentElement.scrollWidth + ">" + vw);
    const sheet = document.querySelector(".print-sheet-scroll");
    const nodes = document.body.querySelectorAll("*");
    for (const el of nodes) {
      if (sheet && sheet.contains(el)) continue;
      const s = getComputedStyle(el);
      if (s.visibility === "hidden" || s.display === "none") continue;
      const r = el.getBoundingClientRect();
      if (r.width < 1 || r.height < 1) continue;
      if (r.right > vw + 1.5) bad.push((el.id || el.className || el.tagName) + " right " + Math.round(r.right));
    }
    return bad.slice(0, 8);
  });
}

function newTapProblems(taps) {
  const old = /adj-user-filter|adj-action-filter|pw-who|costing-method|quote-status|quote-fob-select|quote-terms-select|shelf-area/;
  return (taps || []).filter(item => !old.test(item));
}

async function tapAndFont(page) {
  return page.evaluate(() => {
    const bad = [];
    const seen = new Set();
    function vis(el) {
      const s = getComputedStyle(el);
      if (s.visibility === "hidden" || s.display === "none") return false;
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0;
    }
    document.querySelectorAll("button, a, select, input").forEach(el => {
      if (!vis(el)) return;
      const type = (el.getAttribute("type") || "").toLowerCase();
      if (type === "checkbox" || type === "radio") return;
      const r = el.getBoundingClientRect();
      const s = getComputedStyle(el);
      if (el.matches("input, select, textarea")) {
        const fs = parseFloat(s.fontSize);
        if (fs < 16) bad.push("input font " + fs + " " + (el.id || el.name));
      }
      if (r.width < 43.5 || r.height < 43.5) bad.push("tap " + Math.round(r.width) + "x" + Math.round(r.height) + " " + (el.id || el.getAttribute("aria-label") || el.textContent || "").trim().slice(0, 40));
    });
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) {
      const text = node.textContent.replace(/\s+/g, " ").trim();
      if (!text) continue;
      const parent = node.parentElement;
      if (!parent || !vis(parent)) continue;
      if (parent.closest("#print-sheet")) continue;
      const fs = parseFloat(getComputedStyle(parent).fontSize);
      if (fs < 11.9 && !seen.has(parent.className + fs)) {
        seen.add(parent.className + fs);
        bad.push("text " + fs.toFixed(1) + " " + text.slice(0, 40));
      }
    }
    return bad.slice(0, 12);
  });
}

const PANELS = ["dashboard", "inventory", "add", "scan", "reports", "labels", "data", "customers", "quote", "po", "find", "shelves"];

async function show(page, name) {
  await page.evaluate(n => { if (window.showPanel) window.showPanel(n); }, name);
  await page.waitForTimeout(50);
}

async function saveShelfCardField(page, partNumber, field, value) {
  await page.evaluate(({ partNumber, field, value }) => {
    const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === partNumber);
    if (!card) return;
    const input = card.querySelector("[data-f=" + field + "]");
    if (!input) return;
    input.value = value;
    input.dispatchEvent(new Event("input", { bubbles: true }));
    const save = [...card.querySelectorAll("button")].find(btn => btn.textContent === "Save");
    if (save) save.click();
  }, { partNumber, field, value });
  await page.waitForTimeout(400);
  return page.evaluate(partNumber => {
    const item = (window.InmarShop.inventory || []).find(i => i.part_number === partNumber) || {};
    const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === partNumber);
    const unsaved = card && card.querySelector(".shelf-unsaved");
    const text = document.body.innerText || "";
    return {
      saved: text.includes("Saved"),
      conflict: text.includes("This part was changed on another phone. Reopen it."),
      stockConflict: text.includes("Stock changed since you opened this part. Reopen it."),
      notes: item.notes || "",
      sell: item.sell_price,
      qty: item.qty,
      area: item.area || "",
      unsaved: !!(unsaved && !unsaved.hidden),
      dirty: !!(window.shelfScreenDirty && window.shelfScreenDirty()),
      mark: ((card && card.querySelector(".shelf-updated-mark")) || {}).textContent || "",
      savedWhen: ((card && card.querySelector(".shelf-saved-when")) || {}).textContent || ""
    };
  }, partNumber);
}

async function main() {
  const server = await serve();
  const port = server.address().port;
  const origin = "http://127.0.0.1:" + port;
  const browser = await webkit.launch();
  const context = await browser.newContext({ viewport: { width: 390, height: 844 } });
  try {
    const widths = process.env.PHONE_FAST ? [] : [320, 375, 390, 430];
    for (const width of widths) {
      for (const zoom of ["100", "115"]) {
        await context.setViewportSize ? null : null;
        const { page, aborted, errors } = await boot(context, origin + "/index.html", zoom);
        await page.setViewportSize({ width, height: width < 400 ? 700 : 900 });
        await ready(page);
        check(aborted.length === 0, "aborted " + width + " " + aborted.join(","));
        check(errors.length === 0, "pageerror " + errors.join(" | "));
        for (const panel of PANELS) {
          await show(page, panel);
          if (panel === "add") {
            await page.evaluate(() => {
              const box = document.getElementById("item-open-order");
              if (box) { box.checked = true; if (window.toggleOrderFields) window.toggleOrderFields(); }
            });
          }
          if (panel === "po") {
            await page.evaluate(() => {
              document.querySelectorAll("#inventory-body tr").forEach((_, i) => {});
              const ids = [...document.querySelectorAll("#inventory-body button.quote-btn")].map(b => (b.getAttribute("onclick") || "").match(/'([^']+)'/)?.[1]).filter(Boolean);
              ids.slice(0, 10).forEach(id => {
                const item = (window.InmarShop && InmarShop.inventory || []).find(x => x.id === id);
                if (!item || typeof addPartToPoLines !== "function") return;
              });
            });
            await page.evaluate(async () => {
              const shop = window.InmarShop;
              const parts = (shop.inventory || []).slice(0, 10);
              const input = document.getElementById("po-search");
              for (const part of parts) {
                input.value = part.part_number;
                input.dispatchEvent(new Event("input", { bubbles: true }));
                const btn = document.querySelector("#po-matches [data-add='0']");
                if (btn) btn.click();
              }
            });
          }
          if (panel === "quote") {
            await page.evaluate(() => {
              const ids = (window.InmarShop.inventory || []).slice(0, 10).map(i => i.id);
              ids.forEach(id => { if (window.addToQuote) window.addToQuote(id); });
            });
          }
          if (panel === "find") {
            await page.evaluate(() => window.openFindKind && window.openFindKind("quote"));
            await page.fill("#find-q", "ZZ");
            await page.click("#find-go");
            await page.waitForTimeout(200);
          }
          if (panel === "data") {
            const stamp = await page.evaluate(() => (document.getElementById("app-version") || {}).textContent || "");
            check(/^Version [0-9a-f]{7} · [A-Z][a-z]{2} \d{1,2}, \d{4} \d{1,2}:\d{2} [AP]M CT$/.test(stamp), width + " @" + zoom + " more version " + stamp);
          }
          if (panel === "shelves") {
            const listOver = await overflowReport(page);
            check(listOver.length === 0, width + " @" + zoom + " shelves list overflow " + listOver.join("; "));
            const stacked = await page.evaluate(() => {
              const rows = [...document.querySelectorAll(".shelf-row")];
              return rows.length > 0 && rows.every(row => row.getBoundingClientRect().width > 200);
            });
            check(stacked, width + " @" + zoom + " shelves list stacked");
            await page.locator(".shelf-row").first().click();
            await page.waitForTimeout(80);
            const cards = await page.evaluate(() => document.querySelectorAll(".shelf-card").length);
            check(cards > 0, width + " @" + zoom + " shelf detail cards " + cards);
            const names = await page.evaluate(() => [...document.querySelectorAll(".shelf-card input[data-f=name]")].every(input => getComputedStyle(input).fontSize.replace("px", "") >= 16));
            check(names, width + " @" + zoom + " shelf name font");
          }
          const over = await overflowReport(page);
          check(over.length === 0, width + " @" + zoom + " " + panel + " overflow " + over.join("; "));
          const taps = await tapAndFont(page);
          check(taps.length === 0, width + " @" + zoom + " " + panel + " " + taps.join("; "));
        }
        const tabs = await page.evaluate(() => {
          const rows = [...document.querySelectorAll(".tab-row")];
          const fonts = rows.map(row => [...row.querySelectorAll(".tab")].map(t => getComputedStyle(t).fontSize));
          const clipped = [...document.querySelectorAll(".tab")].filter(t => t.scrollWidth > t.clientWidth + 1).map(t => t.textContent);
          return { fonts, clipped };
        });
        check(tabs.clipped.length === 0, "tabs clipped " + width + " " + tabs.clipped.join(","));
        check(tabs.fonts.length === 2 && tabs.fonts[0][0] === tabs.fonts[1][0], "tab font " + JSON.stringify(tabs.fonts));
        await page.close();
      }
    }
    console.log("layout failures", failures.length);
    failures.slice(0, 40).forEach(f => console.log("FAIL", f));

    const { page, aborted } = await boot(context, origin + "/index.html", "100");
    await page.setViewportSize({ width: 390, height: 844 });
    await ready(page);
    check(aborted.length === 0, "aborted main " + aborted.join(","));

    const dateSelectors = ["#find-from", "#find-to", "#item-date-ordered", "#item-est-delivery", "#adj-from", "#adj-to", "#quote-date", "#quote-valid", "#inv-due", "#po-date"];
    console.log("date selectors", dateSelectors.concat(["#search-from", "#search-to"]).join(", "));
    async function dateOk(sel, above) {
      return page.evaluate(({ sel, above }) => {
        const el = document.querySelector(sel);
        const ref = document.querySelector(above);
        if (!el || !ref) return sel + " missing";
        const es = getComputedStyle(el);
        const er = el.getBoundingClientRect();
        const rr = ref.getBoundingClientRect();
        const app = es.appearance || es.webkitAppearance;
        if (app !== "none") return sel + " appearance " + app;
        if (Math.abs(er.width - rr.width) > 1) return sel + " width " + er.width + " vs " + rr.width;
        if (er.right > document.documentElement.clientWidth + 1) return sel + " past edge";
        if (er.height < 44) return sel + " height " + er.height;
        if (parseFloat(es.borderTopWidth) < 1) return sel + " border";
        if (es.textAlign !== "left" && es.textAlign !== "start") return sel + " align " + es.textAlign;
        return "";
      }, { sel, above });
    }
    await show(page, "find");
    for (const sel of ["#find-from", "#find-to"]) check(!(await dateOk(sel, "#find-q")), await dateOk(sel, "#find-q"));
    await show(page, "add");
    await page.evaluate(() => { const b = document.getElementById("item-open-order"); b.checked = true; toggleOrderFields(); });
    for (const sel of ["#item-date-ordered", "#item-est-delivery"]) check(!(await dateOk(sel, "#item-location")), await dateOk(sel, "#item-location"));
    await show(page, "reports");
    await page.selectOption("#report-picker", "adjustments");
    await page.waitForTimeout(50);
    for (const sel of ["#adj-from", "#adj-to"]) check(!(await dateOk(sel, "#adj-user-filter")), await dateOk(sel, "#adj-user-filter"));
    await show(page, "quote");
    for (const sel of ["#quote-date", "#quote-valid"]) check(!(await dateOk(sel, "#quote-number")), await dateOk(sel, "#quote-number"));
    await page.evaluate(() => {
      const box = document.getElementById("invoice-box");
      if (box) box.style.display = "block";
    });
    check(!(await dateOk("#inv-due", "#inv-po")), await dateOk("#inv-due", "#inv-po"));
    await show(page, "po");
    check(!(await dateOk("#po-date", "#po-number")), await dateOk("#po-date", "#po-number"));

    const arch = await boot(context, origin + "/archive.html", "100");
    await arch.page.setViewportSize({ width: 390, height: 844 });
    await arch.page.waitForTimeout(500);
    check(arch.aborted.length === 0, "archive aborted " + arch.aborted.join(","));
    for (const sel of ["#search-from", "#search-to"]) {
      const msg = await arch.page.evaluate(sel => {
        const el = document.querySelector(sel);
        const ref = document.querySelector("#search-q");
        if (!el || !ref) return "missing";
        const es = getComputedStyle(el);
        const app = es.appearance || es.webkitAppearance;
        if (app !== "none") return "appearance " + app;
        if (Math.abs(el.getBoundingClientRect().width - ref.getBoundingClientRect().width) > 1) return "width";
        return "";
      }, sel);
      check(!msg, "archive " + sel + " " + msg);
    }
    await arch.page.close();

    await show(page, "find");
    await page.evaluate(() => window.openFindKind("po"));
    check(await page.locator("#find-q-label").innerText() === "Number, recipient or customer PO #", "po label");
    await page.evaluate(() => window.openFindKind("quote"));
    check(await page.locator("#find-q-label").innerText() === "Number, customer or part", "quote label");
    await page.evaluate(() => window.openFindKind("invoice"));
    check(await page.locator("#find-q-label").innerText() === "Number, customer or part", "invoice label");

    await page.evaluate(() => window.openFindKind("quote"));
    await page.fill("#find-q", "Q-L00042");
    await page.click("#find-go");
    await page.waitForTimeout(300);
    await page.locator(".find-hit").first().click();
    await page.waitForTimeout(300);
    const cards = await page.evaluate(() => {
      const table = document.querySelector("#find-detail table.line-cards");
      if (!table) return (document.getElementById("find-detail") || {}).innerText || "no detail";
      const head = getComputedStyle(table.querySelector("thead")).display;
      const row = table.querySelector("tbody tr");
      const pn = row.querySelector(".lc-pn").getBoundingClientRect();
      const name = row.querySelector(".lc-name").getBoundingClientRect();
      const math = row.querySelector(".lc-math").innerText;
      return { head, pnAbove: pn.bottom <= name.top + 2, math };
    });
    check(cards.head === "none" && cards.pnAbove && cards.math.includes("×") && cards.math.includes("="), "line cards " + JSON.stringify(cards));
    await page.setViewportSize({ width: 800, height: 900 });
    const wide = await page.evaluate(() => {
      const head = document.querySelector("#find-detail table.line-cards thead");
      return head ? getComputedStyle(head).display : "missing";
    });
    check(wide !== "none", "wide table " + wide);
    await page.setViewportSize({ width: 390, height: 844 });

    await show(page, "shelves");
    await page.locator(".shelf-row").first().click();
    await page.waitForTimeout(80);
    const searches = ["#find-q", "#search", "#price-hist-q", "#label-search", "#cust-search", "#po-search", "#po-picker-q", "#quote-part-search", "#quotes-search", "#shelf-add-search", "#shelf-find"];
    for (const sel of searches) {
      const panel = sel === "#shelf-add-search" || sel === "#shelf-find" ? "shelves" : sel === "#search" ? "inventory" : sel === "#label-search" ? "labels" : sel.startsWith("#po") ? "po" : sel.startsWith("#quote") || sel === "#quotes-search" ? "quote" : sel === "#cust-search" ? "customers" : sel === "#price-hist-q" ? "reports" : "find";
      await show(page, panel);
      if (sel === "#shelf-add-search" || sel === "#shelf-find") {
        if (await page.locator(".shelf-row").count()) {
          await page.locator(".shelf-row").first().click();
          await page.waitForTimeout(50);
        }
      }
      if (sel === "#price-hist-q") {
        await show(page, "reports");
        await page.selectOption("#report-picker", "price-history");
        await page.waitForTimeout(50);
      }
      if (sel === "#po-picker-q") {
        await page.evaluate(() => document.getElementById("po-link-quote").click());
        await page.waitForSelector("#po-picker:not([hidden])");
      }
      const info = await page.evaluate(sel => {
        const input = document.querySelector(sel);
        if (!input) return { missing: true };
        input.value = "ZZ";
        input.dispatchEvent(new Event("input", { bubbles: true }));
        const btn = input.parentElement && input.parentElement.querySelector(".search-clear");
        const cancel = getComputedStyle(input, "::-webkit-search-cancel-button").display;
        const r = btn ? btn.getBoundingClientRect() : { width: 0, height: 0 };
        return {
          label: btn && btn.getAttribute("aria-label"),
          w: r.width, h: r.height, cancel,
          attrs: ["autocomplete", "autocorrect", "autocapitalize", "spellcheck", "enterkeyhint"].map(a => input.getAttribute(a)),
          name: input.getAttribute("name")
        };
      }, sel);
      check(!info.missing, sel + " missing");
      if (!info.missing) {
        check(info.label === "Clear search", sel + " label " + info.label);
        check(info.w >= 44 && info.h >= 44, sel + " clear size " + info.w + "x" + info.h);
        check(info.cancel === "none" || info.cancel === "", sel + " native cancel " + JSON.stringify(info.cancel));
        check(info.attrs.join(",") === "off,off,off,false,search", sel + " attrs " + info.attrs.join(","));
        check(info.name && !/user|login|email|pass|name/i.test(info.name), sel + " name " + info.name);
        const cleared = await page.evaluate(sel => {
          const input = document.querySelector(sel);
          const btn = input.parentElement.querySelector(".search-clear");
          btn.click();
          return { value: input.value, focused: document.activeElement === input };
        }, sel);
        check(cleared.value === "" && cleared.focused, sel + " clear " + JSON.stringify(cleared));
      }
    }
    await show(page, "po");
    await page.fill("#po-search", "ZZ-P");
    await page.waitForTimeout(50);
    const suggest = await page.evaluate(() => {
      const input = document.getElementById("po-search");
      input.dispatchEvent(new Event("input", { bubbles: true }));
      const open = document.querySelector("#po-matches button");
      return !!open;
    });
    check(suggest, "po suggest opened");
    await page.keyboard.press("Escape");
    const closedEsc = await page.evaluate(() => document.querySelector("#po-matches button") == null && document.getElementById("po-search").value.length > 0);
    check(closedEsc, "escape keeps text and closes");
    await page.evaluate(() => {
      const input = document.getElementById("po-search");
      input.focus();
      input.dispatchEvent(new Event("input", { bubbles: true }));
    });
    await page.locator("#po-matches button").first().click();
    const picked = await page.evaluate(() => ({
      value: document.getElementById("po-search").value,
      focused: document.activeElement === document.getElementById("po-search"),
      lines: document.querySelectorAll("#po-lines .po-line").length
    }));
    check(picked.value === "" && !picked.focused && picked.lines > 0, "pick clears " + JSON.stringify(picked));

    const login = await page.evaluate(() => {
      const form = document.getElementById("login-form");
      const pw = [...document.querySelectorAll("input[type=password]")].filter(el => el.getBoundingClientRect().height > 0);
      return { hidden: form.hidden, inert: form.inert, visiblePw: pw.map(el => el.id) };
    });
    check(login.hidden && login.inert && login.visiblePw.length === 0, "login locked away " + JSON.stringify(login));

    const body = `<div class="header"><div><div class="doc-title">QUOTE</div></div><div class="meta">ZZ-SHEET-MARKER</div></div><table><tr><th>Part #</th><th>Description</th></tr><tr><td>ZZ-PART</td><td>ZZ widget</td></tr></table><p class="notes">ZZ note</p>`;
    const oldCss = `body { font-family: system-ui, -apple-system, sans-serif; color: #1e293b; margin: 0; padding: 24px; font-size: 13px; }
    .header { display: flex; justify-content: space-between; align-items: flex-start; border-bottom: 2px solid #1e3a5f; padding-bottom: 16px; margin-bottom: 20px; }
    .logo { max-height: 56px; width: auto; }
    .doc-title { font-size: 26px; font-weight: 700; letter-spacing: -0.5px; color: #1e3a5f; }
    .meta { text-align: right; font-size: 13px; line-height: 1.5; }
    .info { display: grid; grid-template-columns: 1fr 1fr; gap: 6px 24px; margin-bottom: 20px; }
    .info span { color: #64748b; font-weight: 500; }
    table { width: 100%; border-collapse: collapse; margin-bottom: 16px; }
    th { background: #f1f5f9; text-align: left; padding: 8px; border: 1px solid #cbd5e1; font-size: 12px; }
    td { padding: 8px; border: 1px solid #cbd5e1; }
    .totals { margin-left: auto; width: 280px; }
    .totals div { display: flex; justify-content: space-between; padding: 3px 0; }
    .totals .grand { font-size: 16px; font-weight: 700; border-top: 2px solid #1e3a5f; margin-top: 6px; padding-top: 6px; }
    .notes { background: #f8fafc; border: 1px solid #e2e8f0; border-radius: 6px; padding: 12px; margin-top: 16px; white-space: pre-wrap; }
    .legal { font-size: 11px; color: #475569; margin-top: 12px; }
    .footer { margin-top: 28px; padding-top: 12px; border-top: 1px solid #e2e8f0; text-align: center; font-size: 12px; color: #64748b; }
    @media print { body { padding: 12px; } @page { margin: 0.6in; size: letter; } }`;
    const oldPage = await context.newPage();
    await oldPage.setViewportSize({ width: 816, height: 1056 });
    await oldPage.emulateMedia({ media: "print" });
    await oldPage.setContent(`<!DOCTYPE html><html><head><meta charset="UTF-8"><style>${oldCss}</style></head><body>${body}</body></html>`);
    const oldShot = await oldPage.screenshot({ fullPage: true });
    await page.setViewportSize({ width: 816, height: 1056 });
    await page.evaluate(html => window.printDocWindow("In-Mar Quote Q-L00042", html), body);
    await page.emulateMedia({ media: "print" });
    const newShot = await page.screenshot({ fullPage: true });
    const outside = await page.evaluate(() => {
      const nodes = [...document.body.children].filter(el => el.id !== "print-sheet");
      return nodes.every(el => getComputedStyle(el).display === "none");
    });
    check(outside, "print hides the app");
    await page.emulateMedia({ media: "screen" });
    const diff = await oldPage.evaluate(async ({ a, b }) => {
      const load = src => new Promise(res => { const img = new Image(); img.onload = () => res(img); img.src = src; });
      const ia = await load(a); const ib = await load(b);
      const w = Math.min(ia.naturalWidth, ib.naturalWidth);
      const h = Math.min(ia.naturalHeight, ib.naturalHeight);
      const ca = document.createElement("canvas"); const cb = document.createElement("canvas");
      ca.width = cb.width = w; ca.height = cb.height = h;
      ca.getContext("2d").drawImage(ia, 0, 0); cb.getContext("2d").drawImage(ib, 0, 0);
      const da = ca.getContext("2d").getImageData(0, 0, w, h).data;
      const db = cb.getContext("2d").getImageData(0, 0, w, h).data;
      let sum = 0;
      for (let i = 0; i < da.length; i += 4) sum += Math.abs(da[i] - db[i]) + Math.abs(da[i + 1] - db[i + 1]) + Math.abs(da[i + 2] - db[i + 2]);
      return { mean: sum / (da.length / 4 * 3), w, h, aw: ia.naturalWidth, ah: ia.naturalHeight, bw: ib.naturalWidth, bh: ib.naturalHeight };
    }, { a: "data:image/png;base64," + oldShot.toString("base64"), b: "data:image/png;base64," + newShot.toString("base64") });
    console.log("print pixel diff", JSON.stringify(diff));
    check(diff.mean === 0, "print pixels " + diff.mean);
    await oldPage.close();
    await page.setViewportSize({ width: 390, height: 844 });
    await page.evaluate(() => window.closePrintSheet && window.closePrintSheet());
    const gone = await page.evaluate(() => ({
      sheet: document.getElementById("print-sheet"),
      html: document.documentElement.classList.contains("print-sheet-open"),
      body: document.body.classList.contains("print-sheet-open"),
      text: document.body.innerText.includes("ZZ-SHEET-MARKER"),
      state: JSON.stringify(history.state || {})
    }));
    check(!gone.sheet && !gone.html && !gone.body && !gone.text && !gone.state.includes("ZZ-SHEET"), "close hygiene " + JSON.stringify(gone));

    await page.evaluate(html => window.printDocWindow("In-Mar Quote Q-L00042", html), body);
    const len = await page.evaluate(() => history.length);
    const typed = "ZZ-KEEP";
    await page.evaluate(v => { const el = document.getElementById("find-q"); if (el) el.value = v; }, typed);
    await page.evaluate(() => history.back());
    await page.waitForTimeout(100);
    const after = await page.evaluate(() => ({
      len: history.length,
      open: !!document.getElementById("print-sheet"),
      typed: document.getElementById("find-q") && document.getElementById("find-q").value
    }));
    check(!after.open && after.len === len && after.typed === typed, "back guard " + JSON.stringify(after));

    await page.evaluate(() => { window.print = () => {}; });
    await page.evaluate(html => window.printDocWindow("In-Mar Invoice I-L00042", html), body);
    await page.click("#print-sheet button:text('Print')");
    await page.waitForTimeout(1700);
    const miss = await page.locator(".print-sheet-msg").innerText();
    check(miss.includes("Print didn't open"), "print message " + miss);
    await page.keyboard.press("Escape");
    check(await page.evaluate(() => !document.getElementById("print-sheet")), "escape closes");

    await show(page, "po");
    await page.evaluate(() => {
      document.getElementById("po-company-s").click();
      window.__saveDelay = 800;
      window.__opened = 0;
      const orig = window.open;
      window.open = function () { window.__opened += 1; throw new Error("window.open blocked"); };
    });
    const t0 = Date.now();
    await page.click("#po-print");
    await page.waitForSelector("#print-sheet", { timeout: 5000 });
    const waited = Date.now() - t0;
    const opened = await page.evaluate(() => window.__opened || 0);
    check(waited >= 700 && opened === 0, "save then sheet " + waited + " opens " + opened);
    await page.evaluate(() => window.closePrintSheet());

    await page.evaluate(() => {
      window.__shared = [];
      navigator.canShare = () => true;
      navigator.share = async (data) => {
        window.__shared.push(data.files[0]);
        window.__shareMeta = { text: data.text, url: data.url, title: data.title };
      };
    });
    async function shareTable(rowCount, draft, extra) {
      const pad = extra && extra.pad != null ? extra.pad : 8;
      const head = extra && extra.head
        ? `<thead><tr><th style="padding:${pad}px">Part #</th><th style="padding:${pad}px">Description</th></tr></thead>`
        : "";
      const last = "ZZ-LAST-" + rowCount;
      const bodyRows = Array.from({ length: rowCount }, (_, i) => {
        const label = i === rowCount - 1 ? last : "ZZ-ROW-" + (i + 1);
        return `<tr><td style="padding:${pad}px">${label}</td><td style="padding:${pad}px">ZZ widget</td></tr>`;
      }).join("");
      const stamp = draft ? '<div class="draft-stamp">DRAFT</div>' : "";
      const fileTag = rowCount + (draft ? "-draft" : "") + (pad !== 8 ? "-p" + pad : "") + (head ? "-h" : "");
      await page.evaluate(() => { if (window.closePrintSheet) window.closePrintSheet(); window.__shared = []; });
      await page.evaluate((html) => window.printDocWindow("In-Mar PO P-L00042", html), stamp + `<table>${head}<tbody>${bodyRows}</tbody></table>`);
      await page.click("#print-sheet button:text('Share PDF')");
      const shareState = await page.waitForFunction(() => {
        const msg = document.querySelector(".print-sheet-msg");
        const text = msg && !msg.hidden ? msg.textContent : "";
        if (window.__shared && window.__shared.length) return "shared";
        if (text) return text;
        return false;
      }, null, { timeout: 180000 }).then(h => h.jsonValue());
      if (shareState !== "shared") return { shareState, pages: 0, lastOnLast: false, stamped: [] };
      const b64 = await page.evaluate(async () => {
        const file = window.__shared[0];
        const bytes = new Uint8Array(await file.arrayBuffer());
        let binary = "";
        const step = 0x8000;
        for (let i = 0; i < bytes.length; i += step) binary += String.fromCharCode.apply(null, bytes.subarray(i, i + step));
        return { b64: btoa(binary), name: file.name, type: file.type, head: String.fromCharCode(...bytes.slice(0, 5)), meta: window.__shareMeta };
      });
      const pdfPath = "/tmp/po6-" + fileTag + ".pdf";
      writeFileSync(pdfPath, Buffer.from(b64.b64, "base64"));
      const info = execFileSync("pdfinfo", [pdfPath], { encoding: "utf8" });
      const pages = Number((info.match(/Pages:\s+(\d+)/) || [])[1] || 0);
      const dir = "/tmp/po6-" + fileTag;
      execFileSync("rm", ["-rf", dir]);
      execFileSync("mkdir", ["-p", dir]);
      execFileSync("pdftoppm", ["-png", "-r", "40", pdfPath, dir + "/p"]);
      execFileSync("pdftoppm", ["-png", "-r", "120", "-f", String(pages), "-l", String(pages), pdfPath, dir + "/last"]);
      const { readdirSync } = await import("node:fs");
      const lastPng = readdirSync(dir).filter(name => name.startsWith("last-") && name.endsWith(".png")).sort().pop();
      const ocr = execFileSync("tesseract", [dir + "/" + lastPng, "stdout", "--psm", "6"], { encoding: "utf8" });
      const flat = String(ocr).toUpperCase().replace(/[^A-Z0-9]/g, "");
      const want = last.toUpperCase().replace(/[^A-Z0-9]/g, "");
      const stamped = [];
      if (draft) {
        const pngs = readdirSync(dir).filter(name => name.startsWith("p-") && name.endsWith(".png")).sort();
        for (const name of pngs) {
          const hit = execFileSync("python3", ["-c", `
import struct, zlib, sys
def paeth(a,b,c):
    p=a+b-c
    pa,pb,pc=abs(p-a),abs(p-b),abs(p-c)
    if pa<=pb and pa<=pc: return a
    if pb<=pc: return b
    return c
data=open(sys.argv[1],'rb').read(); pos=8; w=h=None; bpp=4; idat=b''
while pos<len(data):
    n=struct.unpack('>I', data[pos:pos+4])[0]
    typ=data[pos+4:pos+8]; chunk=data[pos+8:pos+8+n]; pos+=12+n
    if typ==b'IHDR':
        w,h=struct.unpack('>II', chunk[:8])
        bpp = 4 if chunk[9] == 6 else 3
    elif typ==b'IDAT': idat+=chunk
    elif typ==b'IEND': break
raw=zlib.decompress(idat); stride=w*bpp; i=0; prev=bytearray(stride); red=0
for y in range(h):
    filt=raw[i]; i+=1; row=bytearray(raw[i:i+stride]); i+=stride
    for x in range(stride):
        left=row[x-bpp] if x>=bpp else 0; up=prev[x]; upleft=prev[x-bpp] if x>=bpp else 0
        if filt==1: row[x]=(row[x]+left)&255
        elif filt==2: row[x]=(row[x]+up)&255
        elif filt==3: row[x]=(row[x]+((left+up)//2))&255
        elif filt==4: row[x]=(row[x]+paeth(left,up,upleft))&255
    prev=row
    for x in range(0, stride, bpp * 4):
        if row[x] > row[x+1] + 12 and row[x] > row[x+2] + 12: red += 1
print(red)
`, dir + "/" + name], { encoding: "utf8" });
          stamped.push(Number(hit.trim()) > 20);
        }
      }
      return { shareState, pages, lastOnLast: flat.includes(want), name: b64.name, type: b64.type, head: b64.head, meta: b64.meta, letter: /Page size:\s+612 x 792 pts/.test(info), stamped };
    }
    const forty = await shareTable(40, true);
    console.log("pdf 40", JSON.stringify({ pages: forty.pages, last: forty.lastOnLast, stamped: forty.stamped, state: forty.shareState }));
    check(forty.shareState === "shared" && forty.type === "application/pdf" && forty.head === "%PDF-", "share 40 " + forty.shareState);
    check(forty.letter, "letter 40");
    check(forty.meta && forty.meta.text == null && forty.meta.url == null, "share extra 40");
    check(forty.pages === 2, "pdf pages 40 " + forty.pages);
    check(forty.lastOnLast, "last row of 40 on last page");
    check(forty.stamped.length === forty.pages && forty.stamped.every(Boolean), "draft stamp pages " + forty.stamped.join(","));
    const many = await shareTable(160, false);
    console.log("pdf 160", JSON.stringify({ pages: many.pages, last: many.lastOnLast, state: many.shareState }));
    check(many.shareState === "shared", "share 160 " + many.shareState);
    check(many.pages === 7, "pdf pages 160 " + many.pages);
    check(many.lastOnLast, "last row of 160 on last page");
    const padded = await shareTable(80, false, { pad: 10, head: true });
    console.log("pdf 80 pad", JSON.stringify({ pages: padded.pages, last: padded.lastOnLast, state: padded.shareState }));
    check(padded.shareState === "shared", "share 80 " + padded.shareState);
    check(padded.pages === 4, "pdf pages 80 " + padded.pages);
    check(padded.lastOnLast, "last row of padded 80 on last page");
    const sixty = await shareTable(60, false, { pad: 10 });
    console.log("pdf 60 pad", JSON.stringify({ pages: sixty.pages, last: sixty.lastOnLast, state: sixty.shareState }));
    check(sixty.shareState === "shared", "share 60 " + sixty.shareState);
    check(sixty.pages === 3, "pdf pages 60 " + sixty.pages);
    check(sixty.lastOnLast, "last row of 60 on last page");
    await page.evaluate(() => window.closePrintSheet && window.closePrintSheet());

    await show(page, "labels");
    await page.evaluate(() => {
      document.querySelectorAll(".label-check").forEach((box, i) => { box.checked = i < 3; });
      generateBatchLabels();
    });
    await page.click("#print-brother-btn");
    await page.waitForSelector("#print-sheet");
    const labelUi = await page.evaluate(() => ({
      buttons: [...document.querySelectorAll("#print-sheet button")].map(b => b.textContent),
      note: document.querySelector(".print-sheet-note") && document.querySelector(".print-sheet-note").textContent,
      page: !!document.getElementById("print-sheet-page")
    }));
    check(!labelUi.buttons.includes("Share PDF"), "labels have share " + labelUi.buttons.join(","));
    check(labelUi.note && labelUi.note.includes("100%"), "label note " + labelUi.note);
    check(labelUi.page, "label page css");
    await page.evaluate(() => window.closePrintSheet());
    check(await page.evaluate(() => !document.getElementById("print-sheet-page")), "page css removed");

    await show(page, "labels");
    await page.evaluate(() => selectAllLabels(false));
    await page.evaluate(() => {
      const boxes = [...document.querySelectorAll(".label-check")];
      boxes[0].click();
      boxes[1].click();
    });
    await page.fill("#label-search", "ZZ-PART-8");
    await page.waitForTimeout(50);
    await page.evaluate(() => {
      const box = document.querySelector(".label-check");
      if (box) box.click();
      generateBatchLabels();
    });
    const preview = await page.locator("#batch-count").innerText();
    check(/3 label/.test(preview), "label ticks survive filter " + preview);
    check(preview.includes("3 selected, 2 not shown by the filter"), "hidden tick note " + preview);
    await page.evaluate(() => selectAllLabels(false));
    const cleared = await page.evaluate(() => document.querySelectorAll(".label-check:checked").length + ":" + document.getElementById("label-selected-count").textContent);
    check(cleared.startsWith("0:"), "clear empties ticks " + cleared);

    await show(page, "po");
    await page.click("#po-link-quote");
    await page.locator("#po-picker-list button", { hasText: "Q-L00042" }).click();
    await page.click("#po-link-invoice");
    await page.waitForTimeout(400);
    const pickerText = await page.locator("#po-picker-list").innerText();
    check(pickerText.includes("I-L00042") && pickerText.includes("no quote") && pickerText.includes("I-L00077") && !pickerText.includes("I-L00099"), "invoice picker " + pickerText.replace(/\n/g, " | "));
    await page.evaluate(() => document.querySelector("[data-unlink='quote']").click());
    await page.click("#po-link-invoice");
    await page.waitForTimeout(400);
    const wideText = await page.locator("#po-picker-list").innerText();
    check(wideText.includes("I-L00099"), "unlink widens " + wideText.replace(/\n/g, " | "));

    for (const width of [320, 430]) {
      for (const zoom of ["100", "115"]) {
        await page.setViewportSize({ width, height: 800 });
        await page.evaluate(z => document.documentElement.setAttribute("data-zoom", z), zoom);
        await show(page, "shelves");
        if (await page.evaluate(() => !!(history.state && history.state.shelf))) {
          await page.goBack();
          await page.waitForTimeout(80);
        }
        const opened = await page.evaluate(() => {
          const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
          if (row) row.click();
          return !!row;
        });
        check(opened, "ZZ-A1 shelf " + width);
        await page.waitForTimeout(80);
        const pair = await page.evaluate(() => {
          const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-WYNN-1");
          const usd = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-USD-1");
          if (!card || !usd) return { missing: true };
          const list = card.querySelector("[data-f=list]").getBoundingClientRect();
          const sell = card.querySelector("[data-f=sell]").getBoundingClientRect();
          const overlap = Math.min(list.bottom, sell.bottom) - Math.max(list.top, sell.top);
          return {
            label: card.querySelector(".shelf-price label").textContent,
            usd: usd.querySelector(".shelf-price label").textContent,
            side: sell.left >= list.right - 1 && overlap > 20,
            over: document.documentElement.scrollWidth > document.documentElement.clientWidth + 1
          };
        });
        check(!pair.missing && pair.label === "List price (£ GBP)" && pair.usd === "List price ($ USD)", width + " @" + zoom + " price labels " + JSON.stringify(pair));
        check(pair.side && !pair.over, width + " @" + zoom + " prices side by side " + JSON.stringify(pair));
      }
    }
    await page.setViewportSize({ width: 390, height: 844 });
    await page.evaluate(() => document.documentElement.setAttribute("data-zoom", "100"));
    await show(page, "shelves");
    if (await page.evaluate(() => !!(history.state && history.state.shelf))) {
      await page.goBack();
      await page.waitForTimeout(80);
    }
    await page.evaluate(() => {
      const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
      if (row) row.click();
    });
    await page.waitForTimeout(80);
    await page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-WYNN-1");
      const list = card.querySelector("[data-f=list]");
      list.value = "50";
      list.dispatchEvent(new Event("input", { bubbles: true }));
    });
    const recalc = await page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-WYNN-1");
      return card.querySelector("[data-f=sell]").value;
    });
    check(recalc === "130.00", "wynn list recalculates sell " + recalc);
    await page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-WYNN-1");
      card.querySelector("[data-f=sell]").value = "141.00";
      card.querySelector("[data-f=sell]").dispatchEvent(new Event("input", { bubbles: true }));
      card.querySelector("button").click();
    });
    await page.waitForTimeout(400);
    const savedSell = await page.evaluate(() => {
      const item = (window.InmarShop.inventory || []).find(i => i.part_number === "ZZ-WYNN-1");
      const writes = (window.__writes || []).filter(w => w.table === "inventory" && w.op === "update");
      const last = writes[writes.length - 1];
      return { sell: item && item.sell_price, sentVendor: !!(last && Object.prototype.hasOwnProperty.call(last.payload, "vendor_part_number")), payloadSell: last && last.payload.sell_price };
    });
    check(Number(savedSell.sell) === 141, "typed sell saved " + JSON.stringify(savedSell));
    check(savedSell.sentVendor === false, "missing column save omitted vendor " + JSON.stringify(savedSell));
    const vendorHint = await page.evaluate(() => document.getElementById("vendor-part-hint") && !document.getElementById("vendor-part-hint").hidden);
    check(vendorHint, "vendor hint when column missing");

    const vend = await boot(context, origin + "/index.html", "100", true);
    await vend.page.setViewportSize({ width: 390, height: 844 });
    await ready(vend.page);
    await show(vend.page, "inventory");
    await vend.page.fill("#search", "ZZ-V-100");
    await vend.page.waitForTimeout(50);
    const found = await vend.page.locator("#inventory-body").innerText();
    check(found.includes("ZZ Wynn blade") && found.includes("ZZ-V-100"), "vendor search " + found.slice(0, 120));
    await show(vend.page, "shelves");
    await vend.page.evaluate(() => {
      const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
      if (row) row.click();
    });
    await vend.page.waitForTimeout(80);
    const vendorField = await vend.page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-WYNN-1");
      return card && card.querySelector("[data-f=vendor]") ? card.querySelector("[data-f=vendor]").value : "";
    });
    check(vendorField === "ZZ-V-100", "shelf vendor field " + vendorField);
    await vend.page.close();

    const noAreaSave = await boot(context, origin + "/index.html", "100");
    await noAreaSave.page.setViewportSize({ width: 390, height: 844 });
    await ready(noAreaSave.page);
    const missingAreaUi = await noAreaSave.page.evaluate(() => ({
      hint: document.getElementById("area-hint") && !document.getElementById("area-hint").hidden,
      wrapHidden: document.getElementById("item-area-wrap") && document.getElementById("item-area-wrap").hidden,
      shelvesHint: (document.getElementById("shelves-root") || {}).innerText || ""
    }));
    await show(noAreaSave.page, "shelves");
    const missingShelves = await noAreaSave.page.evaluate(() => document.getElementById("shelves-root").innerText);
    check(missingAreaUi.wrapHidden, "area field hidden when column missing");
    check(missingShelves.includes("Area needs the sg2_area_shelf SQL step."), "missing area hint " + missingShelves.slice(0, 80));
    check(missingShelves.includes("New shelf code") && missingShelves.includes("No shelf yet"), "missing area keeps #59 shelves " + missingShelves.slice(0, 120));
    await show(noAreaSave.page, "add");
    await noAreaSave.page.fill("#item-name", "ZZ Blade 10in");
    await noAreaSave.page.fill("#item-barcode", "ZZ-NEW-1");
    await noAreaSave.page.click("#item-save-btn");
    await noAreaSave.page.waitForTimeout(300);
    const addWrite = await noAreaSave.page.evaluate(() => {
      const writes = (window.__writes || []).filter(w => w.table === "inventory");
      return writes.map(w => ({ op: w.op, hasArea: Object.prototype.hasOwnProperty.call(w.payload || {}, "area"), hasQty: Object.prototype.hasOwnProperty.call(w.payload || {}, "qty") && w.op === "update" }));
    });
    check(addWrite.length > 0 && addWrite.every(w => !w.hasArea), "add part omitted area " + JSON.stringify(addWrite));
    await show(noAreaSave.page, "inventory");
    await noAreaSave.page.evaluate(() => window.editItem && window.editItem((window.InmarShop.inventory || [])[0].id));
    await noAreaSave.page.waitForTimeout(80);
    await noAreaSave.page.fill("#item-name", "ZZ widget renamed");
    await noAreaSave.page.click("#item-save-btn");
    await noAreaSave.page.waitForTimeout(300);
    await show(noAreaSave.page, "shelves");
    await noAreaSave.page.locator(".shelf-row").first().click();
    await noAreaSave.page.waitForTimeout(80);
    await noAreaSave.page.evaluate(() => {
      const card = document.querySelector(".shelf-card");
      if (!card) return;
      const notes = card.querySelector("[data-f=notes]");
      notes.value = "ZZ note";
      notes.dispatchEvent(new Event("input", { bubbles: true }));
      card.querySelector("button").click();
    });
    await noAreaSave.page.waitForTimeout(300);
    const missingWrites = await noAreaSave.page.evaluate(() => (window.__writes || []).filter(w => w.table === "inventory").map(w => Object.prototype.hasOwnProperty.call(w.payload || {}, "area")));
    check(missingWrites.length >= 2 && missingWrites.every(flag => !flag), "edit and shelf writes omitted area " + JSON.stringify(missingWrites));
    await noAreaSave.page.close();

    const areaRun = await boot(context, origin + "/index.html", "100", false, true);
    await areaRun.page.setViewportSize({ width: 390, height: 844 });
    await ready(areaRun.page);
    for (const width of [320, 375, 390, 430]) {
      for (const zoom of ["100", "115"]) {
        await areaRun.page.setViewportSize({ width, height: width < 400 ? 700 : 900 });
        await areaRun.page.evaluate(z => document.documentElement.setAttribute("data-zoom", z), zoom);
        await show(areaRun.page, "shelves");
        if (await areaRun.page.evaluate(() => !!(history.state && history.state.shelf))) {
          await areaRun.page.goBack();
          await areaRun.page.waitForTimeout(80);
        }
        const listText = await areaRun.page.evaluate(() => document.getElementById("shelves-root").innerText);
        check(listText.includes("Mezzanine") && listText.includes("Parts Room") && listText.includes("Warehouse Rack"), width + " @" + zoom + " area headings " + listText.slice(0, 160));
        check(listText.includes("No shelf"), width + " @" + zoom + " no shelf bucket");
        const listOver = await overflowReport(areaRun.page);
        check(listOver.length === 0, width + " @" + zoom + " area shelves overflow " + listOver.join("; "));
        const taps = await tapAndFont(areaRun.page);
        check(taps.length === 0, width + " @" + zoom + " area shelves " + taps.join("; "));
        await areaRun.page.evaluate(() => {
          const heading = [...document.querySelectorAll(".area-heading")].find(b => b.textContent.startsWith("Mezzanine"));
          if (heading) heading.click();
        });
        await areaRun.page.waitForTimeout(80);
        const areaScreen = await areaRun.page.evaluate(() => document.getElementById("shelves-root").innerText);
        check(areaScreen.includes("Mezzanine") && areaScreen.includes("ZZ-A1"), width + " @" + zoom + " area screen " + areaScreen.slice(0, 120));
        const areaOver = await overflowReport(areaRun.page);
        check(areaOver.length === 0, width + " @" + zoom + " area screen overflow " + areaOver.join("; "));
        await areaRun.page.evaluate(() => {
          const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
          if (row) row.click();
        });
        await areaRun.page.waitForTimeout(80);
        const shelfScreen = await areaRun.page.evaluate(() => {
          const title = (document.querySelector("#shelves-root h2") || {}).textContent || "";
          const parts = [...document.querySelectorAll(".shelf-card [data-f=part]")].map(i => i.value);
          return { title, parts };
        });
        check(shelfScreen.title.includes("Mezzanine") && shelfScreen.title.includes("ZZ-A1"), width + " @" + zoom + " shelf title " + shelfScreen.title);
        check(shelfScreen.parts.includes("ZZ-PART-0") && !shelfScreen.parts.includes("ZZ-PART-1"), width + " @" + zoom + " mezzanine shelf parts " + JSON.stringify(shelfScreen.parts));
        const shelfOver = await overflowReport(areaRun.page);
        check(shelfOver.length === 0, width + " @" + zoom + " area shelf overflow " + shelfOver.join("; "));
        await show(areaRun.page, "add");
        const editOver = await overflowReport(areaRun.page);
        check(editOver.length === 0, width + " @" + zoom + " edit overflow " + editOver.join("; "));
        await show(areaRun.page, "labels");
        const labelsOver = await overflowReport(areaRun.page);
        check(labelsOver.length === 0, width + " @" + zoom + " labels overflow " + labelsOver.join("; "));
      }
    }
    await areaRun.page.setViewportSize({ width: 390, height: 844 });
    await show(areaRun.page, "shelves");
    if (await areaRun.page.evaluate(() => !!(history.state && history.state.shelf))) {
      await areaRun.page.goBack();
      await areaRun.page.waitForTimeout(80);
    }
    await areaRun.page.evaluate(() => {
      const rows = [...document.querySelectorAll(".shelf-row")].filter(b => b.textContent.startsWith("ZZ-A1"));
      const room = rows.find(b => {
        let n = b.previousElementSibling;
        while (n && !n.classList.contains("area-heading")) n = n.previousElementSibling;
        return n && n.textContent.startsWith("Parts Room");
      });
      if (room) room.click();
    });
    await areaRun.page.waitForTimeout(80);
    const roomParts = await areaRun.page.evaluate(() => [...document.querySelectorAll(".shelf-card [data-f=part]")].map(i => i.value));
    check(roomParts.includes("ZZ-PART-1") && !roomParts.includes("ZZ-PART-0"), "parts room ZZ-A1 only " + JSON.stringify(roomParts));
    await areaRun.page.goBack();
    await areaRun.page.waitForTimeout(80);
    const afterBack = await areaRun.page.evaluate(() => document.getElementById("shelves-root").innerText);
    check(afterBack.includes("Mezzanine") && afterBack.includes("Parts Room"), "back to shelves " + afterBack.slice(0, 80));
    await areaRun.page.evaluate(() => {
      const rows = [...document.querySelectorAll(".shelf-row")].filter(b => b.textContent.startsWith("ZZ-A1"));
      const mezz = rows.find(b => {
        let n = b.previousElementSibling;
        while (n && !n.classList.contains("area-heading")) n = n.previousElementSibling;
        return n && n.textContent.startsWith("Mezzanine");
      });
      if (mezz) mezz.click();
    });
    await areaRun.page.waitForTimeout(80);
    await areaRun.page.reload({ waitUntil: "domcontentloaded" });
    await ready(areaRun.page);
    await show(areaRun.page, "shelves");
    const afterReload = await areaRun.page.evaluate(() => document.getElementById("shelves-root").innerText);
    check(afterReload.includes("Shelves") || afterReload.includes("Mezzanine"), "reload shelves list " + afterReload.slice(0, 80));
    await show(areaRun.page, "inventory");
    await areaRun.page.evaluate(() => window.editItem && window.editItem((window.InmarShop.inventory || []).find(i => i.part_number === "ZZ-PART-0").id));
    await areaRun.page.waitForTimeout(80);
    const editLabels = await areaRun.page.evaluate(() => ({
      area: !!document.getElementById("item-area"),
      shelf: [...document.querySelectorAll("#add label")].some(l => l.textContent.trim() === "Shelf"),
      locId: !!document.getElementById("item-location")
    }));
    check(editLabels.area && editLabels.shelf && editLabels.locId, "edit part area above shelf " + JSON.stringify(editLabels));
    await areaRun.page.fill("#item-area", "mezzanine");
    await areaRun.page.locator("#item-area").blur();
    await areaRun.page.waitForTimeout(250);
    const snapped = await areaRun.page.inputValue("#item-area");
    check(snapped === "Mezzanine", "area snaps to Mezzanine " + snapped);
    await areaRun.page.click("#item-save-btn");
    await areaRun.page.waitForTimeout(300);
    const areaWrites = await areaRun.page.evaluate(() => (window.__writes || []).filter(w => w.table === "inventory").map(w => w.payload));
    check(areaWrites.every(p => !Object.prototype.hasOwnProperty.call(p || {}, "qty") || p.qty === undefined), "area writes no qty " + JSON.stringify(areaWrites));
    await show(areaRun.page, "labels");
    const labelFilter = await areaRun.page.evaluate(() => ({
      text: document.getElementById("label-shelf").innerText,
      groups: document.querySelectorAll("#label-shelf optgroup").length
    }));
    check(labelFilter.groups > 0 && (labelFilter.text.includes("ZZ-A1") || labelFilter.text.includes("Mezzanine")), "labels grouped by area " + JSON.stringify(labelFilter));
    await areaRun.page.close();

    const inactiveRun = await boot(context, origin + "/index.html", "100", false, true, true);
    await inactiveRun.page.setViewportSize({ width: 390, height: 844 });
    await ready(inactiveRun.page);
    inactiveRun.page.on("dialog", dialog => dialog.accept());
    const inactiveIds = await inactiveRun.page.evaluate(() => {
      const rows = window.InmarShop.inventory || [];
      return {
        shelved: (rows.find(i => i.part_number === "ZZ-PART-1") || {}).id,
        motor: (rows.find(i => i.part_number === "ZZ-MOTOR") || {}).id,
        features: !!(window.InmarShop && window.InmarShop.hasInactiveColumn)
      };
    });
    check(inactiveIds.features && inactiveIds.shelved && inactiveIds.motor, "inactive seed loaded " + JSON.stringify(inactiveIds));
    for (const width of [320, 375, 390, 430]) {
      for (const zoom of ["100", "115"]) {
        await inactiveRun.page.setViewportSize({ width, height: width < 400 ? 700 : 900 });
        await inactiveRun.page.evaluate(z => document.documentElement.setAttribute("data-zoom", z), zoom);
        await show(inactiveRun.page, "inventory");
        const invHidden = await inactiveRun.page.evaluate(() => document.getElementById("inventory-body").innerText);
        check(!invHidden.includes("ZZ-PART-1") && !invHidden.includes("ZZ Motor 24V"), width + " @" + zoom + " inventory hides inactive " + invHidden.slice(0, 80));
        const invOver = await overflowReport(inactiveRun.page);
        check(invOver.length === 0, width + " @" + zoom + " inactive inventory overflow " + invOver.join("; "));
        const invTaps = newTapProblems(await tapAndFont(inactiveRun.page));
        check(invTaps.length === 0, width + " @" + zoom + " inactive inventory " + invTaps.join("; "));
        await inactiveRun.page.check("#inventory-show-inactive");
        await inactiveRun.page.waitForTimeout(40);
        const invShown = await inactiveRun.page.evaluate(() => {
          const rows = [...document.querySelectorAll("#inventory-body tr")];
          const names = rows.map(r => r.innerText);
          const inactiveAt = names.findIndex(t => t.includes("Inactive"));
          const activeAfter = names.slice(inactiveAt + 1).some(t => !t.includes("Inactive"));
          return { text: names.join(" | "), inactiveAt, activeAfter, badges: document.querySelectorAll("#inventory-body .badge.inactive").length };
        });
        check(invShown.text.includes("ZZ-PART-1") && invShown.text.includes("ZZ Motor 24V") && invShown.badges >= 2 && invShown.inactiveAt >= 0 && !invShown.activeAfter, width + " @" + zoom + " show inactive inventory " + JSON.stringify(invShown).slice(0, 180));
        await inactiveRun.page.uncheck("#inventory-show-inactive");

        await show(inactiveRun.page, "scan");
        await inactiveRun.page.evaluate(() => {
          const box = document.getElementById("scan-show-inactive");
          if (box) box.checked = false;
          const result = document.getElementById("scan-result");
          if (result) result.innerHTML = "";
        });
        await inactiveRun.page.fill("#manual-scan", "ZZ Motor");
        await inactiveRun.page.waitForTimeout(250);
        const scanHidden = await inactiveRun.page.evaluate(() => document.getElementById("scan-result").innerText);
        check(!scanHidden.includes("ZZ Motor 24V"), width + " @" + zoom + " scan hides inactive suggestion " + scanHidden.slice(0, 80));
        await inactiveRun.page.check("#scan-show-inactive");
        await inactiveRun.page.fill("#manual-scan", "ZZ Motor");
        await inactiveRun.page.evaluate(() => window.processManualScan && window.processManualScan());
        await inactiveRun.page.waitForTimeout(80);
        const scanShown = await inactiveRun.page.evaluate(() => document.getElementById("scan-result").innerText);
        check(scanShown.includes("ZZ Motor 24V") && scanShown.includes("Inactive"), width + " @" + zoom + " scan shows inactive " + scanShown.slice(0, 100));
        await inactiveRun.page.evaluate(() => {
          const box = document.getElementById("scan-show-inactive");
          if (box) box.checked = false;
          const result = document.getElementById("scan-result");
          if (result) result.innerHTML = "";
        });
        const scanOver = await overflowReport(inactiveRun.page);
        check(scanOver.length === 0, width + " @" + zoom + " inactive scan overflow " + scanOver.join("; "));
        const scanTaps = newTapProblems(await tapAndFont(inactiveRun.page));
        check(scanTaps.length === 0, width + " @" + zoom + " inactive scan " + scanTaps.join("; "));

        await show(inactiveRun.page, "labels");
        const labelsHidden = await inactiveRun.page.evaluate(() => document.getElementById("label-checklist").innerText);
        check(!labelsHidden.includes("ZZ-PART-1") && !labelsHidden.includes("ZZ Motor 24V"), width + " @" + zoom + " labels hide inactive");
        await inactiveRun.page.check("#labels-show-inactive");
        await inactiveRun.page.waitForTimeout(40);
        const labelsShown = await inactiveRun.page.evaluate(() => document.getElementById("label-checklist").innerText);
        check(labelsShown.includes("ZZ-PART-1") && labelsShown.includes("Inactive"), width + " @" + zoom + " labels show inactive");
        const labelsOver = await overflowReport(inactiveRun.page);
        check(labelsOver.length === 0, width + " @" + zoom + " inactive labels overflow " + labelsOver.join("; "));
        const labelsTaps = newTapProblems(await tapAndFont(inactiveRun.page));
        check(labelsTaps.length === 0, width + " @" + zoom + " inactive labels " + labelsTaps.join("; "));
        await inactiveRun.page.uncheck("#labels-show-inactive");

        await show(inactiveRun.page, "shelves");
        if (await inactiveRun.page.evaluate(() => !!(history.state && history.state.shelf))) {
          await inactiveRun.page.goBack();
          await inactiveRun.page.waitForTimeout(80);
        }
        const shelfList = await inactiveRun.page.evaluate(() => document.getElementById("shelves-root").innerText);
        check(shelfList.includes("Parts Room") && shelfList.includes("+1 inactive"), width + " @" + zoom + " shelf count drops inactive " + shelfList.slice(0, 160));
        check(!shelfList.includes("ZZ Motor 24V"), width + " @" + zoom + " shelves list hides inactive card");
        const shelfListOver = await overflowReport(inactiveRun.page);
        check(shelfListOver.length === 0, width + " @" + zoom + " inactive shelves overflow " + shelfListOver.join("; "));
        const shelfListTaps = newTapProblems(await tapAndFont(inactiveRun.page));
        check(shelfListTaps.length === 0, width + " @" + zoom + " inactive shelves " + shelfListTaps.join("; "));
        await inactiveRun.page.evaluate(() => {
          const rows = [...document.querySelectorAll(".shelf-row")].filter(b => b.textContent.startsWith("ZZ-A1"));
          const room = rows.find(b => {
            let n = b.previousElementSibling;
            while (n && !n.classList.contains("area-heading")) n = n.previousElementSibling;
            return n && n.textContent.startsWith("Parts Room");
          });
          if (room) room.click();
        });
        await inactiveRun.page.waitForTimeout(80);
        const shelfScreen = await inactiveRun.page.evaluate(() => ({
          parts: [...document.querySelectorAll(".shelf-card [data-f=part]")].map(i => i.value),
          print: (document.getElementById("shelf-print-btn") || {}).textContent || "",
          text: document.getElementById("shelves-root").innerText
        }));
        check(shelfScreen.parts.includes("ZZ-PART-4") && !shelfScreen.parts.includes("ZZ-PART-1"), width + " @" + zoom + " shelf screen hides inactive " + JSON.stringify(shelfScreen.parts));
        check(shelfScreen.print.includes("(1)"), width + " @" + zoom + " print count active only " + shelfScreen.print);
        const shelfScreenOver = await overflowReport(inactiveRun.page);
        check(shelfScreenOver.length === 0, width + " @" + zoom + " inactive shelf screen overflow " + shelfScreenOver.join("; "));
        const shelfScreenTaps = newTapProblems(await tapAndFont(inactiveRun.page));
        check(shelfScreenTaps.length === 0, width + " @" + zoom + " inactive shelf screen " + shelfScreenTaps.join("; "));

        await show(inactiveRun.page, "reports");
        await inactiveRun.page.selectOption("#report-picker", "inactive-review");
        await inactiveRun.page.waitForTimeout(200);
        const reportOver = await overflowReport(inactiveRun.page);
        check(reportOver.length === 0, width + " @" + zoom + " inactive review overflow " + reportOver.join("; "));
        const reportTaps = newTapProblems(await tapAndFont(inactiveRun.page));
        check(reportTaps.length === 0, width + " @" + zoom + " inactive review " + reportTaps.join("; "));
        await show(inactiveRun.page, "inactive");
        await inactiveRun.page.waitForTimeout(40);
        const listText = await inactiveRun.page.evaluate(() => document.getElementById("inactive-parts-root").innerText);
        check(listText.includes("ZZ Motor 24V") && listText.includes("ZZ-PART-1"), width + " @" + zoom + " inactive list " + listText.slice(0, 120));
        const listOver = await overflowReport(inactiveRun.page);
        check(listOver.length === 0, width + " @" + zoom + " inactive parts overflow " + listOver.join("; "));
        const listTaps = newTapProblems(await tapAndFont(inactiveRun.page));
        check(listTaps.length === 0, width + " @" + zoom + " inactive parts " + listTaps.join("; "));
      }
    }
    await inactiveRun.page.setViewportSize({ width: 390, height: 844 });
    await show(inactiveRun.page, "labels");
    await inactiveRun.page.check("#labels-show-inactive");
    await inactiveRun.page.evaluate(id => {
      const box = document.querySelector('.label-check[value="' + id + '"]');
      if (box) { box.checked = true; box.dispatchEvent(new Event("change", { bubbles: true })); }
    }, inactiveIds.shelved);
    await inactiveRun.page.evaluate(() => window.generateBatchLabels && window.generateBatchLabels());
    await inactiveRun.page.waitForTimeout(200);
    const printedInactive = await inactiveRun.page.evaluate(() => (document.getElementById("batch-label-preview") || {}).innerText || "");
    check(!printedInactive.includes("ZZ-PART-1"), "generate skips inactive label " + printedInactive.slice(0, 80));
    await show(inactiveRun.page, "shelves");
    if (await inactiveRun.page.evaluate(() => !!(history.state && history.state.shelf))) {
      await inactiveRun.page.goBack();
      await inactiveRun.page.waitForTimeout(80);
    }
    await inactiveRun.page.check("#shelves-show-inactive");
    await inactiveRun.page.evaluate(() => {
      const rows = [...document.querySelectorAll(".shelf-row")].filter(b => b.textContent.startsWith("ZZ-A1"));
      const room = rows.find(b => {
        let n = b.previousElementSibling;
        while (n && !n.classList.contains("area-heading")) n = n.previousElementSibling;
        return n && n.textContent.startsWith("Parts Room");
      });
      if (room) room.click();
    });
    await inactiveRun.page.waitForTimeout(80);
    await inactiveRun.page.click("#shelf-print-btn");
    await inactiveRun.page.waitForTimeout(300);
    const shelfPrint = await inactiveRun.page.evaluate(() => (document.getElementById("batch-label-preview") || {}).innerText || "");
    check(shelfPrint.includes("ZZ-PART-4") && !shelfPrint.includes("ZZ-PART-1"), "print this shelf skips inactive " + shelfPrint.slice(0, 120));
    await show(inactiveRun.page, "inactive");
    await inactiveRun.page.evaluate(() => { window.__writes = []; });
    await inactiveRun.page.locator(".inactive-part-row button", { hasText: "Turn on" }).first().click();
    await inactiveRun.page.waitForTimeout(300);
    const inactiveWrites = await inactiveRun.page.evaluate(() => (window.__writes || []).filter(w => w.table === "inventory").map(w => w.payload));
    check(inactiveWrites.length > 0 && inactiveWrites.every(p => !Object.prototype.hasOwnProperty.call(p || {}, "qty") && !Object.prototype.hasOwnProperty.call(p || {}, "qty_used")), "inactive writes no qty " + JSON.stringify(inactiveWrites));
    await inactiveRun.page.close();

    const saveRun = await boot(context, origin + "/index.html", "100", true, true);
    await saveRun.page.setViewportSize({ width: 390, height: 844 });
    await ready(saveRun.page);
    await show(saveRun.page, "shelves");
    await saveRun.page.evaluate(() => {
      const heading = [...document.querySelectorAll(".area-heading")].find(b => b.textContent.startsWith("Mezzanine"));
      if (heading) heading.click();
    });
    await saveRun.page.waitForTimeout(80);
    await saveRun.page.evaluate(() => {
      const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
      if (row) row.click();
    });
    await saveRun.page.waitForTimeout(80);
    const firstSave = await saveShelfCardField(saveRun.page, "ZZ-PART-0", "notes", "ZZ first note");
    check(firstSave.notes === "ZZ first note" && !firstSave.conflict, "first shelf save " + JSON.stringify(firstSave));
    check(!firstSave.unsaved && !firstSave.dirty, "first save clears unsaved " + JSON.stringify(firstSave));
    check(firstSave.mark.includes("Updated today") && firstSave.savedWhen.startsWith("Saved today"), "first save shows today marker " + JSON.stringify(firstSave));
    const secondSave = await saveShelfCardField(saveRun.page, "ZZ-PART-0", "notes", "ZZ second note");
    check(secondSave.notes === "ZZ second note" && !secondSave.conflict, "second shelf save on the same open shelf " + JSON.stringify(secondSave));
    check(!secondSave.unsaved && !secondSave.dirty, "second save clears unsaved " + JSON.stringify(secondSave));
    const priceSave = await saveShelfCardField(saveRun.page, "ZZ-PART-0", "sell", "18.50");
    check(Number(priceSave.sell) === 18.5 && !priceSave.conflict, "shelf sell save after a prior save " + JSON.stringify(priceSave));
    check(!priceSave.unsaved && !priceSave.dirty, "sell save with cents clears unsaved " + JSON.stringify(priceSave));
    const countSave = await saveShelfCardField(saveRun.page, "ZZ-PART-0", "count", "6");
    check(Number(countSave.qty) === 6 && !countSave.conflict && !countSave.stockConflict, "shelf count save after a prior save " + JSON.stringify(countSave));
    check(!countSave.unsaved && !countSave.dirty, "count save clears unsaved " + JSON.stringify(countSave));
    const countAgain = await saveShelfCardField(saveRun.page, "ZZ-PART-0", "count", "7");
    check(Number(countAgain.qty) === 7 && !countAgain.conflict && !countAgain.stockConflict, "second shelf count save on the same open shelf " + JSON.stringify(countAgain));
    check(!countAgain.unsaved && !countAgain.dirty, "second count save clears unsaved " + JSON.stringify(countAgain));
    await saveRun.page.evaluate(() => {
      const row = (window.__phoneDb.inventory || []).find(item => item.part_number === "ZZ-PART-0");
      if (row) row.notes = "ZZ other phone";
    });
    const conflictSave = await saveShelfCardField(saveRun.page, "ZZ-PART-0", "notes", "ZZ local note");
    const liveNotes = await saveRun.page.evaluate(() => ((window.__phoneDb.inventory || []).find(item => item.part_number === "ZZ-PART-0") || {}).notes || "");
    check(conflictSave.conflict && liveNotes === "ZZ other phone", "other-device shelf edit still conflicts " + JSON.stringify({ conflictSave, liveNotes }));
    check(conflictSave.unsaved && conflictSave.dirty, "failed conflict save stays unsaved " + JSON.stringify(conflictSave));
    await saveRun.page.close();

    const dirtyRun = await boot(context, origin + "/index.html", "100", true, true);
    await dirtyRun.page.setViewportSize({ width: 390, height: 844 });
    await ready(dirtyRun.page);
    const leaveDialogs = [];
    dirtyRun.page.on("dialog", async dialog => {
      leaveDialogs.push(dialog.message());
      await dialog.dismiss();
    });
    await show(dirtyRun.page, "shelves");
    await dirtyRun.page.evaluate(() => {
      const heading = [...document.querySelectorAll(".area-heading")].find(b => b.textContent.startsWith("Mezzanine"));
      if (heading) heading.click();
    });
    await dirtyRun.page.waitForTimeout(80);
    await dirtyRun.page.evaluate(() => {
      const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
      if (row) row.click();
    });
    await dirtyRun.page.waitForTimeout(80);
    const beforeSave = await dirtyRun.page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-PART-0");
      return {
        mark: ((card && card.querySelector(".shelf-updated-mark")) || {}).textContent || "",
        savedWhen: ((card && card.querySelector(".shelf-saved-when")) || {}).textContent || "",
        filter: (document.getElementById("shelf-not-updated-btn") || {}).textContent || "",
        rule: (document.getElementById("shelf-updated-rule") || {}).textContent || ""
      };
    });
    check(beforeSave.mark.includes("Not updated today"), "stale card uses text marker " + JSON.stringify(beforeSave));
    check(beforeSave.savedWhen.includes("Saved Dec 19") && beforeSave.savedWhen.includes("ZZ Test Staff"), "stale card shows last saved " + JSON.stringify(beforeSave));
    check(beforeSave.filter.includes("Not updated today"), "shelf shows not-updated count " + JSON.stringify(beforeSave));
    check(beforeSave.rule.includes("US Central"), "updated rule is named in text " + JSON.stringify(beforeSave));
    await dirtyRun.page.click("#shelf-not-updated-btn");
    await dirtyRun.page.waitForTimeout(80);
    const filtered = await dirtyRun.page.evaluate(() => [...document.querySelectorAll(".shelf-card [data-f=part]")].map(i => i.value));
    check(filtered.includes("ZZ-PART-0"), "not-updated filter keeps stale part " + JSON.stringify(filtered));
    await dirtyRun.page.click("#shelf-not-updated-btn");
    await dirtyRun.page.waitForTimeout(80);
    const priceSaveDirty = await saveShelfCardField(dirtyRun.page, "ZZ-PART-0", "sell", "18.50");
    check(!priceSaveDirty.unsaved && !priceSaveDirty.dirty, "saved cents price is clean " + JSON.stringify(priceSaveDirty));
    leaveDialogs.length = 0;
    await dirtyRun.page.click("#shelf-print-btn");
    await dirtyRun.page.waitForTimeout(200);
    const afterPrint = await dirtyRun.page.evaluate(() => window.currentPanelName && window.currentPanelName());
    check(leaveDialogs.length === 0 && afterPrint === "labels", "print after save does not ask to leave " + JSON.stringify({ leaveDialogs, afterPrint }));
    await show(dirtyRun.page, "shelves");
    await dirtyRun.page.waitForTimeout(80);
    if (await dirtyRun.page.evaluate(() => !(history.state && history.state.shelf))) {
      await dirtyRun.page.evaluate(() => {
        const heading = [...document.querySelectorAll(".area-heading")].find(b => b.textContent.startsWith("Mezzanine"));
        if (heading) heading.click();
      });
      await dirtyRun.page.waitForTimeout(80);
      await dirtyRun.page.evaluate(() => {
        const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
        if (row) row.click();
      });
      await dirtyRun.page.waitForTimeout(80);
    }
    await dirtyRun.page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-PART-0");
      const input = card.querySelector("[data-f=notes]");
      input.value = "ZZ unsaved note";
      input.dispatchEvent(new Event("input", { bubbles: true }));
    });
    const edited = await dirtyRun.page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-PART-0");
      const unsaved = card.querySelector(".shelf-unsaved");
      return { unsaved: !!(unsaved && !unsaved.hidden), dirty: window.shelfScreenDirty() };
    });
    check(edited.unsaved && edited.dirty, "real edit shows unsaved " + JSON.stringify(edited));
    leaveDialogs.length = 0;
    await dirtyRun.page.click("#shelf-print-btn");
    await dirtyRun.page.waitForTimeout(200);
    const stayed = await dirtyRun.page.evaluate(() => window.currentPanelName && window.currentPanelName());
    check(leaveDialogs.some(msg => msg.includes("Leave without saving")) && stayed === "shelves", "print with unsaved edits asks first " + JSON.stringify({ leaveDialogs, stayed }));
    await dirtyRun.page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-PART-0");
      const input = card.querySelector("[data-f=notes]");
      input.value = "";
      input.dispatchEvent(new Event("input", { bubbles: true }));
    });
    const reverted = await dirtyRun.page.evaluate(() => {
      const card = [...document.querySelectorAll(".shelf-card")].find(c => (c.querySelector("[data-f=part]") || {}).value === "ZZ-PART-0");
      const unsaved = card.querySelector(".shelf-unsaved");
      return { unsaved: !!(unsaved && !unsaved.hidden), dirty: window.shelfScreenDirty(), notes: card.querySelector("[data-f=notes]").value };
    });
    check(!reverted.unsaved && !reverted.dirty, "reverting a field clears unsaved " + JSON.stringify(reverted));
    await dirtyRun.page.evaluate(() => { window.__failCommit = true; });
    const failed = await saveShelfCardField(dirtyRun.page, "ZZ-PART-0", "count", "9");
    check(failed.unsaved && failed.dirty && Number(failed.qty) !== 9, "failed save stays unsaved " + JSON.stringify(failed));
    await dirtyRun.page.close();

    const areaRunSave = await boot(context, origin + "/index.html", "100", true, true);
    await areaRunSave.page.setViewportSize({ width: 390, height: 844 });
    await ready(areaRunSave.page);
    await show(areaRunSave.page, "shelves");
    await areaRunSave.page.evaluate(() => {
      const heading = [...document.querySelectorAll(".area-heading")].find(b => b.textContent.startsWith("Mezzanine"));
      if (heading) heading.click();
    });
    await areaRunSave.page.waitForTimeout(80);
    await areaRunSave.page.evaluate(() => {
      const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-A1"));
      if (row) row.click();
    });
    await areaRunSave.page.waitForTimeout(80);
    const areaFirst = await saveShelfCardField(areaRunSave.page, "ZZ-PART-0", "notes", "ZZ area first");
    check(areaFirst.notes === "ZZ area first" && !areaFirst.conflict, "area shelf first save " + JSON.stringify(areaFirst));
    const areaSecond = await saveShelfCardField(areaRunSave.page, "ZZ-PART-0", "area", "Parts Room");
    check(areaSecond.area === "Parts Room" && !areaSecond.conflict, "shelf area save after a prior save " + JSON.stringify(areaSecond));
    await areaRunSave.page.close();

    const valRun = await boot(context, origin + "/index.html", "100", true, true);
    await valRun.page.setViewportSize({ width: 390, height: 844 });
    await ready(valRun.page);
    await valRun.page.evaluate(() => {
      const shop = window.InmarShop;
      shop.inventory.push({
        id: "77777777-7777-4777-8777-777777777799",
        name: "ZZ Needs supplier price",
        part_number: "ZZ-NEED-1",
        vendor_part_number: "ZZ-V-NEED",
        source: "Wynn",
        category: "ZZ",
        area: "Mezzanine",
        location: "ZZ-A1",
        qty: 3,
        qty_used: 1,
        buy_price: null,
        list_price: null,
        is_active: true,
        exclude_from_valuation: false
      });
      if (window.renderValuationReport) window.renderValuationReport();
    });
    await show(valRun.page, "reports");
    await valRun.page.waitForTimeout(80);
    const reportsOpen = await valRun.page.evaluate(() => ({
      picker: !!(document.getElementById("report-picker")),
      table: !!document.querySelector("#valuation-report-root table"),
      summary: (document.getElementById("report-values") || {}).innerText || "",
      attention: (document.getElementById("attention-list") || {}).innerText || "",
      visibleReports: [...document.querySelectorAll("#reports .report-block")].filter(card => !card.hidden).length
    }));
    check(reportsOpen.picker && reportsOpen.visibleReports === 0 && !reportsOpen.table && !reportsOpen.summary && !reportsOpen.attention, "reports open with no data " + JSON.stringify(reportsOpen));
    const aboutHidden = await valRun.page.evaluate(() => {
      const root = document.getElementById("about-numbers-root");
      return { html: (root && root.innerHTML) || "", hidden: !!(document.querySelector('[data-report="about"]') || {}).hidden };
    });
    check(aboutHidden.hidden && !aboutHidden.html, "about notes stayed hidden on reports open " + JSON.stringify(aboutHidden));
    await valRun.page.selectOption("#report-picker", "valuation");
    await valRun.page.waitForTimeout(50);
    const valStart = await valRun.page.evaluate(() => {
      const root = document.getElementById("valuation-report-root");
      const listBox = root && root.querySelector('[data-val-col="list_price"]');
      const lineBox = root && root.querySelector('[data-val-col="line_value"]');
      return {
        text: (root && root.innerText) || "",
        listOn: !!(listBox && listBox.checked),
        lineOn: !!(lineBox && lineBox.checked),
        missing: !!(root && root.querySelector("#val-missing-price")),
        table: !!(root && root.querySelector("table")),
        generate: !!(root && root.querySelector("#val-generate-btn"))
      };
    });
    check(valStart.text.includes("Total inventory valuation") || valStart.text.includes("One line per part"), "valuation report missing " + valStart.text.slice(0, 80));
    check(valStart.listOn && valStart.lineOn && valStart.missing && valStart.generate && !valStart.table, "valuation list price, line value, and missing-price controls " + JSON.stringify(valStart));
    await valRun.page.click("#val-generate-btn");
    await valRun.page.waitForTimeout(50);
    await valRun.page.evaluate(() => {
      const box = document.querySelector('[data-val-col="list_price"]');
      box.checked = false;
      box.dispatchEvent(new Event("change", { bubbles: true }));
    });
    await valRun.page.waitForTimeout(50);
    const listOff = await valRun.page.evaluate(() => {
      const root = document.getElementById("valuation-report-root");
      const labels = [...root.querySelectorAll("td[data-label]")].map(td => td.getAttribute("data-label"));
      const box = root.querySelector('[data-val-col="list_price"]');
      return {
        labels,
        checked: !!(box && box.checked),
        saved: localStorage.getItem("inv_valuation_report_columns") || ""
      };
    });
    check(!listOff.labels.includes("List price") && listOff.labels.includes("Buy price"), "list price column still shown " + JSON.stringify(listOff.labels.slice(0, 12)));
    check(!listOff.checked, "list price checkbox stayed on");
    check(listOff.saved.includes("list_price"), "list price pref not saved " + listOff.saved);
    await valRun.page.evaluate(() => {
      const box = document.querySelector('[data-val-col="line_value"]');
      box.checked = false;
      box.dispatchEvent(new Event("change", { bubbles: true }));
    });
    await valRun.page.waitForTimeout(50);
    const lineOff = await valRun.page.evaluate(() => {
      const root = document.getElementById("valuation-report-root");
      const labels = [...root.querySelectorAll("td[data-label]")].map(td => td.getAttribute("data-label"));
      const box = root.querySelector('[data-val-col="line_value"]');
      return {
        labels,
        checked: !!(box && box.checked),
        text: (root && root.innerText) || "",
        saved: localStorage.getItem("inv_valuation_report_columns") || ""
      };
    });
    check(!lineOff.labels.includes("Line value") && lineOff.labels.includes("Buy price"), "line value column still shown " + JSON.stringify(lineOff.labels.slice(0, 12)));
    check(!lineOff.checked, "line value checkbox stayed on");
    check(lineOff.saved.includes("line_value"), "line value pref not saved " + lineOff.saved);
    check(/Total \$/.test(lineOff.text), "valuation total missing after hiding line value " + lineOff.text.slice(0, 160));
    await valRun.page.evaluate(() => {
      const box = document.getElementById("val-missing-price");
      box.checked = true;
      box.dispatchEvent(new Event("change", { bubbles: true }));
    });
    await valRun.page.waitForTimeout(50);
    await valRun.page.selectOption("#val-source", "Wynn");
    await valRun.page.waitForTimeout(50);
    const needed = await valRun.page.evaluate(() => document.getElementById("valuation-report-root").innerText);
    check(needed.includes("Prices needed") && needed.includes("ZZ Needs supplier price"), "missing price list " + needed.slice(0, 200));
    check(needed.includes("List price missing") && needed.includes("Buy price missing"), "missing price notes " + needed.slice(0, 240));
    check(!needed.includes("ZZ Wynn blade"), "priced Wynn part stayed on missing list");
    await valRun.page.click("#val-print-btn");
    await valRun.page.waitForTimeout(80);
    const printed = await valRun.page.evaluate(() => {
      const sheet = document.getElementById("print-sheet");
      const mount = sheet && sheet.querySelector(".print-sheet-scroll > div");
      const body = mount && mount.shadowRoot ? mount.shadowRoot.textContent : "";
      return {
        open: !!(sheet && !sheet.hidden && getComputedStyle(sheet).display !== "none"),
        text: ((sheet && sheet.innerText) || "") + " " + body
      };
    });
    check(printed.open && printed.text.includes("Prices needed"), "prices needed print sheet " + printed.text.slice(0, 180));
    check(printed.text.includes("Has stock, missing price") && printed.text.includes("Source: Wynn"), "print filters " + printed.text.slice(0, 220));
    check(printed.text.includes("ZZ Needs supplier price") && printed.text.includes("List price missing"), "print part line " + printed.text.slice(0, 240));
    await valRun.page.evaluate(() => {
      const close = document.querySelector("#print-sheet .print-sheet-close, #print-sheet button");
      if (close) close.click();
    });
    const valOver = await overflowReport(valRun.page);
    check(valOver.length === 0, "valuation report overflow " + valOver.join("; "));
    const valTaps = newTapProblems(await tapAndFont(valRun.page));
    check(valTaps.length === 0, "valuation report taps " + valTaps.join("; "));
    await valRun.page.selectOption("#report-picker", "about");
    await valRun.page.waitForTimeout(80);
    const aboutShown = await valRun.page.evaluate(() => {
      const root = document.getElementById("about-numbers-root");
      const text = (root && root.innerText) || "";
      return {
        hidden: !!(document.querySelector('[data-report="about"]') || {}).hidden,
        text,
        hasWhere: text.includes("Where"),
        hasMath: text.includes("Math"),
        hasHome: text.includes("Home · Parts"),
        hasSell: text.includes("Sell = round up to next $5")
      };
    });
    check(!aboutShown.hidden && aboutShown.hasWhere && aboutShown.hasMath && aboutShown.hasHome && aboutShown.hasSell, "about notes " + JSON.stringify(aboutShown).slice(0, 240));
    const aboutOver = await overflowReport(valRun.page);
    check(aboutOver.length === 0, "about notes overflow " + aboutOver.join("; "));
    const aboutTaps = newTapProblems(await tapAndFont(valRun.page));
    check(aboutTaps.length === 0, "about notes taps " + aboutTaps.join("; "));
    await valRun.page.close();

    const orderRun = await boot(context, origin + "/index.html", "100", true, true);
    await orderRun.page.setViewportSize({ width: 390, height: 844 });
    await ready(orderRun.page);
    await orderRun.page.evaluate(() => {
      const shop = window.InmarShop;
      [
        { id: "77777777-7777-4777-8777-777777777791", name: "ZZ ten", part_number: "ZZ-N-10", area: "Mezzanine", location: "ZZ-N1", qty: 2, qty_used: 1 },
        { id: "77777777-7777-4777-8777-777777777792", name: "ZZ two", part_number: "ZZ-N-2", area: "Mezzanine", location: "ZZ-N1", qty: 4, qty_used: 0 },
        { id: "77777777-7777-4777-8777-777777777793", name: "ZZ one", part_number: "ZZ-N-1", area: "Mezzanine", location: "ZZ-N1", qty: 1, qty_used: 3 }
      ].forEach(row => {
        const item = Object.assign({
          barcode: row.part_number, category: "ZZ", source: "ZZ", notes: "", sell_price: 10, buy_price: 4,
          list_price: 8, reorder_level: 0, exclude_from_valuation: false, vendor_part_number: "ZZ-V-" + row.part_number,
          updated_at: "2026-12-19T21:10:00Z", updated_by: "ZZ Test Staff", is_active: true
        }, row);
        shop.inventory.push(item);
        window.__phoneDb.inventory.push(Object.assign({}, item));
      });
      window.renderShelves();
    });
    await show(orderRun.page, "shelves");
    await orderRun.page.evaluate(() => {
      const heading = [...document.querySelectorAll(".area-heading")].find(b => b.textContent.startsWith("Mezzanine"));
      if (heading) heading.click();
    });
    await orderRun.page.waitForTimeout(80);
    await orderRun.page.evaluate(() => {
      const row = [...document.querySelectorAll(".shelf-row")].find(b => b.textContent.startsWith("ZZ-N1"));
      if (row) row.click();
    });
    await orderRun.page.waitForTimeout(80);
    const shelfOpened = await orderRun.page.evaluate(() => ({
      parts: [...document.querySelectorAll(".shelf-card [data-f=part]")].map(i => i.value),
      sort: (document.getElementById("shelf-sort") || {}).value || "",
      find: !!document.getElementById("shelf-find"),
      print: (document.getElementById("shelf-count-print-btn") || {}).textContent || "",
      marks: [...document.querySelectorAll(".shelf-updated-mark")].map(n => n.textContent)
    }));
    check(shelfOpened.parts.join(",") === "ZZ-N-1,ZZ-N-2,ZZ-N-10", "shelf default part order " + JSON.stringify(shelfOpened.parts));
    check(shelfOpened.sort === "part" && shelfOpened.find && shelfOpened.print.includes("Print count sheet"), "shelf sort find print controls " + JSON.stringify(shelfOpened));
    check(shelfOpened.marks.every(text => text.includes("Not updated today") || text.includes("Updated today")), "shelf save markers stay " + JSON.stringify(shelfOpened.marks));
    await orderRun.page.fill("#shelf-find", "ZZ-N-2");
    await orderRun.page.waitForTimeout(50);
    const shelfFound = await orderRun.page.evaluate(() => [...document.querySelectorAll(".shelf-card")].filter(card => !card.hidden).map(card => card.querySelector("[data-f=part]").value));
    check(shelfFound.join(",") === "ZZ-N-2", "shelf find filters one part " + JSON.stringify(shelfFound));
    await orderRun.page.evaluate(() => {
      const input = document.getElementById("shelf-find");
      input.value = "";
      input.dispatchEvent(new Event("input", { bubbles: true }));
    });
    await orderRun.page.waitForTimeout(50);
    const restored = await orderRun.page.evaluate(() => [...document.querySelectorAll(".shelf-card [data-f=part]")].map(i => i.value));
    check(restored.join(",") === "ZZ-N-1,ZZ-N-2,ZZ-N-10", "clearing find restores the shelf " + JSON.stringify(restored));
    const orderBeforeSave = restored.slice();
    const renamed = await saveShelfCardField(orderRun.page, "ZZ-N-2", "name", "ZZ renamed two");
    const afterSave = await orderRun.page.evaluate(() => ({
      parts: [...document.querySelectorAll(".shelf-card [data-f=part]")].map(i => i.value),
      name: ((window.InmarShop.inventory || []).find(item => item.part_number === "ZZ-N-2") || {}).name || ""
    }));
    check(afterSave.name === "ZZ renamed two" && afterSave.parts.join(",") === orderBeforeSave.join(","), "saved shelf card keeps its place " + JSON.stringify({ renamed, afterSave }));
    check(!renamed.unsaved && !renamed.dirty, "renamed save stays clean " + JSON.stringify(renamed));
    await orderRun.page.click("#shelf-count-print-btn");
    await orderRun.page.waitForTimeout(200);
    const countSheet = await orderRun.page.evaluate(() => {
      const host = document.getElementById("print-sheet");
      const root = host && host.querySelector(".print-sheet-scroll div");
      const shadow = root && root.shadowRoot;
      const text = shadow ? shadow.textContent : "";
      const parts = shadow ? [...shadow.querySelectorAll("[data-part]")].map(row => row.getAttribute("data-part")) : [];
      return { open: !!host, text, parts };
    });
    check(countSheet.open && countSheet.parts.join(",") === "ZZ-N-1,ZZ-N-2,ZZ-N-10", "print sheet rows match screen order " + JSON.stringify(countSheet.parts));
    check(countSheet.text.includes("Mezzanine") && countSheet.text.includes("ZZ-N1") && countSheet.text.includes("Counted by") && !countSheet.text.includes("ZZ-V-ZZ-N-1"), "print sheet header and no vendor # " + countSheet.text.slice(0, 180));
    const orderOver = await overflowReport(orderRun.page);
    check(orderOver.length === 0, "shelf print view overflow " + orderOver.join("; "));
    await orderRun.page.close();

    console.log("phone layout pass so far, failures", failures.length);
    if (failures.length) failures.forEach(f => console.log("FAIL", f));
  } finally {
    await browser.close();
    server.close();
  }
  if (failures.length) {
    console.error(failures.length + " phone checks failed");
    process.exit(1);
  }
  console.log("phone checks passed");
}

main().catch(err => { console.error(err); process.exit(1); });
