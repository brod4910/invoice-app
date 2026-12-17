import * as z from "zod";

/** What Claude returns for one recording. Keys match the iOS app's ExtractionResult. */
export const ExtractionSchema = z.object({
  client_name: z.string().nullable(),
  client_email: z.string().nullable(),
  client_phone: z.string().nullable(),
  job_address: z.string().nullable(),
  job_title: z.string().nullable(),
  /**
   * For a spoken address that matches no known property: real Los Angeles-area addresses it
   * may be, best first, written in full ("320 Wilshire Blvd, Santa Monica, CA"). The app looks
   * each one up on Apple Maps. Empty when the work was at a known property or no address was said.
   */
  address_candidates: z.array(z.string()),
  /** The code of the known property the work was at ("P3"), or null if none fits. */
  property: z.string().nullable(),
  items: z.array(
    z.object({
      price_quote: z.string(),
      description: z.string(),
      quantity: z.number(),
      unit_price_cents: z.number().int().nullable(),
      details: z.string().nullable(),
      /** The unit or apartment the item was for, spelled as in the property's unit list; null for the whole property. */
      unit: z.string().nullable(),
    }),
  ),
  notes: z.string().nullable(),
  changes: z.array(
    z.object({
      price_quote: z.string(),
      item_number: z.number().int(),
      new_description: z.string().nullable(),
      new_quantity: z.number().nullable(),
      new_unit_price_cents: z.number().int().nullable(),
      remove: z.boolean(),
    }),
  ),
});

export type Extraction = z.infer<typeof ExtractionSchema>;

/** What the iOS app sends. */
export const ExtractionRequestSchema = z.object({
  purpose: z.enum(["work", "client", "address", "correctItem", "email", "shared"]).optional(),
  spelling_hint: z.string().max(200).optional(),
  current_client: z.string().max(500).optional(),
  current_address: z.string().max(500).optional(),
  transcript: z.string().min(1).max(20_000),
  existing_items: z.array(z.string().max(500)).max(200).default([]),
  known_clients: z.array(z.string().max(200)).max(1000).default([]),
  /** "P3: 123 Oak St (Crown Management). Units: 1, 2, 2B" */
  known_properties: z.array(z.string().max(2000)).max(1000).default([]),
});

export type ExtractionRequest = z.infer<typeof ExtractionRequestSchema>;
