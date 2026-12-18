import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

/* stay_times_fees_20270117, booking site: the arrive early / leave late picks in step 1 of the booking sheet.
   Static wiring only (the flow itself is in tests/booking-sheet.spec.mjs when browsers are installed). */
const html = await readFile(new URL('../index.html', import.meta.url), 'utf8');
const sheetJs = html.match(/<script id="gs-sheet">([\s\S]*?)<\/script>/)[1];
const step1 = html.match(/<section class="bs-step" id="bsS1"[\s\S]*?<\/section>/)[0];
const EM = /\u2014|&mdash;|\\u2014/;

test('step 1 has the Arrive and Leave rows under Guests, each a labelled group of tap options, hidden until stay_times arrive', () => {
  const guests = step1.indexOf('<span class="bs-lbl">Guests</span>');
  for (const [row, label, box] of [['bsArriveRow', 'Arrive', 'bsArrive'], ['bsLeaveRow', 'Leave', 'bsLeave']]) {
    const at = step1.indexOf(`id="${row}"`);
    assert.ok(at > guests, `${row} sits under the Guests row`);
    assert.match(step1, new RegExp(`<div class="bs-row bs-times" id="${row}" hidden>`));
    assert.match(step1, new RegExp(`<span class="bs-lbl" id="${box}L">${label}</span>`));
    assert.match(step1, new RegExp(`id="${box}" role="group" aria-labelledby="${box}L"`));
  }
  assert.ok(step1.indexOf('id="bsLines"') < step1.indexOf('id="bsTotal"'), 'the nights and fee lines sit above the total');
  assert.match(html, /\.bs-row\.bs-times\[hidden\][^{]*\{ display: none; \}/, 'the hidden attribute beats .bs-row display:flex');
});

test('the options read the rate-card window, and the copy matches the approved mockup', () => {
  assert.match(sheetJs, /st: j\.stay_times && typeof j\.stay_times === 'object' \? j\.stay_times : null/);
  assert.match(sheetJs, /row\.hidden = !\(o && o\.cap > 0\)/, 'no window (older server) = no rows');
  for (const s of ["'Check-in is from '", "'Check-out is by '", "' an hour.'", "'Included'", "'Not open'", "'+ ' + peso(r.fee)",
    "'Another guest leaves that morning, so the earliest arrival is '", "'Another guest arrives that day, so the latest check-out is '",
    "'Arrive at '", "'Leave at '", "'12:00 NN'"]) assert.ok(sheetJs.includes(s), s);
  assert.match(sheetJs, /aria-pressed="false"' \+ \(r\.ok \? '' : ' disabled'\)/, 'closed options are not selectable');
  assert.match(html, /\.bs-opt\[aria-pressed="true"\] \{ background: var\(--gs-deep\); color: var\(--gs-on-deep\);/);
  assert.match(html, /\.bs-opt \{[^}]*min-height: 3\.25rem;/, 'at least 44 px tall');
  assert.doesNotMatch(html.match(/\.bs-opt \{[^}]*\}/)[0], /(^|[^-])height:|nowrap|overflow/, 'no fixed height, nowrap or clipping at 200 percent text');
});

test('the fee joins the total, the amount to pay, the summary, the done card and the calendar file', () => {
  assert.match(sheetJs, /total: q\.total \+ f\.total, dep: q\.total \+ f\.total/);
  assert.match(sheetJs, /setText\('bsSumTimes2'/);
  assert.match(sheetJs, /setText\('bsFee', mn \? peso\(mn\.dep\) : '…'\)/);
  assert.match(sheetJs, /copyBtn\('bsCopyAmt', function \(\) \{ var mn = money\(\); return mn \? String\(mn\.dep\) : ''; \}\)/);
  assert.match(sheetJs, /setText\('bsDoneTimes', mn\.times \|\|/);
  assert.match(html, /<span id="bsDoneTimes">Check-in 2:00 PM &middot; Check-out 12:00 NN<\/span>/);
  assert.doesNotMatch(html, /Check-in 2 PM &middot; Check-out 12 noon/);
  assert.match(sheetJs, /'DESCRIPTION:Check-in ' \+ clockOf\(minsOf\(tIn\)\)/);
  assert.match(sheetJs, /S\.done = \{ ref: r\.data\.ref \|\| '', status_url: r\.data\.status_url \|\| '', upload: r\.upload, mn: mn \}/, 'the done card keeps the times paid for');
});

test('arrive_time / leave_time are sent only when not the house time, and picks are saved and refitted to new dates', () => {
  assert.match(sheetJs, /arrive_time: m\.arrive \|\| undefined, leave_time: m\.leave \|\| undefined/);
  assert.match(sheetJs, /rows\.push\(\{ v: h === 0 \? '' : hhOf\(m\)/, 'the house option carries no time');
  assert.match(sheetJs, /function fresh\(\) \{ return \{[^}]*arrive: '', leave: ''/, 'picks live in the saved form state');
  assert.match(sheetJs, /function pickTime\(kind, v\) \{ S\[kind\] = v \|\| ''; showErr\('bsErr1', ''\); save\(\);/);
  assert.match(sheetJs, /Q = \{ key: key, q: j\.quote, long: j\.long_stay, st: [^}]*\}; fitPicks\(\); paint\(\);/);
  assert.match(sheetJs, /function holdKey\(\) \{ return S\.ci \+ '\|' \+ S\.co \+ \(S\.arrive/, 'a changed pick is a new request, never the old hold');
});

test('409 stay_time_unavailable goes back to step 1 on the house times with the approved message', () => {
  assert.equal((sheetJs.match(/if \(\/stay_time_unavailable\|invalid_\(arrive\|leave\)_time\/\.test\(e\.message\)\) \{ timeGone\(\); return; \}/g) || []).length, 2,
    'both POST paths (hold and pay-first) handle it');
  const fn = sheetJs.match(/function timeGone\(\) \{[\s\S]*?\n  \}/)[0];
  assert.match(fn, /S\.arrive = S\.leave = ''; S\.hold = null; S\.step = 1; Q = null; save\(\); show\(1\); ensureQuote\(\);/);
  assert.match(fn, /showErr\('bsErr1', 'That time is no longer open for these dates\. Please pick again\.'\)/);
});

test('the FAQ (JSON-LD and visible) states the early / late window and that it is picked when booking; the notes placeholder no longer offers early check-in', () => {
  const said = 'Early check-in from 12:00 NN and late check-out until 2:00 PM are charged by the hour, when the calendar allows. You can pick them, and see the fee, when you book.';
  assert.equal(html.split(said).length - 1, 2, 'once in the JSON-LD, once in the visible FAQ');
  assert.doesNotMatch(html, /small hourly charge/);
  assert.match(html, /placeholder="Anything you'd like us to prepare\? A special occasion, accessibility needs\.\.\. We're happy to help\."/);
});

test('no em dashes in the new text', () => {
  const block = sheetJs.match(/\/\* ---------- stay times:[\s\S]*?function pickTime[^\n]*/)[0];
  const rows = step1.match(/<div class="bs-row bs-times" id="bsArriveRow"[\s\S]*?id="bsLeaveNote" hidden><\/p>\s*<\/div>/)[0];
  const css = html.match(/\/\* stay times: arrive early[\s\S]*?\.bs-lines > div[^\n]*/)[0];
  const gone = sheetJs.match(/function timeGone\(\) \{[\s\S]*?\n  \}/)[0];
  for (const [name, text] of [['sheet JS', block], ['step 1 rows', rows], ['CSS', css], ['409 handler', gone],
    ['FAQ sentence', 'Early check-in from 12:00 NN and late check-out until 2:00 PM are charged by the hour, when the calendar allows. You can pick them, and see the fee, when you book.']]) {
    assert.doesNotMatch(text, EM, name);
  }
});
