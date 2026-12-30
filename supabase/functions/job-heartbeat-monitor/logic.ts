import { createNotification } from '../_shared/notifications.ts';

export type JobHeartbeat = {
  job_name: string;
  expected_interval_seconds: number;
  last_started_at: string | null;
  last_succeeded_at: string | null;
  last_error_code: string | null;
  consecutive_failures: number;
  ops_risk: boolean;
};

export type StaleHeartbeat = JobHeartbeat & {
  reason_code: 'JOB_NEVER_SUCCEEDED' | 'JOB_CONSECUTIVE_FAILURE' | 'JOB_HEARTBEAT_STALE';
  stale_reference: string;
};

export type StaleJobNotification = {
  idempotency_key: string;
  route_class: 'finance' | 'ops';
  template_key: string;
  payload: Record<string, unknown>;
};

function parsedTime(value: string | null): number | null {
  if (!value) return null;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : null;
}

export function findStaleHeartbeats(rows: JobHeartbeat[], now = new Date()): StaleHeartbeat[] {
  const nowMs = now.getTime();
  return rows.flatMap((row) => {
    if (!Number.isInteger(row.expected_interval_seconds) || row.expected_interval_seconds < 60) return [];
    const lastStarted = parsedTime(row.last_started_at);
    const lastSucceeded = parsedTime(row.last_succeeded_at);
    const reference = lastSucceeded ?? lastStarted;
    if (reference === null) {
      return [{ ...row, reason_code: 'JOB_NEVER_SUCCEEDED' as const, stale_reference: 'never' }];
    }

    const graceMs = row.expected_interval_seconds * 1.5 * 1000;
    const failedAfterSuccess = row.consecutive_failures > 0
      && lastStarted !== null
      && (lastSucceeded === null || lastStarted > lastSucceeded);
    if (!failedAfterSuccess && nowMs - reference <= graceMs) return [];

    const reason = lastSucceeded === null
      ? 'JOB_NEVER_SUCCEEDED' as const
      : failedAfterSuccess
        ? 'JOB_CONSECUTIVE_FAILURE' as const
        : 'JOB_HEARTBEAT_STALE' as const;
    return [{ ...row, reason_code: reason, stale_reference: row.last_succeeded_at ?? 'never' }];
  });
}

function safeJobKey(jobName: string): string {
  return jobName.toLowerCase().replace(/[^a-z0-9_-]+/g, '-').slice(0, 64);
}

const manila = (now: Date) => new Date(now.getTime() + 8 * 3_600_000); // no daylight saving

/** Staff messages go out 06:00-20:00 Manila only (D-483 Q9). */
export function isSendingHour(now: Date): boolean {
  const hour = manila(now).getUTCHours();
  return hour >= 6 && hour < 20;
}

export function buildStaleJobNotifications(
  rows: StaleHeartbeat[],
  correlationId: string,
  now = new Date(),
): StaleJobNotification[] {
  // One alert per job, route and Manila day, whatever the reason or the last success.
  const day = manila(now).toISOString().slice(0, 10);
  return rows.flatMap((row) => {
    const fingerprint = `${safeJobKey(row.job_name)}:${day}`;
    const finance = createNotification({
      route: 'finance',
      template: 'finance.system_failure',
      fields: {
        job_name: row.job_name,
        reason_code: row.reason_code,
        correlation_id: correlationId,
        last_succeeded_at: row.last_succeeded_at ?? 'never',
        consecutive_failures: row.consecutive_failures,
      },
    });
    const notifications: StaleJobNotification[] = [{
      idempotency_key: `job.stale:finance:${fingerprint}`.slice(0, 160),
      route_class: 'finance',
      template_key: finance.template,
      payload: { ...finance.fields, rendered_text: finance.text },
    }];

    if (row.ops_risk) {
      const ops = createNotification({
        route: 'ops',
        template: 'ops.operational_risk',
        fields: {
          job_name: row.job_name,
          reason_code: row.reason_code,
          correlation_id: correlationId,
          impact: 'Scheduled operational checks require manual review.',
        },
      });
      notifications.push({
        idempotency_key: `job.stale:ops:${fingerprint}`.slice(0, 160),
        route_class: 'ops',
        template_key: ops.template,
        payload: { ...ops.fields, rendered_text: ops.text },
      });
    }
    return notifications;
  });
}

/** Once per Manila day: the direct Telegram alert (sent only while the alert router itself is down) is the one message nothing
 *  else dedupes, so app_settings 'job_heartbeat_direct_alert' keeps {date, fp}. Same pattern as rain-alert's rain_alert_sent_date. */
export const DIRECT_ALERT_KEY = 'job_heartbeat_direct_alert';
export const manilaDay = (now = new Date()): string => new Date(now.getTime() + 8 * 3_600_000).toISOString().slice(0, 10);
/** The fingerprint is the idempotency key without its route prefix (job:day), so the finance and ops rows of one run share it. */
export const alertFingerprint = (idempotencyKey: string): string => idempotencyKey.replace(/^job\.stale:[^:]+:/, '');
export function directAlertDue(prev: unknown, today: string, fp: string): boolean {
  const last = prev as { date?: unknown; fp?: unknown } | null | undefined;
  return !(last?.date === today && last?.fp === fp);
}

export type SentAlert = { idempotency_key: string; route_class: string; payload: Record<string, unknown> | null; created_at: string };

// Only alerts keyed by day (this version): older ones must not all announce recovery on install.
const DAILY_STOP = /^job\.stale:(finance|ops):[^:]+:\d{4}-\d{2}-\d{2}$/;

/** "Works again": once per stop (none yet since the newest alert) and at most once per job, route and Manila day. */
export function buildRecoveryNotifications(
  sent: SentAlert[],
  rows: JobHeartbeat[],
  stale: StaleHeartbeat[],
  correlationId: string,
  now = new Date(),
): StaleJobNotification[] {
  const day = manila(now).toISOString().slice(0, 10);
  const newest = new Map<string, SentAlert>();
  const told = new Map<string, number>();
  for (const row of sent) {
    const id = `${row.route_class}:${row.payload?.job_name}`;
    const at = Date.parse(row.created_at);
    if (row.idempotency_key.startsWith('job.ok:')) told.set(id, Math.max(at, told.get(id) ?? 0));
    else if (DAILY_STOP.test(row.idempotency_key) && at > Date.parse(newest.get(id)?.created_at ?? '1970-01-01')) newest.set(id, row);
  }
  const stopped = new Set(stale.map((row) => row.job_name));
  return [...newest].flatMap(([id, alert]) => {
    const row = rows.find((r) => r.job_name === alert.payload?.job_name);
    const succeeded = parsedTime(row?.last_succeeded_at ?? null);
    const alerted = Date.parse(alert.created_at);
    if (!row || stopped.has(row.job_name) || succeeded === null || succeeded <= alerted || (told.get(id) ?? 0) >= alerted) return [];
    const route = alert.route_class === 'ops' ? 'ops' as const : 'finance' as const;
    const note = createNotification(route === 'ops'
      ? { route, template: 'ops.operational_recovered', fields: { job_name: row.job_name, correlation_id: correlationId } }
      : { route, template: 'finance.system_recovered', fields: { job_name: row.job_name, correlation_id: correlationId, last_succeeded_at: row.last_succeeded_at } });
    return [{
      idempotency_key: `job.ok:${route}:${safeJobKey(row.job_name)}:${day}`,
      route_class: route,
      template_key: note.template,
      payload: { ...note.fields, rendered_text: note.text },
    }];
  });
}
