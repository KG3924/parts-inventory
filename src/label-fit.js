// One fit for the on-screen preview and both print sheets.
// Measure only after fonts (and, for print, QR images) are ready.

export const NAME_MIN_PX = 10;
export const FLAG_NAME = "Name too long, shorten in Inventory";
export const FLAG_PN = "Part # too long, shorten in Inventory";

const BROTHER = { name: ".dk-name", nameMax: 28, nameLh: 1.12, nameGap: 0, pnMax: 16, pnLh: 1.15, reset: true };
const PAPER = { name: ".n", nameMax: 12, nameLh: 1.25, nameGap: 6, pnMax: 16, pnLh: 1.2, reset: false };
const NAME_LINES = 3;
const PN_LINES = 2;
const PN_MIN_PX = 10;
const SAFETY_PX = 2; // keep the name 2px short of the box so rounding can never overflow it

const FRAMES = { brother: ".blabel, .dk1201-preview", paper: ".plabel" };

function wrapStyle(el, breakWords) {
  const s = el.style;
  s.display = "block";
  s.overflow = "visible";
  s.textOverflow = "clip";
  s.whiteSpace = "normal";
  s.overflowWrap = breakWords ? "anywhere" : "normal";
  s.wordBreak = "normal";
  s.hyphens = "none";
}

// Largest px in [min, max] where fits(px) is true. null when even min does not fit.
function largest(min, max, fits) {
  if (!fits(min)) return null;
  if (fits(max)) return max;
  let lo = min, hi = max;
  for (let i = 0; i < 18; i++) {
    const mid = (lo + hi) / 2;
    if (fits(mid)) lo = mid; else hi = mid;
  }
  return lo;
}

function fitPn(pn, width, cfg) {
  const s = pn.style;
  s.display = "block";
  s.overflow = "visible";
  s.textOverflow = "clip";
  s.whiteSpace = "normal";
  s.wordBreak = "break-all";
  s.lineHeight = String(cfg.pnLh);
  const fits = px => {
    s.fontSize = px + "px";
    return pn.scrollWidth <= width + 1 && pn.getBoundingClientRect().height <= px * cfg.pnLh * PN_LINES + 4;
  };
  const px = largest(PN_MIN_PX, cfg.pnMax, fits);
  if (px == null) { s.fontSize = PN_MIN_PX + "px"; return { px: PN_MIN_PX, tooLong: true }; }
  s.fontSize = px + "px";
  return { px, tooLong: false };
}

function fitName(el, width, room, cfg) {
  const s = el.style;
  s.lineHeight = String(cfg.nameLh);
  if (cfg.reset) { s.margin = "0"; s.padding = "0"; s.fontWeight = "700"; }
  const fits = px => {
    s.fontSize = px + "px";
    return el.scrollWidth <= width + 1 && el.getBoundingClientRect().height <= Math.min(room - SAFETY_PX, px * cfg.nameLh * NAME_LINES + 1);
  };
  for (const breakWords of [false, true]) {
    wrapStyle(el, breakWords);
    const px = largest(NAME_MIN_PX, cfg.nameMax, fits);
    if (px != null) { s.fontSize = px + "px"; return { px, tooLong: false }; }
  }
  wrapStyle(el, true);
  s.fontSize = NAME_MIN_PX + "px";
  return { px: NAME_MIN_PX, tooLong: true };
}

