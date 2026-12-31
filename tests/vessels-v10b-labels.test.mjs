// Vessels V10b UI tests: "Inactive" text label in search results and on the detail page,
// "Moved or removed" label on flagged documents, Copy path kept, flagged documents after current ones.
// Synthetic ZZ fixtures only.
import test from "node:test";
import assert from "node:assert/strict";
import { renderVesselResultsHtml } from "../src/vessels.js";
import { renderVesselDetailHtml } from "../src/vessel-detail.js";

const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

const row = (key, tier, active) => ({
  vessel_id: "00000000-0000-4000-8000-0000000000" + key.slice(-2),
  vessel_key: key, name: "ZZ " + key, level: "vessel", is_dropped: false,
  hull_no: null, builder: null, last_contact: null, match_tier: tier, match_kind: "name",
  matched_on: "name", original_value: null, score: 1, is_suggestion: tier !== "exact", is_active: active,
});

test("V10b: search results show a text Inactive label only on inactive vessels", () => {
  const html = renderVesselResultsHtml("results", "zz", [
    row("ZZ-01", "exact", true),
    row("ZZ-02", "exact", false),
    row("ZZ-03", "did_you_mean", false),
  ], esc);
  const items = html.split("<li>").slice(1);
  assert.equal(items.length, 3);
  assert.ok(!items[0].includes(">Inactive<"), "active vessel must not be labelled");
  assert.ok(items[1].includes('<span class="ves-pill">Inactive</span>'), "inactive exact hit labelled");
  assert.ok(items[2].includes('<span class="ves-pill">Inactive</span>'), "inactive suggestion labelled");
});

test("V10b: search results keep the server order, inactive after active within a tier", () => {
  const html = renderVesselResultsHtml("results", "zz", [
    row("ZZ-01", "exact", true),
    row("ZZ-04", "exact", true),
    row("ZZ-02", "exact", false),
  ], esc);
  assert.ok(html.indexOf("ZZ-01") < html.indexOf("ZZ-04"));
  assert.ok(html.indexOf("ZZ-04") < html.indexOf("ZZ-02"));
});

test("V10b: rows without is_active (older SQL) show no Inactive label", () => {
  const r = row("ZZ-05", "exact", undefined);
  delete r.is_active;
  const html = renderVesselResultsHtml("results", "zz", [r], esc);
  assert.ok(!html.includes(">Inactive<"));
});

const detail = (docs, active = true) => ({
  vessel: { id: "00000000-0000-4000-8000-000000000001", vessel_key: "ZZ-01", name: "ZZ One", level: "vessel", is_active: active, is_dropped: false },
  documents: docs,
  documents_total: docs.length,
  document_count: docs.length,
  sharepoint_base_url: "https://inmarsystems.sharepoint.com",
  sharepoint_library_map: [{ prefix: "ZZ Library", site_path: "sites/ZZSiteA", library_segment: "ZZ Shared A" }],
});

test("V10b: detail page labels flagged documents Moved or removed, keeps Copy path, labels the link", () => {
  const html = renderVesselDetailHtml(detail([
    { id: "d1", doc_kind: "quote", title: "ZZ Current", path: "ZZ Library/Quotes/ZZ-A.pdf", doc_date: "2026-05-01", moved_or_removed: false, missing_since_batch: null },
    { id: "d2", doc_kind: "quote", title: "ZZ Gone", path: "ZZ Library/Quotes/ZZ-B.pdf", doc_date: "2026-06-01", moved_or_removed: true, missing_since_batch: "bbbbbbbb-0000-4000-8000-000000000002" },
  ]), {}, esc);
  const items = html.split('<li class="ves-doc-item">').slice(1);
  assert.equal(items.length, 2);
  assert.ok(items[0].includes("ZZ Current"));
  assert.ok(!items[0].includes("Moved or removed"));
  assert.ok(items[1].includes("ZZ Gone"), "flagged document sorted after current one");
  assert.ok(items[1].includes('<span class="ves-pill">Moved or removed</span>'));
  assert.ok(items[1].includes(">Copy path</button>"), "Copy path kept on flagged document");
  assert.ok(items[1].includes("Open in SharePoint (moved or removed)"));
  assert.ok(!items[0].includes("(moved or removed)"));
});

test("V10b: detail page shows the Inactive text label for an inactive vessel", () => {
  const html = renderVesselDetailHtml(detail([], false), {}, esc);
  assert.ok(html.includes('<span class="ves-pill">Inactive</span>'));
  const active = renderVesselDetailHtml(detail([], true), {}, esc);
  assert.ok(!active.includes(">Inactive<"));
});
