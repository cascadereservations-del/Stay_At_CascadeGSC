-- door_code_missing_guard_20270206: a booking that drops off the calendar by a sync glitch never takes a guest's door code off the lock.
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_code_missing_guard.sql. pgTAP: supabase/tests/database/door_code_missing_guard.sql.
--
-- WHY: calendar-sync marks an upcoming Airbnb row (checkout today or later, so also a guest already in the house) 'cancelled' on the first good feed
--   fetch that leaves it out, and door_codes_tick_v1 (door_code_staff_read_20270206, step 2) then removed its code on the next 5-minute pass, and with
--   lock_writes on the door-codes job deleted it from the lock. When the booking came back (the same uid confirmed again) the code stayed removed: an
--   Airbnb code is not drawn again by itself, so the guest had no code.
--
-- WHAT CHANGES (one new nullable column, one more alert reason, two more event kinds, door_codes_tick_v1 and staff_door_code_v1 replaced, five new functions)
--   door_codes.missing_since          new, nullable: when the stay's booking stopped being confirmed while the code was active. Null = on the calendar.
--   door_code_nudges.reason           + booking_missing (ref <code id>:<missing_since ms>: one alert per time a booking drops off; owner/admin push).
--   door_code_events.kind             + booking_missing, booking_back (the code's history).
--   door_codes_tick_v1 (REPLACED; door_code_staff_read_20270206's body plus the parts marked MISSING GUARD): an Airbnb stay with an active code whose
--     booking is no longer confirmed is NOT removed: missing_since is set, one booking_missing alert is claimed (nudges carry first, from, to: the
--     guest's first name from the lock name, the stay's dates; never digits), and the code stays as it is (window, lock; no add or change goes to the lock
--     while it is missing). It is removed (and with lock_writes on, deleted from the lock by the job, as any removed code) only when:
--       * an owner or admin taps Remove (staff_door_code_remove_v1), at any time, also during a stay; or
--       * the guest is not in the house (Manila today before the check-in day) and the cancellation is confirmed: Airbnb's cancellation e-mail for the
--         booking (airbnb_email_events email_type 'cancellation', raw_payload cancelled_code = the linked reservation's confirmation_code), or the
--         booking has been missing for 24 hours; or
--       * the code's window ends (check-out): the usual end.
--     Never during a stay (check-in day reached, before the code's end) without the tap. When the booking comes back (the same uid confirmed), missing_since
--     is cleared, the history says booking_back and the alert is resolved (an unsent claim is never sent); the code was never removed, nothing to add.
--     A direct booking is cancelled in the app, never by the feed: its code is removed at once, as before. Normal end at check-out and date moves unchanged.
--   staff_door_code_v1 (REPLACED; door_codes_20270206 body plus one part): owner/admin also read a stay whose booking is missing while its code is active
--     (the answer as before plus missing_since); every answer to owner/admin carries missing_since (null when on the calendar). Cleaner/supplies unchanged.
--   staff_door_code_remove_v1(p_stay_uid) (authenticated; owner/admin): Remove for a code whose booking is missing. {ok, on_lock, lock_delete} or {ok:false,
--     reason}. lock_delete: the job deletes it from the lock on its next pass (on the lock and lock_writes on); on_lock without lock_delete: the passcode
--     stays on the lock (lock_writes off) until someone deletes it in the TTLock app. Refusals:
--     not_authorized, invalid_input, stay_not_found, off, no_code, not_missing (the booking is on the calendar: Change the code covers that).
--   staff_door_codes_missing_v1() (authenticated; owner/admin): the codes kept for missing bookings, for the Needs you rows:
--     {ok, stays: [{stay_uid, first, checkin_date, checkout_date, missing_since, in_house, auto_remove_at}]}. auto_remove_at: when it goes by itself
--     (missing_since + 24 h) while the guest is not in; null when in the house.
--   door_code_missing_facts_v1, door_code_missing_ref_v1, door_code_missing_resolve_v1, door_code_first_v1: internal, no client grant.
-- The door-codes job needs no change to keep a code (it never deletes a code that is not removed). notify-staff-inbox needs reason booking_missing for the
-- push words (draft PR on the functions branch); until then the claim is not sent and is tried again hourly for a day, and the code is kept either way.

do $g$
declare r text;
begin
  foreach r in array array['public.door_codes_tick_v1(timestamptz)', 'public.door_code_caller_v1(text,boolean)', 'public.door_code_read_v1(uuid,text,boolean)',
                           'public.door_code_stay_v1(uuid,text)', 'public.door_code_stay_key_v1(uuid,text)', 'public.door_code_peek_at_v1(text,timestamp)',
                           'public.door_code_event_v1(uuid,text,uuid,jsonb)', 'public.door_codes_settings_v1()', 'public.r5_caller_role_v1()'] loop
    if to_regprocedure(r) is null then raise exception 'door code missing guard: % is missing', r using errcode = '55000'; end if;
  end loop;
  if to_regclass('public.door_codes') is null or to_regclass('public.door_code_nudges') is null or to_regclass('public.door_code_events') is null
     or to_regclass('public.airbnb_email_events') is null or to_regclass('public.airbnb_reservations') is null then
    raise exception 'door code missing guard: a table it reads is missing' using errcode = '55000';
  end if;
end $g$;

-- 1. Tables -------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.door_codes add column if not exists missing_since timestamptz;
comment on column public.door_codes.missing_since is
  'door_code_missing_guard_20270206: when the stay''s Airbnb booking stopped being confirmed while this code was active (kept, not removed). Null = on the calendar.';

alter table public.door_code_nudges drop constraint if exists door_code_nudges_reason_check;
alter table public.door_code_nudges add constraint door_code_nudges_reason_check check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed',
  'test_failed', 'code_clash', 'battery_low', 'lock_unreachable', 'lock_back', 'booking_missing'));
alter table public.door_code_events drop constraint if exists door_code_events_kind_check;
alter table public.door_code_events add constraint door_code_events_kind_check check (kind in ('set', 'changed', 'dates_moved', 'on_lock', 'lock_failed', 'test_started',
  'tested', 'test_failed', 'sent', 'unsent', 'removed', 'entry', 'start_moved', 'allowed_early', 'booking_missing', 'booking_back'));

-- 2. Helpers (internal, no client grant) ---------------------------------------------------------------------------------------------------------------------
-- What the guard needs about a stay whose booking is not confirmed: the latest calendar row for the uid in any status (null dates when the row is gone),
-- in_date (its check-in day, else the Manila day the code starts), direct (a direct booking: removed at once as before) and cancel_mail (Airbnb's
-- cancellation e-mail for the linked reservation).
create or replace function public.door_code_missing_facts_v1(p_property_id uuid, p_uid text, p_valid_from timestamptz,
  out checkin_date date, out checkout_date date, out in_date date, out direct boolean, out cancel_mail boolean)
language plpgsql stable security definer set search_path = '' as $$
declare e public.calendar_events%rowtype;
begin
  select * into e from public.calendar_events c where c.property_id = p_property_id and c.uid = p_uid order by c.checkin_date desc, c.id limit 1;
  checkin_date := e.checkin_date; checkout_date := e.checkout_date;
  in_date := coalesce(e.checkin_date, (p_valid_from at time zone 'Asia/Manila')::date);
  direct := p_uid ~* '^(direct:|cascade-direct-)' or e.source is not distinct from 'direct';
  cancel_mail := e.linked_reservation_id is not null and exists (
    select 1 from public.airbnb_reservations a join public.airbnb_email_events m on m.email_type = 'cancellation' and m.raw_payload ->> 'cancelled_code' = a.confirmation_code
     where a.id = e.linked_reservation_id);
end $$;

create or replace function public.door_code_missing_ref_v1(p_id uuid, p_since timestamptz)
returns text language sql immutable set search_path = '' as $$
  select p_id::text || ':' || (extract(epoch from p_since) * 1000)::bigint::text;
$$;

-- The alert for one time a booking dropped off no longer needs saying (the booking is back, or the code was removed): an unsent claim is never sent or taken
-- again (the same '-infinity' as the lock's own resolved alert). A push already sent stays sent.
create or replace function public.door_code_missing_resolve_v1(p_id uuid, p_since timestamptz)
returns void language sql volatile security definer set search_path = '' as $$
  update public.door_code_nudges n set claimed_at = '-infinity'
   where n.reason = 'booking_missing' and n.ref = public.door_code_missing_ref_v1(p_id, p_since) and n.sent_at is null;
$$;

-- The guest's first name as the lock name starts with it (door_code_lock_name_v1), letters only; null for "Guest".
create or replace function public.door_code_first_v1(p_lock_name text)
returns text language sql immutable set search_path = '' as $$
  select nullif(nullif(left(regexp_replace(split_part(btrim(coalesce(p_lock_name, '')), ' ', 1), '[^[:alpha:]''.-]', '', 'g'), 20), ''), 'Guest');
$$;

-- 3. The door-codes pass: door_code_staff_read_20270206's body with the parts marked MISSING GUARD (step 2: kept, alert, the three ways it goes, the return;
--    step 3: no add or change for a code whose booking is missing; the answer's nudges carry this pass's booking_missing claims).
--    The rollback puts door_code_staff_read_20270206's body back word for word.
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record; m record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb; v_reads jsonb; v_adopt jsonb := '[]'::jsonb;
  v_missing jsonb := '[]'::jsonb; v_one jsonb; v_since timestamptz; v_why text;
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
      -- MISSING GUARD: an Airbnb booking that stops being confirmed (a feed that left it out once, a cancellation) keeps its code; see the header.
      select * into m from public.door_code_missing_facts_v1(r.property_id, r.stay_uid, r.valid_from);
      if m.direct then  -- a direct booking is cancelled in the app, never by the feed: removed at once, as before
        update public.door_codes d set removed_at = p_now, removed_reason = 'cancelled' where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "cancelled"}'::jsonb);
        continue;
      end if;
      v_since := coalesce(r.missing_since, p_now);
      v_why := case when p_now >= r.valid_to then 'ended'                                         -- the stay is over anyway: the usual end at check-out
                    when v_today < m.in_date and m.cancel_mail then 'cancellation_email'          -- not in the house yet, and Airbnb's cancellation e-mail
                    when v_today < m.in_date and v_since <= p_now - interval '24 hours' then 'missing_24h' end;  -- not in yet, and gone for a day
      if v_why is not null then
        update public.door_codes d set removed_at = p_now, removed_reason = case when v_why = 'ended' then 'ended' else 'cancelled' end where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'removed', null, case when v_why = 'ended' then '{"reason": "ended"}'::jsonb
                                                                       else jsonb_build_object('reason', 'cancelled', 'confirmed_by', v_why) end);
        if r.missing_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.missing_since); end if;
        continue;
      end if;
      if r.missing_since is null then
        update public.door_codes d set missing_since = p_now where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'booking_missing');
        insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
        values ('booking_missing', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
        on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
        if v_one is not null then
          v_missing := v_missing || jsonb_build_array(v_one || jsonb_strip_nulls(jsonb_build_object('first', public.door_code_first_v1(r.lock_name),
                                                                                                   'from', m.checkin_date, 'to', m.checkout_date)));
          v_one := null;
        end if;
      end if;
      continue;   -- otherwise kept as it is (window, lock): a guest in the house is never locked out without an owner/admin tap
    end if;
    if r.missing_since is not null then
      -- MISSING GUARD: the booking is back (the same uid confirmed again). The code was never removed: nothing to add back; the alert is resolved.
      update public.door_codes d set missing_since = null where d.id = r.id;
      perform public.door_code_event_v1(r.id, 'booking_back');
      perform public.door_code_missing_resolve_v1(r.id, r.missing_since);
    end if;
    -- ADOPT ONLY: a window set by hand on the lock (adopted while lock_writes was off) stays as the lock has it while the stay's dates and agreed
    -- times are what they were then; it ends at that window's end. Once they change, the hold goes and the code follows the stay again (below:
    -- dates_moved, pending, and with lock_writes on one change of that passcode).
    if r.window_hand_key is not null then
      if r.window_hand_key is not distinct from public.door_code_stay_key_v1(r.property_id, r.stay_uid) then
        if p_now >= r.valid_to then
          update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
        end if;
        continue;
      end if;
      update public.door_codes d set window_hand_key = null where d.id = r.id;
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
              or (d.removed_at is null and d.lock_status in ('pending', 'failed') and d.missing_since is null))) j;
  end if;

  -- 3b. ADOPT ONLY (lock_writes off): codes recorded in the app that wait for the lock. The job reads the lock's passcode list and sends back the ones
  --     already there, set by hand (door_codes_report_v2, hand). Hourly with the entry read, and at once for a code set in the last 15 minutes.
  v_reads := public.door_lock_reads_v1(public.door_lock_property_v1(null), p_now);
  if not cfg.lock_writes then
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'name', d.lock_name) order by d.set_at), '[]'::jsonb) into v_adopt
      from public.door_codes d
     where d.removed_at is null and d.lock_status = 'pending' and d.ttlock_pwd_id is null and d.code is not null and d.valid_to > p_now
       and (d.set_at > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb);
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

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges || v_missing,
    'reads', v_reads, 'adopt', v_adopt);
