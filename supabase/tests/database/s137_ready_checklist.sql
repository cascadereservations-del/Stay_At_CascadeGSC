-- Release s137_ready_checklist_20270114 (contract build-dec17 items 1 to 5, Addendum A items 7 and 8): marks, item requests, prep answers, returning-guest memory,
-- the 16:00 prep ask, the laundry / cleaner hand-off pushes and "Leave one out".
-- Synthetic fixtures only (uuids 51370000-..., names "Zz S137 ..."); everything rolls back. Fixtures and table reads run as the owner role; only the RPC calls run as the staff roles.
--   Houses: b1 (main), b2 (another house). Staff: 01 owner (no property row: reaches every house), 02 admin, 04 cleaner, 05 laundry, 06 cleaner of b2 only, 07 laundry (disabled),
--   08 inspector (the cleaner side, no phone).
--   Guests: g1 returning VIP (one earlier stay 12 to 15 Oct 2026, arrives tomorrow), g2 first stay. No pgTAP case depends on the hour except where it says so (quiet hours 21:00 to 07:00 Manila).
begin;
select plan(121);

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid) to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('51370000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.try(text), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id, email) select pg_temp.id('0' || n), 'zz137-u' || n || '@example.com' from generate_series(1, 8) n;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S137 House', true), (pg_temp.id('b2'), 'Zz S137 Other House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('04'), 'cleaner'), (pg_temp.id('05'), 'laundry'),
  (pg_temp.id('06'), 'cleaner'), (pg_temp.id('08'), 'inspector');
insert into public.staff_access_profiles(user_id, role, disabled_at) values (pg_temp.id('07'), 'laundry', now() - interval '1 day');
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('02'), pg_temp.id('b1')), (pg_temp.id('04'), pg_temp.id('b1')), (pg_temp.id('05'), pg_temp.id('b1')),
  (pg_temp.id('06'), pg_temp.id('b2')), (pg_temp.id('07'), pg_temp.id('b1')), (pg_temp.id('08'), pg_temp.id('b1'));
insert into public.staff_push_subscriptions(id, user_id, endpoint, p256dh, auth, topics) values
  (pg_temp.id('a1'), pg_temp.id('01'), 'https://push.example.com/zz137-1', repeat('a', 87), repeat('b', 22), array['inbox']),
  (pg_temp.id('a2'), pg_temp.id('02'), 'https://push.example.com/zz137-2', repeat('a', 87), repeat('b', 22), array['inbox', 'notices']),
  (pg_temp.id('a4'), pg_temp.id('04'), 'https://push.example.com/zz137-4', repeat('a', 87), repeat('b', 22), array['notices']),
  (pg_temp.id('a5'), pg_temp.id('05'), 'https://push.example.com/zz137-5', repeat('a', 87), repeat('b', 22), array['notices']),
  (pg_temp.id('a6'), pg_temp.id('06'), 'https://push.example.com/zz137-6', repeat('a', 87), repeat('b', 22), array['notices']),
  (pg_temp.id('a7'), pg_temp.id('07'), 'https://push.example.com/zz137-7', repeat('a', 87), repeat('b', 22), array['notices']),
  (pg_temp.id('a8'), pg_temp.id('04'), 'https://push.example.com/zz137-8', repeat('a', 87), repeat('b', 22), array['paid']);
insert into public.inventory_items(id, property_id, name, category, qty_on_hand, reorder_below, par_qty, is_active) values
  (pg_temp.id('c1'), pg_temp.id('b1'), 'Zz S137 Towel', 'linen', 1, 2, 6, true),       -- low: 1 <= 2
  (pg_temp.id('c2'), pg_temp.id('b1'), 'Zz S137 Soap', 'cleaning', 10, 2, 10, true),   -- fine
  (pg_temp.id('c3'), pg_temp.id('b1'), 'Zz S137 Old Mat', 'linen', 0, 1, 2, false),    -- inactive
  (pg_temp.id('c4'), pg_temp.id('b2'), 'Zz S137 Other Towel', 'linen', 0, 1, 2, true); -- another house
insert into public.guests(id, property_id, name, tier) values (pg_temp.id('d1'), pg_temp.id('b1'), 'Zz Mira Returning', 'returning'), (pg_temp.id('d2'), pg_temp.id('b1'), 'Zz Nico First', null);
insert into public.guest_profile_details(guest_id, property_id, display_name, stay_preferences, vip)
  values (pg_temp.id('d1'), pg_temp.id('b1'), 'Mira R', E'Request: Extra pillow, AC at 24C\n2026-10-15: Request: call 0917 123 4567', true);
insert into public.airbnb_reservations(id, property_id, confirmation_code, status, guest_id, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('e1'), pg_temp.id('b1'), 'ZZS137A', 'completed', pg_temp.id('d1'), 'Zz Mira Returning', date '2026-10-12', date '2026-10-15'),
  (pg_temp.id('e2'), pg_temp.id('b1'), 'ZZS137B', 'confirmed', pg_temp.id('d1'), 'Zz Mira Returning', public.manila_today() + 1, public.manila_today() + 3),
  (pg_temp.id('e3'), pg_temp.id('b1'), 'ZZS137C', 'confirmed', pg_temp.id('d2'), 'Zz Nico First', public.manila_today() + 10, public.manila_today() + 12);
insert into public.calendar_events(property_id, uid, checkin_date, checkout_date, guest_name, guest_phone, status, linked_reservation_id) values
  (pg_temp.id('b1'), 'zz137-prev@airbnb.com', date '2026-10-12', date '2026-10-15', 'Zz Mira Returning', '+63 917 555 0101', 'confirmed', pg_temp.id('e1')),
  (pg_temp.id('b1'), 'zz137-next@airbnb.com', public.manila_today() + 1, public.manila_today() + 3, 'Zz Mira Returning', '+63 917 555 0101', 'confirmed', pg_temp.id('e2')),
  (pg_temp.id('b1'), 'zz137-first@airbnb.com', public.manila_today() + 10, public.manila_today() + 12, 'Zz Nico First', null, 'confirmed', pg_temp.id('e3'));
