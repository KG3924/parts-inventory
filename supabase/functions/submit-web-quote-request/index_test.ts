import { assertEquals, assertStringIncludes } from "jsr:@std/assert@1";
import {
  buildQuoteEmail,
  clientIp,
  getAllowedOrigins,
  handleSubmitWebQuoteRequest,
  isSettingEnabled,
  stripTags,
  looksLikeEmail,
  validatedEmail,
  contentHash,
  MAX_BODY_BYTES,
  type SubmitClients,
} from "./index.ts";

const ORIGIN = "https://kg3924.github.io";

function post(
  body: unknown,
  opts: { origin?: string | null; headers?: Record<string, string> } = {},
): Request {
  const headers: Record<string, string> = {
    "content-type": "application/json",
    "cf-connecting-ip": "198.51.100.10",
    ...(opts.headers || {}),
  };
  if (opts.origin !== null) {
    headers["origin"] = opts.origin ?? ORIGIN;
  }
  return new Request("https://example.supabase.co/functions/v1/submit-web-quote-request", {
    method: "POST",
    headers,
    body: JSON.stringify(body),
  });
}

type StubOpts = {
  enabled?: boolean;
  catalog?: { part_number: string; web_description?: string | null }[];
  inventory?: { id: string; part_number: string }[];
  rateAllowed?: boolean;
  existingIds?: Map<string, { id: string; contentHash: string | null }>;
  duplicateOnSubmit?: boolean;
  conflictOnSubmit?: boolean;
  inbox?: string | null;
  inboxError?: boolean;
};

