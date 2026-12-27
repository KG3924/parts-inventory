// Purchase order screen. A PO is saved before it prints. Saving does not change stock.

import { centsToDollars, lineCents, oneOffDescriptionProblem, parseUnitPrice, wholeQtyProblem } from "./doc-defaults.js";
import { shopToday } from "./quote.js";
import { suggestIsClosed } from "./search-clear.js";

function shop() {
  const api = window.InmarShop;
  if (!api) throw new Error("Shop is not ready");
  return api;
}

export const PO_COMPANY_ADDRESS = "In-Mar Systems, Inc.\n3011 S. Ruby Ave.\nGonzales, LA 70737";
export const PO_SOLUTIONS_ADDRESS = "In-Mar Solutions\n3011 S. Ruby Ave.\nGonzales, LA 70737";
export const PO_INVOICE_TO_START = PO_COMPANY_ADDRESS;

export function poCompanyName(code) {
  if (code === "L") return "In-Mar Solutions";
  if (code === "S") return "In-Mar Systems";
  return "";
}

export function poAddressForCompany(company) {
  return company === "L" ? PO_SOLUTIONS_ADDRESS : PO_COMPANY_ADDRESS;
}

// Replace Ship To or Invoice To only when the box still holds the company we are leaving.
export function poApplyCompany(fields, currentCompany, nextCompany) {
  const src = fields || {};
  const leaving = currentCompany === "L" || currentCompany === "S"
    ? poAddressForCompany(currentCompany)
    : PO_COMPANY_ADDRESS;
  const arriving = poAddressForCompany(nextCompany);
  return {
    ship: src.ship === leaving ? arriving : src.ship,
    invoice: src.invoice === leaving ? arriving : src.invoice
  };
}

// A tap on a row links that id. Typed text and Enter link nothing.
export function poLinkFromPicker(input) {
  if (!input || input.type !== "tap") return null;
  const id = String(input.id || "").trim();
  return id || null;
}

const INVOICE_PICK_SELECT = "id,number,status,customer_name,quote_id,invoice_date";
const QUOTE_PICK_SELECT = "id,number,status,customer_name,quote_date";

function linkedDoc(link) {
  return link && link.id ? link : null;
}

export function linkPickerPlan(kind, quoteLink, invoiceLink) {
  const quote = linkedDoc(quoteLink);
  const invoice = linkedDoc(invoiceLink);
  if (kind === "invoice") {
    if (quote) {
      const number = quote.number || "Q-…";
      return {
        kind: "invoice",
        emptyMessage: "No approved invoice for " + number + " yet.",
        sections: [
          { table: "invoices", select: INVOICE_PICK_SELECT, status: "approved", numberNotNull: true, quoteId: quote.id, order: "invoice_date", limit: 50, heading: "", tag: "" },
          { table: "invoices", select: INVOICE_PICK_SELECT, status: "approved", numberNotNull: true, quoteId: null, order: "invoice_date", limit: 50, heading: "Invoices with no quote", tag: "no quote" }
        ]
      };
    }
    return {
      kind: "invoice",
      emptyMessage: "No matches.",
      sections: [
        { table: "invoices", select: INVOICE_PICK_SELECT, status: "approved", numberNotNull: true, order: "invoice_date", limit: 50, heading: "", tag: "" }
      ]
    };
  }
  if (invoice && invoice.quote_id) {
    if (invoice.quote_status === "void") {
      const invNum = invoice.number || "I-…";
      const qNum = invoice.quote_number || "Q-…";
      return {
        kind: "quote",
        blocked: true,
        emptyMessage: invNum + " belongs to " + qNum + " , which is cancelled. Unlink the invoice to pick a different quote.",
        sections: []
      };
    }
    return {
      kind: "quote",
      emptyMessage: "No matches.",
      sections: [
        { table: "quotes", select: QUOTE_PICK_SELECT, id: invoice.quote_id, limit: 1, heading: "", tag: "" }
      ]
    };
  }
  return {
    kind: "quote",
    emptyMessage: "No matches.",
    sections: [
      { table: "quotes", select: QUOTE_PICK_SELECT, statuses: ["draft", "sent", "accepted"], order: "quote_date", limit: 50, heading: "", tag: "" }
    ]
  };
}

