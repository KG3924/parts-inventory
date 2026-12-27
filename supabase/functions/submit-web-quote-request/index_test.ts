import { assertEquals } from "jsr:@std/assert";
import { handleSubmitWebQuoteRequest, stripTags } from "./index.ts";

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
