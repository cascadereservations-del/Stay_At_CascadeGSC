-- guest_ask_on_stay (20270207000050): "Anything we should prepare?" from the booking site reaches both checklists when the booking is confirmed.
-- MADE-UP people, stays and words only. Inside begin/rollback.
begin;
select plan(46);

create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000500-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.d(n int) returns date language sql stable as $$ select public.manila_today() + n $$;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true) $$;
create function pg_temp.names(p text) returns text language sql stable as $$
  select string_agg(x ->> 'name', ' / ' order by o) from public.item_requests q, jsonb_array_elements(q.items) with ordinality t(x, o) where q.stay_key = 'cascade-direct-' || pg_temp.id(p) and q.channel = 'site' $$;
create function pg_temp.req(p text) returns public.item_requests language sql stable as $$ select q from public.item_requests q where q.stay_key = 'cascade-direct-' || pg_temp.id(p) and q.channel = 'site' $$;

-- 1. The words out of the notes
select is(public.guest_site_ask_v1('Please prepare: extra bed. With: Zia Test. Paying by GCash. ₱800 refundable deposit sent together'), 'extra bed', 'the words only');
select is(public.guest_site_ask_v1('Please prepare: a late dinner. Around 9. Paying by bank transfer'), 'a late dinner. Around 9', 'a full stop inside the words is kept');
select is(public.guest_site_ask_v1('With: Zia Test. Please prepare: baby cot. Paying by GCash'), 'baby cot', 'also after the names');
select is(public.guest_site_ask_v1('Please prepare: Paying by GCash is fine. Paying by GCash. Paying by bank transfer'), 'Paying by GCash is fine. Paying by GCash', 'only the last payment line is the site''s');
select is(public.guest_site_ask_v1(E'Please prepare: two\n\tpillows'), 'two pillows', 'spaces made plain');
select is(public.guest_site_ask_v1('With: Zia Test. Paying by GCash'), null, 'no request, nothing');
select is(public.guest_site_ask_v1('Please prepare: . Paying by GCash'), null, 'empty words, nothing');
select is(public.guest_site_ask_v1(null), null, 'no notes, nothing');
select is((select count(public.guest_site_ask_v1('Please prepare: ' || w || '. Paying by GCash'))::int from unnest(array['None', 'no', 'N/A', 'na', 'Nothing!', 'wala', '-', 'NONE.']) w), 0, '"None" is not a request');
select is(public.guest_site_ask_v1('Please prepare: no onions. Paying by GCash'), 'no onions', 'but "no onions" is');

-- 2. The house, its people, four bookings that wait
insert into auth.users(id, email) select pg_temp.id(u), 'zz-ask-' || u || '@example.com' from unnest(array['01', '02', '03']) u;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz Ask House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('03'), 'cleaner');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), pg_temp.id('b1') from unnest(array['02', '03']) u;
insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, total_amount, deposit_amount, status, source, notes) values
  (pg_temp.id('c1'), pg_temp.id('b1'), 'Zara Sample', '+63 900 000 0001', pg_temp.d(40), pg_temp.d(42), 2, 5000, 5000, 'pending', 'direct', 'Please prepare: extra pillow, baby cot. With: Zia Test. Paying by GCash'),
  (pg_temp.id('c2'), pg_temp.id('b1'), 'Zed Sample', '+63 900 000 0002', pg_temp.d(43), pg_temp.d(45), 2, 5000, 5000, 'pending', 'direct', 'Please prepare: please set the crib beside the big bed, and keep the balcony door locked because our son walks at night, call 0917 123 4567 | [hidden]. Paying by GCash'),
  (pg_temp.id('c3'), pg_temp.id('b1'), 'Zoe Sample', '+63 900 000 0003', pg_temp.d(46), pg_temp.d(48), 2, 5000, 5000, 'pending', 'direct', 'Paying by GCash'),
  (pg_temp.id('c4'), pg_temp.id('b1'), 'Zack Sample', '+63 900 000 0004', pg_temp.d(49), pg_temp.d(51), 2, 5000, 5000, 'pending', 'direct', 'Please prepare: a birthday cake for 7 pm. Paying by GCash');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
