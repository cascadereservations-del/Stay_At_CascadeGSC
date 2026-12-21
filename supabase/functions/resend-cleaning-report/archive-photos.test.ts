// deno test resend-cleaning-report/archive-photos.test.ts  (run from supabase/functions)
import { assertEquals } from 'jsr:@std/assert@1';
import { drivePhotos } from './archive-photos.ts';

Deno.test('stored Drive files become driveFileId photos, grouped by their original section', () => {
  const p = drivePhotos([
    { section: 'meterPhotos', name: 'photo_1.jpg', fileId: 'A1', url: 'https://drive.google.com/file/d/A1/view' },
    { section: 'meterPhotos', name: 'photo_2.jpg', fileId: 'A2', url: 'https://drive.google.com/file/d/A2/view' },
    { section: 'section_afterclean', name: 'photo_1.jpg', fileId: 'B1', url: 'https://drive.google.com/file/d/B1/view' },
  ]);
  assertEquals(Object.keys(p ?? {}), ['meterPhotos', 'section_afterclean']);
  assertEquals(p?.meterPhotos.map((x) => x.driveFileId), ['A1', 'A2']);
});

Deno.test('no stored list (null, [], not an array) falls back to Storage', () => {
  assertEquals(drivePhotos(null), null);
  assertEquals(drivePhotos([]), null);
  assertEquals(drivePhotos({ fileId: 'A1' }), null);
});

Deno.test('entries without a file id are skipped; all-bad means fall back', () => {
  assertEquals(drivePhotos([{ section: 'x', name: 'n' }, null]), null);
});

import { carryMeterTags } from './archive-photos.ts';
Deno.test('carryMeterTags keeps taken_at and meter by position when meter counts match', () => {
  const old = [
    { section: 'section_meter', taken_at: '2026-10-22T01:00:00.000Z', meter: 'water' },
    { section: 'section_meter', taken_at: null },
    { section: 'section_afterclean', taken_at: 'ignored' },
  ];
  const next = [{ section: 'section_afterclean' }, { section: 'section_meter' }, { section: 'section_meter' }] as Record<string, unknown>[];
  const out = carryMeterTags(old, next as never) as Record<string, unknown>[];
  assertEquals(out[1], { section: 'section_meter', taken_at: '2026-10-22T01:00:00.000Z', meter: 'water' });
  assertEquals(out[2], { section: 'section_meter', taken_at: null });
  assertEquals('taken_at' in out[0], false);
});

Deno.test('carryMeterTags leaves the list alone on a count mismatch, no old list, or null', () => {
  const next = [{ section: 'section_meter' }];
  assertEquals(carryMeterTags([{ section: 'section_meter', taken_at: 'x' }, { section: 'section_meter' }], next as never), [{ section: 'section_meter' }]);
  assertEquals(carryMeterTags(null, next as never), [{ section: 'section_meter' }]);
  assertEquals(carryMeterTags([], null), null);
});

import { orderMeters } from './archive-photos.ts';
Deno.test('orderMeters: the Dec 19 2026 Storage list (water listed first, electric taken twice) gives electric then water', () => {
  const water = 'd33c90db-5528-48d8-ba68-8246d811cd97-water_meter_2026-12-19_1797685612611.jpg';
  const retake = 'e85a3d2c-17ea-4aa7-a5e0-e800ee608099-electric_meter_2026-12-19_1797685649448.jpg';
  const old = 'fa10c139-e34c-4dc5-ab80-88f9abbc5185-electric_meter_2026-12-19_1797685607523.jpg';
  for (const names of [[water, retake, old], [old, water, retake]]) {
    const out = orderMeters(names.map((name) => ({ name, url: '', fileId: name })));
    assertEquals(out.map((p) => p.name), [retake, water, old]);
    assertEquals(out.map((p) => p.meter), ['electric', 'water', 'electric']);
  }
});
Deno.test('orderMeters: Drive tags win over position; unlabelled photos keep their order; water alone keeps its label', () => {
  const drive = drivePhotos([
    { section: 'section_meter', name: 'photo_1.jpg', fileId: 'W', meter: 'water' },
    { section: 'section_meter', name: 'photo_2.jpg', fileId: 'E', meter: 'electric' },
  ])!;
  assertEquals(orderMeters(drive.section_meter).map((p) => [p.fileId, p.meter]), [['E', 'electric'], ['W', 'water']]);
  const plain = [{ name: 'photo_1.jpg', url: '' }, { name: 'photo_2.jpg', url: '' }];
  assertEquals(orderMeters(plain), plain);
  assertEquals(orderMeters([{ name: 'x-water_meter_a.jpg', url: '' }])[0].meter, 'water');
});
