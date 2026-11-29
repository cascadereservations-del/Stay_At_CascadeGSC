import { assertEquals } from 'jsr:@std/assert@1';
import { FEATURES, handle, type Deps, type OnFile, type Ops, type RpcOut } from './logic.ts';

const JPEG = Uint8Array.from([0xff, 0xd8, 0xff, 0xe0, 0, 4, 0x4a, 0x46, 0xff, 0xda, 0, 2, 1, 2, 3, 0xff, 0xd9]);
const b64 = (b: Uint8Array) => { let s = ''; for (let i = 0; i < b.length; i += 8192) s += String.fromCharCode(...b.subarray(i, i + 8192)); return btoa(s); };
const IMG = { base64: b64(JPEG), mime: 'image/jpeg' };
const GID = '11111111-1111-4111-8111-111111111111';
const CID = '22222222-2222-4222-8222-222222222222';
const GUEST: OnFile = { guestId: GID, name: 'Ana Maria Reyes', email: null, phone: null, idOnFile: false, idType: null, version: 3,
  companions: [{ id: CID, name: 'Ben Cruz', hasPhoto: false }] };

function rig(guest: OnFile = GUEST, opsOver: Partial<Ops> = {}) {
  const rec = { profile: [] as Array<[Record<string, unknown>, number | null]>, companions: [] as Array<[string | null, Record<string, unknown>]>,
    uploads: [] as string[], removed: [] as string[], reads: 0, recent: 0, logs: [] as string[] };
  const ok = (data: unknown): RpcOut => ({ data, error: null });
  const ops: Ops = {
    loadGuest: () => Promise.resolve(guest),
    saveProfile: (_g, patch, v) => { rec.profile.push([patch, v]); return Promise.resolve(ok({ ok: true })); },
    saveCompanion: (_g, cid, patch) => { rec.companions.push([cid, patch]); return Promise.resolve(ok({ ok: true, id: cid ?? 'c-new-1' })); },
    setEmail: () => Promise.resolve(null),
    upload: (p) => { rec.uploads.push(p); return Promise.resolve(null); },
    remove: (p) => { rec.removed.push(p); return Promise.resolve(); },
    canManage: () => Promise.resolve(true),
    ...opsOver,
  };
  const deps: Deps = {
    authenticate: () => Promise.resolve({ ok: true, ops }),
    stay: () => Promise.resolve(null),
    guestProperty: () => Promise.resolve('p1'),
    recentReads: () => { rec.recent++; return Promise.resolve(0); },
    readImage: () => { rec.reads++; return Promise.resolve('{"kind":"other"}'); },
    readText: () => { rec.reads++; return Promise.resolve('{"kind":"other"}'); },
    uuid: () => '11111111-2222-3333-4444-555555555555',
    log: (l) => rec.logs.push(l),
  };
  return { deps, rec };
}
const post = (body: unknown) => new Request('https://x.test/staff-guest-details', {
  method: 'POST', headers: { 'content-type': 'application/json', authorization: 'Bearer staff.jwt' }, body: JSON.stringify(body),
});
const add = (extra: Record<string, unknown>) => ({ action: 'add_id', guest_id: GID, image: IMG, ...extra });

Deno.test('add_id is advertised in features', () => { assertEquals(FEATURES.add_id, true); });

Deno.test('add_id own: a one-letter stored guest name works, named from the record, no read', async () => {
  const guest = { ...GUEST, name: 'X', companions: [] };
  const { deps, rec } = rig(guest);
  const res = await handle(post(add({ target: 'own', id_type: 'passport', name: 'client sent name' })), deps);
  assertEquals(res.status, 200);
  const j = await res.json();
  assertEquals(j.ok, true);
  assertEquals(j.companion_id, 'c-new-1');
  assertEquals(j.saved, [{ what: 'id_photo', ok: true }, { what: 'profile', ok: true }]);
  assertEquals(rec.companions[0], [null, { name: 'X' }]); // the record's name, never the client's
  assertEquals(rec.companions[1], ['c-new-1', { id_photo_path: 'c-new-1/11111111-2222-3333-4444-555555555555.jpg', id_type: 'passport' }]);
  assertEquals(rec.profile, [[{ id_on_file: true, id_type: 'passport' }, 3]]);
  assertEquals([rec.reads, rec.recent], [0, 0]); // readImage never called; the hourly read count is not even consulted
});

