-- door_app_r2_20270216: API Unlock and Lock for the roles in entry_settings.api_roles, Door activity, and the cleaner's "Did the door code open the door?"
-- answer (Lloyd, 26 Dec 2026). D-499: Door activity is built on the door sensor lines (door_sensor_lines, written by unit_sync_v1). api_roles is EMPTY on release, so no press changes until it is set. No digits are stored in door_lock_records.
-- Release order: this file first, then the functions entry-unlock and door-codes, then the Staff app. The old functions keep working on this database.
-- Rollback: supabase/rollbacks/20270216_door_app_r2.sql. Test: supabase/tests/database/door_app_r2.sql. No begin/commit: the apply runner wraps the file.
do $g$ begin
  if to_regprocedure('public.entry_unlock_gate_v1(uuid,text,uuid)') is null or to_regprocedure('public.entry_is_manager(uuid)') is null
     or to_regclass('public.door_lock_codes') is null or to_regclass('public.door_lock_status') is null or to_regprocedure('public.door_code_caller_v1(text,boolean)') is null or to_regprocedure('public.unit_sync_v1(jsonb)') is null then
    raise exception 'door_app_r2 needs entry_default_keys (20270121000000) , the door codes releases (20270206) and unit_status (20270210000000)' using errcode = '55000';
  end if;
end $g$;

-- 1. Which roles press by the TTLock API.
alter table public.entry_settings add column api_roles text[] not null default '{}' check (api_roles <@ array['owner', 'admin']::text[]);
create function public.entry_api_ok(p_user_id uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_access_profiles p join public.entry_settings s on s.id and p.role = any (s.api_roles)
                  where p.user_id = p_user_id and p.disabled_at is null)
$$;

-- 2. The press log takes lock presses. The limits count each action on its own, so a Lock right after an Unlock is not "too soon".
alter table public.entry_unlock_log add column if not exists action text not null default 'unlock' check (action in ('unlock', 'lock'));
alter table public.entry_unlock_log drop constraint entry_unlock_log_result_check;
alter table public.entry_unlock_log add constraint entry_unlock_log_result_check
  check (result in ('pending', 'opened', 'not_opened', 'wrong_pin', 'no_key', 'refused', 'locked', 'not_locked'));
-- the API's short codes carry digits (api_err_m3003)
alter table public.entry_unlock_log drop constraint entry_unlock_log_reason_check;
alter table public.entry_unlock_log add constraint entry_unlock_log_reason_check check (reason is null or reason ~ '^[a-z0-9_]{2,40}$');
create or replace function public.entry_unlock_log_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'entry_unlock_log is add-only' using errcode = '42501'; end if;
  if old.result <> 'pending' or new.result = 'pending'
     or new.id <> old.id or new.request_id <> old.request_id or new.user_id <> old.user_id or new.entry_key <> old.entry_key
     or new.key_name is distinct from old.key_name or new.action <> old.action or new.started_at <> old.started_at then
    raise exception 'entry_unlock_log is add-only' using errcode = '42501';
  end if;
  return new;
end $$;

