// daily-digest v17 — D-451: the free mid-stay clean. On an offer day (stay start + 3, +8, +13) one OPS card carries the mid-stay message for the admin to
//   send by hand (the scheduler no longer does); on each clean day a Staff task goes to the cleaners (midstay_clean_task_v1). Chains count as one stay.
// daily-digest v16 — D-290: same-guest chained stays are ONE stay (no turnover line, nights from the chain start), a once-per-chain
//   OPS card with Marifel's Airbnb steps, and a once-per-stay guest-details reminder (cards.ts; sent refs in app_settings.daily_digest_state).
// daily-digest v15 — report shape (phase 4, D-106 #4, 2026-09-13)
// v15: both digests are built as a cascade-core Report (decision, at most five lines, one action)
//   by daily-digest/report.ts (pure, tested in digest.test.ts) and rendered by
//   cascade-core/format.ts renderReport(). Plain text, no Markdown, no phrase bank, no model call.
//   Fetching is unchanged from v14; the v13 guest-name rule and v14 pending rule are kept.
// v14: Finance digest counts EXPENSE rows only, itemised, console link.
// v13: guestDisplay — row.guest_name takes precedence over fuzzy-resolved name.
// v12: .eq('status','confirmed') on resData (excludes cancelled from name resolution).

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { withObservability } from '../_shared/observability.ts';
import { RAIN_HOURS_LIST_PCT, UNIT } from '../_shared/B_weather.ts';
import { heartbeat } from '../_shared/heartbeat.ts';
import { cronAuthFailure } from '../_shared/cron-auth.ts';
import { renderReport, withHeader, autoKeyboard, BTN } from '../_shared/cascade-core/format.ts';
import { friendlyDate, lastUnitNames, opsReport, weeklyFinanceReport, weeklyOpsReport, type CassyWeek, type MidStay, type Weather } from './report.ts';
import { houseTimes } from '../_shared/cascade-core/stay-times.ts';
import { overdue } from '../finance-watch/watch.ts';
import { fetchChains, type Chain } from '../_shared/cascade-core/chains.ts';
import { chainCard, detailsCard, midStayFor, midStayOfferCard, midStayPlan, openMidStayCleanTasks, stayOnFor, type Card, type DetailsStay } from './cards.ts';
import { budgetRows, parseCaps, usageRows, usageWeekLine } from '../system-verifier/governor.ts';

const SUPABASE_URL  = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE  = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const TG_TOKEN      = Deno.env.get('TELEGRAM_BOT_TOKEN') ?? '';
const OPS_CHAT      = Deno.env.get('TELEGRAM_CHAT_ID') ?? '';
const FINANCE_CHAT  = Deno.env.get('TELEGRAM_FINANCE_CHAT_ID') ?? '';
const WEATHER_KEY   = Deno.env.get('GOOGLE_WEATHER_API_KEY') ?? '';
const PROPERTY_ID   = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
const JSON_H        = { 'Content-Type': 'application/json' };
const AVG_STAY_DAYS = 2;
const CONSOLE_URL   = 'https://cascadereservations-del.github.io/cascade-admin-dashboard/';

// ── Telegram (plain text: the report is rendered by code, nothing needs escaping) ──
let sendFailures = 0;
async function tgSend(chatId: string, text: string, reply_markup?: unknown): Promise<boolean> {
  if (!TG_TOKEN || !chatId) { console.warn('tgSend: missing token or chatId'); return false; }
  const res = await fetch(`https://api.telegram.org/bot${TG_TOKEN}/sendMessage`, {
    method: 'POST', headers: JSON_H,
    body: JSON.stringify({ chat_id: chatId, text, disable_web_page_preview: true, reply_markup }),
    signal: AbortSignal.timeout(15_000),
  }).catch(err => { console.error('tgSend fetch error:', String(err)); return null; });
  if (res && !res.ok) console.error('tgSend non-ok:', res.status, await res.text().catch(() => '').then(t => t.slice(0, 200)));
  // SPEC-17 (D-212): the caller decides whether a failed send is a failed run.
  if (!res?.ok) sendFailures += 1;
  return !!res?.ok;
}