Deno.test('add_id own reuses the companion row already named as the guest', async () => {
  const guest = { ...GUEST, idOnFile: true, companions: [{ id: CID, name: 'ana maria  reyes', hasPhoto: true }] };
  const { deps, rec } = rig(guest);
  const j = await (await handle(post(add({ target: 'own' })), deps)).json();
  assertEquals(j.companion_id, CID);
  assertEquals(rec.companions.length, 1);
  assertEquals(rec.companions[0][0], CID);
  assertEquals(rec.profile, []); // flag already set, no type sent: nothing to write
});

Deno.test('add_id by name creates exactly one person and stores the photo', async () => {
  const { deps, rec } = rig();
  const res = await handle(post(add({ target: { name: 'Carla Dizon' }, id_type: 'national_id' })), deps);
  const j = await res.json();
  assertEquals(res.status, 200);
  assertEquals(rec.companions.filter(([id]) => id === null), [[null, { name: 'Carla Dizon' }]]);
  assertEquals(rec.uploads.length, 1);
  assertEquals(j.companion_id, 'c-new-1');
  assertEquals(rec.profile, [[{ id_on_file: true }, 3]]); // a companion's type is not the guest's type
  assertEquals(rec.reads, 0);
});

Deno.test('add_id by name of an existing companion creates nobody', async () => {
  const { deps, rec } = rig();
  const j = await (await handle(post(add({ target: { name: 'Ben Cruz' } })), deps)).json();
  assertEquals(j.companion_id, CID);
  assertEquals(rec.companions.filter(([id]) => id === null).length, 0);
});

Deno.test('add_id by a bad name is refused before any write', async () => {
  const { deps, rec } = rig();
  const res = await handle(post(add({ target: { name: 'P1234567 ANA' } })), deps);
  assertEquals(res.status, 400);
  assertEquals([rec.companions.length, rec.uploads.length], [0, 0]);
});

Deno.test('add_id companion_id behaves like replace_id and 404s for a stranger', async () => {
  const a = rig(), b = rig();
  const viaAdd = await handle(post(add({ target: { companion_id: CID }, id_type: 'passport' })), a.deps);
  const viaReplace = await handle(post({ action: 'replace_id', guest_id: GID, companion_id: CID, image: IMG, id_type: 'passport' }), b.deps);
  const { companion_id, ...addBody } = await viaAdd.json();
  assertEquals(companion_id, CID);
  assertEquals(addBody, await viaReplace.json());
  assertEquals(a.rec.companions, b.rec.companions);
  assertEquals(a.rec.profile, b.rec.profile);
  const stranger = await handle(post(add({ target: { companion_id: '33333333-3333-4333-8333-333333333333' } })), rig().deps);
  assertEquals(stranger.status, 404);
});

Deno.test('add_id: a failed link removes the uploaded object', async () => {
  const { deps, rec } = rig(GUEST, {
    saveCompanion: (_g, cid, patch) => { rec.companions.push([cid, patch]); return Promise.resolve(cid && 'id_photo_path' in patch ? { data: null, error: { message: 'x', code: '42501' } } : { data: { id: cid ?? 'c-new-1' }, error: null }); },
  });
  const res = await handle(post(add({ target: { companion_id: CID } })), deps);
  assertEquals(res.status, 207);
  const j = await res.json();
  assertEquals(j.saved, [{ what: 'id_photo', ok: false, reason: 'denied' }]);
  assertEquals(rec.removed, rec.uploads);
  assertEquals(rec.uploads.length, 1);
  assertEquals(rec.profile, []); // the flag is not set for a photo that is not kept
});

