-- staff_notices_20270208: what a booking still misses (the guest page's own rule), "Details missing" on Do now, Copy reminder, and the notices that were only in Telegram.
-- MADE-UP people, stays, numbers and amounts only. Inside begin/rollback. The clock is the real one where the app reads it; the job gets fixed Manila hours.
begin;
select plan(101);

create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('b5e00500-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.who(u text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', pg_temp.id(u), 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.d(n int) returns date language sql stable as $$ select public.manila_today() + n $$;
create function pg_temp.at(n int, t time) returns timestamptz language sql stable as $$ select (pg_temp.d(n) + t) at time zone 'Asia/Manila' $$;
create function pg_temp.house() returns uuid language sql immutable as $$ select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid $$;
create function pg_temp.m(p text) returns jsonb language sql stable as $$ select public.stay_missing_v1(pg_temp.id(p)) $$;
create function pg_temp.short(m jsonb) returns text language sql immutable as $$ select concat_ws(' | ', (select string_agg(x, ', ' order by o) from jsonb_array_elements_text(m -> 'ids') with ordinality t(x, o)), m ->> 'blank', m ->> 'deposit') $$;
create function pg_temp.todo(k text) returns jsonb language sql stable as $$ select t.data from public.staff_notice_todo_v1(pg_temp.house()) t where t.key = k or t.kind = k limit 1 $$;
create function pg_temp.good(k text) returns jsonb language sql stable as $$ select t.data from public.staff_notice_good_v1(pg_temp.house()) t where t.kind = k limit 1 $$;
create function pg_temp.al(k text, r text) returns public.staff_alerts language sql stable as $$ select s from public.staff_alerts s where s.kind = k and s.ref = r order by s.closed_at desc nulls first, s.opened_at desc limit 1 $$;
create function pg_temp.bodies(j jsonb) returns text language sql immutable as $$ select coalesce(string_agg((x ->> 'to') || ': ' || (x ->> 'body'), ' / ' order by x ->> 'to', x ->> 'body'), '') from jsonb_array_elements(j) x $$;

-- 1. Rights
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_notices_v1()', 'public.staff_details_reminder_v1(uuid)', 'public.staff_notice_act_v1(text,text)']) f), 'the app''s three: signed-in people only');
select ok((select count(*) = 12 and bool_and(not has_function_privilege(r, p.oid, 'execute')) from (select p.oid from pg_proc p where p.pronamespace = 'public'::regnamespace
             and p.proname in ('stay_name_words_v1', 'stay_same_name_v1', 'stay_missing_v1', 'stay_missing_words_v1', 'stay_missing_list_v1', 'stay_waits_details_v1', 'stay_arrival_message_v1', 'staff_notice_air_blocked_v1', 'staff_notice_todo_v1', 'staff_notice_cancelled_v1',
                               'staff_notice_good_v1', 'staff_notice_pushes_v1')) p, unnest(array['anon']) r), 'the helpers are closed to visitors');
select ok((select bool_and(not has_function_privilege(r, p.oid, 'execute')) from pg_proc p, unnest(array['authenticated', 'service_role']) r where p.pronamespace = 'public'::regnamespace and (p.proname ~ '^staff_notice_(todo|good|cancelled|air|pushes)' or p.proname ~ '^stay_(missing|waits|arrival_message|same_name|name_words)')), 'and to everyone signed in');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.staff_notice_marks'::regclass) and (select bool_and(not has_table_privilege(r, 'public.staff_notice_marks', p)) from unnest(array['anon', 'authenticated', 'service_role']) r, unnest(array['select', 'insert', 'update', 'delete']) p), 'the marks are reached through functions only');

-- 2. The house and its people
insert into public.properties(id, name, is_active) values (pg_temp.house(), 'Synthetic Notices', true) on conflict (id) do nothing;
insert into auth.users(id, email, raw_app_meta_data) select pg_temp.id('0' || n), 'zz-notice-' || n || '@example.com', jsonb_build_object('display_name', x) from (values (1, 'Zo Owner'), (2, 'Za Admin'), (3, 'Zc Cleaner'), (4, 'Zf Finance')) v(n, x);
insert into public.staff_access_profiles(user_id, role) select pg_temp.id('0' || n), x from (values (1, 'owner'), (2, 'admin'), (3, 'cleaner'), (4, 'finance')) v(n, x);
insert into public.staff_property_access(user_id, property_id) select pg_temp.id('0' || n), pg_temp.house() from generate_series(2, 4) n;
insert into public.staff_push_subscriptions(user_id, endpoint, p256dh, auth, topics)
select pg_temp.id('0' || n), 'https://push.test.invalid/notices-' || n, repeat('k', 87), repeat('a', 22), array['notices'] from generate_series(1, 3) n;
insert into public.calendar_sync_log(property_id, source, synced_at, event_count, status) values (pg_temp.house(), 'airbnb', now(), 1, 'ok');
select is((select count(*)::int from public.staff_alert_recipients_v1('prep') x where x.endpoint like '%notices-%'), 1, 'prep: the people who prepare the unit');

-- 3. The rule, against the guest's own page (stay.html, prepare)
select ok(public.stay_same_name_v1('Zed  Cruz', 'zed sample CRUZ') and public.stay_same_name_v1('Zara D’Sample', 'zara d''sample') and not public.stay_same_name_v1('Zara Sample', 'Zed Sample'), 'one person under a shorter name');
insert into public.guests(id, property_id, name) select pg_temp.id('a' || n), pg_temp.house(), x from (values (1, 'Zara Sample'), (2, 'Zed Sample Cruz'), (3, 'Zoe Sample'), (4, 'Zack Sample'), (5, 'Zeno Sample')) v(n, x);
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, guest_phone, checkin_date, checkout_date, pax, total_amount, deposit_amount, status, source, submitted_at, updated_at) values
  (pg_temp.id('c1'), pg_temp.house(), pg_temp.id('a1'), 'Zara Sample', '+63 900 000 0001', pg_temp.d(5), pg_temp.d(7), 3, 5000, 5000, 'confirmed', 'direct', now() - interval '9 days', now() - interval '9 days'),
  (pg_temp.id('c2'), pg_temp.house(), pg_temp.id('a2'), 'Zed Cruz', '+63 900 000 0002', pg_temp.d(9), pg_temp.d(10), 1, 5000, 5000, 'confirmed', 'direct', now() - interval '9 days', now() - interval '9 days'),
  (pg_temp.id('c3'), pg_temp.house(), null, 'Zia Sample', '+63 900 000 0003', pg_temp.d(20), pg_temp.d(22), 2, 5000, 5000, 'confirmed', 'direct', now() - interval '9 days', now() - interval '9 days'),
  (pg_temp.id('c4'), pg_temp.house(), null, 'Zut Sample', '+63 900 000 0004', pg_temp.d(3), pg_temp.d(4), 2, 5000, 5000, 'pending', 'direct', now(), now());
insert into public.booking_payments(property_id, booking_id, kind, direction, amount, received_on, method, idempotency_key)
select pg_temp.house(), pg_temp.id('c2'), 'security_deposit', 'in', (select b.security_deposit_required from public.booking_inquiries b where b.id = pg_temp.id('c2')), pg_temp.d(0), 'cash', 'zz-notice-dep-c2-0001';
insert into public.airbnb_reservations(id, property_id, confirmation_code, source, status, guest_name, guest_id, guest_count, checkin_date, checkout_date, created_at) values
  (pg_temp.id('d1'), pg_temp.house(), 'ZZNOTICE1', 'airbnb', 'confirmed', 'Zoe', pg_temp.id('a3'), 2, pg_temp.d(1), pg_temp.d(3), now() - interval '5 days'),
  (pg_temp.id('d2'), pg_temp.house(), 'ZZNOTICE2', 'airbnb', 'confirmed', 'Zack', pg_temp.id('a4'), 1, pg_temp.d(7), pg_temp.d(8), now() - interval '5 days');
delete from public.calendar_events where property_id = pg_temp.house();
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, linked_reservation_id, created_at) values
  (pg_temp.house(), 'cascade-direct-' || pg_temp.id('c1'), 'manual', 'confirmed', pg_temp.d(5), pg_temp.d(7), 'Zara Sample', null, now() - interval '9 days'),
  (pg_temp.house(), 'cascade-direct-' || pg_temp.id('c2'), 'manual', 'confirmed', pg_temp.d(9), pg_temp.d(10), 'Zed Cruz', null, now() - interval '9 days'),
  (pg_temp.house(), 'zz-notice-d1@test.invalid', 'airbnb', 'confirmed', pg_temp.d(1), pg_temp.d(3), 'Zoe', pg_temp.id('d1'), now() - interval '5 days'),
  (pg_temp.house(), 'zz-notice-d2@test.invalid', 'airbnb', 'confirmed', pg_temp.d(7), pg_temp.d(8), 'Zack', pg_temp.id('d2'), now() - interval '5 days');