export async function loadLinkPicker(client, plan) {
  const sections = [];
  for (const spec of (plan && plan.sections) || []) {
    let query = client.from(spec.table).select(spec.select);
    if (spec.statuses) query = query.in("status", spec.statuses);
    if (spec.status) query = query.eq("status", spec.status);
    if (spec.numberNotNull) query = query.not("number", "is", null);
    if (Object.prototype.hasOwnProperty.call(spec, "quoteId")) {
      query = spec.quoteId ? query.eq("quote_id", spec.quoteId) : query.is("quote_id", null);
    }
    if (spec.id) query = query.eq("id", spec.id);
    if (spec.order) query = query.order(spec.order, { ascending: false });
    const { data, error } = await query.limit(spec.limit || 50);
    if (error) return { error, sections };
    sections.push({ heading: spec.heading || "", tag: spec.tag || "", rows: data || [] });
  }
  return { sections };
}

export function linkPickerHtml(sections, escape) {
  const esc = typeof escape === "function" ? escape : (s => String(s == null ? "" : s));
  const blocks = [];
  (sections || []).forEach((section, sectionIndex) => {
    const rows = section.rows || [];
    if (!rows.length) return;
    if (section.heading) blocks.push(`<div class="customer-pick-head">${esc(section.heading)}</div>`);
    blocks.push(rows.map((row, i) => {
      const label = esc(row.number || "—") + " " + esc(row.statusLabel || "");
      const who = row.customer_name ? `<span class="item-meta">${esc(row.customer_name)}</span>` : "";
      const tag = section.tag ? `<span class="badge">${esc(section.tag)}</span>` : "";
      return `<button type="button" class="customer-pick-row" data-section="${sectionIndex}" data-pick="${i}"><span class="item-title">${label}</span>${tag}${who}</button>`;
    }).join(""));
  });
  if (!blocks.length) return "";
  return `<div class="customer-pick">${blocks.join("")}</div>`;
}

export function poLineCardHtml(line, index, escape, amountText, locked) {
  const esc = typeof escape === "function" ? escape : (s => String(s == null ? "" : s));
  const off = locked ? " disabled" : "";
  const oneOff = !line || (!line.inventory_id && !String(line.part_number || "").trim());
  const vendor = oneOff
    ? `<label class="po-vendor-lab">Part #<input type="text" class="po-vendor" maxlength="60" autocomplete="off" aria-label="Part #" data-vendor="${index}" value="${esc(line && line.vendor_part_number || "")}"${off}></label>`
    : `<div class="po-pn item-meta">${esc(line.part_number || "")}</div>
      <label class="po-vendor-lab">Vendor part #<input type="text" class="po-vendor" maxlength="60" autocomplete="off" aria-label="Vendor part #" data-vendor="${index}" value="${esc(line && line.vendor_part_number || "")}"${off}></label>
      ${poStockPriceHint(line, esc)}`;
  const priceValue = !line || line.unit_price == null || line.unit_price === "" || !Number.isFinite(Number(line.unit_price))
    ? ""
    : Number(line.unit_price).toFixed(2);
  return `<div class="po-line">
      <div class="po-line-head"><button type="button" class="secondary tap po-remove" data-remove="${index}" aria-label="Remove"${off}>Remove</button></div>
      <div class="po-line-main"><div class="item-title">${esc(line && line.name || "")}</div>${vendor}</div>
      <div class="po-line-actions">
      <input type="text" inputmode="numeric" autocomplete="off" aria-label="Qty" data-qty="${index}" value="${esc(line ? line.qty : "")}"${off}>
      <span class="po-op">×</span>
      <input type="text" inputmode="decimal" class="po-price" autocomplete="off" aria-label="Unit price" data-price="${index}" value="${esc(priceValue)}"${off}>
      <span class="po-op">=</span>
      <span class="po-amount" data-amount="${index}">${esc(amountText)}</span>
      </div>
    </div>`;
}

export const PO_FIELDS = [
  { id: "po-number", key: "number", label: "PO number", kind: "text" },
  { id: "po-date", key: "date", label: "Date", kind: "date" },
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
    const buy = roundedUnitPrice(src.buy_price);
    unitPrice = buy != null && buy > 0 ? buy : null;
  }
  return {
    inventory_id: inventoryId,
    part_number: part,
    name: String(src.name || ""),
    qty: 1,
    unit_price: unitPrice,
    vendor_part_number: String(src.vendor_part_number || "").trim(),
    buy_price: src.buy_price == null || src.buy_price === "" ? null : roundedUnitPrice(src.buy_price),
    sell_price: src.sell_price == null || src.sell_price === "" ? null : roundedUnitPrice(src.sell_price)
  };
}

