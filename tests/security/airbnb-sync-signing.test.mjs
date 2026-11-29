// The Apps Script side of the airbnb-email-sync signature: runs docs/gas/AirbnbEmailSync.gs in node with small Apps Script shims. Invented data only.
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const source = readFileSync(new URL('../../docs/gas/AirbnbEmailSync.gs', import.meta.url), 'utf8');
const vector = JSON.parse(readFileSync(new URL('../fixtures/airbnb-sync-signing-vector.json', import.meta.url), 'utf8'));
const SECRET = vector.secret;
const OK = '{"inserted":1,"skipped":0,"errors":[]}';
const EMPTY_OK = '{"inserted":0,"skipped":0,"errors":[]}'; // the OLD function: no marker

const mail = (id, subject, body, extra = {}) => ({
  getId: () => id, getSubject: () => subject, getPlainBody: () => body, getDate: () => new Date(),
  getFrom: () => 'automated@airbnb.com', getReplyTo: () => '', ...extra,
});
const BOOKING = mail('m-1', 'Reservation confirmed - Juana Peña Example arrives Jun 12', 'CONFIRMATION CODE\nHMTEST0001\n');
const CHAT = mail('m-2', 'Maribel sent you a message', 'SECRETWORDS my number is 0917 123 4567', {
  getFrom: () => 'Maribel via Airbnb <automated@airbnb.com>', getReplyTo: () => 'abc@reply.airbnb.com',
});

/** server(request) -> { code, text }. Returns the script's globals plus what it logged, sent, searched and stored. */
function load({ server = () => ({ code: 200, text: OK }), props = { AIRBNB_SYNC_SECRET: SECRET, AES_FIRST_RUN_DONE: 'true' }, messages = [BOOKING],
  lockFree = true, triggerFault = {} } = {}) {
  const logs = [], sent = [], searches = [], store = new Map(Object.entries(props));
  const lock = { taken: 0, released: 0 }, triggerOps = [];
  const trigger = (handler, every) => ({ handler, every, getHandlerFunction: () => handler });
  const triggers = [trigger('syncAirbnbEmails', '1h'), trigger('pruneDedup', '1d')];
  const faults = { ...triggerFault };
  const fault = (name) => { if (faults[name]) { faults[name]--; throw new Error('invented trigger fault'); } };
  const context = vm.createContext({
    Logger: { log: (line) => logs.push(String(line)) },
    PropertiesService: { getScriptProperties: () => ({
      getProperty: (k) => store.get(k) ?? null, setProperty: (k, v) => store.set(k, String(v)), deleteProperty: (k) => store.delete(k) }) },
    GmailApp: { search: (query, start) => { searches.push(query); return start === 0 && messages.length ? [{ getMessages: () => messages }] : []; } },
    UrlFetchApp: { fetch: (url, options) => {
      sent.push({ url, ...options });
      const r = server(options);
      return { getResponseCode: () => r.code, getContentText: () => r.text };
    } },
    LockService: { getScriptLock: () => ({ tryLock: () => { if (!lockFree) return false; lock.taken++; return true; }, releaseLock: () => { lock.released++; } }) },
    ScriptApp: {
      getProjectTriggers: () => { fault('list'); return [...triggers]; },
      newTrigger: (handler) => ({ timeBased: () => ({ everyMinutes: (n) => ({ create: () => {
        fault('create'); triggers.push(trigger(handler, n + 'm')); triggerOps.push('create ' + handler + ' ' + n + 'm');
      } }) }) }),
      deleteTrigger: (gone) => { fault('delete'); triggers.splice(triggers.indexOf(gone), 1); triggerOps.push('delete ' + gone.handler + ' ' + gone.every); },
    },
    Utilities: {
      Charset: { UTF_8: 'UTF_8' },
      // Apps Script returns SIGNED bytes; without the UTF_8 charset it does not encode non-ASCII as UTF-8.
      computeHmacSha256Signature: (value, key, charset) => Array.from(new Int8Array(
        createHmac('sha256', key).update(value, charset === 'UTF_8' ? 'utf8' : 'ascii').digest())),
      formatDate: (d) => d.toISOString().slice(0, 10),
    },
  });
  vm.runInContext(source, context);
  const state = () => triggers.map((x) => x.handler + ' ' + x.every).sort();
  return { gas: context, logs, sent, searches, store, lock, triggerOps, state };
}
const expected = (ts, payload) => createHmac('sha256', SECRET).update(`${ts}.${payload}`, 'utf8').digest('hex');
const signedServer = (o) => {
  const ts = o.headers['x-airbnb-sync-timestamp'];
  return ts && o.headers['x-airbnb-sync-signature'] === expected(ts, o.payload) ? { code: 200, text: EMPTY_OK } : { code: 401, text: '{"error":"Unauthorized"}' };
};

