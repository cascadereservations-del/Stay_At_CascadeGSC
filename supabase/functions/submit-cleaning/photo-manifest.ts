// Round 6 set A (owner approval 2026-12-22, "Build both"): the photo list saved with a cleaning report at submit.
// Before: the report screen listed every file in the session's photo folder, so retakes and double uploads after a slow
// connection counted too (a review saw 22 photos sent but 24 in the folder), and nothing said which photo was what.
// After: submit saves this list in cleaning_sessions.photo_manifest, and cleaning_report_v1 reads it: the photos the cleaner
// sent, by group, what the checklist expected, and what never came. Each path is counted once, whatever the payload repeats.
// The expected counts are the checklist's own gates (checklist/index.html: PRECLEAN 5, AFTERCLEAN 5, MIDSTAY 4, two named
// kitchen slots on a turnover or deep clean, two meter photos unless the cleaner declared a skip, emergency 2 in all).
// Pure: no I/O, so it is tested without Deno.serve.

import type { PhotoEntry } from './photos.ts';

export interface ManifestPhoto { path: string; label: string }
export interface ManifestGroup { key: string; name: string; expected: number | null; photos: ManifestPhoto[]; missing: string[] }
export interface PhotoManifest { v: 1; expected: number | null; sent: number; groups: ManifestGroup[] }

// The checklist's two named kitchen slots ride in the file name (kitchen_k_utensils_<date>_<time>.jpg).
const KITCHEN_SLOTS: { id: string; label: string }[] = [
  { id: 'k_utensils', label: 'Kitchen utensils' },
  { id: 'k_cookware', label: 'Plates and cookware' },
];
const METERS: { match: RegExp; label: string }[] = [
  { match: /electric/i, label: 'Electric meter' },
  { match: /water/i, label: 'Water meter' },
];

const ORDER: { key: string; name: string }[] = [
  { key: 'before', name: 'Before cleaning' },
  { key: 'bedroom', name: 'Bedroom' },
  { key: 'kitchen', name: 'Kitchen' },
  { key: 'after', name: 'After cleaning' },
  { key: 'other', name: 'Other photos' },
  { key: 'problems', name: 'Problems' },
  { key: 'meters', name: 'Meters' },
];

function groupOf(payloadKey: string): string {
  if (payloadKey === 'section_preclean' || payloadKey === 'section_condition') return 'before';
  if (payloadKey === 'section_bedroom') return 'bedroom';
  if (payloadKey === 'section_kitchen') return 'kitchen';
  if (payloadKey === 'section_afterclean') return 'after';
  if (payloadKey === 'section_meter') return 'meters';
  if (payloadKey.startsWith('issue_')) return 'problems';
  return 'other';
}

function expectedFor(key: string, cleaningType: string, meterSkipped: boolean): number | null {
  if (cleaningType === 'emergency') return null;
  if (cleaningType === 'mid_stay') return key === 'before' || key === 'after' ? 4 : null;
  if (key === 'before' || key === 'after') return 5;
  if (key === 'kitchen') return cleaningType === 'turnover' || cleaningType === 'deep_clean' ? 2 : null;
  if (key === 'meters') return meterSkipped ? null : 2;
  return null;
}

/** The photo list of one submission. `photos` is the payload's photo map after the scope check. */
export function buildPhotoManifest(
  photos: Record<string, PhotoEntry[]> | undefined,
  cleaningType: string,
  meterSkipped: boolean,
): PhotoManifest {
  const seen = new Set<string>();
  const byGroup = new Map<string, { path: string; name: string; payloadKey: string }[]>();
  // The payload key order is the checklist's; the condition photo leads the Before group.
  const keys = Object.keys(photos ?? {}).sort((a, b) => (a === 'section_condition' ? -1 : b === 'section_condition' ? 1 : 0));
  for (const payloadKey of keys) {
    const list = Array.isArray(photos?.[payloadKey]) ? photos![payloadKey] : [];
    for (const p of list) {
      const path = String(p?.fileId ?? '').trim();
      if (!path || seen.has(path)) continue;   // a double upload or a repeated entry counts once
      seen.add(path);
      const g = groupOf(payloadKey);
      if (!byGroup.has(g)) byGroup.set(g, []);
      byGroup.get(g)!.push({ path, name: String(p?.name ?? path.split('/').pop() ?? ''), payloadKey });
    }
  }

  const groups: ManifestGroup[] = [];
  let expectedTotal: number | null = cleaningType === 'emergency' ? 2 : null;
  for (const { key, name } of ORDER) {
    const items = byGroup.get(key) ?? [];
    const expected = expectedFor(key, cleaningType, meterSkipped);
    if (expected !== null) expectedTotal = (expectedTotal ?? 0) + expected;
    if (!items.length && !expected) continue;

    const out: ManifestPhoto[] = [];
    const missing: string[] = [];
    if (key === 'kitchen') {
      const taken = new Set<string>();
      let n = 0;
      for (const it of items) {
        const slot = KITCHEN_SLOTS.find((s) => it.name.includes(s.id) && !taken.has(s.id));
        if (slot) taken.add(slot.id);
        out.push({ path: it.path, label: slot ? slot.label : `Kitchen ${++n}` });
      }
      // A photo without a slot name still fills a slot, as the checklist counts it.
      let loose = items.length - taken.size;
      for (const s of KITCHEN_SLOTS.slice(0, expected ?? 0)) {
        if (taken.has(s.id)) continue;
        if (loose > 0) { loose--; continue; }
        missing.push(s.label);
      }
    } else if (key === 'meters') {
      const taken = new Set<string>();
      let n = 0;
      for (const it of items) {
        const m = METERS.find((x) => x.match.test(it.name) && !taken.has(x.label));
        if (m) taken.add(m.label);
        out.push({ path: it.path, label: m ? m.label : `Meter ${++n}` });
      }
      let loose = items.length - taken.size;
      for (const m of METERS.slice(0, expected ?? 0)) {
        if (taken.has(m.label)) continue;
        if (loose > 0) { loose--; continue; }
        missing.push(m.label);
      }
    } else {
      let n = 0;
      for (const it of items) {
        const label = it.payloadKey === 'section_condition' ? 'Unit condition'
          : key === 'before' ? `Before ${++n}` : key === 'after' ? `After ${++n}` : key === 'problems' ? `Problem ${++n}`
          : key === 'bedroom' ? `Bedroom ${++n}` : `Photo ${++n}`;
        out.push({ path: it.path, label });
      }
      // The condition photo is not one of the before-cleaning photos the checklist counts.
      const counted = items.filter((it) => it.payloadKey !== 'section_condition').length;
      const word = key === 'before' ? 'Before cleaning photo' : key === 'after' ? 'After cleaning photo' : `${name} photo`;
      for (let i = counted; i < (expected ?? 0); i++) missing.push(word);
    }
    groups.push({ key, name, expected, photos: out, missing });
  }
  return { v: 1, expected: expectedTotal, sent: seen.size, groups };
}