function stub(opts: StubOpts = {}) {
  const inserted: { clientRequestId: string | null; row: Record<string, unknown>; lines: Record<string, unknown>[] }[] = [];
  const emailLogs: { requestId: string; status: string; error: string | null }[] = [];
  const rateCalls: { emailKey: string; ipHash: string }[] = [];
  let catalogCalls = 0;
  const existing = opts.existingIds ?? new Map<string, { id: string; contentHash: string | null }>();

  const clients: SubmitClients = {
    isEnabled: () => Promise.resolve({ enabled: opts.enabled ?? true, error: null }),
    findExistingRequest: (cid) => {
      const hit = existing.get(cid);
      return Promise.resolve({ id: hit?.id ?? null, contentHash: hit?.contentHash ?? null, error: null });
    },
    listStorefrontParts: () => {
      catalogCalls++;
      return Promise.resolve({
        data: opts.catalog ?? [{ part_number: "ZZ-ARM", web_description: "ZZ arm assembly" }],
        error: null,
      });
    },
    findInventoryIds: () => Promise.resolve({
      data: opts.inventory ?? [{ id: "11111111-1111-4111-8111-111111111111", part_number: "ZZ-ARM" }],
      error: null,
    }),
    checkAndRecordRate: (emailKey, ipHash) => {
      rateCalls.push({ emailKey, ipHash });
      return Promise.resolve({ allowed: opts.rateAllowed ?? true, error: null });
    },
    submitRequest: (clientRequestId, row, lines) => {
      if (opts.conflictOnSubmit) {
        return Promise.resolve({ id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", duplicate: false, conflict: true, error: null });
      }
      if (opts.duplicateOnSubmit) {
        return Promise.resolve({ id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", duplicate: true, conflict: false, error: null });
      }
      const id = "22222222-2222-4222-8222-222222222222";
      if (clientRequestId) {
        existing.set(clientRequestId, { id, contentHash: typeof row.content_hash === "string" ? row.content_hash : null });
      }
      inserted.push({ clientRequestId, row, lines });
      return Promise.resolve({ id, duplicate: false, conflict: false, error: null });
    },
    recordEmailResult: (requestId, status, error) => {
      emailLogs.push({ requestId, status, error });
      return Promise.resolve({ error: null });
    },
    readInbox: () => {
      if (opts.inboxError) return Promise.resolve({ data: null, error: { message: "boom" } });
      return Promise.resolve({ data: opts.inbox !== undefined ? opts.inbox : "zz-inbox@example.test", error: null });
    },
  };

  return { clients, inserted, emailLogs, rateCalls, getCatalogCalls: () => catalogCalls };
}

const valid = {
  name: "ZZ Test Buyer",
  company: "ZZ Marine",
  email: "zz-buyer@example.test",
  phone: "555-0100",
  lines: [{ part_number: "ZZ-ARM", qty: 2 }],
  turnstile_token: "good-token",
};

// Answers Turnstile siteverify with success and any email send with a sent id.
const passFetch: typeof fetch = (input) => {
  const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
  if (url.includes("challenges.cloudflare.com")) {
    return Promise.resolve(new Response(JSON.stringify({ success: true }), { status: 200 }));
  }
  return Promise.resolve(new Response(JSON.stringify({ id: "email-1" }), { status: 200 }));
};

const SECRET_ON = "zz-turnstile-secret";

async function withEnv(vars: Record<string, string | null>, fn: () => Promise<void>) {
  const prev = new Map<string, string | undefined>();
  for (const [k, v] of Object.entries(vars)) {
    prev.set(k, Deno.env.get(k));
    if (v === null) Deno.env.delete(k);
    else Deno.env.set(k, v);
  }
  try {
    await fn();
  } finally {
    for (const [k, v] of prev.entries()) {
      if (v === undefined) Deno.env.delete(k);
      else Deno.env.set(k, v);
    }
  }
}

Deno.test("strips only the < and > characters and keeps the text between them", () => {
  assertEquals(stripTags("Bolt <M8 x 20>"), "Bolt M8 x 20");
  assertEquals(stripTags("<b>ZZ</b> <script>alert(1)</script> ok"), "bZZ/b scriptalert(1)/script ok");
});

Deno.test("clientIp prefers cf-connecting-ip and falls back to rightmost x-forwarded-for", () => {
  const r1 = new Request("https://example.test", {
    headers: {
      "cf-connecting-ip": "203.0.113.9",
      "x-forwarded-for": "198.51.100.1, 198.51.100.2",
    },
  });
  assertEquals(clientIp(r1), "203.0.113.9");

  const r2 = new Request("https://example.test", {
    headers: { "x-forwarded-for": "1.2.3.4, 198.51.100.77" },
  });
  assertEquals(clientIp(r2), "198.51.100.77");

  const r3 = new Request("https://example.test");
  assertEquals(clientIp(r3), "unknown");
});

Deno.test("rejects missing or disallowed Origin with 403 and no ACAO header", async () => {
  const { clients, inserted } = stub();
  const badPost = await handleSubmitWebQuoteRequest(post(valid, { origin: "https://evil.example" }), clients, passFetch);
  assertEquals(badPost.status, 403);
  assertEquals(badPost.headers.get("Access-Control-Allow-Origin"), null);

  const noOrigin = await handleSubmitWebQuoteRequest(post(valid, { origin: null }), clients, passFetch);
  assertEquals(noOrigin.status, 403);
  assertEquals(noOrigin.headers.get("Access-Control-Allow-Origin"), null);

  const badOpt = await handleSubmitWebQuoteRequest(
    new Request("https://example.test", { method: "OPTIONS", headers: { origin: "https://evil.example" } }),
    clients,
  );
  assertEquals(badOpt.status, 403);
  assertEquals(inserted.length, 0);
});

Deno.test("allows env-configured custom domain in ALLOWED_WEB_ORIGINS", async () => {
  await withEnv({ ALLOWED_WEB_ORIGINS: "https://parts.zz-example.test/", TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const allowed = getAllowedOrigins();
    assertEquals(allowed.has("https://parts.zz-example.test"), true);
    const { clients } = stub();
    const res = await handleSubmitWebQuoteRequest(post(valid, { origin: "https://parts.zz-example.test" }), clients, passFetch);
    assertEquals(res.status, 200);
    assertEquals(res.headers.get("Access-Control-Allow-Origin"), "https://parts.zz-example.test");
  });
});

Deno.test("kill switch pauses submissions with 503 and paused:true", async () => {
  assertEquals(isSettingEnabled("false"), false);
  assertEquals(isSettingEnabled("0"), false);
  assertEquals(isSettingEnabled("off"), false);
  assertEquals(isSettingEnabled("true"), true);
  assertEquals(isSettingEnabled(" TRUE "), true);
  assertEquals(isSettingEnabled(""), false);
  assertEquals(isSettingEnabled(null), false);
  assertEquals(isSettingEnabled(undefined), false);
  assertEquals(isSettingEnabled("yes"), false);

  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const { clients, inserted } = stub({ enabled: false });
    const res = await handleSubmitWebQuoteRequest(post(valid), clients, passFetch);
    assertEquals(res.status, 503);
    const body = await res.json();
    assertEquals(body.paused, true);
    assertEquals(inserted.length, 0);
  });
});

Deno.test("honeypot returns ok and does not insert or email", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: "test-key" }, async () => {
    const { clients, inserted, emailLogs } = stub();
    const res = await handleSubmitWebQuoteRequest(post({ ...valid, website: "https://spam.test" }), clients, passFetch);
    assertEquals(res.status, 200);
    assertEquals(inserted.length, 0);
    assertEquals(emailLogs.length, 0);
  });
});