test('the Apps Script signing function reproduces the fixed vector the Edge Function verifies', () => {
  const headers = load().gas.aesSignHeaders_(vector.body, SECRET, Number(vector.timestamp));
  assert.equal(headers['x-airbnb-sync-timestamp'], vector.timestamp);
  assert.equal(headers['x-airbnb-sync-signature'], vector.signature);
});

test('postToEF_ sends an ASCII body that round-trips non-ASCII text, signed over exactly what it sends', () => {
  const { gas, sent } = load();
  const events = [{ guest_name: 'Juana Peña Example', subject: '₱1,234.00 🌿', text: 'cut mid-emoji \ud83c' }];
  gas.postToEF_(events);
  const { payload, headers } = sent[0];
  assert.match(payload, /^[\x00-\x7e]*$/);
  assert.deepEqual(JSON.parse(payload), { events });
  assert.equal(headers['x-airbnb-sync-signature'], expected(headers['x-airbnb-sync-timestamp'], payload));
  assert.ok(Math.abs(Date.now() / 1000 - Number(headers['x-airbnb-sync-timestamp'])) < 5);
});

test('a missing secret is a clear error and nothing is read or sent', () => {
  const run = load({ props: { AES_FIRST_RUN_DONE: 'true' } });
  assert.throws(() => run.gas.syncAirbnbEmails(), /Script Property AIRBNB_SYNC_SECRET/);
  assert.throws(() => run.gas.postToEF_([]), /Script Property AIRBNB_SYNC_SECRET/);
  assert.deepEqual([run.sent.length, run.searches.length], [0, 0]);
});

test('a clean run does not throw and keeps the 1-day window, also when a trigger passes its event object', () => {
  const run = load();
  run.gas.syncAirbnbEmails({ triggerUid: '1' });
  assert.match(run.searches[0], /newer_than:1d$/);
});

test('failed posts fail the execution (Google then mails the owner), name the recovery, and never log a response body', () => {
  const run = load({ server: () => ({ code: 401, text: 'SECRETWORDS' }) });
  assert.throws(() => run.gas.syncAirbnbEmails(), /resyncLast7Days/);
  assert.match(run.searches[0], /newer_than:1d$/);
  assert.match(run.logs.join('\n'), /HTTP 401/);
  assert.ok(!run.logs.join('\n').includes('SECRETWORDS'));
});

test('an error the function reports (HTTP 200) also fails the run; only the id and the step are logged', () => {
  const run = load({ server: () => ({ code: 200, text: '{"inserted":0,"skipped":0,"errors":["m-1: Error: reservation upsert: SECRETWORDS"]}' }) });
  assert.throws(() => run.gas.syncAirbnbEmails(), /resyncLast7Days/);
  assert.match(run.logs.join('\n'), /m-1: reservation upsert/);
  assert.ok(!run.logs.join('\n').includes('SECRETWORDS'));
});

test('resyncLast7Days searches 7 days once and leaves the scheduled window alone', () => {
  const run = load();
  run.gas.resyncLast7Days();
  assert.match(run.searches[0], /newer_than:7d$/);
  run.searches.length = 0;
  run.gas.syncAirbnbEmails();
  assert.match(run.searches[0], /newer_than:1d$/);
});

test('no run or dry run logs an e-mail subject, name, text or the secret', () => {
  const run = load({ messages: [BOOKING, CHAT, mail('m-3', 'Maribel left a 5-star review', 'SECRETWORDS'),
    mail('m-4', 'Reservation confirmed - Juana arrives', null, { getPlainBody: () => ({ replace: () => { throw new TypeError('SECRETWORDS'); } }) })] });
  run.gas.syncAirbnbEmails();
  const clean = load({ messages: [BOOKING, CHAT, mail('m-3', 'Maribel left a 5-star review', 'SECRETWORDS')] });
  clean.gas.testSyncDryRun();
  clean.gas.testMessageDryRun();
  const all = [...run.logs, ...clean.logs].join('\n');
  assert.match(all, /Parse error \(m-4\): TypeError/);
  assert.match(all, /Chat e-mails seen: 1/);
  for (const never of ['Juana', 'Maribel', 'SECRETWORDS', '0917', 'HMTEST0001', SECRET]) assert.ok(!all.includes(never), `log holds ${never}`);
});

