// deno test --allow-read supabase/functions/hazard-ingest/ingest.test.ts
// Run-loop tests for hazard-ingest. A fake port stands in for the database. No network is reached.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { bulletinDue, clipError, isQuietAt, isUrgent, MAX_ERROR_CHARS, type NotifyPort, type NotifyRow, type Port, pushHazard, runIngest, runNotify, safeSourceUrl, SOURCES, type UpsertRow, wouldNotify } from './ingest.ts';
import { TEMPLATES } from './templates.ts';

const fx = (n: string) => Deno.readTextFileSync(new URL(`./fixtures/${n}`, import.meta.url));
const NOW = 1792240000000; // 2026-10-17 12:26:40 UTC
const STAMP = '2026-10-17T12:26:40.000Z';

function fakePort(initial: Record<string, { bulletin: string; stale?: boolean }> = {}) {
  const log = { upserts: [] as UpsertRow[], stale: [] as [string, boolean][], recorded: [] as [string, boolean, string | null, string][], ended: [] as string[] };
  const port: Port = {
    existing: async () => new Map(Object.entries(initial)),
    upsert: async (rows) => void log.upserts.push(...rows),
    setStale: async (s, v) => void log.stale.push([s, v]),
    end: async (ids) => void log.ended.push(...ids),
    recordSource: async (s, ok, err, at) => void log.recorded.push([s, ok, err, at]),
  };
  return { port, log };
}
const bodies: Record<string, string> = { USGS: fx('usgs.json'), GDACS: fx('gdacs.xml'), PAGASA: fx('pagasa-feed.xml') };
const webPages: Record<string, string> = { 'severe-weather-bulletin': fx('bulletin-signals.html'), 'weather-advisory': fx('advisory-none.html') };
const fetchFor = (fail: string[] = [], tell: (url: string) => void = () => undefined) => async (url: string): Promise<string> => {
  tell(url);
  const s = SOURCES.find((x) => x.urls.includes(url) && x.source in bodies);
  if (s && fail.includes(s.source)) throw new Error('HTTP503');
  if (s) return bodies[s.source];
  const page = Object.keys(webPages).find((k) => url.includes(k));
  if (page) return webPages[page];
  if (url === 'https://www.pagasa.dost.gov.ph/') return fx('home-alerts.html');
  throw new Error('HTTP404'); // a CAP file the saved feed lists but the test does not serve
};

Deno.test('run: a good source upserts its rows with fetched_at, stale false, and clears stale', async () => {
  const { port, log } = fakePort();
  const res = await runIngest(port, fetchFor(), NOW, {});
  assertEquals(res.USGS, { ok: true, rows: 1 });
  assert(log.upserts.length >= 1 && log.upserts.every((r) => r.stale === false && r.fetched_at === STAMP));
  assert(log.stale.some(([s, v]) => s === 'USGS' && v === false));
  assert(log.recorded.some(([s, ok, err, at]) => s === 'USGS' && ok && err === null && at === STAMP));
});

Deno.test('run: the web page source does not run when the CAP feed worked and the caller did not ask for it', async () => {
  const seen: string[] = [];
  const { port } = fakePort();
  const res = await runIngest(port, fetchFor([], (u) => seen.push(u)), NOW, {});
  assertEquals(res['PAGASA-web'], undefined);
  assert(!seen.some((u) => u.includes('severe-weather-bulletin')));
});

Deno.test('run: CAP down and the web pages down marks the PAGASA-web rows stale under the same source name the rows carry', async () => {
  const { port, log } = fakePort({ 'bulletin-tcws-x': { bulletin: 'old', stale: false } });
  const base = fetchFor(['PAGASA']);
  const res = await runIngest(port, async (u) => (u.includes('pagasa.dost.gov.ph') ? Promise.reject(new Error('HTTP503')) : base(u)), NOW, {});
  assertEquals(res['PAGASA-web'].ok, false);
  assert(log.stale.some(([s, v]) => s === 'PAGASA-web' && v === true));
  assert(!log.upserts.some((r) => r.source === 'PAGASA-web'));
  assert(log.recorded.some(([s, ok]) => s === 'PAGASA-web' && !ok));
});

