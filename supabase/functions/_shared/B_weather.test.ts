// deno test supabase/functions/_shared/B_weather.test.ts - lane B weather helpers. Frozen clock, synthetic bodies only.
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { B_CORS, B_aqi, B_extras, B_iconIsDay, B_iconToCode, B_isDay, B_speedKph, B_fetchExtras, B_googleHours, B_googleTypeToCode, B_openMeteoHours, B_rainWatch, B_safeErr, B_textToCode, RAIN_THRESHOLD, UNIT, B_LAT, B_LNG, RAIN_ALERT_PCT, RAIN_PUSH_PCT, RAIN_POSSIBLE_PCT, RAIN_HOURS_LIST_PCT, THUNDER_ALERT_PCT, THUNDER_SEVERE_PCT, HEAT_CAUTION_C, HEAT_DANGER_C, HEAT_EXTREME_C } from './B_weather.ts';
import { CASCADE } from '../weather-proxy/place.ts';
import { RAIN_PUSH_THRESHOLD } from '../rain-alert/rainpush.ts';

const NOW = Date.parse('2026-10-13T04:20:00Z'); // 12:20 Manila
const gh = (iso: string, pctv: number, mm: number | null, type = 'RAIN') => ({
  interval: { startTime: iso }, temperature: { degrees: 29.6 }, precipitation: { probability: { percent: pctv }, ...(mm == null ? {} : { qpf: { quantity: mm } }) }, weatherCondition: { type },
});
const hours = (n: number, f: (i: number) => [number, number | null, string]) =>
  Array.from({ length: n }, (_, i) => { const [p, mm, t] = f(i); return gh(new Date(Date.parse('2026-10-13T03:00:00Z') + i * 3_600_000).toISOString(), p, mm, t); });

Deno.test('B: the rain threshold is the number rain-alert has always used', () => assertEquals(RAIN_THRESHOLD, 70));

Deno.test('B: google hours start with the hour in progress, cap at 24 (s82 W), carry pct / mm / code / temp', () => {
  const rows = B_googleHours({ forecastHours: hours(24, (i) => [i * 4, i === 3 ? 1.24 : null, i === 3 ? 'LIGHT_RAIN' : 'CLEAR']) }, NOW);
  assertEquals(rows.length, 23, '24 rows from 03:00Z, the 03:00Z hour has passed: 23 left');
  assertEquals(B_googleHours({ forecastHours: hours(40, () => [1, null, 'CLEAR']) }, NOW).length, 24);
  assertEquals(rows[0].time, '2026-10-13T04:00:00.000Z', 'the 12:00 hour is still running at 12:20');
  assertEquals(rows[0], { time: '2026-10-13T04:00:00.000Z', rain_chance_pct: 4, mm: null, code: 0, temp: 30 });
  assertEquals(rows[2], { time: '2026-10-13T06:00:00.000Z', rain_chance_pct: 12, mm: 1.2, code: 61, temp: 30 });
  assertEquals(Object.keys(rows[0]), ['time', 'rain_chance_pct', 'mm', 'code', 'temp']);
});

Deno.test('B: google displayDateTime is read as Manila time when interval is missing', () => {
  const rows = B_googleHours({ forecastHours: [{ displayDateTime: { year: 2026, month: 10, day: 13, hours: 13 }, precipitation: { probability: { percent: 80 } } }] }, NOW);
  assertEquals(rows[0].time, '2026-10-13T05:00:00.000Z');
});

Deno.test('B: open-meteo hours are Manila wall clock, same row shape', () => {
  const t = ['2026-10-13T11:00', '2026-10-13T12:00', '2026-10-13T13:00'];
  const rows = B_openMeteoHours({ hourly: { time: t, precipitation_probability: [10, 75, 90], precipitation: [0, 0.4, 2.26], weather_code: [1, 61, 80], temperature_2m: [27.4, 28.5, 31.2] } }, NOW);
  assertEquals(rows.map((r) => r.time), ['2026-10-13T04:00:00.000Z', '2026-10-13T05:00:00.000Z']);
  assertEquals(rows[1], { time: '2026-10-13T05:00:00.000Z', rain_chance_pct: 90, mm: 2.3, code: 80, temp: 31 });
});

