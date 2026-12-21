-- Release s138_guest_setout_20270115 (contract build-dec17b sections 1 and 2): guest set-out amounts per item and guest requests typed in by an owner or admin.
-- Synthetic fixtures only (uuids 51380000-..., names "Zz S138 ..." plus the three exact seed names); everything rolls back. Fixtures and table reads run as the owner role;
-- only the RPC calls run as the staff roles.
--   Houses: b1 (main), b2 (another house). Staff: 01 owner (no property row: reaches every house), 02 admin of b1 (display name Rosalind), 04 cleaner, 05 laundry, 08 inspector,
--   09 admin of b2 only. No case depends on the hour (a push is 'now' or 'deferred' in quiet hours, 21:00 to 07:00 Manila).
begin;
select plan(92);

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid) to public;
create function pg_temp.as_anon() returns void language sql as $$
  select set_config('request.jwt.claims', '{"role": "anon"}', true), set_config('role', 'anon', true);
$$;
grant execute on function pg_temp.as_anon() to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('51380000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.try(text), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- =============================================================================================================================================
-- Schema
-- =============================================================================================================================================
select has_column('public', 'inventory_items', 'guest_setout_qty', 'inventory_items.guest_setout_qty exists');
select col_type_is('public', 'inventory_items', 'guest_setout_qty', 'integer', 'guest_setout_qty is an integer');
select col_is_null('public', 'inventory_items', 'guest_setout_qty', 'guest_setout_qty may be null (the default rule)');
select has_column('public', 'item_requests', 'source', 'item_requests.source exists');
select col_not_null('public', 'item_requests', 'source', 'source is not null');
select col_default_is('public', 'item_requests', 'source', 'staff', 'source defaults to staff');
select has_column('public', 'item_requests', 'channel', 'item_requests.channel exists');
select col_is_null('public', 'item_requests', 'channel', 'channel may be null');
select has_function('public', 'item_request_guest_v1', array['uuid', 'text', 'jsonb', 'text', 'text'], 'item_request_guest_v1 has the contract signature');
select has_function('public', 'inventory_item_guest_qty_set_v1', array['uuid', 'integer'], 'inventory_item_guest_qty_set_v1 has the contract signature');
select ok(not has_function_privilege('authenticated', 'public.s138_item_request_core_v1(uuid,text,jsonb,text,text,text)', 'execute')
          and not has_function_privilege('authenticated', 'public.s138_guest_qty_seed_v1()', 'execute'), 'the core and the seed are granted to nobody');
select ok(has_function_privilege('authenticated', 'public.item_request_guest_v1(uuid,text,jsonb,text,text)', 'execute')
          and has_function_privilege('authenticated', 'public.inventory_item_guest_qty_set_v1(uuid,integer)', 'execute')
          and not has_function_privilege('anon', 'public.item_request_guest_v1(uuid,text,jsonb,text,text)', 'execute')
          and not has_function_privilege('anon', 'public.inventory_item_guest_qty_set_v1(uuid,integer)', 'execute'), 'the two new RPCs: authenticated yes, anon no');

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id, email, raw_app_meta_data) select pg_temp.id('0' || n), 'zz138-u' || n || '@example.com',
  case when n = 2 then '{"display_name": "Rosalind Tester"}'::jsonb else '{}'::jsonb end from generate_series(1, 9) n;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S138 House', true), (pg_temp.id('b2'), 'Zz S138 Other House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('04'), 'cleaner'), (pg_temp.id('05'), 'laundry'),
  (pg_temp.id('08'), 'inspector'), (pg_temp.id('09'), 'admin');
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('02'), pg_temp.id('b1')), (pg_temp.id('04'), pg_temp.id('b1')), (pg_temp.id('05'), pg_temp.id('b1')),
  (pg_temp.id('08'), pg_temp.id('b1')), (pg_temp.id('09'), pg_temp.id('b2'));
