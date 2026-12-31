// Vessels V10b: 375px mobile layout for the Inactive and Moved or removed labels.
// Synthetic ZZ fixtures only.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { chromium } from "playwright";
import { renderVesselResultsHtml } from "../src/vessels.js";
import { renderVesselDetailHtml } from "../src/vessel-detail.js";

const read = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");

test("V10b at 375px: Inactive and Moved or removed are visible, unclipped, and Copy path is reachable", async () => {
  const index = read("../index.html");
  const baseCss = [...index.slice(0, index.indexOf("<body")).matchAll(/<style>([\s\S]*?)<\/style>/g)].map(m => m[1]).join("\n");
  const long = "ZZ" + "LongUnbrokenName".repeat(8);
  const search = renderVesselResultsHtml("results", "zz", [
    { vessel_id: "00000000-0000-4000-8000-000000000001", vessel_key: "ZZ-01", name: "ZZ Active", level: "vessel", match_tier: "exact", match_kind: "name", is_active: true },
    { vessel_id: "00000000-0000-4000-8000-000000000002", vessel_key: "ZZ-02", name: long, level: "program", match_tier: "exact", match_kind: "name", is_active: false },
    { vessel_id: "00000000-0000-4000-8000-000000000003", vessel_key: "ZZ-03", name: "ZZ Suggestion", level: "vessel", match_tier: "did_you_mean", match_kind: "fuzzy", is_suggestion: true, is_active: false },
  ]);
  const documents = [
    { id: "d1", doc_kind: "quote", title: "ZZ Current document", path: "ZZ Library/Quotes/ZZ-current.pdf", doc_date: "2026-05-01", moved_or_removed: false },
    { id: "d2", doc_kind: "quote", title: long, path: "ZZ Library/Quotes/" + long + ".pdf", doc_date: "2026-06-01", moved_or_removed: true, missing_since_batch: "bbbbbbbb-0000-4000-8000-000000000002" },
    { id: "d3", doc_kind: "outlook_only", title: "ZZ Outlook", doc_date: "2026-06-02", moved_or_removed: true, missing_since_batch: "bbbbbbbb-0000-4000-8000-000000000002",
      saved_document: { path: "ZZ Library/Mail/" + long + ".msg" } },
  ];
  const detail = renderVesselDetailHtml({
    found: true,
    vessel: { id: "00000000-0000-4000-8000-000000000002", vessel_key: "ZZ-02", name: long, level: "vessel", is_active: false },
    documents, documents_total: documents.length, document_count: documents.length,
    sharepoint_base_url: "https://inmarsystems.sharepoint.com",
    sharepoint_library_map: [{ prefix: "ZZ Library", site_path: "sites/ZZSiteA", library_segment: "ZZ Shared A" }],
  }, {});

  const browser = await chromium.launch();
  try {
    const context = await browser.newContext({ viewport: { width: 375, height: 812 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: "block" });
    const page = await context.newPage();
    await page.route("**/*", route => route.abort());
    await page.setContent('<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head><body><main style="padding: 0 12px"><div class="card" id="ves-search-view"><div id="ves-results"></div></div><div class="card" id="ves-detail-view"><div id="ves-detail-body"></div></div></main></body></html>');
    await page.addStyleTag({ content: [baseCss, read("../src/phone.css"), read("../src/vessels.css")].join("\n") });
    await page.evaluate(({ search, detail }) => {
      document.getElementById("ves-results").innerHTML = search;
      document.getElementById("ves-detail-body").innerHTML = detail;
    }, { search, detail });

    const layout = await page.evaluate(() => {
      const check = (el) => {
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        const clippedBy = [];
        for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
          const ps = getComputedStyle(p);
          const pr = p.getBoundingClientRect();
          if ([ps.overflowX, ps.overflowY].some(v => ["hidden", "clip", "auto", "scroll"].includes(v))) {
            if (r.left < pr.left - 1 || r.right > pr.right + 1 || r.top < pr.top - 1 || r.bottom > pr.bottom + 1) clippedBy.push(p.id || p.className);
          }
        }
        return {
          text: el.textContent.trim(),
          scope: el.closest("#ves-results") ? "search" : "detail",
          left: r.left, right: r.right, width: r.width, height: r.height,
          visible: cs.display !== "none" && cs.visibility !== "hidden" && Number(cs.opacity) > 0,
          selfClipped: el.scrollWidth > el.clientWidth + 1 || (cs.overflow !== "visible" && el.scrollHeight > el.clientHeight + 1),
          clippedBy,
        };
      };
      const labels = [...document.querySelectorAll(".ves-pill")].filter(e => ["Inactive", "Moved or removed"].includes(e.textContent.trim()));
      return {
        viewport: window.innerWidth,
        documentWidth: document.documentElement.scrollWidth,
        labels: labels.map(check),
        containers: [...document.querySelectorAll(".ves-hit, .ves-doc-item, .ves-doc-link, .ves-doc-path")].map(el => {
          const r = el.getBoundingClientRect();
          return { cls: el.className, left: r.left, right: r.right, overflow: el.scrollWidth - el.clientWidth };
        }),
      };
    });

    assert.equal(layout.viewport, 375);
    assert.ok(layout.documentWidth <= 375, "page overflow: " + layout.documentWidth);
    const count = (scope, text) => layout.labels.filter(l => l.scope === scope && l.text === text).length;
    assert.equal(count("search", "Inactive"), 2);
    assert.equal(count("detail", "Inactive"), 1);
    assert.equal(count("detail", "Moved or removed"), 2);
    for (const l of layout.labels) {
      assert.ok(l.visible && l.width > 0 && l.height > 0, JSON.stringify(l));
      assert.ok(l.left >= 0 && l.right <= 375, JSON.stringify(l));
      assert.equal(l.selfClipped, false, JSON.stringify(l));
      assert.deepEqual(l.clippedBy, [], JSON.stringify(l));
    }
    for (const c of layout.containers) {
      assert.ok(c.left >= 0 && c.right <= 375.5 && c.overflow <= 1, JSON.stringify(c));
    }

    const buttons = page.locator(".ves-doc-item").filter({ has: page.locator(".ves-pill", { hasText: "Moved or removed" }) }).locator("button", { hasText: "Copy path" });
    assert.equal(await buttons.count(), 2);
    await page.evaluate(() => {
      window.zzTapped = 0;
      document.addEventListener("click", (e) => { if (e.target.closest("[data-ves-copy-path]")) window.zzTapped++; });
    });
    for (let i = 0; i < 2; i++) {
      const b = buttons.nth(i);
      await b.scrollIntoViewIfNeeded();
      assert.ok(await b.isVisible());
      const hit = await b.evaluate(el => {
        const r = el.getBoundingClientRect();
        const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
        return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, reachable: top === el || el.contains(top) };
      });
      assert.ok(hit.reachable && hit.left >= 0 && hit.right <= 375 && hit.top >= 0 && hit.bottom <= 812, JSON.stringify(hit));
      await b.tap();
    }
    assert.equal(await page.evaluate(() => window.zzTapped), 2);
  } finally {
    await browser.close();
  }
});