-- what happened on the earlier stay (key zz137-prevairbnbcom): the app's tick keys are machine ids (cascade-staff lib.js RC_std, RC_perks, RC_memItems, RC_requests,
-- RC_readyKey). Only s:<item uuid> and L:s:<item uuid> carry over, once per item, by the item's name in this house.
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by) values
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 's:' || pg_temp.id('c1'), 'done', pg_temp.id('04')),            -- cleaner: the towel
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'L:s:' || pg_temp.id('c1'), 'done', pg_temp.id('05')),          -- laundry's copy of the same towel
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'L:s:' || upper(pg_temp.id('c2')::text), 'done', pg_temp.id('05')), -- the soap, upper-case uuid
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 's:' || pg_temp.id('c4'), 'done', pg_temp.id('04')),            -- an item of the other house
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 's:51370000-0000-4000-8000-00000000eeee', 'done', pg_temp.id('04')), -- no such item
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 's:pack', 'done', pg_temp.id('04')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'p:choc', 'done', pg_temp.id('04')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'p:id', 'done', pg_temp.id('04')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'L:p:choc', 'done', pg_temp.id('05')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'r:51370000-0000-4000-8000-0000000000f1:0', 'done', pg_temp.id('04')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'm:extra-pillow', 'done', pg_temp.id('04')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'L:m:flowers', 'done', pg_temp.id('05')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'L:ready:2026-10-12T10:30', 'done', pg_temp.id('05')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'n:water|2026-10-12', 'done', pg_temp.id('04')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 'i:2026-10-11|loose tile', 'done', pg_temp.id('04')),
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', 'prep_tick', 's:' || pg_temp.id('c1') || 'x', 'done', pg_temp.id('04'));        -- a broken key
insert into public.item_requests(property_id, stay_key, requested_by, requester_role, items, status, resolved_by, resolved_at, created_at) values
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', pg_temp.id('04'), 'cleaner', '[{"item_id": null, "name": "Bath mat", "qty": 1}]', 'done', pg_temp.id('02'), timestamptz '2026-10-11 10:00+08', timestamptz '2026-10-11 09:00+08');
insert into public.stay_prep_answers(property_id, stay_key, guest_key, answered_by, role, mode, picks, details) values
  (pg_temp.id('b1'), 'zz137-prevairbnbcom', pg_temp.id('d1')::text, pg_temp.id('05'), 'laundry', 'prepared', array['Flowers', 'Birthday note'], 'sunflowers in the blue vase');

