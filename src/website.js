import { appendBinBulkButtons, removeChangedTicks } from "./bins.js";
// Staff website prep. Nothing here is public. A part is on the website only when
// show_on_website === true. Missing columns leave every part off.

export const WEBSITE_HINT = "Website fields need the web1_show_on_website SQL step.";
export const PHOTO_BUCKET = "part-photos";
export const WEBSITE_FILTERS = ["All", "On website", "Not on website"];

const DESC_MAX = 2000;
const FITS_MAX = 200;
const LEAD_MAX = 80;
const PHOTO_PICK_MAX_BYTES = 25 * 1024 * 1024;
export const PHOTO_MAX_EDGE = 1600;
export const PHOTO_JPEG_QUALITY = 0.82;

const ui = {
  filter: "All",
  selecting: false,
  ticks: new Set(),
  pendingFile: null,
  pendingClearPhoto: false,
  replacingPhoto: false,
  previewUrl: "",
  probed: null
};

function shop() {
  return window.InmarShop || {};
}

function el(tag, attrs) {
  const node = document.createElement(tag);
  if (attrs) {
    Object.keys(attrs).forEach(key => {
      if (key === "className") node.className = attrs[key];
      else if (key === "text") node.textContent = attrs[key];
      else node.setAttribute(key, attrs[key]);
    });
  }
  return node;
}

function trimText(value) {
  const text = String(value == null ? "" : value).trim();
  return text || null;
}

export function isShownOnWebsite(item) {
  return !!(item && item.show_on_website === true);
}

export function matchesWebsiteFilter(item, filter) {
  if (!filter || filter === "All") return true;
  if (filter === "On website") return isShownOnWebsite(item);
  if (filter === "Not on website") return !isShownOnWebsite(item);
  return true;
}

export function missingWebDescription(item) {
  if (!isShownOnWebsite(item)) return false;
  return !trimText(item && item.web_description);
}

export function isPhotoShownOnWebsite(item) {
  return !!(item && item.web_photo_path && item.show_photo_on_website === true);
}

export function photoWebsiteStateText(item) {
  if (!item || !item.web_photo_path) return "";
  return isPhotoShownOnWebsite(item) ? "Photo on website" : "Photo not on website";
}

export function websiteRowLabels(item) {
  const labels = [];
  if (isShownOnWebsite(item)) {
    labels.push("On website");
    if (missingWebDescription(item)) labels.push("Missing web description");
  }
  const photoState = photoWebsiteStateText(item);
  if (photoState) labels.push(photoState);
  return labels;
}

export function websitePayloadFromFields(fields) {
  const src = fields || {};
  const hasPhoto = src.hasPhoto === true;
  return {
    show_on_website: src.showOnWebsite === true,
    show_photo_on_website: hasPhoto && src.showPhotoOnWebsite === true,
    web_description: trimText(src.webDescription),
    web_fits: trimText(src.webFits),
    web_lead_time: trimText(src.webLeadTime)
  };
}

export function websiteFormProblem(fields) {
  const src = fields || {};
  const desc = String(src.webDescription == null ? "" : src.webDescription);
  const fits = String(src.webFits == null ? "" : src.webFits);
  const lead = String(src.webLeadTime == null ? "" : src.webLeadTime);
  if (desc.length > DESC_MAX) return "Web description must be 2000 characters or fewer.";
  if (fits.length > FITS_MAX) return "Fits must be 200 characters or fewer.";
  if (lead.length > LEAD_MAX) return "Lead time must be 80 characters or fewer.";
  return "";
}

export function bulkWebsitePayload(on) {
  return { show_on_website: on === true };
}

export function bulkPhotoPayload(on) {
  return { show_photo_on_website: on === true };
}

function namedColumns(message) {
  const names = [];
  const text = String(message || "");
  const quoted = text.matchAll(/'([A-Za-z_][A-Za-z0-9_]*)'/g);
  for (const hit of quoted) names.push(hit[1].toLowerCase());
  const bare = text.matchAll(/column\s+(?:[A-Za-z_][A-Za-z0-9_]*\.)?"?([A-Za-z_][A-Za-z0-9_]*)"?/gi);
  for (const hit of bare) names.push(hit[1].toLowerCase());
  return names;
}

const WEBSITE_COLUMNS = ["show_on_website", "show_photo_on_website", "web_description", "web_fits", "web_lead_time", "web_photo_path"];

