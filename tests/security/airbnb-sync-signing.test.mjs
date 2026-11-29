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
const EMPTY_OK = '{"inserted":0,"skipped":0,"errors":[]}';

const mail = (id, subject, body, extra = {}) => ({
  getId: () => id, getSubject: () => subject, getPlainBody: () => body, getDate: () => new Date(),
  getFrom: () => 'automated@airbnb.com', getReplyTo: () => '', ...extra,
});
const BOOKING = mail('m-1', 'Reservation confirmed - Juana Peña Example arrives Jun 12', 'CONFIRMATION CODE\nHMTEST0001\n');
const CHAT = mail('m-2', 'Maribel sent you a message', 'SECRETWORDS my number is 0917 123 4567', {
  getFrom: () => 'Maribel via Airbnb <automated@airbnb.com>', getReplyTo: () => 'abc@reply.airbnb.com',
});

/** server(request) -> { code, text }. Returns the script's globals plus what it logged, sent, searched and stored. */
function load({ server = () => ({ code: 200, text: OK }), props = { AIRBNB_SYNC_SECRET: SECRET, AES_FIRST_RUN_DONE: 'true' }, messages = [BOOKING] } = {}) {
  const logs = [], sent = [], searches = [], store = new Map(Object.entries(props));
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
    Utilities: {
      Charset: { UTF_8: 'UTF_8' },
      // Apps Script returns SIGNED bytes; without the UTF_8 charset it does not encode non-ASCII as UTF-8.
      computeHmacSha256Signature: (value, key, charset) => Array.from(new Int8Array(
        createHmac('sha256', key).update(value, charset === 'UTF_8' ? 'utf8' : 'ascii').digest())),
      formatDate: (d) => d.toISOString().slice(0, 10),
    },
  });
  vm.runInContext(source, context);
  return { gas: context, logs, sent, searches, store };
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

test('testSignedPath against the signed function passes, sends no events, and then drops the old secret header', () => {
  const run = load({ server: signedServer });
  run.gas.postToEF_([]);
  assert.equal(run.sent[0].headers['x-airbnb-sync-secret'], SECRET, 'transition: the live v13 gate still needs it for chat messages');
  run.gas.testSignedPath();
  assert.equal(run.sent.length, 3);
  for (const request of run.sent.slice(1)) assert.deepEqual(JSON.parse(request.payload), { events: [] });
  run.gas.postToEF_([]);
  assert.equal('x-airbnb-sync-secret' in run.sent.at(-1).headers, false);
  assert.match(run.logs.join('\n'), /PASS/);
  assert.ok(!run.logs.join('\n').includes(SECRET));
});

test('testSignedPath says when the old function is still live (and keeps the old header), and fails when the secrets differ', () => {
  const old = load({ props: { AIRBNB_SYNC_SECRET: SECRET, AES_SIGNED_LIVE: 'true' }, server: () => ({ code: 200, text: EMPTY_OK }) });
  old.gas.testSignedPath();
  assert.match(old.logs.join('\n'), /OLD function/);
  assert.equal(old.store.has('AES_SIGNED_LIVE'), false);
  const mismatch = load({ server: () => ({ code: 401, text: '{"error":"Unauthorized"}' }) });
  assert.throws(() => mismatch.gas.testSignedPath(), /signed=401/);
  assert.equal(mismatch.store.has('AES_SIGNED_LIVE'), false);
});

test('no real guest name or confirmation code is left in the published script', () => {
  assert.deepEqual(source.match(/\bHM(?!TEST|X)[A-Z0-9]{8}\b/g) ?? [], []);
});