Deno.test('run: a CAP failure runs the web page fallback in the same run, and the failed source is stale with its error recorded', async () => {
  const { port, log } = fakePort();
  const res = await runIngest(port, fetchFor(['PAGASA']), NOW, {});
  assertEquals(res.PAGASA.ok, false);
  assert(log.stale.some(([s, v]) => s === 'PAGASA' && v === true));
  assert(!log.upserts.some((r) => r.source === 'PAGASA')); // old rows kept
  assert(log.recorded.some(([s, ok, err]) => s === 'PAGASA' && !ok && err === 'HTTP503'));
  assertEquals(res['PAGASA-web'].ok, true); // fallback ran
  assertEquals(res.USGS.ok, true); // the other sources carry on
});

Deno.test('run: bulletin requested while CAP works runs the web pages, but drops their wind signal rows (no second notice)', async () => {
  const lonely = fx('bulletin-signals.html').replace('Luzon: Ilocos Norte, Apayao, Kalinga', 'Mindanao: Sarangani');
  webPages['severe-weather-bulletin'] = lonely;
  try {
    const both = fakePort();
    const a = await runIngest(both.port, fetchFor(), NOW, { bulletin: true });
    assertEquals(a['PAGASA-web'].ok, true);
    assert(!both.log.upserts.some((r) => r.source === 'PAGASA-web' && r.kind === 'tcws'));
    const down = fakePort();
    await runIngest(down.port, fetchFor(['PAGASA']), NOW, {});
    assert(down.log.upserts.some((r) => r.source === 'PAGASA-web' && r.kind === 'tcws' && r.level === 'Signal No. 1')); // CAP down: the fallback row stays
  } finally { webPages['severe-weather-bulletin'] = fx('bulletin-signals.html'); }
});

Deno.test('run: an unexpected payload (block page) is a failure, not "no alerts"', async () => {
  const { port, log } = fakePort();
  const res = await runIngest(port, async (u) => (u.includes('gdacs') ? '<html>403</html>' : fetchFor()(u)), NOW, {});
  assertEquals(res.GDACS.ok, false);
  assertEquals(res.GDACS.error, 'unexpected payload');
  assert(log.stale.some(([s, v]) => s === 'GDACS' && v === true));
});

Deno.test('run: last_error is cut to 500 characters', async () => {
  const { port, log } = fakePort();
  const long = 'x'.repeat(900);
  const res = await runIngest(port, async (u) => { if (u.includes('usgs')) throw new Error(long); return fetchFor()(u); }, NOW, {});
  const rec = log.recorded.find(([s, ok]) => s === 'USGS' && !ok)!;
  assertEquals(rec[2]!.length, MAX_ERROR_CHARS);
  assertEquals(res.USGS.error!.length, 500);
  assertEquals(clipError('y'.repeat(501)).length, 500);
  assertEquals(clipError(new Error('short')), 'short');
});

Deno.test('run: dry mode fetches and parses every source and calls no port method', async () => {
  const touched: string[] = [];
  const trap = (name: string) => () => { touched.push(name); return Promise.reject(new Error('port touched: ' + name)); };
  const port: Port = { existing: trap('existing'), upsert: trap('upsert'), setStale: trap('setStale'), end: trap('end'), recordSource: trap('recordSource') };
  const res = await runIngest(port, fetchFor(['GDACS']), NOW, { dry: true, bulletin: true });
  assertEquals(touched, []);
  assertEquals(res.USGS, { ok: true, rows: 1 });
  assertEquals(res.GDACS.ok, false); // a failed source is reported, still with no write
  assertEquals(res['PAGASA-web'].ok, true);
});

Deno.test('run: a failing stale write does not throw out of the run', async () => {
  const { port } = fakePort();
  port.setStale = async () => { throw new Error('write'); };
  port.recordSource = async () => { throw new Error('write'); };
  const res = await runIngest(port, fetchFor(['USGS']), NOW, {});
  assertEquals(res.USGS.ok, false);
});

