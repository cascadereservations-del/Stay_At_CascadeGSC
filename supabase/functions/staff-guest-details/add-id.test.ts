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

const OWN_COMP = { id: CID, name: 'ana  MARIA reyes', hasPhoto: true, idType: 'other' };
const WITH_OWN: OnFile = { ...GUEST, companions: [{ id: '44444444-4444-4444-8444-444444444444', name: 'Ben Cruz', hasPhoto: false }, OWN_COMP] };
const setT = (target: unknown, id_type: unknown, extra: Record<string, unknown> = {}) => ({ action: 'set_id_type', guest_id: GID, target, id_type, ...extra });
const E = (code: string): RpcOut => ({ data: null, error: { code, message: 'x' } });

Deno.test('set_id_type own also updates the matching own companion row, and no other row', async () => {
  const { deps, rec } = rig(WITH_OWN);
  const res = await handle(post(setT('own', 'passport')), deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, target: 'own', id_type: 'passport' });
  assertEquals(rec.profile, [[{ id_type: 'passport' }, 3]]);
  assertEquals(rec.companions, [[CID, { id_type: 'passport' }]]);
});

Deno.test('set_id_type own with no matching companion writes the profile only', async () => {
  const { deps, rec } = rig();
  assertEquals((await handle(post(setT('own', 'passport')), deps)).status, 200);
  assertEquals(rec.companions, []);
});

Deno.test('set_id_type own: companion write failure after the profile save is 207 with a per-part list', async () => {
  const { deps, rec } = rig(WITH_OWN, { saveCompanion: () => Promise.resolve(E('XX000')) });
  const res = await handle(post(setT('own', 'passport')), deps);
  assertEquals(res.status, 207);
  assertEquals(await res.json(), { ok: false, saved: [{ what: 'profile', ok: true }, { what: 'companion', ok: false, reason: 'save_failed' }] });
  assertEquals(rec.profile.length, 1);
});

Deno.test('set_id_type own: profile failure writes no companion', async () => {
  const { deps, rec } = rig(WITH_OWN, { saveProfile: () => Promise.resolve(E('40001')) });
  assertEquals((await handle(post(setT('own', 'passport')), deps)).status, 409);
  assertEquals(rec.companions, []);
});

Deno.test('set_id_type: changed (40001) is 409 and denied (42501) is 403, for own and companion', async () => {
  for (const [code, status, error] of [['40001', 409, 'changed'], ['42501', 403, 'denied'], ['XX000', 500, 'save_failed']] as const) {
    for (const target of ['own', { companion_id: CID }]) {
      const { deps } = rig(GUEST, { saveProfile: () => Promise.resolve(E(code)), saveCompanion: () => Promise.resolve(E(code)) });
      const res = await handle(post(setT(target, 'passport')), deps);
      assertEquals(res.status, status);
      assertEquals((await res.json()).error, error);
    }
  }
});

Deno.test('set_id_type accepts other, national_id and drivers_license', async () => {
  for (const id_type of ['other', 'national_id', 'drivers_license']) {
    const { deps, rec } = rig();
    const res = await handle(post(setT({ companion_id: CID }, id_type)), deps);
    assertEquals(res.status, 200);
    assertEquals(rec.companions, [[CID, { id_type }]]);
  }
});

Deno.test('set_id_type reason: specific default, a sent reason is kept, a bad one is 400', async () => {
  const seen: string[] = [];
  const spy = { saveProfile: (_g: string, _p: Record<string, unknown>, _v: number | null, r: string) => { seen.push(r); return Promise.resolve({ data: { ok: true }, error: null } as RpcOut); } };
  let { deps } = rig(GUEST, spy);
  await handle(post(setT('own', 'passport')), deps);
  await handle(post(setT('own', 'passport', { reason: 'typo fix' })), deps);
  assertEquals(seen, ['staff app: ID type changed', 'typo fix']);
  assertEquals((await handle(post(setT('own', 'passport', { reason: 'x' })), deps)).status, 400);
});

Deno.test('add_id by name is exact: "Maria Santos" is not the guest "Maria Clara Santos"', async () => {
  const { deps, rec } = rig({ ...GUEST, name: 'Maria Clara Santos', companions: [] });
  const j = await (await handle(post(add({ target: { name: 'Maria Santos' }, id_type: 'passport' })), deps)).json();
  assertEquals(rec.companions.filter(([id]) => id === null), [[null, { name: 'Maria Santos' }]]);
  assertEquals(j.companion_id, 'c-new-1');
  assertEquals(rec.profile, [[{ id_on_file: true }, 3]]); // not own: no id_type on the profile
});

Deno.test('add_id by name is exact: "Ana Reyes" does not reuse companion "Ana Reyes Cruz"', async () => {
  const guest = { ...GUEST, companions: [{ id: CID, name: 'Ana Reyes Cruz', hasPhoto: false }, { id: '55555555-5555-4555-8555-555555555555', name: 'Ana Reyes', hasPhoto: false }] };
  let r = rig(guest);
  assertEquals((await (await handle(post(add({ target: { name: 'Ana Reyes' } })), r.deps)).json()).companion_id, '55555555-5555-4555-8555-555555555555');
  r = rig({ ...guest, companions: [guest.companions[0]] });
  const j = await (await handle(post(add({ target: { name: 'Ana Reyes' } })), r.deps)).json();
  assertEquals(r.rec.companions.filter(([id]) => id === null), [[null, { name: 'Ana Reyes' }]]);
  assertEquals(j.companion_id, 'c-new-1');
});

Deno.test('add_id by exact own name (case/space-insensitive) is the guest own row', async () => {
  const { deps, rec } = rig(GUEST);
  await handle(post(add({ target: { name: ' ana  MARIA reyes' }, id_type: 'passport' })), deps);
  assertEquals(rec.profile, [[{ id_on_file: true, id_type: 'passport' }, 3]]);
});
