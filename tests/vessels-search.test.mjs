// Vessels V6 UI tests (Customers landing + Vessels manual search screen).
// Uses synthetic ZZ fixtures and a stubbed Supabase RPC client; no live network or DB calls.

import test from "node:test";
import assert from "node:assert/strict";
import {
  TIER_META,
  groupVesselResults,
  renderVesselResultsHtml,
  parseTypedPatternHint,
  levelTag,
  displayVesselTitle,
  isSqlMissingError,
  installVessels,
  VESSEL_DEBOUNCE_MS
} from "../src/vessels.js";
import { installCustomers } from "../src/customers.js";

// Lightweight DOM stub sufficient to exercise installCustomers + installVessels in plain Node.
function makeElement(tag, id, attrs = {}) {
  const listeners = new Map();
  const el = {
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
      const fns = listeners.get(type) || [];
      for (const fn of fns) fn(ev);
    },
    querySelectorAll() { return []; },
    blur() {},
    closest(sel) {
      if (sel === "#" + this.id) return this;
      if (sel === "a.ves-hit" && this.tagName === "A") return this;
      return null;
    }
  };
  return el;
}

function installDomStub() {
  const byId = new Map();
  const panel = makeElement("div", "customers");
  // When installCustomers sets panel.innerHTML, register all element IDs present in the markup.
  Object.defineProperty(panel, "innerHTML", {
    set(html) {
      panel._innerHTML = String(html || "");
      const re = new RegExp('<([a-z0-9-]+)([^>]*?)\\bid="([^"]+)"([^>]*)>', 'gi');
      let m;
      while ((m = re.exec(panel._innerHTML)) !== null) {
        const tag = m[1];
        const attrsStr = (m[2] || "") + " " + (m[4] || "");
        const id = m[3];
        const hidden = new RegExp('\\bhidden\\b', 'i').test(attrsStr);
        byId.set(id, makeElement(tag, id, { hidden }));
      }
    },
    get() { return panel._innerHTML; }
  });
  byId.set("customers", panel);

  globalThis.document = {
    getElementById(id) { return byId.get(id) || null; }
  };
  globalThis.window = {
    scrollTo() {},
    InmarShop: {
      escapeHtml(s) {
        return String(s == null ? "" : s)
          .replace(/&/g, "&amp;")
          .replace(/</g, "&lt;")
          .replace(/>/g, "&gt;")
          .replace(/"/g, "&quot;")
          .replace(/'/g, "&#39;");
      },
      currentUser: () => "ZZ Test Staff",
      requireUser: () => true,
      showStatus() {},
      plainDbError: () => "Error",
      supabaseClient: {
        rpc: async () => ({ data: [], error: null })
      }
    }
  };
  return { byId, panel };
}

test("groupVesselResults separates exact, same_base_part, did_you_mean, and no_match", () => {
  const rows = [
    { vessel_id: "11111111-1111-4111-8111-111111111111", vessel_key: "ZZ-V1", name: "ZZ Exact", level: "vessel", match_tier: "exact", match_kind: "part_exact", matched_on: "Matched on exact part: ZZ-1279-233", original_value: "ZZ-1279-233", is_suggestion: false },
    { vessel_id: "22222222-2222-4222-8222-222222222222", vessel_key: "ZZ-V2", name: "ZZ Base", level: "vessel", match_tier: "same_base_part", match_kind: "part_same_base", matched_on: "Same base part: SP-ZZ-1279-233", original_value: "SP-ZZ-1279-233", is_suggestion: false },
    { vessel_id: "33333333-3333-4333-8333-333333333333", vessel_key: "ZZ-V3", name: "ZZ Suggest", level: "class", match_tier: "did_you_mean", match_kind: "platform", matched_on: "Did you mean — ZZ platform member", original_value: "ZZ", is_suggestion: true }
  ];
  const g = groupVesselResults(rows);
  assert.equal(g.totalHits, 3);
  assert.equal(g.groups.exact.length, 1);
  assert.equal(g.groups.same_base_part.length, 1);
  assert.equal(g.groups.did_you_mean.length, 1);
  assert.equal(g.noMatchRow, null);

  const html = renderVesselResultsHtml("list", "ZZ-1279-233", rows);
  // Colorblind-safe: text labels AND distinct symbols appear in order
  const idxExact = html.indexOf(TIER_META.exact.symbol);
  const idxBase = html.indexOf(TIER_META.same_base_part.symbol);
  const idxDym = html.indexOf(TIER_META.did_you_mean.symbol);
  assert.ok(idxExact > -1 && idxBase > idxExact && idxDym > idxBase);
  assert.match(html, /Exact/);
  assert.match(html, /Same base part/);
  assert.match(html, /Did you mean/);
  assert.match(html, /Matched on:/);
  assert.match(html, /Original:.*ZZ-1279-233/);
  assert.ok(html.includes('href="#vessel/ZZ-V1"'));
  assert.match(html, /Class/);
});

test("pure helpers handle typed patterns, dropped non-vessel labels, and SQL-missing detection", () => {
  assert.deepEqual(parseTypedPatternHint("ZZ Marine FOR ZZ Corcovado"), { vessel: "ZZ Corcovado", company: "ZZ Marine" });
  assert.deepEqual(parseTypedPatternHint("ZZ Supplier vessel: ZZ Kramer"), { vessel: "ZZ Kramer", company: "ZZ Supplier" });
  assert.equal(parseTypedPatternHint("ZZ Kramer"), null);
  assert.equal(levelTag({ level: "class" }), "Class");
  assert.equal(levelTag({ level: "program" }), "Program");
  assert.equal(levelTag({ level: "non_vessel", is_dropped: true }), "Not a vessel");
  assert.equal(displayVesselTitle({ name: "ZZ FIFI-I", level: "non_vessel", is_dropped: true }), "Documents filed under ZZ FIFI-I (not a vessel)");
  assert.equal(isSqlMissingError({ code: "42883", message: "function public.vessel_search does not exist" }), true);
  assert.equal(isSqlMissingError({ code: "PGRST202", message: "Could not find the function public.vessel_search" }), true);
  assert.equal(isSqlMissingError({ code: "57014", message: "timeout" }), false);
});

test("Customers landing switches between Customers and Vessels, and Vessels handles all states with stubbed RPC", async () => {
  const { byId } = installDomStub();
  installCustomers();

  const landing = byId.get("cust-landing-view");
  const custList = byId.get("cust-list-view");
  const vesSearch = byId.get("ves-search-view");
  const vesDetail = byId.get("ves-detail-view");
  const vesInput = byId.get("ves-search");
  const vesResults = byId.get("ves-results");

  // Starts on Customers landing
  assert.equal(landing.hidden, false);
  assert.equal(custList.hidden, true);
  assert.equal(vesSearch.hidden, true);

  // Open Customers subsection, then Back to landing
  byId.get("cust-open-customers").dispatch("click");
  assert.equal(landing.hidden, true);
  assert.equal(custList.hidden, false);
  byId.get("cust-list-back").dispatch("click");
  assert.equal(landing.hidden, false);
  assert.equal(custList.hidden, true);

  // Open Vessels subsection: manual box is empty, no prefill
  byId.get("cust-open-vessels").dispatch("click");
  assert.equal(landing.hidden, true);
  assert.equal(vesSearch.hidden, false);
  assert.equal(vesInput.value, "");
  assert.equal(vesResults.innerHTML, "");

  // 1. Staff gate: not signed in -> shows sign-in prompt and never calls RPC
  let rpcCalls = [];
  window.InmarShop.currentUser = () => "";
  window.InmarShop.supabaseClient.rpc = async (name, args) => {
    rpcCalls.push({ name, args });
    return { data: [], error: null };
  };
  vesInput.value = "ZZ Kramer";
  vesInput.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.equal(rpcCalls.length, 0);
  assert.match(vesResults.innerHTML, /Sign in to see vessels/);

  // 2. Authenticated non-staff: RPC returns 0 rows -> shows nothing
  window.InmarShop.currentUser = () => "ZZ NonStaff";
  vesInput.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, "vessel_search");
  assert.deepEqual(rpcCalls[0].args, { p_q: "ZZ Kramer", p_limit: 20 });
  assert.equal(vesResults.innerHTML, "");

  // 3. Staff receives multi-tier results, clicks a hit, Back keeps search text
  window.InmarShop.currentUser = () => "ZZ Test Staff";
  const stubRows = [
    {
      vessel_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1",
      vessel_key: "ZZ-V6-KRAMER",
      name: "ZZ Edward V Kramer",
      level: "vessel",
      is_dropped: false,
      hull_no: "305",
      builder: "ZZ Yard",
      last_contact: "2026-10-01",
      match_tier: "exact",
      match_kind: "keyword",
      matched_on: "Matched on name: ZZ Edward V Kramer",
      original_value: "ZZ Edward V Kramer",
      score: 790,
      is_suggestion: false
    }
  ];
  window.InmarShop.supabaseClient.rpc = async (fn) => fn === "vessel_detail"
    ? { data: { found: true, vessel: { id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1", vessel_key: "ZZ-V6-KRAMER", name: "ZZ Edward V Kramer", level: "vessel", confidence: "high" }, aliases: [], parent_platforms: [], members: [], members_total: 0, equipment: [], equipment_total: 0, refs: [], refs_total: 0, orgs: [], contacts: [], possible_duplicates: [], redirects: [], suggested_vessels: [], document_count: 0 }, error: null }
    : { data: stubRows, error: null };
  vesInput.value = "ZZ Kramer";
  vesInput.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.match(vesResults.innerHTML, /ZZ Edward V Kramer/);
  assert.match(vesResults.innerHTML, /Matched on:/);
  assert.match(vesResults.innerHTML, /ZZ-V6-KRAMER/);
  assert.equal(vesResults.getAttribute("aria-busy"), "false");

  // Click hit -> opens detail view showing vessel_key and vessel_id plainly
  const fakeAnchor = makeElement("a", "");
  fakeAnchor.dataset.vesI = "0";
  let prevented = false;
  vesResults.dispatch("click", { target: fakeAnchor, preventDefault() { prevented = true; } });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(prevented, true);
  assert.equal(vesSearch.hidden, true);
  assert.equal(vesDetail.hidden, false);
  assert.match(byId.get("ves-detail-body").innerHTML, /ZZ-V6-KRAMER/);

  // Back from detail keeps search text
  byId.get("ves-detail-back").dispatch("click");
  assert.equal(vesSearch.hidden, false);
  assert.equal(vesDetail.hidden, true);
  assert.equal(vesInput.value, "ZZ Kramer");

  // 4. Too-long input (>100 chars) shows RPC message
  window.InmarShop.supabaseClient.rpc = async () => ({
    data: [{ vessel_id: null, match_tier: "no_match", match_kind: "no_match", matched_on: "Search text is too long; use 100 characters or fewer", original_value: null, is_suggestion: false }],
    error: null
  });
  vesInput.value = "x".repeat(105);
  vesInput.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.match(vesResults.innerHTML, /Search text is too long; use 100 characters or fewer/);

  // 5. Explicit no_match
  window.InmarShop.supabaseClient.rpc = async () => ({
    data: [{ vessel_id: null, match_tier: "no_match", match_kind: "no_match", matched_on: "No match / unknown vessel", original_value: "zz sark venture", is_suggestion: false }],
    error: null
  });
  vesInput.value = "zz sark venture";
  vesInput.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.ok(vesResults.innerHTML.includes("No match / unknown vessel"));

  // 6. Error state + Try again button
  let retryCount = 0;
  window.InmarShop.supabaseClient.rpc = async () => {
    retryCount++;
    return { data: null, error: { code: "500", message: "network failed" } };
  };
  vesInput.value = "ZZ Retry";
  vesInput.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.match(vesResults.innerHTML, /Couldn't search vessels/);
  assert.equal(retryCount, 1);
  const retryBtn = makeElement("button", "ves-retry");
  vesResults.dispatch("click", { target: retryBtn });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(retryCount, 2);

  // 7. SQL not installed yet
  window.InmarShop.supabaseClient.rpc = async () => ({
    data: null,
    error: { code: "PGRST202", message: "Could not find the function public.vessel_search" }
  });
  vesInput.value = "ZZ Missing";
  vesInput.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.match(vesResults.innerHTML, /Vessels isn't set up yet/);
});

test("stale delayed responses do not repaint after clearing or changing the search", async () => {
  const { byId } = installDomStub();
  installCustomers();
  byId.get("cust-open-vessels").dispatch("click");
  const input = byId.get("ves-search");
  const results = byId.get("ves-results");
  const wait = ms => new Promise(r => setTimeout(r, ms));
  const row = name => ({
    vessel_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1",
    vessel_key: "ZZ-V6-ONE",
    name,
    level: "vessel",
    match_tier: "exact",
    match_kind: "name_exact",
    matched_on: "Matched on vessel name: " + name,
    original_value: name,
    is_suggestion: false
  });
  const pending = [];
  window.InmarShop.supabaseClient.rpc = (name, args) =>
    new Promise((resolve, reject) => pending.push({ q: args.p_q, resolve, reject }));

  async function start(q) {
    input.value = q;
    input.dispatch("input");
    await wait(VESSEL_DEBOUNCE_MS + 40);
  }

  await start("ZZ old");
  assert.equal(pending.length, 1);
  input.value = "";
  input.dispatch("input");
  pending.shift().resolve({ data: [row("ZZ old")], error: null });
  await wait(20);
  assert.equal(input.value, "");
  assert.equal(results.innerHTML, "");
  assert.equal(results.getAttribute("aria-busy"), "false");

  await start("ZZ older");
  await start("ZZ newer");
  assert.equal(pending.length, 2);
  pending[1].resolve({ data: [row("ZZ newer")], error: null });
  await wait(20);
  pending[0].reject(new Error("ZZ delayed error"));
  await wait(20);
  assert.ok(results.innerHTML.includes("ZZ newer"));
  assert.equal(results.innerHTML.includes("ZZ older"), false);
  assert.equal(results.innerHTML.includes("Couldn't search"), false);
  pending.length = 0;

  // A new edit also invalidates a response before the next debounce fires.
  await start("ZZ pending");
  input.value = "ZZ next";
  input.dispatch("input");
  pending.shift().resolve({ data: [row("ZZ pending")], error: null });
  await wait(20);
  assert.equal(results.innerHTML.includes("ZZ pending"), false);
  input.value = "";
  input.dispatch("input");
});

test("vessel search caps input at 100 characters and moves focus between results and selection", async () => {
  const { byId } = installDomStub();
  installCustomers();
  byId.get("cust-open-vessels").dispatch("click");
  let focused = null;
  for (const el of byId.values()) el.focus = () => { focused = el; };
  const input = byId.get("ves-search");
  const results = byId.get("ves-results");
  const calls = [];
  window.InmarShop.supabaseClient.rpc = async (name, args) => {
    calls.push(args.p_q);
    return { data: [{
      vessel_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1",
      vessel_key: "ZZ-V6-ONE",
      name: "ZZ One",
      level: "vessel",
      match_tier: "exact",
      match_kind: "name_exact",
      is_suggestion: false
    }], error: null };
  };

  input.value = "x".repeat(101);
  input.dispatch("input");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.equal(calls.length, 0);
  assert.ok(results.innerHTML.includes("Search text is too long; use 100 characters or fewer"));
  assert.equal(input.getAttribute("aria-invalid"), "true");

  input.value = "x".repeat(100);
  input.dispatch("input");
  assert.equal(input.getAttribute("aria-invalid"), "false");
  await new Promise(r => setTimeout(r, VESSEL_DEBOUNCE_MS + 40));
  assert.equal(calls.length, 1);

  const hit = makeElement("a", "");
  hit.dataset.vesI = "0";
  hit.focus = () => { focused = hit; };
  let present = true;
  results.contains = el => present && el === hit;
  results.dispatch("click", { target: hit, preventDefault() {} });
  assert.equal(focused, byId.get("ves-detail-title"));
  byId.get("ves-detail-back").dispatch("click");
  assert.equal(focused, hit);
  assert.equal(input.value.length, 100);

  results.dispatch("click", { target: hit, preventDefault() {} });
  present = false;
  byId.get("ves-detail-back").dispatch("click");
  assert.equal(focused, input);
});