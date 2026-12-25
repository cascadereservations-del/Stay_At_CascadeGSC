-- door_codes_20270206: guest door codes. MADE-UP property, people, stays and codes only (4821 and the like are invented). Inside begin/rollback.
-- Dates count from today in Manila. The server pass takes its own clock (p_now), so the alerts are tested at fixed Manila hours.
begin;
select plan(198);

-- 1. Shape and rights
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.oid in (
  'public.staff_door_code_v1(text)'::regprocedure, 'public.staff_door_code_set_v1(text,text)'::regprocedure, 'public.staff_door_code_sent_v1(text,boolean)'::regprocedure,
  'public.staff_door_code_test_v1(text)'::regprocedure, 'public.staff_door_code_history_v1(text)'::regprocedure,
  'public.door_codes_tick_v1(timestamptz)'::regprocedure, 'public.door_codes_report_v1(jsonb)'::regprocedure, 'public.staff_door_code_allow_v1(text)'::regprocedure)),
  'all eight are security definer with an empty search_path');
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_door_code_v1(text)', 'public.staff_door_code_set_v1(text,text)', 'public.staff_door_code_sent_v1(text,boolean)',
                               'public.staff_door_code_test_v1(text)', 'public.staff_door_code_history_v1(text)', 'public.staff_door_code_allow_v1(text)']) f), 'staff functions: signed-in people only');
select ok((select bool_and(has_function_privilege('service_role', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
             from unnest(array['public.door_codes_tick_v1(timestamptz)', 'public.door_codes_report_v1(jsonb)']) f), 'server functions: the service role only');
select ok((select bool_and(not has_table_privilege(r, t, 'select') and not has_table_privilege(r, t, 'insert') and not has_table_privilege(r, t, 'update'))
             from unnest(array['anon', 'authenticated', 'service_role']) r, unnest(array['public.door_codes', 'public.door_code_events', 'public.door_code_nudges']) t),
          'the three tables are reached through the functions only');
select ok(not has_function_privilege('authenticated', 'public.door_code_proposed_v1(uuid,text,integer)', 'execute')
          and not has_function_privilege('authenticated', 'public.door_code_put_v1(uuid,text,text,text,text,uuid,text)', 'execute')
          and (select bool_and(not has_function_privilege(r, f, 'execute')) from unnest(array['authenticated', 'service_role', 'anon']) r,
                 unnest(array['public.door_code_ready_v1(uuid,text)', 'public.door_code_window_v1(uuid,text,timestamptz)', 'public.door_code_start_v1(uuid,text,timestamptz)',
                              'public.door_code_test_day_v1(uuid,text,date)']) f), 'the helpers are internal');
select is((select value from public.app_settings where key = 'door_codes'), '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb,
          'the switches start with the lock untouched');
select ok((select bool_and(public.door_code_weak_v1(c)) from unnest(array['0000', '1111', '1234', '4321', '0123', '98765', '777777', '12a4', null]) c)
          and not public.door_code_weak_v1('4821') and not public.door_code_weak_v1('2580'), 'weak: repeats and straight runs; 4821 and 2580 are fine');

-- 2. Fixture: one made-up property, five made-up people, six made-up stays
insert into public.properties(id, name, is_active) values ('dc500000-0000-4000-8000-0000000000a1', 'Synthetic Door Codes', true);
insert into auth.users(id) values ('dc600000-0000-4000-8000-0000000000a1'), ('dc600000-0000-4000-8000-0000000000a2'), ('dc600000-0000-4000-8000-0000000000a3'),
  ('dc600000-0000-4000-8000-0000000000a4'), ('dc600000-0000-4000-8000-0000000000a5');
insert into public.staff_access_profiles(user_id, role) values ('dc600000-0000-4000-8000-0000000000a1', 'owner'), ('dc600000-0000-4000-8000-0000000000a2', 'admin'),
  ('dc600000-0000-4000-8000-0000000000a3', 'cleaner'), ('dc600000-0000-4000-8000-0000000000a4', 'supplies'), ('dc600000-0000-4000-8000-0000000000a5', 'finance');
insert into public.staff_property_access(user_id, property_id)
select u, 'dc500000-0000-4000-8000-0000000000a1' from unnest(array['dc600000-0000-4000-8000-0000000000a2', 'dc600000-0000-4000-8000-0000000000a3',
  'dc600000-0000-4000-8000-0000000000a4', 'dc600000-0000-4000-8000-0000000000a5']::uuid[]) u;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, guest_phone)
select 'dc500000-0000-4000-8000-0000000000a1', v.uid, v.src, 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.name, v.phone
from (values
  ('zz-dc-prev@test.invalid', 'airbnb', -3, -1, 'Zp Prev', null::text),            -- left yesterday
  ('zz-dc-a@test.invalid',    'airbnb',  0, 3, 'Za Alpha', '+63 900 000 4821'),     -- arrives today; phone ends 4821
  ('zz-dc-b@test.invalid',    'airbnb', 20, 22, 'Zb Bravo', null),                  -- no phone: a random code
  ('zz-dc-c@test.invalid',    'airbnb',  8, 9, 'Zc Charlie', null),                   -- never gets a code: the admins hear about it
  ('direct:dc700000-0000-4000-8000-0000000000d1', 'direct', 10, 12, 'Zd Delta', '0900 000 1111'), -- direct; 1111 is weak, so a random code
  ('zz-dc-e@test.invalid',    'airbnb', 40, 42, 'Ze Echo', '+63 900 000 7392'),    -- far ahead: ends in the last pass
  ('zz-dc-in@test.invalid',   'airbnb', -1, 1, 'Zi Inside', null),                  -- already in, no code: never pushed about (the app cannot show it)
  ('direct:dc700000-0000-4000-8000-0000000000d2', 'direct', -1, 2, 'Zk Kilo', '0900 000 2648'), -- direct, checked in yesterday: never gets a code by itself
  ('zz-dc-f1@test.invalid',   'airbnb', 50, 52, 'Zf First', null),                  -- back to back with F2 (start rule)
  ('zz-dc-f2@test.invalid',   'airbnb', 52, 55, 'Zg Second', null),
  ('zz-dc-g@test.invalid',    'airbnb', 60, 62, 'Zh Golf', null),                   -- the start rule, one case at a time (the unit is empty from day 55)
  ('zz-dc-h@test.invalid',    'airbnb', 70, 72, 'Zj Hotel', null)                   -- the server pass: ready the day before, a report after it, a test, an undo
) v(uid, src, a, b, name, phone);

create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.mine(j jsonb) returns integer language sql immutable as $$ select count(*)::int from jsonb_array_elements(j -> 'nudges') n where n ->> 'stay_uid' like 'zz-dc-%' $$;
create function pg_temp.mnl(d integer, t time) returns timestamptz language sql stable as $$ select ((public.manila_today() + d) + t) at time zone 'Asia/Manila' $$;

-- 3. Owner and admin
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
select set_config('role', 'authenticated', true);
select is(public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'proposed', '4821', 'proposed: the last 4 digits of the guest''s phone');
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') @> '{"ok": true, "code": null, "proposed_from": "phone", "required": true, "source": "airbnb", "lock_writes": false}',
          'no code yet: required, Airbnb, lock writes off');
select is((public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'valid_from')::timestamptz, pg_temp.mnl(0, '14:00'), 'starts at the check-in time (the house time, 2 PM), not the day before');
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') -> 'start' @> jsonb_build_object('at', pg_temp.mnl(0, '14:00'), 'why', 'checkin', 'ready_at', null, 'allowed_at', null),
          'the card''s start: check-in time, no unit ready yet');
