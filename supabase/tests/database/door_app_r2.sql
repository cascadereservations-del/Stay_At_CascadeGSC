-- door_app_r2_20270216: api_roles, the lock press, Door activity and the tested answer. MADE-UP people, property and codes only. Inside begin/rollback.
begin;
select plan(35);
delete from public.door_lock_records; delete from public.door_sensor_lines; -- a copy of the live database has rows; the test ends with rollback
insert into auth.users (id) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 3) n;
insert into public.staff_access_profiles (user_id, role) values ('ee600000-0000-4000-8000-0000000000a1', 'owner'), ('ee600000-0000-4000-8000-0000000000a2', 'cleaner'), ('ee600000-0000-4000-8000-0000000000a3', 'supplies');
update public.properties set is_active = false; -- on a copy of real data the lock's property would be the real one
insert into public.properties (id, name, is_active) values ('ee500000-0000-4000-8000-0000000000a1', 'Synthetic Door R2', true);
insert into public.staff_property_access (user_id, property_id) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid, 'ee500000-0000-4000-8000-0000000000a1' from generate_series(1, 3) n;
update public.entry_points set active = false;
insert into public.entry_points (entry_key, property_id, label) values ('zz_test_door', 'ee500000-0000-4000-8000-0000000000a1', 'Zz door');
update public.entry_settings set paused = false, staff_on = true where id;
insert into public.entry_grants (user_id, entry_key, key_name) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid, 'zz_test_door', 'zz_key' from generate_series(1, 2) n;