insert into public.guest_companions(id, guest_id, property_id, name, id_photo_path, created_at) values
  (pg_temp.id('e1'), pg_temp.id('a1'), pg_temp.house(), 'Zara Sample', 'zz/zara.jpg', now() - interval '3 days'),
  (pg_temp.id('e2'), pg_temp.id('a1'), pg_temp.house(), 'Zia One', null, now() - interval '2 days'),
  (pg_temp.id('e3'), pg_temp.id('a2'), pg_temp.house(), 'Zed Sample Cruz', 'zz/zed.jpg', now() - interval '2 days'),
  (pg_temp.id('e4'), pg_temp.id('a4'), pg_temp.house(), 'Zack Sample', 'zz/zack.jpg', now() - interval '2 days');
create temp table dep on commit drop as select b.security_deposit_required as x from public.booking_inquiries b where b.id = pg_temp.id('c1');
select is(pg_temp.short(pg_temp.m('c1')), 'Zia One | 1 | ' || (select x from dep), 'three guests: one ID, one name with ID, the deposit this booking was made with');
select is(pg_temp.m('c1') ->> 'own', 'false', 'the booker''s own ID is in');
select is(public.stay_missing_words_v1(pg_temp.m('c1')), '1 ID, 1 more name with ID and the deposit', 'the words of the row');
select is((pg_temp.m('c2') ->> 'open')::boolean, false, 'booked under a shorter name, ID in, deposit received: nothing missing');
select ok(pg_temp.short(pg_temp.m('c3')) like 'Zia Sample | 1 | %' and (pg_temp.m('c3') ->> 'own')::boolean, 'no guest record yet: the booker''s own ID, one more guest, the deposit');
select is(pg_temp.m('c4'), null, 'a booking still being checked owes nothing yet');
select is(pg_temp.short(pg_temp.m('d1')), 'Zoe Sample | 1', 'Airbnb: names and IDs, never a deposit');
select is((pg_temp.m('d2') ->> 'open')::boolean, false, 'Airbnb with its one ID in: nothing missing');
insert into public.stay_staying(property_id, stay_uid, names, source) values (pg_temp.house(), 'cascade-direct-' || pg_temp.id('c1'), 'Zara Sample, Zia One, Zorro Two', 'admin');
select is(pg_temp.short(pg_temp.m('c1')), 'Zia One, Zorro Two | 0 | ' || (select x from dep), 'a name the team listed is asked for its ID only');
select is((select string_agg(x ->> 'name', ', ') from public.stay_missing_list_v1(pg_temp.house()) x), 'Zoe Sample, Zara Sample', 'the list: 7 days ahead, soonest first');
update public.booking_payments set voided_at = now(), void_reason = 'made up' where idempotency_key = 'zz-notice-dep-c2-0001';
select is((pg_temp.m('c2') ->> 'open')::boolean, true, 'a voided deposit is missing again');

