import { assertRoutePayloadSafe } from '../_shared/notifications.ts';
import {
  buildStaleJobNotifications,
  alertFingerprint,
  directAlertDue,
  manilaDay,
  findStaleHeartbeats,
  type JobHeartbeat,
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
  equal(text.includes('ends when the job runs again'), true, 'stop line');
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
