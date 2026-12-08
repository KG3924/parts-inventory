// Purchase order screen. Typed, printed, and thrown away. Nothing is saved.

import { centsToDollars, lineCents, oneOffDescriptionProblem, parseUnitPrice, wholeQtyProblem } from "./doc-defaults.js";

function shop() {
  const api = window.InmarShop;
  if (!api) throw new Error("Shop is not ready");
  return api;
}

export const PO_COMPANY_ADDRESS = "In-Mar Systems, Inc.\n3011 S. Ruby Ave.\nGonzales, LA 70737";
export const PO_INVOICE_TO_START = PO_COMPANY_ADDRESS;

export const PO_FIELDS = [
  { id: "po-number", key: "number", label: "PO number", kind: "text" },
  { id: "po-date", key: "date", label: "Date", kind: "text" },
  { id: "po-to", key: "to", label: "Recipient", kind: "area" },
  { id: "po-attn", key: "attn", label: "Attn", kind: "text" },
  { id: "po-ship", key: "ship", label: "Ship To", kind: "area" },
  { id: "po-project", key: "project", label: "Project", kind: "text" },
  { id: "po-invoice", key: "invoice", label: "Invoice To", kind: "area" },
  { id: "po-ref", key: "ref", label: "Customer PO #", kind: "text" },
  { id: "po-delivery", key: "delivery", label: "Delivery time", kind: "text" },
  { id: "po-thanks", key: "thanks", label: "Thank You name", kind: "text" },
  { id: "po-notes", key: "notes", label: "Notes", kind: "area" }
];

// Local calendar date. A UTC stamp rolls forward to tomorrow after about 7 PM Central.
export function localPoDate(now) {
  const d = now instanceof Date && !isNaN(now.getTime()) ? now : new Date();
  const month = String(d.getMonth() + 1).padStart(2, "0");
  const day = String(d.getDate()).padStart(2, "0");
  return month + "/" + day + "/" + d.getFullYear();
}

export function poStartValues(today) {
  return {
    number: "",
    date: today,
    to: "",
    attn: "",
    ship: PO_COMPANY_ADDRESS,
    project: "",
    invoice: PO_COMPANY_ADDRESS,
    ref: "",
    delivery: "",
    thanks: "",
    notes: ""
  };
}

function stockPart(line) {
  return String((line && line.part_number) || "").trim() !== "";
}

// Same cents rounding as shop().toCents (n + "e2").
function roundedUnitPrice(raw) {
  const n = Number(raw);
  if (!Number.isFinite(n)) return null;
  const cents = Math.round(Number(n + "e2"));
  if (!Number.isFinite(cents)) return null;
  return cents / 100;
}

export function poLineFromPart(item) {
  const src = item || {};
  const part = String(src.part_number || "");
  const stock = stockPart(src);
  let inventoryId = null;
  if (src.inventory_id != null && String(src.inventory_id) !== "") inventoryId = src.inventory_id;
  else if (stock && src.id != null && String(src.id) !== "") inventoryId = src.id;
  let unitPrice = null;
  if (src.unit_price != null && src.unit_price !== "") {
    unitPrice = roundedUnitPrice(src.unit_price);
  } else if (stock) {
    // Same source as a quote line: the shelf sell price, or 0 when the part has none.
    unitPrice = src.sell_price != null && src.sell_price !== "" ? roundedUnitPrice(src.sell_price) : 0;
    if (unitPrice == null) unitPrice = 0;
  }
  return {
    inventory_id: inventoryId,
    part_number: part,
    name: String(src.name || ""),
    qty: 1,
    unit_price: unitPrice,
    vendor_part_number: stock ? "" : String(src.vendor_part_number || "").trim()
  };
}

function copyPoLine(line, qty) {
  const kept = poLineFromPart(line);
  kept.qty = qty;
  return kept;
}

export function addPartToPoLines(lines, item) {
  const made = poLineFromPart(item);
  const list = Array.isArray(lines) ? lines : [];
  const madeStock = stockPart(made) && made.inventory_id;
  const idx = madeStock
    ? list.findIndex(line => line && stockPart(line) && line.inventory_id === made.inventory_id)
    : -1;
  if (idx >= 0) {
    return list.map((line, i) => copyPoLine(line, i === idx ? (Number(line.qty) || 0) + 1 : line.qty));
  }
  return list.map(line => copyPoLine(line, line.qty)).concat([made]);
}

