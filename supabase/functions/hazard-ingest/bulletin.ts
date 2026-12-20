// PAGASA web page parsers. This is the fallback when the CAP feed fails, and a cross-check on each third run.
// Pure functions. No network. A page whose markup is not known gives null. It is a failed source, never an all clear.
// Copied from Bantay: supabase/functions/pagasa-warnings/pagasa.ts, Bantay commit 533b0f704ecddd4548119633182db505beedfc51.
// Changes from Bantay: the database port and run loop are removed. bulletinRows() turns a parsed page into hazard rows for the one zone.
import { type AlertRow, phTime } from './parse.ts';
import { ZONE_AREAS } from './pagasa.ts';

export const BULLETIN_URL = 'https://www.pagasa.dost.gov.ph/tropical-cyclone/severe-weather-bulletin'
export const ADVISORY_URL = 'https://www.pagasa.dost.gov.ph/weather/weather-advisory'
export const HOME_URL = 'https://www.pagasa.dost.gov.ph/'
export type Kind = 'tropical_cyclone' | 'rainfall' | 'advisory'
export interface Signal { level: number; areas: string }
export interface WarningRow { kind: Kind; title: string; issued_at: string | null; areas: string; signals: Signal[]; source_url: string }
/** `rows` read from the page; `errors` counts parts of a recognised page that could not be read (those parts store nothing). */
export interface Parsed { rows: WarningRow[]; errors: number }

const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december']
const ENTITY: Record<string, string> = { quot: '"', amp: '&', lt: '<', gt: '>', apos: "'", nbsp: ' ' }