-- 4. The arrival message the app sends by itself: the guest never gets the same words twice
select is(public.stay_arrival_message_v1(pg_temp.m('c1')) ->> 'state', 'next', 'direct: it goes out by itself');
select is((public.stay_arrival_message_v1(pg_temp.m('c1')) ->> 'at')::timestamptz, pg_temp.at(3, '15:00'), 'two days before check-in at 3 PM, as the message settings say');
select is(public.stay_arrival_message_v1(pg_temp.m('d1')), null, 'Airbnb: none');
select pg_temp.who('02');
select is(public.staff_details_reminder_v1(pg_temp.id('c1')) ->> 'reason', 'goes_by_itself', 'so there is nothing to copy yet');
insert into public.guest_message_log(booking_id, message_key, channel, status, created_at) values (pg_temp.id('c1'), 'pre_arrival', 'email', 'sent', now() - interval '1 hour');
select is(public.stay_arrival_message_v1(pg_temp.m('c1')) ->> 'state', 'sent', 'after it went out: sent');
update public.guest_message_log set status = 'skipped', channel = 'card_only', detail = null where booking_id = pg_temp.id('c1');
select is(public.stay_arrival_message_v1(pg_temp.m('c1')) ->> 'state', 'held', 'no open chat and no e-mail: it waits for a person');
delete from public.guest_message_log where booking_id = pg_temp.id('c1');
insert into public.message_skips(booking_id, message_key, skipped_by) values (pg_temp.id('c1'), 'pre_arrival', pg_temp.id('02'));
select is(public.stay_arrival_message_v1(pg_temp.m('c1')), null, 'skipped by staff: a reminder is the only one');

