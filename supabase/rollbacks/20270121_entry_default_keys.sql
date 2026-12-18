-- Rollback for release entry_default_keys_20270121 (supabase/migrations/20270121000000_entry_default_keys.sql).
-- Puts back the four entry_unlock_20270119 functions as they were (no default keys, no staff switch), then drops what this release added: the staff
-- switch columns, entry_default_keys, entry_set_staff_v1 and the three helpers. Grants made on the Door settings page and the press log stay.
-- Roll the Staff app and the entry-unlock function back first. One transaction: a refusal changes nothing.
begin;
do $r$
begin
  if to_regclass('public.entry_default_keys') is null then
    raise exception using errcode = '55000', message = 'entry_default_keys rollback: entry_default_keys is missing, so the release is not applied here (nothing to roll back)';
  end if;
end $r$;
create or replace function public.entry_my_buttons_v1(p_user_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'buttons', coalesce((select jsonb_agg(jsonb_build_object('entry_key', e.entry_key, 'label', e.label) order by e.entry_key)
                           from public.entry_grants g join public.entry_points e on e.entry_key = g.entry_key and e.active
                          where g.user_id = p_user_id and g.revoked_at is null and public.entry_role_ok(p_user_id)), '[]'::jsonb),
    'paused', coalesce((select s.paused from public.entry_settings s where s.id), true),
    'owner_name', (select public.entry_person_name(s.owner_user_id) from public.entry_settings s where s.id),
    'owner', coalesce((select s.owner_user_id = p_user_id from public.entry_settings s where s.id), false)
           and exists (select 1 from public.staff_access_profiles p where p.user_id = p_user_id and p.role = 'owner' and p.disabled_at is null))
$$;

create or replace function public.entry_unlock_gate_v1(p_user_id uuid, p_entry_key text, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_key text; v_paused boolean; v_adapter text; v_owner uuid; v_reason text; v_n20 int; v_n10 int; v_wrong int;
begin
  if p_user_id is null or p_entry_key is null or p_request_id is null then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  perform pg_advisory_xact_lock(hashtextextended('entry_unlock:' || p_user_id::text, 0));
  if exists (select 1 from public.entry_unlock_log l where l.request_id = p_request_id) then return jsonb_build_object('ok', false, 'reason', 'duplicate'); end if;
  select g.key_name into v_key from public.entry_grants g join public.entry_points e on e.entry_key = g.entry_key and e.active
   where g.user_id = p_user_id and g.entry_key = p_entry_key and g.revoked_at is null;
  select s.paused, s.adapter, s.owner_user_id into v_paused, v_adapter, v_owner from public.entry_settings s where s.id;
  -- A wrong PIN has its own limit (3 in 15 minutes), so a typo can be tried again at once; the 20 s and 10 min limits count presses that got past the PIN.
  select count(*) filter (where l.result <> 'wrong_pin' and l.started_at > now() - interval '20 seconds'),
         count(*) filter (where l.result <> 'wrong_pin' and l.started_at > now() - interval '10 minutes'),
         count(*) filter (where l.result = 'wrong_pin' and l.started_at > now() - interval '15 minutes')
    into v_n20, v_n10, v_wrong
    from public.entry_unlock_log l where l.user_id = p_user_id and l.result <> 'refused' and l.started_at > now() - interval '15 minutes';
  v_reason := case
    when not public.entry_role_ok(p_user_id) then 'not_allowed'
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

create or replace function public.entry_owner_overview_v1(p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.entry_settings s join public.staff_access_profiles p on p.user_id = s.owner_user_id
                  where s.id and s.owner_user_id = p_actor and p.role = 'owner' and p.disabled_at is null) then
    return jsonb_build_object('ok', false, 'reason', 'not_owner');
  end if;
  return jsonb_build_object('ok', true,
    'paused', (select s.paused from public.entry_settings s where s.id),
    'paused_at', (select s.paused_at from public.entry_settings s where s.id),
    'adapter', (select s.adapter from public.entry_settings s where s.id),
    'grants', coalesce((select jsonb_agg(jsonb_build_object('name', public.entry_person_name(g.user_id), 'key_name', g.key_name, 'door', e.label,
                                                            'active', public.entry_role_ok(g.user_id)) order by public.entry_person_name(g.user_id))
                          from public.entry_grants g join public.entry_points e on e.entry_key = g.entry_key where g.revoked_at is null), '[]'::jsonb),
    'door', (select jsonb_build_object('entry_key', e.entry_key, 'label', e.label) from public.entry_points e where e.active order by e.entry_key limit 1),
    -- The registered staff (active, not laundry), each with the key their live grant on that door uses (null: no button). Read fresh on every
    -- open, so a new or renamed account shows at once and nobody is named in code.
    'staff', coalesce((select jsonb_agg(jsonb_build_object('user_id', p.user_id, 'name', public.entry_person_name(p.user_id), 'role', p.role,
                                                           'owner', p.user_id = (select s.owner_user_id from public.entry_settings s where s.id),
                                                           'key_name', (select g.key_name from public.entry_grants g join public.entry_points e on e.entry_key = g.entry_key and e.active
                                                                         where g.user_id = p.user_id and g.revoked_at is null order by e.entry_key limit 1))
                                        order by public.entry_person_name(p.user_id))
                         from public.staff_access_profiles p where p.disabled_at is null and p.role <> 'laundry'), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(x.j order by x.started_at desc) from (
                       select l.started_at, jsonb_build_object('name', public.entry_person_name(l.user_id), 'at', l.started_at, 'result', l.result,
                                                               'reason', l.reason, 'key_name', l.key_name) as j
                         from public.entry_unlock_log l order by l.started_at desc limit 30) x), '[]'::jsonb));
