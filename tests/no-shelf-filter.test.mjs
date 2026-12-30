// Inventory No shelf filter at phone width. Mocked ZZ data only.
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { createHash } from "node:crypto";
import { readFileSync, existsSync, writeFileSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import test from "node:test";
import { chromium } from "playwright";

const root = join(fileURLToPath(new URL("..", import.meta.url)));
const dist = process.env.NO_SHELF_BUILD_DIR || join(root, "dist");
const MIME = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".css": "text/css",
  ".png": "image/png",
  ".webmanifest": "application/manifest+json",
  ".svg": "image/svg+xml",
  ".jpg": "image/jpeg"
};

const USER = "88888888-8888-4888-8888-888888888888";

function seed() {
  const specs = [
    { location: null },
    { location: "ZZ-S1", area: "" },
    { location: "" },
    { location: "   " },
    { location: "\t\n " },
    { location: "ZZ-S2", area: "ZZ Area 2" },
    { location: null, is_active: false, name: "ZZ inactive widget 6" },
    { location: "No shelf" },
    { location: null, name: "ZZ bracket 8", category: "ZZ Other", source: "ZZ Other" },
    { location: "ZZ-S3", is_active: false },
    { location: undefined },
    { location: "", show_on_website: true }
  ];
  const parts = specs.map((spec, i) => {
    const item = {
      id: "77777777-7777-4777-8777-" + String(i).padStart(12, "0"),
      name: "ZZ widget " + i,
      part_number: "ZZ-PART-" + i,
      barcode: "ZZBC" + i,
      category: "ZZ",
      source: "ZZ",
      area: "ZZ Area 1",
      qty: 4,
      qty_used: 0,
      sell_price: 12.5,
      buy_price: 6,
      notes: "",
      open_order: false,
      reorder_level: 0,
      exclude_from_valuation: false,
      list_price: 10,
      sell_factor: 2,
      is_active: true,
      show_on_website: false,
      show_photo_on_website: false,
      ...spec
    };
    return item;
  });
  return {
    inventory: JSON.parse(JSON.stringify(parts)),
    profiles: [{ id: USER, full_name: "ZZ Test Staff" }],
    customers: [], quotes: [], quote_lines: [], invoices: [], invoice_lines: [],
    purchase_orders: [], purchase_order_lines: [], app_settings: [], inventory_adjustments: []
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
  const db = seed();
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
  }, { user: USER, db, withBin: true });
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




