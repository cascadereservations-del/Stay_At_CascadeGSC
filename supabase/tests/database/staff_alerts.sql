-- staff_alerts_20270207: the alerts that need a person now. MADE-UP property use, people, stays, chats and codes only. Inside begin/rollback.
-- The job takes its own clock (p_now), so the 15 and 30 minute rules and the night rule are tested at fixed Manila hours of one day (tomorrow's date + 100,
-- far from any real row). What reads the wall clock (airbnb_block_gaps_v1, the app functions) is tested on its own at the end.
begin;
select plan(127);

create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.d(n integer) returns date language sql stable as $$ select public.manila_today() + 100 + n $$;
create function pg_temp.at(n integer, t time) returns timestamptz language sql stable as $$ select (pg_temp.d(n) + t) at time zone 'Asia/Manila' $$;
create function pg_temp.al(k text, r text default null) returns public.staff_alerts language sql stable as $$
  select s from public.staff_alerts s where s.kind = k and (r is null or s.ref = r) order by s.closed_at desc nulls first, s.opened_at desc limit 1 $$;
create function pg_temp.to_list(j jsonb) returns text language sql immutable as $$ select coalesce(string_agg(x ->> 'to', ',' order by x ->> 'to'), '') from jsonb_array_elements(j -> 'pushes') x $$;
create function pg_temp.body(j jsonb, t text) returns text language sql immutable as $$ select x ->> 'body' from jsonb_array_elements(j -> 'pushes') x where x ->> 'to' = t limit 1 $$;
create temp table r(k text primary key, j jsonb) on commit drop;
create function pg_temp.tick(p_k text, p_at timestamptz) returns jsonb language plpgsql as $$ declare v jsonb; begin v := public.staff_alerts_tick_v1(p_at); insert into r values (p_k, v) on conflict (k) do update set j = excluded.j; return v; end $$;

-- 1. Shape and rights
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) and count(*) = 15 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname ~ '^staff_alerts?_'), 'all 15 functions: security definer, empty search_path');
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_alerts_v1()', 'public.staff_alert_take_v1(uuid,boolean)', 'public.staff_alert_sorted_v1(uuid,text)']) f), 'app functions: signed-in people only');
select ok((select bool_and(has_function_privilege('service_role', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
             from unnest(array['public.staff_alerts_tick_v1(timestamptz)', 'public.staff_alerts_report_v1(jsonb,timestamptz)', 'public.staff_alert_recipients_v1(text,uuid)', 'public.staff_alerts_live_v1()']) f), 'job functions: the service role only');
select ok((select bool_and(not has_function_privilege(r, p.oid, 'execute')) from pg_proc p, unnest(array['anon', 'authenticated', 'service_role']) r
            where p.pronamespace = 'public'::regnamespace and p.proname in ('staff_alert_causes_v1', 'staff_alert_fixed_v1', 'staff_alerts_sync_v1', 'staff_alerts_tasks_clear_v1', 'staff_alerts_waiting_v1', 'staff_alert_push_v1', 'staff_alert_guest_today_v1', 'staff_alert_feed_fresh_v1')), 'the helpers are internal');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.staff_alerts'::regclass)
          and (select bool_and(not has_table_privilege(r, 'public.staff_alerts', p)) from unnest(array['anon', 'authenticated', 'service_role']) r, unnest(array['select', 'insert', 'update', 'delete']) p), 'the table is reached through the functions only');
select is((select value from public.app_settings where key = 'staff_alerts'), '{"repeat": true}'::jsonb, 'repeats are on from the start');

-- 2. Fixture: the house, five made-up people
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Synthetic Alerts', true) on conflict (id) do nothing;
insert into auth.users(id, raw_app_meta_data) select ('a1e00000-0000-4000-8000-0000000000a' || n)::uuid, jsonb_build_object('display_name', x) from (values (1, 'Zo Owner'), (2, 'Za Admin'), (3, 'Zc Cleaner'), (4, 'Zf Finance'), (5, 'Zb Admin')) v(n, x);
insert into public.staff_access_profiles(user_id, role) select ('a1e00000-0000-4000-8000-0000000000a' || n)::uuid, x from (values (1, 'owner'), (2, 'admin'), (3, 'cleaner'), (4, 'finance'), (5, 'admin')) v(n, x);
insert into public.staff_property_access(user_id, property_id) select ('a1e00000-0000-4000-8000-0000000000a' || n)::uuid, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' from generate_series(2, 5) n;
insert into public.staff_push_subscriptions(user_id, endpoint, p256dh, auth, topics)
select ('a1e00000-0000-4000-8000-0000000000a' || n)::uuid, 'https://push.test.invalid/alerts-' || n, repeat('k', 87), repeat('a', 22), t from (values (1, array['inbox']), (2, array['notices']), (3, array['notices'])) v(n, t);
insert into public.calendar_sync_log(property_id, source, synced_at, event_count, status) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'airbnb', pg_temp.at(0, '09:00'), 1, 'ok');
select is(public.door_lock_property_v1(null), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid, 'one house');
select is((select count(*)::int from public.staff_alert_recipients_v1('admins') x where x.endpoint like '%alerts-%'), 1, 'admins: the phone counts without the inbox topic');
select is((select count(*)::int from public.staff_alert_recipients_v1('everyone') x where x.endpoint like '%alerts-%'), 3, 'everyone: three phones');
select is((select count(*)::int from public.staff_alert_recipients_v1('owner') x where x.endpoint like '%alerts-%'), 1, 'owner: one phone');
select is((select count(*)::int from public.staff_alert_recipients_v1('nonsense')), 0, 'an unknown audience reaches nobody');

