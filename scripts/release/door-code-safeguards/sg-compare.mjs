// sg-compare.mjs: read-only, on the laptop. Compares the two snapshot files of sg-snapshot.sql (step 7.1):
//   node sg-compare.mjs snap-before.txt snap-after.txt
// Prints ok / not ok lines and "P airbnb pending n" lines (stay dates only, no year). Never prints a hash, an id, a name or a code; any run of 4 or more
// digits in what it prints is masked. Exit code 1 when a line is not ok.
//   1. every N C F B T E P K D line is the same (a line a guest or a person changed in these minutes shows as a difference: say which kind, then decide)
//   2. every door code row of before is still there with the same id, stay, state, kind, setter, TTLock id, window, removed reason and hand hold
//   3. the only new door code rows are app-made Airbnb rows: pending, generated, made by the pass, no TTLock id, not held, not removed
import { readFileSync } from 'node:fs';

const [a, b] = process.argv.slice(2);
if (!a || !b) { console.error('usage: node sg-compare.mjs snap-before.txt snap-after.txt'); process.exit(2); }
const lines = (f) => readFileSync(f, 'utf8').split(/\r?\n/).map((l) => l.trimEnd()).filter((l) => l && !/^(BEGIN|ROLLBACK|SET)$/.test(l));
const mask = (s) => s.replace(/\d{4,}/g, '####');
const say = (ok, what) => { console.log(mask((ok ? 'ok      ' : 'NOT OK  ') + what)); return ok; };
const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const day = (d) => { const m = /^\d{4}-(\d{2})-(\d{2})$/.exec(d || ''); return m ? `${Number(m[2])} ${MON[Number(m[1]) - 1]}` : '-'; };

// X <id> stay <stay> src <src> dates <in>/<out> <status> <kind> by <pass|person> pwd <hash|none> from <d t> to <d t> removed <r> held <bool>
const X = /^X (\S+) stay (\S+) src (\S+) dates (\S+) (\S+) (\S+) by (\S+) pwd (\S+) from (\S+ \S+) to (\S+ \S+) removed (\S+) held (\S+)$/;
const parse = (l) => {
  const m = X.exec(l);
  if (!m) return null;
  const [, id, stay, src, dates, status, kind, by, pwd, from, to, removed, held] = m;
  return { id, stay, src, dates, status, kind, by, pwd, from, to, removed, held, key: [id, stay, status, kind, by, pwd, from, to, removed, held].join('|') };
};
const A = lines(a), B = lines(b);
let bad = 0;

// 1. the comparison lines
const rest = (L) => L.filter((l) => !l.startsWith('X '));
const count = (L) => L.reduce((m, l) => m.set(l, (m.get(l) || 0) + 1), new Map());
const ca = count(rest(A)), cb = count(rest(B));
const gone = [...ca].filter(([l, n]) => (cb.get(l) || 0) < n).map(([l]) => l), added = [...cb].filter(([l, n]) => (ca.get(l) || 0) < n).map(([l]) => l);
const kinds = (L) => [...new Set(L.map((l) => l.split(' ')[0] + (l.startsWith('P ') || l.startsWith('D ') ? ' ' + l.split(' ')[1] : '')))].join(', ') || '-';
if (!say(rest(A).length > 0 && !gone.length && !added.length,
  `1. prices, card, fees, bookings, money, calendar, pay, stay marks and the front door: every line the same (${rest(A).length} lines; differing kinds: ${kinds([...gone, ...added])})`)) bad++;

// 2. every door code row of before, unchanged
const xa = A.filter((l) => l.startsWith('X ')).map(parse), xb = B.filter((l) => l.startsWith('X ')).map(parse);
if (xa.some((x) => !x) || xb.some((x) => !x)) { say(false, '2. an X line could not be read (the snapshot file is not the one sg-snapshot.sql prints)'); process.exit(1); }
const byIdB = new Map(xb.map((x) => [x.id, x]));
const changed = xa.filter((x) => !byIdB.has(x.id) || byIdB.get(x.id).key !== x.key);
const what = changed.map((x) => { const y = byIdB.get(x.id); if (!y) return 'a row is gone';
  return ['status', 'kind', 'by', 'pwd', 'from', 'to', 'removed', 'held'].filter((k) => x[k] !== y[k]).map((k) => (k === 'pwd' ? 'TTLock id' : k)).join('+') + ' changed'; });
if (!say(xa.length > 0 && !changed.length, `2. every door code row of before is there, unchanged: ids, stays, state, kind, TTLock ids, windows, removed, held (${xa.length} rows, ${xa.filter((x) => x.removed === '-').length} active, ${xa.filter((x) => x.held === 'true' && x.removed === '-').length} held by hand${what.length ? '; ' + what.join(', ') : ''})`)) bad++;

// 3. the only new rows: app-made Airbnb rows, pending, no TTLock id
const before = new Set(xa.map((x) => x.id));
const fresh = xb.filter((x) => !before.has(x.id));
const okNew = (x) => x.src === 'airbnb' && x.status === 'pending' && x.kind === 'generated' && x.by === 'pass' && x.pwd === 'none' && x.held === 'false' && x.removed === '-';
const other = fresh.filter((x) => !okNew(x));
if (!say(!other.length, `3. new door code rows: ${fresh.length}, all app-made Airbnb rows, pending, no TTLock id, not on the lock${other.length ? `; ${other.length} other (${other.map((x) => `${x.src} ${x.status} ${x.kind} by ${x.by} TTLock id ${x.pwd === 'none' ? 'none' : 'set'}`).join('; ')})` : ''}`)) bad++;
console.log(mask(`P airbnb pending ${fresh.filter(okNew).length}`));
for (const x of fresh.filter(okNew).sort((p, q) => p.dates.localeCompare(q.dates))) { const [i, o] = x.dates.split('/'); console.log(mask(`P airbnb pending stay ${day(i)} to ${day(o)}`)); }
process.exit(bad ? 1 : 0);
