#!/usr/bin/env node
// gw-check.mjs: the guest-words-dec25 release checker. Reads only: it never deploys and never prints a secret or a file's text.
//
// Live check (on the laptop; needs the Supabase CLI signed in, as for every Cascade release):
//   node gw-check.mjs live --repo <git worktree> --ref <full sha> [--only a,b] [--jwt] [--coverage]
//     Downloads each function's LIVE source one slug at a time (`supabase functions download <slug> --use-api`, the way
//     scripts/check-deploy-drift.mjs does it: an unnamed download serves stale source) and compares every file with the same path at <ref>,
//     with every carriage return removed first (live keeps some functions with Windows line endings: lesson 10).
//     --jwt       each function's verify_jwt must be the one in gw-functions.json (a deploy without the right flag would flip it).
//     --coverage  every changed file of this release that the function imports (directly or not) must be among the files compared,
//                 so "same" really covers the file this release changes.
//     Prints ok / NOT OK per function, then GW CHECK OK or GW CHECK STOP (exit 1).
//   node gw-check.mjs versions save|check|after <file>     (stdin: `supabase functions list --project-ref <ref> -o json`)
//     save: write the versions down; check: same = ok, moved = say so (exit 1; the code compare decides, see RUN.md);
//     after: every function of this release up by exactly one.
//
// Offline (here and on the laptop, no network): node gw-check.mjs rehearse --repo <git worktree>
//   1. each function's import graph at the base and at the head of PR 179: the same files, and the files whose text differs are exactly this
//      release's changed files (tests aside) that the function imports;
//   2. fake "live" trees made from the base with Windows line endings: the live check against the base says ok, against the head names the
//      changed files only; fake trees from the head: ok against the head. This proves the checker, and that the release deploys exactly the
//      head's files and the undo exactly the base's.
//   node gw-check.mjs live ... --from-dir <dir>   reads <dir>/<slug>/supabase/functions/** and <dir>/list.json in place of Supabase.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, posix, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const CFG = JSON.parse(readFileSync(join(HERE, 'gw-functions.json'), 'utf8'));
const REF = CFG.project_ref;
const SLUGS = CFG.deploy_order.map((f) => f.slug);
const JWT = Object.fromEntries(CFG.deploy_order.map((f) => [f.slug, f.verify_jwt]));
const CHANGED = CFG.changed_files.filter((f) => !/\.test\.ts$/.test(f));
const args = process.argv.slice(2);
const mode = args[0];
const opt = (n) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : null; };
const flag = (n) => args.includes(n);
const win = process.platform === 'win32';
const noCR = (b) => b.toString('utf8').replace(/\r/g, '');

const git = (repo, a) => execFileSync('git', ['-c', 'safe.directory=*', '-C', repo, ...a], { encoding: 'buffer', maxBuffer: 64 << 20, stdio: ['ignore', 'pipe', 'ignore'] });
const SHOWN = new Map();
const show = (repo, ref, path) => {
  const k = `${repo}\0${ref}\0${path}`;
  if (!SHOWN.has(k)) { let v = null; try { v = git(repo, ['show', `${ref}:${path}`]); } catch { v = null; } SHOWN.set(k, v); }
  return SHOWN.get(k);
};

/** Every file a function's index.ts reaches through relative imports, read from git at <ref>. Remote imports (https:, npm:, jsr:) are not files here. */
export function graph(repo, ref, slug) {
  const pat = /(?:import|export)\s[^'"]*?from\s*['"]([^'"]+)['"]|import\s*\(\s*['"]([^'"]+)['"]\s*\)|import\s+['"]([^'"]+)['"]/g;
  const seen = new Set();
  const walk = (p) => {
    if (seen.has(p)) return;
    const src = show(repo, ref, p);
    if (src === null) return;
    seen.add(p);
    for (const m of src.toString('utf8').matchAll(pat)) {
      const s = m[1] ?? m[2] ?? m[3];
      if (s.startsWith('.')) walk(posix.normalize(posix.join(posix.dirname(p), s)));
    }
  };
  walk(`supabase/functions/${slug}/index.ts`);
  return seen;
}

function walkDir(dir, base = dir, out = []) {
  if (!existsSync(dir)) return out;
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) walkDir(p, base, out); else out.push(relative(base, p).split(sep).join('/'));
  }
  return out;
}
const firstDiffLine = (a, b) => { const A = noCR(a).split('\n'), B = noCR(b).split('\n'); for (let i = 0; i < Math.max(A.length, B.length); i++) if (A[i] !== B[i]) return i + 1; return null; };

