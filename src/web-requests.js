// Staff website quote requests. Nothing here is public.
// Quotes from a request are In-Mar Systems drafts. A person still reviews and sends them.

import { addCalendarDays, quoteValidDays } from "./doc-defaults.js";

export const WEB_REQUESTS_HINT = "Web requests need the web2_storefront_pilot and web3_storefront_hardening SQL steps.";
export const CATEGORY_SETTING = "web_storefront_categories";
export const INBOX_SETTING = "web_quote_inbox";
export const ENABLED_SETTING = "web_quotes_enabled";
export const REQUEST_STATUSES = ["new", "quoted", "closed"];

function shop() {
  return (typeof window !== "undefined" && window.InmarShop) || {};
}

function trimText(value) {
  const text = String(value == null ? "" : value).trim();
  return text || "";
}

export function statusLabel(status) {
  if (status === "quoted") return "Quoted";
  if (status === "closed") return "Closed";
  return "New";
}

export function emailStatusLabel(status) {
  if (status === "sent") return "Sent";
  if (status === "skipped") return "Skipped";
  if (status === "failed") return "Failed";
  return "Not recorded";
}

// Matches the submit function: only an explicit "true" means submissions are on.
export function isEnabledSetting(raw) {
  return trimText(raw).toLowerCase() === "true";
}

export function parseCategorySetting(raw) {
  const text = trimText(raw);
  if (!text) return [];
  try {
    if (text.startsWith("[")) {
      const parsed = JSON.parse(text);
      if (!Array.isArray(parsed)) return [];
      return uniqueCategories(parsed);
    }
  } catch (e) {
    return [];
  }
  return uniqueCategories(text.split(","));
}

export function uniqueCategories(list) {
  const seen = new Set();
  const out = [];
  (list || []).forEach(item => {
    const name = trimText(item);
    if (!name) return;
    const key = name.toLowerCase();
    if (seen.has(key)) return;
    seen.add(key);
    out.push(name);
  });
  return out;
}

export function categoryKey(category) {
  return trimText(category).toLowerCase().replace(/s$/, "");
}

export function categoryIsOn(selected, category) {
  const key = categoryKey(category);
  if (!key) return false;
  return (selected || []).some(name => categoryKey(name) === key);
}

export function seedPilotCategories(existing) {
  const wanted = ["arm", "arms", "blade", "blades", "motor", "motors"];
  const found = uniqueCategories(existing).filter(name => wanted.includes(name.toLowerCase()));
  return found.length ? found : ["Arm", "Blade", "Motor"];
}

export function checklistCategories(existing, selected) {
  return uniqueCategories([].concat(existing || [], selected || [])).sort((a, b) =>
    a.localeCompare(b, undefined, { sensitivity: "base" })
  );
}

export function draftQuoteNotes(request, extras) {
  const bits = ["From website quote request."];
  if (trimText(request && request.vessel_model)) bits.push("Vessel / machine: " + trimText(request.vessel_model));
  if (trimText(request && request.serial_number)) bits.push("Serial: " + trimText(request.serial_number));
  if (trimText(request && request.notes)) bits.push(trimText(request.notes));
  const manualParts = (extras && extras.manualParts) || [];
  if (manualParts.length) {
    bits.push("Typed in by customer (not linked to inventory): " + manualParts.join(", "));
  }
  const missingPriceParts = (extras && extras.missingPriceParts) || [];
  if (missingPriceParts.length) {
    bits.push("WARNING: Price needed before sending for: " + missingPriceParts.join(", "));
  }
  bits.push("Shipping quoted separately. A person reviews and sends this quote.");
  return bits.join("\n");
}

export function draftQuoteCustomerName(request) {
  return trimText(request && request.company) || trimText(request && request.name) || "Website request";
}

export function localIsoDate(now) {
  const d = now instanceof Date ? now : new Date();
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, "0");
  const day = String(d.getDate()).padStart(2, "0");
  return `${y}-${m}-${day}`;
}

