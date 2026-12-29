// Bin / Box in the built app, with and without the database column. Mocked data only.
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { readFileSync, existsSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import test from "node:test";
import { chromium } from "playwright";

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
      location: "ZZ-S1",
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

async function boot(context, path, withBin) {
  const page = await context.newPage();
  const db = seed();
  if (withBin) {
    db.inventory.forEach((item, i) => {
      item.bin = i === 1 || i === 2 ? "ZZ O-rings" : i === 3 ? "ZZ Screws" : null;
    });
    db.inventory[9].location = "ZZ-S2";
    db.inventory[9].bin = "ZZ Other shelf box";
  }
  db.inventory.forEach(item => Object.assign(item, { show_on_website: false, show_photo_on_website: false }));
  await page.addInitScript(init => {
    try { localStorage.setItem("inmar_shift_expires_at", String(Date.now() + 12 * 60 * 60 * 1000)); } catch (e) {}
    const png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    window.QRCode = { toDataURL: () => Promise.resolve(png), toCanvas: () => Promise.resolve() };
    window.Html5Qrcode = function () { this.start = () => Promise.resolve(); this.stop = () => Promise.resolve(); };
    const DB = init.db;
    window.__binDb = DB;
    window.__binWrites = [];
    window.confirm = message => { window.__binConfirms.push(message); return window.__binConfirmAnswer !== false; };
    window.__binConfirms = [];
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
            if (state.table === "inventory" && (state.op === "update" || state.op === "insert")) {
              window.__binWrites.push({ op: state.op, payload: Object.assign({}, state.payload), filters: state.filters.slice() });
              if (!init.withBin && Object.prototype.hasOwnProperty.call(state.payload, "bin")) {
                ok({ data: null, error: { code: "PGRST204", message: "Could not find the 'bin' column of 'inventory' in the schema cache" } });
                return;
              }
              if (state.op === "update") {
                const matched = DB.inventory.filter(row => state.filters.every(f => f.op === "eq" ? String(row[f.c]) === String(f.v) : f.op === "in" ? f.v.map(String).includes(String(row[f.c])) : true));
                matched.forEach(row => Object.assign(row, state.payload));
              }
            }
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
  }, { user: USER, db, withBin });
  await page.route("**/*", route => {
    const url = route.request().url();
    if (url.startsWith("http://127.0.0.1") || url.startsWith("http://localhost")) return route.continue();
    if (/cdn\.jsdelivr\.net|unpkg\.com/.test(url)) {
      return route.fulfill({ status: 200, contentType: "text/javascript", body: "/* local stub */" });
    }
    return route.abort();
  });
  await page.addInitScript(() => {
    document.addEventListener("DOMContentLoaded", () => {
      if (window.InmarAuth) {
        try { window.InmarAuth.currentName = () => "ZZ Test Staff"; } catch (e) {}
      }
    });
  });
  await page.goto(path, { waitUntil: "domcontentloaded" });
  await page.waitForFunction(() => window.__shopEntered && document.querySelectorAll("#inventory-body tr").length >= 10, null, { timeout: 15000 });
  await page.evaluate(() => { window.InmarShop.requireUser = () => true; });
  return page;
}


for (const withBin of [false, true]) {
  test(withBin ? "bin UI saves, groups, filters and bulk updates parts" : "app works and hides bin UI before the bin column exists", async () => {
    if (!existsSync(join(dist, "index.html"))) execFileSync("npm", ["run", "build"], { cwd: root, stdio: "inherit" });
    const server = await serve();
    const browser = await chromium.launch();
    try {
      const context = await browser.newContext({ viewport: { width: 1200, height: 900 }, serviceWorkers: "block" });
      const errors = [];
      context.on("page", page => page.on("pageerror", e => errors.push(e.message)));
      const page = await boot(context, "http://127.0.0.1:" + server.address().port + "/", withBin);
      page.setDefaultTimeout(8000);
      const id = i => "77777777-7777-4777-8777-77777777777" + i;
      assert.equal(await page.evaluate(() => window.InmarShop.hasBinColumn), withBin);

      await page.evaluate(i => editItem(i), id(0));
      assert.equal(await page.locator("#item-bin-wrap").isVisible(), withBin);

      if (!withBin) {
        await page.evaluate(() => saveItem());
        await page.waitForFunction(() => window.__binWrites.length > 0);
        const writes = await page.evaluate(() => window.__binWrites);
        assert.equal(writes.length, 1);
        assert.equal(Object.prototype.hasOwnProperty.call(writes[0].payload, "bin"), false);

        await page.evaluate(() => { showPanel("shelves"); window.openShelfCode("ZZ-S1"); });
        assert.equal(await page.locator(".shelf-card").count(), 10);
        assert.equal(await page.locator("#shelf-print-box").count(), 0);
        assert.equal(await page.locator("#shelf-bin-select").count(), 0);
        await page.locator("#shelf-count-print-btn").click();
        const printed = await page.evaluate(() => Array.from(document.querySelectorAll("#print-sheet *")).find(n => n.shadowRoot).shadowRoot.textContent);
        assert.match(printed, /Shelf count sheet/);
        assert.equal(printed.includes("Box: ZZ"), false);
        await page.evaluate(() => showPanel("inventory", { force: true }));
        const visible = await page.locator("[data-bin-bulk]").evaluateAll(nodes => nodes.filter(n => !n.hidden).length);
        assert.equal(visible, 0);
        assert.deepEqual(errors, []);
        return;
      }

      await page.locator("#item-bin").focus();
      assert.deepEqual(await page.locator("#item-bin-list option").evaluateAll(opts => opts.map(o => o.value)), ["ZZ O-rings", "ZZ Screws"]);
      await page.locator("#item-bin").fill("  ZZ New box  ");
      await page.evaluate(() => saveItem());
      await page.waitForFunction(() => window.__binDb.inventory[0].bin === "ZZ New box");
      await page.waitForFunction(() => window.InmarShop.inventory[0].bin === "ZZ New box" || window.InmarShop.inventory.find(i => i.id === "77777777-7777-4777-8777-777777777770").bin === "ZZ New box");

      await page.evaluate(i => editItem(i), id(0));
      assert.equal(await page.locator("#item-bin").inputValue(), "ZZ New box");
      await page.locator("#item-bin").fill("   ");
      await page.evaluate(() => saveItem());
      await page.waitForFunction(() => window.__binDb.inventory[0].bin === null);

      await page.evaluate(() => { showPanel("shelves"); window.openShelfCode("ZZ-S1"); });
      await page.waitForFunction(() => document.querySelectorAll(".shelf-box-heading").length === 2);
      const order = await page.evaluate(() => [...document.querySelectorAll("#shelves-root > .shelf-box-heading, #shelves-root > .shelf-card")].map(n =>
        n.classList.contains("shelf-box-heading") ? n.textContent : "part"));
      assert.deepEqual(order, ["part", "part", "part", "part", "part", "part", "Box: ZZ O-rings", "part", "part", "Box: ZZ Screws", "part"]);
      await page.locator("#shelf-find").fill("ZZ-PART-3");
      assert.deepEqual(await page.locator(".shelf-box-heading").evaluateAll(nodes => nodes.map(n => n.hidden)), [true, false]);
      await page.locator("#shelf-find").fill("");

      const options = await page.locator("#shelf-print-box option").allTextContents();
      assert.deepEqual(options, ["All (9)", "Box: ZZ O-rings (2)", "Box: ZZ Screws (1)", "No box (6)"]);
      await page.locator("#shelf-print-box").selectOption("box:zz o-rings");
      assert.equal(await page.locator("#shelf-count-print-btn").textContent(), "Print count sheet (2)");
      await page.locator("#shelf-count-print-btn").click();
      const names = await page.evaluate(() => [...Array.from(document.querySelectorAll("#print-sheet *")).find(n => n.shadowRoot).shadowRoot.querySelectorAll(".count-name")].map(n => n.textContent));
      assert.deepEqual(names, ["ZZ widget 1", "ZZ widget 2"]);
      await page.locator("#print-sheet .print-sheet-bar").getByRole("button", { name: "Close", exact: true }).click();
      await page.locator("#shelf-print-box").selectOption("all");

      await page.locator("#shelf-bin-select").click();
      const ticks = page.locator(".shelf-bin-tick input");
      await ticks.nth(0).check();
      await ticks.nth(1).check();
      await page.evaluate(() => { window.__binWrites.length = 0; });
      await page.locator("#shelf-bin-set").click();
      assert.match(await page.locator("#bin-dialog h3").textContent(), /Set Bin \/ Box for 2 parts/);
      await page.locator("#bin-dialog input").fill(" ZZ Combined ");
      await page.locator("#bin-dialog-apply").click();
      await page.waitForFunction(() => window.__binDb.inventory.filter(i => i.bin === "ZZ Combined").length === 2);
      let writes = await page.evaluate(() => window.__binWrites);
      assert.equal(writes.length, 1);
      assert.deepEqual(Object.keys(writes[0].payload).sort(), ["bin", "updated_at", "updated_by"]);
      assert.equal(writes[0].filters[0].v.length, 2);

      await page.waitForFunction(() => document.querySelectorAll(".shelf-bin-tick input:checked").length === 0);
      const combined = page.locator(".shelf-card").filter({ hasText: "Bin / Box: ZZ Combined" }).first();
      await combined.locator(".shelf-bin-tick input").check();
      await page.evaluate(() => { window.__binWrites.length = 0; window.__binConfirmAnswer = false; });
      await page.locator("#shelf-bin-clear").click();
      assert.equal(await page.evaluate(() => window.__binWrites.length), 0);
      assert.match(await page.evaluate(() => window.__binConfirms.at(-1)), /Clear the Bin \/ Box for 1 part\?/);
      await page.evaluate(() => { window.__binConfirmAnswer = true; });
      await page.locator("#shelf-bin-clear").click();
      await page.waitForFunction(() => window.__binDb.inventory.filter(i => i.bin === "ZZ Combined").length === 1);

      await page.evaluate(i => pickScanMatch(i), id(1));
      assert.match(await page.locator("#scan-result").textContent(), /Bin \/ Box: ZZ O-rings/);

      await page.evaluate(() => showPanel("inventory"));
      await page.locator("#website-select-btn").click();
      await page.locator("#inventory-body tr.inv-row .website-row-tick input").first().check();
      assert.equal(await page.locator("#website-bin-set").isVisible(), true);
      await page.locator("#website-bin-set").click();
      await page.locator("#bin-dialog input").fill("ZZ Inventory box");
      await page.locator("#bin-dialog-apply").click();
      await page.waitForFunction(() => window.__binDb.inventory.some(i => i.bin === "ZZ Inventory box"));

      assert.equal(await page.evaluate(() => window.__binDb.inventory.every(i => i.qty === 4)), true);
      assert.deepEqual(errors, []);
    } finally {
      await browser.close();
      server.close();
    }
  });
}
