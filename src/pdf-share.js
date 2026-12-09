// Share PDF. Libraries load only from this file, and only when a sheet asks.

export const PDF_FOREIGN_OBJECT = true;
export const PDF_PAGE_WIDTH = 700.8;
export const PDF_PAGE_HEIGHT = 940.8;
export const PDF_MARGIN_PT = 43.2;

export const PDF_MAKE_FAIL = "Couldn't make the PDF. Tap Print, then pinch the preview open and tap Share.";
export const PDF_SHARE_FAIL = "Couldn't share the PDF. Tap Print, then pinch the preview open and tap Share.";
export const PDF_STANDALONE_HINT = "This phone can't share a PDF from here. Tap Print, then pinch the preview open and tap Share.";
export const PDF_READY = "PDF ready — tap to share";

export function safePdfName(title) {
  let s = String(title == null ? "" : title).replace(/ /g, "-");
  s = s.replace(/[^A-Za-z0-9._-]/g, "");
  s = s.replace(/^\.+/, "");
  const numbered = s.match(/^(.*?-(?:Q|I|P)-(?:[A-Z])?\d+)/);
  if (numbered) s = numbered[1];
  if (s.length > 60) s = s.slice(0, 60);
  s = s.replace(/^\.+/, "");
  if (!s) return "Document.pdf";
  return s.toLowerCase().endsWith(".pdf") ? s : s + ".pdf";
}

// bottoms: bottom edges of rows and blocks, in px from the top of the document.
// Returns the end offset of each page. Breaks sit on a given edge unless one
// block is taller than a page, in which case that page is cut at pageHeight.
export function pdfPageBreaks(bottoms, totalHeight, pageHeight) {
  const total = Math.max(0, Number(totalHeight) || 0);
  const page = Number(pageHeight);
  const height = Number.isFinite(page) && page > 0 ? page : 1;
  if (total <= height) return [total];
  const edges = (Array.isArray(bottoms) ? bottoms : [])
    .map(Number)
    .filter(n => Number.isFinite(n) && n > 0 && n < total - 0.5)
    .sort((a, b) => a - b);
  const ends = [];
  let start = 0;
  let guard = 0;
  while (start < total - 0.5 && guard < 10000) {
    guard += 1;
    const limit = start + height;
    if (limit >= total - 0.5) {
      ends.push(total);
      break;
    }
    let fit = null;
    for (const edge of edges) {
      if (edge <= start + 0.5) continue;
      if (edge <= limit + 0.01) fit = edge;
      else break;
    }
    const end = fit == null ? limit : fit;
    ends.push(end);
    if (end <= start) break;
    start = end;
  }
  if (!ends.length || ends[ends.length - 1] < total - 0.5) ends.push(total);
  return ends;
}

function pixelsLookBlank(data) {
  if (!data || !data.length) return true;
  for (let i = 0; i < data.length; i += 4) {
    if (data[i + 3] > 0 && (data[i] < 250 || data[i + 1] < 250 || data[i + 2] < 250)) return false;
  }
  return true;
}

// Read the bitmap at full size. A downscaled copy turns a padded table's
// hairline borders into white, so a real page looks blank. Strips stay small
// enough to read, and the first non-white pixel means the page has ink.
const BLANK_STRIP = 400;
export function canvasLooksBlank(canvas) {
  if (!canvas || !canvas.getContext) return true;
  const w = canvas.width || 0;
  const h = canvas.height || 0;
  if (w < 1 || h < 1) return true;
  let ctx;
  try { ctx = canvas.getContext("2d", { willReadFrequently: true }); }
  catch (e) { ctx = null; }
  if (!ctx) {
    try { ctx = canvas.getContext("2d"); }
    catch (e) { return true; }
  }
  if (!ctx || !ctx.getImageData) return true;
  try {
    for (let y = 0; y < h; y += BLANK_STRIP) {
      const sh = Math.min(BLANK_STRIP, h - y);
      const data = ctx.getImageData(0, y, w, sh).data;
      if (!pixelsLookBlank(data)) return false;
    }
    return true;
  } catch (e) {
    return true;
  }
}

export function rejectBlankPage(canvas) {
  if (canvasLooksBlank(canvas)) {
    const err = new Error("blank");
    err.name = "BlankCanvas";
    throw err;
  }
}

export function removeDraftStamps(root) {
  if (!root || typeof root.querySelectorAll !== "function") return;
  const nodes = root.querySelectorAll(".draft-stamp");
  const list = [];
  for (let i = 0; i < nodes.length; i++) list.push(nodes[i]);
  list.forEach(el => {
    if (!el) return;
    if (typeof el.remove === "function") el.remove();
    else if (el.parentNode) el.parentNode.removeChild(el);
  });
}

