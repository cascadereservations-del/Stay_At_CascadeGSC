-- door_codes_rehearsal.sql: for the rehearsal on a restored copy of the live database ONLY (migration-rehearsal-on-host.sh runs it after the two
-- migrations of door-rehearsal.release.json, with CASCADE_REHEARSAL_PRE_SQL=door-rehearsal-pre.sql). It never runs on the live database.
-- On the real records: the switches as seeded, one pass of the job as the door-codes function makes it (lock_writes false), what that pass wrote and
-- what it did not, every comparison line unchanged, then the undo (undo-door-codes-db.sql word for word) and the schema back as it was.
-- All in one transaction that is thrown away.
begin;
set local timezone to 'Asia/Manila';
set local jit to off;
select plan(19);
select is((select value from public.app_settings where key = 'door_codes'), '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb, 'the switches: on, nothing written to the lock, no message sent by itself');
select ok((select count(*) = 1 and bool_and(expected_interval_seconds = 600) from public.job_heartbeats where job_name = 'door-codes-5m'), 'the job heartbeat row is there');
select ok((select count(*) = 1 from public.calendar_events c where c.status = 'confirmed' and c.checkin_date = date '2026-12-23' and c.checkout_date = date '2026-12-26'), 'the stay in the unit now (in 23 Dec, out 26 Dec) is on the calendar');
create temp table _n0 as select (select count(*) from public.automation_outbox) o, (select count(*) from public.guest_message_log) g, (select count(*) from public.guest_conversation_messages) m,
  (select count(*) from public.staff_push_claims) p, (select count(*) from public.work_orders) w;
-- one pass of the job, as door-codes makes it: the tick, then the report with a healthy lock read (battery 80, gateway online)
create temp table _tick as select public.door_codes_tick_v1(now()) t;
select is((select t -> 'jobs' from _tick), '[]'::jsonb, 'lock_writes false: the job gets no add, change or delete to make');
select is((select t -> 'tests' from _tick), '[]'::jsonb, 'and no test to look for');
select is((select t -> 'nudges' from _tick), '[]'::jsonb, 'and no alert');
select is((select public.door_codes_report_v1(jsonb_build_object('status', jsonb_build_object('ok', true, 'battery', 80, 'gateway_online', true, 'entry_read', true, 'last_entry_at_ms', null, 'last_entry_type', null))) -> 'nudges'), '[]'::jsonb, 'a healthy lock read claims no alert');
select ok(not exists (select 1 from public.door_codes d where d.lock_status <> 'pending' or d.ttlock_pwd_id is not null or d.on_lock_at is not null or d.lock_tried_at is not null), 'no code is on the lock or was tried there');
select ok(not exists (select 1 from public.door_code_events e where e.kind not in ('set')), 'the only events are codes proposed (no lock, test, send or removal)');
select ok(not exists (select 1 from public.door_codes d join public.calendar_events c on c.uid = d.stay_uid and c.status = 'confirmed' where c.checkin_date < (now() at time zone 'Asia/Manila')::date), 'codes only for stays not yet checked in');
select ok(not exists (select 1 from public.door_codes d join public.calendar_events c on c.uid = d.stay_uid where c.status = 'confirmed' and c.checkin_date = date '2026-12-23' and c.checkout_date = date '2026-12-26'), 'the stay in the unit now has no door code row');
select ok(not exists (select 1 from public.door_code_nudges n join public.calendar_events c on c.uid = n.stay_uid where c.status = 'confirmed' and c.checkin_date = date '2026-12-23' and c.checkout_date = date '2026-12-26'), 'and no door code alert');
select ok(not exists (select 1 from public.door_codes d join public.calendar_events c on c.uid = d.stay_uid where c.source <> 'direct' and c.uid !~* '^(direct:|cascade-direct-)'), 'no code for an Airbnb stay by itself');
select ok((select o = (select count(*) from public.automation_outbox) and g = (select count(*) from public.guest_message_log) and m = (select count(*) from public.guest_conversation_messages) from _n0), 'the pass queued no message to a guest');
select ok((select p = (select count(*) from public.staff_push_claims) and w = (select count(*) from public.work_orders) from _n0), 'the pass claimed no push and opened no to-do');
select ok(not exists (select l from zz_door_rehearsal.before_lines except all select zz_door_rehearsal.lines()) and not exists (select zz_door_rehearsal.lines() except all select l from zz_door_rehearsal.before_lines), 'prices, bookings, calendar, pay, stay marks and the door press: every line the same after the change and its first pass');
select diag('codes proposed for direct stays not yet checked in: ' || (select count(*) from public.door_codes));
-- the undo, word for word (scripts/release/door-codes/undo-door-codes-db.sql without its begin/commit)
set local lock_timeout = '10s';

do $guard$
begin
  if to_regclass('public.door_codes') is not null
     and exists (select 1 from public.door_codes where ttlock_pwd_id is not null or on_lock_at is not null or lock_status = 'on_lock') then
    raise exception 'a door code reached the lock: delete it in the TTLock app first, then ask the main chat' using errcode = '55000';
  end if;
end $guard$;

-- ---------------------------------------------------------------- supabase/rollbacks/20270206_door_codes_cron.sql, word for word
-- rollback_20270206_door_codes_cron.sql: undoes 20270206000100_door_codes_cron.sql. Idempotent.
-- Stops the pg_cron job door-codes-5m and deletes its heartbeat row. The function door-codes stays deployed; it then only runs by hand.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
do $$
begin
  if to_regclass('cron.job') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'door-codes-5m';
  else
    raise notice 'pg_cron absent (rehearsal copy) - nothing to unschedule';
  end if;
end $$;
delete from public.job_heartbeats where job_name = 'door-codes-5m';

-- ---------------------------------------------------------------- the job's own rows of the release window (never on the lock: checked above)
do $rows$
begin
  if to_regclass('public.door_code_events') is not null then delete from public.door_code_events; end if;
  if to_regclass('public.door_code_nudges') is not null then delete from public.door_code_nudges; end if;
  if to_regclass('public.door_codes') is not null then delete from public.door_codes; end if;
end $rows$;

-- ---------------------------------------------------------------- supabase/rollbacks/20270206_door_codes.sql, word for word
-- Compensating rollback for door_codes_20270206. Every function of the release goes; nothing existing was changed, so nothing is put back.
-- The three tables are dropped when empty. When they hold rows they stay (nothing reads them once the functions are gone, and a re-apply finds them
-- again): a code already on the lock stays there until its end time, so delete it in the TTLock app if the rollback must take it off at once.
-- The app_settings row door_codes stays (a reader that is gone ignores it); its anon policy goes.
-- door_lock_status (the lock's latest reads, a cache the job rewrites every 5 minutes) is dropped. A "Replace the door lock batteries" to-do the job
-- opened stays in the task list as an ordinary work order (tick it done by hand).
-- Roll back the Staff app and the door-codes edge function (and its cron job, 20270206000100) first: the app hides the Door code section when
-- staff_door_code_v1 is missing.

drop function if exists public.staff_door_lock_stats_v1(uuid);
drop function if exists public.door_lock_status_put_v1(uuid, jsonb, timestamptz);
drop function if exists public.door_lock_reads_v1(uuid, timestamptz);
drop function if exists public.door_lock_property_v1(uuid);
drop function if exists public.staff_door_code_v1(text);
drop function if exists public.staff_door_code_set_v1(text, text);
drop function if exists public.staff_door_code_sent_v1(text, boolean);
drop function if exists public.staff_door_code_test_v1(text);
drop function if exists public.staff_door_code_history_v1(text);
drop function if exists public.staff_door_code_allow_v1(text);
drop function if exists public.door_codes_tick_v1(timestamptz);
drop function if exists public.door_codes_report_v1(jsonb);
drop function if exists public.door_code_read_v1(uuid, text, boolean);
drop function if exists public.door_code_caller_v1(text, boolean);
drop function if exists public.door_code_test_state_v1(public.door_codes, timestamptz);
drop function if exists public.door_code_role_v1(uuid);
drop function if exists public.door_code_put_v1(uuid, text, text, text, text, uuid, text);
drop function if exists public.door_code_event_v1(uuid, text, uuid, jsonb);
drop function if exists public.door_code_lock_name_v1(text, date, date, text);
drop function if exists public.door_code_proposed_v1(uuid, text, integer);
drop function if exists public.door_code_start_v1(uuid, text, timestamptz);
drop function if exists public.door_code_test_day_v1(uuid, text, date);
drop function if exists public.door_code_window_v1(uuid, text, timestamptz);
drop function if exists public.door_code_ready_v1(uuid, text);
drop function if exists public.door_code_stay_v1(uuid, text);
drop function if exists public.door_code_in_use_v1(uuid, text, text);
drop function if exists public.door_code_weak_v1(text);
drop function if exists public.door_codes_settings_v1();

drop policy if exists app_settings_door_codes_closed_anon on public.app_settings;

drop table if exists public.door_lock_status;

do $r$
begin
  if to_regclass('public.door_code_nudges') is not null and not exists (select 1 from public.door_code_nudges) then drop table public.door_code_nudges; end if;
  if to_regclass('public.door_codes') is not null and not exists (select 1 from public.door_codes) then
    drop table if exists public.door_code_events;
    drop table public.door_codes;
  end if;
end $r$;

-- ---------------------------------------------------------------- the settings row the migration seeded, and the two ledger rows
delete from public.app_settings where key = 'door_codes';
do $$ begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute $q$delete from supabase_migrations.schema_migrations where version in ('20270206000000', '20270206000100')$q$;
  end if;
end $$;

do $check$
begin
  if to_regclass('public.door_codes') is not null or to_regclass('public.door_code_events') is not null or to_regclass('public.door_code_nudges') is not null
     or to_regclass('public.door_lock_status') is not null
     or exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and (proname like 'door\_code%' or proname like 'door\_lock%' or proname like 'staff\_door\_%')) then
    raise exception 'undo incomplete: a door codes table or function is still there' using errcode = '55000';
  end if;
end $check$;

select is(zz_door_rehearsal.fp(), (select fp from zz_door_rehearsal.before_fp), 'after the undo the schema, settings keys, ledger and heartbeats are as before the change');
select ok(not exists (select l from zz_door_rehearsal.before_lines except all select zz_door_rehearsal.lines()) and not exists (select zz_door_rehearsal.lines() except all select l from zz_door_rehearsal.before_lines), 'and every comparison line the same after the undo');
select ok(to_regclass('public.door_codes') is null and not exists (select 1 from public.app_settings where key = 'door_codes'), 'no door code table and no switches row left');
select * from finish();
rollback;
