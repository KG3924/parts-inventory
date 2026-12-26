// Launch must not replay "Opened <quote>". Opening a quote in this session still toasts once.
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { readFileSync, existsSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import test from "node:test";
import { webkit } from "playwright";

const root = join(fileURLToPath(new URL("..", import.meta.url)));
const dist = join(root, "dist");
const MIME = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".css": "text/css",
  ".png": "image/png",
  ".webmanifest": "application/manifest+json",
  ".svg": "image/svg+xml",
  ".jpg": "image/jpeg"
};

const Q2 = "22222222-2222-4222-8222-222222222222";
const USER = "88888888-8888-4888-8888-888888888888";

function seed() {
  const parts = [];
  for (let i = 0; i < 10; i++) {
    parts.push({
      id: "77777777-7777-4777-8777-77777777777" + i,
      name: "ZZ widget " + i,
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
      list_price: 10
    });
  }
  return {
    inventory: parts,
    profiles: [{ id: USER, full_name: "ZZ Test Staff" }],
    customers: [{ id: "99999999-9999-4999-8999-999999999999", name: "ZZ Customer", qb_status: "new_not_in_qb" }],
    quotes: [
      { id: Q2, number: "Q-2026-005", status: "sent", customer_name: "ZZ Customer", quote_date: "2026-12-02", created_at: "2026-12-02T12:00:00Z", company: "S" }
    ],
    quote_lines: [{ quote_id: Q2, line_no: 1, part_number: "ZZ-PART-0", name: "ZZ widget 0", qty: 1, unit_price: 12.5, inventory_id: parts[0].id }],
    invoices: [],
    invoice_lines: [],
    purchase_orders: [],
    purchase_order_lines: [],
    app_settings: [],
    inventory_adjustments: []
  };
}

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

async function boot(context, path) {
  const page = await context.newPage();
  await page.addInitScript(init => {
    try { localStorage.setItem("inmar_shift_expires_at", String(Date.now() + 12 * 60 * 60 * 1000)); } catch (e) {}
    const png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    window.QRCode = { toDataURL: () => Promise.resolve(png), toCanvas: () => Promise.resolve() };
    window.Html5Qrcode = function () { this.start = () => Promise.resolve(); this.stop = () => Promise.resolve(); };
    const DB = init.db;
    function rowsOf(state) {
      let rows = (DB[state.table] || []).map(row => Object.assign({}, row));
      for (const f of state.filters) {
        if (f.op === "eq") rows = rows.filter(r => String(r[f.c]) === String(f.v));
        else if (f.op === "in") rows = rows.filter(r => f.v.map(String).includes(String(r[f.c])));
      }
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
        neq() { return api; },
        in(c, v) { state.filters.push({ op: "in", c, v }); return api; },
        is() { return api; },
        not() { return api; },
        ilike() { return api; },
        gte() { return api; }, lte() { return api; }, lt() { return api; }, gt() { return api; },
        order() { return api; },
        range() { return api; },
        limit(n) { state.limit = n; return api; },
        maybeSingle() { state.single = true; return api; },
        then(ok, bad) {
          try {
            const rows = rowsOf(state);
            ok({ data: state.single ? (rows[0] || null) : rows, error: null });
          } catch (e) { if (bad) bad(e); }
        }
      };
      return api;
    }
    window.supabase = {
      createClient: () => ({
        auth: {
          getSession: async () => ({ data: { session: { user: { id: init.user } } } }),
          signOut: async () => ({}),
          setSession: async () => ({ data: { session: { user: { id: init.user } } }, error: null })
        },
        from: query,
        rpc: async () => ({ data: null, error: null }),
        channel() { return { on() { return this; }, subscribe() { return this; } }; },
        functions: { invoke: async () => ({ data: {}, error: null }) }
      })
    };
  }, { user: USER, db: seed() });
  await page.route("**/*", route => {
    const url = route.request().url();
    if (url.startsWith("http://127.0.0.1") || url.startsWith("http://localhost")) return route.continue();
    if (/cdn\.jsdelivr\.net|unpkg\.com/.test(url)) {
      return route.fulfill({ status: 200, contentType: "text/javascript", body: "/* local stub */" });
    }
    return route.abort();
  });
  await page.goto(path, { waitUntil: "domcontentloaded" });
  await page.waitForFunction(() => window.__shopEntered && document.querySelectorAll("#inventory-body tr").length >= 10, null, { timeout: 15000 });
  return page;
}

function statusState(page) {
  return page.evaluate(() => {
    const el = document.getElementById("status");
    return {
      text: (el && el.textContent) || "",
      shown: !!(el && el.classList.contains("show")),
      home: !!document.getElementById("dashboard")?.classList.contains("active"),
      openId: localStorage.getItem("inv_quote_open") || "",
      quoteNumber: (document.getElementById("quote-number") || {}).value || ""
    };
  });
}

test("launch restores the last quote without an Opened toast, and opening a quote still toasts once", async () => {
  if (!existsSync(join(dist, "index.html"))) {
    execFileSync("npm", ["run", "build"], { cwd: root, stdio: "inherit" });
  }
  const server = await serve();
  const origin = "http://127.0.0.1:" + server.address().port;
  const browser = await webkit.launch();
  const context = await browser.newContext({
    viewport: { width: 390, height: 844 },
    userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
  });
  try {
    const page = await boot(context, origin + "/");
    const firstLaunch = await statusState(page);
    assert.equal(firstLaunch.home, true, "fresh launch opens Home");
    assert.equal(firstLaunch.shown, false, "fresh launch shows no toast: " + firstLaunch.text);

    await page.evaluate(async (id) => {
      window.showPanel("quote");
      await window.openQuote(id);
    }, Q2);
    const opened = await statusState(page);
    assert.equal(opened.shown, true, "opening a quote shows a toast");
    assert.equal(opened.text, "Opened Q-2026-005");
    assert.equal(opened.openId, Q2);

    await page.evaluate(() => {
      const el = document.getElementById("status");
      el.classList.remove("show");
      el.textContent = "";
    });
    await page.reload({ waitUntil: "domcontentloaded" });
    await page.waitForFunction(() => window.__shopEntered && document.querySelectorAll("#inventory-body tr").length >= 10, null, { timeout: 15000 });
    const relaunch = await statusState(page);
    assert.equal(relaunch.openId, Q2, "reload still restores the last open quote");
    assert.equal(relaunch.quoteNumber, "Q-2026-005", "reload keeps the restored quote number");
    assert.equal(relaunch.shown, false, "reload must not replay a toast: " + relaunch.text);
    assert.equal(/^Opened /.test(relaunch.text), false, "reload must not show Opened: " + relaunch.text);

    await page.goto(origin + "/", { waitUntil: "domcontentloaded" });
    await page.waitForFunction(() => window.__shopEntered && document.querySelectorAll("#inventory-body tr").length >= 10, null, { timeout: 15000 });
    const homeLaunch = await statusState(page);
    assert.equal(homeLaunch.home, true, "home-screen launch opens Home");
    assert.equal(homeLaunch.openId, Q2, "home-screen launch still restores the last open quote");
    assert.equal(homeLaunch.shown, false, "home-screen launch must not replay a toast: " + homeLaunch.text);
    assert.equal(/^Opened /.test(homeLaunch.text), false, "home-screen launch must not show Opened: " + homeLaunch.text);

    await page.close();
  } finally {
    await browser.close();
    server.close();
  }
});
