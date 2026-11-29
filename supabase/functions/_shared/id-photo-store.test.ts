import { assert, assertEquals } from 'jsr:@std/assert@1';
import { ID_PHOTO_MAX_BYTES, prepareIdPhoto, storeIdPhoto } from './id-photo-store.ts';

const JPEG = Uint8Array.from([0xff, 0xd8, 0xff, 0xe0, 0, 4, 0x4a, 0x46, 0xff, 0xda, 0, 2, 1, 2, 3, 0xff, 0xd9]);
const PNG = Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82]); // signature + empty IEND chunk
function rig(over: { upload?: string | null; link?: string | null } = {}) {
  const rec = { uploads: [] as string[], removed: [] as string[], linked: [] as Array<[string, unknown]> };
  return { rec, args: {
    companionId: 'comp-1', uuid: () => 'uuid-1',
    upload: (p: string) => { rec.uploads.push(p); return Promise.resolve(over.upload ?? null); },
    remove: (p: string) => { rec.removed.push(p); return Promise.resolve(); },
    link: (p: string, t: unknown) => { rec.linked.push([p, t]); return Promise.resolve(over.link ?? null); },
  } };
}

Deno.test('stores under <companion>/<uuid>.<ext> and links with the id type', async () => {
  const { rec, args } = rig();
  const r = await storeIdPhoto({ ...args, bytes: JPEG, idType: 'passport' });
  assertEquals(r, { ok: true, path: 'comp-1/uuid-1.jpg' });
  assertEquals(rec.uploads, ['comp-1/uuid-1.jpg']);
  assertEquals(rec.linked, [['comp-1/uuid-1.jpg', 'passport']]);
  assertEquals(rec.removed, []);
});

Deno.test('a PNG keeps its own extension', async () => {
  const { args } = rig();
  assertEquals(await storeIdPhoto({ ...args, bytes: PNG }), { ok: true, path: 'comp-1/uuid-1.png' });
});

Deno.test('a failed link removes the uploaded object and returns the link code', async () => {
  const { rec, args } = rig({ link: 'denied' });
  assertEquals(await storeIdPhoto({ ...args, bytes: JPEG }), { ok: false, reason: 'denied' });
  assertEquals(rec.removed, ['comp-1/uuid-1.jpg']);
});

Deno.test('a failed upload links nothing and removes nothing', async () => {
  const { rec, args } = rig({ upload: 'boom' });
  assertEquals(await storeIdPhoto({ ...args, bytes: JPEG }), { ok: false, reason: 'upload_failed' });
  assertEquals([rec.linked.length, rec.removed.length], [0, 0]);
});

Deno.test('bad magic bytes are refused before any write', async () => {
  const { rec, args } = rig();
  assertEquals(await storeIdPhoto({ ...args, bytes: Uint8Array.from([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]) }), { ok: false, reason: 'bad_image' });
  assertEquals(await storeIdPhoto({ ...args, bytes: new Uint8Array(0) }), { ok: false, reason: 'bad_image' });
  assertEquals(await storeIdPhoto({ ...args }), { ok: false, reason: 'bad_image' });
  assertEquals([rec.uploads.length, rec.linked.length], [0, 0]);
});

Deno.test('more than 4 MB is refused before any write', async () => {
  const { rec, args } = rig();
  const big = new Uint8Array(ID_PHOTO_MAX_BYTES + 1); big.set(JPEG);
  assertEquals(await storeIdPhoto({ ...args, bytes: big }), { ok: false, reason: 'image_too_large' });
  assertEquals(rec.uploads.length, 0);
  assert(typeof prepareIdPhoto(JPEG) !== 'string');
});

Deno.test('prepared bytes are used as given (no second strip)', async () => {
  const { rec, args } = rig();
  const prepared = prepareIdPhoto(JPEG);
  assert(typeof prepared !== 'string');
  assertEquals((await storeIdPhoto({ ...args, prepared })).ok, true);
  assertEquals(rec.uploads.length, 1);
});
