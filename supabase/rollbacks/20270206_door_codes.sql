-- Compensating rollback for door_codes_20270206. Every function of the release goes; nothing existing was changed, so nothing is put back.
-- The three tables are dropped when empty. When they hold rows they stay (nothing reads them once the functions are gone, and a re-apply finds them
-- again): a code already on the lock stays there until its end time, so delete it in the TTLock app if the rollback must take it off at once.
-- The app_settings row door_codes stays (a reader that is gone ignores it); its anon policy goes.
-- door_lock_status (the lock's latest reads, a cache the job rewrites every 5 minutes) is dropped. A "Replace the door lock batteries" to-do the job
-- opened stays in the task list as an ordinary work order (tick it done by hand).
-- Roll back the Staff app and the door-codes edge function (and its cron job, 20270206000100) first: the app hides the Door code section when
-- staff_door_code_v1 is missing.
begin;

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

commit;