insert into public.inventory_items(id, property_id, name, category, qty_on_hand, reorder_below, par_qty, is_active, consumption_per_booking, guest_setout_qty) values
  (pg_temp.id('c1'), pg_temp.id('b1'), 'Bottled Water', 'consumable', 1, 4, 12, true, 2, null),                          -- seed 2; low (1 <= 4)
  (pg_temp.id('c2'), pg_temp.id('b1'), 'Coffee (3-in-1)', 'consumable', 20, 4, 20, true, null, null),                    -- seed 2
  (pg_temp.id('c3'), pg_temp.id('b1'), 'Toiletries (toothbrush, toothpaste, soap)', 'consumable', 8, 2, 8, true, null, 5), -- already set: untouched
  (pg_temp.id('c4'), pg_temp.id('b1'), 'Laundry Detergent (Breeze)', 'cleaning', 3, 1, 4, true, null, null),             -- not seeded: stays null
  (pg_temp.id('c5'), pg_temp.id('b1'), 'bottled water', 'consumable', 3, 1, 4, true, null, null),                        -- not the exact name
  (pg_temp.id('c6'), pg_temp.id('b2'), 'Coffee (3-in-1)', 'consumable', 5, 1, 5, true, null, null),                      -- another house: seeded too
  (pg_temp.id('c7'), pg_temp.id('b1'), 'Zz S138 Bath Towel', 'linen', 10, 2, 10, true, 1.5, null);
insert into public.guests(id, property_id, name) values (pg_temp.id('d1'), pg_temp.id('b1'), 'Zz Mira Guest');
insert into public.calendar_events(property_id, uid, checkin_date, checkout_date, guest_name, status) values
  (pg_temp.id('b1'), 'zz138-next@airbnb.com', public.manila_today() + 1, public.manila_today() + 3, 'Zz Mira Guest', 'confirmed');

-- =============================================================================================================================================
-- 1. guest set-out amounts
-- =============================================================================================================================================
select throws_ok($$update public.inventory_items set guest_setout_qty = 21 where id = '51380000-0000-4000-8000-0000000000c7'$$, '23514', null, 'guest_setout_qty above 20 is refused');
select throws_ok($$update public.inventory_items set guest_setout_qty = -1 where id = '51380000-0000-4000-8000-0000000000c7'$$, '23514', null, 'a negative guest_setout_qty is refused');
select lives_ok($$update public.inventory_items set guest_setout_qty = 20 where id = '51380000-0000-4000-8000-0000000000c7'$$, '20 is allowed');
update public.inventory_items set guest_setout_qty = null where id = pg_temp.id('c7');

-- the seed (the release ran it once on the real rows; here it runs on the fixtures)
select ok(public.s138_guest_qty_seed_v1() >= 3, 'the seed sets the null rows with the exact names');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c1')), 2, 'Bottled Water: 2');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c2')), 2, 'Coffee (3-in-1): 2');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c3')), 5, 'Toiletries already set: left as it was');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c4')), null::integer, 'Laundry Detergent (Breeze) stays null (off)');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c5')), null::integer, 'only the exact name is seeded');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c6')), 2, 'the seed is property-wide');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c7')), null::integer, 'other items stay on the default rule');
update public.inventory_items set guest_setout_qty = 7 where id = pg_temp.id('c2');
select public.s138_guest_qty_seed_v1();
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c2')), 7, 'a second seed run never overwrites a set amount');
update public.inventory_items set guest_setout_qty = 2 where id = pg_temp.id('c2');

-- the catalogue
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('cat4', pg_temp.try(format($$select public.get_inventory_catalogue_v1(%L)$$, pg_temp.id('b1'))));
reset role;
select ok((select bool_and(x ? 'guestQty') from _t, jsonb_array_elements(v -> 'items') x where k = 'cat4'), 'every catalogue item carries guestQty');
select is((select x -> 'guestQty' from _t, jsonb_array_elements(v -> 'items') x where k = 'cat4' and x ->> 'id' = pg_temp.id('c1')::text), '2'::jsonb, 'guestQty is the set amount');
select is((select x -> 'guestQty' from _t, jsonb_array_elements(v -> 'items') x where k = 'cat4' and x ->> 'id' = pg_temp.id('c4')::text), 'null'::jsonb, 'guestQty is null on the default rule');
select is((select x -> 'usagePerTurnover' from _t, jsonb_array_elements(v -> 'items') x where k = 'cat4' and x ->> 'id' = pg_temp.id('c7')::text), '1.5'::jsonb,
  'the other keys are unchanged (usagePerTurnover)');
select is((select x -> 'optional' from _t, jsonb_array_elements(v -> 'items') x where k = 'cat4' and x ->> 'id' = pg_temp.id('c7')::text), 'false'::jsonb,
  'the other keys are unchanged (optional)');

