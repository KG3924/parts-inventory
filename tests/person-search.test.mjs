// CRM C4 UI tests for Find by person. Synthetic ZZ fixtures only. No live DB.

import test from "node:test";
import assert from "node:assert/strict";
import {
  groupPersonResults,
  renderPersonResultsHtml,
  flattenPersonHits,
  isPersonSqlMissingError,
  PERSON_DEBOUNCE_MS
} from "../src/person-search.js";
import { installCustomers } from "../src/customers.js";
import { customersMarkup } from "../src/customers.js";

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
      if (sel === "button.person-hit" && this.tagName === "BUTTON") return this;
      return null;
    }
  };
  return el;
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
        const tag = m[1];
        const attrsStr = (m[2] || "") + " " + (m[4] || "");
        const id = m[3];
        const hidden = /\bhidden\b/i.test(attrsStr);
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
    location: { href: "" },
    open() {},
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
        rpc: async () => ({ data: [], error: null }),
        from() {
          return { select() { return this; }, eq() { return this; }, maybeSingle: async () => ({ data: null, error: null }) };
        }
      }
    }
  };
  return { byId, panel };
}

const sampleRows = [
  { result_group: "vessel", id: "v1", title: "ZZ Plain Vessel", hit_date: "2025-11-12", matched_on: "Matched on contact name", tier: "match", vessel_id: "v1", subtitle: "ZZ Ada Lovelace (ZZ Marine)" },
  { result_group: "job", id: "archive:systems:quote:93001", title: "Systems quote ZZ-Q-SYS-1 · ZZ Sys Co", hit_date: "2026-04-01", matched_on: "Matched on quote contact (archive)", tier: "match", job_kind: "archive_quote", company: "systems", old_id: 93001, subtitle: "ZZ Ada Lovelace" },
  { result_group: "email", id: "e1", title: "ZZ Outlook subject [email]", hit_date: "2026-07-01", matched_on: "Matched on sender company", tier: "match", vessel_id: "v1", subtitle: "ZZ Sender Co [phone]" },
  { result_group: "job", id: "j2", title: "ZZ Similar Job", matched_on: "Did you mean — similar name", tier: "did_you_mean", subtitle: "ZZ Adaa Lovelace" }
];

