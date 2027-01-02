-- door_code_staff_read_20270206: the cleaner's view-only door code on the guest cards (the stay in the house now and the next arrival).
-- MADE-UP property, people, stays and codes only (5307, 6150 are invented). Inside begin/rollback. Dates count from today in Manila; the stays are placed so
-- that "now" and "next" do not depend on the hour (in since yesterday until the day after tomorrow; the next one arrives in three days).
begin;
select plan(82);
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes'; -- a copy of the live database has the owner's choice

-- 1. Shape and rights
select ok((select p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 's' from pg_proc p where p.oid = 'public.staff_door_code_peek_v1(text)'::regprocedure),
          'peek: security definer, empty search_path, read only (stable)');
select ok(has_function_privilege('authenticated', 'public.staff_door_code_peek_v1(text)', 'execute') and not has_function_privilege('anon', 'public.staff_door_code_peek_v1(text)', 'execute')
          and not has_function_privilege('service_role', 'public.staff_door_code_peek_v1(text)', 'execute'), 'peek: signed-in people only');

-- 2. Fixture: one made-up property, eight made-up staff accounts (one switched off; a ninth uid, a9, signs in with no account), four made-up stays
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
select ok(public.staff_door_code_v1('direct:dd700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "code": "6150", "lock_status": "pending", "lock_error": null}',
          'admin: the full card (door_lock_codes_20270206: no "Waiting for the lock test")');

-- 6. Cleaner: the stay in the house and the next arrival, digits and state only
select pg_temp.who('dd600000-0000-4000-8000-0000000000a3');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') @> '{"ok": true, "slot": "now", "code": null, "lock": "not_found", "lock_status": "on_lock", "tested": true, "sent": true, "required": false}',
          'cleaner, now: no lock list read yet: no digits, "Not in the lock''s list" (door_lock_codes_20270206: the lock list decides)');
select ok(public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "slot": "next", "code": null, "lock": "not_found", "lock_status": "pending", "lock_writes": false, "tested": false, "sent": false, "sends_itself": false, "required": false}',
          'cleaner, next: not in the lock''s list: no digits (door_lock_codes_20270206)');
select is(pg_temp.keys(public.staff_door_code_peek_v1('direct:dd700000-0000-4000-8000-0000000000d1')), 'code,lock,lock_status,lock_writes,ok,required,sends_itself,sent,slot,tested',
          'cleaner: nothing else (no history, no message, no lock name, no window, no proposal)');
select ok(public.staff_door_code_peek_v1('zz-dp-later@test.invalid') = '{"ok": false, "reason": "not_now_or_next"}', 'cleaner, a later stay: refused, no digits');
select ok(public.staff_door_code_peek_v1('zz-dp-past@test.invalid') = '{"ok": false, "reason": "not_now_or_next"}', 'cleaner, a past stay: refused');
select ok(public.staff_door_code_peek_v1('zz-dp-nobody@test.invalid') = '{"ok": false, "reason": "not_now_or_next"}', 'cleaner, no such stay: the same answer as a stay out of range (no existence leak)');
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

-- 9. The clock's edges (door_code_peek_at_v1 at a given Manila moment; the peek passes now). A second made-up property, far in the future so today
--    never matters: A in until D 11:00, B in from D 15:00 (back to back with a gap), C cancelled, K an Airbnb block, E next, G a second stay on E's day.
select set_config('dp.d', '2031-03-10', true);
insert into public.properties(id, name, is_active) values ('dd500000-0000-4000-8000-0000000000b1', 'Synthetic Door Edge', true);
insert into auth.users(id) values ('dd600000-0000-4000-8000-0000000000b1'), ('dd600000-0000-4000-8000-0000000000b2'), ('dd600000-0000-4000-8000-0000000000b3');
insert into public.staff_access_profiles(user_id, role, disabled_at, sessions_revoked_after) values
  ('dd600000-0000-4000-8000-0000000000b1', 'cleaner', null, null),                          -- a cleaner of the first property only
  ('dd600000-0000-4000-8000-0000000000b2', 'laundry', null, null),                          -- the old value of supplies
  ('dd600000-0000-4000-8000-0000000000b3', 'cleaner', null, now() + interval '1 minute');   -- signed out everywhere after this session began
