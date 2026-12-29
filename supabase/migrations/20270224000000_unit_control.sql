-- unit_control_20270224 (D-511, plan PLAN-unit-control-2026-12-29 section 2): owner and admin switch the unit from the Staff app.
--   1. NEW unit_commands: one row for each command. RLS on, no grants.
--   2. NEW unit_cmd_v1(device, action): owner and admin only. Writes a command row.
--   3. unit_sync_v1 (live body patched): light mode {"q":"cmd","done":[...]} gives each command to Home Assistant once and takes the results. It never writes unit_status.
--      The minute answer also gets cmd, lock_batt, lock_at, lock_on; it expires rows with no result and deletes rows older than 30 days.
--   4. unit_status_at_v1 (live body patched): new keys only. Owner and admin: batt.lock, batt.keys, online.lock, can, ctl, log. Cleaner: batt (lock, main, gate), cuts, and in the empty unit room.t, pm, on.
-- Rollback: supabase/rollbacks/20270224_unit_control.sql (roll back Home Assistant first). Test: supabase/tests/database/unit_control.sql. No begin/commit: the apply runner wraps the file.

do $g$ begin
  if to_regprocedure('public.unit_sync_v1(jsonb)') is null or to_regprocedure('public.unit_status_at_v1(uuid,text,timestamptz)') is null
     or to_regprocedure('public.unit_caller_v1()') is null or to_regprocedure('public.entry_person_name(uuid)') is null or to_regclass('public.door_lock_status') is null then
    raise exception 'unit_control needs unit_sync_v1, unit_status_at_v1, unit_caller_v1, entry_person_name and door_lock_status' using errcode = '55000';
  end if;
end $g$;

create table if not exists public.unit_commands (
  id bigint generated always as identity primary key,
  property_id uuid not null references public.properties(id) on delete cascade,
  device text not null check (device in ('lamp', 'tv', 'stove', 'kettle', 'purifier', 'aircon', 'all')),
  action text not null check (action in ('on', 'off')),
  by_user uuid not null,
  created_at timestamptz not null default now(),
  taken_at timestamptz,
  result text check (result in ('done', 'sent', 'no_answer', 'refused', 'expired')),
  result_at timestamptz);
create index if not exists unit_commands_open on public.unit_commands (property_id, id) where taken_at is null;
alter table public.unit_commands enable row level security;
revoke all on public.unit_commands from public, anon, authenticated;

