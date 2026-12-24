// The guest's own words, tidied before they are stored. Pure, so request.test.ts can read it.
import { SECURITY_DEPOSIT_PHP } from '../_shared/cascade-core/pricing.ts';

/** "+63 639175550114", "+63 +63917..." and "+63 0917..." carry the country code or the leading 0 twice. Anything else stays as typed. */
export function cleanPhone(v: string): string {
  const m = v.startsWith('+63') ? v.replace(/\D/g, '').match(/^63(?:0063|63|0)(9\d{9})$/) : null;
  return m ? '+63 ' + m[1] : v;
}

const same = (s: string) => s.toLowerCase().replace(/[‘’]/g, "'");

/** The people staying with the booker: at most 5, 80 characters each, no repeats and never the booker. */
export function cleanCompanions(v: unknown, booker: string): string[] {
  const tidy = (s: unknown) => String(s ?? '').replace(/\s+/g, ' ').trim().slice(0, 80).trim();
  const seen = new Set([same(tidy(booker))]);
  const out: string[] = [];
  for (const x of Array.isArray(v) ? v : []) {
    const name = typeof x === 'string' ? tidy(x) : '';
    if (!name || seen.has(same(name))) continue;
    seen.add(same(name));
    out.push(name);
    if (out.length === 5) break;
  }
  return out;
}

/** The site writes both lines itself; a caller that only sends the fields gets the same readable note. */
export function requestNotes(notes: string | null, companions: string[], depositIncluded: boolean): string | null {
  const add = [
    companions.length && !/\bWith: /.test(notes ?? '') ? 'With: ' + companions.join(', ') : '',
    depositIncluded && !/refundable deposit sent together/.test(notes ?? '') ? `₱${SECURITY_DEPOSIT_PHP.toLocaleString()} refundable deposit sent together` : '',
  ];
  return [add[0], notes, add[1]].filter(Boolean).join('. ') || null;
}
