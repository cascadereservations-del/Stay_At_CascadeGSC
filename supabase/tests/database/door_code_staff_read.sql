-- door_code_staff_read_20270206: the cleaner's view-only door code on the guest cards (the stay in the house now and the next arrival).
-- MADE-UP property, people, stays and codes only (5307, 6150 are invented). Inside begin/rollback. Dates count from today in Manila; the stays are placed so
-- that "now" and "next" do not depend on the hour (in since yesterday until the day after tomorrow; the next one arrives in three days).
begin;
select plan(32);

-- 1. Shape and rights
select ok((select p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 's' from pg_proc p where p.oid = 'public.staff_door_code_peek_v1(text)'::regprocedure),
          'peek: security definer, empty search_path, read only (stable)');
select ok(has_function_privilege('authenticated', 'public.staff_door_code_peek_v1(text)', 'execute') and not has_function_privilege('anon', 'public.staff_door_code_peek_v1(text)', 'execute')
          and not has_function_privilege('service_role', 'public.staff_door_code_peek_v1(text)', 'execute'), 'peek: signed-in people only');

-- 2. Fixture: one made-up property, nine made-up people, four made-up stays
insert into public.properties(id, name, is_active) values ('dd500000-0000-4000-8000-0000000000a1', 'Synthetic Door Peek', true);
insert into auth.users(id) select ('dd600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 8) n;
insert into public.staff_access_profiles(user_id, role, disabled_at) values
  ('dd600000-0000-4000-8000-0000000000a1', 'owner', null), ('dd600000-0000-4000-8000-0000000000a2', 'admin', null), ('dd600000-0000-4000-8000-0000000000a3', 'cleaner', null),
  ('dd600000-0000-4000-8000-0000000000a4', 'supplies', null), ('dd600000-0000-4000-8000-0000000000a5', 'finance', null), ('dd600000-0000-4000-8000-0000000000a6', 'inspector', null),
  ('dd600000-0000-4000-8000-0000000000a7', 'maintenance', null), ('dd600000-0000-4000-8000-0000000000a8', 'cleaner', now() - interval '1 day');
insert into public.staff_property_access(user_id, property_id)
select ('dd600000-0000-4000-8000-0000000000a' || n)::uuid, 'dd500000-0000-4000-8000-0000000000a1' from generate_series(2, 8) n;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
select 'dd500000-0000-4000-8000-0000000000a1', v.uid, v.src, 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.name
from (values
  ('zz-dp-past@test.invalid',  'airbnb', -6, -3, 'Zp Past'),                                     -- left three days ago
  ('zz-dp-now@test.invalid',   'airbnb', -1,  2, 'Zn Now'),                                      -- in the house now
  ('direct:dd700000-0000-4000-8000-0000000000d1', 'direct', 3, 5, 'Zx Next'),                   -- the next arrival (direct)
  ('zz-dp-later@test.invalid', 'airbnb',  8, 10, 'Zl Later')                                     -- after the next one
) v(uid, src, a, b, name);

create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.keys(j jsonb) returns text language sql immutable as $$ select string_agg(k, ',' order by k) from jsonb_object_keys(j) k $$;

-- 3. Cleaner before any code: the next arrival needs one (required), the digits are empty
select pg_temp.who('dd600000-0000-4000-8000-0000000000a3');
select set_config('role', 'authenticated', true);
select ok(public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "slot": "next", "code": null, "lock_status": null, "required": true, "tested": false, "sent": false}',
          'cleaner, next arrival, no code yet: no digits, required');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') @> '{"ok": true, "slot": "now", "code": null, "required": false}',
          'cleaner, the stay in the house, no code: no digits, not required (already in)');

-- 4. Owner and admin set the codes (unchanged functions); the lock takes the one in the house
select pg_temp.who('dd600000-0000-4000-8000-0000000000a1');
select is(public.staff_door_code_set_v1('zz-dp-now@test.invalid', '5307') ->> 'code', '5307', 'owner: sets the code of the stay in the house');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a2');
select is(public.staff_door_code_set_v1('direct:dd700000-0000-4000-8000-0000000000d1', '6150') ->> 'code', '6150', 'admin: sets the next arrival''s code');
select is(public.staff_door_code_set_v1('zz-dp-later@test.invalid', '3946') ->> 'code', '3946', 'admin: sets a later stay''s code');
reset role;
update public.door_codes set lock_status = 'on_lock', on_lock_at = now() - interval '2 days', tested_at = now() - interval '1 day', sent_at = now() - interval '2 days'
 where stay_uid = 'zz-dp-now@test.invalid' and removed_at is null;
select set_config('dp.ev', (select count(*) from public.door_code_events)::text, true);

