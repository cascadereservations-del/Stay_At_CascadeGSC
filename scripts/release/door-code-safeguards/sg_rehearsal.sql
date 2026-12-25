-- sg_rehearsal.sql: for the rehearsal on a restored copy of the live database ONLY (migration-rehearsal-on-host.sh runs it after the migration of
-- door_code_safeguards_20270206.release.json, with CASCADE_REHEARSAL_PRE_SQL=sg-rehearsal-pre.sql). It never runs on the live database.
-- On the real records, with lock_writes false: two passes as the job makes them (no lock job; the only new rows are app-made Airbnb rows, pending, no TTLock
-- id; every door code row of before unchanged; no error); the owner's reads answer on the real codes; no message, push or to-do; every N to D line the same;
-- then the rollback (undo-sg-db.sql's block, word for word) with the schema fingerprint and every door code row back as before; then the migration again
-- (\i of the very file the script applied) with the fingerprint as after the first apply. All in one transaction that is thrown away.
begin;
set local timezone to 'Asia/Manila';
set local jit to off;
select plan(21);
select is((select value from public.app_settings where key = 'door_codes'), '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb,
          'the switches: on, nothing written to the lock, no message sent by itself');
select ok(pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%checkout_recent_use%'
          and (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name in ('missing_since', 'co_hold_since', 'last_used_at')) = 3,
          'the migration is applied (the new pass, the new columns)');
create temp table _n0 as select (select count(*) from public.automation_outbox) o, (select count(*) from public.guest_message_log) g,
  (select count(*) from public.guest_conversation_messages) m, (select count(*) from public.staff_push_claims) p, (select count(*) from public.work_orders) w;
create temp table _fp1 as select zz_sg_rehearsal.fp() fp;
select ok(not exists (select c from zz_sg_rehearsal.before_codes except select zz_sg_rehearsal.codes()), 'the migration itself changed no door code row');

-- pass 1 and pass 2, as the job makes them
create temp table _t1 as select public.door_codes_tick_v1(now()) t;
select is((select t -> 'jobs' from _t1), '[]'::jsonb, 'pass 1, lock_writes false: no add, change or delete for the lock');
select is((select (t ->> 'errors')::int from _t1), 0, 'pass 1: no code or stay skipped for an error');
select ok((select coalesce(bool_and(x ->> 'source' = 'airbnb'), true) from _t1, jsonb_array_elements(t -> 'made') x), 'pass 1: what it made by itself is Airbnb stays only');
select diag('pass 1 made ' || (select jsonb_array_length(t -> 'made') from _t1) || ' Airbnb code(s); alerts claimed: '
            || coalesce((select string_agg(r || ' ' || n, ', ') from (select x ->> 'reason' r, count(*) n from _t1, jsonb_array_elements(t -> 'nudges') x group by 1 order by 1) q), 'none'));
create temp table _t2 as select public.door_codes_tick_v1(now() + interval '1 minute') t;
select ok((select t -> 'jobs' = '[]'::jsonb and jsonb_array_length(t -> 'made') = 0 and (t ->> 'errors')::int = 0 from _t2), 'pass 2: nothing more made, no lock job, no error');
select ok(not exists (select c from zz_sg_rehearsal.before_codes except select zz_sg_rehearsal.codes()), 'every door code row of before is unchanged after the two passes');
select ok(not exists (select 1 from public.door_codes d where d.id::text not in (select split_part(c, '|', 1) from zz_sg_rehearsal.before_codes)
                        and not (d.lock_status = 'pending' and d.kind = 'generated' and d.set_by is null and d.ttlock_pwd_id is null and d.window_hand_key is null
                                 and d.removed_at is null
                                 and exists (select 1 from public.calendar_events e where e.property_id = d.property_id and e.uid = d.stay_uid and e.source = 'airbnb'))),
          'the only new rows are app-made Airbnb rows: pending, no TTLock id, not on the lock');
select ok(not exists (select 1 from public.door_codes d where d.lock_status = 'on_lock' and d.id::text not in (select split_part(c, '|', 1) from zz_sg_rehearsal.before_codes)),
          'no new code is on the lock');
-- the owner's reads on the real codes answer (as the Staff app 3.11.13 calls them)
select set_config('request.jwt.claims', json_build_object('sub', (select user_id from public.staff_access_profiles where role = 'owner' and disabled_at is null limit 1),
                  'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true);
select ok(public.staff_door_codes_missing_v1() ->> 'ok' = 'true', 'owner: the Needs you list answers');
select ok((select coalesce(bool_and(public.staff_door_code_v1(d.stay_uid) ? 'ok'), true) from public.door_codes d where d.removed_at is null),
          'owner: every active code''s card answers');
select set_config('request.jwt.claims', '', true);
select ok((select o = (select count(*) from public.automation_outbox) and g = (select count(*) from public.guest_message_log) and m = (select count(*) from public.guest_conversation_messages)
                  and p = (select count(*) from public.staff_push_claims) and w = (select count(*) from public.work_orders) from _n0),
          'no guest message, staff push or to-do (alerts are only claimed by the pass; the job pushes them)');
select ok(not exists (select l from zz_sg_rehearsal.before_lines except all select l from zz_sg_rehearsal.lines() l)
          and not exists (select l from zz_sg_rehearsal.lines() l except all select l from zz_sg_rehearsal.before_lines),
          'prices, bookings, calendar, pay, stay marks and the front door: every line the same');

-- the rollback, word for word: undo-sg-db.sql without its begin/commit
set local lock_timeout = '10s';

-- ---------------------------------------------------------------- supabase/rollbacks/20270206_door_code_safeguards.sql, word for word
-- Compensating rollback for door_code_safeguards_20270206. It drops the release's new functions and the home_presence table, puts door_codes_tick_v1 back as
-- door_code_staff_read_20270206 had it and staff_door_code_v1 as door_codes_20270206 had it (word for word, with their grants and comments), removes the
-- release's alerts (booking_missing, window_hold, late_not_on_lock, no_code_48h, no_code_24h, no_code_today, tick_error) and history rows (booking_missing,
-- booking_back, missing_kept, window_held, window_kept, window_applied, late_checkout, moved_uid; 'entry' rows stay, that kind is older), puts the two
-- checks back as they were and drops the fifteen door_codes columns. The owner's pick 2: the Airbnb codes the pass made by itself that never reached the
-- lock (kind generated, set by nobody, no TTLock id) are removed in the app first (the old pass never makes Airbnb codes, and a later switch-on must not
-- add them); checkout_recent_use alerts and checkout_held history goes too (pick 1), and an older draft's checkout_kept history and co_answer_at / co_answer_by
-- columns where a test copy has them. job_heartbeats door-codes-5m ops_risk goes back to false (door_codes_cron_20270206).
-- Roll back the Staff app first (or leave it: with the functions missing the app draws no missing row, no Keep/Remove, no late check-out).
-- REFUSES while lock_writes is true (55000): the old pass removes a kept code at once and, with lock_writes on, the job would delete it from the lock.
-- Turn automatic codes off first (scripts/release/door-codes-lock-writes/undo.sql), look at staff_door_codes_missing_v1 with the owner, then roll back.
-- A code kept for a missing booking is removed by the old pass on its next run (in the app only, with lock_writes off).

do $g$
begin
  if to_regprocedure('public.door_codes_settings_v1()') is not null and (select s.lock_writes from public.door_codes_settings_v1() s) then
    raise exception 'rollback refused: lock_writes is on. Turn automatic door codes off first (undo.sql), then roll back.' using errcode = '55000';
  end if;
end $g$;

drop function if exists public.staff_door_code_remove_v1(text);
drop function if exists public.staff_door_codes_missing_v1();
drop function if exists public.staff_door_code_keep_v1(text);
drop function if exists public.staff_door_code_hold_answer_v1(text, boolean);
drop function if exists public.staff_door_code_late_v1(text, integer);
drop function if exists public.door_codes_report_v3(jsonb);
drop function if exists public.home_presence_report_v1(uuid, boolean, timestamptz, text);

-- door_codes_tick_v1 as door_code_staff_read_20270206 had it (supabase/migrations/20270206000200_door_code_staff_read.sql, word for word)
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb; v_reads jsonb; v_adopt jsonb := '[]'::jsonb;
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
              or (d.removed_at is null and d.lock_status in ('pending', 'failed')))) j;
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

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges,
    'reads', v_reads, 'adopt', v_adopt);
