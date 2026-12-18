-- Release entry_unlock_20270119: remote door unlock from the Cascade Staff app (database side). Design: Claude Doc "Cascade door unlock: Staff app design".
-- The unlock keys are NOT here. Each lives only as a Supabase secret named TTLOCK_UNLOCK_<KEY>, read by the entry-unlock function alone.
-- No person is named in this file (Lloyd, Dec 18: use roles and the registered staff list, never hard-coded names). A key name is only the
-- lower-case <KEY> part of its secret's name; which registered staff account uses which key is data the owner sets on the Door settings page.
-- This migration holds who may unlock, the add-only log, the pause switch and the try limits. Every function is service_role only: the phone never
-- reads these tables; it calls the entry-unlock edge function, which checks the caller's session and role first.
--   entry_points      the doors (one: front_door)
--   entry_grants      who has a button and which key it uses; set by the owner from the registered staff list (laundry never), history kept
--   entry_settings    one row: paused, the owner who is told about every unlock (the one active owner account), and the lock route (link | ttlock_api)
--   entry_unlock_log  one line per press. Add-only: a line is written 'pending' (or 'refused') by the gate and finished once; no delete, no other update.
-- Limits (gate): one try per 20 s, three per 10 min, and three wrong PINs in 15 min lock that person's button for 15 min. Paused or no grant: refused.
-- No hours limit (Lloyd, Dec 18): a button works at any hour while its person is signed in (the function checks the session on every press).
-- Seeds: the front door and the settings row, whose owner is the one active owner account (by role; none or two leaves it empty with a notice,
-- and the release prechecks stop first). No grant is seeded: the owner gives each registered staff member a key on the Door settings page.
-- No begin/commit here: the apply runner wraps the file in one transaction with its ledger row.

create table public.entry_points (
  entry_key text primary key check (entry_key ~ '^[a-z_]{3,40}$'),
  property_id uuid not null references public.properties(id) on delete cascade,
  label text not null check (char_length(label) between 2 and 60),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.entry_settings (
  id boolean primary key default true check (id),
  paused boolean not null default false,
  paused_at timestamptz,
  paused_by uuid,
  owner_user_id uuid references public.staff_access_profiles(user_id) on delete set null,
  adapter text not null default 'link' check (adapter in ('link', 'ttlock_api')),
  updated_at timestamptz not null default now()
);

create table public.entry_grants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.staff_access_profiles(user_id) on delete cascade,
  entry_key text not null references public.entry_points(entry_key) on delete cascade,
  key_name text not null check (key_name ~ '^[a-z][a-z0-9_]{0,30}$'),
  created_at timestamptz not null default now(),
  granted_by uuid,
  revoked_at timestamptz,
  revoked_by uuid
);
create unique index entry_grants_one_live on public.entry_grants (user_id, entry_key) where revoked_at is null;

create table public.entry_unlock_log (
  id bigint generated always as identity primary key,
  request_id uuid not null unique,
  user_id uuid not null,
  entry_key text not null,
  key_name text check (key_name is null or key_name ~ '^[a-z][a-z0-9_]{0,30}$'),
  result text not null check (result in ('pending', 'opened', 'not_opened', 'wrong_pin', 'no_key', 'refused')),
  reason text check (reason is null or reason ~ '^[a-z_]{2,40}$'),
  started_at timestamptz not null default now(),
  finished_at timestamptz
);
create index entry_unlock_log_user_time on public.entry_unlock_log (user_id, started_at desc);
create index entry_unlock_log_time on public.entry_unlock_log (started_at desc);

-- Add-only: no delete (no role but the table owner holds TRUNCATE), and the only update is a pending line being finished once (who, which door, which key and when it started stay).
create function public.entry_unlock_log_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'entry_unlock_log is add-only' using errcode = '42501'; end if;
  if old.result <> 'pending' or new.result = 'pending'
     or new.id <> old.id or new.request_id <> old.request_id or new.user_id <> old.user_id or new.entry_key <> old.entry_key
     or new.key_name is distinct from old.key_name or new.started_at <> old.started_at then
    raise exception 'entry_unlock_log is add-only' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger entry_unlock_log_no_edit before update or delete on public.entry_unlock_log for each row execute function public.entry_unlock_log_guard();

alter table public.entry_points enable row level security;
alter table public.entry_settings enable row level security;
alter table public.entry_grants enable row level security;
alter table public.entry_unlock_log enable row level security;
revoke all on public.entry_points, public.entry_settings, public.entry_grants, public.entry_unlock_log from public, anon, authenticated, service_role;
grant select on public.entry_points, public.entry_settings, public.entry_grants, public.entry_unlock_log to service_role;
revoke all on function public.entry_unlock_log_guard() from public, anon, authenticated, service_role;

-- The name a person sees (same rule as staff_signin_list_v1).
create function public.entry_person_name(p_user_id uuid) returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), ''),
                  initcap(replace(split_part(u.email, '@', 1), '.', ' ')), 'Staff')
    from auth.users u where u.id = p_user_id