test("Inventory No shelf filter works at 375px and combines with other filters", async t => {
  if (!existsSync(join(dist, "index.html"))) execFileSync("npm", ["run", "build"], { cwd: root, stdio: "inherit" });
  const server = await serve();
  const browser = await chromium.launch();
  try {
    const context = await browser.newContext({ viewport: { width: 375, height: 812 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: "block" });
    const errors = [];
    context.on("page", page => page.on("pageerror", e => errors.push(e.message)));
    const page = await boot(context, "http://127.0.0.1:" + server.address().port + "/");
    page.setDefaultTimeout(8000);
    await page.evaluate(() => showPanel("inventory", { force: true }));

    const box = page.locator("#inventory-no-shelf");
    const baseline = !!process.env.NO_SHELF_CAPTURE;
    async function reset() {
      await page.evaluate(() => {
        document.getElementById("search").value = "";
        const inactive = document.getElementById("inventory-show-inactive");
        inactive.checked = false;
        window.setShowInactive("inventory", false);
        const noShelf = document.getElementById("inventory-no-shelf");
        if (noShelf) noShelf.checked = false;
        activeSourceFilter = "All";
        activeCategoryFilter = "All";
        factorNotSetOnly = false;
        homeAttentionFilter = null;
        renderSourceFilters();
        renderCategoryFilters();
        renderTable();
      });
    }
    async function snapshot() {
      return page.evaluate(() => {
        const body = document.getElementById("inventory-body");
        const empty = document.getElementById("empty-msg");
        return {
          rows: Array.from(body.querySelectorAll("tr.inv-row")).map(r => Number(r.getAttribute("data-id").slice(-12))),
          html: body.innerHTML,
          empty: empty.style.display === "none" ? "" : empty.textContent,
          stats: document.getElementById("stats").textContent,
          inactive: document.getElementById("inventory-inactive-link").textContent
        };
      });
    }
    const rows = async () => (await snapshot()).rows;
    const count = async () => page.locator("#inventory-no-shelf-count").textContent();

    const scenarios = [
      ["default", {}],
      ["inactive", { inactive: true }],
      ["search", { search: "bracket" }],
      ["area search", { search: "zz area 2" }],
      ["source and category", { source: "ZZ Other", category: "ZZ Other" }],
      ["inactive and search", { inactive: true, search: "inactive" }],
      ["no matches", { search: "ZZ nothing matches" }],
      ["factor", { factor: true }]
    ];
    async function captureDefaults() {
      const out = {};
      for (const [name, s] of scenarios) {
        await reset();
        await page.evaluate(s => {
          document.getElementById("search").value = s.search || "";
          if (s.inactive) {
            document.getElementById("inventory-show-inactive").checked = true;
            window.setShowInactive("inventory", true);
          }
          if (s.source) activeSourceFilter = s.source;
          if (s.category) activeCategoryFilter = s.category;
          if (s.factor) factorNotSetOnly = true;
          renderTable();
        }, s);
        const snap = await snapshot();
        out[name] = {
          rows: snap.rows,
          count: snap.rows.length,
          htmlSha256: createHash("sha256").update(snap.html).digest("hex"),
          empty: snap.empty,
          stats: snap.stats,
          inactive: snap.inactive
        };
      }
      await reset();
      return out;
    }
    if (baseline) {
      writeFileSync(process.env.NO_SHELF_CAPTURE, JSON.stringify(await captureDefaults(), null, 2) + "\n");
      return;
    }

    await t.test("ticked shows only null, missing, empty, and whitespace locations", async () => {
      await reset();
      assert.equal(await box.isChecked(), false);
      assert.equal(await count(), "7 with no shelf");
      await page.locator('label[for], .inventory-toggles label').filter({ hasText: "No shelf" }).tap();
      assert.equal(await box.isChecked(), true);
      assert.deepEqual(await rows(), [0, 2, 3, 4, 8, 10, 11]);
      assert.equal(await count(), "7 with no shelf");
    });

    await t.test("combines with Show inactive", async () => {
      await reset();
      await box.check();
      await page.locator("#inventory-show-inactive").check();
      assert.deepEqual(await rows(), [0, 2, 3, 4, 8, 10, 11, 6]);
      assert.equal(await count(), "8 with no shelf");
      await page.locator("#inventory-show-inactive").uncheck();
      assert.deepEqual(await rows(), [0, 2, 3, 4, 8, 10, 11]);
      assert.equal(await count(), "7 with no shelf");
    });

    await t.test("combines with search, including area names", async () => {
      await reset();
      await box.check();
      await page.locator("#search").fill("bracket");
      assert.deepEqual(await rows(), [8]);
      assert.equal(await count(), "1 with no shelf");
      await page.locator("#search").fill("ZZ-S1");
      assert.deepEqual(await rows(), []);
      assert.equal(await count(), "0 with no shelf");
      assert.equal((await snapshot()).empty, "No parts match the current filters.");
      await page.locator("#search").fill("ZZ Area 2");
      assert.deepEqual(await rows(), []);
      await page.locator("#search").fill("inactive");
      assert.deepEqual(await rows(), []);
      await page.locator("#inventory-show-inactive").check();
      assert.deepEqual(await rows(), [6]);
    });

    await t.test("combines with source, category, website, and factor filters", async () => {
      await reset();
      await box.check();
      await page.locator('#source-filters [data-v="ZZ Other"]').click();
      assert.deepEqual(await rows(), [8]);
      await page.locator('#source-filters [data-v="ZZ"]').click();
      await page.locator('#category-filters [data-v="ZZ Other"]').click();
      assert.deepEqual(await rows(), []);
      await page.locator('#category-filters [data-v="ZZ"]').click();
      assert.deepEqual(await rows(), [0, 2, 3, 4, 10, 11]);
      await page.locator("#website-filters").getByRole("button", { name: "On website", exact: true }).click();
      assert.deepEqual(await rows(), [11]);
      assert.equal(await count(), "1 with no shelf");
      await page.locator("#website-filters").getByRole("button", { name: "All", exact: true }).click();
      await page.locator("#factor-not-set-filter").click();
      assert.deepEqual(await rows(), []);
      assert.equal(await count(), "0 with no shelf");
      await reset();
    });

    await t.test("unticked output matches main", async () => {
      const expected = JSON.parse(readFileSync(new URL("./fixtures/no-shelf-default-main.json", import.meta.url), "utf8"));
      await reset();
      await box.check();
      await box.uncheck();
      assert.deepEqual((await snapshot()).rows, expected.default.rows);
      assert.deepEqual(await captureDefaults(), expected);
    });

    await t.test("filters fit and have touch targets at 375px", async () => {
      await reset();
      await box.check();
      const layout = await page.evaluate(() => {
        const ids = [".inventory-toggles", 'label:has(#inventory-show-inactive)', 'label:has(#inventory-no-shelf)', "#inventory-no-shelf-count"];
        return {
          viewport: window.innerWidth,
          documentWidth: document.documentElement.scrollWidth,
          boxes: ids.map(sel => {
            const r = document.querySelector(sel).getBoundingClientRect();
            return { sel, left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height };
          }),
          writes: window.__binWrites.length
        };
      });
      assert.equal(layout.viewport, 375);
      assert.ok(layout.documentWidth <= 375, JSON.stringify(layout));
      for (const b of layout.boxes) {
        assert.ok(b.width > 0 && b.left >= 0 && b.right <= 375, JSON.stringify(b));
      }
      assert.ok(layout.boxes[1].height >= 44 && layout.boxes[2].height >= 44);
      assert.equal(layout.writes, 0);
      if (process.env.NO_SHELF_SCREENSHOT) {
        await page.evaluate(() => {
          document.getElementById("search").type = "text";
          document.getElementById("search").type = "search";
          if (document.activeElement) document.activeElement.blur();
        });
        await page.evaluate(() => {
          const el = document.getElementById("search");
          window.scrollTo(0, window.scrollY + el.getBoundingClientRect().top - 16);
        });
        await page.screenshot({ path: process.env.NO_SHELF_SCREENSHOT });
      }
      assert.deepEqual(errors, []);
    });
  } finally {
    await browser.close();
    server.close();
  }
});
