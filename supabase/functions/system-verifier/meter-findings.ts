// V24 meter guard (D-354 / D-355 / D-461 / D-462): turns meter_guard_findings_v1 rows into verifier findings.
// Same table and D-368 auto-close as every other check: the key names the reading and the kind, so a fixed or admin-flagged row
// stops being returned by the RPC and apply_verifier_run_v1 closes the finding. Nothing here touches the cleaner.
import type { Finding } from './cards.ts';

export type MeterGuardRow = { reading_id?: unknown; kind?: unknown; severity?: unknown; details?: unknown };

/** Raised when the RPC itself failed (N3): constant detail, so "Mark handled" sticks; closes itself on the next good run. */
const CHECK_FAILED: Finding = { key: 'V24:meter_check_failed', check_id: 'V24', severity: 'yellow', title: 'Meter reading check', detail: { kind: 'meter_check_failed' } };

const KINDS = ['meter_chain_broken', 'meter_span_twice', 'meter_gap_by_flag', 'meter_photo_date', 'meter_same_number', 'meter_late_entry', 'meter_spike'];

/** One finding per RPC row (details, fp included, pass through unchanged: R1 reads detail.fp); a row with an unknown kind or no reading id is skipped, never thrown on. */
export function meterGuardFindings(rows: unknown): Finding[] {
  if (!Array.isArray(rows)) return [];
  const out: Finding[] = [];
  for (const r of rows as MeterGuardRow[]) {
    const id = typeof r?.reading_id === 'string' ? r.reading_id : '';
    const kind = typeof r?.kind === 'string' ? r.kind : '';
    if (!id || !KINDS.includes(kind)) continue;
    const details = r.details && typeof r.details === 'object' ? r.details as Record<string, unknown> : {};
    out.push({
      key: `V24:${kind}:${id}`, check_id: 'V24', severity: r.severity === 'red' ? 'red' : 'yellow',
      title: 'Meter reading check', detail: { ...details, kind, reading_id: id },
    });
  }
  return out;
}

/** What V24 contributes to a daily run. apply_verifier_run_v1 closes every open finding of a check the run covered but did not raise,
 *  so a failed (not missing) RPC must not look like "nothing wrong": the open and acknowledged V24 rows are carried forward unchanged
 *  (keeps "Mark handled"), plus one card saying the check failed. If the open rows cannot be read either, this throws: the run fails
 *  and alerts, and nothing is closed. A missing RPC (SQL not applied yet) has no V24 findings to lose. */
export function v24Findings(
  res: { data?: unknown; error?: { code?: string; message?: string } | null },
  openV24: () => Promise<Finding[] | null>,
  isMissing: (e: { code?: string; message?: string }) => boolean,
): Promise<{ findings: Finding[]; carried: boolean; warn?: string }> {
  if (!res.error) return Promise.resolve({ findings: meterGuardFindings(res.data), carried: false });
  if (isMissing(res.error)) return Promise.resolve({ findings: [], carried: false });
  const warn = `meter_guard_findings_v1: ${res.error.message ?? 'error'}`;
  return openV24().then((open) => {
    if (!open) throw new Error(warn + '; open V24 findings unreadable too');
    return { findings: [...open.filter((f) => f.check_id === 'V24' && f.key !== CHECK_FAILED.key), CHECK_FAILED], carried: true, warn };
  });
}
