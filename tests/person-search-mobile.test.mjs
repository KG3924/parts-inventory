// CRM C4: 375px layout for Find by person. Synthetic ZZ fixtures only.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { chromium } from "playwright";
import { renderPersonResultsHtml } from "../src/person-search.js";
import { customersMarkup } from "../src/customers.js";

const read = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");

test("C4 at 375px: Find by person groups, Matched on, and Did you mean stay visible and unclipped", async () => {
  const index = read("../index.html");
  const baseCss = [...index.slice(0, index.indexOf("<body")).matchAll(/<style>([\s\S]*?)<\/style>/g)].map(m => m[1]).join("\n");
  const long = "ZZ" + "LongUnbrokenPersonName".repeat(6);
  const html = renderPersonResultsHtml("list", "ZZ Ada", [
    { result_group: "vessel", id: "v1", title: long, hit_date: "2026-03-04", matched_on: "Matched on contact name", tier: "match", subtitle: "ZZ Ada Lovelace (ZZ Marine)" },
    { result_group: "job", id: "j1", title: "Systems quote ZZ-Q-SYS-1 · ZZ Sys Co", hit_date: "2026-04-01", matched_on: "Matched on quote contact (archive)", tier: "match", subtitle: "ZZ Ada Lovelace" },
    { result_group: "email", id: "e1", title: "ZZ Outlook [email]", hit_date: "2026-07-01", matched_on: "Matched on sender company", tier: "match", subtitle: "ZZ Sender Co [phone]" },
    { result_group: "job", id: "j2", title: "ZZ Similar", matched_on: "Did you mean — similar name", tier: "did_you_mean", subtitle: long }
  ]);

  const browser = await chromium.launch();
  try {
    const context = await browser.newContext({ viewport: { width: 375, height: 812 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: "block" });
    const page = await context.newPage();
    await page.route("**/*", route => route.abort());
    await page.setContent('<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head><body><main style="padding: 0 12px"><div id="customers" class="panel active"></div></main></body></html>');
    await page.addStyleTag({ content: [baseCss, read("../src/phone.css"), read("../src/vessels.css"), read("../src/person-search.css")].join("\n") });
    await page.evaluate(({ markup, html }) => {
      document.getElementById("customers").innerHTML = markup;
      document.getElementById("cust-landing-view").hidden = true;
      document.getElementById("person-search-view").hidden = false;
      document.getElementById("person-results").innerHTML = html;
    }, { markup: customersMarkup, html });

    const layout = await page.evaluate(() => {
      const check = (el) => {
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        return {
          text: el.textContent.trim(),
          left: r.left, right: r.right, width: r.width, height: r.height,
          visible: cs.display !== "none" && cs.visibility !== "hidden" && Number(cs.opacity) > 0,
          overflow: el.scrollWidth - el.clientWidth
        };
      };
      return {
        viewport: window.innerWidth,
        documentWidth: document.documentElement.scrollWidth,
        landingHasPerson: !!document.getElementById("cust-open-person"),
        groups: [...document.querySelectorAll(".person-group-head")].map(check),
        hits: [...document.querySelectorAll("button.person-hit")].map(check),
        matched: [...document.querySelectorAll(".person-matched")].map(check)
      };
    });

    assert.equal(layout.viewport, 375);
    assert.ok(layout.documentWidth <= 376, "page should not scroll sideways");
    assert.equal(layout.landingHasPerson, true);
    assert.equal(layout.groups.length, 4);
    assert.ok(layout.groups.every(g => g.visible && g.left >= 0 && g.right <= 376));
    assert.ok(layout.hits.length >= 4);
    assert.ok(layout.hits.every(h => h.visible && h.height >= 44 && h.left >= 0 && h.right <= 376));
    assert.ok(layout.matched.some(m => m.visible && /Matched on contact name/.test(m.text)));
    assert.ok(layout.matched.every(m => m.visible && !/Matched on:/.test(m.text)));
    assert.ok(layout.groups.some(g => g.text.startsWith("Did you mean")));
  } finally {
    await browser.close();
  }
});
