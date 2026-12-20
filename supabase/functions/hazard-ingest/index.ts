// hazard-ingest: reads official hazard feeds (PAGASA CAP, USGS, GDACS, PAGASA web pages) and keeps public.hazard_alerts and public.hazard_sources current.
// Plan: PLAN-weather-cohesion-2026-12-20 section 4.2 (lane L3). The parsers are copies from Bantay (see the header of each file).
// Auth: the cron job sends the x-cascade-cron-secret header. The secret is CASCADE_CRON_SHARED_SECRET (the same one rain-alert and daily-digest use).
//   The check is constant-time and fails closed when the secret is not set. Deploy with verify_jwt = false (config.toml).
// POST ?dry=1 fetches and parses every source and returns the counts. It writes nothing, not even the heartbeat.
// POST (no dry) upserts hazard_alerts, updates hazard_sources and writes the job heartbeat.
// The web page fallback runs when the CAP feed fails and on minutes 0-9 and 30-39 (each third run of a 10-minute cron).
// This function writes no staff notice. Lane L3b does that.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { cronAuthFailure } from '../_shared/cron-auth.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { withObservability } from '../_shared/observability.ts';
import { bulletinDue, type Port, runIngest } from './ingest.ts';

const JSON_H = { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' };
const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: JSON_H });

const fetchText = async (url: string): Promise<string> => {
  const res = await fetch(url, { signal: AbortSignal.timeout(20_000), headers: { 'User-Agent': 'CascadeHideaway-hazard-ingest/1.0' } });
  if (!res.ok) throw new Error(`HTTP${res.status}`);
  return res.text();
};

// deno-lint-ignore no-explicit-any
function dbPort(db: any): Port {
  const fail = (e: { message?: string } | null) => { if (e) throw new Error('db_write'); };
  return {
    async existing(source) {
      const { data, error } = await db.from('hazard_alerts').select('id,bulletin,level,fetched_at,expires_at,stale').eq('source', source);
      if (error) throw new Error('db_read');
      // deno-lint-ignore no-explicit-any
      return new Map((data ?? []).map((r: any) => [r.id, r]));
    },
    async upsert(rows) {
      if (rows.length) fail((await db.from('hazard_alerts').upsert(rows, { onConflict: 'id' })).error);
    },
    async setStale(source, stale) { fail((await db.from('hazard_alerts').update({ stale }).eq('source', source)).error); },
    async end(ids, endedAt) {
      if (ids.length) fail((await db.from('hazard_alerts').update({ expires_at: endedAt }).in('id', ids)).error);
    },
    async recordSource(source, ok, error, atIso) {
      const row = ok ? { source, last_ok_at: atIso, checked_at: atIso } : { source, last_error_at: atIso, last_error: error, checked_at: atIso };
      fail((await db.from('hazard_sources').upsert(row, { onConflict: 'source' })).error);
    },
  };
}

Deno.serve(withObservability({ functionName: 'hazard-ingest', route: 'ops' }, async (req: Request) => {
  if (req.method !== 'POST') return reply(405, { ok: false, error: 'method_not_allowed' });
  const denied = cronAuthFailure(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'));
  if (denied) return denied;

  const dry = new URL(req.url).searchParams.get('dry') === '1';
  const now = Date.now();
  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const hb = heartbeat(db, 'hazard-ingest-10m');
  if (!dry) await hb('started');
  const sources = await runIngest(dbPort(db), fetchText, now, { dry, bulletin: bulletinDue(now) });
  const ok = Object.values(sources).some((r) => r.ok); // every source failed: 502, so the cron health shows it
  if (!dry) await hb(ok ? 'succeeded' : 'failed', ok ? null : 'all_sources_failed');
  return reply(ok ? 200 : 502, { ok, dry, sources });
}));
