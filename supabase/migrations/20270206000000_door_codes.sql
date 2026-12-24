-- door_codes_20270206: one guest door code per stay (owner, 24 Dec 2026: "Yes, build door codes"; spec DOOR-CODES-PLAN-v2 sections 3 and 4).
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_codes.sql. pgTAP: supabase/tests/database/door_codes.sql.
--
-- WHAT IT ADDS (new objects only; nothing existing changes)
--   app_settings 'door_codes'   {"enabled": true, "lock_writes": false, "auto_send_direct": false}, seeded only when absent. Owner/admin change it like any
--                               setting. enabled false hides the feature (every read answers reason 'off', the server does nothing). lock_writes false: codes
--                               are saved and shown, nothing goes to TTLock (the owner turns it on after the lock proof, his own yes). anon never reads the key.
--   door_codes                  one row per code. One active row (removed_at is null) per stay. The digits of a row never change: a new code is a new row and
--                               the old one is removed. The digits are wiped (code null) once the code is off the lock (or was never on it).
--   door_code_events            what happened to a code (set, changed, dates moved, on the lock, tested, sent, removed...). Never the digits.
--   door_code_nudges            the owner/admin alerts already claimed, one per reason and stay (or code, or lock event), so nothing is said twice.
--   door_lock_status            one row for the lock (per property; one in practice): battery and when it was read, gateway online, last good read, the
--                               current outage, the last entry (type and time, never digits). Written by the door-codes job on every run, even with
--                               lock_writes false: those reads never change the lock (owner, 24 Dec 2026 16:32: battery alert, lost-connection alert,
--                               stats card on Door code history).
--   battery to-do               at or under 30%: one open work order "Replace the door lock batteries" for the team (unassigned, so every staff role sees it
--                               in the task list through tasks_list_v1; no names), once per drop. The job closes it (and re-arms the alert) only above 35%,
--                               so a battery that wobbles around 30% does not alert again and again.
--   staff RPCs (authenticated)  staff_door_code_v1, staff_door_code_set_v1, staff_door_code_sent_v1, staff_door_code_test_v1, staff_door_code_history_v1,
--                               staff_door_code_allow_v1 ("Allow check-in now").
--   server RPCs (service_role)  door_codes_tick_v1 (booking changes, direct codes, the lock work list, the tests to check, alerts) and door_codes_report_v1
--                               (what TTLock answered, and the lock's state). The edge function door-codes calls them every 5 minutes. It never unlocks.
--   staff_door_lock_stats_v1    owner/admin: the stats card on Door code history (battery, connection, last entry, codes on the lock, the active code).
-- WHEN A CODE STARTS (owner, 24 Dec 2026: "check in code will activate the moment staff declares unit is ready or check in time is due"; the check-in-day
-- limit accepted; "a simple button ... that will allow the guest to check in"; "they can declare the unit ready and send the report later"):
--   start = the earlier of the unit ready moment and the stay's check-in time (its own, else the house time), never before the earlier guest's check-out,
--   and a unit marked ready on an earlier day waits for check-in day 00:00 (Manila). "Allow check-in now" (owner/admin) starts it at once, on any day.
--   Unit ready = the app's existing one-tap "Mark room ready" (staff_stay_marks kind room_ready, s137) or a sent cleaning report (cleaning_sessions,
--   submit-cleaning), whichever is first. Both are only read here: the press needs no report, the missing-report nudge and the pay stay on the report.
--   The code goes on the lock ahead of time with start = check-in time, so a lock offline at the ready press still opens at check-in time; the ready
--   press or Allow moves the start earlier with one keyboardPwd/change on the next pass (5 minutes). Every hour is whole (Manila): an earlier start is
--   rounded down, the earlier guest's check-out up.
-- A stay is calendar_events.uid of a confirmed stay (the same key staff_stay_people_v1 takes). Roles: owner and admin manage; cleaner and supplies (old value
-- laundry) only test, and see the digits only on the stay's check-in day (Manila) while the code is on the lock and not tested yet. No name is hard-coded.

do $g$
declare r text;
begin
  foreach r in array array['public.calendar_events', 'public.app_settings', 'public.staff_access_profiles', 'public.properties', 'public.booking_inquiries',
                           'public.guests', 'public.guest_profile_details', 'public.work_orders', 'public.staff_stay_marks', 'public.cleaning_sessions'] loop
    if to_regclass(r) is null then raise exception 'door codes: % is missing', r using errcode = '55000'; end if;
  end loop;
  foreach r in array array['public.r5_caller_role_v1()', 'public.r5_is_supplies_role(text)', 'public.current_staff_authorized(text,uuid)',
                           'public._stay_house_time_v1(text)', 'public.staff_stay_guest_id_v1(uuid,text,uuid,date,date)', 'public.staff_redact_v1(text)'] loop
    if to_regprocedure(r) is null then raise exception 'door codes: % is missing', r using errcode = '55000'; end if;
  end loop;
end $g$;

-- 1. Settings ---------------------------------------------------------------------------------------------------------------------------------------------
insert into public.app_settings (key, value, updated_at)
values ('door_codes', '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb, now())
on conflict (key) do nothing;
drop policy if exists app_settings_door_codes_closed_anon on public.app_settings;
create policy app_settings_door_codes_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'door_codes');

-- The three switches with their defaults. Only a json true turns lock_writes or auto_send_direct on; only a json false turns the feature off.
create or replace function public.door_codes_settings_v1(out enabled boolean, out lock_writes boolean, out auto_send_direct boolean)
language sql stable security definer set search_path = '' as $$
  with s as (select coalesce((select a.value from public.app_settings a where a.key = 'door_codes' and jsonb_typeof(a.value) = 'object'), '{}'::jsonb) v)
  select (s.v -> 'enabled') is distinct from 'false'::jsonb, coalesce((s.v -> 'lock_writes') = 'true'::jsonb, false),
         coalesce((s.v -> 'auto_send_direct') = 'true'::jsonb, false)
    from s;
$$;

-- 2. Tables -----------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.door_codes (
  id              uuid primary key default gen_random_uuid(),
  property_id     uuid not null references public.properties(id),
  stay_uid        text not null check (char_length(stay_uid) between 1 and 200),
  code            text check (code ~ '^[0-9]{4,9}$'),
  kind            text not null check (kind in ('generated', 'custom')),
  generated_from  text check (generated_from in ('phone', 'random')),
  lock_name       text check (char_length(lock_name) <= 60),
  valid_from      timestamptz not null,
  valid_to        timestamptz not null,
  lock_status     text not null default 'pending' check (lock_status in ('pending', 'on_lock', 'failed', 'removed')),
  lock_error      text check (char_length(lock_error) <= 200),
  lock_tried_at   timestamptz,
  on_lock_at      timestamptz,
  ttlock_pwd_id   bigint,
  set_by          uuid,
  set_at          timestamptz not null default now(),
  test_started_at timestamptz,
  test_started_by uuid,
  test_first_at   timestamptz,                                          -- the first Test tap: the lock records are read from here, so Try again keeps an entry seen late
  test_open_at    timestamptz,                                          -- a Test tap while the code waits to start: the code opens now for a short test (20 minutes at most)
  start_why       text check (start_why in ('checkin', 'ready', 'report', 'checkin_day', 'after_checkout', 'allowed', 'test')),
  allowed_at      timestamptz,                                          -- "Allow check-in now" (owner/admin): the code starts at this moment
  allowed_by      uuid,

  tested_at       timestamptz,
  sent_at         timestamptz,
  sent_by         uuid,
  removed_at      timestamptz,
  removed_reason  text check (removed_reason in ('changed', 'cancelled', 'ended', 'clash')),
  constraint door_codes_window check (valid_to > valid_from),
  constraint door_codes_digits_kept_until_removed check (code is not null or lock_status = 'removed'),
  constraint door_codes_removed_has_reason check ((removed_at is null) = (removed_reason is null))
);
create unique index if not exists door_codes_one_active_per_stay on public.door_codes (property_id, stay_uid) where removed_at is null;
create index if not exists door_codes_by_code on public.door_codes (property_id, code) where code is not null;
create index if not exists door_codes_by_stay on public.door_codes (property_id, stay_uid, set_at desc);
comment on table public.door_codes is
  'door_codes_20270206: guest door codes, one active per stay. Read and written only through the staff_door_code_* and door_codes_* functions. RLS on, no policy. The digits are wiped once the code is off the lock.';

create table if not exists public.door_code_events (
  id           bigint generated always as identity primary key,
  door_code_id uuid not null references public.door_codes(id) on delete cascade,
  at           timestamptz not null default now(),
  kind         text not null check (kind in ('set', 'changed', 'dates_moved', 'on_lock', 'lock_failed', 'test_started', 'tested', 'test_failed',
                                             'sent', 'unsent', 'removed', 'entry', 'start_moved', 'allowed_early')),
  by_user      uuid,
  detail       jsonb not null default '{}'::jsonb check (jsonb_typeof(detail) = 'object' and pg_column_size(detail) < 1024)
);
create index if not exists door_code_events_by_code on public.door_code_events (door_code_id, at);
comment on table public.door_code_events is 'door_codes_20270206: what happened to each door code. Never the digits.';

