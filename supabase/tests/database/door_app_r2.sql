-- door_app_r2_20270216: api_roles, the lock press, Door activity and the tested answer. MADE-UP people, property and codes only. Inside begin/rollback.
begin;
select plan(23);
insert into auth.users (id) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 3) n;
insert into public.staff_access_profiles (user_id, role) values ('ee600000-0000-4000-8000-0000000000a1', 'owner'), ('ee600000-0000-4000-8000-0000000000a2', 'cleaner'), ('ee600000-0000-4000-8000-0000000000a3', 'supplies');
insert into public.properties (id, name, is_active) values ('ee500000-0000-4000-8000-0000000000a1', 'Synthetic Door R2', true);
insert into public.staff_property_access (user_id, property_id) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid, 'ee500000-0000-4000-8000-0000000000a1' from generate_series(1, 3) n;
update public.entry_points set active = false;
insert into public.entry_points (entry_key, property_id, label) values ('zz_test_door', 'ee500000-0000-4000-8000-0000000000a1', 'Zz door');
update public.entry_settings set paused = false, staff_on = true where id;
insert into public.entry_grants (user_id, entry_key, key_name) select ('ee600000-0000-4000-8000-0000000000a' || n)::uuid, 'zz_test_door', 'zz_key' from generate_series(1, 2) n;

select ok((select api_roles = '{}' from public.entry_settings where id), 'api_roles is empty on release');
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
select * from finish();
rollback;
