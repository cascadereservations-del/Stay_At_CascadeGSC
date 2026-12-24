-- preview.sql: read-only in effect. ONE transaction that is always rolled back: it turns lock_writes on inside the transaction, asks the door-codes pass
-- (door_codes_tick_v1) what it would hand the job, prints that list, then ROLLBACK. Nothing is kept, nothing reaches the lock, nothing is sent:
-- the pass itself makes no outside call (no pg_net, no http; checked below: G lines and the Q line), and the job (the edge function) is not called here.
-- Run it right after Staff 3.11.12 is live and its after-checks passed, before switch.sql. Prints:
--   W   the time of this preview (UTC)
--   G   guards, each "ok" or "STOP <why>"
--   Q   pg_net requests queued by the pass inside this transaction: must be 0 (they are thrown away by the rollback anyway)
--   H   the codes held by hand (adopted from the lock): stay hash, on the lock, TTLock id set, window (Manila)
--   J   one line per lock job the job WOULD run with lock_writes on: verdict, op, stay hash, source, held, checked in, start/end (Manila), why
--       verdict OK only for: add of a code for a DIRECT or AIRBNB stay not yet checked in (the code the app made would be added; owner pick 2, 25 Dec 06:15).
--       Anything else is STOP: any delete, any change (the held codes keep their window), any add for a stay already in the house (or marked Guest in).
--   P   the Airbnb codes the app made by itself (owner pick 2) that wait for the lock, BEFORE this preview's pass: count, then one line each (stay hash, first
--       name for the screen only, arrives, window); then the codes this preview's pass made (made by source). Look in the TTLock app that none of these
--       stays already has a code set there by hand (it would get a second code at switch-on).
--   A   alerts the pass would claim with lock_writes on (counts by reason); airbnb_no_code = an Airbnb stay in the next 30 days without a code (alert only)
--   N   the lock's passcode count and id hash from the job's last answer that read the list (for after.sql), or "none in the last 6 hours"
--   V   the verdict: "V PREVIEW OK <n> job(s)" or "V PREVIEW STOP"
-- The J lines carry a first name for the screen only: never save this output to a file, git, rb-logs or the vault; the summary gives stay hashes only.
-- No digits are printed anywhere.
begin;
set local timezone to 'Asia/Manila';
set local lock_timeout = '20s';
set local statement_timeout = '60s';
\pset format unaligned
\pset tuples_only on
\pset pager off

create function pg_temp.lw_guard(p_writes boolean) returns setof text language sql as $f$
  select 'setting is not exactly {"enabled": true, "lock_writes": ' || p_writes::text || ', "auto_send_direct": false}'
   where (select value from public.app_settings where key = 'door_codes') is distinct from
         jsonb_build_object('enabled', true, 'lock_writes', p_writes, 'auto_send_direct', false)
  union all
  select 'migration 20270206000200 is not in the ledger' where not exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000200')
  union all
  -- the door code safeguards (owner, 25 Dec 01:07: no code leaves without an admin; held changes; late check-out; evidence) must be in first
  select 'the door code safeguards (migration 20270206000400) are not in the ledger'
   where not exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000400')
  union all
  select 'the door code safeguards are not complete (home_presence_report_v1, staff_door_code_keep_v1, door_codes.hold_since)'
   where to_regprocedure('public.home_presence_report_v1(uuid,boolean,timestamptz,text)') is null or to_regprocedure('public.staff_door_code_keep_v1(text)') is null
      or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'hold_since')
  union all
  select 'the owner''s two picks are not in the safeguards (door_codes.co_hold_since, door_code_checkout_info_v1)'
   where to_regprocedure('public.door_code_checkout_info_v1(uuid,timestamptz)') is null
      or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'co_hold_since')
  union all
  select 'the review fixes are not in the safeguards (door_code_checkout_cap_v1, door_code_kept_covers_v1: tight turnover alert, a missing booking''s code held at its end, no reminders under a kept code)'
   where to_regprocedure('public.door_code_checkout_cap_v1(uuid,text,timestamptz)') is null or to_regprocedure('public.door_code_kept_covers_v1(uuid,text)') is null
  union all
  select 'door_codes.window_hand_key is missing'
   where not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'window_hand_key')
  union all
  select 'door_codes_report_v2 is missing' where to_regprocedure('public.door_codes_report_v2(jsonb)') is null
  union all
  select 'trigger ' || t.tgname || ' on ' || t.tgrelid::regclass::text
    from pg_trigger t where not t.tgisinternal
     and t.tgrelid in ('public.door_codes'::regclass, 'public.door_code_events'::regclass, 'public.door_code_nudges'::regclass, 'public.door_lock_status'::regclass)
  union all
  select 'app_settings trigger ' || t.tgname || ' calls out' from pg_trigger t join pg_proc p on p.oid = t.tgfoid
   where not t.tgisinternal and t.tgrelid = 'public.app_settings'::regclass and p.prosrc ~* '(net\.|http|dblink)'
  union all
  select 'function ' || p.proname || ' calls out' from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and (p.proname like 'door\_code%' or p.proname like 'door\_lock%') and p.prosrc ~* '(net\.|http|dblink)'
  union all
  select 'a code held by hand is not on the lock with its TTLock id (stay ' || left(md5(d.stay_uid), 10) || ')'
    from public.door_codes d where d.window_hand_key is not null and d.removed_at is null and not (d.lock_status = 'on_lock' and d.ttlock_pwd_id is not null)
  union all
  select 'a removed code still has a TTLock id and is not marked removed (stay ' || left(md5(d.stay_uid), 10) || '): the job would delete it'
    from public.door_codes d where d.removed_at is not null and d.ttlock_pwd_id is not null and d.lock_status <> 'removed';
