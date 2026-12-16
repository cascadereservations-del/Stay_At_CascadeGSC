// Voice close-out (2026-09-17): runs the golden conversations through the DEPLOYED function's probe and scores them.
//   deno run --allow-net --allow-env --allow-write --allow-read golden-run.ts [--runs 1|3] [--only <group|id>] [--set focus|full] [--out GOLDEN-RUN.md] [--pause 3000]
//        [--concurrency 2] [--failed-from GOLDEN-RUN-x.md] [--max-convs N] [--budget-usd X] [--review-key | --probe-key]
//   First call (USD 0 on failure): {health:true} pings the run key and the Jev probe key. Not ok: print the status codes, exit 2.
//   --set focus|full focus (default) = the first, followup, register and handoff cases with 3 turns or fewer; full = every case. --only and --failed-from ignore --set.
//   --review-key     use CASCADE_OPENROUTER_REVIEW_KEY (the review-run key) instead of the golden-run key; an unset secret fails the health call (exit 2), never falls back.
//   --probe-key      use CASCADE_OPENROUTER_PROBE_KEY (golden:false) when the golden-run key is capped or blocked; same cases and scoring.
//   --concurrency N  N conversations in flight at once (default 2; --pause is per worker). Rows still print in case order, then run.
//   --failed-from F  run only the conversations that have any failing (red cross) row in a previous GOLDEN-RUN*.md table (with --only: the overlap).
//                    No file or no failures: exit 0.
//   --max-convs N    stop launching after N conversations (each run of a case counts: --runs 3 --max-convs 9 = 3 cases) and mark the table "(stopped at max-convs)".
//   --budget-usd X   stop launching once the summed cost_usd the probe reports (index.ts runProbe, S74) reaches X; the table says "(stopped at budget-usd)".
//                    Default: runs x 0.60 (focus) or runs x 1.50 (full); 0 = no limit. Conversations already in flight finish, so the total can pass X by up to --concurrency conversations.
//   AI calls failing (3 of the last 5 conversations with model turns have no cost or a fallback line, or 3 probe calls in a row return HTTP 401/403/429/5xx):
//                    stop, mark the table "INVALID: AI calls failed", exit 3. A conversation that fails with 403/429 or is bad that way waits 60 s and runs once more.
//   The end line and the table header print the total cost and the cache-hit share (cached prompt tokens / prompt tokens).
//   Policy: focus x1 for routine releases; full x1 if booking.ts, payment code or B93 code changed; full x3 only before voice releases; --only first after a small fix; --failed-from to confirm fixes.
//   Exit codes: 0 pass, 1 failing replies, 2 setup or key health failed, 3 AI calls failed (result INVALID).
// env: CASCADE_PROBE_URL (the function URL), CASCADE_PROBE_SECRET, optional GOLDEN_BOOKED="Oct 3 to 5", GOLDEN_TURNOVER="Oct 5",
//      GOLDEN_OPEN_FROM="2026-11-02" (first of 15 open nights; without it the open-date cases start at today + 40),
//      GOLDEN_SOON="Sep 20 to 21" (an OPEN one-night stay inside 5 days of check-in; without it the case is skipped).
// Sends nothing to anyone: the probe stubs every outward effect and deletes its probe: thread. Exit 1 on any failure.
import { SITE_URL } from '../_shared/cascade-core/facts.ts';
import { firstOpenFrom, goldenCases, inFocus } from './golden.ts';
import { aiFailing, failedIds, failures, heldFrom, RUBRIC, scoreReply } from './golden-score.ts';
import { HANDOFF } from './persona.ts';

