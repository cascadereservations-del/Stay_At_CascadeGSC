// deno test --allow-env --allow-read supabase/functions/staff-alerts/   Made-up ids and phones only.
import { assert, assertEquals } from 'jsr:@std/assert@1';
import { type Deps, type Msg, type Push, type Report, runAlerts, type Sub, type Tick } from './run.ts';

const push = (to: string, ids: string[], o: Partial<Push> = {}): Push => ({ to, ids, title: 'Cascade Staff', body: 'Do now: A guest needs a person.', url: './#inbox', tag: `do-now-${to}-1`, urgent: true, ttl: 900, ...o });
const PHONES: Record<string, string[]> = { admins: ['a1', 'a2'], owner: ['o1'], everyone: ['a1', 'a2', 'o1', 'c1'], user: ['a2'] };
function fake(tick: Tick | null, o: Partial<Deps> = {}, report: Report | null = { ok: true, pushes: [], telegram: [] }) {
  const sent: Array<{ phone: string; m: Msg; urgent: boolean; ttl: number }> = [], tg: string[] = [], deleted: string[] = [], reports: unknown[] = [], asked: string[] = [];
  const d: Deps = {
    tick: async () => tick,
    report: async (r) => { reports.push(r); return report; },
    recipients: async (to, u) => { asked.push(u ? `${to}:${u}` : to); return (PHONES[to] ?? []).map((id): Sub => ({ id, endpoint: 'https://push.example/' + id, p256dh: 'k', auth: 'a' })); },
    push: async (s, m, x) => { sent.push({ phone: s.id, m, ...x }); return { ok: true, status: 201, gone: false, transient: false }; },
    deleteSub: async (id) => { deleted.push(id); },
    telegram: async (t) => { tg.push(t); return true; },
    log: () => {},
    ...o,
  };
  return { d, sent, tg, deleted, reports, asked };
}

Deno.test('a push goes to every phone of its people, urgent and short-lived, and nothing is reported when somebody got it', async () => {
  const f = fake({ ok: true, open: 1, pushes: [push('admins', ['x'])], telegram: [], morning: null });
  const out = await runAlerts(f.d);
  assertEquals(f.sent.map((s) => [s.phone, s.urgent, s.ttl]), [['a1', true, 900], ['a2', true, 900]]);
  assertEquals(Object.keys(f.sent[0].m), ['title', 'body', 'url', 'tag']);
  assertEquals([out.ok, out.pushes, out.sent, out.unreached, f.reports.length], [true, 1, 2, 0, 0]);
});

Deno.test('one person only: their id is passed on', async () => {
  const f = fake({ ok: true, pushes: [push('user', ['x'], { user_id: 'u1' })] });
  await runAlerts(f.d);
  assertEquals(f.asked, ['user:u1']);
});

Deno.test('nobody reached: it is reported as 0, the owner is told in the same run, and Telegram', async () => {
  const f = fake({ ok: true, pushes: [push('admins', ['x'])] }, {}, { ok: true, pushes: [push('owner', ['x'])], telegram: [{ id: 'x', text: 'Do now: ... No phone could be reached.' }] });
  f.d.push = async (s, m, x) => { if (s.id !== 'o1') return { ok: false, status: 410, gone: true, transient: false }; f.sent.push({ phone: s.id, m, ...x }); return { ok: true, status: 201, gone: false, transient: false }; };
  const out = await runAlerts(f.d);
  assertEquals(f.reports, [[{ to: 'admins', ids: ['x'], sent: 0 }]]);
  assertEquals(f.deleted, ['a1', 'a2']);
  assertEquals(f.sent.map((s) => s.phone), ['o1']);
  assertEquals([f.tg.length, out.telegram, out.ok], [1, 1, true]);
});

Deno.test('the phones cannot be read, or push is not set up: that counts as nobody reached, never as sent', async () => {
  for (const o of [{ recipients: async () => null }, { push: null }] as Partial<Deps>[]) {
    const f = fake({ ok: true, pushes: [push('admins', ['x'])] }, o);
    const out = await runAlerts(f.d);
    assertEquals([out.sent, out.unreached, f.reports.length], [0, 1, 1]);
  }
});

Deno.test('one retry for a short failure, none for a refusal; a send that throws does not stop the others', async () => {
  let n = 0;
  const f = fake({ ok: true, pushes: [push('admins', ['x'])] }, { push: async (s) => { n++; if (s.id === 'a1') throw new Error('x'); return { ok: false, status: 503, gone: false, transient: true }; } });
  const out = await runAlerts(f.d);
  assertEquals([n, out.sent, out.unreached], [3, 0, 1]);
});

Deno.test('a failed tick and a failed report fail the run; a failed Telegram line does not (the older senders would start again beside this one)', async () => {
  assertEquals((await runAlerts(fake(null).d)).error, 'tick_failed');
  assertEquals((await runAlerts(fake({ ok: true, pushes: [push('admins', ['x'])] }, { push: null }, null).d)).error, 'report_failed');
  const t = await runAlerts(fake({ ok: true, telegram: [{ id: 'x', text: 't' }] }, { telegram: async () => false }).d); assertEquals([t.ok, t.telegram], [true, 0]);
});

Deno.test('the 8 AM line goes to the admins, not urgent, and is not reported', async () => {
  const f = fake({ ok: true, pushes: [], morning: push('admins', [], { body: '4 things to do today, none urgent. Tap to see them.', urgent: false, ttl: 14400, tag: 'morning' }) });
  const out = await runAlerts(f.d);
  assertEquals([out.morning, f.sent[0].urgent, f.reports.length], [2, false, 0]);
});

Deno.test('index.ts: closed by default, the right job name, and the answer carries counts only', async () => {
  const src = await Deno.readTextFile(new URL('./index.ts', import.meta.url));
  assert(src.indexOf('cronOrServiceAuthorized(req') < src.indexOf('createClient(env'));
  assert(src.includes("heartbeat(db, 'staff-alerts-5m')"));
  for (const fn of ['staff_alerts_tick_v1', 'staff_alerts_report_v1', 'staff_alert_recipients_v1', 'p_results', 'p_to', 'p_user_id']) assert(src.includes(fn), fn);
  assert(!src.includes("'TELEGRAM_CHAT_ID'"), 'the team chat gets nothing new');
});