select is((public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'valid_to')::timestamptz, pg_temp.mnl(3, '12:00'), 'ends at the stay''s own check-out (the house time, 12:00), not a day after');
select ok(public.staff_door_code_set_v1('zz-dc-a@test.invalid', null) @> '{"ok": true, "code": "4821", "kind": "generated", "generated_from": "phone", "lock_status": "pending", "lock_error": null}',
          'Use: the proposed code is saved, pending (door_lock_codes_20270206: no "Waiting for the lock test")');
select is(public.staff_door_code_set_v1('zz-dc-b@test.invalid', '4821') ->> 'reason', 'in_use', 'the same digits on another stay are refused');
select is(public.staff_door_code_set_v1('zz-dc-b@test.invalid', '1234') ->> 'reason', 'weak', 'a weak code is refused');
select is(public.staff_door_code_set_v1('zz-dc-b@test.invalid', '12a4') ->> 'reason', 'invalid', 'only 4 to 9 digits');
select is(public.staff_door_code_sent_v1('zz-dc-a@test.invalid', true) ->> 'reason', 'not_on_lock', 'door_lock_codes_20270206: Sent is refused for a code not in the lock''s list');
-- (as if Sent had gone through, so the rest of this file runs as before)
reset role;
update public.door_codes set sent_at = now(), sent_by = 'dc600000-0000-4000-8000-0000000000a1' where stay_uid = 'zz-dc-a@test.invalid' and removed_at is null;
select public.door_code_event_v1(id, 'sent', 'dc600000-0000-4000-8000-0000000000a1') from public.door_codes where stay_uid = 'zz-dc-a@test.invalid' and removed_at is null;
select set_config('role', 'authenticated', true);
select ok(public.staff_door_code_set_v1('zz-dc-a@test.invalid', '5937') @> '{"ok": true, "code": "5937", "kind": "custom", "sent_at": null, "proposed": "4821"}',
          'a typed code replaces it and turns Sent off');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
select is(public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'code', '5937', 'the admin reads it');
select ok(public.staff_door_code_v1('zz-dc-in@test.invalid') @> '{"ok": true, "code": null, "required": false}'
          and public.staff_door_code_v1('direct:dc700000-0000-4000-8000-0000000000d2') @> '{"ok": true, "code": null, "required": false}',
          'a stay checked in yesterday (Airbnb or direct) and still in: no code needed (no "Needed" card)');

-- 4. Cleaner, supplies, finance, nobody
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') @> '{"ok": true, "code": null, "test": "not_on_lock"}', 'cleaner: no digits while the code is not on the lock');
select ok(not (public.staff_door_code_v1('zz-dc-a@test.invalid') ? 'proposed'), 'cleaner: none of the admin keys');
select is(public.staff_door_code_test_v1('zz-dc-a@test.invalid') ->> 'reason', 'not_on_lock', 'cleaner: nothing to test yet');
select is(public.staff_door_code_set_v1('zz-dc-a@test.invalid', '2580') ->> 'reason', 'not_authorized', 'cleaner: cannot set a code');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a5');
select is(public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'reason', 'not_authorized', 'finance: nothing');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a9');
select is(public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'reason', 'not_authorized', 'a signed-in stranger: nothing');
select set_config('role', 'anon', true);
select throws_ok($$select public.staff_door_code_v1('zz-dc-a@test.invalid')$$, '42501', null, 'anon cannot call it');
reset role;

select ok((select code is null and lock_status = 'removed' and removed_reason = 'changed' from public.door_codes where stay_uid = 'zz-dc-a@test.invalid' and removed_at is not null),
          'the replaced code was never on the lock: removed and its digits wiped');
select is((select valid_to from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-prev@test.invalid')), pg_temp.mnl(-1, '12:00'),
          'the earlier guest''s code ends at their check-out');
select ok((select bool_and(w.valid_to > w.valid_from) from unnest(array['zz-dc-prev@test.invalid', 'zz-dc-a@test.invalid', 'zz-dc-b@test.invalid', 'zz-dc-in@test.invalid']) u,
                  public.door_code_window_v1('dc500000-0000-4000-8000-0000000000a1', u) w), 'every window still ends after it starts');

-- 5. The server pass. First with lock writes off (as it goes live): no Airbnb alert, and no code for a stay already checked in.
set local role service_role;
select set_config('dc.t0', public.door_codes_tick_v1(pg_temp.mnl(0, '08:30'))::text, true);
select ok(current_setting('dc.t0')::jsonb @> '{"lock_writes": false, "jobs": []}' and pg_temp.mine(current_setting('dc.t0')::jsonb) = 1
          and current_setting('dc.t0')::jsonb -> 'nudges' @> '[{"reason": "no_code_today", "stay_uid": "zz-dc-a@test.invalid"}]',
          'lock writes off: no lock work; the one alert: today''s guest has no code on the lock yet (door_code_safeguards; no Airbnb no-code alert)');
reset role;
select ok(not exists (select 1 from public.door_code_nudges where reason = 'airbnb_no_code' and stay_uid like 'zz-dc-%'), 'and nothing is claimed to send later');
select ok(not exists (select 1 from public.door_codes where stay_uid = 'direct:dc700000-0000-4000-8000-0000000000d2')
          and exists (select 1 from public.door_codes where stay_uid = 'direct:dc700000-0000-4000-8000-0000000000d1' and removed_at is null),
          'a direct stay checked in yesterday gets no code row; the one arriving in ten days does');
-- then lock writes on
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
set local role service_role;
select set_config('dc.t1', public.door_codes_tick_v1(pg_temp.mnl(0, '09:00'))::text, true);
select ok((select bool_or(j @> '{"op": "add", "code": "5937"}' and j ->> 'name' like 'Za %') from jsonb_array_elements(current_setting('dc.t1')::jsonb -> 'jobs') j),
          'add job for the stay''s code, with its name on the lock');
select is((select jsonb_agg(n - 'stay_uid' order by n ->> 'reason', n ->> 'ref') from jsonb_array_elements(current_setting('dc.t1')::jsonb -> 'nudges') n where n ->> 'stay_uid' like 'zz-dc-%'),
          null, 'no Airbnb no-code alert: the Airbnb stays got their own codes (owner pick 2); not the guest already in; no Sent alert while today''s code is not on the lock');
select is(pg_temp.mine(public.door_codes_tick_v1(pg_temp.mnl(0, '09:00'))), 0, 'an alert is claimed once');
select is(pg_temp.mine(public.door_codes_tick_v1(pg_temp.mnl(0, '10:30'))), 1, 'an unsent claim is taken again after an hour');
reset role;
select ok((select bool_and(kind = 'generated' and set_by is null and lock_status = 'pending') and count(*) = 2 from public.door_codes
            where stay_uid in ('zz-dc-b@test.invalid', 'zz-dc-c@test.invalid') and removed_at is null)
          and not exists (select 1 from public.door_codes where stay_uid = 'zz-dc-in@test.invalid'),
          'owner pick 2: the Airbnb stays arriving got their code by themselves (pending); the guest already in did not');
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
set local role service_role;
select is((select string_agg(n ->> 'reason', ',') from jsonb_array_elements(public.door_codes_tick_v1(pg_temp.mnl(0, '11:31')) -> 'nudges') n where n ->> 'stay_uid' like 'zz-dc-%'),
          'no_code_today', 'lock writes switched off again: only the no-code reminder is taken again (never an Airbnb no-code alert)');
reset role;
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
set local role service_role;
select lives_ok($$select public.door_codes_report_v1('{"nudges_sent": [{"reason": "airbnb_no_code", "ref": "zz-dc-b@test.invalid"}, {"reason": "airbnb_no_code", "ref": "zz-dc-c@test.invalid"}]}')$$, 'the server says they went');
select is(pg_temp.mine(public.door_codes_tick_v1(pg_temp.mnl(0, '12:00'))), 0, 'and they are not said again');
reset role;
select ok((select kind = 'generated' and generated_from = 'random' and code ~ '^[0-9]{4}$' and not public.door_code_weak_v1(code) and set_by is null
             from public.door_codes where stay_uid = 'direct:dc700000-0000-4000-8000-0000000000d1' and removed_at is null),
          'a direct stay gets its code by itself (random: the phone''s 1111 is weak)');

select set_config('dc.a', (select id::text from public.door_codes where stay_uid = 'zz-dc-a@test.invalid' and removed_at is null), true);
select set_config('dc.d', (select id::text from public.door_codes where stay_uid = 'direct:dc700000-0000-4000-8000-0000000000d1' and removed_at is null), true);
select set_config('dc.dcode', (select code from public.door_codes where stay_uid = 'direct:dc700000-0000-4000-8000-0000000000d1' and removed_at is null), true);
set local role service_role;
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "add", "ok": true, "pwd_id": 900001}]}')$$, current_setting('dc.a')), 'TTLock took the code');
reset role;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') @> '{"lock_status": "on_lock", "lock_error": null, "test": "ready", "last_clash_at": null}', 'owner: on the lock');
reset role;
set local role service_role;
select is((select jsonb_agg(n ->> 'reason') from jsonb_array_elements(public.door_codes_tick_v1(pg_temp.mnl(0, '13:00')) -> 'nudges') n where n ->> 'stay_uid' like 'zz-dc-%'),
          '["not_sent_today"]'::jsonb, 'on the lock and not sent on the check-in day: now the admins hear about it');