create or replace function public.unit_cmd_v1(p_device text, p_action text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; u record; v_id bigint;
begin
  select * into c from public.unit_caller_v1();
  if c.role is null or c.role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if c.property_id is null then return jsonb_build_object('ok', false, 'reason', 'not_set_up'); end if;
  if p_device is null or p_device not in ('lamp', 'tv', 'stove', 'kettle', 'purifier', 'aircon', 'all') or p_action is null or p_action not in ('on', 'off') then
    return jsonb_build_object('ok', false, 'reason', 'invalid_input');
  end if;
  perform 1 from public.unit_link l where l.property_id = c.property_id for update; -- one tap at a time, so two cannot pass "busy" or "too_many" together
  select x.at, x.status into u from public.unit_status x where x.property_id = c.property_id;
  if u.at is null or u.at <= now() - interval '150 seconds' or coalesce(u.status#>>'{net,s}', 'ok') <> 'ok' or u.status->>'cmd' is distinct from '1' then
    return jsonb_build_object('ok', false, 'reason', 'offline');
  end if;
  if u.status->>'live' is distinct from 'true' then return jsonb_build_object('ok', false, 'reason', 'test_mode'); end if;
  if exists (select 1 from public.unit_commands x where x.property_id = c.property_id and x.device = p_device and x.result is null
              and x.created_at > now() - case when x.taken_at is null then interval '30 seconds' else interval '40 seconds' end) then
    return jsonb_build_object('ok', false, 'reason', 'busy');
  end if;
  if (select count(*) from public.unit_commands x where x.property_id = c.property_id and x.created_at > now() - interval '5 minutes') >= 20 then
    return jsonb_build_object('ok', false, 'reason', 'too_many');
  end if;
  insert into public.unit_commands (property_id, device, action, by_user) values (c.property_id, p_device, p_action, auth.uid()) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
revoke all on function public.unit_cmd_v1(text, text) from public, anon, authenticated, service_role;
grant execute on function public.unit_cmd_v1(text, text) to authenticated;
comment on function public.unit_cmd_v1(text, text) is 'unit_control_20270224: one switch command of owner or admin, for Home Assistant to take within 30 seconds.';

do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_sync_v1(jsonb)', $a$then raise exception 'bad_status' using errcode = '22023'; end if;
$a$, $b$then raise exception 'bad_status' using errcode = '22023'; end if;
  -- unit_control: the light call of each 5 seconds. Results in, new commands out, each once. It returns before the report is written.
  if p_status->>'q' = 'cmd' then
    if jsonb_typeof(p_status->'done') = 'array' then
      update public.unit_commands c set result = d.r, result_at = v_now
        from (select substring(x->>'id' from '^[0-9]{1,15}$')::bigint id, x->>'r' r from jsonb_array_elements(p_status->'done') x) d
       where c.id = d.id and c.property_id = v_pid and c.taken_at is not null and c.result is null and d.r in ('done', 'sent', 'no_answer', 'refused');
    end if;
    -- Home Assistant drops the answer of a call that brings results, so such a call takes nothing.
    with t as (update public.unit_commands c set taken_at = v_now where c.property_id = v_pid and c.taken_at is null and c.created_at > v_now - interval '30 seconds'
                 and coalesce(jsonb_array_length(case when jsonb_typeof(p_status->'done') = 'array' then p_status->'done' end), 0) = 0
               returning c.id, c.device, c.action, c.created_at)
    select jsonb_build_object('cmds', coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'device', t.device, 'action', t.action, 'at', extract(epoch from t.created_at)::bigint) order by t.id), '[]'),
                              'as_of', extract(epoch from v_now)::bigint) into v_store from t;
    return v_store;
  end if;
