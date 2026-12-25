// dn-versions.mjs: read-only, on the laptop. Function versions are read fresh, never pinned (a secret set or unset raises a version with no code change).
// It reads the output of `supabase functions list --project-ref $ref` (the table, or -o json) on stdin and works on three functions only:
// door-codes, notify-staff-inbox, entry-unlock.
//   ... | node dn-versions.mjs save versions-A.txt          (A.8: write them down)
//   ... | node dn-versions.mjs check versions-A.txt         (B.4: same = go on; moved = run the drift check for that function, see RUN.md B.4)
//   ... | node dn-versions.mjs after versions-B.txt         (B.12: door-codes and notify-staff-inbox up by exactly one, entry-unlock the same)
// Prints names and numbers only. Exit 1 on "moved" (check) or on any after-line that is not ok.
import { readFileSync, writeFileSync } from 'node:fs';
const NAMES = ['door-codes', 'notify-staff-inbox', 'entry-unlock'];
const [mode, file] = process.argv.slice(2);
if (!['save', 'check', 'after'].includes(mode) || !file) { console.error('usage: supabase functions list ... | node dn-versions.mjs save|check|after <file>'); process.exit(2); }
const text = readFileSync(0, 'utf8');
const read = (t) => {
  const v = {};
  try { for (const f of JSON.parse(t)) if (NAMES.includes(f.slug ?? f.name)) v[f.slug ?? f.name] = Number(f.version); } catch {
    for (const line of t.split(/\r?\n/)) {
      const c = line.split('|').map((s) => s.trim());
      if (c.length < 5) continue;
      const slug = NAMES.find((n) => c.includes(n)); const ver = c.map(Number).find((x, i) => i > c.indexOf(slug) && Number.isInteger(x) && x > 0 && c[i] !== '');
      if (slug && ver) v[slug] = ver;
    }
  }
  return v;
};
const now = read(text);
const miss = NAMES.filter((n) => !now[n]);
if (miss.length) { console.log(`NOT OK  could not read the version of ${miss.join(', ')} (paste the list output into stdin)`); process.exit(1); }
if (mode === 'save') { writeFileSync(file, NAMES.map((n) => `${n} ${now[n]}`).join('\n') + '\n'); NAMES.forEach((n) => console.log(`saved   ${n} ${now[n]}`)); process.exit(0); }
const was = Object.fromEntries(readFileSync(file, 'utf8').split(/\r?\n/).filter(Boolean).map((l) => { const [n, v] = l.split(' '); return [n, Number(v)]; }));
let bad = 0;
for (const n of NAMES) {
  if (mode === 'check') {
    if (now[n] === was[n]) console.log(`same    ${n} ${now[n]}`);
    else { bad = 1; console.log(`moved   ${n} ${was[n]} -> ${now[n]}: run the drift check for ${n} (RUN.md B.4); same code = write down ${now[n]} and go on; different = STOP`); }
  } else {
    const want = n === 'entry-unlock' ? was[n] : was[n] + 1;
    if (now[n] === want) console.log(`ok      ${n} ${was[n]} -> ${now[n]}`); else { bad = 1; console.log(`NOT OK  ${n} ${was[n]} -> ${now[n]} (expected ${want})`); }
  }
}
process.exit(bad);