insert into public.staff_property_access(user_id, property_id) values
  ('dd600000-0000-4000-8000-0000000000a2', 'dd500000-0000-4000-8000-0000000000b1'), ('dd600000-0000-4000-8000-0000000000a3', 'dd500000-0000-4000-8000-0000000000b1'),
  ('dd600000-0000-4000-8000-0000000000b1', 'dd500000-0000-4000-8000-0000000000a1'), ('dd600000-0000-4000-8000-0000000000b2', 'dd500000-0000-4000-8000-0000000000b1'),
  ('dd600000-0000-4000-8000-0000000000b3', 'dd500000-0000-4000-8000-0000000000b1');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, checkin_time, checkout_time, guest_name)
select 'dd500000-0000-4000-8000-0000000000b1', v.uid, 'airbnb', v.st, current_setting('dp.d')::date + v.a, current_setting('dp.d')::date + v.b, v.ti::time, v.tout::time, v.name
from (values
  ('zz-de-a@test.invalid', 'confirmed', -2, 0, '14:00', '11:00', 'Ea Before'),
  ('zz-de-b@test.invalid', 'confirmed',  0, 2, '15:00', '11:00', 'Eb Same Day'),
  ('zz-de-c@test.invalid', 'cancelled',  3, 4, '14:00', '12:00', 'Ec Cancelled'),
  ('zz-de-k@test.invalid', 'blocked',    3, 5, null,    null,    'Airbnb (Not available)'),
  ('zz-de-e@test.invalid', 'confirmed',  5, 7, '14:00', '12:00', 'Ee Next'),
  ('zz-de-g@test.invalid', 'confirmed',  5, 6, '18:00', '12:00', 'Eg Second')
) v(uid, st, a, b, ti, tout, name);
create function pg_temp.at(u text, h text) returns jsonb language sql as $$
  select public.door_code_peek_at_v1(u, current_setting('dp.d')::date + h::interval) $$;

select pg_temp.who('dd600000-0000-4000-8000-0000000000a3');
select ok(pg_temp.at('zz-de-a@test.invalid', '-4 hours') @> '{"ok": true, "slot": "now"}' and pg_temp.at('zz-de-b@test.invalid', '-4 hours') @> '{"ok": true, "slot": "next"}',
          'edge: the evening before a back-to-back check-out: the guest inside is now, the one arriving is next');
select ok(pg_temp.at('zz-de-a@test.invalid', '10 hours 59 minutes') @> '{"slot": "now"}' and pg_temp.at('zz-de-b@test.invalid', '10 hours 59 minutes') @> '{"slot": "next"}',
          'edge: a minute before check-out: still now and next');
select ok(pg_temp.at('zz-de-a@test.invalid', '12 hours') = '{"ok": false, "reason": "not_now_or_next"}' and pg_temp.at('zz-de-b@test.invalid', '12 hours') @> '{"ok": true, "slot": "next", "code": null, "required": true}',
          'edge: in the gap after check-out: the departed guest''s code is gone, the arrival is next (and still needs a code)');
select ok(pg_temp.at('zz-de-b@test.invalid', '15 hours 30 minutes') @> '{"ok": true, "slot": "now"}' and pg_temp.at('zz-de-a@test.invalid', '15 hours 30 minutes') = '{"ok": false, "reason": "not_now_or_next"}',
          'edge: after check-in: the arrival is now, the earlier guest stays refused');
select ok(pg_temp.at('zz-de-e@test.invalid', '15 hours 30 minutes') @> '{"ok": true, "slot": "next"}',
          'edge: after check-in the next one is the next confirmed stay (the cancelled stay and the Airbnb block are skipped)');