end $$;

revoke all on function public.door_codes_tick_v1(timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.door_codes_tick_v1(timestamptz) to service_role;
comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts. door_code_staff_read_20270206: a window set by hand is kept; adopt (lock_writes off).';

-- staff_door_code_v1 as door_codes_20270206 had it (supabase/migrations/20270206000000_door_codes.sql, word for word)
create or replace function public.staff_door_code_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  return public.door_code_read_v1(c.property_id, p_stay_uid, c.manage);
end $$;

revoke all on function public.staff_door_code_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_v1(text) to authenticated;
comment on function public.staff_door_code_v1(text) is 'door_codes_20270206: one stay''s door code for the caller''s role (owner/admin full; cleaner/supplies the test step only).';

-- OWNER PICK 2: the Airbnb codes this release's pass made by itself and that never reached the lock: removed in the app (their 'set' history stays)
update public.door_codes d set removed_at = now(), removed_reason = 'cancelled', lock_status = 'removed', code = null
 where d.removed_at is null and d.ttlock_pwd_id is null and d.kind = 'generated' and d.set_by is null and d.window_hand_key is null
   and d.stay_uid !~* '^(direct:|cascade-direct-)'
   and not exists (select 1 from public.calendar_events e where e.property_id = d.property_id and e.uid = d.stay_uid and e.source = 'direct');
drop function if exists public.door_code_checkout_info_v1(uuid, timestamptz);
drop function if exists public.door_code_checkout_cap_v1(uuid, text, timestamptz);
drop function if exists public.door_code_checkout_end_v1(uuid, jsonb, timestamptz);
drop function if exists public.door_code_checkout_over_v1(uuid, text, timestamptz, timestamptz, timestamptz, timestamptz);
drop function if exists public.door_code_checkout_over_v1(uuid, text, timestamptz, timestamptz, timestamptz);  -- an older draft's signature
drop function if exists public.door_code_kept_covers_v1(uuid, text);
drop function if exists public.door_code_late_info_v1(uuid, text, timestamptz);
drop function if exists public.door_code_new_uid_v1(uuid, text);
drop function if exists public.door_code_hold_info_v1(uuid, timestamptz);
drop function if exists public.door_code_missing_info_v1(uuid, timestamptz);
drop function if exists public.door_code_evidence_v1(uuid, timestamptz);
drop function if exists public.home_presence_state_v1(uuid, timestamptz);
drop function if exists public.door_code_guest_in_v1(uuid, text);
drop function if exists public.door_code_repeat_v1(text, uuid, timestamptz, uuid, text, timestamptz);
drop function if exists public.door_code_repeat_v2(text, uuid, timestamptz, uuid, text, timestamptz, interval, text);
drop function if exists public.door_code_missing_resolve_v1(uuid, timestamptz);
drop function if exists public.door_code_missing_ref_v1(uuid, timestamptz);
drop function if exists public.door_code_missing_facts_v1(uuid, text, timestamptz);
drop function if exists public.door_code_first_v1(text);
drop table if exists public.home_presence;
drop index if exists public.door_code_events_entry_at;

delete from public.door_code_nudges where reason in ('booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h', 'no_code_today', 'tick_error',
  'checkout_recent_use');
-- checkout_kept: only an older draft of this release made it (hourly Keep on a held check-out); kept here so such a test copy rolls back cleanly
delete from public.door_code_events where kind in ('booking_missing', 'booking_back', 'missing_kept', 'window_held', 'window_kept', 'window_applied', 'late_checkout', 'moved_uid',
  'checkout_held', 'checkout_kept');
alter table public.door_code_nudges drop constraint if exists door_code_nudges_reason_check;
alter table public.door_code_nudges add constraint door_code_nudges_reason_check check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash',
                                             'battery_low', 'lock_unreachable', 'lock_back'));
