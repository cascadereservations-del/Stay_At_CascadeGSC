-- door_code_safeguards_20270206: the door code safeguards, before automatic codes (lock_writes) are ever switched on.
-- Owner, 25 Dec 2026 01:07 Manila: "if there are glitch, cancellations, changes - require confirmation from the admin before deleting. verify with admin if
-- guest are still inside or checked in. check human sensor if somebody is stil inside. these are systems to mitigate the said risk. run a pre mortem to catch
-- and fix similar issues". 01:09: "home assistant is not yet connected to the system but we can prep now the system".
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_code_safeguards.sql (refuses while lock_writes is true). pgTAP: supabase/tests/database/door_code_safeguards.sql.
--
-- WHAT IT CHANGES (door_codes_tick_v1 and staff_door_code_v1 replaced; new columns, one new table, new functions; nothing is written to the lock here)
--   1. NO DELETE WITHOUT AN ADMIN. A code whose booking is no longer confirmed (an Airbnb feed glitch, Airbnb's cancellation e-mail, a direct booking
--      cancelled or voided, any day) is KEPT: door_codes.missing_since, event booking_missing, one alert booking_missing, repeated once a day until an
--      owner or admin answers Keep code (staff_door_code_keep_v1) or Remove code (staff_door_code_remove_v1). The e-mail and the hours missing are shown as
--      information only. Nothing removes it by itself but its routine end (its window's end: check-out), as today. A booking that comes back clears it.
--      Airbnb re-issuing the booking under a new uid (the new calendar row linked to the same reservation) moves the code to the new uid (moved_uid).
--   2. A CHANGE THAT WOULD END A CODE EARLY OR START IT LATER, once the code has started (a guest may be in), is HELD: the code keeps its window,
--      door_codes.hold_from / hold_to keep what the booking now says, event window_held, alert window_hold repeated daily until an owner or admin answers
--      Apply or Keep (staff_door_code_hold_answer_v1). Before the code starts the window follows the booking as before (nobody is in).
--      A cleaner's test start (start_why 'test') still goes back as before.
--   3. NEVER LOCK A GUEST OUT ON A CODE CHANGE: with lock_writes on the job adds the new code before it deletes the old one (the delete of a code replaced
--      by Change the code waits until the new code is on the lock). A code adopted from the lock (set by hand) keeps its earlier start
--      (door_codes.hand_start) when its hold goes.
--   4. LATE CHECK-OUT: owner/admin "+1 h" / "+2 h" (staff_door_code_late_v1) saves a later check-out through booking_times_set_v1 (the existing path; its
--      reason line and stay_time_changes row). The code follows on the next pass. A code the lock has with its end stays in the app 12 hours after that
--      end (the lock itself stops it at check-out, as today), so a later check-out saved in those hours brings it back. While the later end is not on the
--      lock: alert late_not_on_lock, every hour (lock_writes on: the job changes it within 5 minutes; lock_writes off: change it in the TTLock app; the job
--      reads the lock's passcode list, read-only, and sees it).
--   5. EVIDENCE for the admin's answer (owner/admin reads only): checked in or not (the "Guest in" mark, else the stay's dates), the code's last use on the
--      lock (the job writes 'entry' events from the lock records it already reads hourly; no digits; door_codes.last_used_at), and the human sensor:
--      home_presence (one row per property) written only by home_presence_report_v1 (service role; Home Assistant later). No reading = "not_connected";
--      older than 15 minutes = "unknown". A sensor reading never keeps or removes a code by itself.
--   6. ALERTS THAT CANNOT BE MISSED: each code is worked in its own sub-transaction (an error on one row skips that row, raises tick_error once a day,
--      the pass goes on); no-code reminders 48 h and 24 h before check-in and from 8 AM on the check-in day (no_code_48h, no_code_24h, no_code_today; any
--      stay, also while lock_writes is off; never once the guest is in); job_heartbeats door-codes-5m ops_risk follows lock_writes (a missed run while the
--      job writes the lock is an OPS alert). notify-staff-inbox gives the critical reasons their own push tag (functions draft).
--   THE OWNER'S TWO PICKS (25 Dec 2026 06:15 Manila, his words: "Build with both picks"):
--   7. CHECK-OUT WITH A RECENT USE (owner, 25 Dec 08:17 Manila, replacing the first draft's 12-hour hold and hourly question, his words: "If this happens
--      extens the usage for 6 hours, and automatically cancels if any of the following - 1. Cancelled by admin 2. Guest check out 3. Room declared ready by
--      staff 4. Next guest checks in"): a code used in the hour before its check-out (its 'entry' events / last_used_at; the job reads the lock records every
--      pass from 30 minutes before a code's end) is NOT ended on the clock. From 10 minutes before the check-out it is held: its end moves to the earliest of
--      6 hours after the check-out, the next stay's check-in and the next code's start (whole hours; no hold when that leaves nothing), event checkout_held,
--      ONE alert checkout_recent_use (no repeat; Remove code is the only answer). The hold ends by itself at the FIRST of (door_code_checkout_over_v1):
--        (1) an owner or admin taps Remove code (staff_door_code_remove_v1, one confirm in the app; it ends now);
--        (2) the guest is marked checked out: the unit card's "Check-out" mark (staff_stay_marks kind checked_out, item 'stay', s140 staff_stay_checked_v1);
--        (3) the unit is declared ready: "Mark room ready" (staff_stay_marks kind room_ready, s137 staff_room_ready_v1) or a sent turnover cleaning report
--            (cleaning_sessions.cleaned_at, not mid_stay / emergency), the same two door_code_ready_v1 counts as unit ready; from the hour before check-out;
--        (4) the next guest is in: the next stay's "Guest in" mark (staff_stay_marks kind checked_in) or the next stay's code has started (valid_from).
--      (2) to (4) end it on the next pass (removed, reason ended, event removed with ended_by); with lock_writes on the job deletes it from the lock.
--      When one of them already holds at the check-out, there is no hold (it ends on the clock, no alert). Not used in the last hour: it ends on the clock
--      as today. A code set by hand on the lock (window_hand_key) keeps the lock's own end and is never held. With lock_writes off the held end is a later end
--      the lock does not have (the lock still ends it at check-out); the one checkout_recent_use alert covers it (no late_not_on_lock on top). A code of a
--      missing booking is held the same way at its end (its own marks; no code is removed for the missing booking itself without an admin).
--      A TIGHT TURNOVER (the next check-in or code starts within the hour, so a hold would leave nothing): no hold, the code ends on the clock, and one
--      checkout_recent_use alert (ref ...:tight) says the code was used just before a tight turnover (information; the push words say so).
--      REVIEW FIXES (25 Dec): (2) and (3) count only when they come after the code's last use, (3) only for this turnover (a ready mark keyed from the
--      check-out day to the held end's day; a report whose check-out day, if any, is this one or later); (4) counts only a next code started at or after the
--      check-out and never a cleaner's test start (nor does the cap); the hold is decided on the code's own end also under a held earlier check-out; a code
--      on the lock waits at its end for one read of the lock records at or after that end (10 minutes at most) so a use in its last minutes is seen; a held
--      check-out ends at its held end (no 12 hours on top).
--   8. AIRBNB STAYS GET THEIR CODE BY THEMSELVES, as direct stays (door_code_window_v1: unit ready or the check-in time, the check-in-day limit, never before
--      the earlier guest's check-out; the end is the stay's check-out; door_code_proposed_v1: the last 4 of the phone when there is one, else 4 random
--      digits). Never for a stay that has a code (an adopted hand-set one included), never for a stay whose check-in time has passed or that is marked
--      Guest in, never while a kept code of a missing booking covers the same days (an unlinked re-issue: the owner/admin answers that one first). With lock_writes off this only makes app rows marked pending: nothing reaches the lock (the lock-writes preview lists them first).
--      The no-code reminders now count only a code that is on the lock (a code waiting for the lock is no code for the guest), and stop for a stay whose
--      days a kept code covers (Keep code answered for a missing booking whose code is on the lock: the re-issued stay's guest has a working code).
-- Columns (door_codes, all new and nullable): missing_since (as in door_code_missing_guard), missing_answer_at, missing_answer_by, hold_from, hold_to,
--   hold_since, hold_answer_at, hold_answer_by, hand_start, last_used_at, lock_end_was, ext_since, co_hold_since, co_end_was, co_hold_to.
-- door_code_nudges.reason + booking_missing, window_hold, late_not_on_lock, no_code_48h, no_code_24h, no_code_today, tick_error, checkout_recent_use.
-- door_code_events.kind + booking_missing, booking_back, missing_kept, window_held, window_kept, window_applied, late_checkout, moved_uid, checkout_held
--   (removed carries held 'checkout' and, when the hold ended by itself, ended_by checked_out | room_ready | next_guest).
-- Server (service role): door_codes_tick_v1 (replaced), door_codes_report_v3 (entries; then v2), home_presence_report_v1.
-- Staff (authenticated, owner/admin): staff_door_code_v1 (replaced), staff_door_code_remove_v1, staff_door_code_keep_v1, staff_door_code_hold_answer_v1,
--   staff_door_code_late_v1, staff_door_codes_missing_v1. Cleaner/supplies reads are unchanged.

do $g$
declare r text;
begin
  foreach r in array array['public.door_codes_tick_v1(timestamptz)', 'public.door_code_caller_v1(text,boolean)', 'public.door_code_read_v1(uuid,text,boolean)',
                           'public.door_code_stay_v1(uuid,text)', 'public.door_code_stay_key_v1(uuid,text)', 'public.door_code_peek_at_v1(text,timestamp)',
                           'public.door_code_event_v1(uuid,text,uuid,jsonb)', 'public.door_codes_settings_v1()', 'public.r5_caller_role_v1()',
                           'public.door_codes_report_v2(jsonb)', 'public.door_lock_property_v1(uuid)', 'public.door_code_role_v1(uuid)',
                           'public.booking_times_set_v1(uuid,text,time,time,text,text)', 'public._stay_house_time_v1(text)'] loop
    if to_regprocedure(r) is null then raise exception 'door code safeguards: % is missing', r using errcode = '55000'; end if;
  end loop;
  if to_regclass('public.door_codes') is null or to_regclass('public.door_code_nudges') is null or to_regclass('public.door_code_events') is null
     or to_regclass('public.airbnb_email_events') is null or to_regclass('public.airbnb_reservations') is null or to_regclass('public.staff_stay_marks') is null
     or to_regclass('public.cleaning_sessions') is null or to_regclass('public.calendar_events') is null then
    raise exception 'door code safeguards: a table it reads is missing' using errcode = '55000';
  end if;
  -- the switch must still be off: the safeguards go in before automatic codes, never under them
  if (select s.lock_writes from public.door_codes_settings_v1() s) then
    raise exception 'door code safeguards: lock_writes is on; apply this with lock_writes off' using errcode = '55000';
  end if;
  -- an older draft of this release (hourly Keep on a held check-out: columns co_answer_at / co_answer_by, history checkout_kept) never reached production.
  -- On a test copy that has it, run the rollback first (it drops those columns and that history); this expand-only file neither drops nor deletes.
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name in ('co_answer_at', 'co_answer_by'))
     or exists (select 1 from public.door_code_events e where e.kind = 'checkout_kept') then
    raise exception 'door code safeguards: an older draft of this release is on this database; run supabase/rollbacks/20270206_door_code_safeguards.sql first'
      using errcode = '55000';
  end if;
end $g$;

-- 1. Tables ---------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.door_codes
  add column if not exists missing_since     timestamptz,
  add column if not exists missing_answer_at timestamptz,
  add column if not exists missing_answer_by uuid,
  add column if not exists hold_from         timestamptz,
  add column if not exists hold_to           timestamptz,
  add column if not exists hold_since        timestamptz,
  add column if not exists hold_answer_at    timestamptz,
  add column if not exists hold_answer_by    uuid,
  add column if not exists hand_start        timestamptz,
  add column if not exists last_used_at      timestamptz,
  add column if not exists lock_end_was      timestamptz,
  add column if not exists ext_since         timestamptz,
  add column if not exists co_hold_since     timestamptz,
  add column if not exists co_end_was        timestamptz,
  add column if not exists co_hold_to        timestamptz;
comment on column public.door_codes.missing_since is 'door_code_safeguards_20270206: the stay''s booking stopped being confirmed while this code was active. Kept until an owner/admin answers, or its window ends. Null = on the calendar.';
comment on column public.door_codes.missing_answer_at is 'door_code_safeguards_20270206: an owner/admin answered Keep code for the missing booking (the daily alert stops). Cleared when the booking comes back.';
comment on column public.door_codes.hold_from is 'door_code_safeguards_20270206: the later start the booking now asks for, held because the code had started (null = none).';
comment on column public.door_codes.hold_to is 'door_code_safeguards_20270206: the earlier end the booking now asks for, held because the code had started (null = none).';
comment on column public.door_codes.hold_since is 'door_code_safeguards_20270206: when the current hold began (daily alert until answered). Null = no hold.';
comment on column public.door_codes.hand_start is 'door_code_safeguards_20270206: the start of a window set by hand on the lock and adopted; kept as the start when the hold on that window goes.';
comment on column public.door_codes.last_used_at is 'door_code_safeguards_20270206: the latest successful entry with this code in the lock records (written by the door-codes job). No digits.';
comment on column public.door_codes.co_hold_since is 'door_code_safeguards_20270206 (owner pick 1): the code was used in the hour before its check-out, so it was held at check-out (one alert; it ends at co_hold_to, Remove code, checked out, room ready or the next guest in, whichever comes first). Null = not held.';
comment on column public.door_codes.co_end_was is 'door_code_safeguards_20270206: the check-out end the code had when it was held.';
comment on column public.door_codes.co_hold_to is 'door_code_safeguards_20270206: the held end (6 hours after the check-out at most, never past the next stay''s check-in or code start).';
comment on column public.door_codes.lock_end_was is 'door_code_safeguards_20270206: the end the lock still has after a later check-out was saved; null once the lock has the new end.';

alter table public.door_code_nudges drop constraint if exists door_code_nudges_reason_check;
alter table public.door_code_nudges add constraint door_code_nudges_reason_check check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed',
  'test_failed', 'code_clash', 'battery_low', 'lock_unreachable', 'lock_back', 'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h',
  'no_code_today', 'tick_error', 'checkout_recent_use'));
