// Optional Bin / Box sub-location for parts. Works before schema/bin1_inventory_bin.sql runs:
// inventory is read with select('*'), so a missing column only hides the bin UI.

export const BIN_ALL = "all";
export const BIN_NONE = "none";
export const BIN_MISSING_HINT = "Bin / Box needs the bin1_inventory_bin SQL step.";

export function normalizeBin(value) {
  const t = String(value == null ? "" : value).trim();
  return t ? t : null;
}

export function binKey(value) {
  const t = normalizeBin(value);
  return t ? t.toLowerCase() : "";
}

export function missingBinColumn(error) {
  if (!error) return false;
  const code = String(error.code || "");
  const msg = String(error.message || "");
  if (!/(^|[^a-z_0-9])bin([^a-z_0-9]|$)/i.test(msg)) return false;
  if (code === "42703" || code === "PGRST204") return true;
  return /column|schema cache|does not exist|could not find/i.test(msg);
}

// Detect from the rows already loaded with select('*'), which never fails because bin is missing.
// Only an empty inventory needs a separate probe.
export async function detectBinColumn(client, rows) {
  const list = rows || [];
  if (list.length) {
    return list.some(row => row && Object.prototype.hasOwnProperty.call(row, "bin"));
  }
  if (!client) return false;
  try {
    const res = await client.from("inventory").select("bin").limit(1);
    return !!(res && !res.error);
  } catch (e) {
    return false;
  }
}

function compareBins(a, b) {
  return a.localeCompare(b, undefined, { numeric: true, sensitivity: "base" })
    || (a < b ? -1 : a > b ? 1 : 0);
}

