import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import * as z from "zod";

/**
 * What the app sends: recent emails from people Dad deals with (or forwarded by him to himself),
 * and his known clients and properties so each request can be tied to one.
 */
export const EmailsRequestSchema = z.object({
  known_clients: z.array(z.string().max(200)).max(1000).default([]),
  /** "P3: 123 Oak St (Crown Management). Units: 1, 2, 2B" */
  known_properties: z.array(z.string().max(2000)).max(1000).default([]),
  /** Dad's own address, so mail he forwarded to himself is read as the forwarded message. */
  own_email: z.string().max(320).default(""),
  emails: z
    .array(
      z.object({
        id: z.string().min(1).max(100),
        from: z.string().max(400),
        date: z.string().max(100).default(""),
        subject: z.string().max(500).default(""),
        body: z.string().max(8000).default(""),
        /** File names of attached photos and documents. */
        attachments: z.array(z.string().max(300)).max(30).default([]),
      }),
    )
    .min(1)
    .max(30),
});

export type EmailsRequest = z.infer<typeof EmailsRequestSchema>;

export const EmailsSchema = z.object({
  results: z.array(
    z.object({
      id: z.string(),
      /** True only for a request for, or a report of, maintenance or repair work. */
      work_request: z.boolean(),
      /** The known client's name exactly as listed, or the sender's company/name for a new client. */
      client_name: z.string().nullable(),
      /** The code of the known property ("P3"), or null. */
      property: z.string().nullable(),
      /** The address where the work is, as written (or the known property's address). */
      job_address: z.string().nullable(),
      /** A few plain words on the work, e.g. "Leak under the kitchen sink, unit 2B". */
      summary: z.string().nullable(),
    }),
  ),
});

export type Emails = z.infer<typeof EmailsSchema>;

export const EMAILS_SYSTEM_PROMPT = `You sort the recent email of a self-employed handyman who does maintenance and repair work for landlords, property managers and homeowners.
Every email comes from someone he has dealt with before, but most of it is not work: newsletters, receipts, bills, adverts, personal and family mail, scheduling chatter, payment notices, and replies about invoices he already sent.

For each email decide whether it asks him to do work, or reports a problem for him to fix, at a place: a repair, a leak, a broken item, a cleaning, painting, a move-out turnover, an inspection, a quote for such work. That is a work request. A forwarded message counts when the forwarded part is a work request (he forwards jobs to himself; read the forwarded sender as the client).
Not work requests: anything about money only (invoices, payments, statements), thanks with no new work, mail from shops or suppliers, marketing, and anything where you are unsure there is a job for him.

For each work request also give:
- client_name: if the sender or the company in the signature matches a known client (by name, company or email domain), that known client exactly as listed. Otherwise the company name from the signature, else the sender's name.
- property: when the work is at one of the known properties (by address, street, building name or owner), its code exactly as listed; otherwise null. Never guess between two properties.
- job_address: the address of the work as written in the email (street number and street, plus unit if given); the known property's address when it matched one; null if none is given.
- summary: the work in a few plain words, with the unit if given, e.g. "Leak under the kitchen sink, unit 2B". Only what the email says.
For emails that are not work requests, set work_request false and the other fields null.
Return exactly one result per email, with its id.`;

export function buildEmailsMessage(req: EmailsRequest): string {
  const parts: string[] = [];
  if (req.known_clients.length > 0) parts.push(`<known_clients>\n${req.known_clients.join("\n")}\n</known_clients>`);
  if (req.known_properties.length > 0) {
    parts.push(`<known_properties>\n${req.known_properties.join("\n")}\n</known_properties>`);
  }
  if (req.own_email) parts.push(`His own email address: ${req.own_email}`);
  for (const e of req.emails) {
    const lines = [`<email id="${e.id}">`, `From: ${e.from}`];
    if (e.date) lines.push(`Date: ${e.date}`);
    lines.push(`Subject: ${e.subject}`);
    if (e.attachments.length > 0) lines.push(`Attachments: ${e.attachments.join(", ")}`);
    lines.push("", e.body, "</email>");
    parts.push(lines.join("\n"));
  }
  return parts.join("\n\n");
}

export type EmailReader = (req: EmailsRequest, env: { ANTHROPIC_API_KEY: string }) => Promise<Emails>;

export const readEmailsWithClaude: EmailReader = async (req, env) => {
  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  const response = await client.beta.messages.parse({
    // Sonnet is plenty for sorting mail and cheaper than Opus; Opus writes the line items
    // later, only for the emails Dad chooses to use.
    model: "claude-sonnet-5-5",
    max_tokens: 8000,
    betas: ["server-side-fallback-2026-07-01"],
    fallbacks: "default",
    output_config: { effort: "low", format: betaZodOutputFormat(EmailsSchema) },
    system: EMAILS_SYSTEM_PROMPT,
    messages: [{ role: "user", content: buildEmailsMessage(req) }],
  });
  if (!response.parsed_output) throw new Error("No usable answer");
  // Only answer for emails that were sent in, once each.
  const sent = new Set(req.emails.map((e) => e.id));
  const seen = new Set<string>();
  return {
    results: response.parsed_output.results.filter((r) => sent.has(r.id) && !seen.has(r.id) && seen.add(r.id)),
  };
};
