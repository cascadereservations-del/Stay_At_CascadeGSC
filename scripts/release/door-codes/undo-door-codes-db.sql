-- undo-door-codes-db.sql: takes the cron job and then door_codes_20270206 back in ONE transaction, and leaves the database as it was before the release
-- (the schema fingerprint of door-schema.sql equal to the one taken in step 2). Run it with scripts/migrations/run-sql-on-host.sh, AFTER the Staff app
-- and the door-codes function are back (UNDO 1 and 2). Only when a live check fails. Rehearsed in step 1.4 (door_codes_rehearsal.sql) and locally.
-- 1. It stops at once if any code ever reached the lock (lock_writes is false in this release, so none should have). Then a person deletes that code in
--    the TTLock app first and asks the main chat: nothing here is undone.
-- 2. The two rollback files of supabase/rollbacks, word for word (without their own begin/commit).
-- 3. What the job wrote during the release (proposed codes that never reached the lock, their events, alert claims) is deleted first, so the
--    rollback drops the three tables instead of keeping them; the settings row door_codes (absent before: step 2.1 checks it) and the two ledger rows go.
-- Left on purpose: a "Replace the door lock batteries" to-do the job may have opened (an ordinary work order; door-after.sql names it), and the push
-- claims of alerts already sent (staff_push_claims, a sent-once list).
begin;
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
commit;
