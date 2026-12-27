-- unit_stay_zones_20270214: the zone plan in a stay, for owner and admin only. MADE-UP property and stays only. Inside begin/rollback.
begin;
select plan(13);
insert into public.properties(id, name, is_active) values ('ee500000-0000-4000-8000-0000000000d1', 'Synthetic Zones', true);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee500000-0000-4000-8000-0000000000d1', 'zz-sz-1@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Yan Two');
create function pg_temp.sz(p_role text, p_more jsonb, p_age interval default '30 seconds', p_now timestamptz default '2028-03-11 10:00+08') returns jsonb language plpgsql as $f$ begin
  insert into public.unit_status(property_id, at, status) values ('ee500000-0000-4000-8000-0000000000d1', p_now - p_age,
    '{"mode": "guest", "guest": true, "net": {"s": "ok", "at": 0}, "in_at": 0, "doors": {"main": {"s": "off"}, "gate": {"s": "off"}}, "stay_zones": {"1": "on", "2": "off", "3": "off", "4": "off", "tv": "on"}}'::jsonb || p_more)
    on conflict (property_id) do update set at = excluded.at, status = excluded.status;
  return public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000d1', p_role, p_now); end $f$;
select is(pg_temp.sz('owner', '{}')->'zones', '{"1": "on", "2": "off", "3": "off", "4": "off", "tv": "on"}'::jsonb, 'owner in a stay: the plan');
select is(pg_temp.sz('admin', '{}')#>>'{zones,1}', 'on', 'admin in a stay: the plan');
select ok(not pg_temp.sz('owner', '{}') ?| array['zone_since', 'since', 'seen', 'lux', 'stay_zones'] and pg_temp.sz('owner', '{}')#>'{doors,main}' = '{"s": "off"}', 'no times and no room light in a stay');
select ok(pg_temp.sz('cleaner', '{}') @> '{"state": "occupied", "stay": true}' and not pg_temp.sz('cleaner', '{}') ?| array['zones', 'stay_zones', 'doors'], 'the cleaner in a stay: occupied and no plan');
select ok(not pg_temp.sz('finance', '{}') ?| array['zones', 'stay_zones'], 'no other role gets it');
select is(pg_temp.sz('cleaner', '{"mode": "ready", "guest": false}')#>>'{zones,1}', null, 'the room says ready but somebody can be inside: the cleaner gets no reading');
select is(pg_temp.sz('owner', '{"mode": "ready", "guest": false}')#>>'{zones,1}', 'on', 'the same moment: owner gets the plan');
select ok(pg_temp.sz('owner', '{"mode": "ready", "guest": false, "arriving": true}', '30 seconds', '2028-03-10 11:00+08') @> '{"state": "arriving", "zones": {"1": "on"}}'
  and pg_temp.sz('cleaner', '{"mode": "ready", "guest": false, "arriving": true}', '30 seconds', '2028-03-10 11:00+08')#>>'{zones,1}' is null, 'a guest is arriving: owner yes, cleaner no');
select ok(not pg_temp.sz('owner', '{}', '6 minutes') ? 'zones', 'an old report: no plan as if it were now');
select ok(not pg_temp.sz('owner', '{"net": {"s": "cloud", "at": 5}}') ? 'zones', 'no signal: no plan');
select ok(not pg_temp.sz('owner', '{"stay_zones": null}') ? 'zones' and not pg_temp.sz('owner', '{"stay_zones": "x"}') ? 'zones', 'Home Assistant does not send it yet, or sends a word: as before');
select is(pg_temp.sz('owner', '{"mode": "empty", "guest": false, "stay_zones": null, "zones": {"1": "off"}}', '30 seconds', '2028-03-09 10:00+08')->'zones', '{"1": "off"}'::jsonb, 'an empty unit: as before');
select ok(not has_function_privilege('anon', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute'), 'no client can run it');
select * from finish();
rollback;