-- 5. Owner and admin: no peek (they read the full card), and their card is as before
select pg_temp.who('dd600000-0000-4000-8000-0000000000a1');
select set_config('role', 'authenticated', true);
select is(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') ->> 'reason', 'not_authorized', 'owner: the peek is the cleaner''s only');
select ok(public.staff_door_code_v1('zz-dp-now@test.invalid') @> '{"ok": true, "code": "5307", "lock_status": "on_lock"}' and public.staff_door_code_v1('zz-dp-now@test.invalid') ? 'history_n',
          'owner: the full card as before (code, lock state, history count)');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a2');
select is(public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') ->> 'reason', 'not_authorized', 'admin: the peek is the cleaner''s only');
select ok(public.staff_door_code_v1('direct:dd700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "code": "6150", "lock_status": "pending", "lock_error": "Waiting for the lock test"}',
          'admin: the full card as before (waiting for the lock test)');

-- 6. Cleaner: the stay in the house and the next arrival, digits and state only
select pg_temp.who('dd600000-0000-4000-8000-0000000000a3');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') @> '{"ok": true, "slot": "now", "code": "5307", "lock_status": "on_lock", "tested": true, "sent": true, "required": false}',
          'cleaner, now: the digits, on the lock, tested, sent');
select ok(public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "slot": "next", "code": "6150", "lock_status": "pending", "lock_writes": false, "tested": false, "sent": false, "sends_itself": false, "required": false}',
          'cleaner, next: the digits while lock writes are off (waiting for the lock test)');
select is(pg_temp.keys(public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1')), 'code,lock_status,lock_writes,ok,required,sends_itself,sent,slot,tested',
          'cleaner: nothing else (no history, no message, no lock name, no window, no proposal)');
select ok(public.staff_door_code_peek_v1('zz-dp-later@test.invalid') = '{"ok": false, "reason": "not_now_or_next"}', 'cleaner, a later stay: refused, no digits');
select ok(public.staff_door_code_peek_v1('zz-dp-past@test.invalid') = '{"ok": false, "reason": "not_now_or_next"}', 'cleaner, a past stay: refused');
select is(public.staff_door_code_peek_v1('zz-dp-nobody@test.invalid') ->> 'reason', 'stay_not_found', 'cleaner, no such stay: stay_not_found');
select ok(public.staff_door_code_v1('direct:dd700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "code": null, "test_day": false}',
          'cleaner: the test step is unchanged (no digits there before the test day)');
select is(public.staff_door_code_set_v1('direct:dd700000-0000-4000-8000-0000000000d1', '2580') ->> 'reason', 'not_authorized', 'cleaner: still cannot set a code');
select is(public.staff_door_code_sent_v1('direct:dd700000-0000-4000-8000-0000000000d1', true) ->> 'reason', 'not_authorized', 'cleaner: still cannot mark it sent');
select is(public.staff_door_code_allow_v1('direct:dd700000-0000-4000-8000-0000000000d1') ->> 'reason', 'not_authorized', 'cleaner: still cannot allow check-in now');

-- 7. The switches: send by itself (direct), and the whole feature off
reset role;
update public.app_settings set value = value || '{"auto_send_direct": true}'::jsonb where key = 'door_codes';
select set_config('role', 'authenticated', true);
select is(public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') -> 'sends_itself', 'true'::jsonb, 'cleaner: a direct stay that sends by itself says so');
reset role;
update public.app_settings set value = value || '{"enabled": false}'::jsonb where key = 'door_codes';
select set_config('role', 'authenticated', true);
select is(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') ->> 'reason', 'off', 'cleaner: door codes switched off, nothing');
reset role;
update public.app_settings set value = value || '{"enabled": true, "auto_send_direct": false}'::jsonb where key = 'door_codes';
select set_config('role', 'authenticated', true);

-- 8. Every other role: no peek, for any stay
select pg_temp.who('dd600000-0000-4000-8000-0000000000a4');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') = '{"ok": false, "reason": "not_authorized"}'
          and public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') = '{"ok": false, "reason": "not_authorized"}', 'supplies: no row');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a5');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') = '{"ok": false, "reason": "not_authorized"}'
          and public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') = '{"ok": false, "reason": "not_authorized"}', 'finance: no row');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a6');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') = '{"ok": false, "reason": "not_authorized"}'
          and public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') = '{"ok": false, "reason": "not_authorized"}', 'inspector: no row (as today)');
select is(public.staff_door_code_v1('zz-dp-now@test.invalid') ->> 'reason', 'not_authorized', 'inspector: no door code read at all (as today)');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a7');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') = '{"ok": false, "reason": "not_authorized"}'
          and public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') = '{"ok": false, "reason": "not_authorized"}', 'maintenance: no row (as today)');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a8');
select is(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') ->> 'reason', 'not_authorized', 'a switched-off cleaner account: nothing');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a9');
select is(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') ->> 'reason', 'not_authorized', 'a signed-in stranger: nothing');
select set_config('role', 'anon', true);
select throws_ok($$select public.staff_door_code_peek_v1('zz-dp-now@test.invalid')$$, '42501', null, 'anon cannot call it');
reset role;

select is((select count(*) from public.door_code_events)::text, current_setting('dp.ev'), 'reading writes nothing (no event)');

select * from finish();
rollback;
