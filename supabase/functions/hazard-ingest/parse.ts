// Pure parsers for hazard-ingest (USGS quakes, GDACS storms). No network. No Deno API.
// Copied from Bantay: supabase/functions/alerts-ingest/parse.ts, Bantay commit 533b0f704ecddd4548119633182db505beedfc51.
// Changes from Bantay: one zone (the unit pin). No air quality parser. No checklist or timeline. Each row has distance_km.
// A parser returns null when the payload is not the expected shape. The caller then keeps the old rows and marks them stale.
// A parser returns [] when the payload is good but nothing is relevant. An unknown value is null. It is never 0.
import { UNIT } from '../_shared/B_weather.ts';

export type AlertKind = 'tcws' | 'rainfall' | 'thunderstorm' | 'heat' | 'flood' | 'advisory' | 'quake' | 'tsunami' | 'volcano' | 'gdacs';

export interface AlertRow {
  id: string;
  kind: AlertKind;
  level: string | null;
  title: string;
  what: string;
  where_text: string;
  when_text: string;
  do_now: string;
  source: string;
  source_url: string | null;
  issued_at: string;
  lat: number | null;
  lon: number | null;
  /** Kilometres from the unit pin. null = the row has no point (an area warning). */
  distance_km: number | null;
  bulletin: string;
  expires_at: string | null;
}

/** The one zone. The pin comes from B_weather.ts. No other file holds a coordinate. */
export const ZONES = [{ id: 'cascade', name: 'Cascade Hideaway', lat: UNIT.lat, lon: UNIT.lon }] as const;
export type Zone = (typeof ZONES)[number];
const H = 3_600_000;

// Quake rules: a quake is kept when any rule matches. Distance is measured to the unit pin.
// M3.5+ within 150 km, M4.5+ within 500 km, M6.0+ within 1500 km, M7.0+ within 3000 km.
// A quake with no magnitude or no position is skipped. It is never guessed.
export const QUAKE_RULES = [{ minMag: 3.5, maxKm: 150 }, { minMag: 4.5, maxKm: 500 }, { minMag: 6.0, maxKm: 1500 }, { minMag: 7.0, maxKm: 3000 }];
export const GDACS_MAX_KM = 1000;

const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);

export function distanceKm(a: { lat: number; lon: number }, b: { lat: number; lon: number }): number {
  const r = Math.PI / 180;
  const h = Math.sin(((b.lat - a.lat) * r) / 2) ** 2 + Math.cos(a.lat * r) * Math.cos(b.lat * r) * Math.sin(((b.lon - a.lon) * r) / 2) ** 2;
  return 12742 * Math.asin(Math.sqrt(h));
}

/** The zone and the distance to it. There is one zone, so this is the distance to the unit pin. */
export function nearest(p: { lat: number; lon: number }): { zone: Zone; km: number } {
  return { zone: ZONES[0], km: distanceKm(ZONES[0], p) };
}

/** "2026-10-17 15:05 PH time" for an epoch-ms instant. */
export function phTime(ms: number): string {
  return new Date(ms + 8 * H).toISOString().slice(0, 16).replace('T', ' ') + ' PH time';
}

const QUAKE_DO_NOW = 'If you feel shaking: drop, cover and hold on. When it stops, check for injuries and damage. Move to open ground if you are near the sea and the shaking was strong or long.';

export function parseUsgs(payload: unknown, now: number): AlertRow[] | null {
  const features = (payload as { features?: unknown } | null)?.features;
  if (!Array.isArray(features)) return null;
  const out: AlertRow[] = [];
  // deno-lint-ignore no-explicit-any
  for (const f of features as Record<string, any>[]) {
    const p = f?.properties;
    const c = f?.geometry?.coordinates;
    const mag = num(p?.mag);
    const time = num(p?.time);
    const lon = num(c?.[0]);
    const lat = num(c?.[1]);
    if (typeof f?.id !== 'string' || p?.type !== 'earthquake' || mag === null || time === null || lat === null || lon === null) continue;
    const { zone, km } = nearest({ lat, lon });
    if (!QUAKE_RULES.some((r) => mag >= r.minMag && km <= r.maxKm)) continue;
    const expires = time + 24 * H;
    if (expires <= now) continue;
    const depth = num(c?.[2]);
    const place = typeof p.place === 'string' && p.place ? p.place : 'Location not given';
    const url = typeof p.url === 'string' ? p.url : null;
    out.push({
      id: `usgs-${f.id}`,
      kind: 'quake',
      level: `Magnitude ${mag.toFixed(1)}`,
      title: typeof p.title === 'string' && p.title ? p.title : `Magnitude ${mag.toFixed(1)} earthquake`,
      what: `Magnitude ${mag.toFixed(1)} earthquake, about ${Math.round(km)} km from ${zone.name}.`,
      where_text: place,
      when_text: phTime(time),
      do_now: QUAKE_DO_NOW,
      source: 'USGS',
      source_url: url,
      issued_at: new Date(time).toISOString(),
      lat,
      lon,
      distance_km: km,
      bulletin: [`Magnitude ${mag.toFixed(1)}, ${place}.`, depth === null ? 'Depth: unknown.' : `Depth: ${depth.toFixed(0)} km.`, `Time: ${phTime(time)}.`, 'Source: USGS.'].join('\n'),
      expires_at: new Date(expires).toISOString(),
    });
  }
  return out;
}