reset role;

-- 6. The cleaner's test on the check-in day, right after the unit ready press (the app's one tap, staff_room_ready_v1: a room_ready mark for today).
--    Pressed at 00:00 here, so the test reads the same whatever the hour it runs.
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('dc500000-0000-4000-8000-0000000000a1', public.manila_today()::text, 'room_ready', public.manila_today()::text, 'ready', 'dc600000-0000-4000-8000-0000000000a3', pg_temp.mnl(0, '00:00'));
set local role service_role;
select set_config('dc.t6', public.door_codes_tick_v1()::text, true);
select ok((select bool_or(j ->> 'id' = current_setting('dc.a') and j ->> 'op' = 'change' and (j ->> 'start_ms')::bigint = (extract(epoch from pg_temp.mnl(0, '00:00')) * 1000)::bigint)
             from jsonb_array_elements(current_setting('dc.t6')::jsonb -> 'jobs') j), 'unit ready on the check-in day: one change, the code starts then, before the check-in time');
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "change", "ok": true}]}')$$, current_setting('dc.a')), 'the lock took the new start');
reset role;
select ok((select start_why = 'ready' and lock_status = 'on_lock' from public.door_codes where id = current_setting('dc.a')::uuid)
          and exists (select 1 from public.door_code_events where door_code_id = current_setting('dc.a')::uuid and kind = 'start_moved' and detail @> '{"why": "ready", "was": "checkin"}'),
          'history: the start moved, by unit ready');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') -> 'start' @> '{"why": "ready", "ready_how": "ready", "ready_by_role": "cleaner", "started": true}', 'owner: started at unit ready');
reset role;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') @> '{"test": "ready"}' and public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'code' is null,
          'door_lock_codes_20270206 review fix 10: the cleaner sees no digits while the lock list does not list the code');
-- door_lock_codes_20270206 review fix 10: the cleaner's digits follow the lock list (a read lists A's entry)
insert into public.door_lock_codes(property_id, pwd_id, name, pwd_type, start_at, end_at, kind, stay_uid, digits)
select d.property_id, d.ttlock_pwd_id, 'Zz test', 3, d.valid_from, d.valid_to + interval '1 day', 'guest', d.stay_uid, d.code from public.door_codes d where d.id = current_setting('dc.a')::uuid
on conflict (property_id, pwd_id) do nothing;
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') @> '{"code": "5937", "test": "ready"}', 'cleaner: the digits on the check-in day, ready to test');
select ok(public.staff_door_code_test_v1('zz-dc-a@test.invalid') @> '{"ok": true, "test": "waiting"}', 'Test the code: waiting for the lock');
reset role;
update public.door_codes set test_started_at = test_started_at - interval '1 minute', test_first_at = test_first_at - interval '1 minute' where id = current_setting('dc.a')::uuid;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select lives_ok($$select public.staff_door_code_test_v1('zz-dc-a@test.invalid')$$, 'a second tap while it waits');
reset role;
select ok((select test_started_at < now() - interval '50 seconds' from public.door_codes where id = current_setting('dc.a')::uuid), 'changes nothing: the wait goes on');
set local role authenticated;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a4');
select is(public.staff_door_code_test_v1('zz-dc-direct:dc7') ->> 'reason', 'stay_not_found', 'supplies: an unknown stay is not found');
reset role;
set local role service_role;
select ok((select bool_or(t ->> 'id' = current_setting('dc.a') and t ->> 'code' = '5937' and t -> 'expired' = 'false'::jsonb)
             from jsonb_array_elements(public.door_codes_tick_v1() -> 'tests') t), 'the server looks for it in the lock records');
select lives_ok(format($$select public.door_codes_report_v1('{"tests": [{"id": "%s", "seen": true}]}')$$, current_setting('dc.a')), 'the lock reported it');
reset role;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select ok(public.staff_door_code_v1('zz-dc-a@test.invalid') @> '{"code": null, "test": "tested"}', 'tested: the digits leave the cleaner''s screen');
reset role;

-- 7. Booking changes, lock failures, a refused duplicate
update public.calendar_events set checkout_date = checkout_date + 1, checkout_time = '13:00' where uid = 'zz-dc-a@test.invalid';
set local role service_role;
select set_config('dc.t2', public.door_codes_tick_v1()::text, true);
select ok((select bool_or(j ->> 'id' = current_setting('dc.a') and j ->> 'op' = 'change' and j -> 'code' = 'null'::jsonb and j ->> 'pwd_id' = '900001')
             from jsonb_array_elements(current_setting('dc.t2')::jsonb -> 'jobs') j), 'dates moved: a change job, without the digits');
reset role;
select ok((select valid_to = pg_temp.mnl(4, '13:00') and lock_status = 'pending' from public.door_codes where id = current_setting('dc.a')::uuid),
          'the code follows the booking: one more night and an agreed 1 PM check-out');
select ok(exists (select 1 from public.door_code_events where door_code_id = current_setting('dc.a')::uuid and kind = 'dates_moved'), 'and the history says so');
set local role service_role;
select is((select jsonb_agg(n ->> 'reason') from jsonb_array_elements(public.door_codes_report_v1(format('{"lock": [{"id": "%s", "op": "change", "ok": false, "errcode": -2012, "errmsg": "Gateway busy"}]}', current_setting('dc.a'))::jsonb) -> 'nudges') n),
          '["lock_failed"]'::jsonb, 'a failure alerts the admins');
select is(jsonb_array_length(public.door_codes_report_v1(format('{"lock": [{"id": "%s", "op": "change", "ok": false, "errcode": -2012, "errmsg": "Gateway busy"}]}', current_setting('dc.a'))::jsonb) -> 'nudges'), 0,
          'once');
reset role;
select is((select lock_status || ' ' || lock_error from public.door_codes where id = current_setting('dc.a')::uuid), 'failed -2012 Gateway busy', 'TTLock''s own error number and words');
set local role service_role;
select is((select jsonb_agg(n ->> 'reason') from jsonb_array_elements(public.door_codes_report_v1(format('{"lock": [{"id": "%s", "op": "add", "ok": false, "errcode": -3007, "errmsg": "duplicate"}]}', current_setting('dc.d'))::jsonb) -> 'nudges') n),
          '["code_clash"]'::jsonb, 'the lock refused a generated code as a duplicate: the admins are told');