alter table public.door_code_events drop constraint if exists door_code_events_kind_check;
alter table public.door_code_events add constraint door_code_events_kind_check check (kind in ('set', 'changed', 'dates_moved', 'on_lock', 'lock_failed', 'test_started', 'tested', 'test_failed',
                                             'sent', 'unsent', 'removed', 'entry', 'start_moved', 'allowed_early'));
alter table public.door_codes drop column if exists missing_since, drop column if exists missing_answer_at, drop column if exists missing_answer_by,
  drop column if exists hold_from, drop column if exists hold_to, drop column if exists hold_since, drop column if exists hold_answer_at,
  drop column if exists hold_answer_by, drop column if exists hand_start, drop column if exists last_used_at, drop column if exists lock_end_was,
  drop column if exists ext_since, drop column if exists co_hold_since, drop column if exists co_end_was, drop column if exists co_hold_to,
  -- an older draft's two columns (hourly Keep on a held check-out); absent on production, dropped here so such a test copy rolls back cleanly
  drop column if exists co_answer_at, drop column if exists co_answer_by;
do $h$ begin
  if to_regclass('public.job_heartbeats') is not null then
    update public.job_heartbeats set ops_risk = false, updated_at = now() where job_name = 'door-codes-5m' and ops_risk;
  end if;