// ---- GDACS RSS (no DOM in Deno: plain tag extraction)
export const unesc = (s: string) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;|&#39;/g, "'").replace(/&amp;/g, '&');
export const tag = (block: string, name: string): string | null => {
  const m = block.match(new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)</${name}>`));
  const v = m ? unesc(m[1].replace(/^<!\[CDATA\[|\]\]>$/g, '').trim()) : null;
  return v ? v : null;
};

const GDACS_DO_NOW: Record<string, string> = {
  TC: 'Check the PAGASA bulletin for wind signals in your area. Follow your local DRRMO. Keep phones charged.',
  FL: 'Follow your local DRRMO. Do not walk or drive through floodwater. Move to higher ground if water is rising.',
  VO: 'Stay out of any danger zone set by PHIVOLCS. Follow PHIVOLCS bulletins and your local officials.',
  TS: 'If you feel strong shaking near the coast or see the sea pull back, move to high ground now. Do not wait for a message.',
};
const GDACS_KIND: Record<string, AlertRow['kind']> = { TC: 'gdacs', FL: 'gdacs', VO: 'volcano', TS: 'tsunami' };
const GDACS_TTL_H: Record<string, number> = { TC: 48, FL: 48, VO: 72, TS: 12 };

/** Ids of every item the raw GDACS feed marks current, before any zone or expiry filter. A bad payload gives an empty set. */
export function gdacsCurrentIds(xml: unknown): Set<string> {
  const ids = new Set<string>();
  if (typeof xml !== 'string' || !xml.includes('<rss')) return ids;
  for (const m of xml.matchAll(/<item>([\s\S]*?)<\/item>/g)) {
    const type = tag(m[1], 'gdacs:eventtype');
    const eventId = tag(m[1], 'gdacs:eventid');
    if (type && eventId && tag(m[1], 'gdacs:iscurrent') === 'true') ids.add(`gdacs-${type}-${eventId}`);
  }
  return ids;
}

/** GDACS global feed. Kept: events in the Philippines (country text) or within GDACS_MAX_KM of the unit pin. Quakes are skipped (USGS covers them).
 *  Drought and wildfire are skipped. Only events GDACS still marks current. */
export function parseGdacs(xml: unknown, now: number): AlertRow[] | null {
  if (typeof xml !== 'string' || !xml.includes('<rss')) return null;
  const out: AlertRow[] = [];
  for (const m of xml.matchAll(/<item>([\s\S]*?)<\/item>/g)) {
    const b = m[1];
    const type = tag(b, 'gdacs:eventtype');
    const eventId = tag(b, 'gdacs:eventid');
    if (!type || !(type in GDACS_KIND) || !eventId || tag(b, 'gdacs:iscurrent') !== 'true') continue;
    const country = tag(b, 'gdacs:country') ?? '';
    const latText = tag(b, 'geo:lat');
    const lonText = tag(b, 'geo:long');
    const lat = latText === null ? null : num(Number(latText));
    const lon = lonText === null ? null : num(Number(lonText));
    const km = lat !== null && lon !== null ? nearest({ lat, lon }).km : null;
    if (!/Philippines/i.test(country) && !(km !== null && km <= GDACS_MAX_KM)) continue;
    const from = Date.parse(tag(b, 'gdacs:fromdate') ?? '');
    const modified = Date.parse(tag(b, 'gdacs:datemodified') ?? '');
    const issued = Number.isFinite(from) ? from : Number.isFinite(modified) ? modified : now;
    const expires = (Number.isFinite(modified) ? modified : now) + GDACS_TTL_H[type] * H;
    if (expires <= now) continue;
    const title = tag(b, 'title') ?? `GDACS ${type} alert`;
    const desc = tag(b, 'description') ?? title;
    const name = tag(b, 'gdacs:eventname');
    out.push({
      id: `gdacs-${type}-${eventId}`,
      kind: GDACS_KIND[type],
      level: tag(b, 'gdacs:alertlevel'),
      title,
      what: desc,
      where_text: [name, country].filter(Boolean).join(', ') || 'Location not given',
      when_text: phTime(issued),
      do_now: GDACS_DO_NOW[type],
      source: 'GDACS',
      source_url: tag(b, 'link'),
      issued_at: new Date(issued).toISOString(),
      lat,
      lon,
      distance_km: km,
      bulletin: `${title}\n${desc}\nSource: GDACS (EC-JRC and UN). This is global context, not a PAGASA or PHIVOLCS warning.`,
      expires_at: new Date(expires).toISOString(),
    });
  }
  return out;
}