reset role;
select ok((select count(*) = 1 and bool_and(code is not null and code <> current_setting('dc.dcode') and kind = 'generated') from public.door_codes
            where stay_uid = 'direct:dc700000-0000-4000-8000-0000000000d1' and removed_at is null)
          and (select code is null and removed_reason = 'clash' from public.door_codes where id = current_setting('dc.d')::uuid), 'and another code was picked by itself');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok((public.staff_door_code_v1('direct:dc700000-0000-4000-8000-0000000000d1') ->> 'last_clash_at') is not null
          and (public.staff_door_code_v1('direct:dc700000-0000-4000-8000-0000000000d1') ->> 'history_n')::int >= 4, 'owner: the card knows the lock took another code ("The lock took ... instead."), and the history count');
reset role;

-- 7b. The lock's own state (owner, 24 Dec 16:32): battery, connection, last entry. Read-only reads; lock writes do not matter here.
select ok((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p where p.oid = 'public.staff_door_lock_stats_v1(uuid)'::regprocedure)
          and has_function_privilege('authenticated', 'public.staff_door_lock_stats_v1(uuid)', 'execute')
          and not has_function_privilege('anon', 'public.staff_door_lock_stats_v1(uuid)', 'execute')
          and not has_function_privilege('service_role', 'public.staff_door_lock_stats_v1(uuid)', 'execute'), 'lock stats: security definer, signed-in people only');
select ok(not has_function_privilege('service_role', 'public.door_lock_status_put_v1(uuid,jsonb,timestamptz)', 'execute')
          and not has_function_privilege('authenticated', 'public.door_lock_status_put_v1(uuid,jsonb,timestamptz)', 'execute')
          and not has_table_privilege('authenticated', 'public.door_lock_status', 'select') and not has_table_privilege('service_role', 'public.door_lock_status', 'select'),
          'the lock state is written through door_codes_report_v1 only');
set local role service_role;
select is(public.door_codes_report_v1(format('{"status": {"property_id": "dc500000-0000-4000-8000-0000000000a1", "ok": true, "battery": 40, "gateway_online": true, "last_entry_at_ms": %s, "last_entry_type": "passcode"}}',
            (extract(epoch from now() - interval '2 hours') * 1000)::bigint)::jsonb) -> 'nudges', '[]'::jsonb, 'a good read at 40%: no alert');
reset role;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select set_config('dc.s1', public.staff_door_lock_stats_v1('dc500000-0000-4000-8000-0000000000a1')::text, true);
select ok(current_setting('dc.s1')::jsonb @> '{"ok": true, "battery": 40, "gateway_online": true, "connection": "ok", "down_since": null, "last_entry_type": "passcode", "codes_on_lock": 1, "battery_todo_open": false, "lock_writes": true}',
          'owner: the stats card (40%, online, last entry by passcode, one code on the lock)');
select ok(current_setting('dc.s1')::jsonb -> 'active' @> '{"stay_uid": "zz-dc-a@test.invalid", "first_name": "Za", "lock_status": "failed"}'
          and current_setting('dc.s1')::jsonb::text !~ '5937', 'the active code''s state, without its digits');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
select is(public.staff_door_lock_stats_v1('dc500000-0000-4000-8000-0000000000a1') ->> 'reason', 'not_authorized', 'cleaner: no lock stats');
reset role;

create function pg_temp.lk(r text, m integer) returns jsonb language sql as $$
  select public.door_lock_status_put_v1('dc500000-0000-4000-8000-0000000000a1', r::jsonb, now() + make_interval(mins => m)) $$;
create function pg_temp.why(j jsonb) returns text language sql immutable as $$ select coalesce(string_agg(n ->> 'reason', ',' order by n ->> 'reason'), '') from jsonb_array_elements(j) n $$;
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 30, "gateway_online": true}', 5)), 'battery_low', 'battery at 30%: the admins are told');
select ok((select count(*) = 1 and bool_and(title = 'Replace the door lock batteries' and status = 'open' and assignee_user_id is null and source_kind = 'manual')
             from public.work_orders where property_id = 'dc500000-0000-4000-8000-0000000000a1' and source_ref = 'door_lock_battery'),
          'and one team to-do opens (unassigned: every staff role sees it in the task list)');
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 25, "gateway_online": true}', 10)), '', 'still low: no second alert');
select is((select count(*)::int from public.work_orders where source_ref = 'door_lock_battery' and property_id = 'dc500000-0000-4000-8000-0000000000a1'), 1, 'and no second to-do');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok(public.staff_door_lock_stats_v1('dc500000-0000-4000-8000-0000000000a1') @> '{"battery": 25, "battery_todo_open": true}', 'admin: the card shows 25% and the open to-do');
reset role;
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 33, "gateway_online": true}', 12)), '', 'a wobble to 33%: no alert');
select ok((select status = 'open' from public.work_orders where source_ref = 'door_lock_battery' and property_id = 'dc500000-0000-4000-8000-0000000000a1'),
          'and the to-do stays open (it closes only above 35%)');
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 80, "gateway_online": true}', 15)), '', 'new batteries: no alert');
select ok((select status = 'resolved' and resolution like 'Closed by itself%' from public.work_orders where source_ref = 'door_lock_battery' and property_id = 'dc500000-0000-4000-8000-0000000000a1'),
          'the to-do closes by itself above 35%');
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 28, "gateway_online": true}', 20)), 'battery_low', 'a new drop: told again');
select is((select count(*) filter (where status = 'open')::int || '/' || count(*)::int from public.work_orders where source_ref = 'door_lock_battery' and property_id = 'dc500000-0000-4000-8000-0000000000a1'),
          '1/2', 'with a new to-do');

select is(pg_temp.why(pg_temp.lk('{"ok": false, "step": "sign_in", "errcode": 10003}', 25)), '', 'sign-in failed once: no alert yet');
select is((select last_error from public.door_lock_status where property_id = 'dc500000-0000-4000-8000-0000000000a1'), 'TTLock sign-in failed (10003)', 'the reason is kept');
select is(pg_temp.why(pg_temp.lk('{"ok": false, "step": "lock"}', 50)), '', 'down 25 minutes: still no alert');
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 28, "gateway_online": false}', 55)), 'lock_unreachable', 'gateway offline, 30 minutes down in a row: one alert');
select is(pg_temp.why(pg_temp.lk('{"ok": false, "step": "sign_in"}', 60)), '', 'no repeat while it stays down');
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 28}', 62)), '', 'a run that did not ask the gateway list');
select ok((select down_since is not null and gateway_online = false from public.door_lock_status where property_id = 'dc500000-0000-4000-8000-0000000000a1'),
          'keeps the gateway''s last answer: still down');
select is(public.door_lock_reads_v1('dc500000-0000-4000-8000-0000000000a1', now() + interval '70 minutes'), '{"gateway": true, "entry": true}'::jsonb,
          'gateway offline: the next run asks the gateway list again after 15 minutes; the records not read yet');
select is(public.door_lock_reads_v1('dc500000-0000-4000-8000-0000000000a1', now() + interval '60 minutes'), '{"gateway": false, "entry": true}'::jsonb,
          'but not sooner');
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 28, "gateway_online": true}', 65)), '', 'back before the alert went out: no "connected again"');
select ok((select bool_and(sent_at is null and claimed_at = '-infinity') and count(*) = 1 from public.door_code_nudges where reason = 'lock_unreachable' and property_id = 'dc500000-0000-4000-8000-0000000000a1'),
          'and the alert that never went is dropped (never claimed again)');
