-- unit_control_20270224: switches from the app, the light call of Home Assistant, the new keys of the unit page. MADE-UP property, people and values only. Inside begin/rollback.
begin;
select plan(54);

-- 1. Rights
select ok(has_function_privilege('authenticated', 'public.unit_cmd_v1(text,text)', 'execute') and not has_function_privilege('anon', 'public.unit_cmd_v1(text,text)', 'execute'), 'commands: signed-in people only');
select ok(has_function_privilege('anon', 'public.unit_sync_v1(jsonb)', 'execute') and not has_function_privilege('authenticated', 'public.unit_sync_v1(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute'), 'the grants of the patched functions did not change');
select ok((select relrowsecurity from pg_class where oid = 'public.unit_commands'::regclass) and not has_table_privilege('authenticated', 'public.unit_commands', 'select')
  and not has_table_privilege('anon', 'public.unit_commands', 'select') and not has_table_privilege('authenticated', 'public.unit_commands', 'insert'), 'table: row security, no client');

-- 2. Fixture
insert into public.properties(id, name, is_active) values ('ee700000-0000-4000-8000-0000000000d1', 'Synthetic Control', true), ('ee700000-0000-4000-8000-0000000000d2', 'Synthetic Other', true);
insert into public.unit_link(property_id, key_sha256) values ('ee700000-0000-4000-8000-0000000000d1', encode(sha256(convert_to(repeat('c', 48), 'UTF8')), 'hex'));
insert into auth.users(id) select ('ee800000-0000-4000-8000-0000000000d' || n)::uuid from generate_series(1, 4) n;
insert into public.staff_access_profiles(user_id, role) values ('ee800000-0000-4000-8000-0000000000d1', 'owner'), ('ee800000-0000-4000-8000-0000000000d2', 'admin'),
  ('ee800000-0000-4000-8000-0000000000d3', 'cleaner'), ('ee800000-0000-4000-8000-0000000000d4', 'finance');
