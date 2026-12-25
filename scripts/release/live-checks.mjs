// The two comparisons early-checks.sh makes with what it read from the live database. Reads text on stdin and files here: no network, no database.
//   node live-checks.mjs ledger <migrations folder> <plan.json> <folder with the release files>   < output of ledger.sql
//   node live-checks.mjs state <plan.json>                                                        < output of the plan's state file
// Every difference is printed, never only the first: on 25 Dec 2026 the receipts release stopped twice on two differences that one run could have shown.
import { readFileSync, readdirSync } from 'node:fs';
import { basename, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { NEEDS_FILE_FROM } from '../ci/check-release-contracts.mjs';

const lines = (text) => text.replace(/\r/g, '').split('\n').map((l) => l.trimEnd());

/** What is live against the files here. `files`: migration file names; `release`: the ones this release will apply. */
export function compareLedger(text, files, release) {
  const live = new Map();
  let end = null;
  for (const l of lines(text)) {
    const v = l.match(/^V (\S+) (.*)$/);
    if (v) live.set(v[1], v[2]);
    end = l.match(/^END (\d+)$/)?.[1] ?? end;
  }
  if (end === null || Number(end) !== live.size || !live.size) return ['NOT OK  the live list of database changes could not be read whole'];
  const here = new Map();
  for (const f of files) { const m = f.match(/^(\d{14})_(.+)\.sql$/); if (m) here.set(m[1], m[2]); }
  const ours = new Set(release.map((f) => f.slice(0, 14)));
  const out = [];
  for (const [v, name] of live) {
    if (ours.has(v)) out.push(`NOT OK  ${v} ${name}: part of this release, but already live`);
    else if (v < NEEDS_FILE_FROM) continue;
    else if (!here.has(v)) out.push(`NOT OK  ${v} ${name}: live, but its file is not here. Bring the file into main first`);
    else if (here.get(v) !== name) out.push(`NOT OK  ${v}: live as ${name}, here as ${here.get(v)}`);
  }
  for (const [v, name] of here) {
    if (v >= NEEDS_FILE_FROM && !live.has(v) && !ours.has(v)) out.push(`NOT OK  ${v} ${name}: the file is here, but it is neither live nor part of this release`);
  }
  if (!out.length) out.push(`ok      the live list of database changes is the repository's, from ${NEEDS_FILE_FROM} on`);
  const old = [...live].filter(([v]) => v < NEEDS_FILE_FROM && !here.has(v));
  if (old.length) out.push(`note    live with an older number and no file here (not a stop): ${old.map((x) => x.join(' ')).join(', ')}`);
  const first = [...ours].sort()[0];
  const later = first ? [...live.keys()].filter((v) => v > first && !ours.has(v)).sort() : [];
  if (later.length) out.push(`note    live already with a later number than this release: ${later.join(', ')}. The apply script goes by what is not live yet, so this is no stop`);
  return out;
}

/** Every expected line must be in the answer, word for word. The answer's other S lines are printed beside a difference. */
export function compareState(text, expect) {
  const got = lines(text);
  const missing = expect.filter((e) => !got.includes(e));
  if (!missing.length) return [`ok      the live state reads as expected (${expect.length} lines)`];
  const other = got.filter((l) => l.startsWith('S ') && !expect.includes(l));
  return [...missing.map((m) => `NOT OK  the live state has no line "${m}"`), ...other.map((l) => `        it reads: ${l}`)];
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))) {
  const [mode, a, planFile, root] = process.argv.slice(2);
  const json = (file) => JSON.parse(readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
  const text = readFileSync(0, 'utf8');
  let out;
  if (mode === 'state') out = compareState(text, json(a).state.expect);
  else {
    const release = [];
    const broken = [];
    for (const c of json(planFile).contracts ?? []) {
      try { release.push(...json(join(root, c)).migrations.map((m) => basename(m))); } catch { broken.push(`NOT OK  ${c} could not be read, so its changes are not in this comparison`); }
    }
    out = [...broken, ...compareLedger(text, readdirSync(a), release)];
  }
  console.log(out.join('\n'));
  process.exitCode = out.some((l) => l.startsWith('NOT OK')) ? 1 : 0;
}