select is(pg_temp.why(pg_temp.lk('{"ok": false, "step": "lock"}', 70)), '', 'a second outage');
select is(pg_temp.why(pg_temp.lk('{"ok": false, "step": "lock"}', 100)), 'lock_unreachable', 'down 30 minutes again: told');
select set_config('dc.down', (select ref from public.door_code_nudges where reason = 'lock_unreachable' and property_id = 'dc500000-0000-4000-8000-0000000000a1' and claimed_at > '-infinity'), true);
set local role service_role;
select lives_ok(format($$select public.door_codes_report_v1('{"nudges_sent": [{"reason": "lock_unreachable", "ref": "%s"}]}')$$, current_setting('dc.down')), 'the alert went out');
reset role;
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 28, "gateway_online": true}', 105)), 'lock_back', 'connected again: one note');
select is(pg_temp.why(pg_temp.lk('{"ok": true, "battery": 28, "gateway_online": true, "entry_read": true}', 110)), '', 'once');
select is(public.door_lock_reads_v1('dc500000-0000-4000-8000-0000000000a1', now() + interval '140 minutes'), '{"gateway": false, "entry": false}'::jsonb,
          'online: the gateway list and the records wait an hour (TTLock calls stay well under 30,000 a month)');
select is(public.door_lock_reads_v1('dc500000-0000-4000-8000-0000000000a1', now() + interval '170 minutes'), '{"gateway": true, "entry": true}'::jsonb, 'then both again');
select ok(not has_function_privilege('service_role', 'public.door_lock_reads_v1(uuid,timestamptz)', 'execute'), 'the reads helper is internal');
select ok((select bool_and(stay_uid is null) from public.door_code_nudges where reason in ('battery_low', 'lock_unreachable', 'lock_back')), 'the lock alerts name no stay');
update public.door_lock_status set down_since = now() - interval '40 minutes', updated_at = now(), last_error = 'The lock could not be read'
 where property_id = 'dc500000-0000-4000-8000-0000000000a1';
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_lock_stats_v1('dc500000-0000-4000-8000-0000000000a1') @> jsonb_build_object('connection', 'down', 'down_since', now() - interval '40 minutes'),
          'the card: offline since the outage began');
reset role;
update public.door_lock_status set updated_at = now() - interval '2 hours' where property_id = 'dc500000-0000-4000-8000-0000000000a1';
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_lock_stats_v1('dc500000-0000-4000-8000-0000000000a1') ->> 'connection', 'unknown', 'no fresh read for 30 minutes: not known');
reset role;

-- 7c. A test with no signal: it waits until the job has looked; Try again keeps an entry that came in during the wait
select set_config('dc.d2', (select id::text from public.door_codes where stay_uid = 'direct:dc700000-0000-4000-8000-0000000000d1' and removed_at is null), true);
set local role service_role;
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "add", "ok": true, "pwd_id": 900002}]}')$$, current_setting('dc.d2')), 'the new code is on the lock');
reset role;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_v1('direct:dc700000-0000-4000-8000-0000000000d1') #> '{start,allow_too_early}' = 'true'::jsonb, 'ten days ahead: the app hides Allow check-in now');
select is(public.staff_door_code_allow_v1('direct:dc700000-0000-4000-8000-0000000000d1') ->> 'reason', 'too_early',
          'owner: Allow check-in now ten days ahead is refused (it opens the day before check-in day)');
reset role;
update public.door_codes set allowed_at = now(), allowed_by = 'dc600000-0000-4000-8000-0000000000a1' where id = current_setting('dc.d2')::uuid; -- as if allowed the day before
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_allow_v1('direct:dc700000-0000-4000-8000-0000000000d1') ->> 'reason', 'started', 'a second tap: it already works');
reset role;
set local role service_role;
select ok((select count(*) = 1 from jsonb_array_elements(public.door_codes_tick_v1() -> 'jobs') j where j ->> 'id' = current_setting('dc.d2') and j ->> 'op' = 'change'),
          'one change on the next pass');
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "change", "ok": true}]}')$$, current_setting('dc.d2')), 'the lock took it');
reset role;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_test_v1('direct:dc700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "test": "waiting"}', 'owner: Test (any day)');
reset role;
update public.door_codes set test_started_at = now() - interval '6 minutes', test_first_at = now() - interval '6 minutes' where id = current_setting('dc.d2')::uuid;
select is(public.door_code_test_state_v1((select d from public.door_codes d where d.id = current_setting('dc.d2')::uuid), now()), 'waiting',
          'past 5 minutes but the job has not looked yet: still waiting');
set local role service_role;
select ok((select bool_or(t ->> 'id' = current_setting('dc.d2') and t -> 'expired' = 'true'::jsonb) from jsonb_array_elements(public.door_codes_tick_v1() -> 'tests') t), 'the job looks: expired');
select is((select jsonb_agg(n ->> 'reason') from jsonb_array_elements(public.door_codes_report_v1(format('{"tests": [{"id": "%s", "seen": false}]}', current_setting('dc.d2'))::jsonb) -> 'nudges') n),
          '["test_failed"]'::jsonb, 'not seen: one alert');
reset role;
select is(public.door_code_test_state_v1((select d from public.door_codes d where d.id = current_setting('dc.d2')::uuid), now()), 'failed', 'now it failed');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_test_v1('direct:dc700000-0000-4000-8000-0000000000d1') @> '{"ok": true, "test": "waiting"}', 'Try again: waiting again');
reset role;
set local role service_role;
select ok((select bool_or(t ->> 'id' = current_setting('dc.d2') and (t ->> 'since_ms')::bigint <= (extract(epoch from now() - interval '6 minutes') * 1000)::bigint)
             from jsonb_array_elements(public.door_codes_tick_v1() -> 'tests') t), 'the records are still read from the first tap');
reset role;

-- 7d. When the code starts (owner, 24 Dec): the earlier of unit ready and the check-in time; a unit ready on an earlier day waits for check-in day;
--     never before the earlier guest's check-out; Allow check-in now starts it at once. Unit ready = the app's one-tap mark (staff_room_ready_v1 writes
--     a room_ready mark for the day) or a sent cleaning report, whichever came first. The marks and reports are written here as those two write them.
create function pg_temp.ws(u text, n timestamptz default now()) returns jsonb language sql stable as $$
  select jsonb_build_object('at', w.valid_from, 'why', w.start_why) from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000a1', u, n) w $$;
create function pg_temp.at(d integer, t time, why text) returns jsonb language sql stable as $$ select jsonb_build_object('at', pg_temp.mnl(d, t), 'why', why) $$;
create function pg_temp.mark(d integer, t time) returns void language sql as $$
  insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
  values ('dc500000-0000-4000-8000-0000000000a1', (public.manila_today() + d)::text, 'room_ready', (public.manila_today() + d)::text, 'ready', 'dc600000-0000-4000-8000-0000000000a3', pg_temp.mnl(d, t)) $$;
create function pg_temp.unmark(d integer) returns void language sql as $$
  delete from public.staff_stay_marks where property_id = 'dc500000-0000-4000-8000-0000000000a1' and kind = 'room_ready' and item_key = (public.manila_today() + d)::text $$;
create function pg_temp.report(d integer, t time, k text, co integer) returns void language sql as $$
  insert into public.cleaning_sessions(submission_id, cleaner_name, cleaned_at, checkout_date, property_id, cleaning_type, submitted_by_user_id)
  values ('zz-dc-rep-' || d || '-' || t, 'Zz Demo', pg_temp.mnl(d, t), public.manila_today() + co, 'dc500000-0000-4000-8000-0000000000a1', k, 'dc600000-0000-4000-8000-0000000000a3') $$;
create function pg_temp.unreport() returns void language sql as $$ delete from public.cleaning_sessions where submission_id like 'zz-dc-rep-%' $$;
create function pg_temp.jobs(j jsonb, id text) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(x - 'id' - 'name' - 'code' - 'pwd_id' - 'end_ms'), '[]'::jsonb) from jsonb_array_elements(j -> 'jobs') x where x ->> 'id' = id $$;
create function pg_temp.ms(d integer, t time) returns bigint language sql stable as $$ select (extract(epoch from pg_temp.mnl(d, t)) * 1000)::bigint $$;