end $h$;

-- ---------------------------------------------------------------- the ledger row of the release
do $$ begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute $q$delete from supabase_migrations.schema_migrations where version = '20270206000400'$q$;
  end if;
end $$;

do $check$
begin
  if to_regprocedure('public.door_codes_report_v3(jsonb)') is not null or to_regprocedure('public.staff_door_code_remove_v1(text)') is not null
     or to_regclass('public.home_presence') is not null
     or exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes'
                 and column_name in ('missing_since', 'hold_since', 'last_used_at', 'co_hold_since'))
     or pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%checkout_recent_use%' then
    raise exception 'undo incomplete: a part of door_code_safeguards_20270206 is still there' using errcode = '55000';
  end if;
end $check$;

select is(zz_sg_rehearsal.fp(), (select fp from zz_sg_rehearsal.before_fp), 'after the rollback the schema, settings keys, ledger and heartbeats are as before the release');
select ok(not exists (select c from zz_sg_rehearsal.before_codes except select zz_sg_rehearsal.codes()), 'after the rollback every door code row of before is unchanged');
select ok(not exists (select 1 from public.door_codes d where d.id::text not in (select split_part(c, '|', 1) from zz_sg_rehearsal.before_codes)
                        and not (d.removed_reason = 'cancelled' and d.lock_status = 'removed' and d.code is null and d.ttlock_pwd_id is null and d.set_by is null)),
          'after the rollback the app-made Airbnb rows are out of the app (removed, digits wiped, never on the lock)');
select ok(not exists (select l from zz_sg_rehearsal.before_lines except all select l from zz_sg_rehearsal.lines() l)
          and not exists (select l from zz_sg_rehearsal.lines() l except all select l from zz_sg_rehearsal.before_lines),
          'and every comparison line the same after the rollback');

-- the migration again (the file the script applied), as a re-apply after a rollback would run it
\i /work/migrations/20270206000400_door_code_safeguards.sql
select is(zz_sg_rehearsal.fp(), (select fp from _fp1), 're-applied: the schema fingerprint is the one after the first apply');
create temp table _t3 as select public.door_codes_tick_v1(now() + interval '2 minutes') t;
select ok((select t -> 'jobs' = '[]'::jsonb and (t ->> 'errors')::int = 0 from _t3)
          and not exists (select c from zz_sg_rehearsal.before_codes except select zz_sg_rehearsal.codes()),
          're-applied: a pass gives no lock job and no error; every door code row of before still unchanged');
select ok(not exists (select l from zz_sg_rehearsal.before_lines except all select l from zz_sg_rehearsal.lines() l)
          and not exists (select l from zz_sg_rehearsal.lines() l except all select l from zz_sg_rehearsal.before_lines),
          're-applied: every comparison line the same');
select * from finish();
rollback;