Deno.test("typed-in manual parts succeed with inventory_id null even if text matches a catalog part", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const { clients, inserted, getCatalogCalls } = stub();
    const res = await handleSubmitWebQuoteRequest(post({
      ...valid,
      lines: [
        { part_number: "ZZ-UNKNOWN-BLADE", qty: 3, manual: true },
        { part_number: "ZZ-ARM", qty: 1, manual: true },
      ],
    }), clients, passFetch);
    assertEquals(res.status, 200);
    assertEquals(getCatalogCalls(), 0);
    assertEquals(inserted.length, 1);
    assertEquals(inserted[0].lines, [
      { inventory_id: null, part_number: "ZZ-UNKNOWN-BLADE", qty: 3, is_manual: true },
      { inventory_id: null, part_number: "ZZ-ARM", qty: 1, is_manual: true },
    ]);
  });
});

Deno.test("mixed catalog and manual lines link only catalog lines to inventory", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const { clients, inserted } = stub();
    const res = await handleSubmitWebQuoteRequest(post({
      ...valid,
      lines: [
        { part_number: "ZZ-ARM", qty: 2, manual: false },
        { part_number: "ZZ Custom wiper arm 600mm", qty: 1, manual: true },
      ],
    }), clients, passFetch);
    assertEquals(res.status, 200);
    assertEquals(inserted[0].lines, [
      { inventory_id: "11111111-1111-4111-8111-111111111111", part_number: "ZZ-ARM", qty: 2, is_manual: false },
      { inventory_id: null, part_number: "ZZ Custom wiper arm 600mm", qty: 1, is_manual: true },
    ]);
  });
});

Deno.test("rejects a non-manual part that is not on the catalog", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const { clients, inserted } = stub({ catalog: [{ part_number: "ZZ-OTHER" }] });
    const res = await handleSubmitWebQuoteRequest(post(valid), clients, passFetch);
    assertEquals(res.status, 400);
    assertEquals(inserted.length, 0);
  });
});

Deno.test("rate limit refuses with 429 and does not insert or email", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: "test-key" }, async () => {
    const { clients, inserted, emailLogs } = stub({ rateAllowed: false });
    const res = await handleSubmitWebQuoteRequest(post(valid), clients, passFetch);
    assertEquals(res.status, 429);
    assertEquals(inserted.length, 0);
    assertEquals(emailLogs.length, 0);
  });
});

Deno.test("duplicate client_request_id returns ok without saving, burning rate limit, or emailing again", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: "test-key" }, async () => {
    let emailsSent = 0;
    const fetcher: typeof fetch = (input) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
      if (url.includes("challenges.cloudflare.com")) {
        return Promise.resolve(new Response(JSON.stringify({ success: true }), { status: 200 }));
      }
      emailsSent++;
      return Promise.resolve(new Response(JSON.stringify({ id: "email-1" }), { status: 200 }));
    };
    const cid = "33333333-3333-4333-8333-333333333333";
    const { clients, inserted, rateCalls } = stub();

    const first = await handleSubmitWebQuoteRequest(post({ ...valid, client_request_id: cid }), clients, fetcher);
    assertEquals(first.status, 200);
    assertEquals(inserted.length, 1);
    assertEquals(rateCalls.length, 1);
    assertEquals(emailsSent, 1);

    const retry = await handleSubmitWebQuoteRequest(post({ ...valid, client_request_id: cid }), clients, fetcher);
    assertEquals(retry.status, 200);
    const retryBody = await retry.json();
    assertEquals(retryBody.duplicate, true);
    assertEquals(inserted.length, 1);
    assertEquals(rateCalls.length, 1);
    assertEquals(emailsSent, 1);
  });
});