function poMoneyHint(value) {
  const n = roundedUnitPrice(value);
  if (n == null) return "—";
  return "$" + n.toFixed(2);
}

function poStockPriceHint(line, esc) {
  if (!line || (!line.inventory_id && !stockPart(line))) return "";
  if (line.buy_price == null && line.sell_price == null) return "";
  return `<p class="hint po-price-hint">Buy ${esc(poMoneyHint(line.buy_price))} · Sell ${esc(poMoneyHint(line.sell_price))}. This line starts at the buy price.</p>`;
}

export function copyPoLine(line, qty) {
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
    return `<input type="text" id="${f.id}" autocomplete="off" readonly placeholder="Number at first Save">`;
  }
  if (f.kind === "area") return `<textarea id="${f.id}" rows="3" autocomplete="off"></textarea>`;
  if (f.kind === "date") return `<input type="date" id="${f.id}" autocomplete="off">`;
  return `<input type="text" id="${f.id}" autocomplete="off">`;
}

export function poPanelHtml() {
  const fields = PO_FIELDS.map(f => `<label for="${f.id}">${f.label}</label>\n  ${poFieldControl(f)}`).join("\n  ");
  return `<div class="card">
  <h2>PO</h2>
  <label>Company</label>
  <div id="po-company-pick">
    <div class="btn-group">
      <button type="button" class="secondary" id="po-company-l">In-Mar Solutions</button>
      <button type="button" class="secondary" id="po-company-s">In-Mar Systems</button>
    </div>
  </div>
  <p id="po-company-locked" class="hint" hidden></p>
  ${fields}
  <label for="po-search">Add a part</label>
  <input type="search" id="po-search" name="po-part-lookup" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" enterkeyhint="search" placeholder="Type 2 or more letters of the name or part number">
  <div id="po-matches" aria-live="polite"></div>
  <label class="inactive-show" hidden><input type="checkbox" id="po-show-inactive"> Show inactive</label>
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
  <div id="po-links"></div>
  <div id="po-picker" hidden>
    <form id="po-picker-form">
      <label for="po-picker-q" id="po-picker-label">Link</label>
      <input type="search" id="po-picker-q" name="po-link-lookup" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" enterkeyhint="search" placeholder="Filter the list">
    </form>
    <div id="po-picker-list"></div>
  </div>
  <div class="btn-group">
    <button type="button" class="secondary tap" id="po-link-quote">Link quote</button>
    <button type="button" class="secondary tap" id="po-link-invoice">Link invoice</button>
  </div>
  <div class="btn-group">
    <button type="button" class="tap" id="po-save">Save PO</button>
    <button type="button" class="tap" id="po-print">Print PO</button>
    <button type="button" class="secondary tap" id="po-clear">Clear PO</button>
  </div>
</div>`;
}

function poMatchButton(line, index, escape) {
  const stock = (shop().inventory || []).find(item => item && item.id === line.inventory_id);
  const off = stock && stock.is_active === false ? ' <span class="badge inactive">Inactive</span>' : "";
  return `<button type="button" class="customer-pick-row" data-add="${index}"><span class="po-hit item-title">${escape(line.name)}${off}</span><span class="po-hit-pn item-meta">${escape(line.part_number)}</span></button>`;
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
  if (stockPart(line)) {
    const part = line.part_number || "";
    const vendor = String((line && line.vendor_part_number) || "").trim();
    return vendor ? part + " · Vendor part #: " + vendor : part;
  }
  return (line && line.vendor_part_number) || "";
}

export function poPrintDate(value) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(value || "").trim());
  if (!m) return value == null ? "" : String(value);
  return m[2] + "/" + m[3] + "/" + m[1];
}

export function poSaveProblem(lines) {
  const list = Array.isArray(lines) ? lines : [];
  if (!list.length) return "Add at least one line before saving";
  for (let i = 0; i < list.length; i++) {
    const line = list[i] || {};
    if (line.unit_price == null || line.unit_price === "") return "Line " + (i + 1) + ": add a price.";
  }
  return "";
}

export function poSaveLines(lines) {
  return (lines || []).map(line => {
    const oneOff = !line || (!line.inventory_id && !String(line.part_number || "").trim());
    const vendor = String((line && line.vendor_part_number) || "").trim();
    return {
      inventory_id: line && line.inventory_id ? line.inventory_id : null,
      part_number: oneOff ? null : (String((line && line.part_number) || "").trim() || null),
      name: String((line && line.name) || "").trim(),
      qty: line ? line.qty : null,
      unit_price: line && line.unit_price != null && line.unit_price !== "" ? line.unit_price : null,
      vendor_part_number: vendor || null
    };
  });
}