export function draftQuotePayload(request, lines, inventory, now) {
  const date = localIsoDate(now);
  const byId = new Map((inventory || []).map(item => [String(item.id), item]));
  const missingPriceParts = [];
  const manualParts = [];

  const quoteLines = (lines || []).map((line, i) => {
    const isManual = line && line.is_manual === true;
    const partLabel = trimText(line && line.part_number) || "Item";
    if (isManual) {
      manualParts.push(partLabel);
      missingPriceParts.push(partLabel);
      return {
        line_no: i + 1,
        inventory_id: null,
        part_number: partLabel,
        name: "Typed-in part: " + partLabel,
        qty: Number(line.qty) || 1,
        unit_price: 0
      };
    }
    const part = line && line.inventory_id ? byId.get(String(line.inventory_id)) : null;
    const rawSell = part && part.sell_price != null && part.sell_price !== "" ? Number(part.sell_price) : null;
    const hasSell = rawSell != null && Number.isFinite(rawSell) && rawSell > 0;
    if (!hasSell) {
      missingPriceParts.push(partLabel);
    }
    return {
      line_no: i + 1,
      inventory_id: (line && line.inventory_id) || (part && part.id) || null,
      part_number: (line && line.part_number) || (part && part.part_number) || null,
      name: (part && (part.web_description || part.name)) || partLabel,
      qty: Number(line && line.qty) || 1,
      unit_price: hasSell ? rawSell : 0
    };
  });

  return {
    company: "S",
    quote: {
      customer_name: draftQuoteCustomerName(request),
      contact_name: trimText(request && request.name) || null,
      email: trimText(request && request.email) || null,
      phone: trimText(request && request.phone) || null,
      tax_exempt_number: trimText(request && request.tax_exempt_number) || null,
      status: "draft",
      quote_date: date,
      valid_until: addCalendarDays(date, quoteValidDays("S")),
      prepared_by: (shop().currentUser && shop().currentUser()) || null,
      created_by: (shop().currentUser && shop().currentUser()) || null,
      notes: draftQuoteNotes(request, { manualParts, missingPriceParts }),
      project: trimText(request && request.vessel_model) || null
    },
    lines: quoteLines,
    missingPriceParts,
    manualParts
  };
}

function missingWebSql(error) {
  return !!(error && /web_quote_requests|storefront_parts|shop_make_quote_from_web_request|email_status|is_manual|schema cache|does not exist/i.test(error.message || ""));
}

function formatAttempt(iso) {
  if (!iso) return "";
  try {
    return new Intl.DateTimeFormat("en-US", {
      timeZone: "America/Chicago",
      month: "short",
      day: "numeric",
      hour: "numeric",
      minute: "2-digit"
    }).format(new Date(iso)) + " CT";
  } catch (e) {
    return String(iso);
  }
}

