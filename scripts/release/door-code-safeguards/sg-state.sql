-- sg-state.sql: read-only. Where the release stands; run in step 2.1 (before), right after the migration (step 5.2: its W value is A, the apply time) and
-- in step 7.4 (after). Not compared line by line: each line is read. W is a time stamp: copy it in place of __SINCE__ (2.1) or __APPLIED__ (5.2).
-- Counts and switches only: no names, no codes, no secrets, no TTLock ids.
-- Before (step 2.1) it must read:
--   S setting present {"enabled": true, "lock_writes": false, "auto_send_direct": false}
--   S ledger door 20270206000000,20270206000100,20270206000200     (no 20270206000300 notices draft, no 20270206000400 yet)
--   S safeguards absent (columns 0, tick no)                       S cron door-codes-5m 1 */5 * * * * active true
--   S heartbeat door-codes-5m 1 last ok <within the last 10 minutes>   S vault cascade_cron_shared_secret Set
--   S codes ending within 3 h 0      S codes ended in the last hour 0      S owner accounts active 1
--   S codes active, held by hand, on the lock: write the numbers down (the snapshot X lines are the reference)
--   S airbnb stays ahead with no code: write the number down (at most that many app-made pending rows may appear after the migration)
-- Anything else: stop. After the migration (5.2): S ledger ... 20270206000400, S safeguards present (columns 15, tick yes), the setting unchanged.
begin transaction read only;
set local timezone to 'UTC';
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'W since ' || to_char(now(), 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
select 'S setting ' || coalesce((select 'present ' || value::text from public.app_settings where key = 'door_codes'), 'absent');
select 'S ledger door ' || coalesce(string_agg(version, ',' order by version), 'none') from supabase_migrations.schema_migrations where version like '20270206%';
select 'S ledger 20270206000400 ' || coalesce((select 'present ' || coalesce(name, '-') from supabase_migrations.schema_migrations where version = '20270206000400'), 'absent');
select 'S safeguards ' || case when c = 15 and t then 'present' when c = 0 and not t then 'absent' else 'PARTIAL' end || ' (columns ' || c || ', tick ' || case when t then 'yes' else 'no' end || ')'
  from (select (select count(*)::int from information_schema.columns where table_schema = 'public' and table_name = 'door_codes'
                  and column_name in ('missing_since', 'missing_answer_at', 'missing_answer_by', 'hold_from', 'hold_to', 'hold_since', 'hold_answer_at', 'hold_answer_by',
                                      'hand_start', 'last_used_at', 'lock_end_was', 'ext_since', 'co_hold_since', 'co_end_was', 'co_hold_to')) c,
               pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%checkout_recent_use%' t) q;
select 'S column window_hand_key ' || case when exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'window_hand_key') then 'present' else 'absent' end;
select 'S cron door-codes-5m ' || count(*) || coalesce(' ' || string_agg(schedule || ' active ' || active::text, ','), '') from cron.job where jobname = 'door-codes-5m';
select 'S heartbeat door-codes-5m ' || count(*) || coalesce(' last ok ' || max(to_char(last_succeeded_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), '') || coalesce(' ops_risk ' || bool_or(ops_risk)::text, '')
  from public.job_heartbeats where job_name = 'door-codes-5m';
select 'S vault cascade_cron_shared_secret ' || case when exists (select 1 from vault.secrets where name = 'cascade_cron_shared_secret') then 'Set' else 'Not set' end;
select 'S codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock')
       || ', failed ' || count(*) filter (where lock_status = 'failed') || ', with a TTLock id ' || count(*) filter (where ttlock_pwd_id is not null) || ')'
  from public.door_codes where removed_at is null;
select 'S codes held by hand ' || count(*) from public.door_codes d where d.removed_at is null and d.window_hand_key is not null;
-- a code that ends during the release window would meet the new end rules (check-out hold, the wait for a lock read): run when none does
select 'S codes ending within 3 h ' || count(*) from public.door_codes d where d.removed_at is null and d.valid_to > now() and d.valid_to <= now() + interval '3 hours';
select 'S codes ended in the last hour ' || count(*) from public.door_codes d where d.removed_at is null and d.valid_to <= now() and d.valid_to > now() - interval '1 hour';
select 'S airbnb stays ahead with no code ' || count(*) from public.calendar_events e
 where e.status = 'confirmed' and e.source = 'airbnb' and e.checkin_date >= (now() at time zone 'Asia/Manila')::date
   and now() < ((e.checkin_date + coalesce(e.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila')
   and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null);
select 'S owner accounts active ' || count(*) from public.staff_access_profiles where role = 'owner' and disabled_at is null;
select 'S safeguard states ' || case when (select c from (select count(*)::int c from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'co_hold_since') q) = 1
  then (select 'missing ' || count(*) filter (where to_jsonb(d) ->> 'missing_since' is not null) || ', held change ' || count(*) filter (where to_jsonb(d) ->> 'hold_since' is not null)
               || ', held check-out ' || count(*) filter (where to_jsonb(d) ->> 'co_hold_since' is not null) from public.door_codes d where d.removed_at is null)
  else 'n/a (not applied)' end;
select 'L door presses last 2 h ' || count(*) from public.entry_unlock_log where started_at > now() - interval '2 hours';
select 'M queued last 2 h ' || event_type || ' ' || count(*) from public.automation_outbox where created_at > now() - interval '2 hours' group by event_type order by 1;
select 'M guest message last 2 h ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at > now() - interval '2 hours' group by message_key, channel, status order by 1;
select 'M push claimed last 2 h ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
  from public.staff_push_claims where claimed_at > now() - interval '2 hours') q group by k order by 1;
select 'M door code alerts claimed last 2 h ' || reason || ' ' || count(*) from public.door_code_nudges where claimed_at > now() - interval '2 hours' group by reason order by 1;
rollback;
