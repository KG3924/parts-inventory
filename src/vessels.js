// Vessels V6 manual staff search screen (inside the Customers tab).
// Calls public.vessel_search(p_q, p_limit) only. No web-request reading or prefill.
// Colorblind-safe: every tier uses an explicit text label, distinct symbol, and border style.

import { suggestIsClosed } from "./search-clear.js";
import { dismissIosDocumentHint, formatDetailHeading, isDetailSqlMissing, renderVesselDetailHtml } from "./vessel-detail.js";

export const VESSEL_SEARCH_CAP = 20;
export const VESSEL_SEARCH_MAX_CHARS = 100;
export const VESSEL_DEBOUNCE_MS = 250;

export const TIER_META = {
  exact: {
    key: "exact",
    label: "Exact",
    symbol: "✓",
    note: ""
  },
  same_base_part: {
    key: "same_base_part",
    label: "Same base part",
    symbol: "◆",
    note: "Matches the same base part number with a different prefix."
  },
  did_you_mean: {
    key: "did_you_mean",
    label: "Did you mean",
    symbol: "△",
    note: "Suggestions only — not exact matches."
  }
};

export const TIER_ORDER = ["exact", "same_base_part", "did_you_mean"];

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

export function levelTag(row) {
  if (!row) return "";
  if (row.is_dropped || row.level === "non_vessel") return "Not a vessel";
  if (row.level === "class") return "Class";
  if (row.level === "program") return "Program";
  if (row.level === "customer") return "Customer";
  return "";
}

export function displayVesselTitle(row) {
  if (!row) return "";
  const name = row.name || row.vessel_key || "Unknown";
  if (row.is_dropped || row.level === "non_vessel") {
    return `Documents filed under ${name} (not a vessel)`;
  }
  return name;
}

export function parseTypedPatternHint(raw) {
  const s = String(raw || "").trim();
  if (!s) return null;
  let m = s.match(/^\s*(.*?)\s*(?:vessel|project|m\/?v)\s*:\s*(.+?)\s*$/i);
  if (m && m[2].trim()) {
    return { vessel: m[2].trim(), company: m[1].trim() || null };
  }
  m = s.match(/^\s*(.+?)\s+(?:for|on\s+behalf\s+of)\s+(.+?)\s*$/i);
  if (m && m[1].trim() && m[2].trim()) {
    return { vessel: m[2].trim(), company: m[1].trim() };
  }
  return null;
}

export function isSqlMissingError(error) {
  const raw = [error && error.code, error && error.message, error && error.details, error && error.hint]
    .filter(Boolean).map(String).join(" ");
  return /42883|PGRST202|could not find the function|vessel_search.*does not exist/i.test(raw);
}

export function groupVesselResults(rows) {
  const list = Array.isArray(rows) ? rows : [];
  const groups = { exact: [], same_base_part: [], did_you_mean: [] };
  let noMatchRow = null;

  for (const row of list) {
    if (!row) continue;
    const tier = row.match_tier || (row.match_kind === "no_match" ? "no_match" : (row.is_suggestion ? "did_you_mean" : "exact"));
    if (tier === "no_match" || row.match_kind === "no_match" || !row.vessel_id) {
      if (!noMatchRow) noMatchRow = row;
      continue;
    }
    if (tier === "exact" || tier === "same_base_part" || tier === "did_you_mean") {
      groups[tier].push(row);
    } else {
      groups.did_you_mean.push(row);
    }
  }

  const totalHits = groups.exact.length + groups.same_base_part.length + groups.did_you_mean.length;
  return { groups, noMatchRow, totalHits };
}

