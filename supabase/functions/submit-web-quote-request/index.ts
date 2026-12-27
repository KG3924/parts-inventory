import { createClient } from "jsr:@supabase/supabase-js@2";

const DEFAULT_ALLOWED_ORIGINS = [
  "https://inmarsystems.com",
  "https://www.inmarsystems.com",
  "https://inventory.inmarsystems.com",
  "https://kg3924.github.io",
];

const RATE_WINDOW_SECONDS = 15 * 60;
const EMAIL_LIMIT = 5;
const IP_LIMIT = 8;

export const DEFAULT_WEB_QUOTE_FROM = "In-Mar Spare Parts <quotes@inmarsystems.com>";
const RESEND_URL = "https://api.resend.com/emails";
const TURNSTILE_VERIFY_URL = "https://challenges.cloudflare.com/turnstile/v0/siteverify";
const EMAIL_TIMEOUT_MS = 5000;
const TURNSTILE_TIMEOUT_MS = 5000;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type QuoteLineIn = {
  part_number?: unknown;
  qty?: unknown;
  manual?: unknown;
  is_manual?: unknown;
};

export type QuoteRequestBody = {
  client_request_id?: unknown;
  turnstile_token?: unknown;
  name?: unknown;
  company?: unknown;
  email?: unknown;
  phone?: unknown;
  vessel_model?: unknown;
  serial_number?: unknown;
  tax_exempt_number?: unknown;
  notes?: unknown;
  website?: unknown;
  lines?: unknown;
};

export type ParsedLine = { part_number: string; qty: number; is_manual: boolean };
export type StorefrontPart = { part_number: string; web_description?: string | null };

export type ExistingRequest = { id: string | null; contentHash: string | null; error: { message?: string } | null };

export type SubmitClients = {
  isEnabled: () => PromiseLike<{ enabled: boolean; error: { message?: string } | null }>;
  findExistingRequest?: (clientRequestId: string) => PromiseLike<ExistingRequest>;
  listStorefrontParts: (partNumbers: string[]) => PromiseLike<{ data: StorefrontPart[] | null; error: { message?: string } | null }>;
  findInventoryIds: (partNumbers: string[]) => PromiseLike<{ data: { id: string; part_number: string }[] | null; error: { message?: string } | null }>;
  checkAndRecordRate: (
    emailKey: string,
    ipHash: string,
    windowSeconds: number,
    emailLimit: number,
    ipLimit: number,
  ) => PromiseLike<{ allowed: boolean; error: { message?: string } | null }>;
  submitRequest: (
    clientRequestId: string | null,
    row: Record<string, unknown>,
    lines: Record<string, unknown>[],
  ) => PromiseLike<{ id: string | null; duplicate: boolean; conflict: boolean; error: { message?: string } | null }>;
  recordEmailResult?: (
    requestId: string,
    status: "sent" | "skipped" | "failed",
    error: string | null,
  ) => PromiseLike<{ error: { message?: string } | null }>;
  // Optional. Reads the web_quote_inbox setting. When absent, no email is sent.
  readInbox?: () => PromiseLike<{ data: string | null; error: { message?: string } | null }>;
};

export type EmailNotice = {
  name: string;
  company: string;
  email: string;
  phone: string;
  vessel: string;
  serial: string;
  tax: string;
  notes: string;
  lines: { part_number: string; qty: number; description?: string | null; is_manual?: boolean }[];
  receivedAt: Date;
};

export type EmailResult = {
  status: "sent" | "skipped" | "failed";
  error: string | null;
};

export function getAllowedOrigins(envRaw?: string): Set<string> {
  const out = new Set<string>(DEFAULT_ALLOWED_ORIGINS);
  const raw = envRaw !== undefined ? envRaw : (Deno.env.get("ALLOWED_WEB_ORIGINS") || "");
  for (const part of raw.split(",")) {
    const clean = part.trim().replace(/\/+$/, "");
    if (clean) out.add(clean);
  }
  return out;
}