-- the setter
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('set4', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 3)$$, pg_temp.id('c7'))));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('set5', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 3)$$, pg_temp.id('c7'))));
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('set9', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 3)$$, pg_temp.id('c7'))));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('set2', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 3)$$, pg_temp.id('c7'))));
insert into _t values ('set21', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 21)$$, pg_temp.id('c7'))));
insert into _t values ('setneg', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, -1)$$, pg_temp.id('c7'))));
insert into _t values ('setnf', pg_temp.try($$select public.inventory_item_guest_qty_set_v1('51380000-0000-4000-8000-00000000eeee', 2)$$));
reset role;
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c7')), 3, 'the admin''s 3 is stored');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('set0', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 0)$$, pg_temp.id('c7'))));
reset role;
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c7')), 0, '0 (off) is stored');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('setnull', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, null)$$, pg_temp.id('c7'))));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('setnf4', pg_temp.try($$select public.inventory_item_guest_qty_set_v1('51380000-0000-4000-8000-00000000eeee', 2)$$));
select pg_temp.as_anon();
insert into _t values ('setanon', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 2)$$, pg_temp.id('c7'))));
reset role;
select set_config('request.jwt.claims', '{"role": "authenticated"}', true), set_config('role', 'authenticated', true);
insert into _t values ('setnouid', pg_temp.try(format($$select public.inventory_item_guest_qty_set_v1(%L, 2)$$, pg_temp.id('c7'))));
reset role;
select is((select v ->> 'reason' from _t where k = 'set4'), 'not_authorized', 'a cleaner cannot set the guest amount');
select is((select v ->> 'reason' from _t where k = 'set5'), 'not_authorized', 'laundry cannot set the guest amount');
select is((select v ->> 'reason' from _t where k = 'set9'), 'not_authorized', 'an admin of another house cannot set it here');
select is((select v from _t where k = 'set2'), '{"ok": true, "guestQty": 3}'::jsonb, 'admin sets 3: {ok, guestQty}');
select is((select v ->> 'reason' from _t where k = 'set21'), 'bad_qty', '21 is bad_qty');
select is((select v ->> 'reason' from _t where k = 'setneg'), 'bad_qty', '-1 is bad_qty');
select is((select v ->> 'reason' from _t where k = 'setnf'), 'not_found', 'an unknown item is not_found for an admin');
select is((select v ->> 'reason' from _t where k = 'setnf4'), 'not_authorized', 'and not_authorized for a cleaner');
select is((select v from _t where k = 'set0'), '{"ok": true, "guestQty": 0}'::jsonb, 'admin sets 0 (off)');
select is((select v from _t where k = 'setnull'), '{"ok": true, "guestQty": null}'::jsonb, 'the owner (no property row) resets to the default rule');
select is((select guest_setout_qty from public.inventory_items where id = pg_temp.id('c7')), null::integer, 'the reset is stored as null');
select is((select v ->> 'err' from _t where k = 'setanon'), '42501', 'anon cannot call the setter');
select is((select v ->> 'reason' from _t where k = 'setnouid'), 'not_authorized', 'no session sets nothing');
select is((select consumption_per_booking from public.inventory_items where id = pg_temp.id('c7')), 1.5::numeric, 'usage learning is not touched');
select is((select count(*)::integer from public.inventory_shopping_list where item_id = pg_temp.id('c7')), 0, 'no shopping row from the setter');

