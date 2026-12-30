import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { collectFiles, filesBackupBody, filesDrillBody, filesRestoreBody, readSets } from '../../scripts/recovery/p5/guest-id-photos.mjs';

// A fake Storage API: { bucket: { path: text } }. Folders come back with id null, as Supabase lists them.
function storage(buckets) {
  return async (url, options = {}) => {
    const { pathname } = new URL(url);
    if (pathname.startsWith('/storage/v1/object/list/')) {
      const bucket = pathname.split('/').pop();
      const { prefix, offset } = JSON.parse(options.body);
      const seen = new Map();
      for (const [path, text] of Object.entries(buckets[bucket] ?? {})) {
        if (!path.startsWith(prefix)) continue;
        const [name, ...rest] = path.slice(prefix.length).split('/');
        seen.set(name, rest.length ? { name, id: null } : { name, id: 'x', metadata: { size: Buffer.byteLength(text) }, created_at: '2026-12-01T00:00:00Z' });
      }
      return new Response(JSON.stringify([...seen.values()].slice(offset, offset + 2)));
    }
    const [, , , , bucket, ...parts] = pathname.split('/');
    return new Response(buckets[bucket][parts.map(decodeURIComponent).join('/')]);
  };
}

test('collectFiles walks folders of any depth and skips placeholders', async () => {
  globalThis.fetch = storage({ b: { 'a/b/c/one.jpg': 'x', 'a/two words.png': 'yy', 'a/.emptyFolderPlaceholder': '' } });
  const list = async (prefix, offset) => (await fetch('http://x/storage/v1/object/list/b', { body: JSON.stringify({ prefix, offset }) })).json();
  assert.deepEqual((await collectFiles(list)).map((o) => o.path).sort(), ['a/b/c/one.jpg', 'a/two words.png']);
});

const hasOpenssl = spawnSync('openssl', ['version']).status === 0;

test('other buckets: full, then only new files; drill passes; restore returns the same bytes', { skip: !hasOpenssl }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'cascade-files-'));
  try {
    const passFile = join(dir, 'pass');
    writeFileSync(passFile, 'test-only');
    const sent = new Map();
    const cfg = {
      passFile, repoRoot: join(dir, 'repo'), filesRoot: join(dir, 'storage-files'),
      remoteOf: (c) => ({
        verified: (names) => new Set(names.filter((n) => sent.get(c.remoteDir)?.has(n))),
        send: async (n) => { sent.set(c.remoteDir, (sent.get(c.remoteDir) ?? new Set()).add(n)); },
        remove: (n) => sent.get(c.remoteDir)?.delete(n),
      }),
    };
    const buckets = {
      'booking-receipts': { 'ref/receipt one.jpg': 'r1' }, 'expense-receipts': { 'a/b/c.pdf': 'e1' },
      'inventory-photos': {}, 'cleaning-photos': { '2026-12-01/x.jpg': 'c1' },
    };
    globalThis.fetch = storage(buckets);
    assert.match(await filesBackupBody(cfg), /booking-receipts: live=1 new=1 .*inventory-photos: live=0 new=0/);
    buckets['booking-receipts']['ref/two.jpg'] = 'r2';
    await new Promise((r) => setTimeout(r, 1100)); // set names carry seconds
    assert.match(await filesBackupBody(cfg), /booking-receipts: live=2 new=1 .*cleaning-photos: live=1 new=0/);
    assert.equal(readSets(join(cfg.filesRoot, 'booking-receipts')).length, 2);
    assert.match(await filesDrillBody(cfg), /files drill PASS .*booking-receipts: decrypted_ok=2/);
    const out = join(dir, 'restored');
    assert.equal(filesRestoreBody(cfg, out), 'restore-files OK files=4');
    assert.equal(readFileSync(join(out, 'booking-receipts', 'ref', 'receipt one.jpg'), 'utf8'), 'r1');
    sent.clear();
    await assert.rejects(filesDrillBody(cfg), { code: 'MIRROR' });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('other buckets: nothing listed anywhere stops the run', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'cascade-files-'));
  try {
    globalThis.fetch = storage({});
    await assert.rejects(filesBackupBody({ filesRoot: dir, remoteOf: () => ({ verified: () => new Set() }) }), { code: 'LIST_EMPTY' });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('other buckets: one failing bucket does not stop the others, and the run still fails', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'cascade-files-'));
  try {
    const good = storage({ 'expense-receipts': { 'a.pdf': 'e1' } });
    const asked = [];
    globalThis.fetch = async (url, options) => {
      const { pathname } = new URL(url);
      if (pathname.includes('/list/')) asked.push(pathname.split('/').pop());
      if (pathname.endsWith('/list/booking-receipts')) return new Response('', { status: 500 });
      return good(url, options);
    };
    const passFile = join(dir, 'pass');
    writeFileSync(passFile, 'test-only');
    const sent = new Set();
    const cfg = { passFile, filesRoot: join(dir, 'f'), remoteOf: () => ({ verified: (n) => new Set(n.filter((x) => sent.has(x))), send: async (n) => { sent.add(n); }, remove: () => {} }) };
    await assert.rejects(filesBackupBody(cfg), { code: 'LIST' });
    assert.ok(asked.includes('guest-faces') && asked.includes('cleaning-photos'));
    assert.equal(readSets(join(cfg.filesRoot, 'expense-receipts')).length, hasOpenssl ? 1 : 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('no heartbeat is sent before a database job, and every outside call has a time limit', () => {
  const runner = readFileSync(new URL('../../scripts/recovery/p5/Invoke-CascadeRecoverySchedule.ps1', import.meta.url), 'utf8');
  assert.ok(runner.indexOf("Send-Beat 'started'") > runner.indexOf('} catch {'), 'started is only sent after the job failed');
  const script = readFileSync(new URL('../../scripts/recovery/p5/guest-id-photos.mjs', import.meta.url), 'utf8');
  assert.equal(script.match(/spawn(Sync)?\(/g).length, script.match(/timeout: (CALL_MS|SEND_MS|60_000)/g).length);
  assert.doesNotMatch(script, /npx /);
});
