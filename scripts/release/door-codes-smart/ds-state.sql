-- ds-state.sql: read-only. Where the release stands; run in step 2.1 (before), right after the migration (step 5.2: its W value is A, the apply time) and
-- in step 7.4 (after). Not compared line by line: each line is read. W is a time stamp: copy it in place of __SINCE__ (2.1) or __APPLIED__ (5.2).
-- Counts and switches only: no names, no codes, no secrets, no TTLock ids.
-- Before (step 2.1) it must read:
--   S setting present {"enabled": true, "lock_writes": false, "auto_send_direct": false}
--   S ledger door 20270206000000,20270206000100,20270206000200,20270206000400   (no 20270206000300 notices draft, no 20270206000500 yet)
--   S safeguards present (columns 15, tick yes)      S lock codes absent (tables 0, door_codes columns 0, status columns 0, report v4 no)
--   S cron door-codes-5m 1 */5 * * * * active true   S heartbeat door-codes-5m 1 last ok <within the last 10 minutes> ops_risk false
--   S vault cascade_cron_shared_secret Set           S codes ending within 3 h 0      S codes ended in the last hour 0
--   S codes held at check-out 0                      S owner accounts active 1
--   S codes active / sent / with a TTLock id, S airbnb stays ahead with no code: write the numbers down (the snapshot X lines are the reference)
-- Anything else: stop. After the migration (5.2): S ledger 20270206000500 present door_lock_codes, S lock codes present (tables 3, door_codes columns 9,
-- status columns 10, report v4 yes), S lock list not read yet (the first read comes with the next run), the setting unchanged.
begin transaction read only;
set local timezone to 'UTC';
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'W since ' || to_char(clock_timestamp(), 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
select 'S setting ' || coalesce((select 'present ' || value::text from public.app_settings where key = 'door_codes'), 'absent');
select 'S ledger door ' || coalesce(string_agg(version, ',' order by version), 'none') from supabase_migrations.schema_migrations where version like '20270206%';
select 'S ledger 20270206000500 ' || coalesce((select 'present ' || coalesce(name, '-') from supabase_migrations.schema_migrations where version = '20270206000500'), 'absent');
select 'S safeguards ' || case when c = 15 and t then 'present' when c = 0 and not t then 'absent' else 'PARTIAL' end || ' (columns ' || c || ', tick ' || case when t then 'yes' else 'no' end || ')'
  from (select (select count(*)::int from information_schema.columns where table_schema = 'public' and table_name = 'door_codes'
                  and column_name in ('missing_since', 'missing_answer_at', 'missing_answer_by', 'hold_from', 'hold_to', 'hold_since', 'hold_answer_at', 'hold_answer_by',
                                      'hand_start', 'last_used_at', 'lock_end_was', 'ext_since', 'co_hold_since', 'co_end_was', 'co_hold_to')) c,
               pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%checkout_recent_use%' t) q;
select 'S lock codes ' || case when t = 3 and c = 9 and s = 10 and v then 'present' when t = 0 and c = 0 and s = 0 and not v then 'absent' else 'PARTIAL' end
       || ' (tables ' || t || ', door_codes columns ' || c || ', status columns ' || s || ', report v4 ' || case when v then 'yes' else 'no' end || ')'
  from (select (select count(*)::int from pg_class where relnamespace = 'public'::regnamespace and relname in ('door_lock_codes', 'door_code_typed', 'door_lock_token')) t,
               (select count(*)::int from information_schema.columns where table_schema = 'public' and table_name = 'door_codes'
                  and column_name in ('lock_check', 'lock_checked_at', 'lock_from', 'lock_to', 'first_used_at', 'linked_how', 'linked_at', 'uses_read_at', 'lock_ask_pwd')) c,
               (select count(*)::int from information_schema.columns where table_schema = 'public' and table_name = 'door_lock_status'
                  and column_name in ('list_read_at', 'list_tried_at', 'list_n', 'check_requested_at', 'wake_at', 'wake_day', 'wake_n', 'house_confirmed_at', 'house_confirmed_by', 'list_empty_at')) s,
               to_regprocedure('public.door_codes_report_v4(jsonb)') is not null v) q;
select 'S cron door-codes-5m ' || count(*) || coalesce(' ' || string_agg(schedule || ' active ' || active::text, ','), '') from cron.job where jobname = 'door-codes-5m';
select 'S heartbeat door-codes-5m ' || count(*) || coalesce(' last ok ' || max(to_char(last_succeeded_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), '') || coalesce(' ops_risk ' || bool_or(ops_risk)::text, '')
  from public.job_heartbeats where job_name = 'door-codes-5m';
select 'S vault cascade_cron_shared_secret ' || case when exists (select 1 from vault.secrets where name = 'cascade_cron_shared_secret') then 'Set' else 'Not set' end;
select 'S codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock')
       || ', failed ' || count(*) filter (where lock_status = 'failed') || ', with a TTLock id ' || count(*) filter (where ttlock_pwd_id is not null)
       || ', sent ' || count(*) filter (where sent_at is not null) || ', held by hand ' || count(*) filter (where window_hand_key is not null) || ')'
  from public.door_codes where removed_at is null;
-- a code that ends during the release window would meet the end rules (check-out hold, "the clock never ends a code whose entry still opens"): run when none does
select 'S codes ending within 3 h ' || count(*) from public.door_codes d where d.removed_at is null and d.valid_to > now() and d.valid_to <= now() + interval '3 hours';
select 'S codes ended in the last hour ' || count(*) from public.door_codes d where d.removed_at is null and d.valid_to <= now() and d.valid_to > now() - interval '1 hour';
select 'S codes held at check-out ' || count(*) from public.door_codes d where d.removed_at is null and d.co_hold_since is not null;
select 'S airbnb stays ahead with no code ' || count(*) from public.calendar_events e
 where e.status = 'confirmed' and e.source = 'airbnb' and e.checkin_date >= (now() at time zone 'Asia/Manila')::date
   and now() < ((e.checkin_date + coalesce(e.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila')
   and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null);
select 'S owner accounts active ' || count(*) from public.staff_access_profiles where role = 'owner' and disabled_at is null;
-- after the migration only (to_jsonb keeps this file readable before it): the lock list as last read and what each code's last read said
select 'S lock list ' || case when to_regclass('public.door_lock_codes') is null then 'n/a (not applied)'
  else (select case when (to_jsonb(s) ->> 'list_read_at') is null then 'not read yet' else 'read ' || to_char((to_jsonb(s) ->> 'list_read_at')::timestamptz, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')
                    || ' n ' || coalesce(to_jsonb(s) ->> 'list_n', '-') end
               || ' tried ' || coalesce(to_char((to_jsonb(s) ->> 'list_tried_at')::timestamptz, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), '-')
               || ' house confirmed ' || case when (to_jsonb(s) ->> 'house_confirmed_at') is null then 'no' else 'yes' end
          from (select 1) one left join public.door_lock_status s on true) end;
select to_regclass('public.door_lock_codes') is not null as ds_applied \gset
\if :ds_applied
select 'S lock copy on the lock ' || count(*) filter (where gone_at is null) || ' (house ' || count(*) filter (where gone_at is null and kind = 'house')
       || ', guest ' || count(*) filter (where gone_at is null and kind = 'guest') || ', unsorted ' || count(*) filter (where gone_at is null and kind = 'unsorted')
       || ', no end ' || count(*) filter (where gone_at is null and end_at is null) || ') gone ' || count(*) filter (where gone_at is not null)
       || ' digits kept ' || count(*) filter (where digits is not null) || ' (all guest ' || coalesce(bool_and(kind = 'guest') filter (where digits is not null), true)::text || ')'
  from public.door_lock_codes;
select 'S lock token cache ' || count(*) || ' row(s)' from public.door_lock_token;
select 'S typed codes waiting ' || count(*) filter (where answer is null) || ', answered ' || count(*) filter (where answer is not null) from public.door_code_typed;
\else
select 'S lock copy n/a (not applied)';
\endif
select 'S code lock reads ' || case when not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'lock_check') then 'n/a (not applied)'
  else (select coalesce(string_agg(k || ' ' || n, ', ' order by k), 'none') from (select coalesce(to_jsonb(d) ->> 'lock_check', 'not read') k, count(*) n from public.door_codes d where d.removed_at is null group by 1) q) end;
select 'S safeguard states missing ' || count(*) filter (where missing_since is not null) || ', held change ' || count(*) filter (where hold_since is not null)
       || ', held check-out ' || count(*) filter (where co_hold_since is not null) from public.door_codes d where d.removed_at is null;
select 'L door presses last 2 h ' || count(*) from public.entry_unlock_log where started_at > now() - interval '2 hours';
select 'M queued last 2 h ' || event_type || ' ' || count(*) from public.automation_outbox where created_at > now() - interval '2 hours' group by event_type order by 1;
select 'M guest message last 2 h ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at > now() - interval '2 hours' group by message_key, channel, status order by 1;
select 'M push claimed last 2 h ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
  from public.staff_push_claims where claimed_at > now() - interval '2 hours') q group by k order by 1;
select 'M door code alerts claimed last 2 h ' || reason || ' ' || count(*) from public.door_code_nudges where claimed_at > now() - interval '2 hours' group by reason order by 1;
rollback;
