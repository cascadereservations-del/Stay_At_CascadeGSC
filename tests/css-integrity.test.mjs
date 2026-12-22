import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const cssPath = new URL('../assets/css/site.css', import.meta.url);
const css = await readFile(cssPath, 'utf8');
const html = await readFile(new URL('../index.html', import.meta.url), 'utf8');

/* Strip comments so the brace/at-rule checks below see only real CSS. */
function stripComments(source) {
  let out = '';
  let i = 0;
  while (i < source.length) {
    if (source.startsWith('/*', i)) {
      const end = source.indexOf('*/', i + 2);
      assert.notEqual(end, -1, `unterminated /* comment at offset ${i}`);
      i = end + 2;
      continue;
    }
    out += source[i];
    i += 1;
  }
  return out;
}

/* A `*/` with no matching `/*` is how the desktop hero media query was lost:
   the parser treated the stray comment tail as the start of a selector and
   swallowed the whole @media block that followed it. */
test('stylesheet has no orphaned comment delimiters', () => {
  const opens = (css.match(/\/\*/g) || []).length;
  const closes = (css.match(/\*\//g) || []).length;
  assert.equal(opens, closes, `${opens} "/*" vs ${closes} "*/" — a comment is unbalanced`);

  let depth = 0;
  const token = /\/\*|\*\//g;
  let match;
  while ((match = token.exec(css)) !== null) {
    if (match[0] === '/*') {
      depth += 1;
    } else {
      depth -= 1;
      assert.ok(depth >= 0, `orphaned "*/" at offset ${match.index} — the "/*" is missing`);
    }
  }
});

test('stylesheet braces are balanced', () => {
  const body = stripComments(css);
  let depth = 0;
  for (let i = 0; i < body.length; i += 1) {
    if (body[i] === '{') depth += 1;
    if (body[i] === '}') {
      depth -= 1;
      assert.ok(depth >= 0, `unmatched "}" at offset ${i}`);
    }
  }
  assert.equal(depth, 0, `${depth} unclosed block(s)`);
});

test('phone, small-phone and reduced-motion rules survive parsing', () => {
  const body = stripComments(css);
  for (const q of ['@container (max-width:760px)', '@media (max-height:700px)', '@media (prefers-reduced-motion:reduce)', '@supports not ((backdrop-filter']) assert.ok(body.includes(q), q);
});

test('page files are cache-busted by their content', () => {
  const v = [...html.matchAll(/assets\/(?:css\/site\.css|js\/dc\.js|js\/site\.js)\?v=([0-9a-f]{8})/g)].map((m) => m[1]);
  assert.equal(v.length, 3); assert.equal(new Set(v).size, 1);
});
