// door-codes: the database and the outside world behind small functions, so a test can check the exact RPC names, argument keys and calls.
import { connectTTLock, type Env, type Fetch } from './ttlock.ts';
import type { Deps, Nudge, Report, Tick } from './run.ts';

// deno-lint-ignore no-explicit-any
export type DbLike = { rpc: (fn: string, args?: Record<string, unknown>) => PromiseLike<{ data: any; error: { code?: string; message?: string } | null }>;
  from: (t: string) => any };

export function makeDeps(db: DbLike, env: Env, fetchFn: Fetch, nowMs: () => number): Deps {
  return {
    tick: async () => {
      const { data, error } = await db.rpc('door_codes_tick_v1', {});
      if (error) { console.error('door_codes_tick_v1 failed:', error.code); return null; }
      return data as Tick;
    },
    // v2 (door_code_staff_read_20270206) adds the adopt and clash answers; while it is not applied the job falls back to v1, which takes the same report
    // (an adopted add reads as a plain add; a clash reads as a failed add with its words). A verified change (lock_writes off) is a plain change ok.
    report: async (r: Report) => {
      // v3 (door_code_safeguards_20270206) also takes the code uses (entries); without it they are left out and the rest goes to v2, then v1
      const gone = (e: { code?: string } | null) => !!e && (e.code === 'PGRST202' || e.code === '42883');
      // v4 (door_lock_codes_20270206) also takes the lock's passcode list and the history read on link; without it they are left out
      const { entries: _entries, list: _list, backfill: _backfill, ...rest } = r;
      const { list: _l3, backfill: _b3, ...v3 } = r;
      let { data, error } = await db.rpc('door_codes_report_v4', { p_report: r });
      if (gone(error)) ({ data, error } = await db.rpc('door_codes_report_v3', { p_report: v3 }));
      if (gone(error)) ({ data, error } = await db.rpc('door_codes_report_v2', { p_report: rest }));
      if (gone(error)) ({ data, error } = await db.rpc('door_codes_report_v1', { p_report: rest }));
      if (error) { console.error('door_codes_report failed:', error.code); return null; }
      return { nudges: (data?.nudges ?? []) as Nudge[] };
    },
    // door_app_r2 (20270216): Door activity. Safe to run again (unique record id). Without the release the function is missing and nothing is kept.
    records: async (r) => {
      const { error } = await db.rpc('door_lock_records_put_v1', { p_records: r });
      if (error && error.code !== 'PGRST202' && error.code !== '42883') console.warn('door_lock_records_put_v1 failed:', error.code);
    },
    // door_lock_codes_20270206: the sign-in cache (absent before that release: every run signs in, as before). The token is never logged.
    connect: () => connectTTLock(env, fetchFn, nowMs, {
      get: async () => {
        const { data, error } = await db.rpc('door_lock_token_v1', {});
        return !error && data && typeof data.token === 'string' ? data.token : null;
      },
      put: async (token, expiresAtMs) => {
        await db.rpc('door_lock_token_put_v1', { p_token: token, p_expires_at: token && expiresAtMs ? new Date(expiresAtMs).toISOString() : null });
      },
    }),
    // owner/admin phones through notify-staff-inbox (kind door_code), with the cron secret like hazard-ingest. No name, code or stay in the body.
    notify: async (reason, n, key, lockWrites) => {
      const url = env('SUPABASE_URL');
      if (!url) return false;
      const r = await fetchFn(`${url.replace(/\/+$/, '')}/functions/v1/notify-staff-inbox`, {
        method: 'POST', signal: AbortSignal.timeout(15_000),
        headers: { 'Content-Type': 'application/json', 'x-cascade-cron-secret': env('CASCADE_CRON_SHARED_SECRET') ?? '' },
        body: JSON.stringify({ kind: 'door_code', reason, n, key, lock_writes: lockWrites === true }),
      });
      await r.body?.cancel().catch(() => {});
      return r.ok;
    },
    nowMs,
    arrivalToday: async () => {
      const today = new Date(nowMs() + 8 * 3_600_000).toISOString().slice(0, 10);
      const { data, error } = await db.from('calendar_events').select('uid').eq('status', 'confirmed').eq('checkin_date', today).limit(1);
      if (error) { console.error('calendar_events read failed:', error.code); return true; }
      return (data ?? []).length > 0;
    },
    log: (m) => console.warn(m),
  };
}
