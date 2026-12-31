// submit-cleaning v33
// v33 (Dec 31 2026): four named places (bed, living, kitchen, bathroom) before and after make a turnover complete, as Lloyd
//   decided for the card checklist; it was five. Mid-stay was already four. A report sent by the old checklist still passes.
// v32 (s103, 2026-10-31, D-354): a meter mismatch on an earlier report no longer blocks a new one (the 409
//   meter_followup_unresolved gate is gone); the mismatch is flagged and resolved from the admin card.
// v31 (session 41, 2026-09-21): the graduated meter-mismatch alert's last step. An unresolved
//   'mismatch' on an earlier turnover at this property refuses the next turnover or deep clean
//   with 409 meter_followup_unresolved. The checklist raises and clears it at sign-in, so this
//   refusal is the backstop, not the user-facing gate. Needs release meter_followup_resolution_20260921.
// v30 (session 27, 2026-09-17): the SERVER owns the previous meter reading. The form fetches it at
//   page load, so Honey's second turnover of 16 Sep (submitted 10 min after the first) carried
//   prev = 0 and a 3914 kWh delta that tripped the anomaly card. Now the latest stored reading for
//   the property is the previous one, the payload only fills the gap, a zero is never a real meter,
//   and the deltas are recomputed here.
// v28 (2026-09-16): Lloyd reported turnover-report emails silently stopped
//   (~Sept 7) while Telegram kept working fine. Root cause: the GAS forward
//   (email + Drive + Calendar) was fire-and-forget — .catch(console.warn)
//   only, never awaited, response never inspected. Apps Script web apps
//   always return HTTP 200 even on a caught internal error, so checking
//   response.ok alone would not have caught it either; the JSON body's
//   `result` field has to be read. Now awaited and checked, alerting
//   Finance on failure. Same fix applied symmetrically to the OPS Telegram
//   dispatch, which had the identical silent-failure shape (tgPost caught
//   its own errors and only console.warn'd) — a dead bot token or a
//   kicked-from-group chat would have failed exactly as invisibly.
// Changes from v25:
// - MID-STAY (v7.8): cleaningType 'mid_stay' is a light refresh while the guest is
//   still in the unit. Completeness branch requires only MIDSTAY photo floor; no
//   turnover meter/electric/water requirement. Type label + finance label added.
//   v27: mid-stay photo floor raised 2->4 pre + 4 after (cover major areas).
// - RATE FIX: cleaner_rate_schedule lookup was querying non-existent columns
//   (cleaner_name/cleaning_type/rate_amount) and silently always falling back to
//   P500. Now reads the real schema: latest effective_from row, general_rate for
//   deep_clean, regular_rate for everything else (turnover/regular/mid_stay).
// - ADDITIONAL EXPENSES (v7.8): payload.extraExpenses[] -> one expense transaction
//   per line (category 'cleaning', source 'manual', logged_by cleaner). Admin-only.
//   A single Finance-group card summarises them. Non-blocking.

import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { requireStaffAccess, staffAuthResponse } from '../_shared/staff-auth.ts';
import { withObservability } from '../_shared/observability.ts';
import { evaluateGasResponse, gasTimeoutMs } from './gas-response.ts';
import { parseDriveArchive, archiveNotice, tagTakenAt } from './drive-archive.ts';
import { countUploaded, type PhotoEntry, photoOutsideScope, photoUrl, refreshSignedPhotoUrls } from './photos.ts';
import { buildPhotoManifest } from './photo-manifest.ts';
import {
  meterReasons, parseMeterSkip, skipRefusedFromV2, keepDeltas, meterFlagForSkip, meterNoPhotoNotice, pendingBetween,
  flagForOrder, meterBackwardsParts, meterOrderNotice, METER_BLOCKING_TYPES,
} from './meter-skip.ts';
import { buildReportFacts, loadReportFacts } from './report-facts.ts';
import { deriveReadAt, serverNotes, mergeMeterNotes, clientNotesOf, prevReadingId, insertMeterReading } from './meter-guard.ts';
import { meterNeighbours, meterOrderParts, repointNext, stayKey, stayDays, usageSamples, type MeterRow, type Neighbours } from '../_shared/meter-order.ts';
// v29 (session 26, 2026-09-16, Telegram plan §5/§6): OPS report and Finance cards open with the
//   shared header line; every [URGENT] note raises a work order (raise_work_order_v1, idempotent
//   per session + note index) and posts an OPS card with a lite-tier suggested action. The
//   cleaning session is recorded first; work-order failures only warn.
import { withHeader, autoKeyboard } from '../_shared/cascade-core/format.ts';
import { feeDueText, payDay } from '../_shared/cleaning-fee.ts';
import { isNoFee, NO_SECOND_FEE, resolveFee } from './fee.ts';
import { raiseWorkOrder, suggestFix, workOrderCard } from '../_shared/cascade-core/workorders.ts';

// This recovered function predates generated database types. Keep its helper
// boundary structurally untyped until a generated Database contract replaces it.
type LegacyDatabaseClient = { from: (relation: string) => any };

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...CORS, 'Content-Type': 'application/json' },
  });
}

interface ExtraExpense {
  amount?:      number | string;
  description?: string;
}

interface UtilityHistoryRow {
  kwh_per_night: number | string | null;
  m3_per_night: number | string | null;
}

interface Payload {
  propertyId?:               string;
  submissionId?:            string;
  cleaningDate?:            string;
  cleaningType?:            string;
  formData?:                Record<string, unknown>;
  electricReading?:         string | number;
  waterReading?:            string | number;
  previousElectricReading?: number | null;
  previousWaterReading?:    number | null;
  deltaKwh?:                number | null;
  deltaM3?:                 number | null;
  lastGuestName?:           string;
  numberOfNights?:          number;
  checkInDate?:             string;
  checkOutDate?:            string;
  completionRate?:          number;
  meta?:                    { rate?: number; doneItems?: number; totalItems?: number };
  checklistDetails?:        unknown;
  meterPhotosSkipped?:      boolean;
  meterPhotoSkipNote?:      string;
  allNotes?:                unknown[];
  urgentItems?:             string;
  photos?:                  Record<string, PhotoEntry[]>;
  sessionFolderId?:         string;
  sessionFolderUrl?:        string;
  diagnostics?:             Record<string, unknown>;
  extraExpenses?:           ExtraExpense[];
  [key: string]: unknown;
}

// v28: returns whether the send actually landed, instead of only console.warn
// on failure — a Telegram failure was exactly as silent as the GAS/email one
// used to be (see the GAS-forward comment below), just never yet observed.
// D-354: same resolve link verify-meter-photo uses.
const RESOLVE_URL = 'https://cascadereservations-del.github.io/cascade-admin-dashboard/#/operations';

