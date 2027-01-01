-- unit_history_20270304: the history of the Unit tab. MADE-UP property and people only. Inside begin/rollback.
begin;
select plan(17);

-- 1. Rights
select ok(has_function_privilege('anon', 'public.unit_history_put_v1(jsonb)', 'execute') and not has_function_privilege('authenticated', 'public.unit_history_put_v1(jsonb)', 'execute'), 'put: only the public API key, with the HA key in a header');
select ok(has_function_privilege('authenticated', 'public.unit_history_v1()', 'execute') and not has_function_privilege('anon', 'public.unit_history_v1()', 'execute'), 'read: signed-in people only');
select ok(not has_table_privilege('authenticated', 'public.unit_history', 'select') and not has_table_privilege('anon', 'public.unit_history', 'select')
  and (select relrowsecurity from pg_class where oid = 'public.unit_history'::regclass), 'the table has row security and no client grant');

-- 2. Fixture
insert into public.properties(id, name, is_active) values ('ee500000-0000-4000-8000-0000000000b1', 'Synthetic Unit', true);
insert into public.unit_link(property_id, key_sha256) values ('ee500000-0000-4000-8000-0000000000b1', encode(sha256(convert_to(repeat('z', 48), 'UTF8')), 'hex'));
-- the owner can see every property and unit_caller_v1 takes the lowest linked one: only the made-up unit stays linked (rolled back)
delete from public.unit_link where property_id <> 'ee500000-0000-4000-8000-0000000000b1';
insert into auth.users(id) select ('ee700000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 5) n;
insert into public.staff_access_profiles(user_id, role, disabled_at) values ('ee700000-0000-4000-8000-0000000000a1', 'owner', null), ('ee700000-0000-4000-8000-0000000000a2', 'admin', null),
  ('ee700000-0000-4000-8000-0000000000a3', 'cleaner', null), ('ee700000-0000-4000-8000-0000000000a4', 'finance', null), ('ee700000-0000-4000-8000-0000000000a5', 'admin', now() - interval '1 day');
insert into public.staff_property_access(user_id, property_id) select ('ee700000-0000-4000-8000-0000000000a' || n)::uuid, 'ee500000-0000-4000-8000-0000000000b1' from generate_series(2, 5) n;
insert into public.door_lock_records(property_id, record_id, at, action, method, who) values ('ee500000-0000-4000-8000-0000000000b1', '1700000000000-1-1', now() - interval '1 hour', 'open', 'passcode', 'Zed Secret');
create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.put(k text, j jsonb) returns jsonb language plpgsql as $$ begin
  perform set_config('request.headers', json_build_object('x-unit-key', k)::text, true); return public.unit_history_put_v1(j); end $$;
create temp table j as select jsonb_build_object('from', e - 3600, 'to', e + 60, 'rows', jsonb_build_array(
  jsonb_build_array('bed', e - 600, '{"t": 25.5, "h": 60}'::jsonb), jsonb_build_array('bed', e - 600, '{"t": 25.5, "h": 60}'::jsonb), jsonb_build_array('k10', e - 900, '{"t": 27}'::jsonb),
  jsonb_build_array('rule', e - 500, '{"cmd": "aircon_off", "why": "guest is out", "d": 0.6}'::jsonb), jsonb_build_array('bed', e - 7200, '{"t": 1}'::jsonb))) b
  from (select extract(epoch from now())::bigint e) x;

-- 3. Write
select pg_temp.who('ee700000-0000-4000-8000-0000000000a1');
select is(public.unit_history_v1()->>'empty', 'true', 'no rows: empty');
select throws_ok($$ select pg_temp.put(repeat('y', 48), (select b from j)) $$, '42501', 'not_authorized', 'wrong key');
select throws_ok($$ select pg_temp.put(repeat('z', 48), '{"from": 1, "to": 2000000, "rows": []}') $$, '22023', 'bad_history', 'window over 9 days');
select is(pg_temp.put(repeat('z', 48), (select b from j))->>'rows', '3', 'a double row counts once, a row outside the window is not written');
select is(pg_temp.put(repeat('z', 48), (select b from j))->>'rows', '3', 'the same send again replaces');
select is((select count(*)::int from public.unit_history where property_id = 'ee500000-0000-4000-8000-0000000000b1'), 3, 'three rows');

-- 4. Read, each role
select pg_temp.who('ee700000-0000-4000-8000-0000000000a1');
select ok(public.unit_history_v1() @> '{"ok": true, "role": "owner"}' and jsonb_array_length(public.unit_history_v1()->'bed') = 1
  and public.unit_history_v1()#>>'{rules,0,1}' = 'aircon_off' and public.unit_history_v1()#>>'{lock,0,2}' = 'passcode', 'owner: data');
select ok(public.unit_history_v1()::text not like '%Zed Secret%', 'no name from the lock records');
select pg_temp.who('ee700000-0000-4000-8000-0000000000a2');
select is(public.unit_history_v1()->>'ok', 'true', 'admin: data');
select pg_temp.who('ee700000-0000-4000-8000-0000000000a3');
select is(public.unit_history_v1(), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'cleaner: refused');
select pg_temp.who('ee700000-0000-4000-8000-0000000000a4');
select is(public.unit_history_v1(), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'finance: refused');
select pg_temp.who('ee700000-0000-4000-8000-0000000000a5');
select is(public.unit_history_v1(), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'disabled admin: refused');

select * from finish();
rollback;