export function vendorPartProblem(raw) {
  const s = String(raw == null ? "" : raw).trim();
  if (s.length > 60) return "Part # must be 60 characters or less.";
  return "";
}

export function poOneOffProblem(description, qty, price, vendorPart) {
  const desc = oneOffDescriptionProblem(description);
  if (desc) return desc;
  const qtyProblem = wholeQtyProblem(qty);
  if (qtyProblem) return qtyProblem;
  const parsed = parseUnitPrice(price);
  if (parsed.problem) return parsed.problem;
  const vendor = vendorPartProblem(vendorPart);
  if (vendor) return vendor;
  return "";
}

export function poOneOffLine(description, qty, price, vendorPart) {
  if (poOneOffProblem(description, qty, price, vendorPart)) return null;
  const parsed = parseUnitPrice(price);
  return {
    inventory_id: null,
    part_number: "",
    name: String(description).trim(),
    qty: Number(String(qty).trim()),
    unit_price: parsed.price,
    vendor_part_number: String(vendorPart == null ? "" : vendorPart).trim()
  };
}

export function addOneOffToPoLines(lines, description, qty, price, vendorPart) {
  const list = Array.isArray(lines) ? lines.slice() : [];
  const problem = poOneOffProblem(description, qty, price, vendorPart);
  if (problem) return { lines: list, problem };
  return { lines: list.concat([poOneOffLine(description, qty, price, vendorPart)]), problem: "" };
}

// Whole number, 1 or more. 0, blanks, and 2.5 are refused.
export function poQtyOrNull(raw) {
  const s = String(raw == null ? "" : raw).trim();
  if (!/^[0-9]+$/.test(s)) return null;
  const n = Number(s);
  if (!Number.isInteger(n) || n < 1) return null;
  return n;
}

export function poPrintProblem(_number, lines) {
  if (!lines || !lines.length) return "Add at least one part to the PO first.";
  return "";
}

function lineHasPrice(line) {
  return !!line && line.unit_price != null && line.unit_price !== "" && Number.isFinite(Number(line.unit_price));
}

export function poLinesProblem(lines) {
  for (const line of lines || []) {
    const oneOff = !line || (!line.inventory_id && !stockPart(line));
    if (oneOff && !lineHasPrice(line)) return "Type a price. Use 0 only if it is free.";
    if (line && line.unit_price != null && line.unit_price !== "") {
      const n = Number(line.unit_price);
      if (!Number.isFinite(n)) return "Type a price. Use 0 only if it is free.";
      if (n < 0) return "Price can't be negative.";
    }
  }
  return "";
}

export function poIsPristine(fields, lines, search, today) {
  if (String(fields && fields.number || "").trim()) return false;
  if (lines && lines.length) return false;
  if (String(search || "") !== "") return false;
  const start = poStartValues(today);
  return PO_FIELDS.every(f => String(fields && fields[f.key] != null ? fields[f.key] : "") === start[f.key]);
}

function poFieldControl(f) {
  if (f.key === "number") {
    return `<input type="text" id="${f.id}" autocomplete="off" readonly placeholder="Assigned when you print">
  <p class="hint" id="po-number-hint">The number is taken when you tap Print PO.</p>`;
  }
  if (f.kind === "area") return `<textarea id="${f.id}" rows="3" autocomplete="off"></textarea>`;
  return `<input type="text" id="${f.id}" autocomplete="off">`;
}