export function stripDraftStamp(html) {
  const source = String(html || "");
  if (typeof DOMParser !== "function") return source;
  const doc = new DOMParser().parseFromString('<div id="po6-root">' + source + "</div>", "text/html");
  const root = doc.getElementById ? doc.getElementById("po6-root") : null;
  if (!root) return source;
  removeDraftStamps(root);
  return root.innerHTML;
}

export function htmlHasDraftStamp(html) {
  return /<div\b[^>]*\bdraft-stamp\b/i.test(String(html || ""));
}

// The paper stamp is position:fixed, so a sliced capture keeps it on one page.
// Paint the same mark onto each page bitmap instead.
export function paintDraftStamp(canvas) {
  if (!canvas || !canvas.getContext) return canvas;
  const w = canvas.width || 0;
  const h = canvas.height || 0;
  if (w < 2 || h < 2) return canvas;
  // html2canvas can leave a clip on the bitmap's context. reset() would
  // clear the page, so paint on a fresh copy of the same pixels.
  let target = canvas;
  let ctx = null;
  if (typeof document !== "undefined" && document.createElement) {
    const copy = document.createElement("canvas");
    if (copy && typeof copy.getContext === "function") {
      copy.width = w;
      copy.height = h;
      const cctx = copy.getContext("2d");
      if (cctx && cctx.drawImage) {
        cctx.drawImage(canvas, 0, 0);
        target = copy;
        ctx = cctx;
        try { canvas.width = 0; canvas.height = 0; } catch (e) { /* ignore */ }
      }
    }
  }
  if (!ctx) {
    ctx = canvas.getContext("2d");
    if (!ctx) return canvas;
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = "source-over";
    ctx.setTransform(1, 0, 0, 1, 0, 0);
  }
  const scale = w / PDF_PAGE_WIDTH;
  ctx.save();
  ctx.translate(w / 2, h * 0.4);
  ctx.rotate(-Math.PI / 6);
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.font = "800 " + Math.round(120 * scale) + "px system-ui, sans-serif";
  ctx.fillStyle = "rgba(220, 38, 38, 0.18)";
  ctx.strokeStyle = "rgba(220, 38, 38, 0.18)";
  ctx.lineWidth = Math.max(1, 8 * scale);
  const label = "DRAFT";
  const width = ctx.measureText(label).width;
  const padX = 24 * scale;
  const textH = 120 * scale;
  ctx.strokeRect(-width / 2 - padX, -textH / 2, width + padX * 2, textH);
  ctx.fillText(label, 0, 0);
  ctx.restore();
  return target;
}

export function isStandalone(nav, match) {
  const n = nav || (typeof navigator !== "undefined" ? navigator : null);
  if (n && n.standalone) return true;
  try {
    const fn = match || (typeof window !== "undefined" ? window.matchMedia.bind(window) : null);
    return !!(fn && fn("(display-mode: standalone)").matches);
  } catch (e) {
    return false;
  }
}

export function preloadPdfLibs() {
  return Promise.all([
    import("jspdf").then(() => {}, () => {}),
    import("html2canvas").then(() => {}, () => {})
  ]);
}

async function loadHtml2Canvas() {
  const hook = globalThis.__html2canvasOverride;
  if (typeof hook === "function") return hook;
  const mod = await import("html2canvas");
  return mod.default || mod;
}

async function loadJsPDF() {
  const mod = await import("jspdf");
  return mod.jsPDF;
}

export function createShareState() {
  return { iframe: null, url: "", file: null, blob: null, canvases: [], needsTap: false };
}

export function cleanupShareState(state, revoke) {
  if (!state) return;
  const frames = [state.iframe, state.drawFrame];
  state.iframe = null;
  state.drawFrame = null;
  frames.forEach(frame => {
    if (!frame) return;
    try {
      if (typeof frame.remove === "function") frame.remove();
      else if (frame.parentNode) frame.parentNode.removeChild(frame);
    } catch (e) { /* already gone */ }
  });
  if (state.url) {
    try { (revoke || URL.revokeObjectURL)(state.url); }
    catch (e) { /* ignore */ }
    state.url = "";
  }
  state.file = null;
  state.blob = null;
  state.needsTap = false;
  const canvases = state.canvases || [];
  state.canvases = [];
  canvases.forEach(c => {
    try { c.width = 0; c.height = 0; } catch (e) { /* ignore */ }
  });
}

