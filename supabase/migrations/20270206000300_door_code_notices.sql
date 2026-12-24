-- door_code_notices_20270206: owner/admin hear about door code changes, and about any stay in the next 7 days that has no door code (owner, 24 Dec 2026:
-- "also notify marifel & admin about the code updates as well as whenever there booking or guest that have no door codes ... non critical issues should be
-- able to automatically resolved"). DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_code_notices.sql. pgTAP: supabase/tests/database/door_code_notices.sql.
--
-- WHO HEARS: the people whose account has the owner or admin role and who turned the app's alerts on (notify-staff-inbox kind door_code ->
--   staff_push_inbox_recipients_v1, unchanged). By role, from the registered accounts; no name is written anywhere.
-- WHAT CHANGES (one table gets one column and one more reason; one function body changes; two internal helpers are new):
--   door_code_nudges.resolved_at   new, nullable. A claim that no longer needs saying is marked resolved and is never pushed or taken again.
--   door_code_nudges.reason        one more value, code_update (a code set, changed or removed for a stay; ref ev:<door_code_events id>).
--   door_codes_tick_v1             only its step 5 (the alerts) changes; steps 1 to 4 are copied unchanged from door_codes_20270206.
--     * the no-code reminder (reason airbnb_no_code, the name kept for the readers already live) now covers every confirmed stay, Airbnb or direct,
--       arriving in the next 7 days (was Airbnb within 30 days) with no code, also while lock_writes is false (was only with it on). Never a stay already
--       in: check-in day before today, the "Guest in" mark (staff_stay_marks checked_in), or the check-in time today has passed. Once per stay.
--       It resolves itself once the stay has a code, is cancelled or gone, or moves out of the 7 days (or the guest is in).
--     * the Sent reminders (not_sent_24h, not_sent_today) resolve themselves once the code is sent or the stay is gone.
--     * code_update: one notice per code set, changed or removed (removed at check-out or because the booking was cancelled), from the events of the
--       last day. Not for a code redrawn after a clash (code_clash says that) and not for the old code a new one replaced.
--     * the nudges now carry, for airbnb_no_code and code_update only, the guest's first name (letters only, never digits) and the stay's dates
--       (first, from, to) and, for code_update, what happened (what: set, changed, removed, cancelled). Never the code. Every other reason is as before.
--   door_code_needs_code_v1, door_code_nudge_out_v1   internal helpers (no client grant).
-- Nothing reaches the lock; lock_writes is read only as before. The Staff app's Needs you row ("Set X's door code") is drawn from staff_door_code_v1 and
-- needs no change: it goes the moment a code is set, the stay is cancelled or moves past 7 days.

do $g$
declare r text;
begin
  foreach r in array array['public.door_codes', 'public.door_code_events', 'public.door_code_nudges', 'public.calendar_events', 'public.staff_stay_marks'] loop
    if to_regclass(r) is null then raise exception 'door code notices: % is missing', r using errcode = '55000'; end if;
  end loop;
  foreach r in array array['public.door_codes_tick_v1(timestamptz)', 'public.door_code_stay_v1(uuid,text)', 'public.door_codes_settings_v1()',
                           'public.door_code_window_v1(uuid,text,timestamptz)', 'public.door_code_proposed_v1(uuid,text,integer)', 'public.door_code_put_v1(uuid,text,text,text,text,uuid,text)',
                           'public.door_code_lock_name_v1(text,date,date,text)', 'public.door_code_event_v1(uuid,text,uuid,jsonb)',
                           'public.door_lock_reads_v1(uuid,timestamptz)', 'public.door_lock_property_v1(uuid)',
                           'public._stay_house_time_v1(text)', 'public.staff_redact_v1(text)'] loop
    if to_regprocedure(r) is null then raise exception 'door code notices: % is missing', r using errcode = '55000'; end if;
  end loop;
end $g$;

-- 1. The table: one column, one more reason ------------------------------------------------------------------------------------------------------------------
alter table public.door_code_nudges add column if not exists resolved_at timestamptz;
alter table public.door_code_nudges drop constraint if exists door_code_nudges_reason_check;
alter table public.door_code_nudges add constraint door_code_nudges_reason_check check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed',
  'test_failed', 'code_clash', 'battery_low', 'lock_unreachable', 'lock_back', 'code_update'));
comment on column public.door_code_nudges.resolved_at is
  'door_code_notices_20270206: set when the alert no longer needs saying (the stay got its code, was cancelled, moved away, the guest is in, the code was sent). A resolved claim is never pushed or taken again.';

