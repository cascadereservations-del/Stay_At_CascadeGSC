// hazard-ingest: reads official hazard feeds (PAGASA CAP, USGS, GDACS, PAGASA web pages) and keeps public.hazard_alerts and public.hazard_sources current.
// Plan: PLAN-weather-cohesion-2026-12-20 section 4.2 (lane L3). The parsers are copies from Bantay (see the header of each file).
// Auth: the cron job sends the x-cascade-cron-secret header. The secret is CASCADE_CRON_SHARED_SECRET (the same one rain-alert and daily-digest use).
//   The check is constant-time and fails closed when the secret is not set. Deploy with verify_jwt = false (config.toml).
// POST ?dry=1 fetches and parses every source and returns the counts. It writes nothing, not even the heartbeat.
// POST (no dry) upserts hazard_alerts, updates hazard_sources and writes the job heartbeat.
// The web page fallback runs when the CAP feed fails and on minutes 0-9 and 30-39 (each third run of a 10-minute cron).
// Staff notice (lane L3b, non-dry only): runNotify() in ingest.ts inserts one ops_notices row (type note, source system) per new tier-1 hazard ref, then asks
//   notify-staff-inbox (kind hazard) to push it. Switch: app_settings key hazard_staff_push must be exactly "on". Pushes 06:00-20:00 Manila only, except urgent
//   (tsunami, quake M6+, wind signal 3+). ?dry=1 reports would_notify counts only.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { cronAuthFailure } from '../_shared/cron-auth.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { withObservability } from '../_shared/observability.ts';
import { bulletinDue, type NotifyPort, type NotifyRow, NOTIFY_SWITCH_KEY, type Port, runIngest, runNotify, wouldNotify } from './ingest.ts';
import { type AlertRow } from './parse.ts';
import { TEMPLATES } from './templates.ts';

const PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';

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
      const { data, error } = await db.from('hazard_alerts').select('id,bulletin,kind,level,fetched_at,expires_at,stale').eq('source', source);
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

// deno-lint-ignore no-explicit-any
function dbNotifyPort(db: any, nowMs: number): NotifyPort {
  const manilaDay = new Date(nowMs + 8 * 3_600_000).toISOString().slice(0, 10);
  return {
    async enabled() {
      const { data, error } = await db.from('app_settings').select('value').eq('key', NOTIFY_SWITCH_KEY).maybeSingle();
      return !error && data?.value === 'on';
    },
    async rows() {
      const { data, error } = await db.from('hazard_alerts').select('*').gt('expires_at', new Date(nowMs).toISOString());
      if (error) throw new Error('db_read');
      return (data ?? []) as NotifyRow[];
    },
    async send({ row, template, urgent }) {
      const t = TEMPLATES[template];
      const url = row.source_url && /^https?:\/\/.{1,490}$/.test(row.source_url) ? row.source_url : null;
      const { data, error } = await db.from('ops_notices').insert({
        property_id: PROPERTY_ID, notice_type: 'note', source: 'system', title: t.title, description: t.body,
        effective_date: manilaDay, expires_at: row.expires_at, ...(url ? { source_url: url } : {}),
      }).select('id').single();
      if (error || !data?.id) return false;
      try {
        await fetch(`${Deno.env.get('SUPABASE_URL')}/functions/v1/notify-staff-inbox`, {
          method: 'POST', signal: AbortSignal.timeout(15_000),
          headers: { ...JSON_H, 'x-cascade-cron-secret': Deno.env.get('CASCADE_CRON_SHARED_SECRET') ?? '' },
          body: JSON.stringify({ kind: 'hazard', notice_id: data.id, urgent }),
        });
      } catch { /* the notice exists in the app; a lost push is not sent twice */ }
      return true;
    },
    async markNotified(id, ref) { fail((await db.from('hazard_alerts').update({ notified_ref: ref }).eq('id', id)).error); },
  };
}
const fail = (e: { message?: string } | null) => { if (e) throw new Error('db_write'); };

Deno.serve(withObservability({ functionName: 'hazard-ingest', route: 'ops' }, async (req: Request) => {
  if (req.method !== 'POST') return reply(405, { ok: false, error: 'method_not_allowed' });
  const denied = cronAuthFailure(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'));
  if (denied) return denied;

  const dry = new URL(req.url).searchParams.get('dry') === '1';
  const now = Date.now();
  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const hb = heartbeat(db, 'hazard-ingest-10m');
  if (!dry) await hb('started');
  const collect: AlertRow[] = [];
  const sources = await runIngest(dbPort(db), fetchText, now, { dry, bulletin: bulletinDue(now), collect });
  const ok = Object.values(sources).some((r) => r.ok); // every source failed: 502, so the cron health shows it
  // Notices run after the upsert and never fail the run (runNotify catches its own errors; counts only in the reply).
  const notify = dry ? { would_notify: wouldNotify(collect, now) } : { notify: await runNotify(dbNotifyPort(db, now), now) };
  if (!dry) await hb(ok ? 'succeeded' : 'failed', ok ? null : 'ALL_SOURCES_FAILED');
  return reply(ok ? 200 : 502, { ok, dry, sources, ...notify });
}));