// ---- the 5-minute trigger is gated on proof from the NEW function ------------------------------------------------------------------------------
const eventsOf = (request) => JSON.parse(request.payload).events;
const posts = (run) => run.sent.map(eventsOf).filter((e) => e.length).map((e) => e.map((x) => x.gmail_message_id));
/** The signed function: refuses a bad signature; reports an error for each id in 'failing'. */
const newServer = (failing = []) => (o) => {
  if (signedServer(o).code !== 200) return { code: 401, text: '{"error":"Unauthorized"}' };
  const events = JSON.parse(o.payload).events;
  const errors = events.filter((e) => failing.includes(e.gmail_message_id)).map((e) => e.gmail_message_id + ': Error: reservation upsert: invented');
  return { code: 200, text: JSON.stringify({ signed: true, inserted: events.length - errors.length, skipped: 0, errors }) };
};
const oldServer = () => ({ code: 200, text: EMPTY_OK });
const HOURLY = ['pruneDedup 1d', 'syncAirbnbEmails 1h'];
const FAST = ['pruneDedup 1d', 'syncAirbnbEmails 5m'];

test('proof from the new function: the 5-minute trigger is created first, then the hourly one deleted; pruneDedup untouched; once only', () => {
  const run = load({ server: newServer(), messages: [] });
  run.gas.syncAirbnbEmails();
  assert.deepEqual(run.triggerOps, ['create syncAirbnbEmails 5m', 'delete syncAirbnbEmails 1h']);
  assert.deepEqual(run.state(), FAST);
  assert.deepEqual(run.sent.map(eventsOf), [[]], 'the proof request carries no events');
  assert.match(run.logs.join('\n'), /5-minute trigger: switched on/);
  run.gas.syncAirbnbEmails();
  assert.deepEqual([run.sent.length, run.triggerOps.length], [1, 2], 'no second proof, no second change');
});

for (const [what, server, reason] of [
  ['the old function (200, no marker)', oldServer, /not switched \(reason=old_function\)/],
  ['a wrong secret (401)', () => ({ code: 401, text: 'SECRETWORDS' }), /not switched \(reason=unauthorized\)/],
  ['a server error', () => ({ code: 503, text: 'SECRETWORDS' }), /not switched \(reason=http_503\)/],
  ['a network failure', () => { throw new Error('SECRETWORDS'); }, /not switched \(reason=network\)/],
  ['a 200 that is not JSON', () => ({ code: 200, text: 'SECRETWORDS' }), /not switched \(reason=old_function\)/],
]) {
  test('the trigger stays hourly on ' + what + ', and says why', () => {
    const run = load({ server, messages: [] });
    run.gas.syncAirbnbEmails();
    assert.deepEqual([run.state(), run.triggerOps], [HOURLY, []]);
    assert.match(run.logs.join('\n'), reason);
    assert.ok(!run.logs.join('\n').includes('SECRETWORDS'));
    assert.ok(!run.logs.join('\n').includes(SECRET));
    assert.equal(run.searches.length > 0, true, 'the sync itself still ran');
  });
}

test('a trigger API failure never stops the sync, and a later run converges on exactly one 5-minute trigger', () => {
  for (const step of ['list', 'create', 'delete']) {
    const run = load({ server: newServer(), triggerFault: { [step]: 1 } });
    run.gas.syncAirbnbEmails();
    assert.deepEqual(posts(run), [['m-1']], step);
    assert.match(run.logs.join('\n'), /not switched \(reason=trigger_error: invented trigger fault\)/);
    assert.ok(run.state().some((s) => s.startsWith('syncAirbnbEmails')), 'never left without a sync trigger');
    run.gas.syncAirbnbEmails();
    assert.deepEqual(run.state(), FAST, step);
  }
});

test('selfTestSignature sends one signed empty list, changes no trigger, and says new, old or refused', () => {
  const fresh = load({ server: newServer() });
  fresh.gas.selfTestSignature();
  assert.deepEqual([fresh.sent.map(eventsOf), fresh.triggerOps, fresh.searches], [[[]], [], []]);
  assert.match(fresh.logs.join('\n'), /selfTestSignature: PASS/);
  const old = load({ server: oldServer });
  old.gas.selfTestSignature();
  assert.match(old.logs.join('\n'), /selfTestSignature: OLD function/);
  const refused = load({ server: () => ({ code: 401, text: '{}' }) });
  assert.throws(() => refused.gas.selfTestSignature(), /reason=unauthorized/);
});

test('the old secret header stops once the signed function answers, and returns by itself after a rollback', () => {
  let live = newServer();
  const run = load({ server: (o) => live(o) });
  run.gas.postToEF_([]);
  assert.equal(run.sent[0].headers['x-airbnb-sync-secret'], SECRET, 'the live v13 gate still needs it for chat messages');
  run.gas.postToEF_([]);
  assert.equal('x-airbnb-sync-secret' in run.sent[1].headers, false);
  live = oldServer;
  run.gas.postToEF_([]);
  run.gas.postToEF_([]);
  assert.equal(run.sent[3].headers['x-airbnb-sync-secret'], SECRET);
});

