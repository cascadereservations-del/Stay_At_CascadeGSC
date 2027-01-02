-- unit_last_events_20270306: the last guest event, rule and aircon command. MADE-UP property and values only. Inside begin/rollback.
begin;
select plan(46);
insert into public.properties(id, name, is_active) values ('ee700000-0000-4000-8000-0000000000e1', 'Synthetic Last', true);
create function pg_temp.pid() returns uuid language sql as $$ select 'ee700000-0000-4000-8000-0000000000e1'::uuid $$;
create function pg_temp.ago(m numeric) returns bigint language sql as $$ select extract(epoch from now())::bigint - (m * 60)::bigint $$;
create function pg_temp.put(p_more jsonb default '{}', p_age interval default '30 seconds') returns void language sql as $$
  insert into public.unit_status(property_id, at, status) select pg_temp.pid(), now() - p_age, '{"live": true, "cmd": 1, "mode": "guest", "guest": true, "net": {"s": "ok", "at": 0}, "doors": {"main": {"s": "off"}, "gate": {"s": "off"}},
      "stay_zones": {"1": "off", "2": "off", "3": "off", "4": "off", "tv": "on"}, "ctl": {"air": {"cmd": "cool_25", "at": 1}}}'::jsonb || jsonb_build_object('in_at', pg_temp.ago(600), 'left', pg_temp.ago(3000)) || p_more
    on conflict (property_id) do update set at = excluded.at, status = excluded.status $$;
create function pg_temp.door(d text, a text, m numeric) returns void language sql as $$ insert into public.door_sensor_lines(property_id, door, action, at) values (pg_temp.pid(), d, a, to_timestamp(pg_temp.ago(m))) $$;
create function pg_temp.hist(k text, m numeric, d jsonb) returns void language sql as $$ insert into public.unit_history(property_id, kind, at, data) values (pg_temp.pid(), k, to_timestamp(pg_temp.ago(m)), d) $$;
create function pg_temp.l(k text, p_role text default 'owner') returns jsonb language sql as $$ select public.unit_status_at_v1(pg_temp.pid(), p_role, now())->'last'->k $$;
create function pg_temp.ev(m numeric, k text) returns jsonb language sql as $$ select jsonb_build_array(pg_temp.ago(m), k) $$;

-- 1. Who sees it
select pg_temp.put();
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'no leaving yet: arrived');
select is(pg_temp.l('guest', 'admin'), pg_temp.ev(600, 'arrived'), 'admin: the same');
select ok(not public.unit_status_at_v1(pg_temp.pid(), 'cleaner', now()) ? 'last', 'cleaner: nothing');
select ok(not public.unit_status_at_v1(pg_temp.pid(), 'finance', now()) ? 'last', 'finance: nothing');
select is(pg_temp.l('rule'), 'null'::jsonb, 'no rule yet: null'); select is(pg_temp.l('air'), 'null'::jsonb, 'no aircon command yet: null');

-- 2. Out, back
select pg_temp.hist('kit', 200, jsonb_build_object('e', pg_temp.ago(99)));
select pg_temp.door('main', 'open', 101), pg_temp.door('main', 'close', 100), pg_temp.door('gate', 'open', 99.5), pg_temp.door('gate', 'close', 99);
select is(pg_temp.l('guest'), pg_temp.ev(100, 'out'), 'door, gate, 100 minutes closed, no presence: out. The TV sensor does not count');
select pg_temp.put('{"stay_zones": {"1": "on", "2": "off", "3": "off", "4": "off"}}');
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'presence at the bed: somebody stayed inside');
select pg_temp.put('{"stay_zones": {"1": "off", "2": "off", "3": "unavailable", "4": "off"}}');
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'a zone without signal is not "no presence"');
select pg_temp.put('{"stay_zones": null}');
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'no zones: not out');
select pg_temp.put('{"doors": {"main": {"s": "on"}}}');
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'the main door is open now: not out');
select pg_temp.put(p_age => '6 minutes');
select is(pg_temp.l('guest'), 'null'::jsonb, 'an old report: nothing is said about the guest');
select pg_temp.put(); select pg_temp.hist('kit', 95, jsonb_build_object('e', pg_temp.ago(94)));
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'movement in the kitchen after the leaving: not out');
delete from public.unit_history where property_id = pg_temp.pid();
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'no kitchen readings: not out');
select pg_temp.hist('kit', 200, jsonb_build_object('e', pg_temp.ago(99)));
select pg_temp.door('main', 'open', 30);
select is(pg_temp.l('guest'), pg_temp.ev(30, 'back'), 'the main door opened: back, at that time');
select pg_temp.door('main', 'close', 9), pg_temp.door('gate', 'open', 8.9);
select is(pg_temp.l('guest'), pg_temp.ev(30, 'back'), 'out for 9 minutes: not counted yet');
select pg_temp.put(jsonb_build_object('in_at', pg_temp.ago(50)));
select is(pg_temp.l('guest'), pg_temp.ev(50, 'arrived'), 'a leaving before the check-in is of the guest before');