export function poPanelHtml() {
  const fields = PO_FIELDS.map(f => `<label for="${f.id}">${f.label}</label>\n  ${poFieldControl(f)}`).join("\n  ");
  return `<div class="card">
  <h2>PO</h2>
  ${fields}
  <label for="po-search">Add a part</label>
  <input type="search" id="po-search" autocomplete="off" placeholder="Type 2 or more letters of the name or part number">
  <div id="po-matches" aria-live="polite"></div>
  <div class="po-oneoff" id="po-oneoff">
    <label>Add a one-off line</label>
    <label for="po-oneoff-desc">Description</label>
    <input type="text" id="po-oneoff-desc" autocomplete="off" maxlength="200">
    <label for="po-oneoff-qty">Qty</label>
    <input type="text" id="po-oneoff-qty" inputmode="numeric" autocomplete="off" value="1">
    <label for="po-oneoff-price">Unit price ($)</label>
    <input type="text" id="po-oneoff-price" inputmode="decimal" autocomplete="off">
    <div class="btn-group">
      <button type="button" class="secondary tap" id="po-oneoff-add">Add one-off line</button>
    </div>
  </div>
  <div id="po-lines"></div>
  <div class="btn-group">
    <button type="button" class="tap" id="po-print">Print PO</button>
    <button type="button" class="secondary tap" id="po-clear">Clear PO</button>
  </div>
</div>`;
}

function poMatchButton(line, index, escape) {
  return `<button type="button" class="customer-pick-row" data-add="${index}"><span class="po-hit item-title">${escape(line.name)}</span><span class="po-hit-pn item-meta">${escape(line.part_number)}</span></button>`;
}

function poPrintStyle() {
  return `<style>
    body, .po-page, .po-page table, .po-page th, .po-page td { font-family: "Times New Roman", Times, serif; color: #000; }
    .po-page { font-size: 12pt; line-height: 1.25; }
    .po-top { display: flex; justify-content: space-between; align-items: flex-start; gap: 16px; }
    .po-letter { flex: 1 1 auto; min-width: 0; }
    .po-letter .logo { max-height: 0.78in; width: auto; }
    .po-id { flex: 0 0 auto; text-align: right; padding-top: 2px; }
    .po-kicker { font-size: 18pt; font-weight: 700; letter-spacing: 0.04em; line-height: 1.05; white-space: nowrap; }
    .po-pono { margin-top: 6px; font-size: 12pt; }
    table.po-meta { width: 100%; border-collapse: collapse; margin-top: 14px; }
    table.po-meta td, table.po-fields td, table.po-foot td { border: none; background: transparent; padding: 0; }
    table.po-fields { width: 100%; border-collapse: collapse; }
    table.po-meta td.po-side { width: 50%; vertical-align: top; }
    table.po-meta td.po-side-right { padding-left: 0.28in; }
    table.po-fields td.po-lab { font-weight: 700; text-align: right; vertical-align: top; white-space: nowrap; padding: 2px 10px 8px 0; width: 1%; }
    table.po-fields td.po-val { vertical-align: top; white-space: pre-wrap; padding: 0 0 8px 0; }
    .po-bar { height: 10px; background: #c8c8c8; margin: 8px 0 8px; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
    .po-please { font-style: italic; margin: 0 0 8px; }
    table.po-items { width: 100%; border-collapse: collapse; }
    table.po-items th, table.po-items td { border: 1px solid #000; background: #fff; padding: 4px 6px; vertical-align: top; font-weight: 400; }
    table.po-items th { font-weight: 700; text-align: center; white-space: nowrap; }
    td.po-num, td.po-qty { text-align: center; }
    tr.po-gap td { height: 0.9in; }
    td.po-notes { white-space: pre-wrap; }
    table.po-foot { width: 100%; border-collapse: collapse; margin-top: 10px; }
    table.po-foot td.po-del { vertical-align: top; padding-top: 10px; white-space: pre-wrap; }
    table.po-foot td.po-ty { vertical-align: top; text-align: right; width: 42%; padding-top: 10px; white-space: pre-wrap; }
    .po-sign { font-weight: 700; font-style: italic; }
  </style>`;
}

function formatPoMoney(dollars) {
  const n = Number(dollars);
  if (!Number.isFinite(n)) return "";
  const sign = n < 0 ? "-" : "";
  const cents = Math.round(Math.abs(n) * 100);
  const whole = Math.floor(cents / 100);
  const frac = String(cents % 100).padStart(2, "0");
  return sign + "$" + whole.toLocaleString("en-US") + "." + frac;
}

function poPartCell(line) {
  if (stockPart(line)) return line.part_number;
  return (line && line.vendor_part_number) || "";
}

