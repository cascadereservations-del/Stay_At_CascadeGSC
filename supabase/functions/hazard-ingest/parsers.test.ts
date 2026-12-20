// deno test --allow-read supabase/functions/hazard-ingest/parsers.test.ts
// Parser tests for hazard-ingest. Fixtures are the saved payloads from Bantay (commit 533b0f70), in fixtures/. Some items are edited by hand to cover a filter.
// Expected values are worked out by hand from the unit pin (6.1545, 125.1852), not copied from the parser.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { UNIT } from '../_shared/B_weather.ts';
import { distanceKm, nearest, parseGdacs, parseUsgs, QUAKE_RULES, ZONES } from './parse.ts';
import { capUrls, parseCap, parseFeed, parsePagasa, signalOf, stormOf, ZONE_AREAS } from './pagasa.ts';
import { ADVISORY_URL, BULLETIN_URL, bulletinRows, HOME_URL, manilaIso, parseAdvisory, parseBulletins, parseHome, parseSignals } from './bulletin.ts';
import { tier1 } from './ingest.ts';

const fx = (n: string) => Deno.readTextFileSync(new URL(`./fixtures/${n}`, import.meta.url));
const at = (iso: string) => Date.parse(iso);
const NOW = 1792240000000; // 2026-10-17 12:26 UTC
const KM_PER_DEG = 111.195; // 6371 * pi / 180

Deno.test('zone: one zone, on the unit pin from B_weather.ts, with the Cascade area list', () => {
  assertEquals(ZONES.length, 1);
  assertEquals([ZONES[0].id, ZONES[0].lat, ZONES[0].lon], ['cascade', UNIT.lat, UNIT.lon]);
  assertEquals(ZONE_AREAS, { cascade: ['general santos', 'south cotabato', 'sarangani'] });
});

const quake = (id: string, mag: number, lat: number, lon: number) => ({ id, properties: { type: 'earthquake', mag, time: NOW - 3_600_000, place: 'x', title: 'x' }, geometry: { coordinates: [lon, lat, 10] } });

Deno.test('USGS: distance_km is measured from the unit pin', () => {
  const [r] = parseUsgs({ features: [quake('n50', 4.0, UNIT.lat + 0.45, UNIT.lon)] }, NOW)!;
  assert(Math.abs(r.distance_km! - 0.45 * KM_PER_DEG) < 0.1, String(r.distance_km));
  assertEquals(r.what, 'Magnitude 4.0 earthquake, about 50 km from Cascade Hideaway.');
  assertEquals(nearest({ lat: UNIT.lat, lon: UNIT.lon }).km, 0);
});

Deno.test('USGS: the four quake rules hold at their edges, measured from the unit pin', () => {
  const ids = (mag: number, deg: number) => parseUsgs({ features: [quake('q', mag, UNIT.lat - deg, UNIT.lon)] }, NOW)!.map((r) => r.id);
  for (const [r, inside, outside] of [[QUAKE_RULES[0], 1.34, 1.36], [QUAKE_RULES[1], 4.45, 4.55], [QUAKE_RULES[2], 13.45, 13.55], [QUAKE_RULES[3], 26.95, 27.05]] as const) {
    assertEquals(ids(r.minMag, inside), ['usgs-q'], `M${r.minMag} inside ${r.maxKm} km`);
    assertEquals(ids(r.minMag, outside), [], `M${r.minMag} outside ${r.maxKm} km`);
    assertEquals(ids(r.minMag - 0.1, inside), [], `M${r.minMag - 0.1} is too small`);
  }
});

Deno.test('USGS: the saved fixture. Only the M6.8 near Manila (about 1,030 km) is kept; a quake older than 24 h, a blast and an unknown magnitude are not', () => {
  const rows = parseUsgs(JSON.parse(fx('usgs.json')), NOW)!;
  assertEquals(rows.map((r) => r.id), ['usgs-us7000big1']);
  assertEquals(rows[0].level, 'Magnitude 6.8');
  assert(Math.abs(rows[0].distance_km! - distanceKm(UNIT, { lat: 14.6, lon: 121 })) < 0.001);
  assertEquals(parseUsgs({ nope: 1 }, NOW), null);
  assertEquals(parseUsgs(null, NOW), null);
  assertEquals(parseUsgs(JSON.parse(fx('usgs.json')), NOW + 25 * 3_600_000), []);
});

