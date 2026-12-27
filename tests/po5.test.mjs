import assert from "node:assert/strict";
import test from "node:test";
import { findLinkedKind } from "../src/quote.js";
import {
  PO_COMPANY_ADDRESS,
  PO_SOLUTIONS_ADDRESS,
  addPartToPoLines,
  copyPoLine,
  poApplyCompany,
  poLineFromPart,
  poLinkFromPicker,
  poPrintHtml,
  poSaveLines,
  poSaveProblem
} from "../src/po.js";

const escape = s => String(s == null ? "" : s)
  .replace(/&/g, "&amp;")
  .replace(/</g, "&lt;")
  .replace(/>/g, "&gt;")
  .replace(/"/g, "&quot;");

test("save payload keeps one-off lines null/null and array order", () => {
  const lines = poSaveLines([
    { inventory_id: "shelf-1", part_number: "ZZ-PART", name: "ZZ widget", qty: 1, unit_price: 4, vendor_part_number: "ZZ-V-100" },
    { inventory_id: null, part_number: "", name: "ZZ one-off", qty: 2, unit_price: 1, vendor_part_number: "ZZ-1" }
  ]);
  assert.equal(lines[0].inventory_id, "shelf-1");
  assert.equal(lines[0].part_number, "ZZ-PART");
  assert.equal(lines[0].vendor_part_number, "ZZ-V-100");
  assert.equal(lines[1].inventory_id, null);
  assert.equal(lines[1].part_number, null);
  assert.equal(lines[1].vendor_part_number, "ZZ-1");
  assert.equal(lines[1].name, "ZZ one-off");
});

test("a blank price is refused before any save call", () => {
  const stock = poLineFromPart({ id: "shelf-1", part_number: "ZZ-PART", name: "ZZ widget" });
  assert.equal(stock.unit_price, null);
  assert.equal(poSaveProblem([stock]), "Line 1: add a price.");
  const typed = { ...stock, unit_price: 0 };
  assert.equal(poSaveProblem([typed]), "");
  assert.equal(poSaveLines([typed])[0].unit_price, 0);
  const oneOff = { inventory_id: null, part_number: "", name: "ZZ one-off", qty: 1, unit_price: null };
  assert.equal(poSaveProblem([oneOff]), "Line 1: add a price.");
});

test("stock price starts blank unless buy_price is above 0, and never copies sell_price", () => {
  assert.equal(poLineFromPart({ id: "s", part_number: "ZZ", name: "ZZ", buy_price: 4.25, sell_price: 12.5 }).unit_price, 4.25);
  assert.equal(poLineFromPart({ id: "s", part_number: "ZZ", name: "ZZ", sell_price: 12.5 }).unit_price, null);
  for (const buy of [null, undefined, "", "abc", 0]) {
    const line = poLineFromPart({ id: "s", part_number: "ZZ", name: "ZZ", buy_price: buy, sell_price: 12.5 });
    assert.equal(line.unit_price, null, String(buy));
  }
  let lines = addPartToPoLines([], { id: "s", part_number: "ZZ", name: "ZZ", buy_price: 0, sell_price: 12.5 });
  lines = addPartToPoLines(lines, { id: "s", part_number: "ZZ", name: "ZZ", buy_price: 0, sell_price: 12.5 });
  assert.equal(lines.length, 1);
  assert.equal(lines[0].qty, 2);
  assert.equal(lines[0].unit_price, null);
  assert.equal(copyPoLine(lines[0], 2).unit_price, null);
  const kept = copyPoLine({ inventory_id: "s", part_number: "ZZ", name: "ZZ", qty: 1, unit_price: 19.99, vendor_part_number: "ZZ-V" }, 3);
  assert.equal(kept.unit_price, 19.99);
  assert.equal(kept.vendor_part_number, "ZZ-V");
});

test("a stock PO line keeps the vendor part # from the shelf part", () => {
  const line = poLineFromPart({
    id: "s",
    part_number: "ZZ-10",
    name: "ZZ Blade 10in",
    buy_price: 4,
    sell_price: 15,
    vendor_part_number: "ZZ-V-100"
  });
  assert.equal(line.vendor_part_number, "ZZ-V-100");
  assert.equal(line.part_number, "ZZ-10");
  assert.equal(line.unit_price, 4);
});

test("company switch keeps a hand-edited address", () => {
  const systems = { ship: PO_COMPANY_ADDRESS, invoice: PO_COMPANY_ADDRESS };
  const toL = poApplyCompany(systems, "S", "L");
  assert.equal(toL.ship, PO_SOLUTIONS_ADDRESS);
  assert.equal(toL.invoice, PO_SOLUTIONS_ADDRESS);
  const back = poApplyCompany(toL, "L", "S");
  assert.equal(back.ship, PO_COMPANY_ADDRESS);
  assert.equal(back.invoice, PO_COMPANY_ADDRESS);
  const edited = poApplyCompany({ ship: "ZZ hand edit", invoice: PO_COMPANY_ADDRESS }, "", "L");
  assert.equal(edited.ship, "ZZ hand edit");
  assert.equal(edited.invoice, PO_SOLUTIONS_ADDRESS);
  const kept = poApplyCompany({ ship: edited.ship, invoice: edited.invoice }, "L", "S");
  assert.equal(kept.ship, "ZZ hand edit");
  assert.equal(kept.invoice, PO_COMPANY_ADDRESS);
});

test("print follows the company and always shows price columns", () => {
  const line = { inventory_id: "s", part_number: "ZZ-PART", name: "ZZ widget", qty: 1, unit_price: 2, vendor_part_number: "" };
  const systems = poPrintHtml({ number: "P-S00001", date: "2026-12-08" }, [line], "<div>SYSTEMS</div>", escape, "In-Mar Systems");
  const solutions = poPrintHtml({ number: "P-L00001", date: "2026-12-08" }, [line], "<div>SOLUTIONS</div>", escape, "In-Mar Solutions");
  assert.equal(systems.includes("<div>SYSTEMS</div>"), true);
  assert.equal(systems.includes("for In-Mar Systems:"), true);
  assert.equal(systems.includes("UNIT PRICE"), true);
  assert.equal(systems.includes("12/08/2026"), true);
  assert.equal(solutions.includes("<div>SOLUTIONS</div>"), true);
  assert.equal(solutions.includes("for In-Mar Solutions:"), true);
  assert.equal(solutions.includes("UNIT PRICE"), true);
  assert.equal(solutions.includes("for In-Mar Systems:"), false);
});

test("the link picker never links from typed text", () => {
  assert.equal(poLinkFromPicker({ type: "enter", text: "Q-S00001" }), null);
  assert.equal(poLinkFromPicker({ type: "submit", text: "Q-S00001" }), null);
  assert.equal(poLinkFromPicker({ type: "tap", id: "" }), null);
  assert.equal(poLinkFromPicker({ type: "tap", id: "11111111-1111-4111-8111-111111111111" }), "11111111-1111-4111-8111-111111111111");
});

test("Find link kinds accept a PO and reject anything else", () => {
  assert.equal(findLinkedKind("po"), "po");
  assert.equal(findLinkedKind("quote"), "quote");
  assert.equal(findLinkedKind("invoice"), "invoice");
  assert.equal(findLinkedKind("order"), "");
  assert.equal(findLinkedKind(""), "");
});