let SUPABASE = null;
function cli(cliArgs, cwd) {
  // The Supabase CLI as the earlier releases ran it: `supabase` on PATH, else npx. Its login is the laptop's own; no token is read or printed here.
  const run = (cmd, a) => execFileSync(cmd, a, { cwd, encoding: 'buffer', shell: win, maxBuffer: 64 << 20, stdio: ['ignore', 'pipe', 'pipe'], timeout: 180_000 });
  if (!SUPABASE) { try { run('supabase', ['--version']); SUPABASE = ['supabase']; } catch { SUPABASE = ['npx', '--yes', 'supabase@latest']; } }
  return run(SUPABASE[0], [...SUPABASE.slice(1), ...cliArgs]);
}
function listDeployed(fromDir) {
  const raw = fromDir ? readFileSync(join(fromDir, 'list.json'), 'utf8') : cli(['functions', 'list', '--project-ref', REF, '-o', 'json']).toString('utf8');
  return JSON.parse(raw.slice(raw.indexOf('[')));
}
function liveTree(slug, fromDir, tmp) {
  if (fromDir) return join(fromDir, slug, 'supabase', 'functions');
  const dest = join(tmp, slug);
  mkdirSync(dest, { recursive: true });
  cli(['functions', 'download', slug, '--project-ref', REF, '--use-api'], dest); // always one named slug
  return join(dest, 'supabase', 'functions');
}