export function renderVesselResultsHtml(state, q, rows, escFn) {
  const esc = escFn || defaultEsc;
  if (state === "empty") return "";
  if (state === "nonstaff") return "";
  if (state === "signin") {
    return '<div class="ves-state-box" role="status"><p>Sign in to see vessels.</p></div>';
  }
  if (state === "short") {
    return '<p class="hint">Type 2 or more characters.</p>';
  }
  if (state === "loading") {
    return '<p class="hint">Searching…</p>';
  }
  if (state === "sql_missing") {
    return `<div class="ves-state-box" role="alert"><h3>Vessels isn't set up yet</h3><p>The Vessels SQL step hasn't been run.</p></div>`;
  }
  if (state === "error") {
    return `<div class="ves-state-box" role="alert"><p class="cust-error">Couldn't search vessels — try again.</p><button type="button" class="secondary tap" id="ves-retry">Try again</button></div>`;
  }

  const list = Array.isArray(rows) ? rows : [];
  // Authenticated non-staff receive 0 rows from the RPC (not even a no_match row). Show nothing.
  if (list.length === 0) return "";

  const { groups, noMatchRow, totalHits } = groupVesselResults(list);

  if (totalHits === 0 && noMatchRow) {
    const reason = String(noMatchRow.matched_on || "");
    if (/too long|100 characters/i.test(reason)) {
      return `<div class="ves-state-box" role="status"><h3><span aria-hidden="true">⚠ </span>Search text too long</h3><p>${esc(reason)}</p></div>`;
    }
    if (/2 or more characters/i.test(reason)) {
      return '<p class="hint">Type 2 or more characters.</p>';
    }
    return `<div class="ves-state-box" role="status"><h3><span aria-hidden="true">✕ </span>No match / unknown vessel</h3><p>No vessel, project or program matches “${esc(q)}”. Try a hull number, a part number, a PO or quote number, or one keyword.</p></div>`;
  }

  const parts = [];
  const hint = parseTypedPatternHint(q);
  if (hint) {
    parts.push(
      `<p class="hint">Searched for vessel: <strong>${esc(hint.vessel)}</strong>.`
      + (hint.company ? ` Ranked with company: <strong>${esc(hint.company)}</strong>.` : "")
      + "</p>"
    );
  }

  let rowIdx = 0;
  for (const tierKey of TIER_ORDER) {
    const items = groups[tierKey];
    if (!items.length) continue;
    const meta = TIER_META[tierKey];
    parts.push(`<section class="ves-tier ves-tier-${meta.key}" aria-label="${esc(meta.label)} results">`);
    parts.push(`<h3 class="ves-tier-head"><span aria-hidden="true">${meta.symbol}</span> ${esc(meta.label)} <span>(${items.length})</span></h3>`);
    if (meta.note) parts.push(`<p class="ves-tier-note">${esc(meta.note)}</p>`);
    parts.push('<ul class="ves-list">');
    for (const r of items) {
      const idx = rowIdx++;
      const tag = levelTag(r);
      const title = displayVesselTitle(r);
      const metaBits = [];
      if (r.hull_no) metaBits.push(`Hull ${r.hull_no}`);
      if (r.builder) metaBits.push(r.builder);
      if (r.last_contact) metaBits.push(`Last contact: ${r.last_contact}`);
      const href = "#vessel/" + encodeURIComponent(r.vessel_key || r.vessel_id || "");
      parts.push(
        `<li><a class="ves-hit" href="${esc(href)}" data-ves-i="${idx}" data-vessel-id="${esc(r.vessel_id || "")}" data-vessel-key="${esc(r.vessel_key || "")}">`
        + `<div class="ves-hit-top"><span class="ves-hit-name">${esc(title)}</span>`
        + `<span>`
        + (tag ? `<span class="ves-pill">${esc(tag)}</span> ` : "")
        + `<span class="ves-pill ves-pill-${meta.key}"><span aria-hidden="true">${meta.symbol}</span> ${esc(meta.label)}</span>`
        + (r.is_active === false ? ` <span class="ves-pill">Inactive</span>` : "")
        + `</span></div>`
        + (metaBits.length ? `<div class="ves-meta">${esc(metaBits.join(" · "))}</div>` : "")
        + (r.matched_on ? `<div class="ves-matched"><strong>Matched on:</strong> ${esc(r.matched_on)}</div>` : "")
        + (r.original_value ? `<div class="ves-orig"><strong>Original:</strong> <code>${esc(r.original_value)}</code></div>` : "")
        + `</a></li>`
      );
    }
    parts.push("</ul></section>");
  }

  if (totalHits >= VESSEL_SEARCH_CAP) {
    parts.push(`<p class="hint">Showing the best ${VESSEL_SEARCH_CAP}. Type more to narrow it.</p>`);
  }
  return parts.join("");
}

