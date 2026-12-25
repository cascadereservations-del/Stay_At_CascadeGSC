-- ds-after.sql: read-only, after the release (step 7.2). Every numbered line must read ok. Before running it, put the W value of state-before.txt in place
-- of __SINCE__ and the W value of state-applied.txt (step 5.2, right after the migration) in place of __APPLIED__ (a copy on the laptop, never committed).
-- No digits of a code, no TTLock id, no name: counts, reasons and stay dates only; any run of 4 or more digits in a printed line is masked (####).
-- 1-16 cover the whole release window, from the start of step 2 (before any deploy) to now. The A, M and P lines are for the report.
-- "A code of before" = a door_codes row set before the start (set_at < __SINCE__). The lock read may, with lock_writes off: link it to its lock entry by
-- digits (TTLock id, on the lock, linked_how, lock_check), fill its state from the lock (pending -> on the lock when the lock has the app's window or no end
-- date), fill lock_from / lock_to / lock_checked_at, read its use history once (uses_read_at, first_used_at, last_used_at, 'entry' rows), clear the TTLock id
-- of an entry the lock no longer lists (lock_gone), give a code NOT sent yet the lock's digits (old row closed 'changed', new row linked_how 'lock',
-- taken_from_lock) and wipe the digits of a row already removed whose entry is off the lock. Nothing else.
begin transaction read only;
set local timezone to 'Asia/Manila';
\pset format unaligned
\pset tuples_only on
\pset pager off
with s as (select timestamptz '__SINCE__' since, timestamptz '__APPLIED__' applied),
     runs as (select r.created, r.status_code, r.content::jsonb j from net._http_response r, s
               where r.created >= s.since and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'),
     ev as (select e.* from public.door_code_events e, s where e.at >= s.since),
     old as (select d.* from public.door_codes d, s where d.set_at < s.since),
     fresh as (select d.* from public.door_codes d, s where d.set_at >= s.since),
     src as (select d.id, coalesce((select case when e.source = 'direct' or d.stay_uid ~* '^(direct:|cascade-direct-)' then 'direct' else e.source end
                                      from public.calendar_events e where e.property_id = d.property_id and e.uid = d.stay_uid order by e.checkin_date desc, e.id limit 1), 'none') source
               from fresh d),
     st as (select * from public.door_lock_status limit 1),
     lst as (select j from runs, s where runs.created >= s.applied and j ->> 'list_read' = 'true')
select regexp_replace(case when ok then 'ok      ' else 'NOT OK  ' end || n || '. ' || what, '[0-9]{4,}', '####', 'g') from s, lateral (values
  (1, 'the switches are exactly as before: on, lock_writes false (nothing written to the lock), auto_send_direct false (no message sent by itself)',
      (select value from public.app_settings where key = 'door_codes') = '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb),
  (2, 'the ledger holds door_lock_codes (20270206000500) after the four door code rows, and no notices draft row (300)',
      (select count(*) from supabase_migrations.schema_migrations where version in ('20270206000000', '20270206000100', '20270206000200', '20270206000400')) = 4
      and exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000500' and name = 'door_lock_codes')
      and not exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000300')),
  (3, 'the lock codes parts are in place: 3 tables, 9 door_codes columns, 10 lock status columns, report v4, the new pass (the clock never ends an entry that still opens)',
      (select count(*) from pg_class where relnamespace = 'public'::regnamespace and relname in ('door_lock_codes', 'door_code_typed', 'door_lock_token')) = 3
      and (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'door_codes'
             and column_name in ('lock_check', 'lock_checked_at', 'lock_from', 'lock_to', 'first_used_at', 'linked_how', 'linked_at', 'uses_read_at', 'lock_ask_pwd')) = 9
      and (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'door_lock_status'
             and column_name in ('list_read_at', 'list_tried_at', 'list_n', 'check_requested_at', 'wake_at', 'wake_day', 'wake_n', 'house_confirmed_at', 'house_confirmed_by', 'list_empty_at')) = 10
      and to_regprocedure('public.door_codes_report_v4(jsonb)') is not null
      and pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%door_lock_opens_v1%'),
  (4, 'every job run since the start answered 200 with lock_writes false and no TTLock add, change or delete (jobs, done, failed 0; none held by the guard); runs both before and after the migration',
      (select count(*) from runs where created < s.applied) >= 1 and (select count(*) from runs where created >= s.applied) >= 1
      and (select bool_and(status_code = 200 and j ->> 'ok' = 'true' and j ->> 'lock_writes' = 'false' and coalesce((j ->> 'jobs')::int, -1) = 0
                           and coalesce((j ->> 'done')::int, -1) = 0 and coalesce((j ->> 'failed')::int, -1) = 0 and coalesce((j ->> 'protected_skipped')::int, 0) = 0) from runs)),
  (5, 'every run that read the lock''s passcode list saw the same count and ids (before and after the migration), and at least one run after the migration read it whole',
      (select count(distinct (j ->> 'lock_codes') || '/' || (j ->> 'lock_codes_ids')) from runs where j ? 'lock_codes') <= 1
      and (select count(*) from lst) >= 1),
  (6, 'nothing was written to the lock since the start: no on_lock or lock_failed history, nothing adopted or verified',
      not exists (select 1 from ev where ev.kind in ('on_lock', 'lock_failed'))
      and (select coalesce(sum(coalesce((j ->> 'adopted')::int, 0) + coalesce((j ->> 'verified')::int, 0)), 0) from runs) = 0),
  (7, 'the app''s copy of the lock list comes from a full read after the migration: its count is the runs'' lock_codes and list_n, none gone yet, digits kept only for entries tied to a stay (as many as the codes tied to an entry)',
      (select st.list_read_at >= s.applied from st)
      and (select count(*) from public.door_lock_codes c where c.gone_at is null) = (select st.list_n from st)
      and (select count(*) from public.door_lock_codes c where c.gone_at is null) = all (select (j ->> 'lock_codes')::int from lst)
      and not exists (select 1 from public.door_lock_codes c where c.gone_at is not null)
      and not exists (select 1 from public.door_lock_codes c where c.digits is not null and c.kind <> 'guest')
      and (select count(*) from public.door_lock_codes c where c.kind = 'guest' and c.gone_at is null)
          = (select count(*) from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null)),
  (8, 'no code of before was removed since the start, except a code NOT sent to its guest that took the lock''s digits (closed ''changed'', its new row linked from the lock)',
      not exists (select 1 from old d where d.removed_at >= s.since
                   and not (d.removed_reason = 'changed' and d.sent_at is null
                            and exists (select 1 from public.door_codes n join ev on ev.door_code_id = n.id and ev.kind = 'taken_from_lock'
                                         where n.property_id = d.property_id and n.stay_uid = d.stay_uid and n.set_at >= s.since and n.linked_how = 'lock')))),
  (9, 'no code already sent to its guest was swapped, closed or given other digits by the app since the start (a lock entry with other digits reads differs_sent: see the M lines)',
      not exists (select 1 from old d where d.sent_at is not null and d.sent_at < s.since
                   and (d.removed_at >= s.since or exists (select 1 from ev where ev.door_code_id = d.id and ev.kind in ('changed', 'taken_from_lock', 'removed'))))),
  (10, 'no code of before has pass history since the start other than the lock read''s own (linked, lock_gone, taken_from_lock, entry): no move, hold, missing or late check-out',
      not exists (select 1 from ev join old d on d.id = ev.door_code_id
                   where ev.kind in ('dates_moved', 'start_moved', 'on_lock', 'lock_failed', 'booking_missing', 'booking_back', 'window_held', 'window_applied',
                                     'checkout_held', 'moved_uid', 'late_checkout', 'allowed_early'))),
  (11, 'no code of before was put on hold, held at check-out or marked missing since the start; none moved its window',
      not exists (select 1 from old d where d.co_hold_since is not null or d.hold_since >= s.since or d.missing_since >= s.since)
      and not exists (select 1 from ev join old d on d.id = ev.door_code_id where ev.kind in ('dates_moved', 'start_moved'))),
  (12, 'the only door code rows made since the start are app-made Airbnb rows (pending, no TTLock id) or the lock''s digits for a code not sent (linked from the lock, not sent)',
      not exists (select 1 from fresh d join src x on x.id = d.id
                   where not ((x.source = 'airbnb' and d.lock_status = 'pending' and d.kind = 'generated' and d.set_by is null and d.ttlock_pwd_id is null
                               and d.window_hand_key is null and d.removed_at is null)
                              or (d.linked_how = 'lock' and d.set_by is null and d.lock_status = 'on_lock' and d.ttlock_pwd_id is not null and d.sent_at is null
                                  and d.removed_at is null)))),
  (13, 'no message to a guest was queued or sent since the start (outbox, message log, chat replies)',
      (select count(*) from public.automation_outbox o where o.created_at >= s.since) = 0
      and (select count(*) from public.guest_message_log g where g.created_at >= s.since) = 0
      and (select count(*) from public.guest_conversation_messages m where m.created_at >= s.since and m.direction <> 'inbound') = 0),
  (14, 'every door code push claimed since the start has a known reason (staff pushes by reason only; the list follows as M lines)',
      not exists (select 1 from public.staff_push_claims p where p.claimed_at >= s.since and p.key like 'door_code:%'
                   and split_part(p.key, ':', 2) not in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed', 'test_failed', 'code_clash', 'battery_low',
                     'lock_unreachable', 'lock_back', 'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h', 'no_code_today', 'tick_error',
                     'checkout_recent_use', 'checkout_tight', 'lock_code_no_end', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_leftover',
                     'lock_code_missing', 'lock_code_ends_early'))),
  (15, 'the job heartbeat is fresh (last ok within 10 minutes) and not an OPS risk (lock_writes off)',
      exists (select 1 from public.job_heartbeats h where h.job_name = 'door-codes-5m' and h.last_succeeded_at > now() - interval '10 minutes' and not h.ops_risk)),
  (16, 'no pass skipped a code for an error since the migration (no tick_error alert)',
      not exists (select 1 from public.door_code_nudges n where n.reason = 'tick_error' and n.claimed_at >= s.applied))
) as t(n, what, ok) order by n;
-- for the report: counts, reasons and stay dates only
select regexp_replace(l, '[0-9]{4,}', '####', 'g') from (
  select 1 o, 'M runs since start ' || count(*) || ' (after the migration ' || count(*) filter (where r.created >= timestamptz '__APPLIED__')
         || ', list read whole ' || count(*) filter (where r.content::jsonb ->> 'list_read' = 'true') || ', not whole ' || count(*) filter (where r.content::jsonb ->> 'list_read' = 'false')
         || '), alerts sent ' || coalesce(sum((r.content::jsonb ->> 'alerts_sent')::int), 0) || ', uses found ' || coalesce(sum((r.content::jsonb ->> 'entries')::int), 0)
         || ', histories read ' || coalesce(sum((r.content::jsonb ->> 'backfilled')::int), 0) l
    from net._http_response r where r.created >= timestamptz '__SINCE__' and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'
  union all
  select 2, 'M lock passcodes ' || coalesce(max(r.content::jsonb ->> 'lock_codes'), '-') || ' (the count from the runs; the expected one is in RUN.md)'
    from net._http_response r where r.created >= timestamptz '__SINCE__' and r.content like '%"lock_codes"%'
  union all
  select 3, 'M lock copy on the lock ' || count(*) filter (where gone_at is null) || ': house ' || count(*) filter (where gone_at is null and kind = 'house')
         || ', guest ' || count(*) filter (where gone_at is null and kind = 'guest') || ', unsorted ' || count(*) filter (where gone_at is null and kind = 'unsorted')
         || ' (no end date ' || count(*) filter (where gone_at is null and end_at is null) || ')' from public.door_lock_codes
  union all
  select 4, 'A codes of before: linked ' || count(*) filter (where d.linked_at >= timestamptz '__SINCE__' and d.linked_how is distinct from 'lock')
         || ', lock_check ' || coalesce((select string_agg(k || ' ' || n, ', ' order by k) from (select coalesce(x.lock_check, 'not read') k, count(*) n from public.door_codes x
                                       where x.set_at < timestamptz '__SINCE__' and x.removed_at is null group by 1) q), 'none')
         || ', history read ' || count(*) filter (where d.uses_read_at is not null) || ', a use seen ' || count(*) filter (where d.first_used_at is not null or d.last_used_at is not null)
    from public.door_codes d where d.set_at < timestamptz '__SINCE__' and d.removed_at is null
  union all
  select 5, 'A codes of before not in the lock''s list any more (lock_gone): ' || count(distinct e.door_code_id) || ' (of them sent to the guest: '
         || count(distinct e.door_code_id) filter (where d.sent_at is not null) || ')'
    from public.door_code_events e join public.door_codes d on d.id = e.door_code_id where e.kind = 'lock_gone' and e.at >= timestamptz '__SINCE__' and d.set_at < timestamptz '__SINCE__'
  union all
  select 6, 'A codes not sent that took the lock''s digits (taken_from_lock): ' || count(*) from public.door_code_events e where e.kind = 'taken_from_lock' and e.at >= timestamptz '__SINCE__'
  union all
  select 7, 'A removed rows whose digits were wiped (entry off the lock): ' || count(*) from public.door_codes d
   where d.removed_at < timestamptz '__SINCE__' and d.code is null and d.lock_status = 'removed' and d.ttlock_pwd_id is not null
  union all
  select 8, 'P airbnb pending ' || count(*) from public.door_codes d where d.set_at >= timestamptz '__SINCE__' and d.removed_at is null and d.lock_status = 'pending' and d.set_by is null
     and exists (select 1 from public.calendar_events c where c.property_id = d.property_id and c.uid = d.stay_uid and c.source = 'airbnb') and d.ttlock_pwd_id is null
  union all
  select 9, 'P airbnb pending stay ' || to_char(e.checkin_date, 'FMDD Mon') || ' to ' || to_char(e.checkout_date, 'FMDD Mon')
    from public.door_codes d join lateral (select c.checkin_date, c.checkout_date from public.calendar_events c where c.property_id = d.property_id and c.uid = d.stay_uid
                                              order by c.checkin_date desc, c.id limit 1) e on true
   where d.set_at >= timestamptz '__SINCE__' and d.removed_at is null and d.lock_status = 'pending' and d.set_by is null
     and exists (select 1 from public.calendar_events c where c.property_id = d.property_id and c.uid = d.stay_uid and c.source = 'airbnb') and d.ttlock_pwd_id is null
  union all
  select 10, 'M codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock')
         || ', sent ' || count(*) filter (where sent_at is not null) || ', held by hand ' || count(*) filter (where window_hand_key is not null) || ')' from public.door_codes where removed_at is null
  union all
  select 11, 'M door code alert claimed since start ' || reason || ' ' || count(*) || ' sent ' || count(sent_at) from public.door_code_nudges
   where claimed_at >= timestamptz '__SINCE__' group by reason
  union all
  select 12, 'M push claimed since start ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
    from public.staff_push_claims where claimed_at >= timestamptz '__SINCE__') q group by k
  union all
  select 13, 'M queued since start ' || event_type || ' ' || count(*) from public.automation_outbox where created_at >= timestamptz '__SINCE__' group by event_type
  union all
  select 14, 'M guest message since start ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log
   where created_at >= timestamptz '__SINCE__' group by message_key, channel, status
  union all
  select 15, 'M lock battery ' || coalesce(battery::text, '-') || '% gateway online ' || coalesce(gateway_online::text, '-') || ' list read ' || coalesce(to_char(list_read_at, 'DD Mon HH24:MI'), '-')
         || ' token cache ' || (select count(*) from public.door_lock_token) || ' row(s)'
    from public.door_lock_status
) q order by o, l;
rollback;
