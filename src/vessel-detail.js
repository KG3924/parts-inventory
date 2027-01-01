// Vessels V7 read-only vessel detail renderer and pure helpers.
// Displays header, aliases, possible duplicates, dropped-entry suggestions,
// platform links, equipment grouped by brand (paged at 25), references,
// organizations, and contacts (names & companies only). Documents list is added in V8.
// Colorblind-safe: text labels and symbols only, never color alone.
// Every dynamic value is HTML-escaped.

export const DETAIL_PAGE_SIZE = 25;

const DOC_GROUPS = [
  ["quote", "Quotes"],
  ["invoice", "Invoices"],
  ["ack", "Acknowledgements"],
  ["drawing", "Drawings"],
  ["email", "Saved emails"],
  ["outlook_only", "Outlook emails"],
  ["other", "Other files"]
];

function docGroupKey(kind) {
  const k = String(kind || "");
  if (k === "quote" || k === "invoice" || k === "ack" || k === "drawing" || k === "email" || k === "outlook_only") return k;
  return "other";
}

function docKindLabel(kind) {
  const k = String(kind || "");
  if (k === "quote") return "Quote";
  if (k === "invoice") return "Invoice";
  if (k === "ack") return "Acknowledgement";
  if (k === "drawing") return "Drawing";
  if (k === "email") return "Saved email";
  if (k === "outlook_only") return "Outlook email";
  if (k === "folder") return "Folder";
  if (k === "archive_record") return "Archive record";
  return "Other file";
}

function recorded(value) {
  const s = value == null ? "" : String(value).trim();
  return s ? s : "Not recorded";
}

// Build a SharePoint URL only from an https base and a relative path.
// Returns null when the base or path is missing or unsafe. Never guesses a URL.
const SHAREPOINT_BASE = "https://inmarsystems.sharepoint.com";

// Generic rule: the first path segment must match exactly one configured library mapping.
// Mapping entries are [{ prefix, site_path, library_segment }], stored with the setting.
// Returns null when anything is missing, unknown, ambiguous, or unsafe. Never guesses a URL.
// Match the SQL constraint on vessels.app_setting.sharepoint_library_map.
const MAP_WS_CHAR = "[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]";
const MAP_WHITESPACE = new RegExp("^" + MAP_WS_CHAR + "*$");
const MAP_WHITESPACE_EDGE = new RegExp("^" + MAP_WS_CHAR + "|" + MAP_WS_CHAR + "$");
const MAP_CONTROL = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/;
const MAP_SCHEME = /^[A-Za-z][A-Za-z0-9+.-]*:/;

// ASCII-only case folding matches SQL lower(prefix collate "C") so non-ASCII
// pairs such as Turkish İ and i̇ behave identically in SQL and JS.
function foldPrefixAscii(s) {
  return String(s).replace(/[A-Z]/g, ch => ch.toLowerCase());
}

export function isValidSharePointLibraryMap(mapping) {
  if (mapping == null) return true;
  if (!Array.isArray(mapping) || mapping.length > 50) return false;
  const seen = new Set();
  for (const entry of mapping) {
    if (!entry || typeof entry !== "object" || Array.isArray(entry)) return false;
    const keys = Object.keys(entry);
    if (keys.length !== 3 || !["prefix", "site_path", "library_segment"].every(k => Object.prototype.hasOwnProperty.call(entry, k))) return false;
    const { prefix, site_path: site, library_segment: library } = entry;
    if (typeof prefix !== "string" || MAP_WHITESPACE.test(prefix) || MAP_WHITESPACE_EDGE.test(prefix)
        || prefix.includes("/") || prefix.includes("\\")
        || prefix === "." || prefix === ".."
        || MAP_SCHEME.test(prefix) || MAP_CONTROL.test(prefix)) return false;
    const folded = foldPrefixAscii(prefix);
    if (seen.has(folded)) return false;
    seen.add(folded);
    if (typeof site !== "string" || !/^(sites|teams)\/[A-Za-z0-9_-][A-Za-z0-9._-]*$/.test(site)) return false;
    if (library !== null && (typeof library !== "string" || MAP_WHITESPACE.test(library)
        || MAP_CONTROL.test(library) || library.includes("/") || library.includes("\\")
        || library === "." || library === "..")) return false;
  }
  return true;
}