-- =============================================================================================================================================
-- 2. guest requests set by admin
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('g1', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', %L::jsonb, 'Baby on board', 'messenger')$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c1'), 'qty', 2), jsonb_build_object('item_id', null, 'name', 'Extra pillow', 'qty', 1))::text)));
insert into _t values ('g2', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', %L::jsonb, null, null)$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c1'), 'qty', 1))::text)));
insert into _t values ('g_badch', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', '[{"item_id": null, "name": "Mop", "qty": 1}]', null, 'sms')$$, pg_temp.id('b1'))));
insert into _t values ('g_nostay', pg_temp.try(format($$select public.item_request_guest_v1(%L, null, '[{"item_id": null, "name": "Mop", "qty": 1}]', null, 'call')$$, pg_temp.id('b1'))));
insert into _t values ('g_empty', pg_temp.try(format($$select public.item_request_guest_v1(%L, '  ', '[{"item_id": null, "name": "Mop", "qty": 1}]', null, 'call')$$, pg_temp.id('b1'))));
insert into _t values ('g_badstay', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'a b', '[{"item_id": null, "name": "Mop", "qty": 1}]', null, 'call')$$, pg_temp.id('b1'))));
insert into _t values ('g_qty0', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', '[{"item_id": null, "name": "Mop", "qty": 0}]', null, 'airbnb')$$, pg_temp.id('b1'))));
insert into _t values ('g_other', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', %L::jsonb, null, 'airbnb')$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c6'), 'qty', 1))::text)));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('g4', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', '[{"item_id": null, "name": "Mop", "qty": 1}]', null, 'call')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('g5', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', '[{"item_id": null, "name": "Mop", "qty": 1}]', null, 'call')$$, pg_temp.id('b1'))));
-- a staff request (laundry) of the same item right after: the staff 6-hour rule counts the guest request's push
insert into _t values ('s5', pg_temp.try(format($$select public.item_request_create_v1(%L, null, %L::jsonb, null)$$, pg_temp.id('b1'),
  jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('c1'), 'qty', 1))::text)));
insert into _t values ('s5b', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "Rubber slippers", "qty": 2}]', null)$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('g1o', pg_temp.try(format($$select public.item_request_guest_v1(%L, 'zz138-nextairbnbcom', '[{"item_id": null, "name": "Umbrella", "qty": 1}]', null, 'airbnb')$$, pg_temp.id('b1'))));
reset role;

select is((select v ->> 'ok' from _t where k = 'g1'), 'true', 'admin sends a guest request');
select ok((select v ->> 'push' in ('now', 'deferred') from _t where k = 'g1'), 'it asks for a push (now, or 07:00 in quiet hours)');
select is((select v -> 'listed' from _t where k = 'g1'), '["Bottled Water"]'::jsonb, 'the low catalogue item goes on the shopping list');
select ok((select (v ?& array['ok', 'request_id', 'push', 'listed']) from _t where k = 'g1'), 'the same answer shape as item_request_create_v1');
select is((select r.source || '|' || r.channel || '|' || r.requester_role || '|' || r.stay_key from public.item_requests r where r.id = (select (v ->> 'request_id')::uuid from _t where k = 'g1')),
  'guest|messenger|admin|zz138-nextairbnbcom', 'stored with source guest, the channel, the admin as requester and the stay');
select is((select count(*)::integer from public.inventory_shopping_list l where l.item_id = pg_temp.id('c1') and l.status = 'proposed' and l.reason = 'Guest request (from the staff app)'), 1,
  'one shopping row, marked as a guest request');
select is((select s.push_title from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'g1')),
  'Extra items requested: guest', 'the push title is "Extra items requested: guest"');
select is((select s.push_body from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'g1')),
  'Bottled Water x2, plus 1 other item for Zz (' || to_char(public.manila_today() + 1, 'Dy') || ')', 'the push body lists the items and the guest, typed lines only counted');
select ok((select position('Rosalind' in s.push_title || s.push_body) = 0 from public.supply_reminders s
            where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'g1')), 'the lock screen never names the admin');
select is((select s.audience_roles from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'g1')),
  case when (public.s137_role_label_v1('laundry') = 'Supplies') then array['owner', 'admin', 'cleaner', 'inspector', 'supplies', 'laundry'] else array['owner', 'admin', 'cleaner', 'inspector', 'laundry'] end, 'audience: owners, admins, the cleaner side and laundry (r5: supplies too)');
select is((select s.skip_user from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'g1')),
  pg_temp.id('02'), 'never the admin who added it');
select is((select t.title from public.follow_up_tasks t where t.source_kind = 'item_request' and t.source_ref = (select v ->> 'request_id' from _t where k = 'g1')),
  'Extra items requested by guest: Bottled Water x2, Extra pillow', 'the task title is "Extra items requested by guest: <items>"');
select ok((select t.detail like '%on Messenger%Added by Rosalind in the Staff app.%' from public.follow_up_tasks t where t.source_ref = (select v ->> 'request_id' from _t where k = 'g1')),
  'the in-app task says where the guest asked and who added it');
