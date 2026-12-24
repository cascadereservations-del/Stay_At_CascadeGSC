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
    report: async (r: Report) => {
      const { data, error } = await db.rpc('door_codes_report_v1', { p_report: r });
      if (error) { console.error('door_codes_report_v1 failed:', error.code); return null; }
      return { nudges: (data?.nudges ?? []) as Nudge[] };
    },
    connect: () => connectTTLock(env, fetchFn, nowMs),
    // owner/admin phones through notify-staff-inbox (kind door_code), with the cron secret like hazard-ingest. No name, code or stay in the body.
    notify: async (reason, n, key) => {
      const url = env('SUPABASE_URL');
      if (!url) return false;
      const r = await fetchFn(`${url.replace(/\/+$/, '')}/functions/v1/notify-staff-inbox`, {
        method: 'POST', signal: AbortSignal.timeout(15_000),
        headers: { 'Content-Type': 'application/json', 'x-cascade-cron-secret': env('CASCADE_CRON_SHARED_SECRET') ?? '' },
        body: JSON.stringify({ kind: 'door_code', reason, n, key }),
      });
      await r.body?.cancel().catch(() => {});
      return r.ok;
    },
    log: (m) => console.warn(m),
  };
}
