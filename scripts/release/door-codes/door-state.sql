-- door-state.sql: read-only. Where the release stands; run in step 2.1 (before) and step 6.3 (after). Not compared line by line: each line is read.
-- W is the window start: copy its value into door-after.sql in place of __SINCE__ (step 6.2). Counts and switches only: no names, no codes, no secrets.
-- Before (step 2.1) it must read: S setting absent, S door tables none, S ledger newest 20270205000000 and door none, S cron door-codes-5m 0,
-- S heartbeat door-codes-5m 0, S vault cascade_cron_shared_secret Set, S stay in the unit now 1. Anything else: stop.
begin transaction read only;
set local timezone to 'UTC';
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'W since ' || to_char(now(), 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
select 'S setting ' || coalesce((select 'present ' || value::text from public.app_settings where key = 'door_codes'), 'absent');
select 'S door tables ' || coalesce((select string_agg(c.relname, ',' order by c.relname) from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname like 'door\_%'), 'none');
select 'S ledger newest ' || max(version) || ' door ' || coalesce(string_agg(version, ',' order by version) filter (where version like '20270206%'), 'none') from supabase_migrations.schema_migrations;
select 'S cron door-codes-5m ' || count(*) || coalesce(' ' || string_agg(schedule || ' active ' || active::text, ','), '') from cron.job where jobname = 'door-codes-5m';
select 'S heartbeat door-codes-5m ' || count(*) || coalesce(' last ok ' || max(to_char(last_succeeded_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), '') from public.job_heartbeats where job_name = 'door-codes-5m';
select 'S vault cascade_cron_shared_secret ' || case when exists (select 1 from vault.secrets where name = 'cascade_cron_shared_secret') then 'Set' else 'Not set' end;
select 'S stay in the unit now ' || count(*) from public.calendar_events c where c.status = 'confirmed' and c.checkin_date = date '2026-12-23' and c.checkout_date = date '2026-12-26';
select 'L door presses last 2 h ' || count(*) from public.entry_unlock_log where started_at > now() - interval '2 hours';
select 'M queued last 2 h ' || event_type || ' ' || count(*) from public.automation_outbox where created_at > now() - interval '2 hours' group by event_type order by 1;
select 'M guest message last 2 h ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at > now() - interval '2 hours' group by message_key, channel, status order by 1;
select 'M push claimed last 2 h ' || split_part(key, ':', 1) || ' ' || count(*) from public.staff_push_claims where claimed_at > now() - interval '2 hours' group by split_part(key, ':', 1) order by 1;
rollback;
