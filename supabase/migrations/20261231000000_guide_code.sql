-- Guide code release (Lloyd 2026-12-03, D-465 Amendment S1 to D-464; contract docs/quirks-20261203/contracts-links.md "Server (K1)" items 1, 3 and 5 as S1 changed them). Server side of "sign in to the guide with the Airbnb booking code".
--
--   verify_booking(date, text, uuid)   REPLACED (same signature, same keys for a real match, still callable by anon, authenticated and service_role). The live body (md5 d9574e11...) moves, unchanged except for the points
--                              below, into verify_booking_core_v1 (postgres only); verify_booking itself is now a thin wrapper that applies the try limits and then calls the core.
--      Name leak: for anon and authenticated callers last_name and full_name are always null (the live guide v9.1 reads only first_name, checkin_date, checkout_date, nights, checkout_time, match, found, expired: read
--      from guest-guide origin/main index.html lines 1515-1600, 2026-12-03). first_name stays: it is what greets the guest and what guide_session_v1 uses.
--      Placeholder hole: live, a placeholder name (Reserved, Airbnb, Not, empty, Guest: mapped to 'Guest') made verify_booking answer match:true for ANY letter. For anon and authenticated callers the answer is now
--      match:true with first_name, last_name and full_name null (so v9.1 still signs the guest in and says "Welcome home", and guide_session_v1 still refuses a token with reason no_name); the attempt counts as a failure for
--      the limits below. For service_role (messenger-concierge: it verifies a Messenger guest by date + initial, opens guest-tier house facts through check-out on match:true, and writes full_name into the host card) a
--      placeholder is match:false: a letter proves nothing, the guest goes to the existing unmatched path (host card) instead of getting house facts. A real match for service_role is unchanged, full_name and last_name included.
--      Live check 2026-12-03 (counts only): 76 confirmed stays, 8 of them current or future; 0 carry a placeholder name by verify_booking's own resolution (calendar name, else airbnb_reservations name, else raw summary), 0 have a
--      first name under 2 characters. So nobody is locked out today; a booking whose name has not synced yet would be.
--      Try limits (anon and authenticated only; service_role, postgres and any other role are never limited). Over any limit the call RAISES sqlstate PT429 (PostgREST answers HTTP 429, no data in the body) and
--      writes nothing; it never answers {found:false}, because the live guide v9.1 reads a date-only found:false on check-out day as "stay cancelled" and signs the guest out (audit K1-1; Amendment S2.1). v9.1's rpc() throws on a
--      non-2xx answer: reconcile ignores it, the sign-in form shows its connection message, the silent re-mint retries. The limits are checked BEFORE anything is written (a raise undoes the writes of its own call), and the
--      rows of earlier calls were committed with those calls, so failed-call counters persist across a raise.
--        per client address, per 15 minutes: at most 30 date-only calls (vbd); at most 10 calls with an initial THAT FAIL (vbf: no booking, expired, wrong letter or placeholder); at most 40 calls that MATCH (vbo, S2.2:
--        one house Wi-Fi address with one booking and several guests is not locked out by honest sign-ins, but one address that knows one valid date and letter cannot run unlimited matching calls either).
--        for everyone together, per 15 minutes: 300 date-only plus failed calls (vbd and vbf rows; matching calls are not counted, so a matching flood from one address cannot shut every guest out).
--        One row per limited call in guide_auth_attempts (client prefixes vbd, vbf, vbo; tried_date null so guide_session_v1's per-date cap does not see them).
--        The client address is guide_client_addr_v1(): cf-connecting-ip, else the RIGHTMOST x-forwarded-for entry, each only when it looks like an address; x-real-ip and the leftmost x-forwarded-for entry are never
--        used. An IPv6 client is keyed by its /64 (S2.4: one home line owns the whole /64 and could otherwise rotate past every per-address cap); an IPv4-mapped IPv6 value (::ffff:a.b.c.d) is keyed as the IPv4 address.
--        guide_session_v1 is not changed and still reads its own raw address for its own rows. No usable header (a direct call) = one shared bucket 'noaddr' (verify_booking has no client argument to rotate).
--        The key is a pseudonym, not an anonymous value: md5 of the address (prefix vbd:, vbf: or vbo: + 32 hex characters). An IPv4 address can be recovered from its md5 by trying all 4 billion values (seconds), so the
--        rows are personal data like the raw ip: rows guide_session_v1 already keeps in the same table (no new exposure). Rows of this release are deleted by the inline trim below (up to 200 rows older than 2 days per
--        allowed call) and by guide_sweep_v1; no cron runs guide_sweep_v1, so an old row goes on a later allowed call, not on a schedule.
--      Callers (ML-11): live pg_proc search for 'verify_booking' in any function body finds only guide_session_v1 (it calls the wrapper: its call is a failed or matched call like any other; its handlers catch only lock_not_available (read 2026-12-03, body md5 5233ddc1...), so
--      a PT429 from the wrapper passes straight through it: the client gets HTTP 429 and no failed row is written, and a lock timeout inside the wrapper becomes guide_session_v1's own busy answer); Edge Functions: messenger-concierge (service_role, priority.ts and index.ts verifyStay: date + initial, reads match, checkin_date, checkout_date, full_name, expired);
--      the guest guide v9.1 (anon). No other function, trigger, cron or Edge Function calls it. guide_session_v1 is NOT replaced: it already refuses a placeholder (reason no_name, counted as a failed attempt),
--      so the same hole is closed there and nothing is locked out that was not locked out before (md5 guard below: it must still be the body this was checked against).
--   guide_client_addr_v1(), verify_booking_core_v1(date, text, uuid, boolean), guide_code_not_yet_v1(text)   NEW, postgres only (no client role can run them). The client address, as above; the core; the shared not_yet answer.
--   guide_code_v1(p_code text, p_device text)   NEW, anon and authenticated (the grants guide_session_v1 has). Signs a guest in with the Airbnb confirmation code.
--      Code: trimmed, case-insensitive, exactly ^HM[A-Z0-9]{8}$ (ASCII letters and digits only; a space inside the code is not removed). Anything else = {ok:false, outcome:'not_found'}.
--      Match: airbnb_reservations.confirmation_code (unique), this property, joined to its stay by calendar_events.linked_reservation_id = airbnb_reservations.id and calendar_events.status = 'confirmed' (the key the sync sets;
--      live 2026-12-03: all 8 current or future confirmed stays are linked, 0 reservations are linked by two stays, 0 date mismatches between a stay and its linked reservation; one future confirmed reservation has no stay
--      yet, which answers not_yet). The stay's own dates come from calendar_events, as in guide_session_v1; the reservation's dates are used only to tell a finished stay from a not-yet-synced one.
--      Answers: {ok:true, state:'active', token, first_name, checkin_date, checkout_date, checkin_time, checkout_time, nights, secrets_from};
--               {ok:true, state:'ended'}   reservation cancelled, or the stay (end of its same-guest chain, or the reservation when no confirmed stay is linked) is past check-out + 1 day (the token's own end: Manila midnight at
--                                           the start of check-out + 2 days);
--               {ok:true, state:'not_yet'} well-formed HM code we do not have, or one whose stay is not confirmed yet (no confirmed linked stay and not finished, which also covers a moved stay not synced yet and a stay
--                                           cancelled on the calendar but not on the reservation: never a token), or whose reservation check-in is LATER than its linked calendar stay's (the reservation moved
--                                           later and the calendar has not caught up: never a token on the old date; equal dates are the normal case and open as usual, S2.6);
--               {ok:false, outcome:'not_found'}  malformed; {ok:false, outcome:'slow_down'}  a limit;  {ok:false, outcome:'busy'}  20 sessions for that stay in the last day (guide_session_v1's cap; not a bad attempt).
--      Never a last name, full name, phone, the code or an id. p_device is used only as the fallback client key when no address header is usable, exactly as guide_session_v1 uses p_client; it never changes an answer.
--      Token: the same as guide_session_v1: random 32 bytes, only its sha256 stored in guide_sessions, expires_at = Manila midnight at the start of check-out + 2 days (check-out = the end of the same-guest chain), the thread
--      is the guide thread of the FIRST stay of the chain (a code of an extension stay walks back with stay_same_guest_v1, so both ways in share one thread), 20 sessions per thread per day, and none more than 3 days before
--      check-in: for a stay further away the answer is state 'active' with token null (the Airbnb code is valid, secrets and messages open on secrets_from = check-in minus 3 days; guide_secrets_v1 has no date test of its own, the
--      token is the gate, so a token is never issued early). first_name comes from the calendar name, else the reservation's name, with a placeholder (Reserved, Airbnb, Not, Guest ...) tested first on the calendar name so a real reservation name is not hidden by it (K1-8); it is null when both are placeholders (the code is proof; the guest is asked). A success writes no attempt row.
--      Limits (S2.3): per client address 10 bad attempts per 15 minutes (not_found and not_yet) and at most 30 not_yet per day, checked FIRST; over either {outcome:'slow_down'} and nothing is written. The shared cap of
--      200 bad attempts for everyone together per 15 minutes is checked only on the not_found and not_yet paths (immediately before a bad row would be written), so a real code is answered while the shared cap is full.
--      Client key = md5 of guide_client_addr_v1() (IPv6 by its /64) else of p_device, as the source in guide_session_v1 (without an address a caller can rotate p_device: the 200 shared cap and the 8-character code space,
--      36^8 = 2.8e12, are the backstop there; the cost is that a flood can make every wrong or unknown code answer slow_down for 15 minutes, and never a real one). Rows: guide_auth_attempts with the client
--      prefixes gc (bad) and gcy (not_yet), tried_date null; trimmed to 200 rows older than 2 days per call, as guide_session_v1 does. The same pseudonym note as verify_booking applies to these keys.
-- Guards (55000, nothing changes): verify_booking must be the live body this was cut from (md5 of prosrc with CR stripped) or this release's own wrapper (a second run); guide_session_v1 must be the body this was checked
--   against (reason no_name present); the tables and functions this reads must exist. Grants restated (ML-21).
-- Rollback: supabase/rollbacks/20261231_guide_code.sql (restores the live verify_booking body and grants, drops the three new functions, deletes the throttle rows this release wrote).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Round 1 (audit K1, Amendment S2): over a limit raise PT429 (not found:false), matching calls capped per address and out of the shared cap, the shared cap of guide_code_v1 only on bad paths, IPv6 by /64, moved-later stays are not_yet,
--   placeholder calendar names fall back to the reservation name, pseudonym wording. Nothing was applied live before this round, so the migration is edited in place.
-- Release order: after quirks_20261230 or before it (independent); then the guide that reads guide_code_v1 (K3). The live guide v9.1 keeps working throughout.


-- 1. guard ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $$
declare v_vb text; v_gs text;
begin
  select md5(replace(p.prosrc, E'\r', '')) into v_vb
    from pg_proc p where p.oid = to_regprocedure('public.verify_booking(date,text,uuid)');
  if v_vb is null then raise exception 'guide_code: public.verify_booking(date,text,uuid) is missing' using errcode = '55000'; end if;
  if v_vb not in ('d9574e118e16ee11eaf00624abeb7503', 'a840f4df81cd45476157b367c9a6cc22') then
    raise exception 'guide_code: public.verify_booking is not the body this release was cut from (md5 %)', v_vb using errcode = '55000'; end if;
  select md5(replace(p.prosrc, E'\r', '')) into v_gs
    from pg_proc p where p.oid = to_regprocedure('public.guide_session_v1(date,text,text,uuid)');
  if v_gs is null then raise exception 'guide_code: public.guide_session_v1 is missing' using errcode = '55000'; end if;
  if v_gs <> '5233ddc1f1233084b8c87ea60794e02f' then
    raise exception 'guide_code: public.guide_session_v1 changed since this release was checked against it (md5 %)', v_gs using errcode = '55000'; end if;
  if to_regclass('public.airbnb_reservations') is null or to_regclass('public.calendar_events') is null or to_regclass('public.guide_threads') is null
     or to_regclass('public.guide_sessions') is null or to_regclass('public.guide_auth_attempts') is null
     or to_regprocedure('public.stay_same_guest_v1(uuid,uuid)') is null or to_regprocedure('extensions.gen_random_bytes(integer)') is null or to_regprocedure('extensions.digest(text,text)') is null then
    raise exception 'guide_code: a table or function this release reads is missing' using errcode = '55000'; end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'calendar_events' and column_name = 'linked_reservation_id') then
    raise exception 'guide_code: calendar_events.linked_reservation_id is missing' using errcode = '55000'; end if;
end $$;

-- 2. the client address, one block (the guide_session_v1 source plus the IPv6 /64 rule) ---------------------------------------------------------------------------------------------------------------------
create or replace function public.guide_client_addr_v1()
returns text
language plpgsql
stable
set search_path to ''
as $fn$
declare
  v_hdr json; v_xff text[]; v_cand text; v_ip text; v_c2 text;
begin
  -- request.headers is set by PostgREST; bad JSON, a non-object value or a missing setting must never raise: the address is then null.
  -- The candidate order and the shape test are guide_session_v1's. Added (S2.4): an IPv6 value is replaced by its /64 network, an IPv4-mapped one by the IPv4 address; a value that is not an address after all is skipped.
  begin
    v_hdr := nullif(current_setting('request.headers', true), '')::json;
    v_xff := string_to_array(coalesce(v_hdr->>'x-forwarded-for', ''), ',');
    foreach v_cand in array array[btrim(v_hdr->>'cf-connecting-ip'), btrim(v_xff[cardinality(v_xff)])] loop
      if v_cand ~ '^[0-9A-Fa-f:.]{2,45}$' then
        begin
          v_c2 := v_cand;
          if v_c2 ~* '^::ffff:[0-9]{1,3}(\.[0-9]{1,3}){3}$' then v_c2 := substr(v_c2, 8);
          elsif position(':' in v_c2) > 0 then v_c2 := network(set_masklen(v_c2::inet, 64))::text;
          end if;
          v_ip := v_c2; exit;
        exception when others then
          null;
        end;
      end if;
    end loop;
  exception when others then
    v_ip := null;
  end;
  return v_ip;
end;
$fn$;
revoke all on function public.guide_client_addr_v1() from public, anon, authenticated, service_role;

-- 3. verify_booking: the live body, as the core ----------------------------------------------------------------------------------------------------------------------------------------------
-- p_trusted = a service_role (server) caller: it keeps full_name and last_name, and a placeholder name is no match for it. Everyone else gets first_name only.
create or replace function public.verify_booking_core_v1(p_checkin_date date, p_initial text, p_property_id uuid, p_trusted boolean)
returns jsonb
language plpgsql
set search_path to ''
as $fn$
DECLARE
  v_cal     record;
  v_res     record;
  v_first   text;
  v_last    text;
  v_full    text;
  v_expired boolean;
  v_match   boolean;
  v_il      text;
  v_out_date date;
  v_out_nights integer;
  v_out_time time;
BEGIN
  -- Find the booking whose check-in date matches exactly. Confirmed only.
  SELECT id, guest_name, raw_summary, checkin_date, checkout_date, nights, checkin_time, checkout_time
  INTO v_cal
  FROM public.calendar_events
  WHERE property_id  = p_property_id
    AND status       = 'confirmed'
    AND checkin_date = p_checkin_date
  ORDER BY updated_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('found', false);
  END IF;

  -- Same-guest chain (D-290): follow the stays that start on the previous checkout date.
  WITH RECURSIVE chain AS (
    SELECT v_cal.id AS id, v_cal.checkout_date AS checkout_date, v_cal.nights AS nights,
           v_cal.checkout_time AS checkout_time, 0 AS depth
    UNION ALL
    SELECT n.id, n.checkout_date, coalesce(c.nights, 0) + n.nights, n.checkout_time, c.depth + 1
      FROM chain c
      JOIN LATERAL (
        SELECT ce.id, ce.checkout_date, coalesce(ce.nights, ce.checkout_date - ce.checkin_date) AS nights, ce.checkout_time
          FROM public.calendar_events ce
         WHERE ce.property_id   = p_property_id
           AND ce.status        = 'confirmed'
           AND ce.checkin_date  = c.checkout_date
           AND ce.checkout_date > c.checkout_date
           AND ce.id           <> c.id
           AND public.stay_same_guest_v1(c.id, ce.id)
         ORDER BY ce.updated_at DESC
         LIMIT 1
      ) n ON true
     WHERE c.depth < 10
  )
  SELECT checkout_date, nights, checkout_time
  INTO v_out_date, v_out_nights, v_out_time
  FROM chain
  ORDER BY depth DESC
  LIMIT 1;

  -- Expiry: checkout + 1 day grace (mirrors client computeExpiry).
  v_expired := (v_out_date + 1) < CURRENT_DATE;

  -- Expired bookings return dates only — never PII.
  IF v_expired THEN
    RETURN jsonb_build_object(
      'found', true, 'expired', true,
      'checkin_date', v_cal.checkin_date,
      'checkout_date', v_out_date,
      'nights', v_out_nights
    );
  END IF;

  -- Resolve name (mirror get_welcome_info: calendar first, else reservation cross-ref).
  IF v_cal.guest_name IS NOT NULL AND trim(v_cal.guest_name) <> '' THEN
    v_full := trim(v_cal.guest_name);
  ELSE
    SELECT guest_name INTO v_res
    FROM public.airbnb_reservations
    WHERE property_id = p_property_id
      AND status NOT IN ('cancelled')
      AND checkin_date BETWEEN v_cal.checkin_date - 2 AND v_cal.checkin_date + 2
    ORDER BY ABS(checkin_date - v_cal.checkin_date) ASC, created_at DESC
    LIMIT 1;
    v_full := CASE
      WHEN v_res.guest_name IS NOT NULL AND trim(v_res.guest_name) <> '' THEN trim(v_res.guest_name)
      ELSE coalesce(nullif(trim(v_cal.raw_summary), ''), 'Guest')
    END;
  END IF;

  v_first := trim(split_part(v_full, ' ', 1));
  v_last  := trim(split_part(v_full, ' ', 2));
  IF lower(v_first) IN ('reserved','airbnb','not','') THEN
    v_first := 'Guest'; v_last := NULL;
  END IF;

  -- Date-only step (no initial yet): dates only, no PII.
  IF p_initial IS NULL OR length(trim(p_initial)) = 0 THEN
    RETURN jsonb_build_object(
      'found', true, 'expired', false,
      'checkin_date', v_cal.checkin_date,
      'checkout_date', v_out_date,
      'nights', v_out_nights,
      'checkin_time', v_cal.checkin_time,
      'checkout_time', v_out_time
    );
  END IF;

  -- Placeholder name (D-465): a letter proves nothing. A server caller gets match:false; the guide gets match:true WITHOUT a name, which signs the guest in
  -- (the guide asks for the name) but gives no token (guide_session_v1 answers no_name) and no name.
  IF lower(v_first) = 'guest' THEN
    IF p_trusted THEN
      RETURN jsonb_build_object(
        'found', true, 'expired', false, 'match', false,
        'checkin_date', v_cal.checkin_date,
        'checkout_date', v_out_date,
        'nights', v_out_nights
      );
    END IF;
    RETURN jsonb_build_object(
      'found', true, 'expired', false, 'match', true,
      'first_name', NULL,
      'last_name',  NULL,
      'full_name',  NULL,
      'checkin_date', v_cal.checkin_date,
      'checkout_date', v_out_date,
      'nights', v_out_nights,
      'checkin_time', v_cal.checkin_time,
      'checkout_time', v_out_time
    );
  END IF;

  -- Initial match (case-insensitive, first OR last initial).
  v_il := lower(left(trim(p_initial), 1));
  v_match := (v_il = lower(left(v_first, 1)))
          OR (v_last IS NOT NULL AND v_last <> '' AND v_il = lower(left(v_last, 1)));

  IF NOT v_match THEN
    RETURN jsonb_build_object(
      'found', true, 'expired', false, 'match', false,
      'checkin_date', v_cal.checkin_date,
      'checkout_date', v_out_date,
      'nights', v_out_nights
    );
  END IF;

  RETURN jsonb_build_object(
    'found', true, 'expired', false, 'match', true,
    'first_name', v_first,
    'last_name',  CASE WHEN p_trusted THEN nullif(v_last, '') END,
    'full_name',  CASE WHEN p_trusted THEN v_full END,
    'checkin_date', v_cal.checkin_date,
    'checkout_date', v_out_date,
    'nights', v_out_nights,
    'checkin_time', v_cal.checkin_time,
    'checkout_time', v_out_time
  );
END;
$fn$;
revoke all on function public.verify_booking_core_v1(date, text, uuid, boolean) from public, anon, authenticated, service_role;

-- 4. verify_booking: the wrapper with the try limits -----------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.verify_booking(p_checkin_date date, p_initial text default null, p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')
returns jsonb
language plpgsql
security definer
set search_path to ''
set lock_timeout to '2s'
as $fn$
declare
  -- PostgREST sets the request role (anon, authenticated, service_role) with SET ROLE; it is unchanged inside this definer function. A direct database
  -- session has role 'none' and falls back to session_user (postgres, ...): not limited. Only anon and authenticated are limited.
  v_role text := coalesce(nullif(current_setting('role', true), 'none'), session_user);
  v_addr text; v_init boolean; v_n int; v_kind text; v_out jsonb;
begin
  if v_role not in ('anon', 'authenticated') then
    return public.verify_booking_core_v1(p_checkin_date, p_initial, p_property_id, true);
  end if;
  v_addr := md5(coalesce(public.guide_client_addr_v1(), 'noaddr'));
  v_init := p_initial is not null and length(trim(p_initial)) > 0;
  -- one caller at a time per address: the counts below are read-then-insert. The wait is capped by this function's lock_timeout; there is NO handler for it here: a lock timeout surfaces as sqlstate 55P03
  -- (a non-2xx answer: the live guide treats it as "try later"; inside guide_session_v1 its own handler turns it into busy). It must never answer found:false.
  perform pg_advisory_xact_lock(hashtext('verify_booking:' || v_addr));
  -- every limit is read BEFORE anything is written (a raise undoes the writes of this call; the rows of earlier calls were committed with them). Over a limit: PT429, never found:false (audit K1-1).
  if v_init then
    select count(*) into v_n from public.guide_auth_attempts where client = 'vbf:' || v_addr and at > now() - interval '15 minutes';
    if v_n >= 10 then raise exception 'too many tries' using errcode = 'PT429'; end if;
    select count(*) into v_n from public.guide_auth_attempts where client = 'vbo:' || v_addr and at > now() - interval '15 minutes';
    if v_n >= 40 then raise exception 'too many tries' using errcode = 'PT429'; end if;
  else
    select count(*) into v_n from public.guide_auth_attempts where client = 'vbd:' || v_addr and at > now() - interval '15 minutes';
    if v_n >= 30 then raise exception 'too many tries' using errcode = 'PT429'; end if;
  end if;
  -- everyone together: date-only and failed calls only (matching calls are capped per address above, so one address cannot fill this bucket with matches)
  select count(*) into v_n from public.guide_auth_attempts where at > now() - interval '15 minutes' and left(client, 4) in ('vbd:', 'vbf:');
  if v_n >= 300 then raise exception 'too many tries' using errcode = 'PT429'; end if;
  -- inline retention, as guide_session_v1: up to 200 attempts older than 2 days, oldest first, skip locked
  delete from public.guide_auth_attempts
   where id in (select id from public.guide_auth_attempts where at < now() - interval '2 days' order by at limit 200 for update skip locked);
  v_out := public.verify_booking_core_v1(p_checkin_date, p_initial, p_property_id, false);
  v_kind := case when not v_init then 'vbd'
                 when (v_out ->> 'match') = 'true' and (v_out ->> 'first_name') is not null then 'vbo'
                 else 'vbf' end;
  insert into public.guide_auth_attempts(client, tried_date, ok) values (v_kind || ':' || v_addr, null, v_kind <> 'vbf');
  return v_out;
end;
$fn$;
revoke all on function public.verify_booking(date, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.verify_booking(date, text, uuid) to anon, authenticated, service_role;

-- 5. guide_code_v1 ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------
-- not_yet answer shared by the places that give it: caps it at 30 a day per client key and, because it is a bad path, at 200 bad attempts for everyone per 15 minutes (S2.3); then counts it
create or replace function public.guide_code_not_yet_v1(p_key text)
returns jsonb
language plpgsql
set search_path to ''
as $fn$
declare v_n int;
begin
  select count(*) into v_n from public.guide_auth_attempts where client = 'gcy:' || p_key and at > now() - interval '1 day';
  if v_n >= 30 then return jsonb_build_object('ok', false, 'outcome', 'slow_down'); end if;
  select count(*) into v_n from public.guide_auth_attempts where at > now() - interval '15 minutes' and (left(client, 3) = 'gc:' or left(client, 4) = 'gcy:');
  if v_n >= 200 then return jsonb_build_object('ok', false, 'outcome', 'slow_down'); end if;
  insert into public.guide_auth_attempts(client, tried_date, ok) values ('gcy:' || p_key, null, false);
  return jsonb_build_object('ok', true, 'state', 'not_yet');
end;
$fn$;
revoke all on function public.guide_code_not_yet_v1(text) from public, anon, authenticated, service_role;

create or replace function public.guide_code_v1(p_code text, p_device text)
returns jsonb
language plpgsql
security definer
set search_path to ''
set lock_timeout to '2s'
as $fn$
declare
  v_prop  constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_key text; v_code text; v_n int;
  r public.airbnb_reservations%rowtype;
  v_ce record; v_head record; v_end date; v_nights int; v_end_time time;
  v_first text; v_ph constant text[] := array['reserved', 'airbnb', 'not', 'guest', 'user', 'traveler', 'traveller', 'visitor'];
   v_exp timestamptz; v_thread public.guide_threads%rowtype; v_token text; v_channel text;
begin
  -- client key: md5 of the address as guide_session_v1 reads it, else of the caller's device id (rotatable there; the global cap below is the backstop), else 'anon'
  v_key := md5(coalesce('ip:' || public.guide_client_addr_v1(), 'dev:' || nullif(btrim(p_device), ''), 'anon'));
  perform pg_advisory_xact_lock(hashtext('guide_code:' || v_key));
  -- per-address limit first, before any lookup: 10 bad attempts per address per 15 minutes. The shared cap of 200 is applied only where a bad attempt would be written (malformed code here, not_yet in guide_code_not_yet_v1),
  -- so a real code is answered while the shared cap is full (K1-3).
  select count(*) into v_n from public.guide_auth_attempts where client in ('gc:' || v_key, 'gcy:' || v_key) and at > now() - interval '15 minutes';
  if v_n >= 10 then return jsonb_build_object('ok', false, 'outcome', 'slow_down'); end if;
  -- inline retention, as guide_session_v1
  delete from public.guide_auth_attempts
   where id in (select id from public.guide_auth_attempts where at < now() - interval '2 days' order by at limit 200 for update skip locked);

  -- the code: trimmed, ASCII letters and digits, case-insensitive, HM + 8
  v_code := regexp_replace(coalesce(p_code, ''), '^\s+|\s+$', '', 'g');
  if char_length(coalesce(p_code, '')) > 64 or v_code !~ '^[Hh][Mm][A-Za-z0-9]{8}$' then
    select count(*) into v_n from public.guide_auth_attempts where at > now() - interval '15 minutes' and (left(client, 3) = 'gc:' or left(client, 4) = 'gcy:');
    if v_n >= 200 then return jsonb_build_object('ok', false, 'outcome', 'slow_down'); end if;
    insert into public.guide_auth_attempts(client, tried_date, ok) values ('gc:' || v_key, null, false);
    return jsonb_build_object('ok', false, 'outcome', 'not_found');
  end if;
  v_code := upper(v_code);

  select * into r from public.airbnb_reservations where property_id = v_prop and confirmation_code = v_code;
  if not found then
    return public.guide_code_not_yet_v1(v_key);
  end if;
  if r.status = 'cancelled' or r.cancelled_at is not null then
    return jsonb_build_object('ok', true, 'state', 'ended');
  end if;

  -- the confirmed stay linked to this reservation
  select ce.id, ce.guest_name, ce.raw_summary, ce.checkin_date, ce.checkout_date, ce.nights, ce.checkin_time, ce.checkout_time into v_ce
    from public.calendar_events ce
   where ce.property_id = v_prop and ce.linked_reservation_id = r.id and ce.status = 'confirmed'
   order by ce.updated_at desc limit 1;
  if not found then
    -- no confirmed stay yet: a finished reservation is ended, anything else (not synced, moved, cancelled on the calendar only) is not_yet and never gets a token
    if r.checkout_date is not null and r.checkout_date + 1 < v_today then return jsonb_build_object('ok', true, 'state', 'ended'); end if;
    return public.guide_code_not_yet_v1(v_key);
  end if;
  -- the reservation moved LATER and the calendar still shows the old date: the stay is not synced yet, never a token on the old date (K1-6, S2.6); equal dates are the normal case
  if r.checkin_date is not null and v_ce.checkin_date is not null and r.checkin_date > v_ce.checkin_date then
    return public.guide_code_not_yet_v1(v_key);
  end if;

  -- the first stay of the same-guest chain (an extension's code lands on the same thread as the first stay), then the chain forward as verify_booking walks it
  with recursive back as (
    select v_ce.id as id, v_ce.checkin_date as checkin_date, 0 as depth
    union all
    select p.id, p.checkin_date, b.depth + 1
      from back b
      join lateral (
        select ce.id, ce.checkin_date
          from public.calendar_events ce
         where ce.property_id = v_prop and ce.status = 'confirmed'
           and ce.checkout_date = b.checkin_date and ce.checkin_date < b.checkin_date and ce.id <> b.id
           and public.stay_same_guest_v1(ce.id, b.id)
         order by ce.updated_at desc limit 1
      ) p on true
     where b.depth < 10)
  select ce.id, ce.checkin_date, ce.checkin_time, ce.raw_summary, ce.nights into v_head
    from back join public.calendar_events ce on ce.id = back.id
   order by back.depth desc limit 1;

  with recursive chain as (
    select h.id as id, h.checkout_date as checkout_date, coalesce(h.nights, h.checkout_date - h.checkin_date) as nights, h.checkout_time as checkout_time, 0 as depth
      from public.calendar_events h where h.id = v_head.id
    union all
    select n.id, n.checkout_date, coalesce(c.nights, 0) + n.nights, n.checkout_time, c.depth + 1
      from chain c
      join lateral (
        select ce.id, ce.checkout_date, coalesce(ce.nights, ce.checkout_date - ce.checkin_date) as nights, ce.checkout_time
          from public.calendar_events ce
         where ce.property_id = v_prop and ce.status = 'confirmed'
           and ce.checkin_date = c.checkout_date and ce.checkout_date > c.checkout_date and ce.id <> c.id
           and public.stay_same_guest_v1(c.id, ce.id)
         order by ce.updated_at desc limit 1
      ) n on true
     where c.depth < 10)
  select checkout_date, nights, checkout_time into v_end, v_nights, v_end_time from chain order by depth desc limit 1;

  -- ended: after check-out + 1 day = the token's own end (Manila midnight at the start of check-out + 2 days)
  v_exp := ((v_end + 2)::timestamp at time zone 'Asia/Manila');
  if v_exp <= now() then return jsonb_build_object('ok', true, 'state', 'ended'); end if;

  -- first name of the stay the code belongs to: the calendar name unless it is empty or a placeholder, then the reservation's own name; a placeholder is no name (K1-8: a placeholder calendar name must not hide a real reservation name)
  v_first := nullif(btrim(split_part(coalesce(btrim(v_ce.guest_name), ''), ' ', 1)), '');
  if v_first is null or lower(v_first) = any (v_ph) then
    v_first := nullif(btrim(split_part(coalesce(btrim(r.guest_name), ''), ' ', 1)), '');
    if v_first is null or lower(v_first) = any (v_ph) then v_first := null; end if;
  end if;
  v_first := left(v_first, 60);

  -- a token never opens more than 3 days before check-in (secrets and messages open then)
  if v_head.checkin_date > v_today + 3 then
    return jsonb_build_object('ok', true, 'state', 'active', 'token', null, 'first_name', v_first, 'checkin_date', v_head.checkin_date, 'checkout_date', v_end,
      'checkin_time', v_head.checkin_time, 'checkout_time', v_end_time, 'nights', v_nights, 'secrets_from', v_head.checkin_date - 3);
  end if;

  -- per thread: at most 20 sessions a day, as guide_session_v1
  select count(*) into v_n from public.guide_sessions s join public.guide_threads t on t.id = s.thread_id
   where t.calendar_event_id = v_head.id and s.created_at > now() - interval '1 day';
  if v_n >= 20 then return jsonb_build_object('ok', false, 'outcome', 'busy'); end if;

  v_channel := case when coalesce(v_head.raw_summary, '') ilike 'direct%' then 'direct' else 'airbnb' end;
  insert into public.guide_threads(property_id, calendar_event_id, checkin_date, checkout_date, guest_label, channel)
  values (v_prop, v_head.id, v_head.checkin_date, v_end, coalesce(v_first, 'Guest'), v_channel)
  on conflict (calendar_event_id) do update
     set checkout_date = excluded.checkout_date,
         guest_label = case when v_first is not null then excluded.guest_label else public.guide_threads.guest_label end,
         channel = excluded.channel
  returning * into v_thread;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.guide_sessions(token_hash, thread_id, expires_at)
  values (encode(extensions.digest(v_token, 'sha256'), 'hex'), v_thread.id, v_exp);

  return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token, 'first_name', v_first, 'checkin_date', v_head.checkin_date, 'checkout_date', v_end,
    'checkin_time', v_head.checkin_time, 'checkout_time', v_end_time, 'nights', v_nights, 'secrets_from', v_head.checkin_date - 3);
exception when lock_not_available then
  return jsonb_build_object('ok', false, 'outcome', 'slow_down');
end;
$fn$;
revoke all on function public.guide_code_v1(text, text) from public, anon, authenticated, service_role;
grant execute on function public.guide_code_v1(text, text) to anon, authenticated;

-- 6. read-back: the release must have landed as written (a failure rolls everything back) ----------------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  if to_regprocedure('public.guide_code_v1(text,text)') is null or to_regprocedure('public.guide_client_addr_v1()') is null
     or to_regprocedure('public.verify_booking_core_v1(date,text,uuid,boolean)') is null or to_regprocedure('public.guide_code_not_yet_v1(text)') is null then
    raise exception 'guide_code: a function is missing' using errcode = '55000'; end if;
  foreach f in array array['public.guide_code_v1(text,text)'] loop
    if not has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_code: grants are wrong on %', f using errcode = '55000'; end if;
  end loop;
  if not has_function_privilege('anon', 'public.verify_booking(date,text,uuid)', 'execute') or not has_function_privilege('authenticated', 'public.verify_booking(date,text,uuid)', 'execute')
     or not has_function_privilege('service_role', 'public.verify_booking(date,text,uuid)', 'execute') then
    raise exception 'guide_code: verify_booking lost a grant (the live guide and messenger-concierge need it)' using errcode = '55000'; end if;
  foreach f in array array['public.guide_client_addr_v1()', 'public.verify_booking_core_v1(date,text,uuid,boolean)', 'public.guide_code_not_yet_v1(text)'] loop
    if has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_code: a client role can run the internal function %', f using errcode = '55000'; end if;
  end loop;
  if not (select p.prosecdef from pg_proc p where p.oid = to_regprocedure('public.verify_booking(date,text,uuid)')) then
    raise exception 'guide_code: verify_booking is no longer security definer' using errcode = '55000'; end if;
end $$;
