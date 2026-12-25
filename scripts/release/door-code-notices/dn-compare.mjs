// dn-compare.mjs: read-only, on the laptop. Compares the two snapshot files of dn-snapshot.sql (B.8; nothing of this release changes a door code row, so every A line is expected 0):
//   node dn-compare.mjs snap-before.txt snap-after.txt
// Prints ok / not ok lines, one "A" line per allowed change the lock read made (counts only) and "P airbnb pending" lines (stay dates only, no year).
// Never prints a hash, an id, a name or a code; any run of 4 or more digits in what it prints is masked. Exit code 1 when a line is not ok.
//   1. every N C F B T E P K D line is the same (a line a guest or a person changed in these minutes shows as a difference: say which kind, then decide)
//   2. every door code row of before is still there; each one is unchanged, or changed only in a way the first lock read is allowed to make (lock_writes off):
//        linked     : no TTLock id before, one now (the lock has these digits), state pending or failed -> on the lock
//        state      : same TTLock id, pending or failed -> on the lock (the lock has the app's window, or the entry has no end date)
//        unlinked   : the TTLock id is gone because the lock's list no longer has that entry: on the lock -> pending (the card reads "Not in the
//                     lock's list"; never on a code already sent without saying so: it prints as a NOTE line)
//        taken      : a code NOT sent to the guest whose lock entry has other digits: the old row is closed (removed "changed", digits wiped, no TTLock id)
//                     and a new row carries the lock's digits (line 3)
//        wiped      : a row already removed whose lock entry is off the lock: its digits are wiped (state -> removed)
//      Anything else is NOT OK: a window, kind, setter or hand hold that moved; a row removed for another reason; a code already sent that was closed or
//      took other digits; a row gone.
//   3. the only new door code rows are app-made Airbnb rows (pending, generated, by the pass, no TTLock id, not held, not removed), or the new row of a
//      "taken" code (custom, by the pass, on the lock, with a TTLock id, not sent)
import { readFileSync } from 'node:fs';

const [a, b] = process.argv.slice(2);
if (!a || !b) { console.error('usage: node dn-compare.mjs snap-before.txt snap-after.txt'); process.exit(2); }
const lines = (f) => readFileSync(f, 'utf8').split(/\r?\n/).map((l) => l.trimEnd()).filter((l) => l && !/^(BEGIN|ROLLBACK|SET)$/.test(l));
const mask = (s) => s.replace(/\d{4,}/g, '####');
const say = (ok, what) => { console.log(mask((ok ? 'ok      ' : 'NOT OK  ') + what)); return ok; };
const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const day = (d) => { const m = /^\d{4}-(\d{2})-(\d{2})$/.exec(d || ''); return m ? `${Number(m[2])} ${MON[Number(m[1]) - 1]}` : '-'; };

// X <id> stay <stay> src <src> dates <in>/<out> <status> <kind> by <pass|person> pwd <hash|none> from <d t> to <d t> removed <r> held <bool> sent <bool> digits <bool>
const X = /^X (\S+) stay (\S+) src (\S+) dates (\S+) (\S+) (\S+) by (\S+) pwd (\S+) from (\S+ \S+) to (\S+ \S+) removed (\S+) held (\S+) sent (\S+) digits (\S+)$/;
const F = ['id', 'stay', 'src', 'dates', 'status', 'kind', 'by', 'pwd', 'from', 'to', 'removed', 'held', 'sent', 'digits'];
const parse = (l) => { const m = X.exec(l); return m ? Object.fromEntries(F.map((k, i) => [k, m[i + 1]])) : null; };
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

