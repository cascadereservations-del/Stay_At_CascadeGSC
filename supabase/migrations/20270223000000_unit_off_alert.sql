-- unit_off_alert_20270223 (Lloyd, 28 Dec 2026, "Proceed"): staff see what did not switch off after the check-out, and get one push about it.
--   1. NEW unit_off_v1: reads the switch-off part of the Home Assistant report. Bad data = null. Internal.
--   2. unit_status_at_v1 (body of 20270219 patched): adds "off" for all roles, only while the room is empty or the team is in. Never in a stay.
--   3. NEW unit_off_due_v1: when the push is due, and what it must say. Internal.
--   4. unit_ready_push_v1 (patched): also posts kind unit_off. The function notify-staff-inbox with that kind goes live first; it sends one push for each 'at'.
--   5. unit_ready_due_v1 (patched): the first "room is not marked ready" reminder comes 2 hours before check-in, not 1 hour (Lloyd, 28 Dec 2026). The second one stays at the check-in time.
-- Rollback: supabase/rollbacks/20270223_unit_off_alert.sql. Test: supabase/tests/database/unit_off_alert.sql. No begin/commit: the apply runner wraps the file.

-- at: the switch-off. tv, lamp, stove: on, off or null (no signal). on, unknown: the open problems (Home Assistant gave up after 3 minutes).
-- air: ok, bad, wait or null (not known). air_at: the time that belongs to it. bad_at: the newest open problem.
create or replace function public.unit_off_v1(j jsonb, p_now timestamptz) returns jsonb
language plpgsql stable set search_path = '' as $$
declare o jsonb := j->'off'; n bigint := extract(epoch from p_now)::bigint; v_at bigint; v_ok bigint; v_bad bigint; v_aok bigint; v_abad bigint; v_temp numeric;
        v_on jsonb := '[]'; v_unk jsonb := '[]'; v_air text; v_air_at bigint; k text; v_out jsonb;
begin
  if jsonb_typeof(o) is distinct from 'object' then return null; end if;
  v_at := substring(o->>'at' from '^[0-9]{1,12}'); v_ok := coalesce(substring(o->>'ok' from '^[0-9]{1,12}')::bigint, 0); v_bad := coalesce(substring(o->>'bad' from '^[0-9]{1,12}')::bigint, 0);
  v_aok := coalesce(substring(o->>'air_ok' from '^[0-9]{1,12}')::bigint, 0); v_abad := coalesce(substring(o->>'air_bad' from '^[0-9]{1,12}')::bigint, 0);
  if v_at is null or v_at <= n - 172800 or v_at > n + 300 or v_at < coalesce(substring(j->>'in_at' from '^[0-9]{1,12}')::bigint, 0) then return null; end if;
  v_out := jsonb_build_object('at', v_at);
  foreach k in array array['tv', 'lamp', 'stove'] loop
    v_out := v_out || jsonb_build_object(k, case when o->>k in ('on', 'off') then o->>k end);
    if v_bad > 0 and v_ok = 0 then
      if o->>k = 'on' then v_on := v_on || to_jsonb(k); elsif o->>k is distinct from 'off' then v_unk := v_unk || to_jsonb(k); end if;
    end if;
  end loop;
  v_temp := substring(j#>>'{room,t}' from '^[0-9]{1,2}(?:[.][0-9]+)?$')::numeric;
  -- The aircon gives no answer: only the room temperature tells (Home Assistant: 1 degree warmer, or 29).
  if v_aok > 0 then v_air := 'ok'; v_air_at := v_aok;
  elsif v_abad > 0 then
    if v_temp >= 29 then v_air := 'ok'; elsif v_abad > n - 43200 then v_air := 'bad'; v_air_at := v_abad; end if;
  elsif n < v_at + 1500 then v_air := 'wait'; v_air_at := v_at + 1200; end if;
  return v_out || jsonb_build_object('on', v_on, 'unknown', v_unk, 'air', v_air, 'air_at', v_air_at,
    'bad_at', nullif(greatest(case when v_on <> '[]' or v_unk <> '[]' then v_bad else 0 end, case when v_air = 'bad' then v_abad else 0 end), 0));
end $$;
revoke all on function public.unit_off_v1(jsonb, timestamptz) from public, anon, authenticated, service_role;
comment on function public.unit_off_v1(jsonb, timestamptz) is 'unit_off_alert_20270223: what did not switch off after the check-out, from the Home Assistant report, or null. Internal.';

-- Due for 30 minutes from the problem, or from 6:00 am when it came in the quiet hours. The job runs each 5 minutes; the push function sends once for each 'at'.
create or replace function public.unit_off_due_v1(p_property_id uuid, p_now timestamptz) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o jsonb; v_bad timestamptz; v_local timestamp := p_now at time zone 'Asia/Manila'; v_from timestamptz;
begin
  if v_local::time < '06:00' or v_local::time >= '20:00' then return null; end if;
  o := public.unit_status_at_v1(p_property_id, 'cleaner', p_now)->'off';
  v_bad := to_timestamp((o->>'bad_at')::bigint);
  if v_bad is null or v_bad <= p_now - interval '12 hours' then return null; end if;
  v_from := greatest(v_bad, (v_local::date + time '06:00') at time zone 'Asia/Manila');
  if p_now < v_from or p_now >= v_from + interval '30 minutes' then return null; end if;
  return jsonb_build_object('at', o->'bad_at', 'on', o->'on', 'unknown', o->'unknown', 'air', o->>'air' is not distinct from 'bad');
end $$;
revoke all on function public.unit_off_due_v1(uuid, timestamptz) from public, anon, authenticated, service_role;
comment on function public.unit_off_due_v1(uuid, timestamptz) is 'unit_off_alert_20270223: the push about things that are still on after the check-out (at, on, unknown, air), or null. Internal.';

do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_ready_due_v1(uuid,timestamptz)', $a$if p_now >= s.nx - interval '60 minutes' and p_now < s.nx - interval '45 minutes' then v_at := s.nx - interval '60 minutes';$a$, $b$if p_now >= s.nx - interval '120 minutes' and p_now < s.nx - interval '105 minutes' then v_at := s.nx - interval '120 minutes';$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$  if not v_mgr then
    if v_undo then$a$, $b$  -- unit_off_alert: what did not switch off after the check-out. Only when no guest is in or coming in.
  if v_live and not v_stay and v_mode in ('empty', 'team') and v_in is null then v_out := v_out || jsonb_build_object('off', public.unit_off_v1(j, p_now)); end if;
  if not v_mgr then
    if v_undo then$b$),
    ('public.unit_ready_push_v1(timestamptz)', $a$for r in select x.property_id, x.at, x.kind from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at, 'unit_ready' kind from public.unit_link l
                    union all select l.property_id, public.unit_zones_due_v1(l.property_id, p_now), 'unit_zones' from public.unit_link l) x where x.at is not null loop$a$, $b$for r in select x.property_id, x.at, x.kind, x.more from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at, 'unit_ready' kind, '{}'::jsonb more from public.unit_link l
                    union all select l.property_id, public.unit_zones_due_v1(l.property_id, p_now), 'unit_zones', '{}' from public.unit_link l
                    union all select l.property_id, (d.o->>'at')::bigint, 'unit_off', d.o - 'at' from public.unit_link l cross join lateral (select public.unit_off_due_v1(l.property_id, p_now) o) d) x where x.at is not null loop$b$),
    ('public.unit_ready_push_v1(timestamptz)', $a$'property_id', r.property_id, 'at', r.at),$a$, $b$'property_id', r.property_id, 'at', r.at) || r.more,$b$)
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
