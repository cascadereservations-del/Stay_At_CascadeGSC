-- door-after.sql: read-only, after the release (step 6.2). Every numbered line must read ok. Before running it, put the W value of state-before.txt
-- in place of __SINCE__ (a copy on the laptop, never committed). The M lines are counts, for the report; they hold no text, no names and no codes.
-- 9, 10 and 11 cover the whole release window, from the start of step 2 (before any deploy) to now.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
with s as (select timestamptz '__SINCE__' since, (now() at time zone 'Asia/Manila')::date today),
     runs as (select r.status_code, r.content::jsonb j from net._http_response r, s
               where r.created >= s.since and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%')
select case when ok then 'ok    ' else 'FAIL  ' end || n || '. ' || what from s, lateral (values
  (1, 'the switches are exactly on, nothing written to the lock, no message sent by itself',
      (select value from public.app_settings where key = 'door_codes') = '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb),
  (2, 'the ledger holds 20270206000000 and 20270206000100',
      (select count(*) from supabase_migrations.schema_migrations where version in ('20270206000000', '20270206000100')) = 2),
  (3, 'one active door-codes-5m job every 5 minutes, and its heartbeat row',
      (select count(*) from cron.job where jobname = 'door-codes-5m' and active and schedule = '*/5 * * * *') = 1
      and (select count(*) from public.job_heartbeats where job_name = 'door-codes-5m' and expected_interval_seconds = 600) = 1),
  (4, 'the job ran since the start and answered 200',
      (select count(*) from runs) >= 1 and (select bool_and(status_code = 200) from runs)
      and (select last_succeeded_at >= s.since from public.job_heartbeats where job_name = 'door-codes-5m')),
  (5, 'every run since the start: lock_writes false, no add, change or delete, no test',
      (select count(*) from runs) >= 1
      and (select bool_and(j ->> 'lock_writes' = 'false' and (j ->> 'jobs')::int = 0 and (j ->> 'done')::int = 0 and (j ->> 'failed')::int = 0 and (j ->> 'tests')::int = 0) from runs)),
  (6, 'no code is on the lock or was tried there, and no lock, test or send event',
      not exists (select 1 from public.door_codes d where d.lock_status <> 'pending' or d.ttlock_pwd_id is not null or d.on_lock_at is not null or d.lock_tried_at is not null)
      and not exists (select 1 from public.door_code_events e where e.kind not in ('set'))),
  (7, 'codes only for direct stays not yet checked in',
      not exists (select 1 from public.door_codes d join public.calendar_events c on c.uid = d.stay_uid and c.property_id = d.property_id
                   where c.checkin_date < s.today or (c.source <> 'direct' and c.uid !~* '^(direct:|cascade-direct-)'))),
  (8, 'the stay in the unit now (in 23 Dec, out 26 Dec) is on the calendar, with no door code row and no door code alert',
      (select count(*) from public.calendar_events c where c.status = 'confirmed' and c.checkin_date = date '2026-12-23' and c.checkout_date = date '2026-12-26') = 1
      and not exists (select 1 from public.door_codes d join public.calendar_events c on c.uid = d.stay_uid and c.property_id = d.property_id
                       where c.status = 'confirmed' and c.checkin_date = date '2026-12-23' and c.checkout_date = date '2026-12-26')
      and not exists (select 1 from public.door_code_nudges n join public.calendar_events c on c.uid = n.stay_uid and c.property_id = n.property_id
                       where c.status = 'confirmed' and c.checkin_date = date '2026-12-23' and c.checkout_date = date '2026-12-26')),
  (9, 'no message to a guest was queued or sent since the start (outbox, message log, chat replies)',
      (select count(*) from public.automation_outbox o where o.created_at >= s.since) = 0
      and (select count(*) from public.guest_message_log g where g.created_at >= s.since) = 0
      and (select count(*) from public.guest_conversation_messages m where m.created_at >= s.since and m.direction <> 'inbound') = 0),
  (10, 'no staff push was claimed since the start, except a door lock alert (battery, lock not reachable, lock back)',
      (select count(*) from public.staff_push_claims p where p.claimed_at >= s.since
         and p.key !~ '^door_code:(battery_low|lock_unreachable|lock_back):') = 0),
  (11, 'the only door code alerts claimed are lock alerts',
      not exists (select 1 from public.door_code_nudges n where n.reason not in ('battery_low', 'lock_unreachable', 'lock_back')))
) as t(n, what, ok) order by n;
-- for the report: counts only
select 'M runs since start ' || count(*) || ', alerts sent ' || coalesce(sum((r.content::jsonb ->> 'alerts_sent')::int), 0) || ', connected ' || coalesce(string_agg(distinct r.content::jsonb ->> 'connected', '/'), '-')
  from net._http_response r where r.created >= timestamptz '__SINCE__' and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%';
select 'M lock battery ' || coalesce(battery::text, '-') || '% gateway online ' || coalesce(gateway_online::text, '-') from public.door_lock_status;
select 'M lock alert claimed ' || reason || ' ' || count(*) || ' sent ' || count(sent_at) from public.door_code_nudges group by reason order by 1;
select 'M battery to-do opened ' || count(*) from public.work_orders where idempotency_key like 'door_battery:%' and created_at >= timestamptz '__SINCE__';
select 'M codes proposed ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ')' from public.door_codes where removed_at is null;
select 'M push claimed since start ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
  from public.staff_push_claims where claimed_at >= timestamptz '__SINCE__') q group by k order by 1;
select 'M queued since start ' || event_type || ' ' || count(*) from public.automation_outbox where created_at >= timestamptz '__SINCE__' group by event_type order by 1;
select 'M guest message since start ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at >= timestamptz '__SINCE__' group by message_key, channel, status order by 1;
rollback;