export function allowedOrigin(req: Request, allowed: Set<string> = getAllowedOrigins()): string | null {
  const origin = (req.headers.get("Origin") || "").trim().replace(/\/+$/, "");
  if (origin && allowed.has(origin)) return origin;
  return null;
}

function headersFor(req: Request, json: boolean, allowed: Set<string>): Headers {
  const headers = new Headers();
  headers.set("Vary", "Origin");
  const origin = allowedOrigin(req, allowed);
  if (origin) headers.set("Access-Control-Allow-Origin", origin);
  if (json) headers.set("Content-Type", "application/json");
  return headers;
}

function json(req: Request, body: Record<string, unknown>, status: number, allowed: Set<string>): Response {
  return new Response(JSON.stringify(body), { status, headers: headersFor(req, true, allowed) });
}

function options(req: Request, allowed: Set<string>): Response {
  const origin = allowedOrigin(req, allowed);
  if (!origin) {
    return json(req, { error: "Origin not allowed." }, 403, allowed);
  }
  const headers = new Headers();
  headers.set("Vary", "Origin");
  headers.set("Access-Control-Allow-Origin", origin);
  headers.set(
    "Access-Control-Allow-Headers",
    "authorization, x-client-info, apikey, content-type",
  );
  headers.set("Access-Control-Allow-Methods", "POST, OPTIONS");
  return new Response(null, { status: 204, headers });
}

export function escapeHtml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function centralTime(date: Date): string {
  return new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Chicago",
    year: "numeric",
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
  }).format(date);
}

function lineText(line: { part_number: string; qty: number; description?: string | null; is_manual?: boolean }): string {
  const desc = (line.description || "").trim();
  const suffix = line.is_manual ? " (typed in by customer)" : (desc ? " - " + desc : "");
  return `${line.qty} x ${line.part_number}${suffix}`;
}

export function buildQuoteEmail(notice: EmailNotice): { subject: string; text: string; html: string } {
  const who = notice.company || notice.name;
  const n = notice.lines.length;
  const subject = `Website quote request: ${who} (${n} ${n === 1 ? "part" : "parts"})`;
  const fields: [string, string][] = [
    ["Name", notice.name],
    ["Company", notice.company],
    ["Email", notice.email],
    ["Phone", notice.phone],
    ["Tax-exempt #", notice.tax],
    ["Vessel / model", notice.vessel],
    ["Serial number", notice.serial],
    ["Received", centralTime(notice.receivedAt) + " (Central)"],
  ];
  const shown = fields.filter(([label, value]) => value || label === "Name" || label === "Email" || label === "Received");
  const footer = "Open the parts app, go to Home, then Web requests, to make the draft quote.";

  const textParts = shown.map(([label, value]) => `${label}: ${value || "-"}`);
  textParts.push("", "Parts:");
  for (const line of notice.lines) textParts.push("  " + lineText(line));
  if (notice.notes) textParts.push("", "Notes / shipping:", notice.notes);
  textParts.push("", footer);
  const text = textParts.join("\n");

  const rows = shown.map(([label, value]) =>
    `<tr><td style="padding:2px 10px 2px 0"><b>${escapeHtml(label)}</b></td><td>${escapeHtml(value || "-")}</td></tr>`
  ).join("");
  const items = notice.lines.map(line => `<li>${escapeHtml(lineText(line))}</li>`).join("");
  const notesHtml = notice.notes
    ? `<p><b>Notes / shipping:</b><br>${escapeHtml(notice.notes).replace(/\n/g, "<br>")}</p>`
    : "";
  const html = `<div style="font-family:sans-serif;font-size:14px"><p><b>${escapeHtml(subject)}</b></p><table>${rows}</table><p><b>Parts:</b></p><ul>${items}</ul>${notesHtml}<p>${escapeHtml(footer)}</p></div>`;
  return { subject, text, html };
}

