// hazard-ingest core: fetch each source, parse, upsert. A failed source keeps its old rows and marks them stale. Nothing is deleted.
// Copied from Bantay: supabase/functions/alerts-ingest/ingest.ts, Bantay commit 533b0f704ecddd4548119633182db505beedfc51.
// Changes from Bantay: no family, FCM or push code. tier1() is kept as a pure function. It names the staff notices. runNotify() (lane L3b) turns them into ops_notices rows through a NotifyPort.
// No PHIVOLCS, EONET or air quality source. The web page source (bulletin.ts) is the fallback when the CAP feed fails, and runs when the caller asks for it.
// A dry run fetches and parses. It calls no port method.
import { type AlertRow, gdacsCurrentIds, parseGdacs, parseUsgs } from './parse.ts';
import { capUrls, FEED_URL, parseFeed, parsePagasa, signalOf } from './pagasa.ts';
import type { TemplateId } from './templates.ts';
import { ADVISORY_URL, BULLETIN_URL, bulletinRows, HOME_URL, type Parsed, parseAdvisory, parseBulletins, parseHome } from './bulletin.ts';

/** Run time per source name. A fallback source runs only on request or when the PAGASA CAP feed failed in the same run. */
export interface SourceDef {
  source: string;
  urls: string[];
  json: boolean;
  fallback?: boolean;
  /** A second round of urls from the first payloads (PAGASA: the index lists the CAP files). Their texts are appended to the payloads. */
  more?: (texts: string[], now: number) => string[];
  parse: (p: unknown[], now: number) => AlertRow[] | null;
  /** Ids the raw feed still lists. A row it does not list is ended after DROP_GRACE_MS. Only for a feed that lists every live row. */
  endsDropped?: (payloads: unknown[]) => Set<string>;
}

const page = (p: Parsed | null, kind: 'bulletin' | 'advisory' | 'home', now: number): AlertRow[] | null =>
  p === null || p.errors > 0 ? null : bulletinRows(kind, p, now);

export const SOURCES: SourceDef[] = [
  { source: 'PAGASA', urls: [FEED_URL], json: false, more: ([index], now) => capUrls(parseFeed(index) ?? [], now), parse: parsePagasa },
  { source: 'USGS', urls: ['https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/all_day.geojson'], json: true, parse: ([p], now) => parseUsgs(p, now) },
  { source: 'GDACS', urls: ['https://www.gdacs.org/xml/rss.xml'], json: false, endsDropped: ([p]) => gdacsCurrentIds(p), parse: ([p], now) => parseGdacs(p, now) },
  {
    source: 'PAGASA-web', fallback: true, json: false, urls: [BULLETIN_URL, ADVISORY_URL, HOME_URL],
    parse: ([b, a, h], now) => {
      const rows = [page(parseBulletins(b), 'bulletin', now), page(parseAdvisory(a), 'advisory', now), page(parseHome(h), 'home', now)];
      return rows.some((r) => r === null) ? null : rows.flatMap((r) => r!);
    },
  },
];

/** A dropped row is ended only when its own fetched_at is older than this. One or two missed reads must not end a real warning. */
export const DROP_GRACE_MS = 2 * 3_600_000;
/** A new-tier notice (tsunami, quake, flood, volcano) is named only while its row is this young. A first run or an outage must not announce yesterday's quake. */
export const NEW_TIER_MAX_AGE_MS = 2 * 3_600_000;
/** First-round fetches retry only while the run is younger than this. CAP files always retry. */
export const RETRY_FIRST_ROUND_MS = 30_000;
/** The hazard_sources.last_error column allows 500 characters. */
export const MAX_ERROR_CHARS = 500;
export const clipError = (e: unknown): string => String((e as { message?: unknown } | null)?.message ?? e).slice(0, MAX_ERROR_CHARS);

/** Bulletin pages run on every third run of a 10-minute cron: minutes 0 to 9 and 30 to 39 (so :00 and :30). No stored counter is needed. */
export const bulletinDue = (nowMs: number): boolean => Math.floor(new Date(nowMs).getUTCMinutes() / 10) % 3 === 0;