Deno.test('B: rain_watch uses the shared threshold (69 is not rain, 70 is), from first hit to the end of the last', () => {
  const r = (h: number, p: number) => ({ time: `2026-10-13T${String(h).padStart(2, '0')}:00:00.000Z`, rain_chance_pct: p, mm: null, code: null, temp: null });
  assertEquals(B_rainWatch([r(4, 69), r(5, 69)]), null);
  assertEquals(B_rainWatch([r(4, 20), r(5, 70), r(6, 40), r(7, 85)]), { from: '2026-10-13T05:00:00.000Z', to: '2026-10-13T08:00:00.000Z', peak_pct: 85 });
});

Deno.test('B: aqi reads us_aqi, null when absent', () => { assertEquals(B_aqi({ current: { us_aqi: 41.6 } }), 42); assertEquals(B_aqi({}), null); });

Deno.test('B: extras prefer open-meteo hours (free), fall back to google only when open-meteo has none, and never throw on empty sources', () => {
  const g = { forecastHours: hours(14, () => [90, 1, 'RAIN']) };
  const om = { hourly: { time: ['2026-10-13T12:00'], precipitation_probability: [10], precipitation: [0], weather_code: [2] } };
  const a = B_extras({ google: g, openMeteo: om, aqi: { current: { us_aqi: 30 } } }, NOW, 'Partly cloudy');
  assertEquals([a.hourly_source, a.hourly.length, a.aqi, a.rain_watch, a.code], ['open_meteo', 1, 30, null, 2]);
  const b = B_extras({ google: g, openMeteo: { hourly: { time: [] } } }, NOW, 'Partly cloudy');
  assertEquals([b.hourly_source, b.hourly.length, b.rain_watch?.peak_pct, b.code], ['google', 13, 90, 63]);
  const c = B_extras({}, NOW, 'Light rain');
  assertEquals([c.hourly, c.hourly_source, c.code], [[], null, 61]);
});

Deno.test('B: condition mapping', () => {
  assertEquals([B_googleTypeToCode('MOSTLY_CLEAR'), B_googleTypeToCode('SCATTERED_THUNDERSTORMS'), B_googleTypeToCode('HEAVY_RAIN'), B_googleTypeToCode('LIGHT_RAIN_SHOWERS'), B_googleTypeToCode('')], [1, 95, 65, 80, null]);
  assertEquals([B_textToCode('Mostly cloudy'), B_textToCode('Thunderstorm'), B_textToCode('Clear sky'), B_textToCode('')], [3, 95, 0, null]);
  assert(B_textToCode('zzz') === null);
});

Deno.test('B: the added keys never collide with a key the guest guide already reads', () => {
  const added = Object.keys(B_extras({}, NOW, ''));
  for (const existing of ['current', 'forecast', 'source', 'fetched_at', 'cached', 'stale', 'location', 'error', 'daily']) assert(!added.includes(existing), existing);
  assertEquals(added.sort(), ['aqi', 'code', 'hourly', 'hourly_source', 'rain_watch']);
});

Deno.test('B: rain-alert and weather-proxy share the one threshold (no second copy of the number)', async () => {
  const rain = await Deno.readTextFile(new URL('../rain-alert/index.ts', import.meta.url));
  const proxy = await Deno.readTextFile(new URL('../weather-proxy/index.ts', import.meta.url));
  assert(/import \{[^}]*\bRAIN_THRESHOLD\b[^}]*\} from '..\/_shared\/B_weather.ts'/.test(rain), 'rain-alert imports the shared constant');
  assert(!/const RAIN_THRESHOLD\s*=/.test(rain), 'rain-alert has no local copy');
  assert(/from '..\/_shared\/B_weather.ts'/.test(proxy), 'weather-proxy uses the shared helpers');
});

// ---- live-mock tests for the fetches (exact host, path and key params) and the caps ----
const OM_BODY = { hourly: { time: ['2026-10-13T12:00', '2026-10-13T13:00'], precipitation_probability: [20, 80], precipitation: [0, 1.5], weather_code: [2, 63] } };
const jsonRes = (b: unknown) => Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(b) });
const mockFetch = (route: (u: URL) => Promise<any>) => {
  const urls: URL[] = [];
  return { urls, fn: (u: string) => { const url = new URL(u); urls.push(url); return route(url); } };
};