async function tgPost(token: string, method: string, body: Record<string, unknown>): Promise<{ ok: boolean; reason?: string }> {
  try {
    const resp = await fetch(`https://api.telegram.org/bot${token}/${method}`, {
      method:  'POST',
      headers: { 'Content-Type': 'application/json' },
      body:    JSON.stringify(body),
      signal:  AbortSignal.timeout(20_000),
    });
    if (!resp.ok) {
      const t = await resp.text().catch(() => '');
      console.warn(`tgPost ${method} failed ${resp.status}:`, t);
      return { ok: false, reason: `HTTP ${resp.status}: ${t.slice(0, 200)}` };
    }
    return { ok: true };
  } catch (err) {
    console.warn(`tgPost ${method} threw:`, err);
    return { ok: false, reason: String(err) };
  }
}

function typeLabelOf(cleaningType: string): string {
  return cleaningType === 'deep_clean' ? '\uD83E\uDDF9 DEEP CLEAN'
       : cleaningType === 'emergency'  ? '\uD83D\uDEA8 EMERGENCY'
       : cleaningType === 'mid_stay'   ? '\uD83D\uDECE\uFE0F MID-STAY'
       : '\uD83D\uDD04 TURNOVER';
}


// The cleaner fee (D-301) lives in ./fee.ts: the schedule row of the clean's pay day, or "rate missing" / "rate could not be read".

async function dispatchTelegram(
  token:        string,
  chatId:       string,
  cleanerName:  string,
  unitName:     string,
  cleaningDate: string,
  cleaningType: string,
  startTime:    string,
  lastGuestName: string,
  nights:       number,
  checkInDate:  string | null,
  checkOutDate: string | null,
  completionPct: number,
  elecNum:      number,
  waterNum:     number,
  deltaKwh:     number | null,
  deltaM3:      number | null,
  urgentItems:  string,
  photos:       Record<string, PhotoEntry[]> | undefined,
): Promise<{ ok: boolean; reason?: string }> {

  const elecStr   = !isNaN(elecNum)  ? `${elecNum} kWh`  : '\u2014';
  const waterStr  = !isNaN(waterNum) ? `${waterNum} m\u00b3` : '\u2014';
  const dElec     = deltaKwh !== null ? ` (\u0394${deltaKwh >= 0 ? '+' : ''}${deltaKwh.toFixed(1)} kWh)` : '';
  const dWat      = deltaM3  !== null ? ` (\u0394${deltaM3  >= 0 ? '+' : ''}${deltaM3.toFixed(2)} m\u00b3)` : '';
  const typeLabel = typeLabelOf(cleaningType);
  const isMidStay = cleaningType === 'mid_stay';
  const hasUrgent = (urgentItems ?? '').trim().length > 0;
  const completion = completionPct >= 100 ? `\u2705 ${completionPct}%` : `\u26A0\uFE0F ${completionPct}%`;
  const guestLabel = isMidStay ? '\uD83D\uDC65 Current Guest' : '\uD83D\uDC65 Last Guest';

  const lines: string[] = [
    `\uD83E\uDDF9 *Cleaning Report Submitted*`,
    `\uD83D\uDCCD ${unitName}  \u2022  ${typeLabel}`,
    ``,
    `\uD83D\uDC64 Cleaner: ${cleanerName}`,
    `\uD83D\uDCC5 Date: ${cleaningDate}${startTime ? '  \u2022  ' + startTime : ''}`,
    `${guestLabel}: ${lastGuestName}`,
    ...(nights > 0 && !isMidStay ? [`\uD83C\uDF19 Nights: ${nights}`]         : []),
    ...(checkOutDate && !isMidStay ? [`\uD83D\uDCE4 Check-out: ${checkOutDate}`]: []),
    ...(isMidStay ? [`\uD83D\uDECE\uFE0F Mid-stay refresh (guest still in unit)`] : []),
    ``,
    ...(!isMidStay ? [
      `\u26A1 Electric: ${elecStr}${dElec}`,
      `\uD83D\uDCA7 Water: ${waterStr}${dWat}`,
      ``,
    ] : []),
    `${completion} Completion: ${completionPct}%`,
    ...(hasUrgent ? [``, `\u26A0\uFE0F *Issues flagged:*`, urgentItems] : []),
    // D-204 finding 1: this line used to end every report as a constant string, sent before
    // Code.gs was even called. On 2026-09-19 it told OPS that Honey's photos were archived while
    // the archive had in fact failed (1c332d83, drive_files null). The archive is now announced
    // from the gasWork success branch, once the ids are actually back, and nowhere else.
  ];

  const sent = await tgPost(token, 'sendMessage', { chat_id: chatId, text: withHeader('cleaning', `${isMidStay ? 'mid-stay' : 'report'} ${cleaningDate}`, lines.join('\n')), parse_mode: 'Markdown' });
  if (!sent.ok) return sent;

  if (!photos || typeof photos !== 'object') return sent;
  const meterUrls = (photos['section_meter'] ?? []).map(photoUrl).filter((u): u is string => u !== null);
  if (meterUrls.length === 0) return sent;

  const meterCap = `\uD83D\uDCF7 Meter Readings \u2014 ${cleaningDate} (${cleanerName})`;
  if (meterUrls.length === 1) {
    await tgPost(token, 'sendPhoto', { chat_id: chatId, photo: meterUrls[0], caption: meterCap });
  } else {
    const media = meterUrls.slice(0, 10).map((url, i) => ({
      type:  'photo',
      media: url,
      ...(i === 0 ? { caption: meterCap } : {}),
    }));
    await tgPost(token, 'sendMediaGroup', { chat_id: chatId, media });
  }
  return sent;
}

async function dispatchFinanceCard(
  supabase:       LegacyDatabaseClient,
  tgToken:        string,
  tgFinanceId:    string,
  propertyId:     string | null,
  cleanerName:    string,
  unitName:       string,
  cleaningDate:   string,
  cleaningType:   string,
  isComplete:     boolean,
  reasons:        string[],
  precleanCount:  number,
  aftercleanCount: number,
  meterCount:     number,
  totalPhotoCount: number,
  checkInDate:    string | null,
  checkOutDate:   string | null,
  noFee:          boolean, // one fee per stay: the database saved this report with fee_amount 0
): Promise<void> {
  if (!tgToken || !tgFinanceId) return;

  const typeLabel = typeLabelOf(cleaningType);

  if (isComplete) {
    const feeAmount = noFee ? null : await resolveFee(supabase, propertyId, cleaningType, payDay({ checkout_date: checkOutDate, checkin_date: checkInDate, cleaned_at: new Date().toISOString() }, cleaningDate));

    const lines = [
      `\uD83E\uDDF9 *Cleaning Complete \u2014 ${unitName}*`,
      `\uD83D\uDCC5 ${cleaningDate}  \u00b7  ${typeLabel}`,
      `\uD83D\uDC64 Cleaner: ${cleanerName}`,
      ``,
      `\uD83D\uDCF7 Photos: ${totalPhotoCount} total  (pre:${precleanCount} | after:${aftercleanCount} | meter:${meterCount})`,
      `\u2705 Completion: 100%`,
      ``,
      ...(feeAmount ? [
        `\uD83D\uDCB0 *Fee due: ${feeDueText(feeAmount)}*`,
        `\u2139\uFE0F Send /payclean to issue payment card.`,
      ] : [NO_SECOND_FEE]),
    ];
    await tgPost(tgToken, 'sendMessage', {
      chat_id:    tgFinanceId,
      text:       withHeader('finance', `cleaning fee ${cleaningDate}`, lines.join('\n')),
      parse_mode: 'Markdown',
    });
  } else {
    const reasonList = reasons.map(r => `\u2022 ${r}`).join('\n');
    const lines = [
      `\uD83E\uDDF9 *Cleaning Incomplete \u2014 ${unitName}*`,
      `\uD83D\uDCC5 ${cleaningDate}  \u00b7  ${typeLabel}`,
      `\uD83D\uDC64 Cleaner: ${cleanerName}`,
      ``,
      `\u26A0\uFE0F *Missing items:*`,
      reasonList,
      ``,
      `\uD83D\uDCF7 Photos: ${totalPhotoCount} total  (pre:${precleanCount} | after:${aftercleanCount} | meter:${meterCount})`,
      `\u274C No fee card sent \u2014 resolve incomplete items first.`,
    ];
    await tgPost(tgToken, 'sendMessage', {
      chat_id:    tgFinanceId,
      text:       withHeader('attention', `cleaning incomplete ${cleaningDate}`, lines.join('\n')),
      parse_mode: 'Markdown',
    });
  }
}

