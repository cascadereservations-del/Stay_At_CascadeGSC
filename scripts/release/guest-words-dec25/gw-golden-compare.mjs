#!/usr/bin/env node
// gw-golden-compare.mjs: reads two GOLDEN-RUN tables (messenger-concierge/golden-run.ts --out) and names the cases that fail AFTER but not BEFORE.
// The failing-row rule is golden-score.ts failedIds, copied word for word. Reads files only. Exit 0: no new failing case; 1: new ones; 2: a table is missing.
//   node gw-golden-compare.mjs golden-before.md golden-after.md
import { existsSync, readFileSync } from 'node:fs';
const failedIds = (md) => [...new Set(md.split('\n').filter((l) => /^\| [^|\s]+ \| \d+ \| \d+ \|/.test(l) && /(?<!\\)\| ❌ /.test(l)).map((l) => l.split(' ')[1]))];
const [a, b] = process.argv.slice(2);
if (!a || !b || !existsSync(a) || !existsSync(b)) { console.log('NOT OK  both golden tables are needed'); process.exit(2); }
const before = new Set(failedIds(readFileSync(a, 'utf8').replace(/\r/g, '')));
const after = failedIds(readFileSync(b, 'utf8').replace(/\r/g, ''));
const fresh = after.filter((id) => !before.has(id));
console.log(`golden  failing before ${before.size}, after ${after.length}, new ${fresh.length}${fresh.length ? ': ' + fresh.join(', ') : ''}`);
console.log(fresh.length ? 'GOLDEN NEW FAILURES' : 'GOLDEN OK');
process.exit(fresh.length ? 1 : 0);
