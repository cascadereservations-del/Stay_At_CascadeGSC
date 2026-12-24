-- gc-state.sql: read-only. Where the release stands; run in step 2.1 (before) and step 7.3 (after). Not compared line by line: each line is read.
-- W is the window start: copy its value into gc-runs.sql, gc-after.sql and (only for an undo) undo-gc-codes.sql in place of __SINCE__.
-- Counts and switches only: no names, no codes, no secrets.
-- Before (step 2.1) it must read:
--   S setting present {"enabled": true, "lock_writes": false, "auto_send_direct": false}
--   S ledger door 20270206000000,20270206000100        (20270206000200 not there yet)
--   S column window_hand_key absent                    S tick adopt no
--   S cron door-codes-5m 1 */5 * * * * active true     S heartbeat door-codes-5m 1 last ok <within the last 10 minutes>
--   S codes held by hand 0                             S codes on the lock 0
--   S vault cascade_cron_shared_secret Set
-- Anything else: stop.
begin transaction read only;
set local timezone to 'UTC';
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'W since ' || to_char(now(), 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
select 'S setting ' || coalesce((select 'present ' || value::text from public.app_settings where key = 'door_codes'), 'absent');
select 'S ledger door ' || coalesce(string_agg(version, ',' order by version), 'none') from supabase_migrations.schema_migrations where version like '20270206%';
select 'S column window_hand_key ' || case when exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'window_hand_key') then 'present' else 'absent' end;
select 'S tick adopt ' || case when pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%''adopt'', v_adopt%' then 'yes' else 'no' end;
select 'S report v2 ' || case when to_regprocedure('public.door_codes_report_v2(jsonb)') is null then 'absent' else 'present' end
    || ', peek ' || case when to_regprocedure('public.staff_door_code_peek_v1(text)') is null then 'absent' else 'present' end;
select 'S cron door-codes-5m ' || count(*) || coalesce(' ' || string_agg(schedule || ' active ' || active::text, ','), '') from cron.job where jobname = 'door-codes-5m';
select 'S heartbeat door-codes-5m ' || count(*) || coalesce(' last ok ' || max(to_char(last_succeeded_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), '') from public.job_heartbeats where job_name = 'door-codes-5m';
select 'S vault cascade_cron_shared_secret ' || case when exists (select 1 from vault.secrets where name = 'cascade_cron_shared_secret') then 'Set' else 'Not set' end;
select 'S codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', failed ' || count(*) filter (where lock_status = 'failed') || ')'
  from public.door_codes where removed_at is null;
select 'S codes on the lock ' || count(*) from public.door_codes where lock_status = 'on_lock' or ttlock_pwd_id is not null;
select 'S codes held by hand ' || count(*) from public.door_codes d where to_jsonb(d) ->> 'window_hand_key' is not null;
select 'S owner accounts active ' || count(*) from public.staff_access_profiles where role = 'owner' and disabled_at is null;
select 'L door presses last 2 h ' || count(*) from public.entry_unlock_log where started_at > now() - interval '2 hours';
select 'M queued last 2 h ' || event_type || ' ' || count(*) from public.automation_outbox where created_at > now() - interval '2 hours' group by event_type order by 1;
select 'M guest message last 2 h ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at > now() - interval '2 hours' group by message_key, channel, status order by 1;
select 'M push claimed last 2 h ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
  from public.staff_push_claims where claimed_at > now() - interval '2 hours') q group by k order by 1;
select 'M door code alerts claimed last 2 h ' || reason || ' ' || count(*) from public.door_code_nudges where claimed_at > now() - interval '2 hours' group by reason order by 1;
rollback;