-- 3. A plain guest chat: 0, 15, 30 (owner and Telegram), then every 30
select is(pg_temp.to_list(pg_temp.tick('empty', pg_temp.at(0, '06:00'))), '', 'nothing open: nothing sent');
insert into public.concierge_handoffs(id, psid, guest_name, guest_text, risk, options, status, created_at)
values ('a1e10000-0000-4000-8000-000000000001', 'zz-al-1', 'Zara Test', 'made up', 'complaint', '[]', 'open', pg_temp.at(0, '09:58'));
select is(pg_temp.to_list(pg_temp.tick('g1', pg_temp.at(0, '10:00'))), 'admins', 'first buzz: admins only');
select is(pg_temp.body((select j from r where k = 'g1'), 'admins'), 'Do now: A guest needs a person.', 'the lock-screen words name nobody');
select is((pg_temp.al('guest', 'zz-al-1')).title, 'A guest needs a person: Zara', 'the list in the app has the first name only');
select is(pg_temp.to_list(pg_temp.tick('g2', pg_temp.at(0, '10:05'))), '', '5 minutes later: quiet');
select is(pg_temp.to_list(pg_temp.tick('g3', pg_temp.at(0, '10:15'))), 'admins', '15 minutes: again, still admins only');
select is(jsonb_array_length((select j from r where k = 'g3') -> 'telegram'), 0, 'no Telegram yet');
select is(pg_temp.to_list(pg_temp.tick('g4', pg_temp.at(0, '10:30'))), 'admins,owner', '30 minutes: the owner joins');
select is((select j from r where k = 'g4') -> 'telegram' -> 0 ->> 'text', 'Do now: A guest needs a person. Nobody has taken it yet.', '30 minutes: Telegram, once');
select is(pg_temp.to_list(pg_temp.tick('g5', pg_temp.at(0, '10:45'))), '', 'then not every 15');
select is(pg_temp.to_list(pg_temp.tick('g6', pg_temp.at(0, '11:00'))), 'admins,owner', 'but every 30');
select is(jsonb_array_length((select j from r where k = 'g6') -> 'telegram'), 0, 'Telegram is not repeated');
select isnt((select j from r where k = 'g4') -> 'pushes' -> 0 ->> 'tag', (select j from r where k = 'g6') -> 'pushes' -> 0 ->> 'tag', 'each repeat is a new alert on the phone');
insert into public.concierge_handoffs(id, psid, guest_name, guest_text, risk, options, status, created_at)
values ('a1e10000-0000-4000-8000-000000000002', 'zz-al-1', 'Zara Test', 'made up', 'uncertain', '[]', 'open', pg_temp.at(0, '11:02'));
select is(pg_temp.to_list(pg_temp.tick('g7', pg_temp.at(0, '11:05'))), '', 'the same guest again: no new alert');
select is((select count(*)::int from public.staff_alerts where kind = 'guest'), 1, 'one alert per guest');
-- taken, nobody in the house today: no hourly reminder
update public.staff_alerts set taken_by = 'a1e00000-0000-4000-8000-0000000000a2', taken_at = pg_temp.at(0, '11:10') where ref = 'zz-al-1';
select is(pg_temp.to_list(pg_temp.tick('g8', pg_temp.at(0, '13:00'))), '', 'taken, no guest today: quiet');
update public.concierge_handoffs set status = 'sent', resolved_at = pg_temp.at(0, '13:01') where psid = 'zz-al-1';
select is(pg_temp.to_list(pg_temp.tick('g9', pg_temp.at(0, '13:05'))), '', 'answered: quiet');
select is((pg_temp.al('guest', 'zz-al-1')).closed_note, 'Someone answered the guest.', 'answered: it closes by itself and says why');
insert into public.concierge_handoffs(id, psid, guest_name, guest_text, risk, options, status, created_at)
values ('a1e10000-0000-4000-8000-000000000003', 'zz-al-1', 'Zara Test', 'made up', 'complaint', '[]', 'open', pg_temp.at(0, '13:20'));
select is(pg_temp.to_list(pg_temp.tick('g10', pg_temp.at(0, '13:25'))), 'admins', 'a new ask after that: a new alert, from the start');
update public.concierge_handoffs set status = 'dismissed' where psid = 'zz-al-1';

-- 4. Lockout: the owner at once, at night too, and an answer does not close it
insert into public.concierge_handoffs(id, psid, guest_name, guest_text, risk, options, status, created_at)
values ('a1e10000-0000-4000-8000-000000000004', 'zz-al-2', null, 'made up', 'access', '[]', 'open', pg_temp.at(0, '22:00')),
       ('a1e10000-0000-4000-8000-000000000005', 'zz-al-3', null, 'made up', 'complaint', '[]', 'open', pg_temp.at(0, '22:00')),
       ('a1e10000-0000-4000-8000-000000000006', 'zz-al-old', null, 'made up', 'access', '[]', 'open', pg_temp.at(-20, '22:00'));