// v7.8: insert cleaner-incurred expenses and send a single Finance summary card.
async function processExtraExpenses(
  supabase:     LegacyDatabaseClient,
  propertyId:   string | null,
  cleanerName:  string,
  cleaningDate: string,
  unitName:     string,
  raw:          ExtraExpense[] | undefined,
  tgToken:      string | undefined,
  tgFinanceId:  string | undefined,
  sessionId:    string,
  submitterId:  string,
): Promise<void> {
  if (!Array.isArray(raw) || raw.length === 0) return;

  const clean = raw
    .map(x => ({ amount: Number(x.amount), description: String(x.description ?? '').trim() }))
    .filter(x => Number.isFinite(x.amount) && x.amount > 0 && x.description.length > 0);
  if (clean.length === 0) return;

  const txnDate = cleaningDate && /^\d{4}-\d{2}-\d{2}$/.test(cleaningDate)
    ? cleaningDate
    : new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' });

  if (!propertyId) return;
  const rows = clean.map(x => ({
    property_id:             propertyId,
    cleaning_session_id:     sessionId,
    submitted_by_user_id:    submitterId,
    expense_date:            txnDate,
    amount:                  x.amount,
    currency:                'PHP',
    description:             x.description,
    status:                  'pending_review',
  }));

  const { error } = await supabase.from('cleaning_expense_claims').insert(rows);
  if (error) {
    console.warn('[extra-expenses] insert non-fatal:', error.message);
    return;
  }

  if (tgToken && tgFinanceId) {
    const total = clean.reduce((s, x) => s + x.amount, 0);
    const list  = clean.map(x => `\u2022 \u20B1${x.amount.toFixed(2)} \u2014 ${x.description}`).join('\n');
    const lines = [
      `\uD83E\uDDFE *Cleaning Expense Claims \u2014 ${unitName}*`,
      `\uD83D\uDCC5 ${cleaningDate}  \u00b7  \uD83D\uDC64 ${cleanerName}`,
      ``,
      list,
      ``,
      `\uD83D\uDCB0 *Total to reimburse: \u20B1${total.toFixed(2)}*`,
      `\u2139\uFE0F Pending Finance review. No ledger transaction was created.`,
    ];
    await tgPost(tgToken, 'sendMessage', {
      chat_id:    tgFinanceId,
      text:       lines.join('\n'),
      parse_mode: 'Markdown',
    }).catch(err => console.warn('[extra-expenses] card non-fatal:', err));
  }
}

// 2026-10-27: the 90-day history comes from usageSamples (meter-order.ts), which leaves out rows still spanning a gap
// a late report has not filled. `note` marks a later stay re-measured after a late report.
async function checkUtilityAnomaly(
  samples:        UtilityHistoryRow[],
  kwhPerNight:    number | null,
  m3PerNight:     number | null,
  cleaningDate:   string,
  cleanerName:    string,
  nights:         number,
  deltaKwh:       number | null,
  deltaM3:        number | null,
  tgToken:        string,
  tgFinanceId:    string,
  note:           string | null = null,
): Promise<void> {
  if (!tgToken || !tgFinanceId) return;
  if (kwhPerNight === null && m3PerNight === null) return;

  try {
    if (samples.length < 3) {
      console.log(`[anomaly] skipped: ${samples.length} samples (need \u22653)`);
      return;
    }

    const meanKwh = samples.reduce((s, r) => s + Number(r.kwh_per_night), 0) / samples.length;
    const meanM3  = samples.filter(r => r.m3_per_night !== null)
                        .reduce((s, r) => s + Number(r.m3_per_night), 0)
                  / (samples.filter(r => r.m3_per_night !== null).length || 1);

    const THRESHOLD = 2.0;
    const elecFlag  = kwhPerNight !== null && kwhPerNight > meanKwh  * THRESHOLD;
    const waterFlag = m3PerNight  !== null && m3PerNight  > meanM3   * THRESHOLD;

    if (!elecFlag && !waterFlag) return;

    const lines: string[] = [
      `\u26A1\uD83D\uDCA7 *Utility Anomaly Detected*`,
      `\uD83D\uDCCD Cascade Hideaway`,
      `\uD83D\uDCC5 ${cleaningDate}  \u00b7  \uD83E\uDDF9 ${cleanerName}  \u00b7  \uD83C\uDF19 ${nights}n`,
      ...(note ? [note] : []),
      ``,
    ];

    if (elecFlag) lines.push(
      `\u26A1 *Electricity HIGH*`,
      `   This stay:  ${kwhPerNight!.toFixed(1)} kWh/night (\u0394${(deltaKwh ?? 0).toFixed(1)} kWh total)`,
      `   90-day avg: ${meanKwh.toFixed(1)} kWh/night`,
      `   Ratio:      ${(kwhPerNight! / meanKwh).toFixed(1)}\u00d7 \u2014 exceeds 2\u00d7 threshold`,
      ``,
    );

    if (waterFlag) lines.push(
      `\uD83D\uDCA7 *Water HIGH*`,
      `   This stay:  ${m3PerNight!.toFixed(2)} m\u00b3/night (\u0394${(deltaM3 ?? 0).toFixed(2)} m\u00b3 total)`,
      `   90-day avg: ${meanM3.toFixed(2)} m\u00b3/night`,
      `   Ratio:      ${(m3PerNight! / meanM3).toFixed(1)}\u00d7 \u2014 exceeds 2\u00d7 threshold`,
      ``,
    );

    lines.push(`_Check meter photos and guest behaviour. May indicate leak, forgotten AC, or metering error._`);

    await tgPost(tgToken, 'sendMessage', {
      chat_id:    tgFinanceId,
      text:       lines.join('\n'),
      parse_mode: 'Markdown',
    });

  } catch (e) {
    console.warn('[anomaly] check non-fatal:', e);
  }
}

