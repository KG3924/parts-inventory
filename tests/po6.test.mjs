import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const read = (rel) => readFileSync(join(root, rel), "utf8");

const store = new Map();
globalThis.localStorage = {
  getItem: (k) => (store.has(k) ? store.get(k) : null),
  setItem: (k, v) => store.set(k, String(v)),
  removeItem: (k) => store.delete(k)
};
function fakeEl(id) {
  return {
    id,
    value: "",
    hidden: false,
    disabled: false,
    readOnly: false,
    textContent: "",
    innerHTML: "",
    dataset: {},
    style: {},
    classList: { toggle() {}, add() {}, remove() {}, contains() { return false; } },
    addEventListener() {},
    removeEventListener() {},
    setAttribute() {},
    getAttribute() { return ""; },
    appendChild() {},
    focus() {},
    querySelector() { return null; },
    querySelectorAll() { return []; }
  };
}
const els = new Map();
globalThis.document = {
  getElementById(id) {
    if (id === "find-q-label") {
      if (!els.has(id)) els.set(id, fakeEl(id));
      return els.get(id);
    }
    return null;
  },
  addEventListener() {},
  removeEventListener() {},
  createElement: () => fakeEl("x"),
  documentElement: { classList: { add() {}, remove() {}, contains() { return false; } } },
  body: { classList: { add() {}, remove() {}, contains() { return false; } }, appendChild() {}, innerText: "" },
  head: { appendChild() {} },
  querySelector() { return null; },
  querySelectorAll() { return []; }
};
globalThis.window = globalThis;

const { linkPickerPlan, loadLinkPicker, linkPickerHtml, poLineCardHtml, poLinkFromPicker, poPrintHtml } = await import("../src/po.js");
const { findSearchLabel, installQuote } = await import("../src/quote.js");
installQuote();
const { lineCardsHtml } = await import("../src/line-cards.js");
const { splitLabelCss } = await import("../src/label-css.js");
const { safePdfName, pdfPageBreaks, deliverPdfFile, cleanupShareState, makePdfBlob, PDF_MAKE_FAIL, PDF_SHARE_FAIL, PDF_STANDALONE_HINT, PDF_READY, canvasLooksBlank, rejectBlankPage, removeDraftStamps, stripDraftStamp } = await import("../src/pdf-share.js");
const { documentFrameCss } = await import("../src/print-sheet.js");

const Q = "11111111-1111-4111-8111-111111111111";
const Q2 = "22222222-2222-4222-8222-222222222222";
const I = "33333333-3333-4333-8333-333333333333";
const quote = { id: Q, number: "Q-0042", status: "sent" };
const invoice = { id: I, number: "I-0007", status: "approved", quote_id: Q, quote_number: "Q-0042", quote_status: "sent" };