select is(pg_temp.to_list(pg_temp.tick('n1', pg_temp.at(0, '22:05'))), 'admins,owner', 'lockout at 10 PM: admins and owner at once');
select is(pg_temp.body((select j from r where k = 'n1'), 'owner'), 'Do now: A guest can''t get in.', 'only the lockout buzzes, the plain chat waits');
select ok((pg_temp.al('guest', 'zz-al-3')).id is not null and (pg_temp.al('guest', 'zz-al-3')).buzz_count = 0, 'the plain chat is on the list all night, without a buzz');
select ok((pg_temp.al('guest', 'zz-al-old')).id is null, 'a chat left open for 20 days never starts an alert');
update public.concierge_handoffs set status = 'sent' where psid = 'zz-al-2';
select is(pg_temp.to_list(pg_temp.tick('n2', pg_temp.at(0, '22:20'))), '', 'answered: no more 15-minute buzzes');
select ok((pg_temp.al('guest', 'zz-al-2')).closed_at is null and (pg_temp.al('guest', 'zz-al-2')).gone_at is not null, 'answered lockout: still open until someone taps Sorted');
insert into public.concierge_handoffs(id, psid, guest_name, guest_text, risk, options, status, created_at)
values ('a1e10000-0000-4000-8000-000000000007', 'zz-al-2', null, 'made up', 'access', '[]', 'open', pg_temp.at(0, '22:28'));
select is(pg_temp.to_list(pg_temp.tick('n3', pg_temp.at(0, '22:30'))), 'admins,owner', 'the guest is locked out again: from the start');
update public.staff_alerts set closed_at = pg_temp.at(0, '22:40'), closed_how = 'person', closed_note = 'Sorted.' where ref = 'zz-al-2';
select is(pg_temp.to_list(pg_temp.tick('n4', pg_temp.at(0, '22:45'))), '', 'Sorted by a person while the chat is open: it stays closed');
select ok((pg_temp.al('guest', 'zz-al-2')).closed_at is not null, 'and no second row');
select is(pg_temp.to_list(pg_temp.tick('n5', pg_temp.at(1, '06:55'))), '', '6:55 AM: still night');
select is(pg_temp.to_list(pg_temp.tick('n6', pg_temp.at(1, '07:00'))), 'admins', '7 AM: the plain chat starts, admins first');
update public.concierge_handoffs set status = 'sent';
select pg_temp.tick('n7', pg_temp.at(1, '07:05'));
select is((select count(*)::int from public.staff_alerts where closed_at is null), 0, 'all closed');

