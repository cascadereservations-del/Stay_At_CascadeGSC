-- Rollback of 20270216000000_door_app_r2.sql. Redeploy the earlier entry-unlock and door-codes functions FIRST (the new entry-unlock sends p_action for a lock).
-- The log's action column and its wider checks stay: the log is add-only and may hold lock lines. run-sql-on-host.sh does NOT wrap a file: own begin/commit.
begin;
drop function if exists public.staff_door_code_tested_said_v1(text, text);
drop function if exists public.staff_door_activity_v1(integer);
drop function if exists public.door_lock_records_put_v1(jsonb, uuid);
drop table if exists public.door_lock_records;
-- unit_sync_v1 as in 20270210000000, then its new table goes
create or replace function public.unit_sync_v1(p_status jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_pid uuid; v_now timestamptz := now(); s record; k record; v_rdy timestamptz; v_block timestamptz;
        v_key text := nullif(current_setting('request.headers', true), '')::jsonb->>'x-unit-key';
begin
  if v_key is null or char_length(v_key) not between 40 and 200 then raise exception 'not_authorized' using errcode = '42501'; end if;
  select l.property_id into v_pid from public.unit_link l where l.key_sha256 = encode(sha256(convert_to(v_key, 'UTF8')), 'hex');
  if v_pid is null then raise exception 'not_authorized' using errcode = '42501'; end if;
  if p_status is null or jsonb_typeof(p_status) <> 'object' or octet_length(p_status::text) > 8000 then raise exception 'bad_status' using errcode = '22023'; end if;
  insert into public.unit_status as u (property_id, at, status) values (v_pid, v_now, p_status)
    on conflict (property_id) do update set at = excluded.at, status = excluded.status;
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
drop table if exists public.door_sensor_lines;
drop function if exists public.entry_unlock_gate_v1(uuid, text, uuid, text);
create or replace function public.entry_unlock_gate_v1(p_user_id uuid, p_entry_key text, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_key text; v_paused boolean; v_adapter text; v_owner uuid; v_reason text; v_n20 int; v_n10 int; v_wrong int;
begin
  if p_user_id is null or p_entry_key is null or p_request_id is null then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  perform pg_advisory_xact_lock(hashtextextended('entry_unlock:' || p_user_id::text, 0));
  if exists (select 1 from public.entry_unlock_log l where l.request_id = p_request_id) then return jsonb_build_object('ok', false, 'reason', 'duplicate'); end if;
  select public.entry_effective_key(p_user_id, e.entry_key) into v_key from public.entry_points e where e.entry_key = p_entry_key and e.active;
  select s.paused, s.adapter, s.owner_user_id into v_paused, v_adapter, v_owner from public.entry_settings s where s.id;
  select count(*) filter (where l.result <> 'wrong_pin' and l.started_at > now() - interval '20 seconds'),
         count(*) filter (where l.result <> 'wrong_pin' and l.started_at > now() - interval '10 minutes'),
         count(*) filter (where l.result = 'wrong_pin' and l.started_at > now() - interval '15 minutes')
    into v_n20, v_n10, v_wrong
    from public.entry_unlock_log l where l.user_id = p_user_id and l.result <> 'refused' and l.started_at > now() - interval '15 minutes';
  v_reason := case
    when not public.entry_role_ok(p_user_id) then 'not_allowed'
    when not public.entry_staff_ok(p_user_id) then 'staff_off'
    when v_key is null then 'no_grant'
    when v_paused is null or v_paused then 'paused'
    when v_wrong >= 3 then 'locked'
    when v_n20 >= 1 then 'too_soon'
    when v_n10 >= 3 then 'too_many'
    else null end;
  insert into public.entry_unlock_log (request_id, user_id, entry_key, key_name, result, reason, finished_at)
  values (p_request_id, p_user_id, p_entry_key, v_key, case when v_reason is null then 'pending' else 'refused' end, v_reason,
          case when v_reason is null then null else now() end);
  if v_reason is not null then return jsonb_build_object('ok', false, 'reason', v_reason); end if;
  return jsonb_build_object('ok', true, 'key_name', v_key, 'adapter', v_adapter, 'owner_user_id', v_owner, 'name', public.entry_person_name(p_user_id));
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
    'owner_name', (select public.entry_person_name(s.owner_user_id) from public.entry_settings s where s.id),
    'owner', coalesce((select s.owner_user_id = p_user_id from public.entry_settings s where s.id), false)
           and exists (select 1 from public.staff_access_profiles p where p.user_id = p_user_id and p.role = 'owner' and p.disabled_at is null))
$$;
create or replace function public.entry_unlock_finish_v1(p_request_id uuid, p_result text, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_user uuid; v_wrong int;
begin
  if p_result not in ('opened', 'not_opened', 'wrong_pin', 'no_key') then return jsonb_build_object('ok', false, 'reason', 'bad_result'); end if;
  update public.entry_unlock_log set result = p_result, reason = p_reason, finished_at = now()
   where request_id = p_request_id and result = 'pending' returning user_id into v_user;
  if v_user is null then return jsonb_build_object('ok', false, 'reason', 'not_pending'); end if;
  select count(*) into v_wrong from public.entry_unlock_log l where l.user_id = v_user and l.result = 'wrong_pin' and l.started_at > now() - interval '15 minutes';
  return jsonb_build_object('ok', true, 'wrong_15m', v_wrong);
end $$;
revoke all on function public.entry_unlock_gate_v1(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.entry_unlock_gate_v1(uuid, text, uuid) to service_role;
drop function if exists public.entry_api_ok(uuid);
alter table public.entry_settings drop column if exists api_roles;
delete from supabase_migrations.schema_migrations where version = '20270216000000';
-- entry_owner_overview_v1: the body of 20270121000000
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
                         from public.staff_access_profiles p where p.disabled_at is null and p.role not in ('supplies', 'laundry')), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(x.j order by x.started_at desc) from (
                       select l.started_at, jsonb_build_object('name', public.entry_person_name(l.user_id), 'at', l.started_at, 'result', l.result,
                                                               'reason', l.reason, 'key_name', l.key_name) as j
                         from public.entry_unlock_log l order by l.started_at desc limit 30) x), '[]'::jsonb));
end $$;


commit;