select is(pg_temp.ws('zz-dc-g@test.invalid'), pg_temp.at(60, '14:00', 'checkin'), 'nothing ready yet: the code starts at the check-in time');
select is((select count(*)::int from regexp_matches(pg_get_functiondef('public.door_code_window_v1(uuid,text,timestamptz)'::regprocedure), 'THE CHECK-IN-DAY LIMIT', 'g')), 1,
          'the check-in-day limit is one marked line, easy to take out');
select pg_temp.mark(59, '15:10');
select is(pg_temp.ws('zz-dc-g@test.invalid'), pg_temp.at(60, '00:00', 'checkin_day'), 'ready the day before: the code waits for check-in day, 00:00');
select ok(public.door_code_start_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-g@test.invalid', pg_temp.mnl(59, '16:00'))
            @> jsonb_build_object('waits_for_day', true, 'started', false, 'ready_at', pg_temp.mnl(59, '15:10'), 'ready_how', 'ready', 'ready_by_role', 'cleaner'),
          'the card: unit ready, waits for check-in day');
select ok(public.door_code_start_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-g@test.invalid', pg_temp.mnl(60, '00:30')) @> '{"waits_for_day": false, "started": true}',
          'and from 00:00 on check-in day it works');
select pg_temp.unmark(59); select pg_temp.mark(60, '11:20');
select is(pg_temp.ws('zz-dc-g@test.invalid'), pg_temp.at(60, '11:00', 'ready'), 'ready on the check-in day at 11:20: the code starts then (on the hour, so at once)');
select pg_temp.report(60, '12:05', 'turnover', 55);
select is(pg_temp.ws('zz-dc-g@test.invalid'), pg_temp.at(60, '11:00', 'ready'), 'the report sent after the ready press moves nothing');
select pg_temp.unmark(60);
select is(pg_temp.ws('zz-dc-g@test.invalid'), pg_temp.at(60, '12:00', 'report'), 'no press, the report alone: it starts when the report is sent');
select pg_temp.unreport(); select pg_temp.mark(60, '15:30');
select is(pg_temp.ws('zz-dc-g@test.invalid'), pg_temp.at(60, '14:00', 'checkin'), 'the check-in time came first: ready later changes nothing');
select pg_temp.unmark(60); select pg_temp.report(58, '10:00', 'mid_stay', 55); select pg_temp.report(58, '11:00', 'emergency', 55); select pg_temp.mark(54, '15:00');
select is(pg_temp.ws('zz-dc-g@test.invalid'), pg_temp.at(60, '14:00', 'checkin'),
          'a mid-stay or emergency clean, or a ready press before the earlier guest left (day 54, they leave day 55), is not unit ready');
select pg_temp.unreport(); select pg_temp.unmark(54);

select is(pg_temp.ws('zz-dc-f2@test.invalid'), pg_temp.at(52, '14:00', 'checkin'), 'back to back: the check-in time, after the earlier guest''s noon check-out');
select pg_temp.mark(52, '10:00');
select is(pg_temp.ws('zz-dc-f2@test.invalid'), pg_temp.at(52, '12:00', 'after_checkout'), 'ready pressed before they left: never before the earlier guest''s check-out');
update public.calendar_events set checkout_time = '15:00' where uid = 'zz-dc-f1@test.invalid';
select ok(pg_temp.ws('zz-dc-f2@test.invalid') = pg_temp.at(52, '15:00', 'after_checkout')
          and (select valid_to from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-f1@test.invalid')) = pg_temp.mnl(52, '15:00'),
          'a 3 PM late check-out: the next code starts at 3 PM, past the check-in time; the two meet');
update public.calendar_events set checkout_time = '13:30' where uid = 'zz-dc-f1@test.invalid';
select ok(pg_temp.ws('zz-dc-f2@test.invalid') ->> 'at' = (select to_jsonb(valid_to) #>> '{}' from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-f1@test.invalid'))
          and pg_temp.ws('zz-dc-f2@test.invalid') = pg_temp.at(52, '14:00', 'after_checkout'), 'a 1:30 PM check-out: both at 2 PM, they meet and never overlap');
select pg_temp.unmark(52); select pg_temp.mark(51, '15:00');
select is(pg_temp.ws('zz-dc-f2@test.invalid'), pg_temp.at(52, '14:00', 'checkin'), 'a ready press during the earlier stay does not count');
select pg_temp.unmark(51);
update public.calendar_events set checkout_time = null where uid = 'zz-dc-f1@test.invalid';
-- two stays leave on the check-in day, at 10 AM and at an agreed 3 PM (the 10 AM one sorts first by id): the later check-out counts
insert into public.calendar_events(id, property_id, uid, source, status, checkin_date, checkout_date, checkout_time, guest_name)
values ('00000000-0000-4000-8000-0000000000c0', 'dc500000-0000-4000-8000-0000000000a1', 'zz-dc-k0@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 77, public.manila_today() + 80, '10:00', 'Zl Early'),
       ('ffffffff-0000-4000-8000-0000000000c9', 'dc500000-0000-4000-8000-0000000000a1', 'zz-dc-k9@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 78, public.manila_today() + 80, '15:00', 'Zm Late'),
       (gen_random_uuid(), 'dc500000-0000-4000-8000-0000000000a1', 'zz-dc-k@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 80, public.manila_today() + 82, null, 'Zn Next');
select is(pg_temp.ws('zz-dc-k@test.invalid'), pg_temp.at(80, '15:00', 'after_checkout'), 'two earlier stays: the code starts after the later computed check-out (3 PM)');

select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select is(public.staff_door_code_allow_v1('zz-dc-in@test.invalid') ->> 'reason', 'no_code', 'Allow: no code yet, nothing to start');
select lives_ok($$select public.staff_door_code_set_v1('zz-dc-f2@test.invalid', null)$$, 'admin: a code for the back-to-back stay');
select ok(public.staff_door_code_v1('zz-dc-f2@test.invalid') -> 'start' @> '{"started": false, "allowed_at": null}' and public.staff_door_code_v1('zz-dc-f2@test.invalid') #> '{start,other_until}' <> 'null'::jsonb,
          'not started; another stay is in the unit now (the app asks once)');
select ok(public.staff_door_code_v1('zz-dc-f2@test.invalid') #> '{start,allow_too_early}' = 'true'::jsonb, 'weeks ahead: Allow check-in now is hidden');
select is(public.staff_door_code_allow_v1('zz-dc-f2@test.invalid') ->> 'reason', 'too_early', 'and refused');
reset role;

-- a stay arriving tomorrow, the unit's guest leaving tomorrow at noon; the unit marked ready tomorrow 9 AM, before they leave (the mark counts, the code
-- still waits for their check-out)
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-t@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 1, public.manila_today() + 2, 'Zt Tango');
select pg_temp.mark(1, '09:00');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select lives_ok($$select public.staff_door_code_set_v1('zz-dc-t@test.invalid', null)$$, 'admin: a code for the stay arriving tomorrow');
reset role;
select set_config('dc.t', (select id::text from public.door_codes where stay_uid = 'zz-dc-t@test.invalid' and removed_at is null), true);
set local role service_role;
select is(pg_temp.jobs(public.door_codes_tick_v1(), current_setting('dc.t')), jsonb_build_array(jsonb_build_object('op', 'add', 'start_ms', pg_temp.ms(1, '12:00'))),
          'ready before the earlier guest left: the code starts at their check-out');
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "add", "ok": true, "pwd_id": 900005}]}')$$, current_setting('dc.t')), 'on the lock');
reset role;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select ok(public.staff_door_code_v1('zz-dc-t@test.invalid') @> '{"test": "ready", "test_day": true}', 'cleaner: Test shows (the unit is marked ready)');
select is(public.staff_door_code_test_v1('zz-dc-t@test.invalid') ->> 'reason', 'earlier_guest', 'but the code never opens for a test before the earlier guest''s check-out');
reset role;
select ok((select test_open_at is null and test_started_at is null from public.door_codes where id = current_setting('dc.t')::uuid), 'nothing was opened or started');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_test_v1('zz-dc-t@test.invalid') ->> 'reason', 'earlier_guest', 'nor for the owner''s test');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
select ok(public.staff_door_code_v1('zz-dc-t@test.invalid') -> 'start' @> '{"allow_too_early": false, "started": false, "why": "after_checkout"}', 'the day before check-in day: Allow shows');
select ok(public.staff_door_code_allow_v1('zz-dc-t@test.invalid') -> 'start' @> '{"why": "allowed", "allowed_by_role": "admin", "started": true}',
          'Allow check-in now the day before: it starts now, before the earlier guest''s check-out (the owner''s own call)');
