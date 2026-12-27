import { assertEquals } from "jsr:@std/assert";
import { buildQuoteEmail, escapeHtml, handleSubmitWebQuoteRequest, stripTags } from "./index.ts";

const SITE = "https://www.inmarsystems.com";

function post(body: unknown, origin = SITE): Request {
  return new Request("https://project.supabase.co/functions/v1/submit-web-quote-request", {
    method: "POST",
    headers: { "Content-Type": "application/json", Origin: origin, "x-forwarded-for": "203.0.113.9" },
    body: JSON.stringify(body),
  });
}

function stub(opts: {
  catalog?: { part_number: string }[];
  emailCount?: number;
  ipCount?: number;
} = {}) {
  const inserted: { row: Record<string, unknown>; lines: Record<string, unknown>[] }[] = [];
  const clients = {
    listStorefrontParts: async () => ({ data: opts.catalog ?? [{ part_number: "ZZ-ARM" }], error: null }),
    findInventoryIds: async () => ({ data: [{ id: "inv-1", part_number: "ZZ-ARM" }], error: null }),
    countRecent: async () => ({ emailCount: opts.emailCount ?? 0, ipCount: opts.ipCount ?? 0, error: null }),
    insertRequest: async (row: Record<string, unknown>, lines: Record<string, unknown>[]) => {
      inserted.push({ row, lines });
      return { error: null };
    },
    insertRateEvent: async () => ({ error: null }),
  };
  return { clients, inserted };
}

const valid = {
  name: "ZZ Pat",
  company: "ZZ Marine",
  email: "zz.pat@example.test",
  phone: "555-0100",
  vessel_model: "ZZ Hull",
  serial_number: "ZZ-9",
  tax_exempt_number: "TX-1",
  notes: "Need <b>soon</b>",
  lines: [{ part_number: "ZZ-ARM", qty: 2 }],
};

Deno.test("strips tags from stored text", () => {
  assertEquals(stripTags("Need <b>soon</b>"), "Need  soon ");
});

Deno.test("honeypot returns ok and does not insert", async () => {
  const { clients, inserted } = stub();
  const res = await handleSubmitWebQuoteRequest(post({ ...valid, website: "http://spam.test" }), clients);
  assertEquals(res.status, 200);
  assertEquals(inserted.length, 0);
});

Deno.test("rejects a part that is not on the catalog", async () => {
  const { clients, inserted } = stub({ catalog: [{ part_number: "ZZ-ARM" }] });
  const res = await handleSubmitWebQuoteRequest(post({
    ...valid,
    lines: [{ part_number: "ZZ-HIDDEN", qty: 1 }],
  }), clients);
  assertEquals(res.status, 400);
  assertEquals(inserted.length, 0);
});

Deno.test("rate limit refuses a busy email", async () => {
  const { clients, inserted } = stub({ emailCount: 5 });
  const res = await handleSubmitWebQuoteRequest(post(valid), clients);
  assertEquals(res.status, 429);
  assertEquals(inserted.length, 0);
});

Deno.test("valid request inserts cleaned fields", async () => {
  const { clients, inserted } = stub();
  const res = await handleSubmitWebQuoteRequest(post(valid), clients);
  assertEquals(res.status, 200);
  assertEquals(inserted.length, 1);
  assertEquals(inserted[0].row.notes, "Need  soon");
  assertEquals(inserted[0].row.status, "new");
  assertEquals(inserted[0].lines[0].inventory_id, "inv-1");
});

Deno.test("missing name is refused", async () => {
  const { clients, inserted } = stub();
  const res = await handleSubmitWebQuoteRequest(post({ ...valid, name: "  " }), clients);
  assertEquals(res.status, 400);
  assertEquals(inserted.length, 0);
});


// ---- Email notice ----

type Sent = { url: string; auth: string | null; body: Record<string, unknown> };

function withEmail(
  opts: { inbox?: string | null; inboxError?: boolean; resendStatus?: number; resendThrows?: boolean; catalog?: { part_number: string; web_description?: string }[] } = {},
) {
  const base = stub();
  const clients = {
    ...base.clients,
    listStorefrontParts: async () => ({
      data: opts.catalog ?? [{ part_number: "ZZ-ARM", web_description: "ZZ arm assembly" }],
      error: null,
    }),
    readInbox: async () =>
      opts.inboxError
        ? { data: null, error: { message: "read failed" } }
        : { data: opts.inbox === undefined ? "inbox@example.test" : opts.inbox, error: null },
  };
  return { clients, inserted: base.inserted };
}

async function withMockedResend(
  run: (sent: Sent[]) => Promise<void>,
  behavior: { status?: number; throws?: boolean } = {},
) {
  const sent: Sent[] = [];
  const originalFetch = globalThis.fetch;
  const hadKey = Deno.env.get("RESEND_API_KEY");
  Deno.env.set("RESEND_API_KEY", "re_test_key");
  globalThis.fetch = ((input: string | URL | Request, init?: RequestInit) => {
    const headers = new Headers(init?.headers);
    sent.push({
      url: String(input),
      auth: headers.get("Authorization"),
      body: JSON.parse(String(init?.body ?? "{}")),
    });
    if (behavior.throws) return Promise.reject(new Error("network down"));
    return Promise.resolve(new Response(JSON.stringify({ id: "email-1" }), { status: behavior.status ?? 200 }));
  }) as typeof fetch;
  try {
    await run(sent);
  } finally {
    globalThis.fetch = originalFetch;
    if (hadKey === undefined) Deno.env.delete("RESEND_API_KEY");
    else Deno.env.set("RESEND_API_KEY", hadKey);
  }
}

