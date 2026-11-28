// guest-facebook-enrich v1 (record booking phase 2, plan 2.3). Called by the confirm trigger through pg_net (and by hand for the
// back-fill) with the header x-cascade-cron-secret and the body {"booking_id": "<uuid>"}. verify_jwt = false: the secret check below
// is the gate and fails closed. It reads what a guest typed in the Messenger thread (phone, e-mail, birthday, city) plus the Facebook
// name from the Page conversation, and saves them through guest_facebook_enrich_v1, which fills EMPTY fields only.
// Owner rules (Lloyd 2026-11-29): only what the guest typed or shared; NEVER an address (no `address` key is ever sent: facts() is the only
// builder and a test pins its key list); never overwrite what staff typed; no guest text, name or PSID in a log (counts and codes only).
import { cronAuthFailure } from '../_shared/cron-auth.ts';
import { chatFacts } from '../_shared/guest-chat-parse.ts';

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** The only keys ever sent to guest_facebook_enrich_v1 (the SQL refuses any other, and `address` above all). */
export const FACT_KEYS = ['psid', 'name', 'messenger_link', 'phone', 'email', 'birthday', 'city'] as const;

export type TargetResult = { ok: true; outcome: 'found'; booking_id: string; guest_id: string; psid: string } | { ok: false; outcome: string; reason?: string };
export type ThreadRead = { history: Array<{ role?: string; text?: string }>; booking_flow: { phone?: string | null; email?: string | null } | null } | null;
export type EnrichResult = { ok: boolean; outcome: string; filled?: string[]; skipped?: Array<{ field: string; reason: string }>; reason?: string; field?: string };

export type Deps = {
  cronSecret: string | undefined;
  target(bookingId: string): Promise<TargetResult>;
  thread(psid: string): Promise<ThreadRead>;
  fbName(psid: string): Promise<{ name: string | null; status: number | null }>;
  enrich(bookingId: string, facts: Record<string, string>): Promise<{ result: EnrichResult | null; error: boolean }>;
  now(): Date;
  log(line: string): void;
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
}

/** Builds the facts object. Nothing but FACT_KEYS, nothing empty. */
export function facts(psid: string, name: string | null, thread: ThreadRead, now: Date): Record<string, string> {
  const guestTexts = (thread?.history ?? []).filter((t) => t?.role === 'guest' && typeof t.text === 'string').map((t) => t.text as string);
  const c = chatFacts(guestTexts, thread?.booking_flow ?? null, now);
  const out: Record<string, string> = { psid, messenger_link: `https://www.facebook.com/messages/t/${psid}` };
  if (name) out.name = name;
  if (c.phone) out.phone = c.phone;
  if (c.email) out.email = c.email;
  if (c.birthday) out.birthday = c.birthday;
  if (c.city) out.city = c.city;
  return out;
}

export async function handleEnrich(req: Request, deps: Deps): Promise<Response> {
  if (req.method !== 'POST') return json({ ok: false, error: 'method_not_allowed' }, 405);
  const denied = cronAuthFailure(req, deps.cronSecret);
  if (denied) return denied;
  const body = await req.json().catch(() => null) as { booking_id?: unknown } | null;
  const bookingId = typeof body?.booking_id === 'string' ? body.booking_id : '';
  if (!UUID.test(bookingId)) return json({ ok: false, error: 'invalid_booking_id' }, 400);

  const t = await deps.target(bookingId).catch(() => null);
  if (!t) return json({ ok: false, error: 'target_unavailable' }, 502);
  if (!t.ok) { deps.log(JSON.stringify({ event: 'guest_facebook_enrich', booking_id: bookingId, outcome: t.outcome, reason: t.reason ?? null })); return json({ ok: false, outcome: t.outcome, reason: t.reason ?? null }); }

  const th = await deps.thread(t.psid).catch(() => null);
  const fb = await deps.fbName(t.psid).catch(() => ({ name: null, status: null }));
  const f = facts(t.psid, fb.name, th, deps.now());
  const { result, error } = await deps.enrich(bookingId, f);
  if (error || !result) { deps.log(JSON.stringify({ event: 'guest_facebook_enrich', booking_id: bookingId, outcome: 'save_failed' })); return json({ ok: false, error: 'save_failed' }, 502); }
  deps.log(JSON.stringify({
    event: 'guest_facebook_enrich', booking_id: bookingId, outcome: result.outcome, offered: Object.keys(f).length, name: fb.name ? 'yes' : 'no',
    graph_status: fb.status, filled: result.filled?.length ?? 0, skipped: result.skipped?.length ?? 0,
  }));
  return json({ ok: result.ok, outcome: result.outcome, filled: result.filled ?? [], skipped: result.skipped ?? [], reason: result.reason ?? null, field: result.field ?? null });
}
