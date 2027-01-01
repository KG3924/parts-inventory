// CRM C2: 375px layout for the follow-up report. Synthetic ZZ fixtures only.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { chromium } from "playwright";
import { followupMarkup, renderFollowupRowsHtml } from "../src/followup.js";

const read = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");

test("follow-up report at 375px: filters, Selected word, and rows stay visible and unclipped", async () => {
  const index = read("../index.html");
  const baseCss = [...index.slice(0, index.indexOf("<body")).matchAll(/<style>([\s\S]*?)<\/style>/g)].map(m => m[1]).join("\n");
  const long = "ZZ" + "LongUnbrokenCustomerName".repeat(6);
  const rows = renderFollowupRowsHtml([
    {
      key: "zz-long",
      name: long,
      last_contacted: "2026-03-04",
      last_contacted_type: "Quote Q-S90001 (app)",
      last_activity: null,
      sources: ["App customer", "Archive", "Vessel records"],
      no_date: false,
      no_date_count: 1
    },
    {
      key: "zz-none",
      name: "ZZ No Date Co",
      no_date: true,
      no_date_count: 1
    }
  ], "customers");

  const browser = await chromium.launch();
  try {
    const context = await browser.newContext({
      viewport: { width: 375, height: 812 },
      deviceScaleFactor: 2,
      isMobile: true,
      hasTouch: true,
      serviceWorkers: "block"
    });
    const page = await context.newPage();
    await page.route("**/*", route => route.abort());
    await page.setContent('<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head><body><main style="padding: 0 12px">' + followupMarkup + "</main></body></html>");
    await page.addStyleTag({ content: [baseCss, read("../src/phone.css"), read("../src/vessels.css"), read("../src/followup.css")].join("\n") });
    await page.evaluate((html) => {
      document.getElementById("fu-report-view").hidden = false;
      document.getElementById("fu-window").innerHTML =
        '<button type="button" class="fu-choice tap">90 days</button>'
        + '<button type="button" class="fu-choice tap">6 months</button>'
        + '<button type="button" class="fu-choice tap fu-choice-selected">1 year <span class="fu-selected-word">Selected</span></button>';
      document.getElementById("fu-lookback").innerHTML =
        '<button type="button" class="fu-choice tap fu-choice-selected">3 years <span class="fu-selected-word">Selected</span></button>'
        + '<button type="button" class="fu-choice tap">5 years</button>'
        + '<button type="button" class="fu-choice tap">Any time</button>';
      document.getElementById("fu-sort").innerHTML =
        '<button type="button" class="fu-choice tap fu-choice-selected">Oldest contact first <span class="fu-selected-word">Selected</span></button>';
      document.getElementById("fu-window-words").textContent = "Showing Customers with no contact for 1 year. Last contact within the past: 3 years. Sort: Oldest contact first.";
      document.getElementById("fu-results").innerHTML = html;
      document.getElementById("fu-freshness").textContent = "Vessel records refreshed Dec 15, 2026. Archive snapshot Nov 23, 2026.";
    }, rows);

    const layout = await page.evaluate(() => {
      const check = (el) => {
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        return {
          text: el.textContent.trim(),
          left: r.left, right: r.right, width: r.width, height: r.height,
          visible: cs.display !== "none" && cs.visibility !== "hidden" && Number(cs.opacity) > 0,
          selfClipped: el.scrollWidth > el.clientWidth + 1
        };
      };
      return {
        viewport: window.innerWidth,
        documentWidth: document.documentElement.scrollWidth,
        selected: [...document.querySelectorAll(".fu-selected-word")].map(check),
        choices: [...document.querySelectorAll(".fu-choice")].map(check),
        rows: [...document.querySelectorAll(".fu-row, .fu-name, .fu-line")].map(check)
      };
    });

    assert.equal(layout.viewport, 375);
    assert.ok(layout.documentWidth <= 375, "page overflow: " + layout.documentWidth);
    assert.ok(layout.selected.length >= 3);
    for (const item of [...layout.selected, ...layout.choices, ...layout.rows]) {
      assert.ok(item.visible && item.width > 0 && item.height > 0, JSON.stringify(item));
      assert.ok(item.left >= 0 && item.right <= 375.5, JSON.stringify(item));
    }
    assert.ok(layout.choices.every(c => c.height >= 44), "choice buttons need a 44px tap target");
  } finally {
    await browser.close();
  }
});