/** Order of the levels that can be raised: a tsunami colour or a PHIVOLCS alert level. -1 = unknown or not ranked. */
const levelRank = (kind: string, level: string | null | undefined): number => {
  if (kind === 'tsunami') return ['green', 'orange', 'red'].indexOf((level ?? '').toLowerCase());
  if (kind === 'volcano') { const n = Number(/Alert Level (\d)\b/.exec(level ?? '')?.[1]); return Number.isFinite(n) ? n : -1; }
  return -1;
};

export type Existing = Map<string, { bulletin: string; kind?: string; level?: string | null; fetched_at?: string | null; expires_at?: string | null; stale?: boolean }>;
export type UpsertRow = AlertRow & { fetched_at: string; stale: false };
export interface Port {
  existing(source: string): Promise<Existing>;
  upsert(rows: UpsertRow[]): Promise<void>;
  setStale(source: string, stale: boolean): Promise<void>;
  /** Set expires_at = endedAt on these ids. Never a delete. */
  end(ids: string[], endedAt: string): Promise<void>;
  /** Write the health row for one source. `error` is already cut to 500 characters. */
  recordSource(source: string, ok: boolean, error: string | null, atIso: string): Promise<void>;
}
export type Result = Record<string, { ok: boolean; rows: number; error?: string }>;

/** Where a quake counts for tier 1: the Philippines and its seas (a box, not a border). */
const PH_BOX = { minLat: 4, maxLat: 21.5, minLon: 116, maxLon: 127 };

/** Live tier-1 rows: a wind signal, a tsunami warning, a quake of M6 or more inside the Philippine box, a red rainfall level, a volcano at alert level 3 or higher.
 *  A new level is a new ref, so a level rise names a new notice and a rerun does not. A row with no readable level never names a notice (unknown is not urgent).
 *  The four new cases need a row issued within NEW_TIER_MAX_AGE_MS, except a tsunami or volcano row whose level rose since the stored row (`prior`).
 *  A drop names nothing. This function only names notices. It writes nothing. */
export function tier1(rows: AlertRow[], now: number, prior: Map<string, { level?: string | null }> = new Map()): { ref: string; template: string }[] {
  return tier1Hits(rows, now, prior).map(({ ref, template }) => ({ ref, template }));
}

/** tier1 with the row id, and an age limit the caller may widen (runNotify keeps a night-time notice for the morning). */
export function tier1Hits(rows: AlertRow[], now: number, prior: Map<string, { level?: string | null }> = new Map(), maxAgeMs: number = NEW_TIER_MAX_AGE_MS): { id: string; ref: string; template: string }[] {
  return rows.flatMap((r) => tier1Row(r).map((h) => ({ id: r.id, ...h })));
  function tier1Row(r: AlertRow): { ref: string; template: string }[] {
    if (r.expires_at === null || !(Date.parse(r.expires_at) > now)) return []; // an unreadable time is not live
    if (r.kind === 'tcws') {
      const n = signalOf(r.level);
      return n !== null ? [{ ref: `${r.id}:s${n}`, template: 'storm_warning' }] : [];
    }
    const before = prior.get(r.id);
    const was = before ? levelRank(r.kind, before.level) : -1;
    const is = levelRank(r.kind, r.level);
    if (before && was > is) return []; // a downgrade: the higher ref was named earlier
    const rose = !!before && is > was;
    if (!rose && !(now - Date.parse(r.issued_at) <= maxAgeMs)) return []; // too old, or an unreadable time
    if (r.kind === 'tsunami') return /^green$/i.test(r.level ?? '') ? [] : [{ ref: `${r.id}:${(r.level ?? 'any').toLowerCase()}`, template: 'tsunami_warning' }];
    if (r.kind === 'quake') {
      const mag = Number(/Magnitude (\d+(?:\.\d+)?)/.exec(r.level ?? '')?.[1]);
      const inBox = r.lat !== null && r.lon !== null && r.lat >= PH_BOX.minLat && r.lat <= PH_BOX.maxLat && r.lon >= PH_BOX.minLon && r.lon <= PH_BOX.maxLon;
      return Number.isFinite(mag) && mag >= 6 && inBox ? [{ ref: `${r.id}:m${Math.floor(mag)}`, template: 'quake_strong' }] : [];
    }
    if (r.kind === 'rainfall') {
      // The CAP severity words Red, Severe and Extreme are the top level. Minor and Moderate are not.
      const lv = /^(red|severe|extreme)$/i.exec(r.level ?? '')?.[1];
      // The row id is fixed per zone. The advisory day (Manila) keeps a later advisory from being dropped as a repeat.
      return lv ? [{ ref: `${r.id}:${lv.toLowerCase()}:${new Date(Date.parse(r.issued_at) + 8 * 3_600_000).toISOString().slice(0, 10)}`, template: 'flood_red' }] : [];
    }
    if (r.kind === 'volcano') {
      const n = Number(/Alert Level (\d)\b/.exec(r.level ?? '')?.[1]); // GDACS colours are not PHIVOLCS levels: no level, no notice
      return Number.isFinite(n) && n >= 3 ? [{ ref: `${r.id}:l${n}`, template: 'volcano_raised' }] : [];
    }
    return [];
  }
}