export function poPrintHtml(fields, lines, letterhead, escape) {
  const src = fields || {};
  const e = v => escape(v == null ? "" : String(v).replace(/\r\n/g, "\n"));
  const list = lines || [];
  const priced = list.some(lineHasPrice);
  const rows = list.map((line, i) => {
    const base = `<tr>
      <td class="po-num">${i + 1}</td>
      <td class="po-qty">${e(line.qty)}</td>
      <td>${e(poPartCell(line))}</td>
      <td>${e(line.name)}</td>`;
    if (!priced) return base + "\n    </tr>";
    if (!lineHasPrice(line)) return base + "\n      <td></td>\n      <td></td>\n    </tr>";
    const total = centsToDollars(lineCents(line.qty, line.unit_price));
    return base + `\n      <td style="text-align:right;">${e(formatPoMoney(line.unit_price))}</td>\n      <td style="text-align:right;">${e(formatPoMoney(total))}</td>\n    </tr>`;
  }).join("");
  let totalCents = 0;
  for (const line of list) {
    if (lineHasPrice(line)) totalCents += lineCents(line.qty, line.unit_price);
  }
  const priceHead = priced ? "<th>UNIT PRICE</th><th>TOTAL</th>" : "";
  const priceCols = priced ? '<col style="width:0.95in"><col style="width:0.95in">' : "";
  const gapCells = priced ? "<td></td><td></td><td></td><td></td><td></td><td></td>" : "<td></td><td></td><td></td><td></td>";
  const totalRow = priced
    ? `<tr>
          <td></td>
          <td></td>
          <td></td>
          <td style="text-align:right;"><strong>PO TOTAL</strong></td>
          <td></td>
          <td style="text-align:right;"><strong>${e(formatPoMoney(centsToDollars(totalCents)))}</strong></td>
        </tr>
        `
    : "";
  const notesTail = priced ? "\n          <td></td>\n          <td></td>" : "";
  const field = (label, value) => `<tr><td class="po-lab">${label}</td><td class="po-val">${value}</td></tr>`;
  return `${poPrintStyle()}
  <div class="po-page">
    <div class="po-top">
      <div class="po-letter">${letterhead || ""}</div>
      <div class="po-id">
        <div class="po-kicker">PURCHASE ORDER</div>
        <div class="po-pono">Purchase Order No: <strong>${e(src.number)}</strong></div>
      </div>
    </div>
    <table class="po-meta">
      <tr>
        <td class="po-side">
          <table class="po-fields">
            ${field("Date:", e(src.date))}
            ${field("Recipient:", e(src.to))}
            ${field("Attn:", e(src.attn))}
            ${field("Project:", e(src.project))}
            ${field("Customer PO #:", e(src.ref))}
          </table>
        </td>
        <td class="po-side po-side-right">
          <table class="po-fields">
            ${field("Ship To:", e(src.ship))}
            ${field("Invoice To:", e(src.invoice))}
          </table>
        </td>
      </tr>
    </table>
    <div class="po-bar"></div>
    <p class="po-please">Please process the following order for In-Mar Systems:</p>
    <table class="po-items">
      <colgroup><col style="width:0.55in"><col style="width:0.7in"><col style="width:1.65in"><col>${priceCols}</colgroup>
      <thead>
        <tr><th>ITEM</th><th>QTY.</th><th>PART NO.</th><th>DESCRIPTION</th>${priceHead}</tr>
      </thead>
      <tbody>
        ${rows}
        ${totalRow}<tr class="po-gap">${gapCells}</tr>
        <tr>
          <td></td>
          <td></td>
          <td><strong>Notes:</strong></td>
          <td class="po-notes">${e(src.notes)}</td>${notesTail}
        </tr>
      </tbody>
    </table>
    <table class="po-foot">
      <tr>
        <td class="po-del"><strong>Delivery Time:</strong> ${e(src.delivery)}</td>
        <td class="po-ty">Thank You,<br><span class="po-sign">${e(src.thanks)}</span></td>
      </tr>
    </table>
  </div>`;
}