Deno.test("invalid client_request_id is refused with 400", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const { clients, inserted } = stub();
    const res = await handleSubmitWebQuoteRequest(post({ ...valid, client_request_id: "not-a-uuid" }), clients, passFetch);
    assertEquals(res.status, 400);
    assertEquals(inserted.length, 0);
  });
});

Deno.test("turnstile enforces token when TURNSTILE_SECRET_KEY is set", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: "zz-turnstile-secret", RESEND_API_KEY: null }, async () => {
    const { clients, inserted } = stub();

    const { turnstile_token: _token, ...noToken } = valid;
    const missing = await handleSubmitWebQuoteRequest(post(noToken), clients, passFetch);
    assertEquals(missing.status, 400);
    assertEquals(inserted.length, 0);

    const failFetch: typeof fetch = () =>
      Promise.resolve(new Response(JSON.stringify({ success: false }), { status: 200 }));
    const failed = await handleSubmitWebQuoteRequest(
      post({ ...valid, turnstile_token: "bad-token" }),
      clients,
      failFetch,
    );
    assertEquals(failed.status, 400);
    assertEquals(inserted.length, 0);

    const okFetch: typeof fetch = () =>
      Promise.resolve(new Response(JSON.stringify({ success: true }), { status: 200 }));
    const ok = await handleSubmitWebQuoteRequest(
      post({ ...valid, turnstile_token: "good-token" }),
      clients,
      okFetch,
    );
    assertEquals(ok.status, 200);
    assertEquals(inserted.length, 1);
  });
});

Deno.test("records email status for sent, failed, and skipped without failing the request", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: "zz-resend-key" }, async () => {
    const okStub = stub();
    const okFetch: typeof fetch = (input) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
      if (url.includes("challenges.cloudflare.com")) {
        return Promise.resolve(new Response(JSON.stringify({ success: true }), { status: 200 }));
      }
      return Promise.resolve(new Response(JSON.stringify({ id: "email-1" }), { status: 200 }));
    };
    const r1 = await handleSubmitWebQuoteRequest(post(valid), okStub.clients, okFetch);
    assertEquals(r1.status, 200);
    assertEquals(okStub.emailLogs[0].status, "sent");
    assertEquals(okStub.emailLogs[0].error, null);

    const failStub = stub();
    const failFetch: typeof fetch = (input) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
      if (url.includes("challenges.cloudflare.com")) {
        return Promise.resolve(new Response(JSON.stringify({ success: true }), { status: 200 }));
      }
      return Promise.resolve(new Response("domain not verified", { status: 422 }));
    };
    const r2 = await handleSubmitWebQuoteRequest(post(valid), failStub.clients, failFetch);
    assertEquals(r2.status, 200);
    assertEquals(failStub.emailLogs[0].status, "failed");
    assertStringIncludes(failStub.emailLogs[0].error || "", "422");
  });

  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const skipStub = stub();
    const r3 = await handleSubmitWebQuoteRequest(post(valid), skipStub.clients, passFetch);
    assertEquals(r3.status, 200);
    assertEquals(skipStub.emailLogs[0].status, "skipped");
  });
});

Deno.test("email HTML escapes customer text and labels manual lines", () => {
  const mail = buildQuoteEmail({
    name: "ZZ <script>",
    company: "ZZ & Co",
    email: "zz@example.test",
    phone: "",
    vessel: "",
    serial: "",
    tax: "",
    notes: "Line 1\n<b>Line 2</b>",
    lines: [{ part_number: "ZZ-CUSTOM", qty: 2, is_manual: true }],
    receivedAt: new Date("2026-12-27T18:00:00Z"),
  });
  assertStringIncludes(mail.html, "ZZ &lt;script&gt;");
  assertStringIncludes(mail.text, "2 x ZZ-CUSTOM (typed in by customer)");
});

