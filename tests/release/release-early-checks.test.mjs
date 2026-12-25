// The early checks, the online release checker and the wait for the app, run against stand-ins for gh, ssh, supabase and the live site.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { spawn, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { delimiter, join, resolve } from 'node:path';
import test from 'node:test';
import { checkReleases } from '../../scripts/ci/check-release-contracts.mjs';
import { compareLedger, compareState, readsOnly } from '../../scripts/release/live-checks.mjs';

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
  writeFileSync(join(dir, 'supabase', 'migrations', '20270302000000_odd-name.sql'), SAFE);
  assert.match(checkReleases(dir).errors.join('\n'), /20270302000000_odd-name\.sql: no release file/);
});

// ---- early-checks.sh with stand-ins ---------------------------------------------------------------------------------

// The backup host: says ready, takes the SQL file, and answers with what the live database would say to it.
const LEDGER = ['V 20270204000000 advisor_evidence', 'END 1'];
const host = (ledger, state) => `case "$*" in
  *"echo ready"*) echo ready ;;
  *"cat > "*run.sql*) cat > "$STAND_IN/run.sql" ;;
  *"cat > "*) cat >/dev/null ;;
  *"bash -s"*) cat >/dev/null; if grep -q "'V '" "$STAND_IN/run.sql"; then printf '%s\\n' ${ledger.map((l) => `'${l}'`).join(' ')}; else printf '%s\\n' ${state.map((l) => `'${l}'`).join(' ')}; fi ;;
esac`;

function early({ gh = {}, ledger = LEDGER, state = [], stateSql, here = ['20270204000000_advisor_evidence.sql'], ssh = host(ledger, state), drift, driftFile, secrets = '[{"name":"KEY_ONE"}]', plan = {}, releases, noSol = false, account = true, url = ['postgres', '://u:p@localhost/postgres'].join('') } = {}) {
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
  tool('gh', `if [[ "$1 $2" == "auth token" ]]; then ${account ? `[[ "$4" == cascadereservations-del ]] && echo made-up-token` : 'exit 1'}; exit; fi
[[ -z "\${GH_TOKEN:-}" ]] || touch "${dir}/own-account"
jq -e --arg k "$2" 'has($k)' "${dir}/gh.json" >/dev/null || exit 1\njq --arg k "$2" '.[$k]' "${dir}/gh.json" | jq -r "$4"`);
  tool('ssh', ssh);
  tool('supabase', `[[ "$1" == functions ]] && echo '[{"slug":"door-codes","version":12}]' || echo '${secrets}'`);
  const sol = join(dir, 'sol', 'scripts');
  mkdirSync(sol, { recursive: true });
  writeFileSync(join(sol, 'check-deploy-drift.mjs'), driftFile ?? `console.log(${drift ?? 0} ? '! door-codes  deployed differs from HEAD' : 'in sync'); process.exit(${drift ?? 0});`);
  writeFileSync(join(dir, 'url'), url);
  writeFileSync(join(dir, 'pass'), 'x');
  const db = repo(releases ?? { 'a.release.json': { '20270301000000_a.sql': SAFE } });
  for (const m of here) writeFileSync(join(db, 'supabase', 'migrations', m), SAFE);
  if (stateSql) writeFileSync(join(dir, 'one-state.sql'), stateSql);
  writeFileSync(join(dir, 'plan.json'), JSON.stringify({
    pins: [{ repo: 'Stay_At_CascadeGSC', pr: 7, head: HEAD, base: 'main', base_sha: BASE }],
    contracts: ['supabase/releases/a.release.json'], functions: ['door-codes'], secrets: ['KEY_ONE'], ...plan,
  }));
  const r = spawnSync('bash', [join(root, 'scripts', 'release', 'early-checks.sh'), join(dir, 'plan.json')], {
    encoding: 'utf8',
    env: { ...process.env, GH_TOKEN: '', STAND_IN: dir, PATH: bin + delimiter + process.env.PATH, CASCADE_SSH_BIN: join(bin, 'ssh'), DB_DIR: db, SOL_DIR: noSol ? '' : join(dir, 'sol'),
      CASCADE_SUPABASE_URL_FILE: join(dir, 'url'), CASCADE_SUPABASE_PASSPHRASE_FILE: join(dir, 'pass') },
  });
  return { status: r.status, out: r.stdout + r.stderr, ownAccount: existsSync(join(dir, 'own-account')) };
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
  assert.match(r.out, /door-codes is version 12 now/);
});