end $$;

create or replace function public.entry_set_grant_v1(p_actor uuid, p_user_id uuid, p_entry_key text, p_key_name text) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_user_id is null or p_entry_key is null or (p_key_name is not null and p_key_name !~ '^[a-z][a-z0-9_]{0,30}$') then
    return jsonb_build_object('ok', false, 'reason', 'bad_request');
  end if;
  if not exists (select 1 from public.entry_settings s join public.staff_access_profiles p on p.user_id = s.owner_user_id
                  where s.id and s.owner_user_id = p_actor and p.role = 'owner' and p.disabled_at is null) then
    return jsonb_build_object('ok', false, 'reason', 'not_owner');
  end if;
  if not exists (select 1 from public.entry_points e where e.entry_key = p_entry_key and e.active) then
    return jsonb_build_object('ok', false, 'reason', 'no_door');
  end if;
  if p_key_name is not null and not public.entry_role_ok(p_user_id) then
    return jsonb_build_object('ok', false, 'reason', 'not_allowed');
  end if;
  perform pg_advisory_xact_lock(hashtext('entry_grant:' || p_user_id::text || ':' || p_entry_key));
  if p_key_name is not null and exists (select 1 from public.entry_grants g where g.user_id = p_user_id and g.entry_key = p_entry_key
                                         and g.revoked_at is null and g.key_name = p_key_name) then
    return jsonb_build_object('ok', true, 'key_name', p_key_name);
  end if;
  update public.entry_grants g set revoked_at = now(), revoked_by = p_actor
   where g.user_id = p_user_id and g.entry_key = p_entry_key and g.revoked_at is null;
  if p_key_name is not null then
    insert into public.entry_grants (user_id, entry_key, key_name, granted_by) values (p_user_id, p_entry_key, p_key_name, p_actor);
  end if;
  return jsonb_build_object('ok', true, 'key_name', p_key_name);
end $$;

drop function public.entry_set_staff_v1(uuid, boolean);
drop function public.entry_staff_ok(uuid);
drop function public.entry_effective_key(uuid, text);
drop function public.entry_is_manager(uuid);
drop table public.entry_default_keys;
alter table public.entry_settings drop column staff_on, drop column staff_changed_at, drop column staff_changed_by;
do $r$
begin
  if to_regclass('public.entry_default_keys') is not null or to_regprocedure('public.entry_set_staff_v1(uuid,boolean)') is not null
     or to_regprocedure('public.entry_unlock_gate_v1(uuid,text,uuid)') is null then
    raise exception using errcode = '55000', message = 'entry_default_keys rollback: the database is not back to entry_unlock_20270119';
  end if;
end $r$;
commit;