// Sends one notice email. Never throws: any problem is logged and recorded on the request.
export async function sendQuoteNotice(
  clients: SubmitClients,
  notice: EmailNotice,
  fetcher: typeof fetch = fetch,
): Promise<EmailResult> {
  try {
    const apiKey = (Deno.env.get("RESEND_API_KEY") || "").trim();
    if (!apiKey) {
      const msg = "RESEND_API_KEY is not set";
      console.log("web quote email skipped:", msg);
      return { status: "skipped", error: msg };
    }
    if (!clients.readInbox) {
      return { status: "skipped", error: "Inbox reader not configured" };
    }
    const inboxRes = await clients.readInbox();
    if (inboxRes.error) {
      const msg = `Could not read web_quote_inbox: ${inboxRes.error.message || "unknown error"}`;
      console.error("web quote email failed:", msg);
      return { status: "failed", error: msg };
    }
    const inbox = (inboxRes.data || "").trim();
    if (!inbox) {
      const msg = "web_quote_inbox is blank";
      console.log("web quote email skipped:", msg);
      return { status: "skipped", error: msg };
    }
    const from = (Deno.env.get("WEB_QUOTE_FROM") || "").trim() || DEFAULT_WEB_QUOTE_FROM;
    const mail = buildQuoteEmail(notice);
    const res = await fetcher(RESEND_URL, {
      method: "POST",
      headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from,
        to: [inbox],
        reply_to: notice.email,
        subject: mail.subject,
        text: mail.text,
        html: mail.html,
      }),
      signal: AbortSignal.timeout(EMAIL_TIMEOUT_MS),
    });
    if (!res.ok) {
      const detail = await res.text().catch(() => "");
      const msg = `Resend returned ${res.status}: ${detail.slice(0, 300)}`.trim();
      console.error("web quote email failed:", msg);
      return { status: "failed", error: msg };
    }
    await res.body?.cancel().catch(() => {});
    return { status: "sent", error: null };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    console.error("web quote email failed:", msg);
    return { status: "failed", error: msg };
  }
}

// Verifies Cloudflare Turnstile token against siteverify.
// Fails closed: if TURNSTILE_SECRET_KEY is missing or empty, new submissions are
// refused with 503 { paused: true }, which makes the site show its email/phone
// fallback. Once the secret is set, every new submission must pass Turnstile.
export async function verifyTurnstile(
  token: string,
  remoteIp: string,
  fetcher: typeof fetch = fetch,
): Promise<{ ok: boolean; status: number; error?: string }> {
  const secret = (Deno.env.get("TURNSTILE_SECRET_KEY") || "").trim();
  if (!secret) {
    console.error("web quote refused: TURNSTILE_SECRET_KEY is not set");
    return { ok: false, status: 503, error: "Website quote requests are temporarily paused." };
  }
  if (!token) {
    return { ok: false, status: 400, error: "Please complete the verification check and try again." };
  }
  try {
    const params = new URLSearchParams();
    params.set("secret", secret);
    params.set("response", token);
    if (remoteIp && remoteIp !== "unknown") params.set("remoteip", remoteIp);
    const res = await fetcher(TURNSTILE_VERIFY_URL, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: params.toString(),
      signal: AbortSignal.timeout(TURNSTILE_TIMEOUT_MS),
    });
    if (!res.ok) {
      await res.body?.cancel().catch(() => {});
      return { ok: false, status: 503, error: "Could not verify your request. Please try again." };
    }
    const payload = await res.json().catch(() => ({})) as { success?: boolean };
    if (payload.success !== true) {
      return { ok: false, status: 400, error: "Verification check failed. Please try again." };
    }
    return { ok: true, status: 200 };
  } catch {
    return { ok: false, status: 503, error: "Could not verify your request. Please try again." };
  }
}

// Removes only the < and > characters. Text between them is kept, so
// "Bolt <M8 x 20>" is stored as "Bolt M8 x 20", not "Bolt".
export function stripTags(value: string): string {
  return value.replace(/[<>]/g, "").replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, "");
}

export function cleanLine(value: unknown, max: number): string {
  if (typeof value !== "string") return "";
  return stripTags(value).replace(/\s+/g, " ").trim().slice(0, max);
}

