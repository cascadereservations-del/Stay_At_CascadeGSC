// V24 meter guard (D-354 / D-355 / D-461 / D-462): turns meter_guard_findings_v1 rows into verifier findings.
// Same table and D-368 auto-close as every other check: the key names the reading and the kind, so a fixed or admin-flagged row
// stops being returned by the RPC and apply_verifier_run_v1 closes the finding. Nothing here touches the cleaner.
import type { Finding } from './cards.ts';

export type MeterGuardRow = { reading_id?: unknown; kind?: unknown; severity?: unknown; details?: unknown };

const KINDS = ['meter_chain_broken', 'meter_photo_date', 'meter_same_number', 'meter_late_entry', 'meter_spike'];

/** One finding per RPC row; a row with an unknown kind or no reading id is skipped, never thrown on. */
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
 *  (keeps "Mark handled"), the same trick the governor uses. A missing RPC (SQL not applied yet) has no V24 findings to lose. */
export function v24Findings(
  res: { data?: unknown; error?: { code?: string; message?: string } | null },
  openV24: () => Promise<Finding[] | null>,
  isMissing: (e: { code?: string; message?: string }) => boolean,
): Promise<{ findings: Finding[]; carried: boolean; warn?: string }> {
  if (!res.error) return Promise.resolve({ findings: meterGuardFindings(res.data), carried: false });
  if (isMissing(res.error)) return Promise.resolve({ findings: [], carried: false });
  const warn = `meter_guard_findings_v1: ${res.error.message ?? 'error'}`;
  return openV24().then((open) => ({ findings: (open ?? []).filter((f) => f.check_id === 'V24'), carried: true, warn }));
}