select ok(pg_temp.at('zz-de-c@test.invalid', '15 hours 30 minutes') = '{"ok": false, "reason": "not_now_or_next"}', 'edge: a cancelled stay: refused like any other');
select ok(pg_temp.at('zz-de-k@test.invalid', '15 hours 30 minutes') = '{"ok": false, "reason": "not_now_or_next"}', 'edge: an Airbnb block: refused like any other');
select ok(pg_temp.at('zz-de-e@test.invalid', '4 days') @> '{"slot": "next"}' and pg_temp.at('zz-de-g@test.invalid', '4 days') = '{"ok": false, "reason": "not_now_or_next"}',
          'edge: two stays arriving the same day: only the one the card shows as next, the second is refused');
select ok(pg_temp.at('zz-de-e@test.invalid', '5 days 16 hours') @> '{"slot": "now"}' and pg_temp.at('zz-de-g@test.invalid', '5 days 16 hours') @> '{"slot": "next"}',
          'edge: once the first of them is in, the second one is next');
select pg_temp.who('dd600000-0000-4000-8000-0000000000b1');
select ok(pg_temp.at('zz-de-b@test.invalid', '12 hours') = '{"ok": false, "reason": "not_now_or_next"}', 'edge: a cleaner of another property: the same answer as an unknown stay');
select pg_temp.who('dd600000-0000-4000-8000-0000000000b2');
select is(pg_temp.at('zz-de-b@test.invalid', '12 hours') ->> 'reason', 'not_authorized', 'edge: the old supplies value (laundry): no peek');
select pg_temp.who('dd600000-0000-4000-8000-0000000000b3');
select is(pg_temp.at('zz-de-b@test.invalid', '12 hours') ->> 'reason', 'not_authorized', 'edge: a cleaner whose sessions were revoked: no peek');
select ok(not has_function_privilege('authenticated', 'public.door_code_peek_at_v1(text,timestamp)', 'execute') and not has_function_privilege('anon', 'public.door_code_peek_at_v1(text,timestamp)', 'execute'),
          'edge: the clock is the server''s (no client grant on the at function)');

-- 10. A code set by hand on the lock: owner/admin record the same digits in the app, also for the stay already checked in, and the cleaner sees them
select pg_temp.who('dd600000-0000-4000-8000-0000000000a2');
select set_config('role', 'authenticated', true);
select ok(public.staff_door_code_v1('zz-dp-now@test.invalid') @> '{"ok": true, "code": "5307"}', 'hand-set: the stay in the house has the app''s 5307');
select is(public.staff_door_code_set_v1('zz-dp-now@test.invalid', '7426') ->> 'code', '7426', 'hand-set: admin records the digits put on the lock by hand for the stay already in');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a3');
select ok(public.staff_door_code_peek_v1('zz-dp-now@test.invalid') @> '{"ok": true, "slot": "now", "code": null, "lock": "not_found", "lock_status": "pending"}',
          'hand-set: not in the lock''s list yet: the cleaner sees no digits (door_lock_codes_20270206)');
select pg_temp.who('dd600000-0000-4000-8000-0000000000a1');
select ok(public.staff_door_code_v1('zz-dp-now@test.invalid') @> '{"ok": true, "code": "7426", "required": false}', 'hand-set: owner sees it, no Needed (already in)');
reset role;

-- 11. Before an add the job reads the lock: the same digits already there for this stay are adopted; under another name they clash (report v2)
select pg_temp.who('dd600000-0000-4000-8000-0000000000a2');
select set_config('role', 'authenticated', true);
select is(public.staff_door_code_set_v1('zz-de-e@test.invalid', '4862') ->> 'code', '4862', 'adopt fixture: a code for E');
select is(public.staff_door_code_set_v1('zz-de-g@test.invalid', '3917') ->> 'code', '3917', 'adopt fixture: a code for G');
reset role;
select set_config('dp.e', (select id::text from public.door_codes where stay_uid = 'zz-de-e@test.invalid' and removed_at is null), true);
select set_config('dp.g', (select id::text from public.door_codes where stay_uid = 'zz-de-g@test.invalid' and removed_at is null), true);
select ok(has_function_privilege('service_role', 'public.door_codes_report_v2(jsonb)', 'execute') and not has_function_privilege('authenticated', 'public.door_codes_report_v2(jsonb)', 'execute')
          and not has_function_privilege('anon', 'public.door_codes_report_v2(jsonb)', 'execute'), 'report v2: the server only');