Deno.test('B fetch: happy path makes exactly two free calls (open-meteo hours, open-meteo air quality) and never Google', async () => {
  const m = mockFetch((u) => jsonRes(u.hostname === 'api.open-meteo.com' ? OM_BODY : { current: { us_aqi: 41 } }));
  const r = await B_fetchExtras(NOW, 'Partly cloudy', { googleKey: 'K', fetchFn: m.fn });
  assertEquals(m.urls.length, 2);
  const om = m.urls.find((u) => u.hostname === 'api.open-meteo.com')!, aq = m.urls.find((u) => u.hostname === 'air-quality-api.open-meteo.com')!;
  assertEquals([om.pathname, om.searchParams.get('latitude'), om.searchParams.get('longitude'), om.searchParams.get('hourly'), om.searchParams.get('timezone'), om.searchParams.get('forecast_days')],
    ['/v1/forecast', '6.1545', '125.1852', 'precipitation_probability,precipitation,weather_code,temperature_2m', 'Asia/Manila', '2']);
  assertEquals([aq.pathname, aq.searchParams.get('current'), aq.searchParams.get('latitude'), aq.searchParams.get('longitude')], ['/v1/air-quality', 'us_aqi', '6.1545', '125.1852']);
  assert(!m.urls.some((u) => u.hostname.includes('googleapis')), 'no paid call on the happy path');
  assertEquals([r.hourly_source, r.hourly.length, r.aqi, r.rain_watch?.peak_pct], ['open_meteo', 2, 41, 80]);
});

Deno.test('B fetch (s112): lat/lng options move every extras call (open-meteo, air quality, Google) to that place', async () => {
  const m = mockFetch((u) => u.hostname === 'weather.googleapis.com' ? jsonRes({}) : jsonRes(u.hostname === 'api.open-meteo.com' ? { hourly: { time: [] } } : {}));
  await B_fetchExtras(NOW, '', { googleKey: 'K', fetchFn: m.fn, lat: 6.1545, lng: 125.1852 });
  assertEquals(m.urls.length, 3);
  for (const u of m.urls) {
    const la = u.searchParams.get('latitude') ?? u.searchParams.get('location.latitude');
    const lo = u.searchParams.get('longitude') ?? u.searchParams.get('location.longitude');
    assertEquals([la, lo], ['6.1545', '125.1852'], u.hostname);
  }
});

Deno.test('B (s112): B_safeErr cuts URLs (keys, a staff location) out of error text', () => {
  const e = new TypeError('error sending request for url (https://api.pirateweather.net/forecast/SECRET/6.15,125.19?units=si): timed out');
  assertEquals(B_safeErr(e), 'TypeError: error sending request for url (<url>): timed out');
});

Deno.test('B fetch: Google hours are called only when open-meteo gave nothing, with the exact URL', async () => {
  const m = mockFetch((u) => u.hostname === 'weather.googleapis.com' ? jsonRes({ forecastHours: hours(14, () => [75, 1, 'RAIN']) }) : jsonRes(u.hostname === 'api.open-meteo.com' ? { hourly: { time: [] } } : { current: { us_aqi: 5 } }));
  const r = await B_fetchExtras(NOW, '', { googleKey: 'KEY1', fetchFn: m.fn });
  const g = m.urls.find((u) => u.hostname === 'weather.googleapis.com')!;
  assertEquals([m.urls.length, g.pathname, g.searchParams.get('key'), g.searchParams.get('location.latitude'), g.searchParams.get('location.longitude'), g.searchParams.get('hours')],
    [3, '/v1/forecast/hours:lookup', 'KEY1', '6.1545', '125.1852', '24']);
  assertEquals([r.hourly_source, r.hourly.length], ['google', 13]);
  const none = mockFetch((u) => jsonRes(u.hostname === 'api.open-meteo.com' ? { hourly: { time: [] } } : {}));
  await B_fetchExtras(NOW, '', { fetchFn: none.fn });
  assertEquals(none.urls.length, 2, 'no key, no Google call');
});

Deno.test('B fetch: a hung upstream resolves at the cap, not at the upstream', async () => {
  const hang = mockFetch(() => new Promise(() => {}));
  const t0 = performance.now();
  const r = await B_fetchExtras(NOW, 'Light rain', { fetchFn: hang.fn, capMs: 40, totalMs: 400 });
  const took = performance.now() - t0;
  assert(took < 300, `took ${took} ms`);
  assertEquals([r.hourly, r.aqi, r.rain_watch, r.code], [[], null, null, 61]);
});

Deno.test('B fetch: the whole extras step is bounded by totalMs even when every call is slow', async () => {
  const slow = mockFetch(() => new Promise((res) => setTimeout(() => res({ ok: true, status: 200, json: () => Promise.resolve(OM_BODY) }), 150)));
  const t0 = performance.now();
  const r = await B_fetchExtras(NOW, '', { fetchFn: slow.fn, capMs: 1000, totalMs: 40 });
  assert(performance.now() - t0 < 140, 'returned at totalMs, not at the 150 ms upstream');
  assertEquals(r.hourly, []);
  await new Promise((res) => setTimeout(res, 200)); // let the slow mock settle before the test ends
});

