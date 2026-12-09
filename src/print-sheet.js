import { labelScreenCss } from "./label-css.js";
import {
  PDF_MAKE_FAIL,
  PDF_READY,
  cleanupShareState,
  createShareState,
  deliverPdfFile,
  isStandalone,
  makePdfBlob,
  preloadPdfLibs,
  safePdfName,
  shareReadyFile
} from "./pdf-share.js";

export const PRINT_DIDNT_OPEN = "Print didn't open. If you opened this from the home-screen icon, open the app in Safari instead and print from there. You can also tap Share PDF.";
export const PRINT_DIDNT_OPEN_LABELS = "Print didn't open. If you opened this from the home-screen icon, open the app in Safari instead and print from there.";

const PRINT_RULES = `@media print {
  @page { margin: 0.6in; size: letter; }
  html.print-sheet-open, body.print-sheet-open { height: auto !important; overflow: visible !important; position: static !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; background: #fff !important; }
  body.print-sheet-open > *:not(#print-sheet) { display: none !important; }
  body.print-sheet-open #print-sheet,
  body.print-sheet-open #print-sheet .print-sheet-scroll { display: block !important; position: static !important; inset: auto !important; height: auto !important; max-height: none !important; overflow: visible !important; margin: 0 !important; padding: 0 !important; background: #fff; }
  body.print-sheet-open .print-sheet-bar, body.print-sheet-open .print-sheet-note { display: none !important; }
}
#print-sheet {
  position: fixed; inset: 0; z-index: 500; background: #fff;
  display: flex; flex-direction: column;
  padding-top: env(safe-area-inset-top);
  padding-bottom: env(safe-area-inset-bottom);
  box-sizing: border-box;
}
.print-sheet-bar {
  display: flex; flex-wrap: wrap; align-items: center; gap: 0.35rem;
  padding: 0.35rem 0.5rem; background: #fff; border-bottom: 1px solid #cbd5e1;
  flex: 0 0 auto;
}
.print-sheet-bar button { min-width: 44px; min-height: 44px; flex: 0 0 auto; }
.print-sheet-title {
  flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis;
  white-space: nowrap; text-align: center;
  font: 600 16px/1.2 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
  color: #111827;
}
.print-sheet-msg, .print-sheet-note {
  flex: 1 1 100%; margin: 0;
  font: 400 14px/1.35 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
  color: #1e293b;
}
.print-sheet-scroll { flex: 1 1 auto; min-height: 0; overflow: auto; background: #fff; -webkit-overflow-scrolling: touch; }
@media (max-width: 400px) {
  .print-sheet-title { flex-basis: 100%; order: -1; }
}
@media screen {
  html.print-sheet-open, body.print-sheet-open { overflow: hidden; }
}`;

const DOCUMENT_RULES = `:host { all: initial; display: block; }
.doc-wrap { font-family: system-ui, -apple-system, sans-serif; color: #1e293b; margin: 0; padding: 24px; font-size: 13px; line-height: normal; -webkit-font-smoothing: auto; }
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
.draft-stamp { position: fixed; top: 40%; left: 50%; transform: translate(-50%, -50%) rotate(-30deg); font-size: 120px; font-weight: 800; color: rgba(220, 38, 38, 0.18); border: 8px solid rgba(220, 38, 38, 0.18); padding: 0 24px; pointer-events: none; z-index: 0; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
.footer { margin-top: 28px; padding-top: 12px; border-top: 1px solid #e2e8f0; text-align: center; font-size: 12px; color: #64748b; }
@media print { .doc-wrap { padding: 12px; } }
@media screen { .draft-stamp { position: absolute; } }
@media screen and (max-width: 640px) {
  .info { grid-template-columns: 1fr; }
  .totals { width: 100%; margin-left: 0; }
  .header { flex-wrap: wrap; }
  .doc-wrap { overflow-x: auto; }
}`;

const PLAIN_RULES = `:host { all: initial; display: block; }
.doc-wrap { margin: 0; line-height: normal; }`;