test('the wrong GitHub account stops it (3.11.12 lost 11 minutes on this)', () => {
  stops(early({ gh: { 'repos/cascadereservations-del/Stay_At_CascadeGSC': { permissions: { push: false } } } }), /NOT OK {2}GitHub account can merge in Stay_At_CascadeGSC/);
});

test('the run takes the Cascade sign-in by itself, and never shows it', () => {
  const r = early();
  assert.ok(r.ownAccount, 'gh was called without the account of the release');
  assert.doesNotMatch(r.out, /made-up-token/);
  const none = early({ account: false });
  assert.equal(none.status, 0, none.out);
  assert.equal(none.ownAccount, false);
});

test('a check that compares function text with its line endings is refused', () => {
  const bad = 'begin transaction read only;\nselect md5(pg_get_functiondef(p.oid)) from pg_proc p;\nrollback;\n';
  stops(early({ stateSql: bad }), /with its line endings[\s\S]*\n {8}one-state\.sql line 2\n/);
  stops(early({ stateSql: bad.replace('pg_get_functiondef(p.oid)', 'p.prosrc') }), /one-state\.sql line 2/);
  assert.equal(early({ stateSql: bad.replace('pg_get_functiondef(p.oid)', "replace(pg_get_functiondef(p.oid), chr(13), '')") }).status, 0);
});

test('a backup host that does not answer stops it', () => {
  stops(early({ ssh: 'exit 255' }), /NOT OK {2}alfred does not answer/);
});

// ---- everything in one run (25 Dec: the receipts release stopped twice, on one difference at a time) ------------------

const STATE_SQL = "-- what is live\nbegin transaction read only;\nselect 'S columns 0';\nrollback;\n";
const withState = { state: { sql: 'one-state.sql', expect: ['S columns 0', 'S blockers 0'] } };

test('one run lists every difference: sign-in setting, live change without a file, live state, secret', () => {
  const r = early({
    driftFile: "console.log('! verify_jwt changed from the baseline:'); for (const f of ['admin-ask-cassy', 'report-problem']) console.log(`    ${f}: verify_jwt=true (expected false)`); process.exit(1);",
    ledger: ['V 20270204000000 advisor_evidence', 'V 20270209000000 nightly_prune_fix', 'END 2'],
    plan: withState, stateSql: STATE_SQL, state: ['S columns 2', 'S blockers 0'], secrets: '[]',
  });
  stops(r, /admin-ask-cassy: verify_jwt=true/);
  for (const said of [/report-problem: verify_jwt=true/, /NOT OK {2}20270209000000 nightly_prune_fix: live, but its file is not here/,
    /NOT OK {2}the live state has no line "S columns 0"\n {8}it reads: S columns 2/, /KEY_ONE: Not set/]) assert.match(r.out, said);
});

test('a live state that reads as expected passes', () => {
  const r = early({ plan: withState, stateSql: STATE_SQL, state: ['S columns 0', 'S blockers 0'] });
  assert.equal(r.status, 0, r.out);
  assert.match(r.out, /live state reads as expected \(2 lines\)/);
  assert.match(r.out, /ok {6}every recent database change/);
});

test('a live state that differs is a stop by itself, and so is an expected line that is no state line', () => {
  stops(early({ plan: withState, stateSql: STATE_SQL, state: ['S columns 0', 'S blockers 3', 'W 2026'] }), /has no line "S blockers 0"\n {8}it reads: S blockers 3\n {8}it reads: W 2026/);
  stops(early({ plan: { state: { sql: 'one-state.sql', expect: ['sql run finished'] } }, stateSql: STATE_SQL }), /expected state line starts with S/);
});