select set_config('role', 'service_role', true);
select set_config('dp.r1', public.door_codes_report_v2(jsonb_build_object('lock', jsonb_build_array(
  jsonb_build_object('id', current_setting('dp.e'), 'op', 'add', 'ok', true, 'pwd_id', 81234, 'adopted', true),
  jsonb_build_object('id', current_setting('dp.g'), 'op', 'add', 'ok', false, 'clash', true)))) ::text, true);
reset role;
select ok((select lock_status = 'on_lock' and ttlock_pwd_id = 81234 and code = '4862' and lock_error is null from public.door_codes where id = current_setting('dp.e')::uuid),
          'adopt: the hand-set passcode is kept (its id stored, on the lock, the same digits), no second copy');
select is((select count(*)::int from public.door_code_events where door_code_id = current_setting('dp.e')::uuid and kind = 'on_lock' and detail ->> 'op' = 'adopt'), 1, 'adopt: event on_lock (adopt)');
select ok((select lock_status = 'failed' and code = '3917' and lock_error like 'The same digits are on the lock under another name%' from public.door_codes where id = current_setting('dp.g')::uuid),
          'clash: failed with words for owner/admin, the digits kept (no new code drawn)');
select is((select count(*)::int from public.door_codes where stay_uid = 'zz-de-g@test.invalid'), 1, 'clash: no redraw (still one code for the stay)');
select ok(current_setting('dp.r1')::jsonb -> 'nudges' @> jsonb_build_array(jsonb_build_object('reason', 'code_clash', 'ref', current_setting('dp.g'))), 'clash: one code_clash alert for admin');
select set_config('role', 'service_role', true);
select is(public.door_codes_report_v2(jsonb_build_object('lock', jsonb_build_array(
  jsonb_build_object('id', current_setting('dp.g'), 'op', 'add', 'ok', false, 'clash', true)))) -> 'nudges', '[]'::jsonb, 'clash: seen again 15 minutes later: no second alert');
select ok(public.door_codes_report_v2(jsonb_build_object('lock', jsonb_build_array(
  jsonb_build_object('id', current_setting('dp.e'), 'op', 'change', 'ok', true, 'pwd_id', 81234)))) @> '{"ok": true}', 'report v2: other answers go to report v1');
reset role;
select is((select count(*)::int from public.door_code_events where door_code_id = current_setting('dp.g')::uuid and kind = 'lock_failed' and (detail -> 'clash') = 'true'::jsonb), 1,
          'clash: one lock_failed event, however often it is seen');
select is((select count(*)::int from public.door_code_events where door_code_id = current_setting('dp.e')::uuid and kind = 'on_lock' and detail ->> 'op' = 'change'), 1,
          'report v2: the change went through report v1 (event on_lock change)');

-- 12. ADOPT ONLY (lock_writes off): a code recorded in the app that is already on the lock by hand (same digits, a timed code under the guest's first
--     name) is marked on the lock with the lock's own window, kept as set by hand until the stay's dates change. Nothing is written to the lock.
create function pg_temp.n(t text) returns bigint language plpgsql as $$ declare v bigint := 0; begin
  if to_regclass(t) is not null then execute format('select count(*) from %s', t) into v; end if; return v; end $$;
select set_config('dp.l', (select id::text from public.door_codes where stay_uid = 'zz-dp-later@test.invalid' and removed_at is null), true);
select set_config('dp.key', public.door_code_stay_key_v1('dd500000-0000-4000-8000-0000000000a1', 'zz-dp-later@test.invalid'), true);
select set_config('dp.cnt', (select pg_temp.n('public.automation_outbox') || '/' || pg_temp.n('public.guest_message_log') || '/' || pg_temp.n('public.staff_push_claims')
                              || '/' || pg_temp.n('public.door_code_nudges')), true);