/** Visible text of an HTML fragment: comments, scripts and styles dropped (the pages keep old markup in comments), entities decoded, spaces collapsed. */
export function text(html: string): string {
  return html
    .replace(/<!--[\s\S]*?-->/g, ' ')
    .replace(/<(script|style)\b[\s\S]*?<\/\1>/gi, ' ')
    .replace(/<br\s*\/?>/gi, ' ')
    .replace(/<[^>]+>/g, ' ')
    .replace(/&#(\d+);/g, (_, n: string) => String.fromCharCode(Number(n)))
    .replace(/&(quot|amp|lt|gt|apos|nbsp);/g, (_, n: string) => ENTITY[n]!)
    .replace(/\s+/g, ' ')
    .trim()
}

/** "11:00 am, 09 November 2026" parts (Philippine time, UTC+8) to an ISO instant; null when it is not a real clock time and calendar day. */
export function manilaIso(hour: string, minute: string, ampm: string, day: string, month: string, year: string): string | null {
  const mo = MONTHS.indexOf(month.toLowerCase()) + 1
  const h = Number(hour), mi = Number(minute), d = Number(day), y = Number(year)
  if (!mo || !y || !d || h < 1 || h > 12 || mi > 59) return null
  const h24 = (h % 12) + (ampm.toLowerCase() === 'pm' ? 12 : 0)
  const t = new Date(Date.UTC(y, mo - 1, d, h24 - 8, mi))
  const local = new Date(t.getTime() + 8 * 3_600_000) // the day must exist in Manila, not roll over
  return local.getUTCFullYear() === y && local.getUTCMonth() === mo - 1 && local.getUTCDate() === d ? t.toISOString() : null
}

const ISSUED = /(?:issued(?: at)?|as of)\s+(\d{1,2}):(\d{2})\s*(am|pm),?\s+(?:on\s+)?(\d{1,2})\s+([A-Za-z]+)\s+(\d{4})/i
const issuedAt = (t: string) => {
  const m = ISSUED.exec(t)
  return m ? manilaIso(m[1]!, m[2]!, m[3]!, m[4]!, m[5]!, m[6]!) : null
}

/** Signal levels with their area text from the Wind Signal block, e.g. "Tropical Cyclone Wind Signal No. 2 Luzon: Batanes ...". Null when no level can be read. */
export function parseSignals(block: string): Signal[] | null {
  const marks = [...block.matchAll(/(?:TCWS|Tropical Cyclone Wind Signals?|Wind Signals?)\s*(?:No\.?|Number|#)?\s*([1-5])\b/gi)]
  const byLevel = new Map<number, string[]>() // one entry per level (the 0059 CHECK allows 5): island groups of the same level are merged
  let read = 0
  marks.forEach((m, i) => {
    const end = i + 1 < marks.length ? marks[i + 1]!.index! : block.length
    const areas = block.slice(m.index! + m[0].length, end).replace(/^[\s:.\-–]+/, '').trim()
    if (!areas) return
    read++
    const l = byLevel.get(Number(m[1])) ?? []
    if (!l.includes(areas)) l.push(areas)
    byLevel.set(Number(m[1]), l)
  })
  if (!read || read !== marks.length) return null
  return [...byLevel].map(([level, a]) => ({ level, areas: a.join(' ').slice(0, 1500) })).sort((x, y) => y.level - x.level)
}

/** The bulletin page: one row per active cyclone tab. Null = the page is not the bulletin page. A page with the shell but no tabs and no signal block is "no active cyclone" (zero rows, zero errors). */
export function parseBulletins(html: unknown): Parsed | null {
  if (typeof html !== 'string' || !html.includes('tropical-cyclone-weather-bulletin-page') || !html.includes('article-header')) return null
  const heads = [...html.matchAll(/<div role="tabpanel" class="tab-pane[^"]*" id="tcwb-(\d+)">/g)]
  const rows: WarningRow[] = []
  let errors = 0
  if (!heads.length) {
    // no tabs: only "no cyclone" when no tab control or signal block is left over either (a layout change must not read as all clear)
    // The page's own "Archive" section (past cyclones, tabs "tcwb__<Name>") has tabs and a signal block too: only the part above it counts (live since 2026-11-09, every run failed before this)
    const archive = html.search(/article-header">\s*<span[^>]*>\s*Archive\b/i)
    const live = archive > 0 ? html.slice(0, archive) : html
    return /data-toggle="tab"|panel-heading">\s*Wind Signal/i.test(live) ? { rows, errors: 1 } : { rows, errors }
  }
  heads.forEach((h, i) => {
    const panel = html.slice(h.index!, i + 1 < heads.length ? heads[i + 1]!.index! : html.length)
    const name = text((/<h3\b[^>]*>([\s\S]*?)<\/h3>/i.exec(panel.replace(/<!--[\s\S]*?-->/g, ''))?.[1]) ?? '')
    const header = new RegExp(`href="#tcwb-${h[1]}"[^>]*data-header="([^"]*)"`).exec(html)?.[1]
    const t = text(panel)
    const issued = issuedAt(t)
    const head = /panel-heading">\s*Wind Signals?\s*<\/div>/i.exec(panel)
    let signals: Signal[] | null = null
    if (head) {
      const block = text(panelEnd(panel.slice(head.index! + head[0].length))).split(/Considering these developments/i)[0]!.trim()
      signals = /^No Tropical Cyclone Wind Signals?\.?$/i.test(block) ? [] : parseSignals(block)
    }
    if (!name || !issued || !signals) { errors++; return }
    const where = /Location of Eye\/center\s+(.*?)\s+Movement\b/i.exec(t)?.[1] ?? ''
    rows.push({ kind: 'tropical_cyclone', title: `${name} - ${decodeHeader(header)}`.slice(0, 200), issued_at: issued, areas: where.slice(0, 400), signals, source_url: BULLETIN_URL })
  })
  return { rows, errors }
}
/** The rest of the .panel that holds the heading: up to the div that closes it, so later panels (other warnings, archive) are never read as signals. */
function panelEnd(rest: string): string {
  let depth = 1
  for (const m of rest.matchAll(/<(\/?)div\b/gi)) {
    depth += m[1] ? -1 : 1
    if (!depth) return rest.slice(0, m.index!)
  }
  return rest
}
const decodeHeader = (h: string | undefined) => text(h ?? '') || 'Tropical Cyclone Bulletin'

/** The weather advisory page: the sentence "no Weather Advisory issued" = zero rows; any other text = one row holding that text (cut to 1500 characters). Null = not the advisory page. */
export function parseAdvisory(html: unknown): Parsed | null {
  if (typeof html !== 'string') return null
  const at = html.indexOf('weekly-content-adv')
  if (at < 0 || !html.includes('id="weather-advisory"')) return null
  const start = html.indexOf('>', at) + 1 // past the tag, so its attributes are not text
  const end = html.indexOf('We always find ways', start)
  const t = text(html.slice(start, end > start ? end : start + 8000))
  if (/\bno Weather Advisory\b[^.]*\bissued\b/i.test(t)) return { rows: [], errors: 0 }
  if (!t) return { rows: [], errors: 1 } // empty body is not "nothing issued"
  const title = (/<(?:strong|b|h[1-6])\b[^>]*>([\s\S]*?)<\/(?:strong|b|h[1-6])>/i.exec(html.slice(start, end > start ? end : start + 8000))?.[1] ?? '')
  return { rows: [{ kind: 'advisory', title: (text(title) || t).slice(0, 160), issued_at: issuedAt(t), areas: t.slice(0, 1500), signals: [], source_url: ADVISORY_URL }], errors: 0 }
}

/** The home page "Active Warnings" block. Cyclone labels are skipped (the bulletin page is the authority for them); rainfall and thunderstorm labels become `rainfall`, anything else `advisory`. Null = block not found. */
export function parseHome(html: unknown): Parsed | null {
  if (typeof html !== 'string') return null
  const start = html.indexOf('class="active-alerts"')
  if (start < 0) return null
  const stop = html.indexOf('id="news-media"', start)
  const block = html.slice(start, stop > start ? stop : start + 8000)
  const seen = new Set<string>()
  const rows: WarningRow[] = []
  for (const m of block.matchAll(/<h6 class="active-type">\s*<b>([^<]+)<\/b>/g)) {
    const title = text(m[1]!).slice(0, 160)
    if (!title || seen.has(title) || /tropical cyclone/i.test(title)) continue
    seen.add(title)
    rows.push({ kind: /rainfall|thunderstorm/i.test(title) ? 'rainfall' : 'advisory', title, issued_at: null, areas: '', signals: [], source_url: HOME_URL })
  }
  return { rows, errors: 0 }
}

const clip = (t: string, n: number) => (t.length > n ? t.slice(0, n - 1).trimEnd() + '…' : t);
const slug = (t: string) => t.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 60);
const mentions = (t: string) => ZONE_AREAS.cascade.some((a) => t.toLowerCase().includes(a));
const BULLETIN_TTL_MS = 3 * 3_600_000; // rows are refreshed on each read; a row that is not refreshed ends by itself
const DO_NOW = 'Follow your local DRRMO and the PAGASA bulletin.';
const ATTR = 'Source: PAGASA web page. Not the CAP feed.';

/** Hazard rows from one parsed page, for the unit zone only.
 *  Cyclone page: a wind signal row only when a signal area names the zone (the highest signal wins). Advisory page: only when the text names the zone.
 *  Home page: rainfall and thunderstorm labels have no area, so the row has level null (unknown is not urgent). */
export function bulletinRows(page: 'bulletin' | 'advisory' | 'home', parsed: Parsed, now: number): AlertRow[] {
  const expires = new Date(now + BULLETIN_TTL_MS).toISOString();
  const out: AlertRow[] = [];
  for (const r of parsed.rows) {
    const issued = r.issued_at ?? new Date(now).toISOString();
    const base = { source: 'PAGASA web', source_url: r.source_url, issued_at: issued, when_text: phTime(Date.parse(issued)), lat: null, lon: null, distance_km: null, expires_at: expires };
    if (page === 'bulletin') {
      const hit = r.signals.find((s) => mentions(s.areas)); // signals are sorted highest first
      if (!hit) continue;
      out.push({ ...base, id: `bulletin-tcws-${slug(r.title)}-cascade`, kind: 'tcws', level: `Signal No. ${hit.level}`, title: `Wind Signal No. ${hit.level}: ${r.title}`, what: clip(hit.areas, 400), where_text: clip(hit.areas, 400), do_now: DO_NOW, bulletin: `${r.title}\nSignal ${hit.level}: ${hit.areas}\n${ATTR}` });
    } else if (page === 'advisory') {
      if (!mentions(r.areas)) continue;
      out.push({ ...base, id: `bulletin-advisory-${slug(r.title)}`, kind: 'advisory', level: null, title: r.title, what: clip(r.areas, 400), where_text: 'Area named in the advisory', do_now: DO_NOW, bulletin: `${r.areas}\n${ATTR}` });
    } else {
      out.push({ ...base, id: `bulletin-home-${slug(r.title)}`, kind: r.kind === 'rainfall' ? 'rainfall' : 'advisory', level: null, title: r.title, what: r.title, where_text: 'Area not given on the PAGASA home page', do_now: DO_NOW, bulletin: `${r.title}\n${ATTR}` });
    }
  }
  return out;
}
