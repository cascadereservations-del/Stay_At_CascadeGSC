-- gw-after.sql: read only. After the first hourly run that follows the deploy (run from a temp copy with __SINCE__ replaced by the deploy time, UTC,
-- written as 2026-12-26 03:12:00+00). Counts only: the hourly job's heartbeat since then, and the message log rows written since then by message, channel and status.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'A heartbeat ' || case when last_started_at >= timestamptz '__SINCE__' then 'ran since the deploy' else 'has NOT run since the deploy' end
  || ', ' || case when last_succeeded_at >= timestamptz '__SINCE__' then 'succeeded' else 'no success yet' end
  || ', failures in a row ' || consecutive_failures from public.job_heartbeats where job_name = 'guest-messages-hourly';
select 'A log ' || message_key || ' ' || channel || ' ' || status || ' x' || count(*)
  from public.guest_message_log where created_at >= timestamptz '__SINCE__' group by message_key, channel, status order by 1;
select 'A log rows failed since the deploy ' || count(*) from public.guest_message_log where created_at >= timestamptz '__SINCE__' and status = 'failed';
rollback;
