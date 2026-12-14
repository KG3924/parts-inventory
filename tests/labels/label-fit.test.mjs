import { createServer } from "node:http";
import { readFileSync, mkdtempSync, writeFileSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { chromium, webkit } from "playwright";

const root = join(fileURLToPath(new URL("../..", import.meta.url)));
const dist = process.env.LABEL_DIST || join(root, "dist");
const qrSource = readFileSync(join(root, "tests/labels/qrcode.js"), "utf8");
const MIME = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".webmanifest": "application/manifest+json", ".svg": "image/svg+xml", ".jpg": "image/jpeg" };

const USER = "88888888-8888-4888-8888-888888888888";
const FLAG_NAME = "Name too long, shorten in Inventory";
const FLAG_PN = "Part # too long, shorten in Inventory";
const TOO_LONG = new Set([200, 400, 800]);

const QR_BOX = {
  preview: { x: 8.67, y: 7.2, w: 91.19, h: 91.19 },
  brother: { x: 7.67, y: 7.2, w: 91.19, h: 91.19 },
  letter: { x: 10.59, y: 54, w: 129.59, h: 129.59 }
};

function sized(len) {
  const seed = " intake manifold bracket coupling series pump housing remote filter ";
  let s = "ZZ";
  while (s.length < len) s += seed;
  return s.slice(0, len);
}

const PARTS = [
  { name: "Rigid Blade with Attachment clip 550", part_number: "1688-001-550", barcode: "ZZBC0" },
  { name: "Rigid Blade with Attachment clip 600", part_number: "1688-001-600", barcode: "ZZBC1" },
  { name: "Rigid Blade with Attachment clip 650", part_number: "1688-001-650", barcode: "ZZBC2" },
  { name: sized(121), part_number: "ZZ-121", barcode: "ZZBC3" },
  { name: sized(76), part_number: "ZZ-076", barcode: "ZZBC4" },
  { name: "ZZ Bolt", part_number: "ZZ-0001", barcode: "ZZBC5" },
  { name: "ZZ Versa Valve Normally Closed", part_number: "VAI-3522-138C-MS3-5135-A024DC", barcode: "ZZBC6" },
  { name: "ZZ" + "A".repeat(43), part_number: "ZZ-" + "P".repeat(37), barcode: "ZZBC7" },
  { name: "ZZ Filter Element for 300/350 units", part_number: "ZZ-FILT300", barcode: "ZZBC8" },
  { name: sized(200), part_number: "ZZ-" + "7".repeat(57), barcode: "ZZBC9" },
  { name: "ZZ Jiggy puppy gyratory piggy jolly query", part_number: "ZZ-DESC01", barcode: "ZZBC10" },
  { name: sized(400), part_number: "ZZ-LONG400", barcode: "ZZBC11" },
  { name: sized(800), part_number: "ZZ-" + "8".repeat(110), barcode: "ZZBC12" }
];

const BY_NAME = new Map(PARTS.map(part => [part.name, part]));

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
    inventory: PARTS.map((part, i) => ({
      id: "12121212-1212-4121-8121-" + String(i).padStart(12, "0"),
      name: part.name,
      part_number: part.part_number,
      barcode: part.barcode,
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
    })),
    profiles: [{ id: USER, full_name: "ZZ Test Staff" }],
    customers: [],
    quotes: [],
    quote_lines: [],
    invoices: [],
    invoice_lines: [],
    purchase_orders: [],
    purchase_order_lines: [],
    app_settings: [],
    inventory_adjustments: [],
    inventory_price_history: [],
    inventory_cost_layers: []
  };
}

const failures = [];
function check(cond, msg) { if (!cond) failures.push(msg); }

function near(actual, expected, tol) {
  return Math.abs(actual - expected) <= tol;
}

