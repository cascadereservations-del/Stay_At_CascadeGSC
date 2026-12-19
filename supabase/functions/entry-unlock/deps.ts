// entry-unlock: the outside world (database, auth, push, Telegram, the lock) behind logic.ts's Deps, so a test can check every call made.
import type { PushResult } from '../_shared/C_webpush.ts';
import { type Fetch, inspectLinkPage, keyNamesFrom, pageFrameable, keySecret, pickAdapter, secretsStatus } from './adapters.ts';
import type { Deps } from './logic.ts';

type Sub = { id: string; endpoint: string; p256dh: string; auth: string };
// deno-lint-ignore no-explicit-any
type Db = { rpc: (fn: string, args?: Record<string, unknown>) => PromiseLike<{ data: any; error: any }>; from: (t: string) => any; auth: { admin: { getUserById: (id: string) => PromiseLike<{ data: { user: { email?: string } | null }; error: unknown }> } } };
type AuthClient = { auth: { signInWithPassword: (c: { email: string; password: string }) => PromiseLike<{ data: { session: unknown }; error: { status?: number } | null }>; signOut: (o: { scope: 'local' }) => PromiseLike<unknown> } };

export type Wiring = {
  db: Db | null;
  anonClient: () => AuthClient;
  requireStaff: (req: Request) => Promise<{ userId: string }>;
  env: (k: string) => string | undefined;
  /** The names of the set secrets, never their values. */
  envNames: () => string[];
  fetch: Fetch;
  push: ((s: Sub, m: { title: string; body: string; url: string; tag: string }) => Promise<PushResult>) | null;
};

export const ALERT_URL = './#unlock/settings';
export const ALERT_TAG = 'door';

export function makeDeps(w: Wiring): Deps {
  const log = (line: string) => console.warn(line);
  const db = w.db;
  return {
    authorize: async (req) => ({ userId: (await w.requireStaff(req)).userId }),
    async emailOf(userId) {
      if (!db) return null;
      const { data, error } = await db.auth.admin.getUserById(userId);
      return error || !data.user?.email ? null : data.user.email;
    },
    async checkSecret(email, secret) {
      const c = w.anonClient();
      try {
        const { data, error } = await c.auth.signInWithPassword({ email, password: secret });
        if (error) return error.status === 400 ? 'wrong' : 'error';
        if (data.session) await c.auth.signOut({ scope: 'local' }); // ends only the check's own session, never the phone's
        return 'ok';
      } catch { return 'error'; }
    },
    async rpc(fn, args) {
      if (!db) return { data: null, error: 'no_db' };
      const { data, error } = await db.rpc(fn, args);
      return { data, error };
    },
    adapter: (kind) => pickAdapter(kind, w.env, w.fetch, () => Date.now()),
    keyNames: () => keyNamesFrom(w.envNames()),
    secrets: () => secretsStatus(w.env, keyNamesFrom(w.envNames())),
    inspect: (key) => inspectLinkPage(w.env(keySecret(key)), w.fetch),
    frameable: (link) => pageFrameable(link, w.fetch),
    alert(ownerUserId, a) {
      // The reply never waits on the alert: on Supabase Edge it finishes in the background; elsewhere (tests, local) it is awaited so order stays deterministic.
      const done = sendAlert(ownerUserId, a).catch(() => log(JSON.stringify({ fn: 'entry_unlock_alert_failed' })));
      // deno-lint-ignore no-explicit-any
      const bg = (globalThis as any).EdgeRuntime;
      if (typeof bg?.waitUntil === 'function') { bg.waitUntil(done); return Promise.resolve(); }
      return done;
    },
    now: () => new Date(),
    log,
  };
  async function sendAlert(ownerUserId: string | null, a: { title: string; body: string }): Promise<void> {
      if (ownerUserId && db && w.push) {
        try {
          const { data, error } = await db.from('staff_push_subscriptions').select('id,endpoint,p256dh,auth').eq('user_id', ownerUserId);
          if (error) log(JSON.stringify({ fn: 'entry_unlock_push_read_failed' }));
          for (const s of (data ?? []) as Sub[]) {
            const r = await w.push(s, { title: a.title, body: a.body, url: ALERT_URL, tag: ALERT_TAG }).catch(() => null);
            if (r?.gone) await db.from('staff_push_subscriptions').delete().eq('id', s.id);
          }
        } catch { log(JSON.stringify({ fn: 'entry_unlock_push_failed' })); }
      }
      const tg = w.env('TELEGRAM_BOT_TOKEN'), chat = w.env('TELEGRAM_FINANCE_CHAT_ID'); // owner alerts: app push first (above), then Telegram Finance = the owner's chat (Lloyd 2026-12-18)
      if (!tg || !chat) { log(JSON.stringify({ fn: 'entry_unlock_telegram_not_set' })); return; }
      try {
        const r = await w.fetch(`https://api.telegram.org/bot${tg}/sendMessage`, {
          method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ chat_id: chat, text: `🚪 ${a.title}\n${a.body}`, disable_web_page_preview: true }), signal: AbortSignal.timeout(10_000),
        });
        if (!r.ok) log(JSON.stringify({ fn: 'entry_unlock_telegram_failed', status: r.status }));
      } catch { log(JSON.stringify({ fn: 'entry_unlock_telegram_failed' })); }
  }
}