$f$;

create function pg_temp.lw_jobs(p_t jsonb) returns table(verdict text, line text) language sql as $f$
  with j as (
    select x, d, s, e.checkin_at
      from jsonb_array_elements(coalesce(p_t -> 'jobs', '[]'::jsonb)) x
      left join public.door_codes d on d.id::text = x ->> 'id'
      left join lateral public.door_code_stay_v1(d.property_id, d.stay_uid) s on true
      left join lateral (select (s.checkin_date + coalesce(s.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila' checkin_at) e on true),
  k as (
    -- the owner's pick 2 (25 Dec 06:15 "Build with both picks"): an add for an Airbnb stay not yet checked in is expected too (the code the app made)
    select case when x ->> 'op' = 'add' and (d).id is not null and (d).removed_at is null and (d).window_hand_key is null and (d).ttlock_pwd_id is null
                     and (s).source in ('direct', 'airbnb') and now() < checkin_at
                     and public.door_code_guest_in_v1((d).property_id, (d).stay_uid) is null then 'OK' else 'STOP' end verdict,
           case when (d).id is null then 'not a door code row'
                when x ->> 'op' = 'delete' then 'a delete'
                when x ->> 'op' = 'change' and (d).window_hand_key is not null then 'a change of a code held by hand'
                when x ->> 'op' = 'change' then 'a change'
                when (s).source is null then 'an add for a stay not found'
                when now() >= checkin_at or public.door_code_guest_in_v1((d).property_id, (d).stay_uid) is not null then 'an add for a stay already in the house'
                when (d).window_hand_key is not null or (d).ttlock_pwd_id is not null then 'an add for a code held by hand'
                when (s).source = 'airbnb' then 'Airbnb stay not yet checked in: the code the app made is added (check the TTLock app has no hand-set code for it)'
                else 'direct stay not yet checked in: its proposed code is added' end why,
           x, d, s, checkin_at from j)
  select verdict,
         'J ' || rpad(verdict, 5) || rpad(coalesce(x ->> 'op', '-'), 7) || 'stay ' || coalesce(left(md5((d).stay_uid), 10), '-')
         || ' ' || coalesce((s).first_name, '-') || ' ' || coalesce((s).source, '-') || ' held ' || ((d).window_hand_key is not null)::text
         || ' in ' || coalesce(to_char((s).checkin_date, 'DD Mon'), '-') || ' checked_in ' || coalesce((now() >= checkin_at)::text, '-')
         || ' start ' || coalesce(to_char(to_timestamp((x ->> 'start_ms')::bigint / 1000.0), 'DD Mon HH24:MI'), '-')
         || ' end ' || coalesce(to_char(to_timestamp((x ->> 'end_ms')::bigint / 1000.0), 'DD Mon HH24:MI'), '-') || ' : ' || why
    from k order by (d).set_at;
$f$;

create function pg_temp.lw_queue() returns bigint language plpgsql as $f$
declare n bigint := -1;
begin
  if to_regclass('net.http_request_queue') is not null then execute 'select count(*) from net.http_request_queue' into n; end if;
  return n;
end $f$;

select 'W preview ' || to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
select 'G ' || coalesce(nullif(string_agg('STOP ' || g, '; '), ''), 'ok') from pg_temp.lw_guard(false) g;
select 'H held ' || left(md5(d.stay_uid), 10) || ' ' || d.lock_status || ' id ' || (d.ttlock_pwd_id is not null)::text
       || ' ' || to_char(d.valid_from, 'DD Mon HH24:MI') || ' to ' || to_char(d.valid_to, 'DD Mon HH24:MI')
  from public.door_codes d where d.window_hand_key is not null and d.removed_at is null order by d.valid_from;
select 'H held count ' || count(*) from public.door_codes d where d.window_hand_key is not null and d.removed_at is null;
-- owner pick 2: the Airbnb codes the app made by itself, waiting for the lock (nothing of theirs reached the lock while lock_writes was off)
select 'P airbnb made by the app, pending ' || count(*) from public.door_codes d
 where d.removed_at is null and d.kind = 'generated' and d.set_by is null and d.ttlock_pwd_id is null and d.window_hand_key is null
   and (select st.source from public.door_code_stay_v1(d.property_id, d.stay_uid) st) = 'airbnb';
select 'P airbnb ' || left(md5(d.stay_uid), 10) || ' ' || coalesce(st.first_name, '-') || ' in ' || to_char(st.checkin_date, 'DD Mon') || ' '
       || to_char(d.valid_from, 'DD Mon HH24:MI') || ' to ' || to_char(d.valid_to, 'DD Mon HH24:MI') || ' ' || d.lock_status
  from public.door_codes d cross join lateral public.door_code_stay_v1(d.property_id, d.stay_uid) st
 where d.removed_at is null and d.kind = 'generated' and d.set_by is null and d.ttlock_pwd_id is null and d.window_hand_key is null and st.source = 'airbnb'
 order by d.valid_from;

create temp table _q0 as select pg_temp.lw_queue() n;
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb
 where key = 'door_codes' and value = '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb;
create temp table _t as select public.door_codes_tick_v1(now()) t;
create temp table _q1 as select pg_temp.lw_queue() n;

select 'Q pg_net requests queued by the pass ' || case when (select n from _q0) < 0 then 'none (no pg_net queue here)' else ((select n from _q1) - (select n from _q0))::text end;
select 'S pass answered ok ' || coalesce(t ->> 'ok', '-') || ' enabled ' || coalesce(t ->> 'enabled', '-') || ' lock_writes ' || coalesce(t ->> 'lock_writes', '-')
       || ' jobs ' || jsonb_array_length(coalesce(t -> 'jobs', '[]'::jsonb)) || ' adopt ' || jsonb_array_length(coalesce(t -> 'adopt', '[]'::jsonb)) from _t;
select 'P made by this pass ' || coalesce((select string_agg(k || ' ' || n, ', ' order by k) from (select x ->> 'source' k, count(*) n from _t, jsonb_array_elements(coalesce(t -> 'made', '[]'::jsonb)) x group by 1) m), 'none');
select line from pg_temp.lw_jobs((select t from _t));
select 'A ' || (n ->> 'reason') || ' ' || count(*) from _t, jsonb_array_elements(coalesce(t -> 'nudges', '[]'::jsonb)) n group by n ->> 'reason' order by 1;
select 'N ' || coalesce((select 'last lock read ' || to_char(r.created, 'DD Mon HH24:MI') || ' lock_codes ' || (r.content::jsonb ->> 'lock_codes') || ' ids ' || (r.content::jsonb ->> 'lock_codes_ids')
                           from net._http_response r where r.content like '{%' and r.content like '%"lock_codes"%' and r.content like '%"jobs"%'
                          order by r.created desc limit 1), 'none in the last 6 hours (pg_net keeps answers about 6 hours)');
select 'V PREVIEW ' || case when exists (select 1 from pg_temp.lw_guard(true))
                              or (select t ->> 'ok' from _t) is distinct from 'true' or (select t ->> 'lock_writes' from _t) is distinct from 'true'
                              or (select n from _q1) <> (select n from _q0)
                              or exists (select 1 from pg_temp.lw_jobs((select t from _t)) where verdict <> 'OK')
                            then 'STOP' else 'OK ' || (select count(*) from pg_temp.lw_jobs((select t from _t))) || ' job(s)' end;
rollback;