-- the lock's window, set by hand: from the day before check-in 12:00 to check-out day 13:00 (Manila); not the stay's own window
select set_config('dp.ls', ((extract(epoch from ((public.manila_today() + 7) + time '12:00') at time zone 'Asia/Manila') * 1000)::bigint)::text, true);
select set_config('dp.le', ((extract(epoch from ((public.manila_today() + 10) + time '13:00') at time zone 'Asia/Manila') * 1000)::bigint)::text, true);
select is((select value -> 'lock_writes' from public.app_settings where key = 'door_codes'), 'false'::jsonb, 'adopt only: lock_writes is off');
update public.door_lock_status set list_tried_at = null; -- on a copy of real data the hourly list read can be less than 55 minutes old: then it is not due
select set_config('role', 'service_role', true);
select set_config('dp.t1', public.door_codes_tick_v1(now())::text, true);
reset role;
select is(current_setting('dp.t1')::jsonb -> 'jobs', '[]'::jsonb, 'adopt only: no lock job (no add, change or delete) while lock_writes is off');
select ok(current_setting('dp.t1')::jsonb -> 'adopt' = '[]'::jsonb and (current_setting('dp.t1')::jsonb -> 'reads' ->> 'list')::boolean,
          'door_lock_codes_20270206: no adopt list (and no first-name rule); the passcode list is read instead (reads.list)');
select ok(not (current_setting('dp.t1')::jsonb -> 'adopt' @> jsonb_build_array(jsonb_build_object('id', current_setting('dp.e'))))
          and not (current_setting('dp.t1')::jsonb -> 'adopt' @> jsonb_build_array(jsonb_build_object('id', current_setting('dp.g')))),
          'adopt only: a code already on the lock, or failed, is not listed');
select set_config('role', 'service_role', true);
-- answers that must change nothing: an ended window, an upside-down window, a code already on the lock (E)
select public.door_codes_report_v2(jsonb_build_object('lock', jsonb_build_array(
  jsonb_build_object('id', current_setting('dp.l'), 'op', 'add', 'ok', true, 'adopted', true, 'hand', true, 'pwd_id', 92001, 'start_ms', 1000000000000, 'end_ms', 1000086400000),
  jsonb_build_object('id', current_setting('dp.l'), 'op', 'add', 'ok', true, 'adopted', true, 'hand', true, 'pwd_id', 92001,
                     'start_ms', current_setting('dp.le')::bigint, 'end_ms', current_setting('dp.ls')::bigint),
  jsonb_build_object('id', current_setting('dp.e'), 'op', 'add', 'ok', true, 'adopted', true, 'hand', true, 'pwd_id', 92002,
                     'start_ms', current_setting('dp.ls')::bigint, 'end_ms', current_setting('dp.le')::bigint))));
reset role;
select ok((select lock_status = 'pending' and ttlock_pwd_id is null and window_hand_key is null from public.door_codes where id = current_setting('dp.l')::uuid)
          and (select ttlock_pwd_id = 81234 and window_hand_key is null from public.door_codes where id = current_setting('dp.e')::uuid),
          'adopt only: an ended or upside-down window, or a code already on the lock, changes nothing (stays pending)');
select set_config('role', 'service_role', true);
select set_config('dp.r2', public.door_codes_report_v2(jsonb_build_object('lock', jsonb_build_array(
  jsonb_build_object('id', current_setting('dp.l'), 'op', 'add', 'ok', true, 'adopted', true, 'hand', true, 'pwd_id', 92001,
                     'start_ms', current_setting('dp.ls')::bigint, 'end_ms', current_setting('dp.le')::bigint))))::text, true);
