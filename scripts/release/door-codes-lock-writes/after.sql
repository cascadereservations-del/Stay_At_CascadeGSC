-- after.sql: read-only. After switch.sql and one run (kick.sql, then 30 seconds). It finds the switch time by itself (app_settings door_codes updated_at,
-- set by switch.sql) and reads the job's own answers (net._http_response) and the door code records since then. Every numbered line must read ok.
-- Counts, stay hashes and Manila times only: no digits, no names, no secrets.
-- R lines: each run since the switch (as gc-runs.sql). P line: the job's last read of the lock's passcode list BEFORE the switch.
-- C lines: every lock change since the switch (stay hash, what, source, window). M lines: counts for the report.
begin transaction read only;
set local timezone to 'Asia/Manila';
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'W since ' || to_char(since at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') from (select updated_at since from public.app_settings where key = 'door_codes') s;
select 'R ' || to_char(r.created, 'YYYY-MM-DD HH24:MI:SS') || ' http ' || r.status_code
    || ' ok ' || coalesce(j ->> 'ok', '-') || ' lock_writes ' || coalesce(j ->> 'lock_writes', '-')
    || ' jobs ' || coalesce(j ->> 'jobs', '-') || ' done ' || coalesce(j ->> 'done', '-') || ' failed ' || coalesce(j ->> 'failed', '-')
    || ' tests ' || coalesce(j ->> 'tests', '-') || ' tested ' || coalesce(j ->> 'tested', '-')
    || ' lock_codes ' || coalesce(j ->> 'lock_codes', '-') || ' ids ' || coalesce(j ->> 'lock_codes_ids', '-')
    || ' alerts ' || coalesce(j ->> 'alerts', '-') || ' sent ' || coalesce(j ->> 'alerts_sent', '-') || ' connected ' || coalesce(j ->> 'connected', '-')
  from net._http_response r, (select updated_at since from public.app_settings where key = 'door_codes') s, lateral (select r.content::jsonb j) x
 where r.created >= s.since and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'
 order by r.created;
select 'P before the switch ' || coalesce((select to_char(r.created, 'DD Mon HH24:MI') || ' lock_codes ' || (r.content::jsonb ->> 'lock_codes') || ' ids ' || (r.content::jsonb ->> 'lock_codes_ids')
          from net._http_response r, (select updated_at since from public.app_settings where key = 'door_codes') s where r.created < s.since and r.content like '{%' and r.content like '%"lock_codes"%' and r.content like '%"jobs"%'
         order by r.created desc limit 1), 'none kept (pg_net keeps answers about 6 hours)');

with s as (select updated_at since from public.app_settings where key = 'door_codes'),
     runs as (select r.created, r.status_code, r.content::jsonb j from net._http_response r, s
               where r.created >= s.since and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'),
     pre as (select (r.content::jsonb ->> 'lock_codes') || '/' || (r.content::jsonb ->> 'lock_codes_ids') k from net._http_response r, s
              where r.created < s.since and r.content like '{%' and r.content like '%"lock_codes"%' and r.content like '%"jobs"%' order by r.created desc limit 1),
     post as (select (j ->> 'lock_codes') || '/' || (j ->> 'lock_codes_ids') k from runs where j ? 'lock_codes' order by created limit 1),
     ev as (select e.*, d.stay_uid, d.window_hand_key, (select st.source from public.door_code_stay_v1(d.property_id, d.stay_uid) st) source
              from public.door_code_events e join public.door_codes d on d.id = e.door_code_id, s where e.at >= s.since),
     held as (select d.* from public.door_codes d where d.window_hand_key is not null and d.removed_at is null)
select case when ok then 'ok    ' else 'FAIL  ' end || n || '. ' || what from s, lateral (values
  (1, 'the switches: on, lock writes on, no message sent by itself (auto_send_direct false)',
      (select value from public.app_settings where key = 'door_codes') = '{"enabled": true, "lock_writes": true, "auto_send_direct": false}'::jsonb),
  (2, 'at least one run since the switch; every run answered 200, ok, lock_writes true, failed 0',
      (select count(*) from runs) >= 1
      and (select bool_and(status_code = 200 and j ->> 'ok' = 'true' and j ->> 'lock_writes' = 'true' and (j ->> 'failed')::int = 0) from runs)),
  (3, 'every code that went on the lock since the switch is a direct or Airbnb stay''s code (an add), none held by hand',
      not exists (select 1 from ev where ev.kind = 'on_lock' and (ev.detail ->> 'op' not in ('add', 'adopt') or ev.source not in ('direct', 'airbnb') or ev.source is null
                                                                  or ev.window_hand_key is not null))),
  (4, 'nothing was deleted or changed on the lock since the switch (no delete answered, no change, no window moved)',
      not exists (select 1 from public.door_codes d where d.lock_status = 'removed' and d.lock_tried_at >= s.since)
      and not exists (select 1 from ev where ev.kind = 'on_lock' and ev.detail ->> 'op' = 'change')
      and not exists (select 1 from ev where ev.kind in ('dates_moved', 'start_moved') and ev.door_code_id in (select id from held))),
  (5, 'the codes held by hand are as they were: on the lock, TTLock id kept, window held, not touched by the job since the switch',
      not exists (select 1 from held h where not (h.lock_status = 'on_lock' and h.ttlock_pwd_id is not null) or h.lock_tried_at >= s.since)),
  (6, 'no lock failure and no clash since the switch',
      not exists (select 1 from ev where ev.kind = 'lock_failed')
      and not exists (select 1 from public.door_code_nudges n where n.claimed_at >= s.since and n.reason in ('lock_failed', 'code_clash'))),
  (7, 'the lock''s passcode list: the first read after the switch has the same count and ids as the last read before it (n/a when either was not read)',
      (select k from post) is null or (select k from pre) is null or (select k from post) = (select k from pre))
) as t(n, what, ok) order by n;

select 'C ' || to_char(e.at, 'DD Mon HH24:MI') || ' stay ' || left(md5(d.stay_uid), 10) || ' ' || e.kind || coalesce(' ' || (e.detail ->> 'op'), '')
       || ' ' || coalesce((select st.source from public.door_code_stay_v1(d.property_id, d.stay_uid) st), '-') || ' held ' || (d.window_hand_key is not null)::text
       || ' ' || to_char(d.valid_from, 'DD Mon HH24:MI') || ' to ' || to_char(d.valid_to, 'DD Mon HH24:MI') || ' now ' || d.lock_status
  from public.door_code_events e join public.door_codes d on d.id = e.door_code_id, (select updated_at since from public.app_settings where key = 'door_codes') s
 where e.at >= s.since and e.kind in ('on_lock', 'lock_failed', 'removed', 'dates_moved', 'start_moved') order by e.at;
select 'C deleted on the lock ' || count(*) from public.door_codes d, (select updated_at since from public.app_settings where key = 'door_codes') s where d.lock_status = 'removed' and d.lock_tried_at >= s.since;
select 'M held by hand ' || left(md5(d.stay_uid), 10) || ' ' || d.lock_status || ' ' || to_char(d.valid_from, 'DD Mon HH24:MI') || ' to ' || to_char(d.valid_to, 'DD Mon HH24:MI')
  from public.door_codes d where d.window_hand_key is not null and d.removed_at is null order by d.valid_from;
select 'M codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock')
       || ', failed ' || count(*) filter (where lock_status = 'failed') || ')' from public.door_codes where removed_at is null;
select 'M door code alert claimed since the switch ' || n.reason || ' ' || count(*) || ' sent ' || count(n.sent_at)
  from public.door_code_nudges n, (select updated_at since from public.app_settings where key = 'door_codes') s where n.claimed_at >= s.since group by n.reason order by 1;
rollback;
