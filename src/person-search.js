// CRM C4 Find by person screen (inside the Customers tab).
// Calls public.crm_person_search(p_q, p_limit) only. Matches stored text on the
// server. Returned contact, sender, and subject text is already masked.
// Colorblind-safe: groups and Did you mean use text labels, never color alone.

import { suggestIsClosed } from "./search-clear.js";
import { OUTLOOK_MAIL_URL } from "./vessel-detail.js";

export const PERSON_SEARCH_CAP = 20;
export const PERSON_SEARCH_MAX_CHARS = 100;
export const PERSON_DEBOUNCE_MS = 250;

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

export function isPersonSqlMissingError(error) {
  const raw = [error && error.code, error && error.message, error && error.details, error && error.hint]
    .filter(Boolean).map(String).join(" ");
  return /42883|PGRST202|could not find the function|crm_person_search.*does not exist/i.test(raw);
}

export function groupPersonResults(rows) {
  const list = Array.isArray(rows) ? rows : [];
  const groups = { vessel: [], job: [], email: [] };
  const didYouMean = [];
  let noMatchRow = null;

  for (const row of list) {
    if (!row) continue;
    if (row.tier === "no_match") {
      if (!noMatchRow) noMatchRow = row;
      continue;
    }
    if (row.tier === "did_you_mean") {
      didYouMean.push(row);
      continue;
    }
    if (row.result_group === "vessel" || row.result_group === "job" || row.result_group === "email") {
      groups[row.result_group].push(row);
    }
  }

  const matchHits = groups.vessel.length + groups.job.length + groups.email.length;
  return { groups, didYouMean, noMatchRow, matchHits };
}

function hitButton(row, idx, esc) {
  const date = row.hit_date ? String(row.hit_date) : "";
  return `<li><button type="button" class="person-hit tap" data-person-i="${idx}">`
    + `<div class="person-hit-top"><span class="person-hit-name">${esc(row.title || "Untitled")}</span></div>`
    + (date ? `<div class="person-meta">${esc(date)}</div>` : "")
    + (row.subtitle ? `<div class="person-meta">${esc(row.subtitle)}</div>` : "")
    + (row.matched_on ? `<div class="person-matched">${esc(row.matched_on)}</div>` : "")
    + `</button></li>`;
}

export function renderPersonResultsHtml(state, q, rows, escFn) {
  const esc = escFn || defaultEsc;
  if (state === "empty") return "";
  if (state === "nonstaff") return "";
  if (state === "signin") {
    return '<div class="ves-state-box" role="status"><p>Sign in to find a person.</p></div>';
  }
  if (state === "short") {
    return '<p class="hint">Type 2 or more letters.</p>';
  }
  if (state === "loading") {
    return '<p class="hint">Searching…</p>';
  }
  if (state === "sql_missing") {
    return `<div class="ves-state-box" role="alert"><h3>Find by person isn't set up yet</h3><p>The Find by person SQL step hasn't been run.</p></div>`;
  }
  if (state === "error") {
    return `<div class="ves-state-box" role="alert"><p class="cust-error">Couldn't search — try again.</p><button type="button" class="secondary tap" id="person-retry">Try again</button></div>`;
  }
  if (state === "too_long") {
    return `<div class="ves-state-box" role="status"><h3>Search text too long</h3><p>Use 100 characters or fewer.</p></div>`;
  }

  const list = Array.isArray(rows) ? rows : [];
  if (list.length === 0) return "";

  const { groups, didYouMean, noMatchRow, matchHits } = groupPersonResults(list);

  if (matchHits === 0 && didYouMean.length === 0) {
    const typed = esc(q || "");
    return `<div class="ves-state-box" role="status"><h3>No match</h3><p>No person matches '${typed}'. Try a last name or a company name.</p></div>`;
  }

  const parts = [];
  let rowIdx = 0;
  const order = [
    ["vessel", "Vessels"],
    ["job", "Jobs"],
    ["email", "Emails"]
  ];
  for (const [key, label] of order) {
    const items = groups[key];
    parts.push(`<section class="person-group" aria-label="${esc(label)} results">`);
    parts.push(`<h3 class="person-group-head">${esc(label)} <span>(${items.length})</span></h3>`);
    if (!items.length) {
      parts.push('<p class="hint">None in this group.</p>');
    } else {
      parts.push('<ul class="ves-list">');
      for (const r of items) {
        parts.push(hitButton(r, rowIdx++, esc));
      }
      parts.push("</ul>");
    }
    parts.push("</section>");
  }

  if (didYouMean.length) {
    parts.push('<section class="person-group person-dym" aria-label="Did you mean">');
    parts.push(`<h3 class="person-group-head">Did you mean <span>(${didYouMean.length})</span></h3>`);
    parts.push('<p class="ves-tier-note">Similar names only. Nothing opens until you tap a row.</p>');
    parts.push('<ul class="ves-list">');
    for (const r of didYouMean) {
      parts.push(hitButton(r, rowIdx++, esc));
    }
    parts.push("</ul></section>");
  }

  if (noMatchRow && matchHits === 0 && didYouMean.length === 0) {
    parts.push('<p class="hint">No match</p>');
  }
  return parts.join("");
}

export function flattenPersonHits(rows) {
  const { groups, didYouMean } = groupPersonResults(rows);
  return [...groups.vessel, ...groups.job, ...groups.email, ...didYouMean];
}