// Splits parts into unboxed parts (original order kept) and boxes sorted A-Z, ignoring case.
// Parts inside each box keep their incoming order; callers sort them first when needed.
export function splitByBin(parts) {
  const unboxed = [];
  const map = new Map();
  (parts || []).forEach(item => {
    const text = normalizeBin(item && item.bin);
    if (!text) {
      unboxed.push(item);
      return;
    }
    const key = text.toLowerCase();
    let box = map.get(key);
    if (!box) {
      box = { key, label: text, spellings: new Map(), parts: [] };
      map.set(key, box);
    }
    box.spellings.set(text, (box.spellings.get(text) || 0) + 1);
    box.parts.push(item);
  });
  const boxes = [...map.values()].map(box => {
    const spellings = [...box.spellings.entries()].sort((a, b) => (b[1] - a[1]) || (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
    return { key: box.key, label: spellings[0][0], parts: box.parts };
  });
  boxes.sort((a, b) => compareBins(a.key, b.key));
  return { unboxed, boxes };
}

function placeKey(value) {
  return String(value == null ? "" : value).trim().toLowerCase();
}

// Bin names already used on one shelf. With areas on, the same shelf code in another area is a different shelf.
export function binSuggestions(items, location, area, useArea) {
  const rows = (items || []).filter(item => {
    if (!item || placeKey(item.location) !== placeKey(location)) return false;
    if (useArea && placeKey(item.area) !== placeKey(area)) return false;
    return true;
  });
  return splitByBin(rows).boxes.map(box => box.label);
}

export function binHeading(box) {
  const n = box.parts.length;
  return "Box: " + box.label + " (" + n + (n === 1 ? " item)" : " items)");
}

export function binFilterValue(box) {
  return "box:" + box.key;
}

export function filterPartsByBin(parts, filter) {
  const list = (parts || []).slice();
  if (!filter || filter === BIN_ALL) return list;
  if (filter === BIN_NONE) return list.filter(item => !normalizeBin(item && item.bin));
  if (String(filter).startsWith("box:")) {
    const key = String(filter).slice(4);
    return list.filter(item => binKey(item && item.bin) === key);
  }
  return list;
}

export function binFormPayload(payload, raw, available, opened) {
  if (!available) return payload;
  const value = normalizeBin(raw);
  if (opened !== undefined && opened !== null && String(raw == null ? "" : raw) === String(opened)) return payload;
  payload.bin = value;
  return payload;
}

// Builds one bulk update. Only bin and the usual edit stamps change.
export function buildBulkBinUpdate(ids, action, raw, audit) {
  const unique = [];
  const seen = new Set();
  (ids || []).forEach(id => {
    if (id == null || String(id).trim() === "") return;
    const key = String(id);
    if (!seen.has(key)) {
      seen.add(key);
      unique.push(id);
    }
  });
  if (!unique.length) return { error: "Tick at least one part" };
  if (action !== "set" && action !== "clear") return { error: "Unknown bin action" };
  const value = action === "clear" ? null : normalizeBin(raw);
  if (action === "set" && !value) return { error: "Type a Bin / Box name, or use Clear bin." };
  const a = audit || {};
  return {
    ids: unique,
    payload: {
      bin: value,
      updated_by: a.user == null ? null : a.user,
      updated_at: a.at || new Date().toISOString()
    }
  };
}

export function bulkBinConfirmText(update) {
  const n = update.ids.length;
  const parts = n + (n === 1 ? " part" : " parts");
  return update.payload.bin == null
    ? "Clear the Bin / Box for " + parts + "?"
    : "Set Bin / Box to \"" + update.payload.bin + "\" for " + parts + "?";
}

export async function writeBulkBinUpdate(client, update) {
  if (!update || update.error || !update.ids || !update.ids.length) {
    return { error: { message: (update && update.error) || "Tick at least one part" }, data: null };
  }
  const payload = {
    bin: normalizeBin(update.payload && update.payload.bin),
    updated_by: update.payload ? update.payload.updated_by : null,
    updated_at: update.payload ? update.payload.updated_at : new Date().toISOString()
  };
  return await client.from("inventory").update(payload).in("id", update.ids).select("id");
}

function shop() {
  return (typeof window !== "undefined" && window.InmarShop) || {};
}

export function binsOn() {
  return shop().hasBinColumn === true;
}

function node(tag, attrs, text) {
  const n = document.createElement(tag);
  Object.keys(attrs || {}).forEach(key => {
    if (key === "className") n.className = attrs[key];
    else n.setAttribute(key, attrs[key]);
  });
  if (text != null) n.textContent = text;
  return n;
}

export function syncBinForm() {
  if (typeof document === "undefined") return;
  const on = binsOn();
  const wrap = document.getElementById("item-bin-wrap");
  if (wrap) wrap.hidden = !on;
  document.querySelectorAll("[data-bin-bulk]").forEach(bar => {
    bar.hidden = !on || bar.getAttribute("data-bin-hidden") === "1";
  });
  refreshBinSuggestions();
}

export function fillBinForm(item) {
  const input = document.getElementById("item-bin");
  const edit = document.getElementById("edit-id");
  const value = item ? (normalizeBin(item.bin) || "") : "";
  if (input) input.value = value;
  if (edit) {
    if (item) edit.dataset.openBin = value;
    else delete edit.dataset.openBin;

  }
  refreshBinSuggestions();
}

function suggestionsForSelected(ids) {
  const s = shop();
  const wanted = new Set((ids || []).map(String));
  const rows = s.inventory || [];
  const picked = rows.filter(item => wanted.has(String(item.id)));
  const out = new Map();
  picked.forEach(item => {
    binSuggestions(rows, item.location, item.area, s.hasAreaColumn === true).forEach(name => {
      const key = name.toLowerCase();
      if (!out.has(key)) out.set(key, name);
    });
  });
  return [...out.values()].sort((a, b) => compareBins(a.toLowerCase(), b.toLowerCase()));
}

function setOptions(list, names) {
  if (!list) return;
  list.replaceChildren();
  names.forEach(name => {
    const opt = document.createElement("option");
    opt.value = name;
    list.appendChild(opt);
  });
}

export function refreshBinSuggestions() {
  if (typeof document === "undefined") return;
  const list = document.getElementById("item-bin-list");
  if (!list) return;
  const s = shop();
  if (!binsOn()) {
    list.replaceChildren();
    return;
  }
  const loc = document.getElementById("item-location");
  const area = document.getElementById("item-area");
  setOptions(list, binSuggestions(s.inventory || [], loc ? loc.value : "", area ? area.value : "", s.hasAreaColumn === true));
}

let dialogSeq = 0;

// Asks for a bin name and confirms the count in one dialog.
function askBinName(ids, suggestions) {
  const n = ids.length;
  const parts = n + (n === 1 ? " part" : " parts");
  if (typeof document === "undefined" || typeof document.createElement("dialog").showModal !== "function") {
    const typed = window.prompt("Bin / Box for " + parts + (suggestions.length ? "\nExisting: " + suggestions.join(", ") : ""), "");
    if (typed == null) return Promise.resolve(null);
    const value = normalizeBin(typed);
    if (!value) {
      shop().showStatus("Type a Bin / Box name, or use Clear bin.", "error");
      return Promise.resolve(null);
    }
    return Promise.resolve(value);
  }
  return new Promise(resolve => {
    const seq = ++dialogSeq;
    const dialog = node("dialog", { id: "bin-dialog", "aria-labelledby": "bin-dialog-title-" + seq });
    dialog.style.cssText = "max-width:min(28rem,calc(100vw - 2rem));width:28rem;border:1px solid #94a3b8;border-radius:10px;padding:1rem;box-sizing:border-box;";
    const form = node("form", { method: "dialog" });
    form.appendChild(node("h3", { id: "bin-dialog-title-" + seq }, "Set Bin / Box for " + parts));
    const label = node("label", { for: "bin-dialog-input-" + seq }, "Bin / Box");
    const input = node("input", { type: "text", id: "bin-dialog-input-" + seq, list: "bin-dialog-list-" + seq, autocomplete: "off", autocorrect: "off", spellcheck: "false", placeholder: "Pick or type" });
    const list = node("datalist", { id: "bin-dialog-list-" + seq });
    setOptions(list, suggestions);
    const note = node("p", { className: "hint" }, "Only Bin / Box changes on the selected " + parts + ".");
    const error = node("p", { className: "hint", role: "alert" });
    error.hidden = true;
    const buttons = node("div", { className: "btn-group" });
    const cancel = node("button", { type: "button", className: "secondary tap" }, "Cancel");
    const apply = node("button", { type: "submit", className: "tap", id: "bin-dialog-apply" }, "Set bin for " + parts);
    buttons.append(cancel, apply);
    form.append(label, input, list, note, error, buttons);
    dialog.appendChild(form);
    let done = false;
    const finish = value => {
      if (done) return;
      done = true;
      if (dialog.open) dialog.close();
      dialog.remove();
      resolve(value);
    };
    cancel.addEventListener("click", () => finish(null));
    dialog.addEventListener("cancel", event => {
      event.preventDefault();
      finish(null);
    });
    form.addEventListener("submit", event => {
      event.preventDefault();
      const value = normalizeBin(input.value);
      if (!value) {
        error.textContent = "Type a Bin / Box name, or use Clear bin.";
        error.hidden = false;
        input.focus();
        return;
      }
      finish(value);
    });
    document.body.appendChild(dialog);
    dialog.showModal();
    input.focus();
  });
}

let busy = false;

// Shared bulk action. opts: { ids, onDone(changedIds) }
export async function runBulkBin(action, options) {
  if (busy) return false;
  const s = shop();
  if (!s.requireUser || !s.requireUser("changing Bin / Box")) return false;
  if (!binsOn()) {
    s.showStatus(BIN_MISSING_HINT, "error");
    return false;
  }
  const opts = options || {};
  const rows = s.inventory || [];
  const byId = new Map(rows.map(item => [String(item.id), item]));
  // Only parts that exist in the loaded inventory can change.
  const ids = (opts.ids || []).filter(id => id != null && byId.has(String(id)));
  if (!ids.length) {
    s.showStatus("Tick at least one part", "error");
    return false;
  }
  busy = true;
  try {
    let raw = null;
    if (action === "set") {
      const unique = buildBulkBinUpdate(ids, "clear", null).ids;
      raw = await askBinName(unique, suggestionsForSelected(unique));
      if (raw == null) return false;
    }
    const update = buildBulkBinUpdate(ids, action, raw, { user: s.currentUser ? s.currentUser() : null });
    if (update.error) {
      s.showStatus(update.error, "error");
      return false;
    }
    if (action === "clear" && !window.confirm(bulkBinConfirmText(update))) return false;
    const client = s.supabaseClient;
    if (!client) return false;
    const wrote = await writeBulkBinUpdate(client, update);
    if (wrote.error) {
      if (missingBinColumn(wrote.error)) {
        if (typeof window.shopMarkBinMissing === "function") window.shopMarkBinMissing();
        s.showStatus(BIN_MISSING_HINT, "error");
      } else {
        s.showStatus(s.plainDbError ? s.plainDbError(wrote.error, "save") : "Couldn't save — try again", "error");
      }
      return false;
    }
    const changed = wrote.data || [];
    if (typeof opts.onDone === "function") opts.onDone(changed.map(row => String(row.id)));
    const skipped = update.ids.length - changed.length;
    const done = update.payload.bin == null
      ? "Bin / Box cleared: " + changed.length + " parts."
      : "Bin / Box set to \"" + update.payload.bin + "\": " + changed.length + " parts.";
    s.showStatus(done + (skipped > 0 ? " " + skipped + " parts were not changed." : ""), skipped > 0 ? "error" : "success");
    if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
    return true;
  } finally {
    busy = false;
  }
}

// Two buttons appended to a list's bulk bar. getIds reads that list's current ticks.
export function appendBinBulkButtons(host, idPrefix, getIds, onDone) {
  if (!host) return null;
  const bar = node("span", { className: "bin-bulk", "data-bin-bulk": idPrefix, id: idPrefix + "-bin-bar" });
  const set = node("button", { type: "button", className: "secondary tap", id: idPrefix + "-bin-set" }, "Set bin");
  const clear = node("button", { type: "button", className: "secondary tap", id: idPrefix + "-bin-clear" }, "Clear bin");
  set.addEventListener("click", () => runBulkBin("set", { ids: getIds(), onDone }));
  clear.addEventListener("click", () => runBulkBin("clear", { ids: getIds(), onDone }));
  bar.append(set, clear);
  bar.hidden = !binsOn();
  host.appendChild(bar);
  return bar;
}

export function removeChangedTicks(ticks, changedIds) {
  const changed = new Set((changedIds || []).map(String));
  [...ticks].forEach(id => {
    if (changed.has(String(id))) ticks.delete(id);
  });
}

export function installBins() {
  window.BinKit = {
    syncBinForm,
    fillBinForm,
    refreshBinSuggestions,
    appendBinBulkButtons,
    removeChangedTicks,
    normalizeBin,
    missingBinColumn,
    detectBinColumn,
    binFormPayload,
    runBulkBin
  };
  ["focusin", "input", "change", "mousedown", "click"].forEach(type => {
    document.addEventListener(type, event => {
      const t = event.target;
      if (t && t.id === "item-bin") refreshBinSuggestions();
    }, true);
  });
  syncBinForm();
}
