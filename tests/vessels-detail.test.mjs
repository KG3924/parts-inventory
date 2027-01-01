// Vessels V7 detail page UI tests (synthetic ZZ fixtures, stubbed Supabase RPC).
import test from "node:test";
import assert from "node:assert/strict";
import {
  DETAIL_PAGE_SIZE,
  groupEquipmentByBrand,
  renderVesselDetailHtml,
  formatRecordConfidence,
  formatBrandConfidence,
  formatContactBasis,
  isDetailSqlMissing
} from "../src/vessel-detail.js";
import { VESSEL_DEBOUNCE_MS, installVessels, vesselsMarkup } from "../src/vessels.js";
import { installCustomers } from "../src/customers.js";

function makeElement(tag, id, attrs = {}) {
  const listeners = new Map();
  return {
    tagName: String(tag || "div").toUpperCase(),
    id: id || "",
    hidden: Boolean(attrs.hidden),
    disabled: false,
    value: "",
    textContent: "",
    dataset: {},
    attrs: { ...attrs },
    _innerHTML: "",
    set innerHTML(v) { this._innerHTML = String(v || ""); },
    get innerHTML() { return this._innerHTML; },
    setAttribute(k, v) { this.attrs[k] = String(v); },
    getAttribute(k) { return this.attrs[k] ?? null; },
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    dispatch(type, ev = {}) {
      for (const fn of (listeners.get(type) || [])) fn(ev);
    },
    querySelectorAll() { return []; },
    blur() {},
    focus() {},
    closest(sel) {
      if (sel === "#" + this.id) return this;
      if (sel === "a.ves-hit" && this.tagName === "A") return this;
      if (sel === "button[data-ves-expand]" && this.dataset && this.dataset.vesExpand) return this;
      if (sel === "a[data-ves-open-id]" && this.dataset && this.dataset.vesOpenId) return this;
      return null;
    }
  };
}

