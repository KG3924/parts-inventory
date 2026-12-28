import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { buyFromListFx } from "../src/buy-price.js";
import { sellFromListFactor } from "../src/shelves.js";

const html = readFileSync(fileURLToPath(new URL("../index.html", import.meta.url)), "utf8");
const main = readFileSync(fileURLToPath(new URL("../src/main.js", import.meta.url)), "utf8");

// The buy rule on main before this change: every source got list × rate × 0.70.
function mainBuy(list, fx) {
  const usd = Number(list) * Number(fx);
  if (!isFinite(usd) || usd <= 0) return null;
  return Math.round(usd * 0.70 * 100) / 100;
}

test("Wynn buy still takes 30% off: £ list × GBP rate × 0.70", () => {
  for (const source of ["Wynn", "wynn marine", "Hepworth", "GBP"]) {
    assert.equal(buyFromListFx(100, 1.25, source), 87.5, source);
    assert.equal(buyFromListFx(33.33, 1.0855, source), mainBuy(33.33, 1.0855), source);
  }
});

test("FFS buy has no discount: € list × EUR rate, rounded to cents", () => {
  for (const source of ["FFS", "ffs", "Fluid Film Systems", "EUR"]) {
    assert.equal(buyFromListFx(100, 1.1, source), 110, source);
    assert.equal(buyFromListFx(33.33, 1.0855, source), 36.18, source);
  }
  // Rounding edges: 12.35 × 1.1 = 13.585 rounds up to 13.59; 10.005 rounds up to 10.01.
  assert.equal(buyFromListFx(12.35, 1.1, "FFS"), 13.59);
  assert.equal(buyFromListFx(10.005, 1, "EUR"), 10.01);
  // Same list and rate: FFS is the undiscounted amount, Wynn is 30% less.
  assert.equal(buyFromListFx(50, 1.2, "FFS"), 60);
  assert.equal(buyFromListFx(50, 1.2, "Wynn"), 42);
});

test("Alu buy is unchanged versus main: kr list × NOK rate × 0.70", () => {
  for (const source of ["Alu", "Alu Design", "NOK"]) {
    for (const [list, fx] of [[100, 0.095], [33.33, 0.0912], [12.35, 0.1], [250.5, 0.0987]]) {
      assert.equal(buyFromListFx(list, fx, source), mainBuy(list, fx), source + " " + list);
    }
  }
  assert.equal(buyFromListFx(100, 0.095, "Alu"), 6.65);
});

test("missing or zero list price or rate still gives no buy price", () => {
  for (const source of ["Wynn", "FFS", "Alu"]) {
    assert.equal(buyFromListFx("", 1.1, source), null);
    assert.equal(buyFromListFx(10, null, source), null);
    assert.equal(buyFromListFx(0, 1.1, source), null);
    assert.equal(buyFromListFx(10, 0, source), null);
  }
});

test("sell is unchanged: list × sell factor, rounded up to $5, and factor 0 stays not known", () => {
  assert.equal(sellFromListFactor(10, 2.585), 30);
  assert.equal(sellFromListFactor(100, 1.1), 110);
  assert.equal(sellFromListFactor(33.33, 1.0855), 40);
  assert.equal(sellFromListFactor(50, 0), null);
  assert.equal(sellFromListFactor(50, ""), null);
  assert.match(html, /explicitZero\s*\?\s*null/);
});

test("both buy callers pass the source, and the page uses the shared buy function", () => {
  assert.equal(main.includes("  buyFromListFx,\n"), true);
  assert.match(html, /const buy = buyFromListFx\(list, fx, item\.source\);/);
  assert.match(html, /const buy = buyFromListFx\(list, fx, p\.code\);/);
  assert.equal(/buyFromListFx\(list, fx\)/.test(html), false);
  assert.equal(html.includes("usd * 0.70"), false);
});

test("on-screen buy formula text says FFS has no discount", () => {
  assert.equal(html.includes("FFS: € × factor → sell. Buy = € × EUR rate, no discount."), true);
  assert.equal(html.includes("Buy = € × EUR rate − 30%"), false);
  assert.equal(html.includes("Buy = list × exchange rate − 30%. Sell uses"), false);
  assert.equal(html.includes("Buy = list × rate − 30%."), false);
  assert.equal((html.match(/FFS buy = € list × EUR rate, no discount/g) || []).length, 2);
  assert.equal(html.includes("FFS: buy = € list × EUR rate, no discount."), true);
});
