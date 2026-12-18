import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { checkEdgeAuth } from '../../scripts/audit/check-edge-auth.mjs';
import { scanTrackedFiles } from '../../scripts/audit/scan-secrets.mjs';

test('every deployed and local Edge Function has an explicit authority boundary', () => {
  const result = checkEdgeAuth();
  assert.deepEqual(result.errors, []);
  assert.ok(result.entries >= 22);
});

test('known unsafe recovered endpoints remain deployment-blocked', () => {
  const { blocked } = checkEdgeAuth();
  for (const slug of ['last-readings', 'upload-photo', 'submit-cleaning', 'calendar-sync']) {
    assert.ok(blocked.includes(slug), `${slug} must not be silently treated as public`);
  }
});

test('daily-digest and rain-alert are signed (cron secret), not blocked', () => {
  const { blocked } = checkEdgeAuth();
  for (const slug of ['daily-digest', 'rain-alert']) assert.ok(!blocked.includes(slug), slug + ' is signed now');
});

// cleaning_alert_cron_sig: missed-cleaning-alert left the blocked list on purpose; it now requires the cron secret (cronAuthFailure).
test('missed-cleaning-alert is signed (cron secret), not blocked', () => {
  const { blocked } = checkEdgeAuth();
  assert.ok(!blocked.includes('missed-cleaning-alert'), 'missed-cleaning-alert is signed now');
  const src = readFileSync('supabase/functions/missed-cleaning-alert/index.ts', 'utf8');
  const gate = src.indexOf("cronAuthFailure(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'))");
  assert.ok(gate > 0, 'the handler calls cronAuthFailure with CASCADE_CRON_SHARED_SECRET');
  assert.ok(gate < src.indexOf('createClient('), 'the gate runs before any database client is made');
  // v5: the release's no-op probe is read only after the gate, and answers before any client is made.
  const probe = src.indexOf('await probeKind(req)');
  assert.ok(probe > gate, 'the probe is read after the cron gate (an unsigned probe is a 401)');
  assert.ok(probe < src.indexOf('createClient('), 'the probe answers before any database client is made');
});

test('airbnb-email-sync is signed (Gmail workflow HMAC), not blocked', () => {
  const { blocked } = checkEdgeAuth();
  assert.ok(!blocked.includes('airbnb-email-sync'), 'airbnb-email-sync is signed now');
});

test('tracked source contains no high-confidence credential patterns', () => {
  assert.deepEqual(scanTrackedFiles(), []);
});
