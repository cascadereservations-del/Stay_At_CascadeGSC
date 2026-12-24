// rate-card v1 (session 55, SPEC-34, D-262): the booking site's one price source. Public GET, verify_jwt false.
//   GET /rate-card                              -> { card }            (get_rate_card_v1: prices only)
//   GET /rate-card?checkin=YYYY-MM-DD&checkout=  -> { card, quote }    (the same quote() submit-booking stores)
// s138 (D-428..D-430): every direct stay is paid in full to confirm, so quote.deposit = quote.total and last_minute is false
// (both kept so the live site still reads them); `security_deposit` is the separate refundable P800; `long_stay` is true from
// 28 nights, which the host arranges (never auto-quoted by Cassy or submit-booking).
// The site never computes a price itself, so there is no third copy of the math.
// pricing_part_two_20270204: `offers` names the promotions these dates could earn (no amount: a host confirms them after the booking).
// stay_times_fees_20270117: with dates, `stay_times` is the early check-in / late check-out window and the per-hour prices
// (stay_time_quote_v1), or null when it cannot be read; the site then offers the house times only.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { SECURITY_DEPOSIT_PHP, isLongStay, loadCard, offersFor, quote } from '../_shared/cascade-core/pricing.ts';
import { loadStayWindow } from '../_shared/cascade-core/stay-times.ts';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type',
  'Content-Type': 'application/json',
};
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const json = (data: unknown, status = 200, cache = 'public, max-age=60') =>
  new Response(JSON.stringify(data), { status, headers: { ...CORS, 'Cache-Control': cache } });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'GET') return json({ error: 'method_not_allowed' }, 405, 'no-store');

  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const full = await loadCard(db), { offers: _o, auto: _a, fees: _f, ...card } = full; // the quote and `offers` below carry what touches these dates
  const u = new URL(req.url);
  const checkin = u.searchParams.get('checkin'), checkout = u.searchParams.get('checkout');
  if (!checkin && !checkout) return json({ card, security_deposit: SECURITY_DEPOSIT_PHP });

  if (!checkin || !checkout || !DATE.test(checkin) || !DATE.test(checkout) || isNaN(Date.parse(checkin)) || isNaN(Date.parse(checkout)))
    return json({ error: 'invalid_dates' }, 400, 'no-store');
  const n = Math.round((Date.parse(checkout) - Date.parse(checkin)) / 86_400_000);
  if (n < 1 || n > 60) return json({ error: 'invalid_stay_length' }, 400, 'no-store');
  const stay_times = await loadStayWindow(db, checkin, checkout);
  return json({ card, security_deposit: SECURITY_DEPOSIT_PHP, long_stay: isLongStay(n), quote: quote(full, checkin, checkout), offers: offersFor(full, checkin, checkout), stay_times });
});
