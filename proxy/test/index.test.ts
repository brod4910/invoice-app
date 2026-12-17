import { buildEmailsMessage, type EmailReader, type EmailsRequest } from "../src/emails";
import { buildNotesMessage, type NotesRequest, type NotesTidier } from "../src/notes";
import { describe, expect, it } from "vitest";
import { handleRequest, HttpError, type Env, type Extractor } from "../src/index";
import { buildUserMessage, SYSTEM_PROMPT } from "../src/prompt";
import { buildMatchMessage, type Matcher } from "../src/match";
import { ExtractionSchema } from "../src/schema";

const env: Env = { ANTHROPIC_API_KEY: "test", APP_TOKEN: "secret-token" };

const sample = {
  client_name: "Mary Johnson",
  client_email: "mary@example.com",
  client_phone: null,
  job_address: "12 Oak St",
  job_title: "Fence repair",
  address_candidates: ["12 Oak St, Los Angeles, CA"],
  property: null,
  items: [{ description: "Replace fence boards", quantity: 12, unit_price_cents: 1500, price_quote: "$15 each", details: "Cedar", unit: null }],
  notes: null,
  changes: [],
};

const fakeExtract: Extractor = async () => sample;

function req(body: unknown, token = "secret-token", path = "/extract"): Request {
  return new Request(`https://example.com${path}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

describe("handleRequest", () => {
  it("returns extraction for a valid request", async () => {
    const res = await handleRequest(req({ transcript: "fixed the fence" }), env, fakeExtract);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual(sample);
  });

  it("keeps hourly billing out of apartment headings while preserving actual units", async () => {
    const items = ["hour", "Hrs", "per hour", "each", "2B", "Apartment 250", null].map(unit => ({
      ...sample.items[0], quantity: 3, unit_price_cents: 8000, price_quote: "three hours at eighty dollars", unit,
    }));
    const res = await handleRequest(req({ transcript: "three hours at eighty dollars" }), env,
      async () => ({ ...sample, items }));
    const body = ExtractionSchema.parse(await res.json());
    expect(body.items.map(item => item.unit)).toEqual([null, null, null, null, "2B", "Apartment 250", null]);
    expect(body.items[0].quantity).toBe(3);
    expect(body.items[0].unit_price_cents).toBe(8000);
  });

  it("rejects a wrong token", async () => {
    const res = await handleRequest(req({ transcript: "x" }, "nope"), env, fakeExtract);
    expect(res.status).toBe(401);
  });

  it("rejects when no token is configured", async () => {
    const res = await handleRequest(req({ transcript: "x" }, ""), { ...env, APP_TOKEN: "" }, fakeExtract);
    expect(res.status).toBe(401);
  });

  it("rejects bad JSON and empty transcripts", async () => {
    expect((await handleRequest(req("{not json"), env, fakeExtract)).status).toBe(400);
    expect((await handleRequest(req({ transcript: "" }), env, fakeExtract)).status).toBe(400);
  });

  it("404s other paths", async () => {
    expect((await handleRequest(req({ transcript: "x" }, "secret-token", "/other"), env, fakeExtract)).status).toBe(404);
  });

  it("maps extractor HttpErrors to their status", async () => {
    const failing: Extractor = async () => {
      throw new HttpError(422, "nope");
    };
    expect((await handleRequest(req({ transcript: "x" }), env, failing)).status).toBe(422);
  });

  it("passes defaults for optional lists", async () => {
    let seen: unknown;
    const spy: Extractor = async (r) => {
      seen = r;
      return sample;
    };
    await handleRequest(req({ transcript: "x" }), env, spy);
    expect(seen).toEqual({ transcript: "x", existing_items: [], known_clients: [], known_properties: [] });
  });
});

describe("schema and prompt", () => {
  it("keeps correction context out of the spoken evidence", async () => {
    const response = await handleRequest(req({
      purpose: "correctItem", current_client: "Earl Hyman", current_address: "125 Oak Street, Unit 2B",
      transcript: "Make that two fifty", existing_items: ["1. Paint ($300)"],
    }), env, async request => {
      const prompt = buildUserMessage(request);
      expect(prompt).toContain('"purpose":"correctItem"');
      expect(prompt).toContain("Earl Hyman");
      expect(prompt).toContain("125 Oak Street, Unit 2B");
      expect(prompt.split("<transcript>")[1].trim()).toBe("Make that two fifty\n</transcript>");
      return sample;
    });
    expect(response.status).toBe(200);
  });

  it("carries exact evidence for charges and corrections", () => {
    const parsed = ExtractionSchema.parse({
      ...sample, changes: [{ item_number: 1, new_description: null, new_quantity: null,
        new_unit_price_cents: 25000, price_quote: "two fifty", remove: false }],
    });
    expect(parsed.items[0].price_quote).toBe("$15 each");
    expect(parsed.changes[0].price_quote).toBe("two fifty");
    expect(SYSTEM_PROMPT).toContain("Return empty items and changes");
    expect(SYSTEM_PROMPT).not.toContain("put it on the most likely item");
  });

  it("accepts a null price", () => {
    const parsed = ExtractionSchema.parse({
      ...sample,
      items: [{ description: "Haul debris", quantity: 1, unit_price_cents: null, price_quote: "", details: null, unit: null }],
    });
    expect(parsed.items[0].unit_price_cents).toBeNull();
  });

  it("accepts a property code and a unit per item", () => {
    const parsed = ExtractionSchema.parse({
      ...sample,
      property: "P2",
      items: [{ description: "Replace faucet", quantity: 1, unit_price_cents: 12000, price_quote: "$120", details: null, unit: "2B" }],
    });
    expect(parsed.property).toBe("P2");
    expect(parsed.items[0].unit).toBe("2B");
  });

  it("accepts a spoken correction to an existing item", () => {
    const parsed = ExtractionSchema.parse({
      ...sample,
      items: [],
      changes: [{ item_number: 1, new_description: "Paint living room and clean floor", new_quantity: null, new_unit_price_cents: null, price_quote: "", remove: false }],
    });
    expect(parsed.changes[0].item_number).toBe(1);
  });

  it("includes known clients and existing items only when present", () => {
    const withAll = buildUserMessage({
      transcript: "t",
      existing_items: ["Paint door"],
      known_clients: ["Mary Johnson"],
      known_properties: ["P1: 12 Oak St (Mary Johnson). Units: 1, 2B"],
    });
    expect(withAll).toContain("<known_clients>\nMary Johnson");
    expect(withAll).toContain("<known_properties>\nP1: 12 Oak St (Mary Johnson). Units: 1, 2B");
    expect(withAll).toContain("<existing_items>\nPaint door");
    const bare = buildUserMessage({ transcript: "t", existing_items: [], known_clients: [], known_properties: [] });
    expect(bare).toBe("<transcript>\nt\n</transcript>");
  });
});

describe("match-email", () => {
  const people = [
    { email: "veronica@cmc.rent", name: "Veronica Smith", sent_count: 12, snippets: ["Re: Unit 4 - Veronica, Crown Management Co."] },
    { email: "earle@cmc.rent", name: "Earle", sent_count: 3 },
  ];

  it("passes the people to the matcher and returns its answer", async () => {
    let seen: unknown;
    const fake: Matcher = async (r) => {
      seen = r;
      return { matches: [{ email: "veronica@cmc.rent", confidence: "sure" }] };
    };
    const res = await handleRequest(req({ client_name: "crown management", people }, "secret-token", "/match-email"), env, fakeExtract, fake);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ matches: [{ email: "veronica@cmc.rent", confidence: "sure" }] });
    expect((seen as { people: { snippets: string[] }[] }).people[1].snippets).toEqual([]);
  });

  it("rejects a missing client name and a wrong token", async () => {
    const fake: Matcher = async () => ({ matches: [] });
    expect((await handleRequest(req({ people }, "secret-token", "/match-email"), env, fakeExtract, fake)).status).toBe(400);
    expect((await handleRequest(req({ client_name: "x", people }, "nope", "/match-email"), env, fakeExtract, fake)).status).toBe(401);
  });

  it("lists every person with their snippets in the prompt", () => {
    const text = buildMatchMessage({ client_name: "Crown Management", job_address: "", people: people.map((p) => ({ snippets: [], ...p })) });
    expect(text).toContain("1. Veronica Smith <veronica@cmc.rent>, emailed 12 times");
    expect(text).toContain("   - Re: Unit 4 - Veronica, Crown Management Co.");
    expect(text).toContain("2. Earle <earle@cmc.rent>, emailed 3 times");
  });
});

describe("notes", () => {
  const fakeMatch: Matcher = async () => ({ matches: [] });

  it("passes the job and notes to the tidier and returns its answer", async () => {
    let seen: NotesRequest | undefined;
    const fake: NotesTidier = async (r) => {
      seen = r;
      return { notes: ['Heard "wheelchair", read as Wilshire.'] };
    };
    const body = { client: "General Real Estate Management", items: ["1. Clean kitchen: $200.00"], notes: ["No prices were mentioned.", 'Heard "wheelchair", read as Wilshire.'] };
    const res = await handleRequest(req(body, "secret-token", "/notes"), env, fakeExtract, fakeMatch, fake);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ notes: ['Heard "wheelchair", read as Wilshire.'] });
    expect(seen?.address).toBe("");
    expect(seen?.notes).toHaveLength(2);
  });

  it("rejects missing notes and a wrong token", async () => {
    const fake: NotesTidier = async () => ({ notes: [] });
    expect((await handleRequest(req({ client: "x" }, "secret-token", "/notes"), env, fakeExtract, fakeMatch, fake)).status).toBe(400);
    expect((await handleRequest(req({ notes: ["x"] }, "nope", "/notes"), env, fakeExtract, fakeMatch, fake)).status).toBe(401);
  });

  it("shows the job as it stands and numbers the notes", () => {
    const text = buildNotesMessage({ client: "", address: "320 Wilshire Blvd", property: "", items: [], notes: ["a", "b"] });
    expect(text).toContain("Client: (not set)");
    expect(text).toContain("Address: 320 Wilshire Blvd");
    expect(text).toContain("Items:\n(none)");
    expect(text).toContain("<notes>\n1. a\n2. b\n</notes>");
  });
});

describe("read-emails", () => {
  const fakeMatch: Matcher = async () => ({ matches: [] });
  const fakeNotes: NotesTidier = async () => ({ notes: [] });
  const email = { id: "m1", from: "Ryan Lee <ryan@crownmgmt.com>", subject: "Leak in 2B", body: "Hi Lorenzo, unit 2B has a leak under the sink." };

  it("passes the emails to the reader and returns its answer", async () => {
    let seen: EmailsRequest | undefined;
    const fake: EmailReader = async (r) => {
      seen = r;
      return { results: [{ id: "m1", work_request: true, client_name: "Crown Management", property: "P1", job_address: "123 Oak St", summary: "Leak under the sink, unit 2B" }] };
    };
    const body = { known_clients: ["Crown Management"], emails: [email] };
    const res = await handleRequest(req(body, "secret-token", "/read-emails"), env, fakeExtract, fakeMatch, fakeNotes, fake);
    expect(res.status).toBe(200);
    expect(((await res.json()) as { results: { work_request: boolean }[] }).results[0].work_request).toBe(true);
    expect(seen?.emails[0].attachments).toEqual([]);
    expect(seen?.own_email).toBe("");
  });

  it("rejects no emails and a wrong token", async () => {
    const fake: EmailReader = async () => ({ results: [] });
    expect((await handleRequest(req({ emails: [] }, "secret-token", "/read-emails"), env, fakeExtract, fakeMatch, fakeNotes, fake)).status).toBe(400);
    expect((await handleRequest(req({ emails: [email] }, "nope", "/read-emails"), env, fakeExtract, fakeMatch, fakeNotes, fake)).status).toBe(401);
  });

  it("lists each email with its id, sender and attachments", () => {
    const text = buildEmailsMessage({ known_clients: [], known_properties: ["P1: 123 Oak St (Crown Management)"], own_email: "me@x.com",
      emails: [{ ...email, date: "Dec 9", attachments: ["sink.jpg"] }] });
    expect(text).toContain('<email id="m1">');
    expect(text).toContain("From: Ryan Lee <ryan@crownmgmt.com>");
    expect(text).toContain("Attachments: sink.jpg");
    expect(text).toContain("His own email address: me@x.com");
    expect(text).toContain("<known_properties>\nP1: 123 Oak St");
  });
});