export function missingWebsiteColumn(error) {
  if (!error) return false;
  const code = String(error.code || "");
  const msg = String(error.message || "");
  const names = namedColumns(msg);
  const namesWebsite = names.some(name => WEBSITE_COLUMNS.includes(name))
    || WEBSITE_COLUMNS.some(name => new RegExp(name, "i").test(msg));
  const namesOther = names.some(name => !WEBSITE_COLUMNS.includes(name) && name !== "inventory" && name !== "public");
  if (code === "PGRST204" || code === "42703") {
    if (namesOther && !namesWebsite) return false;
    return namesWebsite || names.length === 0;
  }
  const missingish = /column|schema cache|does not exist|could not find/i.test(msg);
  return missingish && namesWebsite;
}

export function websiteFeaturesOn() {
  const rows = shop().inventory || [];
  if (rows.length) {
    return Object.prototype.hasOwnProperty.call(rows[0], "show_on_website")
      && Object.prototype.hasOwnProperty.call(rows[0], "show_photo_on_website");
  }
  return ui.probed === true;
}

export function activeWebsiteFilter() {
  return websiteFeaturesOn() ? ui.filter : "All";
}

function readFormFields() {
  return {
    showOnWebsite: !!(document.getElementById("item-show-on-website") && document.getElementById("item-show-on-website").checked),
    showPhotoOnWebsite: !!(document.getElementById("item-show-photo-on-website") && document.getElementById("item-show-photo-on-website").checked),
    hasPhoto: photoIsShowing(),
    webDescription: document.getElementById("item-web-description") ? document.getElementById("item-web-description").value : "",
    webFits: document.getElementById("item-web-fits") ? document.getElementById("item-web-fits").value : "",
    webLeadTime: document.getElementById("item-web-lead-time") ? document.getElementById("item-web-lead-time").value : ""
  };
}

export function applyWebsitePayload(payload) {
  if (!payload || !websiteFeaturesOn()) return "";
  const fields = readFormFields();
  const problem = websiteFormProblem(fields);
  if (problem) return problem;
  Object.assign(payload, websitePayloadFromFields(fields));
  if (ui.pendingClearPhoto) payload.web_photo_path = null;
  else if (ui.savedPhotoPath) payload.web_photo_path = ui.savedPhotoPath;
  return "";
}

function currentEditItem() {
  const id = document.getElementById("edit-id") && document.getElementById("edit-id").value;
  if (!id) return null;
  return (shop().inventory || []).find(row => String(row.id) === String(id)) || null;
}

export function photoTargetSize(width, height, maxEdge) {
  const w = Number(width) || 0;
  const h = Number(height) || 0;
  const edge = Number(maxEdge) > 0 ? Number(maxEdge) : PHOTO_MAX_EDGE;
  if (w <= 0 || h <= 0) return { width: 0, height: 0 };
  const longest = Math.max(w, h);
  if (longest <= edge) return { width: Math.round(w), height: Math.round(h) };
  const scale = edge / longest;
  return {
    width: Math.max(1, Math.round(w * scale)),
    height: Math.max(1, Math.round(h * scale))
  };
}

function photoProblem(file) {
  if (!file) return "";
  const type = String(file.type || "");
  if (type && !type.startsWith("image/")) return "Photo must be a picture.";
  if (file.size > PHOTO_PICK_MAX_BYTES) return "Photo is too large. Try a smaller picture.";
  return "";
}

function readFileAsDataUrl(file) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result || ""));
    reader.onerror = () => reject(new Error("unreadable"));
    reader.readAsDataURL(file);
  });
}

function loadPhotoImageFromUrl(url) {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => reject(new Error("unreadable"));
    img.src = url;
  });
}

async function compressPhoto(file) {
  let source;
  let width = 0;
  let height = 0;
  if (typeof createImageBitmap === "function") {
    source = await createImageBitmap(file);
    width = source.width;
    height = source.height;
  } else {
    source = await loadPhotoImageFromUrl(await readFileAsDataUrl(file));
    width = source.naturalWidth || source.width;
    height = source.naturalHeight || source.height;
  }
  const size = photoTargetSize(width, height);
  if (!size.width || !size.height) throw new Error("unreadable");
  const canvas = document.createElement("canvas");
  canvas.width = size.width;
  canvas.height = size.height;
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("unreadable");
  ctx.drawImage(source, 0, 0, size.width, size.height);
  if (source && typeof source.close === "function") source.close();
  const blob = await new Promise(resolve => canvas.toBlob(resolve, "image/jpeg", PHOTO_JPEG_QUALITY));
  if (!blob) throw new Error("unreadable");
  return new File([blob], "photo.jpg", { type: "image/jpeg" });
}

