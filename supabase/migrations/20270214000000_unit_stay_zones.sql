-- unit_stay_zones_20270214: in a guest stay owner and admin also get the zone plan (D-498, owner 27 Dec; replaces that part of D-490 to D-492). The cleaner gets nothing new.
-- Home Assistant sends the plan of a stay under its own key, stay_zones, so the key that the cleaner may read (zones) stays empty in a stay. Until Home Assistant sends it, nothing changes.
-- Only unit_status_at_v1 changes: one block. The rest of its text is that of 20270213000000.
-- Rollback: supabase/rollbacks/20270214_unit_stay_zones.sql. Test: supabase/tests/database/unit_stay_zones.sql. No begin/commit: the apply runner wraps the file.


do $g$ begin
  if to_regprocedure('public.unit_status_at_v1(uuid,text,timestamptz)') is null then
    raise exception 'unit_stay_zones needs unit_status (20270210000000)' using errcode = '55000';
  end if;
end $g$;

create or replace function public.unit_status_at_v1(p_property_id uuid, p_role text, p_now timestamptz)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare u record; s record; k record; j jsonb; v_mode text; v_net text; v_stay boolean; v_fresh boolean; v_live boolean; v_early boolean; v_state text; v_mgr boolean := p_role in ('owner', 'admin');
        v_main text; v_since jsonb; v_ready boolean; v_out jsonb;
begin
  select x.at, x.status into u from public.unit_status x where x.property_id = p_property_id;
  if not found then return jsonb_build_object('ok', true, 'state', 'not_set_up', 'role', p_role); end if;
  j := u.status || jsonb_build_object('in_at', substring(u.status->>'in_at' from '^[0-9]{1,12}')::bigint); -- decimals or a word in place of the time never break the answer
  v_mode := j->>'mode'; v_net := coalesce(j#>>'{net,s}', 'ok'); v_main := j#>>'{doors,main,s}';
  select * into s from public.unit_stay_times_v1(p_property_id, p_now);
  select * into k from public.unit_planned_cut_v1(p_property_id, p_now);
  v_fresh := u.at > p_now - interval '5 minutes';
  -- A stay is certain when HA says so ("guest": also when a sensor or the power is out, before the check-in time and after the check-out time).
  -- When HA cannot say it, or its report is old, the calendar decides. Doubt = stay: less is shown.
  v_live := v_fresh and v_net = 'ok' and v_mode in ('empty', 'team', 'ready', 'block') and coalesce(j->>'arriving', 'false') <> 'true';
  v_stay := v_fresh and (coalesce(v_mode, '') in ('guest', 'checkout_check') or coalesce(j->>'guest', 'false') = 'true')
            or not v_live and s.ci is not null and p_now >= s.ci and p_now < s.co and not (v_fresh and v_mode in ('empty', 'team', 'ready', 'block') and coalesce(j->>'arriving', 'false') <> 'true');
  -- The guest came before the check-in time: the calendar still names the stay before, so its name and check-out time do not count.
  v_early := v_stay and coalesce(j->>'early', 'false') = 'true' and (s.ci is null or s.ci < to_timestamp((j->>'in_at')::numeric));
  v_ready := coalesce((j->>'marked_ready')::boolean, false);
  v_state := case
    when not v_fresh then 'no_signal'
    when v_net <> 'ok' then case when v_net in ('power_out', 'offline', 'cloud') then v_net else 'no_signal' end
    when v_stay then 'occupied'
    when coalesce(j->>'arriving', 'false') = 'true' then 'arriving'
    when v_main = 'on' and (j#>>'{doors,main,at}')::numeric < extract(epoch from p_now) - 600 and j->>'seen' = 'false' then 'door_open'
    when v_mode in ('team', 'ready') and v_ready and j->>'seen' = 'true' then 'somebody'
    when v_mode in ('empty', 'team', 'ready', 'block') then v_mode
    else 'unsure' end;
  v_out := jsonb_build_object('ok', true, 'role', p_role, 'state', v_state, 'stay', v_stay, 'at', extract(epoch from u.at)::bigint, 'now', extract(epoch from p_now)::bigint,
    'check', v_fresh and v_mode = 'checkout_check',
    'test', coalesce(j->>'live', 'false') <> 'true',
    'co', case when v_stay and not v_early then extract(epoch from s.co)::bigint end,
    'next', case when s.nx is not null then jsonb_build_object('at', extract(epoch from s.nx)::bigint, 'name', nullif(s.next_name, '')) end,
    'net', case when v_net <> 'ok' and v_fresh then jsonb_build_object('since', j#>'{net,at}',
              'until', case when k.cut_from <= p_now + interval '15 minutes' then extract(epoch from k.cut_to)::bigint end) end);
  if v_live and not v_stay then
    v_out := v_out || jsonb_build_object('since', j->'since', 'doors', j->'doors', 'zones', j->'zones', 'zone_since', j->'zone_since');
  end if;
  if not v_mgr then return v_out; end if;
  -- The check-in on the first day of the stay: its time when Home Assistant saw it, 0 when the room is ready and still waits for the guest, else null (not known).
  v_out := v_out || jsonb_build_object('in_at', case
    when not v_fresh or s.ci is null or p_now < s.ci or (s.ci at time zone 'Asia/Manila')::date <> (p_now at time zone 'Asia/Manila')::date then null
    when v_mode = 'ready' and coalesce(j->>'arriving', 'false') <> 'true' then 0
    when v_mode in ('guest', 'checkout_check') and (j->>'in_at')::bigint >= extract(epoch from s.ci) - 43200 then (j->>'in_at')::bigint end);
  v_out := v_out || jsonb_build_object('name', case when v_early then nullif(s.next_name, '') when v_stay then nullif(s.first_name, '') end, 'early', v_early, 'room', j->'room', 'pm', j->'pm', 'kwh', j->'kwh', 'plugs_n', j->'plugs_n', 'plugs', j->'plugs', 'w', j->'w',
    'batt', j->'batt', 'online', j->'online', 'cuts', j->'cuts', 'backup', j->'backup',
    'taps', jsonb_build_object('way', v_mode = 'ready' and v_fresh, 'not_guest', coalesce(v_mode = 'guest' and v_fresh and (v_early or (j->>'in_at')::numeric > extract(epoch from p_now) - 1800), false)));
  if v_fresh and v_net = 'ok' and jsonb_typeof(j->'stay_zones') = 'object' then -- a guest is inside or can be: the plan, without times, for owner and admin only
    v_out := v_out || jsonb_build_object('zones', j->'stay_zones');
  end if;
  if v_stay then -- in a stay: no door times and no room light. Doors say open or closed only. Live power stays on for owner and admin (owner, 27 Dec).
    return v_out || jsonb_build_object('doors', (select jsonb_object_agg(d.key, jsonb_build_object('s', d.value->'s')) from jsonb_each(case when jsonb_typeof(j->'doors') = 'object' then j->'doors' else '{}' end) d));
  end if;
  return v_out || jsonb_build_object('lux', j->'lux');
end $$;

revoke all on function public.unit_status_at_v1(uuid, text, timestamptz) from public, anon, authenticated;