function decodeQr(buf) {
  const dir = mkdtempSync(join(tmpdir(), "label-qr-"));
  const file = join(dir, "qr.png");
  writeFileSync(file, buf);
  try {
    return execFileSync("zbarimg", ["-q", "--raw", file], { encoding: "utf8" }).trim();
  } catch (e) {
    const out = (e.stdout ? String(e.stdout) : "") + (e.stderr ? String(e.stderr) : "");
    return out.trim();
  }
}

function pdfPages(buf) {
  const text = Buffer.from(buf).toString("latin1");
  return (text.match(/\/Type\s*\/Page(?![A-Za-z])/g) || []).length;
}

async function boot(context, origin) {
  const page = await context.newPage();
  await page.addInitScript(init => {
    try { localStorage.setItem("inmar_shift_expires_at", String(Date.now() + 12 * 60 * 60 * 1000)); } catch (e) {}
    try { localStorage.setItem("parts-text-size", "100"); } catch (e) {}
    window.Html5Qrcode = function () { this.start = () => Promise.resolve(); this.stop = () => Promise.resolve(); };
    const DB = init.db;
    function rowsOf(state) {
      let rows = (DB[state.table] || []).map(row => Object.assign({}, row));
      for (const f of state.filters) {
        if (f.op === "eq") rows = rows.filter(r => String(r[f.c]) === String(f.v));
        else if (f.op === "in") rows = rows.filter(r => f.v.map(String).includes(String(r[f.c])));
        else if (f.op === "is") rows = rows.filter(r => f.v == null ? r[f.c] == null : r[f.c] === f.v);
        else if (f.op === "not" && f.cmp === "is" && f.v == null) rows = rows.filter(r => r[f.c] != null);
        else if (f.op === "ilike") {
          const needle = String(f.v || "").replace(/%/g, "").toLowerCase();
          rows = rows.filter(r => String(r[f.c] == null ? "" : r[f.c]).toLowerCase().includes(needle));
        }
      }
      if (state.limit) rows = rows.slice(0, state.limit);
      return rows;
    }
    function query(table) {
      const state = { table, filters: [], limit: 0, single: false };
      const api = {
        select() { return api; }, insert() { return api; }, update() { return api; }, delete() { return api; }, upsert() { return api; },
        eq(c, v) { state.filters.push({ op: "eq", c, v }); return api; },
        in(c, v) { state.filters.push({ op: "in", c, v }); return api; },
        is(c, v) { state.filters.push({ op: "is", c, v }); return api; },
        not(c, cmp, v) { state.filters.push({ op: "not", c, cmp, v }); return api; },
        ilike(c, v) { state.filters.push({ op: "ilike", c, v }); return api; },
        gte() { return api; }, lte() { return api; }, lt() { return api; }, gt() { return api; },
        order() { return api; },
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
    const client = {
      auth: {
        getSession: async () => ({ data: { session: { user: { id: init.user } } } }),
        signOut: async () => ({}),
        setSession: async () => ({ data: { session: { user: { id: init.user } } }, error: null })
      },
      from: query,
      rpc: async () => ({ data: null, error: null }),
      channel() { return { on() { return this; }, subscribe() { return this; } }; },
      functions: { invoke: async () => ({ data: {}, error: null }) }
    };
    window.supabase = { createClient: () => client };
  }, { user: USER, db: seed() });
  await page.route("**/*", route => {
    const url = route.request().url();
    if (url.startsWith("http://127.0.0.1") || url.startsWith("http://localhost")) return route.continue();
    if (/\/qrcode(?:\.min)?\.js(?:\?|$)|\/qrcode\/build\/qrcode\.js/.test(url)) {
      return route.fulfill({ status: 200, contentType: "text/javascript", body: qrSource });
    }
    if (/cdn\.jsdelivr\.net|unpkg\.com/.test(url)) {
      return route.fulfill({ status: 200, contentType: "text/javascript", body: "/* local stub */" });
    }
    return route.abort();
  });
  const errors = [];
  page.on("pageerror", err => errors.push(String(err)));
  await page.goto(origin + "/index.html", { waitUntil: "domcontentloaded" });
  await page.waitForFunction(() => document.body && !document.body.classList.contains("auth-locked") && window.InmarShop && InmarShop.inventory && InmarShop.inventory.length >= 13, null, { timeout: 15000 });
  return { page, errors };
}

function collectScript() {
  return (mode) => {
    function textBox(el) {
      const range = document.createRange();
      range.selectNodeContents(el);
      const rects = [...range.getClientRects()].filter(r => r.width > 0.5 && r.height > 0.5);
      if (!rects.length) return null;
      return {
        left: Math.min(...rects.map(r => r.left)),
        right: Math.max(...rects.map(r => r.right)),
        top: Math.min(...rects.map(r => r.top)),
        bottom: Math.max(...rects.map(r => r.bottom)),
        lines: rects.length
      };
    }
    function drawnNameBottom(name, nameBox) {
      const range = document.createRange();
      range.selectNodeContents(name);
      const rects = [...range.getClientRects()].filter(r => r.width > 0.5 && r.height > 0.5);
      if (!rects.length) return null;
      let bottom = Math.max(...rects.map(r => r.bottom));
      let node = name;
      const frame = name.closest(".plabel, .blabel, .dk1201-preview");
      while (node && node !== frame) {
        const oy = getComputedStyle(node).overflowY;
        if (oy === "hidden" || oy === "clip" || oy === "scroll" || oy === "auto") {
          bottom = Math.min(bottom, node.getBoundingClientRect().bottom);
        }
        node = node.parentElement;
      }
      if (nameBox && nameBox !== name) {
        const oy = getComputedStyle(nameBox).overflowY;
        if (oy === "hidden" || oy === "clip" || oy === "scroll" || oy === "auto") {
          bottom = Math.min(bottom, nameBox.getBoundingClientRect().bottom);
        }
      }
      return bottom;
    }
    function clipInfo(el) {
      const s = getComputedStyle(el);
      return {
        overflow: s.overflow,
        textOverflow: s.textOverflow,
        whiteSpace: s.whiteSpace,
        clamp: s.webkitLineClamp || s.getPropertyValue("-webkit-line-clamp") || "none",
        fontSize: parseFloat(s.fontSize),
        lineHeight: parseFloat(s.lineHeight),
        fontFamily: s.fontFamily
      };
    }
    let labels = [];
    if (mode === "preview") labels = [...document.querySelectorAll(".dk1201-preview")];
    else {
      const mount = document.querySelector("#print-sheet .print-sheet-scroll > div");
      const root = mount && mount.shadowRoot;
      if (!root) return [];
      const sel = mode === "letter" ? ".plabel" : ".blabel";
      labels = [...root.querySelectorAll(sel)].filter(el => getComputedStyle(el).visibility !== "hidden");
    }
    return labels.map(label => {
      const name = label.querySelector(".dk-name, .n");
      const pn = label.querySelector(".p");
      const nameBox = name.closest(".dk-name-box") || name;
      const img = label.querySelector("img");
      const frame = label.getBoundingClientRect();
      const nb = nameBox.getBoundingClientRect();
      const pb = pn.getBoundingClientRect();
      const ib = img ? img.getBoundingClientRect() : null;
      const notes = [];
      let sib = label.nextElementSibling;
      while (sib && sib.classList && sib.classList.contains("label-fit-flag")) {
        notes.push(sib.textContent);
        sib = sib.nextElementSibling;
      }
      const sheet = label.getRootNode();
      return {
        name: name.textContent,
        pn: pn.textContent,
        notes,
        fitName: label.dataset.fitName || "",
        fitPn: label.dataset.fitPn || "",
        nameStyle: clipInfo(name),
        pnStyle: clipInfo(pn),
        nameBox: { w: nameBox.clientWidth, h: nameBox.clientHeight, sw: nameBox.scrollWidth, sh: nameBox.scrollHeight, top: nb.top, bottom: nb.bottom, height: nb.height },
        pnBox: { w: pn.clientWidth, h: pn.clientHeight, sw: pn.scrollWidth, sh: pn.scrollHeight, top: pb.top, bottom: pb.bottom },
        nameText: textBox(name),
        pnText: textBox(pn),
        drawnNameBottom: drawnNameBottom(name, nameBox),
        frame: { left: frame.left, right: frame.right, top: frame.top, bottom: frame.bottom },
        qr: ib ? { x: ib.x - frame.x, y: ib.y - frame.y, w: ib.width, h: ib.height } : null,
        flagInside: !!label.querySelector(".label-fit-flag"),
        sheetFlags: sheet && sheet.querySelectorAll ? sheet.querySelectorAll(".label-fit-flag").length : 0
      };
    });
  };
}

function cellWidth(rows) {
  const row = rows && rows[0];
  if (!row) return 0;
  return row.frame.right - row.frame.left;
}

function assertLabels(rows, view, previewSizes) {
  check(rows.length === PARTS.length, view + " count " + rows.length);
  const sizes = new Map();
  for (const row of rows) {
    const part = BY_NAME.get(row.name);
    const tag = view + " " + (part ? part.barcode : row.name.slice(0, 24));
    check(!!part, tag + " unknown name");
    if (!part) continue;
    check(row.name === part.name, tag + " name sliced");
    check(row.pn === part.part_number, tag + " pn sliced " + row.pn);
    check(!row.name.includes("…") && !row.name.includes("...") && !row.pn.includes("…") && !row.pn.includes("..."), tag + " ellipsis");
    for (const [which, style] of [["name", row.nameStyle], ["pn", row.pnStyle]]) {
      const letterNameClip = view.startsWith("letter") && which === "name";
      if (!letterNameClip) check(style.overflow !== "hidden", tag + " " + which + " overflow " + style.overflow);
      check(style.textOverflow !== "ellipsis", tag + " " + which + " text-overflow");
      check(style.whiteSpace !== "nowrap", tag + " " + which + " nowrap");
      check(style.clamp === "none" || style.clamp === "" || style.clamp === "unset", tag + " " + which + " clamp " + style.clamp);
      check(style.fontSize >= 10 - 0.01, tag + " " + which + " size " + style.fontSize);
    }
    const tooLong = TOO_LONG.has(part.name.length);
    if (!tooLong) {
      check(row.nameBox.sw <= row.nameBox.w + 1 && row.nameBox.sh <= row.nameBox.h + 1, tag + " name box scroll " + row.nameBox.sw + "/" + row.nameBox.w + " " + row.nameBox.sh + "/" + row.nameBox.h);
      check(row.pnBox.sw <= row.pnBox.w + 1 && row.pnBox.sh <= row.pnBox.h + 1, tag + " pn box scroll " + row.pnBox.sw + "/" + row.pnBox.w + " " + row.pnBox.sh + "/" + row.pnBox.h);
    } else {
      check(row.nameBox.sw <= row.nameBox.w + 1, tag + " name box width " + row.nameBox.sw + "/" + row.nameBox.w);
    }
    check(row.nameBox.bottom <= row.pnBox.top + 0.5, tag + " name covers pn " + row.nameBox.bottom.toFixed(2) + ">" + row.pnBox.top.toFixed(2));
    const textPast = row.nameText && row.nameText.bottom > row.nameBox.bottom + 0.5;
    if (textPast) {
      const lh = row.nameStyle.lineHeight;
      const lines = Math.max(1, Math.round(row.nameBox.height / lh));
      check(Math.abs(row.nameBox.height - lines * lh) <= 0.5, tag + " partial line " + row.nameBox.height + " lh " + lh);
    } else if (row.nameText && row.pnText) {
      const frame = row.frame;
      for (const box of [row.nameText, row.pnText]) {
        check(box.left >= frame.left - 0.5 && box.right <= frame.right + 0.5 && box.top >= frame.top - 0.5 && box.bottom <= frame.bottom + 0.5, tag + " text outside frame");
      }
      check(row.nameText.bottom <= row.nameBox.bottom + 0.5, tag + " descender cut " + row.nameText.bottom.toFixed(2) + ">" + row.nameBox.bottom.toFixed(2));
    } else {
      check(false, tag + " missing text box");
    }
    if (part.name.length >= 400 && (view === "preview" || view.startsWith("brother"))) {
      check(textPast, tag + " long name was not cut");
    }
    if (part.name.length >= 400) {
      check(row.drawnNameBottom != null && row.drawnNameBottom <= row.pnBox.top + 0.5, tag + " drawn name over pn " + (row.drawnNameBottom == null ? "none" : row.drawnNameBottom.toFixed(2)) + " > " + row.pnBox.top.toFixed(2));
    }
    if (part.name.startsWith("Rigid Blade with Attachment clip 550") && view !== "letter-print") {
      check(row.nameText && row.nameText.lines >= 2, tag + " did not wrap");
    }
    if ((part.part_number.length === 29 || part.part_number.length === 60) && view !== "letter-print") {
      check(row.pnText && row.pnText.lines >= 2, tag + " pn lines " + (row.pnText && row.pnText.lines));
    }
    if (part.part_number.length === 29 && view.startsWith("letter")) {
      check(row.pn === part.part_number, tag + " pn not full");
    }
    if (part.name.length === 121 && (view === "preview" || view.startsWith("brother"))) {
      check(Math.abs(row.nameStyle.fontSize - 10.9) <= 1.2, tag + " 121px " + row.nameStyle.fontSize);
      check(!row.notes.includes(FLAG_NAME), tag + " 121 flagged");
    }
    if (part.name.length === 200 && (view === "preview" || view.startsWith("brother"))) {
      check(row.nameStyle.fontSize <= 10.5, tag + " 200px " + row.nameStyle.fontSize);
    }
    if (part.name === "ZZ Jiggy puppy gyratory piggy jolly query") {
      check(!textPast, tag + " descenders clipped");
    }
    check(!row.flagInside, tag + " flag inside label");
    if (view !== "preview") check(row.sheetFlags === 0, tag + " print flag " + row.sheetFlags);
    const expect = QR_BOX[view.startsWith("brother") ? "brother" : view.startsWith("letter") ? "letter" : "preview"];
    check(row.qr && near(row.qr.x, expect.x, 0.05) && near(row.qr.y, expect.y, 0.05) && near(row.qr.w, expect.w, 0.05) && near(row.qr.h, expect.h, 0.05), tag + " qr box " + (row.qr ? [row.qr.x, row.qr.y, row.qr.w, row.qr.h].map(n => n.toFixed(2)).join(",") : "none"));
    sizes.set(part.barcode, { name: row.nameStyle.fontSize, pn: row.pnStyle.fontSize });
    if (view === "preview") {
      const nameFlag = row.notes.includes(FLAG_NAME);
      check(nameFlag === tooLong, tag + " name flag " + row.notes.join(" | "));
      if (nameFlag) check(row.notes.some(note => note === FLAG_NAME), tag + " name flag wording");
      if (row.notes.includes(FLAG_PN)) check(row.notes.some(note => note === FLAG_PN), tag + " pn flag wording");
      if (part.part_number.length !== 113) check(!row.notes.includes(FLAG_PN), tag + " unexpected pn flag");
    }
  }
  if (view === "brother-print" && previewSizes) {
    for (const [barcode, size] of sizes) {
      const prev = previewSizes.get(barcode);
      if (!prev) continue;
      check(Math.abs(size.name - prev.name) <= 0.5, view + " " + barcode + " name " + size.name + " vs " + prev.name);
      check(Math.abs(size.pn - prev.pn) <= 0.5, view + " " + barcode + " pn " + size.pn + " vs " + prev.pn);
    }
  }
  return sizes;
}

async function checkQrImages(page, selector, view) {
  const labels = page.locator(selector);
  const count = await labels.count();
  check(count === PARTS.length, view + " qr imgs " + count);
  for (let i = 0; i < count; i++) {
    const label = labels.nth(i);
    const name = await label.locator(".dk-name, .n").evaluate(el => el.textContent);
    const part = BY_NAME.get(name);
    const img = label.locator("img");
    await img.evaluate(el => {
      const frame = el.closest(".dk1201-preview, .blabel, .plabel") || el;
      frame.scrollIntoView({ block: "center", inline: "center" });
    });
    const buf = await img.screenshot({ type: "png", animations: "disabled" });
    const decoded = decodeQr(buf);
    let key = "";
    try { key = new URL(decoded).searchParams.get("p") || ""; } catch (e) { key = ""; }
    check(part && key === part.barcode, view + " zbar " + (part && part.barcode) + " got " + decoded.slice(0, 180));
  }
}

async function openPrint(page, which) {
  await page.evaluate(kind => {
    if (kind === "brother") printLabelsBrother();
    else printLabelsPaper();
  }, which);
  await page.waitForFunction(() => {
    const buttons = [...document.querySelectorAll("#print-sheet button")];
    return buttons.some(b => b.textContent === "Print" && !b.disabled);
  }, null, { timeout: 20000 });
}

async function run(browserType, name) {
  const browser = await browserType.launch();
  const context = await browser.newContext({ viewport: { width: 1100, height: 900 }, deviceScaleFactor: 4 });
  const server = await serve();
  const origin = "http://127.0.0.1:" + server.address().port;
  try {
    const { page, errors } = await boot(context, origin);
    check(errors.length === 0, name + " pageerror " + errors.join(" | "));
    await page.evaluate(() => { if (window.showPanel) window.showPanel("labels"); });
    const before = await page.evaluate(() => [...document.querySelectorAll("#labels .hint")].map(el => el.textContent).join("\n"));
    check(!before.includes("≤ 32") && !before.includes("≤ 22"), name + " old hint still on page");
    check(before.includes("The full name always prints; a long name prints smaller."), name + " page hint");
    await page.click("#labels button:text('Select All Visible')");
    await page.click("#labels button:text('Generate preview')");
    await page.waitForFunction(() => {
      const labels = [...document.querySelectorAll(".dk1201-preview")];
      const imgs = labels.map(el => el.querySelector("img"));
      return labels.length === 13 && labels.every(el => el.dataset.fitName) && imgs.every(img => img && img.complete && img.naturalWidth > 0);
    }, null, { timeout: 20000 });
    const hint = await page.locator("#batch-label-preview").innerText();
    check(hint.includes("Actual size") && hint.includes("Brother DK-1201") && hint.includes("3.5"), name + " preview lead");
    check(hint.includes("the full name and part # always print; a long name prints smaller (never below 10px). A note under a label means the name is too long to read well: shorten it in Inventory."), name + " preview hint");
    check(!hint.includes("≤ 32") && !hint.includes("≤ 22"), name + " old preview hint");
    const preview = await page.evaluate(collectScript(), "preview");
    const previewSizes = assertLabels(preview, "preview");
    const long121 = preview.find(r => r.name.length === 121);
    const long200 = preview.find(r => r.name.length === 200);
    console.log(name, "121px", long121 && long121.nameStyle.fontSize, "200px", long200 && long200.nameStyle.fontSize);
    await checkQrImages(page, ".dk1201-preview", name + " preview");

    await openPrint(page, "brother");
    const brotherPage = await page.locator("#print-sheet-page").textContent();
    check(brotherPage.includes("3.5in 1.1in"), name + " brother @page " + brotherPage);
    const brotherScreen = await page.evaluate(collectScript(), "brother");
    assertLabels(brotherScreen, "brother-screen", previewSizes);
    await checkQrImages(page, ".blabel", name + " brother-screen");
    await page.emulateMedia({ media: "print" });
    const brotherPrint = await page.evaluate(collectScript(), "brother");
    assertLabels(brotherPrint, "brother-print", previewSizes);
    await checkQrImages(page, ".blabel", name + " brother-print");
    if (name === "chromium") {
      const pdf = await page.pdf({ preferCSSPageSize: true, printBackground: true });
      const pages = pdfPages(pdf);
      check(pages === PARTS.length, name + " brother pages " + pages);
    }
    await page.emulateMedia({ media: "screen" });
    await page.evaluate(() => window.closePrintSheet());

    await openPrint(page, "paper");
    const letterPage = await page.locator("#print-sheet-page").textContent();
    check(/size:\s*letter/.test(letterPage), name + " letter @page " + letterPage);
    const letterScreen = await page.evaluate(collectScript(), "letter");
    console.log(name, "letter screen cell", cellWidth(letterScreen));
    assertLabels(letterScreen, "letter-screen", previewSizes);
    await page.emulateMedia({ media: "print" });
    const letterPrint = await page.evaluate(collectScript(), "letter");
    console.log(name, "letter print cell", cellWidth(letterPrint));
    assertLabels(letterPrint, "letter-print", previewSizes);
    await checkQrImages(page, ".plabel:visible", name + " letter");
    if (name === "chromium") {
      const pdf = await page.pdf({ preferCSSPageSize: true, printBackground: true });
      const pages = pdfPages(pdf);
      check(pages === Math.ceil(PARTS.length / 8), name + " letter pages " + pages);
    }
    await page.evaluate(async () => {
      const mount = document.querySelector("#print-sheet .print-sheet-scroll > div");
      const root = mount.shadowRoot;
      const wrap = root.querySelector(".doc-wrap");
      const gap = 0.1 * 96;
      wrap.style.width = (364 * 2 + gap) + "px";
      wrap.style.maxWidth = "none";
      await window.prepareLabelSheet(root);
    });
    const letterReal = await page.evaluate(collectScript(), "letter");
    const realW = cellWidth(letterReal);
    console.log(name, "letter real cell", realW);
    check(Math.abs(realW - 364) <= 12, name + " letter real cell " + realW);
    assertLabels(letterReal, "letter-real", previewSizes);
    await page.emulateMedia({ media: "screen" });
    await page.evaluate(() => window.closePrintSheet());
    console.log(name, "failures so far", failures.length);
  } finally {
    await browser.close();
    server.close();
  }
}

async function main() {
  for (const part of PARTS) {
    if (part.barcode === "ZZBC3") check(part.name.length === 121, "121 len " + part.name.length);
    if (part.barcode === "ZZBC4") check(part.name.length === 76, "76 len " + part.name.length);
    if (part.barcode === "ZZBC6") check(part.part_number.length === 29, "29 len " + part.part_number.length);
    if (part.barcode === "ZZBC9") check(part.name.length === 200 && part.part_number.length === 60, "200/60");
    if (part.barcode === "ZZBC11") check(part.name.length === 400, "400");
    if (part.barcode === "ZZBC12") check(part.name.length === 800 && part.part_number.length === 113, "800/113");
  }
  const serverCheck = await serve();
  serverCheck.close();
  const which = process.env.LABEL_BROWSER || "both";
  if (which !== "chromium") await run(webkit, "webkit");
  if (which !== "webkit") await run(chromium, "chromium");
  if (failures.length) {
    console.error(failures.length + " label checks failed");
    failures.slice(0, 80).forEach(f => console.error("FAIL", f));
    if (failures.length > 80) console.error("… " + (failures.length - 80) + " more");
    process.exit(1);
  }
  console.log("label checks passed");
}

main().catch(err => { console.error(err); process.exit(1); });