// ── Date helpers ──────────────────────────────────────────────
function getManilaDateStr(): string {
  return new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' });
}
const isMonday = (d: string) => new Date(d + 'T00:00:00Z').getUTCDay() === 1;
function addDays(dateStr: string, n: number): string {
  const d = new Date(dateStr + 'T00:00:00Z');
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

// ── Weather (Google Weather API, unchanged from v14) ─────────────
async function fetchWeather(): Promise<Weather | null> {
  if (!WEATHER_KEY) { console.warn('GOOGLE_WEATHER_API_KEY not set'); return null; }
  try {
    const base = 'https://weather.googleapis.com/v1';
    const loc  = `location.latitude=${UNIT.lat}&location.longitude=${UNIT.lon}`;
    const k    = `key=${WEATHER_KEY}`;
    const today = getManilaDateStr();
    const [todayY, todayM, todayD] = today.split('-').map(Number);
    const [curRes, hrRes, dayRes] = await Promise.all([
      fetch(`${base}/currentConditions:lookup?${k}&${loc}`, { signal: AbortSignal.timeout(8_000) }),
      fetch(`${base}/forecast/hours:lookup?${k}&${loc}&hours=24`, { signal: AbortSignal.timeout(8_000) }),
      fetch(`${base}/forecast/days:lookup?${k}&${loc}&days=2`, { signal: AbortSignal.timeout(8_000) }),
    ]);
    if (!curRes.ok) { console.error('Google Weather current:', curRes.status); return null; }
    const cur = await curRes.json();
    const hr  = hrRes.ok  ? await hrRes.json()  : null;
    const day = dayRes.ok ? await dayRes.json() : null;
    const allHours   = (hr?.forecastHours ?? []) as any[];
    const todayHours = allHours.filter((h: any) =>
      h.displayDateTime?.year  === todayY &&
      h.displayDateTime?.month === todayM &&
      h.displayDateTime?.day   === todayD
    );
    const rainHrs = todayHours
      .map((h: any) => ({ hour: Number(h.displayDateTime?.hours ?? 0), prob: Number(h.precipitation?.probability?.percent ?? 0) }))
      .filter(x => x.prob >= RAIN_HOURS_LIST_PCT);
    const rainWindow = rainHrs.length > 0 ? {
      startHour: rainHrs[0].hour,
      endHour:   rainHrs[rainHrs.length - 1].hour,
      peakProb:  Math.max(...rainHrs.map(x => x.prob)),
    } : undefined;
    const thunderProb = todayHours.length
      ? Math.max(0, ...todayHours.map((h: any) => Number(h.thunderstormProbability ?? 0)))
      : Math.round(Number(cur.thunderstormProbability ?? 0));
    const tmrDay = (day?.forecastDays ?? [])[1];
    const tomorrow = tmrDay ? {
      description: String(tmrDay.daytimeForecast?.weatherCondition?.description?.text ?? ''),
      high:        Math.round(Number(tmrDay.maxTemperature?.degrees ?? 0)),
      low:         Math.round(Number(tmrDay.minTemperature?.degrees ?? 0)),
      rainProb:    Math.round(Number(tmrDay.daytimeForecast?.precipitation?.probability?.percent ?? 0)),
      thunderProb: Math.round(Number(tmrDay.daytimeForecast?.thunderstormProbability ?? 0)),
    } : undefined;
    return {
      temp:        Math.round(Number(cur.temperature?.degrees ?? 0)),
      apparent:    Math.round(Number(cur.feelsLikeTemperature?.degrees ?? 0)),
      rainProb:    Math.round(Number(cur.precipitation?.probability?.percent ?? 0)),
      uvIndex:     Math.round(Number(cur.uvIndex ?? 0)),
      description: String(cur.weatherCondition?.description?.text ?? ''),
      thunderProb,
      rainWindow,
      tomorrow,
    };
  } catch (err) {
    console.warn('fetchWeather failed:', String(err));
    return null;
  }
}

// ── OPS digest: fetch, then report.ts decides what is said ───────────────────
// D-290: a booking that continues a same-guest stay is not an arrival, and the one it continues is not a departure.
const dropJunction = (rows: any[] | null, chains: Chain[], date: string, side: 'first_uid' | 'next_uid'): any[] => {
  const uids = new Set(chains.filter((c) => c.junction_date === date).map((c) => c[side]));
  return (rows ?? []).filter((r) => !uids.has(String(r.uid)));
};

async function buildOpsMessage(db: any, today: string, tomorrow: string, chains: Chain[]): Promise<string | null> {
  const wStart = addDays(today, -2);
  const wEnd   = addDays(tomorrow, 2);
  const [
    { data: arrivalsData },
    { data: departuresData },
    { data: tmrArrivalsData },
    { data: tmrDeparturesData },
    { data: inventoryData },
    { data: inHouseData },
    { data: noticesData },
    { data: resData },
    weather,
  ] = await Promise.all([
    db.from('calendar_events').select('uid,guest_name,raw_summary,checkin_time,nights,source')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').eq('checkin_date', today),
    db.from('calendar_events').select('uid,guest_name,raw_summary,checkout_time,nights,source')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').eq('checkout_date', today),
    db.from('calendar_events').select('uid,guest_name,raw_summary,checkin_time,nights,source')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').eq('checkin_date', tomorrow),
    db.from('calendar_events').select('uid,guest_name,raw_summary,checkout_time,source')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').eq('checkout_date', tomorrow),
    db.from('inventory_items')
      .select('name,qty_on_hand,reorder_below,unit,consumption_per_booking')
      .eq('property_id', PROPERTY_ID).eq('is_active', true).not('reorder_below', 'is', null).eq('is_optional', false).order('name'), // s136: optional items never count as low
    db.from('calendar_events').select('uid,guest_name,raw_summary,checkin_date,checkout_date,nights')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').lt('checkin_date', today).gt('checkout_date', today),
    db.from('ops_notices')
      .select('notice_type,title,effective_date,effective_time,duration_hours,feeder')
      .eq('property_id', PROPERTY_ID).eq('is_active', true)
      .in('effective_date', [today, tomorrow])
      .order('effective_date').order('effective_time', { nullsFirst: true }),
    db.from('airbnb_reservations')
      .select('guest_name,checkin_date,checkout_date')
      .not('guest_name', 'is', null)
      .eq('status', 'confirmed')
      .or(`checkin_date.gte.${wStart},checkout_date.gte.${wStart}`)
      .or(`checkin_date.lte.${wEnd},checkout_date.lte.${wEnd}`),
    fetchWeather(),
  ]);

  // Stock runway (unchanged): days of cover at the average stay; no per-booking rate means below-threshold = 0.
  const stock = ((inventoryData ?? []) as any[])
    .map(it => {
      const qty = Number(it.qty_on_hand);
      const cpb = Number(it.consumption_per_booking ?? 0);
      const runway = cpb > 0 ? (qty / cpb) * AVG_STAY_DAYS : (qty <= Number(it.reorder_below ?? 0) ? 0 : 999);
      return { name: String(it.name), qty_on_hand: qty, unit: it.unit, runway };
    })
    .filter(it => it.runway <= 5)
    .sort((a, b) => a.runway - b.runway)
    .slice(0, 5);

  // Telegram plan §2: a staff nudge on the second morning of any stay of three nights or more.
  // D-290: a chained stay is one stay, so the nights are counted from the chain's first check-in.
  const midStay: MidStay[] = ((inHouseData ?? []) as any[]).flatMap((s) => {
    const guest = String(s.guest_name ?? '').trim() || (String(s.raw_summary ?? '').toLowerCase() !== 'reserved' && s.raw_summary) || 'the guest';
    const m = midStayFor({ uid: s.uid, guest, checkin_date: String(s.checkin_date), checkout_date: String(s.checkout_date), nights: s.nights }, today, chains);
    return m ? [m] : [];
  });

  // SPEC-05 D (session 56): a confirmed direct booking arriving within 3 days whose ID is not on file - the door-code card
  // waits for it, so this line is the nudge. An RPC (arrivals_without_id_v1): guest_profile_details is revoked from
  // service_role, and the table read failed silently on 2026-09-27. A failed read shows no line rather than a wrong one.
  const { data: noId, error: noIdErr } = await db.rpc('arrivals_without_id_v1', { p_from: today, p_to: addDays(today, 3) });
  if (noIdErr) console.error('arrivals_without_id_v1 failed', String(noIdErr.message));
  const idMissing = ((noIdErr ? [] : noId ?? []) as any[]).map((b) => ({ guest: String(b.guest_name ?? '').trim().split(/\s+/)[0] || 'a guest', checkin: String(b.checkin_date) }));

  // stay_times_fees_20270117: the house times, for stays with no time of their own. A failed read falls back to 14:00 / 12:00.
  const { data: houseRow, error: houseErr } = await db.from('app_settings').select('value').eq('key', 'house_times').maybeSingle();
  if (houseErr) console.warn('house_times read failed', String(houseErr.message));
  const house = houseTimes(houseRow?.value);

  const report = opsReport({
    today, tomorrow, house,
    arrivals: dropJunction(arrivalsData, chains, today, 'next_uid'), departures: dropJunction(departuresData, chains, today, 'first_uid'),
    tmrArrivals: dropJunction(tmrArrivalsData, chains, tomorrow, 'next_uid'), tmrDepartures: dropJunction(tmrDeparturesData, chains, tomorrow, 'first_uid'),
    notices: noticesData ?? [], stock, weather, resRows: resData ?? [], midStay, idMissing,
    stayOn: [...stayOnFor(chains, today, 'today'), ...stayOnFor(chains, tomorrow, 'tomorrow')],
  });
  return report ? withHeader(report.kind, friendlyDate(today), renderReport(report)) : null;
}

// ── D-290 stay cards: the chain heads-up and the guest-details reminder ──────────────────────────────
// Each is sent ONCE per ref. system_task_open_v1 returns the task id whether the row is new or old, so it cannot tell
// "already sent"; the sent refs live in app_settings.daily_digest_state (the power-watch pattern). A failed send is not
// recorded, so tomorrow's run tries again (not for D-451 offer cards: the offer day passes, so a failed offer send is lost;
// the admin still sees the clean-day Staff task). The Done / Saved taps (stc:done, crm:done) are handled in telegram-expense.
const STATE_KEY = 'daily_digest_state', KEEP = 200, CHAIN_HORIZON_DAYS = 14;
type SentState = { stc: string[]; crm: string[]; mso: string[] };

async function sendCard(db: any, card: Card): Promise<boolean> {
  const ok = await tgSend(OPS_CHAT, card.text, autoKeyboard(card.text, card.buttons));
  if (!ok) return false;
  const { error } = await db.rpc('system_task_open_v1', { p_property_id: PROPERTY_ID, p_source_kind: card.kind, p_source_ref: card.ref, p_title: card.title, p_detail: card.detail, p_priority: 'normal' });
  if (error) console.warn(`system_task_open_v1 ${card.kind}: ${String(error.message).slice(0, 160)}`);
  return true;
}

/** Guests of these stays (checking in within 2 days or in house) with no ID, no mobile number and no phone saved. */
async function detailsStays(db: any, today: string, chains: Chain[]): Promise<DetailsStay[]> {
  const { data: rows, error } = await db.from('calendar_events').select('uid,guest_name,checkin_date,source,linked_reservation_id')
    .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').lte('checkin_date', addDays(today, 2)).gt('checkout_date', today);
  if (error) { console.warn('guest_details calendar read:', String(error.message).slice(0, 160)); return []; }
  const continued = new Set(chains.map((c) => c.next_uid)); // the guest of a chain already arrived with its first booking
  const stays = ((rows ?? []) as any[]).filter((r) => !continued.has(String(r.uid)));
  const linked = stays.map((r) => r.linked_reservation_id).filter(Boolean);
  // a direct stay is 'direct:<booking>' while it is a request and 'cascade-direct-<booking>' once confirmed; only the first was matched
  const directId = (uid: unknown) => /^(?:direct:|cascade-direct-)(.+)$/.exec(String(uid))?.[1] ?? '';
  const directIds = stays.map((r) => directId(r.uid)).filter(Boolean);
  const [air, dir] = await Promise.all([
    linked.length ? db.from('airbnb_reservations').select('id,guest_id,guest_name,confirmation_code').in('id', linked) : { data: [] },
    directIds.length ? db.from('booking_inquiries').select('id,guest_id,guest_name').in('id', directIds) : { data: [] },
  ]);
  const byAir = new Map(((air.data ?? []) as any[]).map((r) => [r.id, r])), byDir = new Map(((dir.data ?? []) as any[]).map((r) => [r.id, r]));
  const found: DetailsStay[] = [];
  for (const r of stays) {
    const a = byAir.get(r.linked_reservation_id), d = byDir.get(directId(r.uid));
    const x = a ?? d;
    if (!x?.guest_id) continue;
    found.push({ guestId: x.guest_id, guest: String(x.guest_name ?? r.guest_name ?? '').trim() || 'Guest', checkin: String(r.checkin_date), code: a?.confirmation_code ?? null, source: a ? 'airbnb' : 'direct' });
  }
  if (!found.length) return [];
  // An RPC: guest_profile_details is revoked from service_role. Missing RPC = no reminders, never a wrong one.
  const { data: miss, error: missErr } = await db.rpc('guests_missing_details_v1', { p_guest_ids: [...new Set(found.map((f) => f.guestId))] });
  if (missErr) { console.warn('guests_missing_details_v1 unavailable:', String(missErr.message).slice(0, 160)); return []; }
  const missing = new Set(((miss ?? []) as any[]).map((m) => (typeof m === 'string' ? m : m?.guest_id)));
  return found.filter((f) => missing.has(f.guestId));
}

async function stayCards(db: any, today: string, chains: Chain[]): Promise<void> {
  const { data: st } = await db.from('app_settings').select('value').eq('key', STATE_KEY).maybeSingle();
  const state: SentState = { stc: [...(st?.value?.stc ?? [])], crm: [...(st?.value?.crm ?? [])], mso: [...(st?.value?.mso ?? [])] };
  let changed = false;
  const once = async (list: string[], card: Card) => {
    if (list.includes(card.ref) || !(await sendCard(db, card))) return;
    list.push(card.ref); changed = true;
  };
  const horizon = addDays(today, CHAIN_HORIZON_DAYS);
  for (const c of chains.filter((x) => x.junction_date >= today && x.junction_date <= horizon)) await once(state.stc, chainCard(c));
  for (const s of await detailsStays(db, today, chains)) await once(state.crm, detailsCard(s, today));
  // D-451: the free mid-stay clean. One offer card per stay and clean (sent once, ref in state.mso), one Staff task per clean day (idempotent in SQL).
  try {
    const { data: stayRows, error: stayErr } = await db.from('calendar_events').select('uid,guest_name,raw_summary,checkin_date,checkout_date')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').lte('checkin_date', today).gte('checkout_date', today);
    if (stayErr) console.warn('midstay calendar read:', String(stayErr.message).slice(0, 160));
    else {
      const plan = midStayPlan((stayRows ?? []) as any[], today, chains);
      for (const o of plan.offers) {
        const card = midStayOfferCard(o, today);
        if (state.mso.includes(card.ref) || !(await tgSend(OPS_CHAT, card.text, autoKeyboard(card.text)))) continue;
        state.mso.push(card.ref); changed = true;
      }
      await openMidStayCleanTasks(db, PROPERTY_ID, plan.cleans, today);
    }
  } catch (e) { console.warn('midstay cards failed:', String(e).slice(0, 200)); }
  if (changed) await db.from('app_settings').upsert({ key: STATE_KEY, value: { stc: state.stc.slice(-KEEP), crm: state.crm.slice(-KEEP), mso: state.mso.slice(-KEEP) }, updated_at: new Date().toISOString() }, { onConflict: 'key' });
}

// ── Weekly OPS roll-up (Mondays, Telegram plan §4): low stock, work orders, handoffs, the week ahead ──
async function buildWeeklyOpsMessage(db: any, today: string): Promise<string> {
  const weekEnd = addDays(today, 7);
  const since = new Date(new Date(`${today}T00:00:00Z`).getTime() - 7 * 86_400_000).toISOString();
  const [{ data: inv }, { data: wo }, { data: ho }, { data: arr }, { data: wk, error: wkErr }] = await Promise.all([
    db.from('inventory_items').select('name,qty_on_hand,reorder_below,unit')
      .eq('property_id', PROPERTY_ID).eq('is_active', true).not('reorder_below', 'is', null).eq('is_optional', false).order('name'), // s136: optional items never count as low
    // An RPC: work_orders is revoked from service_role; the table read got 403 and reported none (2026-09-28).
    db.rpc('open_work_orders_v1', { p_property_id: PROPERTY_ID }),
    db.from('concierge_handoffs').select('psid,guest_name,risk,created_at').eq('status', 'open').order('created_at'),
    db.from('calendar_events').select('guest_name,raw_summary,checkin_date,nights')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').gte('checkin_date', today).lt('checkin_date', weekEnd).order('checkin_date'),
    // D-285: the week's handoffs by risk. Advisory: a failed read drops the first sentence of the handoff line.
    db.from('concierge_handoffs').select('risk').gte('created_at', since),
  ]);
  if (wkErr) console.warn('[daily-digest] week handoffs', wkErr.message);
  const lowStock = ((inv ?? []) as any[]).filter((i) => Number(i.qty_on_hand) <= Number(i.reorder_below))
    .map((i) => ({ name: String(i.name), qty_on_hand: Number(i.qty_on_hand), unit: i.unit, runway: 0 }));
  const report = weeklyOpsReport({
    today, lowStock, lastUnit: lastUnitNames((inv ?? []) as any[]),
    workOrders: ((wo ?? []) as any[]).map((w) => ({ title: String(w.title), priority: w.priority })),
    handoffs: ((ho ?? []) as any[]).map((h) => ({ guest: h.guest_name, key: h.psid, risk: h.risk, hours: (Date.now() - Date.parse(String(h.created_at))) / 3_600_000 })),
    weekRisks: ((wk ?? []) as any[]).map((h) => h.risk ?? null),
    arrivals: ((arr ?? []) as any[]).map((s) => ({ guest: String(s.guest_name ?? '').trim() || String(s.raw_summary ?? 'Guest'), date: String(s.checkin_date), nights: s.nights })),
  });
  return withHeader('weekly', `week of ${friendlyDate(today)}`, renderReport(report));
}

// ── Finance digest ──────────────────────────────────────────────────────────
async function buildFinanceMessage(db: any, today: string): Promise<string | null> {
  const firstOfMonth = new Date(today + 'T00:00:00Z').getUTCDate() === 1;
  const { data: pendingRows } = await db
    .from('transactions')
    .select('transaction_date,payee_name,category,gross_amount,source')
    .eq('property_id', PROPERTY_ID)
    .eq('status', 'pending_review')
    .eq('txn_type', 'expense')
    .order('transaction_date', { ascending: true });
  let lastExport: string | null = null;
  if (firstOfMonth) {
    const { data: lastTxn } = await db.from('airbnb_transactions').select('txn_date')
      .order('txn_date', { ascending: false }).limit(1).maybeSingle();
    lastExport = lastTxn?.txn_date ?? null;
  }
  // Session 25: cron 4 runs on Mondays now, so the Finance digest is the weekly roll-up —
  // pending receipts, overdue payouts (finance-watch's own rule) and System-health warnings.
  const [{ data: airbnb }, { data: direct }, { data: hc }] = await Promise.all([
    db.from('airbnb_reservations').select('confirmation_code,guest_name,checkin_date,host_payout,payout_email_message_id,status')
      .eq('property_id', PROPERTY_ID).eq('status', 'confirmed').is('payout_email_message_id', null).lte('checkin_date', today),
    db.from('booking_inquiries').select('id,guest_name,checkin_date,deposit_amount,submitted_at,receipt_image_path,status')
      .eq('property_id', PROPERTY_ID).eq('status', 'pending').is('receipt_image_path', null).gte('checkin_date', today),
    db.from('admin_health_check_runs').select('check_key,label,status,count,detail').eq('property_id', PROPERTY_ID).in('status', ['warn', 'fail']).order('check_key'),
  ]);
  const overdueLines = overdue(today, airbnb ?? [], direct ?? []).map((o) => o.line);
  const warns = ((hc ?? []) as any[]).map((h) => ({ check: String(h.check_key ?? ''), label: String(h.label), n: Number(h.count ?? 0), status: String(h.status), d: { d: h.detail } }));
  // SPEC-10 control 11: who confirmed or declined a booking this week. Advisory, like the rest of
  // the roll-up: if the read fails the week's report still goes out, one line poorer.
  const since = new Date(new Date(`${today}T00:00:00Z`).getTime() - 7 * 86_400_000).toISOString();
  const { data: decided, error: decErr } = await db.rpc('finance_decisions_week_v1', { p_property_id: PROPERTY_ID, p_since: since });
  if (decErr) console.warn('[daily-digest] finance decisions', decErr.message);
  // D-285: Cassy's week (voice-lint hits, house misses). Advisory like the decisions line.
  const { data: cassy, error: cassyErr } = await db.rpc('cassy_week_v1', { p_since: since });
  if (cassyErr) console.warn('[daily-digest] cassy week', cassyErr.message);
  const weekly = weeklyFinanceReport({
    today, pending: pendingRows ?? [], overdueLines, warns, consoleUrl: CONSOLE_URL,
    decisions: (decided ?? []) as Array<{ reviewer: string; approved: number; rejected: number }>,
    cassy: cassyErr ? null : (cassy as CassyWeek | null),
  });
  // D-294: the API governor's week in one line (real spend, top features, test runs, headroom). Advisory like the lines above:
  // any read that fails skips the line, never the digest. p_days 8 covers the 7-day window on a Manila Monday.
  try {
    const [u, b, c] = await Promise.all([
      db.rpc('api_usage_daily_v1', { p_days: 8 }),
      db.rpc('api_budget_daily_v1', { p_days: 8 }),
      db.from('app_settings').select('value').eq('key', 'api_caps').maybeSingle(),
    ]);
    const caps = parseCaps(c.data?.value);
    if (u.error || b.error || c.error || !caps) console.warn('[daily-digest] api usage week', u.error?.message ?? b.error?.message ?? c.error?.message ?? 'api_caps unusable');
    else weekly.lines.push('', usageWeekLine(usageRows(u.data), budgetRows(b.data), caps, today));
  } catch (e) { console.warn('[daily-digest] api usage week', String(e).slice(0, 200)); }
  if (firstOfMonth) weekly.lines.unshift(`Monthly CSV: download Airbnb Transaction History and send the .csv to this chat (last export covered ${lastExport ?? 'unknown'}).`);
  return withHeader('weekly', `week of ${friendlyDate(today)}`, renderReport(weekly));
}

// ── Main handler ────────────────────────────────────────────────────────────
Deno.serve(withObservability({ functionName: 'daily-digest', route: 'ops' }, async (req: Request) => {
  if (req.method !== 'POST') return new Response(JSON.stringify({ error: 'method_not_allowed' }), { status: 405, headers: JSON_H });
  // s124 L4: every POST path (send, heartbeat, dry) needs the cron secret; fails closed when CASCADE_CRON_SHARED_SECRET is unset. Checked before any client, heartbeat or Telegram call.
  const denied = cronAuthFailure(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'));
  if (denied) return denied;
  // D-285: ?dry=1 builds both Monday texts whatever the weekday and returns them; nothing is sent, no heartbeat.
  if (new URL(req.url).searchParams.get('dry') === '1') {
    const db = createClient(SUPABASE_URL, SERVICE_ROLE), today = getManilaDateStr();
    const [ops, finance] = await Promise.all([buildWeeklyOpsMessage(db, today), buildFinanceMessage(db, today)]);
    return new Response(JSON.stringify({ ok: true, dry: true, date: today, ops, finance }), { status: 200, headers: JSON_H });
  }
  let mode = 'ops';
  try { const b = await req.json(); mode = String(b?.mode ?? 'ops').toLowerCase(); } catch { /* default ops */ }
  const db    = createClient(SUPABASE_URL, SERVICE_ROLE);
  const hb0   = heartbeat(db, mode === 'finance' ? 'weekly-finance-monday-0700' : 'daily-digest-ops-0700');
  sendFailures = 0;
  const hb = (phase: 'started' | 'succeeded' | 'failed', code?: string) => phase === 'succeeded' && sendFailures > 0 ? hb0('failed', `TELEGRAM_SEND_FAILED:${sendFailures}`) : hb0(phase, code);
  await hb('started');
  const today = getManilaDateStr();
  const tmr   = addDays(today, 1);
  console.log(`daily-digest v16: mode=${mode} date=${today}`);
  try {
    if (mode === 'finance') {
      if (!FINANCE_CHAT) return new Response(JSON.stringify({ ok: false, error: 'FINANCE_CHAT not configured' }), { status: 500, headers: JSON_H });
      const msg = await buildFinanceMessage(db, today);
      if (msg === null) {
        console.log(`daily-digest v15: skipping Finance — no pending expenses, not 1st of month`);
        await hb('succeeded');
        return new Response(JSON.stringify({ ok: true, mode, date: today, skipped: true, reason: 'no_pending' }), { status: 200, headers: JSON_H });
      }
      await tgSend(FINANCE_CHAT, msg, autoKeyboard(msg, BTN.expense)); // session 28: money cards carry Log expense / Records
    } else {
      if (!OPS_CHAT) return new Response(JSON.stringify({ ok: false, error: 'OPS_CHAT not configured' }), { status: 500, headers: JSON_H });
      if (isMonday(today)) { const wk = await buildWeeklyOpsMessage(db, today); await tgSend(OPS_CHAT, wk, autoKeyboard(wk)); }
      const chains = await fetchChains(db, PROPERTY_ID, addDays(today, -30), addDays(today, CHAIN_HORIZON_DAYS));
      const msg = await buildOpsMessage(db, today, tmr, chains);
      if (msg !== null) await tgSend(OPS_CHAT, msg, autoKeyboard(msg)); // session 28: 📨 -> Copy/Revise, 📦 -> Inventory
      // D-290: the cards never block the digest above, and a failure here is logged, not a failed run.
      await stayCards(db, today, chains).catch((e) => console.error('stayCards failed:', String(e).slice(0, 200)));
      if (msg === null) {
        console.log(`daily-digest v15: skipping OPS — nothing actionable (${today})`);
        await hb('succeeded');
        return new Response(JSON.stringify({ ok: true, mode, date: today, skipped: true, reason: 'no_activity' }), { status: 200, headers: JSON_H });
      }
    }
    await hb('succeeded');
    return new Response(JSON.stringify({ ok: true, mode, date: today }), { status: 200, headers: JSON_H });
  } catch (err) {
    console.error('daily-digest v15 error:', String(err));
    await hb('failed', String(err).slice(0, 80));
    return new Response(JSON.stringify({ ok: false, error: String(err) }), { status: 500, headers: JSON_H });
  }
}));
