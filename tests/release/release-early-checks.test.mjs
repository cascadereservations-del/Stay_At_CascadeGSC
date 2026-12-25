// The early checks, the online release checker and the wait for the app, run against stand-ins for gh, ssh, supabase and the live site.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { chmodSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { spawn, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { delimiter, join, resolve } from 'node:path';
import test from 'node:test';
import { checkReleases } from '../../scripts/ci/check-release-contracts.mjs';
import { replacedBy, replacedTwice } from '../../scripts/release/replaced-twice.mjs';

const root = resolve(import.meta.dirname, '..', '..');
const HEAD = 'a'.repeat(40);
const BASE = 'b'.repeat(40);

const SAFE = 'create or replace function public.one() returns int language sql as $$ select 1 $$;';
function contract(migrations) {
  return {
    schema_version: 1, release_id: 'fixture_one', phase: 'expand', source: { branch: 'x', commit: HEAD },
    migrations: Object.keys(migrations),
    migration_sha256: Object.fromEntries(Object.entries(migrations).map(([n, sql]) => [n, createHash('sha256').update(sql).digest('hex')])),
    backup: { required: true, restore_point: 'set', verified_at: '2026-12-25T00:00:00Z' },
    forward_verification: [{ name: 'one', query: 'select true', expect: true }],
    rollback: { strategy: 'compensating', safe_until: 'first write', steps: ['undo'] },
    feature_flags: [{ name: 'none' }], approvals: { production_required: true }, stop_conditions: ['any'],
  };
}
/** A small repository: { release file name: { migration name: sql } }. */
function repo(releases) {
  const dir = mkdtempSync(join(tmpdir(), 'release-'));
  mkdirSync(join(dir, 'supabase', 'releases'), { recursive: true });
  mkdirSync(join(dir, 'supabase', 'migrations'), { recursive: true });
  for (const [name, migrations] of Object.entries(releases)) {
    writeFileSync(join(dir, 'supabase', 'releases', name), JSON.stringify(contract(migrations)));
    for (const [m, sql] of Object.entries(migrations)) writeFileSync(join(dir, 'supabase', 'migrations', m), sql);
  }
  return dir;
}

test('every release file in the repository passes the online checker', () => {
  assert.deepEqual(checkReleases(root).errors, []);
});

test('the online checker refuses what stopped the pricing release on 24 Dec', () => {
  const dir = repo({ 'a.release.json': { '20270301000000_a.sql': 'delete from public.discounts;' } });
  assert.match(checkReleases(dir).errors.join('\n'), /destructive SQL is not allowed in expand phase \(DELETE FROM\)/);
});

test('a new migration needs a release file and its own version number', () => {
  const dir = repo({ 'a.release.json': { '20270301000000_a.sql': SAFE } });
  writeFileSync(join(dir, 'supabase', 'migrations', '20270301000000_b.sql'), SAFE);
  const text = checkReleases(dir).errors.join('\n');
  assert.match(text, /20270301000000_b\.sql: no release file/);
  assert.match(text, /same version number as 20270301000000_a\.sql/);
});

test('functions replaced by two changes are named, comments and other schemas aside', () => {
  assert.deepEqual([...replacedBy('-- create function public.no()\nCREATE OR REPLACE FUNCTION "public"."Tick" (a int) x; create function b() x; create function auth.c() x;')], ['tick', 'b']);
  const dir = repo({
    'a.release.json': { '20270301000000_a.sql': SAFE },
    'b.release.json': { '20270302000000_b.sql': SAFE + 'create function public.two() returns int language sql as $$ select 2 $$;' },
  });
  assert.deepEqual(replacedTwice(dir, ['supabase/releases/a.release.json', 'supabase/releases/b.release.json']), ['one']);
});

// ---- early-checks.sh with stand-ins ---------------------------------------------------------------------------------