export const personSearchMarkup = `
<div class="card" id="person-search-view" hidden>
  <div class="btn-group"><button type="button" class="secondary tap" id="person-back">‹ Back</button></div>
  <h2>Find by person</h2>
  <label for="person-search">Find by person</label>
  <input type="search" id="person-search" name="person-lookup" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" enterkeyhint="search" placeholder="Type a contact or sender name">
  <p class="hint" id="person-help">Type 2 or more letters of a contact or sender name.</p>
  <div id="person-results" aria-live="polite" aria-busy="false"></div>
</div>`;

export function installPersonSearch(opts) {
  const $ = id => document.getElementById(id);
  const view = $("person-search-view");
  const input = $("person-search");
  const resultsBox = $("person-results");
  if (!view || !input || !resultsBox) return null;

  const onBackToLanding = opts && typeof opts.onBackToLanding === "function" ? opts.onBackToLanding : null;
  const onOpenVessel = opts && typeof opts.onOpenVessel === "function" ? opts.onOpenVessel : null;
  const onOpenCustomer = opts && typeof opts.onOpenCustomer === "function" ? opts.onOpenCustomer : null;
  const getEsc = () => (window.InmarShop && window.InmarShop.escapeHtml) || defaultEsc;

  let flatHits = [];
  let searchSeq = 0;
  let searchTimer = null;

  function setResults(state, q, rows) {
    resultsBox.setAttribute("aria-busy", state === "loading" ? "true" : "false");
    resultsBox.innerHTML = renderPersonResultsHtml(state, q || "", rows || [], getEsc());
    flatHits = state === "list" ? flattenPersonHits(rows) : [];
  }

  async function runSearch() {
    clearTimeout(searchTimer);
    const seq = ++searchSeq;
    if (suggestIsClosed(input)) {
      setResults("empty");
      return;
    }
    const q = input.value.trim();
    if (Array.from(input.value).length > PERSON_SEARCH_MAX_CHARS) {
      setResults("too_long");
      return;
    }
    if (!q) {
      setResults("empty");
      return;
    }
    let api;
    try { api = shop(); } catch (e) { api = null; }
    if (!api || !api.supabaseClient || !api.currentUser || !api.currentUser()) {
      setResults("signin");
      return;
    }
    if (q.length < 2) {
      setResults("short");
      return;
    }
    setResults("loading");
    let res;
    try {
      res = await api.supabaseClient.rpc("crm_person_search", { p_q: q, p_limit: PERSON_SEARCH_CAP });
    } catch (e) {
      if (seq !== searchSeq) return;
      setResults("error");
      return;
    }
    if (seq !== searchSeq) return;
    if (res && res.error) {
      setResults(isPersonSqlMissingError(res.error) ? "sql_missing" : "error");
      return;
    }
    const data = (res && res.data) || [];
    if (!data.length) {
      setResults("nonstaff");
      return;
    }
    setResults("list", q, data);
  }

  function openSearch() {
    view.hidden = false;
    if (input.value.trim()) runSearch();
    else {
      let api;
      try { api = shop(); } catch (e) { api = null; }
      if (!api || !api.supabaseClient || !api.currentUser || !api.currentUser()) setResults("signin");
      else setResults("empty");
    }
  }

  function hideAll() {
    clearTimeout(searchTimer);
    searchSeq++;
    view.hidden = true;
  }

  async function openHit(row) {
    if (!row || row.tier === "no_match") return;
    if (row.result_group === "vessel" && row.vessel_id && onOpenVessel) {
      onOpenVessel(row.vessel_id);
      return;
    }
    if (row.result_group === "email") {
      if (row.vessel_id && onOpenVessel) {
        onOpenVessel(row.vessel_id);
        return;
      }
      const link = document.createElement("a");
      link.href = OUTLOOK_MAIL_URL;
      link.target = "_blank";
      link.rel = "noopener noreferrer";
      link.click();
      return;
    }
    if (row.job_kind === "archive_quote" && row.company && row.old_id != null) {
      const url = "archive.html?co=" + encodeURIComponent(row.company)
        + "&view=record&kind=quote&id=" + encodeURIComponent(String(row.old_id));
      window.location.href = url;
      return;
    }
    if (row.job_kind === "app_customer" && row.app_id && onOpenCustomer) {
      onOpenCustomer(row.app_id);
      return;
    }
    if (row.job_kind === "app_quote" && row.app_id && typeof window.openFindDoc === "function") {
      if (typeof window.showPanel === "function") window.showPanel("find");
      await window.openFindDoc("quote", row.app_id);
      return;
    }
    if (row.job_kind === "app_invoice") {
      const invoiceId = String(row.id || "").replace(/^invoice:/, "");
      if (invoiceId && typeof window.openFindDoc === "function") {
        if (typeof window.showPanel === "function") window.showPanel("find");
        await window.openFindDoc("invoice", invoiceId);
      }
    }
  }

  input.addEventListener("input", () => {
    clearTimeout(searchTimer);
    searchSeq++;
    const q = input.value.trim();
    if (!q) {
      setResults("empty");
      return;
    }
    setResults("empty");
    if (Array.from(input.value).length > PERSON_SEARCH_MAX_CHARS) {
      runSearch();
      return;
    }
    searchTimer = setTimeout(runSearch, PERSON_DEBOUNCE_MS);
  });

  resultsBox.addEventListener("click", ev => {
    if (ev.target && ev.target.closest && ev.target.closest("#person-retry")) {
      runSearch();
      return;
    }
    const hit = ev.target && ev.target.closest ? ev.target.closest("button.person-hit") : null;
    if (!hit) return;
    const row = flatHits[Number(hit.dataset.personI)];
    if (row) openHit(row);
  });

  $("person-back").addEventListener("click", () => {
    hideAll();
    if (onBackToLanding) onBackToLanding();
  });

  return { openSearch, hideAll, runSearch };
}