function throwIfAborted(signal) {
  if (signal && signal.aborted) {
    const err = new Error("aborted");
    err.name = "AbortError";
    throw err;
  }
}

function waitImages(doc, capMs) {
  const imgs = Array.from((doc && doc.images) || []);
  if (!imgs.length) return Promise.resolve();
  return new Promise(resolve => {
    let left = imgs.length;
    let settled = false;
    const finish = () => {
      if (settled) return;
      settled = true;
      resolve();
    };
    const timer = setTimeout(finish, capMs);
    const one = () => {
      left -= 1;
      if (left <= 0) {
        clearTimeout(timer);
        setTimeout(finish, 0);
      }
    };
    imgs.forEach(img => {
      if (img.complete) one();
      else {
        img.addEventListener("load", one);
        img.addEventListener("error", one);
      }
    });
  });
}

export function collectBreakBottoms(wrap) {
  const bottoms = [];
  if (!wrap || !wrap.getBoundingClientRect) return bottoms;
  const origin = wrap.getBoundingClientRect().top;
  const kids = wrap.children || [];
  for (let i = 0; i < kids.length; i++) {
    const child = kids[i];
    if (!child || String(child.tagName || "").toUpperCase() === "STYLE") continue;
    const rect = child.getBoundingClientRect();
    bottoms.push(rect.bottom - origin);
  }
  const rows = wrap.querySelectorAll ? wrap.querySelectorAll("tr") : [];
  for (let i = 0; i < rows.length; i++) {
    const rect = rows[i].getBoundingClientRect();
    bottoms.push(rect.bottom - origin);
  }
  return bottoms;
}

function captureDocumentHtml(css, innerHtml) {
  return `<!DOCTYPE html><html><head><meta charset="UTF-8"><meta http-equiv="Content-Security-Policy" content="script-src 'none'"><style>
    html, body { margin: 0; padding: 0; background: #fff; }
    body { width: ${PDF_PAGE_WIDTH}px; }
    ${css}
  </style></head><body><div class="doc-wrap">${innerHtml}</div></body></html>`;
}

