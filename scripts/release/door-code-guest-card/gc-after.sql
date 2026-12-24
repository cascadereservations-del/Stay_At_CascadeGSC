-- gc-after.sql: read-only, after the release (step 7.2). Every numbered line must read ok. Before running it, put the W value of state-before.txt in
-- place of __SINCE__ (a copy on the laptop, never committed). The M lines are counts for the report: no text, no names, no codes.
-- The three windows below are the ones set by hand on the lock on 24 Dec (Manila): 26 Dec 12:00 to 27 Dec 12:00, 27 Dec 12:00 to 28 Dec 12:00,
-- 29 Dec 00:00 to 8 Jan 12:00. 9, 10 and 11 cover the whole release window, from the start of step 2 (before any deploy) to now.
begin transaction read only;
set local timezone to 'Asia/Manila';
\pset format unaligned
\pset tuples_only on
\pset pager off
with s as (select timestamptz '__SINCE__' since,
                  (select p.user_id from public.staff_access_profiles p where p.role = 'owner' and p.disabled_at is null) owner),
     runs as (select r.status_code, r.content::jsonb j from net._http_response r, s
               where r.created >= s.since and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'),
     held as (select d.* from public.door_codes d where d.window_hand_key is not null),
     ev as (select e.* from public.door_code_events e, s where e.at >= s.since)
select case when ok then 'ok    ' else 'FAIL  ' end || n || '. ' || what from s, lateral (values
  (1, 'the switches are exactly as before: on, nothing written to the lock, no message sent by itself',
      (select value from public.app_settings where key = 'door_codes') = '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb),
  (2, 'the ledger holds 20270206000000, 20270206000100 and 20270206000200',
      (select count(*) from supabase_migrations.schema_migrations where version in ('20270206000000', '20270206000100', '20270206000200')) = 3),
  (3, 'every job run since the start answered 200 with lock_writes false and no add, change or delete (jobs, done, failed 0)',
      (select count(*) from runs) >= 3
      and (select bool_and(status_code = 200 and j ->> 'ok' = 'true' and j ->> 'lock_writes' = 'false' and (j ->> 'jobs')::int = 0
                           and (j ->> 'done')::int = 0 and (j ->> 'failed')::int = 0) from runs)),
  (4, 'the job adopted the three codes from the lock (adopt only; 4 only if two runs overlapped), and every run that read the lock''s passcodes saw the same count and ids',
      (select coalesce(sum((j ->> 'adopted')::int), 0) from runs where j ? 'adopted') >= 3
      and (select count(*) from runs where j ? 'lock_codes') >= 2
      and (select count(distinct (j ->> 'lock_codes') || '/' || (j ->> 'lock_codes_ids')) from runs where j ? 'lock_codes') = 1),
  (5, 'exactly three codes held by hand: on the lock, a TTLock id each (all different), recorded by the owner account since the start',
      (select count(*) from held) = 3
      and (select bool_and(h.lock_status = 'on_lock' and h.removed_at is null and h.ttlock_pwd_id is not null and h.set_by = s.owner and h.set_at >= s.since and h.kind = 'custom') from held h)
      and (select count(distinct ttlock_pwd_id) from held) = 3),
  (6, 'their windows are the lock''s own, as set by hand (26-27 Dec 12:00, 27-28 Dec 12:00, 29 Dec 00:00 to 8 Jan 12:00)',
      (select array_agg(to_char(valid_from, 'YYYY-MM-DD HH24:MI') || ' ' || to_char(valid_to, 'YYYY-MM-DD HH24:MI') order by valid_from) from held)
      = array['2026-12-26 12:00 2026-12-27 12:00', '2026-12-27 12:00 2026-12-28 12:00', '2026-12-29 00:00 2027-01-08 12:00']),
  (7, 'each went on the lock once, by adopt only (event on_lock adopt, hand window); no other code went on the lock, failed or clashed',
      (select count(*) from ev where ev.kind = 'on_lock' and ev.detail = '{"op": "adopt", "hand_window": true}'::jsonb and ev.door_code_id in (select id from held)) = 3
      and not exists (select 1 from ev where ev.kind in ('on_lock', 'lock_failed') and ev.door_code_id not in (select id from held))
      and not exists (select 1 from ev where ev.kind = 'lock_failed')
      and not exists (select 1 from public.door_codes d where (d.lock_status = 'on_lock' or d.ttlock_pwd_id is not null) and d.window_hand_key is null)),
  (8, 'the three stays have one active code each; no stay has two',
      (select bool_and(n = 1) from (select count(*) n from public.door_codes d where d.removed_at is null and d.stay_uid in (select stay_uid from held) group by d.stay_uid) q)
      and not exists (select 1 from public.door_codes d where d.removed_at is null group by d.property_id, d.stay_uid having count(*) > 1)),
  (9, 'no message to a guest was queued or sent since the start (outbox, message log, chat replies)',
      (select count(*) from public.automation_outbox o where o.created_at >= s.since) = 0
      and (select count(*) from public.guest_message_log g where g.created_at >= s.since) = 0
      and (select count(*) from public.guest_conversation_messages m where m.created_at >= s.since and m.direction <> 'inbound') = 0),
  (10, 'no staff push was claimed since the start, except a door lock alert or the Sent reminder of one of the three stays (not_sent_24h, not_sent_today)',
      (select count(*) from public.staff_push_claims p where p.claimed_at >= s.since
         and p.key !~ '^door_code:(battery_low|lock_unreachable|lock_back|not_sent_24h|not_sent_today):') = 0),
  (11, 'the only door code alerts claimed since the start are lock alerts, or the Sent reminders of the three stays',
      not exists (select 1 from public.door_code_nudges n where n.claimed_at >= s.since
                   and not (n.reason in ('battery_low', 'lock_unreachable', 'lock_back')
                            or (n.reason in ('not_sent_24h', 'not_sent_today') and n.stay_uid in (select stay_uid from held)))))
) as t(n, what, ok) order by n;
-- for the report: counts only
select 'M runs since start ' || count(*) || ', adopted ' || coalesce(sum((r.content::jsonb ->> 'adopted')::int), 0) || ', alerts sent ' || coalesce(sum((r.content::jsonb ->> 'alerts_sent')::int), 0)
       || ', lock passcodes seen ' || coalesce(string_agg(distinct (r.content::jsonb ->> 'lock_codes') || '/' || (r.content::jsonb ->> 'lock_codes_ids'), ' '), '-')
  from net._http_response r where r.created >= timestamptz '__SINCE__' and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%';
select 'M held by hand ' || left(md5(d.stay_uid), 10) || ' ' || d.lock_status || ' ' || to_char(d.valid_from, 'DD Mon HH24:MI') || ' to ' || to_char(d.valid_to, 'DD Mon HH24:MI')
       || ' sent ' || (d.sent_at is not null)::text || ' tested ' || (d.tested_at is not null)::text
  from public.door_codes d where d.window_hand_key is not null order by d.valid_from;
select 'M codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock') || ')'
  from public.door_codes where removed_at is null;
select 'M door code alert claimed since start ' || reason || ' ' || count(*) || ' sent ' || count(sent_at) from public.door_code_nudges where claimed_at >= timestamptz '__SINCE__' group by reason order by 1;
select 'M lock battery ' || coalesce(battery::text, '-') || '% gateway online ' || coalesce(gateway_online::text, '-') from public.door_lock_status;
select 'M push claimed since start ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
  from public.staff_push_claims where claimed_at >= timestamptz '__SINCE__') q group by k order by 1;
select 'M queued since start ' || event_type || ' ' || count(*) from public.automation_outbox where created_at >= timestamptz '__SINCE__' group by event_type order by 1;
select 'M guest message since start ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at >= timestamptz '__SINCE__' group by message_key, channel, status order by 1;
rollback;