export type FailKind = 'timeout' | 'http' | 'payload' | 'other';
export function failKind(e: unknown): FailKind {
  const { name, message: msg } = (typeof e === 'object' && e !== null ? e : {}) as { name?: string; message?: string };
  if (name === 'TimeoutError' || name === 'AbortError') return 'timeout';
  if (/^HTTP\d{3}$/.test(msg ?? '')) return 'http';
  if (name === 'SyntaxError' || msg === 'unexpected payload') return 'payload';
  return 'other';
}

export interface RunOptions {
  /** true = fetch and parse only. No port method is called. */
  dry?: boolean;
  /** true = run the web page fallback source even when the CAP feed worked. */
  bulletin?: boolean;
  /** Receives the parsed rows of every source that worked (the dry run counts would-notify from them). */
  collect?: AlertRow[];
}

export async function runIngest(port: Port, fetchText: (url: string) => Promise<string>, now: number, opts: RunOptions = {}, clock: () => number = Date.now): Promise<Result> {
  const result: Result = {};
  const started = clock();
  const retry = async (u: string) => fetchText(u).catch(() => fetchText(u)); // a missed CAP file could read as "signal lifted": one retry, then fail the source
  const stamp = new Date(now).toISOString();
  for (const s of SOURCES) {
    // The web page fallback runs when asked, or when the CAP feed failed in this run.
    if (s.fallback && !opts.bulletin && result['PAGASA']?.ok !== false) continue;
    try {
      let texts = await Promise.all(s.urls.map((u) => (clock() - started < RETRY_FIRST_ROUND_MS ? retry(u) : fetchText(u))));
      if (s.more) texts = [...texts, ...(await Promise.all(s.more(texts, now).map(retry)))];
      const payloads = texts.map((t) => (s.json ? JSON.parse(t) : t));
      const parsed = s.parse(payloads, now);
      if (parsed === null) throw new Error('unexpected payload');
      // The web page wind signal is a fallback. When the CAP feed worked, its row would repeat the CAP row and name a second notice.
      const kept = s.fallback && result['PAGASA']?.ok ? parsed.filter((r) => r.kind !== 'tcws') : parsed;
      const rows = [...new Map(kept.map((r) => [r.id, r])).values()]; // one row per id (last wins): a duplicate id would make Postgres reject the batch
      opts.collect?.push(...rows);
      if (!opts.dry) {
        const old = await port.existing(s.source);
        await port.upsert(rows.map((r) => ({ ...r, fetched_at: stamp, stale: false as const })));
        const listed = s.endsDropped?.(payloads);
        // Ends nothing when the raw feed is empty (a hiccup), or when an old row of this source is still stale (the last read failed).
        if (listed && listed.size > 0 && ![...old.values()].some((o) => o.stale)) {
          const gone = [...old].filter(([id, o]) => !listed.has(id) && Date.parse(o.expires_at ?? '') > now && now - Date.parse(o.fetched_at ?? '') > DROP_GRACE_MS).map(([id]) => id);
          await port.end(gone, stamp).catch(() => undefined); // a failed end is retried next run
        }
        await port.setStale(s.source, false);
        await port.recordSource(s.source, true, null, stamp);
      }
      result[s.source] = { ok: true, rows: rows.length };
    } catch (e) {
      const error = clipError(e);
      // Keep what we had, and say it is old. A failing write here is swallowed: the next run tries again.
      if (!opts.dry) {
        await port.setStale(s.source, true).catch(() => undefined);
        await port.recordSource(s.source, false, error, stamp).catch(() => undefined);
      }
      result[s.source] = { ok: false, rows: 0, error };
    }
  }
  // CAP worked: the web page wind signal is a repeat. End any it still holds, so the hazard list shows the signal once. A failed end is retried next run.
  if (!opts.dry && result['PAGASA']?.ok) {
    try {
      const web = await port.existing('PAGASA-web');
      const dup = [...web].filter(([, o]) => o.kind === 'tcws' && Date.parse(o.expires_at ?? '') > now).map(([id]) => id);
      if (dup.length) await port.end(dup, stamp);
    } catch { /* retried next run */ }
  }
  return result;
}