async function takePickedPhoto(file) {
  const problem = photoProblem(file);
  if (problem) {
    if (shop().showStatus) shop().showStatus(problem, "error");
    return;
  }
  try {
    ui.pendingFile = await compressPhoto(file);
  } catch (e) {
    if (shop().showStatus) shop().showStatus("Couldn't read that photo. Try another picture.", "error");
    return;
  }
  ui.pendingClearPhoto = false;
  ui.replacingPhoto = false;
  paintPhotoActions();
  previewPhoto(ui.savedPhotoPath);
}

async function uploadPendingPhoto(partId) {
  const file = ui.pendingFile;
  if (!file || !partId) return "";
  const problem = photoProblem(file);
  if (problem) return problem;
  const client = shop().supabaseClient;
  if (!client || !client.storage) return "Couldn't save the photo. Try again.";
  const path = String(partId) + "/photo.jpg";
  const uploaded = await client.storage.from(PHOTO_BUCKET).upload(path, file, {
    upsert: true,
    contentType: "image/jpeg"
  });
  if (uploaded.error) return "Couldn't save the photo. Try again.";
  if (ui.savedPhotoPath && ui.savedPhotoPath !== path) await removeStoredPhoto(ui.savedPhotoPath);
  ui.savedPhotoPath = path;
  ui.pendingFile = null;
  ui.pendingClearPhoto = false;
  return "";
}

async function removeStoredPhoto(path) {
  if (!path) return;
  const client = shop().supabaseClient;
  if (!client || !client.storage) return;
  try {
    await client.storage.from(PHOTO_BUCKET).remove([path]);
  } catch (e) { /* keep the part save even if the old file stays */ }
}

async function previewPhoto(path) {
  const img = document.getElementById("item-web-photo-preview");
  if (!img) return;
  ui.previewUrl = "";
  if (ui.pendingFile) {
    try {
      ui.previewUrl = await readFileAsDataUrl(ui.pendingFile);
    } catch (e) {
      img.hidden = true;
      return;
    }
    img.src = ui.previewUrl;
    img.hidden = false;
    paintPhotoWebsiteTick();
    return;
  }
  if (!path || ui.pendingClearPhoto) {
    img.removeAttribute("src");
    img.hidden = true;
    paintPhotoWebsiteTick();
    return;
  }
  const client = shop().supabaseClient;
  if (!client || !client.storage) {
    img.hidden = true;
    paintPhotoWebsiteTick();
    return;
  }
  const signed = await client.storage.from(PHOTO_BUCKET).createSignedUrl(path, 3600);
  if (signed.error || !signed.data || !signed.data.signedUrl) {
    img.hidden = true;
    paintPhotoWebsiteTick();
    return;
  }
  ui.previewUrl = signed.data.signedUrl;
  img.src = ui.previewUrl;
  img.hidden = false;
  paintPhotoWebsiteTick();
}

function paintReadiness() {
  const hint = document.getElementById("item-web-ready-hint");
  if (!hint) return;
  const on = !!(document.getElementById("item-show-on-website") && document.getElementById("item-show-on-website").checked);
  const desc = document.getElementById("item-web-description") ? document.getElementById("item-web-description").value : "";
  const missing = on && !trimText(desc);
  hint.hidden = !missing;
  hint.textContent = missing ? "Missing web description" : "";
}