alter table public.door_code_events drop constraint if exists door_code_events_kind_check;
alter table public.door_code_events add constraint door_code_events_kind_check check (kind in ('set', 'changed', 'dates_moved', 'on_lock', 'lock_failed', 'test_started',
  'tested', 'test_failed', 'sent', 'unsent', 'removed', 'entry', 'start_moved', 'allowed_early', 'booking_missing', 'booking_back', 'missing_kept', 'window_held',
  'window_kept', 'window_applied', 'late_checkout', 'moved_uid', 'checkout_held'));
create index if not exists door_code_events_entry_at on public.door_code_events (door_code_id, at) where kind = 'entry';

-- The human sensor (Home Assistant later): one row per property, the latest reading. Written only by home_presence_report_v1 (service role). RLS on, no policy.
create table if not exists public.home_presence (
  property_id uuid primary key references public.properties(id),
  present     boolean not null,
  seen_at     timestamptz not null,
  source      text not null check (source ~ '^[a-z0-9_.:-]{1,60}$'),
  updated_at  timestamptz not null default now()
);
alter table public.home_presence enable row level security;
revoke all on public.home_presence from public, anon, authenticated, service_role;
comment on table public.home_presence is
  'door_code_safeguards_20270206: the human presence sensor''s latest reading per property (Home Assistant via home_presence_report_v1). Shown to owner/admin before they answer about a door code; never acts by itself.';