function esc(s) {
  return String(s == null ? "" : s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

test("linkPickerPlan follows the server link rule", () => {
  const inv = linkPickerPlan("invoice", quote, null);
  assert.equal(inv.sections.length, 2);
  assert.equal(inv.sections[0].quoteId, Q);
  assert.equal(inv.sections[1].quoteId, null);
  assert.equal(inv.sections[1].heading, "Invoices with no quote");
  assert.equal(inv.sections[1].tag, "no quote");
  assert.equal(inv.sections[0].limit, 50);
  assert.equal(inv.sections[1].limit, 50);
  assert.ok(!inv.sections.some(s => s.quoteId && s.quoteId !== Q));
  assert.match(inv.emptyMessage, /No approved invoice for Q-0042 yet/);

  const only = linkPickerPlan("quote", null, invoice);
  assert.equal(only.sections.length, 1);
  assert.equal(only.sections[0].id, Q);

  const anyQuote = linkPickerPlan("quote", null, { id: I, number: "I-0008", status: "approved", quote_id: null });
  assert.deepEqual(anyQuote.sections[0].statuses, ["draft", "sent", "accepted"]);
  assert.equal(anyQuote.sections[0].id, undefined);

  const wideInv = linkPickerPlan("invoice", null, null);
  assert.equal(wideInv.sections.length, 1);
  assert.equal(Object.prototype.hasOwnProperty.call(wideInv.sections[0], "quoteId"), false);
  const wideQuote = linkPickerPlan("quote", null, null);
  assert.deepEqual(wideQuote.sections[0].statuses, ["draft", "sent", "accepted"]);

  const unlinked = linkPickerPlan("invoice", null, invoice);
  assert.equal(unlinked.sections.length, 1);
  assert.equal(Object.prototype.hasOwnProperty.call(unlinked.sections[0], "quoteId"), false);

  const stale = linkPickerPlan("invoice", { id: Q, number: "Q-0099", status: "void" }, null);
  assert.equal(stale.sections[0].quoteId, Q);
  assert.match(stale.emptyMessage, /No approved invoice for Q-0099 yet/);

  const cancelled = linkPickerPlan("quote", null, { ...invoice, quote_status: "void", quote_number: "Q-0042" });
  assert.equal(cancelled.blocked, true);
  assert.equal(cancelled.sections.length, 0);
  assert.equal(cancelled.emptyMessage, "I-0007 belongs to Q-0042 , which is cancelled. Unlink the invoice to pick a different quote.");
});

test("typed text never links", () => {
  assert.equal(poLinkFromPicker({ type: "enter", text: "Q-0042" }), null);
  assert.equal(poLinkFromPicker({ type: "tap", id: Q }), Q);
});

test("loadLinkPicker runs two invoice queries and never or()", async () => {
  const calls = [];
  const client = {
    from(table) {
      const state = { table, filters: [] };
      const api = {
        select() { return api; },
        eq(col, val) { state.filters.push(["eq", col, val]); return api; },
        in(col, val) { state.filters.push(["in", col, val]); return api; },
        is(col, val) { state.filters.push(["is", col, val]); return api; },
        not() { return api; },
        order() { return api; },
        or() { throw new Error("or() must not be used"); },
        limit(n) {
          calls.push({ table, filters: state.filters.slice(), limit: n });
          const rows = state.filters.some(f => f[0] === "eq" && f[1] === "quote_id")
            ? [{ id: "a", number: "I-1", quote_id: Q }]
            : [{ id: "b", number: "I-2", quote_id: null }];
          return Promise.resolve({ data: rows, error: null });
        }
      };
      return api;
    }
  };
  const plan = linkPickerPlan("invoice", quote, null);
  const loaded = await loadLinkPicker(client, plan);
  assert.equal(calls.length, 2);
  assert.equal(loaded.sections[0].rows[0].number, "I-1");
  assert.equal(loaded.sections[1].heading, "Invoices with no quote");
  assert.equal(loaded.sections[1].rows[0].number, "I-2");
});

test("openFindKind labels", () => {
  assert.equal(typeof window.openFindKind, "function");
  window.openFindKind("po");
  assert.equal(document.getElementById("find-q-label").textContent, "Number, recipient or customer PO #");
  window.openFindKind("quote");
  assert.equal(document.getElementById("find-q-label").textContent, "Number, customer or part");
  window.openFindKind("po");
  window.openFindKind("invoice");
  assert.equal(document.getElementById("find-q-label").textContent, "Number, customer or part");
  assert.equal(findSearchLabel("po"), "Number, recipient or customer PO #");
});

test("document HTML builders match main", () => {
  const quoteSrc = read("src/quote.js");
  for (const name of ["quoteDocumentHtml.js.txt", "invoiceDocumentHtml.js.txt", "packingListDocumentHtml.js.txt"]) {
    const golden = read("tests/fixtures/" + name).trim();
    assert.ok(quoteSrc.includes(golden), name);
  }
  const html = poPrintHtml(
    { number: "P-L00001", date: "2026-12-01", to: "ZZ Recipient", attn: "ZZ", ship: "ZZ ship", project: "ZZ project", invoice: "ZZ invoice", ref: "ZZ-PO", delivery: "ZZ days", thanks: "ZZ", notes: "ZZ note" },
    [{ part_number: "ZZ-PART", name: "ZZ widget", qty: 2, unit_price: 12.5, inventory_id: "1" }],
    "<div>ZZ letterhead</div>",
    (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;"),
    "In-Mar Systems"
  );
  assert.equal(html, read("tests/fixtures/po-print.html"));
  const frame = documentFrameCss({ screen: false });
  assert.equal(frame.includes("@media screen"), false);
  assert.match(frame, /@media print \{ \.doc-wrap \{ padding: 12px; \} \}/);
});

test("date and search inputs are exactly the listed set", () => {
  const files = ["index.html", "archive.html", "public/count.html"];
  for (const name of readdirSync(join(root, "src"))) {
    if (name.endsWith(".js")) files.push("src/" + name);
  }
  const dates = [];
  const searches = [];
  for (const file of files) {
    const text = read(file);
    const dateRe = /type=\\?"(date|datetime-local|time|month|week)\\?"/g;
    let m;
    while ((m = dateRe.exec(text))) dates.push(file + " " + m[1]);
    const searchRe = /<input\b[^>]*type=\\?"search\\?"[^>]*>/g;
    while ((m = searchRe.exec(text))) searches.push({ file, tag: m[0].replace(/\\"/g, '"') });
  }
  assert.equal(dates.length, 12, dates.join("\n"));
  assert.equal(searches.length, 12, searches.map(s => s.tag).join("\n"));
  const names = searches.map(s => (s.tag.match(/name="([^"]+)"/) || [])[1]);
  const ids = searches.map(s => (s.tag.match(/id="([^"]+)"/) || [])[1]).sort();
  assert.deepEqual(ids, ["cust-search", "find-q", "label-search", "person-search", "po-picker-q", "po-search", "price-hist-q", "quote-part-search", "quotes-search", "search", "search-q", "ves-search"].sort());
  for (const tag of searches) {
    for (const attr of ["autocomplete=\"off\"", "autocorrect=\"off\"", "autocapitalize=\"off\"", "spellcheck=\"false\"", "enterkeyhint=\"search\""]) {
      assert.ok(tag.tag.includes(attr), tag.file + " " + tag.tag);
    }
    const name = (tag.tag.match(/name="([^"]+)"/) || [])[1] || "";
    assert.ok(name, tag.tag);
    assert.equal(/user|login|email|pass|name/i.test(name), false, name);
  }
  assert.equal(new Set(names).size, 12);
});

test("window.open is gone from src and index.html", () => {
  const files = ["index.html"];
  for (const name of readdirSync(join(root, "src"))) {
    if (name.endsWith(".js")) files.push("src/" + name);
  }
  const hits = [];
  for (const file of files) {
    const lines = read(file).split("\n");
    lines.forEach((line, i) => {
      if (line.includes("window.open(")) hits.push(file + ":" + (i + 1));
    });
  }
  assert.deepEqual(hits, []);
});

test("safePdfName drops customer junk and stays a file name", () => {
  const named = safePdfName("In-Mar Quote Q-0042 Acme/Bob's <b>");
  assert.equal(named.endsWith(".pdf"), true);
  assert.equal(named.includes("Acme"), false);
  assert.equal(named.includes("/"), false);
  assert.equal(named.includes("'"), false);
  assert.equal(named.includes("<"), false);
  assert.equal(named.includes(" "), false);
  assert.equal(safePdfName("../../x").endsWith(".pdf"), true);
  assert.equal(safePdfName("../../x").includes(".."), false);
  assert.equal(safePdfName("😀").endsWith(".pdf"), true);
  assert.equal(safePdfName("A".repeat(200)).endsWith(".pdf"), true);
  assert.equal(safePdfName("A".repeat(200)).replace(/\.pdf$/, "").length <= 60, true);
  assert.equal(safePdfName(""), "Document.pdf");
  assert.equal(safePdfName("   ").includes(" "), false);
  assert.equal(safePdfName("   ").endsWith(".pdf"), true);
  assert.equal(safePdfName("Inventory Adjustments"), "Inventory-Adjustments.pdf");
});

test("print titles are a fixed phrase plus a number", () => {
  const blob = read("src/quote.js") + "\n" + read("src/po.js") + "\n" + read("index.html");
  const titles = [];
  const re = /printDocWindow\(\s*(['"])([\s\S]*?)\1/g;
  let m;
  while ((m = re.exec(blob))) titles.push(m[2]);
  assert.ok(titles.length >= 5, titles.join(" | "));
  for (const title of titles) {
    assert.match(title, /^(In-Mar Quote |In-Mar Invoice |In-Mar Packing List |In-Mar PO |Inventory Adjustments)/);
    assert.equal(/customer|acme|name/i.test(title), false, title);
  }
});

test("pdfPageBreaks stays on edges and inside the page", () => {
  assert.deepEqual(pdfPageBreaks([40], 80, 200), [80]);
  const edges = pdfPageBreaks([40, 80, 120], 150, 100);
  assert.deepEqual(edges, [80, 150]);
  const tall = pdfPageBreaks([300], 300, 100);
  assert.deepEqual(tall, [100, 200, 300]);
  let start = 0;
  for (const end of tall) {
    assert.ok(end - start <= 100);
    start = end;
  }
  assert.equal(tall[tall.length - 1], 300);
});

test("share flow fallbacks", async () => {
  const file = new File([new Uint8Array([0x25, 0x50, 0x44, 0x46])], "In-Mar-Quote-Q-0042.pdf", { type: "application/pdf" });
  let shared = [];
  const nav = {
    canShare(data) { return !!(data && data.files && data.files.length === 1); },
    share(data) {
      shared.push(data);
      return Promise.resolve();
    }
  };
  const ok = await deliverPdfFile(file, { nav, standalone: false });
  assert.equal(ok.ok, true);
  assert.equal(shared.length, 1);
  assert.equal(shared[0].files.length, 1);
  assert.equal(shared[0].files[0].type, "application/pdf");
  assert.equal(shared[0].text, undefined);
  assert.equal(shared[0].url, undefined);
  assert.equal(shared[0].title, file.name);

  nav.share = () => {
    const err = new Error("dismissed");
    err.name = "AbortError";
    return Promise.reject(err);
  };
  const aborted = await deliverPdfFile(file, { nav, standalone: false });
  assert.equal(aborted.aborted, true);
  assert.equal(aborted.message || "", "");

  nav.share = () => {
    const err = new Error("gesture");
    err.name = "NotAllowedError";
    return Promise.reject(err);
  };
  const blocked = await deliverPdfFile(file, { nav, standalone: false });
  assert.equal(blocked.needsTap, true);
  assert.equal(blocked.file, file);
  let second = 0;
  nav.share = (data) => { second += 1; assert.equal(data.files[0], file); return Promise.resolve(); };
  const again = await deliverPdfFile(blocked.file, { nav, standalone: false });
  assert.equal(again.ok, true);
  assert.equal(second, 1);

  const noShare = {};
  const alone = await deliverPdfFile(file, { nav: noShare, standalone: true });
  assert.equal(alone.download, false);
  assert.equal(alone.message, PDF_STANDALONE_HINT);
  const tab = await deliverPdfFile(file, { nav: noShare, standalone: false });
  assert.equal(tab.download, true);

  nav.share = () => {
    const err = new Error("nope");
    err.name = "DataError";
    return Promise.reject(err);
  };
  const other = await deliverPdfFile(file, { nav, standalone: false });
  assert.equal(other.message, PDF_SHARE_FAIL);

  const canvas = {
    width: 2,
    height: 2,
    getContext() {
      return { getImageData() { return { data: [255, 255, 255, 255] }; } };
    }
  };
  assert.equal(canvasLooksBlank(canvas), true);
  assert.throws(() => rejectBlankPage(canvas), (err) => err && err.name === "BlankCanvas");
  const ink = {
    width: 4,
    height: 4,
    getContext() {
      return { getImageData() { return { data: [0, 0, 0, 255] }; } };
    }
  };
  rejectBlankPage(ink);
  const thin = {
    width: 1400,
    height: 1800,
    getContext() {
      return {
        calls: 0,
        getImageData(x, y, w, h) {
          this.calls += 1;
          const data = new Uint8ClampedArray(w * h * 4);
          data.fill(255);
          const line = 1500;
          if (y <= line && line < y + h) {
            const row = line - y;
            for (let col = 0; col < w; col++) {
              const i = (row * w + col) * 4;
              data[i] = 30;
              data[i + 1] = 30;
              data[i + 2] = 30;
            }
          }
          return { data };
        }
      };
    }
  };
  const thinCtx = thin.getContext();
  thin.getContext = () => thinCtx;
  assert.equal(canvasLooksBlank(thin), false);
  assert.equal(thinCtx.calls, 4);
  const whitePage = {
    width: 20,
    height: 900,
    getContext() {
      return {
        getImageData(x, y, w, h) {
          return { data: new Uint8ClampedArray(w * h * 4).fill(255) };
        }
      };
    }
  };
  assert.equal(canvasLooksBlank(whitePage), true);
  const stamp = { gone: false, remove() { this.gone = true; } };
  removeDraftStamps({
    querySelectorAll(sel) { return sel === ".draft-stamp" ? [stamp] : []; }
  });
  assert.equal(stamp.gone, true);
  const prevParser = globalThis.DOMParser;
  globalThis.DOMParser = class {
    parseFromString(html) {
      const open = html.indexOf(">") + 1;
      const close = html.lastIndexOf("</div>");
      const root = { innerHTML: html.slice(open, close) };
      root.querySelectorAll = (sel) => {
        if (sel !== ".draft-stamp" || !root.innerHTML.includes("draft-stamp")) return [];
        return [{
          remove() {
            root.innerHTML = root.innerHTML.replace(/<div class="draft-stamp">[\s\S]*?<\/div>/, "");
          }
        }];
      };
      return { getElementById(id) { return id === "po6-root" ? root : null; } };
    }
  };
  try {
    const stamped = stripDraftStamp('<div class="draft-stamp">DRAFT</div><p>ZZ line</p>');
    assert.equal(stamped.includes("draft-stamp"), false);
    assert.equal(stamped.includes("ZZ line"), true);
  } finally {
    if (prevParser === undefined) delete globalThis.DOMParser;
    else globalThis.DOMParser = prevParser;
  }
  assert.equal(PDF_MAKE_FAIL.includes("Couldn't make the PDF"), true);
  assert.equal(PDF_READY, "PDF ready — tap to share");
});

test("close drops the capture iframe and the blob url", () => {
  let revoked = "";
  const iframe = { removed: false, remove() { this.removed = true; } };
  const state = { iframe, url: "blob:zz", file: { name: "a.pdf" }, blob: {}, canvases: [{ width: 4, height: 4 }], needsTap: true };
  cleanupShareState(state, (url) => { revoked = url; });
  assert.equal(iframe.removed, true);
  assert.equal(state.iframe, null);
  assert.equal(revoked, "blob:zz");
  assert.equal(state.file, null);
  assert.equal(state.blob, null);
  assert.equal(state.canvases.length, 0);
});

test("label css moves body rules and keeps the page text", () => {
  for (const [file, page] of [
    ["tests/fixtures/brotherCss.txt", "@page { size: 3.5in 1.1in; margin: 0; }"],
    ["tests/fixtures/paperCss.txt", "@page { size: letter; margin: 0.4in; }"]
  ]) {
    const golden = read(file);
    assert.ok(read("index.html").includes(golden));
    const parts = splitLabelCss(golden);
    assert.equal(parts.pageText, page);
    assert.equal(parts.pageCss, "@media print { " + page + " }");
    assert.equal(parts.shadowCss.includes("html, body"), false);
    assert.equal(parts.wrapperCss.includes("height: 1.1in"), false);
    assert.equal(parts.wrapperCss.includes("overflow: hidden"), false);
    assert.match(parts.wrapperCss, /\.doc-wrap \{/);
    assert.match(parts.wrapperCss, /font-family: Arial, Helvetica, sans-serif/);
  }
  assert.ok(read("index.html").includes(read("tests/fixtures/label-body-src.txt").trim()));
  const brother = splitLabelCss(read("tests/fixtures/brotherCss.txt"));
  assert.match(brother.wrapperCss, /width: 3\.5in/);
});

test("label fixtures keep the full name and do not ellipsize it", () => {
  const html = read("index.html");
  assert.equal(/shortLabel|LABEL_DK_/.test(html), false);
  for (const file of ["tests/fixtures/brotherCss.txt", "tests/fixtures/paperCss.txt", "tests/fixtures/label-body-src.txt"]) {
    const text = read(file);
    assert.equal(/text-overflow/i.test(text), false, file + " text-overflow");
    assert.equal(/line-clamp/i.test(text), false, file + " line-clamp");
    assert.equal(/nowrap/i.test(text), false, file + " nowrap");
  }
  function textElement(sel) {
    return sel.split(",").some(part => {
      const s = part.trim();
      if (/\.dk-name-box\b/.test(s)) return false;
      if (/\.dk-name\b/.test(s)) return true;
      if (/(^|[^\w-])\.n\b/.test(s)) return true;
      if (/(^|[^\w-])\.p\b/.test(s)) return true;
      if (/\.blabel\s+\.txt\b/.test(s)) return true;
      return false;
    });
  }
  function allowedOverflow(sel) {
    return sel.split(",").every(part => {
      const s = part.trim();
      if (textElement(s)) return false;
      return /^(html\s*,\s*body|html|body)$/.test(s)
        || s === ".blabel"
        || s === ".plabel"
        || s === ".dk1201-preview"
        || /\.dk-name-box\b/.test(s)
        || s === ".plabel .txt";
    });
  }
  for (const file of ["tests/fixtures/brotherCss.txt", "tests/fixtures/paperCss.txt"]) {
    const text = read(file);
    const re = /([^{}@]+)\{([^}]*)\}/g;
    let match;
    while ((match = re.exec(text))) {
      const sel = match[1].trim();
      const body = match[2];
      if (!/overflow\s*:\s*hidden/i.test(body)) continue;
      assert.equal(textElement(sel), false, file + " hides " + sel);
      assert.equal(allowedOverflow(sel), true, file + " unexpected overflow on " + sel);
    }
  }
});

test("new helpers escape text", () => {
  const bad = "<img src=x onerror=1>";
  const html = [
    linkPickerHtml([{ heading: bad, tag: bad, rows: [{ number: bad, customer_name: bad, statusLabel: bad }] }], esc),
    lineCardsHtml([{ part: bad, name: bad, qtyText: bad, unitText: bad, amountText: bad }], esc),
    poLineCardHtml({ name: bad, part_number: bad, qty: bad, unit_price: null, vendor_part_number: bad }, 0, esc, bad, false)
  ].join("\n");
  assert.equal(html.includes("<img"), false);
});

test("pdf libraries are imported only inside pdf-share.js", () => {
  const files = [];
  for (const name of readdirSync(join(root, "src"))) {
    if (name.endsWith(".js")) files.push("src/" + name);
  }
  for (const file of files) {
    const text = read(file);
    if (file === "src/pdf-share.js") {
      assert.match(text, /import\("jspdf"\)/);
      assert.match(text, /import\("html2canvas"\)/);
      assert.equal(text.includes("doc.html("), false);
      assert.equal(text.includes("addJS"), false);
      assert.equal(text.includes("loadFile"), false);
      assert.equal(text.includes("setProperties"), false);
    } else {
      assert.equal(/jspdf|html2canvas/i.test(text), false, file);
    }
  }
});

test("a blank later page throws", async () => {
  const prevCreate = document.createElement;
  const prevRaf = globalThis.requestAnimationFrame;
  const prevHook = globalThis.__html2canvasOverride;
  const jpeg = "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABALDA4MChAODQ4SERATGCgaGBYWGDEjJR0oOjM9PDkzODdASFxOQERXRTc4UG1RV19iZ2hnPk1xeXBkeFxlZ2P/2wBDARESEhgVGC8aGi9jQjhCY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2P/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAb/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAAX/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCdABmX/9k=";
  function canvasFor(data) {
    const canvas = {
      width: 8,
      height: 8,
      _data: data,
      style: {},
      getContext() {
        return {
          canvas,
          getImageData() { return { data: canvas._data }; },
          drawImage(src) { if (src && src._data) canvas._data = src._data; },
          fillRect() {}, save() {}, restore() {}, translate() {}, rotate() {},
          measureText() { return { width: 40 }; },
          strokeRect() {}, fillText() {}, setTransform() {}, reset() {}
        };
      },
      toDataURL() { return jpeg; }
    };
    return canvas;
  }
  const ink = new Uint8ClampedArray([0, 0, 0, 255]);
  const white = new Uint8ClampedArray([255, 255, 255, 255]);
  const opts = [];
  globalThis.__html2canvasOverride = async (_el, options) => {
    opts.push(options);
    return canvasFor(opts.length === 1 ? ink : white);
  };
  globalThis.requestAnimationFrame = (fn) => { fn(); return 0; };
  document.createElement = (tag) => {
    const name = String(tag || "").toLowerCase();
    if (name === "canvas") return canvasFor(white);
    if (name === "iframe") {
      const wrap = {
        scrollHeight: 2000,
        getBoundingClientRect() { return { top: 0, height: 2000, bottom: 2000, width: 700 }; },
        children: [],
        querySelectorAll() { return []; }
      };
      return {
        style: {},
        setAttribute() {},
        remove() {},
        contentDocument: {
          images: [],
          open() {}, write() {}, close() {},
          querySelector() { return wrap; }
        }
      };
    }
    return prevCreate(tag);
  };
  try {
    await assert.rejects(
      () => makePdfBlob({ css: "", innerHtml: "<p>ZZ line</p>", state: { canvases: [] } }),
      (err) => err && err.name === "BlankCanvas"
    );
    assert.equal(opts.length, 2);
    assert.equal(opts[0].foreignObjectRendering, false);
    assert.equal(opts[1].foreignObjectRendering, false);
    assert.ok(opts[1].y > 0);
  } finally {
    document.createElement = prevCreate;
    if (prevRaf === undefined) delete globalThis.requestAnimationFrame;
    else globalThis.requestAnimationFrame = prevRaf;
    if (prevHook === undefined) delete globalThis.__html2canvasOverride;
    else globalThis.__html2canvasOverride = prevHook;
  }
});