-- 5. Door code
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, created_at)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', v.uid, 'airbnb', 'confirmed', pg_temp.d(v.a), pg_temp.d(v.b), v.name, v.at
from (values ('zz-al-s1@test.invalid', 2, 4, 'Zeno Alpha', pg_temp.at(-5, '10:00')), ('zz-al-s2@test.invalid', 9, 11, 'Zia Bravo', pg_temp.at(-5, '10:00'))) v(uid, a, b, name, at);
select is(pg_temp.to_list(pg_temp.tick('d1', pg_temp.at(1, '13:50'))), '', 'arrival in more than 24 hours: not urgent');
select is(pg_temp.to_list(pg_temp.tick('d2', pg_temp.at(1, '14:00'))), 'admins', '24 hours before check-in and no code: do now');
select is(pg_temp.body((select j from r where k = 'd2'), 'admins'), 'Do now: no door code on the lock. The guest arrives tomorrow.', 'the words: no name, no code');
select is((pg_temp.al('door_code', 'zz-al-s1@test.invalid')).title, 'No door code on the lock: Zeno', 'the app says whose');
insert into public.door_codes(property_id, stay_uid, code, kind, valid_from, valid_to, lock_status, set_at)
values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-s1@test.invalid', '4821', 'custom', pg_temp.at(2, '14:00'), pg_temp.at(4, '12:00'), 'pending', pg_temp.at(1, '14:05'));
select pg_temp.tick('d3', pg_temp.at(1, '14:10'));
select is((pg_temp.al('door_code', 'zz-al-s1@test.invalid')).title, 'No door code on the lock: Zeno', 'saved in the app but not on the lock: still no code');
update public.door_codes set lock_status = 'on_lock' where stay_uid = 'zz-al-s1@test.invalid';
select pg_temp.tick('d4', pg_temp.at(1, '14:12'));
select is((pg_temp.al('door_code', 'zz-al-s1@test.invalid')).title, 'Door code not sent: Zeno', 'on the lock but not sent: the same alert, new words');
update public.door_codes set sent_at = pg_temp.at(1, '14:20') where stay_uid = 'zz-al-s1@test.invalid';
select pg_temp.tick('d5', pg_temp.at(1, '14:25'));
select is((pg_temp.al('door_code', 'zz-al-s1@test.invalid')).closed_note, 'The code is on the lock and sent.', 'on the lock and sent: closed');
update public.door_codes set lock_check = 'not_found', linked_at = pg_temp.at(1, '14:10') where stay_uid = 'zz-al-s1@test.invalid';
select is(pg_temp.to_list(pg_temp.tick('d5a', pg_temp.at(3, '10:00'))), 'admins', 'the lock lost the code while the guest is staying: do now');
select is((pg_temp.al('door_code', 'zz-al-s1@test.invalid')).title, 'The door code is no longer on the lock: Zeno', 'and it says so');
update public.door_codes set lock_check = null where stay_uid = 'zz-al-s1@test.invalid';
select pg_temp.tick('d5b', pg_temp.at(3, '10:05'));
select ok((pg_temp.al('door_code', 'zz-al-s1@test.invalid')).closed_at is not null, 'back on the lock: closed');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, created_at)
values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-s3@test.invalid', 'direct', 'confirmed', pg_temp.d(5), pg_temp.d(6), 'Zed Charlie', pg_temp.at(5, '16:00'));
select is(pg_temp.to_list(pg_temp.tick('d6', pg_temp.at(5, '16:10'))), '', 'a booking 10 minutes old: its code is still being made');
select is(pg_temp.to_list(pg_temp.tick('d7', pg_temp.at(5, '16:15'))), 'admins', 'booked for today, after check-in time, 15 minutes old: do now');
select is(pg_temp.to_list(pg_temp.tick('d8', pg_temp.at(5, '21:30'))), 'admins', 'arrives today: buzzes at night too');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-s3testinvalid', 'checked_in', 'stay', 'done', 'a1e00000-0000-4000-8000-0000000000a2');
select pg_temp.tick('d8a', pg_temp.at(5, '21:35'));
select is((pg_temp.al('door_code', 'zz-al-s3@test.invalid')).closed_note, 'The guest is in.', 'marked in: closed');
delete from public.staff_stay_marks where stay_key = 'zz-al-s3testinvalid';
select pg_temp.tick('d8b', pg_temp.at(5, '21:40'));
select pg_temp.tick('d9', pg_temp.at(6, '13:00'));
select ok((pg_temp.al('door_code', 'zz-al-s3@test.invalid')).closed_at is null and (pg_temp.al('door_code', 'zz-al-s3@test.invalid')).gone_at is not null, 'the guest left and nobody sent the code: it stays as missed');
select is(pg_temp.to_list(pg_temp.tick('d10', pg_temp.at(6, '15:00'))), '', 'missed: on the screen, no buzz');
update public.calendar_events set status = 'cancelled' where uid = 'zz-al-s3@test.invalid';
select pg_temp.tick('d11', pg_temp.at(6, '15:05'));
select is((pg_temp.al('door_code', 'zz-al-s3@test.invalid')).closed_note, 'The stay is no longer booked.', 'cancelled: closed');
update public.app_settings set value = value || '{"enabled": false}' where key = 'door_codes';
select is(pg_temp.to_list(pg_temp.tick('d12', pg_temp.at(8, '15:00'))), '', 'door codes switched off: no alert');

-- 6. The lock. Stay 2 is from day 9 to 11.
insert into public.door_lock_status(property_id, down_since, last_ok_at, updated_at) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.at(7, '10:00'), pg_temp.at(7, '10:00'), pg_temp.at(7, '10:00'));
select is(pg_temp.to_list(pg_temp.tick('l1', pg_temp.at(7, '12:00'))), '', 'offline with nobody due: not urgent');
select is(public.staff_alerts_waiting_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.at(7, '12:00')) -> 'lock', '1'::jsonb, 'it is one of the things that can wait');
select is(pg_temp.to_list(pg_temp.tick('l2', pg_temp.at(8, '14:30'))), 'admins', 'a guest within 24 hours: do now');
update public.door_lock_status set down_since = null, last_ok_at = pg_temp.at(8, '14:31');
select pg_temp.tick('l3', pg_temp.at(8, '14:35'));
select is((pg_temp.al('lock')).closed_note, 'The lock answered again.', 'connected: closed');
update public.staff_alerts set taken_by = 'a1e00000-0000-4000-8000-0000000000a2', taken_at = pg_temp.at(8, '14:32') where kind = 'lock';
update public.door_lock_status set down_since = pg_temp.at(8, '14:40');
select is(pg_temp.to_list(pg_temp.tick('l4', pg_temp.at(8, '15:15'))), '', 'offline again within the hour: no new first buzz');
select ok((select count(*) = 1 and bool_and(closed_at is null and taken_by is not null) from public.staff_alerts where kind = 'lock'), 'the same alert, still with the person who took it');
select is(pg_temp.to_list(pg_temp.tick('l5', pg_temp.at(8, '16:30'))), '', 'taken, no guest today: no hourly reminder');
select is(pg_temp.to_list(pg_temp.tick('l6', pg_temp.at(9, '15:00'))), 'user', 'taken, guest today: a reminder to the person who has it');
select is((select j from r where k = 'l6') -> 'pushes' -> 0 ->> 'user_id', 'a1e00000-0000-4000-8000-0000000000a2', 'that person only');
select is(pg_temp.to_list(pg_temp.tick('l7', pg_temp.at(9, '15:30'))), '', 'not every 30 minutes');
select is(pg_temp.to_list(pg_temp.tick('l8', pg_temp.at(9, '16:00'))), 'user', 'every hour');
update public.door_lock_status set down_since = null, last_ok_at = pg_temp.at(9, '16:01');
select pg_temp.tick('l9', pg_temp.at(9, '16:05'));