select is((select column_default from information_schema.columns where table_schema = 'public' and table_name = 'entry_settings' and column_name = 'api_roles'), '''{}''::text[]', 'api_roles is empty unless the owner sets it');
update public.entry_settings set api_roles = '{}' where id; -- a copy of the live database has the owner's choice
select is(public.entry_unlock_gate_v1('ee600000-0000-4000-8000-0000000000a1', 'zz_test_door', gen_random_uuid(), 'lock') ->> 'reason', 'no_api', 'no role in the list: no lock');
update public.entry_settings set api_roles = '{owner}' where id;
select ok((public.entry_my_buttons_v1('ee600000-0000-4000-8000-0000000000a1') ->> 'api')::boolean and not (public.entry_my_buttons_v1('ee600000-0000-4000-8000-0000000000a2') ->> 'api')::boolean, 'api only for the listed role');
select ok((public.entry_unlock_gate_v1('ee600000-0000-4000-8000-0000000000a1', 'zz_test_door', 'ee700000-0000-4000-8000-000000000001') ->> 'api')::boolean, 'unlock: the three-argument call still works');
select ok((public.entry_unlock_gate_v1('ee600000-0000-4000-8000-0000000000a1', 'zz_test_door', 'ee700000-0000-4000-8000-000000000002', 'lock') ->> 'ok')::boolean, 'a lock right after an unlock is not too soon');
select is(public.entry_unlock_gate_v1('ee600000-0000-4000-8000-0000000000a1', 'zz_test_door', gen_random_uuid(), 'lock') ->> 'reason', 'too_soon', 'two locks are');
select ok((public.entry_unlock_finish_v1('ee700000-0000-4000-8000-000000000002', 'locked', 'locked') ->> 'ok')::boolean, 'a lock line finishes as locked');
select ok((public.entry_unlock_finish_v1('ee700000-0000-4000-8000-000000000001', 'not_opened', 'api_err_m3003') ->> 'ok')::boolean, 'a reason with digits is kept');

select ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_lock_records' and column_name in ('code', 'digits')), 'no digits column');
select ok(not has_table_privilege('authenticated', 'public.door_lock_records', 'select') and not has_table_privilege('service_role', 'public.door_lock_records', 'insert'), 'no direct table access');
select ok(not has_function_privilege('authenticated', 'public.door_lock_records_put_v1(jsonb,uuid)', 'execute') and has_function_privilege('authenticated', 'public.staff_door_activity_v1(integer)', 'execute')
  and not has_function_privilege('anon', 'public.staff_door_activity_v1(integer)', 'execute') and not has_function_privilege('anon', 'public.staff_door_code_tested_said_v1(text,text)', 'execute'), 'grants');

create function pg_temp.line(p_type int, p_action text, p_method text, p_code text) returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object('id', (extract(epoch from now())::bigint * 1000)::text || '-' || p_type || '-1', 'at_ms', extract(epoch from now())::bigint * 1000,
    'action', p_action, 'method', p_method, 'code', p_code)) $$;
select is(public.door_lock_records_put_v1(pg_temp.line(4, 'failed', 'passcode', '0000'), 'ee500000-0000-4000-8000-0000000000a1'), 1, 'a wrong code is one line');
select public.door_lock_records_put_v1(pg_temp.line(4, 'failed', 'passcode', '0000'), 'ee500000-0000-4000-8000-0000000000a1');
select is((select count(*)::int from public.door_lock_records where property_id = 'ee500000-0000-4000-8000-0000000000a1'), 1, 'safe to run again');
select ok((select who is null and stay_uid is null from public.door_lock_records where property_id = 'ee500000-0000-4000-8000-0000000000a1'), 'a wrong code names nobody');

insert into public.calendar_events (property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-r2-1@test.invalid', 'airbnb', 'confirmed', public.manila_today(), public.manila_today() + 2, 'Zed One'),
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-r2-2@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 9, public.manila_today() + 11, 'Yan Two');
insert into public.door_codes (property_id, stay_uid, code, kind, valid_from, valid_to, lock_status) values
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-r2-1@test.invalid', '0000', 'custom', now() - interval '1 hour', now() + interval '2 days', 'on_lock'),
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-r2-2@test.invalid', '1111', 'custom', now() + interval '9 days', now() + interval '11 days', 'on_lock');
create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;

select pg_temp.who('ee600000-0000-4000-8000-0000000000a3');
select is(public.staff_door_code_tested_said_v1('zz-r2-1@test.invalid', 'yes') ->> 'reason', 'not_authorized', 'supplies cannot answer');
select pg_temp.who('ee600000-0000-4000-8000-0000000000a2');
select is(public.staff_door_code_tested_said_v1('zz-r2-2@test.invalid', 'yes') ->> 'reason', 'not_checkin_day', 'a cleaner: not a later stay');
select is(public.staff_door_activity_v1() ->> 'reason', 'not_authorized', 'a cleaner cannot read Door activity');
select is(public.staff_door_code_tested_said_v1('zz-r2-1@test.invalid', 'no') ->> 'said', 'no', 'a cleaner answers for today''s stay');
select ok((select tested_at is null from public.door_codes where stay_uid = 'zz-r2-1@test.invalid'), 'an answer never sets tested_at');
select pg_temp.who('ee600000-0000-4000-8000-0000000000a1');
select is(public.staff_door_code_tested_said_v1('zz-r2-2@test.invalid', 'yes') ->> 'reason', 'not_started', 'no answer before the code starts');
select is(public.staff_door_activity_v1(5) ->> 'ok', 'true', 'the owner reads Door activity');
insert into public.door_code_events (door_code_id, kind) select id, 'entry' from public.door_codes where stay_uid = 'zz-r2-1@test.invalid';
select ok(public.staff_door_code_tested_said_v1('zz-r2-1@test.invalid', 'yes') ->> 'proof_at' is not null, 'the lock record shows');
select is(public.staff_door_code_tested_said_v1('zz-r2-1@test.invalid') ->> 'said', 'no', 'and it wins: the answer is not written over it');
-- the cleaner's passcode opening keeps the first name and the stay
create function pg_temp.rec(p_ago int, p_action text, p_method text, p_code text default null, p_type int default 4) returns integer language sql as $$
  select public.door_lock_records_put_v1(jsonb_build_array(jsonb_build_object('id', ((extract(epoch from now())::bigint - p_ago) * 1000)::text || '-' || p_type || '-' || case when p_action = 'failed' then 0 else 1 end,
    'at_ms', (extract(epoch from now())::bigint - p_ago) * 1000, 'action', p_action, 'method', p_method, 'code', p_code)), 'ee500000-0000-4000-8000-0000000000a1') $$;
select pg_temp.rec(5, 'open', 'passcode', '0000');
select is((select row(who, stay_uid)::text from public.door_lock_records where method = 'passcode' and action = 'open'), row('Zed'::text, 'zz-r2-1@test.invalid'::text)::text, 'a passcode opening: first name and stay');

-- an opening with the earlier code is no proof for a new code
delete from public.door_lock_records;
insert into public.calendar_events (property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-r2-3@test.invalid', 'airbnb', 'confirmed', public.manila_today(), public.manila_today() + 2, 'Xi Three');
insert into public.door_codes (property_id, stay_uid, code, kind, valid_from, valid_to, lock_status, set_at) values
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-r2-3@test.invalid', '2222', 'custom', now() - interval '2 hours', now() + interval '2 days', 'on_lock', now() - interval '2 hours');
select pg_temp.rec(1800, 'open', 'passcode', '2222');
update public.door_codes set removed_at = now(), removed_reason = 'changed' where code = '2222';
insert into public.door_codes (property_id, stay_uid, code, kind, valid_from, valid_to, lock_status) values
  ('ee500000-0000-4000-8000-0000000000a1', 'zz-r2-3@test.invalid', '3333', 'custom', now() - interval '2 hours', now() + interval '2 days', 'on_lock');
select ok((select r ->> 'proof_at' is null and r ->> 'said' = 'no' from public.staff_door_code_tested_said_v1('zz-r2-3@test.invalid', 'no') r), 'old code opened, code changed: no proof, the No is saved');

-- D-499: door sensor lines
select ok(not has_table_privilege('authenticated', 'public.door_sensor_lines', 'select') and not has_table_privilege('anon', 'public.door_sensor_lines', 'select') and not has_table_privilege('service_role', 'public.door_sensor_lines', 'insert'), 'sensor lines: no direct access');
insert into public.unit_link (property_id, key_sha256) values ('ee500000-0000-4000-8000-0000000000a1', encode(sha256(convert_to(repeat('z', 48), 'UTF8')), 'hex'))
  on conflict (property_id) do update set key_sha256 = excluded.key_sha256;
create function pg_temp.sync(p_doors jsonb) returns jsonb language plpgsql as $$ begin
  perform set_config('request.headers', json_build_object('x-unit-key', repeat('z', 48))::text, true);
  return public.unit_sync_v1(jsonb_build_object('mode', 'guest', 'net', jsonb_build_object('s', 'ok'), 'doors', p_doors)); end $$;
create function pg_temp.t(p_ago int) returns bigint language sql as $$ select extract(epoch from now())::bigint - p_ago $$;
select ok(pg_temp.sync('{"main": {"s": "off"}, "gate": {"s": "off"}}') ? 'as_of' and (select count(*) = 0 from public.door_sensor_lines), 'no o and c yet: the report works, no line');
create temp table d as select jsonb_build_object('main', jsonb_build_object('s', 'off', 'o', pg_temp.t(600), 'c', pg_temp.t(590)), 'gate', jsonb_build_object('s', 'off', 'o', 0, 'c', pg_temp.t(90000))) j;
select pg_temp.sync((select j from d)); select pg_temp.sync((select j from d));
select pg_temp.sync(jsonb_build_object('main', jsonb_build_object('s', 'off', 'o', pg_temp.t(-3600), 'c', 'soon'), 'gate', jsonb_build_object('s', 'on', 'o', pg_temp.t(500))));
select is((select string_agg(door || ' ' || action, ', ' order by at) from public.door_sensor_lines), 'main open, main close, gate open', 'a line once; 0, old, future and words are ignored');
select ok((select r #> '{doors,main}' = '{"s": "off"}' and r #> '{doors,gate}' = '{"s": "on"}' from public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000a1', 'owner', now()) r), 'owner in a stay: no door times with the new keys');
select ok(not public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000a1', 'cleaner', now()) ? 'doors', 'cleaner in a stay: no doors');
select pg_temp.sync((select j from d)), set_config('request.headers', '', true);
update public.unit_status set status = status || '{"mode": "empty"}' where property_id = 'ee500000-0000-4000-8000-0000000000a1';
select ok(not (select status::text from public.unit_status where property_id = 'ee500000-0000-4000-8000-0000000000a1') ~ '"[oc]":', 'the stored report has no o and c, so no screen gets them');

-- the lock adds who to a main door line
delete from public.door_lock_records;
select pg_temp.rec(650, 'open', 'app', null, 1); select pg_temp.rec(620, 'open', 'passcode', '0000');
select pg_temp.rec(400, 'failed', 'passcode', '0000'); select pg_temp.rec(300, 'close', 'auto', null, 11);
select is((select string_agg(concat_ws(' ', x ->> 'door', x ->> 'action', x ->> 'method', x ->> 'who'), ', ' order by n)
   from jsonb_array_elements(public.staff_door_activity_v1(20) -> 'rows') with ordinality e(x, n)),
  'close auto, failed passcode, gate open, main close, main open passcode Zed, open app', 'sensor lines are the base; one lock record joins one line');
delete from public.door_lock_records; select pg_temp.rec(550, 'open', 'key'); select pg_temp.rec(499, 'open', 'card', null, 7); -- not the gate's second: a tie is sorted by id
select is((select string_agg(concat_ws(' ', x ->> 'door', x ->> 'action', x ->> 'method'), ', ' order by n)
   from jsonb_array_elements(public.staff_door_activity_v1(20) -> 'rows') with ordinality e(x, n)), 'open card, gate open, main close, main open key', 'up to 1 minute after the door: joined; later: its own line');

alter table public.door_sensor_lines add constraint zz_break check (false) not valid;
select ok(pg_temp.sync(jsonb_build_object('main', jsonb_build_object('s', 'on', 'o', pg_temp.t(10)))) ? 'as_of', 'a failing door line never breaks the report');
update public.entry_settings set owner_user_id = 'ee600000-0000-4000-8000-0000000000a1' where id;
insert into public.entry_unlock_log (request_id, user_id, entry_key, key_name, action, result, started_at)
values (gen_random_uuid(), 'ee600000-0000-4000-8000-0000000000a1', 'front_door', 'main', 'lock', 'locked', now());
select is(public.entry_owner_overview_v1('ee600000-0000-4000-8000-0000000000a1') -> 'log' -> 0 ->> 'action', 'lock', 'the owner log says which press it was');
select * from finish();
rollback;
