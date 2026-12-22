// Host e-mail for receipts and arrival details (Lloyd, 23 Dec 2026). Before this both went to Telegram only, so the host inbox held the
// booking request and nothing after it. Same relay and address as the urgent guest alerts (messenger-concierge urgentAlert).
// Never in the mail: a receipt or ID image, a link that opens one without signing in, a phone, or an ID type or number. The images stay in
// private storage (privacy.html) and the mail links to the dashboard, which asks for a sign-in.
export type HostMail = { subject: string; message: string };
export const APP = 'https://cascadereservations-del.github.io/cascade-admin-dashboard/#/bookings/direct';
const FALLBACK = 'cascadereservations@gmail.com';
const peso = (n: number) => `₱${n.toLocaleString('en-PH')}`;
const day = (iso: string) => /^\d{4}-\d{2}-\d{2}$/.test(iso) ? new Date(`${iso}T00:00:00Z`).toLocaleDateString('en-US', { timeZone: 'UTC', month: 'short', day: 'numeric' }) : iso;
const one = (s: unknown) => String(s ?? '').replace(/\s+/g, ' ').trim().slice(0, 80);

export type ReceiptFacts = { bookingId: string; guest: string | null; checkin: string; checkout: string; expected: number; read: number | null; reference: string | null; channel: string | null; verdict: string | null; reused: boolean };
export function receiptMail(f: ReceiptFacts): HostMail {
  const guest = one(f.guest) || 'A guest';
  return {
    subject: `Receipt from ${guest}, ${day(f.checkin)} to ${day(f.checkout)}`,
    message: [
      `${guest} sent a payment receipt. Please check that the money is in the account, then confirm the booking.`,
      [`Stay: ${day(f.checkin)} to ${day(f.checkout)}`, `Expected: ${peso(f.expected)}`,
        f.read === null ? 'Amount on the receipt: could not be read, please open the image' : `Amount on the receipt: ${peso(f.read)}${f.channel ? ` by ${one(f.channel)}` : ''}`,
        ...(f.reference ? [`Reference: ${one(f.reference)}`] : [])].join('\n'),
      ...(f.verdict ? [f.verdict.replace(/^⚖️\s*/, '')] : []),
      ...(f.reused ? ['Please take care: this receipt or reference was already used on another booking.'] : []),
      `See the receipt and confirm: ${APP}/${f.bookingId}`,
      `Booking DIR-${f.bookingId.slice(0, 8).toUpperCase()}`,
    ].join('\n\n'),
  };
}

export type ArrivalFacts = { ref: string; guest: string | null; checkin: string; checkout: string; people: Array<{ name: string; ok: boolean; photo: boolean }> };
export function arrivalMail(f: ArrivalFacts): HostMail | null {
  const saved = f.people.filter((p) => p.ok), missed = f.people.filter((p) => !p.ok);
  if (!saved.length) return null;
  const guest = one(f.guest) || 'A guest', ids = saved.filter((p) => p.photo).length;
  return {
    subject: `${ids ? 'IDs' : 'Guest names'} from ${guest}, ${day(f.checkin)} to ${day(f.checkout)}`,
    message: [
      `${guest} sent ${ids ? `${ids} ID photo${ids === 1 ? '' : 's'}` : 'guest names, with no ID photos yet'} before arrival.`,
      [`Stay: ${day(f.checkin)} to ${day(f.checkout)}`, ...saved.map((p) => `${one(p.name)}: ${p.photo ? 'ID photo received' : 'name only, no photo in this message'}`)].join('\n'),
      ...(missed.length ? [`Not saved: ${missed.map((p) => one(p.name)).join(', ')}. The guest was asked to send again.`] : []),
      'The photos are kept private in the Cascade app, under Companions.',
      `Booking ${f.ref}`,
    ].join('\n\n'),
  };
}

/** Sends to the first host address. Never throws: a missed e-mail must not cost the guest their receipt or ID. */
// deno-lint-ignore no-explicit-any
export async function mailHost(db: any, mail: HostMail | null, tag: string): Promise<boolean> {
  const url = Deno.env.get('EMAIL_RELAY_URL'), token = Deno.env.get('EMAIL_RELAY_TOKEN');
  if (!mail || !url || !token) return false;
  try {
    const { data } = await db.from('app_settings').select('value').eq('key', 'email_recipients').maybeSingle();
    const to = String(data?.value ?? '').split(',')[0].trim() || FALLBACK;
    const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(45_000),
      body: JSON.stringify({ action: 'guestMessage', token, guest_email: to, guest_name: 'Cascade host', subject: mail.subject, message: mail.message }) });
    // the relay answers 200 with result:"error" when it refuses
    const ok = r.ok && !/"result"\s*:\s*"error"/.test(await r.text());
    if (!ok) console.error(`[${tag}] host mail refused`, r.status);
    return ok;
  } catch (e) { console.error(`[${tag}] host mail failed`, String(e).slice(0, 120)); return false; }
}