function early({ gh = {}, ssh = 'echo ready', secrets = '[{"name":"KEY_ONE"}]', drift = 0, plan = {}, releases, noSol = false } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'early-'));
  const bin = join(dir, 'bin');
  mkdirSync(bin);
  const tool = (name, body) => { writeFileSync(join(bin, name), `#!/usr/bin/env bash\n${body}\n`); chmodSync(join(bin, name), 0o755); };
  const answers = {
    'repos/cascadereservations-del/Stay_At_CascadeGSC': { permissions: { push: true } },
    'repos/cascadereservations-del/Stay_At_CascadeGSC/pulls/7': { state: 'open', head: { sha: HEAD }, base: { ref: 'main' }, mergeable: true },
    'repos/cascadereservations-del/Stay_At_CascadeGSC/branches/main': { commit: { sha: BASE } },
    [`repos/cascadereservations-del/Stay_At_CascadeGSC/compare/${BASE}...${HEAD}`]: { behind_by: 0 },
    [`repos/cascadereservations-del/Stay_At_CascadeGSC/commits/${HEAD}/check-runs?per_page=100`]: { check_runs: [{ name: 'database', status: 'completed', conclusion: 'success' }] },
    ...gh,
  };
  writeFileSync(join(dir, 'gh.json'), JSON.stringify(answers));
  tool('gh', `jq -e --arg k "$2" 'has($k)' "${dir}/gh.json" >/dev/null || exit 1\njq --arg k "$2" '.[$k]' "${dir}/gh.json" | jq -r "$4"`);
  tool('ssh', ssh);
  tool('supabase', `echo '${secrets}'`);
  const sol = join(dir, 'sol', 'scripts');
  mkdirSync(sol, { recursive: true });
  writeFileSync(join(sol, 'check-deploy-drift.mjs'), `console.log(${drift} ? '! door-codes  deployed differs from HEAD' : 'in sync'); process.exit(${drift});`);
  for (const f of ['url', 'pass']) writeFileSync(join(dir, f), 'x');
  const db = repo(releases ?? { 'a.release.json': { '20270301000000_a.sql': SAFE } });
  writeFileSync(join(dir, 'plan.json'), JSON.stringify({
    pins: [{ repo: 'Stay_At_CascadeGSC', pr: 7, head: HEAD, base: 'main', base_sha: BASE }],
    contracts: ['supabase/releases/a.release.json'], functions: ['door-codes'], secrets: ['KEY_ONE'], ...plan,
  }));
  const r = spawnSync('bash', [join(root, 'scripts', 'release', 'early-checks.sh'), join(dir, 'plan.json')], {
    encoding: 'utf8',
    env: { ...process.env, PATH: bin + delimiter + process.env.PATH, CASCADE_SSH_BIN: join(bin, 'ssh'), DB_DIR: db, SOL_DIR: noSol ? '' : join(dir, 'sol'),
      CASCADE_SUPABASE_URL_FILE: join(dir, 'url'), CASCADE_SUPABASE_PASSPHRASE_FILE: join(dir, 'pass') },
  });
  return { status: r.status, out: r.stdout + r.stderr };
}
const stops = (result, pattern) => {
  assert.equal(result.status === 0, false, result.out);
  assert.match(result.out, pattern);
  assert.match(result.out, /EARLY CHECKS STOP/);
};

test('a ready release passes', () => {
  const r = early();
  assert.equal(r.status, 0, r.out);
  assert.match(r.out, /EARLY CHECKS OK/);
  assert.doesNotMatch(r.out, /NOT OK/);
});

test('the wrong GitHub account stops it (3.11.12 lost 11 minutes on this)', () => {
  stops(early({ gh: { 'repos/cascadereservations-del/Stay_At_CascadeGSC': { permissions: { push: false } } } }), /NOT OK {2}GitHub account can merge in Stay_At_CascadeGSC/);
});

test('a backup host that does not answer stops it', () => {
  stops(early({ ssh: 'exit 255' }), /NOT OK {2}alfred does not answer/);
});

test('live function code that differs stops it, and so does a missing functions worktree', () => {
  stops(early({ drift: 1 }), /door-codes {2}deployed differs/);
  stops(early({ noSol: true }), /SOL_DIR is not a worktree/);
});