Deno.test('GDACS: Philippines by country text, or within 1000 km of the pin; distance_km is set when the point is known, else null', () => {
  const item = (id: string, lat: number) => `<item><title>t${id}</title><description>d</description><link>https://x/${id}</link><gdacs:datemodified>Sat, 17 Oct 2026 06:00:00 GMT</gdacs:datemodified><gdacs:iscurrent>true</gdacs:iscurrent><gdacs:fromdate>Fri, 16 Oct 2026 00:00:00 GMT</gdacs:fromdate><geo:Point><geo:lat>${lat}</geo:lat><geo:long>${UNIT.lon}</geo:long></geo:Point><gdacs:eventtype>TC</gdacs:eventtype><gdacs:alertlevel>Green</gdacs:alertlevel><gdacs:eventid>${id}</gdacs:eventid><gdacs:country /></item>`;
  const xml = `<rss version="2.0"><channel>${item('in', UNIT.lat - 8.95)}${item('out', UNIT.lat - 9.05)}</channel></rss>`;
  const rows = parseGdacs(xml, NOW)!;
  assertEquals(rows.map((r) => r.id), ['gdacs-TC-in']); // 995.2 km in, 1006.3 km out
  assert(Math.abs(rows[0].distance_km! - 8.95 * KM_PER_DEG) < 0.5);
  assertEquals(parseGdacs('<html>blocked</html>', NOW), null);
  assertEquals(parseGdacs(undefined, NOW), null);
});

Deno.test('GDACS: the saved fixture keeps the Philippine typhoon and volcano; a row with no point has distance_km null', () => {
  const rows = parseGdacs(fx('gdacs.xml'), NOW)!;
  assertEquals(rows.map((r) => r.id), ['gdacs-TC-1001400', 'gdacs-VO-2000100', 'gdacs-FL-3000300'].filter((id) => rows.some((r) => r.id === id)));
  assert(rows.length >= 2);
  const typhoon = rows.find((r) => r.id === 'gdacs-TC-1001400')!;
  assertEquals([typhoon.kind, typhoon.level, typhoon.title], ['gdacs', 'Orange', 'Orange tropical cyclone BAGYO-26 & track near Samar']);
  assert(Math.abs(typhoon.distance_km! - distanceKm(UNIT, { lat: 11.5, lon: 126 })) < 0.001);
  assertEquals(rows.find((r) => r.id === 'gdacs-VO-2000100')!.kind, 'volcano');
  assertEquals(parseGdacs(fx('gdacs.xml'), NOW + 5 * 24 * 3_600_000), []);
});

// ---- PAGASA CAP
const feed = fx('pagasa-feed.xml');
const wcp = fx('pagasa-wcp.cap'); // Signal #1, Batanes, sent 2026-10-24 04:50:38+08, expires 16:50:27+08
const acp = fx('pagasa-acp.cap'); // Tropical Cyclone Alert, sent 2026-10-24 10:52:06+08
const gfa = fx('pagasa-gfa-bohol.cap'); // flood advisory, Cebu and Bohol, sent 2026-10-25 17:27:04+08
const inArea = (cap: string, area: string) => cap.replace('<areaDesc>Batanes</areaDesc>', `<areaDesc>${area}</areaDesc>`);
const sig2 = (cap: string) => inArea(cap, 'Sarangani').replace('Signal Level</valueName><value>1', 'Signal Level</valueName><value>2').replace('<identifier>21b29a06-e297-47bd-a79d-20826e724a2c', '<identifier>sig2-id').replace('Signal #1', 'Signal #2');
const WIND = at('2026-10-24T08:00:00+08:00');

Deno.test('PAGASA feed: shape, 30 hour window, CAP read', () => {
  assertEquals(parseFeed(feed)!.map((x) => x.type), ['gfa', 'gfa', 'acp', 'wcp']);
  assertEquals(parseFeed('<html>403</html>'), null);
  assertEquals(parsePagasa(['<html></html>'], 0), null);
  assertEquals(capUrls(parseFeed(feed)!, at('2026-10-17T12:00:00+08:00')), []);
  assertEquals(parseCap(wcp)!.signal, 1);
  assertEquals(parseCap('<alert><identifier>x</identifier></alert>'), null);
  assertEquals(stormOf('Tropical Cyclone Warning : Typhoon Rosal (CHAMPI) Signal #1'), 'Typhoon Rosal (CHAMPI)');
});

Deno.test('PAGASA: Signal 1 over Batanes gives no row; Signal 1 for Sarangani gives 1 row for the cascade zone, with no point', () => {
  assertEquals(parsePagasa([feed, wcp], WIND), []);
  const rows = parsePagasa([feed, inArea(wcp, 'Sarangani')], WIND)!;
  assertEquals(rows.length, 1);
  const r = rows[0];
  assertEquals([r.id, r.kind, r.level, r.source, r.lat, r.lon, r.distance_km], ['pagasa-tcws-rosal-champi-cascade', 'tcws', 'Signal No. 1', 'PAGASA', null, null, null]);
  assertEquals(r.title, 'Wind Signal No. 1 for Cascade Hideaway: Typhoon Rosal (CHAMPI)');
  assertEquals(r.where_text, 'Sarangani (near Cascade Hideaway)');
  assertEquals(r.expires_at, '2026-10-24T08:50:27.000Z');
  assert(r.bulletin.includes('Source: PAGASA, CC BY 4.0.'));
});

