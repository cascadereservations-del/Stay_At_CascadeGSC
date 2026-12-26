-- unit_status_20270210: the unit page of the Staff app and the data link with Home Assistant (HA). D-490, mockup approved by the owner 27 Dec 2026.
-- DRAFT. NOT APPLIED. No begin/commit: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270210_unit_status.sql. Test: supabase/tests/database/unit_status.sql.
--   unit_link    the SHA-256 of the HA key for each property. The key itself is only on the HA server.
--   unit_status  the latest report of the unit, one row. No history, no name, no code.
--   unit_taps    one row for each tap of staff (way, not_guest, left).
--   unit_sync_v1(status)  HA, each minute: writes the report, answers with the booking times. No name, code or price.
--                The key comes in the header x-unit-key, so it is in no log of a request body.
--   unit_status_v1()           signed-in owner, admin, cleaner. THE SERVER removes what the role or the stay does not allow.
--   unit_tap_v1(kind, undo)    one tap. HA reads a tap 12 seconds later, so Undo (10 seconds) always comes in time.

do $g$ begin
  if to_regprocedure('public.door_code_ready_v1(uuid,text)') is null or to_regprocedure('public._stay_house_time_v1(text)') is null
     or to_regprocedure('public.r5_caller_role_v1()') is null or to_regprocedure('public.current_staff_authorized(text,uuid)') is null then
    raise exception 'unit_status needs door_code_ready_v1, _stay_house_time_v1, r5_caller_role_v1 and current_staff_authorized' using errcode = '55000';
  end if;
end $g$;