-- 5. Copy reminder
create temp table rem on commit drop as select public.staff_details_reminder_v1(pg_temp.id('c1')) as j;
select ok((select (j ->> 'ok')::boolean and j -> 'ids' = '["Zia One", "Zorro Two"]' and j ->> 'own' = 'false' and j ->> 'deposit_by' = pg_temp.d(4)::text and not (j ->> 'soon')::boolean and j ->> 'name' = 'Zara Sample' from rem), 'what the words need, from the booking');
select ok((select length(j ->> 'token') = 43 and j ->> 'token' ~ '^[A-Za-z0-9_-]+$' from rem), 'a link to the guest''s own page');
select ok(exists (select 1 from public.guest_access_tokens t, rem where t.token_hash = encode(sha256(convert_to(j ->> 'token', 'UTF8')), 'hex') and t.booking_id = pg_temp.id('c1') and t.booking_type = 'direct' and t.expires_at = pg_temp.at(14, '00:00')), 'only its hash is kept, until 7 days after check-out');
select is((select string_agg(x ->> 'name', ', ' order by o) from rem, jsonb_array_elements(public.intake_guest_context_v1(encode(sha256(convert_to(j ->> 'token', 'UTF8')), 'hex')) -> 'people') with ordinality t(x, o) where not (x ->> 'has_id')::boolean),
          'Zia One, Zorro Two', 'and the page lists the same people without an ID');
select ok(not exists (select 1 from public.staff_notice_marks k, rem where k::text like '%' || (j ->> 'token') || '%'), 'the link is written nowhere else');
delete from public.stay_staying where stay_uid = 'cascade-direct-' || pg_temp.id('c1');
update public.guest_companions set id_photo_path = 'zz/zia.jpg' where id = pg_temp.id('e2'); update public.booking_inquiries set pax = 2 where id = pg_temp.id('c1');
select ok((select j ->> 'token' is null and j ->> 'deposit' is not null from (select public.staff_details_reminder_v1(pg_temp.id('c1')) as j) z), 'only the deposit missing: no link, the page can''t take it');
update public.guest_companions set id_photo_path = null where id = pg_temp.id('e2'); update public.booking_inquiries set pax = 3 where id = pg_temp.id('c1');
select is(public.staff_details_reminder_v1(pg_temp.id('d2')) ->> 'reason', 'nothing_missing', 'nothing missing: nothing to copy');
select is(public.staff_details_reminder_v1(pg_temp.id('c4')) ->> 'reason', 'not_booked', 'not confirmed: nothing to copy');
select pg_temp.who('03'); select is(public.staff_details_reminder_v1(pg_temp.id('c1')) ->> 'reason', 'not_authorized', 'a cleaner can''t');
select pg_temp.who('04'); select is(public.staff_details_reminder_v1(pg_temp.id('c1')) ->> 'reason', 'not_authorized', 'finance can''t');

-- 6. The list in the app, by role
select pg_temp.who('02');
create temp table n on commit drop as select public.staff_notices_v1() as j;
select is((select string_agg(concat_ws('/', x ->> 'name', x ->> 'day', x ->> 'needs', x ->> 'soon', x ->> 'copied_at' is not null), ' ' order by o) from n, jsonb_array_elements(j -> 'missing') with ordinality t(x, o)),
          concat('Zoe Sample/', pg_temp.d(1), '/1 ID and 1 more name with ID/', ((public.stay_missing_v1(pg_temp.id('d1')) ->> 'at_in')::timestamptz <= now() + interval '24 hours')::text, '/f Zara Sample/', pg_temp.d(5), '/1 ID, 1 more name with ID and the deposit/false/t'), 'admin: both bookings, and who was reminded');
insert into public.follow_up_tasks(id, property_id, title, purpose, status, source_kind, source_ref) values (pg_temp.id('b7'), pg_temp.house(), 'zz IDs missing', 'other', 'open', 'guest_details', pg_temp.d(5) || ':' || pg_temp.id('a1')), (pg_temp.id('b9'), pg_temp.house(), 'zz mobile only', 'other', 'open', 'guest_details', pg_temp.d(9) || ':' || pg_temp.id('a4')), (pg_temp.id('b8'), pg_temp.house(), 'zz other', 'other', 'open', 'stay_continues', 'zz-2');
select is(public.staff_notices_v1() -> 'tasks', jsonb_build_array(pg_temp.id('b7')), 'the older task for the same thing is named, so the app shows it once');
select pg_temp.who('04'); select is(public.staff_notices_v1() -> 'missing', '[]'::jsonb, 'finance: no guest details');
select pg_temp.who('03'); select is(public.staff_notices_v1(), '{"ok": true, "off": []}'::jsonb, 'cleaner: only dates that fell away');
select set_config('request.jwt.claims', '', true); select is(public.staff_notices_v1() ->> 'ok', 'false', 'nobody signed in: nothing');