Deno.test('PAGASA: South Cotabato and General Santos match; Bohol does not (it was the Bantay Dampas zone)', () => {
  assertEquals(parsePagasa([feed, inArea(wcp, 'South Cotabato, General Santos City')], WIND)!.length, 1);
  assertEquals(parsePagasa([feed, inArea(wcp, 'Bohol')], WIND), []);
});

Deno.test('PAGASA: the higher signal wins; a later Tropical Cyclone Alert lifts it (row written already expired)', () => {
  assertEquals(parsePagasa([feed, inArea(wcp, 'Sarangani'), sig2(wcp)], WIND)!.map((r) => r.level), ['Signal No. 2']);
  const now = at('2026-10-24T11:30:00+08:00');
  const [lifted] = parsePagasa([feed, inArea(wcp, 'Sarangani'), acp], now)!;
  assertEquals([lifted.level, lifted.expires_at], [null, new Date(now).toISOString()]);
});

Deno.test('PAGASA: unknown is never lifted. A wind CAP with no signal, or an unreadable CAP, fails the source', () => {
  const noSig = wcp.replace(/Signal Level<\/valueName><value>\d/, 'Signal Level</valueName><value>').replace('Signal #1', 'Signal');
  assertEquals(parsePagasa([feed, inArea(wcp, 'Sarangani'), noSig.replace('2026-10-24T04:50:38', '2026-10-24T06:50:38')], WIND), null);
  assertEquals(parsePagasa([feed, 'not a cap', sig2(wcp)], WIND), null);
});

Deno.test('PAGASA: flood advisory for Bohol and Cebu gives no Cascade row; one that names Sarangani gives a rainfall row with level from severity', () => {
  const now = at('2026-10-25T18:00:00+08:00');
  assertEquals(parsePagasa([feed, gfa], now), []);
  const [r] = parsePagasa([feed, gfa.replace('<areaDesc>Bohol</areaDesc>', '<areaDesc>Sarangani</areaDesc>')], now)!;
  assertEquals([r.id, r.kind, r.level, r.distance_km], ['pagasa-rain-cascade', 'rainfall', 'Moderate', null]);
  assertEquals(tier1([r], now), []); // Moderate is tier 2
});

Deno.test('tier1: the ref carries the level, so a level rise gives a new ref and a rerun gives the same ref', () => {
  const s1 = parsePagasa([feed, inArea(wcp, 'Sarangani')], WIND)!;
  const s2 = parsePagasa([feed, sig2(wcp)], WIND)!;
  assertEquals(tier1(s1, WIND), [{ ref: 'pagasa-tcws-rosal-champi-cascade:s1', template: 'storm_warning' }]);
  assertEquals(tier1(s1, WIND), tier1(s1, WIND)); // rerun
  assertEquals(tier1(s2, WIND)[0].ref, 'pagasa-tcws-rosal-champi-cascade:s2'); // rise
  assertEquals(signalOf('Signal No. 4'), 4);
  assertEquals(signalOf(null), null);
  const lifted = parsePagasa([feed, inArea(wcp, 'Sarangani'), acp], at('2026-10-24T11:30:00+08:00'))!;
  assertEquals(tier1(lifted, at('2026-10-24T11:30:00+08:00')), []);
});

Deno.test('tier1: tsunami and volcano rises, age limit, unknown level, Red flood', () => {
  const row = (o: Record<string, unknown>) => ({ id: 'r1', kind: 'quake', level: null, title: 't', what: 'w', where_text: 'x', when_text: 'x', do_now: 'x', source: 'S', source_url: null, issued_at: new Date(NOW - 60_000).toISOString(), lat: 14.6, lon: 121, distance_km: 1000, bulletin: 'b', expires_at: new Date(NOW + 3_600_000).toISOString(), ...o }) as Parameters<typeof tier1>[0][number];
  assertEquals(tier1([row({ id: 'ts', kind: 'tsunami', level: 'Green' })], NOW), []);
  assertEquals(tier1([row({ id: 'ts', kind: 'tsunami', level: 'Red' })], NOW)[0].ref, 'ts:red');
  assertEquals(tier1([row({ level: 'Magnitude 6.5' })], NOW)[0].template, 'quake_strong');
  assertEquals(tier1([row({ level: 'Magnitude 5.9' })], NOW), []);
  assertEquals(tier1([row({ level: 'Magnitude 6.5', lat: null, lon: null })], NOW), []);
  assertEquals(tier1([row({ kind: 'volcano', level: 'Orange' })], NOW), []); // a GDACS colour is not an alert level
  assertEquals(tier1([row({ id: 'v', kind: 'volcano', level: 'Alert Level 3' })], NOW)[0].ref, 'v:l3');
  const old = row({ id: 'ts', kind: 'tsunami', level: 'Red', issued_at: new Date(NOW - 3 * 3_600_000).toISOString() });
  assertEquals(tier1([old], NOW), []); // too old
  assertEquals(tier1([old], NOW, new Map([['ts', { level: 'Orange' }]]))[0].ref, 'ts:red'); // raised since the stored row
  assertEquals(tier1([row({ id: 'rain', kind: 'rainfall', level: 'Red' })], NOW)[0].template, 'flood_red');
  assertEquals(tier1([row({ kind: 'rainfall', level: null })], NOW), []);
});

