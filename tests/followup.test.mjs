// CRM C2 follow-up report UI tests. Synthetic ZZ fixtures and a stubbed RPC.
import test from "node:test";
import assert from "node:assert/strict";
import {
  formatDay,
  lastContactedLine,
  lastActivityLine,
  renderFollowupRowsHtml,
  renderHistoryHtml,
  freshnessLine,
  isSqlMissingError,
  followupMarkup
} from "../src/followup.js";
import { installCustomers, customersMarkup } from "../src/customers.js";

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
    classList: {
      toggle() {},
      add() {},
      remove() {}
    },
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
    querySelector() { return null; },
    insertAdjacentHTML() {},
    blur() {},
    focus() {},
    closest(sel) {
      if (sel === "#" + this.id) return this;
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
      const re = /<([a-z0-9-]+)([^>]*?)\bid="([^"]+)"([^>]*)>/gi;
      let m;
      while ((m = re.exec(panel._innerHTML)) !== null) {
        const hidden = /\bhidden\b/i.test((m[2] || "") + " " + (m[4] || ""));
        byId.set(m[3], makeElement(m[1], m[3], { hidden }));
      }
    },
    get() { return panel._innerHTML; }
  });
  byId.set("customers", panel);
  globalThis.document = { getElementById(id) { return byId.get(id) || null; } };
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
      supabaseClient: {
        rpc: async () => ({ data: [], error: null }),
        from() {
          return {
            select() { return this; },
            eq() { return this; },
            is() { return this; },
            maybeSingle: async () => ({ data: null, error: null })
          };
        }
      }
    }
  };
  return { byId, panel };
}