create table if not exists public.door_code_nudges (
  reason      text not null check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash',
                                             'battery_low', 'lock_unreachable', 'lock_back')),
  ref         text not null check (char_length(ref) between 1 and 260),  -- the stay uid, the code id (and the test start), or battery:/down:<start ms> for the lock
  property_id uuid not null,
  stay_uid    text,                                                     -- null for the lock's own alerts
  claimed_at  timestamptz not null default now(),
  sent_at     timestamptz,
  primary key (reason, ref)
);
comment on table public.door_code_nudges is 'door_codes_20270206: owner/admin door code alerts already claimed (claim before send; an unsent claim is taken again after an hour, for a day).';

alter table public.door_codes enable row level security;
alter table public.door_code_events enable row level security;
create table if not exists public.door_lock_status (
  property_id       uuid primary key references public.properties(id),
  battery           integer check (battery between 0 and 100),
  battery_at        timestamptz,
  battery_low_since timestamptz,                                         -- the current drop at or under 30%; null above 30%
  battery_todo_id   uuid,                                                -- the team to-do (work_orders) opened for that drop
  gateway_online    boolean,                                             -- null = not known (the gateway list could not be read)
  gateway_at        timestamptz,                                         -- when the gateway list was last asked (hourly; every 15 minutes while not online)
  last_ok_at        timestamptz,                                         -- the last run that signed in, read the lock and found the gateway online
  last_error        text check (char_length(last_error) <= 200),
  down_since        timestamptz,                                         -- the first failed run of the current outage; null when connected
  last_entry_at     timestamptz,
  last_entry_type   text check (last_entry_type ~ '^[a-z ]{2,20}$'),
  entry_read_at     timestamptz,                                         -- when the records were last read for the last entry (hourly)
  updated_at        timestamptz not null default now()
);
comment on table public.door_lock_status is
  'door_codes_20270206: the lock''s latest state, written by the door-codes job (read-only TTLock reads, also while lock_writes is false). No digits. RLS on, no policy.';

alter table public.door_code_nudges enable row level security;
alter table public.door_lock_status enable row level security;
revoke all on public.door_codes, public.door_code_events, public.door_code_nudges, public.door_lock_status from public, anon, authenticated, service_role;

-- 3. Internal helpers (no client grant) -------------------------------------------------------------------------------------------------------------------
-- Weak: one digit repeated (0000, 11111) or a straight run up or down (1234, 4321, 0123456).
create or replace function public.door_code_weak_v1(p_code text)
returns boolean language sql immutable set search_path = '' as $$
  select p_code is null or p_code !~ '^[0-9]{4,9}$' or p_code ~ '^(.)\1+$'
      or strpos('0123456789', p_code) > 0 or strpos('9876543210', p_code) > 0;
$$;

-- In use: the same digits on any other stay's code that is, or may be, on the lock (TTLock refuses the same code twice on one lock).
create or replace function public.door_code_in_use_v1(p_property_id uuid, p_code text, p_stay_uid text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.door_codes d
                  where d.property_id = p_property_id and d.code = p_code and d.lock_status <> 'removed' and d.stay_uid is distinct from p_stay_uid);
$$;

-- The confirmed stay a uid names, with what a code needs: dates, agreed check-out, direct or Airbnb, the guest's first name and phone digits.
create or replace function public.door_code_stay_v1(p_property_id uuid, p_uid text,
  out id uuid, out checkin_date date, out checkout_date date, out checkin_time time, out checkout_time time, out created_at timestamptz,
  out source text, out first_name text, out phone_digits text)
language plpgsql stable security definer set search_path = '' as $$
declare e public.calendar_events%rowtype; v_guest uuid;
begin
  select * into e from public.calendar_events c
   where c.property_id = p_property_id and c.uid = p_uid and c.status = 'confirmed' order by c.checkin_date desc, c.id limit 1;
  if not found then return; end if;
  id := e.id; checkin_date := e.checkin_date; checkout_date := e.checkout_date; checkin_time := e.checkin_time; checkout_time := e.checkout_time;
  created_at := e.created_at;
  source := case when e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)' then 'direct' else 'airbnb' end;
  v_guest := public.staff_stay_guest_id_v1(e.property_id, e.uid, e.linked_reservation_id, e.checkin_date, e.checkout_date);
  first_name := nullif(left(public.staff_redact_v1(split_part(btrim(coalesce(
                  (select nullif(btrim(d.display_name), '') from public.guest_profile_details d where d.guest_id = v_guest),
                  nullif(btrim(e.guest_name), ''), '')), ' ', 1)), 20), '');
  phone_digits := (select x from (values
                     (regexp_replace(coalesce(e.guest_phone, ''), '[^0-9]', '', 'g'), 1),
                     ((select regexp_replace(coalesce(b.guest_phone, ''), '[^0-9]', '', 'g') from public.booking_inquiries b
                        where e.uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text) limit 1), 2),
                     ((select regexp_replace(coalesce(g.phone, ''), '[^0-9]', '', 'g') from public.guests g where g.id = v_guest), 3)) t(x, o)
                   where char_length(coalesce(x, '')) >= 7 order by o limit 1);
end $$;

