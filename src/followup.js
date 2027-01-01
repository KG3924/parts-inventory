// CRM C2 follow-up report screen (inside the Customers tab).
// Calls public.crm_followup_report, public.crm_customer_history, and
// public.crm_followup_freshness. Colorblind-safe: selected state uses a border
// plus the word Selected, and every status is a word.

export const FOLLOWUP_PAGE = 50;

export const WINDOW_OPTIONS = [
  { key: "90d", label: "90 days" },
  { key: "6m", label: "6 months" },
  { key: "1y", label: "1 year" }
];
export const LOOKBACK_OPTIONS = [
  { key: "3y", label: "3 years" },
  { key: "5y", label: "5 years" },
  { key: "any", label: "Any time" }
];
export const SORT_OPTIONS = [
  { key: "oldest", label: "Oldest contact first" },
  { key: "newest", label: "Newest contact first" },
  { key: "name", label: "Name A–Z" }
];

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

function shop() {
  const api = window.InmarShop;
  if (!api) throw new Error("Shop is not ready");
  return api;
}

function defaultEsc(s) {
  return String(s == null ? "" : s)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function formatDay(value) {
  const s = String(value || "").slice(0, 10);
  const m = s.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (!m) return "";
  const month = MONTHS[Number(m[2]) - 1];
  if (!month) return "";
  return `${month} ${Number(m[3])}, ${m[1]}`;
}

export function windowLabel(key) {
  const hit = WINDOW_OPTIONS.find(o => o.key === key);
  return hit ? hit.label : "1 year";
}

export function lookbackLabel(key) {
  const hit = LOOKBACK_OPTIONS.find(o => o.key === key);
  return hit ? hit.label : "3 years";
}

export function sortLabel(key) {
  const hit = SORT_OPTIONS.find(o => o.key === key);
  return hit ? hit.label : "Oldest contact first";
}

export function isSqlMissingError(error) {
  const raw = [error && error.code, error && error.message, error && error.details, error && error.hint]
    .filter(Boolean).map(String).join(" ");
  return /42883|PGRST202|could not find the function|crm_followup_.*does not exist/i.test(raw);
}

export function folderDateOnly(basis) {
  return String(basis || "").toLowerCase().includes("folder");
}

export function lastContactedLine(row) {
  if (!row || row.no_date || !row.last_contacted) return "No contact date on record";
  const day = formatDay(row.last_contacted);
  const type = row.last_contacted_type ? String(row.last_contacted_type) : "Contact";
  return day ? `${day} · ${type}` : type;
}

export function lastActivityLine(row) {
  const day = formatDay(row && row.last_activity);
  return day || "No edits recorded";
}

export function sourceLine(row) {
  const list = Array.isArray(row && row.sources) ? row.sources.filter(Boolean) : [];
  return list.join(", ");
}

function choiceButtons(options, selected, attr) {
  return options.map(o => {
    const on = o.key === selected;
    return `<button type="button" class="fu-choice tap${on ? " fu-choice-selected" : ""}" ${attr}="${o.key}" aria-pressed="${on ? "true" : "false"}">`
      + `${o.label}${on ? ' <span class="fu-selected-word">Selected</span>' : ""}</button>`;
  }).join("");
}

export function renderFollowupRowsHtml(rows, view, escFn) {
  const esc = escFn || defaultEsc;
  const list = Array.isArray(rows) ? rows : [];
  const dated = list.filter(r => r && !r.no_date);
  const undated = list.filter(r => r && r.no_date);
  const noDateCount = list.length && list[0].no_date_count != null
    ? Number(list[0].no_date_count)
    : undated.length;

  function rowHtml(r, i) {
    const level = view === "vessels" && r.level && r.level !== "vessel"
      ? ` <span class="fu-pill">${esc(r.level === "class" ? "Class" : r.level === "program" ? "Program" : r.level === "customer" ? "Customer" : r.level)}</span>`
      : "";
    const inactive = view === "vessels" && r.is_active === false
      ? ' <span class="fu-pill">Inactive</span>'
      : "";
    const folder = view === "vessels" && r.no_date && folderDateOnly(r.last_contact_basis)
      ? '<div class="fu-note">folder date only</div>'
      : "";
    const sources = view === "customers" && sourceLine(r)
      ? `<div class="fu-sources">${esc(sourceLine(r))}</div>`
      : "";
    return `<li><button type="button" class="fu-row tap" data-fu-i="${i}">`
      + `<span class="fu-name">${esc(r.name || "Unknown")}${level}${inactive}</span>`
      + `<span class="fu-line"><strong>Last contacted:</strong> ${esc(lastContactedLine(r))}</span>`
      + `<span class="fu-line"><strong>Last activity:</strong> ${esc(lastActivityLine(r))}</span>`
      + sources + folder
      + `</button></li>`;
  }

  let html = "";
  if (dated.length) {
    html += '<ul class="fu-list">' + dated.map((r, i) => rowHtml(r, list.indexOf(r))).join("") + "</ul>";
  }
  if (undated.length) {
    html += `<h3 class="fu-nodate-head">No contact date on record (${esc(String(noDateCount))})</h3>`
      + '<ul class="fu-list">' + undated.map(r => rowHtml(r, list.indexOf(r))).join("") + "</ul>";
  }
  if (!dated.length && !undated.length) {
    html += '<p class="hint">No customers or vessels match these filters.</p>';
  }
  return html;
}

export function renderHistoryHtml(payload, escFn) {
  const esc = escFn || defaultEsc;
  if (!payload) return '<p class="hint">Customer history is not available.</p>';
  const vessels = Array.isArray(payload.vessels) ? payload.vessels : [];
  const jobs = Array.isArray(payload.jobs) ? payload.jobs : [];
  const emails = Array.isArray(payload.emails) ? payload.emails : [];
  const pos = Array.isArray(payload.purchase_orders) ? payload.purchase_orders : [];

  const vesselHtml = vessels.length
    ? '<ul class="fu-list">' + vessels.map(v =>
      `<li><button type="button" class="fu-row tap" data-fu-vessel="${esc(v.id)}"><span class="fu-name">${esc(v.name || "Vessel")}</span></button></li>`
    ).join("") + "</ul>"
    : '<p class="hint">No vessels on record.</p>';

  const jobHtml = jobs.length
    ? '<ul class="fu-plain">' + jobs.map(j => {
      const day = formatDay(j.date) || "No date";
      const status = j.status ? ` · ${j.status}` : "";
      const company = j.company ? ` · ${j.company}` : "";
      return `<li>${esc(j.kind || "job")} ${esc(j.number || "")}${esc(company)} · ${esc(day)}${esc(status)}</li>`;
    }).join("") + "</ul>"
    : '<p class="hint">No jobs on record.</p>';

  const emailHtml = emails.length
    ? '<ul class="fu-plain">' + emails.map(e => {
      const day = formatDay(e.date) || "No date";
      const title = e.title || "Email";
      return `<li>${esc(day)} · ${esc(title)}</li>`;
    }).join("") + "</ul>"
    : '<p class="hint">No emails on record.</p>';

  const poHtml = pos.length
    ? '<ul class="fu-plain">' + pos.map(p => {
      const day = formatDay(p.date) || "No date";
      return `<li>${esc(p.number || "PO")} · ${esc(day)} · ${esc(p.status || "")}</li>`;
    }).join("") + "</ul>"
    : "";

  return `<h3>Vessels</h3>${vesselHtml}<h3>Jobs</h3>${jobHtml}<h3>Emails</h3>${emailHtml}`
    + (pos.length ? `<h3>Saved purchase orders</h3>${poHtml}` : "");
}

export function freshnessLine(row) {
  const vessel = formatDay(row && row.vessel_records_refreshed) || "not recorded";
  const archive = formatDay(row && row.archive_snapshot) || "not recorded";
  return `Vessel records refreshed ${vessel}. Archive snapshot ${archive}.`;
}

function optionGroup(id, legend, buttons) {
  return `<fieldset class="fu-fieldset"><legend>${legend}</legend><div class="fu-choices" id="${id}">${buttons}</div></fieldset>`;
}

export const followupMarkup = `
<div class="card" id="fu-report-view" hidden>
  <div class="btn-group"><button type="button" class="secondary tap" id="fu-back">‹ Back</button></div>
  <h2>Follow-up report</h2>
  <p class="hint">Who haven't we heard from</p>
  ${optionGroup("fu-window", "No contact for", "")}
  <fieldset class="fu-fieldset"><legend>Show</legend>
    <div class="fu-choices" id="fu-view">
      <button type="button" class="fu-choice tap" data-fu-view="customers" aria-pressed="true">Customers <span class="fu-selected-word">Selected</span></button>
      <button type="button" class="fu-choice tap" data-fu-view="vessels" aria-pressed="false">Vessels</button>
    </div>
  </fieldset>
  ${optionGroup("fu-lookback", "Last contact within the past", "")}
  ${optionGroup("fu-sort", "Sort", "")}
  <p id="fu-window-words" class="fu-status" role="status"></p>
  <div id="fu-results" aria-live="polite"></div>
  <button type="button" class="secondary tap" id="fu-more" hidden>Show more</button>
  <p id="fu-freshness" class="hint"></p>
</div>
<div class="card" id="fu-history-view" hidden>
  <div class="btn-group"><button type="button" class="secondary tap" id="fu-history-back">‹ Back</button></div>
  <h2 id="fu-history-title">Customer history</h2>
  <div id="fu-history-body"></div>
</div>`;

export function installFollowup(opts) {
  const $ = id => document.getElementById(id);
  const reportView = $("fu-report-view");
  const historyView = $("fu-history-view");
  if (!reportView || !historyView) return null;

  const onBackToLanding = opts && typeof opts.onBackToLanding === "function" ? opts.onBackToLanding : null;
  const onOpenCustomer = opts && typeof opts.onOpenCustomer === "function" ? opts.onOpenCustomer : null;
  const onOpenVessel = opts && typeof opts.onOpenVessel === "function" ? opts.onOpenVessel : null;
  const getEsc = () => (window.InmarShop && window.InmarShop.escapeHtml) || defaultEsc;

  const state = {
    view: "customers",
    window: "1y",
    lookback: "3y",
    sort: "oldest",
    offset: 0,
    rows: [],
    total: 0
  };
  let seq = 0;

  function paintChoices() {
    $("fu-window").innerHTML = choiceButtons(WINDOW_OPTIONS, state.window, "data-fu-window");
    $("fu-lookback").innerHTML = choiceButtons(LOOKBACK_OPTIONS, state.lookback, "data-fu-lookback");
    $("fu-sort").innerHTML = choiceButtons(SORT_OPTIONS, state.sort, "data-fu-sort");
    $("fu-view").querySelectorAll("[data-fu-view]").forEach(btn => {
      const on = btn.getAttribute("data-fu-view") === state.view;
      btn.classList.toggle("fu-choice-selected", on);
      btn.setAttribute("aria-pressed", on ? "true" : "false");
      const word = btn.querySelector(".fu-selected-word");
      if (on && !word) btn.insertAdjacentHTML("beforeend", ' <span class="fu-selected-word">Selected</span>');
      if (!on && word) word.remove();
    });
    $("fu-window-words").textContent =
      `Showing ${state.view === "vessels" ? "Vessels" : "Customers"} with no contact for ${windowLabel(state.window)}. `
      + `Last contact within the past: ${lookbackLabel(state.lookback)}. Sort: ${sortLabel(state.sort)}.`;
  }

  function hideAll() {
    reportView.hidden = true;
    historyView.hidden = true;
  }

  async function loadFreshness() {
    const el = $("fu-freshness");
    let api;
    try { api = shop(); } catch (e) { api = null; }
    if (!api || !api.supabaseClient) { el.textContent = ""; return; }
    try {
      const res = await api.supabaseClient.rpc("crm_followup_freshness");
      const row = Array.isArray(res && res.data) ? res.data[0] : (res && res.data);
      el.textContent = freshnessLine(row || {});
    } catch (e) {
      el.textContent = "";
    }
  }

  async function loadReport(reset) {
    const my = ++seq;
    if (reset) {
      state.offset = 0;
      state.rows = [];
    }
    paintChoices();
    const box = $("fu-results");
    let api;
    try { api = shop(); } catch (e) { api = null; }
    if (!api || !api.supabaseClient || !api.currentUser || !api.currentUser()) {
      box.innerHTML = '<p class="hint">Sign in to see the follow-up report.</p>';
      $("fu-more").hidden = true;
      return;
    }
    if (reset) box.innerHTML = '<p class="hint">Loading…</p>';
    let res;
    try {
      res = await api.supabaseClient.rpc("crm_followup_report", {
        p_view: state.view,
        p_window: state.window,
        p_lookback: state.lookback,
        p_sort: state.sort,
        p_offset: state.offset,
        p_limit: FOLLOWUP_PAGE
      });
    } catch (e) {
      if (my !== seq) return;
      box.innerHTML = '<p class="cust-error">Couldn\'t load the follow-up report — try again.</p>';
      return;
    }
    if (my !== seq) return;
    if (res && res.error) {
      box.innerHTML = isSqlMissingError(res.error)
        ? '<p class="hint">The follow-up report SQL step hasn\'t been run.</p>'
        : '<p class="cust-error">Couldn\'t load the follow-up report — try again.</p>';
      $("fu-more").hidden = true;
      return;
    }
    const page = (res && res.data) || [];
    state.rows = reset ? page : state.rows.concat(page);
    state.total = page.length ? Number(page[0].total_count || state.rows.length) : state.rows.length;
    if (!state.rows.length) {
      box.innerHTML = '<p class="hint">No customers or vessels match these filters.</p>';
    } else {
      box.innerHTML = renderFollowupRowsHtml(state.rows, state.view, getEsc());
    }
    $("fu-more").hidden = state.rows.length >= state.total || page.length < FOLLOWUP_PAGE;
    if (reset) loadFreshness();
  }

  async function openHistory(row) {
    reportView.hidden = true;
    historyView.hidden = false;
    $("fu-history-title").textContent = (row && row.name) || "Customer history";
    $("fu-history-body").innerHTML = '<p class="hint">Loading…</p>';
    if (typeof window.scrollTo === "function") window.scrollTo(0, 0);
    let api;
    try { api = shop(); } catch (e) { api = null; }
    if (!api || !api.supabaseClient) {
      $("fu-history-body").innerHTML = '<p class="hint">Sign in to see customer history.</p>';
      return;
    }
    try {
      const res = await api.supabaseClient.rpc("crm_customer_history", { p_key: row.key });
      if (res && res.error) {
        $("fu-history-body").innerHTML = isSqlMissingError(res.error)
          ? '<p class="hint">The follow-up report SQL step hasn\'t been run.</p>'
          : '<p class="cust-error">Couldn\'t load customer history — try again.</p>';
        return;
      }
      $("fu-history-body").innerHTML = renderHistoryHtml(res && res.data, getEsc());
    } catch (e) {
      $("fu-history-body").innerHTML = '<p class="cust-error">Couldn\'t load customer history — try again.</p>';
    }
  }

  function open() {
    historyView.hidden = true;
    reportView.hidden = false;
    if (typeof window.scrollTo === "function") window.scrollTo(0, 0);
    loadReport(true);
  }

  function showReport() {
    historyView.hidden = true;
    reportView.hidden = false;
  }

  reportView.addEventListener("click", ev => {
    const t = ev.target;
    if (!t || !t.closest) return;
    if (t.closest("#fu-back")) {
      hideAll();
      if (onBackToLanding) onBackToLanding();
      return;
    }
    const win = t.closest("[data-fu-window]");
    if (win) { state.window = win.getAttribute("data-fu-window"); loadReport(true); return; }
    const look = t.closest("[data-fu-lookback]");
    if (look) { state.lookback = look.getAttribute("data-fu-lookback"); loadReport(true); return; }
    const sort = t.closest("[data-fu-sort]");
    if (sort) { state.sort = sort.getAttribute("data-fu-sort"); loadReport(true); return; }
    const view = t.closest("[data-fu-view]");
    if (view) { state.view = view.getAttribute("data-fu-view"); loadReport(true); return; }
    if (t.closest("#fu-more")) {
      state.offset = state.rows.length;
      loadReport(false);
      return;
    }
    const rowBtn = t.closest("button.fu-row");
    if (!rowBtn) return;
    const row = state.rows[Number(rowBtn.getAttribute("data-fu-i"))];
    if (!row) return;
    if (state.view === "vessels" && row.vessel_id && onOpenVessel) {
      hideAll();
      onOpenVessel(row);
      return;
    }
    if (row.customer_id && onOpenCustomer) {
      hideAll();
      onOpenCustomer(row.customer_id);
      return;
    }
    openHistory(row);
  });

  historyView.addEventListener("click", ev => {
    const t = ev.target;
    if (!t || !t.closest) return;
    if (t.closest("#fu-history-back")) {
      showReport();
      return;
    }
    const ves = t.closest("[data-fu-vessel]");
    if (ves && onOpenVessel) {
      hideAll();
      onOpenVessel({ vessel_id: ves.getAttribute("data-fu-vessel"), name: ves.textContent });
    }
  });

  paintChoices();
  return { open, hideAll, showReport, getState: () => ({ ...state }) };
}