Deno.test("email is sent after a saved request with the right to and reply-to", async () => {
  await withMockedResend(async (sent) => {
    const { clients, inserted } = withEmail();
    const res = await handleSubmitWebQuoteRequest(post(valid), clients);
    assertEquals(res.status, 200);
    assertEquals(await res.json(), { ok: true });
    assertEquals(inserted.length, 1);
    assertEquals(sent.length, 1);
    assertEquals(sent[0].url, "https://api.resend.com/emails");
    assertEquals(sent[0].auth, "Bearer re_test_key");
    assertEquals(sent[0].body.from, "In-Mar Spare Parts <quotes@inmarsystems.com>");
    assertEquals(sent[0].body.to, ["inbox@example.test"]);
    assertEquals(sent[0].body.reply_to, "zz.pat@example.test");
    assertEquals(sent[0].body.subject, "Website quote request: ZZ Marine (1 part)");
    const text = String(sent[0].body.text);
    assertEquals(text.includes("2 x ZZ-ARM - ZZ arm assembly"), true);
    assertEquals(text.includes("Tax-exempt #: TX-1"), true);
    assertEquals(text.includes("Central"), true);
    assertEquals(text.includes("Home, then Web requests"), true);
  });
});

Deno.test("no email on honeypot, rejected, or rate-limited requests", async () => {
  await withMockedResend(async (sent) => {
    const honey = withEmail();
    assertEquals((await handleSubmitWebQuoteRequest(post({ ...valid, website: "bot" }), honey.clients)).status, 200);

    const badPart = withEmail({ catalog: [{ part_number: "ZZ-OTHER" }] });
    assertEquals((await handleSubmitWebQuoteRequest(post(valid), badPart.clients)).status, 400);

    const noName = withEmail();
    assertEquals((await handleSubmitWebQuoteRequest(post({ ...valid, name: "" }), noName.clients)).status, 400);

    const busy = stub({ emailCount: 5 });
    const busyClients = { ...busy.clients, readInbox: async () => ({ data: "inbox@example.test", error: null }) };
    assertEquals((await handleSubmitWebQuoteRequest(post(valid), busyClients)).status, 429);

    assertEquals(sent.length, 0);
  });
});

Deno.test("request still succeeds when Resend returns an error", async () => {
  await withMockedResend(async (sent) => {
    const { clients, inserted } = withEmail();
    const res = await handleSubmitWebQuoteRequest(post(valid), clients);
    assertEquals(res.status, 200);
    assertEquals(await res.json(), { ok: true });
    assertEquals(inserted.length, 1);
    assertEquals(sent.length, 1);
  }, { status: 500 });
});

Deno.test("request still succeeds when Resend cannot be reached", async () => {
  await withMockedResend(async (sent) => {
    const { clients, inserted } = withEmail();
    const res = await handleSubmitWebQuoteRequest(post(valid), clients);
    assertEquals(res.status, 200);
    assertEquals(await res.json(), { ok: true });
    assertEquals(inserted.length, 1);
    assertEquals(sent.length, 1);
  }, { throws: true });
});

Deno.test("no email when the inbox is blank or unreadable, and the request still succeeds", async () => {
  await withMockedResend(async (sent) => {
    const blank = withEmail({ inbox: "" });
    assertEquals((await handleSubmitWebQuoteRequest(post(valid), blank.clients)).status, 200);
    const broken = withEmail({ inboxError: true });
    assertEquals((await handleSubmitWebQuoteRequest(post(valid), broken.clients)).status, 200);
    assertEquals(sent.length, 0);
  });
});

Deno.test("no email when RESEND_API_KEY is missing, and the request still succeeds", async () => {
  const originalFetch = globalThis.fetch;
  const hadKey = Deno.env.get("RESEND_API_KEY");
  Deno.env.delete("RESEND_API_KEY");
  let calls = 0;
  globalThis.fetch = (() => {
    calls++;
    return Promise.resolve(new Response("{}", { status: 200 }));
  }) as typeof fetch;
  try {
    const { clients, inserted } = withEmail();
    const res = await handleSubmitWebQuoteRequest(post(valid), clients);
    assertEquals(res.status, 200);
    assertEquals(inserted.length, 1);
    assertEquals(calls, 0);
  } finally {
    globalThis.fetch = originalFetch;
    if (hadKey !== undefined) Deno.env.set("RESEND_API_KEY", hadKey);
  }
});

Deno.test("email HTML escapes customer text", () => {
  assertEquals(escapeHtml(`<a href="x">&'</a>`), "&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;");
  const mail = buildQuoteEmail({
    name: "<b>Pat</b>",
    company: "",
    email: "pat@example.test",
    phone: "",
    vessel: "",
    serial: "",
    tax: "",
    notes: "<script>alert(1)</script>",
    lines: [{ part_number: "ZZ-ARM", qty: 1, description: "<i>arm</i>" }],
    receivedAt: new Date("2026-12-27T21:00:00Z"),
  });
  assertEquals(mail.subject, "Website quote request: <b>Pat</b> (1 part)");
  assertEquals(mail.html.includes("<script>"), false);
  assertEquals(mail.html.includes("<b>Pat</b>"), false);
  assertEquals(mail.html.includes("&lt;script&gt;alert(1)&lt;/script&gt;"), true);
  assertEquals(mail.html.includes("3:00 PM (Central)"), true);
});
