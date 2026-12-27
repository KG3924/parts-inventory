import { createClient } from "jsr:@supabase/supabase-js@2";

const ALLOWED_ORIGINS = new Set([
  "https://inmarsystems.com",
  "https://www.inmarsystems.com",
  "https://inventory.inmarsystems.com",
  "https://kg3924.github.io",
]);

const RATE_WINDOW_MS = 15 * 60 * 1000;
const EMAIL_LIMIT = 5;
const IP_LIMIT = 8;

export type QuoteLineIn = { part_number?: unknown; qty?: unknown };

export type QuoteRequestBody = {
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

export type StorefrontPart = { part_number: string; web_description?: string | null };

export type SubmitClients = {
  listStorefrontParts: (partNumbers: string[]) => PromiseLike<{ data: StorefrontPart[] | null; error: { message?: string } | null }>;
  findInventoryIds: (partNumbers: string[]) => PromiseLike<{ data: { id: string; part_number: string }[] | null; error: { message?: string } | null }>;
  countRecent: (emailKey: string, ipHash: string, sinceIso: string) => PromiseLike<{ emailCount: number; ipCount: number; error: { message?: string } | null }>;
  insertRequest: (row: Record<string, unknown>, lines: Record<string, unknown>[]) => PromiseLike<{ error: { message?: string } | null }>;
  insertRateEvent: (emailKey: string, ipHash: string) => PromiseLike<{ error: { message?: string } | null }>;
  // Optional. Reads the web_quote_inbox setting. When absent, no email is sent.
  readInbox?: () => PromiseLike<{ data: string | null; error: { message?: string } | null }>;
};

export const DEFAULT_WEB_QUOTE_FROM = "In-Mar Spare Parts <quotes@inmarsystems.com>";
const RESEND_URL = "https://api.resend.com/emails";
const EMAIL_TIMEOUT_MS = 5000;

export type EmailNotice = {
  name: string;
  company: string;
  email: string;
  phone: string;
  vessel: string;
  serial: string;
  tax: string;
  notes: string;
  lines: { part_number: string; qty: number; description?: string | null }[];
  receivedAt: Date;
};

export function escapeHtml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function centralTime(date: Date): string {
  const text = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Chicago",
    year: "numeric",
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
  }).format(date);
  return text;
}

function lineText(line: { part_number: string; qty: number; description?: string | null }): string {
  const desc = (line.description || "").trim();
  return `${line.qty} x ${line.part_number}${desc ? " - " + desc : ""}`;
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

// Sends one notice email. Never throws: any problem is logged and the request still succeeds.
export async function sendQuoteNotice(
  clients: SubmitClients,
  notice: EmailNotice,
  fetcher: typeof fetch = fetch,
): Promise<"sent" | "skipped" | "failed"> {
  try {
    const apiKey = (Deno.env.get("RESEND_API_KEY") || "").trim();
    if (!apiKey) {
      console.log("web quote email skipped: RESEND_API_KEY is not set");
      return "skipped";
    }
    if (!clients.readInbox) return "skipped";
    const inboxRes = await clients.readInbox();
    if (inboxRes.error) {
      console.error("web quote email skipped: could not read web_quote_inbox", inboxRes.error.message || "");
      return "failed";
    }
    const inbox = (inboxRes.data || "").trim();
    if (!inbox) {
      console.log("web quote email skipped: web_quote_inbox is blank");
      return "skipped";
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
      console.error(`web quote email failed: Resend returned ${res.status} ${detail.slice(0, 300)}`);
      return "failed";
    }
    await res.body?.cancel().catch(() => {});
    return "sent";
  } catch (err) {
    console.error("web quote email failed:", err instanceof Error ? err.message : String(err));
    return "failed";
  }
}

function allowedOrigin(req: Request): string | null {
  const origin = req.headers.get("Origin");
  if (origin && ALLOWED_ORIGINS.has(origin)) return origin;
  return null;
}

function headersFor(req: Request, json: boolean): Headers {
  const headers = new Headers();
  headers.set("Vary", "Origin");
  const origin = allowedOrigin(req);
  if (origin) headers.set("Access-Control-Allow-Origin", origin);
  if (json) headers.set("Content-Type", "application/json");
  return headers;
}

function json(req: Request, body: Record<string, unknown>, status: number): Response {
  return new Response(JSON.stringify(body), { status, headers: headersFor(req, true) });
}

function options(req: Request): Response {
  const headers = new Headers();
  headers.set("Vary", "Origin");
  const origin = allowedOrigin(req);
  if (origin) {
    headers.set("Access-Control-Allow-Origin", origin);
    headers.set(
      "Access-Control-Allow-Headers",
      "authorization, x-client-info, apikey, content-type",
    );
    headers.set("Access-Control-Allow-Methods", "POST, OPTIONS");
  }
  return new Response(null, { status: 204, headers });
}

export function stripTags(value: string): string {
  return value.replace(/<[^>]*>/g, " ").replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, "");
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

export function looksLikeEmail(value: string): boolean {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
}

export function clientIp(req: Request): string {
  const forwarded = req.headers.get("x-forwarded-for") || "";
  const first = forwarded.split(",")[0].trim();
  return first || req.headers.get("cf-connecting-ip") || "unknown";
}

export async function hashIp(ip: string): Promise<string> {
  const bytes = new TextEncoder().encode(ip);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest)).map(b => b.toString(16).padStart(2, "0")).join("");
}