select pg_temp.hist('rule', 40, '{"cmd": "cool_25", "why": "guest came back"}'), pg_temp.hist('rule', 35, '{"cmd": "exhaust_on", "why": "guest came back"}');
select pg_temp.put(jsonb_build_object('in_at', pg_temp.ago(45)));
select is(pg_temp.l('guest'), pg_temp.ev(45, 'arrived'), 'a return rule in the first 10 minutes is the arrival');
select pg_temp.put(); delete from public.door_sensor_lines where property_id = pg_temp.pid();
select is(pg_temp.l('guest'), pg_temp.ev(40, 'back'), 'left through an open gate: the return rule says back');
select pg_temp.door('main', 'open', 31), pg_temp.door('main', 'close', 30), pg_temp.door('gate', 'open', 29.5);
select is(pg_temp.l('guest'), pg_temp.ev(30, 'out'), 'a later leaving: out');
select pg_temp.door('main', 'close', 15), pg_temp.door('gate', 'open', 14.5);
select is(pg_temp.l('guest'), pg_temp.ev(15, 'out'), 'a missed door opening: out again, not back at the same time');

-- 2b. unit_gate_move: an open gate that closes, 3 minutes, 5 minutes for the kitchen sensor
delete from public.unit_history where property_id = pg_temp.pid(); delete from public.door_sensor_lines where property_id = pg_temp.pid();
select pg_temp.hist('kit', 200, jsonb_build_object('e', pg_temp.ago(55.7)));
select pg_temp.door('gate', 'open', 110), pg_temp.door('main', 'open', 60.5), pg_temp.door('main', 'close', 60), pg_temp.door('gate', 'close', 59.8);
select is(pg_temp.l('guest'), pg_temp.ev(60, 'out'), 'the gate was open and closes after the door: out. The kitchen sensor went off 4.3 minutes after the door');
select pg_temp.hist('kit', 56, jsonb_build_object('e', pg_temp.ago(54.5)));
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'movement in the kitchen 5.5 minutes after the door: not out');
select pg_temp.door('main', 'open', 20);
select is(pg_temp.l('guest'), pg_temp.ev(20, 'back'), 'and back at the next door opening');
delete from public.unit_history where property_id = pg_temp.pid(); delete from public.door_sensor_lines where property_id = pg_temp.pid();
select pg_temp.hist('kit', 200, jsonb_build_object('e', pg_temp.ago(59)));
select pg_temp.door('main', 'close', 60), pg_temp.door('gate', 'open', 58.4);
select is(pg_temp.l('guest'), pg_temp.ev(60, 'out'), 'the gate opens after 96 seconds: out');
delete from public.door_sensor_lines where property_id = pg_temp.pid();
select pg_temp.door('main', 'close', 60), pg_temp.door('gate', 'open', 56.9);
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'the gate opens after 3.1 minutes: not a leaving');
delete from public.door_sensor_lines where property_id = pg_temp.pid();
select pg_temp.door('gate', 'open', 61), pg_temp.door('gate', 'close', 60.2), pg_temp.door('main', 'close', 60);
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'the gate closed before the door did: somebody came in, not a leaving');
delete from public.door_sensor_lines where property_id = pg_temp.pid();
select pg_temp.door('gate', 'open', 60.6), pg_temp.door('main', 'open', 60.1), pg_temp.door('main', 'close', 60), pg_temp.door('gate', 'close', 59.8);
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'the gate opened just before the door: somebody came in and shut the gate last, not a leaving');
select pg_temp.door('main', 'open', 20);
select is(pg_temp.l('guest'), pg_temp.ev(600, 'arrived'), 'and the next door opening is not a return');
select pg_temp.door('main', 'close', 15), pg_temp.door('gate', 'open', 14.5); -- a leaving, so the reading is used
select pg_temp.hist('kit', 1, '{"e": "word"}');
select ok(not s ? 'last' and s->>'state' = 'occupied', 'a broken reading: no lines, the status stays') from (select public.unit_status_at_v1(pg_temp.pid(), 'owner', now()) s) x;
delete from public.unit_history where property_id = pg_temp.pid();