-- 2. Helpers (internal, no client grant) ---------------------------------------------------------------------------------------------------------------------
-- What the card needs about a stay whose booking is not confirmed: the latest calendar row for the uid in any status (null dates when the row is gone),
-- in_date (its check-in day, else the Manila day the code starts), direct, cancelled_in_app (a direct booking whose row says cancelled), cancel_mail
-- (Airbnb's cancellation e-mail for the linked reservation), row_status. Information for the admin only: nothing here removes a code.
drop function if exists public.door_code_missing_facts_v1(uuid,text,timestamptz);
create function public.door_code_missing_facts_v1(p_property_id uuid, p_uid text, p_valid_from timestamptz,
  out checkin_date date, out checkout_date date, out in_date date, out direct boolean, out cancelled_in_app boolean, out cancel_mail boolean,
  out row_status text)
language plpgsql stable security definer set search_path = '' as $$
declare e public.calendar_events%rowtype;
begin
  select * into e from public.calendar_events c where c.property_id = p_property_id and c.uid = p_uid order by c.checkin_date desc, c.id limit 1;
  checkin_date := e.checkin_date; checkout_date := e.checkout_date; row_status := e.status;
  in_date := coalesce(e.checkin_date, (p_valid_from at time zone 'Asia/Manila')::date);
  direct := p_uid ~* '^(direct:|cascade-direct-)' or e.source is not distinct from 'direct';
  cancelled_in_app := direct and e.status is not distinct from 'cancelled';
  cancel_mail := e.linked_reservation_id is not null and exists (
    select 1 from public.airbnb_reservations a join public.airbnb_email_events m on m.email_type = 'cancellation' and m.raw_payload ->> 'cancelled_code' = a.confirmation_code
     where a.id = e.linked_reservation_id);
end $$;

create or replace function public.door_code_missing_ref_v1(p_id uuid, p_since timestamptz)
returns text language sql immutable set search_path = '' as $$
  select p_id::text || ':' || (extract(epoch from p_since) * 1000)::bigint::text;
$$;

-- An alert (first or a daily repeat) that no longer needs saying: unsent claims are never sent or taken again ('-infinity', as the lock's own resolved alert).
create or replace function public.door_code_missing_resolve_v1(p_id uuid, p_since timestamptz)
returns void language sql volatile security definer set search_path = '' as $$
  update public.door_code_nudges n set claimed_at = '-infinity'
   where n.reason in ('booking_missing', 'window_hold', 'checkout_recent_use') and n.sent_at is null
     and (n.ref = public.door_code_missing_ref_v1(p_id, p_since) or n.ref like public.door_code_missing_ref_v1(p_id, p_since) || ':d%'
          or n.ref like public.door_code_missing_ref_v1(p_id, p_since) || ':h%');
$$;

-- The repeat: one more claim per whole p_every since p_since while unanswered (ref <id>:<since ms>:<tag><n>). Returns the claim or null. The ones before it
-- that never went out (the first alert included) are dropped (not worth sending any more). door_code_repeat_v1 = once a day (tag d). (The held check-out has one alert and no repeat: owner, 25 Dec 08:17.)
create or replace function public.door_code_repeat_v2(p_reason text, p_id uuid, p_since timestamptz, p_property_id uuid, p_stay_uid text, p_now timestamptz,
  p_every interval, p_tag text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_n int := floor(extract(epoch from (p_now - p_since)) / extract(epoch from p_every))::int; v_one jsonb;
        v_pre text := public.door_code_missing_ref_v1(p_id, p_since) || ':' || p_tag;
begin
  if v_n < 1 then return null; end if;
  insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
  values (p_reason, v_pre || v_n, p_property_id, p_stay_uid, p_now)
  on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
  if v_one is not null then
    update public.door_code_nudges n set claimed_at = '-infinity'
     where n.reason = p_reason and n.sent_at is null and (n.ref = public.door_code_missing_ref_v1(p_id, p_since) or n.ref like v_pre || '%')
       and n.ref <> v_pre || v_n;
  end if;
  return v_one;
end $$;
create or replace function public.door_code_repeat_v1(p_reason text, p_id uuid, p_since timestamptz, p_property_id uuid, p_stay_uid text, p_now timestamptz)
returns jsonb language sql volatile security definer set search_path = '' as $$
  select public.door_code_repeat_v2(p_reason, p_id, p_since, p_property_id, p_stay_uid, p_now, interval '1 day', 'd');
$$;

-- The guest's first name as the lock name starts with it (door_code_lock_name_v1), letters only; null for "Guest".
create or replace function public.door_code_first_v1(p_lock_name text)
returns text language sql immutable set search_path = '' as $$
  select nullif(nullif(left(regexp_replace(split_part(btrim(coalesce(p_lock_name, '')), ' ', 1), '[^[:alpha:]''.-]', '', 'g'), 20), ''), 'Guest');
$$;

-- The "Guest in" mark (s140: staff_stay_marks checked_in, item 'stay', the stay key as the app writes it): when it was pressed, or null.
create or replace function public.door_code_guest_in_v1(p_property_id uuid, p_uid text)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select max(m.updated_at) from public.staff_stay_marks m
   where m.property_id = p_property_id and m.kind = 'checked_in' and m.item_key = 'stay'
     and m.stay_key = left(regexp_replace(coalesce(p_uid, ''), '[^0-9A-Za-z_-]', '', 'g'), 64);
$$;

-- The human sensor for a property at p_now: {state: not_connected (nothing ever reported) | present | absent | unknown (older than 15 minutes), seen_at,
-- source}. Information only.
create or replace function public.home_presence_state_v1(p_property_id uuid, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when h.property_id is null then '{"state": "not_connected"}'::jsonb
              else jsonb_build_object('state', case when h.seen_at < p_now - interval '15 minutes' then 'unknown' when h.present then 'present' else 'absent' end,
                                      'seen_at', h.seen_at, 'source', h.source) end
    from (select 1) one left join public.home_presence h on h.property_id = p_property_id;
$$;

-- What an owner/admin sees before answering about a code (missing booking, a held change, a held check-out): checked in or not, the code's last use and how
-- many uses the lock records show for it ('entry' events), the sensor.
--   checked_in: {yes, how ('guest_in' the mark | 'dates' inside the stay's check-in and check-out moments | null), guest_in_at}
create or replace function public.door_code_evidence_v1(p_id uuid, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; f record; v_in timestamptz; v_ci timestamptz; v_co timestamptz; v_dates boolean;
begin
  select * into d from public.door_codes x where x.id = p_id;
  if not found then return null; end if;
  select * into f from public.door_code_missing_facts_v1(d.property_id, d.stay_uid, d.valid_from);
  v_in := public.door_code_guest_in_v1(d.property_id, d.stay_uid);
  v_ci := least(d.valid_from, case when f.checkin_date is not null then (f.checkin_date + public._stay_house_time_v1('in')) at time zone 'Asia/Manila' end);
  v_co := greatest(d.valid_to, case when f.checkout_date is not null then (f.checkout_date + public._stay_house_time_v1('out')) at time zone 'Asia/Manila' end);
  v_dates := p_now >= v_ci and p_now < v_co;
  return jsonb_build_object(
    'first', public.door_code_first_v1(d.lock_name), 'checkin_date', f.checkin_date, 'checkout_date', f.checkout_date,
    'source', case when f.direct then 'direct' else 'airbnb' end,
    'checked_in', jsonb_build_object('yes', v_in is not null or v_dates, 'how', case when v_in is not null then 'guest_in' when v_dates then 'dates' end, 'guest_in_at', v_in),
    'last_used_at', d.last_used_at,
    'uses', (select count(*) from public.door_code_events e where e.door_code_id = d.id and e.kind = 'entry')::int,
    'sensor', public.home_presence_state_v1(d.property_id, p_now));
end $$;

-- The missing-booking card: the evidence plus the information lines (never a reason to remove by itself).
create or replace function public.door_code_missing_info_v1(p_id uuid, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; f record;
begin
  select * into d from public.door_codes x where x.id = p_id;
  if not found or d.missing_since is null then return null; end if;
  select * into f from public.door_code_missing_facts_v1(d.property_id, d.stay_uid, d.valid_from);
  return public.door_code_evidence_v1(p_id, p_now) || jsonb_build_object(
    'stay_uid', d.stay_uid, 'missing_since', d.missing_since, 'hours_missing', floor(extract(epoch from (p_now - d.missing_since)) / 3600)::int,
    'cancel_mail', f.cancel_mail, 'cancelled_in_app', f.cancelled_in_app, 'row_gone', f.row_status is null,
    'kept_at', d.missing_answer_at, 'kept_by_role', case when d.missing_answer_at is not null then public.door_code_role_v1(d.missing_answer_by) end,
    'in_house', p_now >= d.valid_from, 'ends_at', d.valid_to, 'on_lock', d.ttlock_pwd_id is not null and d.lock_status <> 'removed');
end $$;

-- The held-change card.
create or replace function public.door_code_hold_info_v1(p_id uuid, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype;
begin
  select * into d from public.door_codes x where x.id = p_id;
  if not found or d.hold_since is null then return null; end if;
  return public.door_code_evidence_v1(p_id, p_now) || jsonb_build_object(
    'stay_uid', d.stay_uid, 'hold_since', d.hold_since, 'valid_from', d.valid_from, 'valid_to', d.valid_to, 'new_from', d.hold_from, 'new_to', d.hold_to,
    'kept_at', d.hold_answer_at, 'kept_by_role', case when d.hold_answer_at is not null then public.door_code_role_v1(d.hold_answer_by) end);
end $$;

-- The held check-out card (owner pick 1, 6-hour rule): the evidence plus when it was held, the check-out it had, the held end (it may end sooner by itself:
-- checked out, room ready, the next guest in; door_code_checkout_over_v1). Information for the one answer (Remove code) only.
create or replace function public.door_code_checkout_info_v1(p_id uuid, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype;
begin
  select * into d from public.door_codes x where x.id = p_id;
  if not found or d.co_hold_since is null then return null; end if;
  return public.door_code_evidence_v1(p_id, p_now) || jsonb_build_object(
    'stay_uid', d.stay_uid, 'hold_since', d.co_hold_since, 'checkout_was', d.co_end_was, 'held_to', d.co_hold_to,
    'on_lock', d.ttlock_pwd_id is not null and d.lock_status <> 'removed', 'lock_behind', d.lock_end_was is not null and d.lock_status <> 'on_lock');
end $$;

-- OWNER PICK 1 (25 Dec 08:17: "extens the usage for 6 hours"): the held end for a code ending at p_to: the earliest of 6 hours later, the next stay's
-- check-in and the next code's start, on a whole hour
-- (Manila). Not later than p_to = no hold (a tight turnover: one checkout_recent_use alert, ref :tight). The next code counts from its start at or after
-- p_to only, and never a cleaner's test start (start_why 'test': the code opened for 20 minutes for the test, not the next guest's start).
create or replace function public.door_code_checkout_cap_v1(p_property_id uuid, p_uid text, p_to timestamptz)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select date_trunc('hour', least(p_to + interval '6 hours',
           (select min((c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila') from public.calendar_events c
             where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed'
               and c.checkin_date between (p_to at time zone 'Asia/Manila')::date - 1 and (p_to at time zone 'Asia/Manila')::date + 1
               and ((c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila') >= p_to),
           (select min(x.valid_from) from public.door_codes x where x.property_id = p_property_id and x.stay_uid <> p_uid
               and x.removed_at is null and x.valid_from >= p_to and x.start_why is distinct from 'test')), 'Asia/Manila');
$$;

-- OWNER PICK 1 (25 Dec 08:17): what ends a held check-out by itself, the first of (null = none yet). p_uid is the held code's stay, p_end_was the check-out
-- it had, p_held_to the held end (for a hold not made yet: the end it would get), p_last_used the code's last use (door_codes.last_used_at). {why, how, at}:
--   (review fix) endings 2 and 3 count only when they come AFTER the code's last use: a Check-out mark or a ready room followed by another entry with the
--   code means someone still came in, so the hold stays. Ending 4 counts only a next code that started at or after the check-out, never a cleaner's test
--   start (start_why 'test') or an earlier start set by hand on the lock (those are not the next guest coming in).
--   checked_out  the unit card's "Check-out" mark for this stay (staff_stay_marks kind checked_out, item 'stay', s140 staff_stay_checked_v1; any time:
--                one row per stay, Undo deletes it)                                                                              how 'mark'
--   room_ready   "Mark room ready" (staff_stay_marks kind room_ready, s137 staff_room_ready_v1)                                   how 'ready'
--                or a sent turnover cleaning report (cleaning_sessions.cleaned_at, not mid_stay / emergency)                     how 'report'
--                (the two door_code_ready_v1 counts as unit ready), pressed or sent from the hour before the check-out
--   next_guest   the next stay's "Guest in" mark (staff_stay_marks kind checked_in)                                              how 'guest_in'
--                or the next stay's door code has started (door_codes.valid_from, not removed)                                  how 'code_started'
--                the next stay: confirmed, another uid, its check-in day from the check-out day to the held end's day (Manila)
-- The first ending, an owner/admin's Remove code, is not read here: staff_door_code_remove_v1 ends the code at the tap.
drop function if exists public.door_code_checkout_over_v1(uuid,text,timestamptz,timestamptz,timestamptz);  -- the first draft's signature (no last use)
create or replace function public.door_code_checkout_over_v1(p_property_id uuid, p_uid text, p_end_was timestamptz, p_held_to timestamptz, p_now timestamptz,
  p_last_used timestamptz)
returns jsonb language sql stable security definer set search_path = '' as $$
  with k as (select left(regexp_replace(coalesce(p_uid, ''), '[^0-9A-Za-z_-]', '', 'g'), 64) sk,
                    (p_end_was at time zone 'Asia/Manila')::date d0, (greatest(p_held_to, p_end_was) at time zone 'Asia/Manila')::date d1),
       nx as (select c.uid, left(regexp_replace(c.uid, '[^0-9A-Za-z_-]', '', 'g'), 64) sk from public.calendar_events c, k
               where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed' and c.checkin_date between k.d0 and k.d1),
       ev as (
         select 'checked_out' why, 'mark' how, m.updated_at at from public.staff_stay_marks m, k
          where m.property_id = p_property_id and m.kind = 'checked_out' and m.item_key = 'stay' and m.stay_key = k.sk and m.updated_at <= p_now
            and (p_last_used is null or m.updated_at > p_last_used)
         union all
         -- the ready mark of this turnover (its key is the day, as door_code_ready_v1 reads it: from the check-out day to the held end's day)
         select 'room_ready', 'ready', m.updated_at from public.staff_stay_marks m, k
          where m.property_id = p_property_id and m.kind = 'room_ready' and m.updated_at >= p_end_was - interval '1 hour' and m.updated_at <= p_now
            and (p_last_used is null or m.updated_at > p_last_used)
            and (case when m.item_key ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then m.item_key::date end) between k.d0 and k.d1
         union all
         -- a turnover report of this turnover (its check-out day, when it names one, is this check-out's day or later)
         select 'room_ready', 'report', x.cleaned_at from public.cleaning_sessions x, k
          where x.property_id = p_property_id and coalesce(x.cleaning_type, 'turnover') not in ('mid_stay', 'emergency')
            and x.cleaned_at >= p_end_was - interval '1 hour' and x.cleaned_at <= p_now
            and (p_last_used is null or x.cleaned_at > p_last_used)
            and (x.checkout_date is null or x.checkout_date >= k.d0)
         union all
         select 'next_guest', 'guest_in', m.updated_at from public.staff_stay_marks m join nx on nx.sk = m.stay_key
          where m.property_id = p_property_id and m.kind = 'checked_in' and m.item_key = 'stay' and m.updated_at <= p_now
         union all
         select 'next_guest', 'code_started', x.valid_from from public.door_codes x join nx on nx.uid = x.stay_uid
          where x.property_id = p_property_id and x.removed_at is null and x.valid_from <= p_now
            and x.valid_from >= p_end_was and x.start_why is distinct from 'test')
  select jsonb_build_object('why', ev.why, 'how', ev.how, 'at', ev.at) from ev order by ev.at, ev.why limit 1;
$$;

-- A held check-out that ended by itself (door_code_checkout_over_v1 found its first ending): removed now as ended, history removed with ended_by, its unsent
-- alerts dropped. With lock_writes on the job deletes it from the lock on the next list (a code never on the lock is wiped by the pass's sweep).
create or replace function public.door_code_checkout_end_v1(p_id uuid, p_over jsonb, p_now timestamptz)
returns void language plpgsql volatile security definer set search_path = '' as $$
declare d public.door_codes%rowtype;
begin
  update public.door_codes x set removed_at = p_now, removed_reason = 'ended' where x.id = p_id and x.removed_at is null returning * into d;
  if not found then return; end if;
  perform public.door_code_event_v1(p_id, 'removed', null, jsonb_build_object('reason', 'ended', 'held', 'checkout', 'ended_by', p_over ->> 'why', 'how', p_over ->> 'how'));
  if d.co_hold_since is not null then perform public.door_code_missing_resolve_v1(p_id, d.co_hold_since); end if;
  if d.missing_since is not null then perform public.door_code_missing_resolve_v1(p_id, d.missing_since); end if;
  if d.hold_since is not null then perform public.door_code_missing_resolve_v1(p_id, d.hold_since); end if;
end $$;

-- A kept code covers this stay: an owner/admin answered Keep code for a missing booking whose code is on the lock and overlaps the stay's check-in to
-- check-out (the same overlap test as pick 2's skip). Then the stay's guest has a working code: no no-code reminders.
create or replace function public.door_code_kept_covers_v1(p_property_id uuid, p_uid text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.calendar_events e
      join public.door_codes d on d.property_id = e.property_id and d.stay_uid <> e.uid and d.removed_at is null
       and d.missing_since is not null and d.missing_answer_at is not null and d.lock_status = 'on_lock'
       and d.valid_from < ((e.checkout_date + coalesce(e.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila')
       and d.valid_to > ((e.checkin_date + coalesce(e.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila')
     where e.property_id = p_property_id and e.uid = p_uid and e.status = 'confirmed');
$$;

-- Airbnb re-issued the booking under a new uid: the one confirmed calendar row, under another uid, linked to the same reservation as this uid's latest row,
-- that has no active code. Null when none, or more than one.
create or replace function public.door_code_new_uid_v1(p_property_id uuid, p_uid text)
returns text language sql stable security definer set search_path = '' as $$
  with o as (select c.linked_reservation_id l from public.calendar_events c where c.property_id = p_property_id and c.uid = p_uid
              order by c.checkin_date desc, c.id limit 1),
       n as (select distinct c.uid from o join public.calendar_events c on c.property_id = p_property_id and c.linked_reservation_id = o.l
              where o.l is not null and c.uid <> p_uid and c.status = 'confirmed' and c.source is distinct from 'direct'
                and not exists (select 1 from public.door_codes d where d.property_id = p_property_id and d.stay_uid = c.uid and d.removed_at is null))
  select case when (select count(*) from n) = 1 then (select n.uid from n) end;
$$;

-- What the late check-out buttons may do for a stay now: {checkout_at (the agreed check-out moment), options: [{hours, to (HH:MM), ok, why}], next_at,
-- ended, lock_behind, lock_end_was}. why: not_started (the code has not started), ended (more than 12 hours after its end), too_late (past 23:00),
-- next_guest (another stay checks in that day before it), missing (the booking is missing), held (a change waits for an answer).
create or replace function public.door_code_late_info_v1(p_property_id uuid, p_uid text, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; e record; v_out time; v_at timestamptz; v_next timestamptz; v_opts jsonb := '[]'::jsonb; h int; v_t time; v_why text;
begin
  select * into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_uid and x.removed_at is null;
  select c.checkin_date, c.checkout_date, c.checkin_time, c.checkout_time into e from public.calendar_events c
   where c.property_id = p_property_id and c.uid = p_uid and c.status = 'confirmed' order by c.checkin_date desc, c.id limit 1;
  if d.id is null or e.checkout_date is null then return null; end if;
  v_out := coalesce(e.checkout_time, public._stay_house_time_v1('out'));
  v_at := (e.checkout_date + v_out) at time zone 'Asia/Manila';
  select min((c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila') into v_next
    from public.calendar_events c where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed' and c.checkin_date = e.checkout_date;
  foreach h in array array[1, 2] loop
    v_t := v_out + make_interval(hours => h);
    v_why := case when d.missing_since is not null then 'missing' when d.hold_since is not null and d.hold_answer_at is null then 'held'
                  when d.valid_from > p_now then 'not_started' when p_now >= d.valid_to + interval '12 hours' then 'ended'
                  when v_out > time '23:00' - make_interval(hours => h) then 'too_late'
                  when v_next is not null and ((e.checkout_date + v_t) at time zone 'Asia/Manila') > v_next then 'next_guest' end;
    v_opts := v_opts || jsonb_build_array(jsonb_build_object('hours', h, 'to', to_char(v_t, 'HH24:MI'), 'ok', v_why is null, 'why', v_why));
  end loop;
  return jsonb_build_object('checkout_at', v_at, 'options', v_opts, 'next_at', v_next, 'ended', p_now >= d.valid_to,
    'lock_behind', d.lock_end_was is not null and d.lock_status <> 'on_lock', 'lock_end_was', case when d.lock_status <> 'on_lock' then d.lock_end_was end);
end $$;

-- 3. The door-codes pass: door_code_staff_read_20270206's body with the parts marked SAFEGUARDS. The rollback puts that body back word for word.
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record; m record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb; v_reads jsonb; v_adopt jsonb := '[]'::jsonb; v_verify jsonb := '[]'::jsonb;
  v_uses jsonb := '[]'::jsonb; v_held jsonb := '[]'::jsonb; v_one jsonb; v_new text; v_from timestamptz; v_to timestamptz;
  v_hfrom timestamptz; v_hto timestamptz; v_errors jsonb := '[]'::jsonb; v_state text; v_grace interval; v_cap timestamptz; v_made jsonb := '[]'::jsonb; v_over jsonb;
  v_read_at timestamptz;
begin
  select * into cfg from public.door_codes_settings_v1();
  if not cfg.enabled then
    return jsonb_build_object('ok', true, 'enabled', false, 'lock_writes', cfg.lock_writes, 'jobs', '[]'::jsonb, 'tests', '[]'::jsonb, 'nudges', '[]'::jsonb,
                              'reads', '{"gateway": false, "entry": false}'::jsonb);
  end if;
  perform pg_advisory_xact_lock(hashtext('door_codes_tick'));
  -- review fix: when the lock records were last read for entries (door_lock_status, written by the job's report); a code on the lock waits for one read at or
  -- after its end before its routine end, so a use in its last minutes is seen and the check-out hold can still be decided (10 minutes at most)
  select ls.entry_read_at into v_read_at from public.door_lock_status ls where ls.property_id = public.door_lock_property_v1(null);

  -- SAFEGUARDS (6): a missed run is an OPS alert while the job writes the lock (job_heartbeats door-codes-5m ops_risk follows lock_writes)
  if to_regclass('public.job_heartbeats') is not null then
    execute 'update public.job_heartbeats h set ops_risk = $1, updated_at = now() where h.job_name = ''door-codes-5m'' and h.ops_risk is distinct from $1'
      using cfg.lock_writes;
  end if;

  -- 1. direct stays get their code (SAFEGUARDS (6): one stay's error never stops the pass). OWNER PICK 2 (25 Dec 06:15): Airbnb stays too, by the same
  --    window and digits rules; an Airbnb stay never once its check-in time has passed or it is marked Guest in (the guest came in some other way, a code set
  --    by hand on the lock maybe: it is never given a second one). A stay with a code (an adopted hand-set one too) is never given another. With lock_writes
  --    off the row waits as pending (nothing reaches the lock).
  for r in select e.property_id, e.uid, (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)') as direct from public.calendar_events e
            where e.status = 'confirmed' and e.checkin_date >= v_today
              and ((e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)')
                   or (e.source = 'airbnb' and p_now < ((e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila')
                       and public.door_code_guest_in_v1(e.property_id, e.uid) is null
                       -- a booking Airbnb re-issued under a new uid takes the old uid's code in step 2 (SAFEGUARDS (1)): never a second code
                       and not exists (select 1 from public.calendar_events o join public.door_codes d on d.property_id = o.property_id and d.stay_uid = o.uid
                                         and d.removed_at is null
                                        where o.property_id = e.property_id and o.uid <> e.uid and e.linked_reservation_id is not null
                                          and o.linked_reservation_id = e.linked_reservation_id)
                       -- nor while a kept code of a missing booking covers the same days (an unlinked re-issue, or a glitch): the owner/admin answers
                       -- that one first (Keep code / Remove code); the stay meanwhile gets the no-code reminders, never a silent second code
                       and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid <> e.uid and d.removed_at is null
                                         and (d.missing_since is not null or not exists (select 1 from public.calendar_events c where c.property_id = d.property_id
                                                                                           and c.uid = d.stay_uid and c.status = 'confirmed'))
                                         and d.valid_from < ((e.checkout_date + coalesce(e.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila')
                                         and d.valid_to > ((e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila'))))
              and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null)
            order by e.checkin_date, e.uid loop
    begin
      perform pg_advisory_xact_lock(hashtext('door_codes:' || r.property_id::text));
      continue when exists (select 1 from public.door_codes d where d.property_id = r.property_id and d.stay_uid = r.uid and d.removed_at is null);
      select * into w from public.door_code_window_v1(r.property_id, r.uid, p_now);
      continue when w.valid_to is null or w.valid_to <= p_now;
      select * into p from public.door_code_proposed_v1(r.property_id, r.uid);
      continue when p.code is null;
      perform public.door_code_put_v1(r.property_id, r.uid, p.code, 'generated', p.generated_from, null);
      v_made := v_made || jsonb_build_array(jsonb_build_object('stay_uid', r.uid, 'source', case when r.direct then 'direct' else 'airbnb' end));
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate;
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('step', 1, 'stay_uid', r.uid, 'property_id', r.property_id, 'sqlstate', v_state));
    end;
  end loop;

  -- 2. codes follow their stays
  for r in select d.* from public.door_codes d where d.removed_at is null order by d.set_at for update loop
    begin
      select * into s from public.door_code_stay_v1(r.property_id, r.stay_uid);
      if s.id is null then
        -- SAFEGUARDS (1): Airbnb re-issued the booking under a new uid: the code moves with it (the window and lock name follow on the next pass)
        v_new := public.door_code_new_uid_v1(r.property_id, r.stay_uid);
        if v_new is not null then
          update public.door_codes d set stay_uid = v_new, missing_since = null, missing_answer_at = null, missing_answer_by = null where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'moved_uid', null, jsonb_build_object('from', left(md5(r.stay_uid), 10), 'to', left(md5(v_new), 10)));
          if r.missing_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.missing_since); end if;
          continue;
        end if;
        -- SAFEGUARDS (1): a booking that is no longer confirmed (a feed glitch, a cancellation, Airbnb or direct) keeps its code until an owner/admin
        -- answers. Only its routine end (the window's end: check-out) removes it by itself.
        select * into m from public.door_code_missing_facts_v1(r.property_id, r.stay_uid, r.valid_from);
        -- OWNER PICK 1 here too: a missing booking's code used in the hour before its end is held at that end like any other (never ended on the clock
        -- while someone may be in), up to 6 hours, ending by itself at the first of checked out, room ready, the next guest in; a tight turnover gets the
        -- one information alert. A code set by hand on the lock keeps the lock's own end.
        if r.co_hold_since is null and r.window_hand_key is null and r.last_used_at is not null and r.valid_from <= p_now
           and p_now >= r.valid_to - interval '10 minutes' and p_now < r.valid_to + interval '30 minutes' and r.last_used_at >= r.valid_to - interval '1 hour' then
          v_cap := public.door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to);
          if v_cap > r.valid_to then
            -- already checked out, room ready or the next guest in: nothing to hold, it ends on the clock (no alert)
            if public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.valid_to, v_cap, p_now, r.last_used_at) is null then
              update public.door_codes d set co_hold_since = p_now, co_end_was = r.valid_to, co_hold_to = v_cap,
                     valid_to = v_cap, lock_status = case when d.lock_status = 'on_lock' then 'pending' else d.lock_status end,
                     lock_end_was = case when d.lock_status = 'on_lock' or d.lock_end_was is not null then coalesce(d.lock_end_was, r.valid_to) else d.lock_end_was end,
                     ext_since = case when d.lock_status = 'on_lock' or d.lock_end_was is not null then coalesce(d.ext_since, p_now) else d.ext_since end
               where d.id = r.id;
              perform public.door_code_event_v1(r.id, 'checkout_held', null, jsonb_build_object('until', v_cap));
              insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
              values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
              on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
              if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
              r.co_hold_since := p_now; r.co_end_was := r.valid_to; r.co_hold_to := v_cap; r.valid_to := v_cap;
            end if;
          else
            insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
            values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, r.valid_to) || ':tight', r.property_id, r.stay_uid, p_now)
            on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
            if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
          end if;
        end if;
        -- the held check-out ends by itself at the first of: checked out, room ready, the next guest in (Remove code is the admin's tap). One alert, no repeat.
        if r.co_hold_since is not null and p_now < r.co_hold_to then
          v_over := public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.co_end_was, r.co_hold_to, p_now, r.last_used_at);
          if v_over is not null then perform public.door_code_checkout_end_v1(r.id, v_over, p_now); continue; end if;
        end if;
        if p_now >= r.valid_to then
          -- review fix: a code on the lock (that could still be held) waits for one entry read at or after its end, 10 minutes at most, so a use in its last
          -- minutes reaches last_used_at and the hold above is decided on it (the job reads the records every pass from 30 minutes before the end)
          continue when r.ttlock_pwd_id is not null and r.co_hold_since is null and r.window_hand_key is null
                        and p_now < r.valid_to + interval '10 minutes' and (v_read_at is null or v_read_at < r.valid_to);
          update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
          if r.missing_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.missing_since); end if;
          if r.co_hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.co_hold_since); end if;
          continue;
        end if;
        if r.missing_since is null then
          update public.door_codes d set missing_since = p_now, missing_answer_at = null, missing_answer_by = null where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'booking_missing', null, jsonb_build_object('source', case when m.direct then 'direct' else 'airbnb' end,
                                                                         'cancelled_in_app', m.cancelled_in_app, 'cancel_mail', m.cancel_mail));
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
          values ('booking_missing', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          if v_one is not null then
            v_held := v_held || jsonb_build_array(v_one || jsonb_strip_nulls(jsonb_build_object('first', public.door_code_first_v1(r.lock_name),
                                                                                               'from', m.checkin_date, 'to', m.checkout_date)));
            v_one := null;
          end if;
        elsif r.missing_answer_at is null then
          -- once a day until someone answers Keep code or Remove code
          v_one := public.door_code_repeat_v1('booking_missing', r.id, r.missing_since, r.property_id, r.stay_uid, p_now);
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        end if;
        continue;   -- kept as it is (window, lock): a guest in the house is never locked out without an owner/admin tap
      end if;
      if r.missing_since is not null then
        -- the booking is back (the same uid confirmed again). The code was never removed: nothing to add back; the alert is resolved.
        update public.door_codes d set missing_since = null, missing_answer_at = null, missing_answer_by = null where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'booking_back');
        perform public.door_code_missing_resolve_v1(r.id, r.missing_since);
      end if;
      -- ADOPT ONLY: a window set by hand on the lock (adopted while lock_writes was off) stays as the lock has it while the stay's dates and agreed
      -- times are what they were then. Once they change, the hold goes and the code follows the stay again; SAFEGUARDS (3): its start stays the
      -- hand-set one (hand_start) when that is earlier on the same days.
      if r.window_hand_key is not null then
        if r.window_hand_key is not distinct from public.door_code_stay_key_v1(r.property_id, r.stay_uid) then
          -- SAFEGUARDS (4): the lock ends it at its end; the app keeps it 12 hours more, so a later check-out saved then brings it back
          if p_now >= r.valid_to + interval '12 hours' then
            update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
            perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
          end if;
          continue;
        end if;
        update public.door_codes d set window_hand_key = null, hand_start = coalesce(d.hand_start, r.valid_from) where d.id = r.id;
        r.hand_start := coalesce(r.hand_start, r.valid_from);
      end if;
      select * into w from public.door_code_window_v1(r.property_id, r.stay_uid, p_now);
      v_name := public.door_code_lock_name_v1(s.first_name, s.checkin_date, s.checkout_date, r.stay_uid);
      v_from := w.valid_from; v_to := w.valid_to;
      if r.hand_start is not null and r.hand_start < v_from and r.hand_start >= v_from - interval '1 day' then v_from := r.hand_start; end if;
      -- OWNER PICK 1 (25 Dec 06:15; 08:17 the 6-hour rule): a code used in the hour before its check-out is not ended on the clock; it is held up to 6 hours
      -- and ends by itself at the first of Remove code (the admin's tap), checked out, room ready, the next guest in; one alert. Held: the end stays at the
      -- held end (or the later end the booking now asks for). Checked from 10 minutes before the check-out (so the lock can take the held end in time) to
      -- 30 minutes after it (a missed pass). Not used in that hour, or already checked out / ready / the next guest in: it ends as today.
      if r.co_hold_since is not null then
        -- ends by itself while the held end is what keeps it (not a later check-out the booking now asks for)
        if p_now < r.co_hold_to and v_to <= r.co_hold_to then
          v_over := public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.co_end_was, r.co_hold_to, p_now, r.last_used_at);
          if v_over is not null then perform public.door_code_checkout_end_v1(r.id, v_over, p_now); continue; end if;
        end if;
        v_to := greatest(v_to, r.co_hold_to);
      -- review fix: the end tested is the code's own end (r.valid_to). A booking change that asks for an earlier end is held below (the code keeps
      -- r.valid_to), so a code under such a held change still gets the check-out hold at its own end; a later check-out the booking now asks for is no
      -- check-out yet (the code follows it).
      elsif r.missing_since is null and r.last_used_at is not null and v_to <= r.valid_to and r.valid_from <= p_now
            and p_now >= r.valid_to - interval '10 minutes' and p_now < r.valid_to + interval '30 minutes' and r.last_used_at >= r.valid_to - interval '1 hour' then
        v_cap := public.door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to);
        if v_cap > r.valid_to then
          -- already checked out, room ready or the next guest in (after the last use): nothing to hold, it ends on the clock (no alert)
          if public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.valid_to, v_cap, p_now, r.last_used_at) is null then
            update public.door_codes d set co_hold_since = p_now, co_end_was = r.valid_to, co_hold_to = v_cap where d.id = r.id;
            r.co_hold_since := p_now; r.co_hold_to := v_cap;
            perform public.door_code_event_v1(r.id, 'checkout_held', null, jsonb_build_object('until', v_cap));
            insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
            values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
            on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
            if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
            v_to := v_cap;
          end if;
        else
          -- a tight turnover (the next check-in or code starts within the hour): no hold, it ends on the clock; one alert, information only (ref :tight)
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
          values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, r.valid_to) || ':tight', r.property_id, r.stay_uid, p_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        end if;
      end if;
      -- SAFEGUARDS (2): never start later or end earlier once the code has started (a guest may be in): held for an owner/admin (Apply or Keep).
      -- A test's start goes back as before (start_why 'test': the code opened only for the cleaner's test).
      v_hfrom := null; v_hto := null;
      if r.valid_from <= p_now and v_from > r.valid_from and r.start_why is distinct from 'test' then v_hfrom := v_from; v_from := r.valid_from; end if;
      if r.valid_from <= p_now and v_to < r.valid_to then v_hto := v_to; v_to := r.valid_to; end if;
      if v_hfrom is not null or v_hto is not null then
        v_name := r.lock_name;  -- the lock name carries the dates: it stays with the window it names
        if r.hold_since is null or r.hold_from is distinct from v_hfrom or r.hold_to is distinct from v_hto then
          if r.hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.hold_since); end if;
          update public.door_codes d set hold_from = v_hfrom, hold_to = v_hto, hold_since = p_now, hold_answer_at = null, hold_answer_by = null where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'window_held', null, jsonb_build_object('later_start', v_hfrom is not null, 'earlier_end', v_hto is not null));
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
          values ('window_hold', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        elsif r.hold_answer_at is null then
          v_one := public.door_code_repeat_v1('window_hold', r.id, r.hold_since, r.property_id, r.stay_uid, p_now);
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        end if;
      elsif r.hold_since is not null then
        -- the booking no longer asks for a change that needs holding
        update public.door_codes d set hold_from = null, hold_to = null, hold_since = null, hold_answer_at = null, hold_answer_by = null where d.id = r.id;
        perform public.door_code_missing_resolve_v1(r.id, r.hold_since);
      end if;
      if v_from is distinct from r.valid_from or v_to is distinct from r.valid_to or v_name is distinct from r.lock_name then
        update public.door_codes d set valid_from = v_from, valid_to = v_to, lock_name = v_name,
               start_why = case when v_from = w.valid_from then w.start_why else d.start_why end,
               lock_status = case when d.lock_status = 'on_lock' then 'pending' else d.lock_status end,
               -- SAFEGUARDS (4): a later end than the lock has: remember the lock's end until the lock has the new one (late_not_on_lock)
               lock_end_was = case when v_to > r.valid_to and (d.lock_status = 'on_lock' or d.lock_end_was is not null) then coalesce(d.lock_end_was, r.valid_to)
                                   when d.lock_end_was is not null and v_to <= d.lock_end_was then null else d.lock_end_was end,
               ext_since = case when v_to > r.valid_to and (d.lock_status = 'on_lock' or d.lock_end_was is not null) then coalesce(d.ext_since, p_now)
                                when d.lock_end_was is not null and v_to <= d.lock_end_was then null else d.ext_since end
         where d.id = r.id;
        -- the booking moved (dates, check-in or check-out time): dates_moved. Only the start moved, by unit ready, its undo, a report, Allow or a test:
        -- start_moved with the reason. A report after the ready press moves nothing (the start is already the earlier one): no event, no lock call.
        if v_to is distinct from r.valid_to
           or (v_from is distinct from r.valid_from and w.start_why is not distinct from r.start_why and w.start_why in ('checkin', 'checkin_day', 'after_checkout')) then
          perform public.door_code_event_v1(r.id, 'dates_moved');
        elsif v_from is distinct from r.valid_from then
          perform public.door_code_event_v1(r.id, 'start_moved', null, jsonb_build_object('why', w.start_why, 'was', r.start_why, 'earlier', v_from < r.valid_from));
        end if;
      end if;
      -- the routine end. SAFEGUARDS (4): a code the lock has with this very end (on_lock) stays in the app 12 hours after it, so a later check-out saved
      -- then brings it back (the lock itself stops it at its end, as today). One the lock has with another window ends here, as before.
      -- review fix: a held check-out ends at its held end (no 12 hours on top); one on the lock that could still be held waits for one entry read at or
      -- after its end (10 minutes at most) so a use in its last minutes is seen.
      v_grace := (case when r.co_hold_since is not null then interval '0'
                       when r.lock_status = 'on_lock' and v_to = r.valid_to then interval '12 hours' else interval '0' end);
      if p_now >= v_to + v_grace
         and not (v_grace = interval '0' and r.co_hold_since is null and r.ttlock_pwd_id is not null and p_now < v_to + interval '10 minutes'
                  and (v_read_at is null or v_read_at < v_to)) then
        update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
        if r.hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.hold_since); end if;
        if r.co_hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.co_hold_since); end if;
      end if;
    exception when others then
      -- SAFEGUARDS (6): this code is skipped this pass (its changes undone), the others go on; tick_error once a day per code
      get stacked diagnostics v_state = returned_sqlstate;
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('step', 2, 'id', r.id, 'stay_uid', r.stay_uid, 'property_id', r.property_id, 'sqlstate', v_state));
    end;
  end loop;
  update public.door_codes d set lock_status = 'removed', code = null
   where d.removed_at is not null and d.lock_status <> 'removed' and d.ttlock_pwd_id is null;
  update public.door_codes d set lock_end_was = null, ext_since = null
   where d.lock_end_was is not null and (d.lock_status = 'on_lock' or d.removed_at is not null);

  -- 3. the lock work list. SAFEGUARDS (3): adds and changes first, deletes after; the delete of a code replaced by Change the code waits until the new
  --    code is on the lock (the guest is never left without one). No add or change for a code whose booking is missing or whose window has ended.
  if cfg.lock_writes then
    select coalesce(jsonb_agg(j.x order by j.o, j.at), '[]'::jsonb) into v_jobs from (
      select case when d.removed_at is not null then 1 else 0 end o, d.set_at at,
             jsonb_build_object('id', d.id,
               'op', case when d.removed_at is not null then 'delete' when d.ttlock_pwd_id is null then 'add' else 'change' end,
               'code', case when d.removed_at is null and d.ttlock_pwd_id is null then d.code end,
               'name', d.lock_name,
               'start_ms', (extract(epoch from d.valid_from) * 1000)::bigint, 'end_ms', (extract(epoch from d.valid_to) * 1000)::bigint,
               'pwd_id', d.ttlock_pwd_id) x
        from public.door_codes d
       where d.lock_status <> 'removed'
         and (d.lock_status <> 'failed' or d.lock_tried_at is null or d.lock_tried_at <= p_now - interval '15 minutes')
         and ((d.removed_at is not null and d.ttlock_pwd_id is not null
               and not (d.removed_reason = 'changed' and exists (select 1 from public.door_codes n where n.property_id = d.property_id and n.stay_uid = d.stay_uid
                                                                 and n.removed_at is null and n.lock_status in ('pending', 'failed') and n.valid_to > p_now)))
              or (d.removed_at is null and d.lock_status in ('pending', 'failed') and (d.missing_since is null or d.co_hold_since is not null)
                  and d.valid_to > p_now))) j;
  end if;

  -- 3b. ADOPT ONLY (lock_writes off): codes recorded in the app that wait for the lock. The job reads the lock's passcode list and sends back the ones
  --     already there, set by hand (door_codes_report_v2, hand). Hourly with the entry read, and at once for a code set in the last 15 minutes.
  --     SAFEGUARDS (4) verify: a code on the lock whose window changed in the app (a later check-out) waits for the same window on the lock, set in the
  --     TTLock app by hand; the job reads the list (read-only) and sends it back as on the lock when the window matches. Hourly, in the 15 minutes after
  --     the change, and every pass in the hour before the end the lock still has.
  v_reads := public.door_lock_reads_v1(public.door_lock_property_v1(null), p_now);
  -- OWNER PICK 1: the lock records are read every pass from 30 minutes before a used code's end to 15 minutes after it, so its last use is fresh when the
  -- check-out is decided (read-only; the same read the job makes hourly)
  if exists (select 1 from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null and d.code is not null and d.co_hold_since is null
                and d.window_hand_key is null and d.valid_from <= p_now
                and p_now >= d.valid_to - interval '30 minutes' and p_now < d.valid_to + interval '15 minutes') then
    v_reads := coalesce(v_reads, '{}'::jsonb) || '{"entry": true}'::jsonb;
  end if;
  if not cfg.lock_writes then
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'name', d.lock_name) order by d.set_at), '[]'::jsonb) into v_adopt
      from public.door_codes d
     where d.removed_at is null and d.lock_status = 'pending' and d.ttlock_pwd_id is null and d.code is not null and d.valid_to > p_now
       and (d.set_at > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb);
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'pwd_id', d.ttlock_pwd_id, 'start_ms', (extract(epoch from d.valid_from) * 1000)::bigint,
                                                 'end_ms', (extract(epoch from d.valid_to) * 1000)::bigint) order by d.set_at), '[]'::jsonb) into v_verify
      from public.door_codes d
     where d.removed_at is null and d.lock_status in ('pending', 'failed') and d.ttlock_pwd_id is not null and d.valid_to > p_now
       and (d.missing_since is null or d.co_hold_since is not null)
       and (coalesce(d.ext_since, d.set_at) > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb
            or (d.lock_end_was is not null and p_now >= d.lock_end_was - interval '1 hour'));
  end if;
  -- 3c. SAFEGUARDS (5): the codes whose uses the job looks for in the lock records it reads for the last entry (hourly): on the lock, started, not over
  --     for more than a day. The job sends back [{id, at_ms}] (door_codes_report_v3): 'entry' events and last_used_at. Never logged, never shown.
  if (v_reads -> 'entry') is distinct from 'false'::jsonb then
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code) order by d.valid_from), '[]'::jsonb) into v_uses
      from public.door_codes d
     where d.ttlock_pwd_id is not null and d.code is not null and d.lock_status <> 'removed' and d.valid_from <= p_now
       and d.valid_to > p_now - interval '1 day' and (d.removed_at is null or d.removed_at > p_now - interval '1 day');
  end if;

  -- 4. tests to look for
  select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'since_ms', (extract(epoch from coalesce(d.test_first_at, d.test_started_at)) * 1000)::bigint,
                                               'expired', p_now >= d.test_started_at + interval '5 minutes') order by d.test_started_at), '[]'::jsonb)
    into v_tests
    from public.door_codes d
   where d.removed_at is null and d.lock_status = 'on_lock' and d.tested_at is null and d.valid_from <= p_now
     and d.test_started_at > p_now - interval '15 minutes' and d.test_started_at <= p_now
     and not exists (select 1 from public.door_code_nudges n where n.reason = 'test_failed' and n.ref = d.id::text || ':' || (extract(epoch from d.test_started_at) * 1000)::bigint);

  -- 5. alerts: claimed in this pass (new, or unsent for over an hour and less than a day)
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select 'airbnb_no_code', e.uid, e.property_id, e.uid, p_now from public.calendar_events e
     where cfg.lock_writes and e.status = 'confirmed' and not (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)')
       and e.checkin_date >= v_today and e.checkin_date <= v_today + 30
       and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null)
    on conflict do nothing
    returning reason, ref, stay_uid)
  select coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select x.reason, e.uid, e.property_id, e.uid, p_now
      from public.calendar_events e
      cross join lateral (select case
               when e.checkin_date > v_today and p_now >= ((e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila') - interval '24 hours' then 'not_sent_24h'
               when e.checkin_date = v_today and p_now >= ((v_today + time '08:00') at time zone 'Asia/Manila') then 'not_sent_today' end as reason) x
     where e.status = 'confirmed' and x.reason is not null and e.checkin_date >= v_today
       and (not cfg.auto_send_direct or not (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)'))
       and exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null
                      and d.lock_status = 'on_lock' and d.sent_at is null)
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  -- SAFEGUARDS (6): no code yet: 48 hours and 24 hours before check-in, and from 8 AM on the check-in day (any stay, also while lock_writes is off).
  -- Never once the guest is in (the "Guest in" mark, or the check-in time has passed). A stay booked late gets only the reminder now due.
  -- An unsent one is dropped once the stay has a code, the guest is in, the stay is gone, or a later reminder is due.
  update public.door_code_nudges n set claimed_at = '-infinity'
   where n.reason in ('no_code_48h', 'no_code_24h', 'no_code_today') and n.sent_at is null and n.claimed_at > '-infinity'
     and (exists (select 1 from public.door_codes d where d.property_id = n.property_id and d.stay_uid = n.stay_uid and d.removed_at is null
                     and d.lock_status = 'on_lock')
          or public.door_code_guest_in_v1(n.property_id, n.stay_uid) is not null
          or public.door_code_kept_covers_v1(n.property_id, n.stay_uid)
          or not exists (select 1 from public.calendar_events e
                          cross join lateral (select (e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila' as at) ci
                          where e.property_id = n.property_id and e.uid = n.stay_uid and e.status = 'confirmed' and p_now < ci.at
                            and (n.reason = 'no_code_today'
                                 or (n.reason = 'no_code_24h' and not (e.checkin_date = v_today and p_now >= ((v_today + time '08:00') at time zone 'Asia/Manila')))
                                 or (n.reason = 'no_code_48h' and p_now < ci.at - interval '24 hours'))));
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select x.reason, e.uid, e.property_id, e.uid, p_now
      from public.calendar_events e
      cross join lateral (select (e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila' as at) ci
      cross join lateral (select case
               when e.checkin_date = v_today and p_now >= ((v_today + time '08:00') at time zone 'Asia/Manila') then 'no_code_today'
               when p_now >= ci.at - interval '24 hours' then 'no_code_24h'
               when p_now >= ci.at - interval '48 hours' then 'no_code_48h' end as reason) x
     where e.status = 'confirmed' and x.reason is not null and e.checkin_date between v_today and v_today + 2 and p_now < ci.at
       and public.door_code_guest_in_v1(e.property_id, e.uid) is null
       and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null
                          and d.lock_status = 'on_lock')
       and not public.door_code_kept_covers_v1(e.property_id, e.uid)
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  -- SAFEGUARDS (4): a later check-out the lock does not have yet, from 10 minutes after it was saved: every hour until the lock has it or the new end passes.
  -- Once the lock has it (or the code is gone), an unsent one is dropped. A check-out held for a recent use (pick 1) has its own alert
  -- (checkout_recent_use, once): never late_not_on_lock on top.
  update public.door_code_nudges n set claimed_at = '-infinity'
   where n.reason = 'late_not_on_lock' and n.sent_at is null and n.claimed_at > '-infinity'
     and not exists (select 1 from public.door_codes d where d.id::text = split_part(n.ref, ':', 1) and d.removed_at is null and d.lock_end_was is not null
                        and d.lock_status <> 'on_lock' and p_now < d.valid_to and d.co_hold_since is null);
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select 'late_not_on_lock', public.door_code_missing_ref_v1(d.id, d.ext_since) || ':h' || floor(extract(epoch from (p_now - d.ext_since - interval '10 minutes')) / 3600)::int,
           d.property_id, d.stay_uid, p_now
      from public.door_codes d
     where d.removed_at is null and d.lock_end_was is not null and d.lock_status <> 'on_lock' and d.missing_since is null and d.co_hold_since is null
       and p_now >= d.ext_since + interval '10 minutes' and p_now < d.valid_to
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  -- SAFEGUARDS (6): a code (or stay) skipped this pass for an error: once a day each
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select distinct on (x ->> 'id', x ->> 'stay_uid') 'tick_error', 'err:' || coalesce(x ->> 'id', md5(x ->> 'stay_uid')) || ':' || to_char(v_today, 'YYYYMMDD'),
           (x ->> 'property_id')::uuid, x ->> 'stay_uid', p_now
      from jsonb_array_elements(v_errors) x
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  with c as (
    update public.door_code_nudges n set claimed_at = p_now
     where n.sent_at is null and n.claimed_at <= p_now - interval '1 hour' and n.claimed_at > p_now - interval '1 day'
       and (cfg.lock_writes or n.reason <> 'airbnb_no_code')
    returning n.reason, n.ref, n.stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges || v_held,
    'reads', v_reads, 'adopt', v_adopt, 'verify', v_verify, 'uses', v_uses, 'errors', jsonb_array_length(v_errors), 'made', v_made);
end $$;

-- 4. Owner/admin read: door_codes_20270206's staff_door_code_v1 plus a stay whose booking is missing while its code is active (found through the stay's
--    cancelled calendar row, or its code when the row is gone), and on every owner/admin answer: missing_since, missing (the card's evidence and
--    information), hold (a held change), late (the late check-out buttons), last_used_at.
create or replace function public.staff_door_code_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason = 'stay_not_found' and c.manage then
    select * into c from public.door_code_caller_v1(p_stay_uid, true);
    if c.reason is null and not exists (select 1 from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid
                                                                          and x.removed_at is null and x.missing_since is not null) then
      return jsonb_build_object('ok', false, 'reason', 'stay_not_found');
    end if;
  end if;
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return public.door_code_read_v1(c.property_id, p_stay_uid, false); end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  return public.door_code_read_v1(c.property_id, p_stay_uid, true) || jsonb_build_object('missing_since', d.missing_since,
    'missing', case when d.missing_since is not null then public.door_code_missing_info_v1(d.id) end,
    'hold', case when d.hold_since is not null then public.door_code_hold_info_v1(d.id) end,
    'checkout', case when d.co_hold_since is not null then public.door_code_checkout_info_v1(d.id) end,
    'late', case when d.id is not null and d.missing_since is null then public.door_code_late_info_v1(c.property_id, p_stay_uid) end,
    'last_used_at', d.last_used_at);
end $$;

-- 5. Remove code (owner/admin): the code of a booking that dropped off the calendar or was cancelled, at any time (also during a stay; the app asks once),
--    or a check-out held for a recent use (the first of its four endings, owner 25 Dec 08:17).
--    The door-codes job deletes it from the lock on its next pass when lock_writes is on (lock_delete says so); a code never on the lock is wiped at once.
create or replace function public.staff_door_code_remove_v1(p_stay_uid text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid, true);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  if d.missing_since is null and d.co_hold_since is null then return jsonb_build_object('ok', false, 'reason', 'not_missing'); end if;
  -- a missing or cancelled booking: removed as cancelled. OWNER PICK 1, a check-out held for a recent use: removed now as ended (the stay is over).
  update public.door_codes x set removed_at = now(), removed_reason = case when d.missing_since is not null then 'cancelled' else 'ended' end,
         lock_status = case when x.ttlock_pwd_id is null then 'removed' else x.lock_status end,
         code = case when x.ttlock_pwd_id is null then null else x.code end
   where x.id = d.id;
  perform public.door_code_event_v1(d.id, 'removed', auth.uid(), case when d.missing_since is not null then '{"reason": "cancelled", "confirmed_by": "tap"}'::jsonb
                                                                      else '{"reason": "ended", "confirmed_by": "tap", "held": "checkout"}'::jsonb end);
  if d.missing_since is not null then perform public.door_code_missing_resolve_v1(d.id, d.missing_since); end if;
  if d.co_hold_since is not null then perform public.door_code_missing_resolve_v1(d.id, d.co_hold_since); end if;
  return jsonb_build_object('ok', true, 'on_lock', d.ttlock_pwd_id is not null,
                            'lock_delete', d.ttlock_pwd_id is not null and (select s.lock_writes from public.door_codes_settings_v1() s));
end $$;

-- Keep code (owner/admin): the booking is missing but the guest keeps the code (still staying, a glitch). The daily alert stops; the code ends at its end.
-- A check-out held for a recent use has no Keep (owner, 25 Dec 08:17: it ends by itself; Remove code is the one answer): not_missing when that is all.
create or replace function public.staff_door_code_keep_v1(p_stay_uid text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid, true);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  if d.missing_since is null then return jsonb_build_object('ok', false, 'reason', 'not_missing'); end if;
  if d.missing_answer_at is null then
    update public.door_codes x set missing_answer_at = now(), missing_answer_by = auth.uid() where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'missing_kept', auth.uid());
    perform public.door_code_missing_resolve_v1(d.id, d.missing_since);
  end if;
  return jsonb_build_object('ok', true, 'missing', public.door_code_missing_info_v1(d.id), 'checkout', public.door_code_checkout_info_v1(d.id));
end $$;

-- Apply or Keep a held change (owner/admin). Apply: the code takes the later start / earlier end the booking asks for (with lock_writes on, one change on
-- the lock; an end already passed ends the code on the next pass). Keep: the code keeps its window and the daily alert stops (a new change asks again).
create or replace function public.staff_door_code_hold_answer_v1(p_stay_uid text, p_apply boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_apply is null then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  if d.hold_since is null then return jsonb_build_object('ok', false, 'reason', 'no_hold'); end if;
  if p_apply then
    update public.door_codes x set valid_from = coalesce(d.hold_from, x.valid_from),
           valid_to = greatest(coalesce(d.hold_to, x.valid_to), coalesce(d.hold_from, x.valid_from) + interval '1 hour'),
           lock_status = case when x.lock_status = 'on_lock' then 'pending' else x.lock_status end,
           hold_from = null, hold_to = null, hold_since = null, hold_answer_at = null, hold_answer_by = null
     where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'window_applied', auth.uid(), jsonb_build_object('later_start', d.hold_from is not null, 'earlier_end', d.hold_to is not null));
  elsif d.hold_answer_at is null then
    update public.door_codes x set hold_answer_at = now(), hold_answer_by = auth.uid() where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'window_kept', auth.uid());
  end if;
  perform public.door_code_missing_resolve_v1(d.id, d.hold_since);
  return public.staff_door_code_v1(p_stay_uid);
end $$;

-- Late check-out (owner/admin): one tap, +1 or +2 hours on the stay's agreed check-out, saved through booking_times_set_v1 (the existing path: the
-- reason line, stay_time_changes, the fee rule of a direct stay). The door code follows on the next pass. Also up to 12 hours after the code ended
-- (it comes back). Refused as door_code_late_info_v1 says (not_started, ended, too_late, next_guest, missing, held), or with booking_times_set_v1's outcome.
create or replace function public.staff_door_code_late_v1(p_stay_uid text, p_hours integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; e record; li jsonb; o jsonb; v_t time; v_res jsonb; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_hours is null or p_hours not in (1, 2) then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  li := public.door_code_late_info_v1(c.property_id, p_stay_uid);
  if li is null then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  select x into o from jsonb_array_elements(li -> 'options') x where (x ->> 'hours')::int = p_hours;
  if (o ->> 'ok')::boolean is not true then return jsonb_build_object('ok', false, 'reason', o ->> 'why', 'next_at', li -> 'next_at'); end if;
  select ev.checkin_time, ev.checkout_time into e from public.calendar_events ev
   where ev.property_id = c.property_id and ev.uid = p_stay_uid and ev.status = 'confirmed' order by ev.checkin_date desc, ev.id limit 1;
  v_t := (o ->> 'to')::time;
  v_res := public.booking_times_set_v1(c.property_id, p_stay_uid, e.checkin_time, v_t, 'Late check-out +' || p_hours || ' h (door code card)',
                                       'dclate:' || md5(p_stay_uid || '|' || v_t::text || '|' || coalesce(e.checkout_time::text, '-')));
  if v_res ->> 'outcome' is distinct from 'saved' then
    return jsonb_build_object('ok', false, 'reason', 'not_saved', 'outcome', v_res ->> 'outcome');
  end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  perform public.door_code_event_v1(d.id, 'late_checkout', auth.uid(), jsonb_build_object('hours', p_hours, 'to', to_char(v_t, 'HH24:MI')));
  return public.staff_door_code_v1(p_stay_uid) || jsonb_build_object('saved_to', to_char(v_t, 'HH24:MI'));
end $$;

-- 6. Owner/admin: the codes kept for missing bookings, the held changes and the check-outs held for a recent use, for the Needs you rows and the confirm
--    cards (the stay of a missing booking is no longer on the calendar the app draws). {ok, stays: [missing info], changes: [hold info], checkouts: [checkout
--    info]}. Answered ones are listed too (kept_at set).
create or replace function public.staff_door_codes_missing_v1()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1();
begin
  if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if not (select s.enabled from public.door_codes_settings_v1() s) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  return jsonb_build_object('ok', true,
    'stays', coalesce((select jsonb_agg(public.door_code_missing_info_v1(d.id) order by d.valid_from, d.stay_uid)
                         from public.door_codes d
                        where d.removed_at is null and d.missing_since is not null and public.current_staff_authorized('read_operations', d.property_id)), '[]'::jsonb),
    'changes', coalesce((select jsonb_agg(public.door_code_hold_info_v1(d.id) order by d.valid_from, d.stay_uid)
                           from public.door_codes d
                          where d.removed_at is null and d.hold_since is not null and public.current_staff_authorized('read_operations', d.property_id)), '[]'::jsonb),
    -- OWNER PICK 1: the codes held at check-out for a recent use
    'checkouts', coalesce((select jsonb_agg(public.door_code_checkout_info_v1(d.id) order by d.co_hold_since, d.stay_uid)
                             from public.door_codes d
                            where d.removed_at is null and d.co_hold_since is not null and public.current_staff_authorized('read_operations', d.property_id)), '[]'::jsonb));
end $$;

-- 7. Server: door_codes_report_v3 = the code uses the job found in the lock records ({entries: [{id, at_ms}]}: one 'entry' event per use, never twice,
--    last_used_at) and then everything else to door_codes_report_v2. The job falls back to v2 while v3 is not applied.
create or replace function public.door_codes_report_v3(p_report jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare x jsonb; d public.door_codes%rowtype; v_at timestamptz; v_now timestamptz := now();
begin
  if jsonb_typeof(p_report) is distinct from 'object' then raise exception 'door codes report: an object is needed' using errcode = '22023'; end if;
  for x in select * from jsonb_array_elements(case when jsonb_typeof(p_report -> 'entries') = 'array' then p_report -> 'entries' else '[]'::jsonb end) limit 200 loop
    continue when coalesce(x ->> 'id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or coalesce(x ->> 'at_ms', '') !~ '^[0-9]{10,15}$';
    select * into d from public.door_codes c where c.id = (x ->> 'id')::uuid for update;
    continue when not found;
    v_at := to_timestamp((x ->> 'at_ms')::bigint / 1000.0);
    continue when v_at > v_now + interval '5 minutes' or v_at < d.valid_from - interval '1 hour' or v_at < v_now - interval '2 days';
    if not exists (select 1 from public.door_code_events e where e.door_code_id = d.id and e.kind = 'entry' and e.at = v_at) then
      insert into public.door_code_events (door_code_id, at, kind, detail) values (d.id, v_at, 'entry', '{"via": "passcode"}'::jsonb);
    end if;
    update public.door_codes c set last_used_at = greatest(coalesce(c.last_used_at, v_at), v_at) where c.id = d.id;
  end loop;
  return public.door_codes_report_v2(p_report - 'entries');
end $$;

-- 8. The human sensor (Home Assistant, later): one reading. p_property_id null = the lock's property. A reading older than the one stored, older than a day or
--    more than 5 minutes ahead is not stored. Returns {ok, stored} or {ok:false, reason}. Service role only. It never keeps or removes a code.
create or replace function public.home_presence_report_v1(p_property_id uuid, p_present boolean, p_seen_at timestamptz, p_source text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_prop uuid := public.door_lock_property_v1(p_property_id); v_n int;
begin
  if v_prop is null or not exists (select 1 from public.properties x where x.id = v_prop) then return jsonb_build_object('ok', false, 'reason', 'no_property'); end if;
  if p_present is null or p_seen_at is null or coalesce(p_source, '') !~ '^[a-z0-9_.:-]{1,60}$' then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  if p_seen_at > now() + interval '5 minutes' or p_seen_at < now() - interval '1 day' then return jsonb_build_object('ok', false, 'reason', 'bad_time'); end if;
  insert into public.home_presence as h (property_id, present, seen_at, source, updated_at) values (v_prop, p_present, p_seen_at, p_source, now())
  on conflict (property_id) do update set present = excluded.present, seen_at = excluded.seen_at, source = excluded.source, updated_at = now()
   where h.seen_at <= excluded.seen_at;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'stored', v_n = 1);
end $$;

-- Grants (stated in full: production default privileges open new functions to anon)
revoke all on function public.door_code_missing_facts_v1(uuid,text,timestamptz), public.door_code_missing_ref_v1(uuid,timestamptz),
  public.door_code_missing_resolve_v1(uuid,timestamptz), public.door_code_repeat_v1(text,uuid,timestamptz,uuid,text,timestamptz), public.door_code_first_v1(text),
  public.door_code_guest_in_v1(uuid,text), public.home_presence_state_v1(uuid,timestamptz), public.door_code_evidence_v1(uuid,timestamptz),
  public.door_code_missing_info_v1(uuid,timestamptz), public.door_code_hold_info_v1(uuid,timestamptz), public.door_code_new_uid_v1(uuid,text),
  public.door_code_late_info_v1(uuid,text,timestamptz), public.door_code_repeat_v2(text,uuid,timestamptz,uuid,text,timestamptz,interval,text),
  public.door_code_checkout_info_v1(uuid,timestamptz), public.door_code_checkout_cap_v1(uuid,text,timestamptz), public.door_code_kept_covers_v1(uuid,text),
  public.door_code_checkout_over_v1(uuid,text,timestamptz,timestamptz,timestamptz,timestamptz), public.door_code_checkout_end_v1(uuid,jsonb,timestamptz),
  public.door_codes_tick_v1(timestamptz), public.door_codes_report_v3(jsonb),
  public.home_presence_report_v1(uuid,boolean,timestamptz,text),
  public.staff_door_code_v1(text), public.staff_door_code_remove_v1(text), public.staff_door_code_keep_v1(text), public.staff_door_code_hold_answer_v1(text,boolean),
  public.staff_door_code_late_v1(text,integer), public.staff_door_codes_missing_v1()
  from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_v1(text), public.staff_door_code_remove_v1(text), public.staff_door_code_keep_v1(text),
  public.staff_door_code_hold_answer_v1(text,boolean), public.staff_door_code_late_v1(text,integer), public.staff_door_codes_missing_v1() to authenticated;
grant execute on function public.door_codes_tick_v1(timestamptz), public.door_codes_report_v3(jsonb), public.home_presence_report_v1(uuid,boolean,timestamptz,text) to service_role;

comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts. door_code_staff_read_20270206: a window set by hand is kept; adopt (lock_writes off). door_code_safeguards_20270206: no delete without an owner/admin (missing, cancelled), held changes, add before delete, late check-out, uses, per-row errors, no-code reminders; owner picks: a check-out held for a use in the last hour (up to 6 hours, ending by itself at checked out, room ready or the next guest in), Airbnb stays get their code.';
comment on function public.staff_door_code_v1(text) is 'door_codes_20270206: one stay''s door code for the caller''s role (owner/admin full; cleaner/supplies the test step only). door_code_safeguards_20270206: owner/admin also read a missing booking''s code, missing, hold, late, last_used_at.';
comment on function public.staff_door_code_remove_v1(text) is 'door_code_safeguards_20270206: owner/admin Remove code for a missing or cancelled booking, or a check-out held for a recent use (the app asks once; the hold also ends by itself). lock_delete: the job deletes it from the lock.';
comment on function public.staff_door_code_keep_v1(text) is 'door_code_safeguards_20270206: owner/admin Keep code for a missing or cancelled booking (the daily alert stops, the code ends at its end). A check-out held for a recent use has no Keep (not_missing): it ends by itself or by Remove code.';
comment on function public.staff_door_code_hold_answer_v1(text,boolean) is 'door_code_safeguards_20270206: owner/admin Apply (true) or Keep (false) a held change that would start a started code later or end it earlier.';
comment on function public.staff_door_code_late_v1(text,integer) is 'door_code_safeguards_20270206: owner/admin late check-out +1 or +2 hours through booking_times_set_v1; the door code follows (also up to 12 hours after it ended).';
comment on function public.staff_door_codes_missing_v1() is 'door_code_safeguards_20270206: owner/admin, the kept codes of missing bookings and the held changes, with checked in, last code use and the sensor.';
comment on function public.door_codes_report_v3(jsonb) is 'door_code_safeguards_20270206: the code uses from the lock records (entry events, last_used_at; no digits), then door_codes_report_v2 (service role).';
comment on function public.home_presence_report_v1(uuid,boolean,timestamptz,text) is 'door_code_safeguards_20270206: one human presence reading (Home Assistant later; service role). Information for owner/admin only; it never acts on a code.';
