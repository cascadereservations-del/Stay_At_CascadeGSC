-- door_lock_codes_20270206: smart door code handling, release 1 (reads only; NOTHING is written to the lock).
-- Owner, 25 Dec 2026 Manila: "Typed the passcode manually, it still reuires test? All it should do is just verify using the api if its the same with what was
-- registered.. If ifs registered or not, for history ifnits was use? Make the smart door code handling smart"; 10:42 "What's in the lock is superior than any
-- list"; 10:43 "Therefore any list or code in the lock should be the primary to registered, edited and referred". Plan: smart-codes/PLAN-v2.md sections 2 to 7.
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_lock_codes.sql (refuses while lock_writes is true). pgTAP: supabase/tests/database/door_lock_codes.sql.
--
-- WHAT IT ADDS (expand only: new tables, new nullable columns, new functions; five functions replaced, their bodies plus the marked DOOR LOCK CODES parts)
--   1. THE LOCK IS THE RECORD. door_lock_codes: a copy of the lock's passcode list (TTLock listKeyboardPwd, every page), one row per lock entry id: name,
--      TTLock type, start, end (null = no end date), seen_at, gone_at, kind (house | guest | unsorted), stay_uid. The digits are stored ONLY for an entry tied
--      to a stay (kind guest); house and unsorted entries keep id, name and type only. Written only by door_codes_report_v4 (the door-codes job's read) and
--      the owner/admin taps below. A failed read, a partial read or a list over 500 changes nothing (the state reads "couldn't check", never "not on the lock").
--   2. HOUSE LIST, BY LOCK ENTRY ID. Door settings lists every no-end entry once ("Which of these are house codes?"); an owner/admin ticks and saves
--      (staff_door_lock_house_v1; door_lock_status.house_confirmed_at). Renaming an entry on the lock changes nothing; no name is written in code. A house entry
--      is never tied to a guest. A new no-end entry later arrives as unsorted.
--   3. A TYPED CODE LINKS BY DIGITS, timed OR no end (staff_door_code_set_v2): it is checked against a fresh read of the list (the card shows "Checking the
--      lock..."), then: one entry, not house, not another stay's: linked at once (no keypad test, no name needed); a house entry: refused, nothing saved; another
--      current or coming stay's: refused ("That's Guest B's code"); a no-end unsorted entry before the house list is confirmed: one question ("This lock code has
--      no end date. Is it Guest A's?"); two entries, or a past stay's leftover: to an admin, nothing linked; not in the list: saved, "Not in the lock's list".
--      A code recorded in the app that is not linked yet links the same way at the next read ("Add it in the TTLock app; the app will pick it up").
--   4. ONE STATE PER CODE (door_lock_view_v1): on the lock, no end date, lock times differ, checked out and still opens, not in the list, needs you, updated from
--      the lock, couldn't check, suggested; "checked <time>"; gateway offline shown. "Waiting for the lock test" is gone; the keypad test stays optional.
--   5. READS: the list hourly on the existing pass, every 15 minutes while a code with check-in within 48 h (or a guest staying) is not in the list, and on
--      demand (staff_door_code_check_v1: typing, "Check the lock", or an owner/admin card whose last read is over 60 minutes old), one wake per 2 minutes and 40
--      a day. A TTLock sign-in cache (door_lock_token, service role only) saves a sign-in on every run.
--   6. NEVER GUESS: no automatic takeover by name in release 1. An unlinked entry whose name holds one stay's first name (one stay within 30 days, one entry)
--      shows "Looks like Guest A's · Link" (staff_door_lock_link_v1, one tap). A linked entry whose digits change on the lock: a code not sent takes the lock's
--      digits (event taken_from_lock); a code already sent is never swapped by the app (lock_code_unclear: "The lock has another code for Guest A than the one
--      sent", an admin picks). An entry that disappears: the code reads "Not in the lock's list"; nothing is removed in the app without an admin; the same
--      digits re-added under a new id for the same stay relink (event linked, relink).
--   7. THE CLOCK DOES NOT END A CODE WHOSE LOCK ENTRY STILL OPENS THE DOOR (door_codes_tick_v1, marked). After check-out (and after the 6-hour hold has run
--      its course) such an entry raises lock_code_still_open. Alerts (owner/admin, once, then daily while true): lock_code_no_end, lock_code_still_open,
--      lock_code_unclear, lock_code_leftover.
--   8. HISTORY keyed off the link: one records read on link (from the day before check-in, up to 3 pages, passcode opens only), then the hourly read.
--   9. SEND only from a read under 60 minutes old and only for a code on the lock (staff_door_code_sent_v1, marked); "To send" only before check-in.
--   10. CLEANER (current and next guest, view only; door_code_peek_at_v1, marked): the digits with "On the lock", or "Not in the lock's list, tell admin".
-- Replaced (bodies of door_code_safeguards_20270206 / door_codes_20270206 / door_code_staff_read_20270206 plus the marked parts): door_codes_tick_v1,
--   staff_door_code_v1, staff_door_code_sent_v1, door_code_peek_at_v1. New: door_codes_report_v4 (then v3), door_lock_token_v1 / _put_v1 (service role);
--   staff_door_code_set_v2, staff_door_code_check_v1, staff_door_lock_codes_v1, staff_door_lock_link_v1, staff_door_lock_house_v1 (owner/admin).
-- Roles only (owner, admin manage; cleaner views), never names. lock_writes stays false: nothing here writes to TTLock.

do $g$
declare r text;
begin
  foreach r in array array['public.door_codes_tick_v1(timestamptz)', 'public.door_codes_report_v3(jsonb)', 'public.door_code_caller_v1(text,boolean)',
                           'public.door_code_read_v1(uuid,text,boolean)', 'public.door_code_stay_v1(uuid,text)', 'public.door_code_put_v1(uuid,text,text,text,text,uuid,text)',
                           'public.door_code_event_v1(uuid,text,uuid,jsonb)', 'public.door_codes_settings_v1()', 'public.door_lock_property_v1(uuid)',
                           'public.door_lock_reads_v1(uuid,timestamptz)', 'public.door_code_weak_v1(text)', 'public.door_code_in_use_v1(uuid,text,text)',
                           'public.door_code_window_v1(uuid,text,timestamptz)', 'public.door_code_proposed_v1(uuid,text,integer)', 'public.door_code_peek_at_v1(text,timestamp)',
                           'public.door_code_missing_info_v1(uuid,timestamptz)', 'public.door_code_checkout_over_v1(uuid,text,timestamptz,timestamptz,timestamptz,timestamptz)',
                           'public.staff_door_code_late_v1(text,integer)', 'public.r5_caller_role_v1()', 'public._stay_house_time_v1(text)', 'public.manila_today()'] loop
    if to_regprocedure(r) is null then raise exception 'door lock codes: % is missing (apply door_code_safeguards_20270206 first)', r using errcode = '55000'; end if;
  end loop;
  if to_regclass('public.door_codes') is null or to_regclass('public.door_lock_status') is null or to_regclass('public.door_code_nudges') is null then
    raise exception 'door lock codes: a door code table is missing' using errcode = '55000';
  end if;
  -- reads only: this release goes in while the lock-writes switch is off
  if (select s.lock_writes from public.door_codes_settings_v1() s) then
    raise exception 'door lock codes: lock_writes is on; apply this with lock_writes off' using errcode = '55000';
  end if;
end $g$;

-- 1. Tables ---------------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.door_lock_codes (
  property_id   uuid not null references public.properties(id),
  pwd_id        bigint not null check (pwd_id > 0),                     -- TTLock keyboardPwdId: the entry's identity (a rename on the lock keeps it)
  name          text not null default '' check (char_length(name) <= 100),
  pwd_type      integer,                                                -- TTLock keyboardPwdType (2 permanent, 3 timed, others)
  start_at      timestamptz,                                            -- null = none given
  end_at        timestamptz,                                            -- null = no end date (permanent)
  kind          text not null default 'unsorted' check (kind in ('house', 'guest', 'unsorted')),
  stay_uid      text check (char_length(stay_uid) between 1 and 200),
  digits        text check (digits ~ '^[0-9]{4,9}$'),                   -- ONLY for an entry tied to a stay
  linked_how    text check (linked_how in ('typed', 'admin', 'name_dates', 'lock')),
  linked_at     timestamptz,
  first_seen_at timestamptz not null default now(),
  seen_at       timestamptz not null default now(),                     -- the last full read that listed it
  gone_at       timestamptz,                                            -- the first full read that no longer listed it; null = on the lock
  house_at      timestamptz,
  house_by      uuid,
  primary key (property_id, pwd_id),
  constraint door_lock_codes_digits_only_guest check (digits is null or kind = 'guest'),
  constraint door_lock_codes_guest_has_stay check ((kind = 'guest') = (stay_uid is not null))
);
alter table public.door_lock_codes enable row level security;
revoke all on public.door_lock_codes from public, anon, authenticated, service_role;
comment on table public.door_lock_codes is
  'door_lock_codes_20270206: the lock''s passcode list as last read (the lock is the record). Digits only for an entry tied to a stay (kind guest). Written by door_codes_report_v4 and the owner/admin taps; read through the staff_door_* functions. RLS on, no policy.';

-- A typed code waiting for the lock read (one per stay): checked by digits at the next read, then answered and its digits wiped. Nothing is saved before.
create table if not exists public.door_code_typed (
  property_id uuid not null references public.properties(id),
  stay_uid    text not null check (char_length(stay_uid) between 1 and 200),
  digits      text check (digits ~ '^[0-9]{4,9}$'),                     -- wiped once answered ('ask' keeps it until the question is answered)
  by_user     uuid,
  at          timestamptz not null default now(),
  answer      text check (answer in ('linked', 'saved', 'house', 'other', 'unclear', 'leftover', 'ask', 'weak', 'in_use', 'ended')),
  answered_at timestamptz,
  pwd_id      bigint,                                                  -- 'ask': the no-end entry asked about
  other_first text check (char_length(other_first) <= 20),             -- 'other': the other stay's first name
  primary key (property_id, stay_uid),
  constraint door_code_typed_digits_until_answered check (digits is null or answer is null or answer = 'ask')
);
alter table public.door_code_typed enable row level security;
revoke all on public.door_code_typed from public, anon, authenticated, service_role;
comment on table public.door_code_typed is 'door_lock_codes_20270206: an owner/admin''s typed code waiting for the lock read (one per stay). Digits wiped once answered. RLS on, no policy.';

-- The TTLock sign-in cache (one row). Service role through door_lock_token_v1 / door_lock_token_put_v1 only; never returned to a person, never logged.
create table if not exists public.door_lock_token (
  id         integer primary key default 1 check (id = 1),
  token      text check (char_length(token) between 8 and 400),
  expires_at timestamptz,
  updated_at timestamptz not null default now()
);
alter table public.door_lock_token enable row level security;
revoke all on public.door_lock_token from public, anon, authenticated, service_role;
comment on table public.door_lock_token is 'door_lock_codes_20270206: the TTLock access token the door-codes job reuses until a day before it expires (saves a sign-in every run). RLS on, no policy.';

alter table public.door_lock_status
  add column if not exists list_read_at       timestamptz,               -- the last full, good read of the passcode list
  add column if not exists list_tried_at      timestamptz,               -- the last attempt (good or not)
  add column if not exists list_n             integer check (list_n between 0 and 500),
  add column if not exists check_requested_at timestamptz,               -- "Check the lock", a typed code or a stale card asked for a read
  add column if not exists wake_at            timestamptz,
  add column if not exists wake_day           date,
  add column if not exists wake_n             integer check (wake_n >= 0),
  add column if not exists house_confirmed_at timestamptz,
  add column if not exists house_confirmed_by uuid,
  add column if not exists list_empty_at      timestamptz;               -- review fix: an empty list right after one with entries is not believed at once

alter table public.door_codes
  add column if not exists lock_check      text check (lock_check in ('linked', 'not_found', 'unclear', 'house', 'other', 'ask', 'differs_sent')),
  add column if not exists lock_checked_at timestamptz,
  add column if not exists lock_from       timestamptz,
  add column if not exists lock_to         timestamptz,
  add column if not exists first_used_at   timestamptz,
  add column if not exists linked_how      text check (linked_how in ('typed', 'admin', 'name_dates', 'lock')),
  add column if not exists linked_at       timestamptz,
  add column if not exists uses_read_at    timestamptz,
  add column if not exists lock_ask_pwd    bigint;
comment on column public.door_codes.lock_check is 'door_lock_codes_20270206: what the last lock read said of this code (linked, not_found, unclear, house, other, ask, differs_sent). Null = not read yet.';
comment on column public.door_codes.lock_from is 'door_lock_codes_20270206: the linked lock entry''s own start, as the lock has it (the stay''s window stays the "should be").';
comment on column public.door_codes.lock_to is 'door_lock_codes_20270206: the linked lock entry''s own end; null with a link = no end date.';
comment on column public.door_codes.linked_how is 'door_lock_codes_20270206: how the code was tied to its lock entry: typed (digits), admin (Link tap), name_dates (later), lock (digits taken from the lock).';
comment on column public.door_codes.uses_read_at is 'door_lock_codes_20270206: the one records read made when the code was linked (its use history back to the day before check-in).';

alter table public.door_code_nudges drop constraint if exists door_code_nudges_reason_check;
alter table public.door_code_nudges add constraint door_code_nudges_reason_check check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed',
  'test_failed', 'code_clash', 'battery_low', 'lock_unreachable', 'lock_back', 'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h',
  'no_code_today', 'tick_error', 'checkout_recent_use', 'lock_code_no_end', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_leftover',
  'lock_code_missing', 'lock_code_ends_early'));
alter table public.door_code_events drop constraint if exists door_code_events_kind_check;
alter table public.door_code_events add constraint door_code_events_kind_check check (kind in ('set', 'changed', 'dates_moved', 'on_lock', 'lock_failed', 'test_started',
  'tested', 'test_failed', 'sent', 'unsent', 'removed', 'entry', 'start_moved', 'allowed_early', 'booking_missing', 'booking_back', 'missing_kept', 'window_held',
  'window_kept', 'window_applied', 'late_checkout', 'moved_uid', 'checkout_held', 'linked', 'lock_gone', 'taken_from_lock'));

-- 2. Helpers (internal, no client grant) ---------------------------------------------------------------------------------------------------------------------
-- The stay's check-in and check-out moments (its own times, else the house times) and first name; confirmed stays only.
create or replace function public.door_lock_stay_at_v1(p_property_id uuid, p_uid text, out checkin_at timestamptz, out checkout_at timestamptz, out first_name text)
language plpgsql stable security definer set search_path = '' as $$
declare s record;
begin
  select * into s from public.door_code_stay_v1(p_property_id, p_uid);
  if s.id is null then return; end if;
  checkin_at := (s.checkin_date + coalesce(s.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila';
  checkout_at := (s.checkout_date + coalesce(s.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila';
  first_name := s.first_name;
end $$;

-- A lock entry still opens the door: listed at the last read (not gone) and no end, or an end still ahead.
create or replace function public.door_lock_opens_v1(p_property_id uuid, p_pwd_id bigint, p_now timestamptz default now())
returns boolean language sql stable security definer set search_path = '' as $$
  select p_pwd_id is not null and exists (select 1 from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = p_pwd_id
                                            and c.gone_at is null and (c.end_at is null or c.end_at > p_now));
$$;

-- An entry the app never changes or deletes on its own (house, unsorted, or no end date). The lock-writes job list leaves them out (release 1 writes nothing;
-- this guards the later write path too).
create or replace function public.door_lock_protected_v1(p_property_id uuid, p_pwd_id bigint)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_pwd_id is not null and exists (select 1 from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = p_pwd_id
                                            and (c.kind <> 'guest' or c.end_at is null));
$$;

-- A lock entry's name holds this first name as a whole word (case ignored). "Guest" and one letter never match.
create or replace function public.door_lock_name_has_v1(p_name text, p_first text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(char_length(btrim(p_first)) >= 2 and lower(btrim(p_first)) <> 'guest'
                  and lower(coalesce(p_name, '')) ~ ('(^|[^[:alpha:]])' || regexp_replace(lower(btrim(p_first)), '([^[:alnum:]])', '\\\1', 'g') || '($|[^[:alpha:]])'),
                  false);
$$;

-- The list read as one object: {read_at, tried_at, failed (the last attempt did not read the whole list), never (no good read yet), gateway_offline,
-- house_confirmed_at, checking (a read was asked for in the last 2 minutes and has not run yet)}.
create or replace function public.door_lock_read_state_v1(p_property_id uuid, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('read_at', s.list_read_at, 'tried_at', s.list_tried_at,
           'failed', s.list_tried_at is not null and (s.list_read_at is null or s.list_tried_at > s.list_read_at),
           'never', s.list_read_at is null, 'gateway_offline', s.gateway_online is false, 'house_confirmed_at', s.house_confirmed_at,
           'checking', s.check_requested_at is not null and s.check_requested_at > p_now - interval '2 minutes'
                       and (s.list_tried_at is null or s.check_requested_at > s.list_tried_at))
    from (select 1) one left join public.door_lock_status s on s.property_id = p_property_id;
$$;

-- The link suggestion for a stay (no automatic takeover in release 1): an unlinked, not-house entry that still opens, whose name holds this stay's first name,
-- when exactly one stay within 30 days matches that entry and exactly one such entry matches this stay. {pwd_id, name, start_at, end_at} or null.
create or replace function public.door_lock_suggest_v1(p_property_id uuid, p_uid text, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path = '' as $$
  with st as (
    select e.uid, (select s.first_name from public.door_code_stay_v1(e.property_id, e.uid) s) as first
      from public.calendar_events e
     where e.property_id = p_property_id and e.status = 'confirmed'
       and e.checkout_date >= (p_now at time zone 'Asia/Manila')::date and e.checkin_date <= (p_now at time zone 'Asia/Manila')::date + 30
     group by e.property_id, e.uid),
  m as (
    select c.pwd_id, c.name, c.start_at, c.end_at, st.uid
      from public.door_lock_codes c join st on public.door_lock_name_has_v1(c.name, st.first)
     where c.property_id = p_property_id and c.kind = 'unsorted' and c.gone_at is null and (c.end_at is null or c.end_at > p_now)
       and not exists (select 1 from public.door_codes d where d.property_id = c.property_id and d.ttlock_pwd_id = c.pwd_id and d.removed_at is null)),
  one_stay as (select pwd_id from m group by pwd_id having count(distinct uid) = 1),
  mine as (select m.* from m join one_stay o using (pwd_id) where m.uid = p_uid)
  select case when (select count(*) from mine) = 1
               and not exists (select 1 from public.door_codes d where d.property_id = p_property_id and d.stay_uid = p_uid and d.removed_at is null
                                  and d.ttlock_pwd_id is not null)
              then (select jsonb_build_object('pwd_id', pwd_id, 'name', name, 'start_at', start_at, 'end_at', end_at) from mine) end;
$$;

-- One alert claim (once; a daily one carries the Manila day in its ref). Returns {reason, ref, stay_uid} or null when already claimed.
create or replace function public.door_lock_claim_v1(p_reason text, p_ref text, p_property_id uuid, p_stay_uid text, p_now timestamptz)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v jsonb;
begin
  insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values (p_reason, left(p_ref, 260), p_property_id, p_stay_uid, p_now)
  on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v;
  return v;
end $$;

-- Tie a stay's code to its lock entry (typed digits, an admin's Link tap, or the lock's own digits). Never writes to the lock and never deletes anything there:
-- the stay's active code with the same digits is linked in place; otherwise a new code row with the lock's digits replaces it (door_code_put_v1: changed, and
-- Sent goes back off) and the replaced row is detached from its lock entry and its digits wiped (review fix: no lock delete can ever come from it, and
-- no old digits linger). Returns the code id.
create or replace function public.door_code_link_put_v1(p_property_id uuid, p_uid text, p_pwd_id bigint, p_digits text, p_how text, p_by uuid, p_now timestamptz default now())
returns uuid language plpgsql volatile security definer set search_path = '' as $$
declare e public.door_lock_codes%rowtype; old public.door_codes%rowtype; v_id uuid; v_relink boolean;
begin
  if p_digits is null or p_digits !~ '^[0-9]{4,9}$' then raise exception 'door lock codes: digits needed to link' using errcode = '22023'; end if;
  select * into e from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = p_pwd_id for update;
  if not found or e.kind = 'house' then raise exception 'door lock codes: no such guest entry' using errcode = '22023'; end if;
  select * into old from public.door_codes d where d.property_id = p_property_id and d.stay_uid = p_uid and d.removed_at is null for update;
  v_relink := old.linked_how is not null;
  if old.id is not null and old.code = p_digits then
    v_id := old.id;
  else
    v_id := public.door_code_put_v1(p_property_id, p_uid, p_digits, 'custom', null, p_by, 'changed');
    if old.id is not null and old.id <> v_id then
      update public.door_codes d set ttlock_pwd_id = null, lock_status = 'removed', code = null where d.id = old.id;
    end if;
    if p_how = 'lock' and old.id is not null then
      perform public.door_code_event_v1(v_id, 'taken_from_lock', null, jsonb_build_object('from', old.id));
    end if;
  end if;
  update public.door_codes d set ttlock_pwd_id = p_pwd_id, lock_status = 'on_lock', lock_error = null, on_lock_at = coalesce(d.on_lock_at, p_now),
         linked_how = p_how, linked_at = p_now, lock_check = 'linked', lock_checked_at = p_now, lock_from = e.start_at, lock_to = e.end_at, lock_ask_pwd = null,
         uses_read_at = case when old.id is not null and old.id = d.id and old.ttlock_pwd_id is not distinct from p_pwd_id then d.uses_read_at end
   where d.id = v_id;
  perform public.door_code_event_v1(v_id, 'linked', p_by, jsonb_build_object('how', p_how, 'relink', v_relink, 'no_end', e.end_at is null));
  update public.door_lock_codes c set kind = 'guest', stay_uid = p_uid, digits = p_digits, linked_how = p_how, linked_at = p_now
   where c.property_id = p_property_id and c.pwd_id = p_pwd_id;
  return v_id;
end $$;

-- Ask for a lock read now (typing, "Check the lock", a stale card): wakes the door-codes job once per 2 minutes, 40 times a Manila day. Without pg_net
-- (a rehearsal copy) the request waits for the next 5-minute pass, which reads the list when one was asked for. {checking, waked, reason}.
create or replace function public.door_lock_check_request_v1(p_property_id uuid, p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare s public.door_lock_status%rowtype; v_today date := (p_now at time zone 'Asia/Manila')::date; v_n int; v_woke boolean := false;
begin
  insert into public.door_lock_status (property_id) values (p_property_id) on conflict (property_id) do nothing;
  select * into s from public.door_lock_status x where x.property_id = p_property_id for update;
  v_n := case when s.wake_day = v_today then coalesce(s.wake_n, 0) else 0 end;
  if s.check_requested_at is not null and (s.list_tried_at is null or s.check_requested_at > s.list_tried_at) and s.check_requested_at > p_now - interval '2 minutes' then
    return jsonb_build_object('checking', true, 'waked', false, 'reason', 'already_asked');
  end if;
  if s.wake_at is not null and s.wake_at > p_now - interval '2 minutes' then
    return jsonb_build_object('checking', false, 'waked', false, 'reason', 'rate_limited', 'next_at', s.wake_at + interval '2 minutes');
  end if;
  if v_n >= 40 then return jsonb_build_object('checking', false, 'waked', false, 'reason', 'daily_limit'); end if;
  update public.door_lock_status x set check_requested_at = p_now, wake_at = p_now, wake_day = v_today, wake_n = v_n + 1 where x.property_id = p_property_id;
  -- the same call and secret as the pg_cron job door-codes-5m (20270206000100); absent from rehearsal copies
  if to_regnamespace('net') is not null and to_regclass('vault.decrypted_secrets') is not null then
    begin
      execute $w$select net.http_post(url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes',
                   headers := jsonb_build_object('Content-Type', 'application/json',
                     'x-cascade-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')),
                   body := '{}'::jsonb, timeout_milliseconds := 60000)$w$;
      v_woke := true;
    exception when others then v_woke := false;   -- the 5-minute pass still reads the list (check_requested_at)
    end;
  end if;
  return jsonb_build_object('checking', true, 'waked', v_woke);
end $$;

-- Whether this pass reads the passcode list: never read; a read asked for; a typed code waiting; hourly; every 15 minutes while a code for a check-in within
-- 48 hours (or a guest staying) is not in the list; 10 minutes after a failed read while the last try failed (review fix).
create or replace function public.door_lock_list_due_v1(p_property_id uuid, p_now timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select s.list_tried_at is null
      or (s.check_requested_at is not null and s.check_requested_at > s.list_tried_at)
      or exists (select 1 from public.door_code_typed t where t.property_id = p_property_id and t.answer is null and t.digits is not null)
      or s.list_tried_at <= p_now - interval '55 minutes'
      or ((s.list_read_at is null or s.list_tried_at > s.list_read_at) and s.list_tried_at <= p_now - interval '9 minutes')
      or (s.list_tried_at <= p_now - interval '14 minutes'
          and exists (select 1 from public.door_codes d cross join lateral public.door_lock_stay_at_v1(d.property_id, d.stay_uid) st
                       where d.property_id = p_property_id and d.removed_at is null and d.ttlock_pwd_id is null and d.lock_check is distinct from 'linked'
                         and st.checkin_at is not null and st.checkin_at <= p_now + interval '48 hours' and st.checkout_at > p_now))
    from (select 1) one left join public.door_lock_status s on s.property_id = p_property_id;
$$;

-- The use line: {n, first_at, last_at} from the code's 'entry' history (the lock records; no digits).
create or replace function public.door_code_uses_v1(p_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('n', count(*)::int, 'first_at', min(e.at), 'last_at', max(e.at)) from public.door_code_events e where e.door_code_id = p_id and e.kind = 'entry';
$$;

-- ONE STATE PER CODE (PLAN-v2 section 4). {state, checked_at, last_seen_at, lock_from, lock_to, end_vs ('before'|'after'), start_late, amber, delete_after,
-- first, gateway_offline, checking, uses, suggestion (a Link offer), proposed (digits not on the lock), ask {pwd_id, name}, other_first, entry_name, no_end,
-- pwd_id (the linked entry's TTLock id, for "Use the lock's code")}.
-- state: on_lock | no_end | window_differs | ended_on_lock | still_open | not_found | unclear | differs_sent | taken_over | couldnt_check | suggested |
--        suggested_link | ask | house | other | checking. ended_on_lock (review fix): the entry is still listed but its lock end has passed before check-out.
create or replace function public.door_lock_view_v1(p_property_id uuid, p_uid text, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; e public.door_lock_codes%rowtype; st record; rs jsonb; v_state text; v_amber boolean := false; v_end_vs text;
        v_start_late boolean := false; v_sugg jsonb; v_prop text; t public.door_code_typed%rowtype; v_ask jsonb; v_other text;
begin
  select * into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_uid and x.removed_at is null;
  select * into st from public.door_lock_stay_at_v1(p_property_id, p_uid);
  rs := public.door_lock_read_state_v1(p_property_id, p_now);
  select * into t from public.door_code_typed x where x.property_id = p_property_id and x.stay_uid = p_uid;
  if d.ttlock_pwd_id is not null then
    select * into e from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = d.ttlock_pwd_id;
  end if;

  if d.id is null then
    v_sugg := public.door_lock_suggest_v1(p_property_id, p_uid, p_now);
    if t.answer = 'ask' then v_state := 'ask';
    elsif t.answer is null and t.digits is not null then v_state := 'checking';
    elsif v_sugg is not null then v_state := 'suggested_link';
    else
      select x.code into v_prop from public.door_code_proposed_v1(p_property_id, p_uid) x;
      v_state := case when v_prop is not null then 'suggested' end;
    end if;
  elsif (rs ->> 'failed')::boolean or (rs ->> 'never')::boolean then v_state := 'couldnt_check';
  elsif d.lock_check = 'differs_sent' then v_state := 'differs_sent';
  elsif d.lock_check in ('unclear', 'house', 'other', 'ask') then v_state := d.lock_check;
  elsif d.ttlock_pwd_id is not null and e.pwd_id is not null and e.gone_at is null then
    if st.checkout_at is not null and p_now >= st.checkout_at and (d.co_hold_since is null or p_now >= d.co_hold_to)
       and (e.end_at is null or e.end_at > p_now) then v_state := 'still_open';
    elsif e.end_at is null then v_state := 'no_end'; v_amber := true;
    elsif e.end_at <= p_now and st.checkout_at is not null and p_now < st.checkout_at then v_state := 'ended_on_lock'; v_amber := true;
    elsif st.checkout_at is not null and (abs(extract(epoch from e.end_at - d.valid_to)) >= 3600 or (e.start_at is not null and e.start_at >= st.checkin_at + interval '1 hour')) then
      v_state := 'window_differs';
      if abs(extract(epoch from e.end_at - d.valid_to)) >= 3600 then v_end_vs := case when e.end_at < d.valid_to then 'before' else 'after' end; end if;
      v_start_late := e.start_at is not null and e.start_at >= st.checkin_at + interval '1 hour';
      v_amber := true;
    elsif d.linked_how = 'lock' and d.sent_at is null then v_state := 'taken_over';
    else v_state := 'on_lock';
    end if;
  elsif d.ttlock_pwd_id is null and d.kind = 'generated' and d.lock_check is distinct from 'not_found' and d.linked_how is null then
    v_state := 'suggested';   -- the app's own proposal (a direct stay's or an Airbnb stay's generated code): not on the lock
  else
    v_state := 'not_found';
    v_amber := st.checkin_at is not null and p_now >= st.checkin_at - interval '24 hours' and (st.checkout_at is null or p_now < st.checkout_at);
  end if;
  if d.id is not null and d.lock_check = 'ask' and d.lock_ask_pwd is not null then
    select jsonb_build_object('pwd_id', c.pwd_id, 'name', c.name) into v_ask from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = d.lock_ask_pwd;
  elsif t.answer = 'ask' then
    select jsonb_build_object('pwd_id', c.pwd_id, 'name', c.name) into v_ask from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = t.pwd_id;
  end if;
  if v_state = 'other' then
    select (select s.first_name from public.door_code_stay_v1(p_property_id, c.stay_uid) s) into v_other
      from public.door_lock_codes c where c.property_id = p_property_id and c.digits = d.code and c.kind = 'guest' and c.stay_uid <> p_uid limit 1;
  end if;
  return jsonb_strip_nulls(jsonb_build_object('state', v_state, 'checked_at', rs -> 'read_at', 'last_seen_at', case when e.pwd_id is not null then e.seen_at end,
    'pwd_id', e.pwd_id,
    'lock_from', case when e.pwd_id is not null then e.start_at end, 'lock_to', case when e.pwd_id is not null then e.end_at end,
    'no_end', case when e.pwd_id is not null then e.end_at is null end, 'entry_name', e.name,
    'end_vs', v_end_vs, 'start_late', case when v_start_late then true end, 'amber', v_amber,
    'delete_after', case when v_state in ('no_end', 'still_open') then st.checkout_at end, 'first', st.first_name,
    'gateway_offline', case when (rs -> 'gateway_offline') = 'true'::jsonb then true end,
    'checking', case when (rs -> 'checking') = 'true'::jsonb or v_state = 'checking' then true end,
    'uses', case when d.id is not null then public.door_code_uses_v1(d.id) end,
    'suggestion', v_sugg, 'proposed', case when v_state = 'suggested' then coalesce(case when d.kind = 'generated' and d.ttlock_pwd_id is null then d.code end, v_prop) end,
    'ask', v_ask, 'other_first', v_other,
    'house_confirmed', (rs ->> 'house_confirmed_at') is not null));
end $$;

-- What a typed code came to (the card's line right after Save): {answer, at, other_first} for the last 15 minutes, or waiting {answer: null, at}.
create or replace function public.door_code_typed_view_v1(p_property_id uuid, p_uid text, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object('answer', t.answer, 'at', t.at, 'answered_at', t.answered_at, 'other_first', t.other_first, 'waiting', t.answer is null))
    from public.door_code_typed t
   where t.property_id = p_property_id and t.stay_uid = p_uid and (t.answer is null or t.answer = 'ask' or t.answered_at > p_now - interval '15 minutes');
$$;

-- Send: {due (not sent and before check-in), can (on the lock and the read under 60 minutes old), using (after check-in, a use seen since check-in), stale}.
-- Review fix: lock times that differ count as on the lock only while the entry's end is ahead (or none) and it has started or starts by check-in.
create or replace function public.door_code_send_view_v1(p_property_id uuid, p_uid text, p_lock jsonb, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; st record; v_on boolean; v_fresh boolean;
begin
  select * into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_uid and x.removed_at is null;
  if d.id is null then return null; end if;
  select * into st from public.door_lock_stay_at_v1(p_property_id, p_uid);
  v_on := p_lock ->> 'state' in ('on_lock', 'no_end', 'taken_over')
          or (p_lock ->> 'state' = 'window_differs' and ((p_lock ->> 'lock_to') is null or (p_lock ->> 'lock_to')::timestamptz > p_now)
              and ((p_lock ->> 'lock_from') is null or (p_lock ->> 'lock_from')::timestamptz <= p_now
                   or (st.checkin_at is not null and (p_lock ->> 'lock_from')::timestamptz <= st.checkin_at)));
  v_fresh := (p_lock ->> 'checked_at') is not null and (p_lock ->> 'checked_at')::timestamptz > p_now - interval '60 minutes';
  return jsonb_build_object('due', d.sent_at is null and st.checkin_at is not null and p_now < st.checkin_at,
    'can', v_on and v_fresh and d.sent_at is null, 'on_lock', v_on, 'stale', v_on and not v_fresh,
    'using', st.checkin_at is not null and p_now >= st.checkin_at
             and exists (select 1 from public.door_code_events e where e.door_code_id = d.id and e.kind = 'entry' and e.at >= st.checkin_at - interval '1 hour'));
end $$;

-- The entries of a list read, checked: [{id, name, type, start_ms, end_ms, code}] -> rows. Null on anything malformed (the read is then treated as failed).
create or replace function public.door_lock_entries_v1(p_list jsonb)
returns table (pwd_id bigint, name text, pwd_type integer, start_at timestamptz, end_at timestamptz, code text)
language plpgsql immutable set search_path = '' as $$
declare x jsonb;
begin
  if jsonb_typeof(p_list) is distinct from 'array' or jsonb_array_length(p_list) > 500 then return; end if;
  for x in select * from jsonb_array_elements(p_list) loop
    if jsonb_typeof(x) <> 'object' or coalesce(x ->> 'id', '') !~ '^[0-9]{1,18}$' or (x ->> 'id')::bigint <= 0
       or coalesce(x ->> 'start_ms', '0') !~ '^[0-9]{1,15}$' or coalesce(x ->> 'end_ms', '0') !~ '^[0-9]{1,15}$'
       or coalesce(x ->> 'type', '0') !~ '^-?[0-9]{1,4}$' then
      raise exception 'door lock codes: a malformed list entry' using errcode = '22023';
    end if;
    pwd_id := (x ->> 'id')::bigint;
    name := left(coalesce(x ->> 'name', ''), 100);
    pwd_type := coalesce(x ->> 'type', '0')::int;
    start_at := case when coalesce(x ->> 'start_ms', '0')::bigint > 0 then to_timestamp((x ->> 'start_ms')::bigint / 1000.0) end;
    -- a permanent entry (type 2) has no end date, whatever the end field holds
    end_at := case when pwd_type <> 2 and coalesce(x ->> 'end_ms', '0')::bigint > 0 then to_timestamp((x ->> 'end_ms')::bigint / 1000.0) end;
    code := case when coalesce(x ->> 'code', '') ~ '^[0-9]{4,9}$' then x ->> 'code' end;
    return next;
  end loop;
end $$;

-- A stay still to end (its check-out ahead): the confirmed stay's check-out moment is after p_now.
create or replace function public.door_lock_stay_live_v1(p_property_id uuid, p_uid text, p_now timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select st.checkout_at > p_now from public.door_lock_stay_at_v1(p_property_id, p_uid) st), false);
$$;


-- What needs an owner/admin from the lock list (the Needs you rows and the four alerts): [{reason, stay_uid, first, pwd_id, name, checkout_at}].
--   still_open  an entry tied to a stay whose check-out has passed (and whose 6-hour hold, if any, has run its course) still opens the door
--   no_end      a stay's linked entry has no end date (it will open after check-out too)
--   unclear     two entries could be the stay's, a past stay's leftover was typed, or the lock has another code than the one sent
--   leftover    an unsorted entry that still opens and whose name points at a stay that ended in the last 30 days (and at no stay to come)
--   missing     (review fix, critical) a stay staying or arriving within 24 h whose code was tied to a lock entry that is no longer in the lock's list
--   ends_early  (review fix, critical) the same stays: the linked entry's own end on the lock is an hour or more before the stay's check-out
create or replace function public.door_lock_needs_v1(p_property_id uuid, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path = '' as $$
  with g as (
    select c.*, st.checkout_at, st.first_name
      from public.door_lock_codes c left join lateral public.door_lock_stay_at_v1(c.property_id, c.stay_uid) st on true
     where c.property_id = p_property_id and c.kind = 'guest' and c.gone_at is null and (c.end_at is null or c.end_at > p_now)),
  past as (
    select e.uid, (select s.first_name from public.door_code_stay_v1(e.property_id, e.uid) s) as first,
           max((e.checkout_date + coalesce(e.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila') as checkout_at
      from public.calendar_events e
     where e.property_id = p_property_id and e.status = 'confirmed'
       and e.checkout_date between (p_now at time zone 'Asia/Manila')::date - 30 and (p_now at time zone 'Asia/Manila')::date
     group by e.property_id, e.uid),
  live as (
    select e.uid, (select s.first_name from public.door_code_stay_v1(e.property_id, e.uid) s) as first
      from public.calendar_events e
     where e.property_id = p_property_id and e.status = 'confirmed' and e.checkout_date >= (p_now at time zone 'Asia/Manila')::date
     group by e.property_id, e.uid),
  items as (
    select 'still_open' reason, g.stay_uid, g.first_name first, g.pwd_id, g.name, g.checkout_at, 1 o
      from g
     where g.checkout_at is not null and p_now >= g.checkout_at
       and not exists (select 1 from public.door_codes d where d.property_id = g.property_id and d.stay_uid = g.stay_uid and d.removed_at is null
                          and d.co_hold_since is not null and p_now < d.co_hold_to)
    union all
    select 'no_end', g.stay_uid, g.first_name, g.pwd_id, g.name, g.checkout_at, 3
      from g
     where g.end_at is null and g.checkout_at is not null and p_now < g.checkout_at
       and exists (select 1 from public.door_codes d where d.property_id = g.property_id and d.stay_uid = g.stay_uid and d.removed_at is null and d.ttlock_pwd_id = g.pwd_id)
    union all
    select 'missing', d.stay_uid, st.first_name, null::bigint, null::text, st.checkout_at, 1
      from public.door_codes d cross join lateral public.door_lock_stay_at_v1(d.property_id, d.stay_uid) st
     where d.property_id = p_property_id and d.removed_at is null and d.lock_check = 'not_found' and (d.linked_at is not null or d.ttlock_pwd_id is not null)
       and st.checkin_at <= p_now + interval '24 hours' and p_now < st.checkout_at
    union all
    select 'ends_early', c.stay_uid, st.first_name, c.pwd_id, c.name, st.checkout_at, 1
      from public.door_lock_codes c
      join public.door_codes d on d.property_id = c.property_id and d.ttlock_pwd_id = c.pwd_id and d.stay_uid = c.stay_uid and d.removed_at is null
      cross join lateral public.door_lock_stay_at_v1(c.property_id, c.stay_uid) st
     where c.property_id = p_property_id and c.kind = 'guest' and c.gone_at is null and c.end_at is not null and c.end_at <= st.checkout_at - interval '1 hour'
       and st.checkin_at <= p_now + interval '24 hours' and p_now < st.checkout_at
    union all
    select 'unclear', d.stay_uid, st.first_name, null::bigint, null::text, st.checkout_at, 2
      from public.door_codes d left join lateral public.door_lock_stay_at_v1(d.property_id, d.stay_uid) st on true
     where d.property_id = p_property_id and d.removed_at is null and d.lock_check in ('unclear', 'differs_sent')
    union all
    select 'unclear', t.stay_uid, st.first_name, null::bigint, null::text, st.checkout_at, 2
      from public.door_code_typed t left join lateral public.door_lock_stay_at_v1(t.property_id, t.stay_uid) st on true
     where t.property_id = p_property_id and t.answer in ('unclear', 'leftover') and t.answered_at > p_now - interval '1 day'
       and not exists (select 1 from public.door_codes d where d.property_id = t.property_id and d.stay_uid = t.stay_uid and d.removed_at is null
                          and d.lock_check in ('unclear', 'differs_sent'))
    union all
    select 'leftover', p.uid, p.first, c.pwd_id, c.name, p.checkout_at, 4
      from public.door_lock_codes c join past p on public.door_lock_name_has_v1(c.name, p.first) and p.checkout_at <= p_now
     where c.property_id = p_property_id and c.kind = 'unsorted' and c.gone_at is null and (c.end_at is null or c.end_at > p_now)
       and not exists (select 1 from live l where public.door_lock_name_has_v1(c.name, l.first)))
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('reason', i.reason, 'stay_uid', i.stay_uid, 'first', i.first, 'pwd_id', i.pwd_id, 'name', i.name,
                                                                 'checkout_at', i.checkout_at)) order by i.o, i.checkout_at, i.pwd_id), '[]'::jsonb)
    from (select distinct on (reason, coalesce(pwd_id::text, stay_uid)) * from items order by reason, coalesce(pwd_id::text, stay_uid), checkout_at desc) i;
$$;

-- 3. Reconcile one full, good read of the lock's passcode list (door_codes_report_v4). THE LOCK IS THE RECORD. Returns the alerts claimed.
--    While lock_writes is off it also links, relinks and takes over the app's codes (with lock_writes on the job's add path owns that; the copy, the
--    states and the alerts still follow the read).
create or replace function public.door_lock_reconcile_v1(p_property_id uuid, p_list jsonb, p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare cfg record; r record; t record; x record; v_ent public.door_lock_codes%rowtype; v_cnt int; v_pwd bigint; v_nudges jsonb := '[]'::jsonb; v_one jsonb;
        v_day text := to_char((p_now at time zone 'Asia/Manila')::date, 'YYYYMMDD'); v_house_ok boolean; v_answer text; v_other text; v_st record; w record;
begin
  select * into cfg from public.door_codes_settings_v1();
  select s.house_confirmed_at is not null into v_house_ok from public.door_lock_status s where s.property_id = p_property_id;
  v_house_ok := coalesce(v_house_ok, false);

  -- (a) the copy: every entry read, by its id; an entry no longer listed is gone (kept for history, digits wiped)
  insert into public.door_lock_codes as c (property_id, pwd_id, name, pwd_type, start_at, end_at, first_seen_at, seen_at)
  select p_property_id, e.pwd_id, e.name, e.pwd_type, e.start_at, e.end_at, p_now, p_now from public.door_lock_entries_v1(p_list) e
  on conflict (property_id, pwd_id) do update set name = excluded.name, pwd_type = excluded.pwd_type, start_at = excluded.start_at, end_at = excluded.end_at,
     seen_at = p_now, gone_at = null;
  update public.door_lock_codes c set gone_at = p_now, digits = null
   where c.property_id = p_property_id and c.gone_at is null and not exists (select 1 from public.door_lock_entries_v1(p_list) e where e.pwd_id = c.pwd_id);

  -- (b) the codes tied to an entry
  for r in select d.* from public.door_codes d where d.property_id = p_property_id and d.removed_at is null and d.ttlock_pwd_id is not null order by d.set_at for update loop
    select e.* into x from public.door_lock_entries_v1(p_list) e where e.pwd_id = r.ttlock_pwd_id;
    select c.* into v_ent from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = r.ttlock_pwd_id;
    if x.pwd_id is null or v_ent.kind = 'house' or (v_ent.kind = 'guest' and v_ent.stay_uid <> r.stay_uid) then
      -- not in the list any more (or tied elsewhere): "Not in the lock's list"; nothing is removed in the app. lock_writes off: unlinked, so the same digits
      -- re-added under a new id relink at (c) below.
      if not cfg.lock_writes then
        update public.door_codes d set ttlock_pwd_id = null, lock_status = case when d.lock_status = 'on_lock' then 'pending' else d.lock_status end,
               lock_check = case when x.pwd_id is null then 'not_found' when v_ent.kind = 'house' then 'house' else 'other' end, lock_checked_at = p_now,
               lock_from = null, lock_to = null
         where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'lock_gone', null, jsonb_build_object('why', case when x.pwd_id is null then 'not_listed' else 'tied_elsewhere' end));
      else
        update public.door_codes d set lock_check = 'not_found', lock_checked_at = p_now where d.id = r.id;
      end if;
      continue;
    end if;
    if x.code is not null and x.code is distinct from r.code then
      -- the lock has other digits under this entry: a code not sent yet takes them; one already sent to the guest is never swapped (an admin picks)
      if r.sent_at is null and not cfg.lock_writes then
        perform public.door_code_link_put_v1(p_property_id, r.stay_uid, x.pwd_id, x.code, 'lock', null, p_now);
      else
        update public.door_codes d set lock_check = 'differs_sent', lock_checked_at = p_now, lock_from = x.start_at, lock_to = x.end_at where d.id = r.id;
      end if;
      continue;
    end if;
    update public.door_codes d set lock_check = 'linked', lock_checked_at = p_now, lock_from = x.start_at, lock_to = x.end_at,
           linked_how = coalesce(d.linked_how, 'typed'), linked_at = coalesce(d.linked_at, p_now),
           -- a window changed in the app (a later check-out) is on the lock once the lock has it (within a minute); a no-end entry is on the lock as it is
           lock_status = case when not cfg.lock_writes and d.lock_status in ('pending', 'failed')
                                   and (x.end_at is null or (abs(extract(epoch from x.end_at - d.valid_to)) <= 60
                                                            and (x.start_at is null or abs(extract(epoch from x.start_at - d.valid_from)) <= 60)))
                              then 'on_lock' else d.lock_status end,
           lock_error = case when not cfg.lock_writes and d.lock_status in ('pending', 'failed')
                                  and (x.end_at is null or (abs(extract(epoch from x.end_at - d.valid_to)) <= 60
                                                           and (x.start_at is null or abs(extract(epoch from x.start_at - d.valid_from)) <= 60)))
                             then null else d.lock_error end
     where d.id = r.id;
    update public.door_lock_codes c set kind = 'guest', stay_uid = r.stay_uid, digits = coalesce(x.code, c.digits),
           linked_how = coalesce(c.linked_how, r.linked_how, 'typed'), linked_at = coalesce(c.linked_at, r.linked_at, p_now)
     where c.property_id = p_property_id and c.pwd_id = x.pwd_id;
  end loop;

  -- (c) the codes recorded in the app and not tied to an entry yet, by digits (lock_writes off: "Add it in the TTLock app; the app will pick it up")
  if not cfg.lock_writes then
    for r in select d.* from public.door_codes d where d.property_id = p_property_id and d.removed_at is null and d.ttlock_pwd_id is null and d.code is not null
              order by d.set_at for update loop
      select count(*)::int, min(e.pwd_id) into v_cnt, v_pwd from public.door_lock_entries_v1(p_list) e where e.code = r.code;
      v_answer := null;
      if v_cnt = 0 then v_answer := 'not_found';
      elsif v_cnt > 1 then v_answer := 'unclear';
      else
        select c.* into v_ent from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = v_pwd;
        select * into v_st from public.door_lock_stay_at_v1(p_property_id, r.stay_uid);
        if v_ent.kind = 'house' then v_answer := 'house';
        elsif exists (select 1 from public.door_codes o where o.property_id = p_property_id and o.ttlock_pwd_id = v_pwd and o.removed_at is null and o.id <> r.id) then v_answer := 'other';
        elsif v_ent.kind = 'guest' and v_ent.stay_uid <> r.stay_uid then
          v_answer := case when public.door_lock_stay_live_v1(p_property_id, v_ent.stay_uid, p_now) then 'other' else 'unclear' end;
        -- the app's own random digits are never tied to a stranger's entry by coincidence: a generated code links only to an entry named for this guest or
        -- whose window is this stay's (within a day at both ends); typed digits are the admin's intent and link as they are
        elsif r.kind = 'generated' and v_ent.kind = 'unsorted' and not public.door_lock_name_has_v1(v_ent.name, v_st.first_name)
              and not (v_ent.start_at is not null and v_ent.end_at is not null and v_st.checkin_at is not null
                       and abs(extract(epoch from v_ent.start_at - v_st.checkin_at)) <= 86400 and abs(extract(epoch from v_ent.end_at - v_st.checkout_at)) <= 86400) then
          v_answer := 'other';
        elsif v_ent.end_at is null and v_ent.kind = 'unsorted' and not v_house_ok then v_answer := 'ask';
        else
          perform public.door_code_link_put_v1(p_property_id, r.stay_uid, v_pwd, r.code, case when r.linked_how in ('typed', 'admin', 'name_dates') then r.linked_how else 'typed' end, null, p_now);
          continue;
        end if;
      end if;
      update public.door_codes d set lock_check = v_answer, lock_checked_at = p_now, lock_ask_pwd = case when v_answer = 'ask' then v_pwd end where d.id = r.id;
    end loop;
  end if;

  -- (d) typed codes waiting for this read (nothing was saved before it)
  for t in select y.* from public.door_code_typed y where y.property_id = p_property_id and y.answer is null and y.digits is not null order by y.at for update loop
    v_answer := null; v_other := null; v_pwd := null;
    select * into w from public.door_code_window_v1(p_property_id, t.stay_uid, p_now);
    select count(*)::int, min(e.pwd_id) into v_cnt, v_pwd from public.door_lock_entries_v1(p_list) e where e.code = t.digits;
    if w.valid_to is null or w.valid_to <= p_now then v_answer := 'ended';
    elsif v_cnt = 0 then
      if public.door_code_weak_v1(t.digits) then v_answer := 'weak';
      elsif public.door_code_in_use_v1(p_property_id, t.digits, t.stay_uid) then v_answer := 'in_use';
      else
        if not exists (select 1 from public.door_codes d where d.property_id = p_property_id and d.stay_uid = t.stay_uid and d.removed_at is null and d.code = t.digits) then
          perform public.door_code_put_v1(p_property_id, t.stay_uid, t.digits, 'custom', null, t.by_user);
        end if;
        update public.door_codes d set lock_check = 'not_found', lock_checked_at = p_now
         where d.property_id = p_property_id and d.stay_uid = t.stay_uid and d.removed_at is null;
        v_answer := 'saved';
      end if;
    elsif v_cnt > 1 then v_answer := 'unclear';
    else
      select c.* into v_ent from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = v_pwd;
      if v_ent.kind = 'house' then v_answer := 'house';
      elsif exists (select 1 from public.door_codes o where o.property_id = p_property_id and o.ttlock_pwd_id = v_pwd and o.removed_at is null and o.stay_uid <> t.stay_uid)
            or (v_ent.kind = 'guest' and v_ent.stay_uid <> t.stay_uid and public.door_lock_stay_live_v1(p_property_id, v_ent.stay_uid, p_now)) then
        v_answer := 'other';
        v_other := (select s.first_name from public.door_code_stay_v1(p_property_id, coalesce(v_ent.stay_uid,
                      (select o.stay_uid from public.door_codes o where o.property_id = p_property_id and o.ttlock_pwd_id = v_pwd and o.removed_at is null limit 1))) s);
      elsif v_ent.kind = 'guest' and v_ent.stay_uid <> t.stay_uid then v_answer := 'leftover';
      elsif v_ent.end_at is null and v_ent.kind = 'unsorted' and not v_house_ok then v_answer := 'ask';
      else
        perform public.door_code_link_put_v1(p_property_id, t.stay_uid, v_pwd, t.digits, 'typed', t.by_user, p_now);
        v_answer := 'linked';
      end if;
    end if;
    update public.door_code_typed y set answer = v_answer, answered_at = p_now, digits = case when v_answer = 'ask' then y.digits end,
           pwd_id = case when v_answer in ('ask', 'leftover', 'other', 'house') then v_pwd end, other_first = left(v_other, 20)
     where y.property_id = t.property_id and y.stay_uid = t.stay_uid;
  end loop;

  -- (e) an owner/admin's Link tap that waited for the entry's digits (the list carries them; a later code set for the stay wins over an older tap)
  for r in select c.*, e.code as list_code from public.door_lock_codes c join public.door_lock_entries_v1(p_list) e on e.pwd_id = c.pwd_id
            where c.property_id = p_property_id and c.kind = 'guest' and c.linked_how = 'admin' and c.linked_at is not null and e.code is not null
              and not exists (select 1 from public.door_codes d where d.property_id = c.property_id and d.ttlock_pwd_id = c.pwd_id and d.removed_at is null) loop
    continue when not public.door_lock_stay_live_v1(p_property_id, r.stay_uid, p_now);
    continue when exists (select 1 from public.door_codes d where d.property_id = p_property_id and d.stay_uid = r.stay_uid and d.removed_at is null
                             and (d.set_at > r.linked_at or d.ttlock_pwd_id is not null));
    perform public.door_code_link_put_v1(p_property_id, r.stay_uid, r.pwd_id, r.list_code, 'admin', null, p_now);
  end loop;

  -- (f) digits only for entries tied to a stay
  update public.door_lock_codes c set digits = e.code from public.door_lock_entries_v1(p_list) e
   where c.property_id = p_property_id and c.pwd_id = e.pwd_id and c.kind = 'guest' and c.digits is distinct from e.code and e.code is not null;
  -- (g) an ended or replaced code whose entry is no longer on the lock is off the lock: its digits are wiped (as the original design says)
  update public.door_codes d set lock_status = 'removed', code = null
   where d.property_id = p_property_id and d.removed_at is not null and d.lock_status <> 'removed' and d.ttlock_pwd_id is not null
     and not exists (select 1 from public.door_lock_codes c where c.property_id = d.property_id and c.pwd_id = d.ttlock_pwd_id and c.gone_at is null);

  -- (h) the four alerts: once, then daily while true (the Manila day is in the ref; an unsent claim is taken again after an hour, for a day)
  for x in select i from jsonb_array_elements(public.door_lock_needs_v1(p_property_id, p_now)) i loop
    v_one := public.door_lock_claim_v1('lock_code_' || (x.i ->> 'reason'),
               (x.i ->> 'reason') || ':' || coalesce(x.i ->> 'pwd_id', left(md5(x.i ->> 'stay_uid'), 12)) || ':' || v_day, p_property_id, x.i ->> 'stay_uid', p_now);
    if v_one is not null then v_nudges := v_nudges || jsonb_build_array(v_one); end if;
  end loop;
  return v_nudges;
end $$;


-- 4. Server (service role) -----------------------------------------------------------------------------------------------------------------------------------
-- door_codes_report_v4 = the lock's passcode list ({list: {ok, entries: [{id, name, type, start_ms, end_ms, code}]}}: a full read reconciles the copy,
-- the links, the typed codes and the alerts; {ok: false} or anything malformed, partial or over 500 changes nothing but the time it was tried), the use
-- history read on link ({backfill: [{id, at_ms: [...]}]}: one 'entry' event per use, never twice), then everything else to door_codes_report_v3.
-- The digits in the list are compared here and stored only for an entry tied to a stay; nothing is logged.
create or replace function public.door_codes_report_v4(p_report jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_prop uuid := public.door_lock_property_v1(null); v_list jsonb; v_ok boolean := false; v_n int; v_d int; v_nudges jsonb := '[]'::jsonb; v_out jsonb;
        v_empty boolean := false; ls public.door_lock_status%rowtype;
        b jsonb; x jsonb; d public.door_codes%rowtype; v_at timestamptz; v_now timestamptz := now(); v_ids uuid[] := '{}';
begin
  if jsonb_typeof(p_report) is distinct from 'object' then raise exception 'door codes report: an object is needed' using errcode = '22023'; end if;
  v_list := p_report -> 'list';
  if v_prop is not null and jsonb_typeof(v_list) = 'object' then
    perform pg_advisory_xact_lock(hashtext('door_codes:' || v_prop::text));
    insert into public.door_lock_status (property_id) values (v_prop) on conflict (property_id) do nothing;
    if (v_list -> 'ok') = 'true'::jsonb and jsonb_typeof(v_list -> 'entries') = 'array' and jsonb_array_length(v_list -> 'entries') <= 500 then
      begin
        select count(*)::int, count(distinct e.pwd_id)::int into v_n, v_d from public.door_lock_entries_v1(v_list -> 'entries') e;
        v_ok := v_n = v_d and v_n = jsonb_array_length(v_list -> 'entries');
      exception when others then v_ok := false;
      end;
    end if;
    -- review fix: an empty list right after a good read with entries is not believed (a cloud hiccup must not mark every code gone); a second empty read in a
    -- row is (the lock really has none)
    select * into ls from public.door_lock_status s where s.property_id = v_prop;
    if v_ok and v_n = 0 and coalesce(ls.list_n, 0) > 0 and ls.list_empty_at is distinct from ls.list_tried_at then v_ok := false; v_empty := true; end if;
    if v_ok then
      -- review fix: an error while reconciling is a read that couldn't be used ("couldn't check"); the battery, gateway, tests and alerts below still run
      begin
        v_nudges := public.door_lock_reconcile_v1(v_prop, v_list -> 'entries', v_now);
      exception when others then
        v_ok := false; v_nudges := '[]'::jsonb;
        raise warning 'door codes report: the lock list could not be reconciled (%)', sqlstate;
      end;
    end if;
    if v_ok then
      update public.door_lock_status s set list_read_at = v_now, list_tried_at = v_now, list_n = v_n, list_empty_at = null where s.property_id = v_prop;
    else
      update public.door_lock_status s set list_tried_at = v_now, list_empty_at = case when v_empty then v_now end where s.property_id = v_prop;
    end if;
  end if;
  -- the history read made once when a code is linked (from the day before check-in; the lock records lag, so the words are "No use seen yet")
  for b in select * from jsonb_array_elements(case when jsonb_typeof(p_report -> 'backfill') = 'array' then p_report -> 'backfill' else '[]'::jsonb end) limit 20 loop
    continue when coalesce(b ->> 'id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or jsonb_typeof(b -> 'at_ms') is distinct from 'array';
    select * into d from public.door_codes c where c.id = (b ->> 'id')::uuid for update;
    continue when not found or d.uses_read_at is not null or d.ttlock_pwd_id is null;
    for x in select * from jsonb_array_elements(b -> 'at_ms') limit 300 loop
      continue when coalesce(x #>> '{}', '') !~ '^[0-9]{10,15}$';
      v_at := to_timestamp((x #>> '{}')::bigint / 1000.0);
      continue when v_at > v_now + interval '5 minutes' or v_at < d.valid_from - interval '2 days';
      if not exists (select 1 from public.door_code_events e where e.door_code_id = d.id and e.kind = 'entry' and e.at = v_at) then
        insert into public.door_code_events (door_code_id, at, kind, detail) values (d.id, v_at, 'entry', '{"via": "passcode", "read": "link"}'::jsonb);
      end if;
    end loop;
    update public.door_codes c set uses_read_at = v_now where c.id = d.id;
    v_ids := v_ids || d.id;
  end loop;
  v_out := public.door_codes_report_v3(p_report - 'list' - 'backfill');
  -- first and last use from the history (entries of this report and of the link read)
  for x in select * from jsonb_array_elements(case when jsonb_typeof(p_report -> 'entries') = 'array' then p_report -> 'entries' else '[]'::jsonb end) limit 200 loop
    if coalesce(x ->> 'id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_ids := v_ids || (x ->> 'id')::uuid; end if;
  end loop;
  update public.door_codes c set first_used_at = u.f, last_used_at = greatest(coalesce(c.last_used_at, u.l), u.l)
    from (select e.door_code_id, min(e.at) f, max(e.at) l from public.door_code_events e where e.kind = 'entry' and e.door_code_id = any(v_ids) group by e.door_code_id) u
   where c.id = u.door_code_id;
  return jsonb_set(v_out, '{nudges}', coalesce(v_out -> 'nudges', '[]'::jsonb) || v_nudges);
end $$;

-- The TTLock sign-in cache: the token while it has more than a day left ({token, expires_at} or null), and the job's put (null token clears it).
create or replace function public.door_lock_token_v1()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('token', t.token, 'expires_at', t.expires_at) from public.door_lock_token t
   where t.id = 1 and t.token is not null and t.expires_at > now() + interval '1 day';
$$;
create or replace function public.door_lock_token_put_v1(p_token text, p_expires_at timestamptz)
returns boolean language plpgsql volatile security definer set search_path = '' as $$
begin
  if p_token is not null and (char_length(p_token) not between 8 and 400 or p_expires_at is null or p_expires_at <= now()) then return false; end if;
  insert into public.door_lock_token as t (id, token, expires_at, updated_at) values (1, p_token, case when p_token is not null then p_expires_at end, now())
  on conflict (id) do update set token = excluded.token, expires_at = excluded.expires_at, updated_at = now();
  return true;
end $$;

-- 5. Owner/admin ---------------------------------------------------------------------------------------------------------------------------------------------
-- Type a code (or Use the suggestion: p_code null). Checked against a fresh read of the lock list before anything is saved (door_lock_reconcile_v1 (d));
-- the card shows "Checking the lock..." and reads the answer (typed). Refused at once: invalid (not 4-9 digits), ended. The same digits as the stay's code:
-- just a check. {ok, ...staff_door_code_v1} or {ok:false, reason}.
create or replace function public.staff_door_code_set_v2(p_stay_uid text, p_code text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; w record; v_code text := nullif(btrim(coalesce(p_code, '')), ''); v_cur text;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  select * into w from public.door_code_window_v1(c.property_id, p_stay_uid);
  if w.valid_to is null or w.valid_to <= now() then return jsonb_build_object('ok', false, 'reason', 'ended'); end if;
  if v_code is null then select x.code into v_code from public.door_code_proposed_v1(c.property_id, p_stay_uid) x; end if;
  if v_code is null or v_code !~ '^[0-9]{4,9}$' then return jsonb_build_object('ok', false, 'reason', 'invalid'); end if;
  select d.code into v_cur from public.door_codes d where d.property_id = c.property_id and d.stay_uid = p_stay_uid and d.removed_at is null;
  if v_cur is distinct from v_code then
    insert into public.door_code_typed as y (property_id, stay_uid, digits, by_user, at) values (c.property_id, p_stay_uid, v_code, auth.uid(), now())
    on conflict (property_id, stay_uid) do update set digits = excluded.digits, by_user = excluded.by_user, at = excluded.at, answer = null, answered_at = null,
       pwd_id = null, other_first = null;
  else
    -- the stay's own code again: a typed code still waiting is set aside (the code stands)
    update public.door_code_typed y set digits = null, answer = 'saved', answered_at = now()
     where y.property_id = c.property_id and y.stay_uid = p_stay_uid and (y.answer is null or y.answer = 'ask');
  end if;
  perform public.door_lock_check_request_v1(c.property_id);
  return public.staff_door_code_v1(p_stay_uid);
end $$;

-- "Check the lock" (and the card of a stay whose last read is over 60 minutes old): one wake per 2 minutes, 40 a day. {ok, checking, reason, next_at}.
create or replace function public.staff_door_code_check_v1(p_stay_uid text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; v_prop uuid; v_role text := public.r5_caller_role_v1();
begin
  if p_stay_uid is not null then
    select * into c from public.door_code_caller_v1(p_stay_uid, true);
    if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
    if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
    v_prop := c.property_id;
  else
    if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
    if not (select s.enabled from public.door_codes_settings_v1() s) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
    v_prop := public.door_lock_property_v1(null);
    if v_prop is null or not public.current_staff_authorized('read_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  end if;
  return jsonb_build_object('ok', true) || public.door_lock_check_request_v1(v_prop);
end $$;

-- Door settings "Lock codes": the lock list as last read (no digits), the house ticks, the Link offers and the Needs you rows.
-- {ok, read {read_at, failed, never, gateway_offline, house_confirmed_at, checking}, entries [{pwd_id, name, no_end, start_at, end_at, kind, stay_uid, first,
--  opens, suggest {stay_uid, first}}], needs [door_lock_needs_v1]}.
create or replace function public.staff_door_lock_codes_v1()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_prop uuid; v_today date := public.manila_today();
begin
  if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if not (select s.enabled from public.door_codes_settings_v1() s) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  v_prop := public.door_lock_property_v1(null);
  if v_prop is null or not public.current_staff_authorized('read_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  return jsonb_build_object('ok', true, 'read', public.door_lock_read_state_v1(v_prop),
    'entries', coalesce((
      with sg as (select e.uid, public.door_lock_suggest_v1(v_prop, e.uid) s from public.calendar_events e
                   where e.property_id = v_prop and e.status = 'confirmed' and e.checkout_date >= v_today and e.checkin_date <= v_today + 30
                   group by e.uid)
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('pwd_id', c.pwd_id, 'name', c.name, 'no_end', c.end_at is null, 'start_at', c.start_at, 'end_at', c.end_at,
               'kind', c.kind, 'stay_uid', c.stay_uid,
               'first', case when c.kind = 'guest' then (select s.first_name from public.door_code_stay_v1(v_prop, c.stay_uid) s) end,
               'opens', c.end_at is null or c.end_at > now(),
               'suggest', (select jsonb_build_object('stay_uid', sg.uid, 'first', (select s.first_name from public.door_code_stay_v1(v_prop, sg.uid) s))
                             from sg where (sg.s ->> 'pwd_id')::bigint = c.pwd_id limit 1)))
             order by (c.end_at is null) desc, c.kind, lower(c.name), c.pwd_id)
        from public.door_lock_codes c where c.property_id = v_prop and c.gone_at is null), '[]'::jsonb),
    'needs', public.door_lock_needs_v1(v_prop));
end $$;

-- Link (one tap): tie this lock entry to the stay ("Looks like Guest A's · Link", or Yes to "This lock code has no end date. Is it Guest A's?"). Refused:
-- not_on_lock (not in the last read), house, other_stay (another current or coming stay's), ended. With the digits known (the typed question, or an entry
-- already tied to a stay) it links at once; otherwise it is marked and a read is asked for (the list carries the digits; linking ...).
create or replace function public.staff_door_lock_link_v1(p_stay_uid text, p_pwd_id bigint)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; e public.door_lock_codes%rowtype; t public.door_code_typed%rowtype; d public.door_codes%rowtype; v_digits text; v_how text := 'admin';
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_pwd_id is null then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  select * into e from public.door_lock_codes x where x.property_id = c.property_id and x.pwd_id = p_pwd_id for update;
  if not found or e.gone_at is not null then return jsonb_build_object('ok', false, 'reason', 'not_on_lock'); end if;
  if e.kind = 'house' then return jsonb_build_object('ok', false, 'reason', 'house'); end if;
  if exists (select 1 from public.door_codes o where o.property_id = c.property_id and o.ttlock_pwd_id = p_pwd_id and o.removed_at is null and o.stay_uid <> p_stay_uid)
     or (e.kind = 'guest' and e.stay_uid <> p_stay_uid and public.door_lock_stay_live_v1(c.property_id, e.stay_uid, now())) then
    return jsonb_build_object('ok', false, 'reason', 'other_stay');
  end if;
  if not public.door_lock_stay_live_v1(c.property_id, p_stay_uid, now()) then return jsonb_build_object('ok', false, 'reason', 'ended'); end if;
  select * into t from public.door_code_typed x where x.property_id = c.property_id and x.stay_uid = p_stay_uid;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  if t.answer = 'ask' and t.pwd_id = p_pwd_id and t.digits is not null then v_digits := t.digits; v_how := 'typed';
  elsif d.lock_check = 'ask' and d.lock_ask_pwd = p_pwd_id then v_digits := d.code; v_how := 'typed';
  elsif e.kind = 'guest' and e.stay_uid = p_stay_uid then v_digits := e.digits;
  end if;
  if v_digits is not null then
    perform public.door_code_link_put_v1(c.property_id, p_stay_uid, p_pwd_id, v_digits, v_how, auth.uid());
    update public.door_code_typed x set answer = 'linked', answered_at = now(), digits = null where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.answer = 'ask';
    return public.staff_door_code_v1(p_stay_uid) || jsonb_build_object('linking', false);
  end if;
  update public.door_lock_codes x set kind = 'guest', stay_uid = p_stay_uid, digits = null, linked_how = 'admin', linked_at = now()
   where x.property_id = c.property_id and x.pwd_id = p_pwd_id;
  perform public.door_lock_check_request_v1(c.property_id);
  return public.staff_door_code_v1(p_stay_uid) || jsonb_build_object('linking', true);
end $$;

-- The house list: the entries an owner/admin ticks as house codes, by lock entry id (p_add false: the whole list, saved once; p_add true: only these,
-- for "It's a house code" on the one-time question). A house entry is never tied to a guest; an entry tied to a stay with a code is refused (is_guest).
-- Review fix: any entry not tied to a stay can be ticked, with or without an end date; the save un-houses only entries still on the lock.
create or replace function public.staff_door_lock_house_v1(p_house bigint[], p_add boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_prop uuid;
begin
  if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if not (select s.enabled from public.door_codes_settings_v1() s) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  v_prop := public.door_lock_property_v1(null);
  if v_prop is null or not public.current_staff_authorized('read_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_house is null or p_add is null or cardinality(p_house) > 200 then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || v_prop::text));
  if exists (select 1 from unnest(p_house) h where not exists (select 1 from public.door_lock_codes c where c.property_id = v_prop and c.pwd_id = h
                                                                 and c.gone_at is null)) then
    return jsonb_build_object('ok', false, 'reason', 'invalid_entry');
  end if;
  if exists (select 1 from public.door_codes d where d.property_id = v_prop and d.removed_at is null and d.ttlock_pwd_id = any(p_house))
     or exists (select 1 from public.door_lock_codes c where c.property_id = v_prop and c.pwd_id = any(p_house) and c.kind = 'guest') then
    return jsonb_build_object('ok', false, 'reason', 'is_guest');
  end if;
  update public.door_lock_codes c set kind = 'house', stay_uid = null, digits = null, linked_how = null, linked_at = null, house_at = now(), house_by = auth.uid()
   where c.property_id = v_prop and c.pwd_id = any(p_house) and c.kind <> 'house';
  if not p_add then
    update public.door_lock_codes c set kind = 'unsorted', house_at = null, house_by = null
     where c.property_id = v_prop and c.kind = 'house' and c.gone_at is null and not (c.pwd_id = any(p_house));
    insert into public.door_lock_status (property_id) values (v_prop) on conflict (property_id) do nothing;
    update public.door_lock_status s set house_confirmed_at = now(), house_confirmed_by = auth.uid() where s.property_id = v_prop;
  end if;
  -- the questions waiting on these entries are answered: "That's a house code. Use another."
  update public.door_code_typed y set answer = 'house', answered_at = now(), digits = null where y.property_id = v_prop and y.answer = 'ask' and y.pwd_id = any(p_house);
  update public.door_codes d set lock_check = 'house', lock_ask_pwd = null where d.property_id = v_prop and d.removed_at is null and d.lock_ask_pwd = any(p_house);
  return public.staff_door_lock_codes_v1();
end $$;


-- 6. Replaced: staff_door_code_v1 (door_code_safeguards_20270206's body plus DOOR LOCK CODES: lock, typed, send; "Waiting for the lock test" is gone, the
--    lock_error is TTLock's own words only).
create or replace function public.staff_door_code_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; v_lock jsonb;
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
  -- DOOR LOCK CODES: the one state line, the use line, the typed code's answer and Send
  v_lock := public.door_lock_view_v1(c.property_id, p_stay_uid);
  return public.door_code_read_v1(c.property_id, p_stay_uid, true) || jsonb_build_object('missing_since', d.missing_since,
    'missing', case when d.missing_since is not null then public.door_code_missing_info_v1(d.id) end,
    'hold', case when d.hold_since is not null then public.door_code_hold_info_v1(d.id) end,
    'checkout', case when d.co_hold_since is not null then public.door_code_checkout_info_v1(d.id) end,
    'late', case when d.id is not null and d.missing_since is null then public.door_code_late_info_v1(c.property_id, p_stay_uid) end,
    'last_used_at', d.last_used_at)
    || jsonb_build_object('lock_error', d.lock_error, 'lock', v_lock, 'typed', public.door_code_typed_view_v1(c.property_id, p_stay_uid),
                          'send', public.door_code_send_view_v1(c.property_id, p_stay_uid, v_lock));
end $$;

-- Replaced: staff_door_code_sent_v1 (door_codes_20270206's body plus DOOR LOCK CODES: Sent only for a code on the lock, from a read under 60 minutes old;
-- not_on_lock / stale otherwise; the app checks first). Unsent is always allowed.
create or replace function public.staff_door_code_sent_v1(p_stay_uid text, p_sent boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; v_send jsonb;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_sent is null then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  if p_sent and d.sent_at is null then
    -- DOOR LOCK CODES: never a suggestion or a code that is not in the lock's list; never from an old read
    v_send := public.door_code_send_view_v1(c.property_id, p_stay_uid, public.door_lock_view_v1(c.property_id, p_stay_uid));
    if (v_send ->> 'on_lock')::boolean is not true then return jsonb_build_object('ok', false, 'reason', 'not_on_lock'); end if;
    if (v_send ->> 'stale')::boolean then return jsonb_build_object('ok', false, 'reason', 'stale'); end if;
    update public.door_codes x set sent_at = now(), sent_by = auth.uid() where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'sent', auth.uid());
  elsif not p_sent and d.sent_at is not null then
    update public.door_codes x set sent_at = null, sent_by = null where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'unsent', auth.uid());
  end if;
  return public.door_code_read_v1(c.property_id, p_stay_uid, true);
end $$;

-- Replaced: door_code_peek_at_v1 (door_code_staff_read_20270206's body plus DOOR LOCK CODES: the cleaner's view of the current and next guest's code reads
-- the lock list: 'lock' on_lock (the digits shown, "On the lock") or not_found ("Not in the lock's list, tell admin": no digits). No house list, no lock list.)
create or replace function public.door_code_peek_at_v1(p_stay_uid text, p_at timestamp)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; s record; cfg record; v_slot text; v_on boolean;
begin
  if auth.uid() is null or public.r5_caller_role_v1() is distinct from 'cleaner' then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason in ('stay_not_found', 'stay_ambiguous') then return jsonb_build_object('ok', false, 'reason', 'not_now_or_next'); end if;
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  select case x.slot when 'current' then 'now' else 'next' end into v_slot
    from public.staff_current_next_stays_at_v1(c.property_id, p_at) x where x.uid = p_stay_uid order by x.slot limit 1;
  if v_slot is null then return jsonb_build_object('ok', false, 'reason', 'not_now_or_next'); end if;
  select * into cfg from public.door_codes_settings_v1();
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  select * into s from public.door_code_stay_v1(c.property_id, p_stay_uid);
  v_on := d.id is not null and public.door_lock_opens_v1(c.property_id, d.ttlock_pwd_id, p_at at time zone 'Asia/Manila') and d.lock_check is distinct from 'differs_sent';
  return jsonb_build_object('ok', true, 'slot', v_slot,
    'code', case when v_on then d.code end, 'lock_status', d.lock_status, 'lock_writes', cfg.lock_writes,
    'tested', d.tested_at is not null, 'sent', d.sent_at is not null,
    'sends_itself', s.source = 'direct' and cfg.auto_send_direct,
    'required', d.id is null and s.checkin_date >= p_at::date,
    'lock', case when d.id is null then null when v_on then 'on_lock' else 'not_found' end);
end $$;

-- Replaced: door_code_read_v1 (door_codes_20270206's body; DOOR LOCK CODES: "Waiting for the lock test" is gone: a read is the proof, the keypad test is
-- optional; lock_error is TTLock's own words only).
create or replace function public.door_code_read_v1(p_property_id uuid, p_uid text, p_manage boolean)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; s record; w record; p record; cfg record; v_today date := public.manila_today(); v_err text; v_test text; v_day boolean;
        v_on boolean;
begin
  select * into cfg from public.door_codes_settings_v1();
  select * into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_uid and x.removed_at is null;
  select * into s from public.door_code_stay_v1(p_property_id, p_uid);
  v_test := public.door_code_test_state_v1(d, now());
  if not p_manage then
    v_day := public.door_code_test_day_v1(p_property_id, p_uid, v_today);
    -- review fix: the cleaner's digits follow the lock list as the peek does (the linked entry still opens; not a code the lock has other digits for)
    v_on := d.id is not null and public.door_lock_opens_v1(p_property_id, d.ttlock_pwd_id) and d.lock_check is distinct from 'differs_sent';
    return jsonb_build_object('ok', true,
      'code', case when v_on and v_day and d.tested_at is null then d.code end,
      'tested_at', d.tested_at, 'test_started_at', d.test_started_at, 'test', v_test, 'test_day', v_day);
  end if;
  v_err := d.lock_error;  -- DOOR LOCK CODES: no fixed lock-test wording (a read is the proof)
  select * into w from public.door_code_window_v1(p_property_id, p_uid);
  select * into p from public.door_code_proposed_v1(p_property_id, p_uid);
  return jsonb_build_object('ok', true,
    'code', d.code, 'kind', d.kind, 'generated_from', d.generated_from, 'lock_name', d.lock_name,
    'lock_status', d.lock_status, 'lock_error', v_err, 'on_lock_at', d.on_lock_at,
    'valid_from', coalesce(d.valid_from, w.valid_from), 'valid_to', coalesce(d.valid_to, w.valid_to),
    'test_started_at', d.test_started_at, 'tested_at', d.tested_at, 'test', v_test,
    'sent_at', d.sent_at, 'sent_by_role', case when d.sent_at is null then null when d.sent_by is null then 'automatic' else public.door_code_role_v1(d.sent_by) end,
    'proposed', case when d.id is null or d.code is distinct from p.code then p.code end, 'proposed_from', case when d.id is null or d.code is distinct from p.code then p.generated_from end,
    'source', s.source, 'required', d.id is null and s.checkin_date >= v_today,
    'lock_writes', cfg.lock_writes, 'auto_send_direct', cfg.auto_send_direct,
    -- when the code starts (unit ready, check-in time, Allow check-in now); the card's start line and the Allow button read it
    'start', public.door_code_start_v1(p_property_id, p_uid),
    -- the lock refused the earlier code as a duplicate and this one was picked by itself ("The lock took 7350 instead.")
    'last_clash_at', (select max(ev.at) from public.door_code_events ev where ev.door_code_id = d.id and ev.kind = 'changed' and ev.detail ->> 'reason' = 'clash'),
    -- the entries Door code history lists for this stay ("4 entries")
    'history_n', (select count(*)::int from public.door_code_events ev join public.door_codes x on x.id = ev.door_code_id
                   where x.property_id = p_property_id and x.stay_uid = p_uid));
end $$;


-- 7. Replaced: door_codes_tick_v1 = door_code_safeguards_20270206's body plus the parts marked DOOR LOCK CODES: the clock never ends a code whose lock entry
--    still opens the door (three places); the lock-writes list never holds a house, unsorted or no-end entry; reads.list (the passcode list read); the adopt
--    list is empty (the list read links instead); the uses include a code still open on the lock; backfill (the history read on link) and protect.
--    The rollback puts door_code_safeguards_20270206's body back word for word. door_code_notices_20270206 (draft PR 163) also replaces this function:
--    whichever goes second carries the other's parts.
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record; m record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb; v_reads jsonb; v_adopt jsonb := '[]'::jsonb; v_verify jsonb := '[]'::jsonb;
  v_uses jsonb := '[]'::jsonb; v_held jsonb := '[]'::jsonb; v_one jsonb; v_new text; v_from timestamptz; v_to timestamptz;
  v_hfrom timestamptz; v_hto timestamptz; v_errors jsonb := '[]'::jsonb; v_state text; v_grace interval; v_cap timestamptz; v_made jsonb := '[]'::jsonb; v_over jsonb;
  v_read_at timestamptz; v_backfill jsonb := '[]'::jsonb; v_protect jsonb := '[]'::jsonb; v_prop uuid := public.door_lock_property_v1(null);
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
          -- DOOR LOCK CODES: the clock never ends a code whose lock entry still opens the door (the lock decides; lock_code_still_open says so)
          continue when public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now);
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
          if p_now >= r.valid_to + interval '12 hours' and not public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now) then  -- DOOR LOCK CODES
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
      if p_now >= v_to + v_grace and not public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now)  -- DOOR LOCK CODES: the lock decides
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
         and not public.door_lock_protected_v1(d.property_id, d.ttlock_pwd_id)  -- DOOR LOCK CODES: never a house, unsorted or no-end entry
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
  -- DOOR LOCK CODES: the passcode list read (hourly; every 15 minutes while a code arriving within 48 h or staying is not in it; at once when asked for)
  v_reads := coalesce(v_reads, '{}'::jsonb) || jsonb_build_object('list', coalesce(public.door_lock_list_due_v1(v_prop, p_now), true));
  -- OWNER PICK 1: the lock records are read every pass from 30 minutes before a used code's end to 15 minutes after it, so its last use is fresh when the
  -- check-out is decided (read-only; the same read the job makes hourly)
  if exists (select 1 from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null and d.code is not null and d.co_hold_since is null
                and d.window_hand_key is null and d.valid_from <= p_now
                and p_now >= d.valid_to - interval '30 minutes' and p_now < d.valid_to + interval '15 minutes') then
    v_reads := coalesce(v_reads, '{}'::jsonb) || '{"entry": true}'::jsonb;
  end if;
  if not cfg.lock_writes then
    -- DOOR LOCK CODES: the adopt-only step and its first-name rule go; the list read (door_codes_report_v4) links by digits, permanent entries included
    v_adopt := '[]'::jsonb;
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
       and (d.valid_to > p_now - interval '1 day' or public.door_lock_opens_v1(d.property_id, d.ttlock_pwd_id, p_now))  -- DOOR LOCK CODES
       and (d.removed_at is null or d.removed_at > p_now - interval '1 day');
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

  -- DOOR LOCK CODES: a code just tied to its lock entry gets one records read back to the day before its start (its use history; up to 3 pages, passcode
  -- opens only); then the hourly read covers it. And the entries the job must never change or delete (house, unsorted, no end), for its own guard.
  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'code', b.code, 'since_ms', (extract(epoch from b.valid_from - interval '1 day') * 1000)::bigint)), '[]'::jsonb)
    into v_backfill
    from (select d.id, d.code, d.valid_from from public.door_codes d
           where d.removed_at is null and d.ttlock_pwd_id is not null and d.code is not null and d.uses_read_at is null and d.linked_at is not null
             and (d.linked_at > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb)
           order by d.linked_at limit 5) b;
  select coalesce(jsonb_agg(c.pwd_id order by c.pwd_id), '[]'::jsonb) into v_protect
    from public.door_lock_codes c where c.gone_at is null and (c.kind <> 'guest' or c.end_at is null);

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges || v_held,
    'reads', v_reads, 'adopt', v_adopt, 'verify', v_verify, 'uses', v_uses, 'errors', jsonb_array_length(v_errors), 'made', v_made,
    'backfill', v_backfill, 'protect', v_protect);
end $$;

-- Grants (stated in full: production default privileges open new functions to anon)
revoke all on function public.door_lock_stay_at_v1(uuid,text), public.door_lock_opens_v1(uuid,bigint,timestamptz), public.door_lock_protected_v1(uuid,bigint),
  public.door_lock_name_has_v1(text,text), public.door_lock_read_state_v1(uuid,timestamptz), public.door_lock_suggest_v1(uuid,text,timestamptz),
  public.door_lock_claim_v1(text,text,uuid,text,timestamptz), public.door_code_link_put_v1(uuid,text,bigint,text,text,uuid,timestamptz),
  public.door_lock_check_request_v1(uuid,timestamptz), public.door_lock_list_due_v1(uuid,timestamptz), public.door_code_uses_v1(uuid),
  public.door_lock_view_v1(uuid,text,timestamptz), public.door_code_typed_view_v1(uuid,text,timestamptz), public.door_code_send_view_v1(uuid,text,jsonb,timestamptz),
  public.door_lock_entries_v1(jsonb), public.door_lock_stay_live_v1(uuid,text,timestamptz), public.door_lock_needs_v1(uuid,timestamptz),
  public.door_lock_reconcile_v1(uuid,jsonb,timestamptz), public.door_code_read_v1(uuid,text,boolean),
  public.door_codes_report_v4(jsonb), public.door_lock_token_v1(), public.door_lock_token_put_v1(text,timestamptz), public.door_codes_tick_v1(timestamptz),
  public.staff_door_code_set_v2(text,text), public.staff_door_code_check_v1(text), public.staff_door_lock_codes_v1(), public.staff_door_lock_link_v1(text,bigint),
  public.staff_door_lock_house_v1(bigint[],boolean), public.staff_door_code_v1(text), public.staff_door_code_sent_v1(text,boolean), public.door_code_peek_at_v1(text,timestamp)
  from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_set_v2(text,text), public.staff_door_code_check_v1(text), public.staff_door_lock_codes_v1(),
  public.staff_door_lock_link_v1(text,bigint), public.staff_door_lock_house_v1(bigint[],boolean), public.staff_door_code_v1(text),
  public.staff_door_code_sent_v1(text,boolean) to authenticated;
grant execute on function public.door_codes_report_v4(jsonb), public.door_lock_token_v1(), public.door_lock_token_put_v1(text,timestamptz),
  public.door_codes_tick_v1(timestamptz) to service_role;

comment on function public.door_codes_report_v4(jsonb) is 'door_lock_codes_20270206: the lock''s passcode list (copy, links by digits, typed codes, the four alerts; a failed or partial read changes nothing), the history read on link, then door_codes_report_v3 (service role).';
comment on function public.door_lock_token_v1() is 'door_lock_codes_20270206: the cached TTLock access token while it has more than a day left (service role; never shown or logged).';
comment on function public.door_lock_token_put_v1(text,timestamptz) is 'door_lock_codes_20270206: the door-codes job stores (or, with null, clears) the TTLock access token (service role).';
comment on function public.staff_door_code_set_v2(text,text) is 'door_lock_codes_20270206: owner/admin type a code (or Use the suggestion); checked by digits against a fresh lock read before anything is saved.';
comment on function public.staff_door_code_check_v1(text) is 'door_lock_codes_20270206: owner/admin "Check the lock": wakes the door-codes job (one per 2 minutes, 40 a day).';
comment on function public.staff_door_lock_codes_v1() is 'door_lock_codes_20270206: owner/admin, the lock list as last read (no digits), the house ticks, the Link offers and the Needs you rows.';
comment on function public.staff_door_lock_link_v1(text,bigint) is 'door_lock_codes_20270206: owner/admin Link: tie a lock entry to a stay (one tap; never a house entry or another current or coming stay''s).';
comment on function public.staff_door_lock_house_v1(bigint[],boolean) is 'door_lock_codes_20270206: owner/admin the house list, by lock entry id (never tied to a guest; renaming on the lock changes nothing).';
comment on function public.staff_door_code_v1(text) is 'door_codes_20270206: one stay''s door code for the caller''s role. door_code_safeguards_20270206: missing, hold, checkout, late, last_used_at. door_lock_codes_20270206: lock (one state, the use line, checked time), typed, send.';
comment on function public.staff_door_code_sent_v1(text,boolean) is 'door_codes_20270206: owner/admin the Sent switch. door_lock_codes_20270206: Sent only for a code on the lock from a read under 60 minutes old.';
comment on function public.door_code_peek_at_v1(text,timestamp) is 'door_code_staff_read_20270206: the cleaner peek at a given Manila moment. door_lock_codes_20270206: digits only with On the lock (lock on_lock), else Not in the lock''s list (lock not_found).';
comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). door_code_safeguards_20270206: safeguards. door_lock_codes_20270206: the clock never ends a code whose lock entry still opens; reads.list, backfill, protect; no adopt list.';