create table if not exists public.unit_link (
  property_id uuid primary key references public.properties(id) on delete cascade,
  key_sha256 text not null unique check (key_sha256 ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now());
create table if not exists public.unit_status (
  property_id uuid primary key references public.properties(id) on delete cascade,
  at timestamptz not null default now(),
  status jsonb not null check (jsonb_typeof(status) = 'object' and octet_length(status::text) <= 8000));
create table if not exists public.unit_taps (
  id bigint generated always as identity primary key,
  property_id uuid not null references public.properties(id) on delete cascade,
  kind text not null check (kind in ('way', 'not_guest', 'left')),
  at timestamptz not null default now(),
  by_user uuid,
  undone_at timestamptz);
create index if not exists unit_taps_last on public.unit_taps (property_id, kind, at desc) where undone_at is null;
alter table public.unit_link enable row level security;
alter table public.unit_status enable row level security;
alter table public.unit_taps enable row level security;
revoke all on public.unit_link, public.unit_status, public.unit_taps from public, anon, authenticated;

-- The stay that started last and the next one, by the clock. Stays of the same guest that touch are one stay. Internal, no client grant.
create or replace function public.unit_stay_times_v1(p_property_id uuid, p_now timestamptz,
  out ci timestamptz, out co timestamptz, out nx timestamptz, out co_date date, out first_name text, out next_name text, out uid text, out next_uid text)
returns record language plpgsql stable security definer set search_path = '' as $$
declare v_in time := public._stay_house_time_v1('in'); v_out time := public._stay_house_time_v1('out'); r record; v_name text;
begin
  for r in select c.uid, c.guest_name, c.checkin_date, c.checkout_date, c.checkout_time,
                  (c.checkin_date + coalesce(c.checkin_time, v_in)) at time zone 'Asia/Manila' in_at,
                  (c.checkout_date + coalesce(c.checkout_time, v_out)) at time zone 'Asia/Manila' out_at
             from public.calendar_events c
            where c.property_id = p_property_id and c.status = 'confirmed' and c.checkout_date >= (p_now at time zone 'Asia/Manila')::date - 40
              and c.checkout_date > c.checkin_date
            order by c.checkin_date, c.uid loop
    if ci is not null and r.checkin_date = co_date and nullif(lower(btrim(r.guest_name)), '') = lower(btrim(v_name))
       and lower(btrim(r.guest_name)) not in ('guest', 'reserved', 'airbnb guest') then
      co := r.out_at; co_date := r.checkout_date; -- the same guest stays on
    elsif r.in_at <= p_now then
      v_name := r.guest_name; uid := r.uid; ci := r.in_at; co := r.out_at; co_date := r.checkout_date;
    else
      nx := r.in_at; next_uid := r.uid; next_name := split_part(btrim(coalesce(r.guest_name, '')), ' ', 1); exit;
    end if;
  end loop;
  if ci is not null then first_name := split_part(btrim(coalesce(v_name, '')), ' ', 1); end if;
end $$;

-- A planned power interruption (SOCOTECO, NGCP or added by hand) that covers p_now, starts in the next 24 hours, or ended less than 30 minutes ago (a cut often ends late). Internal.
create or replace function public.unit_planned_cut_v1(p_property_id uuid, p_now timestamptz, out cut_from timestamptz, out cut_to timestamptz)
returns record language sql stable security definer set search_path = '' as $$
  select x.f, x.t from (
    select (n.effective_date + n.effective_time) at time zone 'Asia/Manila' f,
           (n.effective_date + n.effective_time + n.duration_hours * interval '1 hour') at time zone 'Asia/Manila' t
      from public.ops_notices n
     where n.property_id = p_property_id and n.notice_type = 'brownout' and n.is_active and n.effective_time is not null and n.duration_hours > 0
       and (n.expires_at is null or n.expires_at > p_now)) x
   where x.t > p_now - interval '30 minutes' and x.f < p_now + interval '24 hours' order by x.f limit 1;
$$;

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

-- Who asks, and for which unit. Internal.
create or replace function public.unit_caller_v1(out role text, out property_id uuid)
returns record language plpgsql stable security definer set search_path = '' as $$
begin
  role := public.r5_caller_role_v1();
  if auth.uid() is null or role is null or role not in ('owner', 'admin', 'cleaner') then role := null; return; end if;
  -- the owner has no row in staff_property_access, so ask the shared check for each linked unit
  select l.property_id into property_id from public.unit_link l where public.current_staff_authorized('read_operations', l.property_id) order by l.property_id limit 1;
end $$;

-- The work of unit_status_v1, with the clock and the role as input so that the test can set them. Internal.
create or replace function public.unit_status_at_v1(p_property_id uuid, p_role text, p_now timestamptz)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare u record; s record; k record; j jsonb; v_mode text; v_net text; v_stay boolean; v_fresh boolean; v_live boolean; v_early boolean; v_state text; v_mgr boolean := p_role in ('owner', 'admin');
        v_main text; v_since jsonb; v_ready boolean; v_out jsonb;
begin
  select x.at, x.status into u from public.unit_status x where x.property_id = p_property_id;
  if not found then return jsonb_build_object('ok', true, 'state', 'not_set_up', 'role', p_role); end if;
  j := u.status; v_mode := j->>'mode'; v_net := coalesce(j#>>'{net,s}', 'ok'); v_main := j#>>'{doors,main,s}';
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
  v_out := v_out || jsonb_build_object('name', case when v_early then nullif(s.next_name, '') when v_stay then nullif(s.first_name, '') end, 'early', v_early, 'room', j->'room', 'pm', j->'pm', 'kwh', j->'kwh', 'plugs_n', j->'plugs_n',
    'batt', j->'batt', 'online', j->'online', 'cuts', j->'cuts', 'backup', j->'backup',
    'taps', jsonb_build_object('way', v_mode = 'ready' and v_fresh, 'not_guest', coalesce(v_mode = 'guest' and v_fresh and (j->>'in_at')::numeric > extract(epoch from p_now) - 1800, false)));
  if v_stay then -- in a stay: no live power and no door times. Doors say open or closed only.
    return v_out || jsonb_build_object('doors', (select jsonb_object_agg(d.key, jsonb_build_object('s', d.value->'s')) from jsonb_each(case when jsonb_typeof(j->'doors') = 'object' then j->'doors' else '{}' end) d),
      'plugs', (select jsonb_agg(p - 'w') from jsonb_array_elements(case when jsonb_typeof(j->'plugs') = 'array' then j->'plugs' else '[]' end) p));
  end if;
  return v_out || jsonb_build_object('plugs', j->'plugs', 'w', j->'w', 'lux', j->'lux');
end $$;

create or replace function public.unit_status_v1()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; v jsonb;
begin
  select * into c from public.unit_caller_v1();
  if c.role is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if c.property_id is null then return jsonb_build_object('ok', true, 'state', 'not_set_up', 'role', c.role); end if;
  v := public.unit_status_at_v1(c.property_id, c.role, now());
  return v;
end $$;

create or replace function public.unit_tap_v1(p_kind text, p_undo bigint default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; v_id bigint;
begin
  select * into c from public.unit_caller_v1();
  if c.role is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if c.property_id is null then return jsonb_build_object('ok', false, 'reason', 'not_set_up'); end if;
  if p_undo is not null then
    update public.unit_taps t set undone_at = now() where t.id = p_undo and t.by_user = auth.uid() and t.undone_at is null and t.at > now() - interval '12 seconds' returning t.id into v_id;
    return jsonb_build_object('ok', v_id is not null, 'reason', case when v_id is null then 'too_late' end);
  end if;
  if p_kind is null or p_kind not in ('way', 'not_guest', 'left') then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  if p_kind <> 'left' and c.role = 'cleaner' then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  -- "left" ends the stay for the rules, so it counts only while the unit says that the guest looks checked out,
  -- and not in the first minute of the next stay, when that report is still about the stay before
  if p_kind = 'left' and not exists (select 1 from public.unit_status x where x.property_id = c.property_id and x.at > now() - interval '5 minutes' and x.status->>'mode' = 'checkout_check')
     or p_kind = 'left' and coalesce((select s.co > now() from public.unit_stay_times_v1(c.property_id, now()) s), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_now');
  end if;
  insert into public.unit_taps (property_id, kind, by_user) values (c.property_id, p_kind, auth.uid()) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

revoke all on function public.unit_stay_times_v1(uuid, timestamptz), public.unit_planned_cut_v1(uuid, timestamptz), public.unit_caller_v1(), public.unit_status_at_v1(uuid, text, timestamptz),
  public.unit_sync_v1(jsonb), public.unit_status_v1(), public.unit_tap_v1(text, bigint) from public, anon, authenticated;
grant execute on function public.unit_sync_v1(jsonb) to anon; -- HA has the public API key and its own secret key
grant execute on function public.unit_status_v1(), public.unit_tap_v1(text, bigint) to authenticated;