export const vesselsMarkup = `
<div class="card" id="ves-search-view" hidden>
  <div class="btn-group"><button type="button" class="secondary tap" id="ves-back">‹ Back</button></div>
  <h2>Vessels</h2>
  <label for="ves-search">Find a vessel</label>
  <input type="search" id="ves-search" name="vessel-lookup" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" enterkeyhint="search" aria-describedby="ves-help" placeholder="Name, keyword, hull, customer, part #, NSN, serial, PO, quote, invoice or FFS ref">
  <p class="hint" id="ves-help">Type a name, keyword, part number or reference. You can also type 'vessel: &lt;name&gt;' or '&lt;company&gt; FOR &lt;vessel&gt;'. Use 100 characters or fewer.</p>
  <div id="ves-results" aria-live="polite" aria-busy="false"></div>
  <div id="ves-recent" class="ves-recent" hidden></div>
</div>
<div class="card" id="ves-detail-view" hidden>
  <div class="btn-group"><button type="button" class="secondary tap" id="ves-detail-back">‹ Back</button></div>
  <h2 id="ves-detail-title" tabindex="-1">Vessel</h2>
  <div id="ves-detail-body"></div>
</div>`;

export function installVessels(opts) {
  const $ = id => document.getElementById(id);
  const searchView = $("ves-search-view");
  const detailView = $("ves-detail-view");
  const input = $("ves-search");
  const resultsBox = $("ves-results");
  const recentBox = $("ves-recent");
  if (!searchView || !detailView || !input || !resultsBox) return null;

  const onBackToLanding = opts && typeof opts.onBackToLanding === "function" ? opts.onBackToLanding : null;
  const onFollowupBack = opts && typeof opts.onFollowupBack === "function" ? opts.onFollowupBack : null;
  const onPersonBack = opts && typeof opts.onPersonBack === "function" ? opts.onPersonBack : null;
  let detailReturn = "search";
  const getEsc = () => (window.InmarShop && window.InmarShop.escapeHtml) || defaultEsc;

  let flatHits = [];
  let recent = [];
  let searchSeq = 0;
  let detailSeq = 0;
  let searchTimer = null;
  let selectedHit = null;
  let currentDetail = null;
  let currentDetailId = null;
  let currentDetailFallbackRow = null;
  let detailExpanded = {};

  function focusElement(el) {
    if (el && typeof el.focus === "function") el.focus();
  }

  function renderRecent() {
    if (!recentBox) return;
    if (!recent.length || input.value.trim().length > 0) {
      recentBox.hidden = true;
      recentBox.innerHTML = "";
      return;
    }
    const esc = getEsc();
    recentBox.hidden = false;
    recentBox.innerHTML = '<p class="ves-recent-head">Opened this session</p><ul class="ves-list">'
      + recent.map((r, i) => `<li><a class="ves-hit" href="#vessel/${esc(encodeURIComponent(r.vessel_key || r.vessel_id || ""))}" data-ves-recent="${i}"><span class="ves-hit-name">${esc(displayVesselTitle(r))}</span></a></li>`).join("")
      + "</ul>";
  }

  function rememberRecent(row) {
    if (!row || !row.vessel_id) return;
    recent = [row, ...recent.filter(x => x.vessel_id !== row.vessel_id)].slice(0, 5);
  }

  function setResults(state, q, rows) {
    resultsBox.setAttribute("aria-busy", state === "loading" ? "true" : "false");
    resultsBox.innerHTML = renderVesselResultsHtml(state, q || "", rows || [], getEsc());
    if (state === "list") {
      const { groups } = groupVesselResults(rows);
      flatHits = [...groups.exact, ...groups.same_base_part, ...groups.did_you_mean];
    } else {
      flatHits = [];
    }
    renderRecent();
  }

  function renderFallbackDetail(row, note) {
    const esc = getEsc();
    const tag = levelTag(row);
    const tierKey = row.match_tier && TIER_META[row.match_tier] ? row.match_tier : (row.is_suggestion ? "did_you_mean" : "exact");
    const meta = TIER_META[tierKey];
    $("ves-detail-title").textContent = displayVesselTitle(row);
    $("ves-detail-body").innerHTML =
      `<p><span class="ves-pill ves-pill-${meta.key}"><span aria-hidden="true">${meta.symbol}</span> ${esc(meta.label)}</span>`
      + (tag ? ` <span class="ves-pill">${esc(tag)}</span>` : "")
      + `</p><dl class="ves-detail-dl">`
      + `<dt>Vessel key</dt><dd><code>${esc(row.vessel_key || "—")}</code></dd>`
      + `<dt>Vessel ID</dt><dd><code>${esc(row.vessel_id || "—")}</code></dd>`
      + (row.hull_no ? `<dt>Hull</dt><dd>${esc(row.hull_no)}</dd>` : "")
      + (row.builder ? `<dt>Builder</dt><dd>${esc(row.builder)}</dd>` : "")
      + (row.last_contact ? `<dt>Last contact</dt><dd>${esc(row.last_contact)}</dd>` : "")
      + (row.matched_on ? `<dt>Matched on</dt><dd>${esc(row.matched_on)}</dd>` : "")
      + (row.original_value ? `<dt>Original</dt><dd><code>${esc(row.original_value)}</code></dd>` : "")
      + `</dl><p class="hint" style="margin-top:0.85rem;">${esc(note)}</p>`;
  }

  function paintLoadedDetail() {
    const body = $("ves-detail-body");
    body.setAttribute("aria-busy", "false");
    if (!currentDetail) {
      body.innerHTML = "";
      return;
    }
    if (currentDetail.found === false) {
      $("ves-detail-title").textContent = "Vessel not found";
    } else if (currentDetail.vessel) {
      $("ves-detail-title").textContent = formatDetailHeading(currentDetail.vessel);
    }
    body.innerHTML = renderVesselDetailHtml(currentDetail, { expanded: detailExpanded }, getEsc());
  }

  async function loadDetailById(vesselId, fallbackRow, hit) {
    const seq = ++detailSeq;
    currentDetail = null;
    currentDetailId = vesselId;
    currentDetailFallbackRow = fallbackRow || null;
    detailExpanded = {};
    if (hit !== undefined) selectedHit = hit || null;
    if (fallbackRow) rememberRecent(fallbackRow);

    const titleEl = $("ves-detail-title");
    const bodyEl = $("ves-detail-body");
    titleEl.textContent = fallbackRow ? displayVesselTitle(fallbackRow) : "Vessel";
    searchView.hidden = true;
    detailView.hidden = false;
    if (typeof window.scrollTo === "function") window.scrollTo(0, 0);
    focusElement(titleEl);

    let api;
    try { api = shop(); } catch (e) { api = null; }
    if (!api || !api.supabaseClient || !api.currentUser || !api.currentUser()) {
      bodyEl.setAttribute("aria-busy", "false");
      bodyEl.innerHTML = '<div class="ves-state-box" role="status"><p>Sign in to see vessels.</p></div>';
      return;
    }

    bodyEl.setAttribute("aria-busy", "true");
    bodyEl.innerHTML = '<p class="hint">Loading vessel details…</p>';

    let res;
    try {
      res = await api.supabaseClient.rpc("vessel_detail", { p_vessel_id: vesselId });
    } catch (e) {
      if (seq !== detailSeq) return;
      bodyEl.setAttribute("aria-busy", "false");
      bodyEl.innerHTML = `<div class="ves-state-box" role="alert"><p class="cust-error">Couldn't load vessel details — try again.</p><button type="button" class="secondary tap" id="ves-detail-retry">Try again</button></div>`;
      return;
    }
    if (seq !== detailSeq) return;

    if (res && res.error) {
      bodyEl.setAttribute("aria-busy", "false");
      if (isDetailSqlMissing(res.error) && fallbackRow) {
        renderFallbackDetail(fallbackRow, "Full vessel details aren't set up yet. The Vessels V7 SQL step hasn't been run.");
        return;
      }
      if (isDetailSqlMissing(res.error)) {
        bodyEl.innerHTML = `<div class="ves-state-box" role="alert"><h3>Vessel details aren't set up yet</h3><p>The Vessels V7 SQL step hasn't been run.</p></div>`;
        return;
      }
      bodyEl.innerHTML = `<div class="ves-state-box" role="alert"><p class="cust-error">Couldn't load vessel details — try again.</p><button type="button" class="secondary tap" id="ves-detail-retry">Try again</button></div>`;
      return;
    }

    const payload = res ? res.data : null;
    // Authenticated non-staff receive NULL from public.vessel_detail: show nothing identifying.
    if (payload == null) {
      bodyEl.setAttribute("aria-busy", "false");
      titleEl.textContent = "Not available";
      bodyEl.innerHTML = "";
      return;
    }
    currentDetail = payload;
    if (payload.vessel && payload.vessel.id) {
      rememberRecent({
        vessel_id: payload.vessel.id,
        vessel_key: payload.vessel.vessel_key,
        name: payload.vessel.name,
        level: payload.vessel.level,
        is_dropped: payload.vessel.is_dropped
      });
    }
    paintLoadedDetail();
  }

  function openDetail(row, hit) {
    if (!row || !row.vessel_id) return;
    detailReturn = "search";
    loadDetailById(row.vessel_id, row, hit);
  }

  function openDetailFromFollowup(row) {
    if (!row || !row.vessel_id) return;
    detailReturn = "followup";
    loadDetailById(row.vessel_id, row);
  }

  function openDetailFromPerson(vesselId) {
    if (!vesselId) return;
    detailReturn = "person";
    loadDetailById(vesselId, null);
  }

  function showTooLong() {
    setResults("list", input.value, [{
      vessel_id: null,
      match_tier: "no_match",
      match_kind: "no_match",
      matched_on: "Search text is too long; use 100 characters or fewer",
      original_value: null,
      is_suggestion: false
    }]);
    input.setAttribute("aria-invalid", "true");
  }

  async function runSearch() {
    clearTimeout(searchTimer);
    const seq = ++searchSeq;
    if (suggestIsClosed(input)) {
      setResults("empty");
      return;
    }
    const q = input.value.trim();
    input.setAttribute("aria-invalid", "false");
    if (Array.from(input.value).length > VESSEL_SEARCH_MAX_CHARS) {
      let current;
      try { current = shop(); } catch (e) { current = null; }
      if (!current || !current.supabaseClient || !current.currentUser || !current.currentUser()) setResults("signin");
      else showTooLong();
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
    if (q.length < 2 && !/^\d$/.test(q)) {
      setResults("short");
      return;
    }
    setResults("loading");
    let res;
    try {
      res = await api.supabaseClient.rpc("vessel_search", { p_q: q, p_limit: VESSEL_SEARCH_CAP });
    } catch (e) {
      if (seq !== searchSeq) return;
      setResults("error");
      return;
    }
    if (seq !== searchSeq) return;
    if (res && res.error) {
      setResults(isSqlMissingError(res.error) ? "sql_missing" : "error");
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
    detailView.hidden = true;
    searchView.hidden = false;
    if (input.value.trim()) {
      runSearch();
    } else {
      let api;
      try { api = shop(); } catch (e) { api = null; }
      if (!api || !api.supabaseClient || !api.currentUser || !api.currentUser()) {
        setResults("signin");
      } else {
        setResults("empty");
      }
    }
  }

  function hideAll() {
    clearTimeout(searchTimer);
    searchSeq++;
    detailSeq++;
    detailReturn = "search";
    searchView.hidden = true;
    detailView.hidden = true;
  }

  input.addEventListener("input", () => {
    clearTimeout(searchTimer);
    searchSeq++;
    input.setAttribute("aria-invalid", "false");
    const q = input.value.trim();
    if (!q) {
      setResults("empty");
      return;
    }
    // Clear earlier results so they cannot be opened for a different search.
    setResults("empty");
    if (Array.from(input.value).length > VESSEL_SEARCH_MAX_CHARS) {
      runSearch();
      return;
    }
    searchTimer = setTimeout(runSearch, VESSEL_DEBOUNCE_MS);
  });

  resultsBox.addEventListener("click", ev => {
    if (ev.target && ev.target.closest && ev.target.closest("#ves-retry")) {
      runSearch();
      return;
    }
    const hit = ev.target && ev.target.closest ? ev.target.closest("a.ves-hit") : null;
    if (!hit) return;
    ev.preventDefault();
    const row = flatHits[Number(hit.dataset.vesI)];
    if (row) openDetail(row, hit);
  });

  if (recentBox) {
    recentBox.addEventListener("click", ev => {
      const hit = ev.target && ev.target.closest ? ev.target.closest("a.ves-hit") : null;
      if (!hit) return;
      ev.preventDefault();
      const row = recent[Number(hit.dataset.vesRecent)];
      if (row) openDetail(row, hit);
    });
  }

  $("ves-back").addEventListener("click", () => {
    hideAll();
    if (onBackToLanding) onBackToLanding();
  });

  $("ves-detail-body").addEventListener("click", ev => {
    if (ev.target && ev.target.closest && ev.target.closest("#ves-detail-retry")) {
      if (currentDetailId) loadDetailById(currentDetailId, currentDetailFallbackRow);
      return;
    }
    const dismissBtn = ev.target && ev.target.closest ? ev.target.closest("button[data-ves-dismiss-ios-hint]") : null;
    if (dismissBtn) {
      dismissIosDocumentHint();
      const hint = dismissBtn.closest(".ves-ios-doc-hint");
      if (hint) hint.hidden = true;
      return;
    }
    const copyLink = ev.target && ev.target.closest ? ev.target.closest("button[data-ves-copy-link]") : null;
    if (copyLink && copyLink.dataset && copyLink.dataset.vesCopyLink) {
      const url = copyLink.dataset.vesCopyLink;
      const manualCopy = () => {
        copyLink.textContent = "Copy failed";
        const item = copyLink.closest("li");
        if (!item || typeof document.createElement !== "function") return;
        let field = item.querySelector ? item.querySelector("input[data-ves-manual-link]") : null;
        if (!field) {
          field = document.createElement("input");
          field.type = "text";
          field.readOnly = true;
          field.className = "ves-manual-link";
          field.setAttribute("data-ves-manual-link", "");
          field.setAttribute("aria-label", "SharePoint link. Select and copy manually.");
          item.appendChild(field);
        }
        field.value = url;
        if (typeof field.focus === "function") field.focus();
        if (typeof field.select === "function") field.select();
      };
      try {
        if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
          Promise.resolve(navigator.clipboard.writeText(url))
            .then(() => { copyLink.textContent = "Link copied"; })
            .catch(manualCopy);
        } else {
          manualCopy();
        }
      } catch (e) {
        manualCopy();
      }
      return;
    }
    const copySearch = ev.target && ev.target.closest ? ev.target.closest("button[data-ves-copy-search]") : null;
    if (copySearch && copySearch.dataset && copySearch.dataset.vesCopySearch) {
      const text = copySearch.dataset.vesCopySearch;
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text)
          .then(() => { copySearch.textContent = "Search copied"; })
          .catch(() => { copySearch.textContent = "Copy failed"; });
      } else {
        copySearch.textContent = "Copy failed";
      }
      return;
    }
    const copyBtn = ev.target && ev.target.closest ? ev.target.closest("button[data-ves-copy-path]") : null;
    if (copyBtn && copyBtn.dataset && copyBtn.dataset.vesCopyPath) {
      const path = copyBtn.dataset.vesCopyPath;
      const done = () => { copyBtn.textContent = "Path copied"; };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(path).then(done).catch(() => { copyBtn.textContent = "Copy failed"; });
      } else {
        copyBtn.textContent = "Copy failed";
      }
      return;
    }
    const expBtn = ev.target && ev.target.closest ? ev.target.closest("button[data-ves-expand]") : null;
    if (expBtn && expBtn.dataset && expBtn.dataset.vesExpand) {
      detailExpanded[expBtn.dataset.vesExpand] = true;
      paintLoadedDetail();
      return;
    }
    const openLink = ev.target && ev.target.closest ? ev.target.closest("a[data-ves-open-id]") : null;
    if (openLink && openLink.dataset && openLink.dataset.vesOpenId) {
      ev.preventDefault();
      loadDetailById(openLink.dataset.vesOpenId, null);
    }
  });

  $("ves-detail-back").addEventListener("click", () => {
    detailSeq++;
    detailView.hidden = true;
    if (detailReturn === "followup" && onFollowupBack) {
      searchView.hidden = true;
      selectedHit = null;
      detailReturn = "search";
      onFollowupBack();
      return;
    }
    if (detailReturn === "person" && onPersonBack) {
      searchView.hidden = true;
      selectedHit = null;
      detailReturn = "search";
      onPersonBack();
      return;
    }
    searchView.hidden = false;
    const container = resultsBox.contains && selectedHit && resultsBox.contains(selectedHit) ? resultsBox
      : recentBox && !recentBox.hidden && recentBox.contains && selectedHit && recentBox.contains(selectedHit) ? recentBox : null;
    focusElement(container ? selectedHit : input);
    selectedHit = null;
  });

  return { openSearch, hideAll, runSearch, openDetailFromFollowup, openDetailFromPerson };
}