export function paintWebsiteForm() {
  const wrap = document.getElementById("item-website-wrap");
  const missing = document.getElementById("website-missing-hint");
  if (missing) missing.hidden = websiteFeaturesOn();
  if (!wrap) return;
  wrap.hidden = !websiteFeaturesOn();
  if (!websiteFeaturesOn()) return;
  const item = currentEditItem();
  const box = document.getElementById("item-show-on-website");
  const desc = document.getElementById("item-web-description");
  const fits = document.getElementById("item-web-fits");
  const lead = document.getElementById("item-web-lead-time");
  if (box) box.checked = isShownOnWebsite(item);
  const photoBox = document.getElementById("item-show-photo-on-website");
  if (photoBox) photoBox.checked = isPhotoShownOnWebsite(item);
  if (desc) desc.value = item && item.web_description ? item.web_description : "";
  if (fits) fits.value = item && item.web_fits ? item.web_fits : "";
  if (lead) lead.value = item && item.web_lead_time ? item.web_lead_time : "";
  ui.pendingFile = null;
  ui.pendingClearPhoto = false;
  ui.savedPhotoPath = item && item.web_photo_path ? item.web_photo_path : "";
  ["item-web-photo-camera", "item-web-photo-library"].forEach(id => {
    const file = document.getElementById(id);
    if (file) file.value = "";
  });
  const photoWrap = document.getElementById("item-web-photo-wrap");
  const photoHint = document.getElementById("item-web-photo-hint");
  const editing = !!item;
  if (photoWrap) photoWrap.hidden = !editing;
  if (photoHint) {
    photoHint.hidden = editing;
    photoHint.textContent = "Save the part first, then add a photo.";
  }
  ui.replacingPhoto = false;
  paintPhotoActions();
  previewPhoto(item && item.web_photo_path);
  paintReadiness();
}

function photoIsShowing() {
  return !!(ui.pendingFile || (ui.savedPhotoPath && !ui.pendingClearPhoto));
}

function paintPhotoActions() {
  const addRow = document.getElementById("item-web-photo-add");
  const editRow = document.getElementById("item-web-photo-edit");
  const showing = photoIsShowing();
  if (addRow) addRow.hidden = showing && !ui.replacingPhoto;
  if (editRow) editRow.hidden = !showing;
  paintPhotoWebsiteTick();
}

function paintPhotoWebsiteTick() {
  const box = document.getElementById("item-show-photo-on-website");
  const hint = document.getElementById("item-show-photo-hint");
  const hasPhoto = photoIsShowing();
  if (box) {
    box.disabled = !hasPhoto;
    if (!hasPhoto) box.checked = false;
  }
  if (hint) {
    hint.textContent = hasPhoto
      ? "Off until you tick it. Staff can still see the saved photo."
      : "Add a photo first. This stays off until a photo is saved.";
  }
}

function clearWebsiteForm() {
  ui.pendingFile = null;
  ui.pendingClearPhoto = false;
  ui.savedPhotoPath = "";
  paintWebsiteForm();
  const box = document.getElementById("item-show-on-website");
  if (box) box.checked = false;
  const photoBox = document.getElementById("item-show-photo-on-website");
  if (photoBox) {
    photoBox.checked = false;
    photoBox.disabled = true;
  }
  ["item-web-description", "item-web-fits", "item-web-lead-time"].forEach(id => {
    const node = document.getElementById(id);
    if (node) node.value = "";
  });
  paintReadiness();
}

