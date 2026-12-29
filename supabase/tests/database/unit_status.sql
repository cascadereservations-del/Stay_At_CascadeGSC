-- unit_status_20270210: the unit page and its data link. MADE-UP property, people and stays only. Inside begin/rollback.
begin;
select plan(59);

-- 1. Rights
select ok(has_function_privilege('anon', 'public.unit_sync_v1(jsonb)', 'execute') and not has_function_privilege('authenticated', 'public.unit_sync_v1(jsonb)', 'execute'), 'sync: only the public API key, with the HA key inside');
select ok(not has_function_privilege('anon', 'public.unit_status_v1()', 'execute') and not has_function_privilege('anon', 'public.unit_tap_v1(text,bigint)', 'execute'), 'status and taps: signed-in people only');
select ok(not has_function_privilege('authenticated', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_stay_times_v1(uuid,timestamptz)', 'execute')
      and not has_function_privilege('anon', 'public.unit_planned_cut_v1(uuid,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_caller_v1()', 'execute'), 'internal functions: no client');
select ok(not has_table_privilege('authenticated', 'public.unit_status', 'select') and not has_table_privilege('anon', 'public.unit_link', 'select') and not has_table_privilege('authenticated', 'public.unit_taps', 'select'), 'tables: no client');
select is((select count(*)::int from pg_class where oid in ('public.unit_link'::regclass, 'public.unit_status'::regclass, 'public.unit_taps'::regclass) and relrowsecurity), 3, 'row security is on');

-- 2. Fixture
insert into public.properties(id, name, is_active) values ('ee500000-0000-4000-8000-0000000000a1', 'Synthetic Unit', true);
insert into auth.users(id) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 5) n;
insert into public.staff_access_profiles(user_id, role, disabled_at) values ('ee600000-0000-4000-8000-0000000000a1', 'owner', null), ('ee600000-0000-4000-8000-0000000000a2', 'admin', null),
  ('ee600000-0000-4000-8000-0000000000a3', 'cleaner', null), ('ee600000-0000-4000-8000-0000000000a4', 'finance', null), ('ee600000-0000-4000-8000-0000000000a5', 'cleaner', now() - interval '1 day');
insert into public.staff_property_access(user_id, property_id) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid, 'ee500000-0000-4000-8000-0000000000a1' from generate_series(2, 5) n;
create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.st(p_role text, p_at timestamptz) returns jsonb language sql as $$ select public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000a1', p_role, p_at) $$;
create function pg_temp.put(j jsonb, p_at timestamptz) returns void language sql as $$
  insert into public.unit_status(property_id, at, status) values ('ee500000-0000-4000-8000-0000000000a1', p_at, j) on conflict (property_id) do update set at = excluded.at, status = excluded.status $$;
-- one stay a year from now, so that no real row can touch it: 10 to 12 March, then the same guest 12 to 13, another guest from the 13th
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-un-1@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Zed One'),
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-un-2@test.invalid', 'airbnb', 'confirmed', '2028-03-12', '2028-03-13', 'zed one'),
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-un-3@test.invalid', 'airbnb', 'confirmed', '2028-03-13', '2028-03-15', 'Yan Two'),
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-un-4@test.invalid', 'airbnb', 'cancelled', '2028-03-12', '2028-03-14', 'Xi No');
create function pg_temp.sync(k text, j jsonb) returns jsonb language plpgsql as $$ begin
  perform set_config('request.headers', case when k is null then '' else json_build_object('x-unit-key', k)::text end, true); return public.unit_sync_v1(j); end $$;
create temp table j as select '{"live": false, "mode": "empty", "since": 1000, "net": {"s": "ok", "at": 0}, "doors": {"main": {"s": "off", "at": 900}, "gate": {"s": "off", "at": 901}}, "zones": {"1": "off", "2": "off", "3": "off", "4": "off"},
  "room": {"t": 27.5, "h": 60}, "w": 95, "kwh": 3.2, "pm": 9, "lux": 12, "plugs": [{"k": "tv", "on": true, "w": 40}, {"k": "fridge", "on": true, "w": 55}], "batt": {"main": 90}, "cuts": {"power": [1, 2]}, "backup": null}'::jsonb b;