// -- Staff notices (lane L3b) ------------------------------------------------
/** A night-time notice waits for the morning. A non-urgent row issued up to this long ago may still be named (the quiet window is at most 10 hours). */
export const DEFER_MAX_AGE_MS = 12 * 3_600_000;
export const NOTIFY_SWITCH_KEY = 'hazard_staff_push';
export const QUIET_FROM_HOUR = 6;
export const QUIET_TO_HOUR = 20;

export interface NotifyRow extends AlertRow { stale: boolean; notified_ref: string | null }
export interface NotifyPort {
  /** app_settings 'hazard_staff_push' is exactly 'on'. Anything else, or a failed read, is off. */
  enabled(): Promise<boolean>;
  /** Rows with expires_at in the future. */
  rows(): Promise<NotifyRow[]>;
  /** Insert one ops_notices row, then ask notify-staff-inbox to push it.
   *  'sent' and 'push_failed' (the notice exists, the push call failed twice) mark the ref. 'quiet' (notify-staff-inbox said quiet_hours) and 'failed' (no notice row) do not. */
  send(n: { row: NotifyRow; ref: string; template: TemplateId; urgent: boolean }): Promise<'sent' | 'push_failed' | 'quiet' | 'failed'>;
  markNotified(id: string, ref: string): Promise<void>;
}
export interface NotifyCount { off: number; deferred: number; sent: number; failed: number; push_failed: number }

/** A non-urgent notice at 19:55 Manila or later waits for 06:00: the run may take a minute, and the push check at 20:00 would refuse it after the notice row is written. */
export const isQuietAt = (ms: number): boolean => {
  const d = new Date(ms + 8 * 3_600_000), min = d.getUTCHours() * 60 + d.getUTCMinutes();
  return min < QUIET_FROM_HOUR * 60 || min >= QUIET_TO_HOUR * 60 - 5;
};

/** A source_url the ops_notices CHECK accepts (^https?://[^\s@]+$, 8 to 500 characters); null otherwise. */
export const safeSourceUrl = (u: string | null | undefined): string | null => (u && /^https?:\/\/[^\s@]{5,492}$/.test(u) ? u : null);