$$;

-- A person may hold a button only while their account is active and their role is not laundry.
create function public.entry_role_ok(p_user_id uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_access_profiles p where p.user_id = p_user_id and p.disabled_at is null and p.role <> 'laundry')
$$;

-- What the Staff app shows this person: their buttons (no key), whether unlocks are paused, and whether they are the owner of the settings page.
create function public.entry_my_buttons_v1(p_user_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'buttons', coalesce((select jsonb_agg(jsonb_build_object('entry_key', e.entry_key, 'label', e.label) order by e.entry_key)
                           from public.entry_grants g join public.entry_points e on e.entry_key = g.entry_key and e.active
                          where g.user_id = p_user_id and g.revoked_at is null and public.entry_role_ok(p_user_id)), '[]'::jsonb),
    'paused', coalesce((select s.paused from public.entry_settings s where s.id), true),
    'owner_name', (select public.entry_person_name(s.owner_user_id) from public.entry_settings s where s.id),
    'owner', coalesce((select s.owner_user_id = p_user_id from public.entry_settings s where s.id), false)
           and exists (select 1 from public.staff_access_profiles p where p.user_id = p_user_id and p.role = 'owner' and p.disabled_at is null))
$$;

-- The gate: every press goes through here before any PIN check or lock call. One person at a time (advisory lock), so two fast taps cannot both pass.
create function public.entry_unlock_gate_v1(p_user_id uuid, p_entry_key text, p_request_id uuid) returns jsonb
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

-- Finishing a pending line, once. Returns the wrong-PIN count in the last 15 min, so the function can tell the owner when a button locks.
create function public.entry_unlock_finish_v1(p_request_id uuid, p_result text, p_reason text default null) returns jsonb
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

-- The owner's Door settings page: the registered staff and their keys, the last 30 presses, and the pause state. Only the settings owner (an active owner account) gets an answer.
create function public.entry_owner_overview_v1(p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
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

-- Pause or resume every unlock. Only the settings owner.
create function public.entry_set_paused_v1(p_actor uuid, p_paused boolean) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_paused is null then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  update public.entry_settings s set paused = p_paused, paused_at = case when p_paused then now() else null end,
         paused_by = p_actor, updated_at = now()
   where s.id and s.owner_user_id = p_actor
     and exists (select 1 from public.staff_access_profiles p where p.user_id = p_actor and p.role = 'owner' and p.disabled_at is null);
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_owner'); end if;
  return jsonb_build_object('ok', true, 'paused', p_paused);
end $$;

-- Give a registered staff member a key for a door, change it, or take it away (p_key_name null). Only the settings owner. Laundry and disabled
-- accounts are refused. The old grant is revoked (kept, with who and when), never deleted. Which key names exist is the function's check: it only
-- passes a name that has a TTLOCK_UNLOCK_<KEY> secret.
create function public.entry_set_grant_v1(p_actor uuid, p_user_id uuid, p_entry_key text, p_key_name text) returns jsonb language plpgsql security definer set search_path = '' as $$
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

revoke all on function public.entry_person_name(uuid), public.entry_role_ok(uuid), public.entry_my_buttons_v1(uuid),
  public.entry_unlock_gate_v1(uuid, text, uuid), public.entry_unlock_finish_v1(uuid, text, text), public.entry_owner_overview_v1(uuid),
  public.entry_set_paused_v1(uuid, boolean), public.entry_set_grant_v1(uuid, uuid, text, text) from public, anon, authenticated;
grant execute on function public.entry_my_buttons_v1(uuid), public.entry_unlock_gate_v1(uuid, text, uuid), public.entry_unlock_finish_v1(uuid, text, text),
  public.entry_owner_overview_v1(uuid), public.entry_set_paused_v1(uuid, boolean), public.entry_set_grant_v1(uuid, uuid, text, text) to service_role;

-- Seeds.
insert into public.entry_points (entry_key, property_id, label)
select 'front_door', p.id, 'Cascade front door' from public.properties p where p.is_active order by p.id limit 1
on conflict (entry_key) do nothing;
insert into public.entry_settings (id) values (true) on conflict (id) do nothing;

do $$
declare v_ids uuid[];
begin
  select array_agg(p.user_id) into v_ids from public.staff_access_profiles p where p.role = 'owner' and p.disabled_at is null;
  if coalesce(array_length(v_ids, 1), 0) <> 1 then
    raise notice 'entry_unlock seed: % active owner accounts, settings owner left empty', coalesce(array_length(v_ids, 1), 0);
    return;
  end if;
  update public.entry_settings set owner_user_id = v_ids[1], updated_at = now() where id and owner_user_id is null;
end $$;

comment on table public.entry_unlock_log is 'entry_unlock_20270119: one line per Staff app unlock press. Add-only (trigger). No key, PIN or link is ever stored.';