export function cleanNotes(value: unknown, max: number): string {
  if (typeof value !== "string") return "";
  return stripTags(value).replace(/\r\n?/g, "\n").trim().slice(0, max);
}

export function emailKey(value: string): string {
  return value.trim().toLowerCase();
}

// Strict email check. Applied to the trimmed value as the customer typed it,
// before stripTags, so angle brackets, quotes, commas and newlines are rejected
// instead of being cleaned away. Max length 254.
export const EMAIL_MAX_LENGTH = 254;
const STRICT_EMAIL_RE = /^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$/;

export function looksLikeEmail(value: string): boolean {
  const v = value.trim();
  return v.length > 0 && v.length <= EMAIL_MAX_LENGTH && STRICT_EMAIL_RE.test(v);
}

// Returns the trimmed email only when it passes the strict check, else null.
export function validatedEmail(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const v = value.trim();
  return looksLikeEmail(v) ? v : null;
}

// Trusted client IP extraction for Supabase Edge Functions.
// Supabase Edge Functions sit behind Cloudflare. Cloudflare overwrites
// cf-connecting-ip on every incoming request with the real client IP, so a
// caller cannot spoof it (source: Cloudflare Fundamentals — HTTP Request
// Headers, https://developers.cloudflare.com/fundamentals/reference/http-request-headers/,
// and Supabase Edge Functions discussions #7884 / #52585).
// If cf-connecting-ip is absent (e.g., local dev), fall back to the RIGHTMOST
// non-empty entry in x-forwarded-for (appended by the nearest trusted proxy),
// NEVER the leftmost entry (which a caller can forge).
export function clientIp(req: Request): string {
  const cf = (req.headers.get("cf-connecting-ip") || "").trim();
  if (cf) return cf;
  const forwarded = req.headers.get("x-forwarded-for") || "";
  const parts = forwarded.split(",").map(s => s.trim()).filter(Boolean);
  if (parts.length > 0) return parts[parts.length - 1];
  return "unknown";
}

export async function hashIp(ip: string): Promise<string> {
  const bytes = new TextEncoder().encode(ip);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest)).map(b => b.toString(16).padStart(2, "0")).join("");
}

export function parseLines(raw: unknown): ParsedLine[] | string {
  if (!Array.isArray(raw) || raw.length === 0) return "Add at least one part.";
  if (raw.length > 40) return "A request can have 40 parts or fewer.";
  const lines: ParsedLine[] = [];
  for (const item of raw) {
    const row = item && typeof item === "object" ? item as QuoteLineIn : {};
    const part = cleanLine(row.part_number, 80);
    const qty = typeof row.qty === "number" ? row.qty : Number(row.qty);
    const isManual = row.manual === true || row.is_manual === true;
    if (!part) return "Each line needs a part number.";
    if (!Number.isInteger(qty) || qty < 1 || qty > 9999) return "Each quantity must be a whole number, 1 or more.";
    lines.push({ part_number: part, qty, is_manual: isManual });
  }
  return lines;
}

// Kill switch. Only an explicit "true" turns submissions on. A missing row,
// blank value, or anything else is treated as OFF.
export function isSettingEnabled(value: string | null | undefined): boolean {
  return (value ?? "").trim().toLowerCase() === "true";
}

// Largest request body accepted, in bytes. Checked before the JSON is parsed.
export const MAX_BODY_BYTES = 32 * 1024;

// Reads the body with a hard cap, so a missing, false, or chunked
// Content-Length cannot get a larger body past the limit.
export async function readBodyCapped(
  req: Request,
  maxBytes: number = MAX_BODY_BYTES,
): Promise<{ ok: true; text: string } | { ok: false; tooLarge: boolean }> {
  const declared = req.headers.get("content-length");
  if (declared !== null && /^\d+$/.test(declared.trim()) && Number(declared.trim()) > maxBytes) {
    await req.body?.cancel().catch(() => {});
    return { ok: false, tooLarge: true };
  }
  if (!req.body) return { ok: true, text: "" };
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => {});
        return { ok: false, tooLarge: true };
      }
      chunks.push(value);
    }
  } catch {
    return { ok: false, tooLarge: false };
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { ok: true, text: new TextDecoder().decode(bytes) };
}