Deno.serve(withObservability({ functionName: 'submit-cleaning', route: 'ops' }, async (req: Request) => {
  const t0 = Date.now();   // the GAS abort is a deadline from here (gasTimeoutMs), not a flat wait
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });

  try {
    const payload: Payload = await req.json();

    const propertyId = String(payload.propertyId ?? '');
    if (!payload.submissionId || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(payload.submissionId)) {
      return json({ ok: false, error: 'valid_submission_id_required' }, 400);
    }
    const identity = await requireStaffAccess(req, 'submit_cleaning', propertyId);

    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
      { auth: { persistSession: false } }
    );

    if (payload.submissionId) {
      const { data: dupes, count } = await supabase
        .from('cleaning_sessions')
        .select('id, meter_photos_skipped, cleaning_type', { count: 'exact' })
        .eq('submission_id', payload.submissionId).limit(1);
      if ((count ?? 0) > 0) {
        // D-352: a retry after a lost response re-asks for the notice task; the rpc is idempotent.
        if (dupes?.[0]?.meter_photos_skipped === true && METER_BLOCKING_TYPES.has(String(dupes[0].cleaning_type))) {
          try {
            // Only when this session's reading was stored (flagged), as on the first pass.
            const { data: mr } = await supabase.from('meter_readings').select('id').eq('session_id', dupes[0].id).limit(1);
            if (mr?.length) {
              const { error: dupErr } = await supabase.rpc('meter_no_photo_notice_v1', { p_session_id: dupes[0].id });
              if (dupErr) console.warn('[meter-skip] duplicate notice non-fatal:', dupErr.message);
            }
          } catch (err) { console.warn('[meter-skip] duplicate notice threw (non-fatal):', err); }
        }
        return json({ ok: true, status: 'duplicate_ignored', message: 'Already recorded.' });
      }
    }

    const fd            = (payload.formData ?? {}) as Record<string, unknown>;
    const cleanerName   = String(fd.cleanerName   ?? payload.cleanerName   ?? '\u2014');
    const unitName      = String(fd.unitName      ?? 'Cascade Bria');
    const cleaningType  = String(payload.cleaningType ?? fd.cleaningType ?? 'turnover');
    const isMidStay     = cleaningType === 'mid_stay';

    const cleaningDate  = String(payload.cleaningDate ?? fd.cleaningDate ?? new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' }));
    const startTime     = String(fd.startTime ?? payload.startTime ?? '') || '';
    const checkInDate   = String(fd.checkInDate   ?? payload.checkInDate  ?? '') || null;
    let   checkOutDate  = String(fd.checkOutDate  ?? payload.checkOutDate ?? '') || null;
    const lastGuestName = String(fd.lastGuestName ?? payload.lastGuestName ?? '\u2014');
    let   nights        = Number(fd.numberOfNights ?? payload.numberOfNights ?? 0);
    // Live 2026-09-25: Nyke Perez's report arrived with check-out = check-in (19 -> 19 Sep), so nothing matched it to
    // the 20 Sep checkout and OPS got three missed-cleaning alerts for a clean that was done. A report that is not a
    // mid-stay and whose check-out is not after its check-in takes the calendar stay that starts on that check-in.
    if (checkInDate && checkOutDate && checkOutDate <= checkInDate && cleaningType !== 'mid_stay' && propertyId) {
      const { data: stay } = await supabase.from('calendar_events').select('checkout_date, nights')
        .eq('property_id', propertyId).eq('checkin_date', checkInDate).neq('status', 'cancelled')
        .gt('checkout_date', checkInDate).order('checkout_date').limit(1).maybeSingle();
      if (stay?.checkout_date) {
        console.log(JSON.stringify({ event: 'stay_dates_repaired', checkin: checkInDate, from: checkOutDate, to: stay.checkout_date }));
        checkOutDate = String(stay.checkout_date);
        nights = Number(stay.nights) || nights;
      }
    }
    const completionPct = Number(payload.completionRate ?? payload.meta?.rate ?? 0);
    const notes         = Array.isArray(payload.allNotes)
      ? payload.allNotes.map((n: unknown) => {
          const note = n as Record<string, unknown>;
          return `[${note.section ?? ''}]: ${note.isUrgent ? '[URGENT] ' : ''}${note.text ?? ''}`;
        }).join('\n')
      : '';

    const elecNum  = parseFloat(String(payload.electricReading ?? ''));
    const waterNum = parseFloat(String(payload.waterReading    ?? ''));
    // v30: previous = the stored reading for the stay before this one; the page's value only fills a gap; 0 = unknown.
    // 2026-10-27: "before" is by stay check-out date (meter-order.ts), so a late report is checked against its own
    // neighbours instead of the newest reading on file, and the later stay's usage is re-pointed after the insert.
    const asPrev = (v: unknown) => { const n = Number(v); return Number.isFinite(n) && n > 0 ? n : null; };
    let prevElec = asPrev(payload.previousElectricReading), prevWater = asPrev(payload.previousWaterReading);
    // Never later than the cleaning day: a future check-out (typo, check-in autofill) is not a later stay.
    const stayDate = (checkOutDate && /^\d{4}-\d{2}-\d{2}$/.test(checkOutDate) && !isMidStay && checkOutDate < cleaningDate)
      ? checkOutDate : cleaningDate;
    let around: Neighbours = { prevElec: null, nextElec: null, prevWater: null, nextWater: null };
    let meterRows: MeterRow[] | null = null;   // also the anomaly history (usageSamples); null = not read, no alert
    if (propertyId) {
      const { data: rows, error: rowsErr } = await supabase.from('meter_readings')
        .select('id, electric_curr, water_curr, electric_prev, water_prev, kwh_per_night, m3_per_night, recorded_at, read_at, meter_flag, cleaning_sessions(cleaning_type, checkout_date, nights_stayed)')
        .eq('property_id', propertyId)
        .order('recorded_at', { ascending: false }).limit(400);
      if (!rowsErr) {
        meterRows = rows as MeterRow[];
        // Mid-stays included: stored deltas chain through them, as before. Once the rows are read the page's
        // "previous" no longer fills a gap - an old cached page sends the newest reading, not this stay's neighbour.
        around = meterNeighbours(rows as MeterRow[] | null, stayDate, true);
        prevElec = around.prevElec?.value ?? null;
        prevWater = around.prevWater?.value ?? null;
      }
      if (prevElec !== asPrev(payload.previousElectricReading) || prevWater !== asPrev(payload.previousWaterReading)) {
        console.log(JSON.stringify({ event: 'meter_prev_corrected', page: [payload.previousElectricReading, payload.previousWaterReading], server: [prevElec, prevWater], stay: stayDate }));
      }
    }
    const deltaKwh = (!isNaN(elecNum)  && prevElec  !== null) ? Number((elecNum  - prevElec).toFixed(2))  : null;
    const deltaM3  = (!isNaN(waterNum) && prevWater !== null) ? Number((waterNum - prevWater).toFixed(3)) : null;
    const kwhPerNight = (deltaKwh !== null && nights > 0) ? Number((deltaKwh / nights).toFixed(2)) : null;
    const m3PerNight  = (deltaM3  !== null && nights > 0) ? Number((deltaM3  / nights).toFixed(3)) : null;

    /* D-219 (2026-09-23) refused a reading below the stay before it or above the stay after it. Lloyd 2026-10-31: nothing
       blocks a report. The report is saved, the reading is flagged 'under_review' with no deltas (never a negative one),
       the later stay is not re-pointed from it, and OPS is told; an admin reinstates, edits or asks for a resend. */
    const { skipped: meterPhotosSkipped, note: meterSkipNote } =
      parseMeterSkip(payload.meterPhotosSkipped, payload.meterPhotoSkipNote);
    const elecIn = isNaN(elecNum) ? null : elecNum, waterIn = isNaN(waterNum) ? null : waterNum;
    // Stay-order findings first; when the history could not be read, fall back to "lower than the previous" so a negative delta is never stored.
    let orderParts = meterOrderParts(elecIn, waterIn, around);
    if (!orderParts.length) orderParts = meterBackwardsParts(elecIn, prevElec, waterIn, prevWater);
    const orderMsg = orderParts.length ? orderParts.join('; ') : null;
    // A declared skip has no photo behind its numbers: estimate_pending until the next verified reading (D-352), which wins over under_review.
    const meterFlag = flagForOrder(meterFlagForSkip(meterPhotosSkipped, cleaningType), orderMsg);
    if (orderMsg) {
      console.log(JSON.stringify({ event: 'meter_backwards_accepted_pending', flag: meterFlag, typed: [elecNum, waterNum], prev: [prevElec, prevWater], next: [around.nextElec?.value ?? null, around.nextWater?.value ?? null], stay: stayDate }));
    }
    const urgentItems = String(payload.urgentItems ?? '');

    const ph = (payload.photos ?? {}) as Record<string, PhotoEntry[]>;
    // 2026-09-25: scoped to this property and this cleaner, not this submission id (photos.ts photoOutsideScope).
    if (photoOutsideScope(ph, propertyId, identity.userId)) return json({ ok: false, error: 'invalid_photo_scope' }, 400);
    await refreshSignedPhotoUrls(supabase, ph);
    const precleanCount   = countUploaded(ph, 'section_preclean');
    const aftercleanCount = countUploaded(ph, 'section_afterclean');
    const meterCount      = countUploaded(ph, 'section_meter');
    const otherCount      = Object.keys(ph)
      .filter(k => !['section_preclean', 'section_afterclean', 'section_meter'].includes(k))
      .reduce((s, k) => s + countUploaded(ph, k), 0);
    const totalPhotoCount = precleanCount + aftercleanCount + meterCount + otherCount;
    const issueCount      = Array.isArray(payload.allNotes)
      ? payload.allNotes.filter((n) => (n as Record<string, unknown>).isUrgent === true).length
      : 0;

    const reasons: string[] = [];

    // Was the NEIGHBOURING stay also skipped? By stay order (D-352): the stays either side of this check-out date,
    // not the latest filed. can_skip_meter_photos_v2 accepts service_role; on any error or odd answer the old
    // latest-by-filing-order query below still runs, so a missing v2 function never opens or closes the rule.
    let previousSkipped = false;
    if (meterPhotosSkipped && propertyId) {
      let verdict: boolean | null = null;
      try {
        const { data: v2, error: v2Err } = await supabase.rpc('can_skip_meter_photos_v2',
          { p_property_id: propertyId, p_checkout_date: checkOutDate });
        if (v2Err) console.warn('[meter-skip] v2 failed, using the old check:', v2Err.message);
        else verdict = skipRefusedFromV2(v2);
      } catch (err) { console.warn('[meter-skip] v2 threw, using the old check:', err); }
      if (verdict !== null) previousSkipped = verdict;
      else {
      const { data: prev } = await supabase
        .from('cleaning_sessions')
        .select('meter_photos_skipped')
        .eq('property_id', propertyId)
        .in('cleaning_type', ['turnover', 'deep_clean'])
        .order('cleaned_at', { ascending: false })
        .limit(1);
      previousSkipped = prev?.[0]?.meter_photos_skipped === true;
      }
    }

    if (cleaningType === 'emergency') {
      if (totalPhotoCount < 2) reasons.push(`emergency_photos_short_${totalPhotoCount}_of_2`);
      if (!urgentItems.trim() && issueCount === 0) reasons.push('emergency_no_issue_note');
    } else if (isMidStay) {
      // Mid-stay: guest in unit, no checkout. Cover the major areas (bed/living, CR,
      // kitchen, floors): 4 pre + 4 after. No meter/electric/water requirement.
      if (precleanCount   < 4) reasons.push(`midstay_preclean_short_${precleanCount}_of_4`);
      if (aftercleanCount < 4) reasons.push(`midstay_afterclean_short_${aftercleanCount}_of_4`);
    } else {
      if (precleanCount   < 4) reasons.push(`preclean_short_${precleanCount}_of_4`);
      if (aftercleanCount < 4) reasons.push(`afterclean_short_${aftercleanCount}_of_4`);
      reasons.push(...meterReasons(meterCount, meterPhotosSkipped, previousSkipped));
      if (isNaN(elecNum))  reasons.push('electric_reading_missing');
      if (isNaN(waterNum)) reasons.push('water_reading_missing');
    }
    const isComplete = reasons.length === 0;

    const { data: session, error: sessionErr } = await supabase
      .from('cleaning_sessions')
      .insert({
        submission_id:          payload.submissionId ?? null,
        cleaner_name:           cleanerName,
        cleaning_type:          cleaningType,
        cleaned_at:             new Date().toISOString(),
        last_guest_name:        lastGuestName,
        nights_stayed:          nights || null,
        checkin_date:           checkInDate,
        checkout_date:          checkOutDate,
        completion_pct:         completionPct,
        checklist_details:      payload.checklistDetails ?? null,
        notes:                  notes || null,
        session_folder_id:      payload.sessionFolderId ?? null,
        property_id:            propertyId,
        submitted_by_user_id:   identity.userId,
        preclean_photo_count:   precleanCount,
        afterclean_photo_count: aftercleanCount,
        meter_photo_count:      meterCount,
        other_photo_count:      otherCount,
        total_photo_count:      totalPhotoCount,
        issue_count:            issueCount,
        is_complete:            isComplete,
        incomplete_reasons:     reasons.length ? reasons : null,
        meter_photos_skipped:   meterPhotosSkipped,
        meter_photo_skip_note:  meterPhotosSkipped ? meterSkipNote : null,
      })
      .select('id, fee_amount')
      .single();

    if (sessionErr) throw sessionErr;
    const sessionId: string = session.id;

    // Round 6 set A: the photo list of this report (what was sent, by group, and what the checklist expected but never came),
    // read by cleaning_report_v1. A separate write so a missing column (function deployed before the migration) or any other
    // error never loses the report: the report screen then shows the photo folder as before.
    try {
      const { error: manifestErr } = await supabase.from('cleaning_sessions')
        .update({ photo_manifest: buildPhotoManifest(ph, cleaningType, meterPhotosSkipped) }).eq('id', sessionId);
      if (manifestErr) console.warn('[photo-manifest] not saved (non-fatal):', manifestErr.message);
    } catch (err) { console.warn('[photo-manifest] threw (non-fatal):', err); }

    // Insert diagnostics row (D) - admin-only, non-blocking
    if (payload.diagnostics && propertyId) {
      const diag = payload.diagnostics as Record<string, unknown>;
      supabase.from('cleaning_diagnostics').insert({
        session_id:          sessionId,
        property_id:         propertyId,
        submission_id:       payload.submissionId ?? null,
        user_agent:          diag.userAgent    ?? null,
        app_version:         diag.app_version  ?? null,
        session_duration_s:  typeof diag.session_duration_s === 'number' ? diag.session_duration_s : null,
        photos_failed:       typeof diag.photos_failed === 'number' ? diag.photos_failed : 0,
        upload_retry_count:  typeof diag.upload_retry_count === 'number' ? diag.upload_retry_count : 0,
      }).then(({ error }) => {
        if (error) console.warn('[diagnostics] insert non-fatal:', error.message);
      });
    }

    // v7.8: cleaner-incurred expenses -> transactions + finance card (non-blocking)
    const TG_TOKEN      = Deno.env.get('TELEGRAM_BOT_TOKEN');
    const TG_CHAT_ID    = Deno.env.get('TELEGRAM_CHAT_ID');
    const TG_FINANCE_ID = Deno.env.get('TELEGRAM_FINANCE_CHAT_ID');

    await processExtraExpenses(
      supabase, propertyId, cleanerName, cleaningDate, unitName,
      payload.extraExpenses, TG_TOKEN, TG_FINANCE_ID, sessionId, identity.userId,
    ).catch(err => console.warn('[extra-expenses] non-fatal:', err));

    let meterWritten = false;
    const repointed: { id: string; patch: Record<string, number | null> }[] = [];
    if (!isNaN(elecNum) || !isNaN(waterNum)) {
      const kd = keepDeltas(orderMsg, meterFlag);
      // Meter guard (D-461/D-462): when the meter was read, and the notes for the admin card. Nothing here blocks or asks anyone.
      const guardNow = new Date();
      const readAt = deriveReadAt((payload as { meterPhotoMeta?: unknown }).meterPhotoMeta, checkOutDate, guardNow);
      const meterNotes = mergeMeterNotes(
        serverNotes({
          readAt: readAt.readAt, source: readAt.source, checkoutDate: checkOutDate, now: guardNow,
          electricCurr: isNaN(elecNum) ? null : elecNum, electricPrev: prevElec,
          waterCurr: isNaN(waterNum) ? null : waterNum, waterPrev: prevWater,
          occupiedStay: nights > 0 && !isMidStay,
        }),
        clientNotesOf((payload as { meterChecks?: unknown }).meterChecks));
      const meterRow = {
        session_id:     sessionId,
        electric_prev:  prevElec,
        electric_curr:  isNaN(elecNum)  ? null : elecNum,
        electric_delta: kd ? deltaKwh : null,
        water_prev:     prevWater,
        water_curr:     isNaN(waterNum) ? null : waterNum,
        water_delta:    kd ? deltaM3 : null,
        kwh_per_night:  kd ? kwhPerNight : null,
        m3_per_night:   kd ? m3PerNight : null,
        recorded_at:    new Date().toISOString(),
        property_id:    propertyId,
        submitted_by_user_id: identity.userId,
        ...(meterFlag ? { meter_flag: meterFlag } : {}),
        read_at:         readAt.readAt,
        read_at_source:  readAt.source,
        prev_reading_id: prevReadingId(around),
        meter_notes:     meterNotes,
      };
      const { res: ins, guardColumns, retried } = await insertMeterReading((r) => supabase.from('meter_readings').insert(r).select('id'), meterRow);
      if (retried) console.warn('[meter-guard] first insert failed, kept the reading without ' + (guardColumns ? 'prev_reading_id:' : 'the guard columns:'), ins.error ? JSON.stringify(ins.error).slice(0, 200) : 'ok');
      const meterErr = ins.error;
      const newReadingId: string | null = ins.data?.[0]?.id ?? null;
      if (meterErr) {
        console.error('meter_readings insert (non-fatal):', meterErr);
      } else {
        meterWritten = true;
        // A late report sits between two stays: the later stay's usage was measured across both, so re-point it here.
        // A pending reading is unproven, so it must not move the later stay's usage either.
        if (!meterFlag) for (const { id, patch } of repointNext(around, isNaN(elecNum) ? null : elecNum, isNaN(waterNum) ? null : waterNum)) {
          const repoint = guardColumns && newReadingId ? { ...patch, prev_reading_id: newReadingId } : patch;
          const { error: rpErr } = await supabase.from('meter_readings').update(repoint).eq('id', id).eq('property_id', propertyId);
          if (rpErr) console.error(JSON.stringify({ event: 'meter_next_repoint_failed', next_id: id, patch, error: rpErr.message }));
          else { console.log(JSON.stringify({ event: 'meter_next_repointed', next_id: id, patch })); repointed.push({ id, patch }); }
        }
      }
    }

    // D-352: tell the admins (follow-up task, then one Finance line). Both non-fatal: the report is already saved.
    if (meterPhotosSkipped && meterFlag && meterWritten) {
      try {
        const { error: noticeErr } = await supabase.rpc('meter_no_photo_notice_v1', { p_session_id: sessionId });
        if (noticeErr) console.warn('[meter-skip] notice task non-fatal:', noticeErr.message);
      } catch (err) { console.warn('[meter-skip] notice task threw (non-fatal):', err); }
      if (TG_TOKEN && TG_FINANCE_ID) {
        const sentP = tgPost(TG_TOKEN, 'sendMessage', {
          chat_id: TG_FINANCE_ID, text: withHeader('finance', 'no meter photo', meterNoPhotoNotice(cleanerName, lastGuestName, checkOutDate, meterSkipNote, reasons.includes('meter_skip_consecutive_not_permitted'))),
        }).catch(err => console.warn('[meter-skip] finance line non-fatal:', err));
        const rt = (globalThis as unknown as { EdgeRuntime?: { waitUntil(p: Promise<unknown>): void } }).EdgeRuntime;
        if (rt?.waitUntil) rt.waitUntil(sentP);
      }
    }

    // s104: an out-of-order reading was accepted; tell OPS once, with the way to resolve it. Non-fatal and not awaited.
    if (meterWritten && meterFlag === 'under_review' && TG_TOKEN && TG_CHAT_ID) {
      const sentO = tgPost(TG_TOKEN, 'sendMessage', {
        chat_id: TG_CHAT_ID, text: withHeader('cleaning', `meter out of order ${cleaningDate}`, meterOrderNotice(cleanerName, lastGuestName, checkOutDate, orderParts)),
        reply_markup: { inline_keyboard: [[{ text: 'Open and resolve', url: RESOLVE_URL }]] },
      }).catch(err => console.warn('[meter-order] notice non-fatal:', err));
      const rtO = (globalThis as unknown as { EdgeRuntime?: { waitUntil(p: Promise<unknown>): void } }).EdgeRuntime;
      if (rtO?.waitUntil) rtO.waitUntil(sentO);
    }

    if (meterWritten && !meterRows) console.warn('[anomaly] skipped: meter history was not read');
    if (meterWritten && meterRows && TG_TOKEN && TG_FINANCE_ID) {
      const since = Date.now() - 90 * 86_400_000, skip = repointed.map(r => r.id);
      let samples = usageSamples(meterRows, since, skip);
      if (samples.length < 3) {   // too few clean stays: the old, looser history beats no alert at all
        const loose = usageSamples(meterRows, since, skip, false);
        console.log(`[anomaly] clean samples ${samples.length}, using all ${loose.length}`);
        samples = loose;
      }
      // An alert says when its own usage covers more days than the stay (a vacancy or a report still missing).
      const span = (days: number | null, n: number) => days !== null && n > 0 && days > n + 1 ? `_Covers ${days} days for ${n} night${n === 1 ? '' : 's'}._` : null;
      const edge = (globalThis as unknown as { EdgeRuntime?: { waitUntil(p: Promise<unknown>): void } }).EdgeRuntime;
      const keep = (p: Promise<void>, what: string) => { const q = p.catch(err => console.warn(`[anomaly] ${what} non-fatal:`, err)); if (edge?.waitUntil) edge.waitUntil(q); };
      // Mid-stay does not establish a turnover baseline; skip anomaly check.
      const thisGap = pendingBetween(meterRows, around.prevElec?.key ?? around.prevWater?.key, stayDate);
      if (thisGap) console.log(JSON.stringify({ event: 'anomaly_skipped_pending_gap', stay: stayDate }));
      if (!isMidStay && !meterFlag && !thisGap && (kwhPerNight !== null || m3PerNight !== null)) {
        keep(checkUtilityAnomaly(samples, kwhPerNight, m3PerNight, cleaningDate, cleanerName, nights, deltaKwh, deltaM3, TG_TOKEN, TG_FINANCE_ID,
          span(stayDays(around.prevElec?.key, stayDate), nights)), 'this stay');
      }
      // The later stay's usage just changed: it gets the same 2x check, once, with its own numbers (2026-10-27).
      for (const { id, patch } of repointed) {
        const row = [around.nextElec?.row, around.nextWater?.row].find(r => r?.id === id);
        if (!row || row.cleaning_sessions?.cleaning_type === 'mid_stay') continue;
        if (pendingBetween(meterRows, stayDate, stayKey(row))) { console.log(JSON.stringify({ event: 'anomaly_skipped_pending_gap', repointed: id })); continue; }
        const kpn = 'kwh_per_night' in patch ? patch.kwh_per_night : null, mpn = 'm3_per_night' in patch ? patch.m3_per_night : null;
        if (kpn === null && mpn === null) continue;
        const rn = Number(row.cleaning_sessions?.nights_stayed) || 0;
        const note = [`_Re-measured after the late report for the stay out ${stayDate}._`, span(stayDays(stayDate, stayKey(row)), rn)].filter(Boolean).join('\n');
        keep(checkUtilityAnomaly(samples, kpn, mpn, stayKey(row), '—', rn,
          patch.electric_delta ?? null, patch.water_delta ?? null, TG_TOKEN, TG_FINANCE_ID, note), 're-measured');
      }
    }

    if (TG_TOKEN && TG_FINANCE_ID) {
      dispatchFinanceCard(
        supabase, TG_TOKEN, TG_FINANCE_ID, propertyId,
        cleanerName, unitName, cleaningDate, cleaningType,
        isComplete, reasons,
        precleanCount, aftercleanCount, meterCount, totalPhotoCount,
        checkInDate, checkOutDate, isNoFee(session),
      ).catch(err => console.warn('[finance-card] non-fatal:', err));
    }

    // v29: each [URGENT] note becomes a work order + OPS card (Telegram plan §6). Non-blocking.
    if (propertyId && Array.isArray(payload.allNotes)) {
      const urgent = payload.allNotes
        .map((n) => n as Record<string, unknown>)
        .filter((n) => n.isUrgent === true && String(n.text ?? '').trim());
      urgent.forEach((n, i) => {
        const issue = String(n.text).trim();
        const args = {
          sourceKind: 'cleaning_issue' as const, sourceRef: `cleaning_session:${sessionId}:${i + 1}`,
          title: issue, detail: `Cleaner note (${String(n.section ?? 'checklist')}) by ${cleanerName} on ${cleaningDate}${lastGuestName !== '—' ? ` after ${lastGuestName}` : ''}: ${issue}`,
          priority: 'high' as const, reporter: cleanerName, guestName: lastGuestName !== '—' ? lastGuestName : undefined,
        };
        raiseWorkOrder(supabase, args).then(async (wo) => {
          if (!wo?.created || !TG_TOKEN || !TG_CHAT_ID) return;
          const s = await suggestFix(issue, `reported by the cleaner on ${cleaningDate}${wo.next_checkin ? `, next guest arrives ${wo.next_checkin}` : ''}`);
          const card = workOrderCard('cleaning', args, wo, s); // session 28: 📨 guest reply -> Copy/Revise buttons
          await tgPost(TG_TOKEN, 'sendMessage', { chat_id: TG_CHAT_ID, text: card, reply_markup: autoKeyboard(card) });
        }).catch((err) => console.warn('[work-order] non-fatal:', err));
      });
    }

    if (TG_TOKEN && TG_CHAT_ID) {
      // v28: dispatchTelegram now reports whether the OPS message actually
      // landed. tgPost already caught its own errors and just console.warn'd
      // them before, so a dead bot token or a kicked-from-group chat failed
      // exactly as silently as the GAS/email path did — nobody would know
      // OPS never saw a report. On failure, alert Finance (a different chat,
      // same bot) instead of a console.warn nobody reads.
      dispatchTelegram(
        TG_TOKEN, TG_CHAT_ID,
        cleanerName, unitName, cleaningDate, cleaningType, startTime,
        lastGuestName, nights, checkInDate, checkOutDate,
        completionPct, elecNum, waterNum, deltaKwh, deltaM3,
        urgentItems,
        payload.photos as Record<string, PhotoEntry[]> | undefined,
      ).then(async (result) => {
        if (result.ok || !TG_FINANCE_ID) return;
        console.warn('Telegram OPS dispatch failed:', result.reason);
        await tgPost(TG_TOKEN, 'sendMessage', {
          chat_id: TG_FINANCE_ID,
          text: `⚠️ OPS Telegram report FAILED — ${unitName} · ${cleaningDate} · ${cleanerName}\nReason: ${result.reason ?? 'unknown'}\nThe cleaning session was recorded; the OPS group likely never saw this report.`,
        });
      }).catch(err => console.warn('Telegram dispatch non-fatal:', err));
    } else {
      console.warn('TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID not set');
    }

    const GAS_URL = Deno.env.get('GAS_SCRIPT_URL');
    if (GAS_URL) {
      const operationalPayload = { ...payload, extraExpenses: undefined };
      // v28: the GAS forward (email + Drive + Calendar) used to be fully
      // fire-and-forget — a rejected fetch just logged a console.warn nobody
      // reads, so the turnover-report email could silently stop for weeks
      // while Telegram (dispatched separately above) kept working fine,
      // exactly the failure Lloyd reported 2026-09-16. Apps Script web apps
      // always return HTTP 200, even for a caught internal error (doPost's
      // own try/catch returns {result:'error', message}), so response.ok
      // alone can't detect a failure — the JSON body's `result` field must
      // be checked too. Any failure now posts to Finance so it's visible the
      // same day, not discovered weeks later from a missing inbox email.
      // Report email upgrade (Dec 2026): the checked meter figures, photo checks and the stay's utility costs travel as
      // payload.verified, so Code.gs formats numbers this function already trusts. Any failure here is verified: null and
      // the e-mail falls back to the old meter box; it never delays or fails the forward beyond the three short reads.
      const factsWork = loadReportFacts(supabase, 'cleaning-photos', payload.photos, (payload as { meterPhotoMeta?: unknown }).meterPhotoMeta)
        .then((f) => buildReportFacts({
          checkin: checkInDate, checkout: checkOutDate, nights, isMidStay,
          elecTyped: isNaN(elecNum) ? null : elecNum, waterTyped: isNaN(waterNum) ? null : waterNum,
          prevElec, prevWater, deltaKwh, deltaM3, kwhPerNight, m3PerNight, orderMsg,
          elecCached: f.elecCached, waterCached: f.waterCached, rateRows: f.rateRows, billingCfg: f.billingCfg, costDay: stayDate,
        }))
        .catch((e) => { console.warn('report facts skipped:', String(e).slice(0, 120)); return null; });
      // A slow read never holds up the report: after 3 s the e-mail goes without the facts.
      // Dec 23: the facts are awaited HERE, before the response, so the Apps Script request leaves while this request is
      // still open, exactly as before the report email upgrade. From Dec 19 the request was started only after the facts
      // resolved inside a background promise; the Dec 19 and Dec 21 turnovers then never reached Apps Script (no log row,
      // no e-mail, no Finance alert) while the resend tool, which sends at once, got through.
      let factsTimer: ReturnType<typeof setTimeout> | undefined;
      const verified = await Promise.race([
        factsWork,
        new Promise<null>((r) => { factsTimer = setTimeout(() => r(null), 3000); }),
      ]);
      if (factsTimer !== undefined) clearTimeout(factsTimer);
      const gasWork = fetch(GAS_URL, {
        method:  'POST',
        headers: { 'Content-Type': 'text/plain;charset=utf-8' },
        body:    JSON.stringify({ ...operationalPayload, verified }),
        signal:  AbortSignal.timeout(gasTimeoutMs(t0)),
      }).then(async (res) => {
        const bodyText = await res.text().catch(() => '');
        const { failed, reason } = evaluateGasResponse(res.ok, res.status, bodyText);
        if (!failed) {
          // SPEC-15 phase 1: keep the Drive ids so the archive is findable without the e-mail.
          const archive = parseDriveArchive(bodyText);
          if (!archive) return;
          try {
            archive.files = tagTakenAt(archive.files, payload.photos?.section_meter, (payload as { meterPhotoMeta?: unknown }).meterPhotoMeta);
          } catch (e) { console.warn('taken_at skipped:', String(e).slice(0, 120)); }   // optional; never a false "GAS FAILED"
          const { error: archiveErr } = await supabase.from('cleaning_sessions').update({
            session_folder_id:  archive.folderId,
            session_folder_url: archive.folderUrl,
            drive_files:        archive.files,
          }).eq('id', sessionId);
          if (archiveErr) console.warn('drive archive not stored:', archiveErr.message);
          // D-204 finding 1: the ONLY place that tells OPS the photos reached Drive. It runs after
          // Code.gs answered, so it cannot claim an archive that never happened. No message at all
          // means Code.gs sent no folder id; the failure branches below alert Finance.
          if (TG_TOKEN && TG_CHAT_ID) {
            await tgPost(TG_TOKEN, 'sendMessage', {
              chat_id: TG_CHAT_ID,
              text: withHeader('cleaning', `archive ${cleaningDate}`, archiveNotice(archive, unitName, cleaningDate)),
            });
          }
          return;
        }
        console.warn('GAS forward failed:', reason);
        if (TG_TOKEN && TG_FINANCE_ID) {
          await fetch(`https://api.telegram.org/bot${TG_TOKEN}/sendMessage`, {
            method: 'POST', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              chat_id: TG_FINANCE_ID,
              text: `⚠️ Cleaning report email (GAS) FAILED — ${unitName} · ${cleaningDate} · ${cleanerName}\nReason: ${reason}\nThe Telegram report above still sent; the turnover-report email to cascadereservations@gmail.com likely did not.`,
            }),
            signal: AbortSignal.timeout(10_000),
          }).catch(() => {});
        }
      }).catch(async (err) => {
        console.warn('GAS forward non-fatal:', err);
        if (TG_TOKEN && TG_FINANCE_ID) {
          await fetch(`https://api.telegram.org/bot${TG_TOKEN}/sendMessage`, {
            method: 'POST', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              chat_id: TG_FINANCE_ID,
              text: `⚠️ Cleaning report email (GAS) - no answer for ${unitName} · ${cleaningDate} · ${cleanerName}\nReason: ${String(err)}\nApps Script kept running after we stopped waiting, so the e-mail and the Drive archive may well have finished. What is certain is that we never heard back, so this report has no Drive photo links saved. Check cascadereservations@gmail.com before re-sending.`,
            }),
            signal: AbortSignal.timeout(10_000),
          }).catch(() => {});
        }
      });
      // Keep the worker alive until Code.gs answers, so the ids above are actually written.
      const edge = (globalThis as unknown as { EdgeRuntime?: { waitUntil(p: Promise<unknown>): void } }).EdgeRuntime;
      if (edge?.waitUntil) edge.waitUntil(gasWork);
    }

    return json({ ok: true, status: 'success', sessionId, is_complete: isComplete, message: 'Report recorded.' });

  } catch (err) {
    const authResponse = staffAuthResponse(err, CORS);
    if (authResponse) return authResponse;
    console.error('submit-cleaning fatal:', err);
    return json({ ok: false, error: String(err) }, 500);
  }
}));
