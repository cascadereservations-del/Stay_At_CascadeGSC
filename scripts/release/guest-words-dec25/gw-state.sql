-- gw-state.sql: read only (one read-only transaction; early-checks.sh guards it). What the new guest-messages code relies on in the live database:
-- the booking page's read (intake_guest_context_v1, service_role only), the message log, the hourly job and its secret in Vault (name only, never the value).
-- Also prints, for the record only: the hourly job's last run and the newest message log time (no names, no booking ids).
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'S intake_guest_context_v1(text) ' || case when to_regprocedure('public.intake_guest_context_v1(text)') is null then 'missing'
  when has_function_privilege('service_role', 'public.intake_guest_context_v1(text)', 'execute') then 'present, service_role may run it'
  else 'present, service_role may NOT run it' end;
select 'S guest_message_log ' || case when to_regclass('public.guest_message_log') is null then 'missing' else 'present' end;
select 'S cron guest-messages-hourly ' || coalesce((select case when active then 'active' else 'inactive' end || ' at ' || schedule from cron.job where jobname = 'guest-messages-hourly'), 'missing');
select 'S vault cascade_cron_shared_secret ' || case when exists (select 1 from vault.secrets where name = 'cascade_cron_shared_secret') then 'Set' else 'Not set' end;
select 'W heartbeat guest-messages-hourly last started ' || coalesce(to_char(last_started_at at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'), 'never')
  || ', last succeeded ' || coalesce(to_char(last_succeeded_at at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'), 'never')
  || ', failures in a row ' || consecutive_failures from public.job_heartbeats where job_name = 'guest-messages-hourly';
select 'W newest guest message log ' || coalesce(to_char(max(created_at) at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'), 'none') from public.guest_message_log;
rollback;