Deno.test("missing TURNSTILE_SECRET_KEY refuses new submissions with 503 paused", async () => {
  for (const secret of [null, "", "   "]) {
    await withEnv({ TURNSTILE_SECRET_KEY: secret, RESEND_API_KEY: "zz-resend-key" }, async () => {
      const { clients, inserted, rateCalls } = stub();
      const res = await handleSubmitWebQuoteRequest(post({ ...valid, turnstile_token: "good-token" }), clients, passFetch);
      assertEquals(res.status, 503);
      const body = await res.json();
      assertEquals(body.paused, true);
      assertEquals(inserted.length, 0);
      assertEquals(rateCalls.length, 0);
    });
  }
});

Deno.test("oversized body returns 413 with and without Content-Length", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const big = JSON.stringify({ ...valid, notes: "Z".repeat(MAX_BODY_BYTES) });
    if (big.length <= MAX_BODY_BYTES) throw new Error("test body is not over the cap");

    const withLength = stub();
    const declared = new Request("https://example.supabase.co/functions/v1/submit-web-quote-request", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        origin: ORIGIN,
        "cf-connecting-ip": "198.51.100.10",
        "content-length": String(big.length),
      },
      body: big,
    });
    const r1 = await handleSubmitWebQuoteRequest(declared, withLength.clients, passFetch);
    assertEquals(r1.status, 413);
    assertEquals(withLength.inserted.length, 0);

    // Streamed body: no Content-Length header reaches the handler.
    const streamed = stub();
    const bytes = new TextEncoder().encode(big);
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(bytes.slice(0, 1000));
        controller.enqueue(bytes.slice(1000));
        controller.close();
      },
    });
    const chunked = new Request("https://example.supabase.co/functions/v1/submit-web-quote-request", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        origin: ORIGIN,
        "cf-connecting-ip": "198.51.100.10",
      },
      body: stream,
    });
    if (chunked.headers.get("content-length") !== null) {
      // Runtime added Content-Length; still must be refused by the header check or the stream cap.
    }
    const r2 = await handleSubmitWebQuoteRequest(chunked, streamed.clients, passFetch);
    assertEquals(r2.status, 413);
    assertEquals(streamed.inserted.length, 0);

    // A false, small Content-Length must not let a large streamed body through.
    const lying = stub();
    const stream2 = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(bytes);
        controller.close();
      },
    });
    const falseLength = new Request("https://example.supabase.co/functions/v1/submit-web-quote-request", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        origin: ORIGIN,
        "cf-connecting-ip": "198.51.100.10",
        "content-length": "10",
      },
      body: stream2,
    });
    const r3 = await handleSubmitWebQuoteRequest(falseLength, lying.clients, passFetch);
    assertEquals(r3.status, 413);
    assertEquals(lying.inserted.length, 0);

    const small = stub();
    const ok = await handleSubmitWebQuoteRequest(post(valid), small.clients, passFetch);
    assertEquals(ok.status, 200);
    assertEquals(small.inserted.length, 1);
  });
});

Deno.test("same client_request_id with different content returns 409; exact replay returns the saved request", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const cid = "44444444-4444-4444-8444-444444444444";
    const { clients, inserted } = stub();
    const first = await handleSubmitWebQuoteRequest(post({ ...valid, client_request_id: cid }), clients, passFetch);
    assertEquals(first.status, 200);
    assertEquals(inserted.length, 1);
    assertEquals(typeof inserted[0].row.content_hash, "string");
    assertEquals((inserted[0].row.content_hash as string).length, 64);

    const replay = await handleSubmitWebQuoteRequest(
      post({ ...valid, email: "ZZ-Buyer@Example.Test", client_request_id: cid }),
      clients,
      passFetch,
    );
    assertEquals(replay.status, 200);
    assertEquals((await replay.json()).duplicate, true);

    const changedLines = await handleSubmitWebQuoteRequest(
      post({ ...valid, client_request_id: cid, lines: [{ part_number: "ZZ-ARM", qty: 3 }] }),
      clients,
      passFetch,
    );
    assertEquals(changedLines.status, 409);
    assertEquals(inserted.length, 1);

    const changedEmail = await handleSubmitWebQuoteRequest(
      post({ ...valid, email: "zz-other@example.test", client_request_id: cid }),
      clients,
      passFetch,
    );
    assertEquals(changedEmail.status, 409);
    assertEquals(inserted.length, 1);
  });
});