test('moved branches, unfinished or missing checks and a missing secret stop it', () => {
  const R = 'repos/cascadereservations-del/Stay_At_CascadeGSC';
  stops(early({ gh: { [`${R}/branches/main`]: { commit: { sha: HEAD } } } }), /main has not moved: is a{40}/);
  stops(early({ gh: { [`${R}/compare/${BASE}...${HEAD}`]: { behind_by: 2 } } }), /commits behind\): is 2, expected 0/);
  stops(early({ gh: { [`${R}/commits/${HEAD}/check-runs?per_page=100`]: { check_runs: [{ name: 'browser', status: 'in_progress', conclusion: null }] } } }), /browser: in_progress/);
  stops(early({ gh: { [`${R}/commits/${HEAD}/check-runs?per_page=100`]: { check_runs: [] } } }), /none ran/);
  stops(early({ secrets: '[]' }), /KEY_ONE: Not set/);
});

test('two changes to one function stop it until the plan says the last one holds both', () => {
  const releases = { 'a.release.json': { '20270301000000_a.sql': SAFE }, 'b.release.json': { '20270302000000_b.sql': SAFE } };
  const contracts = ['supabase/releases/a.release.json', 'supabase/releases/b.release.json'];
  stops(early({ releases, plan: { contracts } }), /NOT OK {2}one is replaced by more than one change/);
  const r = early({ releases, plan: { contracts, replaces_together: ['one'] } });
  assert.equal(r.status, 0, r.out);
});

test('a plan with nothing pinned or a short commit is a stop, never an empty pass', () => {
  stops(early({ plan: { pins: [] } }), /pins no pull request/);
  stops(early({ plan: { pins: [{ repo: 'Stay_At_CascadeGSC', pr: 7, head: 'abc1234', base: 'main', base_sha: BASE }] } }), /full 40-character commits/);
});

test('the backup stops with a reason when the host hangs on a quick call, instead of waiting', () => {
  const dir = mkdtempSync(join(tmpdir(), 'backup-'));
  writeFileSync(join(dir, 'ssh'), '#!/usr/bin/env bash\n[[ "$*" == *"rm -rf"* ]] || exec sleep 30\n');
  chmodSync(join(dir, 'ssh'), 0o755);
  writeFileSync(join(dir, 'url'), ['postgres', '://u:p@localhost/postgres'].join(''));
  writeFileSync(join(dir, 'pass'), 'x');
  const started = Date.now();
  const r = spawnSync('bash', [join(root, 'scripts', 'recovery', 'p5', 'supabase-backup-over-alfred.sh')], {
    encoding: 'utf8', timeout: 20000,
    env: { ...process.env, CASCADE_SSH_BIN: join(dir, 'ssh'), CASCADE_SSH_QUICK_SECONDS: '1', CASCADE_BACKUP_DIR: join(dir, 'sets'),
      CASCADE_SUPABASE_URL_FILE: join(dir, 'url'), CASCADE_SUPABASE_PASSPHRASE_FILE: join(dir, 'pass') },
  });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /did not answer in time/);
  assert.ok(Date.now() - started < 15000);
});

// ---- wait-for-app.sh ------------------------------------------------------------------------------------------------

function waitFor(files, args) {
  return new Promise((done) => {
    const server = createServer((q, s) => { const body = files[new URL(q.url, 'http://x').pathname.slice(1)]; s.statusCode = body ? 200 : 404; s.end(body ?? ''); });
    server.listen(0, '127.0.0.1', () => {
      const p = spawn('bash', [join(root, 'scripts', 'release', 'wait-for-app.sh'), ...args], { env: { ...process.env, no_proxy: '*', CASCADE_WAIT_STEP: '1', CASCADE_STAFF_URL: `http://127.0.0.1:${server.address().port}` } });
      let out = '';
      p.stdout.on('data', (d) => { out += d; }); p.stderr.on('data', (d) => { out += d; });
      p.on('close', (status) => { server.close(); done({ status, out }); });
    });
  });
}

test('the wait ends when both live files are the new version, and not on a look-alike', async () => {
  const live = { 'sw.js': "const CACHE_NAME = 'cs-shell-v162';", 'app.js': "version: '3.11.16'," };
  assert.equal((await waitFor(live, ['3.11.16', 'cs-shell-v162', '3'])).status, 0);
  assert.equal((await waitFor(live, ['3.11.1', 'cs-shell-v162', '1'])).status, 1);
  assert.equal((await waitFor(live, ['3.11.16', 'cs-shell-v16', '1'])).status, 1);
});
