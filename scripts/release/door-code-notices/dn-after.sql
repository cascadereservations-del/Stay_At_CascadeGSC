-- dn-after.sql: read-only, after the release (B.12). Every numbered line must read ok. Before running it, put the W value of state-before.txt (B.6) in place
-- of __SINCE__ and the W value of state-applied.txt (B.10, right after the migration) in place of __APPLIED__ (a copy on the laptop, never committed).
-- No digits of a code, no TTLock id, no name: counts, reasons and stay dates only; any run of 4 or more digits in a printed line is masked (####).
-- 1-16 cover the release window, from B.6 (before any deploy) to now. The M lines are for the report.
-- "A code of before" = a door_codes row set before the start (set_at < __SINCE__). This release changes no door code row: the only door code activity
-- allowed in the window is the job's ordinary read-only work with lock_writes off (the hourly lock read may link a code by digits or note an entry gone),
-- an app-made Airbnb row, and what a person does in the app in these minutes (say it). T0 = when the migration marked the day's code changes as already
-- told (the claim time of its code_update rows; APPLIED if it marked none).
begin transaction read only;
set local timezone to 'Asia/Manila';
\pset format unaligned
\pset tuples_only on
\pset pager off
with s as (select timestamptz '__SINCE__' since, timestamptz '__APPLIED__' applied),
     cu as (select n.*, nullif(split_part(n.ref, ':', 3), '')::bigint ev from public.door_code_nudges n, s where n.reason = 'code_update' and n.ref ~ '^cu:[0-9a-f]{12}:[0-9]{1,18}$'),
     told as (select cu.* from cu, s where cu.sent_at = cu.claimed_at and cu.claimed_at >= s.since and cu.claimed_at <= s.applied),
     t0 as (select coalesce((select min(claimed_at) from told), (select applied from s)) t),
     later as (select cu.* from cu, t0 where cu.claimed_at > t0.t or (cu.claimed_at = '-infinity' and cu.ev > coalesce((select max(ev) from told), 0))),
     runs as (select r.created, r.status_code, r.content::jsonb j from net._http_response r, s
               where r.created >= s.since and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'),
     ev as (select e.* from public.door_code_events e, s where e.at >= s.since),
     old as (select d.* from public.door_codes d, s where d.set_at < s.since),
     fresh as (select d.* from public.door_codes d, s where d.set_at >= s.since),
     src as (select d.id, coalesce((select case when e.source = 'direct' or d.stay_uid ~* '^(direct:|cascade-direct-)' then 'direct' else e.source end
                                      from public.calendar_events e where e.property_id = d.property_id and e.uid = d.stay_uid order by e.checkin_date desc, e.id limit 1), 'none') source
               from fresh d)
select regexp_replace(case when ok then 'ok      ' else 'NOT OK  ' end || n || '. ' || what, '[0-9]{4,}', '####', 'g') from s, lateral (values
  (1, 'the switches are exactly as before: on, lock_writes false (nothing written to the lock), auto_send_direct false (no message sent by itself)',
      (select value from public.app_settings where key = 'door_codes') = '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb),
  (2, 'the ledger holds door_code_notices (20270206000600) after the five door code rows, and no old notices draft row (300)',
      (select count(*) from supabase_migrations.schema_migrations where version in ('20270206000000', '20270206000100', '20270206000200', '20270206000400', '20270206000500')) = 5
      and exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000600' and name = 'door_code_notices')
      and not exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000300')),
  (3, 'the notices parts are in place: code_update allowed, the three helpers with no client grant, the pass carries them; the lock codes parts unchanged (report v4, the clock never ends an entry that opens)',
      (select pg_get_constraintdef(c.oid) like '%''code_update''%' and pg_get_constraintdef(c.oid) like '%lock_code_ends_early%' from pg_constraint c
        where c.conname = 'door_code_nudges_reason_check' and c.conrelid = 'public.door_code_nudges'::regclass)
      and (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('door_code_update_counts_v1', 'door_code_updates_due_v1', 'door_code_update_out_v1')
             and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
             and not has_function_privilege('service_role', p.oid, 'execute')) = 3
      and pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%door_code_updates_due_v1%'
      and pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%door_lock_opens_v1%'
      and to_regprocedure('public.door_codes_report_v4(jsonb)') is not null),
  (4, 'every job run since the start answered 200 with lock_writes false and no TTLock add, change or delete (jobs, done, failed 0; none held by the guard); runs both before and after the migration',
      (select count(*) from runs where created < s.applied) >= 1 and (select count(*) from runs where created >= s.applied) >= 1
      and (select bool_and(status_code = 200 and j ->> 'ok' = 'true' and j ->> 'lock_writes' = 'false' and coalesce((j ->> 'jobs')::int, -1) = 0
                           and coalesce((j ->> 'done')::int, -1) = 0 and coalesce((j ->> 'failed')::int, -1) = 0 and coalesce((j ->> 'protected_skipped')::int, 0) = 0) from runs)),
  (5, 'every run that read the lock''s passcode list saw the same count and ids, before and after the migration (the release did not touch the lock)',
      (select count(distinct (j ->> 'lock_codes') || '/' || (j ->> 'lock_codes_ids')) from runs where j ? 'lock_codes') <= 1),
  (6, 'nothing was written to the lock since the start: no on_lock or lock_failed history, nothing adopted or verified',
      not exists (select 1 from ev where ev.kind in ('on_lock', 'lock_failed'))
      and (select coalesce(sum(coalesce((j ->> 'adopted')::int, 0) + coalesce((j ->> 'verified')::int, 0)), 0) from runs) = 0),
  (7, 'no code of before was removed since the start, and no code already sent to its guest was swapped, closed or given other digits',
      not exists (select 1 from old d where d.removed_at >= s.since and not (d.removed_reason = 'changed' and d.sent_at is null))
      and not exists (select 1 from old d where d.sent_at is not null and d.sent_at < s.since
                       and (d.removed_at >= s.since or exists (select 1 from ev where ev.door_code_id = d.id and ev.kind in ('changed', 'taken_from_lock', 'removed'))))),
  (8, 'no code of before has pass history since the start other than the hourly lock read''s own (linked, lock_gone, taken_from_lock, entry): no move, hold, missing or late check-out; none held, held at check-out or marked missing',
      not exists (select 1 from ev join old d on d.id = ev.door_code_id
                   where ev.kind in ('dates_moved', 'start_moved', 'on_lock', 'lock_failed', 'booking_missing', 'booking_back', 'window_held', 'window_applied',
                                     'checkout_held', 'moved_uid', 'late_checkout', 'allowed_early'))
      and not exists (select 1 from old d where d.co_hold_since is not null or d.hold_since >= s.since or d.missing_since >= s.since)),
  (9, 'the only door code rows made since the start are app-made Airbnb rows (pending, no TTLock id) or the lock''s digits for a code not sent',
      not exists (select 1 from fresh d join src x on x.id = d.id
                   where not ((x.source = 'airbnb' and d.lock_status = 'pending' and d.kind = 'generated' and d.set_by is null and d.ttlock_pwd_id is null
                               and d.window_hand_key is null and d.removed_at is null)
                              or (d.linked_how = 'lock' and d.set_by is null and d.lock_status = 'on_lock' and d.ttlock_pwd_id is not null and d.sent_at is null
                                  and d.removed_at is null)))),
  (10, 'no message to a guest was queued or sent since the start (outbox, message log, chat replies)',
      (select count(*) from public.automation_outbox o where o.created_at >= s.since) = 0
      and (select count(*) from public.guest_message_log g where g.created_at >= s.since) = 0
      and (select count(*) from public.guest_conversation_messages m where m.created_at >= s.since and m.direction <> 'inbound') = 0),
  (11, 'the code changes of the day before the apply were marked as already told by the migration (claimed and sent at the same moment, one per stay, each for a counting event of that day), and right after it nothing was due',
      not exists (select 1 from told t where not exists (select 1 from public.door_code_events e join public.door_codes d on d.id = e.door_code_id
                                                          where e.id = t.ev and d.property_id = t.property_id and d.stay_uid = t.stay_uid
                                                            and e.at > t.claimed_at - interval '1 day' and e.at <= t.claimed_at
                                                            and public.door_code_update_counts_v1(e.kind, e.by_user, e.detail)))
      and (select count(*) from told) = (select count(distinct (property_id, stay_uid)) from told)
      and (select count(*) from told) = (select count(distinct (d.property_id, d.stay_uid)) from public.door_code_events e join public.door_codes d on d.id = e.door_code_id, t0
                                          where e.at > t0.t - interval '1 day' and e.at <= t0.t and public.door_code_update_counts_v1(e.kind, e.by_user, e.detail))),
  (12, 'no catch-up flood: every code update claimed after the apply covers a door code change made after it, at most one per stay per 10 minutes',
      not exists (select 1 from later l join public.door_code_events e on e.id = l.ev, t0 where e.at <= t0.t)
      and not exists (select 1 from later a join later b on b.property_id = a.property_id and b.stay_uid = a.stay_uid and b.ref <> a.ref
                       and a.claimed_at > '-infinity' and b.claimed_at > '-infinity' and b.claimed_at >= a.claimed_at and b.claimed_at < a.claimed_at + interval '10 minutes')),
  (13, 'every door code push claimed since the start has a known reason (staff pushes by reason only; code_update now among them; the list follows as M lines)',
      not exists (select 1 from public.staff_push_claims p where p.claimed_at >= s.since and p.key like 'door_code:%'
                   and split_part(p.key, ':', 2) not in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash', 'battery_low',
                     'lock_unreachable', 'lock_back', 'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h', 'no_code_today', 'tick_error',
                     'checkout_recent_use', 'checkout_tight', 'lock_code_no_end', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_leftover',
                     'lock_code_missing', 'lock_code_ends_early', 'code_update'))
      and not exists (select 1 from public.staff_push_claims p where p.claimed_at < (select t from t0) and p.claimed_at >= s.since and p.key like 'door_code:code_update:%')),
  (14, 'the job heartbeat is fresh (last ok within 10 minutes) and not an OPS risk (lock_writes off)',
      exists (select 1 from public.job_heartbeats h where h.job_name = 'door-codes-5m' and h.last_succeeded_at > now() - interval '10 minutes' and not h.ops_risk)),
  (15, 'no pass skipped a code for an error since the migration (no tick_error alert)',
      not exists (select 1 from public.door_code_nudges n where n.reason = 'tick_error' and n.claimed_at >= s.applied)),
  (16, 'the app''s copy of the lock list is unchanged in kind: digits kept only for entries tied to a stay, nothing gone since the start',
      not exists (select 1 from public.door_lock_codes c where c.digits is not null and c.kind <> 'guest')
      and not exists (select 1 from public.door_lock_codes c where c.gone_at >= s.since))
) as t(n, what, ok) order by n;
-- for the report: counts, reasons and stay dates only
select regexp_replace(l, '[0-9]{4,}', '####', 'g') from (
  select 1 o, 'M runs since start ' || count(*) || ' (after the migration ' || count(*) filter (where r.created >= timestamptz '__APPLIED__')
         || ', list read whole ' || count(*) filter (where r.content::jsonb ->> 'list_read' = 'true') || ', not whole ' || count(*) filter (where r.content::jsonb ->> 'list_read' = 'false')
         || '), alerts ' || coalesce(sum((r.content::jsonb ->> 'alerts')::int), 0) || ', alerts sent ' || coalesce(sum((r.content::jsonb ->> 'alerts_sent')::int), 0) l
    from net._http_response r where r.created >= timestamptz '__SINCE__' and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'
  union all
  select 2, 'M lock passcodes ' || coalesce(max(r.content::jsonb ->> 'lock_codes'), '-') || ' (the count from the runs)'
    from net._http_response r where r.created >= timestamptz '__SINCE__' and r.content like '%"lock_codes"%'
  union all
  select 3, 'M code updates marked told at apply ' || count(*) filter (where sent_at = claimed_at and claimed_at <= timestamptz '__APPLIED__' and claimed_at >= timestamptz '__SINCE__')
         || ', claimed by the pass since ' || count(*) filter (where claimed_at > timestamptz '__APPLIED__') || ' (pushed ' || count(*) filter (where claimed_at > timestamptz '__APPLIED__' and sent_at is not null)
         || ', waiting ' || count(*) filter (where claimed_at > timestamptz '__APPLIED__' and sent_at is null) || '), dropped for a newer one ' || count(*) filter (where claimed_at = '-infinity')
    from public.door_code_nudges where reason = 'code_update'
  union all
  select 4, 'M code update stay ' || to_char(e.checkin_date, 'FMDD Mon') || ' to ' || to_char(e.checkout_date, 'FMDD Mon') || ' ' || case when n.sent_at = n.claimed_at then 'marked told at apply' when n.sent_at is not null then 'pushed' else 'waiting' end
    from public.door_code_nudges n join lateral (select c.checkin_date, c.checkout_date from public.calendar_events c where c.property_id = n.property_id and c.uid = n.stay_uid
                                                  order by c.checkin_date desc, c.id limit 1) e on true
   where n.reason = 'code_update' and n.claimed_at >= timestamptz '__SINCE__'
  union all
  select 5, 'M codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock')
         || ', sent ' || count(*) filter (where sent_at is not null) || ', held by hand ' || count(*) filter (where window_hand_key is not null) || ')' from public.door_codes where removed_at is null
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
  select 10, 'M lock battery ' || coalesce(battery::text, '-') || '% gateway online ' || coalesce(gateway_online::text, '-') || ' list read ' || coalesce(to_char(list_read_at, 'DD Mon HH24:MI'), '-')
    from public.door_lock_status
) q order by o, l;
rollback;