end $$;

-- 4. Owner/admin read: door_codes_20270206's staff_door_code_v1 plus a stay whose booking is missing while its code is active (found through the stay's
--    cancelled calendar row, or its code when the row is gone), and missing_since on every owner/admin answer.
create or replace function public.staff_door_code_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; v_since timestamptz;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason = 'stay_not_found' and c.manage then
    select * into c from public.door_code_caller_v1(p_stay_uid, true);
    if c.reason is null and not exists (select 1 from public.door_codes d where d.property_id = c.property_id and d.stay_uid = p_stay_uid
                                                                           and d.removed_at is null and d.missing_since is not null) then
      return jsonb_build_object('ok', false, 'reason', 'stay_not_found');
    end if;
  end if;
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return public.door_code_read_v1(c.property_id, p_stay_uid, false); end if;
  select d.missing_since into v_since from public.door_codes d where d.property_id = c.property_id and d.stay_uid = p_stay_uid and d.removed_at is null;
  return public.door_code_read_v1(c.property_id, p_stay_uid, true) || jsonb_build_object('missing_since', v_since);
end $$;

-- 5. Remove (owner/admin): the code of a booking that dropped off the calendar, at any time (also during a stay). The door-codes job deletes it from the lock
--    on its next pass when lock_writes is on (lock_delete says so); a code never on the lock is wiped at once.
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
  if d.missing_since is null then return jsonb_build_object('ok', false, 'reason', 'not_missing'); end if;
  update public.door_codes x set removed_at = now(), removed_reason = 'cancelled',
         lock_status = case when x.ttlock_pwd_id is null then 'removed' else x.lock_status end,
         code = case when x.ttlock_pwd_id is null then null else x.code end
   where x.id = d.id;
  perform public.door_code_event_v1(d.id, 'removed', auth.uid(), '{"reason": "cancelled", "confirmed_by": "tap"}'::jsonb);
  perform public.door_code_missing_resolve_v1(d.id, d.missing_since);
  return jsonb_build_object('ok', true, 'on_lock', d.ttlock_pwd_id is not null,
                            'lock_delete', d.ttlock_pwd_id is not null and (select s.lock_writes from public.door_codes_settings_v1() s));