/** The live check. Returns the lines and whether everything was ok. */
export function liveCheck({ repo, ref, only, jwt, coverage, fromDir }) {
  const out = []; let bad = 0;
  const say = (ok, s) => { out.push(`${ok ? 'ok     ' : 'NOT OK '} ${s}`); if (!ok) bad++; };
  if (!/^[0-9a-f]{40}$/.test(ref ?? '')) return { lines: ['NOT OK  --ref must be a full 40-character commit'], ok: false };
  try { git(repo, ['cat-file', '-e', `${ref}^{commit}`]); } catch { return { lines: [`NOT OK  ${ref} is not in ${repo} (git fetch first)`], ok: false }; }
  const slugs = only ?? SLUGS;
  let deployed;
  try { deployed = listDeployed(fromDir); } catch (e) { return { lines: [`NOT OK  the live function list could not be read (${String(e.message ?? e).split('\n')[0].slice(0, 120)})`], ok: false }; }
  const tmp = fromDir ? null : mkdtempSync(join(tmpdir(), 'gw-check-'));
  try {
    for (const slug of slugs) {
      const d = deployed.find((f) => f.slug === slug);
      if (!d) { say(false, `${slug}: not deployed`); continue; }
      if (jwt) say(Boolean(d.verify_jwt) === JWT[slug], `${slug}: verify_jwt ${Boolean(d.verify_jwt)} (expected ${JWT[slug]})`);
      let root;
      try { root = liveTree(slug, fromDir, tmp); } catch (e) { say(false, `${slug}: the live source could not be downloaded (${String(e.message ?? e).split('\n')[0].slice(0, 120)})`); continue; }
      const files = walkDir(root).sort();
      if (!files.length) { say(false, `${slug}: the download held no files`); continue; }
      const differs = [], missing = [];
      for (const rel of files) {
        const want = show(repo, ref, `supabase/functions/${rel}`);
        if (want === null) { missing.push(rel); continue; }
        const live = readFileSync(join(root, rel));
        if (noCR(live) !== noCR(want)) differs.push(`${rel}:${firstDiffLine(want, live)}`);
      }
      const v = d.version !== undefined ? ` (version ${d.version})` : '';
      // A live file with no counterpart at <ref> is named, not a stop (as in check-deploy-drift.mjs), unless no file has one: then the slug is not this code at all.
      const allMissing = missing.length === files.length;
      if (!differs.length && !allMissing) say(true, `${slug}: live code equals ${ref.slice(0, 8)}, ${files.length - missing.length} files, line endings ignored${v}`);
      else say(false, `${slug}: live code is not ${ref.slice(0, 8)}${v}${differs.length ? `; differs: ${differs.join(', ')}` : ''}${allMissing ? '; none of its files is in the repository' : ''}`);
      if (missing.length && !allMissing) out.push(`note    ${slug}: live files with no counterpart in ${ref.slice(0, 8)}: ${missing.slice(0, 6).join(', ')}`);
      if (coverage) {
        const need = [...graph(repo, ref, slug)].filter((p) => CHANGED.includes(p)).map((p) => p.replace(/^supabase\/functions\//, ''));
        const gone = need.filter((p) => !files.includes(p));
        say(!gone.length, `${slug}: the compared files include ${need.length ? need.join(', ') : 'no changed file (it imports none)'}${gone.length ? `; NOT compared: ${gone.join(', ')}` : ''}`);
      }
    }
  } finally { if (tmp) rmSync(tmp, { recursive: true, force: true }); }
  return { lines: out, ok: bad === 0 };
}

function versions(sub, file) {
  const text = readFileSync(0, 'utf8');
  let now;
  try { now = Object.fromEntries(JSON.parse(text.slice(text.indexOf('['))).filter((f) => SLUGS.includes(f.slug)).map((f) => [f.slug, Number(f.version)])); }
  catch { console.log('NOT OK  the function list could not be read (pipe `supabase functions list --project-ref <ref> -o json` in)'); return 1; }
  const miss = SLUGS.filter((s) => !now[s]);
  if (miss.length) { console.log(`NOT OK  no version for ${miss.join(', ')}`); return 1; }
  if (sub === 'save') { writeFileSync(file, SLUGS.map((s) => `${s} ${now[s]}`).join('\n') + '\n'); SLUGS.forEach((s) => console.log(`saved   ${s} ${now[s]}`)); return 0; }
  const was = Object.fromEntries(readFileSync(file, 'utf8').split(/\r?\n/).filter(Boolean).map((l) => { const [s, v] = l.split(' '); return [s, Number(v)]; }));
  let bad = 0;
  for (const s of SLUGS) {
    const want = sub === 'after' ? was[s] + 1 : was[s];
    if (now[s] === want) console.log(`${sub === 'after' ? 'ok     ' : 'same   '} ${s} ${was[s]}${sub === 'after' ? ` -> ${now[s]}` : ''}`);
    else { bad = 1; console.log(sub === 'after' ? `NOT OK  ${s} ${was[s]} -> ${now[s]} (expected ${want})` : `moved   ${s} ${was[s]} -> ${now[s]}: the code compare decides (same code = write the new number down and go on; other code = STOP)`); }
  }
  return bad;
}

/** Offline rehearsal: see the header. */
function rehearse(repo) {
  const base = CFG.base_sha, head = CFG.head_sha;
  const lines = []; let bad = 0;
  const say = (ok, s) => { lines.push(`${ok ? 'ok     ' : 'NOT OK '} ${s}`); if (!ok) bad++; };
  // the PR's own diff is exactly the changed files of gw-functions.json
  const diff = git(repo, ['diff', '--name-only', base, head]).toString('utf8').split('\n').filter(Boolean).sort();
  say(JSON.stringify(diff) === JSON.stringify([...CFG.changed_files].sort()), `PR 179 changes exactly the ${CFG.changed_files.length} files listed (${diff.length} changed)`);
  // the plan's function list and the deploy list are the same set, and it is every function that bundles a changed file
  const plan = JSON.parse(readFileSync(join(HERE, 'plan.json'), 'utf8'));
  say(JSON.stringify([...plan.functions].sort()) === JSON.stringify([...SLUGS].sort()), `plan.json and gw-functions.json name the same ${SLUGS.length} functions`);
  const all = git(repo, ['ls-tree', '--name-only', `${head}:supabase/functions`]).toString('utf8').split('\n').filter((s) => s && !s.startsWith('_') && show(repo, head, `supabase/functions/${s}/index.ts`) !== null);
  const hit = all.filter((s) => [...graph(repo, head, s)].some((p) => CHANGED.includes(p))).sort();
  say(JSON.stringify(hit) === JSON.stringify([...SLUGS].sort()), `the functions that import a changed file (${hit.length} of ${all.length}) are exactly the deploy list`);
  const tmp = mkdtempSync(join(tmpdir(), 'gw-rehearse-'));
  try {
    const list = [];
    for (const slug of SLUGS) {
      const gb = graph(repo, base, slug), gh = graph(repo, head, slug);
      const same = gb.size === gh.size && [...gb].every((p) => gh.has(p));
      say(same, `${slug}: the release and the undo send the same ${gh.size} files${same ? '' : ` (base ${gb.size}, head ${gh.size})`}`);
      const textDiff = [...gh].filter((p) => noCR(show(repo, base, p) ?? Buffer.from('')) !== noCR(show(repo, head, p))).sort();
      const expect = [...gh].filter((p) => CHANGED.includes(p)).sort();
      say(JSON.stringify(textDiff) === JSON.stringify(expect), `${slug}: only ${expect.map((p) => p.split('/').pop()).join(', ')} differ between undo and release`);
      // fake live trees: base text with Windows line endings, and head text as is
      for (const [which, ref, crlf] of [['base', base, true], ['head', head, false]]) {
        for (const p of gh) {
          const dest = join(tmp, which, slug, p);
          mkdirSync(dirname(dest), { recursive: true });
          const t = noCR(show(repo, ref, p) ?? Buffer.from(''));
          writeFileSync(dest, crlf ? t.replace(/\n/g, '\r\n') : t);
        }
      }
      list.push({ slug, version: 1, verify_jwt: JWT[slug] });
    }
    for (const which of ['base', 'head']) writeFileSync(join(tmp, which, 'list.json'), JSON.stringify(list));
    const run = (which, ref) => liveCheck({ repo, ref, jwt: true, coverage: true, fromDir: join(tmp, which) });
    const a = run('base', base); say(a.ok, `checker, live = base with Windows line endings, against the base: ${a.ok ? 'all ok (line endings ignored)' : a.lines.filter((l) => l.startsWith('NOT')).join(' | ')}`);
    const b = run('base', head);
    const named = b.lines.filter((l) => l.startsWith('NOT OK') && /differs:/.test(l));
    const onlyChanged = named.length === SLUGS.length && named.every((l) => l.split('differs: ')[1].split(', ').every((x) => CHANGED.includes('supabase/functions/' + x.split(':')[0])));
    say(!b.ok && onlyChanged, `checker, live = base, against the head: stops on all ${named.length} functions and names only the changed files`);
    const c = run('head', head); say(c.ok, `checker, live = head (after the release), against the head: ${c.ok ? 'all ok' : 'NOT ok'}`);
    // a wrong verify_jwt is caught
    const flipped = list.map((f) => (f.slug === 'guest-reply-draft' ? { ...f, verify_jwt: false } : f));
    writeFileSync(join(tmp, 'head', 'list.json'), JSON.stringify(flipped));
    const d = run('head', head); say(!d.ok && d.lines.some((l) => /guest-reply-draft: verify_jwt false \(expected true\)/.test(l)), 'checker catches a function deployed with the wrong sign-in setting');
    // a file that differs in one character is caught
    const p = join(tmp, 'head', 'guest-messages', 'supabase/functions/guest-messages/stay.ts');
    writeFileSync(p, readFileSync(p, 'utf8').replace('readMissing', 'readMissinG'));
    writeFileSync(join(tmp, 'head', 'list.json'), JSON.stringify(list));
    const e = run('head', head); say(!e.ok && e.lines.some((l) => /guest-messages: live code is not .*stay\.ts:/.test(l)), 'checker catches a one-character difference and names the file and line');
  } finally { rmSync(tmp, { recursive: true, force: true }); }
  lines.forEach((l) => console.log(l));
  console.log(bad ? 'REHEARSAL STOP' : 'REHEARSAL OK');
  return bad ? 1 : 0;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === (await import('node:fs')).realpathSync(process.argv[1])) {
  const repo = opt('--repo') ?? process.cwd();
  if (mode === 'live') {
    const only = opt('--only') ? opt('--only').split(',').map((s) => s.trim()).filter(Boolean) : null;
    const unknown = (only ?? []).filter((s) => !SLUGS.includes(s));
    if (unknown.length) { console.log(`NOT OK  not a function of this release: ${unknown.join(', ')}`); process.exit(2); }
    const r = liveCheck({ repo, ref: opt('--ref'), only, jwt: flag('--jwt'), coverage: flag('--coverage'), fromDir: opt('--from-dir') });
    r.lines.forEach((l) => console.log(l));
    console.log(r.ok ? 'GW CHECK OK' : 'GW CHECK STOP');
    process.exit(r.ok ? 0 : 1);
  } else if (mode === 'versions' && ['save', 'check', 'after'].includes(args[1]) && args[2]) process.exit(versions(args[1], args[2]));
  else if (mode === 'rehearse') process.exit(rehearse(repo));
  else { console.error('usage: gw-check.mjs live --repo <dir> --ref <sha> [--only a,b] [--jwt] [--coverage] [--from-dir <dir>] | versions save|check|after <file> | rehearse --repo <dir>'); process.exit(2); }
}
