import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import * as z from "zod";

/** What the app sends: the job as it stands now, and the reviewer notes each recording left. */
export const NotesRequestSchema = z.object({
  client: z.string().max(200).default(""),
  address: z.string().max(300).default(""),
  property: z.string().max(400).default(""),
  /** The items on the job now, e.g. "1. Clean kitchen and floors: $200.00" or "2. Fix door: no price". */
  items: z.array(z.string().max(1000)).max(200).default([]),
  /** Notes written as each recording was read, oldest first. */
  notes: z.array(z.string().max(4000)).max(100),
});

export type NotesRequest = z.infer<typeof NotesRequestSchema>;

export const NotesSchema = z.object({
  /** The notes that still apply, one per entry; empty when none do. */
  notes: z.array(z.string()),
});

export type Notes = z.infer<typeof NotesSchema>;

export const NOTES_SYSTEM_PROMPT = `You tidy the reviewer notes on a handyman's job before the invoice is checked.
Each recording of the job was read on its own, so earlier notes can be out of date: a later recording, or a fix made in the app, may already have added the missing price, client or address, or settled which property it was.
You get the job as it stands now and every note written so far, oldest first.

Return the notes that still apply to the job as it stands now:
- Drop a note only when the job now clearly settles it (e.g. "no prices were mentioned" when every item has a price; "client left blank" when a client is set; "property left blank" when a property is set).
- A note that one recording said nothing about the work, prices, client or address ("This recording only gives an address; no work or prices were mentioned") is settled once the job has them from other recordings.
- Keep every note saying a word was misheard and how it was read (e.g. 'Heard "wheelchair", read as Wilshire'), so the reviewer can check it against the recording.
- Keep every note about work that may have been said but is not on the invoice, a doubtful price or number, or words that could not be made sense of.
- Merge notes that say the same thing into one. Keep the quoted words exactly as written.
- Do not add anything new, and never change what a note says happened.
Return an empty list if nothing still applies.`;

export function buildNotesMessage(req: NotesRequest): string {
  const items = req.items.length ? req.items.join("\n") : "(none)";
  const notes = req.notes.map((n, i) => `${i + 1}. ${n}`).join("\n");
  return [
    "<job>",
    `Client: ${req.client || "(not set)"}`,
    `Address: ${req.address || "(not set)"}`,
    `Property: ${req.property || "(not set)"}`,
    `Items:\n${items}`,
    "</job>",
    `<notes>\n${notes}\n</notes>`,
  ].join("\n");
}

export type NotesTidier = (req: NotesRequest, env: { ANTHROPIC_API_KEY: string }) => Promise<Notes>;

export const tidyNotesWithClaude: NotesTidier = async (req, env) => {
  if (req.notes.length === 0) return { notes: [] };
  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  const response = await client.beta.messages.parse({
    // Sonnet is plenty for sorting a few notes, and cheaper than Opus (used for line items).
    model: "claude-sonnet-5-5",
    max_tokens: 4000,
    betas: ["server-side-fallback-2026-07-01"],
    fallbacks: "default",
    output_config: { effort: "low", format: betaZodOutputFormat(NotesSchema) },
    system: NOTES_SYSTEM_PROMPT,
    messages: [{ role: "user", content: buildNotesMessage(req) }],
  });
  // Without a usable answer, keep every note rather than lose one.
  if (!response.parsed_output) return { notes: req.notes };
  return { notes: response.parsed_output.notes.map((n) => n.trim()).filter((n) => n.length > 0) };
};