-- Unit ready for a stay: the first of (a) the app's one-tap "Mark room ready" (staff_stay_marks kind room_ready, item_key = the day it was pressed; written
-- by staff_room_ready_v1, s137: owner, admin, cleaner, inspector, maintenance; no report needed) and (b) a sent cleaning report that is not a mid-stay or
-- emergency clean (cleaning_sessions.cleaned_at, written by submit-cleaning). Only a mark or report from the earlier guest's check-out day (or, with no
-- earlier guest, the 30 days before) up to this stay's check-in day counts. Read only: nothing here changes either table.
create or replace function public.door_code_ready_v1(p_property_id uuid, p_uid text, out ready_at timestamptz, out ready_how text, out ready_by uuid)
language plpgsql stable security definer set search_path = '' as $$
declare e record; v_lo date; m record; r record;
begin
  select c.checkin_date into e from public.calendar_events c
   where c.property_id = p_property_id and c.uid = p_uid and c.status = 'confirmed' order by c.checkin_date desc, c.id limit 1;
  if not found then return; end if;
  v_lo := coalesce((select max(c.checkout_date) from public.calendar_events c
                     where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed' and c.checkout_date <= e.checkin_date), e.checkin_date - 30);
  select x.updated_at, x.updated_by into m from public.staff_stay_marks x
   where x.property_id = p_property_id and x.kind = 'room_ready' and x.stay_key = x.item_key and x.item_key ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
     and x.item_key::date between v_lo and e.checkin_date
   order by x.updated_at limit 1;
  select x.cleaned_at, x.submitted_by_user_id into r from public.cleaning_sessions x
   where x.property_id = p_property_id and coalesce(x.cleaning_type, 'turnover') not in ('mid_stay', 'emergency')
     and (x.cleaned_at at time zone 'Asia/Manila')::date between v_lo and e.checkin_date and (x.checkout_date is null or x.checkout_date >= v_lo)
   order by x.cleaned_at limit 1;
  if m.updated_at is not null and (r.cleaned_at is null or m.updated_at <= r.cleaned_at) then
    ready_at := m.updated_at; ready_how := 'ready'; ready_by := m.updated_by;
  elsif r.cleaned_at is not null then
    ready_at := r.cleaned_at; ready_how := 'report'; ready_by := r.submitted_by_user_id;
  end if;
end $$;

-- When the code works (owner, 24 Dec 2026). START, the earliest of:
--   the stay's check-in time (its own, else the house time)                                           start_why 'checkin'
--   unit ready (door_code_ready_v1: the one-tap mark or the cleaning report, whichever came first)    'ready' | 'report'
--     but a unit ready on an earlier day waits for check-in day 00:00 Manila (THE CHECK-IN-DAY LIMIT)  'checkin_day'
-- then never before the earlier guest's check-out (back to back)                                      'after_checkout'
-- then "Allow check-in now" (owner/admin; the app asks first if another stay is still in) and an open Test (the cleaner, 20 minutes at most, until the
-- test is seen) start it at that moment whatever the day                                              'allowed' | 'test'
-- An earlier start is rounded down to the hour, so it works at once; the earlier guest's check-out is rounded up, so two codes meet and never overlap.
-- END: the stay's own check-out (its date and agreed check-out time, else the house time), rounded up to the hour (owner, 24 Dec: ends at check-out).
-- Also given: the moments the card words need. A late check-out, a moved check-in, a ready mark, its undo, a report or Allow moves the code on the next pass.
create or replace function public.door_code_window_v1(p_property_id uuid, p_uid text, p_now timestamptz default now(),
  out valid_from timestamptz, out valid_to timestamptz, out start_why text, out checkin_at timestamptz, out ready_at timestamptz, out ready_how text,
  out ready_by uuid, out after_out timestamptz, out allowed_at timestamptz, out allowed_by uuid, out test_open boolean)
language plpgsql stable security definer set search_path = '' as $$
declare e record; d record; r record; v_out time := public._stay_house_time_v1('out'); v_day0 timestamptz; v timestamptz; v_why text;
begin
  select c.checkin_date, c.checkout_date, c.checkin_time, c.checkout_time into e from public.calendar_events c
   where c.property_id = p_property_id and c.uid = p_uid and c.status = 'confirmed' order by c.checkin_date desc, c.id limit 1;
  if not found then return; end if;
  v_day0 := e.checkin_date::timestamp at time zone 'Asia/Manila';
  checkin_at := (e.checkin_date + coalesce(e.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila';
  valid_from := date_trunc('hour', checkin_at, 'Asia/Manila'); start_why := 'checkin';
  valid_to := (e.checkout_date + coalesce(e.checkout_time, v_out)) at time zone 'Asia/Manila';
  if valid_to <> date_trunc('hour', valid_to, 'Asia/Manila') then valid_to := date_trunc('hour', valid_to, 'Asia/Manila') + interval '1 hour'; end if;

  select * into r from public.door_code_ready_v1(p_property_id, p_uid);
  ready_at := r.ready_at; ready_how := r.ready_how; ready_by := r.ready_by;
  if ready_at is not null then
    v := date_trunc('hour', ready_at, 'Asia/Manila'); v_why := ready_how;
    -- THE CHECK-IN-DAY LIMIT (owner, 24 Dec 2026, accepted): ready on an earlier day waits for check-in day 00:00. To remove it, delete this one line.
    if v < v_day0 then v := v_day0; v_why := 'checkin_day'; end if;
    if v < valid_from then valid_from := v; start_why := v_why; end if;
  end if;

  -- the latest computed check-out moment among the stays that end in the two days before check-in (an agreed late check-out counts; as other_until)
  select max((c.checkout_date + coalesce(c.checkout_time, v_out)) at time zone 'Asia/Manila') into after_out from public.calendar_events c
   where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed'
     and c.checkout_date between e.checkin_date - 2 and e.checkin_date;
  if after_out is not null then
    if after_out <> date_trunc('hour', after_out, 'Asia/Manila') then after_out := date_trunc('hour', after_out, 'Asia/Manila') + interval '1 hour'; end if;
    if after_out > valid_from then valid_from := after_out; start_why := 'after_checkout'; end if;
  end if;

  select x.allowed_at, x.allowed_by, x.test_open_at, x.tested_at into d from public.door_codes x
   where x.property_id = p_property_id and x.stay_uid = p_uid and x.removed_at is null;
  allowed_at := d.allowed_at; allowed_by := d.allowed_by;
  if d.allowed_at is not null and date_trunc('hour', d.allowed_at, 'Asia/Manila') < valid_from then
    valid_from := date_trunc('hour', d.allowed_at, 'Asia/Manila'); start_why := 'allowed';
  end if;
  test_open := d.test_open_at is not null and d.tested_at is null and p_now < d.test_open_at + interval '20 minutes';
  if test_open and date_trunc('hour', d.test_open_at, 'Asia/Manila') < valid_from then
    valid_from := date_trunc('hour', d.test_open_at, 'Asia/Manila'); start_why := 'test';
  end if;
  if valid_from >= valid_to then valid_from := valid_to - interval '1 hour'; end if;
end $$;

-- The proposed code: the last 4 digits of the guest's phone when it has one and they are neither weak nor in use; else 4 digits drawn from the stay's
-- own row id (stable between reads, so "Use" saves what was shown). p_salt > 0 skips the phone and draws again (after the lock refused a code).
create or replace function public.door_code_proposed_v1(p_property_id uuid, p_uid text, p_salt integer default 0, out code text, out generated_from text)
language plpgsql stable security definer set search_path = '' as $$
declare s record; v text; i int;
begin
  select * into s from public.door_code_stay_v1(p_property_id, p_uid);
  if s.id is null then return; end if;
  if coalesce(p_salt, 0) = 0 and s.phone_digits is not null then
    v := right(s.phone_digits, 4);
    if not public.door_code_weak_v1(v) and not public.door_code_in_use_v1(p_property_id, v, p_uid) then code := v; generated_from := 'phone'; return; end if;
  end if;
  for i in 0 .. 499 loop
    v := lpad(((('x' || substr(md5(s.id::text || '|' || s.created_at::text || '|' || coalesce(p_salt, 0) || '|' || i), 1, 7))::bit(28)::int) % 10000)::text, 4, '0');
    if not public.door_code_weak_v1(v) and not public.door_code_in_use_v1(p_property_id, v, p_uid) then code := v; generated_from := 'random'; return; end if;
  end loop;
end $$;

-- The name on the lock: first name, stay dates and a short stay reference ("Guest A 28-31 Dec 3F2A"). A lock record is matched to its stay by this name.
create or replace function public.door_code_lock_name_v1(p_first text, p_in date, p_out date, p_uid text)
returns text language sql stable set search_path = '' as $$
  select left(coalesce(nullif(btrim(p_first), ''), 'Guest'), 20) || ' '
      || case when date_trunc('month', p_in) = date_trunc('month', p_out) then to_char(p_in, 'FMDD') else to_char(p_in, 'FMDD Mon') end
      || '-' || to_char(p_out, 'FMDD Mon') || ' ' || upper(left(md5(coalesce(p_uid, '')), 4));
$$;

create or replace function public.door_code_event_v1(p_id uuid, p_kind text, p_by uuid default null, p_detail jsonb default '{}'::jsonb)
returns void language sql volatile security definer set search_path = '' as $$
  insert into public.door_code_events (door_code_id, kind, by_user, detail) values (p_id, p_kind, p_by, coalesce(p_detail, '{}'::jsonb));
$$;

-- A new code for a stay: the stay's active code (if any) is removed first ('changed' or 'clash'); a code that never reached the lock is wiped at once.
create or replace function public.door_code_put_v1(p_property_id uuid, p_uid text, p_code text, p_kind text, p_from text, p_by uuid, p_why text default 'changed')
returns uuid language plpgsql volatile security definer set search_path = '' as $$
declare s record; w record; old public.door_codes%rowtype; v_id uuid;
begin
  select * into s from public.door_code_stay_v1(p_property_id, p_uid);
  select * into w from public.door_code_window_v1(p_property_id, p_uid);
  select * into old from public.door_codes d where d.property_id = p_property_id and d.stay_uid = p_uid and d.removed_at is null for update;
  if found then
    update public.door_codes d set removed_at = now(), removed_reason = p_why,
           lock_status = case when d.ttlock_pwd_id is null then 'removed' else d.lock_status end,
           code = case when d.ttlock_pwd_id is null then null else d.code end
     where d.id = old.id;
    perform public.door_code_event_v1(old.id, 'removed', p_by, jsonb_build_object('reason', p_why));
  end if;
  -- an "Allow check-in now" stays with the stay when its code changes; an open test does not (a new code is tested again)
  insert into public.door_codes (property_id, stay_uid, code, kind, generated_from, lock_name, valid_from, valid_to, start_why, allowed_at, allowed_by, set_by)
  values (p_property_id, p_uid, p_code, p_kind, case when p_kind = 'generated' then p_from end,
          public.door_code_lock_name_v1(s.first_name, s.checkin_date, s.checkout_date, p_uid), w.valid_from, w.valid_to,
          w.start_why, old.allowed_at, old.allowed_by, p_by)
  returning id into v_id;
  select * into w from public.door_code_window_v1(p_property_id, p_uid);  -- again, for the new row (its Allow, no open test)
  update public.door_codes x set valid_from = w.valid_from, valid_to = w.valid_to, start_why = w.start_why where x.id = v_id;
  perform public.door_code_event_v1(v_id, case when old.id is null then 'set' else 'changed' end, p_by,
                                    jsonb_build_object('kind', p_kind) || case when p_why = 'clash' and old.id is not null then '{"reason": "clash"}'::jsonb else '{}'::jsonb end);
  if old.sent_at is not null then perform public.door_code_event_v1(v_id, 'unsent', p_by, '{"reason": "new code"}'::jsonb); end if;
  return v_id;
end $$;

create or replace function public.door_code_role_v1(p_user uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case when p.role in ('supplies', 'laundry') then 'supplies' else p.role end from public.staff_access_profiles p where p.user_id = p_user;
$$;

-- The test state the cleaner step draws: not_on_lock, ready, opening, waiting, tested, failed. Null without a code.
-- Opening: the Test tap came while the code waited to start (unit ready on an earlier day, or before the ready start reached the lock); the code opens
-- for the test on the next pass, and the 5-minute watch starts once the lock has taken the new start (door_codes_report_v1).
-- Waiting lasts until the job has looked after the 5 minutes: failed only once its test_failed claim exists for this tap (or the job stopped looking,
-- 15 minutes after the tap), so a code entered late in the 5 minutes is still found.
create or replace function public.door_code_test_state_v1(d public.door_codes, p_now timestamptz)
returns text language sql stable security definer set search_path = '' as $$
  select case when d.id is null then null when d.tested_at is not null then 'tested'
              when d.test_open_at is not null and p_now < d.test_open_at + interval '20 minutes' and d.lock_status <> 'failed'
               and (d.lock_status <> 'on_lock' or d.valid_from > p_now) then 'opening'
              when d.lock_status <> 'on_lock' then 'not_on_lock'
              when d.test_started_at is null then 'ready'
              when p_now >= d.test_started_at + interval '15 minutes'
                or exists (select 1 from public.door_code_nudges n
                            where n.reason = 'test_failed' and n.ref = d.id::text || ':' || (extract(epoch from d.test_started_at) * 1000)::bigint) then 'failed'
              else 'waiting' end;
$$;

-- Who calls, for which stay: {role, property_id, manage} or a reason. p_history also finds a stay that was cancelled.
create or replace function public.door_code_caller_v1(p_stay_uid text, p_history boolean default false,
  out role text, out property_id uuid, out manage boolean, out reason text)
language plpgsql stable security definer set search_path = '' as $$
declare v_n int;
begin
  role := public.r5_caller_role_v1();
  if auth.uid() is null or role is null or not (role in ('owner', 'admin', 'cleaner') or public.r5_is_supplies_role(role)) then reason := 'not_authorized'; return; end if;
  manage := role in ('owner', 'admin');
  if p_stay_uid is null or char_length(btrim(p_stay_uid)) not between 1 and 200 then reason := 'invalid_input'; return; end if;
  select count(distinct x.property_id), min(x.property_id::text)::uuid into v_n, property_id from public.calendar_events x
   where x.uid = p_stay_uid and (x.status = 'confirmed' or (p_history and x.status = 'cancelled'))
     and public.current_staff_authorized('read_operations', x.property_id);
  if v_n = 0 then
    -- a stay whose calendar row is gone still has its codes' history
    if p_history and manage then
      select min(d.property_id::text)::uuid into property_id from public.door_codes d where d.stay_uid = p_stay_uid and public.current_staff_authorized('read_operations', d.property_id);
    end if;
    if property_id is null then reason := 'stay_not_found'; return; end if;
  elsif v_n > 1 then property_id := null; reason := 'stay_ambiguous'; return;
  end if;
  if not (select s.enabled from public.door_codes_settings_v1() s) then reason := 'off'; return; end if;
end $$;

-- The days a cleaner or supplies may see the digits and test: the check-in day, and from the day the unit was marked ready for this stay up to it (so the
-- test comes right after the ready press, also on an earlier day).
create or replace function public.door_code_test_day_v1(p_property_id uuid, p_uid text, p_today date)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(s.checkin_date = p_today
                  or (s.checkin_date > p_today and (select r.ready_at from public.door_code_ready_v1(p_property_id, p_uid) r) is not null), false)
    from public.door_code_stay_v1(p_property_id, p_uid) s;
$$;

-- When the code starts, in the words the card needs: {at (the start now worked out; the lock gets it on the next pass), why, started, waits_for_day,
-- checkin_at, ready_at, ready_how ('ready'|'report'), ready_by_role, allowed_at, allowed_by_role, other_until (another stay still in the unit until then,
-- for the Allow confirm; null when none), test_open}.
create or replace function public.door_code_start_v1(p_property_id uuid, p_uid text, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare w record; v_out time := public._stay_house_time_v1('out');
begin
  select * into w from public.door_code_window_v1(p_property_id, p_uid, p_now);
  if w.valid_from is null then return null; end if;
  return jsonb_build_object('at', w.valid_from, 'why', w.start_why, 'started', w.valid_from <= p_now,
    'waits_for_day', w.start_why = 'checkin_day' and w.valid_from > p_now, 'checkin_at', w.checkin_at,
    'ready_at', w.ready_at, 'ready_how', w.ready_how, 'ready_by_role', case when w.ready_at is not null then public.door_code_role_v1(w.ready_by) end,
    'allowed_at', w.allowed_at, 'allowed_by_role', case when w.allowed_at is not null then public.door_code_role_v1(w.allowed_by) end,
    'other_until', (select max((c.checkout_date + coalesce(c.checkout_time, v_out)) at time zone 'Asia/Manila') from public.calendar_events c
                     where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed'
                       and c.checkin_date <= (p_now at time zone 'Asia/Manila')::date
                       and (c.checkout_date + coalesce(c.checkout_time, v_out)) at time zone 'Asia/Manila' > p_now),
    'test_open', w.test_open,
    -- Allow check-in now opens the day before check-in day (Manila); earlier the app hides it and the server refuses (too_early)
    'allow_too_early', (w.checkin_at at time zone 'Asia/Manila')::date > (p_now at time zone 'Asia/Manila')::date + 1);
end $$;

-- The read for one stay, for the caller's role (the shape of staff_door_code_v1).
create or replace function public.door_code_read_v1(p_property_id uuid, p_uid text, p_manage boolean)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; s record; w record; p record; cfg record; v_today date := public.manila_today(); v_err text; v_test text; v_day boolean;
begin
  select * into cfg from public.door_codes_settings_v1();
  select * into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_uid and x.removed_at is null;
  select * into s from public.door_code_stay_v1(p_property_id, p_uid);
  v_test := public.door_code_test_state_v1(d, now());
  if not p_manage then
    v_day := public.door_code_test_day_v1(p_property_id, p_uid, v_today);
    return jsonb_build_object('ok', true,
      'code', case when d.id is not null and v_day and d.tested_at is null and (d.lock_status = 'on_lock' or v_test = 'opening') then d.code end,
      'tested_at', d.tested_at, 'test_started_at', d.test_started_at, 'test', v_test, 'test_day', v_day);
  end if;
  v_err := case when d.id is null then null when d.lock_status = 'pending' and not cfg.lock_writes then 'Waiting for the lock test' else d.lock_error end;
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

revoke all on function public.door_codes_settings_v1(), public.door_code_weak_v1(text), public.door_code_in_use_v1(uuid,text,text),
  public.door_code_stay_v1(uuid,text), public.door_code_ready_v1(uuid,text), public.door_code_window_v1(uuid,text,timestamptz),
  public.door_code_test_day_v1(uuid,text,date), public.door_code_start_v1(uuid,text,timestamptz), public.door_code_proposed_v1(uuid,text,integer),
  public.door_code_lock_name_v1(text,date,date,text), public.door_code_event_v1(uuid,text,uuid,jsonb),
  public.door_code_put_v1(uuid,text,text,text,text,uuid,text), public.door_code_role_v1(uuid), public.door_code_test_state_v1(public.door_codes,timestamptz),
  public.door_code_caller_v1(text,boolean), public.door_code_read_v1(uuid,text,boolean)
  from public, anon, authenticated, service_role;

-- 4. Staff RPCs -------------------------------------------------------------------------------------------------------------------------------------------
-- staff_door_code_v1(stay uid). Owner/admin: {ok, code, kind, generated_from, lock_name, lock_status, lock_error, on_lock_at, valid_from, valid_to,
--   test_started_at, tested_at, test, sent_at, sent_by_role, proposed, proposed_from, source, required, lock_writes, auto_send_direct, start, last_clash_at,
--   history_n}. start: door_code_start_v1 (when the code starts and why).
-- Cleaner/supplies: {ok, code (on a test day while on the lock, or opening for a test, and not tested), tested_at, test_started_at, test, test_day}.
-- test_day: the check-in day, or from the unit ready press up to it. Anyone else {ok:false, reason}.
create or replace function public.staff_door_code_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  return public.door_code_read_v1(c.property_id, p_stay_uid, c.manage);
end $$;

-- Owner/admin: save a code. p_code null = the proposed code. Refused: invalid (not 4-9 digits), weak, in_use (another stay's code), ended (the stay's code
-- window is over). The same digits again change nothing. A new code goes on as pending; Sent goes back off (event unsent).
create or replace function public.staff_door_code_set_v1(p_stay_uid text, p_code text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; p record; w record; v_code text := nullif(btrim(coalesce(p_code, '')), ''); v_cur text;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  select * into w from public.door_code_window_v1(c.property_id, p_stay_uid);
  if w.valid_to is null or w.valid_to <= now() then return jsonb_build_object('ok', false, 'reason', 'ended'); end if;
  select * into p from public.door_code_proposed_v1(c.property_id, p_stay_uid);
  if v_code is null then v_code := p.code; end if;
  if v_code is null or v_code !~ '^[0-9]{4,9}$' then return jsonb_build_object('ok', false, 'reason', 'invalid'); end if;
  if public.door_code_weak_v1(v_code) then return jsonb_build_object('ok', false, 'reason', 'weak'); end if;
  if public.door_code_in_use_v1(c.property_id, v_code, p_stay_uid) then return jsonb_build_object('ok', false, 'reason', 'in_use'); end if;
  select d.code into v_cur from public.door_codes d where d.property_id = c.property_id and d.stay_uid = p_stay_uid and d.removed_at is null;
  if v_cur is distinct from v_code then
    perform public.door_code_put_v1(c.property_id, p_stay_uid, v_code, case when v_code = p.code then 'generated' else 'custom' end, p.generated_from, auth.uid());
  end if;
  return public.door_code_read_v1(c.property_id, p_stay_uid, true);
end $$;

-- Owner/admin: the Sent switch.
create or replace function public.staff_door_code_sent_v1(p_stay_uid text, p_sent boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_sent is null then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  if p_sent and d.sent_at is null then
    update public.door_codes x set sent_at = now(), sent_by = auth.uid() where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'sent', auth.uid());
  elsif not p_sent and d.sent_at is not null then
    update public.door_codes x set sent_at = null, sent_by = null where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'unsent', auth.uid());
  end if;
  return public.door_code_read_v1(c.property_id, p_stay_uid, true);
end $$;

-- Cleaner/supplies (on the check-in day, or from the unit ready press up to it) and owner/admin: "Test the code" opens a 5-minute window; the server ticks
-- it when TTLock reports the code. While the code waits to start (ready on an earlier day: it waits for check-in day), the tap opens it for the test:
-- the next pass moves its start to now (one keyboardPwd/change), the 5 minutes count from when the lock has it, and once the test is seen (or 20
-- minutes on) the start goes back (a second change). On the check-in day after a ready press the start is already now: no extra call.
-- A tap while a test still waits changes nothing. Try again (after failed) opens a new window, but the records are still read from the first tap
-- (test_first_at), so an entry that reached the lock during the earlier wait is not thrown away. Try again while the open window has under 6 minutes
-- left opens it afresh from now (so the 5 minutes are not cut short). Never opened before the earlier guest's check-out (after_out): refused
-- earlier_guest while they are still due in the unit (a ready press on the check-out day before they left).
create or replace function public.staff_door_code_test_v1(p_stay_uid text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; w record; v_open boolean;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  if d.lock_status <> 'on_lock' then return jsonb_build_object('ok', false, 'reason', 'not_on_lock'); end if;
  if not c.manage then
    if not public.door_code_test_day_v1(c.property_id, p_stay_uid, public.manila_today()) then return jsonb_build_object('ok', false, 'reason', 'not_checkin_day'); end if;
  end if;
  if d.tested_at is null and public.door_code_test_state_v1(d, now()) not in ('waiting', 'opening') then
    select * into w from public.door_code_window_v1(c.property_id, p_stay_uid, now());
    -- open the code for the test: it waits to start, or its open window (20 minutes) has under 6 minutes left
    v_open := d.valid_from > now() or w.valid_from > now()
              or (w.start_why = 'test' and d.test_open_at is not null and d.test_open_at + interval '14 minutes' <= now());
    if v_open and w.after_out is not null and now() < w.after_out then return jsonb_build_object('ok', false, 'reason', 'earlier_guest'); end if;
    update public.door_codes x set test_started_at = now(), test_started_by = auth.uid(), test_first_at = coalesce(x.test_first_at, now()),
           test_open_at = case when v_open then now() else x.test_open_at end
     where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'test_started', auth.uid(), case when v_open then '{"open": true}'::jsonb else '{}'::jsonb end);
  end if;
  return public.door_code_read_v1(c.property_id, p_stay_uid, c.manage);
end $$;

-- Owner/admin: "Allow check-in now". One tap starts this stay's code now, from the day before check-in day, also before the earlier guest's check-out
-- (the app asks once when another stay is still in the unit: start.other_until). The lock gets the new start on the next pass (one keyboardPwd/change).
-- Kept with the stay if its code changes. Refused: no_code, started (the code already works), too_early (before the day before check-in day, Manila;
-- the app hides the button then: start.allow_too_early). Door code history says who allowed it (role word).
create or replace function public.staff_door_code_allow_v1(p_stay_uid text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; w record;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  perform pg_advisory_xact_lock(hashtext('door_codes:' || c.property_id::text));
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  select * into w from public.door_code_window_v1(c.property_id, p_stay_uid);
  if w.valid_from <= now() and w.start_why <> 'test' then return jsonb_build_object('ok', false, 'reason', 'started'); end if;
  if (w.checkin_at at time zone 'Asia/Manila')::date > public.manila_today() + 1 then return jsonb_build_object('ok', false, 'reason', 'too_early'); end if;
  update public.door_codes x set allowed_at = now(), allowed_by = auth.uid() where x.id = d.id;
  perform public.door_code_event_v1(d.id, 'allowed_early', auth.uid());
  return public.door_code_read_v1(c.property_id, p_stay_uid, true);
end $$;

-- Owner/admin: this stay's codes first, then up to 10 earlier stays (newest first). A removed code keeps its label, never its digits.
-- {ok, stays:[{stay_uid, this_stay, first_name, checkin_date, checkout_date, source, codes:[{code, kind, generated_from, lock_name, valid_from, valid_to,
--  lock_status, set_by_role, set_at, on_lock_at, tested_at, tested_by_role, sent_at, sent_by_role, removed_at, removed_reason,
--  events:[{at, kind, by_role, detail}]}]}]}. set_by_role 'system' = the server; sent_by_role 'automatic' = sent by the system.
create or replace function public.staff_door_code_history_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; v_in date;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid, true);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select max(x.checkin_date) into v_in from public.calendar_events x where x.property_id = c.property_id and x.uid = p_stay_uid;
  return jsonb_build_object('ok', true, 'stays', coalesce((
    select jsonb_agg(st.j order by st.this_stay desc, st.ci desc nulls last, st.uid)
      from (select u.uid, u.uid = p_stay_uid as this_stay, e.checkin_date as ci,
                   jsonb_build_object('stay_uid', u.uid, 'this_stay', u.uid = p_stay_uid,
                     'first_name', (select s.first_name from public.door_code_stay_v1(c.property_id, u.uid) s),
                     'checkin_date', e.checkin_date, 'checkout_date', e.checkout_date,
                     'source', case when e.source = 'direct' or u.uid ~* '^(direct:|cascade-direct-)' then 'direct' when e.source is null then null else 'airbnb' end,
                     'codes', (select jsonb_agg(jsonb_build_object(
                                 'code', case when d.removed_at is null then d.code end, 'kind', d.kind, 'generated_from', d.generated_from, 'lock_name', d.lock_name,
                                 'valid_from', d.valid_from, 'valid_to', d.valid_to, 'lock_status', d.lock_status,
                                 'set_by_role', coalesce(public.door_code_role_v1(d.set_by), 'system'), 'set_at', d.set_at, 'on_lock_at', d.on_lock_at,
                                 'tested_at', d.tested_at, 'tested_by_role', case when d.tested_at is not null then public.door_code_role_v1(d.test_started_by) end,
                                 'sent_at', d.sent_at, 'sent_by_role', case when d.sent_at is null then null when d.sent_by is null then 'automatic' else public.door_code_role_v1(d.sent_by) end,
                                 'removed_at', d.removed_at, 'removed_reason', d.removed_reason,
                                 'events', (select coalesce(jsonb_agg(jsonb_build_object('at', ev.at, 'kind', ev.kind,
                                              'by_role', coalesce(public.door_code_role_v1(ev.by_user), 'system'), 'detail', ev.detail) order by ev.at desc, ev.id desc), '[]'::jsonb)
                                              from public.door_code_events ev where ev.door_code_id = d.id))
                               order by d.set_at desc, d.id)
                               from public.door_codes d where d.property_id = c.property_id and d.stay_uid = u.uid)) as j
              from (select distinct d.stay_uid as uid from public.door_codes d where d.property_id = c.property_id
                     union select p_stay_uid) u
              left join lateral (select x.checkin_date, x.checkout_date, x.source from public.calendar_events x
                                  where x.property_id = c.property_id and x.uid = u.uid order by (x.status = 'confirmed') desc, x.checkin_date desc limit 1) e on true
             where u.uid = p_stay_uid
                or (exists (select 1 from public.door_codes d where d.property_id = c.property_id and d.stay_uid = u.uid)
                    and (v_in is null or e.checkin_date is null or e.checkin_date < v_in))
             order by u.uid = p_stay_uid desc, e.checkin_date desc nulls last
             limit 11) st), '[]'::jsonb));
end $$;

-- 5. Server RPCs (the door-codes edge function, service role) -----------------------------------------------------------------------------------------------
-- door_codes_tick_v1(p_now): one pass. Returns {ok, enabled, lock_writes, jobs, tests, nudges}.
--   1. direct stays (confirmed, not checked in yet: check-in today or later, Manila) without a code get the proposed code (set_by null = the system).
--      A stay already checked in never gets one by itself (the guest in the unit keeps the way they came in).
--   2. each active code follows its stay: stay gone or cancelled -> removed ('cancelled'); dates or name changed -> new window/name, back to pending
--      (event dates_moved); window over -> removed ('ended'). A removed code that never reached the lock is wiped at once.
--   3. jobs (only when lock_writes): delete first, then add and change. A failed code is tried again after 15 minutes.
--      [{id, op: add|change|delete, code (add only), name, start_ms, end_ms, pwd_id}]
--   4. tests: codes whose Test was tapped in the last 15 minutes and not seen yet: [{id, code, since_ms (the first tap), expired (5 minutes passed)}].
--   5. nudges claimed for owner/admin: [{reason, ref, stay_uid}], only for stays arriving today or later (a guest already in is never pushed about):
--      airbnb_no_code (Airbnb stay arriving within 30 days, no code; only while lock_writes is on, so it first fires once codes really reach the lock),
--      not_sent_24h (day before check-in, from 24 h before) and not_sent_today (check-in
--      day from 8 AM), the last two only while the stay's code is on the lock and not sent. Direct stays are left out of the Sent nudges once
--      auto_send_direct is on.
--   6. reads: which read-only lock reads this run makes, to stay well under TTLock's 30,000 calls a month: {gateway (the gateway list: hourly, every
--      15 minutes while it is not known to be online), entry (the records for the last entry: hourly)}. Sign-in and the lock list run every time.
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb;
begin
  select * into cfg from public.door_codes_settings_v1();
  if not cfg.enabled then
    return jsonb_build_object('ok', true, 'enabled', false, 'lock_writes', cfg.lock_writes, 'jobs', '[]'::jsonb, 'tests', '[]'::jsonb, 'nudges', '[]'::jsonb,
                              'reads', '{"gateway": false, "entry": false}'::jsonb);
  end if;
  perform pg_advisory_xact_lock(hashtext('door_codes_tick'));

  -- 1. direct stays get their code
  for r in select e.property_id, e.uid from public.calendar_events e
            where e.status = 'confirmed' and (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)') and e.checkin_date >= v_today
              and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null)
            order by e.checkin_date, e.uid loop
    perform pg_advisory_xact_lock(hashtext('door_codes:' || r.property_id::text));
    select * into w from public.door_code_window_v1(r.property_id, r.uid, p_now);
    continue when w.valid_to is null or w.valid_to <= p_now;
    select * into p from public.door_code_proposed_v1(r.property_id, r.uid);
    continue when p.code is null;
    perform public.door_code_put_v1(r.property_id, r.uid, p.code, 'generated', p.generated_from, null);
  end loop;

  -- 2. codes follow their stays
  for r in select d.* from public.door_codes d where d.removed_at is null order by d.set_at for update loop
    select * into s from public.door_code_stay_v1(r.property_id, r.stay_uid);
    if s.id is null then
      update public.door_codes d set removed_at = p_now, removed_reason = 'cancelled' where d.id = r.id;
      perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "cancelled"}'::jsonb);
      continue;
    end if;
    select * into w from public.door_code_window_v1(r.property_id, r.stay_uid, p_now);
    v_name := public.door_code_lock_name_v1(s.first_name, s.checkin_date, s.checkout_date, r.stay_uid);
    if w.valid_from is distinct from r.valid_from or w.valid_to is distinct from r.valid_to or v_name is distinct from r.lock_name then
      update public.door_codes d set valid_from = w.valid_from, valid_to = w.valid_to, lock_name = v_name, start_why = w.start_why,
             lock_status = case when d.lock_status = 'on_lock' then 'pending' else d.lock_status end
       where d.id = r.id;
      -- the booking moved (dates, check-in or check-out time): dates_moved. Only the start moved, by unit ready, its undo, a report, Allow or a test:
      -- start_moved with the reason. A report after the ready press moves nothing (the start is already the earlier one): no event, no lock call.
      if w.valid_to is distinct from r.valid_to
         or (w.valid_from is distinct from r.valid_from and w.start_why is not distinct from r.start_why and w.start_why in ('checkin', 'checkin_day', 'after_checkout')) then
        perform public.door_code_event_v1(r.id, 'dates_moved');
      elsif w.valid_from is distinct from r.valid_from then
        perform public.door_code_event_v1(r.id, 'start_moved', null, jsonb_build_object('why', w.start_why, 'was', r.start_why, 'earlier', w.valid_from < r.valid_from));
      end if;
    end if;
    if p_now >= w.valid_to then
      update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
      perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
    end if;
  end loop;
  update public.door_codes d set lock_status = 'removed', code = null
   where d.removed_at is not null and d.lock_status <> 'removed' and d.ttlock_pwd_id is null;

  -- 3. the lock work list
  if cfg.lock_writes then
    select coalesce(jsonb_agg(j.x order by j.o, j.at), '[]'::jsonb) into v_jobs from (
      select case when d.removed_at is not null then 0 else 1 end o, d.set_at at,
             jsonb_build_object('id', d.id,
               'op', case when d.removed_at is not null then 'delete' when d.ttlock_pwd_id is null then 'add' else 'change' end,
               'code', case when d.removed_at is null and d.ttlock_pwd_id is null then d.code end,
               'name', d.lock_name,
               'start_ms', (extract(epoch from d.valid_from) * 1000)::bigint, 'end_ms', (extract(epoch from d.valid_to) * 1000)::bigint,
               'pwd_id', d.ttlock_pwd_id) x
        from public.door_codes d
       where d.lock_status <> 'removed'
         and (d.lock_status <> 'failed' or d.lock_tried_at is null or d.lock_tried_at <= p_now - interval '15 minutes')
         and ((d.removed_at is not null and d.ttlock_pwd_id is not null)
              or (d.removed_at is null and d.lock_status in ('pending', 'failed')))) j;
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
  with c as (
    update public.door_code_nudges n set claimed_at = p_now
     where n.sent_at is null and n.claimed_at <= p_now - interval '1 hour' and n.claimed_at > p_now - interval '1 day'
       and (cfg.lock_writes or n.reason <> 'airbnb_no_code')
    returning n.reason, n.ref, n.stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges,
    'reads', public.door_lock_reads_v1(public.door_lock_property_v1(null), p_now));
end $$;

-- The lock's own state (owner, 24 Dec 2026 16:32). The property the lock belongs to: the one given, else the active property with the most confirmed stays.
create or replace function public.door_lock_property_v1(p_property_id uuid default null)
returns uuid language sql stable security definer set search_path = '' as $$
  select coalesce(p_property_id, (select x.id from public.properties x where x.is_active
                                   order by (select count(*) from public.calendar_events c where c.property_id = x.id and c.status = 'confirmed') desc, x.id limit 1));
$$;

-- door_lock_reads_v1: which read-only reads the next run makes ({gateway, entry}), to stay well under TTLock's free 30,000 calls a month. Sign-in and the
--   lock list (battery) run every 5 minutes; the gateway list hourly, and every 15 minutes while the gateway is not known to be online (so a gateway back
--   online is seen soon); the records for the last entry hourly (a waiting Test reads them on its own).
create or replace function public.door_lock_reads_v1(p_property_id uuid, p_now timestamptz)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'gateway', s.gateway_at is null or s.gateway_at <= p_now - interval '55 minutes'
               or (s.gateway_online is distinct from true and s.gateway_at <= p_now - interval '14 minutes'),
    'entry', s.entry_read_at is null or s.entry_read_at <= p_now - interval '55 minutes')
    from (select 1) one left join public.door_lock_status s on s.property_id = p_property_id;
$$;

-- door_lock_status_put_v1: one run's read-only lock reads. p_read {ok (signed in and the lock read), step ('secrets'|'sign_in'|'lock' when not ok), errcode,
--   battery (0-100), gateway_online (true|false|null; the key is left out on a run that did not ask the gateway list), entry_read (true when the records
--   were read for the last entry), last_entry_at_ms, last_entry_type}. Returns the alerts claimed here: [{reason, ref, stay_uid: null}].
--   connected = ok and the gateway is not offline (on a run that did not ask, the last answer stands). Down (a failed run) for 30 minutes in a row ->
--   lock_unreachable, once per outage. Back -> lock_back, only when lock_unreachable went out (an alert that never went is dropped instead: claimed_at
--   -infinity, never re-claimed).
--   battery at or under 30% -> battery_low and the team to-do, once per drop; above 35% (new batteries) -> the to-do closes by itself and the alert re-arms.
create or replace function public.door_lock_status_put_v1(p_property_id uuid, p_read jsonb, p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  s public.door_lock_status%rowtype; v_read_ok boolean; v_gw boolean; v_batt int; v_ok boolean; v_err text; v_down timestamptz;
  v_entry_at timestamptz; v_entry_type text; v_low timestamptz; v_todo uuid; v_ref text; v_sent timestamptz; v_one jsonb; v_nudges jsonb := '[]'::jsonb;
begin
  if p_property_id is null or jsonb_typeof(p_read) is distinct from 'object' then return v_nudges; end if;
  insert into public.door_lock_status (property_id, updated_at) values (p_property_id, p_now) on conflict (property_id) do nothing;
  select * into s from public.door_lock_status x where x.property_id = p_property_id for update;
  v_read_ok := (p_read -> 'ok') = 'true'::jsonb;
  v_gw := case when not (p_read ? 'gateway_online') then s.gateway_online
                when (p_read -> 'gateway_online') = 'true'::jsonb then true when (p_read -> 'gateway_online') = 'false'::jsonb then false end;
  v_batt := case when v_read_ok and p_read ->> 'battery' ~ '^[0-9]{1,3}$' and (p_read ->> 'battery')::int <= 100 then (p_read ->> 'battery')::int end;
  v_entry_at := case when p_read ->> 'last_entry_at_ms' ~ '^[0-9]{10,15}$' then to_timestamp((p_read ->> 'last_entry_at_ms')::bigint / 1000.0) end;
  v_entry_type := case when p_read ->> 'last_entry_type' ~ '^[a-z ]{2,20}$' then p_read ->> 'last_entry_type' end;
  v_ok := v_read_ok and v_gw is distinct from false;
  v_err := case when v_ok then null when v_read_ok then 'The gateway is offline'
                else case p_read ->> 'step' when 'secrets' then 'TTLock secrets are missing' when 'sign_in' then 'TTLock sign-in failed' else 'The lock could not be read' end
                     || case when p_read ->> 'errcode' ~ '^-?[0-9]{1,6}$' then ' (' || (p_read ->> 'errcode') || ')' else '' end end;

  -- connection
  v_down := s.down_since;
  if v_ok then
    if s.down_since is not null then
      v_ref := 'down:' || ((extract(epoch from s.down_since) * 1000)::bigint)::text;
      select n.sent_at into v_sent from public.door_code_nudges n where n.reason = 'lock_unreachable' and n.ref = v_ref;
      if found and v_sent is not null then
        insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values ('lock_back', v_ref, p_property_id, null, p_now)
        on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
        v_nudges := v_nudges || coalesce(v_one, '[]'::jsonb); v_one := null;
      elsif found then  -- dropped: claimed at -infinity, so the hourly re-claim never picks it up again
        update public.door_code_nudges n set claimed_at = '-infinity' where n.reason = 'lock_unreachable' and n.ref = v_ref and n.sent_at is null;
      end if;
    end if;
    v_down := null;
  else
    v_down := coalesce(s.down_since, p_now);
    if p_now >= v_down + interval '30 minutes' then
      insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
      values ('lock_unreachable', 'down:' || ((extract(epoch from v_down) * 1000)::bigint)::text, p_property_id, null, p_now)
      on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
      v_nudges := v_nudges || coalesce(v_one, '[]'::jsonb); v_one := null;
    end if;
  end if;

  -- battery
  v_low := s.battery_low_since; v_todo := s.battery_todo_id;
  if v_batt is not null and v_batt <= 30 and s.battery_low_since is null then
    v_low := p_now;
    v_ref := 'battery:' || ((extract(epoch from p_now) * 1000)::bigint)::text;
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values ('battery_low', v_ref, p_property_id, null, p_now)
    on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
    v_nudges := v_nudges || coalesce(v_one, '[]'::jsonb); v_one := null;
    -- the team to-do: unassigned, no guest, so every staff role sees it in the task list (tasks_list_v1) and can tick it
    insert into public.work_orders (property_id, source_kind, source_ref, title, description, priority, blocks_arrival, due_at, status, idempotency_key)
    values (p_property_id, 'manual', 'door_lock_battery', 'Replace the door lock batteries',
            'The door lock battery read ' || v_batt || '% on ' || to_char(p_now at time zone 'Asia/Manila', 'FMDD Mon YYYY')
              || '. Put in fresh batteries; this closes by itself once the lock reads above 35%.',
            'high', false, p_now, 'open', 'door_battery:' || p_property_id::text || ':' || ((extract(epoch from p_now) * 1000)::bigint)::text)
    on conflict (idempotency_key) do nothing returning id into v_todo;
  elsif v_batt is not null and v_batt > 35 and s.battery_low_since is not null then
    update public.work_orders w set status = 'resolved', resolved_at = p_now, updated_at = p_now, version = w.version + 1,
           resolution = 'Closed by itself: the door lock battery reads ' || v_batt || '%.'
     where w.id = s.battery_todo_id and w.status in ('open', 'in_progress', 'awaiting_external');
    -- an alert for that drop that never went out is no longer worth sending
    update public.door_code_nudges n set claimed_at = '-infinity'
     where n.reason = 'battery_low' and n.sent_at is null and n.ref = 'battery:' || ((extract(epoch from s.battery_low_since) * 1000)::bigint)::text;
    v_low := null; v_todo := null;
  end if;

  update public.door_lock_status x set
    battery = coalesce(v_batt, x.battery), battery_at = case when v_batt is not null then p_now else x.battery_at end,
    battery_low_since = v_low, battery_todo_id = v_todo,
    gateway_online = case when v_read_ok then coalesce(v_gw, x.gateway_online) else x.gateway_online end,
    gateway_at = case when v_read_ok and p_read ? 'gateway_online' then p_now else x.gateway_at end,
    entry_read_at = case when v_read_ok and (p_read -> 'entry_read') = 'true'::jsonb then p_now else x.entry_read_at end,
    last_ok_at = case when v_ok then p_now else x.last_ok_at end, last_error = v_err, down_since = v_down,
    last_entry_type = case when v_entry_at > coalesce(x.last_entry_at, '-infinity'::timestamptz) and v_entry_type is not null then v_entry_type else x.last_entry_type end,
    last_entry_at = case when v_entry_at > coalesce(x.last_entry_at, '-infinity'::timestamptz) and v_entry_type is not null then v_entry_at else x.last_entry_at end,
    updated_at = p_now
   where x.property_id = p_property_id;
  return v_nudges;
end $$;

-- staff_door_lock_stats_v1(): owner/admin, the card on top of Door code history. {ok, battery, battery_at, gateway_online, connection ('ok'|'down'|'unknown'),
--   down_since, last_ok_at, last_entry_at, last_entry_type, codes_on_lock, active: {stay_uid, first_name, lock_status, tested_at, sent_at} | null, battery_todo_open,
--   lock_writes (false: a pending code is waiting for the lock test, not a fault)}.
--   connection: unknown until the job has read the lock, or when it has not run for 30 minutes; down after 30 minutes of failed runs (down_since then set).
--   p_property_id is optional (the app sends none; one lock).
create or replace function public.staff_door_lock_stats_v1(p_property_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_prop uuid; s public.door_lock_status%rowtype; d public.door_codes%rowtype; v_now timestamptz := now(); v_conn text;
begin
  if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  v_prop := public.door_lock_property_v1(p_property_id);
  if v_prop is null or not public.current_staff_authorized('read_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if not (select x.enabled from public.door_codes_settings_v1() x) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  select * into s from public.door_lock_status x where x.property_id = v_prop;
  v_conn := case when s.property_id is null or s.updated_at < v_now - interval '30 minutes' or (s.last_ok_at is null and s.down_since is null) then 'unknown'
                 when s.down_since is not null and s.down_since <= v_now - interval '30 minutes' then 'down' else 'ok' end;
  select * into d from public.door_codes x where x.property_id = v_prop and x.removed_at is null and x.valid_to > v_now order by x.valid_from, x.set_at limit 1;
  return jsonb_build_object('ok', true,
    'battery', s.battery, 'battery_at', s.battery_at, 'gateway_online', s.gateway_online, 'connection', v_conn,
    'down_since', case when v_conn = 'down' then s.down_since end, 'last_ok_at', s.last_ok_at,
    'last_entry_at', s.last_entry_at, 'last_entry_type', s.last_entry_type,
    'codes_on_lock', (select count(*)::int from public.door_codes x where x.property_id = v_prop and x.ttlock_pwd_id is not null and x.lock_status <> 'removed'),
    'active', case when d.id is null then null else jsonb_build_object('stay_uid', d.stay_uid,
                'first_name', (select st.first_name from public.door_code_stay_v1(v_prop, d.stay_uid) st),
                'lock_status', d.lock_status, 'tested_at', d.tested_at, 'sent_at', d.sent_at) end,
    'battery_todo_open', coalesce((select w.status in ('open', 'in_progress', 'awaiting_external') from public.work_orders w where w.id = s.battery_todo_id), false),
    'lock_writes', (select x.lock_writes from public.door_codes_settings_v1() x));
end $$;

revoke all on function public.door_lock_property_v1(uuid), public.door_lock_reads_v1(uuid,timestamptz), public.door_lock_status_put_v1(uuid,jsonb,timestamptz)
  from public, anon, authenticated, service_role;

-- door_codes_report_v1(p_report): what the server saw. {lock:[{id, op, ok, pwd_id, errcode, errmsg}], tests:[{id, seen, at_ms}], nudges_sent:[{reason, ref}],
--   status: {ok, step, errcode, battery, gateway_online, last_entry_at_ms, last_entry_type} (door_lock_status_put_v1)}.
--   add/change ok -> on_lock (event on_lock); delete ok -> removed, digits wiped. A delete TTLock answers "passcode does not exist" (-3008, -1007, or
--   those words) counts as removed too: the code is not on the lock, so it is not retried or counted. Not ok -> failed with "errcode errmsg" (event lock_failed and one
--   alert the first time); a generated code TTLock refused as a duplicate (-3007) that was never sent is replaced by a new random code (alert code_clash).
--   test seen -> tested_at (event tested); not seen once the 5 minutes passed -> event test_failed and one alert per Test tap.
-- Returns {ok, nudges:[{reason, ref, stay_uid}]} claimed here, for the server to send now.
create or replace function public.door_codes_report_v1(p_report jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  x jsonb; d public.door_codes%rowtype; v_now timestamptz := now(); v_err text; v_ok boolean; v_new uuid; v_salt int; p record; v_ref text; i int;
  v_one jsonb; v_nudges jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(p_report) is distinct from 'object' then raise exception 'door codes report: an object is needed' using errcode = '22023'; end if;
  for x in select * from jsonb_array_elements(case when jsonb_typeof(p_report -> 'lock') = 'array' then p_report -> 'lock' else '[]'::jsonb end) loop
    continue when coalesce(x ->> 'id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
    select * into d from public.door_codes c where c.id = (x ->> 'id')::uuid for update;
    continue when not found or d.lock_status = 'removed';
    v_ok := (x -> 'ok') = 'true'::jsonb;
    if not v_ok and x ->> 'op' = 'delete' and d.removed_at is not null
       and (x ->> 'errcode' in ('-3008', '-1007') or coalesce(x ->> 'errmsg', '') ~* '(does not exist|not exist|no password data)') then
      update public.door_codes c set lock_status = 'removed', code = null, lock_error = null, lock_tried_at = v_now where c.id = d.id;
    elsif v_ok and x ->> 'op' = 'delete' then
      update public.door_codes c set lock_status = 'removed', code = null, lock_error = null, lock_tried_at = v_now where c.id = d.id;
    elsif v_ok and x ->> 'op' in ('add', 'change') and d.removed_at is null then
      update public.door_codes c set lock_status = 'on_lock', lock_error = null, lock_tried_at = v_now, on_lock_at = v_now,
             ttlock_pwd_id = coalesce(case when x ->> 'pwd_id' ~ '^[0-9]{1,18}$' then (x ->> 'pwd_id')::bigint end, c.ttlock_pwd_id),
             -- a test opened the waiting code: the lock has it now, so the 5-minute watch starts here
             test_started_at = case when c.test_open_at is not null and c.tested_at is null and v_now < c.test_open_at + interval '20 minutes'
                                         and c.valid_from <= v_now then v_now else c.test_started_at end
       where c.id = d.id;
      perform public.door_code_event_v1(d.id, 'on_lock', null, jsonb_build_object('op', x ->> 'op'));
    elsif not v_ok then
      v_err := left(btrim(concat_ws(' ', case when x ->> 'errcode' ~ '^-?[0-9]{1,6}$' then x ->> 'errcode' end,
                                    regexp_replace(regexp_replace(coalesce(x ->> 'errmsg', ''), '[^[:alnum:] .,:;''()_-]', '', 'g'), '[0-9]{4,}', '#', 'g'))), 200);
      if x ->> 'op' = 'add' and x ->> 'errcode' = '-3007' and d.kind = 'generated' and d.sent_at is null and d.removed_at is null then
        perform public.door_code_event_v1(d.id, 'lock_failed', null, jsonb_build_object('op', 'add', 'errcode', -3007));
        -- draw again (never the phone, never the refused digits); the old row is removed and wiped by door_code_put_v1
        select count(*)::int into v_salt from public.door_codes c where c.property_id = d.property_id and c.stay_uid = d.stay_uid and c.removed_reason = 'clash';
        for i in 1 .. 3 loop
          select * into p from public.door_code_proposed_v1(d.property_id, d.stay_uid, v_salt + i);
          exit when p.code is distinct from d.code;
        end loop;
        if p.code is not null and p.code is distinct from d.code then
          v_new := public.door_code_put_v1(d.property_id, d.stay_uid, p.code, 'generated', p.generated_from, null, 'clash');
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values ('code_clash', v_new::text, d.property_id, d.stay_uid, v_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          v_nudges := v_nudges || coalesce(v_one, '[]'::jsonb); v_one := null;
        else
          update public.door_codes c set lock_status = 'failed', lock_error = coalesce(nullif(v_err, ''), 'TTLock refused the code'), lock_tried_at = v_now where c.id = d.id;
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values ('lock_failed', d.id::text, d.property_id, d.stay_uid, v_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          v_nudges := v_nudges || coalesce(v_one, '[]'::jsonb); v_one := null;
        end if;
      else
        update public.door_codes c set lock_status = 'failed', lock_error = coalesce(nullif(v_err, ''), 'TTLock did not answer'), lock_tried_at = v_now where c.id = d.id;
        if d.lock_status <> 'failed' then
          perform public.door_code_event_v1(d.id, 'lock_failed', null, jsonb_build_object('op', x ->> 'op') ||
            case when x ->> 'errcode' ~ '^-?[0-9]{1,6}$' then jsonb_build_object('errcode', (x ->> 'errcode')::int) else '{}'::jsonb end);
        end if;
        insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values ('lock_failed', d.id::text, d.property_id, d.stay_uid, v_now)
        on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
        v_nudges := v_nudges || coalesce(v_one, '[]'::jsonb); v_one := null;
      end if;
    end if;
  end loop;

  for x in select * from jsonb_array_elements(case when jsonb_typeof(p_report -> 'tests') = 'array' then p_report -> 'tests' else '[]'::jsonb end) loop
    continue when coalesce(x ->> 'id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
    select * into d from public.door_codes c where c.id = (x ->> 'id')::uuid and c.removed_at is null and c.tested_at is null and c.test_started_at is not null for update;
    continue when not found;
    if (x -> 'seen') = 'true'::jsonb then
      update public.door_codes c set tested_at = coalesce(case when x ->> 'at_ms' ~ '^[0-9]{10,15}$' then to_timestamp((x ->> 'at_ms')::bigint / 1000.0) end, v_now)
       where c.id = d.id;
      perform public.door_code_event_v1(d.id, 'tested');
    elsif (x -> 'seen') = 'false'::jsonb and v_now >= d.test_started_at + interval '5 minutes' then
      v_ref := d.id::text || ':' || (extract(epoch from d.test_started_at) * 1000)::bigint;
      insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values ('test_failed', v_ref, d.property_id, d.stay_uid, v_now)
      on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
      if v_one is not null then perform public.door_code_event_v1(d.id, 'test_failed'); v_nudges := v_nudges || v_one; v_one := null; end if;
    end if;
  end loop;

  -- the lock's state (read-only reads, every run)
  if jsonb_typeof(p_report -> 'status') = 'object' then
    v_nudges := v_nudges || public.door_lock_status_put_v1(
      public.door_lock_property_v1(case when p_report #>> '{status,property_id}' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                        then (p_report #>> '{status,property_id}')::uuid end),
      p_report -> 'status', v_now);
  end if;

  update public.door_code_nudges n set sent_at = v_now
    from jsonb_array_elements(case when jsonb_typeof(p_report -> 'nudges_sent') = 'array' then p_report -> 'nudges_sent' else '[]'::jsonb end) s
   where n.reason = s ->> 'reason' and n.ref = s ->> 'ref' and n.sent_at is null;

  return jsonb_build_object('ok', true, 'nudges', v_nudges);
end $$;

-- 6. Grants (stated in full: production default privileges open new functions to anon) ---------------------------------------------------------------------
revoke all on function public.staff_door_code_v1(text), public.staff_door_code_set_v1(text,text), public.staff_door_code_sent_v1(text,boolean),
  public.staff_door_code_test_v1(text), public.staff_door_code_history_v1(text), public.door_codes_tick_v1(timestamptz), public.door_codes_report_v1(jsonb),
  public.staff_door_lock_stats_v1(uuid), public.staff_door_code_allow_v1(text)
  from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_v1(text), public.staff_door_code_set_v1(text,text), public.staff_door_code_sent_v1(text,boolean),
  public.staff_door_code_test_v1(text), public.staff_door_code_history_v1(text), public.staff_door_lock_stats_v1(uuid), public.staff_door_code_allow_v1(text) to authenticated;
grant execute on function public.door_codes_tick_v1(timestamptz), public.door_codes_report_v1(jsonb) to service_role;

comment on function public.staff_door_code_v1(text) is 'door_codes_20270206: one stay''s door code for the caller''s role (owner/admin full; cleaner/supplies the test step only).';
comment on function public.staff_door_code_set_v1(text,text) is 'door_codes_20270206: owner/admin save a code (null = the proposed one). Refuses invalid, weak, in_use, ended.';
comment on function public.staff_door_code_sent_v1(text,boolean) is 'door_codes_20270206: owner/admin Sent switch.';
comment on function public.staff_door_code_test_v1(text) is 'door_codes_20270206: Test the code (cleaner/supplies on the check-in day or from the unit ready press; owner/admin any day). Needs the code on the lock; a code that waits to start opens for the test.';
comment on function public.staff_door_code_allow_v1(text) is 'door_codes_20270206: owner/admin Allow check-in now: the stay''s code starts now (any day). Refuses no_code, started.';
comment on function public.staff_door_code_history_v1(text) is 'door_codes_20270206: owner/admin door code history, this stay first. Never the digits of a removed code.';
comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts.';
comment on function public.door_codes_report_v1(jsonb) is 'door_codes_20270206: what TTLock answered and the lock''s state: battery, gateway, last entry (service role).';
comment on function public.staff_door_lock_stats_v1(uuid) is 'door_codes_20270206: owner/admin, the lock stats card on Door code history (battery, connection, last entry, codes on the lock, the active code). No digits.';
