// Names the database functions that more than one of the given release files replaces, one per line. Reads files only.
//   node scripts/release/replaced-twice.mjs <repo root> <release file> [<release file> ...]
import { readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export function replacedBy(sql) {
  const text = sql.replace(/\/\*[\s\S]*?\*\//g, ' ').replace(/--[^\r\n]*/g, ' ');
  const names = [...text.matchAll(/\bcreate\s+(?:or\s+replace\s+)?function\s+(?:"?public"?\s*\.\s*)?"?([a-z_][a-z0-9_]*)"?\s*\(/gi)];
  return new Set(names.map((m) => m[1].toLowerCase()));
}

export function replacedTwice(root, releases) {
  const seen = new Map();
  const files = new Set(releases.flatMap((r) => JSON.parse(readFileSync(join(root, r), 'utf8')).migrations ?? []));
  for (const m of [...files].sort()) for (const name of replacedBy(readFileSync(join(root, 'supabase', 'migrations', m), 'utf8'))) seen.set(name, [...(seen.get(name) ?? []), m]);
  return [...seen].filter(([, where]) => where.length > 1).map(([name]) => name).sort();
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))) {
  const [root, ...releases] = process.argv.slice(2);
  for (const name of replacedTwice(root, releases)) console.log(name);
}