export function buildSharePointUrl(base, path, mapping) {
  try {
    if (base == null || path == null || !Array.isArray(mapping) || !isValidSharePointLibraryMap(mapping)) return null;
    if (base !== SHAREPOINT_BASE) return null;
    const p = String(path);
    if (!p || p !== p.trim()) return null;
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(p)) return null;
    if (p.startsWith("/") || p.startsWith("\\") || p.includes("\\")) return null;
    const origin = new URL(base);
    if (origin.protocol !== "https:" || origin.hostname !== "inmarsystems.sharepoint.com"
        || origin.port || origin.username || origin.password || origin.search || origin.hash
        || origin.pathname !== "/") return null;

    const segs = p.split("/");
    if (segs.length < 2 || segs.some(seg => seg === "" || seg === "." || seg === "..")) return null;
    const matches = mapping.filter(m => m && typeof m === "object"
      && typeof m.prefix === "string" && foldPrefixAscii(m.prefix) === foldPrefixAscii(segs[0]));
    if (matches.length !== 1 || matches[0].prefix !== segs[0]) return null;
    const m = matches[0];
    if (typeof m.site_path !== "string" || !/^(sites|teams)\/[A-Za-z0-9_-][A-Za-z0-9._-]*$/.test(m.site_path)) return null;
    const site = m.site_path.split("/");
    if (site.some(seg => seg === "." || seg === "..")) return null;
    if (typeof m.library_segment !== "string" || !m.library_segment.trim()
        || /[/\\]/.test(m.library_segment) || m.library_segment === "." || m.library_segment === "..") return null;

    const encoded = [...site, m.library_segment, ...segs.slice(1)].map(seg => encodeURIComponent(seg)).join("/");
    const href = SHAREPOINT_BASE + "/" + encoded;
    const out = new URL(href);
    if (out.protocol !== "https:" || out.host !== origin.host || out.username || out.password
        || out.search || out.hash) return null;
    return href;
  } catch (e) {
    return null;
  }
}

const IOS_HINT_KEY = "ves-ios-document-hint-dismissed";
let iosHintDismissed = false;

// Outlook on the web has no documented URL that runs a search, so this opens
// Outlook mail. The search text is shown beside it with Copy search.
export const OUTLOOK_MAIL_URL = "https://outlook.office.com/mail/";