-- 7. Findings, problems, payments, danger
insert into public.verifier_findings(key, check_id, severity, title, detail, status, first_seen, last_seen) values
  ('V1:zz-al', 'V1', 'red', 'Double booked', jsonb_build_object('a', jsonb_build_object('from', pg_temp.d(30), 'to', pg_temp.d(32), 'guest', 'Zq'), 'b', jsonb_build_object('from', pg_temp.d(31), 'to', pg_temp.d(33))), 'open', pg_temp.at(12, '10:00'), pg_temp.at(12, '10:00')),
  ('V2:zz-al', 'V2', 'red', 'Confirmed but not on the calendar', '{}', 'open', pg_temp.at(12, '10:00'), pg_temp.at(12, '10:00')),
  ('V5:zz-al', 'V5', 'yellow', 'A small thing', '{}', 'open', pg_temp.at(12, '10:00'), pg_temp.at(12, '10:00'));
insert into public.work_orders(id, property_id, source_kind, title, priority, status, blocks_arrival) values ('a1e20000-0000-4000-8000-000000000001', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'manual', 'Synthetic: no water', 'urgent', 'open', true);
select is(pg_temp.to_list(pg_temp.tick('f1', pg_temp.at(12, '10:05'))), 'admins', 'three at once: one push, not three');
select ok(pg_temp.body((select j from r where k = 'f1'), 'admins') like 'Do now: % And 2 more.', 'it says how many more');
select is((pg_temp.al('double')).detail, to_char(pg_temp.d(30)::date, 'FMDD FMMon') || ' to ' || to_char(pg_temp.d(32)::date, 'FMDD FMMon') || ' and ' || to_char(pg_temp.d(31)::date, 'FMDD FMMon') || ' to ' || to_char(pg_temp.d(33)::date, 'FMDD FMMon'), 'an overlap names dates in plain words, not guests');
select is((select count(*)::int from public.staff_alerts where closed_at is null), 3, 'a yellow check is not urgent');
update public.verifier_findings set status = 'resolved', resolved_at = pg_temp.at(12, '11:00') where key in ('V1:zz-al', 'V2:zz-al');
select pg_temp.tick('f2', pg_temp.at(12, '11:05'));
select is((pg_temp.al('check')).closed_note, 'The next check passed.', 'the check passed: closed');
select ok((pg_temp.al('double')).closed_at is null, 'the overlap is gone but the Airbnb calendar is old: stays open');
insert into public.calendar_sync_log(property_id, source, synced_at, event_count, status) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'airbnb', pg_temp.at(12, '11:06'), 1, 'ok');
select pg_temp.tick('f3', pg_temp.at(12, '11:10'));
select is((pg_temp.al('double')).closed_note, 'The stays no longer overlap.', 'a fresh calendar proves it: closed');
select is((pg_temp.al('blocks')).closed_at, null::timestamptz, 'the problem stays');
update public.work_orders set status = 'resolved', resolved_at = now(), resolution = 'Synthetic: fixed' where id = 'a1e20000-0000-4000-8000-000000000001';
select pg_temp.tick('f4', pg_temp.at(12, '11:15'));
select is((pg_temp.al('blocks')).closed_note, 'A person closed the problem.', 'until a person closes it');
insert into public.hazard_alerts(id, kind, level, title, what, where_text, when_text, do_now, source, issued_at, bulletin, expires_at, stale, fetched_at) values
  ('zz-al-tcws', 'tcws', 'Signal No. 3', 'Synthetic storm', 'x', 'x', 'x', 'Stay inside.', 'TEST', pg_temp.at(13, '01:00'), 'x', pg_temp.at(13, '09:00'), false, pg_temp.at(13, '01:00')),
  ('zz-al-low', 'tcws', 'Signal No. 2', 'Synthetic wind', 'x', 'x', 'x', 'Watch.', 'TEST', pg_temp.at(13, '01:00'), 'x', pg_temp.at(13, '09:00'), false, pg_temp.at(13, '01:00'));
select is(pg_temp.to_list(pg_temp.tick('h1', pg_temp.at(13, '02:00'))), 'everyone', 'signal 3 at 2 AM: everyone');
select is(pg_temp.body((select j from r where k = 'h1'), 'everyone'), 'Wind signal 3. Stay inside.', 'in plain words');
select is((select count(*)::int from public.staff_alerts where kind = 'danger'), 1, 'signal 2 is not danger');
select is(pg_temp.to_list(pg_temp.tick('h2', pg_temp.at(13, '02:30'))), '', 'danger buzzes once');
select pg_temp.tick('h3', pg_temp.at(13, '09:05'));
select is((pg_temp.al('danger')).closed_note, 'The warning ended.', 'over: closed');