/** POST to notify-staff-inbox, at most twice (its claim hazard:<notice_id> makes a repeat safe). */
export async function pushHazard(post: () => Promise<Response>, log: (m: string) => void): Promise<'sent' | 'push_failed' | 'quiet'> {
  for (let i = 0; i < 2; i++) {
    try {
      const r = await post();
      const j = await r.json().catch(() => null) as { skipped?: string; reason?: string } | null;
      if (r.ok) {
        if (j?.skipped) log(`hazard push skipped: ${j.skipped}`);
        return j?.skipped === 'quiet_hours' ? 'quiet' : 'sent';
      }
      log(`hazard push status ${r.status}${j?.reason ? ` ${j.reason}` : ''}`);
    } catch (e) { log(`hazard push threw ${String((e as Error)?.message ?? e).slice(0, 80)}`); }
  }
  log('push_failed');
  return 'push_failed';
}

/** Urgent = may push at any hour: a tsunami warning, a strong quake (tier1 names only M6+), a wind signal 3 or higher. */
export function isUrgent(h: { ref: string; template: string }): boolean {
  if (h.template === 'tsunami_warning' || h.template === 'quake_strong') return true;
  return h.template === 'storm_warning' && Number(/:s(\d)$/.exec(h.ref)?.[1]) >= 3;
}

/** The level a stored ref stands for, so tier1 can see a rise (exempt from the age limit) and a downgrade (named never). Only tsunami and volcano rank. */
const priorFromRef = (r: NotifyRow): { level: string } | null => {
  if (!r.notified_ref?.startsWith(`${r.id}:`)) return null;
  const tail = r.notified_ref.slice(r.id.length + 1);
  if (r.kind === 'tsunami') return { level: tail };
  const n = /^l(\d)$/.exec(tail)?.[1];
  return r.kind === 'volcano' && n ? { level: `Alert Level ${n}` } : null;
};

export const manilaHour = (nowMs: number): number => new Date(nowMs + 8 * 3_600_000).getUTCHours();

/** Name the notices still owed, and send the ones the switch, the quiet hours and the age rules allow. Never throws. */
export async function runNotify(np: NotifyPort, now: number, clock: () => number = () => now): Promise<NotifyCount> {
  const count: NotifyCount = { off: 0, deferred: 0, sent: 0, failed: 0, push_failed: 0 };
  try {
    const rows = (await np.rows()).filter((r) => !r.stale); // a stale row is old news: never notify from it
    const byId = new Map(rows.map((r) => [r.id, r]));
    const prior = new Map<string, { level: string }>();
    for (const r of rows) { const p = priorFromRef(r); if (p) prior.set(r.id, p); }
    const hits = tier1Hits(rows, now, prior, DEFER_MAX_AGE_MS).flatMap((h) => {
      const row = byId.get(h.id)!;
      const urgent = isUrgent(h);
      if (h.ref === row.notified_ref) return [];
      // An urgent notice is never kept for later: if it is old and was never sent, it was missed. A wind signal has no age limit (it lasts until PAGASA lifts it).
      if (urgent && h.template !== 'storm_warning' && !prior.has(h.id) && now - Date.parse(row.issued_at) > NEW_TIER_MAX_AGE_MS) return [];
      return [{ ...h, row, urgent }];
    });
    if (!hits.length) return count;
    if (!(await np.enabled().catch(() => false))) { count.off = hits.length; return count; }
    for (const h of hits) {
      if (!h.urgent && isQuietAt(clock())) { count.deferred++; continue; } // judged at send time; the ref stays unset: the first run after 06:00 sends it
      try {
        const r = await np.send({ row: h.row, ref: h.ref, template: h.template as TemplateId, urgent: h.urgent });
        if (r === 'quiet') count.deferred++;
        else if (r === 'failed') count.failed++;
        else { await np.markNotified(h.id, h.ref); if (r === 'sent') count.sent++; else count.push_failed++; }
      } catch { count.failed++; }
    }
  } catch { count.failed++; }
  return count;
}

/** Dry run: how many tier-1 hits the fetched rows hold (the notified refs are not read, so a repeat counts again). */
export function wouldNotify(rows: AlertRow[], now: number): { total: number; urgent: number } {
  const hits = tier1(rows, now);
  return { total: hits.length, urgent: hits.filter(isUrgent).length };
}