end $$;

-- 6. The codes kept for missing bookings (owner/admin), for the Needs you rows: the stay itself is no longer on the calendar the app draws.
create or replace function public.staff_door_codes_missing_v1()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if not (select s.enabled from public.door_codes_settings_v1() s) then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  return jsonb_build_object('ok', true, 'stays', coalesce((
    select jsonb_agg(jsonb_build_object('stay_uid', d.stay_uid, 'first', public.door_code_first_v1(d.lock_name),
             'checkin_date', f.checkin_date, 'checkout_date', f.checkout_date, 'missing_since', d.missing_since, 'in_house', v_today >= f.in_date,
             'auto_remove_at', case when v_today < f.in_date then d.missing_since + interval '24 hours' end)
           order by f.in_date, d.stay_uid)
      from public.door_codes d cross join lateral public.door_code_missing_facts_v1(d.property_id, d.stay_uid, d.valid_from) f
     where d.removed_at is null and d.missing_since is not null and public.current_staff_authorized('read_operations', d.property_id)), '[]'::jsonb));
end $$;

-- Grants (stated in full: production default privileges open new functions to anon)
revoke all on function public.door_code_missing_facts_v1(uuid,text,timestamptz), public.door_code_missing_ref_v1(uuid,timestamptz),
  public.door_code_missing_resolve_v1(uuid,timestamptz), public.door_code_first_v1(text), public.door_codes_tick_v1(timestamptz),
  public.staff_door_code_v1(text), public.staff_door_code_remove_v1(text), public.staff_door_codes_missing_v1()
  from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_v1(text), public.staff_door_code_remove_v1(text), public.staff_door_codes_missing_v1() to authenticated;
grant execute on function public.door_codes_tick_v1(timestamptz) to service_role;

comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts. door_code_staff_read_20270206: a window set by hand is kept; adopt (lock_writes off). door_code_missing_guard_20270206: a booking that drops off the calendar keeps its code (booking_missing).';
comment on function public.staff_door_code_v1(text) is 'door_codes_20270206: the door code of a stay for the caller''s role. door_code_missing_guard_20270206: owner/admin also for a stay whose booking is missing, with missing_since.';
comment on function public.staff_door_code_remove_v1(text) is 'door_code_missing_guard_20270206: owner/admin Remove for a code whose booking dropped off the calendar (any time, also during a stay).';
comment on function public.staff_door_codes_missing_v1() is 'door_code_missing_guard_20270206: owner/admin: the codes kept for bookings missing from the calendar (Needs you).';
comment on function public.door_code_missing_facts_v1(uuid,text,timestamptz) is 'door_code_missing_guard_20270206: internal. The latest calendar row of a stay in any status, its check-in day, direct or not, Airbnb cancellation e-mail.';
