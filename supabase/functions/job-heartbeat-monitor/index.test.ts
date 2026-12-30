import { assertRoutePayloadSafe } from '../_shared/notifications.ts';
import {
  buildRecoveryNotifications,
  buildStaleJobNotifications,
  alertFingerprint,
  directAlertDue,
  manilaDay,
  findStaleHeartbeats,
  isSendingHour,
  type JobHeartbeat,
  type SentAlert,
} from './logic.ts';

function equal(actual: unknown, expected: unknown, message: string): void {
  if (actual !== expected) throw new Error(`${message}: expected ${expected}, got ${actual}`);
}

function heartbeat(overrides: Partial<JobHeartbeat> = {}): JobHeartbeat {
  return {
    job_name: 'turnover-verifier-daily',
    expected_interval_seconds: 86400,
    last_started_at: '2026-08-28T00:00:00.000Z',
    last_succeeded_at: '2026-08-28T00:00:10.000Z',
    last_error_code: null,
    consecutive_failures: 0,
    ops_risk: false,
    ...overrides,
  };
}

Deno.test('fresh heartbeats do not alert', () => {
  const stale = findStaleHeartbeats([heartbeat()], new Date('2026-08-28T12:00:00.000Z'));
  equal(stale.length, 0, 'stale count');
});

Deno.test('stale heartbeat creates one deterministic Finance notification', () => {
  const stale = findStaleHeartbeats([heartbeat()], new Date('2026-08-30T12:00:00.000Z'));
  const first = buildStaleJobNotifications(stale, 'correlation-1');
  const retry = buildStaleJobNotifications(stale, 'correlation-2');

  equal(first.length, 1, 'Finance-only alert count');
  equal(first[0].route_class, 'finance', 'route');
  equal(first[0].template_key, 'finance.system_failure', 'template');
  equal(first[0].idempotency_key, retry[0].idempotency_key, 'retry idempotency');
});

Deno.test('operational-risk heartbeat adds an OPS-safe alert', () => {
  const stale = findStaleHeartbeats([
    heartbeat({ ops_risk: true, last_error_code: 'TURNOVER_JOB_STALE', consecutive_failures: 2 }),
  ], new Date('2026-08-30T12:00:00.000Z'));
  const alerts = buildStaleJobNotifications(stale, 'correlation-3');

  equal(alerts.length, 2, 'Finance and OPS alert count');
  const ops = alerts.find((alert) => alert.route_class === 'ops');
  if (!ops) throw new Error('OPS alert missing');
  equal(ops.template_key, 'ops.operational_risk', 'OPS template');
  assertRoutePayloadSafe('ops', ops.payload);
});

Deno.test('never-succeeded heartbeat becomes stale after its interval', () => {
  const stale = findStaleHeartbeats([
    heartbeat({ last_started_at: '2026-08-28T00:00:00.000Z', last_succeeded_at: null }),
  ], new Date('2026-08-30T12:00:00.000Z'));
  equal(stale.length, 1, 'never-succeeded stale count');
  equal(stale[0].reason_code, 'JOB_NEVER_SUCCEEDED', 'reason');
});

Deno.test('the Finance alert links to the System screen and says how it ends', () => {
  const stale = findStaleHeartbeats([heartbeat()], new Date('2026-08-30T12:00:00.000Z'));
  const text = String(buildStaleJobNotifications(stale, 'c')[0].payload.rendered_text);
  equal(text.includes('https://cascadereservations-del.github.io/Cascade-Staff/#system'), true, 'link');
  equal(text.includes('once a day until it works again'), true, 'stop line');
});

Deno.test('a job that never succeeded keeps ONE key while it keeps starting (no new alert each run)', () => {
  const at = (started: string) => findStaleHeartbeats([heartbeat({ last_succeeded_at: null, last_started_at: started })], new Date('2026-08-30T12:00:00.000Z'));
  const a = buildStaleJobNotifications(at('2026-08-28T00:00:00.000Z'), 'x')[0].idempotency_key;
  const b = buildStaleJobNotifications(at('2026-08-28T00:15:00.000Z'), 'y')[0].idempotency_key;
  equal(a, b, 'same episode, same key');
});