Deno.test('add_id: bad magic bytes and over 4 MB are refused; nothing is written', async () => {
  const bad = rig();
  const r1 = await handle(post(add({ target: 'own', image: { base64: b64(Uint8Array.from([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])), mime: 'image/jpeg' } })), bad.deps);
  assertEquals(r1.status, 400);
  assertEquals((await r1.json()).error, 'bad_image');
  const big = new Uint8Array(4_000_001); big.set(JPEG);
  const huge = rig();
  const r2 = await handle(post(add({ target: 'own', image: { base64: b64(big), mime: 'image/jpeg' } })), huge.deps);
  assertEquals(r2.status, 413);
  assertEquals([bad.rec.companions.length + bad.rec.uploads.length, huge.rec.companions.length + huge.rec.uploads.length], [0, 0]);
});

Deno.test('add_id: bad target and bad reason; logs hold codes only', async () => {
  const { deps, rec } = rig();
  assertEquals((await handle(post(add({ target: 'someone' })), deps)).status, 400);
  assertEquals((await handle(post(add({ target: 'own', reason: 'x' })), deps)).status, 400);
  assertEquals((await handle(post(add({ target: { name: 'Carla Dizon' } })), deps)).status, 200);
  const logs = rec.logs.join('\n');
  assertEquals(/Carla|Dizon|base64|Reyes/.test(logs), false);
});

Deno.test('context exposes companion id and id_type; set_id_type is advertised', async () => {
  const guest = { ...GUEST, companions: [{ id: CID, name: 'Ben Cruz', hasPhoto: true, idType: 'passport' }, { id: 'c2', name: 'Cy', hasPhoto: false }] };
  const { deps } = rig(guest);
  const j = await (await handle(post({ action: 'context', guest_id: GID }), deps)).json();
  assertEquals(j.on_file.companions, [{ id: CID, name: 'Ben Cruz', photo: true, id_type: 'passport' }, { id: 'c2', name: 'Cy', photo: false, id_type: null }]);
  assertEquals(j.features.set_id_type, true);
});

Deno.test('set_id_type own writes the profile id_type with the record version', async () => {
  const { deps, rec } = rig();
  const res = await handle(post({ action: 'set_id_type', guest_id: GID, target: 'own', id_type: 'passport' }), deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, target: 'own', id_type: 'passport' });
  assertEquals(rec.profile, [[{ id_type: 'passport' }, 3]]);
  assertEquals(rec.companions, []);
});

Deno.test('set_id_type companion writes through saveCompanion', async () => {
  const { deps, rec } = rig();
  const res = await handle(post({ action: 'set_id_type', guest_id: GID, target: { companion_id: CID }, id_type: 'drivers_license' }), deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, target: { companion_id: CID }, id_type: 'drivers_license' });
  assertEquals(rec.companions, [[CID, { id_type: 'drivers_license' }]]);
  assertEquals(rec.profile, []);
});

Deno.test('set_id_type: a companion of another guest is 404 and nothing is written', async () => {
  const { deps, rec } = rig();
  const res = await handle(post({ action: 'set_id_type', guest_id: GID, target: { companion_id: '33333333-3333-4333-8333-333333333333' }, id_type: 'passport' }), deps);
  assertEquals(res.status, 404);
  assertEquals([rec.companions, rec.profile], [[], []]);
});

Deno.test('set_id_type: unknown, empty, null and non-string id_type are 400; nothing is written', async () => {
  const { deps, rec } = rig();
  for (const id_type of ['banana', '', null, 5, undefined]) {
    const res = await handle(post({ action: 'set_id_type', guest_id: GID, target: 'own', id_type }), deps);
    assertEquals(res.status, 400);
    assertEquals((await res.json()).error, 'bad_id_type');
  }
  assertEquals((await handle(post({ action: 'set_id_type', guest_id: GID, target: 'x', id_type: 'passport' }), deps)).status, 400);
  assertEquals([rec.companions, rec.profile], [[], []]);
});