-- 7. Do now: "Details missing" from 24 hours before check-in, in place of "Door code not sent"
insert into public.door_codes(property_id, stay_uid, code, kind, valid_from, valid_to, lock_status, set_at)
values (pg_temp.house(), 'zz-notice-d1@test.invalid', '4821', 'custom', pg_temp.at(1, '14:00'), pg_temp.at(3, '12:00'), 'on_lock', now() - interval '2 days');
update public.calendar_sync_log set synced_at = pg_temp.at(0, '13:50') where property_id = pg_temp.house();
select public.staff_alerts_tick_v1(pg_temp.at(0, '13:50'));
select is((pg_temp.al('details', pg_temp.id('d1')::text)).id, null, 'more than 24 hours ahead: To do only');
create temp table t1 on commit drop as select public.staff_alerts_tick_v1(pg_temp.at(0, '14:05')) as j;
select is((pg_temp.al('details', pg_temp.id('d1')::text)).title, 'Details missing: Zoe', '24 hours before check-in: do now');
select ok((pg_temp.al('details', pg_temp.id('d1')::text)).detail like 'Arrives tomorrow at 2:00 pm. Needs 1 ID and 1 more name with ID%', 'when, and what');
select ok(pg_temp.bodies((select j -> 'pushes' from t1)) like '%still has details missing%' and pg_temp.bodies((select j -> 'pushes' from t1)) not like '%Zoe%', 'the phone says it without the name');
select ok(not exists (select 1 from public.staff_alerts s where s.kind = 'door_code' and s.ref = 'zz-notice-d1@test.invalid' and s.closed_at is null and s.title like '%not sent%'), 'never beside "Door code not sent"');
select is((select count(*)::int from public.staff_alerts s where s.kind = 'details' and s.closed_at is null), 1, 'one row for the booking');
-- the reminder takes it, and the phones rest until 8 AM
select pg_temp.who('02'); select public.staff_details_reminder_v1(pg_temp.id('d1'));
select is((pg_temp.al('details', pg_temp.id('d1')::text)).taken_by, pg_temp.id('02'), 'copying the reminder takes the row');
select is((pg_temp.al('details', pg_temp.id('d1')::text)).quiet_until, pg_temp.at(1, '08:00'), 'quiet until 8 AM tomorrow');
select ok(pg_temp.bodies(public.staff_alerts_tick_v1(pg_temp.at(0, '16:05')) -> 'pushes') not like '%details missing%', 'no hourly reminder while the guest has the ask');
update public.calendar_events set checkin_time = '00:00' where uid = 'zz-notice-d1@test.invalid'; -- the app reads the real clock: always within 24 hours, at any hour of the day
select ok((select x ->> 'copied_at' is not null and x ->> 'day' = pg_temp.d(1)::text from jsonb_array_elements(public.staff_alerts_v1() -> 'open') x where x ->> 'kind' = 'details'), 'the app shows when it was copied');
select is(public.staff_alert_take_v1((pg_temp.al('details', pg_temp.id('d1')::text)).id, false) ->> 'mine', 'false', 'put back');
select ok((pg_temp.al('details', pg_temp.id('d1')::text)).quiet_until is null and (pg_temp.al('details', pg_temp.id('d1')::text)).taken_by is null, 'put back: it buzzes again');
-- it leaves by itself, and the door code's own row takes over
insert into public.guest_companions(id, guest_id, property_id, name, id_photo_path) values (pg_temp.id('e5'), pg_temp.id('a3'), pg_temp.house(), 'Zoe Sample', 'zz/zoe.jpg'), (pg_temp.id('e6'), pg_temp.id('a3'), pg_temp.house(), 'Zoltan Sample', 'zz/zol.jpg');
update public.calendar_sync_log set synced_at = pg_temp.at(0, '17:00') where property_id = pg_temp.house();
select public.staff_alerts_tick_v1(pg_temp.at(0, '17:05'));
select is((pg_temp.al('details', pg_temp.id('d1')::text)).closed_note, 'Everything is in.', 'everything in: it closes by itself');
select is((pg_temp.al('door_code', 'zz-notice-d1@test.invalid')).title, 'Door code not sent: Zoe', 'and now the code can go');