const arg = (k: string, d = '') => { const i = Deno.args.indexOf(k); return i >= 0 ? Deno.args[i + 1] ?? d : d; };
const url = Deno.env.get('CASCADE_PROBE_URL') ?? '', secret = Deno.env.get('CASCADE_PROBE_SECRET') ?? '';
if (!url || !secret) { console.error('Set CASCADE_PROBE_URL and CASCADE_PROBE_SECRET.'); Deno.exit(2); }
const runs = Number(arg('--runs', '1')) /* one pass by default: 43 calls, USD 0.10 on 2.5-flash (measured 2026-09-24); --runs 3 before a voice release */, only = arg('--only'), pause = Number(arg('--pause', '3000')), outPath = arg('--out'), conc = Math.max(1, Number(arg('--concurrency', '2'))), failedFrom = arg('--failed-from'), maxConvs = Number(arg('--max-convs', '0'));
const set = arg('--set', 'focus'), review = Deno.args.includes('--review-key'), probeKey = !review && Deno.args.includes('--probe-key'), budgetArg = arg('--budget-usd', '');
if (set !== 'focus' && set !== 'full') { console.error('--set is focus or full.'); Deno.exit(2); }
const budget = budgetArg === '' ? runs * (set === 'full' || only || failedFrom ? 1.5 : 0.6) : Number(budgetArg); // D-478 3.5: 0 = no limit; a selection may hold flow cases, so it gets the full rate
if (!Number.isFinite(budget) || budget < 0) { console.error(`--budget-usd must be a number >= 0 (got ${budgetArg}).`); Deno.exit(2); }
const NAME = 'Ben';
const probeHeaders = { 'Content-Type': 'application/json', 'x-cascade-probe': secret };
{ // D-478 3.1: one health call before any conversation; a dead key costs USD 0
  const r = await fetch(url, { method: 'POST', headers: probeHeaders, body: JSON.stringify({ health: true, golden: !probeKey, review }) }).catch((e) => { console.error(`Key health call failed: ${String(e).slice(0, 120)}`); return null; });
  const h = await r?.json().catch(() => null);
  if (!r?.ok || !h?.ok) { console.error(`Key health NOT ok (HTTP ${r?.status ?? 0}): ${review ? 'review' : probeKey ? 'probe' : 'golden-run'} key status ${h?.golden?.status ?? h?.error ?? '?'}, Jev probe key status ${h?.jev?.status ?? '?'}. No conversation ran; cost USD 0.`); Deno.exit(2); }
}
let failedSet: Set<string> | null = null;
if (failedFrom) {
  const ids = failedIds(await Deno.readTextFile(failedFrom).catch(() => ''));
  if (!ids.length) { console.log(`${failedFrom}: missing or no failing conversations; nothing to run.`); Deno.exit(0); }
  failedSet = new Set(ids);
}
/** s73 F8: the calendar's taken nights, from the site's public availability endpoint (read-only), so the promo flow cases pick
 *  open nights or step aside. The publishable key is the site's own (index.html). Unreadable: null, the cases run as before. */
async function bookedNights(): Promise<Set<string> | null> {
  try {
    const key = Deno.env.get('SUPABASE_ANON_KEY') ?? /SUPABASE_ANON\s*=\s*'([^']+)'/.exec(await Deno.readTextFile(new URL('../../../index.html', import.meta.url)))?.[1];
    const res = await fetch(url.replace(/\/functions\/v1\/.*$/, '/functions/v1/availability'), { headers: { apikey: key ?? '', Authorization: `Bearer ${key ?? ''}` } });
    const rows: Array<{ checkin_date: string; checkout_date: string }> = await res.json();
    const out = new Set<string>();
    for (const r of rows) for (let d = r.checkin_date; d < r.checkout_date; d = new Date(Date.parse(d + 'T00:00:00Z') + 86_400_000).toISOString().slice(0, 10)) out.add(d);
    return out;
  } catch (e) { console.warn(`Calendar not read (${String(e).slice(0, 120)}); the promo flow cases keep their fixed nights.`); return null; }
}
const booked = await bookedNights();
// Without GOLDEN_OPEN_FROM the open-date cases start at the first window of 15 free nights from today + 30 (a readable calendar); unreadable: today + 40 as before.
const openFrom = Deno.env.get('GOLDEN_OPEN_FROM') ? new Date(Deno.env.get('GOLDEN_OPEN_FROM') + 'T00:00:00Z') : booked ? firstOpenFrom(booked) : null;
if (openFrom && !Deno.env.get('GOLDEN_OPEN_FROM')) console.log(`Open-date cases start ${openFrom.toISOString().slice(0, 10)} (first 15 free nights from today + 30).`);
let cases = goldenCases(new Date(), Deno.env.get('GOLDEN_BOOKED') ?? null, Deno.env.get('GOLDEN_TURNOVER') ?? null, openFrom, Deno.env.get('GOLDEN_SOON') ?? null, booked).filter((c) => !only || only.split(',').some((o) => c.group === o.trim() || c.id === o.trim())).filter((c) => !failedSet || failedSet.has(c.id)).filter((c) => only || failedSet || set === 'full' || inFocus(c)); // --only a,b,c (2026-09-24)
if (failedSet) console.log(`--failed-from: ${cases.length} of ${failedSet.size} failing conversations selected.`);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