function keptPoLine(line, qty) {
  return {
    inventory_id: line && line.inventory_id ? line.inventory_id : null,
    part_number: String((line && line.part_number) || ""),
    name: String((line && line.name) || ""),
    qty,
    unit_price: line && line.unit_price != null && line.unit_price !== "" ? line.unit_price : null,
    vendor_part_number: stockPart(line) ? "" : String((line && line.vendor_part_number) || "")
  };
}

function poNumberSqlMissing(error) {
  if (!error) return false;
  const code = String(error.code || "");
  const raw = [error.message, error.details, error.hint, code].filter(Boolean).join(" ");
  if (code === "PGRST202" || code === "42883") return true;
  return /could not find the function|schema cache|does not exist/i.test(raw);
}

function isOneOffLine(line) {
  return !!line && !line.inventory_id && !stockPart(line);
}

export function installPo() {
  const panel = document.getElementById("po");
  if (!panel) return;
  panel.innerHTML = poPanelHtml();
  const $ = id => document.getElementById(id);
  const esc = s => shop().escapeHtml(s == null ? "" : String(s));
  let lines = [];
  let picked = [];
  let startDate = "";
  let poPrintBusy = false;

  function readFields() {
    const out = {};
    for (const f of PO_FIELDS) out[f.key] = $(f.id).value;
    return out;
  }
  function renderLines() {
    $("po-lines").innerHTML = lines.map((line, i) => {
      const vendor = isOneOffLine(line)
        ? `<label class="po-vendor-lab">Part #<input type="text" class="po-vendor" maxlength="60" autocomplete="off" aria-label="Part #" data-vendor="${i}" value="${esc(line.vendor_part_number || "")}"></label>`
        : `<div class="po-hit-pn item-meta">${esc(line.part_number)}</div>`;
      const priceValue = line.unit_price == null || line.unit_price === "" || !Number.isFinite(Number(line.unit_price))
        ? ""
        : Number(line.unit_price).toFixed(2);
      return `<div class="po-line">
      <div class="po-line-main"><div class="item-title">${esc(line.name)}</div>${vendor}</div>
      <div class="po-line-actions">
      <input type="text" inputmode="numeric" autocomplete="off" aria-label="Qty" data-qty="${i}" value="${esc(line.qty)}">
      <input type="text" inputmode="decimal" class="po-price" autocomplete="off" aria-label="Unit price" data-price="${i}" value="${esc(priceValue)}">
      <button type="button" class="secondary tap" data-remove="${i}" aria-label="Remove">×</button>
      </div>
    </div>`;
    }).join("");
  }
  function renderMatches() {
    const box = $("po-matches");
    const raw = $("po-search").value;
    if (raw.trim().length < 2) {
      picked = [];
      box.innerHTML = "";
      return;
    }
    const found = shop().searchInventoryMatches(raw).slice(0, 8).map(poLineFromPart);
    picked = found;
    if (!found.length) {
      box.innerHTML = '<p class="hint">No matching part.</p>';
      return;
    }
    box.innerHTML = '<div class="customer-pick">' + found.map((line, i) => poMatchButton(line, i, esc)).join("") + "</div>";
  }
  function applyStart() {
    startDate = localPoDate();
    const start = poStartValues(startDate);
    for (const f of PO_FIELDS) $(f.id).value = start[f.key];
    $("po-number").readOnly = true;
    $("po-search").value = "";
    $("po-oneoff-desc").value = "";
    $("po-oneoff-qty").value = "1";
    $("po-oneoff-price").value = "";
    lines = [];
    picked = [];
    renderMatches();
    renderLines();
  }
  async function takePoNumber() {
    const client = shop().supabaseClient;
    if (!client || typeof client.rpc !== "function") {
      shop().showStatus("PO numbers need the PO SQL step. Nothing was printed.", "error");
      return "";
    }
    const { data, error } = await client.rpc("shop_take_po_number");
    if (error || data == null || String(data).trim() === "") {
      if (!error || poNumberSqlMissing(error)) {
        shop().showStatus("PO numbers need the PO SQL step. Nothing was printed.", "error");
      } else {
        shop().showStatus("Couldn't assign a PO number — try again", "error");
      }
      return "";
    }
    return String(data).trim();
  }

  $("po-search").addEventListener("input", renderMatches);
  $("po-matches").addEventListener("click", e => {
    const btn = e.target.closest("[data-add]");
    if (!btn) return;
    const line = picked[Number(btn.getAttribute("data-add"))];
    if (!line) return;
    lines = addPartToPoLines(lines, line);
    renderLines();
  });
  $("po-oneoff-add").addEventListener("click", () => {
    const result = addOneOffToPoLines(
      lines,
      $("po-oneoff-desc").value,
      $("po-oneoff-qty").value,
      $("po-oneoff-price").value,
      ""
    );
    if (result.problem) {
      shop().showStatus(result.problem, "error");
      return;
    }
    lines = result.lines;
    $("po-oneoff-desc").value = "";
    $("po-oneoff-qty").value = "1";
    $("po-oneoff-price").value = "";
    renderLines();
  });
  $("po-lines").addEventListener("change", e => {
    const vendorInput = e.target.closest("[data-vendor]");
    if (vendorInput) {
      const i = Number(vendorInput.getAttribute("data-vendor"));
      const line = lines[i];
      if (!line || !isOneOffLine(line)) return;
      const problem = vendorPartProblem(vendorInput.value);
      if (problem) {
        shop().showStatus(problem, "error");
        vendorInput.value = line.vendor_part_number || "";
        return;
      }
      const next = keptPoLine(line, line.qty);
      next.vendor_part_number = vendorInput.value.trim();
      lines[i] = next;
      vendorInput.value = next.vendor_part_number;
      return;
    }
    const priceInput = e.target.closest("[data-price]");
    if (priceInput) {
      const i = Number(priceInput.getAttribute("data-price"));
      const line = lines[i];
      if (!line) return;
      const parsed = parseUnitPrice(priceInput.value);
      if (parsed.problem) {
        shop().showStatus(parsed.problem, "error");
        priceInput.value = line.unit_price == null || line.unit_price === "" ? "" : Number(line.unit_price).toFixed(2);
        return;
      }
      const next = keptPoLine(line, line.qty);
      next.unit_price = parsed.price;
      lines[i] = next;
      priceInput.value = parsed.price.toFixed(2);
      return;
    }
    const input = e.target.closest("[data-qty]");
    if (!input) return;
    const i = Number(input.getAttribute("data-qty"));
    const line = lines[i];
    if (!line) return;
    const n = poQtyOrNull(input.value);
    if (n == null) {
      shop().showStatus("Qty must be a whole number, 1 or more.", "error");
      input.value = String(line.qty);
      return;
    }
    lines[i] = keptPoLine(line, n);
    input.value = String(n);
  });
  $("po-lines").addEventListener("click", e => {
    const btn = e.target.closest("[data-remove]");
    if (!btn) return;
    lines.splice(Number(btn.getAttribute("data-remove")), 1);
    renderLines();
  });
  $("po-print").addEventListener("click", async () => {
    if (poPrintBusy) return;
    const fields = readFields();
    const problem = poPrintProblem(fields.number, lines) || poLinesProblem(lines);
    if (problem) {
      shop().showStatus(problem, "error");
      return;
    }
    poPrintBusy = true;
    try {
      let number = String(fields.number || "").trim();
      if (!number) {
        if (!shop().requireUser("printing POs")) return;
        number = await takePoNumber();
        if (!number) return;
        $("po-number").value = number;
      }
      const printed = readFields();
      printed.number = number;
      const html = poPrintHtml(printed, lines, window.companyBlock("S"), s => shop().escapeHtml(s));
      const banner = document.getElementById("status");
      if (banner) {
        banner.textContent = "";
        banner.className = "status";
      }
      window.printDocWindow("In-Mar PO " + number, html);
    } finally {
      poPrintBusy = false;
    }
  });
  $("po-clear").addEventListener("click", () => {
    const fields = readFields();
    const number = String(fields.number || "").trim();
    if (number) {
      if (!confirm("Clear this PO? It already has number " + number + ". That number won't be reused, and nothing else is saved.")) return;
    } else if (!poIsPristine(fields, lines, $("po-search").value, startDate)) {
      if (!confirm("Clear this PO? Nothing is saved, so it can't be brought back.")) return;
    }
    applyStart();
  });
  applyStart();
}