test("landing markup adds Find by person and keeps Customers and Vessels", () => {
  assert.match(customersMarkup, /id="cust-open-customers"/);
  assert.match(customersMarkup, /id="cust-open-vessels"/);
  assert.match(customersMarkup, /id="cust-open-person"/);
  assert.match(customersMarkup, /Find by person/);
  assert.match(customersMarkup, /Vessels, jobs and emails for a person/);
  assert.match(customersMarkup, /Follow-up report/);
  assert.match(customersMarkup, /Who haven't we heard from/);
});

test("groupPersonResults keeps Vessels, Jobs, Emails, and Did you mean apart", () => {
  const g = groupPersonResults(sampleRows);
  assert.equal(g.groups.vessel.length, 1);
  assert.equal(g.groups.job.length, 1);
  assert.equal(g.groups.email.length, 1);
  assert.equal(g.didYouMean.length, 1);
  assert.equal(g.matchHits, 3);
  const html = renderPersonResultsHtml("list", "ZZ Ada Lovelace", sampleRows);
  const iV = html.indexOf("Vessels");
  const iJ = html.indexOf("Jobs");
  const iE = html.indexOf("Emails");
  const iD = html.indexOf("Did you mean");
  assert.ok(iV > -1 && iJ > iV && iE > iJ && iD > iE);
  assert.match(html, /Matched on contact name/);
  assert.doesNotMatch(html, /Matched on: Matched on/);
  assert.match(html, /\(1\)/);
  assert.doesNotMatch(html, /No match/);
});

test("No match uses the typed text and does not guess", () => {
  const html = renderPersonResultsHtml("list", "ZZ Nobody", [
    { tier: "no_match", matched_on: "No match" }
  ]);
  assert.match(html, /No match/);
  assert.match(html, /No person matches 'ZZ Nobody'/);
  assert.match(html, /Try a last name or a company name/);
});

test("short, sign-in, and missing SQL states use words", () => {
  assert.match(renderPersonResultsHtml("short"), /Type 2 or more letters/);
  assert.match(renderPersonResultsHtml("signin"), /Sign in to find a person/);
  assert.match(renderPersonResultsHtml("sql_missing"), /SQL step hasn't been run/);
  assert.equal(isPersonSqlMissingError({ code: "PGRST202", message: "Could not find the function public.crm_person_search" }), true);
});

test("Customers landing opens Find by person and searches with stubbed RPC", async () => {
  const { byId } = installDomStub();
  installCustomers();

  assert.equal(byId.get("cust-landing-view").hidden, false);
  assert.equal(byId.get("person-search-view").hidden, true);

  byId.get("cust-open-person").dispatch("click");
  assert.equal(byId.get("cust-landing-view").hidden, true);
  assert.equal(byId.get("person-search-view").hidden, false);
  assert.equal(byId.get("person-search").value, "");

  let rpcCalls = [];
  window.InmarShop.currentUser = () => "";
  window.InmarShop.supabaseClient.rpc = async (name, args) => {
    rpcCalls.push({ name, args });
    return { data: [], error: null };
  };
  byId.get("person-search").value = "ZZ Ada Lovelace";
  byId.get("person-search").dispatch("input");
  await new Promise(r => setTimeout(r, PERSON_DEBOUNCE_MS + 40));
  assert.equal(rpcCalls.length, 0);
  assert.match(byId.get("person-results").innerHTML, /Sign in to find a person/);

  window.InmarShop.currentUser = () => "ZZ Test Staff";
  window.InmarShop.supabaseClient.rpc = async (name, args) => {
    rpcCalls.push({ name, args });
    return { data: sampleRows, error: null };
  };
  byId.get("person-search").dispatch("input");
  await new Promise(r => setTimeout(r, PERSON_DEBOUNCE_MS + 40));
  assert.equal(rpcCalls.at(-1).name, "crm_person_search");
  assert.equal(rpcCalls.at(-1).args.p_q, "ZZ Ada Lovelace");
  const html = byId.get("person-results").innerHTML;
  assert.match(html, /Vessels/);
  assert.match(html, /Jobs/);
  assert.match(html, /Emails/);
  assert.match(html, /Did you mean/);
  assert.match(html, /\[email\]/);
  assert.match(html, /\[phone\]/);
  assert.equal(flattenPersonHits(sampleRows).length, 4);

  byId.get("person-back").dispatch("click");
  assert.equal(byId.get("cust-landing-view").hidden, false);
  assert.equal(byId.get("person-search-view").hidden, true);
});

test("Back from a customer opened in person search returns to the person results", async () => {
  const { byId } = installDomStub();
  window.InmarShop.supabaseClient.from = () => ({
    select() { return this; },
    eq() { return this; },
    maybeSingle: async () => ({
      data: { id: "c3c3c3c3-0000-4000-8000-000000000021", name: "ZZ Kept Customer", contact_name: "ZZ Kept Contact", merged_into: null },
      error: null
    })
  });
  installCustomers();
  byId.get("cust-open-person").dispatch("click");
  window.InmarShop.supabaseClient.rpc = async () => ({
    data: [{ result_group: "job", id: "customer:c3c3c3c3-0000-4000-8000-000000000021", title: "ZZ Kept Customer", matched_on: "Matched on app contact name", tier: "match", job_kind: "app_customer", app_id: "c3c3c3c3-0000-4000-8000-000000000021" }],
    error: null
  });
  byId.get("person-search").value = "ZZ Kept Contact";
  byId.get("person-search").dispatch("input");
  await new Promise(r => setTimeout(r, PERSON_DEBOUNCE_MS + 40));
  assert.match(byId.get("person-results").innerHTML, /ZZ Kept Customer/);

  const hit = {
    dataset: { personI: "0" },
    closest(sel) { return sel === "button.person-hit" ? this : null; }
  };
  byId.get("person-results").dispatch("click", { target: hit });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(byId.get("cust-form-view").hidden, false);

  byId.get("cust-back").dispatch("click");
  await new Promise(r => setTimeout(r, 20));
  assert.equal(byId.get("cust-form-view").hidden, true);
  assert.equal(byId.get("person-search-view").hidden, false);
  assert.equal(byId.get("cust-list-view").hidden, true);
  assert.match(byId.get("person-results").innerHTML, /ZZ Kept Customer/);

  byId.get("cust-open-person").dispatch("click");
  byId.get("person-search").value = "ZZ Kept Contact";
  byId.get("person-search").dispatch("input");
  await new Promise(r => setTimeout(r, PERSON_DEBOUNCE_MS + 40));
  byId.get("person-results").dispatch("click", { target: hit });
  await new Promise(r => setTimeout(r, 20));
  byId.get("cust-cancel").dispatch("click");
  await new Promise(r => setTimeout(r, 20));
  assert.equal(byId.get("person-search-view").hidden, false);
  assert.equal(byId.get("cust-list-view").hidden, true);
  assert.match(byId.get("person-results").innerHTML, /ZZ Kept Customer/);
});
