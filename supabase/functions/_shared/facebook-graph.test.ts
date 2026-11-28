// deno test --no-check --no-lock -A supabase/functions/_shared/facebook-graph.test.ts
import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { downloadImage, guestImages, imageHostOk, participantName, withThumbs } from './facebook-graph.ts';

const json = (o: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(o), { status }));
const asF = (fn: unknown) => fn as typeof fetch;

Deno.test('participantName: full name of the participant whose id is the psid; statuses only on failure', async () => {
  const f = asF(() => json({ data: [{ participants: { data: [{ id: '999', name: 'The Page' }, { id: '12345678', name: '  Ana  Reyes ' }] } }] }));
  assertEquals(await participantName('12345678', 'tok', f), { name: 'Ana Reyes', status: 200 });
  assertEquals(await participantName('12345678', 'tok', asF(() => json({ error: {} }, 400))), { name: null, status: 400 });
  assertEquals(await participantName('12345678', 'tok', asF(() => json({ data: [] }))), { name: null, status: 200 });
  assertEquals(await participantName('12345678', 'tok', asF(() => Promise.reject(new Error('x')))), { name: null, status: null });
  assertEquals(await participantName('../x', 'tok'), { name: null, status: null }); // a bad psid never reaches the network
});

Deno.test('guestImages keeps only the guest own images on Meta hosts, newest first, honouring since', async () => {
  const data = [{ messages: { data: [
    { id: 'm1', created_time: '2026-11-28T01:00:00+0000', from: { id: '555555' }, attachments: { data: [{ image_data: { url: 'https://scontent.xx.fbcdn.net/a.jpg' } }] } },
    { id: 'm2', created_time: '2026-11-29T01:00:00+0000', from: { id: '555555' }, attachments: { data: [{ image_data: { url: 'https://evil.example.com/b.jpg' } }, { image_data: { url: 'https://cdn.fbsbx.com/c.png' } }] } },
    { id: 'm3', created_time: '2026-11-29T02:00:00+0000', from: { id: '699640026568720' }, attachments: { data: [{ image_data: { url: 'https://scontent.xx.fbcdn.net/page.jpg' } }] } },
  ] } }];
  const f = asF(() => json({ data }));
  const all = await guestImages('555555', 'tok', f);
  assertEquals(all.images.map((i) => i.id), ['m2.1', 'm1.0']);
  assertEquals((await guestImages('555555', 'tok', f, '2026-11-29T00:00:00+0000')).images.map((i) => i.id), ['m2.1']);
  assertEquals(await guestImages('555555', 'tok', asF(() => json({ error: { code: 10 } }, 403))), { ok: false, status: 403, images: [] });
});

Deno.test('imageHostOk and downloadImage refuse non-Meta hosts and oversize files', async () => {
  assertEquals(imageHostOk('https://scontent.fbcdn.net/x'), true);
  assertEquals(imageHostOk('http://scontent.fbcdn.net/x'), false);
  assertEquals(imageHostOk('https://fbcdn.net.evil.com/x'), false);
  assertEquals(await downloadImage('https://evil.example.com/x', asF(() => { throw new Error('must not fetch'); })), null);
  const ok = asF(() => Promise.resolve(new Response(new Uint8Array([1, 2, 3]), { headers: { 'content-type': 'image/jpeg; charset=x' } })));
  assertEquals(await downloadImage('https://scontent.fbcdn.net/x', ok), { bytes: new Uint8Array([1, 2, 3]), mime: 'image/jpeg' });
  const big = asF(() => Promise.resolve(new Response(new Uint8Array([1]), { headers: { 'content-length': '99999999' } })));
  assertEquals(await downloadImage('https://scontent.fbcdn.net/x', big), null);
});

Deno.test('guestImages keeps Meta preview_url only on Meta hosts; withThumbs makes capped data: previews and never returns a URL', async () => {
  const data = [{ messages: { data: [
    { id: 'm1', created_time: '2026-11-29T01:00:00+0000', from: { id: '555555' }, attachments: { data: [{ image_data: { url: 'https://scontent.xx.fbcdn.net/a.jpg', preview_url: 'https://scontent.xx.fbcdn.net/p.jpg' } }] } },
    { id: 'm2', created_time: '2026-11-28T01:00:00+0000', from: { id: '555555' }, attachments: { data: [{ image_data: { url: 'https://scontent.xx.fbcdn.net/b.jpg', preview_url: 'https://evil.example.com/p.jpg' } }] } },
  ] } }];
  const imgs = (await guestImages('555555', 'tok', asF(() => json({ data })))).images;
  assertEquals(imgs.map((i) => i.preview), ['https://scontent.xx.fbcdn.net/p.jpg', undefined]);
  const calls: Array<[string, unknown]> = [];
  const f = asF((u: string, o: { redirect?: string }) => { calls.push([u, o.redirect]); return Promise.resolve(new Response(new Uint8Array([1, 2, 3]), { headers: { 'content-type': 'image/jpeg' } })); });
  const out = await withThumbs(imgs, 12, f);
  assertEquals(out, [{ id: 'm1.0', at: '2026-11-29T01:00:00+0000', thumb: 'data:image/jpeg;base64,AQID' }, { id: 'm2.0', at: '2026-11-28T01:00:00+0000' }]);
  assertEquals(calls, [['https://scontent.xx.fbcdn.net/p.jpg', 'error']]);
  assert(!JSON.stringify(out).includes('http'));
  const big = asF(() => Promise.resolve(new Response(new Uint8Array(61 * 1024), { headers: { 'content-type': 'image/jpeg' } })));
  assertEquals((await withThumbs(imgs, 12, big))[0].thumb, undefined); // over 60 KB: left out
  const html = asF(() => Promise.resolve(new Response(new Uint8Array([1]), { headers: { 'content-type': 'text/html' } })));
  assertEquals((await withThumbs(imgs, 12, html))[0].thumb, undefined);
  assertEquals((await withThumbs(Array.from({ length: 20 }, (_, i) => ({ id: `m.${i}`, url: 'u', at: 't' })), 12, f)).length, 12);
});