select b.property_id, 'direct:' || b.id, 'direct', 'blocked', b.checkin_date, b.checkout_date, b.guest_name from public.booking_inquiries b where b.property_id = pg_temp.id('b1');
select is((select count(*)::int from public.item_requests q where q.property_id = pg_temp.id('b1')), 0, 'a booking that waits puts nothing on a checklist');

-- 3. Confirmed by an admin: the way decide_direct_booking writes it
select pg_temp.as_user(pg_temp.id('02'));
update public.booking_inquiries set status = 'confirmed' where id in (pg_temp.id('c1'), pg_temp.id('c2'), pg_temp.id('c3'));
update public.calendar_events set uid = 'cascade-direct-' || right(uid, 36), status = 'confirmed' where uid in ('direct:' || pg_temp.id('c1'), 'direct:' || pg_temp.id('c2'), 'direct:' || pg_temp.id('c3'));
select is(pg_temp.names('c1'), 'Extra pillow / Baby cot', 'a short list: one line each');
select is((pg_temp.req('c1')).source || ' ' || (pg_temp.req('c1')).channel || ' ' || (pg_temp.req('c1')).status, 'guest site open', 'a guest request from the site');
select is((pg_temp.req('c1')).requested_by, pg_temp.id('02'), 'the account that confirmed it');
select is((pg_temp.req('c1')).note, null, 'no note when the lines say it all');
select is(pg_temp.names('c2'), 'Please set the crib beside the big bed, and keep the balcony door locked...', 'a long request: one line, cut at a word');
select ok((pg_temp.req('c2')).note like 'please set the crib%our son walks at night%', 'and the whole of it in the note');
select ok((pg_temp.req('c2')).note !~ '0917', 'a phone number is masked');
select is((select count(*)::int from public.item_requests q where q.property_id = pg_temp.id('b1')), 2, 'no request, no row');
select is((select f.title from public.follow_up_tasks f where f.idempotency_key = 'system:item_request:' || (pg_temp.req('c1')).id), 'Extra items requested by guest: Extra pillow, Baby cot', 'one task, like any guest request');
select is((select array_to_string(s.audience_roles, ',') from public.supply_reminders s where s.request_id = (pg_temp.req('c1')).id), 'cleaner,inspector,supplies,laundry', 'one push: the people who prepare, not the admins');
select ok((select s.push_body from public.supply_reminders s where s.request_id = (pg_temp.req('c1')).id) !~* 'pillow|cot', 'the lock screen never shows the guest''s words');

-- 4. Once per stay, and the app reads it
update public.calendar_events set updated_at = now(), status = 'confirmed' where uid = 'cascade-direct-' || pg_temp.id('c1');
select is(public.guest_ask_to_stay_v1(pg_temp.id('b1'), 'cascade-direct-' || pg_temp.id('c1'), true), null, 'a second run adds nothing');
select is((select count(*)::int from public.item_requests q where q.property_id = pg_temp.id('b1')), 2, 'still one each');
select is((select count(*)::int from public.supply_reminders s where s.request_id = (pg_temp.req('c1')).id), 1, 'still one push');
select pg_temp.as_user(pg_temp.id('03'));
select is((select count(*)::int from jsonb_array_elements(public.item_requests_v1(pg_temp.id('b1'), 'open') -> 'requests') x where x ->> 'channel' = 'site'), 2, 'a cleaner reads both');

-- 5. Cancelled and back; a person's Remove stays
update public.calendar_events set status = 'cancelled' where uid = 'cascade-direct-' || pg_temp.id('c1');
select is((pg_temp.req('c1')).status, 'removed', 'a cancelled stay: off the lists');
select is((select f.status from public.follow_up_tasks f where f.idempotency_key = 'system:item_request:' || (pg_temp.req('c1')).id), 'done', 'and its task closes');
update public.calendar_events set status = 'confirmed' where uid = 'cascade-direct-' || pg_temp.id('c1');
select is((pg_temp.req('c1')).status, 'open', 'confirmed again: back on the lists');
select is((select f.status from public.follow_up_tasks f where f.idempotency_key = 'system:item_request:' || (pg_temp.req('c1')).id), 'open', 'with its task');
select is((select count(*)::int from public.supply_reminders s where s.request_id = (pg_temp.req('c1')).id and s.push_status = 'request_removed'), 0, 'and a push that still waited for the morning');
select pg_temp.as_user(pg_temp.id('02'));
select is(public.item_request_remove_v1(array[(pg_temp.req('c1')).id]) ->> 'removed', '1', 'an admin removes it');
update public.calendar_events set status = 'cancelled' where uid = 'cascade-direct-' || pg_temp.id('c1');
update public.calendar_events set status = 'confirmed' where uid = 'cascade-direct-' || pg_temp.id('c1');
select is((pg_temp.req('c1')).status, 'removed', 'what a person removed stays removed');