create or replace function public.entry_unlock_finish_v1(p_request_id uuid, p_result text, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_user uuid; v_wrong int;
begin
  if p_result not in ('opened', 'not_opened', 'wrong_pin', 'no_key', 'locked', 'not_locked') then return jsonb_build_object('ok', false, 'reason', 'bad_result'); end if;
  update public.entry_unlock_log set result = p_result, reason = p_reason, finished_at = now()
   where request_id = p_request_id and result = 'pending' returning user_id into v_user;
  if v_user is null then return jsonb_build_object('ok', false, 'reason', 'not_pending'); end if;
  select count(*) into v_wrong from public.entry_unlock_log l where l.user_id = v_user and l.result = 'wrong_pin' and l.started_at > now() - interval '15 minutes';
  return jsonb_build_object('ok', true, 'wrong_15m', v_wrong);
end $$;

create or replace function public.entry_my_buttons_v1(p_user_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'buttons', coalesce((select jsonb_agg(jsonb_build_object('entry_key', e.entry_key, 'label', e.label) order by e.entry_key)
                           from public.entry_points e
                          where e.active and public.entry_effective_key(p_user_id, e.entry_key) is not null
                            and public.entry_role_ok(p_user_id) and public.entry_staff_ok(p_user_id)), '[]'::jsonb),
    'paused', coalesce((select s.paused from public.entry_settings s where s.id), true),
    'staff_on', coalesce((select s.staff_on from public.entry_settings s where s.id), true),
    'can_switch', public.entry_is_manager(p_user_id),
    'api', public.entry_api_ok(p_user_id),
    'owner_name', (select public.entry_person_name(s.owner_user_id) from public.entry_settings s where s.id),
    'owner', coalesce((select s.owner_user_id = p_user_id from public.entry_settings s where s.id), false)
           and exists (select 1 from public.staff_access_profiles p where p.user_id = p_user_id and p.role = 'owner' and p.disabled_at is null))
$$;

drop function public.entry_unlock_gate_v1(uuid, text, uuid);
create or replace function public.entry_unlock_gate_v1(p_user_id uuid, p_entry_key text, p_request_id uuid, p_action text default 'unlock') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_key text; v_paused boolean; v_adapter text; v_owner uuid; v_reason text; v_n20 int; v_n10 int; v_wrong int;
begin
  if p_user_id is null or p_entry_key is null or p_request_id is null or p_action is null or p_action not in ('unlock', 'lock') then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  perform pg_advisory_xact_lock(hashtextextended('entry_unlock:' || p_user_id::text, 0));
  if exists (select 1 from public.entry_unlock_log l where l.request_id = p_request_id) then return jsonb_build_object('ok', false, 'reason', 'duplicate'); end if;
  select public.entry_effective_key(p_user_id, e.entry_key) into v_key from public.entry_points e where e.entry_key = p_entry_key and e.active;
  select s.paused, s.adapter, s.owner_user_id into v_paused, v_adapter, v_owner from public.entry_settings s where s.id;
  select count(*) filter (where l.result <> 'wrong_pin' and l.started_at > now() - interval '20 seconds'),
         count(*) filter (where l.result <> 'wrong_pin' and l.started_at > now() - interval '10 minutes'),
         count(*) filter (where l.result = 'wrong_pin' and l.started_at > now() - interval '15 minutes')
    into v_n20, v_n10, v_wrong
    from public.entry_unlock_log l where l.user_id = p_user_id and l.action = p_action and l.result <> 'refused' and l.started_at > now() - interval '15 minutes';
  v_reason := case
    when not public.entry_role_ok(p_user_id) then 'not_allowed'
    when not public.entry_staff_ok(p_user_id) then 'staff_off'
    when v_key is null then 'no_grant'
    when p_action = 'lock' and not public.entry_api_ok(p_user_id) then 'no_api'
    when v_paused is null or v_paused then 'paused'
    when v_wrong >= 3 then 'locked'
    when v_n20 >= 1 then 'too_soon'
    when v_n10 >= 3 then 'too_many'
    else null end;
  insert into public.entry_unlock_log (request_id, user_id, entry_key, key_name, action, result, reason, finished_at)
  values (p_request_id, p_user_id, p_entry_key, v_key, p_action, case when v_reason is null then 'pending' else 'refused' end, v_reason,
          case when v_reason is null then null else now() end);
  if v_reason is not null then return jsonb_build_object('ok', false, 'reason', v_reason); end if;
  return jsonb_build_object('ok', true, 'key_name', v_key, 'adapter', v_adapter, 'owner_user_id', v_owner, 'name', public.entry_person_name(p_user_id), 'api', public.entry_api_ok(p_user_id));
end $$;

revoke all on function public.entry_api_ok(uuid), public.entry_unlock_gate_v1(uuid, text, uuid, text) from public, anon, authenticated;
grant execute on function public.entry_unlock_gate_v1(uuid, text, uuid, text) to service_role;

-- 3. Door activity: one line per lock record, kept 90 days. No digits column.
create table public.door_lock_records (
  id          bigint generated always as identity primary key,
  property_id uuid not null references public.properties(id) on delete cascade,
  record_id   text not null check (record_id ~ '^[0-9]{10,15}-[0-9]{1,3}-[01]$'),
  at          timestamptz not null,
  action      text not null check (action in ('open', 'close', 'failed')),
  method      text not null check (method in ('passcode', 'app', 'gateway', 'card', 'fingerprint', 'key', 'inside', 'auto', 'remote', 'other')),
  who         text check (char_length(who) between 1 and 60),
  stay_uid    text check (char_length(stay_uid) between 1 and 200),
  user_id     uuid,
  unique (property_id, record_id)
);
create index door_lock_records_time on public.door_lock_records (property_id, at desc);
alter table public.door_lock_records enable row level security;
revoke all on public.door_lock_records from public, anon, authenticated, service_role;
comment on table public.door_lock_records is 'door_app_r2_20270216: the lock''s own records for Door activity. Never a code.';

-- p_records: [{id, at_ms, action, method, code?, name?}] from the door-codes job. code is read only to name a successful keypad entry and is never stored;
-- it is ignored on a wrong code. Safe to run again: a line is added once, and a name found later fills an empty one.
create function public.door_lock_records_put_v1(p_records jsonb, p_property_id uuid default null) returns integer
language plpgsql volatile security definer set search_path = '' as $$
declare v_prop uuid := public.door_lock_property_v1(p_property_id); x jsonb; v_at timestamptz; v_action text; v_method text; v_code text;
  v_who text; v_stay text; v_user uuid; v_n integer := 0;
begin
  if v_prop is null or jsonb_typeof(p_records) is distinct from 'array' then return 0; end if;
  delete from public.door_lock_records r where r.property_id = v_prop and r.at < now() - interval '90 days';
  for x in select * from jsonb_array_elements(p_records) limit 300 loop
    continue when coalesce(x ->> 'id', '') !~ '^[0-9]{10,15}-[0-9]{1,3}-[01]$' or coalesce(x ->> 'at_ms', '') !~ '^[0-9]{10,15}$'
      or coalesce(x ->> 'action', '') not in ('open', 'close', 'failed')
      or coalesce(x ->> 'method', '') not in ('passcode', 'app', 'gateway', 'card', 'fingerprint', 'key', 'inside', 'auto', 'remote', 'other');
    v_at := to_timestamp((x ->> 'at_ms')::bigint / 1000.0); v_action := x ->> 'action'; v_method := x ->> 'method';
    continue when v_at < now() - interval '90 days' or v_at > now() + interval '1 day';
    v_who := null; v_stay := null; v_user := null;
    v_code := case when v_action = 'open' and v_method = 'passcode' and x ->> 'code' ~ '^[0-9]{4,9}$' then x ->> 'code' end;
    if v_code is not null then
      select d.stay_uid into v_stay from public.door_codes d
       where d.property_id = v_prop and d.code = v_code and v_at between d.valid_from - interval '1 hour' and d.valid_to + interval '1 hour'
       order by d.set_at desc limit 1;
      if v_stay is null then
        select c.stay_uid into v_stay from public.door_lock_codes c where c.property_id = v_prop and c.digits = v_code and c.gone_at is null limit 1;
      end if;
      if v_stay is not null then
        select s.first_name into v_who from public.door_code_stay_v1(v_prop, v_stay) s;
      else -- a house code: its name on the lock, never a run of digits
        v_who := nullif(left(btrim(regexp_replace(coalesce(x ->> 'name', ''), '[0-9]{4,}', '', 'g')), 60), '');
      end if;
    elsif v_action <> 'failed' and v_method = 'gateway' then -- an API press from the Staff app, matched by time
      select l.user_id, left(public.entry_person_name(l.user_id), 60) into v_user, v_who from public.entry_unlock_log l
       where l.result = case v_action when 'open' then 'opened' else 'locked' end and l.reason = case v_action when 'open' then 'opened' else 'locked' end
         and l.started_at between v_at - interval '2 minutes' and v_at + interval '2 minutes'
       order by abs(extract(epoch from l.started_at - v_at)) limit 1;
    end if;
    insert into public.door_lock_records as r (property_id, record_id, at, action, method, who, stay_uid, user_id)
    values (v_prop, x ->> 'id', v_at, v_action, v_method, v_who, v_stay, v_user)
    on conflict (property_id, record_id) do update set who = excluded.who, stay_uid = coalesce(r.stay_uid, excluded.stay_uid), user_id = coalesce(r.user_id, excluded.user_id)
      where r.who is null and excluded.who is not null;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

-- 4. Door sensor lines (D-499): the base of Door activity, kept 90 days.
create table public.door_sensor_lines (
  id          bigint generated always as identity primary key,
  property_id uuid not null references public.properties(id) on delete cascade,
  door        text not null check (door in ('main', 'gate')),
  action      text not null check (action in ('open', 'close')),
  at          timestamptz not null,
  unique (property_id, door, action, at)
);
alter table public.door_sensor_lines enable row level security;
revoke all on public.door_sensor_lines from public, anon, authenticated, service_role;
comment on table public.door_sensor_lines is 'door_app_r2_20270216: open and close times of the main door and gate sensors, from the unit report.';

create or replace function public.unit_sync_v1(p_status jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_pid uuid; v_now timestamptz := now(); s record; k record; v_rdy timestamptz; v_block timestamptz; v_store jsonb;
        v_key text := nullif(current_setting('request.headers', true), '')::jsonb->>'x-unit-key';
begin
  if v_key is null or char_length(v_key) not between 40 and 200 then raise exception 'not_authorized' using errcode = '42501'; end if;
  select l.property_id into v_pid from public.unit_link l where l.key_sha256 = encode(sha256(convert_to(v_key, 'UTF8')), 'hex');
  if v_pid is null then raise exception 'not_authorized' using errcode = '42501'; end if;
  if p_status is null or jsonb_typeof(p_status) <> 'object' or octet_length(p_status::text) > 8000 then raise exception 'bad_status' using errcode = '22023'; end if;
  -- o and c (last open and close of each door) become lines for Door activity only. They are not stored in the report, so no screen gets them.
  v_store := case when jsonb_typeof(p_status->'doors') = 'object' then p_status || jsonb_build_object('doors', (select coalesce(jsonb_object_agg(d.key,
    case when jsonb_typeof(d.value) = 'object' then d.value - 'o' - 'c' else d.value end), '{}') from jsonb_each(p_status->'doors') d)) else p_status end;
  insert into public.unit_status as u (property_id, at, status) values (v_pid, v_now, v_store)
    on conflict (property_id) do update set at = excluded.at, status = excluded.status;
  begin -- D-499: a line when a time is new. 0, the future and older than 24 hours are ignored. Whatever fails here, the report goes through.
    delete from public.door_sensor_lines x where x.property_id = v_pid and x.at < v_now - interval '90 days';
    insert into public.door_sensor_lines (property_id, door, action, at)
    select v_pid, d.door, a.action, to_timestamp(n.t)
      from (values ('main'), ('gate')) d(door) cross join (values ('open', 'o'), ('close', 'c')) a(action, k)
      cross join lateral (select substring(p_status #>> array['doors', d.door, a.k] from '^[0-9]{1,12}$')::bigint t) n
     where n.t > 0 and to_timestamp(n.t) between v_now - interval '24 hours' and v_now + interval '1 minute'
    on conflict do nothing;
  exception when others then null;
  end;
  select * into s from public.unit_stay_times_v1(v_pid, v_now);
  select * into k from public.unit_planned_cut_v1(v_pid, v_now);
  -- ready = the same answer the door code uses: the room ready mark or the cleaning report, for the next stay, else for this one
  v_rdy := coalesce((select x.ready_at from public.door_code_ready_v1(v_pid, s.next_uid) x), (select x.ready_at from public.door_code_ready_v1(v_pid, s.uid) x));
  -- a block inside a confirmed stay is not a block (Airbnb also blocks the nights of a direct booking)
  if s.ci is null or v_now >= s.co then
  select max((c.checkout_date + public._stay_house_time_v1('out')) at time zone 'Asia/Manila') into v_block from public.calendar_events c
   where c.property_id = v_pid and c.status = 'blocked' and (c.checkin_date + public._stay_house_time_v1('in')) at time zone 'Asia/Manila' <= v_now
     and (c.checkout_date + public._stay_house_time_v1('out')) at time zone 'Asia/Manila' > v_now;
  end if;
  return jsonb_build_object('as_of', extract(epoch from v_now)::bigint,
    'ci', coalesce(extract(epoch from s.ci)::bigint, 0), 'co', coalesce(extract(epoch from s.co)::bigint, 0), 'nx', coalesce(extract(epoch from s.nx)::bigint, 0),
    'rdy', coalesce(extract(epoch from v_rdy)::bigint, 0), 'block', coalesce(extract(epoch from v_block)::bigint, 0),
    'cut_from', coalesce(extract(epoch from k.cut_from)::bigint, 0), 'cut_to', coalesce(extract(epoch from k.cut_to)::bigint, 0),
    'entry_staff', 0) -- shortcut: the lock says "passcode", not whose. Fill it when the lock read tells staff from guest.
    || (select jsonb_build_object(
          'way', coalesce(max(extract(epoch from t.at)::bigint) filter (where t.kind = 'way'), 0),
          'not_guest', coalesce(max(extract(epoch from t.at)::bigint) filter (where t.kind = 'not_guest'), 0),
          'empty', coalesce(max(extract(epoch from t.at)::bigint) filter (where t.kind = 'left'), 0))
          from public.unit_taps t where t.property_id = v_pid and t.undone_at is null and t.at < v_now - interval '12 seconds' and t.at > v_now - interval '40 days');
end $$;

-- Owner and admin only. The base is the door sensor lines. A lock opening from 3 minutes before to 1 minute after a main door opening adds who and
-- method to that line (one record, one line). Other lock records are their own lines (door null). Also whether the gateway is online, and the last read.
create function public.staff_door_activity_v1(p_limit integer default 5) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_prop uuid := public.door_lock_property_v1(null);
begin
  if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin') or v_prop is null
     or not public.current_staff_authorized('read_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  return jsonb_build_object('ok', true,
    'rows', coalesce((
      with s as (select x.id, x.at, x.door, x.action from public.door_sensor_lines x where x.property_id = v_prop and x.at >= now() - interval '90 days'),
      r as (select x.id, x.at, x.action, x.method, x.who from public.door_lock_records x where x.property_id = v_prop and x.at >= now() - interval '90 days'),
      near as (select distinct on (r.id) r.id as rid, s.id as sid, abs(extract(epoch from s.at - r.at)) as gap from r join s
                  on s.door = 'main' and s.action = 'open' and r.action = 'open' and r.at between s.at - interval '3 minutes' and s.at + interval '1 minute'
                order by r.id, abs(extract(epoch from s.at - r.at))),
      j as (select distinct on (sid) sid, rid from near order by sid, gap, rid),
      t as (select s.at, s.action, r.method, r.who, s.door, s.id from s left join j on j.sid = s.id left join r on r.id = j.rid
            union all
            select r.at, r.action, r.method, r.who, null, r.id from r where not exists (select 1 from j where j.rid = r.id))
      select jsonb_agg(jsonb_build_object('at', n.at, 'door', n.door, 'action', n.action, 'method', n.method, 'who', n.who) order by n.at desc, n.id desc)
        from (select * from t order by t.at desc, t.id desc limit least(greatest(coalesce(p_limit, 5), 1), 200)) n), '[]'::jsonb),
    'gateway_online', (select x.gateway_online from public.door_lock_status x where x.property_id = v_prop),
    'read_at', (select x.entry_read_at from public.door_lock_status x where x.property_id = v_prop));
end $$;

-- 5. "Did the door code open the door?" p_said null reads; 'yes' or 'no' writes event tested {how: said}. tested_at is never set here: that is the lock's proof,
-- and proof_at (the lock saw this stay's code used) wins over any answer. Owner and admin any stay; a cleaner today's arrival or the next one.
create function public.staff_door_code_tested_said_v1(p_stay_uid text, p_said text default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; v_today date := public.manila_today(); v_proof timestamptz; v_said text; v_said_at timestamptz; v_from timestamptz;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage and c.role <> 'cleaner' then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_said is not null and p_said not in ('yes', 'no') then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  if not c.manage and not exists (
       select 1 from public.calendar_events e where e.property_id = c.property_id and e.uid = p_stay_uid and e.status = 'confirmed'
         and (e.checkin_date = v_today or e.checkin_date = (select min(n.checkin_date) from public.calendar_events n
                where n.property_id = c.property_id and n.status = 'confirmed' and n.checkin_date >= v_today))) then
    return jsonb_build_object('ok', false, 'reason', 'not_checkin_day');
  end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', true, 'has_code', false); end if;
  v_from := d.valid_from;
  v_proof := coalesce(d.tested_at,
    (select min(ev.at) from public.door_code_events ev where ev.door_code_id = d.id and ev.kind = 'entry'),
    d.last_used_at,
    (select min(r.at) from public.door_lock_records r where r.property_id = c.property_id and r.stay_uid = p_stay_uid and r.action = 'open'
       and r.at >= d.valid_from - interval '1 hour' and r.at >= d.set_at)); -- not an opening with earlier digits
  -- an answer about earlier digits does not count
  select ev.detail ->> 'said', ev.at into v_said, v_said_at from public.door_code_events ev
   where ev.door_code_id = d.id and ev.kind = 'tested' and ev.detail ->> 'how' = 'said'
     and not exists (select 1 from public.door_code_events z where z.door_code_id = d.id and z.kind = 'changed' and z.id > ev.id)
   order by ev.id desc limit 1;
  if p_said is not null and v_proof is null then
    if v_from > now() then return jsonb_build_object('ok', false, 'reason', 'not_started', 'from', v_from); end if;
    if p_said is distinct from v_said then
      perform public.door_code_event_v1(d.id, 'tested', auth.uid(), jsonb_build_object('how', 'said', 'said', p_said, 'role', c.role));
      v_said := p_said; v_said_at := now();
    end if;
  end if;
  return jsonb_build_object('ok', true, 'has_code', true, 'from', v_from, 'started', v_from <= now(), 'proof_at', v_proof, 'said', v_said, 'said_at', v_said_at,
    'by', case when v_said is not null then (select public.entry_person_name(ev.by_user) from public.door_code_events ev
      where ev.door_code_id = d.id and ev.kind = 'tested' and ev.detail ->> 'how' = 'said' order by ev.id desc limit 1) end);
end $$;

revoke all on function public.door_lock_records_put_v1(jsonb, uuid), public.staff_door_activity_v1(integer), public.staff_door_code_tested_said_v1(text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.door_lock_records_put_v1(jsonb, uuid) to service_role;
grant execute on function public.staff_door_activity_v1(integer), public.staff_door_code_tested_said_v1(text, text) to authenticated;

-- 6. The owner log says which press it was (lock or unlock). Body of 20270121000000 plus 'action'.
create or replace function public.entry_owner_overview_v1(p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.entry_settings s join public.staff_access_profiles p on p.user_id = s.owner_user_id
                  where s.id and s.owner_user_id = p_actor and p.role = 'owner' and p.disabled_at is null) then
    return jsonb_build_object('ok', false, 'reason', 'not_owner');
  end if;
  return jsonb_build_object('ok', true,
    'paused', (select s.paused from public.entry_settings s where s.id),
    'paused_at', (select s.paused_at from public.entry_settings s where s.id),
    'staff_on', (select s.staff_on from public.entry_settings s where s.id),
    'adapter', (select s.adapter from public.entry_settings s where s.id),
    'grants', coalesce((select jsonb_agg(jsonb_build_object('name', public.entry_person_name(g.user_id), 'key_name', g.key_name, 'door', e.label,
                                                            'active', public.entry_role_ok(g.user_id)) order by public.entry_person_name(g.user_id))
                          from public.entry_grants g join public.entry_points e on e.entry_key = g.entry_key where g.revoked_at is null), '[]'::jsonb),
    'door', (select jsonb_build_object('entry_key', e.entry_key, 'label', e.label) from public.entry_points e where e.active order by e.entry_key limit 1),
    -- The registered staff (active, not laundry), each with the key their button uses on the first active door (their grant or their role's default).
    'staff', coalesce((select jsonb_agg(jsonb_build_object('user_id', p.user_id, 'name', public.entry_person_name(p.user_id), 'role', p.role,
                                                           'owner', p.user_id = (select s.owner_user_id from public.entry_settings s where s.id),
                                                           'key_name', (select public.entry_effective_key(p.user_id, e.entry_key) from public.entry_points e
                                                                         where e.active order by e.entry_key limit 1))
                                        order by public.entry_person_name(p.user_id))
                         from public.staff_access_profiles p where p.disabled_at is null and p.role <> 'laundry'), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(x.j order by x.started_at desc) from (
                       select l.started_at, jsonb_build_object('name', public.entry_person_name(l.user_id), 'at', l.started_at, 'result', l.result,
                                                               'reason', l.reason, 'key_name', l.key_name, 'action', l.action) as j
                         from public.entry_unlock_log l order by l.started_at desc limit 30) x), '[]'::jsonb));
end $$;