Deno.test('the direct alert is due once per Manila day and episode', () => {
  const day = manilaDay(new Date('2026-12-01T17:00:00Z'));
  equal(day, '2026-12-02', '17:00Z is 01:00 Manila next day');
  equal(directAlertDue(undefined, day, 'f1'), true, 'no record yet');
  equal(directAlertDue({ date: day, fp: 'f1' }, day, 'f1'), false, 'same fp same day: no second send');
  equal(directAlertDue({ date: day, fp: 'f1' }, day, 'f2'), true, 'new fp same day: send');
  equal(directAlertDue({ date: '2026-12-01', fp: 'f1' }, day, 'f1'), true, 'yesterday does not count');
});

Deno.test('finance and ops rows of one run share a fingerprint: one direct send', () => {
  const stale = findStaleHeartbeats([heartbeat({ ops_risk: true, last_error_code: 'TURNOVER_JOB_STALE', consecutive_failures: 2 })], new Date('2026-08-30T12:00:00.000Z'));
  const [fin, ops] = buildStaleJobNotifications(stale, 'c');
  const day = '2026-08-30';
  equal(alertFingerprint(fin.idempotency_key), alertFingerprint(ops.idempotency_key), 'same fp');
  let sends = 0;
  let stored: unknown;
  for (const n of [fin, ops]) {
    const fp = alertFingerprint(n.idempotency_key);
    if (directAlertDue(stored, day, fp)) { sends++; stored = { date: day, fp }; }
  }
  equal(sends, 1, 'one send');
});

function monitorRun(outbox: Map<string, SentAlert>, rows: JobHeartbeat[], now: Date): SentAlert[] {
  if (!isSendingHour(now)) return [];
  const stale = findStaleHeartbeats(rows, now);
  const made = [
    ...buildStaleJobNotifications(stale, 'c', now),
    ...buildRecoveryNotifications([...outbox.values()], rows, stale, 'c', now),
  ];
  return made.filter((n) => !outbox.has(n.idempotency_key)).map((n) => {
    const row = { ...n, created_at: now.toISOString() };
    outbox.set(n.idempotency_key, row);
    return row;
  });
}

/** Every 15 minutes from start to end (UTC), returns what was enqueued with its Manila day and hour. */
function walk(outbox: Map<string, SentAlert>, rows: JobHeartbeat[], start: string, end: string) {
  const sent: Array<SentAlert & { at: string }> = [];
  for (let t = Date.parse(start); t < Date.parse(end); t += 900_000) {
    const manila = new Date(t + 8 * 3600_000).toISOString().slice(0, 16);
    for (const row of monitorRun(outbox, rows, new Date(t))) sent.push({ ...row, at: manila });
  }
  return sent;
}

const stopped = heartbeat({ last_succeeded_at: '2026-08-28T00:00:00.000Z' }); // stale from 29 Aug 12:00 UTC (20:00 Manila)

Deno.test('sending hours are 06:00-20:00 Manila', () => {
  equal(isSendingHour(new Date('2026-08-29T21:59:00Z')), false, '05:59');
  equal(isSendingHour(new Date('2026-08-29T22:00:00Z')), true, '06:00');
  equal(isSendingHour(new Date('2026-08-30T11:59:00Z')), true, '19:59');
  equal(isSendingHour(new Date('2026-08-30T12:00:00Z')), false, '20:00');
});

Deno.test('still stopped: one alert a day, at 06:00, none at night', () => {
  const sent = walk(new Map(), [stopped], '2026-08-29T12:00:00Z', '2026-09-01T12:00:00Z');
  equal(sent.map((s) => s.at).join(' '), '2026-08-30T06:00 2026-08-31T06:00 2026-09-01T06:00', 'one per day');
});

Deno.test('a job that is still stopped on day 2 gets exactly one more alert', () => {
  const outbox = new Map<string, SentAlert>();
  equal(walk(outbox, [stopped], '2026-08-29T22:00:00Z', '2026-08-30T12:00:00Z').length, 1, 'day 1');
  equal(walk(outbox, [stopped], '2026-08-30T12:00:00Z', '2026-08-31T12:00:00Z').length, 1, 'day 2');
});

Deno.test('recovery gives one "works again", also when it happens at night', () => {
  const outbox = new Map<string, SentAlert>();
  walk(outbox, [stopped], '2026-08-29T22:00:00Z', '2026-08-30T12:00:00Z');
  const fixed = heartbeat({ last_succeeded_at: '2026-08-30T15:00:00.000Z' }); // 23:00 Manila
  const sent = walk(outbox, [fixed], '2026-08-30T15:00:00Z', '2026-08-31T12:00:00Z');
  equal(sent.length, 1, 'one message');
  equal(sent[0].at, '2026-08-31T06:00', 'held for the morning');
  equal(sent[0].idempotency_key.startsWith('job.ok:finance:'), true, 'recovery key');
});