// Fit one label frame. Returns null when there is nothing to fit or no layout yet.
export function fitLabel(label, kind) {
  const cfg = kind === "paper" ? PAPER : BROTHER;
  const name = label.querySelector(cfg.name);
  const pn = label.querySelector(".p");
  if (!name || !pn) return null;
  const col = pn.parentElement;
  if (col.clientWidth < 8 || label.clientHeight < 8) return null; // not laid out yet
  const cs = getComputedStyle(label);
  const colHeight = kind === "paper"
    ? label.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom)
    : col.clientHeight;
  const p = fitPn(pn, col.clientWidth, cfg);
  const room = colHeight - pn.offsetHeight - cfg.nameGap;
  const n = fitName(name, col.clientWidth, room, cfg);
  // Name too long even at 10px: the box clips it. Make the visible box a whole number of
  // lines tall so the cut lands between lines and no partial row shows.
  const clipBox = kind === "paper" ? name : name.parentElement;
  clipBox.style.height = "";
  clipBox.style.flex = "";
  if (n.tooLong) {
    const lh = parseFloat(getComputedStyle(name).lineHeight) || NAME_MIN_PX * cfg.nameLh;
    const avail = clipBox.getBoundingClientRect().height;
    const lines = Math.max(1, Math.floor((avail + 0.5) / lh));
    clipBox.style.height = (lines * lh) + "px";
    clipBox.style.flex = "0 0 auto";
    // Clip the name box itself. On Letter the name is .n, and .txt also holds the
    // part #, so clipping only .txt lets a too-long name paint over the part #.
    clipBox.style.overflow = "hidden";
  }
  label.dataset.fitName = String(n.px);
  label.dataset.fitPn = String(p.px);
  return { namePx: n.px, pnPx: p.px, nameTooLong: n.tooLong, pnTooLong: p.tooLong };
}

export function fitLabels(root, kind) {
  const out = [];
  (root || document).querySelectorAll(FRAMES[kind] || FRAMES.brother).forEach(label => out.push({ label, result: fitLabel(label, kind) }));
  return out;
}

export async function fontsReady() {
  if (document.fonts && document.fonts.ready) { try { await document.fonts.ready; } catch (e) {} }
}

function nextFrame() {
  return new Promise(resolve => {
    if (typeof requestAnimationFrame === "function") requestAnimationFrame(() => resolve());
    else setTimeout(resolve, 16);
  });
}

function clearFlags(label) {
  let next = label.nextElementSibling;
  while (next && next.classList && next.classList.contains("label-fit-flag")) {
    const drop = next;
    next = next.nextElementSibling;
    drop.remove();
  }
}

export async function fitPreviewLabels(root) {
  await fontsReady();
  await nextFrame();
  await nextFrame();
  const fitted = fitLabels(root, "brother");
  for (let i = 0; i < fitted.length; i++) {
    const label = fitted[i].label;
    const result = fitted[i].result;
    clearFlags(label);
    if (!result || (!result.nameTooLong && !result.pnTooLong)) continue;
    const notes = [];
    if (result.nameTooLong) notes.push(FLAG_NAME);
    if (result.pnTooLong) notes.push(FLAG_PN);
    const doc = label.ownerDocument || document;
    for (let n = notes.length - 1; n >= 0; n--) {
      const flag = doc.createElement("div");
      flag.className = "label-fit-flag";
      flag.textContent = notes[n];
      label.insertAdjacentElement("afterend", flag);
    }
  }
  return fitted;
}

export function waitForLabelImages(root) {
  const imgs = Array.from((root && root.querySelectorAll && root.querySelectorAll("img")) || []);
  return new Promise(resolve => {
    let settled = false;
    const finish = (extra) => {
      if (settled) return;
      settled = true;
      if (extra) setTimeout(resolve, extra);
      else resolve();
    };
    const cap = setTimeout(() => finish(0), 2500);
    const done = () => {
      clearTimeout(cap);
      finish(150);
    };
    if (!imgs.length) {
      clearTimeout(cap);
      setTimeout(resolve, 150);
      return;
    }
    let left = imgs.length;
    const one = () => {
      left -= 1;
      if (left <= 0) done();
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

export async function prepareLabelSheet(root) {
  await waitForLabelImages(root);
  await fontsReady();
  const scope = root || document;
  const kind = scope.querySelector && scope.querySelector(".plabel") ? "paper" : "brother";
  return fitLabels(scope, kind);
}
