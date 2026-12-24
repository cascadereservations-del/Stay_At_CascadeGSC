-- switch.sql: turns automatic door codes on. ONE transaction, committed only if every check holds:
--   1. the same guards as preview.sql (setting exactly {"enabled": true, "lock_writes": false, "auto_send_direct": false}, the adopt-only release in,
--      no trigger or outside call on the door code tables, the codes held by hand on the lock with their TTLock ids, no removed code with a TTLock id);
--   2. ONE change: app_settings door_codes lock_writes false -> true (enabled and auto_send_direct untouched; auto_send_direct must still read false);
--   3. the preview again, inside a sub-transaction that is always thrown away (so no alert is claimed here and the cron's own run claims and sends them):
--      every lock job must be OK (an add for a direct or Airbnb stay not yet checked in: owner pick 2, 25 Dec 06:15); any delete, change or other add refuses
--      the whole switch.
-- Prints W (the switch time, UTC; after.sql finds it by itself from the setting), S (the setting as committed), the J lines the next run will do
-- (first names for the screen only: never save this output) and "V SWITCHED <n> job(s) expected". On any refusal: an ERROR and nothing is changed.
-- Then: kick.sql (one run, exactly as the cron does), wait 30 seconds, after.sql. UNDO: undo.sql (lock_writes false; the lock is not touched).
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

do $s$
declare v_g text; v_n int; v_t jsonb; v_stop int; v_ok int; v_q0 bigint; v_q1 bigint; v_lines text[];
begin
  select string_agg(g, '; ') into v_g from pg_temp.lw_guard(false) g;
  if v_g is not null then raise exception 'switch refused, nothing changed: %', v_g using errcode = '55000'; end if;
  update public.app_settings set value = value || '{"lock_writes": true}'::jsonb, updated_at = now()
   where key = 'door_codes' and value = '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb;
  get diagnostics v_n = row_count;
  if v_n <> 1 then raise exception 'switch refused, nothing changed: the setting row was not updated (%)', v_n using errcode = '55000'; end if;
  select string_agg(g, '; ') into v_g from pg_temp.lw_guard(true) g;
  if v_g is not null then raise exception 'switch refused, nothing changed: %', v_g using errcode = '55000'; end if;
  -- the preview again, thrown away: a sub-transaction rolled back by its own exception (variables keep what they were given)
  begin
    if to_regclass('net.http_request_queue') is not null then execute 'select count(*) from net.http_request_queue' into v_q0; end if;
    v_t := public.door_codes_tick_v1(now());
    if to_regclass('net.http_request_queue') is not null then execute 'select count(*) from net.http_request_queue' into v_q1; end if;
    select count(*) filter (where verdict <> 'OK'), count(*) filter (where verdict = 'OK'), array_agg(line) into v_stop, v_ok, v_lines from pg_temp.lw_jobs(v_t);
    raise exception using errcode = 'P0001', message = 'lw_discard';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'lw_discard' then raise; end if;
  end;
  if v_t ->> 'ok' is distinct from 'true' or v_t ->> 'lock_writes' is distinct from 'true' then
    raise exception 'switch refused, nothing changed: the pass did not answer ok with lock_writes on' using errcode = '55000';
  end if;
  if v_q1 is distinct from v_q0 then raise exception 'switch refused, nothing changed: the pass queued an outside call' using errcode = '55000'; end if;
  if v_stop > 0 then
    raise exception 'switch refused, nothing changed: % lock job(s) other than an add for a direct or Airbnb stay not yet checked in (run preview.sql to see them)', v_stop
      using errcode = '55000';
  end if;
  create temp table _sw on commit drop as select v_ok ok, coalesce(v_lines, '{}'::text[]) lines;
end $s$;

select 'W since ' || to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') from public.app_settings where key = 'door_codes';
select 'S setting ' || value::text from public.app_settings where key = 'door_codes';
select unnest(lines) from _sw;
select 'V SWITCHED ' || ok || ' job(s) expected on the next run' from _sw;
commit;