Deno.test('B fetch: failed extras (throw, 500) leave the base payload intact', async () => {
  const base = { source: 'pirate_weather', current: { temp: 30, description: 'Partly cloudy' }, forecast: [{ date: 'd' }], fetched_at: 'x' };
  for (const fn of [() => Promise.reject(new Error('boom')), () => Promise.resolve({ ok: false, status: 500, json: () => Promise.resolve({}) })]) {
    const ex = await B_fetchExtras(NOW, base.current.description, { googleKey: 'K', fetchFn: fn as never, capMs: 40, totalMs: 200 });
    const payload = { ...base, ...ex };
    assertEquals([payload.source, payload.current, payload.forecast, payload.fetched_at], [base.source, base.current, base.forecast, base.fetched_at]);
    assertEquals([payload.hourly, payload.aqi, payload.rain_watch, payload.code], [[], null, null, 2]);
  }
});

// ---- s82 lane W: 24 hourly rows with temp, old 12-hour readings unchanged ----
Deno.test('W: rain_watch still reads only the first 12 hours, though hourly now has more', () => {
  const g = { forecastHours: hours(40, (i) => [i >= 14 ? 95 : 10, null, 'RAIN']) }; // rain only from the 15th hour on
  const e = B_extras({ google: g }, NOW, '');
  assertEquals(e.hourly.length, 24);
  assertEquals(e.rain_watch, null, 'rain 14 hours out is not a rain watch (rain-alert reads 12 hours)');
});

Deno.test('W: icon and daylight helpers', () => {
  assertEquals([B_iconToCode('thunderstorm'), B_iconToCode('partly-cloudy-night'), B_iconToCode('clear-day'), B_iconToCode('rain'), B_iconToCode('zzz')], [95, 2, 0, 63, null]);
  assertEquals([B_isDay(100, 50, 150), B_isDay(150, 50, 150), B_isDay(10, 50, 150), B_isDay(10, null, 150), B_isDay(10, 0, 150)], [true, false, false, null, null]);
});

Deno.test('W: weather-proxy asks for 7 days, adds code per day and current.code / is_day in every source', async () => {
  const src = await Deno.readTextFile(new URL('../weather-proxy/index.ts', import.meta.url));
  assertEquals(src.match(/FORECAST_DAYS/g)!.length >= 6, true);
  assert(!/slice\(0, 5\)/.test(src) && !/forecast_days=5|days=5/.test(src), 'no 5-day cap left');
  assertEquals((src.match(/^\s+code:\s/gm) ?? []).length, 6, 'code on current and on each day, three sources');
  assertEquals((src.match(/^\s+is_day:\s/gm) ?? []).length, 3);
});

// ---- s82 lane W fix round ----
Deno.test('W fix: Google speeds are converted by the unit the API sends (m/s and mph converted, km/h kept)', () => {
  assertEquals(B_speedKph({ value: 10, unit: 'METERS_PER_SECOND' }), 36);
  assertEquals(B_speedKph({ value: 20, unit: 'MILES_PER_HOUR' }), 32);
  assertEquals(B_speedKph({ value: 14, unit: 'KILOMETERS_PER_HOUR' }), 14);
  assertEquals(B_speedKph({ value: 14 }), 14, 'no unit: the metric default, km/h');
  assertEquals([B_speedKph({}), B_speedKph(undefined), B_speedKph({ value: 'x' })], [null, null, null]);
});

Deno.test('W fix: a missing icon is not read as day; weather-proxy uses the unit-aware speed and no bare 3.6 on Google values', async () => {
  assertEquals([B_iconIsDay('clear-night'), B_iconIsDay('partly-cloudy-day'), B_iconIsDay(''), B_iconIsDay(undefined), B_iconIsDay('rain')], [false, true, null, null, null]);
  const src = await Deno.readTextFile(new URL('../weather-proxy/index.ts', import.meta.url));
  assert(!/cur\.wind\??\.[a-z.?]*\* 3\.6|daytimeForecast\.wind\.speed\.value\) \* 3\.6/.test(src), 'no multiply-by-3.6 on a Google wind value');
  assertEquals((src.match(/B_speedKph\(/g) ?? []).length, 3);
  assert(src.includes('B_iconIsDay(cur.icon)') && !src.includes("!String(cur.icon ?? '').endsWith('-night')"));
});