// Content fingerprint stored with the request: sha256 of the normalized email
// plus the normalized lines (part number, quantity, manual flag, in order).
// A retry with the same client_request_id must carry the same fingerprint.
export async function contentHash(email: string, lines: ParsedLine[]): Promise<string> {
  const normalized = {
    email: emailKey(email),
    lines: lines.map(line => [line.part_number.trim().toLowerCase(), line.qty, line.is_manual === true]),
  };
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(normalized)));
  return Array.from(new Uint8Array(digest)).map(b => b.toString(16).padStart(2, "0")).join("");
}

function replayResponse(
  req: Request,
  allowed: Set<string>,
  storedHash: string | null,
  incomingHash: string,
): Response {
  // Rows saved before the fingerprint column existed have no hash; treat them as an exact replay.
  if (storedHash && storedHash !== incomingHash) {
    return json(req, { error: "This request id was already used for a different request. Please send it again." }, 409, allowed);
  }
  return json(req, { ok: true, duplicate: true }, 200, allowed);
}

export async function handleSubmitWebQuoteRequest(
  req: Request,
  clients: SubmitClients,
  fetcher: typeof fetch = fetch,
): Promise<Response> {
  const allowed = getAllowedOrigins();
  if (req.method === "OPTIONS") return options(req, allowed);
  if (!allowedOrigin(req, allowed)) {
    return json(req, { error: "Origin not allowed." }, 403, allowed);
  }
  if (req.method !== "POST") return json(req, { error: "POST only" }, 405, allowed);

  const enabledRes = await clients.isEnabled();
  if (enabledRes.error) {
    return json(req, { error: "Could not send the request. Try again." }, 503, allowed);
  }
  if (!enabledRes.enabled) {
    return json(req, { error: "Website quote requests are temporarily paused.", paused: true }, 503, allowed);
  }

  const raw = await readBodyCapped(req);
  if (!raw.ok) {
    if (raw.tooLarge) return json(req, { error: "The request is too large." }, 413, allowed);
    return json(req, { error: "Could not read the request." }, 400, allowed);
  }
  let body: QuoteRequestBody;
  try {
    body = JSON.parse(raw.text);
  } catch {
    return json(req, { error: "Could not read the request." }, 400, allowed);
  }
  if (!body || typeof body !== "object") return json(req, { error: "Could not read the request." }, 400, allowed);

  if (cleanLine(body.website, 200)) {
    return json(req, { ok: true }, 200, allowed);
  }

  let clientRequestId: string | null = null;
  if (body.client_request_id != null && body.client_request_id !== "") {
    if (typeof body.client_request_id !== "string" || !UUID_RE.test(body.client_request_id.trim())) {
      return json(req, { error: "Invalid request id." }, 400, allowed);
    }
    clientRequestId = body.client_request_id.trim().toLowerCase();
  }

  const name = cleanLine(body.name, 120);
  const company = cleanLine(body.company, 160);
  // Validate the raw trimmed email. Do not run it through cleanLine first:
  // that would strip < and > and could turn a bad address into a valid one.
  const email = validatedEmail(body.email);

  const phone = cleanLine(body.phone, 40);
  const vessel = cleanLine(body.vessel_model, 120);
  const serial = cleanLine(body.serial_number, 80);
  const tax = cleanLine(body.tax_exempt_number, 80);
  const notes = cleanNotes(body.notes, 2000);
  if (!name) return json(req, { error: "Type your name." }, 400, allowed);
  if (!email) return json(req, { error: "Type a valid email address." }, 400, allowed);

  const lines = parseLines(body.lines);
  if (typeof lines === "string") return json(req, { error: lines }, 400, allowed);

  // Order of checks:
  //  1. Origin allowlist (403) and POST only.
  //  2. Kill switch (503 paused).
  //  3. Body size cap (413), JSON parse, honeypot, field and line validation.
  //  4. Duplicate lookup by client_request_id. An exact replay (same content
  //     fingerprint) returns the saved request; the same id with different
  //     content returns 409. A replay creates nothing, so it skips Turnstile
  //     and the rate limit and does not use up either.
  //  5. Turnstile. A missing secret refuses new submissions (503 paused).
  //  6. Catalogue check for non-manual lines.
  //  7. Rate limit (429).
  //  8. Save. web_quote_submit_request re-checks the id and fingerprint under a
  //     lock, so two requests racing with the same id still get one row.
  const hash = await contentHash(email, lines);
  if (clientRequestId && clients.findExistingRequest) {
    const existing = await clients.findExistingRequest(clientRequestId);
    if (existing.error) {
      return json(req, { error: "Could not send the request. Try again." }, 503, allowed);
    }
    if (existing.id) {
      return replayResponse(req, allowed, existing.contentHash, hash);
    }
  }

  const ip = clientIp(req);
  const turnstileToken = typeof body.turnstile_token === "string" ? body.turnstile_token.trim() : "";
  const turnstile = await verifyTurnstile(turnstileToken, ip, fetcher);
  if (!turnstile.ok) {
    if (turnstile.status === 503 && !(Deno.env.get("TURNSTILE_SECRET_KEY") || "").trim()) {
      return json(req, { error: turnstile.error, paused: true }, 503, allowed);
    }
    return json(req, { error: turnstile.error || "Verification check failed." }, turnstile.status, allowed);
  }

  // Only catalog (non-manual) lines are checked against storefront_parts and
  // linked to inventory_id. Manual lines never link to inventory and are never priced.
  const catalogLines = lines.filter(line => !line.is_manual);
  const descriptions = new Map<string, string | null>();
  const idByPart = new Map<string, string>();

  if (catalogLines.length > 0) {
    const catalogPartNumbers = catalogLines.map(line => line.part_number);
    const wanted = [...new Set(catalogPartNumbers.map(pn => pn.toLowerCase()))];
    const catalog = await clients.listStorefrontParts(catalogPartNumbers);
    if (catalog.error) return json(req, { error: "Could not check parts. Try again." }, 503, allowed);
    const allowedParts = new Set((catalog.data || []).map(row => String(row.part_number || "").toLowerCase()));
    if (wanted.some(part => !allowedParts.has(part))) {
      return json(req, { error: "One or more parts are not available to request." }, 400, allowed);
    }
    for (const row of catalog.data || []) {
      descriptions.set(String(row.part_number || "").toLowerCase(), row.web_description ?? null);
    }

    const ids = await clients.findInventoryIds(catalogPartNumbers);
    if (ids.error) return json(req, { error: "Could not check parts. Try again." }, 503, allowed);
    for (const row of ids.data || []) {
      idByPart.set(String(row.part_number || "").toLowerCase(), row.id);
    }
  }

  const key = emailKey(email);
  const ipHash = await hashIp(ip);
  const rate = await clients.checkAndRecordRate(key, ipHash, RATE_WINDOW_SECONDS, EMAIL_LIMIT, IP_LIMIT);
  if (rate.error) return json(req, { error: "Could not send the request. Try again." }, 503, allowed);
  if (!rate.allowed) {
    return json(req, { error: "Too many requests. Try again later." }, 429, allowed);
  }

  const saved = await clients.submitRequest(
    clientRequestId,
    {
      name,
      company: company || null,
      email,
      phone: phone || null,
      vessel_model: vessel || null,
      serial_number: serial || null,
      tax_exempt_number: tax || null,
      notes: notes || null,
      content_hash: hash,
    },
    lines.map(line => ({
      inventory_id: line.is_manual ? null : (idByPart.get(line.part_number.toLowerCase()) || null),
      part_number: line.part_number,
      qty: line.qty,
      is_manual: line.is_manual,
    })),
  );
  if (saved.error || !saved.id) {
    return json(req, { error: "Could not send the request. Try again." }, 503, allowed);
  }
  if (saved.conflict) {
    return json(req, { error: "This request id was already used for a different request. Please send it again." }, 409, allowed);
  }
  if (saved.duplicate) {
    return json(req, { ok: true, duplicate: true }, 200, allowed);
  }

  const emailResult = await sendQuoteNotice(clients, {
    name,
    company,
    email,
    phone,
    vessel,
    serial,
    tax,
    notes,
    lines: lines.map(line => ({
      ...line,
      description: line.is_manual ? null : (descriptions.get(line.part_number.toLowerCase()) ?? null),
    })),
    receivedAt: new Date(),
  }, fetcher);

  if (clients.recordEmailResult) {
    try {
      await clients.recordEmailResult(saved.id, emailResult.status, emailResult.error);
    } catch (err) {
      console.error("web quote email status update failed:", err instanceof Error ? err.message : String(err));
    }
  }

  return json(req, { ok: true }, 200, allowed);
}