-- 8. To do: what waited in Telegram
create temp table w0 on commit drop as select coalesce((select sum(value::text::int) from jsonb_each(public.staff_alerts_waiting_v1(pg_temp.house(), now())) where key = 'notices'), 0) as n0;
insert into public.airbnb_reservations(id, property_id, confirmation_code, source, status, guest_name, guest_count, checkin_date, checkout_date, host_payout, cancelled_at, created_at) values
  (pg_temp.id('d3'), pg_temp.house(), 'ZZNOTICE3', 'airbnb', 'cancelled', 'Zinnia', 2, pg_temp.d(2), pg_temp.d(3), 1800, now() - interval '1 hour', now() - interval '9 days'),
  (pg_temp.id('d4'), pg_temp.house(), 'ZZNOTICE4', 'airbnb', 'cancelled', 'Zorah', 2, pg_temp.d(12), pg_temp.d(13), 1800, now() - interval '1 hour', now() - interval '9 days'),
  (pg_temp.id('d5'), pg_temp.house(), 'ZZNOTICE5', 'airbnb', 'confirmed', 'Zola', 2, pg_temp.d(-3), pg_temp.d(-1), 3510, null, now() - interval '20 days'),
  (pg_temp.id('d6'), pg_temp.house(), 'ZZNOTICE6', 'airbnb', 'confirmed', 'Zuri', 2, pg_temp.d(15), pg_temp.d(17), 3510, null, now() - interval '1 hour');
select is(pg_temp.todo('cancelled') ->> 'name', 'Zinnia', 'cancelled within 3 days of check-in: to do');
select is(pg_temp.good('cancelled') ->> 'name', 'Zorah', 'cancelled earlier: good to know');
select is(pg_temp.todo('payout') ->> 'days', '3', 'no Airbnb payout two days after check-in: to do');
select is(pg_temp.good('booking') ->> 'name', 'Zuri', 'a new Airbnb booking: good to know');
insert into public.concierge_threads(psid, booking_flow) values ('zz-notice-1', jsonb_build_object('booking_id', pg_temp.id('c4'), 'paid_bump_at', now() - interval '20 minutes'));
select is(pg_temp.todo('paid') ->> 'name', 'Zut Sample', 'the guest says it is paid and sent no receipt: to do');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, block_reason, block_reason_source, recon_status, recon_alerted_at)
values (pg_temp.house(), 'zz-notice-block@test.invalid', 'airbnb', 'blocked', pg_temp.d(25), pg_temp.d(26), null, 'maintenance', 'assumed', 'admin_block', now());
select is(pg_temp.todo('block') ->> 'day', pg_temp.d(25)::text, 'a blocked night nobody explained: to do');
insert into public.telegram_pending(id, chat_id, kind, payload, expires_at) values
  (pg_temp.id('f9'), -1000000000001, 'guest_save', jsonb_build_object('from_id', null, 'plan', jsonb_build_object('via', 'airbnb', 'kind', 'chat', 'guestId', pg_temp.id('a5'), 'guestName', 'Zeno Sample', 'phone', '+639000000009', 'newNames', jsonb_build_array('Zelda Two', 'Zeno Sample'))), now() + interval '2 days');
select is(pg_temp.todo('contact') ->> 'name', 'Zeno Sample', 'a number from an Airbnb message: to do');
select ok(pg_temp.todo('contact')::text not like '%9000000009%', 'the number itself stays out of the list');
select is((public.staff_alerts_waiting_v1(pg_temp.house(), now()) ->> 'notices')::int - (select n0::int from w0), 5, 'the 8 AM number counts the five');

