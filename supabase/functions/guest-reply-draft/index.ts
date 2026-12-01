// guest-reply-draft v1 (s76): Cassy's draft replies for the admin dashboard and the staff app. verify_jwt = true; the caller must also
// be an active staff member (current_staff_active, called with the caller's own JWT so a revoked session is refused); only owner/admin get guest context. Drafting is
// telegram-cassy/draft.ts (draftGuestReply, modelDraft), reused as is, wrapped by R_draft.ts (options) and R_transcribe.ts (two-pass reader). It BUNDLES telegram-cassy/draft.ts and everything that imports,
// so a change there must redeploy this function too (check-deploy-drift.mjs). Nothing is sent to a guest. Rules and tests: logic.ts.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { draftOptions } from './R_draft.ts';
import { readChat } from './R_transcribe.ts';
import { handleGuestReplyDraft, json, type Deps, type ThreadRead } from './logic.ts';
import { buildRow, INBOX_PROPERTY_ID, loadRecentRows, type RecentRow } from '../_shared/cascade-core/inbox-recent.ts';
import { loadAirbnbOwnerRows, OWNER_AIRBNB_KEY } from '../_shared/cascade-core/inbox-airbnb-owner.ts';

/** A RecentRow as the draft reads it. */
const asRead = (r: RecentRow, guestId: string | null): ThreadRead => ({ channel: r.channel, first_name: r.first_name, turns: r.turns, open: r.open, need: r.need, reason: r.reason, guest_id: guestId, last_at: r.last_at });

function realDeps(): Deps | null {
  const url = Deno.env.get('SUPABASE_URL');
  const anon = Deno.env.get('SUPABASE_ANON_KEY');
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !anon || !service) return null;
  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  return {
    async authenticate(token) {
      const caller = createClient(url, anon, {
        global: { headers: { Authorization: `Bearer ${token}` } },
        auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      });
      const { data, error } = await caller.auth.getUser(token);
      if (error || !data.user) return { ok: false, status: 401, error: 'invalid_or_expired_session' };
      // s82: every active staff role may draft. Owner/admin get the full draft; any other role gets the context-free one (no guest data read).
      const { data: full, error: fullError } = await caller.rpc('current_staff_active', { p_roles: ['owner', 'admin'] });
      if (fullError) return { ok: false, status: 403, error: 'staff_access_denied' };
      if (full === true) return { ok: true, access: 'full' };
      const { data: staff, error: staffError } = await caller.rpc('current_staff_active', { p_roles: ['owner', 'admin', 'finance', 'inspector', 'cleaner', 'maintenance'] });
      if (staffError || staff !== true) return { ok: false, status: 403, error: 'staff_access_denied' };
      return { ok: true, access: 'limited' };
    },
    draft: (guestText, guestName, thread, access) => draftOptions(db, { guestText, guestName, thread, access }, undefined, { log: (l) => console.warn(l) }),
    async readThread({ token, key, psid, access }) {
      const caller = createClient(url, anon, { global: { headers: { Authorization: `Bearer ${token}` } }, auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } });
      if (access !== 'full') { // limited: the caller must hold the inbox action, and sees only her own five-recent read (masked)
        const { data, error } = await caller.rpc('current_staff_authorized', { p_action: 'read_guest_inbox_limited', p_property_id: INBOX_PROPERTY_ID });
        if (error || data !== true) return null;
      }
      // Booking context (full access only): the thread's own booking id -> booking_inquiries.guest_id. Never a display name.
      const guestOf = async (thePsid: string): Promise<string | null> => {
        const { data: t } = await db.from('concierge_threads').select('booking_flow').eq('psid', thePsid).maybeSingle();
        const bookingId = t?.booking_flow?.booking_id;
        if (typeof bookingId !== 'string' || !bookingId) return null;
        const { data: b } = await db.from('booking_inquiries').select('guest_id').eq('id', bookingId).maybeSingle();
        return typeof b?.guest_id === 'string' ? b.guest_id : null;
      };
      // Owner / admin only: any stored Airbnb stay, not just the five recent. A failed read throws (502 draft_failed); limited access never gets here.
      const airbnbId = access === 'full' && key ? OWNER_AIRBNB_KEY.exec(key)?.[1] : undefined;
      if (airbnbId) {
        const [row] = await loadAirbnbOwnerRows(db, new Date(), airbnbId);
        return row ? asRead(row, null) : null;
      }
      if (key) {
        const rows = await loadRecentRows(db).catch(() => null);
        const row = rows?.find((r) => r.thread_key === key);
        if (!row) return null;
        return asRead(row, access === 'full' && row.channel === 'messenger' ? await guestOf(row.ref).catch(() => null) : null);
      }
      if (access !== 'full' || !psid) return null;
      const { data: t } = await db.from('concierge_threads').select('psid, guest_name, booking_flow, history, last_host_at').eq('psid', psid).maybeSingle();
      if (!t?.psid) return null;
      const turns = (Array.isArray(t.history) ? t.history : []).slice(-8).map((h: { role?: string; text?: string; at?: string }, i: number) => ({ id: `h${i}`, from: h.role === 'guest' ? 'guest' : 'host', text: String(h.text ?? ''), at: String(h.at ?? '') }));
      const row = await buildRow({ channel: 'messenger', thread_ref: t.psid, turns, last_host_at: t.last_host_at ?? null, has_booking: !!t.booking_flow?.booking_id }, { first_name: t.guest_name }, new Date(), { mask: false });
      return row ? asRead(row, await guestOf(t.psid).catch(() => null)) : null;
    },
    async logDraft({ token, channel, need, label, waitSeconds }) {
      const caller = createClient(url, anon, { global: { headers: { Authorization: `Bearer ${token}` } }, auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } });
      await caller.rpc('log_cassy_draft_v1', { p_channel: channel, p_need: need, p_label: label, p_action: 'drafted', p_edited: false, p_wait_seconds: waitSeconds });
    },
    transcribe: readChat,
    now: () => Date.now(),
    log: (line) => console.log(line),
    logError: (line) => console.error(line),
  };
}

Deno.serve(async (req: Request) => {
  const deps = realDeps();
  if (!deps && req.method === 'POST') return json({ ok: false, error: 'guest_reply_draft_unavailable' }, 503);
  return handleGuestReplyDraft(req, deps ?? ({} as Deps));
});