export async function makePdfBlob({ css, innerHtml, signal, state, foreignObject }) {
  throwIfAborted(signal);
  const html2canvas = await loadHtml2Canvas();
  const JsPDF = await loadJsPDF();
  throwIfAborted(signal);
  const frameStyle = `position:fixed;left:-12000px;top:0;width:${PDF_PAGE_WIDTH}px;height:8000px;border:0;background:#fff;`;
  const iframe = document.createElement("iframe");
  iframe.setAttribute("sandbox", "allow-same-origin");
  iframe.setAttribute("title", "");
  iframe.style.cssText = frameStyle;
  // The measure frame is sandboxed. html2canvas does not return for a node inside
  // that frame, so the canvas reads a second frame. Both documents carry
  // script-src 'none', and both frames are removed when the capture ends.
  const drawFrame = document.createElement("iframe");
  drawFrame.setAttribute("title", "");
  drawFrame.style.cssText = frameStyle;
  document.body.appendChild(iframe);
  document.body.appendChild(drawFrame);
  if (state) {
    state.iframe = iframe;
    state.drawFrame = drawFrame;
  }
  try {
    const sourceHtml = innerHtml || "";
    const hasDraft = htmlHasDraftStamp(sourceHtml);
    const html = captureDocumentHtml(css || "", sourceHtml);
    const doc = iframe.contentDocument;
    doc.open();
    doc.write(html);
    doc.close();
    const drawDoc = drawFrame.contentDocument;
    drawDoc.open();
    drawDoc.write(html);
    drawDoc.close();
    // position:fixed would land on one sliced page. Drop it from the parsed
    // documents and paint the mark onto each page bitmap instead.
    removeDraftStamps(doc);
    removeDraftStamps(drawDoc);
    await waitImages(doc, 2500);
    await waitImages(drawDoc, 2500);
    throwIfAborted(signal);
    const wrap = doc.querySelector(".doc-wrap");
    const drawWrap = drawDoc.querySelector(".doc-wrap");
    const total = Math.max(wrap ? wrap.scrollHeight : 0, wrap ? wrap.getBoundingClientRect().height : 0);
    const bottoms = collectBreakBottoms(wrap);
    const ends = pdfPageBreaks(bottoms, total || 1, PDF_PAGE_HEIGHT);
    const pdf = new JsPDF({ unit: "pt", format: "letter" });
    const useForeign = foreignObject !== false && PDF_FOREIGN_OBJECT;
    const pixels = Math.ceil(PDF_PAGE_WIDTH * 2) * Math.ceil((total || 1) * 2);
    drawFrame.style.height = Math.max(PDF_PAGE_HEIGHT, (total || 1) + 40) + "px";
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    // One foreignObject capture stays under the iOS canvas limit for a single page.
    // Taller documents are drawn page by page. That crop is blank with foreignObject
    // left on, so those pages are drawn with foreignObjectRendering false.
    const pageByPage = pixels >= 16000000 || ends.length > 1;
    const full = pageByPage
      ? null
      : await html2canvas(drawWrap, {
        scale: 2,
        backgroundColor: "#fff",
        windowWidth: 700,
        foreignObjectRendering: useForeign,
        logging: false
      });
    if (full && state && state.canvases) state.canvases.push(full);
    let start = 0;
    for (let i = 0; i < ends.length; i++) {
      throwIfAborted(signal);
      const end = ends[i];
      const slice = Math.max(1, end - start);
      let canvas;
      if (full) {
        canvas = document.createElement("canvas");
        canvas.width = full.width;
        canvas.height = Math.max(1, Math.round(slice * 2));
        const ctx = canvas.getContext("2d");
        ctx.fillStyle = "#fff";
        ctx.fillRect(0, 0, canvas.width, canvas.height);
        ctx.drawImage(full, 0, Math.round(start * 2), full.width, canvas.height, 0, 0, full.width, canvas.height);
      } else {
        canvas = await html2canvas(drawWrap, {
          scale: 2,
          backgroundColor: "#fff",
          y: start,
          height: slice,
          windowWidth: 700,
          foreignObjectRendering: false,
          logging: false
        });
      }
      if (state && state.canvases) state.canvases.push(canvas);
      try {
        rejectBlankPage(canvas);
      } catch (err) {
        try { canvas.width = 0; canvas.height = 0; } catch (e) { /* ignore */ }
        throw err;
      }
      if (hasDraft) canvas = paintDraftStamp(canvas);
      const jpeg = canvas.toDataURL("image/jpeg", 0.92);
      if (i > 0) pdf.addPage();
      const drawH = (792 - PDF_MARGIN_PT * 2) * (slice / PDF_PAGE_HEIGHT);
      pdf.addImage(jpeg, "JPEG", PDF_MARGIN_PT, PDF_MARGIN_PT, 612 - PDF_MARGIN_PT * 2, drawH);
      try { canvas.width = 0; canvas.height = 0; } catch (e) { /* ignore */ }
      start = end;
    }
    if (full) { try { full.width = 0; full.height = 0; } catch (e) { /* ignore */ } }
    const blob = pdf.output("blob");
    if (state) state.blob = blob;
    return blob;
  } finally {
    if (state && state.iframe === iframe) state.iframe = null;
    if (state && state.drawFrame === drawFrame) state.drawFrame = null;
    [iframe, drawFrame].forEach(frame => {
      try { frame.remove(); } catch (e) {
        try { if (frame.parentNode) frame.parentNode.removeChild(frame); } catch (e2) { /* ignore */ }
      }
    });
  }
}

export async function deliverPdfFile(file, env) {
  const nav = (env && env.nav) || (typeof navigator !== "undefined" ? navigator : null);
  const standalone = !!(env && env.standalone);
  const result = { ok: false, file, message: "", needsTap: false, download: false };
  let can = false;
  try {
    can = !!(nav && typeof nav.canShare === "function" && nav.canShare({ files: [file] }));
  } catch (e) {
    can = false;
  }
  if (can && typeof nav.share === "function") {
    try {
      await nav.share({ files: [file], title: file.name });
      result.ok = true;
      return result;
    } catch (e) {
      const name = e && e.name;
      if (name === "AbortError") {
        result.ok = true;
        result.aborted = true;
        return result;
      }
      if (name === "NotAllowedError") {
        result.needsTap = true;
        result.file = file;
        return result;
      }
      result.message = PDF_SHARE_FAIL;
      return result;
    }
  }
  if (standalone) {
    result.message = PDF_STANDALONE_HINT;
    return result;
  }
  result.download = true;
  result.file = file;
  return result;
}

export function shareReadyFile(file, nav) {
  if (!nav || typeof nav.share !== "function") {
    return Promise.resolve({ ok: false, message: PDF_SHARE_FAIL, file });
  }
  return nav.share({ files: [file], title: file.name }).then(
    () => ({ ok: true, file }),
    (e) => {
      const name = e && e.name;
      if (name === "AbortError") return { ok: true, aborted: true, file };
      if (name === "NotAllowedError") return { needsTap: true, file };
      return { ok: false, message: PDF_SHARE_FAIL, file };
    }
  );
}