function clientsFromEnv(): SubmitClients {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const service = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  return {
    async isEnabled() {
      const { data, error } = await service.from("app_settings").select("value").eq("key", "web_quotes_enabled").maybeSingle();
      if (error) return { enabled: true, error };
      // No row means the switch was never set: OFF.
      return { enabled: isSettingEnabled(data?.value), error: null };
    },
    async findExistingRequest(clientRequestId) {
      const { data, error } = await service.from("web_quote_requests").select("id,content_hash").eq("client_request_id", clientRequestId).maybeSingle();
      if (error) return { id: null, contentHash: null, error };
      return { id: data?.id ?? null, contentHash: data?.content_hash ?? null, error: null };
    },
    async listStorefrontParts(partNumbers) {
      const { data, error } = await service.from("storefront_parts").select("part_number,web_description");
      if (error) return { data: null, error };
      const wanted = new Set(partNumbers.map(part => part.toLowerCase()));
      return {
        data: (data || []).filter(row => wanted.has(String(row.part_number || "").toLowerCase())),
        error: null,
      };
    },
    async findInventoryIds(partNumbers) {
      const { data, error } = await service.from("inventory").select("id,part_number");
      if (error) return { data: null, error };
      const wanted = new Set(partNumbers.map(part => part.toLowerCase()));
      return {
        data: (data || []).filter(row => wanted.has(String(row.part_number || "").toLowerCase())),
        error: null,
      };
    },
    async checkAndRecordRate(email, ipHash, windowSeconds, emailLimit, ipLimit) {
      const { data, error } = await service.rpc("web_quote_check_and_record_rate", {
        p_email_key: email,
        p_ip_hash: ipHash,
        p_window_seconds: windowSeconds,
        p_email_limit: emailLimit,
        p_ip_limit: ipLimit,
      });
      if (error) return { allowed: false, error };
      const out = typeof data === "string" ? JSON.parse(data) : data;
      return { allowed: Boolean(out && out.allowed === true), error: null };
    },
    async submitRequest(clientRequestId, row, lines) {
      const { data, error } = await service.rpc("web_quote_submit_request", {
        p_client_request_id: clientRequestId,
        p_request: row,
        p_lines: lines,
      });
      if (error) return { id: null, duplicate: false, conflict: false, error };
      const out = typeof data === "string" ? JSON.parse(data) : data;
      return {
        id: out?.id ?? null,
        duplicate: Boolean(out && out.duplicate === true),
        conflict: Boolean(out && out.conflict === true),
        error: null,
      };
    },
    async recordEmailResult(requestId, status, emailError) {
      const { error } = await service.rpc("web_quote_record_email_result", {
        p_request_id: requestId,
        p_status: status,
        p_error: emailError,
      });
      return { error };
    },
    async readInbox() {
      const { data, error } = await service.from("app_settings").select("value").eq("key", "web_quote_inbox").maybeSingle();
      if (error) return { data: null, error };
      return { data: data?.value ?? null, error: null };
    },
  };
}

if (import.meta.main) {
  Deno.serve((req) => handleSubmitWebQuoteRequest(req, clientsFromEnv()));
}