-- the owner too, so that the made-up unit is the first one each of them can see
delete from public.unit_link where property_id <> 'ee700000-0000-4000-8000-0000000000d1';
insert into public.staff_property_access(user_id, property_id) select ('ee800000-0000-4000-8000-0000000000d' || n)::uuid, 'ee700000-0000-4000-8000-0000000000d1' from generate_series(2, 4) n;
create function pg_temp.who(n int) returns void language sql as $$
  select set_config('request.jwt.claims', case when n is null then '' else json_build_object('sub', 'ee800000-0000-4000-8000-0000000000d' || n, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text end, true) $$;
create temp table j as select jsonb_build_object('live', true, 'cmd', 1, 'mode', 'empty', 'guest', false, 'net', '{"s": "ok", "at": 0}'::jsonb, 'doors', '{"main": {"s": "off", "at": 900}}'::jsonb, 'zones', '{"1": "off"}'::jsonb,
  'room', '{"t": 27.5, "h": 60}'::jsonb, 'pm', 9, 'lux', 12, 'w', 95, 'kwh', 3.2, 'plugs', '[{"k": "lamp", "w": 4}, {"k": "tv", "w": 0}]'::jsonb,
  'batt', '{"main": 90, "gate": 80, "button": 70, "bed": 60}'::jsonb, 'online', '{"gateway": true}'::jsonb, 'cuts', '{"power": [1, 2]}'::jsonb, 'backup', null,
  'ctl', '{"lamp": "on", "tv": "off", "stove": null, "kettle": "unavailable", "purifier": "off", "air": {"cmd": "cool_25", "at": 1000}}'::jsonb) b;
create function pg_temp.put(p_more jsonb default '{}', p_age interval default '30 seconds', p_drop text default '') returns void language sql as $$
  insert into public.unit_status(property_id, at, status) select 'ee700000-0000-4000-8000-0000000000d1', now() - p_age, (b - p_drop) || p_more from j
    on conflict (property_id) do update set at = excluded.at, status = excluded.status $$;
create function pg_temp.cmd(d text, a text) returns text language plpgsql as $$ declare v jsonb := public.unit_cmd_v1(d, a); begin return coalesce(v->>'reason', case when (v->>'ok')::boolean and v ? 'id' then 'ok' end); end $$;
create function pg_temp.sync(j jsonb, k text default repeat('c', 48)) returns jsonb language plpgsql as $$ begin
  perform set_config('request.headers', json_build_object('x-unit-key', k)::text, true); return public.unit_sync_v1(j); end $$;
create function pg_temp.st(p_role text) returns jsonb language sql as $$ select public.unit_status_at_v1('ee700000-0000-4000-8000-0000000000d1', p_role, now()) $$;
-- one row of a command, with its ages
create function pg_temp.row(d text, a text, p_age int, p_taken boolean default false, p_result text default null, p_pid uuid default 'ee700000-0000-4000-8000-0000000000d1') returns bigint language sql as $$
  insert into public.unit_commands(property_id, device, action, by_user, created_at, taken_at, result)
  values (p_pid, d, a, 'ee800000-0000-4000-8000-0000000000d1', now() - make_interval(secs => p_age), case when p_taken then now() - make_interval(secs => p_age) end, p_result) returning id $$;

-- 3. unit_cmd_v1: who and what
select pg_temp.put();
select pg_temp.who(3);
select is(pg_temp.cmd('lamp', 'on'), 'not_authorized', 'cleaner: no');
select pg_temp.who(4);
select is(pg_temp.cmd('lamp', 'on'), 'not_authorized', 'finance: no');
select pg_temp.who(null);
select is(pg_temp.cmd('lamp', 'on'), 'not_authorized', 'nobody signed in: no');
select pg_temp.who(1);
select is(array[pg_temp.cmd('fridge', 'off'), pg_temp.cmd('exhaust', 'on'), pg_temp.cmd('lamp', 'toggle'), pg_temp.cmd(null, 'on'), pg_temp.cmd('lamp', null)], array_fill('invalid_input'::text, array[5]), 'no fridge, no exhaust, no toggle, no empty value');
select pg_temp.put(p_age => '151 seconds');
select is(pg_temp.cmd('lamp', 'on'), 'offline', 'old report');
select pg_temp.put('{"net": {"s": "power_out", "at": 0}}');
select is(pg_temp.cmd('lamp', 'on'), 'offline', 'power cut');
select pg_temp.put(p_drop => 'cmd');
select is(pg_temp.cmd('lamp', 'on'), 'offline', 'Home Assistant without commands');
select pg_temp.put('{"live": false}');
select is(pg_temp.cmd('lamp', 'on'), 'test_mode', 'rules in test mode');
select is((select count(*)::int from public.unit_commands where property_id = 'ee700000-0000-4000-8000-0000000000d1'), 0, 'no refused call left a row');
select pg_temp.put();
select is(pg_temp.cmd('lamp', 'on'), 'ok', 'owner: yes');
select is(pg_temp.cmd('lamp', 'off'), 'busy', 'one open command for each device');
select pg_temp.who(2);
select is(pg_temp.cmd('aircon', 'off'), 'ok', 'admin: yes, another device');
update public.unit_commands set created_at = now() - interval '31 seconds' where device = 'lamp';
select is(pg_temp.cmd('lamp', 'off'), 'ok', 'an old command that nobody took does not block');
delete from public.unit_commands;
select pg_temp.row('tv', 'on', 200, true, 'done') from generate_series(1, 20);
select is(pg_temp.cmd('lamp', 'on'), 'too_many', '20 in 5 minutes');
delete from public.unit_commands;

-- 4. The light call
create temp table ids as select pg_temp.row('lamp', 'on', 5) young, pg_temp.row('tv', 'off', 31) old, pg_temp.row('tv', 'on', 1, p_pid => 'ee700000-0000-4000-8000-0000000000d2') other;
select pg_temp.put(p_age => '1 minute');
select is(pg_temp.sync('{"q": "cmd", "done": []}'), jsonb_build_object('as_of', extract(epoch from now())::bigint, 'cmds', jsonb_build_array(jsonb_build_object('id', (select young from ids), 'device', 'lamp', 'action', 'on', 'at', extract(epoch from now() - interval '5 seconds')::bigint))), 'only the young command of this unit');
select is(pg_temp.sync('{"q": "cmd"}')->'cmds', '[]'::jsonb, 'each command goes out once');
select is((select at from public.unit_status where property_id = 'ee700000-0000-4000-8000-0000000000d1'), now() - interval '1 minute', 'the report is not written');
select throws_ok($$select pg_temp.sync('{"q": "cmd"}', repeat('x', 48))$$, '42501', 'not_authorized', 'a wrong key');
select lives_ok($$select pg_temp.sync('{"q": "cmd", "done": "x"}'), pg_temp.sync('{"q": "cmd", "done": {"id": 1}}'), pg_temp.sync('{"q": "cmd", "done": [1, "a", null, [], {"id": "x", "r": "done"}, {"id": 99999999999999999999, "r": "done"}, {"r": 5}]}')$$, 'values of a wrong type are ignored');
update public.unit_commands set taken_at = now() where id = (select other from ids);
select pg_temp.sync(jsonb_build_object('q', 'cmd', 'done', jsonb_build_array(jsonb_build_object('id', other, 'r', 'done'), jsonb_build_object('id', old, 'r', 'done'), jsonb_build_object('id', young, 'r', 'expired')))) from ids;
select is((select count(*)::int from public.unit_commands where result is not null), 0, 'no result for another unit, for a row that was not taken, or for a word of the server');
select pg_temp.sync(jsonb_build_object('q', 'cmd', 'done', jsonb_build_array(jsonb_build_object('id', young, 'r', 'done')))) from ids;
select is((select result from public.unit_commands where id = (select young from ids)), 'done', 'the result of a taken command');
select pg_temp.sync(jsonb_build_object('q', 'cmd', 'done', jsonb_build_array(jsonb_build_object('id', young, 'r', 'no_answer')))) from ids;
select is((select result from public.unit_commands where id = (select young from ids)), 'done', 'a second result changes nothing');

delete from public.unit_commands;
create temp table two as select pg_temp.row('lamp', 'on', 5, true) lamp, pg_temp.row('tv', 'on', 1) tv;
select is(pg_temp.sync(jsonb_build_object('q', 'cmd', 'done', jsonb_build_array(jsonb_build_object('id', lamp, 'r', 'done'))))->'cmds', '[]'::jsonb, 'a call with results takes no command') from two;
select is(pg_temp.sync('{"q": "cmd", "done": []}')#>>'{cmds,0,id}', (select tv::text from two), 'the next empty call gets the TV');
select is(pg_temp.sync('{"q": "cmd", "done": null}')->'cmds', '[]'::jsonb, 'and only once');

-- 5. The minute call
delete from public.unit_commands;
create temp table o as select pg_temp.row('lamp', 'on', 91, true) lost, pg_temp.row('tv', 'on', 80, true) open, pg_temp.row('stove', 'on', 2678400, true, 'done') ancient;
create temp table full1 as select pg_temp.sync((select b from j)) a;
select is((select a - 'as_of' @> '{"cmd": 1, "lock_batt": 0, "lock_at": 0, "lock_on": 0}' and a ?& array['as_of', 'ci', 'co', 'nx', 'rdy', 'block', 'cut_from', 'cut_to', 'entry_staff', 'way', 'not_guest', 'empty'] from full1), true, 'minute answer: the old keys, cmd, and no lock data = 0');
select is((select result from public.unit_commands where id = (select lost from o)), 'expired', '91 seconds with no result: expired');
select ok((select result is null from public.unit_commands where id = (select open from o)) and not exists (select 1 from public.unit_commands where id = (select ancient from o)), '80 seconds stays open; 31 days is gone');
insert into public.door_lock_status(property_id, battery, battery_at, gateway_online) values ('ee700000-0000-4000-8000-0000000000d1', 40, '2028-03-01 08:00+08', true);
select ok(pg_temp.sync((select b from j)) @> jsonb_build_object('lock_batt', 40, 'lock_at', extract(epoch from '2028-03-01 08:00+08'::timestamptz)::bigint, 'lock_on', 1), 'minute answer: the lock');

-- 6. The unit page
delete from public.unit_commands;
select pg_temp.put('{"mode": "guest", "guest": true}');
select is(pg_temp.st('cleaner')->'batt', '{"lock": 40, "main": 90, "gate": 80}'::jsonb, 'cleaner in a stay: three batteries');
select ok(pg_temp.st('cleaner')->'cuts' = '{"power": [1, 2]}'::jsonb and not pg_temp.st('cleaner') ?| array['room', 'pm', 'on', 'ctl', 'log', 'can', 'online', 'plugs', 'zones', 'doors'], 'cleaner in a stay: power and internet, nothing more');
select ok(pg_temp.st('owner') ?& array['ctl', 'log', 'can'], 'owner in a stay: switches too');
select pg_temp.put();
select ok(pg_temp.st('cleaner')->'room' = '{"t": 27.5}'::jsonb and pg_temp.st('cleaner')->'pm' = '9'::jsonb and pg_temp.st('cleaner')->'on' = '["lamp"]'::jsonb and pg_temp.st('cleaner')->'batt' ? 'lock'
  and not pg_temp.st('cleaner') ?| array['ctl', 'log', 'can', 'online', 'plugs', 'w', 'kwh', 'lux'], 'cleaner, empty: temperature, dust, what is on');
select ok(pg_temp.st('cleaner') ?& array['ok', 'role', 'state', 'stay', 'at', 'now', 'check', 'test', 'co', 'next', 'net', 'since', 'doors', 'zones', 'zone_since', 'off'], 'cleaner: every old key is still there');
select ok(pg_temp.st('owner') ?& array['ok', 'role', 'state', 'stay', 'at', 'now', 'check', 'test', 'co', 'next', 'net', 'since', 'doors', 'zones', 'zone_since', 'off', 'name', 'early', 'room', 'pm', 'kwh', 'plugs_n', 'plugs', 'w', 'batt', 'online', 'cuts', 'backup', 'taps', 'lux'], 'owner: every old key is still there');
select is(pg_temp.st('owner')->'batt', '{"main": 90, "gate": 80, "button": 70, "bed": 60, "lock": 40, "keys": 70}'::jsonb, 'owner: lock battery, and keys from the old name');
select is(pg_temp.st('admin')->'online', '{"gateway": true, "lock": true}'::jsonb, 'lock online from the lock table');
select is(pg_temp.st('owner')->'ctl', '{"lamp": {"s": "on", "w": 4, "fail": false}, "tv": {"s": "off", "w": 0, "fail": false}, "stove": {"s": "none", "fail": false}, "kettle": {"s": "none", "fail": false}, "purifier": {"s": "off", "fail": false}, "air": {"cmd": "cool_25", "at": 1000}}'::jsonb, 'the switches: real state, watts, aircon');
select pg_temp.put('{"batt": {"keys": 55, "button": 70}, "ctl": {"air": {"cmd": "cool_27", "at": "x"}}}');
select ok(pg_temp.st('owner')#>>'{batt,keys}' = '55' and pg_temp.st('owner')#>'{ctl,air}' = '{"cmd": null, "at": null}'::jsonb, 'new battery name wins; a bad aircon value reads as none');
select pg_temp.put(p_drop => 'ctl');
select ok(not pg_temp.st('owner') ? 'ctl' and not pg_temp.st('cleaner') ? 'on' and pg_temp.st('owner') ? 'can', 'Home Assistant sent no switches: no ctl, no "on"');
select pg_temp.put();
select ok((pg_temp.st('owner')->>'can')::boolean, 'can: yes');
select pg_temp.put('{"live": false}');
select is(pg_temp.st('owner')->>'can', 'false', 'can: no in test mode');
select pg_temp.put(p_drop => 'cmd');
select is(pg_temp.st('owner')->>'can', 'false', 'can: no without commands');
select pg_temp.put(p_age => '151 seconds');
select is(pg_temp.st('owner')->>'can', 'false', 'can: no with an old report');

-- the guest is marked as checked in, Home Assistant still says empty
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values ('ee700000-0000-4000-8000-0000000000d1', 'zz-uc-1@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Zed One');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at) values ('ee700000-0000-4000-8000-0000000000d1', public.s137_stay_key_v1('zz-uc-1@test.invalid'), 'checked_in', 'stay', 'done', gen_random_uuid(), '2028-03-10 14:30+08');
insert into public.unit_status(property_id, at, status) select 'ee700000-0000-4000-8000-0000000000d1', '2028-03-10 14:59:30+08', b from j on conflict (property_id) do update set at = excluded.at, status = excluded.status;
select ok(x ? 'batt' and x ? 'cuts' and x->>'guest_in' = 'true' and not x ?| array['room', 'pm', 'on'], 'cleaner, guest checked in: no temperature, dust or "on"')
  from (select public.unit_status_at_v1('ee700000-0000-4000-8000-0000000000d1', 'cleaner', '2028-03-10 15:00+08') x) q;

-- 7. The last commands
select pg_temp.put();
select pg_temp.row('lamp', 'off', 10), pg_temp.row('tv', 'on', 31), pg_temp.row('stove', 'on', 39, true), pg_temp.row('kettle', 'on', 41, true);
select is((select jsonb_agg(x->'st') from jsonb_array_elements(pg_temp.st('owner')->'log') x), '["no_answer", "sending", "no_answer", "waiting"]'::jsonb, 'words by age, newest row first');
select ok((pg_temp.st('owner')#>>'{ctl,tv,fail}')::boolean and (pg_temp.st('owner')#>>'{ctl,kettle,fail}')::boolean and not (pg_temp.st('owner')#>>'{ctl,lamp,fail}')::boolean, 'fail: no answer, and the plug is not in the wanted state');
delete from public.unit_commands;
select pg_temp.row('aircon', 'on', 100, true, 'sent'), pg_temp.row('lamp', 'on', 90, true, 'no_answer'), pg_temp.row('tv', 'on', 80, true, 'refused'), pg_temp.row('stove', 'on', 70, true, 'expired'), pg_temp.row('purifier', 'on', 60, true, 'done');
select is((select jsonb_agg(x->'st') from jsonb_array_elements(pg_temp.st('owner')->'log') x), '["done", "no_answer", "refused", "no_answer"]'::jsonb, 'four rows only; expired reads as no answer');
select ok(not (pg_temp.st('owner')#>>'{ctl,lamp,fail}')::boolean, 'no fail when the plug is in the wanted state after all');
select ok((select x ?& array['id', 'at', 'device', 'action', 'who', 'st'] and length(x->>'who') > 0 from jsonb_array_elements(pg_temp.st('owner')->'log') x limit 1), 'a log row: what, who and when');
delete from public.unit_commands;
select pg_temp.row('lamp', 'on', 90000, true, 'done');
select is(pg_temp.st('owner')->'log', '[]'::jsonb, 'older than 24 hours: not listed');

select * from finish();
rollback;
