// node --experimental-strip-types --test supabase/functions/submit-cleaning/photo-manifest.test.ts
// (or: deno test --no-check supabase/functions/submit-cleaning/photo-manifest.test.ts; node:test runs under Deno 2 too)
// Round 6 set A: the photo list saved with a report at submit (photo-manifest.ts).
import test from 'node:test';
import assert from 'node:assert/strict';
import { buildPhotoManifest } from './photo-manifest.ts';

const P = 'b1/u1/s1/';
const ph = (name: string) => ({ name, fileId: P + name, url: 'https://x.invalid/' + name });
const many = (prefix: string, n: number) => Array.from({ length: n }, (_, i) => ph(`${prefix}_${i + 1}.jpg`));
const group = (m: ReturnType<typeof buildPhotoManifest>, key: string) => m.groups.find((g) => g.key === key);

test('a full turnover: every group, in order, nothing missing', () => {
  const m = buildPhotoManifest({
    section_meter: [ph('electric_meter_2026-12-22_1.jpg'), ph('water_meter_2026-12-22_2.jpg')],
    section_condition: [ph('condition_2026-12-22_1.jpg')],
    section_bedroom: many('bedroom', 3),
    section_kitchen: [ph('kitchen_k_utensils_2026-12-22_1.jpg'), ph('kitchen_k_cookware_2026-12-22_2.jpg')],
    section_preclean: many('preclean', 5),
    section_afterclean: many('afterclean', 6),
    issue_check_3_1: [ph('issue_check_3_1_1.jpg')],
  }, 'turnover', false);
  assert.deepEqual(m.groups.map((g) => g.key), ['before', 'bedroom', 'kitchen', 'after', 'problems', 'meters']);
  assert.equal(m.sent, 20);
  assert.equal(m.expected, 14); // 5 before + 2 kitchen + 5 after + 2 meters
  assert.deepEqual(m.groups.flatMap((g) => g.missing), []);
  const before = group(m, 'before')!;
  assert.equal(before.photos[0].label, 'Unit condition');
  assert.equal(before.photos[1].label, 'Before 1');
  assert.equal(before.expected, 5);
  assert.deepEqual(group(m, 'kitchen')!.photos.map((p) => p.label), ['Kitchen utensils', 'Plates and cookware']);
  assert.deepEqual(group(m, 'meters')!.photos.map((p) => p.label), ['Electric meter', 'Water meter']);
  assert.equal(group(m, 'bedroom')!.expected, null);
  assert.equal(group(m, 'problems')!.photos[0].path, P + 'issue_check_3_1_1.jpg');
});

test('a repeated path counts once (double upload, the same photo under two keys)', () => {
  const dup = ph('preclean_1.jpg');
  const m = buildPhotoManifest({ section_preclean: [dup, dup, ...many('preclean_x', 4)], section_afterclean: [dup] }, 'turnover', false);
  assert.equal(m.sent, 5);
  assert.equal(group(m, 'before')!.photos.length, 5);
  assert.equal(group(m, 'after')!.photos.length, 0);
  assert.equal(group(m, 'after')!.missing.length, 5);
});

test('what never came is listed by name: water meter, a kitchen slot, after-cleaning photos', () => {
  const m = buildPhotoManifest({
    section_meter: [ph('electric_meter_1.jpg')],
    section_kitchen: [ph('kitchen_k_utensils_1.jpg')],
    section_preclean: many('preclean', 5),
    section_afterclean: many('afterclean', 3),
  }, 'deep_clean', false);
  assert.deepEqual(group(m, 'meters')!.missing, ['Water meter']);
  assert.deepEqual(group(m, 'kitchen')!.missing, ['Plates and cookware']);
  assert.deepEqual(group(m, 'after')!.missing, ['After cleaning photo', 'After cleaning photo']);
  assert.equal(m.sent, 10);
  assert.equal(m.expected, 14);
});

test('a kitchen photo without a slot name still fills a slot', () => {
  const m = buildPhotoManifest({ section_kitchen: [ph('kitchen_2026_1.jpg'), ph('kitchen_k_cookware_2.jpg')] }, 'turnover', false);
  assert.deepEqual(group(m, 'kitchen')!.missing, []);
  assert.deepEqual(group(m, 'kitchen')!.photos.map((p) => p.label), ['Kitchen 1', 'Plates and cookware']);
});

test('a declared meter skip expects no meter photo; a mid-stay expects 4 + 4 and no meters or kitchen', () => {
  const skip = buildPhotoManifest({ section_preclean: many('p', 5), section_afterclean: many('a', 5) }, 'turnover', true);
  assert.equal(group(skip, 'meters'), undefined);
  assert.equal(skip.expected, 12);
  const mid = buildPhotoManifest({ section_preclean: many('p', 4), section_afterclean: many('a', 2) }, 'mid_stay', false);
  assert.equal(mid.expected, 8);
  assert.deepEqual(mid.groups.map((g) => g.key), ['before', 'after']);
  assert.equal(group(mid, 'after')!.missing.length, 2);
});

test('an emergency expects 2 photos in all and no group of its own', () => {
  const m = buildPhotoManifest({ issue_x: [ph('issue_x_1.jpg')] }, 'emergency', false);
  assert.equal(m.expected, 2);
  assert.equal(m.sent, 1);
  assert.deepEqual(m.groups.map((g) => [g.key, g.expected]), [['problems', null]]);
});

test('no photos at all and entries without a storage path', () => {
  const m = buildPhotoManifest(undefined, 'turnover', false);
  assert.equal(m.sent, 0);
  assert.equal(m.groups.flatMap((g) => g.missing).length, 14);
  const n = buildPhotoManifest({ section_bedroom: [{ name: 'x.jpg' }, { fileId: '  ' }] }, 'other', false);
  assert.equal(n.sent, 0);
  assert.equal(group(n, 'bedroom'), undefined);
});
