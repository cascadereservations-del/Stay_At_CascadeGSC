#!/usr/bin/env node
// gw-check.mjs: the guest-words-dec25 release checker. Reads only: it never deploys and never prints a secret or a file's text.
//
// Live check (on the laptop; needs the Supabase CLI signed in, as for every Cascade release):
//   node gw-check.mjs live --repo <git worktree> --ref <full sha | live> [--only a,b] [--jwt] [--coverage]
//     Downloads each function's LIVE source one slug at a time (`supabase functions download <slug> --use-api`, the way
//     scripts/check-deploy-drift.mjs does it: an unnamed download serves stale source) and compares every file with the same path at <ref>,
//     with every carriage return removed first (live keeps some functions with Windows line endings: lesson 10).
//     --ref live  each function against its OWN live_ref in gw-functions.json (what it runs before the release): the base d5a1de72 for 9,
//                 93c3242c for airbnb-email-sync and messenger-concierge-canary (left behind by the 24 Dec pricing release). Used before the
//                 deploy and after an undo.
//     --jwt       each function's verify_jwt must be the one in gw-functions.json (a deploy without the right flag would flip it).
//     --coverage  every changed file of this release that the function imports (directly or not) must be among the files compared,
//                 so "same" really covers the file this release changes.
//     Prints ok / NOT OK per function, then GW CHECK OK or GW CHECK STOP (exit 1).
//   node gw-check.mjs versions save|check|after <file>     (stdin: `supabase functions list --project-ref <ref> -o json`)
//     save: write the versions down; check: same = ok, moved = say so (exit 1; the code compare decides, see RUN.md);
//     after: every function of this release up by exactly one.
//
// Offline (here and on the laptop, no network): node gw-check.mjs rehearse --repo <git worktree>
//   1. each function's import graph at its live_ref (what the undo deploys) and at the head of PR 179 (what the release deploys): for the 9 at
//      the base, the same files, and the files whose text differs are exactly this release's changed files (tests aside) that the function
//      imports; for the 2 at 93c3242c, the files that differ are listed, and are exactly the files of git diff 93c3242c..head they bundle;
//   2. fake "live" trees made from each function's live_ref with Windows line endings: the live check with --ref live says ok, against the base
//      stops on exactly the 2, against the head names only the files listed in 1; fake trees from the base: ok against the base; fake trees from
//      the head: ok against the head. This proves the checker, and that the release deploys exactly the head's files and the undo exactly each
//      function's live_ref files.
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
/** Each function's code before the release (its undo target): gw-functions.json deploy_order[].live_ref. */
const LIVE = Object.fromEntries(CFG.deploy_order.map((f) => [f.slug, f.live_ref]));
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
  const slugs = only ?? SLUGS;
  // --ref live: each function against its own live_ref; otherwise every function against the one commit given
  const refOf = (slug) => (ref === 'live' ? LIVE[slug] : ref);
  for (const r of new Set(slugs.map(refOf))) {
    if (!/^[0-9a-f]{40}$/.test(r ?? '')) return { lines: [`NOT OK  ${ref === 'live' ? 'every live_ref in gw-functions.json' : '--ref'} must be a full 40-character commit (or --ref live)`], ok: false };
    try { git(repo, ['cat-file', '-e', `${r}^{commit}`]); } catch { return { lines: [`NOT OK  ${r} is not in ${repo} (git fetch first)`], ok: false }; }
  }
  let deployed;
  try { deployed = listDeployed(fromDir); } catch (e) { return { lines: [`NOT OK  the live function list could not be read (${String(e.message ?? e).split('\n')[0].slice(0, 120)})`], ok: false }; }
  const tmp = fromDir ? null : mkdtempSync(join(tmpdir(), 'gw-check-'));
  try {
    for (const slug of slugs) {
      const ref = refOf(slug);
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
  const base = CFG.base_sha, head = CFG.head_sha, old = CFG.old_sha;
  const lines = []; let bad = 0;
  const say = (ok, s) => { lines.push(`${ok ? 'ok     ' : 'NOT OK '} ${s}`); if (!ok) bad++; };
  const short = (r) => r.slice(0, 8);
  const file = (p) => p.replace(/^supabase\/functions\//, '');
  // the PR's own diff is exactly the changed files of gw-functions.json
  const diff = git(repo, ['diff', '--name-only', base, head]).toString('utf8').split('\n').filter(Boolean).sort();
  say(JSON.stringify(diff) === JSON.stringify([...CFG.changed_files].sort()), `PR 179 changes exactly the ${CFG.changed_files.length} files listed (${diff.length} changed)`);
  // every function has its live_ref: the base, or the older commit the 24 Dec pricing release left two functions on
  const OWN = SLUGS.filter((s) => LIVE[s] !== base);
  const refsOk = /^[0-9a-f]{40}$/.test(old ?? '') && SLUGS.every((s) => LIVE[s] === base || LIVE[s] === old);
  say(refsOk && OWN.length === 2, `every function has its live_ref: ${SLUGS.length - OWN.length} at the base ${short(base)}, ${OWN.join(' and ')} at ${short(old ?? '')}`);
  let anc = true; try { git(repo, ['merge-base', '--is-ancestor', old, base]); } catch { anc = false; }
  say(anc, `${short(old)} is an ancestor of the base ${short(base)} (the undo worktree at ${short(old)} comes from the same fetch)`);
  // the plan: early-checks.sh compares plan.functions with the base; the rest are checked by gw-check against their own live_ref
  const plan = JSON.parse(readFileSync(join(HERE, 'plan.json'), 'utf8'));
  const atBase = SLUGS.filter((s) => LIVE[s] === base).sort();
  say(JSON.stringify([...plan.functions].sort()) === JSON.stringify(atBase), `plan.json functions (early checks, compared with the base) are exactly the ${atBase.length} functions whose live_ref is the base`);
  say(JSON.stringify([...(plan.functions_own_ref ?? [])].sort()) === JSON.stringify([...OWN].sort()), `plan.json functions_own_ref are exactly ${OWN.join(', ')}; with the ${atBase.length} they make the ${SLUGS.length} of gw-functions.json`);
  const all = git(repo, ['ls-tree', '--name-only', `${head}:supabase/functions`]).toString('utf8').split('\n').filter((s) => s && !s.startsWith('_') && show(repo, head, `supabase/functions/${s}/index.ts`) !== null);
  const hit = all.filter((s) => [...graph(repo, head, s)].some((p) => CHANGED.includes(p))).sort();
  say(JSON.stringify(hit) === JSON.stringify([...SLUGS].sort()), `the functions that import a changed file (${hit.length} of ${all.length}) are exactly the deploy list`);
  const tmp = mkdtempSync(join(tmpdir(), 'gw-rehearse-'));
  const ownDiff = {};
  try {
    const list = [];
    for (const slug of SLUGS) {
      const L = LIVE[slug];
      const gl = graph(repo, L, slug), gh = graph(repo, head, slug), gb = graph(repo, base, slug);
      const same = gl.size === gh.size && [...gl].every((p) => gh.has(p));
      say(same, `${slug}: the release (head) and the undo (${short(L)}) send the same ${gh.size} files${same ? '' : ` (undo ${gl.size}, head ${gh.size}; only in undo: ${[...gl].filter((p) => !gh.has(p)).map(file).join(', ') || '-'}; only in head: ${[...gh].filter((p) => !gl.has(p)).map(file).join(', ') || '-'})`}`);
      const union = [...new Set([...gl, ...gh])];
      const textDiff = union.filter((p) => noCR(show(repo, L, p) ?? Buffer.from('')) !== noCR(show(repo, head, p) ?? Buffer.from(''))).sort();
      if (L === base) {
        const expect = [...gh].filter((p) => CHANGED.includes(p)).sort();
        say(JSON.stringify(textDiff) === JSON.stringify(expect), `${slug}: only ${expect.map((p) => p.split('/').pop()).join(', ')} differ between undo and release`);
      } else {
        // the files this function bundles that git says changed between its live code and the head: the 24 Dec changes plus PR 179's
        const gitDiff = git(repo, ['diff', '--name-only', L, head]).toString('utf8').split('\n').filter(Boolean);
        const expect = union.filter((p) => gitDiff.includes(p)).sort();
        say(textDiff.length > 0 && JSON.stringify(textDiff) === JSON.stringify(expect), `${slug}: undo (${short(L)}) and release (head) differ in ${textDiff.length} files, exactly the ones git diff ${short(L)}..head names among its files: ${textDiff.map(file).join(', ')}`);
        const since = textDiff.filter((p) => !CHANGED.includes(p));
        const commits = git(repo, ['log', '--no-merges', '--format=%H', `${L}..${base}`, '--', ...since]).toString('utf8').split('\n').filter(Boolean);
        const named = CFG.old_changes ?? [];
        const match = commits.length === named.length && named.every((c) => commits.some((h) => h.startsWith(c)));
        say(match, `${slug}: the commits between ${short(L)} and the base that change ${since.map((p) => p.split('/').pop()).join(', ')} are exactly the 24 Dec ones named in RUN.md (${commits.map(short).join(', ')})`);
        ownDiff[slug] = textDiff;
      }
      // fake live trees: each function's live_ref, and the base, with Windows line endings; the head as is
      for (const [which, ref, files, crlf] of [['live', L, gl, true], ['base', base, gb, true], ['head', head, gh, false]]) {
        for (const p of files) {
          const dest = join(tmp, which, slug, p);
          mkdirSync(dirname(dest), { recursive: true });
          const t = noCR(show(repo, ref, p) ?? Buffer.from(''));
          writeFileSync(dest, crlf ? t.replace(/\n/g, '\r\n') : t);
        }
      }
      list.push({ slug, version: 1, verify_jwt: JWT[slug] });
    }
    for (const which of ['live', 'base', 'head']) writeFileSync(join(tmp, which, 'list.json'), JSON.stringify(list));
    const run = (which, ref) => liveCheck({ repo, ref, jwt: true, coverage: true, fromDir: join(tmp, which) });
    const differsOf = (r, slug) => { const l = r.lines.find((x) => x.startsWith(`NOT OK  ${slug}: live code is not`)); return l && /differs: /.test(l) ? l.split('differs: ')[1].split(', ').map((x) => x.split(':')[0]).sort() : null; };
    const a = run('base', base); say(a.ok, `checker, live = base with Windows line endings, against the base: ${a.ok ? 'all ok (line endings ignored)' : a.lines.filter((l) => l.startsWith('NOT')).join(' | ')}`);
    // the real state before the release (and after an undo): each function at its own live_ref
    const l1 = run('live', 'live'); say(l1.ok, `checker, live = each function's live_ref with Windows line endings, --ref live (the early check and the undo's proof): ${l1.ok ? 'all ok' : l1.lines.filter((l) => l.startsWith('NOT')).join(' | ')}`);
    const l2 = run('live', base);
    const stopped = SLUGS.filter((s) => l2.lines.some((x) => x.startsWith(`NOT OK  ${s}:`)));
    say(!l2.ok && JSON.stringify(stopped.sort()) === JSON.stringify([...OWN].sort()), `checker, live = live_refs, against the base alone: stops on exactly ${stopped.join(', ') || 'none'} (what the laptop's PART A saw)`);
    const b = run('base', head);
    const named = b.lines.filter((l) => l.startsWith('NOT OK') && /differs:/.test(l));
    const onlyChanged = named.length === SLUGS.length && named.every((l) => l.split('differs: ')[1].split(', ').every((x) => CHANGED.includes('supabase/functions/' + x.split(':')[0])));
    say(!b.ok && onlyChanged, `checker, live = base, against the head: stops on all ${named.length} functions and names only the changed files`);
    const l3 = run('live', head);
    const rightNames = SLUGS.every((s) => {
      const got = differsOf(l3, s);
      const want = (LIVE[s] === base ? [...graph(repo, head, s)].filter((p) => CHANGED.includes(p)) : ownDiff[s]).map(file).sort();
      return got && JSON.stringify(got) === JSON.stringify(want);
    });
    say(!l3.ok && rightNames, `checker, live = live_refs, against the head: stops on all ${SLUGS.length}, names only the changed files for the ${SLUGS.length - OWN.length} and exactly the listed files for ${OWN.join(', ')}`);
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
    // with --ref live, any other difference in a function at the older commit still stops
    const q = join(tmp, 'live', 'airbnb-email-sync', 'supabase/functions/messenger-concierge/persona.ts');
    writeFileSync(q, readFileSync(q, 'utf8').replace('welcome back', 'welcome bacK'));
    const f = run('live', 'live'); say(!f.ok && f.lines.some((l) => new RegExp(`airbnb-email-sync: live code is not ${short(old)}.*persona\\.ts:`).test(l)) && f.lines.filter((l) => l.startsWith('NOT OK')).length === 1, `checker with --ref live catches a one-character difference in airbnb-email-sync (at ${short(old)}) and stops on nothing else`);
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
  else { console.error('usage: gw-check.mjs live --repo <dir> --ref <sha|live> [--only a,b] [--jwt] [--coverage] [--from-dir <dir>] | versions save|check|after <file> | rehearse --repo <dir>'); process.exit(2); }
}
