-- sg-after.sql: read-only, after the release (step 7.2). Every numbered line must read ok. Before running it, put the W value of state-before.txt in place
-- of __SINCE__ and the W value of state-applied.txt (step 5.2, right after the migration) in place of __APPLIED__ (a copy on the laptop, never committed).
-- No digits of a code, no TTLock id, no name: counts, reasons and stay dates only; any run of 4 or more digits in a printed line is masked (####).
-- 1-13 cover the whole release window, from the start of step 2 (before any deploy) to now. The M lines are for the report.
begin transaction read only;
set local timezone to 'Asia/Manila';
\pset format unaligned
\pset tuples_only on
\pset pager off
with s as (select timestamptz '__SINCE__' since, timestamptz '__APPLIED__' applied),
     runs as (select r.created, r.status_code, r.content::jsonb j from net._http_response r, s
               where r.created >= s.since and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'),
     ev as (select e.* from public.door_code_events e, s where e.at >= s.since),
     fresh as (select d.* from public.door_codes d, s where d.set_at >= s.since),
     src as (select d.id, coalesce((select case when e.source = 'direct' or d.stay_uid ~* '^(direct:|cascade-direct-)' then 'direct' else e.source end
                                      from public.calendar_events e where e.property_id = d.property_id and e.uid = d.stay_uid order by e.checkin_date desc, e.id limit 1), 'none') source
               from fresh d)
select regexp_replace(case when ok then 'ok      ' else 'NOT OK  ' end || n || '. ' || what, '[0-9]{4,}', '####', 'g') from s, lateral (values
  (1, 'the switches are exactly as before: on, lock_writes false (nothing written to the lock), auto_send_direct false (no message sent by itself)',
      (select value from public.app_settings where key = 'door_codes') = '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb),
  (2, 'the ledger holds the safeguards row (door_code_safeguards) after the three door code rows, and no notices draft row',
      (select count(*) from supabase_migrations.schema_migrations where version in ('20270206000000', '20270206000100', '20270206000200')) = 3
      and exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000400' and name = 'door_code_safeguards')
      and not exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000300')),
  (3, 'the safeguards are in place: 15 new columns, the new pass (held check-out, the lock read wait), report v3, the Remove and Keep answers',
      (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'door_codes'
         and column_name in ('missing_since', 'missing_answer_at', 'missing_answer_by', 'hold_from', 'hold_to', 'hold_since', 'hold_answer_at', 'hold_answer_by',
                             'hand_start', 'last_used_at', 'lock_end_was', 'ext_since', 'co_hold_since', 'co_end_was', 'co_hold_to')) = 15
      and pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%checkout_recent_use%'
      and pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%v_read_at%'
      and to_regprocedure('public.door_codes_report_v3(jsonb)') is not null
      and to_regprocedure('public.staff_door_code_remove_v1(text)') is not null and to_regprocedure('public.staff_door_code_keep_v1(text)') is not null),
  (4, 'every job run since the start answered 200 with lock_writes false and no TTLock add, change or delete (jobs, done, failed 0); runs both before and after the migration',
      (select count(*) from runs where created < s.applied) >= 1 and (select count(*) from runs where created >= s.applied) >= 1
      and (select bool_and(status_code = 200 and j ->> 'ok' = 'true' and j ->> 'lock_writes' = 'false' and coalesce((j ->> 'jobs')::int, -1) = 0
                           and coalesce((j ->> 'done')::int, -1) = 0 and coalesce((j ->> 'failed')::int, -1) = 0) from runs)),
  (5, 'every run that read the lock''s passcode list saw the same count and ids (the lock''s codes did not change)',
      (select count(distinct (j ->> 'lock_codes') || '/' || (j ->> 'lock_codes_ids')) from runs where j ? 'lock_codes') <= 1),
  (6, 'no code went on the lock, failed on it or was changed for it since the start (no on_lock, lock_failed or changed history; nothing adopted or verified)',
      not exists (select 1 from ev where ev.kind in ('on_lock', 'lock_failed', 'changed'))
      and (select coalesce(sum(coalesce((j ->> 'adopted')::int, 0) + coalesce((j ->> 'verified')::int, 0)), 0) from runs) = 0),
  (7, 'the only door code rows made since the start are app-made Airbnb rows: pending, generated, by the pass, no TTLock id, not held, not removed',
      not exists (select 1 from fresh d join src x on x.id = d.id
                   where not (x.source = 'airbnb' and d.lock_status = 'pending' and d.kind = 'generated' and d.set_by is null and d.ttlock_pwd_id is null
                              and d.window_hand_key is null and d.removed_at is null))),
  (8, 'no door code row made before the start has pass or lock history since the start: no move, hold, missing, removal or lock change (a staff Sent or Test is not counted)',
      not exists (select 1 from ev join public.door_codes d on d.id = ev.door_code_id where d.set_at < s.since
                   and ev.kind in ('dates_moved', 'start_moved', 'removed', 'on_lock', 'lock_failed', 'changed', 'booking_missing', 'booking_back', 'window_held',
                                   'window_applied', 'checkout_held', 'moved_uid', 'late_checkout'))),
  (9, 'no door code row made before the start was removed, put on hold or marked missing since the start',
      not exists (select 1 from public.door_codes d where d.set_at < s.since and (d.removed_at >= s.since or d.co_hold_since is not null or d.hold_since >= s.since
                                                                              or d.missing_since >= s.since))),
  (10, 'no message to a guest was queued or sent since the start (outbox, message log, chat replies)',
      (select count(*) from public.automation_outbox o where o.created_at >= s.since) = 0
      and (select count(*) from public.guest_message_log g where g.created_at >= s.since) = 0
      and (select count(*) from public.guest_conversation_messages m where m.created_at >= s.since and m.direction <> 'inbound') = 0),
  (11, 'every door code push claimed since the start has a known reason (the list follows as M lines)',
      not exists (select 1 from public.staff_push_claims p where p.claimed_at >= s.since and p.key like 'door_code:%'
                   and split_part(p.key, ':', 2) not in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash', 'battery_low',
                     'lock_unreachable', 'lock_back', 'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h', 'no_code_today', 'tick_error',
                     'checkout_recent_use', 'checkout_tight'))),
  (12, 'the job heartbeat is fresh (last ok within 10 minutes) and not an OPS risk (lock_writes off)',
      exists (select 1 from public.job_heartbeats h where h.job_name = 'door-codes-5m' and h.last_succeeded_at > now() - interval '10 minutes' and not h.ops_risk)),
  (13, 'no pass skipped a code for an error since the migration (no tick_error alert)',
      not exists (select 1 from public.door_code_nudges n where n.reason = 'tick_error' and n.claimed_at >= s.applied))
) as t(n, what, ok) order by n;
-- for the report: counts, reasons and stay dates only
select regexp_replace(l, '[0-9]{4,}', '####', 'g') from (
  select 1 o, 'M runs since start ' || count(*) || ' (after the migration ' || count(*) filter (where r.created >= timestamptz '__APPLIED__') || '), alerts sent '
         || coalesce(sum((r.content::jsonb ->> 'alerts_sent')::int), 0) || ', uses found ' || coalesce(sum((r.content::jsonb ->> 'entries')::int), 0) l
    from net._http_response r where r.created >= timestamptz '__SINCE__' and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'
  union all
  select 2, 'P airbnb pending ' || count(*) from public.door_codes d where d.set_at >= timestamptz '__SINCE__' and d.removed_at is null and d.lock_status = 'pending' and d.set_by is null
     and exists (select 1 from public.calendar_events c where c.property_id = d.property_id and c.uid = d.stay_uid and c.source = 'airbnb') and d.ttlock_pwd_id is null
  union all
  select 3, 'P airbnb pending stay ' || to_char(e.checkin_date, 'FMDD Mon') || ' to ' || to_char(e.checkout_date, 'FMDD Mon')
    from public.door_codes d join lateral (select c.checkin_date, c.checkout_date from public.calendar_events c where c.property_id = d.property_id and c.uid = d.stay_uid
                                              order by c.checkin_date desc, c.id limit 1) e on true
   where d.set_at >= timestamptz '__SINCE__' and d.removed_at is null and d.lock_status = 'pending' and d.set_by is null
     and exists (select 1 from public.calendar_events c where c.property_id = d.property_id and c.uid = d.stay_uid and c.source = 'airbnb') and d.ttlock_pwd_id is null
  union all
  select 4, 'M codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock')
         || ', held by hand ' || count(*) filter (where window_hand_key is not null) || ')' from public.door_codes where removed_at is null
  union all
  select 5, 'M safeguard states: missing ' || count(*) filter (where missing_since is not null) || ', held change ' || count(*) filter (where hold_since is not null)
         || ', held check-out ' || count(*) filter (where co_hold_since is not null) || ', a use seen ' || count(*) filter (where last_used_at is not null)
    from public.door_codes where removed_at is null
  union all
  select 6, 'M door code alert claimed since start ' || reason || ' ' || count(*) || ' sent ' || count(sent_at) from public.door_code_nudges
   where claimed_at >= timestamptz '__SINCE__' group by reason
  union all
  select 7, 'M push claimed since start ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
    from public.staff_push_claims where claimed_at >= timestamptz '__SINCE__') q group by k
  union all
  select 8, 'M queued since start ' || event_type || ' ' || count(*) from public.automation_outbox where created_at >= timestamptz '__SINCE__' group by event_type
  union all
  select 9, 'M guest message since start ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log
   where created_at >= timestamptz '__SINCE__' group by message_key, channel, status
  union all
  select 10, 'M lock battery ' || coalesce(battery::text, '-') || '% gateway online ' || coalesce(gateway_online::text, '-') || ' entry read ' || coalesce(to_char(entry_read_at, 'DD Mon HH24:MI'), '-')
    from public.door_lock_status
) q order by o, l;
rollback;
