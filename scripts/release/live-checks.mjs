// The comparisons early-checks.sh makes with what it reads from the live database. Reads text on stdin and files here: no network, no database.
//   node live-checks.mjs guard  <file.sql>                                                        may this file be run as a read-only check?
//   node live-checks.mjs ledger <migrations folder> <plan.json> <folder with the release files>   < output of ledger.sql
//   node live-checks.mjs state  <plan.json>                                                       < output of the plan's state file
// Every difference is printed, never only the first: on 25 Dec 2026 the receipts release stopped twice on two differences that one run could have shown.
import { readFileSync, readdirSync, realpathSync } from 'node:fs';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { NEEDS_FILE_FROM } from '../ci/check-release-contracts.mjs';

// A live change without a file here stops from this number on. It is the day this check was written, not NEEDS_FILE_FROM: the numbers in this repository run
// ahead of the clock, and a change made with a tool is stamped with the real time, so it gets a LOWER number than the newest files.
export const LIVE_NEEDS_FILE_FROM = '20261225000000';
const lines = (text) => text.replace(/\r/g, '').split('\n').map((l) => l.trimEnd());

/** One read-only transaction that only reads: begin transaction read only; selects; rollback; with plain quotes only, and no psql command but pset and echo. */
export function readsOnly(sql) {
  const bare = sql.replace(/^\uFEFF/, '').replace(/'(?:''|[^'])*'|--.*$|\/\*[\s\S]*?\*\//gm, (m) => (m[0] === "'" ? "''" : ' '));
  if (/`/.test(sql) || /[$"]|\be''/i.test(bare) || (bare.match(/\\\w*|\\./g) ?? []).some((c) => !/^\\(pset|echo)$/.test(c))) return false;
  const parts = bare.replace(/^\s*\\.*$/gm, '').split(';').map((p) => p.trim());
  return parts.pop() === '' && /^begin transaction( isolation level repeatable read)? read only$/i.test(parts.shift() ?? '') && /^rollback$/i.test(parts.pop() ?? '')
    && parts.length > 0 && parts.every((p) => /^(select|with)\s|^set local timezone to ''$/i.test(p));
}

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
    else if (!here.has(v)) { if (v >= LIVE_NEEDS_FILE_FROM) out.push(`NOT OK  ${v} ${name}: live, but its file is not here. Bring the file into main first`); }
    else if (v >= NEEDS_FILE_FROM && here.get(v) !== name) out.push(`NOT OK  ${v}: live as ${name}, here as ${here.get(v)}`);
  }
  for (const [v, name] of here) {
    if (v >= NEEDS_FILE_FROM && !live.has(v) && !ours.has(v)) out.push(`NOT OK  ${v} ${name}: the file is here, but it is neither live nor part of this release`);
  }
  return out.length ? out : ['ok      every recent database change that is live has its file here, and the other way round'];
}

/** Every expected line must be in the answer, word for word. The answer's other lines are always printed: a RUN file may need them. */
export function compareState(text, expect) {
  const got = lines(text).filter((l) => /^[A-Z] /.test(l));
  const missing = expect.filter((e) => !got.includes(e));
  return [...missing.map((m) => `NOT OK  the live state has no line "${m}"`),
    ...(missing.length ? [] : [`ok      the live state reads as expected (${expect.length} lines)`]),
    ...got.filter((l) => !expect.includes(l)).map((l) => `        it reads: ${l}`)];
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  const [mode, a, planFile, root] = process.argv.slice(2);
  const json = (file) => JSON.parse(readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
  let out;
  if (mode === 'guard') out = [readsOnly(readFileSync(a, 'utf8')) ? 'ok' : 'NOT OK'];
  else if (mode === 'state') out = compareState(readFileSync(0, 'utf8'), json(a).state.expect);
  else {
    const release = [];
    out = [];
    for (const c of json(planFile).contracts ?? []) {
      try { release.push(...json(join(root, c)).migrations.map((m) => basename(m))); } catch { out.push(`NOT OK  ${c} could not be read, so its changes are not in this comparison`); }
    }
    out.push(...compareLedger(readFileSync(0, 'utf8'), readdirSync(a), release));
  }
  console.log(out.join('\n'));
}
