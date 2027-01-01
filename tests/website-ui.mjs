import { createServer } from "node:http";
import { readFileSync, mkdirSync, writeFileSync, existsSync } from "node:fs";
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
  const base = (id, name, part, category, extra) => Object.assign({
    id,
    name,
    part_number: part,
    barcode: "ZZBC-" + part,
    category,
    source: "ZZ",
    qty: 2,
    qty_used: 0,
    sell_price: 20,
    buy_price: 8,
    location: "ZZ-A1",
    area: "Parts Room",
    notes: "ZZ internal note",
    open_order: false,
    reorder_level: 0,
    exclude_from_valuation: false,
    list_price: 10,
    vendor_part_number: "",
    is_active: true,
    inactive_at: null,
    inactive_by: null,
    show_on_website: false,
    show_photo_on_website: false,
    web_description: null,
    web_fits: null,
    web_lead_time: null,
    web_photo_path: null,
    updated_at: "2026-12-22T13:42:00Z",
    updated_by: "ZZ Test Staff"
  }, extra || {});
  return {
    inventory: [
      base("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1", "ZZ Blade 10in", "ZZ-BLADE-10", "Blade"),
      base("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2", "ZZ Arm", "ZZ-ARM-1", "Arm"),
      base("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3", "ZZ Motor 24V", "ZZ-MOTOR-24", "Motor", {
        show_on_website: true,
        web_description: null
      }),
      base("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4", "ZZ Hose", "ZZ-HOSE-1", "Fitting/Hose")
    ],
    profiles: [{ id: USER, full_name: "ZZ Test Staff" }],
    customers: [],
    quotes: [],
    quote_lines: [],
    invoices: [],
    invoice_lines: [],
    purchase_orders: [],
    purchase_order_lines: [],
    inventory_adjustments: [],
    app_settings: [],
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
    function rowsOf(state) {
      let rows = (DB[state.table] || []).map(row => Object.assign({}, row));
      for (const f of state.filters) {
        if (f.op === "eq") rows = rows.filter(r => String(r[f.c]) === String(f.v));
        else if (f.op === "neq") rows = rows.filter(r => String(r[f.c]) !== String(f.v));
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
        eq(c, v) { state.filters.push({ op: "eq", c, v }); return api; },
        neq(c, v) { state.filters.push({ op: "neq", c, v }); return api; },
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
            const tableRows = DB[state.table] || (DB[state.table] = []);
            if (state.op === "update" || state.op === "insert") {
              window.__writes = window.__writes || [];
              window.__writes.push({ table: state.table, op: state.op, payload: Object.assign({}, state.payload || {}) });
            }
            if (state.op === "update") {
              const rows = rowsOf(state);
              rows.forEach(row => {
                const live = tableRows.find(r => r.id === row.id);
                if (live) Object.assign(live, state.payload || {});
              });
              ok({ data: state.single ? (rows[0] || null) : rows.map(row => ({ id: row.id })), error: null });
              return;
            }
            if (state.op === "insert") {
              const added = Object.assign({
                id: "ins-" + (tableRows.length + 1),
                show_on_website: false,
                show_photo_on_website: false,
                web_description: null,
                web_fits: null,
                web_lead_time: null,
                web_photo_path: null
              }, state.payload || {});
              if (!Object.prototype.hasOwnProperty.call(state.payload || {}, "show_on_website")) added.show_on_website = false;
              if (!Object.prototype.hasOwnProperty.call(state.payload || {}, "show_photo_on_website")) added.show_photo_on_website = false;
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
    window.supabase = {
      createClient: () => ({
        auth: {
          getSession: async () => ({ data: { session: { user: { id: init.user } } } }),
          signOut: async () => ({}),
          setSession: async () => ({ data: { session: { user: { id: init.user } } }, error: null })
        },
        from: query,
        rpc: async () => ({ data: [], error: null }),
        channel() { return { on() { return this; }, subscribe() { return this; } }; },
        functions: { invoke: async () => ({ data: {}, error: null }) },
        storage: {
          from() {
            return {
              upload: async (path, file, opts) => {
                window.__uploads = window.__uploads || [];
                window.__uploads.push({ path, type: file && file.type, size: file && file.size, opts: opts || {} });
                return { data: { path }, error: null };
              },
              remove: async () => ({ data: [], error: null }),
              createSignedUrl: async () => ({ data: { signedUrl: png }, error: null })
            };
          }
        }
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
  await page.waitForFunction(() => document.body && !document.body.classList.contains("auth-locked") && document.querySelectorAll("#inventory-body tr").length >= 3, null, { timeout: 15000 });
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
  const page = await boot(context, origin + "/index.html?view=inventory");
  page.on("dialog", dialog => dialog.accept());

  await page.evaluate(() => window.showPanel("inventory"));
  await page.waitForTimeout(200);

  const defaults = await page.evaluate(() => {
    const rows = window.InmarShop.inventory || [];
    return {
      flags: rows.map(row => row.part_number + ":" + String(row.show_on_website)),
      labels: [...document.querySelectorAll("#inventory-body .badge")].map(n => n.textContent),
      websiteChips: [...document.querySelectorAll("#website-filters button")].map(n => n.textContent)
    };
  });
  check(defaults.flags.includes("ZZ-BLADE-10:false") && defaults.flags.includes("ZZ-ARM-1:false"), "seed flags start off " + defaults.flags.join(","));
  check(defaults.websiteChips.join("|") === "All|On website|Not on website", "website chips " + defaults.websiteChips.join("|"));
  check(defaults.labels.includes("On website"), "ticked part shows On website");
  check(defaults.labels.includes("Missing web description"), "missing description warning");

  await page.locator("#inventory-body tr").filter({ hasText: "ZZ Motor 24V" }).scrollIntoViewIfNeeded();
  await page.screenshot({ path: join(artifacts, "website-filter-and-label.png"), fullPage: false });

  await page.click("#website-filters button:nth-child(2)");
  await page.waitForTimeout(150);
  const onOnly = await page.evaluate(() => [...document.querySelectorAll("#inventory-body .item-title")].map(n => n.textContent));
  check(onOnly.length === 1 && onOnly[0] === "ZZ Motor 24V", "On website filter " + onOnly.join(","));

  await page.click("#website-filters button:nth-child(3)");
  await page.waitForTimeout(150);
  const offOnly = await page.evaluate(() => [...document.querySelectorAll("#inventory-body .item-title")].map(n => n.textContent));
  check(offOnly.includes("ZZ Blade 10in") && offOnly.includes("ZZ Arm") && !offOnly.includes("ZZ Motor 24V"), "Not on website filter " + offOnly.join(","));

  await page.click("#website-filters button:nth-child(1)");
  await page.evaluate(() => {
    const chip = [...document.querySelectorAll("#category-filters button")].find(btn => btn.textContent === "Arm");
    if (chip) chip.click();
  });
  await page.waitForTimeout(150);
  await page.click("#website-select-btn");
  await page.waitForTimeout(100);
  await page.click("#website-select-all");
  await page.locator("#inventory-body tr").filter({ hasText: "ZZ Arm" }).scrollIntoViewIfNeeded();
  await page.screenshot({ path: join(artifacts, "website-bulk-tick.png"), fullPage: false });
  await page.click("#website-bulk-on");
  await page.waitForTimeout(400);
  const afterBulk = await page.evaluate(() => {
    const arm = (window.__phoneDb.inventory || []).find(row => row.part_number === "ZZ-ARM-1");
    const writes = (window.__writes || []).filter(row => row.table === "inventory" && row.op === "update");
    return { on: !!(arm && arm.show_on_website), writes };
  });
  check(afterBulk.on, "bulk tick turned ZZ Arm on");
  check(afterBulk.writes.some(row => row.payload && row.payload.show_on_website === true), "bulk write set show_on_website true");

  await page.evaluate(() => {
    const chip = [...document.querySelectorAll("#category-filters button")].find(btn => btn.textContent === "All");
    if (chip) chip.click();
  });
  await page.waitForTimeout(100);
  await page.evaluate(() => {
    const row = [...document.querySelectorAll("#inventory-body tr")].find(tr => (tr.textContent || "").includes("ZZ Blade 10in"));
    const edit = row && [...row.querySelectorAll("button")].find(btn => btn.textContent === "Edit");
    if (edit) edit.click();
  });
  await page.waitForTimeout(200);
  const editState = await page.evaluate(() => ({
    title: document.getElementById("form-title").textContent,
    checked: document.getElementById("item-show-on-website").checked,
    wrapHidden: document.getElementById("item-website-wrap").hidden,
    desc: document.getElementById("item-web-description").value,
    notes: document.getElementById("item-notes").value
  }));
  check(editState.title === "Edit Part" && editState.wrapHidden === false, "edit shows website fields");
  check(editState.checked === false, "edit checkbox starts off for ZZ Blade");
  const noPhotoTick = await page.evaluate(() => {
    const box = document.getElementById("item-show-photo-on-website");
    const hint = document.getElementById("item-show-photo-hint");
    return { disabled: !!(box && box.disabled), checked: !!(box && box.checked), hint: hint ? hint.textContent : "" };
  });
  check(noPhotoTick.disabled === true && noPhotoTick.checked === false && /Add a photo first/.test(noPhotoTick.hint), "photo website tick greyed out without a photo " + JSON.stringify(noPhotoTick));
  check(editState.notes === "ZZ internal note", "internal notes stay separate");
  await page.locator("#form-title").scrollIntoViewIfNeeded();
  await page.screenshot({ path: join(artifacts, "website-edit-screen.png"), fullPage: false });
  await page.check("#item-show-on-website");
  await page.waitForTimeout(50);
  const warn = await page.evaluate(() => {
    const hint = document.getElementById("item-web-ready-hint");
    return { hidden: hint.hidden, text: hint.textContent };
  });
  check(warn.hidden === false && warn.text === "Missing web description", "edit warning " + JSON.stringify(warn));
  await page.locator("#item-web-photo-take").scrollIntoViewIfNeeded();
  await page.screenshot({ path: join(artifacts, "website-edit-missing-description.png"), fullPage: false });

  const photoUi = await page.evaluate(() => ({
    take: (document.getElementById("item-web-photo-take") || {}).textContent || "",
    library: (document.getElementById("item-web-photo-choose") || {}).textContent || "",
    cameraCapture: (document.getElementById("item-web-photo-camera") || {}).getAttribute("capture") || "",
    cameraAccept: (document.getElementById("item-web-photo-camera") || {}).getAttribute("accept") || "",
    libraryAccept: (document.getElementById("item-web-photo-library") || {}).getAttribute("accept") || ""
  }));
  check(photoUi.take === "Take photo" && photoUi.library === "Choose from library", "photo pick buttons " + JSON.stringify(photoUi));
  check(photoUi.cameraCapture === "environment" && photoUi.cameraAccept === "image/*" && photoUi.libraryAccept === "image/*", "phone camera and library inputs " + JSON.stringify(photoUi));
  const photoPath = "/tmp/zz-part-photo.png";
  writeFileSync(photoPath, Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==", "base64"));
  await page.setInputFiles("#item-web-photo-library", photoPath);
  await page.waitForTimeout(300);
  const afterPick = await page.evaluate(() => {
    const img = document.getElementById("item-web-photo-preview");
    return {
      thumb: !!(img && !img.hidden && img.getAttribute("src")),
      replace: (document.getElementById("item-web-photo-replace") || {}).textContent || "",
      remove: (document.getElementById("item-web-photo-clear") || {}).textContent || "",
      editHidden: document.getElementById("item-web-photo-edit") && document.getElementById("item-web-photo-edit").hidden
    };
  });
  check(afterPick.thumb && afterPick.editHidden === false && afterPick.replace === "Replace" && afterPick.remove === "Remove", "thumbnail replace remove " + JSON.stringify(afterPick));
  const photoTick = await page.evaluate(() => {
    const box = document.getElementById("item-show-photo-on-website");
    const hint = document.getElementById("item-show-photo-hint");
    return { disabled: !!(box && box.disabled), checked: !!(box && box.checked), hint: hint ? hint.textContent : "" };
  });
  check(photoTick.disabled === false && photoTick.checked === false, "photo website tick enabled and off " + JSON.stringify(photoTick));
  await page.check("#item-show-photo-on-website");
  if (afterPick.thumb) {
    await page.locator("#item-web-photo-replace").scrollIntoViewIfNeeded();
    await page.screenshot({ path: join(artifacts, "website-photo-thumbnail.png"), fullPage: false });
  } else {
    await page.locator("#item-web-photo-wrap").scrollIntoViewIfNeeded();
    await page.screenshot({ path: join(artifacts, "website-photo-thumbnail.png"), fullPage: false });
    const status = await page.evaluate(() => (document.getElementById("status") || {}).textContent || "");
    check(false, "photo status " + status);
  }

  await page.fill("#item-web-description", "ZZ customer blade");
  await page.fill("#item-web-fits", "ZZ Wiper 24V");
  await page.fill("#item-web-lead-time", "4 weeks");
  await page.click("#item-save-btn");
  await page.waitForTimeout(500);
  const saved = await page.evaluate(() => {
    const row = (window.__phoneDb.inventory || []).find(item => item.part_number === "ZZ-BLADE-10");
    return row || {};
  });
  check(saved.show_on_website === true, "save kept the tick");
  check(saved.web_description === "ZZ customer blade", "save wrote web description");
  check(saved.web_fits === "ZZ Wiper 24V", "save wrote fits");
  check(saved.web_lead_time === "4 weeks", "save wrote lead time");
  check(saved.notes === "ZZ internal note", "save left internal notes");
  const uploaded = await page.evaluate(() => window.__uploads || []);
  check(saved.web_photo_path && String(saved.web_photo_path).endsWith("/photo.jpg"), "save stored private photo path " + saved.web_photo_path);
  check(uploaded.some(row => row.type === "image/jpeg" && String(row.path).endsWith("/photo.jpg")), "upload used compressed jpeg " + JSON.stringify(uploaded));
  check(saved.show_photo_on_website === true, "save kept show photo on website");

  await page.evaluate(() => window.showPanel("inventory"));
  await page.click("#add-part-btn");
  await page.waitForTimeout(150);
  const addState = await page.evaluate(() => ({
    checked: document.getElementById("item-show-on-website") && document.getElementById("item-show-on-website").checked,
    wrapHidden: document.getElementById("item-website-wrap") && document.getElementById("item-website-wrap").hidden
  }));
  check(addState.wrapHidden === false && addState.checked === false, "new part checkbox starts off");
  await page.locator("#item-website-wrap").scrollIntoViewIfNeeded();
  await page.screenshot({ path: join(artifacts, "website-add-default-off.png"), fullPage: false });

  await browser.close();
  server.close();
  if (failures.length) {
    failures.forEach(msg => console.error("FAIL", msg));
    process.exit(1);
  }
  console.log("website UI checks passed");
}

main().catch(err => {
  console.error(err);
  process.exit(1);
});
