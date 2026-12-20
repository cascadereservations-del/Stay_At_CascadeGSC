// Staff notice wording for the five urgent hazard cases that tier1() in ingest.ts can name.
// Copied in idea from Bantay: supabase/functions/_shared/templates.ts, Bantay commit 533b0f704ecddd4548119633182db505beedfc51.
// Changes from Bantay: no push classes, tabs, tones or "_ph" twins. No family words. The text follows Simplified Technical English.
// hazard-ingest (lane L3b) uses the title and body as the title and description of the staff notice (ops_notices, type note, source system).
// A notice has no place name, no guest name and no value. The hazard row holds the details.
export const TEMPLATES = {
  storm_warning: { title: 'Storm warning for the unit area', body: 'PAGASA gave a wind signal. Read the hazard row.' },
  tsunami_warning: { title: 'A world alert feed reports a coastal hazard', body: 'This is not an official warning. Read the hazard row.' },
  quake_strong: { title: 'Strong ground shaking was reported', body: 'A strong quake hit the Philippines. Read the hazard row.' },
  flood_red: { title: 'A serious flood warning was issued', body: 'PAGASA gave a high flood level. Read the hazard row.' },
  volcano_raised: { title: 'A volcano alert level was raised', body: 'Read the hazard row.' },
} as const;

export type TemplateId = keyof typeof TEMPLATES;