-- 8. Nobody reached, and the off switch
insert into public.concierge_handoffs(id, psid, guest_text, risk, options, status, created_at) values ('a1e10000-0000-4000-8000-000000000008', 'zz-al-4', 'made up', 'complaint', '[]', 'open', pg_temp.at(14, '09:59'));
select is(pg_temp.to_list(pg_temp.tick('x1', pg_temp.at(14, '10:00'))), 'admins', 'sent to the admins');
insert into r values ('x2', public.staff_alerts_report_v1(jsonb_build_array(jsonb_build_object('to', 'admins', 'ids', (select j from r where k = 'x1') -> 'pushes' -> 0 -> 'ids', 'sent', 0)), pg_temp.at(14, '10:00')));
select is(pg_temp.to_list((select j from r where k = 'x2')), 'owner', 'no phone took it: the owner at once');
select is(jsonb_array_length((select j from r where k = 'x2') -> 'telegram'), 1, 'and Telegram');
select is(public.staff_alerts_report_v1('{}'::jsonb) ->> 'reason', 'bad_request', 'a report that is not a list is refused');
delete from public.staff_push_subscriptions where endpoint = 'https://push.test.invalid/alerts-2';
select is(pg_temp.to_list(pg_temp.tick('x3', pg_temp.at(14, '10:15'))), 'owner', 'no admin has a phone: the owner gets it');
update public.app_settings set value = '{"repeat": false}' where key = 'staff_alerts';
select is(pg_temp.to_list(pg_temp.tick('x4', pg_temp.at(14, '11:00'))), '', 'repeats off: one buzz only');
update public.app_settings set value = '{"repeat": true}' where key = 'staff_alerts';
update public.concierge_handoffs set status = 'sent';

delete from public.job_heartbeats where job_name = 'staff-alerts-5m';
select ok(not public.staff_alerts_live_v1(), 'no job installed: the older pushes keep running');
insert into public.job_heartbeats(job_name, expected_interval_seconds, last_succeeded_at) values ('staff-alerts-5m', 600, now()) on conflict (job_name) do update set last_succeeded_at = now();
select ok(public.staff_alerts_live_v1(), 'the job ran just now: they may stay quiet');
update public.job_heartbeats set last_succeeded_at = now() - interval '16 minutes' where job_name = 'staff-alerts-5m';
select ok(not public.staff_alerts_live_v1(), 'the job stopped: they are back');

-- 9. The 8 AM line
select is((pg_temp.tick('m1', pg_temp.at(15, '07:55'))) -> 'morning', 'null'::jsonb, 'not before 8');
select ok((pg_temp.tick('m2', pg_temp.at(15, '08:00'))) -> 'morning' ->> 'body' ~ '^[0-9]+ things? to do today, none urgent[.] Tap to see them[.]$', '8 AM: one line with the count');
select is((pg_temp.tick('m3', pg_temp.at(15, '08:05'))) -> 'morning', 'null'::jsonb, 'once a day');

-- 10. Tasks that close by themselves
insert into public.follow_up_tasks(property_id, purpose, title, status, source_kind, source_ref, idempotency_key, created_at)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'other', 'Synthetic ' || k, 'open', k, ref, 'system:' || k || ':' || ref, now() - interval '1 day' from (values
  ('supply_reminder', 'a1e30000-0000-4000-8000-000000000001'), ('restock_reminder', 'a1e40000-0000-4000-8000-000000000002:2027-01-01'), ('restock_reminder', 'not-an-id'),
  ('stay_continues', '2026-01-02:ZZ'), ('stay_continues', '2026-13-45:ZZ'), ('meter_estimate_blocked', 'a1e50000-0000-4000-8000-000000000001'), ('booking_folio', 'zz-al-folio-1')) v(k, ref);
insert into public.inventory_items(id, property_id, name, category, qty_on_hand, reorder_below, is_active) values
  ('a1e40000-0000-4000-8000-000000000001', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Synthetic soap', 'toiletries', 9, 2, true), ('a1e40000-0000-4000-8000-000000000002', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Synthetic tea', 'toiletries', 9, 2, true);
insert into public.supply_reminders(property_id, item_id, kind, ref) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'a1e40000-0000-4000-8000-000000000001', 'staff', 'a1e30000-0000-4000-8000-000000000001');
insert into public.inventory_stock_movements(item_id, property_id, kind, quantity_before, quantity_after, reason, actor_user_id, idempotency_key, created_at)
values ('a1e40000-0000-4000-8000-000000000001', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'reconcile', 1, 9, 'Synthetic older count', 'a1e00000-0000-4000-8000-0000000000a2', 'zz-al-count-older-1', now() - interval '3 days');
select is(public.staff_alerts_tasks_clear_v1(), 2, 'closed: a join that is gone, a reading that has settled');
select is((select status from public.follow_up_tasks where idempotency_key = 'system:supply_reminder:a1e30000-0000-4000-8000-000000000001'), 'open', 'stock above its level but not counted since the reminder: someone saw something, so it stays');
insert into public.inventory_stock_movements(item_id, property_id, kind, quantity_before, quantity_after, reason, actor_user_id, idempotency_key)
select i, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'reconcile', 1, 9, 'Synthetic count', 'a1e00000-0000-4000-8000-0000000000a2', 'zz-al-count-' || i from unnest(array['a1e40000-0000-4000-8000-000000000001', 'a1e40000-0000-4000-8000-000000000002']::uuid[]) i;
select is(public.staff_alerts_tasks_clear_v1(), 2, 'counted above the level: both close');
select is((select string_agg(source_ref, ',' order by source_ref) from public.follow_up_tasks where title like 'Synthetic %' and status = 'open'), '2026-13-45:ZZ,not-an-id,zz-al-folio-1', 'an unreadable ref is left alone, and money never closes by itself');

insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzalpast', 'airbnb', 'confirmed', public.manila_today() - 9, public.manila_today() - 1, 'Zed Past'), ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzaltoday', 'airbnb', 'confirmed', public.manila_today() - 9, public.manila_today(), 'Zoe Today');
insert into public.item_requests(id, property_id, stay_key, requested_by, requester_role, items, source) select ('a1e60000-0000-4000-8000-00000000000' || n)::uuid, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', k, 'a1e00000-0000-4000-8000-0000000000a2', 'admin', '[{"name":"cot","qty":1}]', src
  from (values (1, 'zzalpast', 'guest'), (2, 'zzaltoday', 'guest'), (3, 'zzalpast', 'staff')) v(n, k, src);
select public.system_task_open_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'item_request', 'a1e60000-0000-4000-8000-000000000001', 'Synthetic cot');
select is(public.staff_alerts_tasks_clear_v1(), 1, 'the stay is over: the task of what its guest asked for closes');
select is((select string_agg(status, ',' order by id) from public.item_requests where id::text like 'a1e60000%'), 'done,open,open', 'only a guest''s request, and only after the check-out day');

-- 10b. The review's cases: night, a lockout behind another chat, a forgotten alert, a closed chat, a missed code after check-out
delete from public.staff_alerts; delete from public.calendar_events where uid like 'zz-al-%'; delete from public.concierge_handoffs where psid like 'zz-al-%'; delete from public.work_orders where title like 'Synthetic%'; delete from public.verifier_findings where key like '%zz-al'; delete from public.door_codes where stay_uid like 'zz-al-%';
update public.app_settings set value = value || '{"enabled": true}' where key = 'door_codes';
insert into public.staff_push_subscriptions(user_id, endpoint, p256dh, auth, topics) values ('a1e00000-0000-4000-8000-0000000000a2', 'https://push.test.invalid/alerts-2', repeat('k', 87), repeat('a', 22), array['notices']);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, created_at) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-n1@test.invalid', 'airbnb', 'confirmed', pg_temp.d(20), pg_temp.d(22), 'Zoe Night', pg_temp.at(10, '10:00'));
select ok('admins' = any (string_to_array(pg_temp.to_list(pg_temp.tick('v1', pg_temp.at(19, '20:00'))), ',')), 'evening before: the missing code buzzes');
update public.staff_alerts set taken_by = 'a1e00000-0000-4000-8000-0000000000a2', taken_at = pg_temp.at(19, '20:05') where kind = 'door_code';
select is(pg_temp.to_list(pg_temp.tick('v2', pg_temp.at(20, '00:10'))), '', 'just after midnight, arrival at 2 PM: nobody is woken');
select is(pg_temp.to_list(pg_temp.tick('v3', pg_temp.at(20, '07:05'))), 'user', '7 AM of the day: whoever has it is reminded');
select ok((pg_temp.at(21, '00:30') is not null) and pg_temp.to_list(pg_temp.tick('v4', pg_temp.at(21, '00:30'))) = 'user', 'check-in was yesterday and still no code: also at night');
insert into public.concierge_handoffs(id, psid, guest_name, guest_text, risk, options, status, created_at) values
  ('a1e10000-0000-4000-8000-000000000011', 'zz-al-7', 'Zed Test', 'made up', 'access', '[]', 'open', pg_temp.at(21, '01:00')), ('a1e10000-0000-4000-8000-000000000012', 'zz-al-7', 'Zed Test', 'made up', 'complaint', '[]', 'open', pg_temp.at(21, '01:01')),
  ('a1e10000-0000-4000-8000-000000000013', 'zz-al-8', 'Zia Test', 'made up', 'complaint', '[]', 'open', pg_temp.at(21, '01:01'));