-- 6. Confirmed in Telegram (nobody signed in), and a request that cannot be saved never stops a booking
select set_config('request.jwt.claims', '', true);
update public.calendar_events set uid = 'cascade-direct-' || right(uid, 36), status = 'confirmed' where uid = 'direct:' || pg_temp.id('c4');
select is(pg_temp.names('c4'), 'A birthday cake for 7 pm', 'also when it is confirmed in Telegram');
select is((select p.role from public.staff_access_profiles p where p.user_id = (pg_temp.req('c4')).requested_by), 'owner', 'under the owner''s account');
delete from public.supply_reminders where request_id = (pg_temp.req('c4')).id; delete from public.item_requests where id = (pg_temp.req('c4')).id;
update public.calendar_events set status = 'blocked' where uid = 'cascade-direct-' || pg_temp.id('c4');
alter table public.item_requests add constraint zz_never check (channel is distinct from 'site') not valid;
set local client_min_messages = error;
update public.calendar_events set status = 'confirmed' where uid = 'cascade-direct-' || pg_temp.id('c4');
select is((select status from public.calendar_events where uid = 'cascade-direct-' || pg_temp.id('c4')), 'confirmed', 'the booking is confirmed whatever happens to the request');
select is(pg_temp.names('c4'), null, 'the request is not there');
alter table public.item_requests drop constraint zz_never;
select isnt(public.guest_ask_to_stay_v1(pg_temp.id('b1'), 'cascade-direct-' || pg_temp.id('c4'), false), null, 'the catch-up at the end of the migration puts it on the stay');
select is((select count(*)::int from public.supply_reminders s where s.request_id = (pg_temp.req('c4')).id), 0, 'with no push');

-- 7. Airbnb stays and rights
select ok((select bool_and(char_length(x ->> 'name') <= 80) from public.item_requests q, jsonb_array_elements(q.items) x where q.property_id = pg_temp.id('b1')), 'every line fits the app''s 80 letters');
select is(public.guest_ask_to_stay_v1(pg_temp.id('b1'), 'direct:' || pg_temp.id('c3'), true), null, 'a hold has no checklist yet');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values (pg_temp.id('b1'), 'zz-ask-air', 'airbnb', 'confirmed', pg_temp.d(60), pg_temp.d(61), 'Zu Sample');
select is(public.guest_ask_to_stay_v1(pg_temp.id('b1'), 'zz-ask-air', true), null, 'an Airbnb stay has none');
select is(public.guest_ask_to_stay_v1(pg_temp.id('b1'), null, true), null, 'no stay, nothing');
select ok((select bool_and(not has_function_privilege(r, p.oid, 'execute')) from pg_proc p, unnest(array['anon', 'authenticated', 'service_role']) r
            where p.pronamespace = 'public'::regnamespace and p.proname in ('guest_site_ask_v1', 'guest_ask_to_stay_v1', 'fn_calendar_guest_ask')), 'nobody calls them from outside');
select throws_ok(format('insert into public.item_requests(property_id, stay_key, requested_by, requester_role, items, source, channel) values (%L, %L, %L, %L, %L, %L, %L)',
  pg_temp.id('b1'), 'x', pg_temp.id('02'), 'admin', '[{"name":"x","qty":1}]', 'guest', 'fax'), '23514', null, 'other channels are still refused');
select is(public.item_request_guest_v1(pg_temp.id('b1'), 'x', '[{"name":"x","qty":1}]', null, 'site') ->> 'ok', 'false', 'and a person cannot type one in as the site');

select * from finish();
rollback;