Deno.test('ops jobs recover on both routes with an OPS-safe payload', () => {
  const outbox = new Map<string, SentAlert>();
  walk(outbox, [{ ...stopped, ops_risk: true }], '2026-08-29T22:00:00Z', '2026-08-30T00:00:00Z');
  const sent = walk(outbox, [heartbeat({ ops_risk: true, last_succeeded_at: '2026-08-30T01:00:00.000Z' })], '2026-08-30T01:00:00Z', '2026-08-30T03:00:00Z');
  equal(sent.map((s) => s.route_class).sort().join(), 'finance,ops', 'routes');
  assertRoutePayloadSafe('ops', sent.find((s) => s.route_class === 'ops')!.payload);
});

Deno.test('a normal quiet day gives nothing', () => {
  const rows = [
    heartbeat({ job_name: 'unit-ready-5m', expected_interval_seconds: 1200, last_succeeded_at: '2026-08-30T00:00:00.000Z' }),
    heartbeat({ job_name: 'airbnb-email-sync', expected_interval_seconds: 432000, last_succeeded_at: '2026-08-24T12:00:00.000Z' }),
  ];
  // 5 days 12 hours since the last e-mail (the longest real gap) and a 5-minute job seen 20 minutes ago.
  equal(monitorRun(new Map(), rows, new Date('2026-08-30T00:20:00Z')).length, 0, 'quiet');
});

Deno.test('first run after install: alerts from before do not announce recovery', () => {
  const old: SentAlert = {
    idempotency_key: 'job.stale:finance:turnover-verifier-daily:JOB_HEARTBEAT_STALE:2026-08-20T00:00:00+00:00',
    route_class: 'finance', payload: { job_name: 'turnover-verifier-daily' }, created_at: '2026-08-22T00:00:00Z',
  };
  const outbox = new Map([[old.idempotency_key, old]]);
  equal(monitorRun(outbox, [heartbeat()], new Date('2026-08-28T03:00:00Z')).length, 0, 'no flood');
});

const fail = (at: string) => heartbeat({ last_started_at: at, last_succeeded_at: '2026-08-28T00:00:00.000Z', consecutive_failures: 1 });
const ok = (at: string) => heartbeat({ last_started_at: at, last_succeeded_at: at });

Deno.test('fail, recover, fail, stale on one day: one alert and one "works again"', () => {
  const outbox = new Map<string, SentAlert>();
  const day = (rows: JobHeartbeat[], from: string, to: string) => walk(outbox, rows, `2026-08-30T${from}:00Z`, `2026-08-30T${to}:00Z`);
  const sent = [
    ...day([fail('2026-08-29T23:00:00.000Z')], '00:00', '01:00'),
    ...day([ok('2026-08-30T01:00:00.000Z')], '01:00', '02:00'),
    ...day([fail('2026-08-30T02:00:00.000Z')], '02:00', '03:00'),
    ...day([ok('2026-08-30T03:00:00.000Z')], '03:00', '04:00'),
    ...day([heartbeat({ expected_interval_seconds: 60, last_succeeded_at: '2026-08-30T03:00:00.000Z' })], '04:00', '11:00'),
  ];
  equal(sent.map((s) => s.idempotency_key).join(' '),
    'job.stale:finance:turnover-verifier-daily:2026-08-30 job.ok:finance:turnover-verifier-daily:2026-08-30', 'two messages');
});

Deno.test('a job that never succeeded alerts once a day', () => {
  const never = heartbeat({ last_succeeded_at: null, last_started_at: '2026-08-28T00:00:00.000Z' });
  const sent = walk(new Map(), [never], '2026-08-29T22:00:00Z', '2026-09-01T12:00:00Z');
  equal(sent.length, 3, 'one per day');
});

Deno.test('a stop of several days gets one "works again", never repeated on later days', () => {
  const outbox = new Map<string, SentAlert>();
  walk(outbox, [stopped], '2026-08-29T22:00:00Z', '2026-08-31T12:00:00Z');
  const sent = walk(outbox, [heartbeat({ expected_interval_seconds: 31 * 86400, last_succeeded_at: '2026-08-31T13:00:00.000Z' })], '2026-08-31T13:00:00Z', '2026-09-04T12:00:00Z');
  equal(sent.length, 1, 'once');
});