-- 3. Checked out
select pg_temp.put(jsonb_build_object('mode', 'empty', 'guest', false, 'left', pg_temp.ago(20)));
select is(pg_temp.l('guest'), pg_temp.ev(20, 'left'), 'checked out');
select pg_temp.put('{"mode": "empty", "guest": false}');
select is(pg_temp.l('guest'), 'null'::jsonb, 'empty, and the last leaving is older than the last check-in: not known');
select pg_temp.put('{"in_at": null, "left": "word"}');
select is(pg_temp.l('guest'), 'null'::jsonb, 'no check-in time, a word for the leaving: no error, not known');

select pg_temp.put(jsonb_build_object('mode', 'empty', 'guest', false, 'since', pg_temp.ago(25)));
select is(pg_temp.l('guest'), pg_temp.ev(25, 'left'), 'the tap "Guest has left": the time of the tap');
select pg_temp.put(jsonb_build_object('mode', 'team', 'guest', false, 'since', pg_temp.ago(5)));
select is(pg_temp.l('guest'), 'null'::jsonb, 'in the cleaning "since" is the team, not the guest');
select pg_temp.hist('rule', 24, '{"cmd": "aircon_off", "why": "check-out"}');
select is(pg_temp.l('guest'), pg_temp.ev(24, 'left'), 'in the cleaning: the check-out rule knows the time');
select pg_temp.hist('rule', 3, '{"cmd": "aircon_off", "why": "check-out"}');
select is(pg_temp.l('guest'), pg_temp.ev(24, 'left'), 'the check-out rule runs again after the cleaning: still the first time');
delete from public.unit_history where property_id = pg_temp.pid();

-- 4. Rule and aircon
select pg_temp.put();
select pg_temp.hist('rule', 300, '{"cmd": "cool_27", "why": "guest is out"}'), pg_temp.hist('rule', 250, '{"cmd": "purifier_on", "why": "it was off"}'), pg_temp.hist('rule', 249, '{"cmd": "lamp_on", "why": "page"}');
select pg_temp.hist('rule', 248, '{"cmd": "exhaust_on", "why": "guest came back"}'), pg_temp.hist('rule', 247, '{"cmd": "purifier_on", "why": "check-in armed"}');
select is(pg_temp.l('rule'), pg_temp.ev(300, 'away'), 'a rule for another device does not count'); select is(pg_temp.l('rule'), pg_temp.ev(300, 'away'), 'a repair and a tap in the app are not a rule'); select is(pg_temp.l('air'), pg_temp.ev(300, 'cool_27'), 'aircon: 27, not the lamp');
select pg_temp.hist('rule', 200, '{"cmd": "cool_25", "why": "gate opened"}');
select is(pg_temp.l('rule'), pg_temp.ev(200, 'back'), 'the gate opened in the stay: on return');
select pg_temp.put(jsonb_build_object('in_at', pg_temp.ago(199)));
select is(pg_temp.l('rule'), pg_temp.ev(200, 'arrival'), 'the gate opened one minute before the check-in: on arrival');
select pg_temp.put(jsonb_build_object('mode', 'empty', 'guest', false, 'left', pg_temp.ago(210)));
select is(pg_temp.l('rule'), pg_temp.ev(200, 'arrival'), 'the gate opened after the check-out: on arrival');
select pg_temp.hist('rule', 150, '{"cmd": "aircon_off", "why": "check-out"}'), pg_temp.hist('rule', 140, '{"cmd": "aircon_off", "why": "page"}');
select is(pg_temp.l('rule'), pg_temp.ev(150, 'checkout'), 'check-out'); select is(pg_temp.l('air'), pg_temp.ev(140, 'aircon_off'), 'aircon: a tap in the app counts');
select ok(not has_function_privilege('authenticated', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute'), 'the grants did not change');
select * from finish();
rollback;