export function parseLines(raw: unknown): { part_number: string; qty: number }[] | string {
  if (!Array.isArray(raw) || raw.length === 0) return "Add at least one part.";
  if (raw.length > 40) return "A request can have 40 parts or fewer.";
  const lines: { part_number: string; qty: number }[] = [];
  for (const item of raw) {
    const row = item && typeof item === "object" ? item as QuoteLineIn : {};
    const part = cleanLine(row.part_number, 80);
    const qty = typeof row.qty === "number" ? row.qty : Number(row.qty);
    if (!part) return "Each line needs a part number.";
    if (!Number.isInteger(qty) || qty < 1 || qty > 9999) return "Each quantity must be a whole number, 1 or more.";
    lines.push({ part_number: part, qty });
  }
  return lines;
}

export async function handleSubmitWebQuoteRequest(req: Request, clients: SubmitClients): Promise<Response> {
  if (req.method === "OPTIONS") return options(req);
  if (req.method !== "POST") return json(req, { error: "POST only" }, 405);

  let body: QuoteRequestBody;
  try {
    body = await req.json();
  } catch {
    return json(req, { error: "Could not read the request." }, 400);
  }
  if (!body || typeof body !== "object") return json(req, { error: "Could not read the request." }, 400);

  if (cleanLine(body.website, 200)) {
    return json(req, { ok: true }, 200);
  }

  const name = cleanLine(body.name, 120);
  const company = cleanLine(body.company, 160);
  const email = cleanLine(body.email, 200);
  const phone = cleanLine(body.phone, 40);
  const vessel = cleanLine(body.vessel_model, 120);
  const serial = cleanLine(body.serial_number, 80);
  const tax = cleanLine(body.tax_exempt_number, 80);
  const notes = cleanNotes(body.notes, 2000);
  if (!name) return json(req, { error: "Type your name." }, 400);
  if (!email || !looksLikeEmail(email)) return json(req, { error: "Type a valid email." }, 400);

  const lines = parseLines(body.lines);
  if (typeof lines === "string") return json(req, { error: lines }, 400);

  const wanted = [...new Set(lines.map(line => line.part_number.toLowerCase()))];
  const catalog = await clients.listStorefrontParts(lines.map(line => line.part_number));
  if (catalog.error) return json(req, { error: "Could not check parts. Try again." }, 503);
  const allowed = new Set((catalog.data || []).map(row => String(row.part_number || "").toLowerCase()));
  if (wanted.some(part => !allowed.has(part))) {
    return json(req, { error: "One or more parts are not available to request." }, 400);
  }

  const ids = await clients.findInventoryIds(lines.map(line => line.part_number));
  if (ids.error) return json(req, { error: "Could not check parts. Try again." }, 503);
  const idByPart = new Map((ids.data || []).map(row => [String(row.part_number || "").toLowerCase(), row.id]));

  const key = emailKey(email);
  const ipHash = await hashIp(clientIp(req));
  const since = new Date(Date.now() - RATE_WINDOW_MS).toISOString();
  const recent = await clients.countRecent(key, ipHash, since);
  if (recent.error) return json(req, { error: "Could not send the request. Try again." }, 503);
  if (recent.emailCount >= EMAIL_LIMIT || recent.ipCount >= IP_LIMIT) {
    return json(req, { error: "Too many requests. Try again later." }, 429);
  }

  const descriptions = new Map(
    (catalog.data || []).map(row => [String(row.part_number || "").toLowerCase(), row.web_description ?? null]),
  );

  const insert = await clients.insertRequest({
    name,
    company: company || null,
    email,
    phone: phone || null,
    vessel_model: vessel || null,
    serial_number: serial || null,
    tax_exempt_number: tax || null,
    notes: notes || null,
    status: "new",
  }, lines.map((line, i) => ({
    line_no: i + 1,
    inventory_id: idByPart.get(line.part_number.toLowerCase()) || null,
    part_number: line.part_number,
    qty: line.qty,
  })));
  if (insert.error) return json(req, { error: "Could not send the request. Try again." }, 503);

  await clients.insertRateEvent(key, ipHash);
  await sendQuoteNotice(clients, {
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
      description: descriptions.get(line.part_number.toLowerCase()) ?? null,
    })),
    receivedAt: new Date(),
  });
  return json(req, { ok: true }, 200);
}

function clientsFromEnv(): SubmitClients {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const service = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  return {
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
    async countRecent(email, ipHash, sinceIso) {
      const emailRes = await service.from("web_quote_rate_events").select("id", { count: "exact", head: true })
        .eq("email_key", email).gte("created_at", sinceIso);
      const ipRes = await service.from("web_quote_rate_events").select("id", { count: "exact", head: true })
        .eq("ip_hash", ipHash).gte("created_at", sinceIso);
      if (emailRes.error || ipRes.error) {
        return { emailCount: 0, ipCount: 0, error: emailRes.error || ipRes.error };
      }
      return { emailCount: emailRes.count || 0, ipCount: ipRes.count || 0, error: null };
    },
    async insertRequest(row, lines) {
      const inserted = await service.from("web_quote_requests").insert(row).select("id").single();
      if (inserted.error || !inserted.data) return { error: inserted.error || { message: "insert failed" } };
      const withId = lines.map(line => ({ ...line, request_id: inserted.data.id }));
      const lineRes = await service.from("web_quote_request_lines").insert(withId);
      return { error: lineRes.error };
    },
    async readInbox() {
      const { data, error } = await service.from("app_settings").select("value").eq("key", "web_quote_inbox").maybeSingle();
      if (error) return { data: null, error };
      return { data: data?.value ?? null, error: null };
    },
    async insertRateEvent(email, ipHash) {
      const res = await service.from("web_quote_rate_events").insert({ email_key: email, ip_hash: ipHash });
      return { error: res.error };
    },
  };
}

if (import.meta.main) {
  Deno.serve((req) => handleSubmitWebQuoteRequest(req, clientsFromEnv()));
}