reset role;
select is(pg_temp.ws('zz-dc-t@test.invalid'), jsonb_build_object('at', date_trunc('hour', now(), 'Asia/Manila'), 'why', 'allowed'), 'the start is this hour');
select ok(exists (select 1 from public.door_code_events e join public.door_codes d on d.id = e.door_code_id
                   where d.stay_uid = 'zz-dc-t@test.invalid' and e.kind = 'allowed_early' and public.door_code_role_v1(e.by_user) = 'admin'), 'history: allowed early, by the admin');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select lives_ok($$select public.staff_door_code_set_v1('zz-dc-t@test.invalid', '6158')$$, 'admin: a new code for that stay');
select ok(public.staff_door_code_v1('zz-dc-t@test.invalid') -> 'start' @> '{"why": "allowed", "started": true}', 'Allow stays with the stay when its code changes');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
select is(public.staff_door_code_allow_v1('zz-dc-t@test.invalid') ->> 'reason', 'not_authorized', 'cleaner: no Allow');
reset role;
select pg_temp.unmark(1);

-- the server pass: ready the day before, a report after it, a cleaner's test, an undo
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select lives_ok($$select public.staff_door_code_set_v1('zz-dc-h@test.invalid', null)$$, 'owner: a code for H');
reset role;
select set_config('dc.h1', (select id::text from public.door_codes where stay_uid = 'zz-dc-h@test.invalid' and removed_at is null), true);
set local role service_role;
select is(pg_temp.jobs(public.door_codes_tick_v1(pg_temp.mnl(60, '09:00')), current_setting('dc.h1')), jsonb_build_array(jsonb_build_object('op', 'add', 'start_ms', pg_temp.ms(70, '14:00'))),
          'the code goes on the lock ahead of time, starting at the check-in time (an offline lock later still opens then)');
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "add", "ok": true, "pwd_id": 900003}]}')$$, current_setting('dc.h1')), 'on the lock');
reset role;
select pg_temp.mark(69, '15:10');
set local role service_role;
select is(pg_temp.jobs(public.door_codes_tick_v1(pg_temp.mnl(69, '15:15')), current_setting('dc.h1')), jsonb_build_array(jsonb_build_object('op', 'change', 'start_ms', pg_temp.ms(70, '00:00'))),
          'unit ready the day before: one change, the start moves to check-in day 00:00');
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "change", "ok": true}]}')$$, current_setting('dc.h1')), 'the lock took it');
reset role;
select pg_temp.report(69, '15:40', 'turnover', 62);
set local role service_role;
select is(pg_temp.jobs(public.door_codes_tick_v1(pg_temp.mnl(69, '15:45')), current_setting('dc.h1')), '[]'::jsonb, 'the report sent after the ready press: no second change');
reset role;
select is((select count(*)::int from public.door_code_events where door_code_id = current_setting('dc.h1')::uuid and kind = 'start_moved'), 1, 'and no second history entry');
select ok(public.door_code_test_day_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-h@test.invalid', public.manila_today() + 69)
          and public.door_code_test_day_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-h@test.invalid', public.manila_today() + 70)
          and not public.door_code_test_day_v1('dc500000-0000-4000-8000-0000000000a1', 'zz-dc-g@test.invalid', public.manila_today() + 59),
          'the cleaner may test from the ready press to the check-in day; not before ready');
-- door_lock_codes_20270206 review fix 10: the cleaner's digits follow the lock list (a read lists H's entry)
insert into public.door_lock_codes(property_id, pwd_id, name, pwd_type, start_at, end_at, kind, stay_uid, digits)
select d.property_id, d.ttlock_pwd_id, 'Zz test', 3, d.valid_from, d.valid_to + interval '1 day', 'guest', d.stay_uid, d.code from public.door_codes d where d.id = current_setting('dc.h1')::uuid
on conflict (property_id, pwd_id) do nothing;
select pg_temp.who('dc600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select ok(public.staff_door_code_v1('zz-dc-h@test.invalid') @> '{"test": "ready", "test_day": true}' and public.staff_door_code_v1('zz-dc-h@test.invalid') ->> 'code' ~ '^[0-9]{4}$',
          'cleaner, after the ready press: the digits and Test, before the check-in day');
select ok(public.staff_door_code_test_v1('zz-dc-h@test.invalid') @> '{"ok": true, "test": "opening"}', 'Test while the code waits for check-in day: it opens for the test');
select ok(public.staff_door_code_v1('zz-dc-h@test.invalid') ->> 'code' ~ '^[0-9]{4}$', 'the digits stay on the screen while it opens');
reset role;
set local role service_role;
select is(pg_temp.jobs(public.door_codes_tick_v1(), current_setting('dc.h1')), jsonb_build_array(jsonb_build_object('op', 'change', 'start_ms', (extract(epoch from date_trunc('hour', now(), 'Asia/Manila')) * 1000)::bigint)),
          'extra call 1: the start moves to now for the test');
reset role;
select is(public.door_code_test_state_v1((select d from public.door_codes d where d.id = current_setting('dc.h1')::uuid), now()), 'opening', 'until the lock has it: opening, no watch yet');
set local role service_role;
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "change", "ok": true}]}')$$, current_setting('dc.h1')), 'the lock took it');
reset role;
select is(public.door_code_test_state_v1((select d from public.door_codes d where d.id = current_setting('dc.h1')::uuid), now()), 'waiting', 'now the 5-minute watch runs: enter it on the keypad');
set local role service_role;
select ok((select bool_or(t ->> 'id' = current_setting('dc.h1')) from jsonb_array_elements(public.door_codes_tick_v1() -> 'tests') t), 'the server looks for it in the lock records');
select lives_ok(format($$select public.door_codes_report_v1('{"tests": [{"id": "%s", "seen": true}]}')$$, current_setting('dc.h1')), 'seen: tested');
select is(pg_temp.jobs(public.door_codes_tick_v1(), current_setting('dc.h1')), jsonb_build_array(jsonb_build_object('op', 'change', 'start_ms', pg_temp.ms(70, '00:00'))),
          'extra call 2: once tested, the start goes back to check-in day 00:00');
select lives_ok(format($$select public.door_codes_report_v1('{"lock": [{"id": "%s", "op": "change", "ok": true}]}')$$, current_setting('dc.h1')), 'the lock took it');
reset role;
select is((select jsonb_agg(e.detail ->> 'why' order by e.id) from public.door_code_events e where e.door_code_id = current_setting('dc.h1')::uuid and e.kind = 'start_moved'),
          '["checkin_day", "test", "checkin_day"]'::jsonb, 'history: waits for check-in day, opened for the test, back');
select pg_temp.unmark(69); select pg_temp.unreport();
set local role service_role;
select is(pg_temp.jobs(public.door_codes_tick_v1(), current_setting('dc.h1')), jsonb_build_array(jsonb_build_object('op', 'change', 'start_ms', pg_temp.ms(70, '14:00'))),
          'unit ready undone: the start goes back to the check-in time on the next pass');