function installDomStub() {
  const byId = new Map();
  const panel = makeElement("div", "customers");
  Object.defineProperty(panel, "innerHTML", {
    set(html) {
      panel._innerHTML = String(html || "");
      const re = new RegExp('<([a-z0-9-]+)([^>]*?)\\bid="([^"]+)"([^>]*)>', "gi");
      let m;
      while ((m = re.exec(panel._innerHTML)) !== null) {
        const attrsStr = (m[2] || "") + " " + (m[4] || "");
        const hidden = new RegExp("\\bhidden\\b", "i").test(attrsStr);
        byId.set(m[3], makeElement(m[1], m[3], { hidden }));
      }
    },
    get() { return panel._innerHTML; }
  });
  byId.set("customers", panel);
  globalThis.document = { getElementById: id => byId.get(id) || null };
  globalThis.window = {
    scrollTo() {},
    InmarShop: {
      escapeHtml(s) {
        return String(s == null ? "" : s)
          .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
          .replace(/"/g, "&quot;").replace(/'/g, "&#39;");
      },
      currentUser: () => "ZZ Test Staff",
      requireUser: () => true,
      showStatus() {},
      plainDbError: () => "Error",
      supabaseClient: { rpc: async () => ({ data: [], error: null }) }
    }
  };
  return { byId, panel };
}

test("equipment grouping sorts largest brand first, puts Non-equipment last, and formats confidence in words", () => {
  assert.equal(formatRecordConfidence("high"), "High");
  assert.equal(formatRecordConfidence("medium"), "Medium");
  assert.equal(formatRecordConfidence("low"), "Low");
  assert.equal(formatBrandConfidence("high"), "Brand: confirmed");
  assert.equal(formatBrandConfidence("medium"), "Brand: likely");
  assert.equal(formatBrandConfidence("low"), "Brand: guessed");
  assert.equal(formatContactBasis("document or email date"), "from a document or email");
  assert.equal(formatContactBasis("folder modified date only"), "folder date only");

  const rows = [
    { brand_manufacturer: "ZZ Small", record_type: "equipment", doc_date: "2026-01-01", model_or_part_no: "P1" },
    { brand_manufacturer: "ZZ Big", record_type: "equipment", doc_date: "2026-05-01", model_or_part_no: "P2" },
    { brand_manufacturer: "ZZ Big", record_type: "equipment", doc_date: "2026-09-30", model_or_part_no: "P3" },
    { brand_manufacturer: "ZZ Big", record_type: "non-equipment", doc_date: "2026-10-01", model_or_part_no: "FREIGHT" }
  ];
  const groups = groupEquipmentByBrand(rows);
  assert.deepEqual(groups.map(g => g.brand), ["ZZ Big", "ZZ Small", "Non-equipment"]);
  assert.equal(groups[0].count, 2);
  assert.equal(groups[0].lastDate, "2026-09-30");
  assert.equal(groups[2].isNonEquip, true);
});

test("renderVesselDetailHtml escapes untrusted text, renders all V7 sections, pages 25+ items, and handles redirects and not-found", () => {
  const notFound = renderVesselDetailHtml({ found: false });
  assert.ok(notFound.includes("Vessel not found"));

  const manyEquip = Array.from({ length: 30 }, (_, i) => ({
    brand_manufacturer: "ZZ Brand",
    product_family: "Wipers",
    brand_confidence: "high",
    record_type: "equipment",
    model_or_part_no: "ZZ-P-" + i,
    qty: "1",
    doc_date: "2026-09-30",
    doc_type: "quote",
    doc_number: "ZZ-Q-" + i,
    shared_document_vessels: i === 0 ? 2 : null
  }));
  const payload = {
    found: true,
    redirected_from: { id: "old-id", vessel_key: "ZZ-OLD", name: "ZZ <script>Old</script>" },
    vessel: {
      id: "new-id",
      vessel_key: "ZZ-NEW",
      name: "ZZ <img src=x onerror=alert(1)> Vessel",
      level: "vessel",
      is_dropped: false,
      hull_no: "140",
      class_type: "Tug",
      builder: "ZZ Yard",
      confidence: "high",
      last_contact: "2026-09-30",
      last_contact_basis: "document or email date"
    },
    aliases: [{ alias: "ZZ <b>Alias</b>" }],
    parent_platforms: [{ platform_code: "FRC", platform_id: "p1", platform_key: "ZZ-FRC", platform_name: "FRC", platform_level: "class", relation: "class" }],
    members: [],
    members_total: 0,
    equipment: manyEquip,
    equipment_total: 30,
    refs: [{ ref_type: "ffs_order", ref_value: "ZZ105024", company: "Solutions" }],
    refs_total: 1,
    orgs: [{ org_name: "ZZ Marine", role: "operator", doc_count: 3 }],
    contacts: [{ contact_text: "ZZ Pat (ZZ Marine)" }],
    possible_duplicates: [{ other_id: "d1", other_key: "ZZ-DUP", other_name: "ZZ Dup Vessel", decision: null, reason: "shared hull" }],
    redirects: [{ old_key: "ZZ-OLD-KEY", action: "rename" }],
    suggested_vessels: [],
    document_count: 5
  };

  const html = renderVesselDetailHtml(payload, { expanded: {} });
  // XSS escaping check: raw <script> or <img must never appear
  assert.equal(html.includes("<script>"), false);
  assert.equal(html.includes("<img "), false);
  assert.ok(html.includes("&lt;script&gt;Old&lt;/script&gt;"));
  assert.ok(html.includes("Redirected from merged entry"));
  assert.ok(html.includes("Record confidence: High"));
  assert.ok(html.includes("from a document or email"));
  assert.ok(html.includes("Possible duplicate:"));
  assert.ok(html.includes("(not reviewed)"));
  assert.ok(html.includes("ZZ Brand · 30 items · last 2026-09-30"));
  assert.ok(html.includes("Brand: confirmed"));
  assert.ok(html.includes("Shared document"));
  assert.ok(html.includes("Show all 30"));
  assert.equal(html.includes("ZZ-P-29"), false);
  assert.ok(html.includes("ZZ105024"));
  assert.ok(html.includes("ZZ Pat (ZZ Marine)"));
  assert.ok(html.includes("Documents (5)"));

  const htmlExpanded = renderVesselDetailHtml(payload, { expanded: { "brand:0": true } });
  assert.ok(htmlExpanded.includes("ZZ-P-29"));
  assert.equal(htmlExpanded.includes("Show all 30"), false);
});

test("interactive detail flow handles vessel_detail RPC, not-found, redirect, Back keeping search text and focus, and non-staff NULL", async () => {
  const { byId } = installDomStub();
  installCustomers();
  byId.get("cust-open-vessels").dispatch("click");
  let focused = null;
  for (const el of byId.values()) el.focus = () => { focused = el; };

  const input = byId.get("ves-search");
  const results = byId.get("ves-results");
  const detailTitle = byId.get("ves-detail-title");
  const detailBody = byId.get("ves-detail-body");
  const wait = ms => new Promise(r => setTimeout(r, ms));

  const searchRow = {
    vessel_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1",
    vessel_key: "ZZ-V7-OLD",
    name: "ZZ Old",
    level: "vessel",
    match_tier: "exact",
    match_kind: "name_exact",
    matched_on: "Matched on vessel name: ZZ Old",
    original_value: "ZZ Old",
    is_suggestion: false
  };

  window.InmarShop.supabaseClient.rpc = async (fn, args) => {
    if (fn === "vessel_search") return { data: [searchRow], error: null };
    if (fn === "vessel_detail") {
      return {
        data: {
          found: true,
          redirected_from: { id: args.p_vessel_id, vessel_key: "ZZ-V7-OLD", name: "ZZ Old" },
          vessel: { id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2", vessel_key: "ZZ-V7-TARGET", name: "ZZ Target", level: "vessel", confidence: "medium" },
          aliases: [], parent_platforms: [], members: [], members_total: 0,
          equipment: [], equipment_total: 0, refs: [], refs_total: 0,
          orgs: [], contacts: [], possible_duplicates: [], redirects: [], suggested_vessels: [], document_count: 0
        },
        error: null
      };
    }
    return { data: null, error: null };
  };

  input.value = "ZZ Old";
  input.dispatch("input");
  await wait(VESSEL_DEBOUNCE_MS + 40);

  const hit = makeElement("a", "");
  hit.dataset.vesI = "0";
  hit.focus = () => { focused = hit; };
  results.contains = el => el === hit;
  results.dispatch("click", { target: hit, preventDefault() {} });
  await wait(20);

  assert.equal(focused, detailTitle);
  assert.equal(detailTitle.textContent, "ZZ Target");
  assert.ok(detailBody.innerHTML.includes("Redirected from merged entry"));
  assert.ok(detailBody.innerHTML.includes("ZZ-V7-TARGET"));

  // Back returns to search with query text and focus preserved
  byId.get("ves-detail-back").dispatch("click");
  assert.equal(byId.get("ves-search-view").hidden, false);
  assert.equal(byId.get("ves-detail-view").hidden, true);
  assert.equal(input.value, "ZZ Old");
  assert.equal(focused, hit);

  // Non-staff receives NULL -> renders nothing
  window.InmarShop.supabaseClient.rpc = async () => ({ data: null, error: null });
  results.dispatch("click", { target: hit, preventDefault() {} });
  await wait(20);
  assert.equal(detailBody.innerHTML, "");


  // Generic errors must not trigger the pre-migration fallback.
  for (const error of [
    { code: "42501", message: "permission denied; related code 42883" },
    { message: "Network error: could not find the function public.vessel_detail" },
    { message: "Network error", details: "PGRST202 42883" },
    { code: "42501", message: "permission denied", details: "42883" }
  ]) {
    assert.equal(isDetailSqlMissing(error), false);
    window.InmarShop.supabaseClient.rpc = async () => ({ data: null, error });
    results.dispatch("click", { target: hit, preventDefault() {} });
    await wait(20);
    assert.ok(detailBody.innerHTML.includes("Couldn't load vessel details — try again.") ||
              detailBody.innerHTML.includes("Couldn&#39;t load vessel details — try again."));
    assert.ok(detailBody.innerHTML.includes("Try again"));
    assert.equal(detailBody.innerHTML.includes("Vessels V7 SQL step"), false);
    assert.equal(detailBody.innerHTML.includes("ZZ-V7-OLD"), false);
  }
  assert.equal(isDetailSqlMissing({ code: "PGRST202" }), true);
  assert.equal(isDetailSqlMissing({ code: "42883" }), true);

  window.InmarShop.supabaseClient.rpc = async () => ({ data: null, error: null });
  results.dispatch("click", { target: hit, preventDefault() {} });
  await wait(20);
  assert.equal(detailTitle.textContent, "Not available");
  assert.equal(detailBody.innerHTML, "");

  window.InmarShop.supabaseClient.rpc = async () => ({
    data: {
      found: true,
      redirect_incomplete: true,
      redirected_from: { id: searchRow.vessel_id, vessel_key: "ZZ-V7-OLD", name: "ZZ Old" },
      vessel: { id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2", vessel_key: "ZZ-V7-MID", name: "ZZ Middle", level: "vessel" }
    },
    error: null
  });
  results.dispatch("click", { target: hit, preventDefault() {} });
  await wait(20);
  assert.ok(detailBody.innerHTML.includes("This record was merged, but its final target could not be resolved."));
  assert.equal(detailBody.innerHTML.includes("Redirected from merged entry"), false);

  // SQL not installed -> graceful fallback to V6 search row metadata
  window.InmarShop.supabaseClient.rpc = async () => ({ data: null, error: { code: "PGRST202", message: "Could not find the function public.vessel_detail" } });
  results.dispatch("click", { target: hit, preventDefault() {} });
  await wait(20);
  assert.ok(detailBody.innerHTML.includes("ZZ-V7-OLD"));
  assert.ok(detailBody.innerHTML.includes("Vessels V7 SQL step"));
});

test("detail renders truncated references and unresolved redirects", () => {
  const base = { found: true, vessel: { id: "zz", name: "ZZ Vessel", level: "vessel" } };
  const refs = Array.from({ length: 200 }, (_, i) => ({ ref_type: "other", ref_value: "ZZ-R-" + i }));
  for (const expanded of [{}, { refs: true }]) {
    const html = renderVesselDetailHtml({ ...base, refs, refs_total: 503 }, { expanded });
    assert.ok(html.includes("Showing 200 of 503 references."));
  }
  const full = renderVesselDetailHtml({ ...base, refs: refs.slice(0, 2), refs_total: 2 });
  assert.equal(full.includes("of 2 references."), false);
  assert.equal(full.includes("final target could not be resolved"), false);

  const notice = "This record was merged, but its final target could not be resolved.";
  assert.ok(renderVesselDetailHtml({ ...base, redirect_incomplete: true }).includes(notice));
  assert.ok(renderVesselDetailHtml({ found: false, redirect_incomplete: true }).includes(notice));
  assert.equal(renderVesselDetailHtml({ ...base, redirect_incomplete: false }).includes(notice), false);
});

import { buildSharePointUrl, outlookSearchText } from "../src/vessel-detail.js";

const ZZ_BASE = "https://inmarsystems.sharepoint.com";
const ZZ_MAP = [
  { prefix: "ZZ Library", site_path: "sites/ZZSiteA", library_segment: "ZZ Shared A" },
  { prefix: "ZZ Second Library", site_path: "sites/ZZSiteB", library_segment: "ZZ Shared B" }
];

function docPayload(extra) {
  return {
    found: true,
    vessel: { id: "zz", name: "ZZ Vessel", level: "vessel" },
    document_count: 4,
    documents_total: 4,
    sharepoint_base_url: ZZ_BASE,
    sharepoint_library_map: ZZ_MAP,
    documents: [
      { id: "d1", doc_kind: "quote", doc_number: "ZZ-Q-1", title: "ZZ Quote <b>One</b>", doc_date: "2026-09-30", library: "ZZ Library", path: "ZZ Library/Quotes/ZZ Quote #1 & more.pdf", link_sources: ["import"] },
      { id: "d2", doc_kind: "email", title: "ZZ Saved email", doc_date: "2026-09-01", path: "ZZ Library/Mail/ZZ saved.msg", link_sources: ["import"] },
      { id: "d3", doc_kind: "outlook_only", title: "ZZ Outlook subject", doc_date: "2026-08-01", sender_company: "ZZ Sender Co", summary: "ZZ summary", mailbox: "ZZ mailbox", link_sources: ["import"] },
      { id: "d4", doc_kind: "archive_record", title: "ZZ Archive", doc_date: null, path: null, link_sources: ["archive"] }
    ],
    ...extra
  };
}

test("documents list renders kinds, links, Outlook-only records, and escapes values", () => {
  const html = renderVesselDetailHtml(docPayload({}));
  assert.ok(html.includes("Quotes (1)"));
  assert.ok(html.includes("Saved emails (1)"));
  assert.ok(html.includes("Outlook emails (1)"));
  assert.ok(html.includes("Other files (1)"));
  assert.ok(html.includes("Open in SharePoint"));
  assert.ok(html.includes('rel="noopener noreferrer"'));
  assert.ok(html.includes('target="_blank"'));
  assert.ok(html.includes("ZZ%20Quote%20%231%20%26%20more.pdf"));
  assert.equal(html.includes("<b>One</b>"), false);
  assert.ok(html.includes("&lt;b&gt;One&lt;/b&gt;"));
  assert.ok(html.includes("Sender company: ZZ Sender Co"));
  assert.equal(html.includes("Outlook email record. Not a file link."), false);
  assert.ok(html.includes("Search in Outlook"));
  assert.ok(html.includes("Summary: ZZ summary"));
  assert.ok(html.includes("No file link. Archive record only."));
  assert.ok(html.includes("Copy path"));
  assert.equal(/href="javascript:/i.test(html), false);
});

test("null base, null path, and malicious paths stay plain text", () => {
  const noBase = renderVesselDetailHtml(docPayload({ sharepoint_base_url: null }));
  assert.ok(noBase.includes("Link not set up yet"));
  assert.equal(noBase.includes("Open in SharePoint"), false);
  assert.ok(noBase.includes("ZZ Library/Quotes/ZZ Quote #1 &amp; more.pdf"));

  assert.equal(buildSharePointUrl(null, "ZZ Library/a.pdf", ZZ_MAP), null);
  assert.equal(buildSharePointUrl(ZZ_BASE, null, ZZ_MAP), null);
  assert.equal(buildSharePointUrl("http://inmarsystems.sharepoint.com", "ZZ Library/a.pdf", ZZ_MAP), null);
  assert.equal(buildSharePointUrl("javascript:alert(1)", "ZZ Library/a.pdf", ZZ_MAP), null);
  assert.equal(buildSharePointUrl(ZZ_BASE, "javascript:alert(1)", ZZ_MAP), null);
  assert.equal(buildSharePointUrl(ZZ_BASE, "../secret.pdf", ZZ_MAP), null);
  assert.equal(buildSharePointUrl(ZZ_BASE, "ZZ Library/../../secret.pdf", ZZ_MAP), null);
  assert.equal(buildSharePointUrl(ZZ_BASE, "//evil.example.test/x", ZZ_MAP), null);

  const bad = docPayload({});
  bad.documents = [
    { id: "b1", doc_kind: "quote", title: "ZZ Bad", path: "javascript:alert(1)", link_sources: ["import"] },
    { id: "b2", doc_kind: "drawing", title: "ZZ Up", path: "../ZZ/secret.pdf", link_sources: ["import"] }
  ];
  const html = renderVesselDetailHtml(bad);
  assert.equal(html.includes("Open in SharePoint"), false);
  assert.equal(/href="javascript:/i.test(html), false);
  assert.equal(html.includes("Link not set up yet"), false);
  assert.equal((html.match(/Link unavailable/g) || []).length, 2);
  assert.ok(html.includes("javascript:alert(1)"));
});

test("document groups page at 25 and note a server cap", () => {
  const docs = Array.from({ length: 30 }, (_, i) => ({
    id: "q" + i,
    doc_kind: "quote",
    title: "ZZ Quote " + i,
    doc_date: "2026-01-01",
    path: "ZZ Library/q" + i + ".pdf",
    link_sources: ["import"]
  }));
  const html = renderVesselDetailHtml(docPayload({ documents: docs, documents_total: 30, document_count: 30 }));
  assert.ok(html.includes("Show all 30"));
  assert.equal(html.includes("ZZ Quote 29"), false);
  const all = renderVesselDetailHtml(docPayload({ documents: docs, documents_total: 30, document_count: 30 }), { expanded: { "docs:quote": true } });
  assert.ok(all.includes("ZZ Quote 29"));
  const capped = renderVesselDetailHtml(docPayload({ documents: docs, documents_total: 640, document_count: 640 }));
  assert.ok(capped.includes("Showing 30 of 640 documents."));
});

test("before V8 SQL, documents stay count-only", () => {
  const html = renderVesselDetailHtml({ found: true, vessel: { id: "zz", name: "ZZ Vessel" }, document_count: 5 });
  assert.ok(html.includes("Documents (5)"));
  assert.ok(html.includes("Document list appears once the Vessels V8 SQL step is applied."));
});

test("unpaired surrogate in a document path renders plain text and Link unavailable", () => {
  const badPath = "ZZ Library/ZZ <bad> \uD800.pdf";
  assert.equal(buildSharePointUrl(ZZ_BASE, badPath, ZZ_MAP), null);
  const payload = docPayload({
    documents: [
      { id: "s1", doc_kind: "quote", title: "ZZ Broken path", path: badPath, link_sources: ["import"] },
      { id: "s2", doc_kind: "quote", title: "ZZ Good path", path: "ZZ Library/good.pdf", link_sources: ["import"] }
    ],
    documents_total: 2,
    document_count: 2
  });
  let html;
  assert.doesNotThrow(() => { html = renderVesselDetailHtml(payload); });
  assert.ok(html.includes("ZZ Library/ZZ &lt;bad&gt; \uD800.pdf"));
  assert.ok(html.includes("Link unavailable"));
  assert.equal(html.includes("Link not set up yet"), false);
  assert.equal((html.match(/Open in SharePoint/g) || []).length, 1);
});

test("library prefixes map to separate sites; unknown, ambiguous, and wrong-host links stay copyable text", () => {
  const a = buildSharePointUrl(ZZ_BASE, "ZZ Library/ZZ Folder/a #1.pdf", ZZ_MAP);
  const b = buildSharePointUrl(ZZ_BASE, "ZZ Second Library/ZZ Folder/b.pdf", ZZ_MAP);
  assert.equal(a, "https://inmarsystems.sharepoint.com/sites/ZZSiteA/ZZ%20Shared%20A/ZZ%20Folder/a%20%231.pdf");
  assert.equal(b, "https://inmarsystems.sharepoint.com/sites/ZZSiteB/ZZ%20Shared%20B/ZZ%20Folder/b.pdf");

  for (const wrong of [
    "https://other.example.test",
    "https://inmarsystems.sharepoint.com.evil.example.test",
    "https://other.inmarsystems.sharepoint.com",
    "http://inmarsystems.sharepoint.com",
    "https://user@inmarsystems.sharepoint.com",
    "https://inmarsystems.sharepoint.com:443",
    "https://inmarsystems.sharepoint.com?x=1",
    "https://inmarsystems.sharepoint.com#x",
    "https://inmarsystems.sharepoint.com/sites/ZZSiteA"
  ]) {
    assert.equal(buildSharePointUrl(wrong, "ZZ Library/a.pdf", ZZ_MAP), null, wrong);
  }

  const renderOne = (path, mapping = ZZ_MAP, base = ZZ_BASE) => renderVesselDetailHtml(docPayload({
    documents: [{ id: "x", doc_kind: "quote", title: "ZZ Doc", path, link_sources: ["import"] }],
    documents_total: 1, document_count: 1,
    sharepoint_library_map: mapping, sharepoint_base_url: base
  }));
  assert.ok(renderOne("ZZ Library/a.pdf").includes("/sites/ZZSiteA/"));
  assert.ok(renderOne("ZZ Second Library/a.pdf").includes("/sites/ZZSiteB/"));
  for (const html of [
    renderOne("ZZ Unknown Library/a.pdf"),
    renderOne("ZZ Library/a.pdf", [...ZZ_MAP, { ...ZZ_MAP[0], site_path: "sites/ZZSiteB" }]),
    renderOne("ZZ Library/a.pdf", [{ ...ZZ_MAP[0], library_segment: null }]),
    renderOne("ZZ Library/a.pdf", null),
    renderOne("ZZ Library/a.pdf", ZZ_MAP, "https://other.example.test")
  ]) {
    assert.equal(html.includes("Open in SharePoint"), false);
    assert.ok(html.includes("Link unavailable"));
    assert.ok(html.includes("Copy path"));
    assert.equal(html.includes("Link not set up yet"), false);
  }
});

function documentAnchors(html) {
  return [...html.matchAll(/<a\b([^>]*)>([\s\S]*?)<\/a>/g)]
    .filter(m => /class="ves-doc-link tap"/.test(m[1]) && !m[2].includes("Search in Outlook"))
    .map(m => {
      const attrs = {};
      for (const a of m[1].matchAll(/([\w-]+)="([^"]*)"/g)) attrs[a[1]] = a[2];
      return attrs;
    });
}

const ZZ_IOS_HINT = "On iPhone, if a document opens to a blank page, tap Copy link and paste it into Safari, or tap the Safari button in that window.";

test("two consecutive document taps keep independent native links and Copy path", async () => {
  const { byId, panel } = installDomStub();
  panel.innerHTML = vesselsMarkup;
  const payload = docPayload({
    documents: [
      { id: "d1", doc_kind: "quote", title: "ZZ First", path: "ZZ Library/ZZ first.pdf" },
      { id: "d2", doc_kind: "quote", title: "ZZ Second", path: "ZZ Second Library/ZZ second.pdf" }
    ],
    documents_total: 2,
    document_count: 2
  });
  let opened = 0;
  window.open = () => { opened++; return null; };
  const copied = [];
  const oldNavigator = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  Object.defineProperty(globalThis, "navigator", {
    configurable: true,
    value: { clipboard: { writeText: async value => { copied.push(value); } } }
  });
  try {
    window.InmarShop.supabaseClient.rpc = async fn => {
      if (fn === "vessel_search") return { data: [{ vessel_id: "zz", vessel_key: "ZZ-1", name: "ZZ Vessel" }], error: null };
      if (fn === "vessel_detail") return { data: payload, error: null };
      return { data: null, error: null };
    };
    installVessels();
    const wait = ms => new Promise(r => setTimeout(r, ms));
    const input = byId.get("ves-search");
    input.value = "ZZ";
    input.dispatch("input");
    await wait(VESSEL_DEBOUNCE_MS + 40);
    const hit = makeElement("a", "");
    hit.dataset.vesI = "0";
    byId.get("ves-results").contains = el => el === hit;
    byId.get("ves-results").dispatch("click", { target: hit, preventDefault() {} });
    await wait(20);

    const body = byId.get("ves-detail-body");
    const initial = body.innerHTML;
    const anchors = documentAnchors(initial);
    assert.equal(anchors.length, 2);
    const expected = [
      "https://inmarsystems.sharepoint.com/sites/ZZSiteA/ZZ%20Shared%20A/ZZ%20first.pdf",
      "https://inmarsystems.sharepoint.com/sites/ZZSiteB/ZZ%20Shared%20B/ZZ%20second.pdf"
    ];
    for (let i = 0; i < anchors.length; i++) {
      const attrs = anchors[i];
      assert.deepEqual(Object.keys(attrs).sort(), ["class", "href", "rel", "target"]);
      assert.equal(attrs.href, expected[i]);
      assert.equal(attrs.target, "_blank");
      assert.equal(attrs.rel, "noopener noreferrer");

      const link = makeElement("a", "");
      let prevented = false;
      link.closest = sel => sel === "a.ves-doc-link" || sel === "a" || sel === "a[href]" ? link : null;
      body.dispatch("click", { target: link, defaultPrevented: false, preventDefault() { prevented = true; } });
      assert.equal(prevented, false);
      assert.equal(body.innerHTML, initial);
    }
    assert.equal(opened, 0);

    const copies = [...body.innerHTML.matchAll(/data-ves-copy-path="([^"]*)"/g)].map(m => m[1]);
    assert.deepEqual(copies, payload.documents.map(d => d.path));
    for (const path of copies) {
      const button = makeElement("button", "");
      button.dataset.vesCopyPath = path;
      button.closest = sel => sel === "button[data-ves-copy-path]" ? button : null;
      body.dispatch("click", { target: button, preventDefault() {} });
    }
    await wait(0);
    assert.deepEqual(copied, copies);
  } finally {
    if (oldNavigator) Object.defineProperty(globalThis, "navigator", oldNavigator);
    else delete globalThis.navigator;
  }
});

test("iPhone document hint appears once only in a home-screen app", () => {
  const oldWindow = Object.getOwnPropertyDescriptor(globalThis, "window");
  const oldNavigator = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  const render = (standaloneMedia, standaloneNavigator) => {
    globalThis.window = {
      matchMedia(query) {
        assert.equal(query, "(display-mode: standalone)");
        return { matches: standaloneMedia };
      }
    };
    Object.defineProperty(globalThis, "navigator", {
      configurable: true,
      value: { standalone: standaloneNavigator, userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)" }
    });
    return renderVesselDetailHtml(docPayload({}));
  };
  try {
    const normal = render(false, false);
    assert.equal(normal.includes(ZZ_IOS_HINT), false);
    assert.equal(render(false, undefined).includes(ZZ_IOS_HINT), false);
    for (const html of [render(true, false), render(false, true), render(true, true)]) {
      assert.equal(html.split(ZZ_IOS_HINT).length - 1, 1);
      assert.ok(html.indexOf(ZZ_IOS_HINT) < html.indexOf("<ul"));
      assert.deepEqual(documentAnchors(html), documentAnchors(normal));
      assert.ok(html.includes("Copy path"));
    }
    assert.equal(
      renderVesselDetailHtml(docPayload({ sharepoint_base_url: null })).includes(ZZ_IOS_HINT),
      false
    );
    // V9-5: iOS standalone hint also counts saved_document paths on Outlook rows
    const outlookOnlyWithSaved = docPayload({
      documents: [{
        id: "zz-o-ios",
        doc_kind: "outlook_only",
        title: "ZZ Outlook",
        saved_document: { id: "zz-s-ios", doc_kind: "email", title: "ZZ Saved", path: "ZZ Library/Mail/ZZ.msg" }
      }],
      documents_total: 1,
      document_count: 1
    });
    assert.equal(renderVesselDetailHtml(outlookOnlyWithSaved).includes(ZZ_IOS_HINT), true);
  } finally {
    if (oldWindow) Object.defineProperty(globalThis, "window", oldWindow);
    else delete globalThis.window;
    if (oldNavigator) Object.defineProperty(globalThis, "navigator", oldNavigator);
    else delete globalThis.navigator;
  }
});

import { isValidSharePointLibraryMap } from "../src/vessel-detail.js";

test("SharePoint library mapping validation rejects unsafe entries on the client", () => {
  const good = { prefix: "ZZ Alpha - Documents", site_path: "sites/zzalpha", library_segment: "ZZ Shared Documents" };
  const second = { prefix: "ZZ Beta - Documents", site_path: "sites/zzbeta", library_segment: "ZZ Shared Documents" };
  const path = "ZZ Alpha - Documents/ZZ file.pdf";
  assert.equal(isValidSharePointLibraryMap([good, second]), true);
  assert.equal(buildSharePointUrl(ZZ_BASE, path, [good, second]),
    ZZ_BASE + "/sites/zzalpha/ZZ%20Shared%20Documents/ZZ%20file.pdf");
  assert.equal(isValidSharePointLibraryMap(null), true);
  assert.equal(isValidSharePointLibraryMap([]), true);
  assert.equal(isValidSharePointLibraryMap([{ ...good, library_segment: null }]), true);

  const many = n => [good, ...Array.from({ length: n - 1 }, (_, i) => ({ ...second, prefix: "ZZ Library " + i }))];
  assert.equal(isValidSharePointLibraryMap(many(50)), true);

  const invalid = {
    "duplicate prefix": [good, { ...second, prefix: "zz alpha - documents" }],
    "backslash in prefix": [good, { ...second, prefix: "ZZ\\Beta" }],
    "dot prefix": [good, { ...second, prefix: "." }],
    "dotdot prefix": [good, { ...second, prefix: ".." }],
    "leading space prefix": [good, { ...second, prefix: " ZZ Beta" }],
    "trailing space prefix": [good, { ...second, prefix: "ZZ Beta " }],
    "scheme-like colon prefix": [good, { ...second, prefix: "http:ZZ" }],
    "slash in prefix": [good, { ...second, prefix: "ZZ/Beta" }],
    "extra key": [good, { ...second, extra: "ZZ" }],
    "too many entries": many(51)
  };
  for (const field of ["prefix", "library_segment"]) {
    for (const ch of ["\n", "\r", "\t", "\u0000", "\u001f", "\u007f", "\u0085", "\u009f", "\u2028", "\u2029"]) {
      invalid[field + " control " + ch.charCodeAt(0)] = [good, { ...second, [field]: "ZZ" + ch + "Other" }];
    }
    for (const blank of ["", " ", "\u00a0", "\u1680", "\u2003", "\u202f", "\u205f", "\u3000", "\ufeff"]) {
      invalid[field + " blank " + JSON.stringify(blank)] = [good, { ...second, [field]: blank }];
    }
  }
  for (const [name, mapping] of Object.entries(invalid)) {
    assert.equal(isValidSharePointLibraryMap(mapping), false, name);
    assert.equal(buildSharePointUrl(ZZ_BASE, path, mapping), null, name);
  }
});

test("Copy link appears only for safe document links", () => {
  const payload = docPayload({});
  const html = renderVesselDetailHtml(payload);
  const copies = [...html.matchAll(/data-ves-copy-link="([^"]*)">Copy link<\/button>/g)].map(m => m[1]);
  assert.deepEqual(copies, documentAnchors(html).map(a => a.href));
  assert.equal(copies.length, 2);
  for (const a of documentAnchors(html)) assert.equal(a.rel, "noopener noreferrer");

  for (const extra of [
    { sharepoint_base_url: null },
    { sharepoint_base_url: "https://other.example.test" },
    { sharepoint_library_map: null },
    { documents: [{ id: "x", doc_kind: "quote", path: "ZZ Unknown/ZZ file.pdf" }] },
    { documents: [{ id: "x", doc_kind: "quote", path: "../ZZ file.pdf" }] },
    { documents: [{ id: "x", doc_kind: "outlook_only", path: "ZZ Library/ZZ file.pdf" }] }
  ]) {
    const out = renderVesselDetailHtml(docPayload(extra));
    assert.equal(out.includes("data-ves-copy-link"), false);
  }
});

const ZZ_IPHONE = { userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", maxTouchPoints: 5 };

async function withDocumentPage(options, run) {
  const saved = new Map();
  for (const key of ["navigator", "localStorage", "window", "document"]) {
    saved.set(key, Object.getOwnPropertyDescriptor(globalThis, key));
  }
  const set = (key, value) => Object.defineProperty(globalThis, key, { configurable: true, writable: true, value });
  try {
    const { byId, panel } = installDomStub();
    panel.innerHTML = vesselsMarkup;
    const stored = new Map(Object.entries(options.storage || {}));
    const storage = {
      getItem(key) {
        if (options.storageFails) throw new Error("ZZ storage blocked");
        return stored.has(key) ? stored.get(key) : null;
      },
      setItem(key, value) {
        if (options.storageFails) throw new Error("ZZ storage blocked");
        stored.set(key, String(value));
      }
    };
    set("localStorage", storage);
    set("navigator", { ...(options.navigator || {}), clipboard: options.clipboard });
    window.matchMedia = () => ({ matches: Boolean(options.standalone) });
    const payload = docPayload({});
    window.InmarShop.supabaseClient.rpc = async fn => {
      if (fn === "vessel_search") return { data: [{ vessel_id: "zz", vessel_key: "ZZ-1", name: "ZZ Vessel" }], error: null };
      if (fn === "vessel_detail") return { data: payload, error: null };
      return { data: null, error: null };
    };
    const detailModule = await import("../src/vessel-detail.js?zz=" + (++zzPageNumber));
    installVessels();
    const wait = ms => new Promise(r => setTimeout(r, ms));
    const input = byId.get("ves-search");
    input.value = "ZZ";
    input.dispatch("input");
    await wait(VESSEL_DEBOUNCE_MS + 40);
    const hit = makeElement("a", "");
    hit.dataset.vesI = "0";
    byId.get("ves-results").contains = el => el === hit;
    byId.get("ves-results").dispatch("click", { target: hit, preventDefault() {} });
    await wait(20);
    await run({ body: byId.get("ves-detail-body"), stored, payload, wait, detailModule });
  } finally {
    for (const [key, descriptor] of saved) {
      if (descriptor) Object.defineProperty(globalThis, key, descriptor);
      else delete globalThis[key];
    }
  }
}
let zzPageNumber = 0;

function fakeButton(attr, data = {}) {
  const button = makeElement("button", "");
  Object.assign(button.dataset, data);
  const hint = makeElement("p", "");
  const item = makeElement("li", "");
  const children = [];
  item.appendChild = child => { children.push(child); return child; };
  item.querySelector = () => children[0] || null;
  item.children = children;
  button.closest = sel => {
    if (sel === "button[" + attr + "]") return button;
    if (sel === ".ves-ios-doc-hint") return hint;
    if (sel === "li") return item;
    return null;
  };
  button.testHint = hint;
  button.testItem = item;
  return button;
}

test("hint is limited to iOS and iPadOS home-screen apps", async () => {
  const cases = [
    [{ ...ZZ_IPHONE, standalone: true }, false, true],
    [ZZ_IPHONE, true, true],
    [ZZ_IPHONE, false, false],
    [{ userAgent: "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X)" }, true, true],
    [{ userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15)", platform: "MacIntel", maxTouchPoints: 5 }, true, true],
    [{ userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15)", platform: "MacIntel", maxTouchPoints: 0 }, true, false],
    [{ userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" }, true, false],
    [{ userAgent: "Mozilla/5.0 (Linux; Android 15)" }, true, false]
  ];
  for (const [nav, standalone, expected] of cases) {
    await withDocumentPage({ navigator: nav, standalone }, async ({ body }) => {
      assert.equal(body.innerHTML.includes(ZZ_IOS_HINT), expected, JSON.stringify(nav));
      assert.equal(body.innerHTML.includes("data-ves-dismiss-ios-hint"), expected);
    });
  }
});

test("Copy link copies the anchor URL and provides a manual fallback", async () => {
  const copied = [];
  await withDocumentPage({ clipboard: { writeText: async value => { copied.push(value); } } }, async ({ body, wait }) => {
    const href = documentAnchors(body.innerHTML)[0].href;
    const button = fakeButton("data-ves-copy-link", { vesCopyLink: href });
    body.dispatch("click", { target: button, preventDefault() {} });
    await wait(0);
    assert.deepEqual(copied, [href]);
    assert.equal(button.textContent, "Link copied");
    assert.ok(body.innerHTML.includes('rel="noopener noreferrer"'));
  });

  for (const clipboard of [
    undefined,
    { writeText: async () => { throw new Error("ZZ denied"); } },
    { get writeText() { throw new Error("ZZ unavailable"); } },
    { writeText() { throw new Error("ZZ synchronous failure"); } }
  ]) {
    await withDocumentPage({ clipboard }, async ({ body, wait }) => {
      document.createElement = tag => makeElement(tag, "");
      const href = documentAnchors(body.innerHTML)[0].href;
      const button = fakeButton("data-ves-copy-link", { vesCopyLink: href });
      body.dispatch("click", { target: button, preventDefault() {} });
      await wait(0);
      assert.equal(button.textContent, "Copy failed");
      assert.equal(button.testItem.children.length, 1);
      assert.equal(button.testItem.children[0].value, href);
      assert.equal(button.testItem.children[0].readOnly, true);
      body.dispatch("click", { target: button, preventDefault() {} });
      await wait(0);
      assert.equal(button.testItem.children.length, 1);
    });
  }
});

test("dismissing the iPhone hint persists and survives storage failures", async () => {
  let savedStorage;
  await withDocumentPage({ navigator: ZZ_IPHONE, standalone: true }, async ({ body, stored, payload }) => {
    const button = fakeButton("data-ves-dismiss-ios-hint");
    body.dispatch("click", { target: button, preventDefault() {} });
    assert.equal(button.testHint.hidden, true);
    assert.equal(stored.size, 1);
    savedStorage = Object.fromEntries(stored);
    assert.equal(renderVesselDetailHtml(payload).includes(ZZ_IOS_HINT), false);
  });

  await withDocumentPage({ navigator: ZZ_IPHONE, standalone: true, storage: savedStorage }, async ({ body, detailModule, payload }) => {
    assert.equal(body.innerHTML.includes(ZZ_IOS_HINT), false);
    assert.equal(detailModule.renderVesselDetailHtml(payload).includes(ZZ_IOS_HINT), false);
  });

  await withDocumentPage({ navigator: ZZ_IPHONE, standalone: true, storageFails: true }, async ({ body, payload }) => {
    // A fresh module has no in-memory dismissal.
    const fresh = await import("../src/vessel-detail.js?zz=blocked");
    assert.equal(fresh.renderVesselDetailHtml(payload).includes(ZZ_IOS_HINT), true);
    fresh.dismissIosDocumentHint();
    assert.equal(fresh.renderVesselDetailHtml(payload).includes(ZZ_IOS_HINT), false);

    const button = fakeButton("data-ves-dismiss-ios-hint");
    assert.doesNotThrow(() => body.dispatch("click", { target: button, preventDefault() {} }));
    assert.equal(button.testHint.hidden, true);
    assert.equal(renderVesselDetailHtml(payload).includes(ZZ_IOS_HINT), false);
  });
});

test("Outlook-only records show fields, Not recorded, and a Search in Outlook action", () => {
  const html = renderVesselDetailHtml(docPayload({
    documents: [
      { id: "o1", doc_kind: "outlook_only", title: "ZZ Subject One", doc_date: "2026-08-01",
        sender_company: "ZZ Sender Co", summary: null, mailbox: "ZZ Mailbox",
        outlook_query: 'subject:"ZZ Subject One"', link_sources: ["import"] },
      { id: "o2", doc_kind: "outlook_only", title: null, doc_date: null,
        sender_company: null, summary: null, mailbox: null, outlook_query: null, link_sources: ["import"] },
      { id: "o3", doc_kind: "outlook_only", title: "ZZ <b>Subject</b>", doc_date: "2026-07-01",
        sender_company: "ZZ Co", summary: "ZZ summary", mailbox: "ZZ Mailbox",
        outlook_query: null,
        saved_document: { id: "s1", doc_kind: "email", title: "ZZ saved", path: "ZZ Library/Mail/ZZ saved.msg" },
        link_sources: ["import"] }
    ],
    documents_total: 3,
    document_count: 3
  }));
  assert.ok(html.includes("Subject: ZZ Subject One"));
  assert.ok(html.includes("Sender company: ZZ Sender Co"));
  assert.ok(html.includes("Mailbox: ZZ Mailbox"));
  assert.ok(html.includes("Summary: Not recorded"));
  assert.ok(html.includes("Search text: <code>subject:&quot;ZZ Subject One&quot;</code>"));
  assert.ok(html.includes('href="https://outlook.office.com/mail/" target="_blank" rel="noopener noreferrer">Search in Outlook</a>'));
  assert.ok(html.includes('data-ves-copy-search="subject:&quot;ZZ Subject One&quot;"'));
  assert.ok(html.includes("Subject: Not recorded"));
  assert.ok(html.includes("Date: Not recorded"));
  assert.ok(html.includes("Sender company: Not recorded"));
  assert.ok(html.includes("Mailbox: Not recorded"));
  assert.ok(html.includes("No subject recorded, so there is no Outlook search."));
  assert.equal(html.includes("<b>Subject</b>"), false);
  assert.ok(html.includes("ZZ &lt;b&gt;Subject&lt;/b&gt;"));
  assert.ok(html.includes("Open in SharePoint"));
  assert.ok(html.includes("/sites/ZZSiteA/ZZ%20Shared%20A/Mail/ZZ%20saved.msg"));
  assert.equal(/@/.test(html), false);
  assert.equal(outlookSearchText({ title: 'ZZ "Quoted"', outlook_query: null }), 'subject:"ZZ Quoted"');
  assert.equal(outlookSearchText({ title: null, outlook_query: null }), null);
});

test("V10c QA fixes: Turkish İ/i̇, Outlook quote stripping, MF-2 independent saved_document moved flag and title", () => {
  // V8b-a: Turkish İ (U+0130) and i̇ (i + U+0307) stay distinct under ASCII folding (matches SQL C collation)
  const trMap = [
    { prefix: "ZZ \u0130stanbul", site_path: "sites/zztr1", library_segment: "Shared A" },
    { prefix: "ZZ i\u0307stanbul", site_path: "sites/zztr2", library_segment: "Shared B" }
  ];
  assert.equal(isValidSharePointLibraryMap(trMap), true);
  assert.equal(
    buildSharePointUrl(ZZ_BASE, "ZZ \u0130stanbul/ZZ.pdf", trMap),
    ZZ_BASE + "/sites/zztr1/Shared%20A/ZZ.pdf"
  );

  // V9-3 / SF-3: Outlook subject:"..." strips internal double quotes identically for stored queries and fallback
  assert.equal(
    outlookSearchText({ outlook_query: 'subject:"ZZ "Alpha" Report"', title: 'ZZ "Alpha" Report' }),
    'subject:"ZZ Alpha Report"'
  );
  assert.equal(
    outlookSearchText({ outlook_query: null, title: 'ZZ "Alpha" Report' }),
    'subject:"ZZ Alpha Report"'
  );

  // V9-6 + MF-2 case A: Outlook row NOT moved, saved email IS moved -> saved email shows Moved or removed and link label
  const savedMovedPayload = docPayload({
    documents: [{
      id: "zz-o-1",
      doc_kind: "outlook_only",
      title: 'ZZ "Alpha" Inquiry',
      doc_date: "2026-06-01",
      outlook_query: null,
      moved_or_removed: false,
      saved_document: {
        id: "zz-s-1",
        doc_kind: "email",
        title: "ZZ Saved Email [phone]",
        path: "ZZ Library/Mail/ZZ-saved.msg",
        moved_or_removed: true,
        missing_since_batch: "cccccccc-0000-4000-8000-000000000001"
      }
    }],
    documents_total: 1,
    document_count: 1
  });
  const htmlA = renderVesselDetailHtml(savedMovedPayload);
  assert.ok(htmlA.includes("Saved email: <strong>ZZ Saved Email [phone]</strong> <span class=\"ves-pill\">Moved or removed</span>"));
  assert.ok(htmlA.includes("Open in SharePoint (moved or removed)"));
  assert.ok(htmlA.includes('data-ves-copy-path="ZZ Library/Mail/ZZ-saved.msg"'));
  assert.ok(htmlA.includes("data-ves-copy-link="));

  // MF-2 case B: Outlook row IS moved, saved email is NOT moved -> SharePoint link is NOT labeled moved or removed
  const outlookMovedOnlyPayload = docPayload({
    documents: [{
      id: "zz-o-2",
      doc_kind: "outlook_only",
      title: "ZZ Outlook Moved",
      doc_date: "2026-06-01",
      outlook_query: null,
      moved_or_removed: true,
      missing_since_batch: "cccccccc-0000-4000-8000-000000000001",
      saved_document: {
        id: "zz-s-2",
        doc_kind: "email",
        title: "ZZ Saved Still Present",
        path: "ZZ Library/Mail/ZZ-present.msg",
        moved_or_removed: false,
        missing_since_batch: null
      }
    }],
    documents_total: 1,
    document_count: 1
  });
  const htmlB = renderVesselDetailHtml(outlookMovedOnlyPayload);
  assert.ok(htmlB.includes("<strong>ZZ Outlook Moved</strong> <span class=\"ves-pill\">Moved or removed</span>"));
  assert.ok(htmlB.includes("Saved email: <strong>ZZ Saved Still Present</strong></div>"));
  assert.ok(htmlB.includes(">Open in SharePoint</a>"));
  assert.equal(htmlB.includes("Open in SharePoint (moved or removed)"), false);
});