// ---- handled message ids --------------------------------------------------------------------------------------------------------------------
const counted = (m) => { const c = { ...m, reads: 0, getPlainBody: () => { c.reads++; return m.getPlainBody(); } }; return c; };
const SECOND = mail('m-5', 'We sent a payout of ₱1,000.00 PHP', 'Details\n');
const PROMO = mail('m-6', 'Ideas for your next listing photo', 'nothing to sync');
const HALF = mail('m-7', 'Reservation confirmed - Juana arrives Jun 12', 'no code in this one');

test('an accepted message is skipped before its body is read, and with nothing new there is no POST', () => {
  const booking = counted(BOOKING), promo = counted(PROMO);
  const run = load({ server: newServer(), messages: [booking, promo] });
  run.gas.syncAirbnbEmails();
  run.gas.syncAirbnbEmails();
  assert.deepEqual(posts(run), [['m-1']]);
  assert.deepEqual([booking.reads, promo.reads], [1, 1]);
  assert.equal(run.sent.length, 2, 'the proof and one post');
});

test('only what the function accepted is remembered: a reported error, a failed post and the old function are all retried', () => {
  const partial = load({ server: newServer(['m-5']), messages: [BOOKING, SECOND] });
  assert.throws(() => partial.gas.syncAirbnbEmails());
  assert.throws(() => partial.gas.syncAirbnbEmails());
  assert.deepEqual(posts(partial), [['m-1', 'm-5'], ['m-5']]);
  for (const server of [() => ({ code: 500, text: '{}' }), () => ({ code: 200, text: '{"signed":true}' })]) {
    const failed = load({ server });
    for (let i = 0; i < 2; i++) { try { failed.gas.syncAirbnbEmails(); } catch { /* a failed run is expected for HTTP 500 */ } }
    assert.deepEqual(posts(failed), [['m-1'], ['m-1']]);
  }
  const old = load({ server: oldServer });
  old.gas.syncAirbnbEmails();
  old.gas.syncAirbnbEmails();
  assert.deepEqual(posts(old), [['m-1'], ['m-1']], 'old function: same behaviour as before');
});

test('a sync-type subject that does not parse, and a parse crash, are read again every run', () => {
  const half = counted(HALF);
  let crashes = 0;
  const crash = mail('m-8', 'Reservation confirmed - Juana arrives', '', { getPlainBody: () => { crashes++; throw new TypeError('x'); } });
  const run = load({ server: newServer(), messages: [half, crash] });
  run.gas.syncAirbnbEmails();
  run.gas.syncAirbnbEmails();
  assert.deepEqual([half.reads, crashes, posts(run)], [2, 2, []]);
});

test('resyncLast7Days sends remembered messages again', () => {
  const run = load({ server: newServer() });
  run.gas.syncAirbnbEmails();
  run.gas.resyncLast7Days();
  assert.deepEqual(posts(run), [['m-1'], ['m-1']]);
});

test('the handled list drops entries older than 2 days, keeps the newest 250, fits one property and survives a damaged value', () => {
  const { gas } = load();
  const now = 1790000000;
  const stored = JSON.stringify({ aaaaaaaaaaaaaaaa: now - 2 * 86400 - 1, bbbbbbbbbbbbbbbb: now - 2 * 86400 + 60 });
  assert.deepEqual(Object.keys(gas.aesReadHandled_(stored, now)), ['bbbbbbbbbbbbbbbb']);
  for (const bad of [null, '', 'not json', '[1]', 'null', '{"x":"soon"}']) assert.equal(Object.keys(gas.aesReadHandled_(bad, now)).length, 0, String(bad));
  const hex = (i) => i.toString(16).padStart(16, '0');
  const many = Object.fromEntries(Array.from({ length: 400 }, (_, i) => [hex(i), now - 400 + i]));
  const text = gas.aesHandledText_(many);
  const kept = Object.keys(JSON.parse(text));
  assert.equal(kept.length, 250);
  assert.ok(kept.includes(hex(399)) && kept.includes(hex(150)) && !kept.includes(hex(149)));
  assert.ok(Buffer.byteLength(text) < 9000, Buffer.byteLength(text) + ' bytes');
});

test('runs never overlap: a held lock reads and sends nothing; the lock is released even when the run fails', () => {
  const busy = load({ server: newServer(), lockFree: false });
  busy.gas.syncAirbnbEmails();
  busy.gas.resyncLast7Days();
  assert.deepEqual([busy.sent, busy.searches, busy.triggerOps], [[], [], []]);
  assert.match(busy.logs.join('\n'), /another run is active/);
  const failing = load({ server: () => ({ code: 500, text: '{}' }) });
  assert.throws(() => failing.gas.syncAirbnbEmails());
  assert.deepEqual(failing.lock, { taken: 1, released: 1 });
});

test('no real guest name or confirmation code is left in the published script', () => {
  assert.deepEqual(source.match(/\bHM(?!TEST|X)[A-Z0-9]{8}\b/g) ?? [], []);
});