-- 3. Stay times
select is((select row(ci, co, nx, first_name, next_name, uid)::text from public.unit_stay_times_v1('ee500000-0000-4000-8000-0000000000a1', '2028-03-11 10:00+08')),
  (select row('2028-03-10 14:00+08'::timestamptz, '2028-03-13 12:00+08'::timestamptz, '2028-03-13 14:00+08'::timestamptz, 'Zed'::text, 'Yan'::text, 'zz-un-1@test.invalid'::text)::text), 'two stays of one guest that touch are one stay; a cancelled one does not count');
select is((select ci from public.unit_stay_times_v1('ee500000-0000-4000-8000-0000000000a1', '2028-03-09 10:00+08')), null, 'before the first stay: none');
select is((select first_name from public.unit_stay_times_v1('ee500000-0000-4000-8000-0000000000a1', '2028-03-13 13:00+08')), 'Zed', 'after check-out: the stay that ended');

-- 4. No report yet, then each role
select is(pg_temp.st('owner', '2028-03-09 10:00+08')->>'state', 'not_set_up', 'no report: not set up');
select pg_temp.put((select b from j), '2028-03-09 10:00+08');
select ok(pg_temp.st('cleaner', '2028-03-09 10:01+08') @> '{"state": "empty", "stay": false, "test": true}' and pg_temp.st('cleaner', '2028-03-09 10:01+08') ? 'zones' and pg_temp.st('cleaner', '2028-03-09 10:01+08') ? 'doors', 'cleaner, empty: status, doors, zones');
-- unit_control_20270224: the cleaner now has batteries, cuts, and in the empty unit temperature and dust
select ok(not pg_temp.st('cleaner', '2028-03-09 10:01+08') ?| array['plugs', 'w', 'kwh', 'lux', 'taps', 'name', 'backup', 'online'] and pg_temp.st('cleaner', '2028-03-09 10:01+08')->'room' = '{"t": 27.5}'::jsonb, 'cleaner: no power or device data');
select ok(pg_temp.st('owner', '2028-03-09 10:01+08') @> '{"w": 95, "kwh": 3.2, "pm": 9, "lux": 12}' and pg_temp.st('owner', '2028-03-09 10:01+08')#>>'{plugs,0,w}' = '40', 'owner, empty: live power');
select is(pg_temp.st('admin', '2028-03-09 10:01+08')#>>'{next,name}', 'Zed', 'next guest: first name only');

-- 5. A guest stay: the server removes the data
select pg_temp.put((select b || '{"mode": "guest", "in_at": 1, "seen": "true"}' from j), '2028-03-11 10:00+08');
select ok(pg_temp.st('cleaner', '2028-03-11 10:01+08') @> '{"state": "occupied", "stay": true}' and not pg_temp.st('cleaner', '2028-03-11 10:01+08') ?| array['zones', 'doors', 'since', 'zone_since', 'name', 'seen'], 'cleaner in a stay: occupied and nothing else');
select ok(not pg_temp.st('owner', '2028-03-11 10:01+08') ?| array['zones', 'zone_since', 'since', 'seen'], 'owner in a stay: no zones and no times');
select ok(pg_temp.st('owner', '2028-03-11 10:01+08') @> '{"pm": 9}' and not pg_temp.st('owner', '2028-03-11 10:01+08') ? 'lux', 'owner in a stay: fine dust yes, room light no');
select ok(not pg_temp.st('cleaner', '2028-03-11 10:01+08') ?| array['pm', 'lux', 'room'], 'cleaner in a stay: no air data');
select is(pg_temp.st('owner', '2028-03-11 10:01+08')->'doors', '{"main": {"s": "off"}, "gate": {"s": "off"}}'::jsonb, 'owner in a stay: doors without times');
select ok(pg_temp.st('admin', '2028-03-11 10:01+08') @> '{"w": 95, "plugs": [{"k": "tv", "w": 40}]}' and not pg_temp.st('cleaner', '2028-03-11 10:01+08') ?| array['w', 'plugs', 'kwh'], 'live power in a stay: owner and admin yes, cleaner no');
select is((pg_temp.st('owner', '2028-03-11 10:01+08')->>'co')::bigint, extract(epoch from '2028-03-13 12:00+08'::timestamptz)::bigint, 'the check-out time of the joined stay');
select ok(pg_temp.st('owner', '2028-03-11 10:01+08') @> '{"taps": {"way": false, "not_guest": false}}', 'Undo check-in: only in the first 30 minutes');
select pg_temp.put((select b || '{"mode": "checkout_check"}' from j), '2028-03-13 12:30+08');
select ok(pg_temp.st('cleaner', '2028-03-13 12:31+08') @> '{"stay": true, "check": true}' and not pg_temp.st('cleaner', '2028-03-13 12:31+08') ? 'zones', 'after the check-out time, guest not seen to leave: still private');

select pg_temp.put((select b || '{"mode": "unsure", "guest": true, "early": false, "in_at": 1}' from j) - 'zones' - 'seen', '2028-03-15 12:30+08');
select ok(pg_temp.st('owner', '2028-03-15 12:31+08') @> '{"state": "occupied", "stay": true}' and not pg_temp.st('owner', '2028-03-15 12:31+08') ?| array['lux', 'zones', 'since'], 'a late guest and a lost sensor: still private');
select pg_temp.put((select b || '{"mode": "unsure", "guest": true, "net": {"s": "power_out", "at": 5000}}' from j), '2028-03-15 12:30+08');
select ok(pg_temp.st('cleaner', '2028-03-15 12:31+08') @> '{"state": "power_out", "stay": true}', 'a late guest and no power: the cleaner sees that it is a stay');
-- the next guest is in at 1 pm, before the check-in time of 2 pm
select pg_temp.put((select b || jsonb_build_object('mode', 'guest', 'guest', true, 'early', true, 'in_at', extract(epoch from '2028-03-13 13:00+08'::timestamptz)) from j), '2028-03-13 13:10+08');
select ok(pg_temp.st('owner', '2028-03-13 13:11+08') @> '{"stay": true, "early": true, "name": "Yan", "co": null, "taps": {"not_guest": true}}', 'early guest: the name of the next stay, no old check-out time');
select ok(pg_temp.st('cleaner', '2028-03-13 13:11+08') @> '{"state": "occupied", "co": null}' and not pg_temp.st('cleaner', '2028-03-13 13:11+08') ?| array['name', 'zones'], 'early guest: the cleaner sees occupied, no old time');
select pg_temp.put((select b || jsonb_build_object('mode', 'guest', 'guest', true, 'early', true, 'in_at', extract(epoch from '2028-03-13 13:00+08'::timestamptz)) from j), '2028-03-13 13:50+08');
select ok(pg_temp.st('owner', '2028-03-13 13:51+08') @> '{"early": true, "taps": {"not_guest": true}}', 'Undo check-in stays for as long as the check-in is before the check-in time');
select pg_temp.put((select b || jsonb_build_object('mode', 'guest', 'guest', true, 'early', true, 'in_at', extract(epoch from '2028-03-13 13:00+08'::timestamptz)) from j), '2028-03-13 14:00+08');
select ok(pg_temp.st('owner', '2028-03-13 14:00:30+08') @> '{"early": false, "name": "Yan"}' and pg_temp.st('owner', '2028-03-13 14:00:30+08')->>'co' is not null, 'from the check-in time on: the stay itself');

-- 6. Doubt = a stay
select pg_temp.put((select b || '{"mode": "unsure"}' from j), '2028-03-11 10:00+08');
select ok(pg_temp.st('cleaner', '2028-03-11 10:01+08') @> '{"state": "occupied", "stay": true}' and not pg_temp.st('owner', '2028-03-11 10:01+08') ? 'zones', 'not sure, calendar says stay: occupied');
select ok(pg_temp.st('cleaner', '2028-03-11 10:06+08') @> '{"state": "no_signal", "stay": true}' and not pg_temp.st('cleaner', '2028-03-11 10:06+08') ?| array['zones', 'doors'], 'report older than 5 minutes: no signal');
select pg_temp.put((select b || '{"mode": "unsure"}' from j), '2028-03-09 10:00+08');
select ok(pg_temp.st('cleaner', '2028-03-09 10:01+08') @> '{"state": "unsure", "stay": false}' and not pg_temp.st('cleaner', '2028-03-09 10:01+08') ? 'zones', 'not sure, no stay: no zones');
select pg_temp.put((select b || '{"mode": "ready", "arriving": "true"}' from j), '2028-03-10 14:05+08');
select ok(pg_temp.st('owner', '2028-03-10 14:06+08')->>'state' = 'occupied' and not pg_temp.st('owner', '2028-03-10 14:06+08') ? 'zones', 'the door opened for the arrival, after check-in time: private at once');
select pg_temp.put((select b || '{"mode": "ready", "arriving": "true"}' from j), '2028-03-10 11:00+08');
select ok(pg_temp.st('owner', '2028-03-10 11:01+08')->>'state' = 'arriving' and not pg_temp.st('owner', '2028-03-10 11:01+08') ? 'zones', 'an early arrival: private too');

-- 7. Special states
select pg_temp.put((select b || '{"mode": "ready", "marked_ready": true, "seen": "true"}' from j), '2028-03-10 10:00+08');
select is(pg_temp.st('cleaner', '2028-03-10 10:01+08')->>'state', 'somebody', 'ready and somebody inside');
select pg_temp.put((select b || jsonb_build_object('mode', 'team', 'seen', false, 'doors', jsonb_build_object('main', jsonb_build_object('s', 'on', 'at', extract(epoch from '2028-03-09 09:45+08'::timestamptz)))) from j), '2028-03-09 10:00+08');
select is(pg_temp.st('cleaner', '2028-03-09 10:01+08')->>'state', 'door_open', 'main door open for 10 minutes and nobody there');
select pg_temp.put((select b || jsonb_build_object('mode', 'team', 'seen', null, 'doors', jsonb_build_object('main', jsonb_build_object('s', 'on', 'at', extract(epoch from '2028-03-09 09:45+08'::timestamptz)))) from j), '2028-03-09 10:00+08');
select ok(pg_temp.st('cleaner', '2028-03-09 10:01+08')->>'state' <> 'door_open', 'a lost presence sensor never reads as "nobody is seen"');

-- 8. Power and internet
insert into public.ops_notices(property_id, notice_type, title, effective_date, effective_time, duration_hours, is_active) values ('ee500000-0000-4000-8000-0000000000a1', 'brownout', 'Synthetic', '2028-03-11', '09:00', 4, true);
select pg_temp.put((select b || jsonb_build_object('mode', 'unsure', 'net', jsonb_build_object('s', 'power_out', 'at', 5000)) from j), '2028-03-11 10:00+08');
select ok(pg_temp.st('cleaner', '2028-03-11 10:01+08') @> '{"state": "power_out", "stay": true, "net": {"since": 5000}}', 'power out in a stay: the cleaner sees it');
select is((pg_temp.st('cleaner', '2028-03-11 10:01+08')#>>'{net,until}')::bigint, extract(epoch from '2028-03-11 13:00+08'::timestamptz)::bigint, 'planned until 1 pm');
select pg_temp.put((select b || jsonb_build_object('mode', 'unsure', 'net', jsonb_build_object('s', 'offline', 'at', 5000)) from j), '2028-03-09 10:00+08');
select ok(pg_temp.st('owner', '2028-03-09 10:01+08')->>'state' = 'offline' and pg_temp.st('owner', '2028-03-09 10:01+08')#>>'{net,until}' is null and not pg_temp.st('owner', '2028-03-09 10:01+08') ? 'zones', 'offline, not planned');
select is((select cut_from from public.unit_planned_cut_v1('ee500000-0000-4000-8000-0000000000a1', '2028-03-11 13:31+08')), null, 'a cut that ended is not planned any more');

-- 9. The link
select throws_ok($$select pg_temp.sync(repeat('k', 48), '{}')$$, '42501', null, 'sync: an unknown key is refused');
insert into public.unit_link(property_id, key_sha256) values ('ee500000-0000-4000-8000-0000000000a1', encode(sha256(convert_to(repeat('k', 48), 'UTF8')), 'hex'));
select throws_ok($$select pg_temp.sync(null, '{}')$$, '42501', null, 'sync: no key is refused');
select throws_ok($$select pg_temp.sync(repeat('k', 48), '[]')$$, '22023', null, 'sync: only an object');
select throws_ok($$select pg_temp.sync(repeat('k', 48), jsonb_build_object('x', repeat('y', 9000)))$$, '22023', null, 'sync: at most 8000 bytes');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-un-now@test.invalid', 'direct', 'confirmed', (now() at time zone 'Asia/Manila')::date - 2, (now() at time zone 'Asia/Manila')::date + 2, 'Wu Now'),
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-un-blk@test.invalid', 'airbnb', 'blocked', (now() at time zone 'Asia/Manila')::date - 2, (now() at time zone 'Asia/Manila')::date + 2, null);
create temp table a as select pg_temp.sync(repeat('k', 48), (select b from j)) v;
select is((select string_agg(k, ',' order by k) from a, jsonb_object_keys(v) k), 'as_of,block,ci,cmd,co,cut_from,cut_to,empty,entry_staff,lock_at,lock_batt,lock_on,not_guest,nx,rdy,way', 'sync answers with times and the lock only');
select ok((select bool_and(jsonb_typeof(x.value) = 'number') from a, jsonb_each(v) x), 'each answer is a number: no name can be in it');
select is((select (v->>'block')::bigint from a), 0::bigint, 'a block inside a confirmed stay is not a block');

-- 10. Taps
select pg_temp.who('ee600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select is(public.unit_tap_v1('way')->>'reason', 'not_authorized', 'cleaner may not say that the guest is on the way');
select is(public.unit_tap_v1('left')->>'reason', 'not_now', 'guest has left: refused while the unit does not look checked out');
reset role;
select pg_temp.put('{"mode": "checkout_check"}', now() - interval '6 minutes');
set local role authenticated;
select is(public.unit_tap_v1('left')->>'reason', 'not_now', 'an old report does not count');
reset role;
select pg_temp.put('{"mode": "checkout_check"}', now());
set local role authenticated;
select is(public.unit_tap_v1('left')->>'reason', 'not_now', 'the next stay has started: a report about the stay before does not end it');
reset role;
update public.calendar_events set checkout_date = (now() at time zone 'Asia/Manila')::date - 1 where uid = 'zz-un-now@test.invalid';
set local role authenticated;
select ok((public.unit_tap_v1('left')->>'ok')::boolean, 'cleaner may mark the guest as left');
select is(public.unit_tap_v1('open_door')->>'reason', 'invalid_input', 'no other tap');
select ok((public.unit_tap_v1(null, (public.unit_tap_v1('left')->>'id')::bigint)->>'ok')::boolean, 'undo works');
reset role;
select is((pg_temp.sync(repeat('k', 48), (select b from j))->>'empty')::bigint, 0::bigint, 'a tap younger than 12 seconds waits for Undo');
update public.unit_taps set at = now() - interval '20 seconds';
select ok((pg_temp.sync(repeat('k', 48), (select b from j))->>'empty')::bigint > 0, 'then Home Assistant gets it');
select pg_temp.who('ee600000-0000-4000-8000-0000000000a1');
select ok((public.unit_status_v1()->>'ok')::boolean and public.unit_status_v1()->>'role' = 'owner', 'the owner, who has no property row, can read');
select pg_temp.who('ee600000-0000-4000-8000-0000000000a4');
select is(public.unit_status_v1()->>'reason', 'not_authorized', 'finance may not read');
select pg_temp.who('ee600000-0000-4000-8000-0000000000a5');
select is(public.unit_status_v1()->>'reason', 'not_authorized', 'an account that is switched off may not read');
select * from finish();
rollback;