test("follow-up helpers format dates, contact lines, and SQL-missing errors", () => {
  assert.equal(formatDay("2026-03-04"), "Mar 4, 2026");
  assert.equal(lastContactedLine({ last_contacted: "2026-03-04", last_contacted_type: "Invoice (archive)" }), "Mar 4, 2026 · Invoice (archive)");
  assert.equal(lastContactedLine({ no_date: true }), "No contact date on record");
  assert.equal(lastActivityLine({}), "No edits recorded");
  assert.equal(lastActivityLine({ last_activity: "2026-12-31" }), "Dec 31, 2026");
  assert.equal(isSqlMissingError({ code: "PGRST202", message: "Could not find the function public.crm_followup_report" }), true);
  assert.match(freshnessLine({ vessel_records_refreshed: "2026-12-15", archive_snapshot: "2026-11-23" }), /Vessel records refreshed Dec 15, 2026/);
  assert.match(customersMarkup, /Follow-up report/);
  assert.match(customersMarkup, /Who haven't we heard from/);
  assert.match(customersMarkup, /Find by person/);
  assert.match(customersMarkup, /Vessels, jobs and emails for a person/);
  assert.match(followupMarkup, /id="fu-report-view"/);
});

test("follow-up rows show words for contact, activity, sources, and folder date only", () => {
  const html = renderFollowupRowsHtml([
    {
      key: "zz keep marine",
      name: "ZZ Keep Marine",
      last_contacted: "2026-07-05",
      last_contacted_type: "Invoice (SharePoint)",
      last_activity: "2026-06-01",
      sources: ["App customer", "Vessel records"],
      no_date: false,
      no_date_count: 1
    },
    {
      key: "zz-folder",
      name: "ZZ Folder Vessel",
      level: "vessel",
      no_date: true,
      last_contact_basis: "folder modified date only",
      no_date_count: 1
    }
  ], "customers");
  assert.match(html, /Last contacted:<\/strong> Jul 5, 2026 · Invoice \(SharePoint\)/);
  assert.match(html, /Last activity:<\/strong> Jun 1, 2026/);
  assert.match(html, /App customer, Vessel records/);
  assert.match(html, /No contact date on record \(1\)/);
  assert.match(html, /No contact date on record/);

  const vessels = renderFollowupRowsHtml([
    {
      key: "zz-folder",
      name: "ZZ Folder Vessel",
      level: "class",
      no_date: true,
      last_contact_basis: "folder modified date only",
      is_active: false,
      no_date_count: 1
    },
    {
      key: "zz-dated-folder",
      name: "ZZ Dated Folder Vessel",
      level: "vessel",
      last_contacted: "2026-03-04",
      last_contacted_type: "Quote (SharePoint)",
      no_date: false,
      last_contact_basis: "folder modified date only",
      is_active: true,
      no_date_count: 1
    }
  ], "vessels");
  assert.match(vessels, /folder date only/);
  assert.match(vessels, /Class/);
  assert.match(vessels, /Inactive/);
  const datedFolder = vessels.slice(vessels.indexOf("ZZ Dated Folder Vessel"));
  assert.doesNotMatch(datedFolder.slice(0, datedFolder.indexOf("</button>")), /folder date only/);
});

test("customer history masks nothing extra and lists jobs with status words", () => {
  const html = renderHistoryHtml({
    vessels: [{ id: "c1000000-0000-4000-8000-000000000021", name: "ZZ Keep Vessel" }],
    jobs: [{ kind: "quote", number: "Q-S90005", company: "S", date: "2026-12-22", status: "cancelled" }],
    emails: [{ date: "2026-12-20", title: "ZZ mail [email]" }],
    purchase_orders: [{ number: "P-S90001", date: "2026-12-29", status: "open" }]
  });
  assert.match(html, /ZZ Keep Vessel/);
  assert.match(html, /cancelled/);
  assert.match(html, /ZZ mail \[email\]/);
  assert.match(html, /P-S90001/);
  assert.doesNotMatch(html, /@/);
});

test("Customers landing opens the follow-up report with default filters", async () => {
  const { byId } = installDomStub();
  const calls = [];
  window.InmarShop.supabaseClient.rpc = async (name, args) => {
    calls.push({ name, args });
    if (name === "crm_followup_freshness") {
      return { data: [{ vessel_records_refreshed: "2026-12-15", archive_snapshot: "2026-11-23" }], error: null };
    }
    if (name === "crm_followup_report") {
      return {
        data: [{
          key: "zz old yard",
          name: "ZZ Old Yard",
          last_contacted: "2026-05-06",
          last_contacted_type: "Invoice I-S90001 (app)",
          last_activity: "2026-01-01",
          sources: ["App customer"],
          no_date: false,
          total_count: 1,
          customer_id: "c1000000-0000-4000-8000-000000000014",
          no_date_count: 0
        }],
        error: null
      };
    }
    return { data: [], error: null };
  };
  installCustomers();

  assert.equal(byId.get("cust-landing-view").hidden, false);
  assert.match(byId.get("customers").innerHTML, /Follow-up report/);
  assert.match(byId.get("customers").innerHTML, /id="cust-open-person"/);
  assert.match(byId.get("customers").innerHTML, /Find by person/);

  byId.get("cust-open-followup").dispatch("click");
  assert.equal(byId.get("cust-landing-view").hidden, true);
  assert.equal(byId.get("fu-report-view").hidden, false);

  await new Promise(r => setTimeout(r, 20));
  const reportCall = calls.find(c => c.name === "crm_followup_report");
  assert.ok(reportCall);
  assert.equal(reportCall.args.p_view, "customers");
  assert.equal(reportCall.args.p_window, "1y");
  assert.equal(reportCall.args.p_lookback, "3y");
  assert.equal(reportCall.args.p_sort, "oldest");
  assert.equal(reportCall.args.p_limit, 50);
  assert.match(byId.get("fu-results").innerHTML, /ZZ Old Yard/);
  assert.match(byId.get("fu-window-words").textContent, /1 year/);
  assert.match(byId.get("fu-window-words").textContent, /3 years/);
  assert.match(byId.get("fu-freshness").textContent, /Archive snapshot Nov 23, 2026/);
});
