-- Rollback of 20270216000000_door_app_r2.sql. Redeploy the earlier entry-unlock and door-codes functions FIRST (the new entry-unlock sends p_action for a lock).
-- The log's action column and its wider checks stay: the log is add-only and may hold lock lines. run-sql-on-host.sh does NOT wrap a file: own begin/commit.
begin;
drop function if exists public.staff_door_code_tested_said_v1(text, text);
drop function if exists public.staff_door_activity_v1(integer);
drop function if exists public.door_lock_records_put_v1(jsonb, uuid);
drop table if exists public.door_lock_records;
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
commit;
