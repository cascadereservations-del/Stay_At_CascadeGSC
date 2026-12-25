// Online check: every database change must pass the same release checker the laptop runs, before the owner is asked for a yes.
// Why: on 24 Dec 2026 the pricing release passed every online check, got its yes, and then stopped on the laptop at its first step, because this
// checker (verify-expand-contract.mjs) refused a DELETE that nobody had run it on. Reads files only: no network, no database.
//   node scripts/ci/check-release-contracts.mjs [--root <repo>]
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { verify } from '../migrations/verify-expand-contract.mjs';

// Live long ago, written before the present rules. Never add a new release here: fix its file instead.
export const OLD_FILES = new Set([
  '20260910_drop_ledger_reconciliation_backup.release.json',
  'notes_are_not_items_20270131.release.json',
]);
// From this version on every migration needs a release file; some older ones went live without one.
export const NEEDS_FILE_FROM = '20270204000000';

export function checkReleases(root) {
  const errors = [];
  const releases = join(root, 'supabase', 'releases');
  const migrations = join(root, 'supabase', 'migrations');
  const covered = new Map();
  const files = readdirSync(releases).filter((name) => name.endsWith('.release.json')).sort();
  for (const name of files) {
    let result;
    try { result = verify(root, join(releases, name)); } catch (error) { errors.push(`${name}: ${error.message}`); continue; }
    for (const m of result.contract.migrations ?? []) covered.set(m, [...(covered.get(m) ?? []), name]);
    if (!OLD_FILES.has(name)) for (const e of result.errors) errors.push(`${name}: ${e}`);
  }
  const versions = new Map();
  for (const m of existsSync(migrations) ? readdirSync(migrations).sort() : []) {
    const version = m.match(/^(\d{14})_[a-z0-9_]+\.sql$/)?.[1];
    if (!version || version < NEEDS_FILE_FROM) continue;
    if (!covered.has(m)) errors.push(`${m}: no release file in supabase/releases names it`);
    if (versions.has(version)) errors.push(`${m}: same version number as ${versions.get(version)}`);
    versions.set(version, m);
  }
  return { files: files.length, errors };
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))) {
  const at = process.argv.indexOf('--root');
  const { files, errors } = checkReleases(resolve(at >= 0 ? process.argv[at + 1] : process.cwd()));
  for (const e of errors) console.error(e);
  console.log(errors.length ? `release files: ${errors.length} problem(s) in ${files} files` : `release files: all ${files} pass`);
  process.exitCode = errors.length ? 1 : 0;
}
