import assert from "node:assert/strict";
import test from "node:test";
import { addCalendarDays, lineCents, parseUnitPrice, quoteValidDays } from "../src/doc-defaults.js";
import {
  PO_COMPANY_ADDRESS,
  PO_INVOICE_TO_START,
  addOneOffToPoLines,
  addPartToPoLines,
  poIsPristine,
  poLineCardHtml,
  poPrintHtml,
  poPrintProblem,
  poStartValues
} from "../src/po.js";

const escape = s => String(s == null ? "" : s)
  .replace(/&/g, "&amp;")
  .replace(/</g, "&lt;")
  .replace(/>/g, "&gt;")
  .replace(/"/g, "&quot;");

test("line totals are integer cents", () => {
  assert.equal(lineCents(3, 0.1), 30);
  assert.equal(lineCents(3, 19.99), 5997);
  assert.equal(lineCents(0, 5), 0);
  assert.equal(lineCents("no", 5), 0);
  assert.equal(lineCents(3, "5,00"), 0);
  assert.equal(lineCents(1, Infinity), 0);
  assert.equal(lineCents(1, NaN), 0);
});

test("valid days follow the company", () => {
  assert.equal(quoteValidDays("S"), 30);
  assert.equal(quoteValidDays("L"), 90);
  assert.equal(quoteValidDays(""), 90);
  assert.equal(quoteValidDays(null), 90);
  assert.equal(quoteValidDays("X"), 90);
});

test("calendar day add crosses months, leap years, and the clock change", () => {
  assert.equal(addCalendarDays("2026-12-08", 30), "2027-01-07");
  assert.equal(addCalendarDays("2026-12-08", 90), "2027-03-08");
  assert.equal(addCalendarDays("2027-01-31", 30), "2027-03-02");
  assert.equal(addCalendarDays("2028-02-15", 30), "2028-03-16");
  assert.equal(addCalendarDays("2026-10-20", 30), "2026-11-19");
});

test("a price that is not a plain number is refused", () => {
  assert.equal(parseUnitPrice("").problem, "Type a price. Use 0 only if it is free.");
  assert.equal(parseUnitPrice("   ").problem, "Type a price. Use 0 only if it is free.");
  assert.equal(parseUnitPrice("5,00").problem, "Type a price. Use 0 only if it is free.");
  assert.equal(parseUnitPrice("$5").problem, "Type a price. Use 0 only if it is free.");
  assert.equal(parseUnitPrice("Infinity").problem, "Type a price. Use 0 only if it is free.");
  assert.equal(parseUnitPrice("1e2").problem, "Type a price. Use 0 only if it is free.");
  assert.equal(parseUnitPrice("-5").problem, "Price can't be negative.");
  assert.equal(parseUnitPrice("0").price, 0);
  assert.equal(parseUnitPrice("12.345").price, 12.35);
  assert.equal(parseUnitPrice("0.10").price, 0.1);
});

test("Ship To starts as the company address and stays comparable", () => {
  const today = "12/08/2026";
  const start = poStartValues(today);
  assert.equal(PO_INVOICE_TO_START, PO_COMPANY_ADDRESS);
  assert.equal(start.ship, PO_COMPANY_ADDRESS);
  assert.equal(start.invoice, PO_COMPANY_ADDRESS);
  assert.equal(start.ship, start.invoice);
  assert.equal(poIsPristine(start, [], "", today), true);
  assert.equal(poIsPristine({ ...start, ship: "Somewhere else" }, [], "", today), false);
  assert.equal(poIsPristine({ ...start, number: "taken" }, [], "", today), false);
});

test("one-off PO lines never merge, and stock lines do", () => {
  const one = { part_number: "", name: "ZZ one-off", inventory_id: null, unit_price: 5, vendor_part_number: "ZZ-V" };
  let lines = addPartToPoLines([], one);
  lines = addPartToPoLines(lines, one);
  assert.equal(lines.length, 2);
  assert.equal(lines[0].name, "ZZ one-off");
  assert.equal(lines[1].name, "ZZ one-off");

  const part = { id: "shelf-1", part_number: "ZZ-PART", name: "ZZ widget", unit_price: 4.5 };
  lines = addPartToPoLines([], part);
  lines = addPartToPoLines(lines, part);
  assert.equal(lines.length, 1);
  assert.equal(lines[0].qty, 2);
  assert.equal(lines[0].unit_price, 4.5);
  assert.equal(lines[0].inventory_id, "shelf-1");
  assert.equal(lines[0].vendor_part_number, "");
});

test("a stock PO line card shows the In-Mar part # and an editable vendor part #", () => {
  const html = poLineCardHtml({
    inventory_id: "shelf-1",
    part_number: "ZZ-PART",
    name: "ZZ widget",
    qty: 1,
    unit_price: 4,
    vendor_part_number: "ZZ-V-100",
    buy_price: 4,
    sell_price: 12.5
  }, 0, escape, "$4.00", false);
  assert.equal(html.includes("ZZ-PART"), true);
  assert.equal(html.includes("ZZ-V-100"), true);
  assert.equal(html.includes("Vendor part #"), true);
  assert.equal(html.includes("Buy $4.00"), true);
  assert.equal(html.includes("Sell $12.50"), true);
});

test("print no longer needs a typed PO number and still needs a line", () => {
  assert.equal(poPrintProblem("", []), "Add at least one part to the PO first.");
  assert.equal(poPrintProblem("typed", []), "Add at least one part to the PO first.");
  assert.equal(poPrintProblem("", [{ part_number: "ZZ-PART", name: "ZZ widget", qty: 1 }]), "");
});

test("a one-off line with no price is refused", () => {
  const refused = addOneOffToPoLines([], "ZZ one-off", "1", "");
  assert.equal(refused.problem, "Type a price. Use 0 only if it is free.");
  assert.equal(refused.lines.length, 0);
  const comma = addOneOffToPoLines([], "ZZ one-off", "2", "5,00");
  assert.equal(comma.problem, "Type a price. Use 0 only if it is free.");
  const dollar = addOneOffToPoLines([], "ZZ one-off", "1", "$5");
  assert.equal(dollar.problem, "Type a price. Use 0 only if it is free.");
  const added = addOneOffToPoLines([], "ZZ one-off", "2", "0.10", "<b>");
  assert.equal(added.problem, "");
  assert.equal(added.lines.length, 1);
  assert.equal(added.lines[0].inventory_id, null);
  assert.equal(added.lines[0].part_number, "");
  assert.equal(added.lines[0].unit_price, 0.1);
  assert.equal(added.lines[0].qty, 2);
  assert.equal(added.lines[0].vendor_part_number, "<b>");
});

test("PO print shows price columns only when a line has a price, and escapes typed text", () => {
  const stock = {
    inventory_id: "shelf-1",
    part_number: "ZZ-PART",
    name: "ZZ widget",
    qty: 1,
    unit_price: null,
    vendor_part_number: "<b>nope</b>"
  };
  const stockHtml = poPrintHtml({ number: "", ref: "" }, [stock], "", escape, "In-Mar Systems");
  assert.equal(stockHtml.includes("UNIT PRICE"), true);
  assert.equal(stockHtml.includes("PO TOTAL"), true);
  assert.equal(stockHtml.includes("for In-Mar Systems:"), true);
  assert.equal(stockHtml.includes("ZZ-PART"), true);
  assert.equal(stockHtml.includes("nope"), true);
  assert.equal(stockHtml.includes("&lt;b&gt;nope&lt;/b&gt;"), true);
  assert.equal(stockHtml.includes("<b>"), false);

  const stockWithVendor = {
    inventory_id: "shelf-1",
    part_number: "ZZ-PART",
    name: "ZZ widget",
    qty: 1,
    unit_price: 4,
    vendor_part_number: "ZZ-V-100"
  };
  const vendorHtml = poPrintHtml({ number: "", ref: "" }, [stockWithVendor], "", escape, "In-Mar Systems");
  assert.equal(vendorHtml.includes("ZZ-PART"), true);
  assert.equal(vendorHtml.includes("ZZ-V-100"), true);
  assert.equal(vendorHtml.includes("Vendor part #"), true);
  assert.match(stockHtml, /Customer PO #:/);
  assert.match(stockHtml, /Recipient:/);
  assert.equal(stockHtml.includes(">To:</td>"), false);

  const oneOff = {
    inventory_id: null,
    part_number: "",
    name: "ZZ <b>one-off</b>",
    qty: 2,
    unit_price: 5,
    vendor_part_number: "<b>ZZ-V</b>"
  };
  const priced = poPrintHtml({ number: "", notes: "" }, [stock, oneOff], "", escape);
  assert.equal(priced.includes("UNIT PRICE"), true);
  assert.equal(priced.includes("TOTAL"), true);
  assert.equal(priced.includes("PO TOTAL"), true);
  assert.equal(priced.includes("<b>"), false);
  assert.equal(priced.includes("&lt;b&gt;one-off&lt;/b&gt;"), true);
  assert.equal(priced.includes("&lt;b&gt;ZZ-V&lt;/b&gt;"), true);
  assert.equal(priced.includes("VENDOR"), false);

  const blankVendor = { ...oneOff, name: "ZZ one-off", vendor_part_number: "" };
  const noVendor = poPrintHtml({}, [blankVendor], "", escape);
  assert.equal(noVendor.includes("UNIT PRICE"), true);
  assert.equal(noVendor.includes("VENDOR"), false);
  assert.match(noVendor, /<td><\/td>\s*<td>ZZ one-off<\/td>/);
});

test("a stock line takes buy_price, and a stock line plus a one-off line total in cents", () => {
  let lines = addPartToPoLines([], {
    id: "shelf-1",
    part_number: "ZZ-PART",
    name: "ZZ widget",
    buy_price: 8.5,
    sell_price: 19.99,
    vendor_part_number: "ZZ-V-STOCK"
  });
  assert.equal(lines.length, 1);
  assert.equal(lines[0].unit_price, 8.5);
  assert.equal(lines[0].inventory_id, "shelf-1");
  assert.equal(lines[0].vendor_part_number, "ZZ-V-STOCK");
  const mixed = addOneOffToPoLines(lines, "ZZ one-off", "3", "0.10", "ZZ-V");
  assert.equal(mixed.problem, "");
  assert.equal(mixed.lines.length, 2);
  assert.equal(mixed.lines[1].unit_price, 0.1);
  const html = poPrintHtml({ to: "ZZ Buyer" }, mixed.lines, "", escape);
  assert.equal(html.includes("UNIT PRICE"), true);
  assert.equal(html.includes("$8.50"), true);
  assert.equal(html.includes("$0.10"), true);
  assert.equal(html.includes("$0.30"), true);
  assert.equal(html.includes("$8.80"), true);
  assert.equal(html.includes("ZZ-PART"), true);
  assert.equal(html.includes("ZZ-V"), true);
  assert.equal(html.includes("ZZ-V-STOCK"), true);
  assert.match(html, /Recipient:/);
  lines = addPartToPoLines(mixed.lines, {
    id: "shelf-1",
    part_number: "ZZ-PART",
    name: "ZZ widget",
    buy_price: 99,
    sell_price: 120
  });
  assert.equal(lines.length, 2);
  assert.equal(lines[0].qty, 2);
  assert.equal(lines[0].unit_price, 8.5);
  const bare = addPartToPoLines([], { id: "shelf-2", part_number: "ZZ-BARE", name: "ZZ bare" });
  assert.equal(bare[0].unit_price, null);
  const zero = addPartToPoLines([], { id: "shelf-3", part_number: "ZZ-ZERO", name: "ZZ zero", buy_price: 0, sell_price: 19.99 });
  assert.equal(zero[0].unit_price, null);
});
