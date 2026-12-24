-- gc_rehearsal.sql: for the rehearsal on a restored copy of the live database ONLY (migration-rehearsal-on-host.sh runs it after the migration of
-- door_code_staff_read_20270206.release.json, with CASCADE_REHEARSAL_PRE_SQL=gc-rehearsal-pre.sql). It never runs on the live database.
-- On the real records: the switches; one pass as the job makes it (lock_writes false: no lock job); a MADE-UP stay on a MADE-UP property (name Zr,
-- digits 4826, invented) recorded by the owner account found by its role, as gc-record.sql does; the job's adopt-only answer with a window set by hand;
-- a second pass keeps that window; no real code moves onto the lock; no message, push, to-do or alert; every N to D line the same; then the undo
-- (undo-gc-codes.sql's block and undo-gc-db.sql, word for word) and the schema back as it was. All in one transaction that is thrown away.
begin;
set local timezone to 'Asia/Manila';
set local jit to off;
select plan(16);
select is((select value from public.app_settings where key = 'door_codes'), '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb, 'the switches: on, nothing written to the lock, no message sent by itself');
select ok(exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'window_hand_key'), 'the new column is there');
select is((select count(*)::int from public.staff_access_profiles where role = 'owner' and disabled_at is null), 1, 'exactly one active owner account (gc-record.sql needs it)');
create temp table _n0 as select (select count(*) from public.automation_outbox) o, (select count(*) from public.guest_message_log) g,
  (select count(*) from public.guest_conversation_messages) m, (select count(*) from public.staff_push_claims) p, (select count(*) from public.work_orders) w,
  (select count(*) from public.door_code_nudges) n;
create temp table _real as select id from public.door_codes;
create temp table _t1 as select public.door_codes_tick_v1(now()) t;
select is((select t -> 'jobs' from _t1), '[]'::jsonb, 'lock_writes false: the pass gives the job no add, change or delete');
select diag('codes waiting in the app on the restored copy (adopt list): ' || (select jsonb_array_length(t -> 'adopt') from _t1));

-- a made-up property and stay (never on the live database), recorded by the owner account found by its role
insert into public.properties(id, name, is_active) values ('dd900000-0000-4000-8000-0000000000a1', 'Synthetic Rehearsal', true);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('dd900000-0000-4000-8000-0000000000a1', 'zz-gc-rehearsal@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 2, public.manila_today() + 4, 'Zr Rehearsal');
select set_config('request.jwt.claims', json_build_object('sub', (select user_id from public.staff_access_profiles where role = 'owner' and disabled_at is null),
                  'role', 'authenticated', 'iat', extract(epoch from now())::bigint)::text, true);
select is((select count(*)::int from public.calendar_events c cross join lateral public.door_code_stay_v1(c.property_id, c.uid) s
            where c.status = 'confirmed' and c.checkin_date = public.manila_today() + 2 and lower(s.first_name) = 'zr'), 1, 'the stay is found by first name and check-in date (as gc-record.sql)');
select ok(public.staff_door_code_set_v1('zz-gc-rehearsal@test.invalid', '4826') @> '{"ok": true, "code": "4826", "lock_status": "pending"}', 'the owner records the digits through the app''s own path');
select set_config('request.jwt.claims', '', true);
select set_config('gc.id', (select id::text from public.door_codes where stay_uid = 'zz-gc-rehearsal@test.invalid' and removed_at is null), true);
create temp table _t2 as select public.door_codes_tick_v1(now()) t;
select ok((select t -> 'adopt' @> jsonb_build_array(jsonb_build_object('id', current_setting('gc.id'), 'code', '4826')) and t -> 'jobs' = '[]'::jsonb from _t2),
          'the next pass lists it for adopt only, with no lock job');
-- the job's adopt-only answer: the lock has the same digits under "Zr", set by hand from tomorrow 12:00 to the check-out day 13:00
select set_config('gc.ls', ((extract(epoch from ((public.manila_today() + 1) + time '12:00') at time zone 'Asia/Manila') * 1000)::bigint)::text, true);
select set_config('gc.le', ((extract(epoch from ((public.manila_today() + 4) + time '13:00') at time zone 'Asia/Manila') * 1000)::bigint)::text, true);
select is(public.door_codes_report_v2(jsonb_build_object('lock', jsonb_build_array(jsonb_build_object('id', current_setting('gc.id'), 'op', 'add', 'ok', true,
          'adopted', true, 'hand', true, 'pwd_id', 99001, 'start_ms', current_setting('gc.ls')::bigint, 'end_ms', current_setting('gc.le')::bigint)),
          'status', jsonb_build_object('ok', true, 'battery', 80, 'gateway_online', true))) -> 'nudges', '[]'::jsonb, 'the adopt-only answer and a healthy lock read: no alert');
select ok((select lock_status = 'on_lock' and ttlock_pwd_id = 99001 and window_hand_key is not null and valid_from = to_timestamp(current_setting('gc.ls')::bigint / 1000.0)
             and valid_to = to_timestamp(current_setting('gc.le')::bigint / 1000.0) from public.door_codes where id = current_setting('gc.id')::uuid),
          'on the lock with the lock''s own window, held');
create temp table _t3 as select public.door_codes_tick_v1(now()) t;
select ok((select lock_status = 'on_lock' and valid_from = to_timestamp(current_setting('gc.ls')::bigint / 1000.0) from public.door_codes where id = current_setting('gc.id')::uuid)
          and (select not (t -> 'adopt' @> jsonb_build_array(jsonb_build_object('id', current_setting('gc.id')))) and t -> 'jobs' = '[]'::jsonb from _t3),
          'a second pass keeps the window set by hand; nothing to adopt again, no lock job');
select ok(not exists (select 1 from public.door_codes d where d.id in (select id from _real) and (d.lock_status = 'on_lock' or d.ttlock_pwd_id is not null or d.window_hand_key is not null)),
          'no real code went on the lock or was held');
select ok((select o = (select count(*) from public.automation_outbox) and g = (select count(*) from public.guest_message_log) and m = (select count(*) from public.guest_conversation_messages)
                  and p = (select count(*) from public.staff_push_claims) and w = (select count(*) from public.work_orders) and n = (select count(*) from public.door_code_nudges) from _n0),
          'no guest message, push, to-do or door code alert');
create temp table _skip as select 'E ' || left(md5('zz-gc-rehearsal@test.invalid'), 10) || '%' pat;
select ok(not exists (select l from zz_gc_rehearsal.before_lines except all select l from zz_gc_rehearsal.lines() l where l not like (select pat from _skip))
          and not exists (select l from zz_gc_rehearsal.lines() l where l not like (select pat from _skip) except all select l from zz_gc_rehearsal.before_lines),
          'prices, bookings, calendar, pay, stay marks and the door press: every line the same (the made-up stay left out)');

-- the undo, word for word: undo-gc-codes.sql's block (W = the start of this transaction), then undo-gc-db.sql without its begin/commit
select set_config('gc.since', (now() - interval '1 second')::text, true);
do $u$
declare v_since timestamptz; v_owner uuid; v_n int := 0; r record;
begin
  if current_setting('gc.since') like '\_\_%' then raise exception 'undo-gc-codes: __SINCE__ was not replaced' using errcode = '22023'; end if;
  v_since := current_setting('gc.since')::timestamptz;
  select p.user_id into v_owner from public.staff_access_profiles p where p.role = 'owner' and p.disabled_at is null;
  for r in select d.id from public.door_codes d where d.removed_at is null and d.set_by = v_owner and d.set_at >= v_since for update loop
    update public.door_codes d set removed_at = now(), removed_reason = 'changed', lock_status = 'removed', code = null, ttlock_pwd_id = null, lock_error = null
     where d.id = r.id;
    perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "undo", "lock": "kept"}'::jsonb);
    v_n := v_n + 1;
  end loop;
  perform set_config('gc.n', v_n::text, true);
end $u$;

select ok((select removed_at is not null and lock_status = 'removed' and code is null and ttlock_pwd_id is null from public.door_codes where id = current_setting('gc.id')::uuid)
          and current_setting('gc.n') = '1', 'undo: the recorded code is out of the app, its TTLock id forgotten (the lock is never touched)');
-- ---------------------------------------------------------------- undo-gc-db.sql without its begin/commit, word for word
set local lock_timeout = '10s';

-- ---------------------------------------------------------------- supabase/rollbacks/20270206_door_code_staff_read.sql, word for word

drop function if exists public.staff_door_code_peek_v1(text);
drop function if exists public.door_code_peek_at_v1(text, timestamp);
drop function if exists public.door_codes_report_v2(jsonb);

-- door_codes_tick_v1 as door_codes_20270206 had it (supabase/migrations/20270206000000_door_codes.sql, word for word)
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

revoke all on function public.door_codes_tick_v1(timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.door_codes_tick_v1(timestamptz) to service_role;
comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts.';

drop function if exists public.door_code_stay_key_v1(uuid, text);
alter table public.door_codes drop column if exists window_hand_key;

-- ---------------------------------------------------------------- the ledger row of the release
do $$ begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute $q$delete from supabase_migrations.schema_migrations where version = '20270206000200'$q$;
  end if;
end $$;

do $check$
begin
  if to_regprocedure('public.door_codes_report_v2(jsonb)') is not null or to_regprocedure('public.staff_door_code_peek_v1(text)') is not null
     or to_regprocedure('public.door_code_stay_key_v1(uuid,text)') is not null
     or exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'window_hand_key')
     or pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%window_hand_key%' then
    raise exception 'undo incomplete: a part of door_code_staff_read_20270206 is still there' using errcode = '55000';
  end if;
end $check$;

select is(zz_gc_rehearsal.fp(), (select fp from zz_gc_rehearsal.before_fp), 'after the undo the schema, settings keys, ledger and heartbeats are as before the change');
select ok(not exists (select l from zz_gc_rehearsal.before_lines except all select l from zz_gc_rehearsal.lines() l where l not like (select pat from _skip))
          and not exists (select l from zz_gc_rehearsal.lines() l where l not like (select pat from _skip) except all select l from zz_gc_rehearsal.before_lines),
          'and every comparison line the same after the undo');
select * from finish();
rollback;