export function installWebRequests() {
  const panel = document.getElementById("webrequests");
  if (!panel || panel.dataset.installed) return;
  panel.dataset.installed = "1";
  panel.innerHTML = `
    <button type="button" class="secondary tap" id="web-back" style="width:100%;margin-bottom:0.75rem;">Back</button>
    <div class="card">
      <h2>Web requests</h2>
      <p class="hint">Website quote requests. A person reviews every one. Nothing is sent automatically.</p>
      <p class="hint" id="web-sql-hint" hidden>${WEB_REQUESTS_HINT}</p>
      <label class="web-cat-row" for="web-enabled" style="margin-bottom:0.65rem;">
        <input type="checkbox" id="web-enabled"> Accept website quote requests (uncheck to pause submissions)
      </label>
      <button type="button" class="secondary tap" id="web-enabled-save" style="margin-bottom:0.85rem;">Save submission status</button>
      <label for="web-inbox">Request inbox</label>
      <input type="email" id="web-inbox" name="web-inbox" autocomplete="off" placeholder="Inbox that should receive website requests">
      <p class="hint">Saved as a setting. Email notices are sent by the website request function.</p>
      <button type="button" class="tap" id="web-inbox-save">Save inbox</button>
    </div>
    <div class="card">
      <h2>Website categories</h2>
      <p class="hint">Tick a category to show its website parts. Untick to hide that category. No SQL needed.</p>
      <div id="web-category-list"></div>
      <button type="button" class="tap" id="web-category-save">Save categories</button>
    </div>
    <div class="card">
      <h2>Requests</h2>
      <div id="web-request-list"></div>
    </div>
    <div class="card" id="web-request-detail" hidden></div>
  `;

  const $ = id => document.getElementById(id);
  const esc = s => (shop().escapeHtml ? shop().escapeHtml(s == null ? "" : String(s)) : String(s == null ? "" : s));
  let requests = [];
  let linesByRequest = {};
  let selectedCategories = [];
  let busy = false;

  function setHint(show) {
    const hint = $("web-sql-hint");
    if (hint) hint.hidden = !show;
  }

  async function loadSetting(key) {
    const client = shop().supabaseClient;
    if (!client) return "";
    const { data, error } = await client.from("app_settings").select("value").eq("key", key).maybeSingle();
    if (error) throw error;
    return data && data.value != null ? String(data.value) : "";
  }

  async function saveSetting(key, value) {
    const client = shop().supabaseClient;
    if (!client) throw new Error("Not signed in");
    const { error } = await client.from("app_settings").upsert({
      key,
      value: value == null ? "" : String(value),
      updated_at: new Date().toISOString()
    });
    if (error) throw error;
  }

  function existingCategories() {
    const rows = (shop().inventory || []);
    return uniqueCategories(rows.map(item => item && item.category));
  }

  function renderCategories() {
    const box = $("web-category-list");
    if (!box) return;
    const names = checklistCategories(existingCategories(), selectedCategories);
    if (!names.length) {
      box.innerHTML = '<p class="hint">No categories on parts yet.</p>';
      return;
    }
    box.innerHTML = names.map(name => {
      const on = categoryIsOn(selectedCategories, name);
      const id = "web-cat-" + name.toLowerCase().replace(/[^a-z0-9]+/g, "-");
      return `<label class="web-cat-row" for="${esc(id)}"><input type="checkbox" id="${esc(id)}" data-category="${esc(name)}"${on ? " checked" : ""}> ${esc(name)}${on ? " — On website" : " — Not on website"}</label>`;
    }).join("");
  }

  function renderList() {
    const box = $("web-request-list");
    if (!box) return;
    if (!requests.length) {
      box.innerHTML = '<p class="hint">No website requests yet.</p>';
      return;
    }
    box.innerHTML = requests.map(row => {
      const who = trimText(row.company) || trimText(row.name) || "Website request";
      const emailBit = row.email_status === "failed"
        ? " · <strong>Email failed</strong>"
        : (row.email_status === "skipped" ? " · Email skipped" : "");
      return `<button type="button" class="web-request-row tap" data-request-id="${esc(row.id)}">
        <span class="item-title"><span class="item-who">${esc(who)}</span></span>
        <span class="hint">Status: ${esc(statusLabel(row.status))} · ${esc(row.email || "")}${emailBit}</span>
      </button>`;
    }).join("");
  }

  function renderDetail(row) {
    const box = $("web-request-detail");
    if (!box) return;
    if (!row) {
      box.hidden = true;
      box.innerHTML = "";
      return;
    }
    const lines = linesByRequest[row.id] || [];
    const byId = new Map((shop().inventory || []).map(item => [String(item.id), item]));
    const lineHtml = lines.length
      ? "<ul>" + lines.map(line => {
          if (line.is_manual === true) {
            return `<li>${esc(line.part_number)} · qty ${esc(line.qty)} <strong>(Typed in by customer — not linked to inventory, price needed)</strong></li>`;
          }
          const part = line.inventory_id ? byId.get(String(line.inventory_id)) : null;
          const hasSell = part && part.sell_price != null && part.sell_price !== "" && Number(part.sell_price) > 0;
          const warn = hasSell ? "" : " <strong>(No sell price — enter price on draft quote)</strong>";
          return `<li>${esc(line.part_number)} · qty ${esc(line.qty)}${warn}</li>`;
        }).join("") + "</ul>"
      : '<p class="hint">No parts on this request.</p>';

    const emailWhen = formatAttempt(row.email_attempted_at);
    const emailLine = `Email notice: <strong>${esc(emailStatusLabel(row.email_status))}</strong>${emailWhen ? " (" + esc(emailWhen) + ")" : ""}`;
    const emailErrHtml = row.email_error
      ? `<p class="hint" style="color:var(--warning);font-weight:600;">Email detail: ${esc(row.email_error)}</p>`
      : "";

    const quoteBit = row.quote_id
      ? `<p>Draft quote linked.</p><button type="button" class="tap" id="web-open-quote">Open draft quote</button>`
      : `<button type="button" class="tap" id="web-make-quote">Make draft quote</button>`;

    box.hidden = false;
    box.innerHTML = `
      <h2>${esc(trimText(row.company) || trimText(row.name) || "Website request")}</h2>
      <p>Status: ${esc(statusLabel(row.status))}</p>
      <p>${emailLine}</p>
      ${emailErrHtml}
      <p>Name: ${esc(row.name || "—")}</p>
      <p>Company: ${esc(row.company || "—")}</p>
      <p>Email: ${esc(row.email || "—")}</p>
      <p>Phone: ${esc(row.phone || "—")}</p>
      <p>Vessel / machine: ${esc(row.vessel_model || "—")}</p>
      <p>Serial: ${esc(row.serial_number || "—")}</p>
      <p>Tax-exempt #: ${esc(row.tax_exempt_number || "—")}</p>
      <p>Notes: ${esc(row.notes || "—")}</p>
      ${lineHtml}
      <div class="btn-group">
        ${quoteBit}
        <button type="button" class="secondary tap" data-status="new">Mark New</button>
        <button type="button" class="secondary tap" data-status="quoted">Mark Quoted</button>
        <button type="button" class="secondary tap" data-status="closed">Mark Closed</button>
      </div>
    `;
    box.dataset.requestId = row.id;
  }

  async function loadAll() {
    const client = shop().supabaseClient;
    if (!client) return;
    try {
      const enabledRaw = await loadSetting(ENABLED_SETTING);
      const enabledBox = $("web-enabled");
      if (enabledBox) enabledBox.checked = isEnabledSetting(enabledRaw);
      const inbox = await loadSetting(INBOX_SETTING);
      $("web-inbox").value = inbox;
      selectedCategories = parseCategorySetting(await loadSetting(CATEGORY_SETTING));
      if (!selectedCategories.length) selectedCategories = seedPilotCategories(existingCategories());
      renderCategories();
      const { data, error } = await client.from("web_quote_requests")
        .select("id,name,company,email,phone,vessel_model,serial_number,tax_exempt_number,notes,status,quote_id,email_status,email_error,email_attempted_at,created_at")
        .order("created_at", { ascending: false });
      if (error) throw error;
      requests = data || [];
      const ids = requests.map(row => row.id);
      linesByRequest = {};
      if (ids.length) {
        const lines = await client.from("web_quote_request_lines")
          .select("id,request_id,line_no,inventory_id,part_number,qty,is_manual")
          .in("request_id", ids)
          .order("line_no");
        if (lines.error) throw lines.error;
        (lines.data || []).forEach(line => {
          if (!linesByRequest[line.request_id]) linesByRequest[line.request_id] = [];
          linesByRequest[line.request_id].push(line);
        });
      }
      setHint(false);
      renderList();
    } catch (error) {
      if (missingWebSql(error)) {
        setHint(true);
        $("web-request-list").innerHTML = "";
        return;
      }
      shop().showStatus && shop().showStatus("Couldn't load — try again", "error");
    }
  }

  async function makeDraftQuote(row) {
    if (busy) return;
    if (!shop().requireUser || !shop().requireUser("saving quotes")) return;
    const payload = draftQuotePayload(row, linesByRequest[row.id] || [], shop().inventory || []);
    if (!payload.lines.length) {
      shop().showStatus("This request has no parts.", "error");
      return;
    }
    busy = true;
    try {
      const { data, error } = await shop().supabaseClient.rpc("shop_make_quote_from_web_request", {
        p_request_id: row.id,
        p_company: payload.company,
        p_quote: payload.quote,
        p_lines: payload.lines
      });
      let saved = data;
      if (typeof saved === "string") {
        try { saved = JSON.parse(saved); } catch (e) { saved = null; }
      }
      if (error || !saved || !saved.id) {
        const msg = missingWebSql(error)
          ? WEB_REQUESTS_HINT
          : (shop().plainDbError ? shop().plainDbError(error, "save") : "Couldn't save — try again");
        shop().showStatus(msg, "error");
        return;
      }
      const warnBit = payload.missingPriceParts.length
        ? ` Warning: enter sell price for ${payload.missingPriceParts.length} line${payload.missingPriceParts.length === 1 ? "" : "s"} before sending.`
        : "";
      shop().showStatus(`Saved ${saved.number || "draft quote"} from the website request.${warnBit}`, payload.missingPriceParts.length ? "warning" : "success");
      await loadAll();
      if (typeof window.openQuote === "function") {
        await window.openQuote(saved.id);
        if (typeof window.showPanel === "function") window.showPanel("quote");
      }
    } finally {
      busy = false;
    }
  }

  $("web-back").addEventListener("click", () => {
    if (typeof window.showPanel === "function") window.showPanel("dashboard");
  });
  $("web-enabled-save").addEventListener("click", async () => {
    try {
      const on = Boolean($("web-enabled") && $("web-enabled").checked);
      await saveSetting(ENABLED_SETTING, on ? "true" : "false");
      shop().showStatus(on ? "Website quote requests enabled." : "Website quote requests paused.", "success");
    } catch (e) {
      shop().showStatus("Couldn't save — try again", "error");
    }
  });
  $("web-inbox-save").addEventListener("click", async () => {
    try {
      await saveSetting(INBOX_SETTING, trimText($("web-inbox").value));
      shop().showStatus("Inbox saved.", "success");
    } catch (e) {
      shop().showStatus("Couldn't save — try again", "error");
    }
  });
  $("web-category-save").addEventListener("click", async () => {
    const ticked = Array.from(panel.querySelectorAll("#web-category-list input[data-category]:checked"))
      .map(input => input.getAttribute("data-category"));
    try {
      selectedCategories = uniqueCategories(ticked);
      await saveSetting(CATEGORY_SETTING, JSON.stringify(selectedCategories));
      renderCategories();
      shop().showStatus("Website categories saved.", "success");
    } catch (e) {
      shop().showStatus("Couldn't save — try again", "error");
    }
  });
  $("web-request-list").addEventListener("click", ev => {
    const btn = ev.target.closest("[data-request-id]");
    if (!btn) return;
    const row = requests.find(item => item.id === btn.getAttribute("data-request-id"));
    renderDetail(row);
  });
  $("web-request-detail").addEventListener("click", async ev => {
    const id = $("web-request-detail").dataset.requestId;
    const row = requests.find(item => item.id === id);
    if (!row) return;
    if (ev.target.closest("#web-make-quote")) {
      await makeDraftQuote(row);
      return;
    }
    if (ev.target.closest("#web-open-quote") && row.quote_id && typeof window.openQuote === "function") {
      await window.openQuote(row.quote_id);
      if (typeof window.showPanel === "function") window.showPanel("quote");
      return;
    }
    const statusBtn = ev.target.closest("[data-status]");
    if (!statusBtn) return;
    const status = statusBtn.getAttribute("data-status");
    if (!REQUEST_STATUSES.includes(status)) return;
    const { error } = await shop().supabaseClient.from("web_quote_requests")
      .update({ status, updated_at: new Date().toISOString() })
      .eq("id", row.id);
    if (error) {
      shop().showStatus("Couldn't save — try again", "error");
      return;
    }
    shop().showStatus("Status: " + statusLabel(status), "success");
    await loadAll();
    renderDetail(requests.find(item => item.id === id));
  });

  window.renderWebRequests = loadAll;
}
