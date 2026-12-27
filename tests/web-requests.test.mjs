import assert from "node:assert/strict";
import test from "node:test";
import {
  categoryIsOn,
  checklistCategories,
  draftQuoteCustomerName,
  draftQuoteNotes,
  draftQuotePayload,
  emailStatusLabel,
  isEnabledSetting,
  parseCategorySetting,
  seedPilotCategories,
  statusLabel
} from "../src/web-requests.js";

test("status uses words, not color alone", () => {
  assert.equal(statusLabel("new"), "New");
  assert.equal(statusLabel("quoted"), "Quoted");
  assert.equal(statusLabel("closed"), "Closed");
  assert.equal(statusLabel(""), "New");
});

test("email status labels and kill switch setting parse cleanly", () => {
  assert.equal(emailStatusLabel("sent"), "Sent");
  assert.equal(emailStatusLabel("skipped"), "Skipped");
  assert.equal(emailStatusLabel("failed"), "Failed");
  assert.equal(emailStatusLabel(null), "Not recorded");

  assert.equal(isEnabledSetting("true"), true);
  assert.equal(isEnabledSetting(""), false);
  assert.equal(isEnabledSetting(null), false);
  assert.equal(isEnabledSetting("yes"), false);
  assert.equal(isEnabledSetting("false"), false);
  assert.equal(isEnabledSetting("0"), false);
  assert.equal(isEnabledSetting("off"), false);
});

test("category setting reads JSON and ignores blank names", () => {
  assert.deepEqual(parseCategorySetting('["Arm","Blade","Motor"]'), ["Arm", "Blade", "Motor"]);
  assert.deepEqual(parseCategorySetting("Arm, Blade"), ["Arm", "Blade"]);
  assert.deepEqual(parseCategorySetting(""), []);
});

test("pilot seed uses existing spellings for arms, blades, and motors", () => {
  assert.deepEqual(seedPilotCategories(["Pump", "Arm", "Blade", "Motor", "Valve"]), ["Arm", "Blade", "Motor"]);
  assert.deepEqual(seedPilotCategories(["arms", "BLADES"]), ["arms", "BLADES"]);
  assert.deepEqual(seedPilotCategories(["Pump"]), ["Arm", "Blade", "Motor"]);
});

test("checklist keeps existing categories and already selected ones", () => {
  assert.deepEqual(
    checklistCategories(["Pump", "Arm"], ["Arm", "Motor"]),
    ["Arm", "Motor", "Pump"]
  );
  assert.equal(categoryIsOn(["Arm", "Blade"], "arm"), true);
  assert.equal(categoryIsOn(["Blade"], "blades"), true);
  assert.equal(categoryIsOn(["Arm"], "Pump"), false);
});

test("draft quote is In-Mar Systems and copies request details", () => {
  const request = {
    name: "ZZ Pat",
    company: "ZZ Marine",
    email: "zz.pat@example.test",
    phone: "555-0100",
    vessel_model: "ZZ Hull",
    serial_number: "ZZ-9",
    tax_exempt_number: "TX-1",
    notes: "Need this week"
  };
  const payload = draftQuotePayload(
    request,
    [{ inventory_id: "p1", part_number: "ZZ-ARM", qty: 2, is_manual: false }],
    [{ id: "p1", part_number: "ZZ-ARM", name: "Arm", web_description: "ZZ arm", sell_price: 25 }],
    new Date("2026-12-27T15:00:00")
  );
  assert.equal(payload.company, "S");
  assert.equal(payload.quote.customer_name, "ZZ Marine");
  assert.equal(payload.quote.contact_name, "ZZ Pat");
  assert.equal(payload.quote.status, "draft");
  assert.equal(payload.quote.valid_until, "2027-01-26");
  assert.equal(payload.lines[0].unit_price, 25);
  assert.equal(payload.lines[0].name, "ZZ arm");
  assert.deepEqual(payload.missingPriceParts, []);
  assert.deepEqual(payload.manualParts, []);
  assert.match(draftQuoteNotes(request), /ZZ Hull/);
  assert.equal(draftQuoteCustomerName({ name: "ZZ Pat" }), "ZZ Pat");
});

test("manual lines never link to inventory and missing sell prices carry a warning", () => {
  const request = { name: "ZZ Buyer", email: "zz@example.test" };
  const payload = draftQuotePayload(
    request,
    [
      { inventory_id: "p1", part_number: "ZZ-NOPRICE", qty: 1, is_manual: false },
      { inventory_id: "p2", part_number: "ZZ-ARM", qty: 2, is_manual: true }
    ],
    [
      { id: "p1", part_number: "ZZ-NOPRICE", name: "ZZ Unpriced Blade", sell_price: null, sell_factor: 0 },
      { id: "p2", part_number: "ZZ-ARM", name: "ZZ Arm", sell_price: 120, sell_factor: 2.585 }
    ],
    new Date("2026-12-27T15:00:00")
  );
  assert.equal(payload.lines[0].unit_price, 0);
  assert.equal(payload.lines[1].inventory_id, null);
  assert.equal(payload.lines[1].unit_price, 0);
  assert.equal(payload.lines[1].name, "Typed-in part: ZZ-ARM");
  assert.deepEqual(payload.manualParts, ["ZZ-ARM"]);
  assert.deepEqual(payload.missingPriceParts, ["ZZ-NOPRICE", "ZZ-ARM"]);
  assert.match(payload.quote.notes, /WARNING: Price needed before sending for: ZZ-NOPRICE, ZZ-ARM/);
  assert.match(payload.quote.notes, /Typed in by customer \(not linked to inventory\): ZZ-ARM/);
});