function injectForm() {
  if (document.getElementById("item-website-wrap")) return;
  const notes = document.getElementById("item-notes");
  if (!notes || !notes.parentNode) return;
  const missing = el("p", { className: "hint", id: "website-missing-hint", text: WEBSITE_HINT });
  missing.hidden = true;
  const wrap = el("div", { id: "item-website-wrap" });
  wrap.hidden = true;
  wrap.appendChild(el("h3", { className: "website-heading", text: "Website" }));
  const tick = el("label", { className: "website-tick" });
  const box = el("input", { type: "checkbox", id: "item-show-on-website" });
  box.addEventListener("change", paintReadiness);
  tick.appendChild(box);
  tick.appendChild(document.createTextNode(" Show on website"));
  wrap.appendChild(tick);
  wrap.appendChild(el("p", { className: "hint", text: "Off until you tick it. Nothing is public yet." }));
  const photoTick = el("label", { className: "website-tick", id: "item-show-photo-wrap" });
  const photoBox = el("input", { type: "checkbox", id: "item-show-photo-on-website" });
  photoBox.disabled = true;
  photoTick.appendChild(photoBox);
  photoTick.appendChild(document.createTextNode(" Show photo on website"));
  wrap.appendChild(photoTick);
  wrap.appendChild(el("p", { className: "hint", id: "item-show-photo-hint", text: "Add a photo first. This stays off until a photo is saved." }));
  const ready = el("p", { className: "hint website-ready-hint", id: "item-web-ready-hint" });
  ready.hidden = true;
  wrap.appendChild(ready);
  wrap.appendChild(el("label", { for: "item-web-description", text: "Web description" }));
  const desc = el("textarea", { id: "item-web-description", rows: "3", maxlength: String(DESC_MAX) });
  desc.placeholder = "Customer-facing description";
  desc.addEventListener("input", paintReadiness);
  wrap.appendChild(desc);
  wrap.appendChild(el("p", { className: "hint", text: "Shown to customers later. Internal notes stay on this screen." }));
  wrap.appendChild(el("label", { for: "item-web-fits", text: "Fits" }));
  const fits = el("input", { type: "text", id: "item-web-fits", maxlength: String(FITS_MAX), autocomplete: "off" });
  fits.placeholder = "Machine models, free text";
  wrap.appendChild(fits);
  wrap.appendChild(el("label", { for: "item-web-lead-time", text: "Typical lead time" }));
  const lead = el("input", { type: "text", id: "item-web-lead-time", maxlength: String(LEAD_MAX), autocomplete: "off" });
  lead.placeholder = "e.g. 4 weeks";
  wrap.appendChild(lead);
  const photoWrap = el("div", { id: "item-web-photo-wrap" });
  photoWrap.appendChild(el("div", { className: "website-photo-label", text: "Photo" }));
  const preview = el("img", { id: "item-web-photo-preview", alt: "Part photo thumbnail", hidden: "hidden" });
  photoWrap.appendChild(preview);
  const camera = el("input", {
    type: "file",
    id: "item-web-photo-camera",
    accept: "image/*",
    capture: "environment"
  });
  const library = el("input", {
    type: "file",
    id: "item-web-photo-library",
    accept: "image/*"
  });
  camera.hidden = true;
  library.hidden = true;
  const onPick = async input => {
    const picked = input.files && input.files[0];
    if (picked) await takePickedPhoto(picked);
    input.value = "";
  };
  camera.addEventListener("change", () => onPick(camera));
  library.addEventListener("change", () => onPick(library));
  photoWrap.appendChild(camera);
  photoWrap.appendChild(library);
  const addRow = el("div", { className: "website-photo-actions", id: "item-web-photo-add" });
  const takeBtn = el("button", { type: "button", className: "tap", id: "item-web-photo-take", text: "Take photo" });
  takeBtn.addEventListener("click", () => camera.click());
  const libBtn = el("button", { type: "button", className: "secondary tap", id: "item-web-photo-choose", text: "Choose from library" });
  libBtn.addEventListener("click", () => library.click());
  addRow.appendChild(takeBtn);
  addRow.appendChild(libBtn);
  photoWrap.appendChild(addRow);
  const editRow = el("div", { className: "website-photo-actions", id: "item-web-photo-edit" });
  editRow.hidden = true;
  const replaceBtn = el("button", { type: "button", className: "secondary tap", id: "item-web-photo-replace", text: "Replace" });
  replaceBtn.addEventListener("click", () => {
    ui.replacingPhoto = true;
    paintPhotoActions();
  });
  const clearPhoto = el("button", { type: "button", className: "secondary tap", id: "item-web-photo-clear", text: "Remove" });
  clearPhoto.addEventListener("click", () => {
    ui.pendingFile = null;
    ui.pendingClearPhoto = true;
    ui.replacingPhoto = false;
    previewPhoto("");
    paintPhotoActions();
  });
  editRow.appendChild(replaceBtn);
  editRow.appendChild(clearPhoto);
  photoWrap.appendChild(editRow);
  wrap.appendChild(photoWrap);
  const photoHint = el("p", { className: "hint", id: "item-web-photo-hint", text: "Save the part first, then add a photo." });
  wrap.appendChild(photoHint);
  notes.parentNode.insertBefore(missing, notes.nextSibling);
  notes.parentNode.insertBefore(wrap, missing.nextSibling);
}