// ---- 3.1.1: the browser preflight ----
// Every header supabase-js sends from a browser. Read from the installed client where it is present (admin-dashboard/node_modules), else this list.
async function sentBySupabaseJs(): Promise<string[]> {
  const base = ['authorization', 'apikey', 'x-client-info', 'content-type'];
  for (const rel of ['../../../../admin-dashboard/node_modules/@supabase/functions-js/dist/module/FunctionsClient.js', '../../../node_modules/@supabase/functions-js/dist/module/FunctionsClient.js']) {
    try {
      const src = await Deno.readTextFile(new URL(rel, import.meta.url));
      const found = [...src.matchAll(/_headers\['([A-Za-z-]+)'\]/g)].map((m) => m[1].toLowerCase());
      if (/this\.headers\.Authorization/.test(src)) found.push('authorization');
      return [...new Set([...base, ...found])];
    } catch { /* not installed here: use the fixed list */ }
  }
  return [...base, 'x-region'];
}

Deno.test('3.1.1: the preflight lists every header supabase-js functions.invoke sends (a browser blocks the POST otherwise)', async () => {
  const allowed = new Set(B_CORS['Access-Control-Allow-Headers'].split(',').map((h) => h.trim().toLowerCase()));
  const sent = await sentBySupabaseJs();
  assert(sent.includes('apikey') && sent.includes('x-client-info'));
  for (const h of ['x-supabase-client-platform', 'x-supabase-client-platform-version', 'x-supabase-client-runtime', 'x-supabase-client-runtime-version', 'x-supabase-api-version']) sent.push(h); // newer supabase-js
  for (const h of sent) assert(allowed.has(h), `preflight does not allow "${h}"`);
  assertEquals(B_CORS['Access-Control-Allow-Origin'], '*');
  assert(B_CORS['Access-Control-Allow-Methods'].includes('POST') && B_CORS['Access-Control-Allow-Methods'].includes('OPTIONS'));
});

Deno.test('3.1.1: weather-proxy answers OPTIONS and every other response (405, 503, 200) with the shared CORS object, and has no list of its own', async () => {
  const src = await Deno.readTextFile(new URL('../weather-proxy/index.ts', import.meta.url));
  assert(src.includes('const CORS = B_CORS'));
  assert(!/Access-Control-Allow-Headers/.test(src), 'no second header list in the function');
  assert(/status: 204, headers: CORS/.test(src));
  assertEquals((src.match(/headers: JSON_H/g) ?? []).length >= 4, true);
  assert(!/Response\([^)]*\{ status: \d+ \}\)/.test(src), 'no response without headers');
});

// L1 (PLAN-weather-cohesion 2026-12-20): one unit pin, named limits with today's numbers.
Deno.test('UNIT is the one pin: place.ts CASCADE and B_LAT/B_LNG read it', () => {
  assertEquals(UNIT, { lat: 6.1545, lon: 125.1852 });
  assertEquals([CASCADE.lat, CASCADE.lon], [UNIT.lat, UNIT.lon]);
  assertEquals([B_LAT, B_LNG], [UNIT.lat, UNIT.lon]);
});

Deno.test('no function still carries the old city-centre coordinates', async () => {
  const bad: string[] = [];
  const walk = async (dir: string) => {
    for await (const e of Deno.readDir(dir)) {
      const p = `${dir}/${e.name}`;
      if (e.isDirectory) { if (e.name !== 'node_modules') await walk(p); continue; }
      if (!/\.(ts|js|json)$/.test(e.name) || e.name === 'B_weather.test.ts') continue;
      if (/6\.1164|125\.1716/.test(await Deno.readTextFile(p))) bad.push(p);
    }
  };
  await walk(new URL('..', import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
  assertEquals(bad, []);
});

Deno.test('named limits keep their old numbers (L1 changes no behaviour)', () => {
  assertEquals([RAIN_ALERT_PCT, RAIN_THRESHOLD, RAIN_PUSH_PCT, RAIN_PUSH_THRESHOLD], [70, 70, 60, 60]);
  assertEquals([RAIN_POSSIBLE_PCT, RAIN_HOURS_LIST_PCT, THUNDER_ALERT_PCT, THUNDER_SEVERE_PCT], [40, 50, 40, 70]);
  assertEquals([HEAT_CAUTION_C, HEAT_DANGER_C, HEAT_EXTREME_C], [32, 35, 38]);
});