type Row = { id: string; ci: number; run: number; turn: number; guest: string; reply: string; fails: string[]; step: string | null; ms: number };
const rows: Row[] = [];
let compactChars = 0, done = 0, cost = 0, cachedTok = 0, inputTok = 0;
console.log(`${cases.length} conversations x ${runs} runs (${only || failedSet ? 'selected' : set} set, ${cases.reduce((n, c) => n + c.turns.length, 0)} turns), ${conc} at a time, budget ${budget ? 'USD ' + budget.toFixed(2) : 'none'}. One line per conversation; nothing is sent to anyone.`);
const jobs = cases.flatMap((c, ci) => Array.from({ length: runs }, (_, k) => ({ c, ci, run: k + 1 })));
let next = 0, stopped = '';
type Stat = { modelTurns: number; cost: number; fallbacks: number };
type Attempt = { rows: Row[]; status: number; bad: boolean; stat: Stat };
const stats: Stat[] = [];
let badHttp = 0; // consecutive probe calls that failed with HTTP 401, 403, 429 or 5xx
const failRow = (c: (typeof jobs)[number]['c'], ci: number, run: number, why: string): Row => ({ id: c.id, ci, run, turn: 0, guest: '-', reply: '', fails: [`probe failed: ${why}`], step: null, ms: 0 });
/** One try at a conversation. Adds its cost to the totals but pushes no rows: the worker commits them after the 3.3 retry decision. */
async function attempt({ c, ci, run }: (typeof jobs)[number]): Promise<Attempt> {
  const stat: Stat = { modelTurns: c.turns.filter((t) => t.kind === 'model' || t.kind === 'midflow').length, cost: 0, fallbacks: 0 };
  const res = await fetch(url, { method: 'POST', headers: probeHeaders,
    body: JSON.stringify({ psid: `probe:${crypto.randomUUID()}`, name: NAME, golden: !probeKey, ...(review ? { review } : {}), turns: c.turns.map((t) => (t.image || t.advance_minutes ? { text: t.say || undefined, image: t.image, advance_minutes: t.advance_minutes } : t.say)) }) });
  const j = await res.json().catch(() => null);
  if (!res.ok || !j?.ok) return { rows: [failRow(c, ci, run, `HTTP ${res.status} ${JSON.stringify(j).slice(0, 200)}`)], status: res.status, bad: false, stat };
  compactChars = j.voice_compact_chars; stat.cost = Number(j.cost_usd) || 0; cost += stat.cost; cachedTok += Number(j.cached_tokens) || 0; inputTok += Number(j.input_tokens) || 0;
  let prev: string | null = null;
  const said: string[] = [], mine: Row[] = [];
  for (const [i, t] of c.turns.entries()) {
    const got = j.turns[i] ?? { reply: '', step: null, ms: 0 };
    said.push(t.say);
    if ((t.kind === 'model' || t.kind === 'flow' || t.kind === 'midflow') && String(got.reply).includes(HANDOFF.uncertain)) stat.fallbacks++;
    const score = scoreReply({ guest: t.say, reply: got.reply, prevReply: prev, kind: t.kind, lang: t.lang, firstTurn: i === 0, siteUrl: SITE_URL, name: NAME,
      held: heldFrom(said, NAME), noInvite: t.noInvite, guestUsedPo: /\bpo\b/i.test(t.say), must: t.must, mustNot: t.mustNot,
      effects: t.effects, effectsText: JSON.stringify(got.effects ?? []) });
    mine.push({ id: c.id, ci, run, turn: i + 1, guest: t.say, reply: got.reply, fails: failures(score), step: got.step, ms: got.ms });
    prev = got.reply;
  }
  return { rows: mine, status: res.status, bad: aiFailing([stat, stat, stat]), stat };
}
async function conv(job: (typeof jobs)[number]) {
  const go = () => attempt(job).catch((e): Attempt => ({ rows: [failRow(job.c, job.ci, job.run, String(e).slice(0, 200))], status: 0, bad: false, stat: { modelTurns: 0, cost: 0, fallbacks: 0 } }));
  let r = await go();
  if (r.status === 403 || r.status === 429 || r.bad) { console.log(`${job.c.id} run ${job.run}: AI call failed (HTTP ${r.status}); waiting 60 s, then once more.`); await sleep(60_000); r = await go(); } // D-478 3.3
  rows.push(...r.rows); stats.push(r.stat);
  badHttp = r.status === 401 || r.status === 403 || r.status === 429 || r.status >= 500 ? badHttp + 1 : 0;
  if (aiFailing(stats) || badHttp >= 3) stopped = 'ai-failing';
  const bad = r.rows.filter((x) => x.fails.length).length;
  console.log(`[${++done}/${jobs.length}] ${job.c.id} run ${job.run}: ${bad ? bad + ' failing repl' + (bad > 1 ? 'ies' : 'y') : 'ok'}`);
}
async function worker() {
  while (next < jobs.length && !stopped) {
    if (maxConvs && next >= maxConvs) { stopped = 'max-convs'; break; }
    if (budget && cost >= budget) { stopped = 'budget-usd'; break; }
    const job = jobs[next++];
    await conv(job); // s74 (Fable): a reset or timeout becomes a failing row inside conv, never a lost run
    await sleep(pause); // free-tier pacing, per worker
  }
}
await Promise.all(Array.from({ length: Math.min(conc, jobs.length) }, worker));
rows.sort((a, b) => a.ci - b.ci || a.run - b.run); // stable: turns stay in order; the table does not depend on which worker finished first
const invalid = stopped === 'ai-failing';
if (stopped) { cases = cases.filter((c) => rows.some((r) => r.id === c.id)); console.log(invalid ? `INVALID: AI calls failed after ${done} of ${jobs.length} conversations. This run does not measure Cassy.` : `Stopped at --${stopped} ${stopped === 'budget-usd' ? budget : maxConvs}: ${done} of ${jobs.length} conversations ran.`); }
const spend = `cost USD ${cost.toFixed(4)} · cache hit ${inputTok ? Math.round(100 * cachedTok / inputTok) : 0}% (${cachedTok} of ${inputTok} prompt tokens)`;