-- =============================================================================================================================================
-- 1. marks
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('tick', pg_temp.try($$select public.staff_prep_tick_v1('zz137-nextairbnbcom', 'p:Welcome note', true)$$));
insert into _t values ('read5', pg_temp.try($$select public.staff_stay_marks_v1('zz137-nextairbnbcom', public.manila_today())$$));
insert into _t values ('ans5', pg_temp.try($$select public.staff_request_answer_v1('zz137-nextairbnbcom', '2026-12-18|late check-out', 'yes')$$));
insert into _t values ('room5', pg_temp.try($$select public.staff_stay_mark_set_v1('x', 'room_ready', public.manila_today()::text, 'ready')$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('ans2', pg_temp.try($$select public.staff_stay_mark_set_v1('zz137-nextairbnbcom', 'answer', '2026-12-18|late check-out', 'yes')$$));
insert into _t values ('ansbad', pg_temp.try($$select public.staff_stay_mark_set_v1('zz137-nextairbnbcom', 'answer', '2026-12-18|late check-out', 'maybe')$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('room4', pg_temp.try($$select public.staff_stay_mark_set_v1('ignored', 'room_ready', public.manila_today()::text, 'ready')$$));
insert into _t values ('roomfar', pg_temp.try($$select public.staff_room_ready_v1(public.manila_today() + 5, true)$$));
insert into _t values ('read4', pg_temp.try($$select public.staff_stay_marks_v1('zz137-nextairbnbcom', public.manila_today())$$));
insert into _t values ('kindbad', pg_temp.try($$select public.staff_stay_mark_set_v1('zz137-nextairbnbcom', 'nope', 'x', 'done')$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('read2', pg_temp.try($$select public.staff_stay_marks_v1('zz137-nextairbnbcom', public.manila_today())$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('untick', pg_temp.try($$select public.staff_stay_mark_set_v1('zz137-nextairbnbcom', 'prep_tick', 'p:Welcome note', null)$$));
insert into _t values ('read5b', pg_temp.try($$select public.staff_stay_marks_v1('zz137-nextairbnbcom', null)$$));
select pg_temp.as_user(pg_temp.id('07'));
insert into _t values ('read7', pg_temp.try($$select public.staff_stay_marks_v1('zz137-nextairbnbcom', null)$$));
select set_config('request.jwt.claims', '{"role": "authenticated"}', true);
insert into _t values ('readanon', pg_temp.try($$select public.staff_stay_marks_v1('zz137-nextairbnbcom', null)$$));
reset role;

select is((select v from _t where k = 'tick'), '{"ok": true}'::jsonb, 'laundry ticks a Prepare item (the draft left laundry out)');
select is((select v -> 'ticks' from _t where k = 'read5'), '{"p:Welcome note": true}'::jsonb, 'laundry reads the tick back');
select is((select v -> 'answers' from _t where k = 'read5'), '{}'::jsonb, 'laundry never sees request answers');
select ok((select v ? 'room_ready' from _t where k = 'read5'), 'room_ready is always present, so the app knows the server has the field');
select is((select v ->> 'reason' from _t where k = 'ans5'), 'not_authorized', 'laundry cannot answer a guest request');
select is((select v ->> 'reason' from _t where k = 'room5'), 'not_authorized', 'laundry cannot mark the room ready');
select is((select v from _t where k = 'ans2'), '{"ok": true}'::jsonb, 'admin answers through staff_stay_mark_set_v1');
select is((select v ->> 'reason' from _t where k = 'ansbad'), 'invalid_input', 'an answer other than yes or no is refused');
select is((select v -> 'room_ready' ->> 'day' from _t where k = 'room4'), public.manila_today()::text, 'cleaner marks today ready through the one writer (item_key = the day)');
select is((select v ->> 'reason' from _t where k = 'roomfar'), 'invalid_input', 'room ready more than a day ahead is refused');
select is((select v -> 'answers' from _t where k = 'read4'), '{}'::jsonb, 'cleaner sees no answers');
select is((select v -> 'room_ready' ->> 'day' from _t where k = 'read4'), public.manila_today()::text, 'cleaner reads the room ready mark');
select is((select v ->> 'reason' from _t where k = 'kindbad'), 'invalid_input', 'an unknown kind is refused');
select is((select v -> 'answers' from _t where k = 'read2'), '{"2026-12-18|late check-out": "yes"}'::jsonb, 'admin reads the answer');
select is((select v -> 'ticks' from _t where k = 'read5b'), '{}'::jsonb, 'a null value takes the tick off');
select is((select v ->> 'reason' from _t where k = 'read7'), 'not_authorized', 'a disabled account reads nothing');
select is((select v ->> 'reason' from _t where k = 'readanon'), 'not_authorized', 'no session reads nothing');

-- =============================================================================================================================================
-- 2. item requests
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('c1', pg_temp.try(format($$select public.item_request_create_v1(%L, 'zz137-nextairbnbcom', %L::jsonb, '  Call me at 0917 123 4567  ')$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c1'), 'name', 'ignored', 'qty', 2), jsonb_build_object('item_id', null, 'name', ' Rubber slippers ', 'qty', 2)))));
insert into _t values ('bad_qty0', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "Mop", "qty": 0}]', null)$$, pg_temp.id('b1'))));
insert into _t values ('bad_qtyf', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "Mop", "qty": 2.5}]', null)$$, pg_temp.id('b1'))));
insert into _t values ('bad_11', pg_temp.try(format($$select public.item_request_create_v1(%L, null, %L::jsonb, null)$$, pg_temp.id('b1'),
  (select jsonb_agg(jsonb_build_object('item_id', null, 'name', 'Thing ' || n, 'qty', 1)) from generate_series(1, 11) n))));
insert into _t values ('bad_other', pg_temp.try(format($$select public.item_request_create_v1(%L, null, %L::jsonb, null)$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c4'), 'qty', 1)))));
insert into _t values ('bad_inactive', pg_temp.try(format($$select public.item_request_create_v1(%L, null, %L::jsonb, null)$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c3'), 'qty', 1)))));
insert into _t values ('bad_dupe', pg_temp.try(format($$select public.item_request_create_v1(%L, null, %L::jsonb, null)$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c2'), 'qty', 1), jsonb_build_object('item_id', pg_temp.id('c2'), 'qty', 2)))));
insert into _t values ('bad_noname', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "   ", "qty": 1}]', null)$$, pg_temp.id('b1'))));
insert into _t values ('bad_stay', pg_temp.try(format($$select public.item_request_create_v1(%L, 'a b', '[{"item_id": null, "name": "Mop", "qty": 1}]', null)$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('04'));
-- the same low towel again within 6 hours, and nothing else: the request is kept, no second alert, no second shopping row
insert into _t values ('c2', pg_temp.try(format($$select public.item_request_create_v1(%L, 'zz137-nextairbnbcom', %L::jsonb, null)$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c1'), 'qty', 1)))));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('c_b2', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "Mop", "qty": 1}]', null)$$, pg_temp.id('b1'))));
reset role;

select is((select v ->> 'ok' from _t where k = 'c1'), 'true', 'laundry sends a request');
select ok((select v ->> 'push' in ('now', 'deferred') from _t where k = 'c1'), 'the first request asks for a push (now, or 07:00 in quiet hours)');
select is((select v -> 'listed' from _t where k = 'c1'), '["Zz S137 Towel"]'::jsonb, 'the low towel goes on the shopping list');
select is((select r.items from public.item_requests r where r.id = (select (v ->> 'request_id')::uuid from _t where k = 'c1')),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c1'), 'name', 'Zz S137 Towel', 'qty', 2), jsonb_build_object('item_id', null, 'name', 'Rubber slippers', 'qty', 2)),
  'catalogue lines take the catalogue name, free lines are trimmed');
select is((select r.requester_role || '|' || r.note from public.item_requests r where r.id = (select (v ->> 'request_id')::uuid from _t where k = 'c1')),
  'laundry|Call me at 0917 123 4567', 'the role and the trimmed note are stored');
select is((select count(*)::integer from public.inventory_shopping_list l where l.item_id = pg_temp.id('c1') and l.status = 'proposed' and l.reason = 'Item request (from the staff app)'), 1,
  'one shopping row for the towel');
select is((select l.quantity from public.inventory_shopping_list l where l.item_id = pg_temp.id('c1')), 5.00::numeric(10,2), 'quantity back to par: 6 - 1 = 5 packs of 1');
select is((select s.push_status from public.supply_reminders s where s.kind = 'staff' and s.item_id = pg_temp.id('c1')), 'in_request', 'the shopping part keeps the 6-hour row but never pushes on its own');
select is((select s.audience_roles from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'c1')),
  array['owner', 'admin', 'cleaner', 'inspector'], 'a laundry request tells owners, admins and the cleaner side');
select is((select s.skip_user from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'c1')),
  pg_temp.id('05'), 'never the requester');
select is((select s.push_title || ' / ' || s.push_body from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'c1')),
  case when to_regclass('public.s138_release_objects') is null then 'Item request: Laundry' when (public.s137_role_label_v1('laundry') = 'Supplies') then 'Extra items requested: supplies' else 'Extra items requested: laundry' end -- s138 renamed the phone-alert titles (checklist phraseology); r5 says supplies
    || ' / Zz S137 Towel x2, plus 1 other item for Mira (' || to_char(public.manila_today() + 1, 'Dy') || ')',
  'the lock-screen words: which side (never the person), the catalogue names, a typed line only counted, for which guest');
select ok((select t.title like '%Zz S137 Towel x2, Rubber slippers x2%' from public.follow_up_tasks t where t.source_ref = (select v ->> 'request_id' from _t where k = 'c1')),
  'the in-app task keeps the typed line''s words');
select is((select count(*)::integer from public.follow_up_tasks t where t.source_kind = 'item_request' and t.status = 'open' and t.source_ref = (select v ->> 'request_id' from _t where k = 'c1')), 1,
  'one Follow-ups task per request');
select ok((select t.detail like '%Note: Call me at [hidden]%' from public.follow_up_tasks t where t.source_ref = (select v ->> 'request_id' from _t where k = 'c1')), 'the task text hides the phone number');
select is((select v ->> 'reason' from _t where k = 'bad_qty0'), 'bad_items', 'qty 0 is refused');
select is((select v ->> 'reason' from _t where k = 'bad_qtyf'), 'bad_items', 'a fractional qty is refused');
select is((select v ->> 'reason' from _t where k = 'bad_11'), 'bad_items', '11 lines are refused');
select is((select v ->> 'reason' from _t where k = 'bad_other'), 'bad_items', 'an item of another house is refused');
select is((select v ->> 'reason' from _t where k = 'bad_inactive'), 'bad_items', 'an inactive item is refused');
select is((select v ->> 'reason' from _t where k = 'bad_dupe'), 'bad_items', 'the same item twice is refused');
select is((select v ->> 'reason' from _t where k = 'bad_noname'), 'bad_items', 'a free line needs a name');
select is((select v ->> 'reason' from _t where k = 'bad_stay'), 'bad_stay_key', 'a stay key outside the app''s alphabet is refused');
select is((select v ->> 'push' from _t where k = 'c2'), 'skipped', 'the same item within 6 hours: one alert, not two');
select is((select count(*)::integer from public.inventory_shopping_list l where l.item_id = pg_temp.id('c1')), 1, 'and no second shopping row');
select is((select v ->> 'reason' from _t where k = 'c_b2'), 'not_authorized', 'staff of another house cannot ask here');

-- lists
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('l_mine4', pg_temp.try(format($$select public.item_requests_v1(%L, 'mine')$$, pg_temp.id('b1'))));
insert into _t values ('l_open4', pg_temp.try(format($$select public.item_requests_v1(%L, 'open')$$, pg_temp.id('b1'))));
insert into _t values ('l_bad', pg_temp.try(format($$select public.item_requests_v1(%L, 'all')$$, pg_temp.id('b1'))));
-- resolve: the cleaner may not
insert into _t values ('rs4', pg_temp.try(format($$select public.item_request_resolve_v1(%L, 'done', null)$$, (select v ->> 'request_id' from _t where k = 'c1'))));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('rs2', pg_temp.try(format($$select public.item_request_resolve_v1(%L, 'done', null)$$, (select v ->> 'request_id' from _t where k = 'c1'))));
insert into _t values ('rs2again', pg_temp.try(format($$select public.item_request_resolve_v1(%L, 'cant_get', 'x')$$, (select v ->> 'request_id' from _t where k = 'c1'))));
insert into _t values ('rs2bad', pg_temp.try(format($$select public.item_request_resolve_v1(%L, 'maybe', null)$$, (select v ->> 'request_id' from _t where k = 'c2'))));
insert into _t values ('rs2cant', pg_temp.try(format($$select public.item_request_resolve_v1(%L, 'cant_get', '  Out of stock at the shop  ')$$, (select v ->> 'request_id' from _t where k = 'c2'))));
insert into _t values ('rs_none', pg_temp.try($$select public.item_request_resolve_v1('51370000-0000-4000-8000-00000000ffff', 'done', null)$$));
insert into _t values ('l_recent2', pg_temp.try(format($$select public.item_requests_v1(%L, 'recent')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('l_recent5', pg_temp.try(format($$select public.item_requests_v1(%L, 'recent')$$, pg_temp.id('b1'))));
reset role;

select is((select jsonb_array_length(v -> 'requests') from _t where k = 'l_mine4'), 2, 'mine: the cleaner''s own requests only (today''s and the October one, any status)');
select is((select jsonb_array_length(v -> 'requests') from _t where k = 'l_open4'), 2, 'open: the cleaner also sees the laundry''s open request');
select is((select x ->> 'note' from _t, jsonb_array_elements(v -> 'requests') x where k = 'l_open4' and not (x ->> 'is_mine')::boolean), 'Call me at [hidden]', 'a note is redacted on the way out');
select is((select x ->> 'requester_role' from _t, jsonb_array_elements(v -> 'requests') x where k = 'l_open4' and not (x ->> 'is_mine')::boolean), 'laundry', 'the requester''s role');
select is((select v ->> 'reason' from _t where k = 'l_bad'), 'bad_scope', 'an unknown scope is refused');
select is((select v ->> 'reason' from _t where k = 'rs4'), 'not_authorized', 'a cleaner cannot resolve');
select is((select v from _t where k = 'rs2'), '{"ok": true}'::jsonb, 'an admin marks it done');
select is((select t.status from public.follow_up_tasks t where t.source_ref = (select v ->> 'request_id' from _t where k = 'c1')), 'done', 'its task closes');
select is((select s.audience_roles::text || '|' || s.to_user::text || '|' || s.skip_user::text from public.supply_reminders s
            where s.kind = 'item_request_resolved' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'c1')),
  '{cleaner,inspector}|' || pg_temp.id('05')::text || '|' || pg_temp.id('02')::text, 'done tells whoever asked and the other side, not the admin who resolved it');
select is((select v ->> 'reason' from _t where k = 'rs2again'), 'not_open', 'a closed request cannot be resolved again');
select is((select v ->> 'reason' from _t where k = 'rs2bad'), 'bad_status', 'only done or cant_get');
select is((select r.status || '|' || r.resolved_note from public.item_requests r where r.id = (select (v ->> 'request_id')::uuid from _t where k = 'c2')),
  'cant_get|Out of stock at the shop', 'cant_get keeps the trimmed reason');
select is((select cardinality(s.audience_roles)::text || '|' || s.to_user::text || '|' || s.push_body from public.supply_reminders s
            where s.kind = 'item_request_resolved' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'c2')),
  '0|' || pg_temp.id('04')::text || case when to_regclass('public.s138_release_objects') is null then '|Zz S137 Towel. Can''t get it: see the app.' else '|Zz S137 Towel. Can''t get: see the app.' end, 'cant_get tells the requester only; the reason stays in the app, not on the lock screen');
select is((select x ->> 'resolved_note' from _t, jsonb_array_elements(v -> 'requests') x where k = 'l_recent2' and x ->> 'status' = 'cant_get'), 'Out of stock at the shop',
  'the admin''s reason is read in the app');
select is((select v ->> 'reason' from _t where k = 'rs_none'), 'not_found', 'an admin is told a missing request is missing');
select is((select jsonb_array_length(v -> 'requests') from _t where k = 'l_recent2'), 2, 'recent: the admin sees every request of the last 14 days (the two new ones; the October one is older and closed)');
select is((select jsonb_array_length(v -> 'requests') from _t where k = 'l_recent5'), 1, 'recent: laundry sees only its own now that nothing is open');

-- recipients (service role)
select is((select array_agg(r.id order by r.id) from public.staff_push_role_recipients_v1(pg_temp.id('b1'), array['owner', 'admin', 'cleaner', 'inspector'], null, pg_temp.id('05')) r),
  array[pg_temp.id('a1'), pg_temp.id('a2'), pg_temp.id('a4')], 'roles: owner (every house, inbox), admin, cleaner (notices); never the paid-only phone, the other house or the skipped person');
select is((select array_agg(r.id order by r.id) from public.staff_push_role_recipients_v1(pg_temp.id('b1'), '{}', pg_temp.id('05'), pg_temp.id('02')) r),
  array[pg_temp.id('a5')], 'to_user alone: the requester''s phone');
select is((select array_agg(r.id order by r.id) from public.staff_push_role_recipients_v1(pg_temp.id('b1'), array['laundry'], null, null) r),
  array[pg_temp.id('a5')], 'a disabled laundry account hears nothing');
select ok(not has_function_privilege('authenticated', 'public.staff_push_role_recipients_v1(uuid,text[],uuid,uuid)', 'execute')
          and has_function_privilege('service_role', 'public.staff_push_role_recipients_v1(uuid,text[],uuid,uuid)', 'execute'), 'recipients: service role only');

-- =============================================================================================================================================
-- 3. prep answers
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('pa1', pg_temp.try(format($$select public.stay_prep_answer_save_v1(%L, 'zz137-nextairbnbcom', 'will_prepare', array['Flowers', ' flowers ', '', 'Fruit'], ' Ring 0917 123 4567 ', 'prep/zz137/a.jpg')$$, pg_temp.id('b1'))));
insert into _t values ('pa_empty', pg_temp.try(format($$select public.stay_prep_answer_save_v1(%L, 'zz137-nextairbnbcom', 'prepared', array['  '], '  ', null)$$, pg_temp.id('b1'))));
insert into _t values ('pa_mode', pg_temp.try(format($$select public.stay_prep_answer_save_v1(%L, 'zz137-nextairbnbcom', 'maybe', array['Fruit'], null, null)$$, pg_temp.id('b1'))));
insert into _t values ('pa_path', pg_temp.try(format($$select public.stay_prep_answer_save_v1(%L, 'zz137-nextairbnbcom', 'prepared', array['Fruit'], null, '../secret')$$, pg_temp.id('b1'))));
insert into _t values ('pa_long', pg_temp.try(format($$select public.stay_prep_answer_save_v1(%L, 'zz137-nextairbnbcom', 'prepared', array[repeat('x', 41)], null, null)$$, pg_temp.id('b1'))));
insert into _t values ('pa_list', pg_temp.try(format($$select public.stay_prep_answers_v1(%L, 'zz137-nextairbnbcom')$$, pg_temp.id('b1'))));
reset role;
select is((select v ->> 'ok' from _t where k = 'pa1'), 'true', 'laundry saves an answer');
select is((select a.picks from public.stay_prep_answers a where a.id = (select (v ->> 'id')::uuid from _t where k = 'pa1')), array['Flowers', 'Fruit'], 'blank picks drop out, a repeat counts once');
select is((select a.guest_key from public.stay_prep_answers a where a.id = (select (v ->> 'id')::uuid from _t where k = 'pa1')), pg_temp.id('d1')::text, 'the answer is kept on the guest');
select is((select v ->> 'reason' from _t where k = 'pa_empty'), 'empty', 'an answer with nothing in it is refused');
select is((select v ->> 'reason' from _t where k = 'pa_mode'), 'bad_mode', 'mode is prepared or will_prepare');
select is((select v ->> 'reason' from _t where k = 'pa_path'), 'bad_photo_path', 'a photo path cannot climb');
select is((select v ->> 'reason' from _t where k = 'pa_long'), 'bad_picks', 'a pick over 40 characters is refused');
select is((select v -> 'answers' -> 0 ->> 'details' from _t where k = 'pa_list'), 'Ring [hidden]', 'details are redacted on the way out');
select is((select count(*)::integer from public.supply_reminders s where s.ref = 'zz137-nextairbnbcom' and s.kind <> 'prep_ask'), 0, 'an answer sends no alert');

-- =============================================================================================================================================
-- 4. returning-guest memory
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('m1', pg_temp.try(format($$select public.guest_prep_memory_v1(%L, 'zz137-nextairbnbcom')$$, pg_temp.id('b1'))));
insert into _t values ('m2', pg_temp.try(format($$select public.guest_prep_memory_v1(%L, 'zz137-firstairbnbcom')$$, pg_temp.id('b1'))));
insert into _t values ('m3', pg_temp.try(format($$select public.guest_prep_memory_v1(%L, 'nope')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('m_b2', pg_temp.try(format($$select public.guest_prep_memory_v1(%L, 'zz137-nextairbnbcom')$$, pg_temp.id('b1'))));
reset role;
select is((select (v ->> 'returning') || '|' || (v ->> 'vip') || '|' || (v -> 'last_stay')::text from _t where k = 'm1'),
  'true|true|{"arrive": "2026-10-12", "depart": "2026-10-15"}', 'returning VIP, last stay 12 to 15 Oct');
select is((select jsonb_agg(x ->> 'source' || ':' || (x ->> 'label') || ':' || coalesce(x ->> 'qty', '-')) from _t, jsonb_array_elements(v -> 'items') x where k = 'm1'),
  '["last_ticks:Zz S137 Soap:-", "last_ticks:Zz S137 Towel:-", "last_request:Bath mat:1", "last_answer:Flowers:-", "last_answer:Birthday note:-", "last_answer:sunflowers in the blue vase:-", "preference:Extra pillow:-", "preference:AC at 24C:-", "preference:call [hidden]:-", "default:Chocolate:1", "default:Extra water:2"]'::jsonb,
  'catalogue ticks by item name, requests, answers, preferences (redacted), then the returning default');
select is((select count(*)::integer from _t, jsonb_array_elements(v -> 'items') x where k = 'm1' and x ->> 'label' = 'Zz S137 Towel'), 1,
  's:<uuid> and L:s:<uuid> of the same item count once');
select is((select count(*)::integer from _t, jsonb_array_elements(v -> 'items') x where k = 'm1' and x ->> 'source' = 'last_ticks'
            and (x ->> 'label' ~ '^(L:)?[sprmni]:' or x ->> 'label' ~* '^(pack|choc|id|extra-pillow|flowers)$' or x ->> 'label' like '%ready%' or x ->> 'label' like '%Other Towel%')), 0,
  'no machine key (s:pack, p:choc, p:id, L:p:choc, r:<uuid>:0, m:<slug>, L:ready:<minute>, n:, i:), broken key, unknown or other-house item becomes a line');
select ok((select position('917' in v::text) = 0 and position('example.com' in v::text) = 0 from _t where k = 'm1'), 'no phone or email anywhere in the memory');
select is((select v from _t where k = 'm2'), '{"ok": true, "vip": false, "items": [], "last_stay": null, "returning": false}'::jsonb, 'a first stay: nothing to carry over');
select is((select v ->> 'returning' from _t where k = 'm3'), 'false', 'an unknown stay answers empty, not an error');
select is((select v ->> 'reason' from _t where k = 'm_b2'), 'not_authorized', 'staff of another house read nothing');

-- =============================================================================================================================================
-- 5. the 16:00 day-before job
-- =============================================================================================================================================
insert into _t values ('arr1', pg_temp.try(format($$select public.supply_arrival_v1(public.manila_today(), %L)$$, pg_temp.id('b1'))));
insert into _t values ('arr2', pg_temp.try(format($$select public.supply_arrival_v1(public.manila_today(), %L)$$, pg_temp.id('b1'))));
select is((select (v ->> 'asks')::integer from _t where k = 'arr1'), 1, 'one ask for the one stay arriving tomorrow');
select is((select s.audience_roles::text || '|' || s.push_title || '|' || s.push_body from public.supply_reminders s where s.kind = 'prep_ask' and s.ref = 'zz137-nextairbnbcom'),
  case when (public.s137_role_label_v1('laundry') = 'Supplies') then '{cleaner,inspector,supplies,laundry}' else '{cleaner,inspector,laundry}' end || '|VIP arriving tomorrow|What are you preparing for Mira?', 'the cleaner side and laundry are asked, by the guest''s first name; ref is the app''s stay key');
select is((select (v ->> 'asks')::integer from _t where k = 'arr2'), 0, 'a second run asks nothing again');
select is((select (v ->> 'stays')::integer from _t where k = 'arr1'), 1, 'the s136 low-stock part still runs (the towel is low)');

-- =============================================================================================================================================
-- 6. hand-off pushes (Addendum A item 7)
-- =============================================================================================================================================
create temp table _n0 as select (select count(*) from public.item_requests) r, (select count(*) from public.inventory_shopping_list) l, (select count(*) from public.follow_up_tasks) f;
grant all on _n0 to public;
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('h1', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'laundry_ready', '  2 bath towels,
call 0917 123 4567 ')$$));
insert into _t values ('h1again', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'laundry_ready', null)$$));
insert into _t values ('h5tell', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'tell_laundry', 'Hand towel')$$));
insert into _t values ('hkind', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'ready', null)$$));
insert into _t values ('hstay', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'a b', 'laundry_ready', null)$$));
insert into _t values ('hlong', pg_temp.try(format($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-firstairbnbcom', 'laundry_ready', %L)$$, repeat('x', 301))));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('h4ready', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'laundry_ready', null)$$));
insert into _t values ('h4empty', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'tell_laundry', '   ')$$));
insert into _t values ('h4tell', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'tell_laundry', 'Hand towel x2')$$));
select pg_temp.as_user(pg_temp.id('08'));
insert into _t values ('h8tell', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-firstairbnbcom', 'tell_laundry', 'Bath mat')$$));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('h6', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'tell_laundry', 'Bath mat')$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('h2', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-unknownstay', 'laundry_ready', null)$$));
reset role;
-- ten minutes on: the same kind for the same stay pushes again
update public.supply_reminders set created_at = created_at - interval '11 minutes' where kind = 'prep_laundry_ready' and ref = 'zz137-nextairbnbcom';
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('h1later', pg_temp.try($$select public.prep_handoff_v1('51370000-0000-4000-8000-0000000000b1', 'zz137-nextairbnbcom', 'laundry_ready', null)$$));
reset role;

select ok((select v ->> 'ok' = 'true' and v ->> 'push' in ('now', 'deferred') from _t where k = 'h1'), 'laundry marks the linens and pack ready: one push (now, or 07:00 in quiet hours)');
select is((select s.audience_roles::text || '|' || s.skip_user::text || '|' || s.push_title || '|' || s.push_body from public.supply_reminders s
            where s.kind = 'prep_laundry_ready' and s.ref = 'zz137-nextairbnbcom' order by s.created_at limit 1),
  '{cleaner,inspector}|' || pg_temp.id('05')::text || case when to_regclass('public.s138_release_objects') is null then '|Linens and pack ready|Ready for Mira (' when (public.s137_role_label_v1('laundry') = 'Supplies') then '|Supplies ready: standard set packed|For Mira (' else '|Laundry ready: standard set packed|For Mira (' end
    || to_char(public.manila_today() + 1, 'Dy') || '). Short: 2 bath towels, call [hidden]',
  'ready: the cleaner side only, never the sender; the body names what is short (redacted)');
select is((select v from _t where k = 'h1again'), '{"ok": true, "push": "skipped"}'::jsonb, 'the same kind for the same stay within 10 minutes: one push, not two');
select is((select v ->> 'reason' from _t where k = 'h5tell'), 'not_authorized', 'laundry cannot tell laundry');
select is((select v ->> 'reason' from _t where k = 'hkind'), 'bad_kind', 'kind is laundry_ready or tell_laundry');
select is((select v ->> 'reason' from _t where k = 'hstay'), 'bad_stay_key', 'a stay key outside the app''s alphabet is refused');
select is((select v ->> 'reason' from _t where k = 'hlong'), 'bad_short', 'a short list over 300 characters is refused');
select is((select v ->> 'reason' from _t where k = 'h4ready'), 'not_authorized', 'the cleaner side cannot mark the laundry ready');
select is((select v ->> 'reason' from _t where k = 'h4empty'), 'short_required', 'tell laundry needs what is short');
select is((select v ->> 'ok' from _t where k = 'h4tell'), 'true', 'a cleaner tells laundry');
select is((select s.audience_roles::text || '|' || s.skip_user::text || '|' || s.push_title || '|' || s.push_body from public.supply_reminders s
            where s.kind = 'prep_tell_laundry' and s.ref = 'zz137-nextairbnbcom'),
  case when (public.s137_role_label_v1('laundry') = 'Supplies') then '{supplies,laundry}|' else '{laundry}|' end || pg_temp.id('04')::text || case when to_regclass('public.s138_release_objects') is null then '|Short for the next guest' else '|Standard set short' end
    || '|Short: Hand towel x2. For Mira (' || to_char(public.manila_today() + 1, 'Dy') || ').',
  'tell laundry: laundry only, never the sender');
select is((select v ->> 'ok' from _t where k = 'h8tell'), 'true', 'an inspector is the cleaner side too');
select is((select v ->> 'reason' from _t where k = 'h6'), 'not_authorized', 'staff of another house cannot hand off here');
select is((select s.push_body from public.supply_reminders s where s.kind = 'prep_laundry_ready' and s.ref = 'zz137-unknownstay'),
  case when to_regclass('public.s138_release_objects') is null then 'Ready for the next guest.' else 'For the next guest.' end,
  'an admin may mark ready; a stay the calendar does not know reads "the next guest"');
select ok((select v ->> 'push' in ('now', 'deferred') from _t where k = 'h1later'), 'ten minutes on, the same hand-off pushes again');
-- only the fixture houses: a rehearsal copy also holds production's own hand-offs
select is((select count(*)::integer from public.supply_reminders s where s.kind in ('prep_laundry_ready', 'prep_tell_laundry') and s.property_id::text like '51370000-%'), 5, 'five hand-off rows: two ready for Mira, one unknown stay, two tell-laundry');
select is((select count(*)::integer from public.supply_reminders s where s.kind in ('prep_laundry_ready', 'prep_tell_laundry') and s.audience_roles && array['owner', 'admin']), 0,
  'no hand-off push goes to owners or admins');
select ok((select (select count(*) from public.item_requests) = r and (select count(*) from public.inventory_shopping_list) = l and (select count(*) from public.follow_up_tasks) = f from _n0),
  'a hand-off writes no item request, no shopping row and no task');
select is((select array_agg(r.id order by r.id) from public.supply_reminders s, public.staff_push_role_recipients_v1(s.property_id, s.audience_roles, s.to_user, s.skip_user) r
            where s.kind = 'prep_tell_laundry' and s.ref = 'zz137-nextairbnbcom'), array[pg_temp.id('a5')], 'tell laundry reaches the laundry phone only');
select is((select count(*)::integer from public.supply_reminders s, auth.users u
            where s.kind in ('item_request_new', 'item_request_resolved', 'prep_ask', 'prep_laundry_ready', 'prep_tell_laundry')
              and u.id::text like '51370000-%' and position(lower(public.s_inventory_actor_name_v1(u.id)) in lower(s.push_title || ' ' || s.push_body)) > 0), 0,
  'no lock-screen title or body of any s137 push names a staff member');

-- =============================================================================================================================================
-- 7. Leave one out (Addendum A item 8)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('hd1', pg_temp.try(format($$select public.guest_prep_memory_hide_v1(%L, 'zz137-nextairbnbcom', 'Zz S137 Towel')$$, pg_temp.id('b1'))));
insert into _t values ('hd2', pg_temp.try(format($$select public.guest_prep_memory_hide_v1(%L, 'zz137-nextairbnbcom', E'  CHOCOLATE \n')$$, pg_temp.id('b1'))));
insert into _t values ('hd2again', pg_temp.try(format($$select public.guest_prep_memory_hide_v1(%L, 'zz137-nextairbnbcom', 'chocolate')$$, pg_temp.id('b1'))));
insert into _t values ('hdblank', pg_temp.try(format($$select public.guest_prep_memory_hide_v1(%L, 'zz137-nextairbnbcom', '   ')$$, pg_temp.id('b1'))));
insert into _t values ('hdnoguest', pg_temp.try(format($$select public.guest_prep_memory_hide_v1(%L, 'zz137-unknownstay', 'Chocolate')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('hd4', pg_temp.try(format($$select public.guest_prep_memory_hide_v1(%L, 'zz137-nextairbnbcom', 'Bath mat')$$, pg_temp.id('b1'))));
insert into _t values ('un4', pg_temp.try(format($$select public.guest_prep_memory_unhide_v1(%L, 'zz137-nextairbnbcom', 'Chocolate')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('mh', pg_temp.try(format($$select public.guest_prep_memory_v1(%L, 'zz137-nextairbnbcom')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('un1', pg_temp.try(format($$select public.guest_prep_memory_unhide_v1(%L, 'zz137-nextairbnbcom', 'zz s137  TOWEL')$$, pg_temp.id('b1'))));
insert into _t values ('un1again', pg_temp.try(format($$select public.guest_prep_memory_unhide_v1(%L, 'zz137-nextairbnbcom', 'Zz S137 Towel')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('mu', pg_temp.try(format($$select public.guest_prep_memory_v1(%L, 'zz137-nextairbnbcom')$$, pg_temp.id('b1'))));
reset role;

select is((select v from _t where k = 'hd1'), '{"ok": true}'::jsonb, 'an admin leaves one line out (a last-stay tick)');
select is((select v from _t where k = 'hd2'), '{"ok": true}'::jsonb, 'the returning default can be left out too');
select is((select v from _t where k = 'hd2again'), '{"ok": true}'::jsonb, 'leaving the same line out again is fine');
select is((select v ->> 'reason' from _t where k = 'hdblank'), 'bad_label', 'a blank line is refused');
select is((select v ->> 'reason' from _t where k = 'hdnoguest'), 'no_guest', 'a stay with no guest has nothing to leave out');
select is((select v ->> 'reason' from _t where k = 'hd4'), 'not_authorized', 'a cleaner cannot leave a line out');
select is((select v ->> 'reason' from _t where k = 'un4'), 'not_authorized', 'a cleaner cannot undo one either');
select is((select string_agg(h.guest_key || ':' || h.label_norm, ',' order by h.label_norm) from public.guest_prep_memory_hidden h),
  pg_temp.id('d1')::text || ':chocolate', 'stored on the guest, normalised, once (the undone line is gone)');
select is((select jsonb_agg(x ->> 'label') from _t, jsonb_array_elements(v -> 'items') x where k = 'mh'),
  '["Zz S137 Soap", "Bath mat", "Flowers", "Birthday note", "sunflowers in the blue vase", "Extra pillow", "AC at 24C", "call [hidden]", "Extra water"]'::jsonb,
  'the memory omits the hidden lines for everyone (laundry reads it)');
select is((select v from _t where k = 'un1'), '{"ok": true, "removed": true}'::jsonb, 'the owner undoes it (any case or spacing)');
select is((select v from _t where k = 'un1again'), '{"ok": true, "removed": false}'::jsonb, 'undo twice is harmless');
select ok((select v -> 'items' @> '[{"label": "Zz S137 Towel"}]' and not (v -> 'items' @> '[{"label": "Chocolate"}]') from _t where k = 'mu'),
  'after the undo the line is back; the other hidden line stays out');
select ok(not has_table_privilege('authenticated', 'public.guest_prep_memory_hidden', 'select') and not has_function_privilege('anon', 'public.guest_prep_memory_hide_v1(uuid,text,text)', 'execute'),
  'the hidden lines are reached only through the functions');

-- =============================================================================================================================================
-- 8. the 6-hour skip counts only earlier requests whose push was asked for; typed lines are only counted on the lock screen
-- =============================================================================================================================================
-- the soap (fine stock) already has a plain supply_remind_v1 row and an earlier request without a push of its own, both within 6 hours: neither silences a request
insert into public.supply_reminders(property_id, item_id, kind, ref, sent_by, created_at) values (pg_temp.id('b1'), pg_temp.id('c2'), 'staff', 'zz137-plain', pg_temp.id('04'), now() - interval '1 hour');
insert into public.item_requests(property_id, requested_by, requester_role, items, created_at)
values (pg_temp.id('b1'), pg_temp.id('08'), 'inspector', jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c2'), 'name', 'Zz S137 Soap', 'qty', 1)), now() - interval '2 hours');
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('s1', pg_temp.try(format($$select public.item_request_create_v1(%L, null, %L::jsonb, null)$$, pg_temp.id('b1'), jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c2'), 'qty', 1)))));
insert into _t values ('s2', pg_temp.try(format($$select public.item_request_create_v1(%L, null, %L::jsonb, null)$$, pg_temp.id('b1'), jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c2'), 'qty', 3)))));
insert into _t values ('s3', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "Call Ana 0917 123 4567", "qty": 1}, {"item_id": null, "name": "Umbrella", "qty": 2}]', null)$$, pg_temp.id('b1'))));
reset role;
select ok((select v ->> 'push' in ('now', 'deferred') from _t where k = 's1'), 'a plain supply reminder and an earlier request with no push of its own do not silence a request');
select is((select v ->> 'push' from _t where k = 's2'), 'skipped', 'the same item again after a request that did push: skipped');
select is((select s.push_body from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 's3')), '2 items',
  'a request of typed lines only: the lock screen says how many, never the words');
select ok((select position('Umbrella' in t.title) > 0 from public.follow_up_tasks t where t.source_ref = (select v ->> 'request_id' from _t where k = 's3')),
  'the in-app task keeps the typed words');

select * from finish();
rollback;