reset role;
select ok((select lock_status = 'on_lock' and ttlock_pwd_id = 92001 and code = '3946' and on_lock_at is not null and lock_error is null
                  and valid_from = to_timestamp(current_setting('dp.ls')::bigint / 1000.0) and valid_to = to_timestamp(current_setting('dp.le')::bigint / 1000.0)
                  and window_hand_key = current_setting('dp.key')
             from public.door_codes where id = current_setting('dp.l')::uuid),
          'adopt only: on the lock, its keyboardPwdId stored, the lock''s own start and end kept as the code''s window, held for these stay dates');
select is((select count(*)::int from public.door_code_events where door_code_id = current_setting('dp.l')::uuid and kind = 'on_lock'
            and detail = '{"op": "adopt", "hand_window": true}'::jsonb), 1, 'adopt only: event on_lock (adopt, hand window)');
select is(current_setting('dp.r2')::jsonb -> 'nudges', '[]'::jsonb, 'adopt only: no alert');
select is((select pg_temp.n('public.automation_outbox') || '/' || pg_temp.n('public.guest_message_log') || '/' || pg_temp.n('public.staff_push_claims')
                  || '/' || pg_temp.n('public.door_code_nudges')), current_setting('dp.cnt'), 'adopt only: no guest message queued, no push claimed, no door code alert');
select is((select count(*)::int from public.door_codes where stay_uid = 'zz-dp-later@test.invalid'), 1, 'adopt only: still one code for the stay (no second copy)');
select set_config('role', 'service_role', true);
select is(public.door_codes_report_v2(jsonb_build_object('lock', jsonb_build_array(
  jsonb_build_object('id', current_setting('dp.l'), 'op', 'add', 'ok', true, 'adopted', true, 'hand', true, 'pwd_id', 92009,
                     'start_ms', current_setting('dp.ls')::bigint, 'end_ms', current_setting('dp.le')::bigint)))) -> 'nudges', '[]'::jsonb, 'adopt only: the same answer again');
select set_config('dp.t2', public.door_codes_tick_v1(now())::text, true);
reset role;
select ok((select ttlock_pwd_id = 92001 from public.door_codes where id = current_setting('dp.l')::uuid), 'adopt only: a second answer changes nothing (the first passcode id stays)');
select ok((select lock_status = 'on_lock' and valid_from = to_timestamp(current_setting('dp.ls')::bigint / 1000.0) and valid_to = to_timestamp(current_setting('dp.le')::bigint / 1000.0)
             from public.door_codes where id = current_setting('dp.l')::uuid)
          and not (current_setting('dp.t2')::jsonb -> 'adopt' @> jsonb_build_array(jsonb_build_object('id', current_setting('dp.l'))))
          and not exists (select 1 from public.door_code_events where door_code_id = current_setting('dp.l')::uuid and kind in ('dates_moved', 'start_moved')),
          'the next pass: the window set by hand is kept, still on the lock, not listed again, no dates or start moved');
-- with lock_writes on later: no add (no second copy) and no change (the window set by hand is not put back to the stay's)
update public.app_settings set value = jsonb_set(value, '{lock_writes}', 'true'::jsonb) where key = 'door_codes';
select set_config('role', 'service_role', true);
select set_config('dp.t3', public.door_codes_tick_v1(now())::text, true);
reset role;
select ok(not exists (select 1 from jsonb_array_elements(current_setting('dp.t3')::jsonb -> 'jobs') j where j ->> 'id' = current_setting('dp.l'))
          and current_setting('dp.t3')::jsonb -> 'adopt' = '[]'::jsonb,
          'lock_writes on: no add and no change for the adopted code (the window set by hand stays); no adopt list');
-- it ends at the lock's own end (also when that is after the stay's check-out)
savepoint s_end;
select set_config('role', 'service_role', true);
select public.door_codes_tick_v1(to_timestamp(current_setting('dp.le')::bigint / 1000.0) + interval '12 hours 1 minute');
reset role;
-- door_code_safeguards_20270206: the lock stops it at its own end; the app keeps the row 12 hours more (a later check-out saved then brings it back)
select ok((select removed_reason = 'ended' and lock_status = 'on_lock' from public.door_codes where id = current_setting('dp.l')::uuid),
          'held: it ends at the lock''s own end (removed in the app 12 hours after it); with lock_writes on the job then deletes that passcode');