function injectInventory() {
  const card = document.querySelector("#inventory .card");
  if (!card || document.getElementById("website-filters")) return;
  const catRow = document.getElementById("factor-filters") || document.getElementById("category-filters");
  const filterRow = el("div", { className: "filter-row", id: "website-filter-row" });
  filterRow.appendChild(el("div", { className: "filter-row-label", text: "Website" }));
  const chips = el("div", { id: "website-filters", className: "source-filters" });
  filterRow.appendChild(chips);
  const tools = el("div", { id: "website-bulk-bar", className: "website-bulk-bar" });
  const selectBtn = el("button", { type: "button", className: "secondary tap", id: "website-select-btn", text: "Select parts" });
  selectBtn.addEventListener("click", () => {
    ui.selecting = !ui.selecting;
    if (!ui.selecting) ui.ticks.clear();
    refreshWebsiteUi();
    if (typeof window.renderTable === "function") window.renderTable();
  });
  tools.appendChild(selectBtn);
  const allBtn = el("button", { type: "button", className: "secondary tap", id: "website-select-all", text: "Select shown" });
  allBtn.addEventListener("click", selectShown);
  tools.appendChild(allBtn);
  const onBtn = el("button", { type: "button", className: "tap", id: "website-bulk-on", text: "Show on website" });
  onBtn.addEventListener("click", () => bulkSet(true));
  tools.appendChild(onBtn);
  const offBtn = el("button", { type: "button", className: "secondary tap", id: "website-bulk-off", text: "Hide from website" });
  offBtn.addEventListener("click", () => bulkSet(false));
  tools.appendChild(offBtn);
  const photoOnBtn = el("button", { type: "button", className: "secondary tap", id: "website-bulk-photo-on", text: "Show photo on website" });
  photoOnBtn.addEventListener("click", () => bulkSetPhoto(true));
  tools.appendChild(photoOnBtn);
  const photoOffBtn = el("button", { type: "button", className: "secondary tap", id: "website-bulk-photo-off", text: "Hide photo from website" });
  photoOffBtn.addEventListener("click", () => bulkSetPhoto(false));
  tools.appendChild(photoOffBtn);
  appendBinBulkButtons(tools, "website", () => [...ui.ticks], changed => removeChangedTicks(ui.ticks, changed));
  const count = el("span", { id: "website-tick-count", className: "hint", text: "0 selected" });
  tools.appendChild(count);
  const hint = el("p", { className: "hint", id: "website-list-hint", text: WEBSITE_HINT });
  if (catRow && catRow.parentNode) {
    catRow.parentNode.insertAdjacentElement("afterend", hint);
    hint.insertAdjacentElement("afterend", filterRow);
    filterRow.insertAdjacentElement("afterend", tools);
  } else {
    card.appendChild(hint);
    card.appendChild(filterRow);
    card.appendChild(tools);
  }
}

function renderFilterChips() {
  const host = document.getElementById("website-filters");
  if (!host) return;
  host.replaceChildren();
  WEBSITE_FILTERS.forEach(name => {
    const btn = el("button", {
      type: "button",
      className: "filter-chip" + (ui.filter === name ? " active" : ""),
      text: name
    });
    btn.addEventListener("click", () => {
      ui.filter = name;
      renderFilterChips();
      if (typeof window.renderTable === "function") window.renderTable();
    });
    host.appendChild(btn);
  });
}

function visibleRowIds() {
  return Array.from(document.querySelectorAll("#inventory-body tr.inv-row")).map(row => row.getAttribute("data-id")).filter(Boolean);
}

function selectShown() {
  visibleRowIds().forEach(id => ui.ticks.add(String(id)));
  decorateRows();
  paintBulkBar();
}

function paintBulkBar() {
  const on = websiteFeaturesOn();
  const bar = document.getElementById("website-bulk-bar");
  const row = document.getElementById("website-filter-row");
  const hint = document.getElementById("website-list-hint");
  if (hint) hint.hidden = on;
  if (row) row.hidden = !on;
  if (bar) bar.hidden = !on;
  const selectBtn = document.getElementById("website-select-btn");
  if (selectBtn) selectBtn.textContent = ui.selecting ? "Done selecting" : "Select parts";
  ["website-select-all", "website-bulk-on", "website-bulk-off", "website-bulk-photo-on", "website-bulk-photo-off", "website-tick-count"].forEach(id => {
    const node = document.getElementById(id);
    if (node) node.hidden = !ui.selecting;
  });
  const count = document.getElementById("website-tick-count");
  if (count) count.textContent = ui.ticks.size + " selected";
  const binBar = document.getElementById("website-bin-bar");
  if (binBar) {
    binBar.setAttribute("data-bin-hidden", ui.selecting ? "0" : "1");
    binBar.hidden = !ui.selecting || shop().hasBinColumn !== true;
  }
}