const LABEL_HOST = `:host { all: initial; display: block; }
.doc-wrap { margin: 0; padding: 0; line-height: normal; }`;

export function retargetBodySelectors(css) {
  return String(css || "").replace(/(^|[{},;\s])body(?=\s*[,{])/g, "$1.doc-wrap");
}

export function prepareDocumentHtml(html) {
  return String(html || "").replace(/<style>([\s\S]*?)<\/style>/gi, (_, css) => {
    return "<style>" + retargetBodySelectors(css) + "</style>";
  });
}

export function documentFrameCss(opts) {
  const options = opts || {};
  if (options.kind === "labels") return "";
  if (options.plain) return PLAIN_RULES;
  if (options.screen === false) {
    return DOCUMENT_RULES
      .replace(/@media screen \{ \.draft-stamp \{ position: absolute; \} \}\s*/g, "")
      .replace(/@media screen and \(max-width: 640px\) \{[\s\S]*?\}\s*$/g, "");
  }
  return DOCUMENT_RULES;
}

export function captureCss(opts) {
  const options = opts || {};
  if (options.kind === "labels") return "";
  // The capture iframe is screen media. Paper uses the print padding, so force it here.
  const pad = options.plain ? "" : "\n.doc-wrap { padding: 12px; }\n";
  return documentFrameCss({ plain: !!options.plain, screen: false }) + pad;
}

let current = null;

export function printSheetIsOpen() {
  return !!(current && current.host && current.host.isConnected !== false);
}

export function closePrintSheet() {
  const cur = current;
  current = null;
  if (typeof document === "undefined") return;
  document.documentElement.classList.remove("print-sheet-open");
  document.body.classList.remove("print-sheet-open");
  const page = document.getElementById("print-sheet-page");
  if (page && page.remove) page.remove();
  if (!cur) return;
  cur.closed = true;
  if (cur.abort) {
    try { cur.abort.abort(); } catch (e) { /* ignore */ }
  }
  if (cur.timer) clearTimeout(cur.timer);
  if (cur.preload) clearTimeout(cur.preload);
  cleanupShareState(cur.share);
  if (cur.host && cur.host.parentNode) {
    try { cur.host.remove(); }
    catch (e) { cur.host.parentNode.removeChild(cur.host); }
  }
  if (cur.onKey) document.removeEventListener("keydown", cur.onKey, true);
  if (cur.onPop) window.removeEventListener("popstate", cur.onPop);
  if (cur.onBefore) window.removeEventListener("beforeprint", cur.onBefore);
  if (cur.mql && cur.onMql && cur.mql.removeEventListener) cur.mql.removeEventListener("change", cur.onMql);
}

export function installPrintSheetCss() {
  if (typeof document === "undefined" || !document.head) return;
  if (document.getElementById("print-sheet-rules")) return;
  const style = document.createElement("style");
  style.id = "print-sheet-rules";
  style.textContent = PRINT_RULES;
  document.head.appendChild(style);
}

function showMessage(cur, text) {
  if (!cur || cur.closed || !cur.msg) return;
  cur.msg.textContent = text || "";
  cur.msg.hidden = !text;
}

function captureInner(bodyHtml) {
  return prepareDocumentHtml(bodyHtml).replace(/<style>[\s\S]*?<\/style>/gi, "");
}

function embeddedCss(bodyHtml) {
  const found = [];
  prepareDocumentHtml(bodyHtml).replace(/<style>([\s\S]*?)<\/style>/gi, (_, css) => {
    found.push(css);
    return "";
  });
  return found.join("\n");
}

export function openPrintSheet(title, bodyHtml, opts) {
  const options = opts || {};
  closePrintSheet();
  installPrintSheetCss();
  const kind = options.kind === "labels" ? "labels" : "document";
  const shareOn = kind !== "labels" && options.share !== false;
  const host = document.createElement("div");
  host.id = "print-sheet";
  const bar = document.createElement("div");
  bar.className = "print-sheet-bar";
  const closeBtn = document.createElement("button");
  closeBtn.type = "button";
  closeBtn.className = "secondary";
  closeBtn.textContent = "Close";
  const titleEl = document.createElement("div");
  titleEl.className = "print-sheet-title";
  titleEl.textContent = title == null ? "" : String(title);
  const shareBtn = document.createElement("button");
  shareBtn.type = "button";
  shareBtn.textContent = "Share PDF";
  const printBtn = document.createElement("button");
  printBtn.type = "button";
  printBtn.textContent = "Print";
  const msg = document.createElement("p");
  msg.className = "print-sheet-msg";
  msg.hidden = true;
  bar.append(closeBtn, titleEl);
  if (shareOn) bar.append(shareBtn);
  bar.append(printBtn, msg);
  const note = document.createElement("p");
  note.className = "print-sheet-note";
  if (options.note) note.textContent = String(options.note);
  else note.hidden = true;
  const scroll = document.createElement("div");
  scroll.className = "print-sheet-scroll";
  const mount = document.createElement("div");
  const shadow = mount.attachShadow({ mode: "open" });
  const style = document.createElement("style");
  let css = "";
  if (kind === "labels") {
    css = LABEL_HOST + "\n" + (options.wrapperCss || "") + "\n" + (options.css || "") + "\n" + labelScreenCss(options.screenMode || "paper");
  } else {
    css = documentFrameCss({ plain: !!options.plain, screen: true }) + "\n" + (options.css || "");
  }
  style.textContent = css;
  const wrap = document.createElement("div");
  wrap.className = "doc-wrap";
  if (kind === "labels" && options.screenMode === "brother") wrap.classList.add("labels-brother");
  if (kind === "labels" && options.screenMode !== "brother") wrap.classList.add("labels-paper");
  wrap.innerHTML = kind === "labels" ? String(bodyHtml || "") : prepareDocumentHtml(bodyHtml || "");
  shadow.append(style, wrap);
  scroll.append(mount);
  if (options.note) host.append(bar, note, scroll);
  else host.append(bar, scroll);
  document.body.appendChild(host);
  document.documentElement.classList.add("print-sheet-open");
  document.body.classList.add("print-sheet-open");
  if (options.pageCss) {
    const page = document.createElement("style");
    page.id = "print-sheet-page";
    page.textContent = String(options.pageCss);
    document.head.appendChild(page);
  }
  const abort = typeof AbortController !== "undefined" ? new AbortController() : null;
  const share = createShareState();
  const cur = {
    host, msg, share, abort, closed: false, kind, title: titleEl.textContent,
    bodyHtml: String(bodyHtml || ""), plain: !!options.plain, shareOn, timer: 0, preload: 0,
    onKey: null, onPop: null, onBefore: null, onMql: null, mql: null
  };
  current = cur;
  closeBtn.addEventListener("click", () => closePrintSheet());
  cur.onKey = (e) => {
    if (e.key !== "Escape" || !printSheetIsOpen()) return;
    e.preventDefault();
    e.stopPropagation();
    closePrintSheet();
  };
  document.addEventListener("keydown", cur.onKey, true);
  cur.onPop = () => { if (printSheetIsOpen()) closePrintSheet(); };
  window.addEventListener("popstate", cur.onPop);

  printBtn.addEventListener("click", () => {
    if (printBtn.disabled || cur.closed) return;
    let saw = false;
    const mark = () => { saw = true; };
    cur.onBefore = mark;
    window.addEventListener("beforeprint", mark);
    let mql = null;
    try { mql = window.matchMedia("print"); } catch (e) { mql = null; }
    cur.mql = mql;
    cur.onMql = (ev) => { if (ev.matches) mark(); };
    if (mql && mql.addEventListener) mql.addEventListener("change", cur.onMql);
    try { window.print(); }
    catch (e) { /* the message below covers a print that never starts */ }
    if (cur.timer) clearTimeout(cur.timer);
    cur.timer = setTimeout(() => {
      window.removeEventListener("beforeprint", mark);
      if (mql && mql.removeEventListener) mql.removeEventListener("change", cur.onMql);
      if (cur.closed || saw) return;
      showMessage(cur, kind === "labels" ? PRINT_DIDNT_OPEN_LABELS : PRINT_DIDNT_OPEN);
    }, 1500);
  });

  if (shareOn) {
    const builtCss = () => captureCss({ plain: cur.plain, kind: "document" }) + "\n" + embeddedCss(cur.bodyHtml);
    const inner = () => captureInner(cur.bodyHtml);
    shareBtn.addEventListener("click", () => {
      if (cur.closed) return;
      if (share.needsTap && share.file) {
        const file = share.file;
        shareReadyFile(file, navigator).then(result => {
          if (cur.closed) return;
          if (result && result.aborted) {
            shareBtn.disabled = false;
            shareBtn.textContent = "Share PDF";
            share.needsTap = false;
            return;
          }
          if (result && result.needsTap) return;
          if (result && result.message) showMessage(cur, result.message);
          else if (result && result.ok) {
            shareBtn.disabled = false;
            shareBtn.textContent = "Share PDF";
            share.needsTap = false;
          }
        });
        return;
      }
      if (shareBtn.disabled) return;
      shareBtn.disabled = true;
      shareBtn.textContent = "Making PDF…";
      showMessage(cur, "");
      const task = makePdfBlob({
        css: builtCss(),
        innerHtml: inner(),
        signal: abort ? abort.signal : null,
        state: share
      }).then(blob => {
        if (cur.closed) return null;
        const file = new File([blob], safePdfName(cur.title), { type: "application/pdf" });
        share.file = file;
        share.blob = blob;
        return deliverPdfFile(file, { nav: navigator, standalone: isStandalone(navigator) });
      }).then(result => {
        if (!result || cur.closed) return;
        if (result.aborted) {
          shareBtn.disabled = false;
          shareBtn.textContent = "Share PDF";
          return;
        }
        if (result.needsTap) {
          share.needsTap = true;
          shareBtn.disabled = false;
          shareBtn.textContent = PDF_READY;
          return;
        }
        if (result.download && result.file) {
          if (share.url) {
            try { URL.revokeObjectURL(share.url); } catch (e) { /* ignore */ }
            share.url = "";
          }
          const url = URL.createObjectURL(result.file);
          share.url = url;
          const link = document.createElement("a");
          link.href = url;
          link.download = result.file.name;
          link.textContent = "Save PDF (" + result.file.name + ")";
          link.addEventListener("click", () => {
            setTimeout(() => {
              try { URL.revokeObjectURL(url); } catch (e) { /* ignore */ }
              if (share.url === url) share.url = "";
            }, 1500);
          });
          msg.hidden = false;
          msg.textContent = "";
          msg.appendChild(link);
          shareBtn.disabled = false;
          shareBtn.textContent = "Share PDF";
          return;
        }
        if (result.message) showMessage(cur, result.message);
        shareBtn.disabled = false;
        shareBtn.textContent = "Share PDF";
      }).catch(err => {
        if (cur.closed || (err && err.name === "AbortError")) return;
        showMessage(cur, PDF_MAKE_FAIL);
        shareBtn.disabled = false;
        shareBtn.textContent = "Share PDF";
        share.file = null;
      });
      cur.task = task;
    });
    cur.preload = setTimeout(() => { preloadPdfLibs(); }, 1000);
  }

  if (typeof options.ready === "function") {
    printBtn.disabled = true;
    printBtn.textContent = kind === "labels" ? "Preparing labels…" : "Print";
    Promise.resolve(options.ready(shadow)).then(() => {
      if (cur.closed) return;
      printBtn.disabled = false;
      printBtn.textContent = "Print";
    }, () => {
      if (cur.closed) return;
      printBtn.disabled = false;
      printBtn.textContent = "Print";
    });
  }
  return host;
}

if (typeof window !== "undefined") {
  window.openPrintSheet = openPrintSheet;
  window.closePrintSheet = closePrintSheet;
  window.printSheetIsOpen = printSheetIsOpen;
}