const caseOk = (id: string) => rows.filter((r) => r.id === id).every((r) => !r.fails.length);
const passed = cases.filter((c) => caseOk(c.id)).length;
const byRule = Object.fromEntries(RUBRIC.map((k) => [k, rows.filter((r) => r.fails.some((f) => f.startsWith(k + ':'))).length]));
const cell = (s: string) => s.replace(/\|/g, '\\|').replace(/\n/g, '<br>');
const md = [
  `# Golden run ${new Date().toISOString().slice(0, 16)}Z${invalid ? ' INVALID: AI calls failed' : stopped ? ` (stopped at ${stopped})` : ''}`, '',
  `**${invalid ? 'INVALID: AI calls failed. ' : ''}${passed} / ${cases.length} conversations pass ×${runs}${stopped && !invalid ? ` (stopped at ${stopped} ${stopped === 'budget-usd' ? budget : maxConvs})` : ''}** · ${spend} · follow-up prompt ${compactChars} chars · failing replies by rule: ${RUBRIC.map((k) => `${k} ${byRule[k]}`).join(' · ')}`, '',
  '| Conversation | Run | Turn | Guest | Reply | Result |', '|---|---|---|---|---|---|',
  ...rows.map((r) => `| ${r.id} | ${r.run} | ${r.turn} | ${cell(r.guest)} | ${cell(r.reply)} | ${r.fails.length ? '❌ ' + cell(r.fails.join('; ')) : '✅'} |`),
].join('\n');
if (outPath) await Deno.writeTextFile(outPath, md);
console.log(outPath ? `${passed}/${cases.length} pass x${runs}; ${spend}; table written to ${outPath}` : md);
for (const [k, n] of Object.entries(byRule)) if (n) console.log(`${k}: ${n} failing replies`);
Deno.exit(invalid ? 3 : passed === cases.length ? 0 : 1);
