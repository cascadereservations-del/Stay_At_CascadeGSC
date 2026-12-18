-- Release entry_default_keys_20270121: the door works out of the box, and owner or admin can switch staff door access off at any time.
-- Lloyd, Dec 18 17:33: the door must not stay hidden until someone gives a key; Honey's staff account has it by default. Dec 18 17:34: "add a toggle
-- that admin, and owners account can disable the staff feature anytime". Earlier (Dec 18 10:15): Honey uses the honey key, Marifel uses the Lloyd key,
-- and every unlock alerts Lloyd (unchanged: the gate, PIN and alert are the entry-unlock function's, as before).
-- No person is named here (roles, never names): entry_default_keys maps a role to a key name, where a key name is only the lower-case <KEY> part of a
-- TTLOCK_UNLOCK_<KEY> secret. cleaner -> honey; owner and admin -> lloyd. Laundry never has a key (entry_role_ok), so it has no row.
-- How a person's key is found (entry_effective_key): their live grant from the Door settings page, else their role's default key, unless the owner
--   has ever set a key for them on that door (a grant row exists, live or taken away): then the owner's choice stands, so "no key" sticks.
-- Staff door access (entry_settings.staff_on, default on): when off, only owner and admin accounts keep their button; everyone else sees none and the
--   gate refuses with reason staff_off. Owner or admin may switch it, any time (entry_set_staff_v1); the function asks for the PIN to switch it back on.
-- The pause switch (all unlocks) stays the settings owner's, as before.
-- No begin/commit here: the apply runner wraps the file in one transaction with its ledger row.

alter table public.entry_settings
  add column staff_on boolean not null default true,
  add column staff_changed_at timestamptz,
  add column staff_changed_by uuid;

create table public.entry_default_keys (
  role text primary key check (role in ('owner', 'admin', 'finance', 'inspector', 'cleaner', 'maintenance')),
  key_name text not null check (key_name ~ '^[a-z][a-z0-9_]{0,30}$'),
  updated_at timestamptz not null default now()
);
alter table public.entry_default_keys enable row level security;
revoke all on table public.entry_default_keys from public, anon, authenticated;
grant select on table public.entry_default_keys to service_role;

-- Owner and admin accounts (active) manage the door: they keep their button when staff access is off and may switch it.
create function public.entry_is_manager(p_user_id uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_access_profiles p where p.user_id = p_user_id and p.disabled_at is null and p.role in ('owner', 'admin'))
$$;

-- The key this person's button uses on this door, or null (no button).
create function public.entry_effective_key(p_user_id uuid, p_entry_key text) returns text language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select g.key_name from public.entry_grants g where g.user_id = p_user_id and g.entry_key = p_entry_key and g.revoked_at is null),
    (select d.key_name from public.staff_access_profiles p join public.entry_default_keys d on d.role = p.role
      where p.user_id = p_user_id and p.disabled_at is null
        and not exists (select 1 from public.entry_grants g where g.user_id = p_user_id and g.entry_key = p_entry_key)))
$$;

-- Staff door access: on, or this person is owner/admin.
create function public.entry_staff_ok(p_user_id uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select s.staff_on from public.entry_settings s where s.id), true) or public.entry_is_manager(p_user_id)
$$;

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
                                                               'reason', l.reason, 'key_name', l.key_name) as j
                         from public.entry_unlock_log l order by l.started_at desc limit 30) x), '[]'::jsonb));
end $$;

-- Give, change or take away a key (p_key_name null). As before, plus: taking away a key someone only had by default records the owner's choice
-- (a grant row made and taken away at once), so the default does not come back.
create or replace function public.entry_set_grant_v1(p_actor uuid, p_user_id uuid, p_entry_key text, p_key_name text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_default text;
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
  if p_key_name is null and not exists (select 1 from public.entry_grants g where g.user_id = p_user_id and g.entry_key = p_entry_key) then
    v_default := public.entry_effective_key(p_user_id, p_entry_key);
    if v_default is not null then
      insert into public.entry_grants (user_id, entry_key, key_name, granted_by, revoked_at, revoked_by)
      values (p_user_id, p_entry_key, v_default, p_actor, now(), p_actor);
    end if;
    return jsonb_build_object('ok', true, 'key_name', null);
  end if;
  update public.entry_grants g set revoked_at = now(), revoked_by = p_actor
   where g.user_id = p_user_id and g.entry_key = p_entry_key and g.revoked_at is null;
  if p_key_name is not null then
    insert into public.entry_grants (user_id, entry_key, key_name, granted_by) values (p_user_id, p_entry_key, p_key_name, p_actor);
  end if;
  return jsonb_build_object('ok', true, 'key_name', p_key_name);
end $$;

-- Staff door access on or off. Any active owner or admin account, any time.
create function public.entry_set_staff_v1(p_actor uuid, p_on boolean) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_actor is null or p_on is null then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  if not public.entry_is_manager(p_actor) then return jsonb_build_object('ok', false, 'reason', 'not_manager'); end if;
  update public.entry_settings s set staff_on = p_on, staff_changed_at = now(), staff_changed_by = p_actor, updated_at = now() where s.id;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_settings'); end if;
  return jsonb_build_object('ok', true, 'staff_on', p_on);
end $$;

revoke all on function public.entry_is_manager(uuid), public.entry_effective_key(uuid, text), public.entry_staff_ok(uuid),
  public.entry_set_staff_v1(uuid, boolean) from public, anon, authenticated;
grant execute on function public.entry_set_staff_v1(uuid, boolean) to service_role;

-- Seeds: the role defaults (Lloyd's mapping, as data).
insert into public.entry_default_keys (role, key_name) values ('cleaner', 'honey'), ('owner', 'lloyd'), ('admin', 'lloyd')
on conflict (role) do nothing;

comment on table public.entry_default_keys is 'entry_default_keys_20270121: the key a role gets by default (a TTLOCK_UNLOCK_<KEY> secret name part). A grant set on the Door settings page overrides it.';