Deno.test('run: a row the GDACS feed stops listing is ended after the grace; a fresh one is kept; nothing is ended while an old row is stale', async () => {
  const old = (agoH: number, stale = false) => ({ bulletin: 'b', stale, fetched_at: new Date(NOW - agoH * 3_600_000).toISOString(), expires_at: new Date(NOW + 24 * 3_600_000).toISOString() });
  const ended = async (initial: Record<string, ReturnType<typeof old>>) => {
    const { port, log } = (() => { const f = fakePort(); f.port.existing = async (s) => new Map(s === 'GDACS' ? Object.entries(initial) : []); return f; })();
    await runIngest(port, fetchFor(), NOW, {});
    return log.ended;
  };
  assertEquals(await ended({ 'gdacs-TC-gone': old(3), 'gdacs-TC-fresh': old(1) }), ['gdacs-TC-gone']);
  assertEquals(await ended({ 'gdacs-TC-gone': old(3), 'gdacs-TC-other': old(3, true) }), []);
});

Deno.test('bulletinDue: minutes 0-9 and 30-39 only (each third run of a 10-minute cron)', () => {
  const due = (m: number) => bulletinDue(Date.UTC(2026, 9, 17, 4, m, 5));
  assertEquals([0, 9, 10, 20, 29, 30, 39, 40, 50].map(due), [true, true, false, false, false, true, true, false, false]);
});

Deno.test('templates: one wording for each notice template that tier1 names', () => {
  assertEquals(Object.keys(TEMPLATES).sort(), ['flood_red', 'quake_strong', 'storm_warning', 'tsunami_warning', 'volcano_raised']);
  for (const t of Object.values(TEMPLATES)) assert(!/family|bantay/i.test(t.title + t.body));
});

// ── lane L3b: staff notices ────────────────────────────────────────────────
const NOON = Date.UTC(2026, 9, 17, 4, 0, 0); // 12:00 Manila
const NIGHT = Date.UTC(2026, 9, 16, 19, 0, 0); // 03:00 Manila
const MORNING = Date.UTC(2026, 9, 16, 22, 30, 0); // 06:30 Manila
const alert = (o: Partial<NotifyRow> = {}): NotifyRow => ({
  id: 'usgs-q1', kind: 'quake', level: 'Magnitude 6.2', title: 't', what: 'w', where_text: 'x', when_text: 'x', do_now: 'x', source: 'USGS', source_url: 'https://example.org/q1',
  issued_at: new Date(NOON - 60_000).toISOString(), lat: 14.6, lon: 121, distance_km: 900, bulletin: 'b', expires_at: new Date(NOON + 6 * 3_600_000).toISOString(),
  stale: false, notified_ref: null, ...o,
});
function fakeNotify(rows: NotifyRow[], on: boolean | 'off' = true) {
  const sent: { ref: string; template: string; urgent: boolean }[] = [];
  const np: NotifyPort = {
    enabled: async () => on === true,
    rows: async () => rows,
    send: async ({ row, ref, template, urgent }) => { sent.push({ ref, template, urgent }); return 'sent' as const; },
    markNotified: async (id, ref) => { rows.find((r) => r.id === id)!.notified_ref = ref; },
  };
  return { np, sent, rows };
}

Deno.test('notify: the same rows twice give one notice; a higher level gives a second', async () => {
  const f = fakeNotify([alert({ id: 'tsu-1', kind: 'tsunami', level: 'orange' })]);
  assertEquals((await runNotify(f.np, NOON)).sent, 1);
  assertEquals((await runNotify(f.np, NOON)).sent, 0);
  assertEquals(f.sent.map((x) => x.ref), ['tsu-1:orange']);
  f.rows[0].level = 'red';
  f.rows[0].issued_at = new Date(NOON - 5 * 3_600_000).toISOString(); // a rise needs no fresh issue time
  assertEquals((await runNotify(f.np, NOON)).sent, 1);
  assertEquals(f.sent.map((x) => x.ref), ['tsu-1:orange', 'tsu-1:red']);
  f.rows[0].level = 'orange'; // a downgrade names nothing
  assertEquals((await runNotify(f.np, NOON)).sent, 0);
});