-- the buttons
select pg_temp.who('03'); select is(public.staff_notice_act_v1('cancelled:' || pg_temp.id('d3'), 'ok') ->> 'reason', 'not_authorized', 'a cleaner can''t answer');
select pg_temp.who('02');
select is(public.staff_notice_act_v1('nonsense:1', 'ok') ->> 'reason', 'bad_request', 'an unknown button does nothing');
select is(public.staff_notice_act_v1(null, null) ->> 'reason', 'bad_request', 'nor an empty one');
select pg_temp.who('03'); select is(public.staff_notices_v1() -> 'off', jsonb_build_array(pg_temp.d(2)), 'cleaner: no arrival that day, and no name');
create temp table p1 on commit drop as select public.staff_notice_pushes_v1(pg_temp.at(0, '22:00')) as night, public.staff_notice_pushes_v1(pg_temp.at(0, '10:00')) as day, public.staff_notice_pushes_v1(pg_temp.at(0, '10:05')) as again;
select is((select jsonb_array_length(night) from p1), 0, 'a cancelled booking never buzzes at night');
select is((select string_agg(x ->> 'to', ',' order by x ->> 'to') from p1, jsonb_array_elements(day) x), 'admins,prep', 'by day: admins, and those who prepare');
select ok((select day::text not like '%Zinnia%' from p1), 'without the name');
select is((select jsonb_array_length(again) from p1), 0, 'once');
select pg_temp.who('02');
select is(public.staff_notice_act_v1('cancelled:' || pg_temp.id('d3'), 'ok') ->> 'ok', 'true', 'OK');
select is(pg_temp.todo('cancelled'), null, 'and it is gone');
select is(public.staff_notice_act_v1('cancelled:' || pg_temp.id('d3'), 'ok') ->> 'already', 'true', 'a second tap changes nothing');
select public.staff_notice_act_v1('block:zz-notice-block@test.invalid', 'owner');
select ok(pg_temp.todo('block') is null and exists (select 1 from public.calendar_events c where c.uid = 'zz-notice-block@test.invalid' and c.block_reason = 'owner_use' and c.block_reason_source = 'staff' and c.block_answered_by = pg_temp.id('02') and c.status = 'blocked'), 'the night keeps its reason and stays blocked');
select public.staff_notice_act_v1('contact:' || pg_temp.id('f9'), 'save');
select ok(pg_temp.todo('contact') is null and (select d.contact_number from public.guest_profile_details d where d.guest_id = pg_temp.id('a5')) like '%9000000009', 'the number is on the guest');
select is((select string_agg(c.name, ',' order by c.name) from public.guest_companions c where c.guest_id = pg_temp.id('a5')), 'Zelda Two,Zeno Sample', 'with the names');
select is(public.staff_notice_act_v1('contact:' || pg_temp.id('f9'), 'save') ->> 'already', 'true', 'saved once');
update public.airbnb_reservations set payout_email_message_id = 'zz-pay-1', payout_date = pg_temp.d(0), payout_amount = 3510 where id = pg_temp.id('d5');
select ok(pg_temp.todo('payout') is null and (pg_temp.good('payout') ->> 'amount')::numeric = 3510, 'the payout e-mail moves it to good to know');
update public.airbnb_reservations set payout_email_message_id = null, payout_date = null where id = pg_temp.id('d5'); select public.staff_notice_act_v1('payout:' || pg_temp.id('d5'), 'ok');
select is(pg_temp.todo('payout'), null, 'or someone checked it on Airbnb');
update public.airbnb_reservations set payout_email_message_id = 'zz-pay-1', payout_date = pg_temp.d(0) where id = pg_temp.id('d5');
update public.booking_inquiries set receipt_image_path = 'zz/receipt.jpg' where id = pg_temp.id('c4');
select is(pg_temp.todo('paid'), null, 'the receipt came: gone');

-- 9. Power cut on a free night, called off, and a guest on that day
insert into public.ops_notices(id, property_id, notice_type, title, effective_date, is_active, source) values (pg_temp.id('f1'), pg_temp.house(), 'brownout', 'zz made-up power cut', pg_temp.d(30), true, 'socoteco');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date) values (pg_temp.house(), 'brownout:' || pg_temp.d(30), 'manual', 'blocked', pg_temp.d(30), pg_temp.d(31));
insert into public.app_settings(key, value) values ('power_watch_notice:' || pg_temp.d(30), jsonb_build_object('date', pg_temp.d(30), 'status', 'active', 'blocked', jsonb_build_array(pg_temp.d(30)), 'nights', jsonb_build_array(pg_temp.d(30)), 'time', '8 AM to 5 PM', 'hours', 9, 'noticeId', pg_temp.id('f1'), 'cardAt', now() - interval '1 hour'));
select is(pg_temp.todo('power') ->> 'time', '8 AM to 5 PM', 'our night is blocked, Airbnb''s is still open: to do');
select is(public.staff_notice_act_v1('power:' || pg_temp.d(30), 'done') ->> 'ok', 'true', 'Blocked on Airbnb');
select is(pg_temp.todo('power'), null, 'gone at once');
update public.calendar_sync_log set synced_at = now() + interval '4 hours' where property_id = pg_temp.house();
select ok((select (t.data ->> 'again')::boolean from public.staff_notice_todo_v1(pg_temp.house(), now() + interval '4 hours') t where t.kind = 'power'), 'Airbnb''s calendar still shows it open hours later: it comes back');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, block_reason_source) values (pg_temp.house(), 'zz-notice-air@test.invalid', 'airbnb', 'blocked', pg_temp.d(30), pg_temp.d(31), 'staff');
select ok(not exists (select 1 from public.staff_notice_todo_v1(pg_temp.house(), now() + interval '4 hours') t where t.kind = 'power'), 'Airbnb''s own calendar shows the block: gone for good');
update public.app_settings set value = value || jsonb_build_object('cancelAskedAt', now()) where key = 'power_watch_notice:' || pg_temp.d(30);
select is(pg_temp.todo('power_off') ->> 'here', 'true', 'the power cut was called off: open the night?');
select is(public.staff_notice_act_v1('power_off:' || pg_temp.d(30), 'open') ->> 'nights', '1', 'Open the night');
select ok((select c.status = 'cancelled' from public.calendar_events c where c.uid = 'brownout:' || pg_temp.d(30)) and (select not o.is_active from public.ops_notices o where o.id = pg_temp.id('f1')), 'our night is free and the notice is off the board');
select ok((select c.status = 'blocked' from public.calendar_events c where c.uid = 'zz-notice-air@test.invalid') and pg_temp.todo('power_off') ->> 'here' = 'false', 'Airbnb is not touched: the app says it still holds the night');
select is(public.staff_notice_act_v1('power_off:' || pg_temp.d(30), 'keep') ->> 'ok', 'true', 'Keep it blocked');
select ok((select o.is_active and o.source = 'staff' from public.ops_notices o where o.id = pg_temp.id('f1')) and pg_temp.todo('power_off') is null, 'the notice is back, the job blocks our night again');
-- a guest on that day
insert into public.app_settings(key, value) values ('power_watch_notice:' || pg_temp.d(5), jsonb_build_object('date', pg_temp.d(5), 'status', 'active', 'blocked', jsonb_build_array(pg_temp.d(5)), 'nights', jsonb_build_array(pg_temp.d(5)), 'time', '8 AM to 5 PM', 'cardAt', now()));
insert into public.ops_notices(id, property_id, notice_type, title, effective_date, is_active, source) values (pg_temp.id('f2'), pg_temp.house(), 'brownout', 'zz made-up power cut 2', pg_temp.d(5), true, 'socoteco');
select is(pg_temp.todo('power_guest') ->> 'name', 'Zara Sample', 'a guest is booked on the day: to do');
select ok(pg_temp.bodies(public.staff_notice_pushes_v1(pg_temp.at(0, '11:00'))) like 'admins: A guest is booked on the day of the power cut%', 'one buzz to admins');
select public.staff_notice_act_v1('power_guest:' || pg_temp.d(5) || ':cascade-direct-' || pg_temp.id('c1'), 'ok');
select is(pg_temp.todo('power_guest'), null, 'OK');
select is(public.staff_notice_act_v1('power:' || pg_temp.d(5), 'undo') ->> 'reason', 'bad_request', 'no such button');

