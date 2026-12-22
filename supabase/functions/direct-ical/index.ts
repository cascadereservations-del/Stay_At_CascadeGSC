// direct-ical v1 (Dec 22, 2026): see feed.ts for the rules. Airbnb fetches this link every 3 hours (Calendar > Availability > Connect calendars).
// verify_jwt is off because Airbnb sends no JWT: the gate is the long random token in the link (?t=), compared in constant time with the
// secret CASCADE_ICAL_FEED_TOKEN. No token, or a wrong one, is a 404 that says nothing. GET only. Reads calendar_events with the service role
// and writes nothing. Secrets by name: SUPABASE_SERVICE_ROLE_KEY (built in), CASCADE_ICAL_FEED_TOKEN.
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { cronSecretMatches } from '../_shared/cron-auth.ts';
import { buildIcal, type StayRow } from './feed.ts';

const PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
const manilaToday = () => new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' });

Deno.serve(async (req) => {
  if (req.method !== 'GET' && req.method !== 'HEAD') return new Response('not found', { status: 404 });
  const token = new URL(req.url).searchParams.get('t');
  if (!cronSecretMatches(Deno.env.get('CASCADE_ICAL_FEED_TOKEN'), token)) return new Response('not found', { status: 404 });
  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '', { auth: { persistSession: false } });
  const today = manilaToday();
  const { data, error } = await db.from('calendar_events').select('uid,source,status,checkin_date,checkout_date')
    .eq('property_id', PROPERTY_ID).eq('source', 'direct').eq('status', 'confirmed').gte('checkout_date', today);
  if (error) { console.error('direct_ical_read_failed', error.code); return new Response('unavailable', { status: 503 }); } // Airbnb keeps its last copy
  const body = await buildIcal((data ?? []) as StayRow[], today, new Date());
  console.log('direct_ical_served', JSON.stringify({ stays: (body.match(/BEGIN:VEVENT/g) ?? []).length }));
  return new Response(req.method === 'HEAD' ? null : body, { headers: { 'Content-Type': 'text/calendar; charset=utf-8', 'Cache-Control': 'no-store' } });
});