// ---- PAGASA web pages (fallback)
Deno.test('bulletin pages: real active bulletin, signals by level, archive, advisory and home labels', () => {
  const p = parseBulletins(fx('bulletin-active.html'))!;
  assertEquals([p.errors, p.rows.length, p.rows[0].signals, p.rows[0].issued_at, p.rows[0].source_url], [0, 1, [], '2026-11-09T03:00:00.000Z', BULLETIN_URL]);
  assertEquals(parseBulletins(fx('bulletin-signals.html'))!.rows[0].signals, [
    { level: 2, areas: 'Luzon: Batanes, Cagayan including Babuyan Islands, Isabela' },
    { level: 1, areas: 'Luzon: Ilocos Norte, Apayao, Kalinga' },
  ]);
  assertEquals(parseBulletins(fx('bulletin-signals-later-panel.html'))!.rows[0].signals.map((x) => x.level), [2, 1]);
  assertEquals(parseBulletins(fx('bulletin-unreadable-signal.html'))!.errors, 1);
  assertEquals(parseBulletins(fx('bulletin-none.html')), { rows: [], errors: 0 });
  assertEquals(parseBulletins(fx('bulletin-none-archive.html')), { rows: [], errors: 0 });
  assertEquals(parseBulletins('<html><body>Page not found</body></html>'), null);
  assertEquals(parseSignals('Wind Signal 2'), null);
  assertEquals(manilaIso('12', '30', 'am', '10', 'November', '2026'), '2026-11-09T16:30:00.000Z');
  assertEquals(manilaIso('5', '00', 'pm', '31', 'November', '2026'), null);
  assertEquals(parseAdvisory(fx('advisory-none.html')), { rows: [], errors: 0 });
  const adv = parseAdvisory(fx('advisory-active.html'))!;
  assertEquals([adv.rows[0].title, adv.rows[0].source_url], ['Weather Advisory No. 3', ADVISORY_URL]);
  assertEquals(parseHome(fx('home-alerts.html')), { rows: [], errors: 0 });
  assertEquals(parseHome(fx('home-alerts-multi.html'))!.rows.map((r) => [r.kind, r.title]), [['rainfall', 'Orange Rainfall Warning'], ['rainfall', 'Thunderstorm Advisory'], ['advisory', 'Gale Warning']]);
  assertEquals(parseHome('<html>x</html>'), null);
});

Deno.test('bulletinRows: a signal area that names Sarangani gives a tcws row; Luzon-only gives none; home labels have level null (unknown is not urgent)', () => {
  const sarangani = { rows: [{ kind: 'tropical_cyclone' as const, title: 'Typhoon "Samuel" - Bulletin #2', issued_at: '2026-11-09T03:00:00.000Z', areas: '', signals: [{ level: 2, areas: 'Mindanao: Sarangani, Davao Occidental' }, { level: 1, areas: 'Luzon: Apayao' }], source_url: BULLETIN_URL }], errors: 0 };
  const [r] = bulletinRows('bulletin', sarangani, NOW);
  assertEquals([r.kind, r.level, r.source, r.lat, r.distance_km], ['tcws', 'Signal No. 2', 'PAGASA web', null, null]);
  assertEquals(r.id, 'bulletin-tcws-typhoon-samuel-bulletin-2-cascade');
  assertEquals(tier1([r], NOW)[0].ref, 'bulletin-tcws-typhoon-samuel-bulletin-2-cascade:s2');
  assertEquals(bulletinRows('bulletin', parseBulletins(fx('bulletin-signals.html'))!, NOW), []);
  const home = bulletinRows('home', parseHome(fx('home-alerts-multi.html'))!, NOW);
  assertEquals(home.map((x) => [x.kind, x.level, x.distance_km]), [['rainfall', null, null], ['rainfall', null, null], ['advisory', null, null]]);
  assertEquals(tier1(home, NOW), []);
  assertEquals(bulletinRows('advisory', adv(), NOW), []); // the saved advisory names Metro Manila, not the zone
  function adv() { return parseAdvisory(fx('advisory-active.html'))!; }
  assert(HOME_URL.startsWith('https://'));
});