function decorateRows() {
  const body = document.getElementById("inventory-body");
  if (!body) return;
  const byId = new Map((shop().inventory || []).map(item => [String(item.id), item]));
  body.querySelectorAll("tr.inv-row").forEach(row => {
    const id = row.getAttribute("data-id");
    const item = byId.get(String(id));
    const nameCell = row.querySelector(".inv-name");
    if (!nameCell || !item) return;
    nameCell.querySelectorAll(".website-row-extra").forEach(node => node.remove());
    if (ui.selecting && websiteFeaturesOn()) {
      const lab = el("label", { className: "website-row-extra website-row-tick" });
      const box = el("input", { type: "checkbox" });
      box.checked = ui.ticks.has(String(id));
      box.setAttribute("aria-label", "Select " + (item.name || "part"));
      box.addEventListener("click", event => event.stopPropagation());
      box.addEventListener("change", () => {
        if (box.checked) ui.ticks.add(String(id));
        else ui.ticks.delete(String(id));
        paintBulkBar();
      });
      lab.appendChild(box);
      lab.appendChild(document.createTextNode(" Select"));
      nameCell.insertBefore(lab, nameCell.firstChild);
    }
    (websiteFeaturesOn() ? websiteRowLabels(item) : []).forEach(text => {
      const badge = el("span", {
        className: "badge website-row-extra " + (text === "Missing web description" ? "website-missing" : "website-on"),
        text
      });
      nameCell.appendChild(badge);
    });
  });
}

async function bulkSet(on) {
  if (!shop().requireUser || !shop().requireUser(on ? "showing parts on the website" : "hiding parts from the website")) return;
  if (!websiteFeaturesOn()) {
    shop().showStatus(WEBSITE_HINT, "error");
    return;
  }
  const ids = [...ui.ticks];
  if (!ids.length) {
    shop().showStatus("Tick at least one part", "error");
    return;
  }
  const verb = on ? "Show" : "Hide";
  if (!confirm(verb + " " + ids.length + " parts on the website?")) return;
  const client = shop().supabaseClient;
  if (!client) return;
  const payload = Object.assign(bulkWebsitePayload(on), {
    updated_by: shop().currentUser ? shop().currentUser() : null,
    updated_at: new Date().toISOString()
  });
  const wrote = await client.from("inventory").update(payload).in("id", ids).select("id");
  if (wrote.error && missingWebsiteColumn(wrote.error)) {
    ui.probed = false;
    shop().showStatus(WEBSITE_HINT, "error");
    refreshWebsiteUi();
    return;
  }
  if (wrote.error) {
    shop().showStatus(shop().plainDbError ? shop().plainDbError(wrote.error, "save") : "Couldn't save — try again", "error");
    return;
  }
  const changed = wrote.data || [];
  const byId = new Map((shop().inventory || []).map(item => [String(item.id), item]));
  for (const row of changed) {
    const item = byId.get(String(row.id)) || {};
    if (typeof window.shopLogAdjustment === "function") {
      await window.shopLogAdjustment({
        inventory_id: row.id,
        part_number: item.part_number,
        name: item.name,
        action: "update",
        qty_before: item.qty,
        qty_after: item.qty,
        details: on ? "Show on website" : "Hide from website"
      });
    }
  }
  ui.ticks.clear();
  shop().showStatus((on ? "Shown on website: " : "Hidden from website: ") + changed.length + " parts.", "success");
  if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
}

async function bulkSetPhoto(on) {
  if (!shop().requireUser || !shop().requireUser(on ? "showing part photos on the website" : "hiding part photos from the website")) return;
  if (!websiteFeaturesOn()) {
    shop().showStatus(WEBSITE_HINT, "error");
    return;
  }
  const ids = [...ui.ticks];
  if (!ids.length) {
    shop().showStatus("Tick at least one part", "error");
    return;
  }
  const byId = new Map((shop().inventory || []).map(item => [String(item.id), item]));
  const withPhoto = ids.filter(id => {
    const item = byId.get(String(id));
    return !!(item && item.web_photo_path);
  });
  const skipped = ids.length - withPhoto.length;
  if (on && !withPhoto.length) {
    shop().showStatus("None of the ticked parts have a photo.", "error");
    return;
  }
  const targetIds = on ? withPhoto : ids;
  const verb = on ? "Show" : "Hide";
  let msg = verb + " the photo on the website for " + targetIds.length + " parts?";
  if (on && skipped) msg += " " + skipped + " ticked parts have no photo and will stay off.";
  if (!confirm(msg)) return;
  const client = shop().supabaseClient;
  if (!client) return;
  const payload = Object.assign(bulkPhotoPayload(on), {
    updated_by: shop().currentUser ? shop().currentUser() : null,
    updated_at: new Date().toISOString()
  });
  const wrote = await client.from("inventory").update(payload).in("id", targetIds).select("id");
  if (wrote.error && missingWebsiteColumn(wrote.error)) {
    ui.probed = false;
    shop().showStatus(WEBSITE_HINT, "error");
    refreshWebsiteUi();
    return;
  }
  if (wrote.error) {
    shop().showStatus(shop().plainDbError ? shop().plainDbError(wrote.error, "save") : "Couldn't save — try again", "error");
    return;
  }
  const changed = wrote.data || [];
  for (const row of changed) {
    const item = byId.get(String(row.id)) || {};
    if (typeof window.shopLogAdjustment === "function") {
      await window.shopLogAdjustment({
        inventory_id: row.id,
        part_number: item.part_number,
        name: item.name,
        action: "update",
        qty_before: item.qty,
        qty_after: item.qty,
        details: on ? "Show photo on website" : "Hide photo from website"
      });
    }
  }
  ui.ticks.clear();
  shop().showStatus((on ? "Photo shown on website: " : "Photo hidden from website: ") + changed.length + " parts.", "success");
  if (typeof window.shopLoadInventory === "function") await window.shopLoadInventory();
}