$b$),
    ('public.unit_sync_v1(jsonb)', $a$  return jsonb_build_object('as_of', extract(epoch from v_now)::bigint,$a$, $b$  update public.unit_commands set result = 'expired', result_at = v_now where property_id = v_pid and result is null and created_at < v_now - interval '90 seconds';
  delete from public.unit_commands where property_id = v_pid and created_at < v_now - interval '30 days';
  return jsonb_build_object('cmd', 1,
    'lock_batt', coalesce((select d.battery from public.door_lock_status d where d.property_id = v_pid), 0),
    'lock_at', coalesce((select extract(epoch from d.battery_at)::bigint from public.door_lock_status d where d.property_id = v_pid), 0),
    'lock_on', coalesce((select d.gateway_online::int from public.door_lock_status d where d.property_id = v_pid), 0),
    'as_of', extract(epoch from v_now)::bigint,$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$    return v_out;
  end if;
  -- The check-in on the first day$a$, $b$    -- unit_control: the cleaner gets batteries and cuts always; temperature, dust and what is on only in the empty unit.
    v_out := v_out || jsonb_build_object('batt', jsonb_build_object('lock', (select d.battery from public.door_lock_status d where d.property_id = p_property_id),
      'main', j#>'{batt,main}', 'gate', j#>'{batt,gate}'), 'cuts', j->'cuts');
    if v_live and not v_stay and v_in is null then
      v_out := v_out || jsonb_build_object('room', jsonb_build_object('t', j#>'{room,t}'), 'pm', j->'pm');
      if jsonb_typeof(j->'ctl') = 'object' then
        v_out := v_out || jsonb_build_object('on', (select coalesce(jsonb_agg(dev), '[]') from unnest(array['lamp', 'tv', 'stove', 'kettle', 'purifier']) dev where j->'ctl'->>dev = 'on'));
      end if;
    end if;
    return v_out;
  end if;
  -- The check-in on the first day$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$'batt', j->'batt', 'online', j->'online'$a$, $b$'batt', case when jsonb_typeof(j->'batt') = 'object' then j->'batt' else '{}' end
      || jsonb_build_object('lock', (select d.battery from public.door_lock_status d where d.property_id = p_property_id), 'keys', coalesce(j#>'{batt,keys}', j#>'{batt,button}')),
    'online', case when jsonb_typeof(j->'online') = 'object' then j->'online' else '{}' end
      || jsonb_build_object('lock', (select d.gateway_online from public.door_lock_status d where d.property_id = p_property_id))$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$  if v_stay then -- in a stay: no door times$a$, $b$  -- unit_control: the switches and the last commands from the app, for owner and admin. "can" = unit_cmd_v1 would not say offline or test_mode.
  with c as (select x.id, x.created_at, x.device, x.action, x.by_user,
                    case when x.result = 'expired' then 'no_answer' when x.result is not null then x.result
                         when x.taken_at is null and x.created_at > p_now - interval '30 seconds' then 'waiting'
                         when x.taken_at is not null and x.created_at > p_now - interval '40 seconds' then 'sending' else 'no_answer' end st
               from public.unit_commands x where x.property_id = p_property_id and x.created_at > p_now - interval '24 hours')
  select v_out || jsonb_build_object(
    'can', u.at > p_now - interval '150 seconds' and v_net = 'ok' and coalesce(j->>'cmd', '') = '1' and coalesce(j->>'live', '') = 'true',
    'log', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'at', extract(epoch from l.created_at)::bigint, 'device', l.device, 'action', l.action,
                    'who', public.entry_person_name(l.by_user), 'st', l.st) order by l.id desc), '[]')
              from (select * from c order by c.id desc limit 4) l))
    || case when jsonb_typeof(j->'ctl') = 'object' then jsonb_build_object('ctl',
         (select jsonb_object_agg(y.dev, jsonb_strip_nulls(jsonb_build_object('s', q.v,
                   'w', (select p->'w' from jsonb_array_elements(case when jsonb_typeof(j->'plugs') = 'array' then j->'plugs' else '[]' end) p where p->>'k' = y.dev limit 1),
                   'fail', coalesce((select c.st = 'no_answer' and c.created_at > p_now - interval '10 minutes' and c.action <> q.v from c where c.device = y.dev order by c.id desc limit 1), false))))
            from unnest(array['lamp', 'tv', 'stove', 'kettle', 'purifier']) y(dev)
           cross join lateral (select case when j->'ctl'->>y.dev in ('on', 'off') then j->'ctl'->>y.dev else 'none' end v) q)
         || jsonb_build_object('air', jsonb_build_object('cmd', case when j#>>'{ctl,air,cmd}' in ('cool_25', 'aircon_off') then j#>>'{ctl,air,cmd}' end,
                                                         'at', substring(j#>>'{ctl,air,at}' from '^[0-9]{1,12}')::bigint))) else '{}' end
    into v_out;
  if v_stay then -- in a stay: no door times$b$)
  ) v(sig, old, new) loop
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    if v_def is null then raise exception '% is missing', r.sig using errcode = '55000'; end if;
    if position(replace(r.new, chr(13), '') in v_def) > 0 then continue; end if; -- a second run
    if (length(v_def) - length(replace(v_def, replace(r.old, chr(13), ''), ''))) / length(replace(r.old, chr(13), '')) <> 1 then
      raise exception '% is not the expected body', r.sig using errcode = '55000';
    end if;
    execute replace(v_def, replace(r.old, chr(13), ''), replace(r.new, chr(13), ''));
  end loop;
end $p$;