reset role;

-- Try again after a failed test that opened the code early: the code is open for 20 minutes from the first tap. With 8 minutes left, the open window
-- stays; with under 6 left, it opens afresh from now (so the 5 minutes are never cut short by the start going back).
update public.door_codes set tested_at = null, lock_status = 'on_lock', start_why = 'test', valid_from = date_trunc('hour', now() - interval '12 minutes', 'Asia/Manila'),
       test_open_at = now() - interval '12 minutes', test_started_at = now() - interval '12 minutes', test_first_at = now() - interval '12 minutes'
 where id = current_setting('dc.h1')::uuid;
insert into public.door_code_nudges(reason, ref, property_id, stay_uid, claimed_at)
values ('test_failed', current_setting('dc.h1') || ':' || (extract(epoch from now() - interval '12 minutes') * 1000)::bigint, 'dc500000-0000-4000-8000-0000000000a1', 'zz-dc-h@test.invalid', now());
select is(public.door_code_test_state_v1((select d from public.door_codes d where d.id = current_setting('dc.h1')::uuid), now()), 'failed', 'a test before check-in day that was not seen');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_test_v1('zz-dc-h@test.invalid') @> '{"ok": true}', 'Try again with 8 minutes of the open window left');
reset role;
select ok((select test_open_at = now() - interval '12 minutes' and test_started_at = now() from public.door_codes where id = current_setting('dc.h1')::uuid), 'the open window stays as it was');
update public.door_codes set test_open_at = now() - interval '16 minutes', test_started_at = now() - interval '15 minutes', valid_from = date_trunc('hour', now() - interval '16 minutes', 'Asia/Manila')
 where id = current_setting('dc.h1')::uuid;
select is(public.door_code_test_state_v1((select d from public.door_codes d where d.id = current_setting('dc.h1')::uuid), now()), 'failed', 'failed again, 4 minutes of the window left');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_test_v1('zz-dc-h@test.invalid') @> '{"ok": true, "test": "waiting"}', 'Try again with under 6 minutes left');
reset role;
select ok((select test_open_at = now() and test_started_at = now() from public.door_codes where id = current_setting('dc.h1')::uuid)
          and exists (select 1 from public.door_code_events where door_code_id = current_setting('dc.h1')::uuid and kind = 'test_started' and detail = '{"open": true}' and at = now()),
          'the window opens afresh from now');

-- an early ready press does not silence the missing-report nudge (it reads the cleaning reports only), and pay stays on the report
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Synthetic house', true) on conflict (id) do nothing;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-dc-mr@test.invalid', 'airbnb', 'confirmed', public.manila_today() - 4, public.manila_today() - 2, 'Zm Missing');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by)
values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', (public.manila_today() - 2)::text, 'room_ready', (public.manila_today() - 2)::text, 'ready', 'dc600000-0000-4000-8000-0000000000a3')
on conflict do nothing;
select ok(exists (select 1 from public.s_missing_reports_v1(now()) m where m.checkout_date = public.manila_today() - 2),
          'unit ready pressed, no report yet: the missing-report nudge still asks for it');

-- 8. Cancelled and ended stays
select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok(public.staff_door_code_set_v1('zz-dc-b@test.invalid', null) @> '{"ok": true, "generated_from": "random"}', 'admin: Use on a stay without a phone gives a random code');
select ok(public.staff_door_code_set_v1('zz-dc-e@test.invalid', null) @> '{"ok": true, "code": "7392"}', 'admin: another stay');
reset role;
update public.calendar_events set status = 'cancelled' where uid = 'zz-dc-b@test.invalid';
set local role service_role;
select lives_ok($$select public.door_codes_tick_v1()$$, 'a pass after the cancellation');
reset role;
-- door_code_safeguards_20270206: a booking that drops off the calendar keeps its code (missing) until an owner or admin answers (here: Remove code)
select ok((select removed_at is null and missing_since is not null and code is not null from public.door_codes where stay_uid = 'zz-dc-b@test.invalid' and removed_at is null),
          'cancelled on the calendar: the code is kept, marked missing (safeguards)');
select pg_temp.who('dc600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok(public.staff_door_code_remove_v1('zz-dc-b@test.invalid') @> '{"ok": true, "on_lock": false}', 'admin: Remove code (the app asked once)');
reset role;
select ok((select bool_and(lock_status = 'removed' and code is null) and count(*) = 1 from public.door_codes where stay_uid = 'zz-dc-b@test.invalid' and removed_reason = 'cancelled'),
          'cancelled: removed, never on the lock, digits wiped');
set local role service_role;
select lives_ok(format($$select public.door_codes_tick_v1(%L::timestamptz)$$, pg_temp.mnl(42, '12:01')), 'a pass a minute after check-out');
reset role;
select ok((select removed_reason = 'ended' and code is null from public.door_codes where stay_uid = 'zz-dc-e@test.invalid' and coalesce(removed_reason, '') <> 'changed' order by set_at desc, removed_at desc limit 1), 'ended at check-out: removed and wiped');
set local role service_role;
select is(public.door_codes_report_v1(format('{"lock": [{"id": "%s", "op": "delete", "ok": false, "errcode": -3008, "errmsg": "Passcode does not exist"}]}', current_setting('dc.a'))::jsonb) -> 'nudges',
          '[]'::jsonb, 'a delete TTLock answers "passcode does not exist": no alert');
reset role;
select ok((select lock_status = 'removed' and code is null from public.door_codes where id = current_setting('dc.a')::uuid), 'it counts as removed: digits wiped, not tried again');

-- 9. History, and no digits where they do not belong
select set_config('dc.diag', 'DIAG ' || clock_timestamp() || ' ' || coalesce((select string_agg(concat_ws(' ', d.kind, d.generated_from, d.lock_status, d.removed_reason, d.set_at::text, d.removed_at::text, d.valid_from::text, d.valid_to::text), ' | ') from public.door_codes d where d.stay_uid = 'zz-dc-a@test.invalid'), 'none seen') || ' EV ' || (select string_agg(concat_ws(' ', e.kind, e.at::text, e.detail::text), ' ; ' order by e.id) from public.door_code_events e join public.door_codes d on d.id = e.door_code_id where d.stay_uid = 'zz-dc-a@test.invalid'), true);
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select set_config('dc.h', public.staff_door_code_history_v1('zz-dc-a@test.invalid')::text, true);
select ok((current_setting('dc.h')::jsonb #>> '{stays,0,stay_uid}') = 'zz-dc-a@test.invalid' and jsonb_array_length(current_setting('dc.h')::jsonb #> '{stays,0,codes}') = 3,
          current_setting('dc.diag') || ' json ' || coalesce(jsonb_array_length(current_setting('dc.h')::jsonb #> '{stays,0,codes}'), -1));
select ok(current_setting('dc.h')::jsonb::text !~ '4821', 'a removed code keeps its label, never its digits');
reset role;
select ok(not exists (select 1 from public.door_code_events e where (e.detail - 'errcode')::text ~ '[0-9]{4}'), 'no event holds a code');

-- 10. The off switch
update public.app_settings set value = value || '{"enabled": false}'::jsonb where key = 'door_codes';
select pg_temp.who('dc600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_v1('zz-dc-a@test.invalid') ->> 'reason', 'off', 'off: the app hides the feature');
select is(public.staff_door_lock_stats_v1('dc500000-0000-4000-8000-0000000000a1') ->> 'reason', 'off', 'off: no lock stats card either');
reset role;
set local role service_role;
select ok(public.door_codes_tick_v1() @> '{"enabled": false, "jobs": [], "nudges": []}', 'off: the server does nothing');
reset role;

select * from finish();
rollback;