select ok((select v ->> 'push' in ('now', 'deferred') from _t where k = 'g2'), 'the same item again at once: a guest request is never skipped by the 6-hour rule');
select is((select r.channel from public.item_requests r where r.id = (select (v ->> 'request_id')::uuid from _t where k = 'g2')), null, 'channel may be left out');
select is((select count(*)::integer from public.inventory_shopping_list l where l.item_id = pg_temp.id('c1')), 1, 'and no second shopping row within 6 hours');
select is((select v ->> 'reason' from _t where k = 'g_badch'), 'bad_channel', 'a channel outside airbnb, messenger, call is refused');
select is((select v ->> 'reason' from _t where k = 'g_nostay'), 'bad_stay_key', 'a guest request needs a stay key');
select is((select v ->> 'reason' from _t where k = 'g_empty'), 'bad_stay_key', 'a blank stay key is refused');
select is((select v ->> 'reason' from _t where k = 'g_badstay'), 'bad_stay_key', 'a stay key outside the app''s alphabet is refused');
select is((select v ->> 'reason' from _t where k = 'g_qty0'), 'bad_items', 'the same item validation: qty 0 is refused');
select is((select v ->> 'reason' from _t where k = 'g_other'), 'bad_items', 'an item of another house is refused');
select is((select v ->> 'reason' from _t where k = 'g4'), 'not_authorized', 'a cleaner cannot send a guest request');
select is((select v ->> 'reason' from _t where k = 'g5'), 'not_authorized', 'laundry cannot send a guest request');
select is((select v ->> 'ok' from _t where k = 'g1o'), 'true', 'the owner (no property row) can send one');
select is((select s.skip_user from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'g1o')),
  pg_temp.id('01'), 'the owner''s own phone is skipped');

-- staff requests are unchanged
select is((select r.source || '|' || coalesce(r.channel, 'null') from public.item_requests r where r.id = (select (v ->> 'request_id')::uuid from _t where k = 's5b')), 'staff|null',
  'item_request_create_v1 still stores source staff and no channel');
select is((select s.push_title from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 's5b')),
  case when (public.s137_role_label_v1('laundry') = 'Supplies') then 'Extra items requested: supplies' else 'Extra items requested: laundry' end, 'a staff push names the side that asked, lower case: "Extra items requested: laundry" (r5: supplies)');
select is((select v ->> 'push' from _t where k = 's5'), 'skipped', 'a staff request of an item a guest request just pushed: one alert, not two (the s137 rule)');
select ok((select t.title like 'Extra items requested by %: Bottled Water' from public.follow_up_tasks t where t.source_ref = (select v ->> 'request_id' from _t where k = 's5')),
  'a staff request''s task reads "Extra items requested by <name>: <items>"');

-- item_requests_v1
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('l2', pg_temp.try(format($$select public.item_requests_v1(%L, 'recent')$$, pg_temp.id('b1'))));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('l4', pg_temp.try(format($$select public.item_requests_v1(%L, 'open')$$, pg_temp.id('b1'))));
reset role;
select ok((select bool_and(x ? 'source' and x ? 'channel') from _t, jsonb_array_elements(v -> 'requests') x where k = 'l2'), 'every row carries source and channel');
select is((select x ->> 'source' || '|' || (x ->> 'channel') from _t, jsonb_array_elements(v -> 'requests') x where k = 'l2' and x ->> 'id' = (select v ->> 'request_id' from _t where k = 'g1')),
  'guest|messenger', 'the guest request reads source guest, channel messenger');
select is((select (x ->> 'source') || '|' || coalesce(x ->> 'channel', 'null') from _t, jsonb_array_elements(v -> 'requests') x
            where k = 'l2' and x ->> 'id' = (select v ->> 'request_id' from _t where k = 's5b')), 'staff|null', 'a staff request reads source staff, channel null');
select ok((select x ?& array['id', 'stay_key', 'requester_name', 'requester_role', 'items', 'note', 'status', 'created_at', 'resolved_at', 'resolved_note', 'is_mine']
             from _t, jsonb_array_elements(v -> 'requests') x where k = 'l2' limit 1), 'the s137 keys are all still there');
select ok((select x ->> 'source' = 'guest' from _t, jsonb_array_elements(v -> 'requests') x where k = 'l4' and x ->> 'id' = (select v ->> 'request_id' from _t where k = 'g1')),
  'the cleaner sees the open guest request with its source');