// Search text for an Outlook-only record. Uses the stored query when present,
// otherwise subject:"<subject>", stripping internal double quotes identically to
// SQL vessels.normalize_outlook_query. Returns null when there is nothing to search.
// Accepted tradeoff (V9-4): 2 real Outlook subjects contain identifier-like numbers
// that mask_contact_text masks as [phone], so copied searches for those two subjects
// will not match verbatim.
export function outlookSearchText(d) {
  if (!d) return null;
  const q = d.outlook_query == null ? "" : String(d.outlook_query).trim();
  if (q) {
    const m = /^subject:"([\s\S]*)"$/i.exec(q);
    if (m) return 'subject:"' + m[1].replace(/"/g, "") + '"';
    return q;
  }
  const subject = d.title == null ? "" : String(d.title).trim();
  if (!subject) return null;
  return 'subject:"' + subject.replace(/"/g, "") + '"';
}

// Display only: this does not change how document links open.
function showIosDocumentHint() {
  if (iosHintDismissed) return false;
  try {
    if (globalThis.localStorage && globalThis.localStorage.getItem(IOS_HINT_KEY) === "1") return false;
  } catch (e) {
    // Storage may be unavailable; the in-memory dismissal still applies.
  }
  if (typeof navigator === "undefined" || !navigator) return false;
  if (navigator.standalone === true) return true;
  const standalone = typeof window !== "undefined" && window
    && typeof window.matchMedia === "function"
    && window.matchMedia("(display-mode: standalone)").matches;
  if (!standalone) return false;
  const ua = String(navigator.userAgent || "");
  const ios = /iPhone|iPad|iPod/i.test(ua);
  const iPadDesktop = (/Macintosh|Mac OS X/i.test(ua) || navigator.platform === "MacIntel")
    && Number(navigator.maxTouchPoints) > 1;
  return ios || iPadDesktop;
}

export function dismissIosDocumentHint() {
  iosHintDismissed = true;
  try {
    globalThis.localStorage.setItem(IOS_HINT_KEY, "1");
  } catch (e) {
    // Keep the dismissal for this page when storage is blocked.
  }
}

function renderDocumentsHtml(data, expanded, esc) {
  const docCount = Number(data.document_count || 0);
  if (!Array.isArray(data.documents)) {
    return '<section class="ves-section" aria-label="Documents"><h3>Documents (' + esc(docCount) + ')</h3><p class="hint">Document list appears once the Vessels V8 SQL step is applied.</p></section>';
  }
  const docs = data.documents;
  const total = Number(data.documents_total != null ? data.documents_total : docs.length);
  const base = data.sharepoint_base_url;
  const parts = [];
  parts.push('<section class="ves-section" aria-label="Documents"><h3>Documents (' + esc(total) + ')</h3>');
  if (!docs.length) {
    parts.push('<p class="hint">No documents recorded.</p></section>');
    return parts.join("");
  }
  const hasSharePointLink = docs.some(d => {
    if (!d) return false;
    if (String(d.doc_kind) === "outlook_only") {
      const sp = d.saved_document && typeof d.saved_document === "object" ? d.saved_document.path : null;
      return Boolean(sp && buildSharePointUrl(base, sp, data.sharepoint_library_map));
    }
    return Boolean(d.path && buildSharePointUrl(base, d.path, data.sharepoint_library_map));
  });
  if (showIosDocumentHint() && hasSharePointLink) {
    parts.push('<p class="hint ves-ios-doc-hint">On iPhone, if a document opens to a blank page, tap Copy link and paste it into Safari, or tap the Safari button in that window. <button type="button" class="secondary tap" data-ves-dismiss-ios-hint aria-label="Dismiss iPhone document hint">Dismiss</button></p>');
  }
  const buckets = new Map(DOC_GROUPS.map(([k]) => [k, []]));
  for (const d of docs) {
    if (!d) continue;
    buckets.get(docGroupKey(d.doc_kind)).push(d);
  }
  for (const [key, label] of DOC_GROUPS) {
    const rows = buckets.get(key) || [];
    if (!rows.length) continue;
    const expandKey = "docs:" + key;
    const showAll = Boolean(expanded[expandKey]);
    const shown = showAll ? rows : rows.slice(0, DETAIL_PAGE_SIZE);
    parts.push('<h4 class="ves-subhead">' + esc(label) + ' (' + esc(rows.length) + ')</h4>');
    parts.push('<ul class="ves-doc-list">');
    for (const d of shown) {
      const outlook = String(d.doc_kind) === "outlook_only";
      const title = outlook
        ? (d.title ? String(d.title) : "Not recorded")
        : (d.title || d.doc_number || (d.path ? String(d.path).split("/").filter(Boolean).pop() : "") || "Untitled");
      const date = d.doc_date ? String(d.doc_date) : "Not recorded";
      const sources = Array.isArray(d.link_sources) ? d.link_sources.filter(Boolean).join(", ") : "";
      const source = sources || d.library || "Not recorded";
      parts.push('<li class="ves-doc-item">');
      const moved = d.moved_or_removed === true || d.missing_since_batch != null;
      parts.push('<div class="ves-doc-title"><span class="ves-pill">' + esc(docKindLabel(d.doc_kind)) + '</span> <strong>' + esc(title) + '</strong>'
        + (moved ? ' <span class="ves-pill">Moved or removed</span>' : "") + '</div>');
      parts.push('<div class="ves-meta">Date: ' + esc(date) + ' · Source: ' + esc(source) + '</div>');
      if (outlook) {
        parts.push('<div class="ves-meta">Subject: ' + esc(d.title ? String(d.title) : "Not recorded") + '</div>');
        parts.push('<div class="ves-meta">Sender company: ' + esc(recorded(d.sender_company)) + '</div>');
        parts.push('<div class="ves-meta">Summary: ' + esc(recorded(d.summary)) + '</div>');
        parts.push('<div class="ves-meta">Mailbox: ' + esc(recorded(d.mailbox)) + '</div>');
        const saved = d.saved_document && typeof d.saved_document === "object" ? d.saved_document : null;
        const savedHref = saved && saved.path ? buildSharePointUrl(base, saved.path, data.sharepoint_library_map) : null;
        const savedMoved = Boolean(saved && (saved.moved_or_removed === true || saved.missing_since_batch != null));
        if (saved && saved.path) {
          const savedTitle = saved.title
            ? String(saved.title)
            : (String(saved.path).split("/").filter(Boolean).pop() || "Saved email");
          parts.push('<div class="ves-meta">Saved email: <strong>' + esc(savedTitle) + '</strong>'
            + (savedMoved ? ' <span class="ves-pill">Moved or removed</span>' : "") + '</div>');
          parts.push('<div class="ves-doc-path"><code>' + esc(saved.path) + '</code></div>');
          if (savedHref) {
            parts.push('<a class="ves-doc-link tap" href="' + esc(savedHref) + '" target="_blank" rel="noopener noreferrer">' + (savedMoved ? 'Open in SharePoint (moved or removed)' : 'Open in SharePoint') + '</a>');
          } else if (base == null) {
            parts.push('<p class="hint">Link not set up yet</p>');
          } else {
            parts.push('<p class="hint">Link unavailable</p>');
          }
          parts.push('<button type="button" class="secondary tap ves-copy-btn" data-ves-copy-path="' + esc(saved.path) + '">Copy path</button>');
          if (savedHref) {
            parts.push(' <button type="button" class="secondary tap ves-copy-btn" data-ves-copy-link="' + esc(savedHref) + '">Copy link</button>');
          }
        }
        const search = outlookSearchText(d);
        if (search) {
          parts.push('<div class="ves-meta ves-outlook-search">Search text: <code>' + esc(search) + '</code></div>');
          parts.push('<a class="ves-doc-link tap" href="' + OUTLOOK_MAIL_URL + '" target="_blank" rel="noopener noreferrer">Search in Outlook</a>');
          parts.push(' <button type="button" class="secondary tap ves-copy-btn" data-ves-copy-search="' + esc(search) + '">Copy search</button>');
          parts.push('<p class="hint">Opens Outlook on the web. Paste the search text into its search box.</p>');
        } else {
          parts.push('<p class="hint">No subject recorded, so there is no Outlook search.</p>');
        }
      } else if (!d.path) {
        parts.push('<p class="hint">No file link. Archive record only.</p>');
      } else {
        const href = buildSharePointUrl(base, d.path, data.sharepoint_library_map);
        parts.push('<div class="ves-doc-path"><code>' + esc(d.path) + '</code></div>');
        if (href) {
          // Leave navigation to the browser: a fresh context for every tap, with no click handler.
          parts.push('<a class="ves-doc-link tap" href="' + esc(href) + '" target="_blank" rel="noopener noreferrer">' + (moved ? 'Open in SharePoint (moved or removed)' : 'Open in SharePoint') + '</a>');
        } else if (base == null) {
          parts.push('<p class="hint">Link not set up yet</p>');
        } else {
          parts.push('<p class="hint">Link unavailable</p>');
        }
        parts.push('<button type="button" class="secondary tap ves-copy-btn" data-ves-copy-path="' + esc(d.path) + '">Copy path</button>');
        if (href) {
          parts.push(' <button type="button" class="secondary tap ves-copy-btn" data-ves-copy-link="' + esc(href) + '">Copy link</button>');
        }
      }
      parts.push('</li>');
    }
    parts.push('</ul>');
    if (!showAll && rows.length > DETAIL_PAGE_SIZE) {
      parts.push('<button type="button" class="secondary tap ves-more-btn" data-ves-expand="' + esc(expandKey) + '">Show all ' + esc(rows.length) + '</button>');
    }
  }
  if (total > docs.length) {
    parts.push('<p class="hint">Showing ' + esc(docs.length) + ' of ' + esc(total) + ' documents.</p>');
  }
  parts.push('</section>');
  return parts.join("");
}


export function defaultEsc(s) {
  return String(s == null ? "" : s)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function formatRecordConfidence(conf) {
  const c = String(conf || "").toLowerCase().trim();
  if (c === "high") return "High";
  if (c === "medium") return "Medium";
  if (c === "low") return "Low";
  return "Not rated";
}

export function formatBrandConfidence(conf) {
  const c = String(conf || "").toLowerCase().trim();
  if (c === "high") return "Brand: confirmed";
  if (c === "medium") return "Brand: likely";
  if (c === "low") return "Brand: guessed";
  return "";
}

export function formatContactBasis(basis) {
  const b = String(basis || "").toLowerCase().trim();
  if (!b) return "";
  if (b.includes("folder")) return "folder date only";
  if (b.includes("document") || b.includes("email")) return "from a document or email";
  return basis;
}

export function formatLevelTag(vessel) {
  if (!vessel) return "";
  if (vessel.is_dropped || vessel.level === "non_vessel") return "Not a vessel";
  if (vessel.level === "class") return "Class";
  if (vessel.level === "program") return "Program";
  if (vessel.level === "customer") return "Customer";
  return "";
}

export function formatDetailHeading(vessel) {
  if (!vessel) return "Vessel";
  const name = vessel.name || vessel.vessel_key || "Unknown";
  if (vessel.is_dropped || vessel.level === "non_vessel") {
    return `Documents filed under ${name} (not a vessel)`;
  }
  return name;
}

export function isDetailSqlMissing(error) {
  return Boolean(error && (error.code === "PGRST202" || error.code === "42883"));
}

// Group equipment by brand (largest first), with non-equipment rows in their own group at the end.
export function groupEquipmentByBrand(rows) {
  const list = Array.isArray(rows) ? rows : [];
  const brandMap = new Map();
  const nonEquip = [];

  for (const row of list) {
    if (!row) continue;
    if (String(row.record_type || "").toLowerCase() === "non-equipment") {
      nonEquip.push(row);
      continue;
    }
    const brand = String(row.brand_manufacturer || "").trim() || "Unknown brand";
    if (!brandMap.has(brand)) brandMap.set(brand, []);
    brandMap.get(brand).push(row);
  }

  function makeGroup(brand, items, isNonEquip) {
    let lastDate = "";
    for (const it of items) {
      const d = it.doc_date ? String(it.doc_date) : "";
      if (d && (!lastDate || d > lastDate)) lastDate = d;
    }
    return { brand, items, count: items.length, lastDate, isNonEquip };
  }

  const groups = Array.from(brandMap.entries())
    .map(([brand, items]) => makeGroup(brand, items, false))
    .sort((a, b) => (b.count - a.count) || a.brand.localeCompare(b.brand));

  if (nonEquip.length > 0) {
    groups.push(makeGroup("Non-equipment", nonEquip, true));
  }
  return groups;
}

export function renderEquipmentItemHtml(item, escFn) {
  const esc = escFn || defaultEsc;
  const part = item.model_or_part_no || item.part_key || "—";
  const family = item.product_family || item.equipment_family || "";
  const docBits = [];
  if (item.doc_type) docBits.push(item.doc_type);
  if (item.doc_number) docBits.push(item.doc_number);
  const brandConf = formatBrandConfidence(item.brand_confidence);

  const meta = [];
  if (family) meta.push(family);
  if (item.qty != null && String(item.qty).trim() !== "") meta.push(`Qty: ${item.qty}`);
  if (docBits.length) meta.push(docBits.join(" "));
  if (item.doc_date) meta.push(String(item.doc_date));

  const badges = [];
  if (brandConf) badges.push(`<span class="ves-pill">${esc(brandConf)}</span>`);
  if (item.shared_document_vessels) badges.push('<span class="ves-pill">Shared document</span>');

  return `<li class="ves-eq-item"><div class="ves-eq-part"><code>${esc(part)}</code></div>`
    + (meta.length ? `<div class="ves-meta">${esc(meta.join(" · "))}</div>` : "")
    + (badges.length ? `<div class="ves-eq-badges">${badges.join(" ")}</div>` : "")
    + "</li>";
}

export function renderVesselDetailHtml(data, opts, escFn) {
  const esc = escFn || defaultEsc;
  const expanded = (opts && opts.expanded) || {};

  const incompleteNotice = data && data.redirect_incomplete === true
    ? '<div class="ves-notice" role="status">This record was merged, but its final target could not be resolved.</div>'
    : "";
  if (!data) return "";
  if (data.found === false && incompleteNotice) {
    return incompleteNotice;
  }
  if (data.found === false) {
    return '<div class="ves-state-box" role="status"><h3><span aria-hidden="true">✕ </span>Vessel not found</h3><p>This vessel record could not be found.</p></div>';
  }

  const v = data.vessel || {};
  const tag = formatLevelTag(v);
  const confWord = formatRecordConfidence(v.confidence);
  const basisWord = formatContactBasis(v.last_contact_basis);
  const parts = [];

  // Redirect notice for merged IDs
  if (incompleteNotice) {
    parts.push(incompleteNotice);
  } else if (data.redirected_from) {
    const rf = data.redirected_from;
    parts.push(
      `<div class="ves-notice" role="status"><span aria-hidden="true">↪ </span>Redirected from merged entry <strong>${esc(rf.name || rf.vessel_key || rf.id)}</strong> (${esc(rf.vessel_key || rf.id || "")}).</div>`
    );
  }

  // Dropped / non-vessel notice
  if (v.is_dropped || v.level === "non_vessel") {
    parts.push(
      '<div class="ves-notice" role="status"><span aria-hidden="true">⚠ </span><strong>Not a vessel:</strong> documents and references filed under a generic or dropped label.</div>'
    );
  }

  // Header tags
  const pills = [];
  if (tag) pills.push(`<span class="ves-pill">${esc(tag)}</span>`);
  pills.push(`<span class="ves-pill">Record confidence: ${esc(confWord)}</span>`);
  if (v.is_active === false) pills.push('<span class="ves-pill">Inactive</span>');
  parts.push(`<p class="ves-pill-row">${pills.join(" ")}</p>`);

  // Header metadata list
  const dl = [];
  dl.push(`<dt>Vessel key</dt><dd><code>${esc(v.vessel_key || "—")}</code></dd>`);
  if (v.hull_no) dl.push(`<dt>Hull</dt><dd>${esc(v.hull_no)}</dd>`);
  if (v.builder) dl.push(`<dt>Builder</dt><dd>${esc(v.builder)}</dd>`);
  if (v.class_type) dl.push(`<dt>Class / type</dt><dd>${esc(v.class_type)}</dd>`);
  if (v.last_contact) {
    const lc = basisWord ? `${v.last_contact} (${basisWord})` : String(v.last_contact);
    dl.push(`<dt>Last contact</dt><dd>${esc(lc)}</dd>`);
  }
  const aliases = Array.isArray(data.aliases) ? data.aliases : [];
  if (aliases.length) {
    dl.push(`<dt>Also known as</dt><dd>${esc(aliases.map(a => a.alias).filter(Boolean).join("; "))}</dd>`);
  }
  const redirects = Array.isArray(data.redirects) ? data.redirects : [];
  if (redirects.length) {
    dl.push(`<dt>Previous keys</dt><dd>${esc(redirects.map(r => r.old_key).filter(Boolean).join(", "))}</dd>`);
  }
  parts.push(`<dl class="ves-detail-dl">${dl.join("")}</dl>`);

  // Possible duplicates (text only, per scope 3.4)
  const dups = Array.isArray(data.possible_duplicates) ? data.possible_duplicates : [];
  if (dups.length) {
    parts.push('<section class="ves-section" aria-label="Possible duplicates">');
    for (const d of dups) {
      const status = d.decision ? `(${d.decision})` : "(not reviewed)";
      parts.push(
        `<div class="ves-notice"><span aria-hidden="true">◇ </span>Possible duplicate: <a class="ves-inline-link" href="#vessel/${esc(encodeURIComponent(d.other_key || d.other_id || ""))}" data-ves-open-id="${esc(d.other_id || "")}">${esc(d.other_name || d.other_key || "Unknown")}</a> ${esc(status)}`
        + (d.reason ? ` — ${esc(d.reason)}` : "")
        + "</div>"
      );
    }
    parts.push("</section>");
  }

  // Dropped-entry suggested vessels
  const suggested = Array.isArray(data.suggested_vessels) ? data.suggested_vessels : [];
  if (suggested.length) {
    parts.push('<section class="ves-section" aria-label="Suggested vessels"><h3><span aria-hidden="true">△ </span>Suggested vessels</h3><ul class="ves-list">');
    for (const sv of suggested) {
      const meta = [sv.hull_no ? `Hull ${sv.hull_no}` : "", sv.builder || ""].filter(Boolean).join(" · ");
      parts.push(
        `<li><a class="ves-hit" href="#vessel/${esc(encodeURIComponent(sv.vessel_key || sv.vessel_id || ""))}" data-ves-open-id="${esc(sv.vessel_id || "")}">`
        + `<div class="ves-hit-name">${esc(sv.name || sv.vessel_key || "Unknown")}</div>`
        + (meta ? `<div class="ves-meta">${esc(meta)}</div>` : "")
        + (sv.reason ? `<div class="ves-matched">${esc(sv.reason)}</div>` : "")
        + "</a></li>"
      );
    }
    parts.push("</ul></section>");
  }

  // Platform links (parent classes/programs + linked member vessels)
  const parents = Array.isArray(data.parent_platforms) ? data.parent_platforms : [];
  const members = Array.isArray(data.members) ? data.members : [];
  const membersTotal = Number(data.members_total || members.length || 0);
  if (parents.length || members.length) {
    parts.push('<section class="ves-section" aria-label="Platform links"><h3>Platform links</h3>');
    if (parents.length) {
      parts.push('<ul class="ves-list">');
      for (const p of parents) {
        const kindWord = p.platform_level === "program" ? "In program" : "In class";
        parts.push(
          `<li><a class="ves-hit" href="#vessel/${esc(encodeURIComponent(p.platform_key || p.platform_id || ""))}" data-ves-open-id="${esc(p.platform_id || "")}">`
          + `<div class="ves-hit-name">${esc(kindWord)} ${esc(p.platform_name || p.platform_code)}</div>`
          + `<div class="ves-meta">${esc(p.platform_code || "")}${p.relation ? " · " + esc(p.relation) : ""}</div>`
          + "</a></li>"
        );
      }
      parts.push("</ul>");
    }
    if (members.length) {
      const showAllMembers = Boolean(expanded.members);
      const shown = showAllMembers ? members : members.slice(0, DETAIL_PAGE_SIZE);
      parts.push(`<p class="ves-subhead">Linked vessels (${esc(membersTotal)})</p><ul class="ves-list">`);
      for (const m of shown) {
        const meta = [m.hull_no ? `Hull ${m.hull_no}` : "", m.builder || ""].filter(Boolean).join(" · ");
        parts.push(
          `<li><a class="ves-hit" href="#vessel/${esc(encodeURIComponent(m.vessel_key || m.vessel_id || ""))}" data-ves-open-id="${esc(m.vessel_id || "")}">`
          + `<div class="ves-hit-name">${esc(m.name || m.vessel_key || "Unknown")}</div>`
          + (meta ? `<div class="ves-meta">${esc(meta)}</div>` : "")
          + "</a></li>"
        );
      }
      parts.push("</ul>");
      if (!showAllMembers && members.length > DETAIL_PAGE_SIZE) {
        parts.push(`<button type="button" class="secondary tap ves-more-btn" data-ves-expand="members">Show all ${esc(members.length)}</button>`);
      }
      if (membersTotal > members.length) {
        parts.push(`<p class="hint">Showing first ${esc(members.length)} of ${esc(membersTotal)} linked vessels.</p>`);
      }
    }
    parts.push("</section>");
  }

  // Equipment grouped by brand (collapsible, largest first, 25 items + Show all N)
  const equip = Array.isArray(data.equipment) ? data.equipment : [];
  const equipTotal = Number(data.equipment_total || equip.length || 0);
  parts.push(`<section class="ves-section" aria-label="Equipment by brand"><h3>Equipment (${esc(equipTotal)})</h3>`);
  if (!equip.length) {
    parts.push('<p class="hint">No equipment recorded.</p>');
  } else {
    const groups = groupEquipmentByBrand(equip);
    groups.forEach((g, idx) => {
      const key = "brand:" + idx;
      const showAll = Boolean(expanded[key]);
      const items = showAll ? g.items : g.items.slice(0, DETAIL_PAGE_SIZE);
      const itemWord = g.count === 1 ? "item" : "items";
      const header = `${g.brand} · ${g.count} ${itemWord}` + (g.lastDate ? ` · last ${g.lastDate}` : "");
      parts.push(`<details class="ves-brand-group"${idx === 0 ? " open" : ""}><summary class="ves-brand-summary">${esc(header)}</summary><ul class="ves-eq-list">`);
      for (const it of items) parts.push(renderEquipmentItemHtml(it, esc));
      parts.push("</ul>");
      if (!showAll && g.items.length > DETAIL_PAGE_SIZE) {
        parts.push(`<button type="button" class="secondary tap ves-more-btn" data-ves-expand="${esc(key)}">Show all ${esc(g.items.length)}</button>`);
      }
      parts.push("</details>");
    });
    if (equipTotal > equip.length) {
      parts.push(`<p class="hint">Showing first ${esc(equip.length)} of ${esc(equipTotal)} equipment rows.</p>`);
    }
  }
  parts.push("</section>");

  // References
  const refs = Array.isArray(data.refs) ? data.refs : [];
  const refsTotal = Number(data.refs_total || refs.length || 0);
  if (refs.length) {
    const showAllRefs = Boolean(expanded.refs);
    const shownRefs = showAllRefs ? refs : refs.slice(0, DETAIL_PAGE_SIZE);
    parts.push(`<section class="ves-section" aria-label="References"><h3>References (${esc(refsTotal)})</h3><ul class="ves-eq-list">`);
    for (const r of shownRefs) {
      const typeLabel = String(r.ref_type || "ref").replace(/_/g, " ");
      parts.push(
        `<li class="ves-eq-item"><span class="ves-pill">${esc(typeLabel)}</span> <code>${esc(r.ref_value || "")}</code>`
        + (r.company ? ` <span class="ves-meta">(${esc(r.company)})</span>` : "")
        + "</li>"
      );
    }
    parts.push("</ul>");
    if (!showAllRefs && refs.length > DETAIL_PAGE_SIZE) {
      parts.push(`<button type="button" class="secondary tap ves-more-btn" data-ves-expand="refs">Show all ${esc(refs.length)}</button>`);
    }
    if (refsTotal > refs.length) {
      parts.push('<p class="hint">Showing ' + esc(refs.length) + ' of ' + esc(refsTotal) + ' references.</p>');
    }
    parts.push("</section>");
  }

  // Customers and contacts (names & companies only; contacts only where recorded)
  const orgs = Array.isArray(data.orgs) ? data.orgs : [];
  const contacts = Array.isArray(data.contacts) ? data.contacts : [];
  if (orgs.length || contacts.length) {
    parts.push('<section class="ves-section" aria-label="Customers and contacts"><h3>Customers and contacts</h3>');
    if (orgs.length) {
      parts.push('<ul class="ves-eq-list">');
      for (const o of orgs) {
        const dc = o.doc_count != null ? ` · ${o.doc_count} ${Number(o.doc_count) === 1 ? "doc" : "docs"}` : "";
        const role = o.role ? ` (${o.role})` : "";
        parts.push(`<li class="ves-eq-item"><strong>${esc(o.org_name || "")}</strong>${esc(role + dc)}</li>`);
      }
      parts.push("</ul>");
    }
    if (contacts.length) {
      parts.push('<p class="ves-subhead">Contacts</p><ul class="ves-eq-list">');
      for (const c of contacts) {
        parts.push(`<li class="ves-eq-item">${esc(c.contact_text || "")}</li>`);
      }
      parts.push("</ul>");
    }
    parts.push("</section>");
  }

  parts.push(renderDocumentsHtml(data, expanded, esc));

  return parts.join("");
}