Deno.test('notify: an unreadable level, a small quake and a Minor flood give no notice', async () => {
  const f = fakeNotify([alert({ id: 'q-nolevel', level: null }), alert({ id: 'q-5', level: 'Magnitude 5.9' }), alert({ id: 'rain-1', kind: 'rainfall', level: 'Minor' }), alert({ id: 'v-1', kind: 'volcano', level: 'Alert Level' })]);
  assertEquals(await runNotify(f.np, NOON), { off: 0, deferred: 0, sent: 0, failed: 0, push_failed: 0 });
  assertEquals(f.sent, []);
});

Deno.test('notify: the switch must be on; off counts the notices and writes nothing', async () => {
  const f = fakeNotify([alert()], false);
  assertEquals(await runNotify(f.np, NOON), { off: 1, deferred: 0, sent: 0, failed: 0, push_failed: 0 });
  assertEquals([f.sent.length, f.rows[0].notified_ref], [0, null]);
});

Deno.test('notify: at night a non-urgent notice waits (ref unset) and goes out after 06:00; an urgent one goes at once', async () => {
  const flood = (now: number) => alert({ id: 'rain-red', kind: 'rainfall', level: 'Red', issued_at: new Date(now - 4 * 3_600_000).toISOString(), expires_at: new Date(now + 12 * 3_600_000).toISOString() });
  const f = fakeNotify([flood(NIGHT), alert({ id: 'q-night', issued_at: new Date(NIGHT - 60_000).toISOString(), expires_at: new Date(NIGHT + 6 * 3_600_000).toISOString() })]);
  assertEquals(await runNotify(f.np, NIGHT), { off: 0, deferred: 1, sent: 1, failed: 0, push_failed: 0 });
  assertEquals(f.sent.map((x) => [x.template, x.urgent]), [['quake_strong', true]]);
  assertEquals(f.rows[0].notified_ref, null);
  assertEquals((await runNotify(f.np, MORNING)).sent, 1); // 4 hours old at 03:00, 7.5 hours old now: still sent
  assertEquals(f.sent.map((x) => x.template), ['quake_strong', 'flood_red']);
});

Deno.test('notify: a stale row, an old unsent quake and a failed insert name nothing and mark nothing', async () => {
  const f = fakeNotify([alert({ id: 'q-stale', stale: true }), alert({ id: 'q-old', issued_at: new Date(NOON - 5 * 3_600_000).toISOString() })]);
  assertEquals((await runNotify(f.np, NOON)).sent, 0);
  const g = fakeNotify([alert()]);
  g.np.send = async () => 'failed';
  assertEquals(await runNotify(g.np, NOON), { off: 0, deferred: 0, sent: 0, failed: 1, push_failed: 0 });
  assertEquals(g.rows[0].notified_ref, null);
});

Deno.test('notify: urgent = tsunami, quake, wind signal 3 or more', () => {
  const tcws = (n: number) => ({ ref: `pagasa-tcws-x:s${n}`, template: 'storm_warning' });
  assertEquals([1, 2, 3, 4, 5].map((n) => isUrgent(tcws(n))), [false, false, true, true, true]);
  assertEquals([isUrgent({ ref: 'a:red', template: 'tsunami_warning' }), isUrgent({ ref: 'a:m6', template: 'quake_strong' })], [true, true]);
  assertEquals([isUrgent({ ref: 'a:red:d', template: 'flood_red' }), isUrgent({ ref: 'a:l3', template: 'volcano_raised' })], [false, false]);
});

Deno.test('notify: a dry run counts would-notify from the fetched rows and touches nothing', async () => {
  const collect: Parameters<typeof wouldNotify>[0] = [];
  const port: Port = { existing: () => Promise.reject(new Error('t')), upsert: () => Promise.reject(new Error('t')), setStale: () => Promise.reject(new Error('t')), end: () => Promise.reject(new Error('t')), recordSource: () => Promise.reject(new Error('t')) };
  await runIngest(port, fetchFor(), NOW, { dry: true, collect });
  assert(collect.length > 0);
  const w = wouldNotify(collect, NOW);
  assert(w.total >= w.urgent && w.total >= 0);
});