test('only a file that reads and rolls back may run', () => {
  const file = (body, first = 'begin transaction read only;', last = 'rollback;') => `-- a note; commit;\n${first}\n\\pset pager off\n${body}\n${last}\n`;
  assert.ok(readsOnly(file("set local timezone to 'UTC';\nselect 'a;b \"T\" $' || case when true then 'x'\nend;\nwith a as (select 1) select * from a;")));
  assert.ok(readsOnly(file('select 1;', 'begin transaction isolation level repeatable read read only;')));
  for (const f of [file('select 1;', 'begin;'), file('select 1;', '', ''), file('select 1;', undefined, 'commit;'), file('select 1;') + 'delete from guests;', file('rollback; delete from guests;'),
    file('commit; delete from guests;'), file('end; delete from guests;'), file('end and no chain;'), file("select '--'; commit; delete from guests;"), file('set transaction read/**/write;'),
    file('\\c'), file("select 'com' || 'mit' \\gexec"), file('\\! ls'), file('\\echo `env`'), file('\\getenv p PGPASSWORD'), file('\\o /tmp/x'), file('copy guests to program $$x$$;'),
    file('select 1 as a \\gset\ncommit;\nselect 2 as b \\gset\ninsert into t values (1);'), file("select $$'$$; commit; select $$'$$;"), file('select 1 as "a\'b"; commit; select 1 as "c\'d";'),
    file(String.raw`select E'\''; commit; select ''''';`), file("set local transaction_read_only = off; select nextval('s');")]) assert.equal(readsOnly(f), false, f);
  stops(early({ plan: withState, stateSql: 'delete from guests;', state: ['S columns 0', 'S blockers 0'] }), /live state could not be read \(one-state\.sql\): the file is missing or is not one read-only transaction/);
  stops(early({ plan: withState }), /live state could not be read/);
});

test('a live list that breaks off, and a host that does not answer, are stops', () => {
  stops(early({ ledger: ['V 20270204000000 advisor_evidence'] }), /could not be read whole/);
  stops(early({ ssh: 'exit 255' }), /the live database was not read/);
  stops(early({ url: '' }), /url: Not set[\s\S]*the live database was not read/);
});

test('a comparison of functions that breaks off is asked again one by one', () => {
  const r = early({ plan: { functions: ['door-codes', 'ocr-receipt'] },
    driftFile: "const f = process.argv.at(-1); if (f.includes(',') || f === 'door-codes') { console.error('download failed'); process.exit(1); } console.log('  ' + f + '  in sync');" });
  stops(r, /NOT OK {2}door-codes differs, or could not be read:\ndownload failed/);
  assert.match(r.out, /ok {6}live code is the repository's: ocr-receipt/);
});

test('the live list against the files: what stops and what is only said', () => {
  const list = (...v) => [...v.map((x) => `V ${x}`), `END ${v.length}`].join('\r\n');
  const files = ['20270204000000_a.sql', '20270206000600_door.sql', '20270209000000_night.sql'];
  const ready = compareLedger(list('20260101000000 old_one', '20270204000000 a', '20270209000000 night'), files, ['20270206000600_door.sql']);
  assert.match(ready.join('\n'), /^ok {6}every recent database change/);
  // stamped with the real time by a tool: a lower number than the newest files, still a change without a file
  assert.match(compareLedger(list('20261226013600 by_a_tool', '20270204000000 a', '20270209000000 night'), files, ['20270206000600_door.sql']).join('\n'), /NOT OK {2}20261226013600 by_a_tool: live, but its file is not here/);
  const wrong = compareLedger(list('20270204000000 b', '20270206000600 door'), files, ['20270206000600_door.sql']).join('\n');
  assert.match(wrong, /20270206000600 door: part of this release, but already live/);
  assert.match(wrong, /20270204000000: live as b, here as a/);
  assert.match(wrong, /20270209000000 night: the file is here, but it is neither live nor part of this release/);
  assert.deepEqual(compareState('S one 1\r\nW x', ['S one 1']), ['ok      the live state reads as expected (1 lines)', '        it reads: W x']);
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
  const skipped = early({ gh: { [`${R}/commits/${HEAD}/check-runs?per_page=100`]: { check_runs: [{ name: 'browser', status: 'completed', conclusion: 'skipped' }] } } });
  assert.equal(skipped.status, 0, skipped.out);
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

test('a real-size app file with the version near the top still reads as live', async () => {
  const live = { 'sw.js': "const CACHE_NAME = 'cs-shell-v162';", 'app.js': "version: '3.11.16'," + '\n// filler'.repeat(60000) };
  for (let i = 0; i < 5; i++) assert.equal((await waitFor(live, ['3.11.16', 'cs-shell-v162', '1'])).status, 0);
});

test('the wait ends when both live files are the new version, and not on a look-alike', async () => {
  const live = { 'sw.js': "const CACHE_NAME = 'cs-shell-v162';", 'app.js': "version: '3.11.16'," };
  assert.equal((await waitFor(live, ['3.11.16', 'cs-shell-v162', '3'])).status, 0);
  assert.equal((await waitFor(live, ['3.11.1', 'cs-shell-v162', '1'])).status, 1);
  assert.equal((await waitFor(live, ['3.11.16', 'cs-shell-v16', '1'])).status, 1);
});