select pg_temp.tick('v5', pg_temp.at(21, '01:05'));
select is((pg_temp.al('guest', 'zz-al-8')).buzz_count, 1, 'a guest in the house asks for a person at night: it buzzes');
update public.concierge_handoffs set status = 'sent' where id = 'a1e10000-0000-4000-8000-000000000011'; update public.concierge_handoffs set status = 'dismissed' where psid = 'zz-al-8';
select pg_temp.tick('v6', pg_temp.at(21, '01:10'));
select ok((pg_temp.al('guest', 'zz-al-7')).at_once and (pg_temp.al('guest', 'zz-al-7')).title = 'A guest can''t get in: Zed', 'the lockout was answered, another chat is open: still a lockout');
select is((pg_temp.al('guest', 'zz-al-8')).closed_note, 'A person closed the chat.', 'a chat closed without an answer says so');
update public.concierge_handoffs set status = 'sent' where psid = 'zz-al-7';
select pg_temp.tick('v7', pg_temp.at(21, '01:15'));
select ok((pg_temp.al('guest', 'zz-al-7')).closed_at is null, 'both answered: it waits for Sorted');
insert into public.door_codes(property_id, stay_uid, code, kind, valid_from, valid_to, lock_status, set_at, sent_at, lock_check, linked_at)
values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-n1@test.invalid', '4821', 'custom', pg_temp.at(20, '14:00'), pg_temp.at(22, '12:00'), 'on_lock', pg_temp.at(21, '02:00'), pg_temp.at(21, '02:00'), 'not_found', pg_temp.at(21, '02:00'));
select pg_temp.tick('v8', pg_temp.at(21, '08:00'));
select is((pg_temp.al('door_code', 'zz-al-n1@test.invalid')).title, 'The door code is no longer on the lock: Zoe', 'gone from the lock');
select pg_temp.tick('v9', pg_temp.at(22, '12:30'));
select ok((pg_temp.al('door_code', 'zz-al-n1@test.invalid')).closed_at is null, 'the guest left without it coming back: a person closes it');
delete from public.door_codes where stay_uid like 'zz-al-%'; delete from public.calendar_events where uid like 'zz-al-%';
select pg_temp.tick('v10', pg_temp.at(25, '08:05'));
select ok((select j -> 'morning' ->> 'body' from r where k = 'v10') like '%on Do now%', 'days later it is still in the 8 AM line');

-- 11. The app, on the wall clock
delete from public.staff_alerts; delete from public.calendar_events where uid like 'zz-al-%'; delete from public.hazard_alerts where id like 'zz-al-%';
insert into public.concierge_handoffs(id, psid, guest_name, guest_text, risk, options, status, created_at) values ('a1e10000-0000-4000-8000-000000000009', 'zz-al-5', 'Zara Test', 'made up', 'access', '[]', 'open', now() - interval '1 minute');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, created_at) values
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-far@test.invalid', 'direct', 'confirmed', public.manila_today() + 40, public.manila_today() + 41, 'Zf', now() - interval '25 hours'),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-far2@test.invalid', 'direct', 'confirmed', public.manila_today() + 50, public.manila_today() + 51, 'Zg', now() - interval '7 hours'),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-near@test.invalid', 'direct', 'confirmed', public.manila_today() + 5, public.manila_today() + 6, 'Zh', now() - interval '7 hours');
insert into public.calendar_sync_log(property_id, source, synced_at, event_count, status) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'airbnb', now(), 1, 'ok');
select is((select string_agg(c.ref, ',' order by c.ref) from public.staff_alert_causes_v1(now()) c where c.kind = 'double'), 'air:zz-al-far@test.invalid,air:zz-al-near@test.invalid', 'open on Airbnb: after 24 hours, or after 6 when it is within 7 days');
select pg_temp.who('a1e00000-0000-4000-8000-0000000000a3');
select is(public.staff_alerts_v1() ->> 'reason', 'not_authorized', 'a cleaner has no such list');
select pg_temp.who('a1e00000-0000-4000-8000-0000000000a4');
select is(jsonb_array_length(public.staff_alerts_v1() -> 'open'), 0, 'finance sees payments only');
select pg_temp.who('a1e00000-0000-4000-8000-0000000000a2');
insert into r values ('app', public.staff_alerts_v1());
select ok((select j from r where k = 'app') -> 'open' -> 0 @> '{"kind": "guest", "at_once": true, "taken_by": null, "mine": false, "can_sort": true}', 'an admin sees the lockout first');
select ok(not (select j from r where k = 'app')::text like '%zz-al-5%', 'the chat id is not in the list');
select ok((select j from r where k = 'app') -> 'open' @> jsonb_build_array(jsonb_build_object('ref', 'air:zz-al-near@test.invalid', 'day', (public.manila_today() + 5)::text)), 'the app is told which stay and day it is about');
select ok(public.staff_alert_take_v1((pg_temp.al('guest')).id) @> '{"ok": true, "mine": true, "taken_by": "Za"}', 'I''ve got it');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, created_at) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-al-block@test.invalid', 'airbnb', 'blocked', public.manila_today() + 5, public.manila_today() + 6, now());
select ok(public.staff_alerts_v1() -> 'cleared' @> '[{"title": "A direct stay is still open on Airbnb", "why": "Airbnb shows the nights as blocked.", "by": null}]', 'the block shows on a fresh Airbnb calendar: that one closes, by itself');
select ok((pg_temp.al('double', 'air:zz-al-far@test.invalid')).closed_at is null, 'the other stays open');
select is(public.staff_alert_sorted_v1((pg_temp.al('double', 'air:zz-al-far@test.invalid')).id) ->> 'reason', 'still_open', 'a double booking cannot be ticked away');
select is(public.staff_alert_sorted_v1((pg_temp.al('guest')).id) ->> 'ok', 'true', 'Sorted');
select ok(public.staff_alerts_v1() -> 'cleared' @> '[{"title": "A guest can''t get in: Zara", "why": "Sorted.", "by": "Za"}]', 'it is in the cleared list, with who');
select is(public.staff_alert_take_v1((pg_temp.al('guest')).id) ->> 'reason', 'closed', 'a closed alert cannot be taken');

select * from finish();
rollback;