-- 10. Good to know: the rest, and finance
insert into public.booking_payments(property_id, booking_id, kind, direction, amount, received_on, method, idempotency_key, created_at) values
  (pg_temp.house(), pg_temp.id('c1'), 'stay', 'in', 3000, pg_temp.d(-9), 'cash', 'zz-notice-stay-c1-0001', now() - interval '9 days'), (pg_temp.house(), pg_temp.id('c1'), 'stay', 'in', 2000, pg_temp.d(0), 'cash', 'zz-notice-stay-c1-0002', now());
select ok(not exists (select 1 from public.staff_notice_good_v1(pg_temp.house()) g where g.kind = 'booking' and g.data ->> 'name' = 'Zara Sample'), 'a later payment does not make an old booking new');
insert into public.guest_companion_history(companion_id, guest_id, reason, changed_at) values (pg_temp.id('e2'), pg_temp.id('a1'), 'guest form upload', now());
select is(concat(pg_temp.good('ids') ->> 'name', ': ', pg_temp.good('ids') ->> 'still'), 'Zara Sample: 1 ID, 1 more name with ID and the deposit', 'a guest sent IDs, and what is still missing');
update public.booking_inquiries set status = 'expired' where id = pg_temp.id('c4');
select is(pg_temp.good('hold') ->> 'name', 'Zut Sample', 'a hold that ran out');
insert into public.cleaning_sessions(id, submission_id, cleaner_name, property_id, checkout_date) values (pg_temp.id('b1'), 'zz-notice-sub-1', 'Zc', pg_temp.house(), pg_temp.d(0));
insert into public.meter_readings(property_id, kwh_per_night, m3_per_night, recorded_at) select pg_temp.house(), 10, 0.5, now() - n * interval '8 days' from generate_series(1, 3) n;
insert into public.meter_readings(property_id, session_id, kwh_per_night, m3_per_night, recorded_at) values (pg_temp.house(), pg_temp.id('b1'), 24, 0.6, now());
select ok((pg_temp.good('meter') ->> 'power')::boolean and not (pg_temp.good('meter') ->> 'water')::boolean, 'more than twice the usual power');
select pg_temp.who('04');
select ok((select bool_and(x ->> 'kind' in ('payout', 'hold')) and count(*) = 2 from jsonb_array_elements(public.staff_notices_v1() -> 'good') x), 'finance: the money rows only');
select ok((select bool_and(x ->> 'kind' in ('payout', 'paid')) is not false from jsonb_array_elements(public.staff_notices_v1() -> 'todo') x), 'in To do too');
select * from finish();
rollback;