export function poSaveBody(fields, links) {
  const src = fields || {};
  const link = links || {};
  return {
    po_date: src.date || "",
    recipient: src.to || "",
    attn: src.attn || "",
    ship_to: src.ship || "",
    project: src.project || "",
    invoice_to: src.invoice || "",
    customer_po: src.ref || "",
    delivery_time: src.delivery || "",
    thanks_name: src.thanks || "",
    notes: src.notes || "",
    quote_id: link.quoteId || null,
    invoice_id: link.invoiceId || null
  };
}

export function poPrintHtml(fields, lines, letterhead, escape, companyLabel) {
  const src = fields || {};
  const e = v => escape(v == null ? "" : String(v).replace(/\r\n/g, "\n"));
  const list = lines || [];
  const rows = list.map((line, i) => {
    const pricedCell = lineHasPrice(line);
    const total = pricedCell ? centsToDollars(lineCents(line.qty, line.unit_price)) : null;
    return `<tr>
      <td class="po-num">${i + 1}</td>
      <td class="po-qty">${e(line.qty)}</td>
      <td>${e(poPartCell(line))}</td>
      <td>${e(line.name)}</td>
      <td style="text-align:right;">${pricedCell ? e(formatPoMoney(line.unit_price)) : ""}</td>
      <td style="text-align:right;">${pricedCell ? e(formatPoMoney(total)) : ""}</td>
    </tr>`;
  }).join("");
  let totalCents = 0;
  for (const line of list) {
    if (lineHasPrice(line)) totalCents += lineCents(line.qty, line.unit_price);
  }
  const priceCols = '<col style="width:0.95in"><col style="width:0.95in">';
  const totalRow = `<tr>
          <td></td>
          <td></td>
          <td></td>
          <td style="text-align:right;"><strong>PO TOTAL</strong></td>
          <td></td>
          <td style="text-align:right;"><strong>${e(formatPoMoney(centsToDollars(totalCents)))}</strong></td>
        </tr>
        `;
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
            ${field("Date:", e(poPrintDate(src.date)))}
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
    <p class="po-please">Please process the following order for ${e(companyLabel || "")}:</p>
    <table class="po-items">
      <colgroup><col style="width:0.55in"><col style="width:0.7in"><col style="width:1.65in"><col>${priceCols}</colgroup>
      <thead>
        <tr><th>ITEM</th><th>QTY.</th><th>PART NO.</th><th>DESCRIPTION</th><th>UNIT PRICE</th><th>TOTAL</th></tr>
      </thead>
      <tbody>
        ${rows}
        ${totalRow}<tr class="po-gap"><td></td><td></td><td></td><td></td><td></td><td></td></tr>
        <tr>
          <td></td>
          <td></td>
          <td><strong>Notes:</strong></td>
          <td class="po-notes">${e(src.notes)}</td>
          <td></td>
          <td></td>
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
    vendor_part_number: String((line && line.vendor_part_number) || ""),
    buy_price: line && line.buy_price != null ? line.buy_price : null,
    sell_price: line && line.sell_price != null ? line.sell_price : null
  };
}

function poRpcMissing(error) {
  if (!error) return false;
  const code = String(error.code || "");
  const raw = [error.message, error.details, error.hint, code].filter(Boolean).join(" ");
  if (code === "PGRST202" || code === "42883") return true;
  return /could not find the function|schema cache|does not exist/i.test(raw);
}

function isOneOffLine(line) {
  return !!line && !line.inventory_id && !stockPart(line);
}

function linkStatusLabel(kind, status) {
  if (kind === "invoice" && status === "void") return "Void";
  if (status === "void") return "Cancelled";
  if (status === "draft" || status === "open") return "Open";
  if (status === "closed") return "Closed";
  if (status === "approved") return "Approved";
  if (status === "sent") return "Sent";
  if (status === "accepted") return "Accepted";
  return status || "";
}

