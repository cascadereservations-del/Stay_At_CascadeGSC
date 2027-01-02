-- unit_last_events_20270306: the last guest event, the last rule and the last aircon command, for the Unit card on the admin Today.
-- DRAFT. NOT APPLIED. No begin/commit: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270306_unit_last_events.sql. Test: supabase/tests/database/unit_last_events.sql.
-- One new key in unit_status_v1, owner and admin only:  "last": {"guest": [time, arrived|out|back|left], "rule": [time, back|away|arrival|checkout], "air": [time, command]}
-- A part that is not known is null. Rules and aircon come from unit_history: up to 5 minutes late (the learning job).

do $g$ begin
  if to_regclass('public.unit_history') is null then raise exception 'unit_last_events needs unit_history (20270304000000)' using errcode = '55000'; end if;
end $g$;

do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$  if v_stay then -- in a stay: no door times$a$, $b$  -- unit_last_events: what happened last.
  declare v_came bigint := (j->>'in_at')::bigint; v_left bigint := substring(j->>'left' from '^[0-9]{1,12}')::bigint; v_guest jsonb; v_rule jsonb; v_air jsonb;
  begin
    -- After the check-in time Home Assistant says "guest" from the calendar alone: the check-in time is then the one of the guest before.
    if v_stay and not v_early and s.ci is not null and v_came < extract(epoch from s.ci) - 43200 then v_came := null; end if;
    if v_stay then v_came := greatest(v_came, v_in); end if; -- the door code or the Check-in mark can know it when the sensors do not
    if not v_stay then
      -- "Guest has left" in the app: Home Assistant gives the time in "since" while the unit is empty. In the cleaning only the check-out rule still knows it.
      if v_mode = 'empty' then v_left := greatest(v_left, substring(j->>'since' from '^[0-9]{1,12}')::bigint); end if;
      if v_came > 0 and coalesce(v_left, 0) <= v_came then
        select extract(epoch from min(h.at))::bigint into v_left from public.unit_history h where h.property_id = p_property_id and h.kind = 'rule' and h.at > to_timestamp(v_came) and h.at <= p_now and h.data->>'why' = 'check-out';
      end if;
      if v_in > coalesce(v_left, 0) then v_guest := jsonb_build_array(v_in, 'arrived');
      elsif v_left > coalesce(v_came, 0) then v_guest := jsonb_build_array(v_left, 'left'); end if;
    elsif v_came > 0 then
      -- The same leaving as on the Unit page (UH_history.js, outings): the main door closes, the gate opens in 90 seconds, and the main door stays closed for 10 minutes or more.
      with m as (select x.at, x.action from public.door_sensor_lines x
                  where x.property_id = p_property_id and x.door = 'main' and x.at >= to_timestamp(v_came) and x.at > p_now - interval '14 days' and x.at <= p_now),
           g as (select m.at from m where m.action = 'close' and exists (select 1 from public.door_sensor_lines x
                  where x.property_id = p_property_id and x.door = 'gate' and x.action = 'open' and x.at between m.at and m.at + interval '90 seconds')),
           o as (select g.at a, least((select min(m.at) from m where m.action = 'open' and m.at > g.at), (select min(h.at) from g h where h.at > g.at)) b from g),
           -- Still out only when the sensors agree now: no presence in a zone, the main door closed, no movement in the kitchen after the leaving. The TV sensor does not count.
           e as (select case when o.b is null then o.a else o.b end at, case when o.b is null then 'out' else 'back' end k from o
                  where coalesce(o.b, p_now) - o.a >= interval '10 minutes'
                    and (o.b is not null or v_fresh and v_net = 'ok' and v_main = 'off' and (select count(*) = 4 from unnest(array['1', '2', '3', '4']) z where j->'stay_zones'->>z = 'off')
                         and (select max((h.data->>'e')::numeric) from public.unit_history h where h.property_id = p_property_id and h.kind = 'kit' and h.at > p_now - interval '3 days') <= extract(epoch from o.a) + 120)
                 -- A leaving through a gate that was already open has no gate line. The rule saw the return.
                 union all select max(h.at), 'back' from public.unit_history h where h.property_id = p_property_id and h.kind = 'rule' and h.at > to_timestamp(v_came + 600) and h.at <= p_now and h.data->>'why' = 'guest came back' and h.data->>'cmd' = 'cool_25')
      select coalesce((select jsonb_build_array(extract(epoch from e.at)::bigint, e.k) from e where e.at is not null order by e.at desc, e.k desc limit 1), jsonb_build_array(v_came, 'arrived')) into v_guest;
    end if;
    -- The reason says which rule it was. A tap in the app, a wall key and a repair (second try, it was off) are not a rule of the stay.
    select jsonb_build_array(extract(epoch from q.at)::bigint, q.k) into v_rule from (
      select h.at, case
          when h.data->>'why' ~ '^guest (came|is) back|^somebody is inside' then 'back'
          when h.data->>'why' ~ '^guest is out|^nobody came' then 'away'
          when h.data->>'why' = 'gate opened' and extract(epoch from h.at) > v_came + 600 and (v_stay or extract(epoch from h.at) < v_left) then 'back'
          when h.data->>'why' ~ '^(gate|main door) opened|^arrival|^guest on the way|^check-in armed|^checked in' then 'arrival'
          when h.data->>'why' ~ '^check-out|^cleaned|^second off|^still on, again' then 'checkout' end k
        from public.unit_history h where h.property_id = p_property_id and h.kind = 'rule' and h.at <= p_now and h.data->>'cmd' in ('cool_25', 'cool_27', 'cool_28', 'aircon_off')) q
     where q.k is not null order by q.at desc limit 1;
    select jsonb_build_array(extract(epoch from h.at)::bigint, h.data->>'cmd') into v_air from public.unit_history h
     where h.property_id = p_property_id and h.kind = 'rule' and h.at <= p_now and h.data->>'cmd' in ('cool_25', 'cool_27', 'cool_28', 'aircon_off') order by h.at desc limit 1;
    v_out := v_out || jsonb_build_object('last', jsonb_build_object('guest', v_guest, 'rule', v_rule, 'air', v_air));
  exception when others then null; -- these three lines never break the status
  end;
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