async function probeWebsiteColumns() {
  const rows = shop().inventory || [];
  if (rows.length) {
    ui.probed = Object.prototype.hasOwnProperty.call(rows[0], "show_on_website")
      && Object.prototype.hasOwnProperty.call(rows[0], "show_photo_on_website");
    return;
  }
  const client = shop().supabaseClient;
  if (!client) return;
  const { error } = await client.from("inventory").select("show_on_website,show_photo_on_website").limit(1);
  ui.probed = !error;
}

export function refreshWebsiteUi() {
  injectInventory();
  injectForm();
  renderFilterChips();
  paintBulkBar();
}

function wrap(name, after) {
  const orig = window[name];
  if (typeof orig !== "function" || orig.__websiteWrapped) return;
  const wrapped = function () {
    const result = orig.apply(this, arguments);
    if (result && typeof result.then === "function") {
      return result.then(async value => {
        await after();
        return value;
      });
    }
    const finished = after();
    if (finished && typeof finished.then === "function") {
      return finished.then(() => result);
    }
    return result;
  };
  wrapped.__websiteWrapped = true;
  window[name] = wrapped;
}

async function prepareSavePhoto() {
  if (!websiteFeaturesOn()) return "";
  const id = document.getElementById("edit-id") && document.getElementById("edit-id").value;
  if (ui.pendingFile && !id) return "Save the part first, then add a photo.";
  if (ui.pendingFile && id) {
    const problem = await uploadPendingPhoto(id);
    if (problem) return problem;
  }
  if (ui.pendingClearPhoto && ui.savedPhotoPath) {
    await removeStoredPhoto(ui.savedPhotoPath);
    ui.savedPhotoPath = "";
  }
  return "";
}

export function installWebsite() {
  window.isShownOnWebsite = isShownOnWebsite;
  window.matchesWebsiteFilter = matchesWebsiteFilter;
  window.missingWebsiteColumn = missingWebsiteColumn;
  window.websiteFeaturesOn = websiteFeaturesOn;
  window.activeWebsiteFilter = activeWebsiteFilter;
  window.applyWebsitePayload = applyWebsitePayload;
  window.paintWebsiteForm = paintWebsiteForm;
  window.refreshWebsiteUi = refreshWebsiteUi;
  window.decorateWebsiteRows = decorateRows;
  window.websiteRowLabels = websiteRowLabels;
  window.isPhotoShownOnWebsite = isPhotoShownOnWebsite;

  injectInventory();
  injectForm();

  const origSave = window.saveItem;
  if (typeof origSave === "function" && !origSave.__websiteWrapped) {
    const wrapped = async function () {
      const problem = await prepareSavePhoto();
      if (problem) {
        if (typeof window.showItemFormError === "function") window.showItemFormError(problem);
        else if (shop().showStatus) shop().showStatus(problem, "error");
        return;
      }
      return origSave.apply(this, arguments);
    };
    wrapped.__websiteWrapped = true;
    window.saveItem = wrapped;
  }

  wrap("renderTable", decorateRows);
  wrap("renderAll", refreshWebsiteUi);
  wrap("editItem", paintWebsiteForm);
  wrap("openAddPart", clearWebsiteForm);
  wrap("clearForm", clearWebsiteForm);
  wrap("loadInventory", async () => {
    await probeWebsiteColumns();
    refreshWebsiteUi();
  });

  refreshWebsiteUi();
}