function newPoId() {
  if (typeof crypto !== "undefined" && crypto.randomUUID) return crypto.randomUUID();
  return "";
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
  let poId = "";
  let poCompany = "";
  let companyLocked = false;
  let poStatus = "";
  let quoteLink = null;
  let invoiceLink = null;
  let poSaveBusy = false;
  let pickerKind = "";
  let pickerSections = [];
  let pickerEmptyMessage = "No matches.";

  function closed() {
    return poStatus === "closed";
  }
  function readFields() {
    const out = {};
    for (const f of PO_FIELDS) out[f.key] = $(f.id).value;
    return out;
  }
  function writeFields(fields) {
    for (const f of PO_FIELDS) {
      if ($(f.id)) $(f.id).value = fields[f.key] == null ? "" : fields[f.key];
    }
  }
  function renderCompany() {
    const lBtn = $("po-company-l");
    const sBtn = $("po-company-s");
    const pick = $("po-company-pick");
    const locked = $("po-company-locked");
    if (lBtn) lBtn.classList.toggle("company-picked", !companyLocked && poCompany === "L");
    if (sBtn) sBtn.classList.toggle("company-picked", !companyLocked && poCompany === "S");
    if (pick) pick.hidden = !!companyLocked;
    if (locked) {
      locked.hidden = !companyLocked;
      locked.textContent = companyLocked ? poCompanyName(poCompany) : "";
    }
  }
  function renderLinks() {
    const box = $("po-links");
    if (!box) return;
    const one = (kind, link) => {
      if (!link || !link.id) return "";
      const label = esc(link.number || "—") + " " + esc(linkStatusLabel(kind, link.status));
      return `<div class="btn-group"><button type="button" class="secondary tap" data-open-link="${kind}" data-link-id="${esc(link.id)}">${label}</button><button type="button" class="secondary tap" data-unlink="${kind}" aria-label="Unlink">×</button></div>`;
    };
    box.innerHTML = one("quote", quoteLink) + one("invoice", invoiceLink);
  }
  function amountFor(qty, price) {
    const n = poQtyOrNull(qty);
    const parsed = parseUnitPrice(price);
    if (n == null || !parsed || parsed.problem || parsed.price == null) return "—";
    return shop().money(centsToDollars(lineCents(n, parsed.price)));
  }
  function renderLines() {
    $("po-lines").innerHTML = lines.map((line, i) => {
      const amount = lineHasPrice(line)
        ? shop().money(centsToDollars(lineCents(line.qty, line.unit_price)))
        : "—";
      return poLineCardHtml(line, i, esc, amount, closed());
    }).join("");
  }
  function renderMatches() {
    const box = $("po-matches");
    const search = $("po-search");
    if (suggestIsClosed(search)) {
      picked = [];
      box.innerHTML = "";
      return;
    }
    const raw = search.value;
    if (closed() || raw.trim().length < 2) {
      picked = [];
      box.innerHTML = "";
      return;
    }
    const found = shop().searchInventoryMatches(raw, { includeInactive: !!(window.showInactiveOn && window.showInactiveOn("po")) }).slice(0, 8).map(poLineFromPart);
    picked = found;
    if (!found.length) {
      box.innerHTML = '<p class="hint">No matching part.</p>';
      return;
    }
    box.innerHTML = '<div class="customer-pick">' + found.map((line, i) => poMatchButton(line, i, esc)).join("") + "</div>";
  }
  function applyLocks() {
    const off = closed();
    ["po-search", "po-oneoff-desc", "po-oneoff-qty", "po-oneoff-price", "po-oneoff-add", "po-link-quote", "po-link-invoice", "po-save", "po-to", "po-attn", "po-ship", "po-project", "po-invoice", "po-ref", "po-delivery", "po-thanks", "po-notes", "po-date"].forEach(id => {
      const el = $(id);
      if (el) el.disabled = off;
    });
    renderCompany();
    renderLinks();
  }
  function hidePicker() {
    pickerKind = "";
    pickerSections = [];
    pickerEmptyMessage = "No matches.";
    const box = $("po-picker");
    if (box) box.hidden = true;
    if ($("po-picker-q")) $("po-picker-q").value = "";
    if ($("po-picker-list")) $("po-picker-list").innerHTML = "";
  }
  function applyStart() {
    startDate = shopToday();
    poId = newPoId();
    poCompany = "";
    companyLocked = false;
    poStatus = "";
    quoteLink = null;
    invoiceLink = null;
    const start = poStartValues(startDate);
    writeFields(start);
    $("po-number").readOnly = true;
    $("po-search").value = "";
    $("po-oneoff-desc").value = "";
    $("po-oneoff-qty").value = "1";
    $("po-oneoff-price").value = "";
    lines = [];
    picked = [];
    hidePicker();
    renderMatches();
    renderLines();
    applyLocks();
  }
  function pickCompany(code) {
    if (companyLocked) return;
    if (code !== "L" && code !== "S") return;
    const next = poApplyCompany(readFields(), poCompany, code);
    poCompany = code;
    $("po-ship").value = next.ship;
    $("po-invoice").value = next.invoice;
    renderCompany();
  }
  function pickerEmpty(message) {
    const list = $("po-picker-list");
    list.textContent = "";
    const p = document.createElement("p");
    p.className = "hint";
    p.textContent = message || "No matches.";
    list.appendChild(p);
  }
  function filteredSections() {
    const q = String($("po-picker-q").value || "").trim().toLowerCase();
    return pickerSections.map(section => {
      const rows = (section.rows || []).filter(row => {
        if (!q) return true;
        const number = String(row.number || "").toLowerCase();
        const who = String(row.customer_name || "").toLowerCase();
        return number.includes(q) || who.includes(q);
      }).map(row => ({ ...row, statusLabel: linkStatusLabel(pickerKind, row.status) }));
      return { heading: section.heading, tag: section.tag, rows };
    });
  }
  function renderPicker() {
    const list = $("po-picker-list");
    const sections = filteredSections();
    const any = sections.some(section => section.rows.length);
    const typed = String($("po-picker-q").value || "").trim();
    if (!any) {
      const loaded = pickerSections.some(section => (section.rows || []).length);
      pickerEmpty(loaded || typed ? "No matches." : (pickerEmptyMessage || "No matches."));
      return;
    }
    list.innerHTML = linkPickerHtml(sections, esc);
  }
  async function openPicker(kind) {
    if (closed()) return;
    if (!shop().requireUser("linking documents")) return;
    const client = shop().supabaseClient;
    if (!client) return;
    pickerKind = kind;
    pickerSections = [];
    pickerEmptyMessage = "No matches.";
    $("po-picker-label").textContent = kind === "invoice" ? "Link invoice" : "Link quote";
    $("po-picker").hidden = false;
    $("po-picker-q").value = "";
    $("po-picker-list").innerHTML = '<p class="hint">Loading…</p>';
    let invoiceForPlan = invoiceLink;
    if (kind === "quote" && invoiceLink && invoiceLink.quote_id) {
      const { data } = await client.from("quotes").select("id,number,status").eq("id", invoiceLink.quote_id).maybeSingle();
      invoiceForPlan = {
        ...invoiceLink,
        quote_number: data && data.number || "",
        quote_status: data && data.status || ""
      };
    }
    if (pickerKind !== kind) return;
    const plan = linkPickerPlan(kind, quoteLink, invoiceForPlan);
    pickerEmptyMessage = plan.emptyMessage || "No matches.";
    if (plan.blocked) {
      pickerSections = [];
      pickerEmpty(plan.emptyMessage);
      return;
    }
    const loaded = await loadLinkPicker(client, plan);
    if (pickerKind !== kind) return;
    if (loaded.error) {
      $("po-picker-list").innerHTML = '<p class="hint">Couldn\'t load — try again</p>';
      return;
    }
    pickerSections = loaded.sections || [];
    renderPicker();
  }
  async function choosePickerRow(row) {
    const id = poLinkFromPicker({ type: "tap", id: row && row.id });
    if (!id) return;
    if (pickerKind === "quote") {
      quoteLink = { id, number: row.number || "", status: row.status || "" };
    } else if (pickerKind === "invoice") {
      invoiceLink = { id, number: row.number || "", status: row.status || "", quote_id: row.quote_id || null };
      if (!quoteLink && row.quote_id && shop().supabaseClient) {
        const { data } = await shop().supabaseClient.from("quotes").select("id,number,status").eq("id", row.quote_id).maybeSingle();
        if (data && data.status !== "void") quoteLink = { id: data.id, number: data.number || "", status: data.status || "" };
      }
    }
    hidePicker();
    renderLinks();
  }
  async function savePo() {
    if (poSaveBusy) return false;
    if (closed()) {
      const number = String($("po-number").value || "").trim();
      shop().showStatus((number || "This PO") + " is closed. Reopen it to change it.", "error");
      return false;
    }
    if (!shop().requireUser("saving POs")) return false;
    if (poCompany !== "L" && poCompany !== "S") {
      shop().showStatus("Pick In-Mar Solutions or In-Mar Systems", "error");
      return false;
    }
    const problem = poSaveProblem(lines);
    if (problem) {
      shop().showStatus(problem, "error");
      return false;
    }
    const client = shop().supabaseClient;
    if (!client || typeof client.rpc !== "function") {
      shop().showStatus("Saving POs needs the PO5 SQL step. Nothing was saved or printed.", "error");
      return false;
    }
    poSaveBusy = true;
    try {
      const { data, error } = await client.rpc("shop_save_po", {
        p_po_id: poId,
        p_company: poCompany,
        p_po: poSaveBody(readFields(), {
          quoteId: quoteLink && quoteLink.id,
          invoiceId: invoiceLink && invoiceLink.id
        }),
        p_lines: poSaveLines(lines)
      });
      if (error || !data) {
        if (poRpcMissing(error)) shop().showStatus("Saving POs needs the PO5 SQL step. Nothing was saved or printed.", "error");
        else if (/vendor part # is only for one-off lines/i.test(String(error && error.message || ""))) {
          shop().showStatus("Saving a vendor part # on a stock PO line needs the PO stock vendor SQL step. Nothing was saved or printed.", "error");
        } else shop().showStatus(shop().plainDbError(error || { message: "Couldn't save — try again" }, "save"), "error");
        return false;
      }
      let saved = data;
      if (typeof saved === "string") {
        try { saved = JSON.parse(saved); } catch (e) { saved = null; }
      }
      if (!saved || !saved.number) {
        shop().showStatus("Couldn't save — try again", "error");
        return false;
      }
      $("po-number").value = saved.number;
      if (saved.company === "L" || saved.company === "S") poCompany = saved.company;
      companyLocked = true;
      poStatus = saved.status || "open";
      renderCompany();
      applyLocks();
      shop().showStatus("Saved " + saved.number, "success");
      return true;
    } finally {
      poSaveBusy = false;
      applyLocks();
    }
  }
  function printCurrent() {
    const fields = readFields();
    const html = poPrintHtml(fields, lines, window.companyBlock(poCompany), s => shop().escapeHtml(s), poCompanyName(poCompany));
    const banner = document.getElementById("status");
    if (banner) {
      banner.textContent = "";
      banner.className = "status";
    }
    window.printDocWindow("In-Mar PO " + (fields.number || ""), html);
  }
  function loadRecord(po, poLines, quote, invoice) {
    const row = po || {};
    poId = row.id || newPoId();
    poCompany = row.company === "L" || row.company === "S" ? row.company : "";
    companyLocked = true;
    poStatus = row.status || "open";
    quoteLink = quote && quote.id ? { id: quote.id, number: quote.number || "", status: quote.status || "" } : (row.quote_id ? { id: row.quote_id, number: "", status: "" } : null);
    invoiceLink = invoice && invoice.id
      ? { id: invoice.id, number: invoice.number || "", status: invoice.status || "", quote_id: invoice.quote_id || null }
      : (row.invoice_id ? { id: row.invoice_id, number: "", status: "", quote_id: null } : null);
    writeFields({
      number: row.number || "",
      date: row.po_date || "",
      to: row.recipient || "",
      attn: row.attn || "",
      ship: row.ship_to || "",
      project: row.project || "",
      invoice: row.invoice_to || "",
      ref: row.customer_po || "",
      delivery: row.delivery_time || "",
      thanks: row.thanks_name || "",
      notes: row.notes || ""
    });
    $("po-number").readOnly = true;
    lines = (poLines || []).map(line => {
      const stock = line.inventory_id
        ? (shop().inventory || []).find(item => item && item.id === line.inventory_id)
        : null;
      return {
        inventory_id: line.inventory_id || null,
        part_number: line.part_number || "",
        name: line.name || "",
        qty: Number(line.qty) || 1,
        unit_price: line.unit_price == null || line.unit_price === "" ? null : Number(line.unit_price),
        vendor_part_number: line.vendor_part_number || "",
        buy_price: stock && stock.buy_price != null && stock.buy_price !== "" ? Number(stock.buy_price) : null,
        sell_price: stock && stock.sell_price != null && stock.sell_price !== "" ? Number(stock.sell_price) : null
      };
    });
    $("po-search").value = "";
    hidePicker();
    renderMatches();
    renderLines();
    applyLocks();
    if (typeof window.showPanel === "function") window.showPanel("po");
  }

  $("po-company-l").addEventListener("click", () => pickCompany("L"));
  $("po-company-s").addEventListener("click", () => pickCompany("S"));
  $("po-search").addEventListener("input", renderMatches);
  $("po-matches").addEventListener("click", e => {
    if (closed()) return;
    const btn = e.target.closest("[data-add]");
    if (!btn) return;
    const line = picked[Number(btn.getAttribute("data-add"))];
    if (!line) return;
    const stock = (shop().inventory || []).find(item => item && item.id === line.inventory_id);
    if (stock && stock.is_active === false && !confirm((stock.name || "This part") + " is inactive. Add it anyway?")) return;
    lines = addPartToPoLines(lines, line);
    $("po-search").value = "";
    $("po-search").blur();
    renderLines();
    renderMatches();
  });
  $("po-oneoff-add").addEventListener("click", () => {
    if (closed()) return;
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
  $("po-lines").addEventListener("input", e => {
    const qtyInput = e.target.closest("[data-qty]");
    const priceInput = e.target.closest("[data-price]");
    const input = qtyInput || priceInput;
    if (!input) return;
    const i = Number(input.getAttribute(qtyInput ? "data-qty" : "data-price"));
    const row = input.closest(".po-line");
    if (!row) return;
    const qty = row.querySelector("[data-qty]");
    const price = row.querySelector("[data-price]");
    const amount = row.querySelector("[data-amount]");
    if (amount) amount.textContent = amountFor(qty && qty.value, price && price.value);
  });
  $("po-lines").addEventListener("change", e => {
    if (closed()) return;
    const vendorInput = e.target.closest("[data-vendor]");
    if (vendorInput) {
      const i = Number(vendorInput.getAttribute("data-vendor"));
      const line = lines[i];
      if (!line) return;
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
    if (closed()) return;
    const btn = e.target.closest("[data-remove]");
    if (!btn) return;
    lines.splice(Number(btn.getAttribute("data-remove")), 1);
    renderLines();
  });
  $("po-link-quote").addEventListener("click", () => { openPicker("quote"); });
  $("po-link-invoice").addEventListener("click", () => { openPicker("invoice"); });
  $("po-picker-form").addEventListener("submit", e => {
    e.preventDefault();
    poLinkFromPicker({ type: "enter", text: $("po-picker-q").value });
  });
  $("po-picker-q").addEventListener("input", renderPicker);
  $("po-picker-list").addEventListener("click", e => {
    const btn = e.target.closest("[data-pick]");
    if (!btn) return;
    const section = filteredSections()[Number(btn.getAttribute("data-section"))];
    const row = section && section.rows[Number(btn.getAttribute("data-pick"))];
    if (row) choosePickerRow(row);
  });
  $("po-links").addEventListener("click", e => {
    const unlink = e.target.closest("[data-unlink]");
    if (unlink) {
      if (closed()) return;
      if (unlink.getAttribute("data-unlink") === "quote") quoteLink = null;
      else invoiceLink = null;
      renderLinks();
      return;
    }
    const open = e.target.closest("[data-open-link]");
    if (!open || typeof window.openFindDoc !== "function") return;
    window.openFindDoc(open.getAttribute("data-open-link"), open.getAttribute("data-link-id"));
  });
  $("po-save").addEventListener("click", () => { savePo(); });
  $("po-print").addEventListener("click", async () => {
    if (poSaveBusy) return;
    const ok = await savePo();
    if (!ok) return;
    printCurrent();
  });
  $("po-clear").addEventListener("click", () => {
    const fields = readFields();
    const dirty = !poIsPristine(fields, lines, $("po-search").value, startDate) || companyLocked || poCompany || quoteLink || invoiceLink;
    if (dirty && !confirm("Clear this screen? Saved POs stay saved in Find POs.")) return;
    applyStart();
  });
  window.openSavedPo = loadRecord;
  window.printSavedPo = function (po, poLines) {
    const row = po || {};
    const fields = {
      number: row.number || "",
      date: row.po_date || "",
      to: row.recipient || "",
      attn: row.attn || "",
      ship: row.ship_to || "",
      project: row.project || "",
      invoice: row.invoice_to || "",
      ref: row.customer_po || "",
      delivery: row.delivery_time || "",
      thanks: row.thanks_name || "",
      notes: row.notes || ""
    };
    const printed = (poLines || []).map(line => ({
      inventory_id: line.inventory_id || null,
      part_number: line.part_number || "",
      name: line.name || "",
      qty: line.qty,
      unit_price: line.unit_price == null || line.unit_price === "" ? null : Number(line.unit_price),
      vendor_part_number: line.vendor_part_number || ""
    }));
    const company = row.company === "L" || row.company === "S" ? row.company : "";
    const html = poPrintHtml(fields, printed, window.companyBlock(company), s => shop().escapeHtml(s), poCompanyName(company));
    window.printDocWindow("In-Mar PO " + (fields.number || ""), html);
  };
  applyStart();
}
