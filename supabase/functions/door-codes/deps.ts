// door-codes: the database and the outside world behind small functions, so a test can check the exact RPC names, argument keys and calls.
import { connectTTLock, type Env, type Fetch } from './ttlock.ts';
import type { Deps, Nudge, Report, Tick } from './run.ts';

// deno-lint-ignore no-explicit-any
export type DbLike = { rpc: (fn: string, args?: Record<string, unknown>) => PromiseLike<{ data: any; error: { code?: string; message?: string } | null }> };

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
      const { entries: _entries, ...rest } = r;
      let { data, error } = await db.rpc('door_codes_report_v3', { p_report: r });
      if (gone(error)) ({ data, error } = await db.rpc('door_codes_report_v2', { p_report: rest }));
      if (gone(error)) ({ data, error } = await db.rpc('door_codes_report_v1', { p_report: rest }));
      if (error) { console.error('door_codes_report failed:', error.code); return null; }
      return { nudges: (data?.nudges ?? []) as Nudge[] };
    },
    connect: () => connectTTLock(env, fetchFn, nowMs),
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
    log: (m) => console.warn(m),
  };
}
