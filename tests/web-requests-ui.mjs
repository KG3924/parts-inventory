import { createServer } from "node:http";
import { readFileSync, mkdirSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { webkit } from "playwright";

const root = join(fileURLToPath(new URL("..", import.meta.url)));
const dist = join(root, "dist");
let artifacts = process.env.PARTS_ARTIFACTS_DIR || "/opt/cursor/artifacts";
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
const REQ = "99999999-9999-4999-8999-999999999999";
const failures = [];
function check(cond, msg) { if (!cond) failures.push(msg); }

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

function seed() {
  return {
    inventory: [
      {
        id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2",
        name: "ZZ Arm",
        part_number: "ZZ-ARM-1",
        barcode: "ZZBC-ARM",
        category: "Arm",
        source: "ZZ",
        qty: 2,
        sell_price: 25,
        buy_price: 8,
        is_active: true,
        show_on_website: true,
        web_description: "ZZ arm"
      },
      {
        id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4",
        name: "ZZ Hose",
        part_number: "ZZ-HOSE-1",
        barcode: "ZZBC-HOSE",
        category: "Fitting/Hose",
        source: "ZZ",
        qty: 1,
        sell_price: 12,
        buy_price: 4,
        is_active: true,
        show_on_website: false
      }
    ],
    profiles: [{ id: USER, full_name: "ZZ Test Staff" }],
    app_settings: [
      { key: "web_storefront_categories", value: '["Arm","Blade","Motor"]' },
      { key: "web_quote_inbox", value: "" }
    ],
    web_quote_requests: [{
      id: REQ,
      name: "ZZ Pat",
      company: "ZZ Marine",
      email: "zz.pat@example.test",
      phone: "555-0100",
      vessel_model: "ZZ Hull",
      serial_number: "ZZ-9",
      tax_exempt_number: "",
      notes: "Need soon",
      status: "new",
      quote_id: null,
      created_at: "2026-12-27T15:00:00Z"
    }],
    web_quote_request_lines: [{
      id: "line-1",
      request_id: REQ,
      line_no: 1,
      inventory_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2",
      part_number: "ZZ-ARM-1",
      qty: 2
    }],
    quotes: [],
    quote_lines: [],
    customers: [],
    invoices: [],
    invoice_lines: [],
    purchase_orders: [],
    purchase_order_lines: [],
    inventory_adjustments: [],
    app_lookups: []
  };
}

async function boot(context, path) {
  const page = await context.newPage();
  await page.addInitScript(init => {
    try { localStorage.setItem("inmar_shift_expires_at", String(Date.now() + 12 * 60 * 60 * 1000)); } catch (e) {}
    const png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    window.QRCode = { toDataURL: () => Promise.resolve(png), toCanvas: () => Promise.resolve() };
    window.Html5Qrcode = function () { this.start = () => Promise.resolve(); this.stop = () => Promise.resolve(); };
    const DB = init.db;
    window.__phoneDb = DB;
    window.__writes = [];
    function rowsOf(state) {
      let rows = (DB[state.table] || []).map(row => Object.assign({}, row));
      for (const f of state.filters) {
        if (f.op === "eq") rows = rows.filter(r => String(r[f.c]) === String(f.v));
        else if (f.op === "in") rows = rows.filter(r => f.v.map(String).includes(String(r[f.c])));
      }
      return rows;
    }
    function query(table) {
      const state = { table, filters: [], single: false };
      const api = {
        select() { state.op = state.op || "select"; return api; },
        insert(payload) { state.op = "insert"; state.payload = payload; return api; },
        update(payload) { state.op = "update"; state.payload = payload; return api; },
        upsert(payload) { state.op = "upsert"; state.payload = payload; return api; },
        delete() { state.op = "delete"; return api; },
        eq(c, v) { state.filters.push({ op: "eq", c, v }); return api; },
        in(c, v) { state.filters.push({ op: "in", c, v }); return api; },
        order() { return api; },
        limit() { return api; },
        maybeSingle() { state.single = true; return api; },
        then(ok, bad) {
          try {
            const tableRows = DB[state.table] || (DB[state.table] = []);
            if (state.op === "update" || state.op === "insert" || state.op === "upsert") {
              window.__writes.push({ table: state.table, op: state.op, payload: state.payload });
            }
            if (state.op === "upsert") {
              const key = state.payload && state.payload.key;
              const live = tableRows.find(r => r.key === key);
              if (live) Object.assign(live, state.payload);
              else tableRows.push(Object.assign({}, state.payload));
              ok({ data: state.payload, error: null });
              return;
            }
            if (state.op === "update") {
              const rows = rowsOf(state);
              rows.forEach(row => {
                const live = tableRows.find(r => r.id === row.id);
                if (live) Object.assign(live, state.payload || {});
              });
              ok({ data: rows, error: null });
              return;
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
        rpc: async (fn, args) => {
          window.__rpcs = window.__rpcs || [];
          window.__rpcs.push({ fn, args });
          if (fn === "shop_make_quote_from_web_request") {
            return { data: { id: "quote-zz-1", number: "Q-S00099", company: "S" }, error: null };
          }
          return { data: [], error: null };
        },
        channel() { return { on() { return this; }, subscribe() { return this; } }; },
        functions: { invoke: async () => ({ data: {}, error: null }) },
        storage: { from() { return { createSignedUrl: async () => ({ data: { signedUrl: png }, error: null }) }; } }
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
  await page.waitForFunction(() => document.body && !document.body.classList.contains("auth-locked"), null, { timeout: 15000 });
  return page;
}

async function main() {
  try {
    mkdirSync(artifacts, { recursive: true });
  } catch (err) {
    if (err && (err.code === "EACCES" || err.code === "EROFS")) {
      artifacts = join(tmpdir(), "parts-inventory-artifacts");
      mkdirSync(artifacts, { recursive: true });
    } else {
      throw err;
    }
  }
  if (!process.env.PARTS_SKIP_BUILD || !existsSync(join(dist, "index.html"))) {
    execFileSync("npm", ["run", "build"], { cwd: root, stdio: "inherit" });
  }
  const server = await serve();
  const origin = "http://127.0.0.1:" + server.address().port;
  const browser = await webkit.launch();
  const context = await browser.newContext({ viewport: { width: 1100, height: 1400 } });
  const page = await boot(context, origin + "/index.html?view=dashboard&zz=1");
  page.on("dialog", dialog => dialog.accept());

  await page.click("#home-webrequests-btn");
  await page.waitForSelector("#webrequests.panel.active");
  await page.waitForSelector(".web-request-row");
  await page.screenshot({ path: artifacts + "/web-requests-list.png", fullPage: true });

  const listText = await page.locator("#webrequests").innerText();
  check(listText.includes("Status: New"), "list shows Status: New");
  check(listText.includes("ZZ Marine"), "list shows the company");
  check(listText.includes("On website") || listText.includes("Not on website"), "category ticks use words");
  check(listText.includes("Arm"), "Arm is on the category checklist");
  check(listText.includes("Fitting/Hose"), "existing categories appear on the checklist");

  await page.locator("#web-category-list input[data-category='Fitting/Hose']").check();
  await page.click("#web-category-save");
  await page.waitForFunction(() => (window.__writes || []).some(row => row.table === "app_settings" && row.payload && row.payload.key === "web_storefront_categories"), null, { timeout: 8000 });
  const saved = await page.evaluate(() => (window.__writes || []).filter(row => row.payload && row.payload.key === "web_storefront_categories").pop());
  check(saved && String(saved.payload.value).includes("Fitting/Hose"), "saving categories writes the setting");

  await page.click(".web-request-row");
  await page.waitForSelector("#web-make-quote");
  const detail = await page.locator("#web-request-detail").innerText();
  check(detail.includes("Status: New"), "detail shows Status: New");
  check(detail.includes("Make draft quote"), "Make draft quote is labeled in words");
  await page.screenshot({ path: artifacts + "/web-request-detail.png", fullPage: true });

  await page.click("#web-make-quote");
  await page.waitForFunction(() => (window.__rpcs || []).some(row => row.fn === "shop_make_quote_from_web_request"), null, { timeout: 8000 });
  const rpc = await page.evaluate(() => (window.__rpcs || []).find(row => row.fn === "shop_make_quote_from_web_request"));
  check(rpc && rpc.args && rpc.args.p_company === "S", "draft quote is In-Mar Systems");

  await browser.close();
  server.close();
  if (failures.length) {
    console.error(failures.join("\n"));
    process.exit(1);
  }
  console.log("web requests UI checks passed");
}

main().catch(err => {
  console.error(err);
  process.exit(1);
});
