-- Release entry_unlock_20270118: remote door unlock from the Cascade Staff app (database side). Design: Claude Doc "Cascade door unlock: Staff app design".
-- The unlock keys are NOT here. They live only as Supabase secrets (TTLOCK_UNLOCK_LLOYD, TTLOCK_UNLOCK_HONEY), read by the entry-unlock function alone.
-- This migration holds who may unlock, the add-only log, the pause switch and the try limits. Every function is service_role only: the phone never
-- reads these tables; it calls the entry-unlock edge function, which checks the caller's session and role first.
--   entry_points      the doors (one: front_door)
--   entry_grants      who has a button and which key it uses (lloyd | honey). Marifel uses Lloyd's key (Lloyd, Dec 18).
--   entry_settings    one row: paused, the owner who is told about every unlock (Lloyd), and which way the server opens the lock (link | ttlock_api)
--   entry_unlock_log  one line per press. Add-only: a line is written 'pending' (or 'refused') by the gate and finished once; no delete, no other update.
-- Limits (gate): one try per 20 s, three per 10 min, and three wrong PINs in 15 min lock that person's button for 15 min. Paused or no grant: refused.
-- No hours limit (Lloyd, Dec 18): a button works at any hour while its person is signed in (the function checks the session on every press).
-- Seeds: the front door, the settings row, and grants for Lloyd, Marifel and Honey, each matched by name to exactly one active staff account
-- (else that grant is skipped with a notice; the release prechecks print the match counts first).

begin;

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
  key_name text not null check (key_name in ('lloyd', 'honey')),
  created_at timestamptz not null default now(),
  revoked_at timestamptz
);
create unique index entry_grants_one_live on public.entry_grants (user_id, entry_key) where revoked_at is null;

create table public.entry_unlock_log (
  id bigint generated always as identity primary key,
  request_id uuid not null unique,
  user_id uuid not null,
  entry_key text not null,
  key_name text check (key_name is null or key_name in ('lloyd', 'honey')),
  result text not null check (result in ('pending', 'opened', 'not_opened', 'wrong_pin', 'no_key', 'refused')),
  reason text check (reason is null or reason ~ '^[a-z_]{2,40}$'),
  started_at timestamptz not null default now(),
  finished_at timestamptz
);
create index entry_unlock_log_user_time on public.entry_unlock_log (user_id, started_at desc);
create index entry_unlock_log_time on public.entry_unlock_log (started_at desc);

-- Add-only: no delete or truncate, and the only update is a pending line being finished once (who, which door, which key and when it started stay).
create function public.entry_unlock_log_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' or tg_op = 'TRUNCATE' then raise exception 'entry_unlock_log is add-only' using errcode = '42501'; end if;
  if old.result <> 'pending' or new.result = 'pending'
     or new.id <> old.id or new.request_id <> old.request_id or new.user_id <> old.user_id or new.entry_key <> old.entry_key
     or new.key_name is distinct from old.key_name or new.started_at <> old.started_at then
    raise exception 'entry_unlock_log is add-only' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger entry_unlock_log_no_edit before update or delete on public.entry_unlock_log for each row execute function public.entry_unlock_log_guard();
create trigger entry_unlock_log_no_truncate before truncate on public.entry_unlock_log for each statement execute function public.entry_unlock_log_guard();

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

-- Finishing a pending line, once. Returns the wrong-PIN count in the last 15 min, so the function can tell Lloyd when a button locks.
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

-- Lloyd's page: who can unlock, the last 30 presses, and the pause state. Only the settings owner (an active owner account) gets an answer.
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

revoke all on function public.entry_person_name(uuid), public.entry_role_ok(uuid), public.entry_my_buttons_v1(uuid),
  public.entry_unlock_gate_v1(uuid, text, uuid), public.entry_unlock_finish_v1(uuid, text, text), public.entry_owner_overview_v1(uuid),
  public.entry_set_paused_v1(uuid, boolean) from public, anon, authenticated;
grant execute on function public.entry_my_buttons_v1(uuid), public.entry_unlock_gate_v1(uuid, text, uuid), public.entry_unlock_finish_v1(uuid, text, text),
  public.entry_owner_overview_v1(uuid), public.entry_set_paused_v1(uuid, boolean) to service_role;

-- Seeds.
insert into public.entry_points (entry_key, property_id, label)
select 'front_door', p.id, 'Cascade front door' from public.properties p where p.is_active order by p.id limit 1
on conflict (entry_key) do nothing;
insert into public.entry_settings (id) values (true) on conflict (id) do nothing;

do $$
declare r record; v_ids uuid[];
begin
  if not exists (select 1 from public.entry_points where entry_key = 'front_door') then raise notice 'entry_unlock seed: no active property, no grants'; return; end if;
  for r in select * from (values ('lloyd', 'lloyd', 'owner'), ('marifel', 'lloyd', null), ('honey', 'honey', null)) v(name_prefix, key_name, need_role) loop
    select array_agg(p.user_id) into v_ids from public.staff_access_profiles p
     where p.disabled_at is null and p.role <> 'laundry' and (r.need_role is null or p.role = r.need_role)
       and lower(public.entry_person_name(p.user_id)) like r.name_prefix || '%';
    if coalesce(array_length(v_ids, 1), 0) <> 1 then
      raise notice 'entry_unlock seed: % matched % accounts, grant skipped', r.name_prefix, coalesce(array_length(v_ids, 1), 0);
      continue;
    end if;
    insert into public.entry_grants (user_id, entry_key, key_name) values (v_ids[1], 'front_door', r.key_name) on conflict do nothing;
    if r.name_prefix = 'lloyd' then update public.entry_settings set owner_user_id = v_ids[1], updated_at = now() where id and owner_user_id is null; end if;
  end loop;
end $$;

comment on table public.entry_unlock_log is 'entry_unlock_20270118: one line per Staff app unlock press. Add-only (trigger). No key, PIN or link is ever stored.';

commit;