select ok((select x ->> 'requester_name' = 'Rosalind' from _t, jsonb_array_elements(v -> 'requests') x where k = 'l4' and x ->> 'id' = (select v ->> 'request_id' from _t where k = 'g1')),
  'in the app it says who added it');

-- resolving a guest request works as for any request
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('res', pg_temp.try(format($$select public.item_request_resolve_v1(%L, 'done', null)$$, (select v ->> 'request_id' from _t where k = 'g1'))));
reset role;
select is((select v from _t where k = 'res'), '{"ok": true}'::jsonb, 'admin marks the guest request done');
select is((select t.status from public.follow_up_tasks t where t.source_kind = 'item_request' and t.source_ref = (select v ->> 'request_id' from _t where k = 'g1')), 'done',
  'its task closes');

-- 2b. phone-alert wording (checklist phraseology): requests, resolve, laundry hand-off. The lock screen never names a staff member.
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('s4c', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "Mop", "qty": 1}]', null)$$, pg_temp.id('b1'))));
insert into _t values ('h4tell', pg_temp.try($$select public.prep_handoff_v1('51380000-0000-4000-8000-0000000000b1', 'zz138-nextairbnbcom', 'tell_laundry', 'Hand towel x2')$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('h5ready', pg_temp.try($$select public.prep_handoff_v1('51380000-0000-4000-8000-0000000000b1', 'zz138-nextairbnbcom', 'laundry_ready', '2 bath towels')$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('s2a', pg_temp.try(format($$select public.item_request_create_v1(%L, null, '[{"item_id": null, "name": "Ladder", "qty": 1}]', null)$$, pg_temp.id('b1'))));
insert into _t values ('res_no', pg_temp.try(format($$select public.item_request_resolve_v1(%L, 'cant_get', 'Out of stock in town')$$, (select v ->> 'request_id' from _t where k = 's5b'))));
reset role;
select is((select s.push_title from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 's4c')),
  'Extra items requested: cleaner', 'a cleaner''s request: "Extra items requested: cleaner"');
select is((select s.push_title from public.supply_reminders s where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 's2a')),
  'Extra items requested: admin', 'an admin''s own request: "Extra items requested: admin"');
select is((select s.push_title || '|' || s.push_body from public.supply_reminders s where s.kind = 'item_request_resolved' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'g1')),
  'Extra items: done|Bottled Water x2, plus 1 other item', 'done: "Extra items: done", the items as the body');
select is((select s.push_title || '|' || s.push_body from public.supply_reminders s where s.kind = 'item_request_resolved' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 's5b')),
  'Extra items: can''t get|1 item. Can''t get: see the app.', 'can''t get: "Extra items: can''t get", the reason stays in the app');
select is((select s.push_title || '|' || s.push_body from public.supply_reminders s where s.kind = 'prep_laundry_ready' and s.ref = 'zz138-nextairbnbcom'),
  case when (public.s137_role_label_v1('laundry') = 'Supplies') then 'Supplies' else 'Laundry' end || ' ready: standard set packed|For Zz (' || to_char(public.manila_today() + 1, 'Dy') || '). Short: 2 bath towels', 'laundry ready: the whole side, then for whom and what is short');
select is((select s.push_title || '|' || s.push_body from public.supply_reminders s where s.kind = 'prep_tell_laundry' and s.ref = 'zz138-nextairbnbcom'),
  'Standard set short|Short: Hand towel x2. For Zz (' || to_char(public.manila_today() + 1, 'Dy') || ').', 'tell laundry: "Standard set short", the body as s137');
select is((select count(*)::integer from public.supply_reminders s where s.property_id = pg_temp.id('b1')
            and s.kind in ('item_request_new', 'item_request_resolved', 'prep_laundry_ready', 'prep_tell_laundry')
            and (s.push_title || ' ' || s.push_body ~* '(rosalind|tester|zz138-u)')), 0, 'no lock-screen text names a staff member');

-- the tables stay closed to the API
select ok(not has_table_privilege('authenticated', 'public.item_requests', 'select') and not has_table_privilege('anon', 'public.s138_release_objects', 'select'),
  'item_requests and the marker stay closed to the API');

select * from finish();
rollback;