Deno.test('run: when the CAP feed worked, the PAGASA-web wind signal rows are ended; when it failed they stay', async () => {
  const webRow = { 'bulletin-tcws-x': { bulletin: 'b', kind: 'tcws', expires_at: new Date(NOW + 6 * 3_600_000).toISOString() }, 'bulletin-rain-y': { bulletin: 'b', kind: 'rainfall', expires_at: new Date(NOW + 6 * 3_600_000).toISOString() } };
  const run = async (fail: string[]) => {
    const { port, log } = fakePort();
    port.existing = async (s) => new Map(s === 'PAGASA-web' ? Object.entries(webRow) : []);
    await runIngest(port, fetchFor(fail), NOW, {});
    return log.ended;
  };
  assertEquals(await run([]), ['bulletin-tcws-x']);
  assertEquals(await run(['PAGASA']), []);
});

const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), { status });

Deno.test('pushHazard: a first 502 then ok is sent once; two failures give push_failed; a quiet_hours reply is quiet', async () => {
  const logs: string[] = [];
  let n = 0;
  assertEquals(await pushHazard(async () => (++n === 1 ? reply(502, { reason: 'rpc_failed' }) : reply(200, { ok: true })), (m) => logs.push(m)), 'sent');
  assertEquals(n, 2);
  let m = 0;
  const bad = await pushHazard(async () => { m++; throw new Error('timeout'); }, (x) => logs.push(x));
  assertEquals([bad, m, logs.includes('push_failed')], ['push_failed', 2, true]);
  const q: string[] = [];
  assertEquals(await pushHazard(async () => reply(200, { ok: true, skipped: 'quiet_hours' }), (x) => q.push(x)), 'quiet');
  assertEquals(q, ['hazard push skipped: quiet_hours']);
});

Deno.test('notify: push_failed still marks the ref (no second notice); quiet does not', async () => {
  const f = fakeNotify([alert()]);
  f.np.send = async () => 'push_failed';
  assertEquals((await runNotify(f.np, NOON)).push_failed, 1);
  assertEquals(f.rows[0].notified_ref, 'usgs-q1:m6');
  const g = fakeNotify([alert()]);
  g.np.send = async () => 'quiet';
  assertEquals(await runNotify(g.np, NOON), { off: 0, deferred: 1, sent: 0, failed: 0, push_failed: 0 });
  assertEquals(g.rows[0].notified_ref, null);
});

Deno.test('notify: quiet hours are judged at send time with a 5-minute margin: a non-urgent hit at 19:56 inserts nothing', async () => {
  const at = (h: number, m: number) => Date.UTC(2026, 9, 17, h - 8, m, 0);
  assertEquals([isQuietAt(at(19, 54)), isQuietAt(at(19, 55)), isQuietAt(at(5, 59)), isQuietAt(at(6, 0))], [false, true, true, false]);
  const rain = alert({ id: 'rain-red', kind: 'rainfall', level: 'Red' });
  const f = fakeNotify([rain]);
  assertEquals((await runNotify(f.np, NOON, () => at(19, 56))).deferred, 1); // ingest started at noon, took until 19:56
  assertEquals(f.sent, []);
});

Deno.test('safeSourceUrl: only http(s) links without a space or @ and within 500 characters', () => {
  assertEquals(safeSourceUrl('https://example.org/a'), 'https://example.org/a');
  assertEquals([safeSourceUrl('https://example.org/a b'), safeSourceUrl('https://u@example.org'), safeSourceUrl('ftp://example.org/a'), safeSourceUrl(null), safeSourceUrl('https://' + 'x'.repeat(493))], [null, null, null, null, null]);
  assertEquals(safeSourceUrl('https://' + 'x'.repeat(492))!.length, 500);
});
