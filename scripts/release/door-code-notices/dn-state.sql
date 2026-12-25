-- dn-state.sql: read-only. Where the release stands. Run in A.6 (prep), B.6 (before, its W value is SINCE), right after the migration (B.10: its W value
-- is APPLIED) and in B.13 (after). Not compared line by line: each line is read. Copy a W value in place of __SINCE__ / __APPLIED__ in a temp copy.
-- Counts and switches only: no names, no codes, no secrets, no TTLock ids.
-- Before (A.6 and B.6) it must read:
--   S setting present {"enabled": true, "lock_writes": false, "auto_send_direct": false}
--   S ledger door 20270206000000,20270206000100,20270206000200,20270206000400,20270206000500,20270206000550   (no 300 old notices draft, no 600 yet;
--     550 = receipts to stock, live before this release. If receipts is not live, the list ends at ...500 instead: also fine. Anything else: stop.)
--   S safeguards present (columns 15, tick yes)     S lock codes present (tables 3, door_codes columns 9, status columns 10, report v4 yes)
--   S notices absent (reason code_update no, helpers 0, tick no)
--   S cron door-codes-5m 1 */5 * * * * active true  S heartbeat door-codes-5m 1 last ok <within 10 minutes> ops_risk false
--   S vault cascade_cron_shared_secret Set          S codes ending within 3 h 0     S codes ended in the last hour 0
--   S codes held at check-out 0                     S owner accounts active 1       S lock list read <within the last 2 hours>
-- Write down: S codes active (numbers), S stays with a code change in the last day <n> (the apply marks exactly these as already told).
-- Anything else: stop. After the migration (B.10): S ledger 20270206000600 present door_code_notices, S notices present (reason code_update yes, helpers 3,
-- tick yes), S code updates due now 0, S code_update alerts marked told at apply = the n written down before (give or take a change made in between).
begin transaction read only;
set local timezone to 'UTC';
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'W since ' || to_char(clock_timestamp(), 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
select 'S setting ' || coalesce((select 'present ' || value::text from public.app_settings where key = 'door_codes'), 'absent');
select 'S ledger door ' || coalesce(string_agg(version, ',' order by version), 'none') from supabase_migrations.schema_migrations where version like '20270206%';
select 'S ledger 20270206000600 ' || coalesce((select 'present ' || coalesce(name, '-') from supabase_migrations.schema_migrations where version = '20270206000600'), 'absent');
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
select 'S notices ' || case when r and h = 3 and t then 'present' when not r and h = 0 and not t then 'absent' else 'PARTIAL' end
       || ' (reason code_update ' || case when r then 'yes' else 'no' end || ', helpers ' || h || ', tick ' || case when t then 'yes' else 'no' end || ')'
  from (select coalesce((select pg_get_constraintdef(c.oid) like '%''code_update''%' from pg_constraint c
                          where c.conname = 'door_code_nudges_reason_check' and c.conrelid = 'public.door_code_nudges'::regclass), false) r,
               (select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace
                  and proname in ('door_code_update_counts_v1', 'door_code_updates_due_v1', 'door_code_update_out_v1')) h,
               pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%door_code_updates_due_v1%' t) q;
select 'S cron door-codes-5m ' || count(*) || coalesce(' ' || string_agg(schedule || ' active ' || active::text, ','), '') from cron.job where jobname = 'door-codes-5m';
select 'S heartbeat door-codes-5m ' || count(*) || coalesce(' last ok ' || max(to_char(last_succeeded_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), '') || coalesce(' ops_risk ' || bool_or(ops_risk)::text, '')
  from public.job_heartbeats where job_name = 'door-codes-5m';
select 'S vault cascade_cron_shared_secret ' || case when exists (select 1 from vault.secrets where name = 'cascade_cron_shared_secret') then 'Set' else 'Not set' end;
select 'S codes active ' || count(*) || ' (pending ' || count(*) filter (where lock_status = 'pending') || ', on the lock ' || count(*) filter (where lock_status = 'on_lock')
       || ', failed ' || count(*) filter (where lock_status = 'failed') || ', with a TTLock id ' || count(*) filter (where ttlock_pwd_id is not null)
       || ', sent ' || count(*) filter (where sent_at is not null) || ', held by hand ' || count(*) filter (where window_hand_key is not null) || ')'
  from public.door_codes where removed_at is null;
-- a code that ends during the release window meets the end rules (check-out hold, "the clock never ends a code whose entry still opens"): run when none does
select 'S codes ending within 3 h ' || count(*) from public.door_codes d where d.removed_at is null and d.valid_to > now() and d.valid_to <= now() + interval '3 hours';
select 'S codes ended in the last hour ' || count(*) from public.door_codes d where d.removed_at is null and d.valid_to <= now() and d.valid_to > now() - interval '1 hour';
select 'S codes held at check-out ' || count(*) from public.door_codes d where d.removed_at is null and d.co_hold_since is not null;
select 'S owner accounts active ' || count(*) from public.staff_access_profiles where role = 'owner' and disabled_at is null;
select 'S lock list ' || coalesce((select case when s.list_read_at is null then 'not read yet' else 'read ' || to_char(s.list_read_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"') || ' n ' || coalesce(s.list_n::text, '-') end
                                          || ' house confirmed ' || case when s.house_confirmed_at is null then 'no' else 'yes' end
                                     from public.door_lock_status s order by s.list_read_at desc nulls last limit 1), 'no status row');
select 'S lock copy on the lock ' || count(*) filter (where gone_at is null) || ' (house ' || count(*) filter (where gone_at is null and kind = 'house')
       || ', guest ' || count(*) filter (where gone_at is null and kind = 'guest') || ', unsorted ' || count(*) filter (where gone_at is null and kind = 'unsorted') || ') gone ' || count(*) filter (where gone_at is not null)
  from public.door_lock_codes;
-- the stays the migration marks as already told (step 3 of the migration: no backlog push): a door code event of the last day that raises a code update
-- (the rule of door_code_update_counts_v1, written out here so it reads the same before the helper exists)
select 'S stays with a code change in the last day ' || count(distinct (d.property_id, d.stay_uid))
  from public.door_code_events ev join public.door_codes d on d.id = ev.door_code_id
 where ev.at > now() - interval '1 day' and ev.at <= now()
   and coalesce(case when ev.kind in ('linked', 'taken_from_lock', 'on_lock') then true
                     when ev.kind in ('set', 'changed') then ev.by_user is not null and (ev.detail ->> 'reason') is distinct from 'clash'
                     when ev.kind = 'removed' then coalesce(ev.detail ->> 'reason', '') not in ('changed', 'clash') and (ev.by_user is not null or ev.detail ->> 'reason' = 'cancelled')
                     else false end, false);
select to_regprocedure('public.door_code_updates_due_v1(timestamptz)') is not null as dn_applied \gset
\if :dn_applied
select 'S code updates due now ' || count(*) from public.door_code_updates_due_v1(now());
select 'S code_update alerts ' || count(*) || ' (marked told at apply ' || count(*) filter (where sent_at = claimed_at) || ', pushed by the job '
       || count(*) filter (where sent_at > claimed_at) || ', waiting ' || count(*) filter (where sent_at is null and claimed_at > '-infinity')
       || ', dropped for a newer one ' || count(*) filter (where claimed_at = '-infinity') || ')' from public.door_code_nudges where reason = 'code_update';
\else
select 'S code updates n/a (not applied)';
\endif
select 'S safeguard states missing ' || count(*) filter (where missing_since is not null) || ', held change ' || count(*) filter (where hold_since is not null)
       || ', held check-out ' || count(*) filter (where co_hold_since is not null) from public.door_codes d where d.removed_at is null;
select 'L door presses last 2 h ' || count(*) from public.entry_unlock_log where started_at > now() - interval '2 hours';
select 'M queued last 2 h ' || event_type || ' ' || count(*) from public.automation_outbox where created_at > now() - interval '2 hours' group by event_type order by 1;
select 'M guest message last 2 h ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at > now() - interval '2 hours' group by message_key, channel, status order by 1;
select 'M push claimed last 2 h ' || k || ' ' || count(*) from (select split_part(key, ':', 1) || case when key like 'door_code:%' then ' ' || split_part(key, ':', 2) else '' end k
  from public.staff_push_claims where claimed_at > now() - interval '2 hours') q group by k order by 1;
select 'M door code alerts claimed last 2 h ' || reason || ' ' || count(*) from public.door_code_nudges where claimed_at > now() - interval '2 hours' group by reason order by 1;
rollback;