Deno.test("save-time conflict from web_quote_submit_request returns 409", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    const { clients, inserted } = stub({ conflictOnSubmit: true });
    const res = await handleSubmitWebQuoteRequest(
      post({ ...valid, client_request_id: "55555555-5555-4555-8555-555555555555" }),
      clients,
      passFetch,
    );
    assertEquals(res.status, 409);
    assertEquals(inserted.length, 0);
  });
});

Deno.test("content hash ignores email case and part-number case", async () => {
  const a = await contentHash("zz-buyer@example.test", [{ part_number: "ZZ-ARM", qty: 2, is_manual: false }]);
  const b = await contentHash("ZZ-BUYER@EXAMPLE.TEST", [{ part_number: "zz-arm", qty: 2, is_manual: false }]);
  const c = await contentHash("zz-buyer@example.test", [{ part_number: "ZZ-ARM", qty: 3, is_manual: false }]);
  assertEquals(a, b);
  assertEquals(a === c, false);
});

Deno.test("strict email check accepts normal addresses and rejects unsafe ones", () => {
  assertEquals(looksLikeEmail("zz-buyer@example.test"), true);
  assertEquals(looksLikeEmail("  zz.buyer+parts@example.co.uk  "), true);
  assertEquals(validatedEmail("  zz-buyer@example.test "), "zz-buyer@example.test");
  // A newline only at the end is removed by trimming, so the address itself is checked.
  assertEquals(looksLikeEmail("zz-buyer@example.test\n"), true);

  const rejected = [
    "a,b@example.com",
    "x@y.com>",
    "<x@y.com>",
    "zz-buyer@example.test\nBcc: zz@example.test",
    "zz\nbuyer@example.test",
    '"zz-buyer"@example.test',
    "zz buyer@example.test",
    "zz-buyer@example.test;zz@example.test",
    "zz-buyer@example",
    "zz-buyer@.com",
    "a".repeat(250) + "@example.test",
  ];
  for (const value of rejected) {
    assertEquals(looksLikeEmail(value), false, value);
    assertEquals(validatedEmail(value), null, value);
  }
});

Deno.test("invalid emails are refused with 400 and nothing is saved", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: null }, async () => {
    for (const email of ["a,b@example.com", "x@y.com>", "zz-buyer@example.test\nBcc: zz@example.test", '"zz-buyer"@example.test']) {
      const { clients, inserted } = stub();
      const res = await handleSubmitWebQuoteRequest(post({ ...valid, email }), clients, passFetch);
      assertEquals(res.status, 400, email);
      const body = await res.json();
      assertEquals(body.error, "Type a valid email address.");
      assertEquals(inserted.length, 0);
    }
  });
});

Deno.test("Reply-To uses only the validated, trimmed email", async () => {
  await withEnv({ TURNSTILE_SECRET_KEY: SECRET_ON, RESEND_API_KEY: "zz-resend-key" }, async () => {
    const sent: Record<string, unknown>[] = [];
    const fetcher: typeof fetch = (input, init) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
      if (url.includes("challenges.cloudflare.com")) {
        return Promise.resolve(new Response(JSON.stringify({ success: true }), { status: 200 }));
      }
      sent.push(JSON.parse(String(init?.body ?? "{}")));
      return Promise.resolve(new Response(JSON.stringify({ id: "email-1" }), { status: 200 }));
    };
    const { clients, inserted } = stub();
    const res = await handleSubmitWebQuoteRequest(post({ ...valid, email: "  zz-buyer@example.test  " }), clients, fetcher);
    assertEquals(res.status, 200);
    assertEquals(inserted[0].row.email, "zz-buyer@example.test");
    assertEquals(sent.length, 1);
    assertEquals(sent[0].reply_to, "zz-buyer@example.test");
  });
});
