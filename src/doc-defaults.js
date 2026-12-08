// Pure quote and PO defaults. No DOM.

export function lineCents(qty, unitPrice) {
  const q = Number(qty);
  const p = Number(unitPrice);
  if (!Number.isFinite(q) || !Number.isFinite(p)) return 0;
  return Math.round(q) * Math.round(p * 100);
}

export function centsToDollars(cents) {
  return cents / 100;
}

// In-Mar Systems is 30 days. In-Mar Solutions, a blank company, and anything else are 90.
export function quoteValidDays(company) {
  if (company === "S") return 30;
  return 90;
}

// Calendar days from a YYYY-MM-DD date. UTC noon is not involved: the Y-M-D
// numbers are added as a civil date, so a daylight-saving change cannot shift the day.
export function addCalendarDays(iso, days) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || "").trim());
  if (!m) return "";
  const n = Number(days);
  if (!Number.isFinite(n)) return "";
  const utc = new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]) + n));
  if (Number.isNaN(utc.getTime())) return "";
  return utc.toISOString().slice(0, 10);
}

export function oneOffDescriptionProblem(raw) {
  const s = String(raw == null ? "" : raw).trim();
  if (!s) return "Type a description.";
  if (s.length > 200) return "Description must be 200 characters or less.";
  return "";
}

export function wholeQtyProblem(raw) {
  const s = String(raw == null ? "" : raw).trim();
  if (!/^[0-9]+$/.test(s)) return "Qty must be a whole number, 1 or more.";
  const n = Number(s);
  if (!Number.isInteger(n) || n < 1) return "Qty must be a whole number, 1 or more.";
  return "";
}

// Blank is refused, not treated as 0. Letters, $, commas, and Infinity are not a price.
// A real number is rounded to cents the same way as shop().toCents (n + 'e2').
export function parseUnitPrice(raw) {
  const s = String(raw == null ? "" : raw).trim();
  if (s === "") return { problem: "Type a price. Use 0 only if it is free." };
  if (!/^-?(?:\d+\.?\d*|\.\d+)$/.test(s)) {
    return { problem: "Type a price. Use 0 only if it is free." };
  }
  const n = Number(s);
  if (!Number.isFinite(n)) return { problem: "Type a price. Use 0 only if it is free." };
  if (n < 0) return { problem: "Price can't be negative." };
  const cents = Math.round(Number(n + "e2"));
  if (!Number.isFinite(cents)) return { problem: "Type a price. Use 0 only if it is free." };
  return { price: cents / 100 };
}