-- 2. Helpers (internal) ---------------------------------------------------------------------------------------------------------------------------------------
-- door_code_needs_code_v1: a confirmed stay arriving today to 7 days ahead (Manila), not in yet, with no active code. Not in yet = check-in day is today or
--   later, no "Guest in" mark (s140, the stay key as the app writes it: the uid without other characters, 64 at most), and on the check-in day the check-in
--   time (the stay's own, else the house time) has not passed.
create or replace function public.door_code_needs_code_v1(p_property_id uuid, p_uid text, p_now timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  with k as (select (p_now at time zone 'Asia/Manila')::date as today, public._stay_house_time_v1('in') as hin)
  select coalesce(p_property_id is not null and p_uid is not null and exists (
    select 1 from k, public.calendar_events e
     where e.property_id = p_property_id and e.uid = p_uid and e.status = 'confirmed'
       and e.checkin_date between k.today and k.today + 7
       and (e.checkin_date > k.today or p_now < ((k.today + coalesce(e.checkin_time, k.hin)) at time zone 'Asia/Manila'))
       and not exists (select 1 from public.staff_stay_marks m
                        where m.property_id = e.property_id and m.kind = 'checked_in' and m.item_key = 'stay'
                          and m.stay_key = left(regexp_replace(e.uid, '[^0-9A-Za-z_-]', '', 'g'), 64))
       and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null)), false);
$$;

-- door_code_nudge_out_v1: one claimed alert as the door-codes job gets it. {reason, ref, stay_uid} as before; airbnb_no_code and code_update also carry
--   first (the guest's first name, letters only, at most 20), from, to (the stay's check-in and check-out dates) and, for code_update, what (set, changed,
--   removed (the stay ended), cancelled). Keys with no value are left out. Never the digits of a code, a phone or a lock name.
create or replace function public.door_code_nudge_out_v1(p_reason text, p_ref text, p_stay_uid text, p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare e public.calendar_events%rowtype; st record; ev public.door_code_events%rowtype; v_first text; v_what text;
begin
  if p_reason is null or p_reason not in ('airbnb_no_code', 'code_update') or p_stay_uid is null then
    return jsonb_build_object('reason', p_reason, 'ref', p_ref, 'stay_uid', p_stay_uid);
  end if;
  select * into e from public.calendar_events c where c.property_id = p_property_id and c.uid = p_stay_uid
   order by (c.status = 'confirmed') desc, c.checkin_date desc, c.id limit 1;
  select * into st from public.door_code_stay_v1(p_property_id, p_stay_uid);
  v_first := nullif(left(regexp_replace(split_part(btrim(coalesce(st.first_name, public.staff_redact_v1(e.guest_name), '')), ' ', 1),
                                        '[[:digit:][:punct:][:space:]]', '', 'g'), 20), '');
  if p_reason = 'code_update' and p_ref ~ '^ev:[0-9]{1,18}$' then
    select * into ev from public.door_code_events x where x.id = substr(p_ref, 4)::bigint;
    v_what := case when ev.kind = 'set' then 'set' when ev.kind = 'changed' then 'changed'
                   when ev.kind = 'removed' and ev.detail ->> 'reason' = 'cancelled' then 'cancelled' when ev.kind = 'removed' then 'removed' end;
  end if;
  return jsonb_strip_nulls(jsonb_build_object('reason', p_reason, 'ref', p_ref, 'first', v_first, 'from', e.checkin_date, 'to', e.checkout_date, 'what', v_what))
         || jsonb_build_object('stay_uid', p_stay_uid);
end $$;

revoke all on function public.door_code_needs_code_v1(uuid,text,timestamptz), public.door_code_nudge_out_v1(text,text,text,uuid)
  from public, anon, authenticated, service_role;

-- 3. The server pass: steps 1 to 4 as in door_codes_20270206, step 5 as above -------------------------------------------------------------------------------
-- door_codes_tick_v1(p_now): one pass. Returns {ok, enabled, lock_writes, jobs, tests, nudges, reads}. nudges: [{reason, ref, stay_uid} (+ first, from, to,
--   what for airbnb_no_code and code_update)].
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

  -- 5. alerts (door_code_notices_20270206). First what no longer needs saying is marked resolved, so it is never pushed or taken again:
  --    a no-code reminder once the stay has a code, is cancelled or gone, moved out of the next 7 days, or the guest is in; a Sent reminder once the code
  --    is sent (or gone with its stay). Then the claims of this pass: new ones, and unsent ones older than an hour and younger than a day.
  update public.door_code_nudges n set resolved_at = p_now
   where n.resolved_at is null and n.reason = 'airbnb_no_code'
     and not public.door_code_needs_code_v1(n.property_id, n.stay_uid, p_now);
  update public.door_code_nudges n set resolved_at = p_now
   where n.resolved_at is null and n.reason in ('not_sent_24h', 'not_sent_today')
     and not exists (select 1 from public.door_codes d join public.calendar_events e on e.property_id = d.property_id and e.uid = d.stay_uid
                      where d.property_id = n.property_id and d.stay_uid = n.stay_uid and d.removed_at is null and d.sent_at is null
                        and e.status = 'confirmed' and e.checkin_date >= v_today);
  -- the no-code reminder (reason airbnb_no_code, kept for the old readers): any confirmed stay, Airbnb or direct, arriving in the next 7 days with no
  -- code, not yet in; also while lock_writes is off. Once per stay.
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select distinct 'airbnb_no_code', e.uid, e.property_id, e.uid, p_now from public.calendar_events e
     where e.status = 'confirmed' and e.checkin_date between v_today and v_today + 7
       and public.door_code_needs_code_v1(e.property_id, e.uid, p_now)
    on conflict do nothing
    returning reason, ref, stay_uid, property_id)
  select coalesce(jsonb_agg(public.door_code_nudge_out_v1(c.reason, c.ref, c.stay_uid, c.property_id) order by c.ref), '[]'::jsonb) into v_nudges from c;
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
    returning reason, ref, stay_uid, property_id)
  select v_nudges || coalesce(jsonb_agg(public.door_code_nudge_out_v1(c.reason, c.ref, c.stay_uid, c.property_id) order by c.ref), '[]'::jsonb) into v_nudges from c;
  -- a code set, changed or removed for a stay (owner/admin in the app, or this job: a direct stay's code, a stay cancelled, a stay ended at check-out):
  -- one notice per change (reason code_update, ref ev:<event id>). Not a code redrawn after a clash (code_clash says it) and not the old code a new one
  -- replaced (its 'changed' says it). Events of the last day only.
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select 'code_update', 'ev:' || ev.id, d.property_id, d.stay_uid, p_now
      from public.door_code_events ev join public.door_codes d on d.id = ev.door_code_id
     where ev.at > p_now - interval '1 day'
       and (ev.kind = 'set' or (ev.kind = 'changed' and (ev.detail ->> 'reason') is distinct from 'clash')
            or (ev.kind = 'removed' and ev.detail ->> 'reason' in ('cancelled', 'ended')))
    on conflict do nothing
    returning reason, ref, stay_uid, property_id)
  select v_nudges || coalesce(jsonb_agg(public.door_code_nudge_out_v1(c.reason, c.ref, c.stay_uid, c.property_id) order by c.ref), '[]'::jsonb) into v_nudges from c;
  with c as (
    update public.door_code_nudges n set claimed_at = p_now
     where n.sent_at is null and n.resolved_at is null and n.claimed_at <= p_now - interval '1 hour' and n.claimed_at > p_now - interval '1 day'
    returning n.reason, n.ref, n.stay_uid, n.property_id)
  select v_nudges || coalesce(jsonb_agg(public.door_code_nudge_out_v1(c.reason, c.ref, c.stay_uid, c.property_id) order by c.reason, c.ref), '[]'::jsonb) into v_nudges from c;

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges,
    'reads', public.door_lock_reads_v1(public.door_lock_property_v1(null), p_now));
end $$;

-- Grants as before (create or replace keeps them; stated again in full: production default privileges open new functions to anon)
revoke all on function public.door_codes_tick_v1(timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.door_codes_tick_v1(timestamptz) to service_role;
comment on function public.door_codes_tick_v1(timestamptz) is
  'door_codes_20270206 + door_code_notices_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts (no-code reminder for any stay in the next 7 days, code updates, self-resolving).';
comment on function public.door_code_needs_code_v1(uuid,text,timestamptz) is 'door_code_notices_20270206: a confirmed stay in the next 7 days, not in yet, with no active code (internal).';
comment on function public.door_code_nudge_out_v1(text,text,text,uuid) is 'door_code_notices_20270206: one claimed alert for the door-codes job; first name (letters only) and dates for the stay alerts, never digits (internal).';