rollback to savepoint s_end;
savepoint s_end2;
select set_config('role', 'service_role', true);
select public.door_codes_tick_v1(to_timestamp(current_setting('dp.le')::bigint / 1000.0) - interval '30 minutes');
reset role;
select ok((select removed_at is null and lock_status = 'on_lock' and valid_to = to_timestamp(current_setting('dp.le')::bigint / 1000.0)
             from public.door_codes where id = current_setting('dp.l')::uuid),
          'held: still kept half an hour before the lock''s own end (after the stay''s own check-out time)');
rollback to savepoint s_end2;
-- the stay's dates change: the hold goes, the code follows the stay, one change of the same passcode (never an add)
update public.calendar_events set checkout_date = checkout_date + 1 where uid = 'zz-dp-later@test.invalid';
select set_config('role', 'service_role', true);
select set_config('dp.t4', public.door_codes_tick_v1(now())::text, true);
reset role;
select ok((select window_hand_key is null and lock_status = 'pending' and ttlock_pwd_id = 92001
                  and valid_to = (select w.valid_to from public.door_code_window_v1('dd500000-0000-4000-8000-0000000000a1', 'zz-dp-later@test.invalid') w)
             from public.door_codes where id = current_setting('dp.l')::uuid)
          and exists (select 1 from public.door_code_events where door_code_id = current_setting('dp.l')::uuid and kind = 'dates_moved'),
          'the stay''s dates changed: the hold goes, the window follows the stay (dates_moved, pending)');
select ok(current_setting('dp.t4')::jsonb -> 'jobs' @> jsonb_build_array(jsonb_build_object('id', current_setting('dp.l'), 'op', 'change', 'pwd_id', 92001))
          and not (current_setting('dp.t4')::jsonb -> 'jobs' @> jsonb_build_array(jsonb_build_object('id', current_setting('dp.l'), 'op', 'add'))),
          'and with lock_writes on that is one change of the same passcode, never a second add');
update public.app_settings set value = jsonb_set(value, '{lock_writes}', 'false'::jsonb) where key = 'door_codes';
-- the adopt list is hourly (with the entry read); a code set in the last 15 minutes is listed at once
update public.door_codes set set_at = now() - interval '20 minutes' where stay_uid = 'zz-dp-now@test.invalid' and removed_at is null;
insert into public.door_lock_status (property_id, updated_at, entry_read_at) values (public.door_lock_property_v1(null), now(), now() - interval '10 minutes')
on conflict (property_id) do update set entry_read_at = now() - interval '10 minutes';
select set_config('dp.n', (select id::text from public.door_codes where stay_uid = 'zz-dp-now@test.invalid' and removed_at is null), true);
select set_config('role', 'service_role', true);
select ok(not (public.door_codes_tick_v1(now()) -> 'adopt' @> jsonb_build_array(jsonb_build_object('id', current_setting('dp.n')))),
          'adopt list: a code set over 15 minutes ago waits for the hourly read (TTLock call budget)');
reset role;
update public.door_lock_status set entry_read_at = now() - interval '1 hour';
select set_config('role', 'service_role', true);
select ok(public.door_codes_tick_v1(now()) -> 'adopt' = '[]'::jsonb, 'door_lock_codes_20270206: the adopt list stays empty (the list read links by digits)');
reset role;
select ok(not has_function_privilege('authenticated', 'public.door_code_stay_key_v1(uuid,text)', 'execute') and not has_function_privilege('anon', 'public.door_code_stay_key_v1(uuid,text)', 'execute')
          and has_function_privilege('service_role', 'public.door_codes_tick_v1(timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.door_codes_tick_v1(timestamptz)', 'execute')
          and not has_function_privilege('anon', 'public.door_codes_tick_v1(timestamptz)', 'execute'),
          'grants: the stay key is internal; the pass is the server''s only');

select * from finish();
rollback;
