import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { ABOUT_SECTIONS, aboutNumbersHtml } from "../src/about-numbers.js";
import { ceilTo5, sellFromListFactor } from "../src/shelves.js";
import { lineCents, centsToDollars, quoteValidDays } from "../src/doc-defaults.js";
import { partLineValue, inventoryAtCost } from "../src/valuation-report.js";

const html = readFileSync(fileURLToPath(new URL("../index.html", import.meta.url)), "utf8");
const page = aboutNumbersHtml();

const CODE_NAMES = [
  "calcTotals",
  "sell_factor",
  "qty_used",
  "exclude_from_valuation",
  "isLowStock",
  "lineCents",
  "ceilTo5",
  "buyFromListFx",
  "inventory_cost_layers",
  "partLineValue",
  "toCents",
  "is_active"
];

test("about notes cover every listed calculation with where, formula, math, inputs, and purpose", () => {
  assert.ok(ABOUT_SECTIONS.length >= 10);
  const ids = ABOUT_SECTIONS.map(section => section.id);
  ["home", "inventory", "pricing", "more", "shelves", "stock", "quote", "invoice", "po", "find", "reports", "inactive", "labels"].forEach(id => {
    assert.ok(ids.includes(id), "missing section " + id);
  });
  ABOUT_SECTIONS.forEach(section => {
    assert.ok(section.title);
    assert.ok(section.items.length > 0, section.id + " has no items");
    section.items.forEach(item => {
      ["where", "formula", "math", "inputs", "purpose"].forEach(key => {
        assert.ok(String(item[key] || "").trim(), section.id + " missing " + key);
      });
    });
  });
  assert.match(page, /Where/);
  assert.match(page, /Formula/);
  assert.match(page, /Math/);
  assert.match(page, /Inputs/);
  assert.match(page, /Used for/);
});

test("about notes stay in shop language and match the live formulas", () => {
  CODE_NAMES.forEach(name => {
    assert.equal(page.includes(name), false, "code name in about notes: " + name);
  });
  assert.match(page, /Sell = round up to next \$5 of \(list × factor\)/);
  assert.match(page, /Wynn and Alu: Buy = round to cents of \(list × exchange rate × 0\.70\)\. FFS: Buy = round to cents of \(list × exchange rate\)/);
  assert.match(page, /Cost = sum of \(new qty × buy price\)/);
  assert.match(page, /Margin = sell value − cost/);
  assert.match(page, /Card fee = 3\.5% of that goods total/);
  assert.match(page, /Line = qty × unit price/);
  assert.match(page, /Star only if excluded from valuation/);
  assert.match(page, /Systems: Valid Until = date \+ 30 days/);
  assert.equal(ceilTo5(130.01), 135);
  assert.equal(sellFromListFactor(10, 2.585), 30);
  assert.equal(centsToDollars(lineCents(2, 12.5)), 25);
  assert.equal(quoteValidDays("S"), 30);
  assert.equal(quoteValidDays("L"), 90);
  const part = { qty: 2, buy_price: 6, exclude_from_valuation: false };
  assert.equal(partLineValue(part), 12);
  assert.equal(inventoryAtCost([part, { qty: 3, buy_price: 4, exclude_from_valuation: true }]), 12);
});

test("about report host stays on the reports picker and does not paint until selected", () => {
  const reportsStart = html.indexOf('<div id="reports" class="panel">');
  const reportsEnd = html.indexOf("<!-- INACTIVE PARTS -->");
  const reports = html.slice(reportsStart, reportsEnd);
  assert.match(reports, /data-report="about" hidden/);
  assert.match(reports, /id="about-numbers-root"/);
  assert.match(html, /selectedReport === 'about'/);
  assert.match(html, /renderAboutNumbers/);
});