// 2. every door code row of before: unchanged, or an allowed lock-read change
const xa = A.filter((l) => l.startsWith('X ')).map(parse), xb = B.filter((l) => l.startsWith('X ')).map(parse);
if (xa.some((x) => !x) || xb.some((x) => !x)) { say(false, '2. an X line could not be read (the snapshot file is not the one dn-snapshot.sql prints)'); process.exit(1); }
const byIdB = new Map(xb.map((x) => [x.id, x]));
const FIXED = ['stay', 'kind', 'by', 'from', 'to', 'held', 'sent'];
const ON = (s) => s === 'pending' || s === 'failed';
const classify = (x, y) => {
  if (!y) return 'gone';
  const diff = F.filter((k) => k !== 'src' && k !== 'dates' && x[k] !== y[k]);
  if (!diff.length) return 'same';
  if (FIXED.some((k) => x[k] !== y[k])) return 'bad:' + FIXED.filter((k) => x[k] !== y[k]).join('+');
  const only = (...ks) => diff.every((k) => ks.includes(k));
  if (x.removed === '-' && y.removed === '-') {
    if (x.pwd === 'none' && y.pwd !== 'none' && ON(x.status) && y.status === 'on_lock' && only('pwd', 'status')) return 'linked';
    if (x.pwd === y.pwd && x.pwd !== 'none' && ON(x.status) && y.status === 'on_lock' && only('status')) return 'state';
    if (x.pwd !== 'none' && y.pwd === 'none' && only('pwd', 'status') && (x.status === y.status || (x.status === 'on_lock' && y.status === 'pending'))) return x.sent === 'true' ? 'unlinked_sent' : 'unlinked';
  }
  if (x.removed === '-' && y.removed === 'changed' && x.sent === 'false' && y.pwd === 'none' && y.digits === 'false' && y.status === 'removed') return 'taken';
  if (x.removed !== '-' && x.removed === y.removed && y.status === 'removed' && y.digits === 'false' && only('status', 'digits')) return 'wiped';
  return 'bad:' + diff.map((k) => (k === 'pwd' ? 'TTLock id' : k)).join('+');
};
const cls = xa.map((x) => [x, classify(x, byIdB.get(x.id))]);
const tally = (c) => cls.filter(([, k]) => k === c).length;
const badRows = cls.filter(([, k]) => k === 'gone' || k.startsWith('bad:'));
const whatBad = badRows.map(([x, k]) => (k === 'gone' ? 'a row is gone' : `${k.slice(4)} changed${x.sent === 'true' ? ' (a code already sent)' : ''}`));
if (!say(xa.length > 0 && !badRows.length,
  `2. every door code row of before is there, unchanged or changed only as the lock read allows (${xa.length} rows, ${xa.filter((x) => x.removed === '-').length} active, ${xa.filter((x) => x.sent === 'true' && x.removed === '-').length} sent; unchanged ${tally('same')}${whatBad.length ? '; ' + whatBad.join(', ') : ''})`)) bad++;
console.log(`A linked to their lock entry (no TTLock id before) ${tally('linked')}`);
console.log(`A state filled from the lock (pending or failed -> on the lock) ${tally('state')}`);
console.log(`A not in the lock's list any more (TTLock id cleared, on the lock -> pending) ${tally('unlinked') + tally('unlinked_sent')}`);
console.log(`A took the lock's digits (a code not sent yet; old row closed, new row on the lock) ${tally('taken')}`);
console.log(`A removed rows whose entry is off the lock: digits wiped ${tally('wiped')}`);
if (tally('unlinked_sent')) console.log(`NOTE ${tally('unlinked_sent')} code(s) already sent to the guest are not in the lock's list: look at them in the app now (the guest may be locked out)`);

// 3. the only new rows: app-made Airbnb rows, or the new row of a taken code
const before = new Set(xa.map((x) => x.id));
const fresh = xb.filter((x) => !before.has(x.id));
const takenStays = new Set(cls.filter(([, k]) => k === 'taken').map(([x]) => x.stay));
const okNew = (x) => x.src === 'airbnb' && x.status === 'pending' && x.kind === 'generated' && x.by === 'pass' && x.pwd === 'none' && x.held === 'false' && x.removed === '-' && x.sent === 'false';
const okTaken = (x) => takenStays.has(x.stay) && x.kind === 'custom' && x.by === 'pass' && x.status === 'on_lock' && x.pwd !== 'none' && x.removed === '-' && x.sent === 'false' && x.digits === 'true';
const other = fresh.filter((x) => !okNew(x) && !okTaken(x));
if (!say(!other.length, `3. new door code rows: ${fresh.length} (app-made Airbnb pending ${fresh.filter(okNew).length}, the lock's digits for a code not sent ${fresh.filter(okTaken).length})${other.length ? `; ${other.length} other (${other.map((x) => `${x.src} ${x.status} ${x.kind} by ${x.by} TTLock id ${x.pwd === 'none' ? 'none' : 'set'} sent ${x.sent}`).join('; ')})` : ''}`)) bad++;
console.log(mask(`P airbnb pending ${fresh.filter(okNew).length}`));
for (const x of fresh.filter(okNew).sort((p, q) => p.dates.localeCompare(q.dates))) { const [i, o] = x.dates.split('/'); console.log(mask(`P airbnb pending stay ${day(i)} to ${day(o)}`)); }
process.exit(bad ? 1 : 0);
