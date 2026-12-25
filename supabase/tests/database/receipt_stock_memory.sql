-- receipt_stock_memory (migration 20270207000000). The badly read year no longer stops a receipt, a kept line is remembered, undo forgets it, and the check for a second entry asks
-- only when it should: same photo, same order or parcel, or same item + price + day with no number to tell them apart. Fixtures use d7200000-... on their own property; everything rolls back.
begin;
select plan(49);
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt(), auth.role() to anon, authenticated, service_role;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('d7200000-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true), set_config('role', 'authenticated', true); $$;
create function pg_temp.lines(p_item text, p_units numeric, p_no integer default 1) returns jsonb language sql as $$ select jsonb_build_array(jsonb_build_object('line_no', p_no, 'item_id', pg_temp.id(p_item), 'qty_units', p_units)) $$;
create function pg_temp.draft(p_id text, p_by text, p_on date, p_text text, p_qty numeric, p_cost numeric, p_order text default null, p_parcel text default null, p_sha text default null, p_more jsonb default '{}') returns void language sql as $$
  insert into public.inventory_receipt_drafts(id, property_id, created_by, receipt_path, vendor, purchased_on, total, lines, order_no, tracking_no, photo_sha256)
  values (pg_temp.id(p_id), pg_temp.id('b0'), pg_temp.id(p_by), 'zz/' || p_id || '.jpg', 'Zz Watsons', p_on, p_cost, jsonb_build_array(jsonb_build_object('line_no', 1, 'description', p_text, 'qty', p_qty, 'unit_cost', p_cost, 'match_item_id', null, 'match_score', 0) || p_more), p_order, p_parcel, p_sha) $$;

insert into auth.users(id, email, raw_app_meta_data) values (pg_temp.id('a1'), 'zz7-cleaner@example.com', '{"display_name":"Zz Cleaner"}'), (pg_temp.id('a2'), 'zz7-cleaner2@example.com', '{}'), (pg_temp.id('a3'), 'zz7-admin@example.com', '{"display_name":"Zz Admin"}');
insert into public.properties(id, name, is_active) values (pg_temp.id('b0'), 'Zz rsm property', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('a1'), 'cleaner'), (pg_temp.id('a2'), 'cleaner'), (pg_temp.id('a3'), 'admin');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), pg_temp.id('b0') from unnest(array['a1', 'a2', 'a3']) u;
insert into public.inventory_items(id, property_id, name, category, unit, qty_on_hand, is_consumable) values
  (pg_temp.id('c1'), pg_temp.id('b0'), 'Zz Body Wash', 'Toiletries', 'pc', 3, true), (pg_temp.id('c2'), pg_temp.id('b0'), 'Zz Soap', 'Toiletries', 'pc', 3, true);

-- 1. the receipt of 25 Dec 2026: the year was read three years early ---------------------------------------------------------------------------------------------------
select pg_temp.draft('f1', 'a3', public.manila_today() - 1096, 'DOVE Deeply Nourish Body Wash 1 + 1 650...', 1, 369);
select pg_temp.as_user(pg_temp.id('a3'));
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f1'), pg_temp.lines('c1', 2), public.manila_today() - 1096, 'zz7-key-000000001') ->> 'error', 'bad_date', 'v2: a date over a year old is refused by name, so the app can ask for it');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f1'), pg_temp.lines('c1', 2), public.manila_today() + 1, 'zz7-key-000000001') ->> 'error', 'bad_date', 'v2: so is a date to come');
select is(public.inventory_receipt_confirm_v1(pg_temp.id('f1'), pg_temp.lines('c1', 2), public.manila_today() - 1096, 'zz7-key-000000001') ->> 'ok', 'true', 'v1: the app of today sends the badly read date back, and the receipt is saved now');
reset role;
select is((select purchased_at from public.inventory_purchases where item_id = pg_temp.id('c1')), public.manila_today(), 'v1: on today''s date');
select is((select count(*)::int from public.receipt_item_aliases where property_id = pg_temp.id('b0')), 0, 'v1 remembers nothing');
select pg_temp.as_user(pg_temp.id('a3'));
select throws_ok($$select public.inventory_receipt_manual_v1(pg_temp.lines('c1', 1), public.manila_today() - 1096, null, 'zz7-key-manual0001')$$, '22023', 'purchase date out of range', 'a typed date that is out of range is still refused');
select is(public.inventory_receipt_undo_v1(pg_temp.id('f1')) ->> 'ok', 'true', 'the first receipt is undone');
reset role;
select is((select qty_on_hand from public.inventory_items where id = pg_temp.id('c1')), 3::numeric, 'and the stock is back');

-- 2. memory --------------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.draft('f2', 'a3', public.manila_today() - 1, 'DOVE Deeply Nourish Body Wash 1 + 1 650...', 1, 369, null, 'PH990000000001Z', repeat('a', 64));
select pg_temp.as_user(pg_temp.id('a3'));
create temp table r2 as select public.inventory_receipt_confirm_v2(pg_temp.id('f2'), pg_temp.lines('c1', 2), public.manila_today() - 1, 'zz7-key-000000002') j;
select is((select j ->> 'ok' from r2), 'true', 'v2 adds the receipt');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f2'), pg_temp.lines('c1', 2), public.manila_today() - 1, 'zz7-key-000000002') ->> 'replayed', 'true', 'the same call again gets the first answer');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f2'), pg_temp.lines('c1', 2), public.manila_today() - 1, 'zz7-key-000000003') ->> 'error', 'not_draft', 'another call on it is not_draft');
reset role;
select is((select qty_on_hand from public.inventory_items where id = pg_temp.id('c1')), 5::numeric, 'two pieces came in, once');
select is((select purchased_at from public.inventory_purchases where item_id = pg_temp.id('c1')), public.manila_today() - 1, 'on the day it was bought');
select results_eq($$select alias_norm, item_id, pack_factor, created_by from public.receipt_item_aliases where property_id = pg_temp.id('b0')$$,
  $$values ('dove deeply nourish body wash 1 1 650', pg_temp.id('c1'), 2.0000::numeric, pg_temp.id('a3'))$$, 'the receipt text is remembered: this item, 2 for each one counted');

-- the reader says so
select pg_temp.draft('f3', 'a1', public.manila_today(), 'DOVE Deeply Nourish Body Wash 1 + 1 650ml', 1, 369, null, null, null,
  jsonb_build_object('match_item_id', pg_temp.id('c1'), 'match_source', 'alias', 'match_alias', 'dove deeply nourish body wash 1 1 650', 'pack_size', 2, 'pack_factor', 2, 'auto', true));
select pg_temp.as_user(pg_temp.id('a1'));
create temp table r3 as select public.inventory_receipt_draft_v1(pg_temp.id('f3')) -> 'draft' -> 'lines' -> 0 j;
select ok((select (j ->> 'remembered')::boolean and (j ->> 'auto')::boolean and j ->> 'pack_factor' = '2' and j ->> 'pack_size' = '2' and j -> 'match' ->> 'name' = 'Zz Body Wash' from r3), 'the draft reader marks a remembered line and its units');
select ok((select not (j ? 'unit_cost') from r3), 'and still shows a cleaner no price');

-- 3. a second entry ------------------------------------------------------------------------------------------------------------------------------------------------------
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f3'), pg_temp.lines('c1', 2), public.manila_today(), 'zz7-key-000000004') ->> 'ok', 'true', 'the same item at the same price on ANOTHER day goes straight in');
reset role;
select is((select qty_on_hand from public.inventory_items where id = pg_temp.id('c1')), 7::numeric, 'stock 7');
select ok((select created_by = pg_temp.id('a1') and pack_factor = 2 and pack_read = 2 from public.receipt_item_aliases where alias_norm = 'dove deeply nourish body wash 1 1 650ml'), 'the other spelling is remembered too, with the pack size it read');

select pg_temp.draft('f4', 'a1', public.manila_today(), 'DOVE Deeply Nourish Body Wash 1 + 1 650ml', 1, 369);
select pg_temp.as_user(pg_temp.id('a1'));
create temp table r4 as select public.inventory_receipt_confirm_v2(pg_temp.id('f4'), pg_temp.lines('c1', 2), public.manila_today(), 'zz7-key-000000005') j;
select ok((select j ->> 'error' = 'already_added' and j -> 'earlier' ->> 'kind' = 'item' from r4), 'the same item, price and day with no number: it asks');
select ok((select j -> 'earlier' ->> 'vendor' = 'Zz Watsons' and j -> 'earlier' ->> 'added_by' = 'Zz Cleaner' and j -> 'earlier' -> 'items' -> 0 ->> 'name' = 'Zz Body Wash' and (j -> 'earlier' -> 'items' -> 0 ->> 'units')::numeric = 2 from r4), 'and names the earlier entry');
select ok((select position('369' in j::text) = 0 from r4), 'without a price');
reset role;
select is((select qty_on_hand from public.inventory_items where id = pg_temp.id('c1')), 7::numeric, 'nothing was added by asking');
select pg_temp.as_user(pg_temp.id('a1'));
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f4'), pg_temp.lines('c1', 2), public.manila_today(), 'zz7-key-000000005', true) ->> 'ok', 'true', 'Add anyway adds it, with the same key');
reset role;

-- a different price, or a different order number, on the same day is a new purchase
select pg_temp.draft('f5', 'a1', public.manila_today(), 'DOVE Deeply Nourish Body Wash 1 + 1 650ml', 1, 420);
select pg_temp.draft('f6', 'a3', public.manila_today() - 2, 'Zz soap bar', 1, 50, 'ORDER1111');
select pg_temp.draft('f7', 'a3', public.manila_today() - 2, 'Zz soap bar', 1, 50, 'ORDER2222');
select pg_temp.draft('f8', 'a3', public.manila_today(), 'Zz soap bar wrong day', 1, 99, 'ORDER2222');
select pg_temp.draft('f9', 'a3', public.manila_today(), 'Zz another line', 1, 77, null, 'PH990000000001Z');
select pg_temp.draft('e1', 'a3', public.manila_today(), 'Zz third line', 1, 78, null, null, repeat('a', 64));
select pg_temp.as_user(pg_temp.id('a3'));
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f5'), pg_temp.lines('c1', 2), public.manila_today(), 'zz7-key-000000006') ->> 'ok', 'true', 'another price the same day goes in');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f6'), pg_temp.lines('c2', 1), public.manila_today() - 2, 'zz7-key-000000007') ->> 'ok', 'true', 'an order goes in');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f7'), pg_temp.lines('c2', 1), public.manila_today() - 2, 'zz7-key-000000008') ->> 'ok', 'true', 'the same item, price and day under ANOTHER order number goes in');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f8'), pg_temp.lines('c2', 1), public.manila_today(), 'zz7-key-000000009') -> 'earlier' ->> 'kind', 'order', 'the same order number is caught whatever the day and price');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('f9'), pg_temp.lines('c2', 1), public.manila_today(), 'zz7-key-000000010') -> 'earlier' ->> 'kind', 'parcel', 'so is the same parcel');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('e1'), pg_temp.lines('c2', 1), public.manila_today(), 'zz7-key-000000011') -> 'earlier' ->> 'kind', 'photo', 'and the same photo');
select is(public.inventory_receipt_confirm_v2(pg_temp.id('e1'), '[{"line_no":1,"item_id":"nope","qty_units":"x"}]'::jsonb, public.manila_today(), 'zz7-key-000000012', true) ->> 'error', 'bad_line', 'a malformed line is still a bad line');

-- 4. undo forgets; whose memory it is ----------------------------------------------------------------------------------------------------------------------------------------
select is(public.inventory_receipt_undo_v1(pg_temp.id('f3')) ->> 'ok', 'true', 'a receipt that used a remembered match is undone');
reset role;
select is((select count(*)::int from public.receipt_item_aliases where property_id = pg_temp.id('b0') and item_id = pg_temp.id('c1') and forgotten_at is not null), 2, 'its own text and the match it leaned on are both asked again');
select is((select count(*)::int from public.receipt_item_aliases where property_id = pg_temp.id('b0') and item_id = pg_temp.id('c2') and forgotten_at is null), 1, 'other matches stay');

select pg_temp.draft('e2', 'a2', public.manila_today() - 3, 'Zz soap bar', 1, 51);
select pg_temp.draft('e3', 'a3', public.manila_today() - 4, 'Zz soap bar', 3, 52);
select pg_temp.as_user(pg_temp.id('a2'));
select is(public.inventory_receipt_confirm_v2(pg_temp.id('e2'), pg_temp.lines('c1', 1), public.manila_today() - 3, 'zz7-key-000000013') ->> 'ok', 'true', 'a cleaner files the text under another item');
reset role;
select is((select item_id from public.receipt_item_aliases where property_id = pg_temp.id('b0') and alias_norm = 'zz soap bar'), pg_temp.id('c1'), 'and that is what is remembered: the last person who checked the line is right');
select pg_temp.as_user(pg_temp.id('a3'));
select is(public.inventory_receipt_confirm_v2(pg_temp.id('e3'), '[{"line_no":1,"new_item":{"name":"Zz Bar Soap","category":"Toiletries","unit":"pc"},"qty_units":36}]'::jsonb, public.manila_today() - 4, 'zz7-key-000000014') ->> 'ok', 'true', 'an admin files it as a new item, 36 for 3');
reset role;
select ok((select a.pack_factor = 12 and i.name = 'Zz Bar Soap' from public.receipt_item_aliases a join public.inventory_items i on i.id = a.item_id where a.property_id = pg_temp.id('b0') and a.alias_norm = 'zz soap bar'), 'and that replaces the match, 12 units for each one counted');

select pg_temp.draft('e6', 'a3', public.manila_today() - 5, 'Zz tissue rolls', 2, 53);
select pg_temp.as_user(pg_temp.id('a3'));
create temp table r6 as select public.inventory_receipt_confirm_v2(pg_temp.id('e6'), pg_temp.lines('c2', 1), public.manila_today() - 5, 'zz7-key-000000015') j;
reset role;
select ok((select item_id = pg_temp.id('c2') and pack_factor is null from public.receipt_item_aliases where property_id = pg_temp.id('b0') and alias_norm = 'zz tissue rolls'), 'only 1 of 2 arrived: the item is remembered, half is never taken for a pack size');

-- 5. a scan in Expenses asks the same question -----------------------------------------------------------------------------------------------------------------------------------
insert into public.inventory_receipt_drafts(id, property_id, created_by, receipt_path, vendor, purchased_on, total, lines, status, receipt_sha256, order_no) values
  (pg_temp.id('e4'), pg_temp.id('b0'), pg_temp.id('a3'), 'zz/e4.jpg', 'Zz Watsons', public.manila_today(), 50, jsonb_build_array(jsonb_build_object('line_no', 1, 'description', 'Zz x', 'qty', 1, 'line_total', 50, 'match_item_id', pg_temp.id('c2'))), 'scan_review', repeat('b', 64), 'ORDER1111'),
  (pg_temp.id('e5'), pg_temp.id('b0'), pg_temp.id('a3'), 'zz/e5.jpg', 'Zz Watsons', public.manila_today(), 50, jsonb_build_array(jsonb_build_object('line_no', 1, 'description', 'Zz x', 'qty', 1, 'line_total', 50, 'match_item_id', pg_temp.id('c2'))), 'scan_review', repeat('c', 64), 'ORDER3333');
select pg_temp.as_user(pg_temp.id('a3'));
select is(public.receipt_lookalike_v1(pg_temp.id('e4')) -> 'earlier' ->> 'kind', 'order', 'a scan of an order already added is recognised');
select is(public.receipt_lookalike_v1(pg_temp.id('e5')) -> 'earlier', 'null'::jsonb, 'a new order is not');
create temp table r7 as select public.receipt_scan_post_v1(pg_temp.id('e5'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('c2'), 'packs', 1, 'pack_size', 1, 'line_total', 50, 'remember', true)), '{"method":"cash"}'::jsonb, 'zz7-key-scan-post-1') j;
select is((select j ->> 'ok' from r7), 'true', 'a scan is saved and its name remembered');
select is(public.receipt_scan_undo_v1(pg_temp.id('e5'), 'wrong item') ->> 'ok', 'true', 'the scan is undone');
reset role;
select ok((select forgotten_at is not null from public.receipt_item_aliases where property_id = pg_temp.id('b0') and alias_norm = 'zz x'), 'and its match is asked again');
insert into public.inventory_receipt_drafts(id, property_id, created_by, receipt_path, vendor, purchased_on, total, lines, status, receipt_sha256) values
  (pg_temp.id('e7'), pg_temp.id('b0'), pg_temp.id('a3'), 'zz/e7.jpg', 'Zz Watsons', public.manila_today(), 50, jsonb_build_array(jsonb_build_object('line_no', 1, 'description', 'Zz x', 'qty', 1, 'line_total', 50, 'match_item_id', pg_temp.id('c2'))), 'scan_review', repeat('d', 64));
select pg_temp.as_user(pg_temp.id('a3'));
create temp table r8 as select public.receipt_scan_post_v1(pg_temp.id('e7'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('c2'), 'packs', 1, 'pack_size', 1, 'line_total', 50, 'remember', true)), '{"method":"cash"}'::jsonb, 'zz7-key-scan-post-2') j;
reset role;
select ok((select forgotten_at is null and item_id = pg_temp.id('c2') from public.receipt_item_aliases where property_id = pg_temp.id('b0') and alias_norm = 'zz x'), 'saving it again with Remember wakes the match');
update public.inventory_receipt_drafts set created_at = now() - interval '91 days' where property_id = pg_temp.id('b0') and order_no = 'ORDER1111' and id <> pg_temp.id('e4');
select pg_temp.as_user(pg_temp.id('a3'));
select is(public.receipt_lookalike_v1(pg_temp.id('e4')) -> 'earlier' ->> 'kind', 'item', 'an order number from months ago no longer counts; what is left is the same item, price and day of the scan above');
select pg_temp.as_user(pg_temp.id('a1'));
select is(public.receipt_lookalike_v1(pg_temp.id('e4')) ->> 'error', 'forbidden', 'a cleaner cannot ask about scans');
reset role;

-- 6. grants ----------------------------------------------------------------------------------------------------------------------------------------------------------------------
select ok(has_function_privilege('authenticated', 'public.inventory_receipt_confirm_v2(uuid,jsonb,date,text,boolean)', 'execute') and not has_function_privilege('anon', 'public.inventory_receipt_confirm_v2(uuid,jsonb,date,text,boolean)', 'execute')
      and has_function_privilege('authenticated', 'public.receipt_lookalike_v1(uuid)', 'execute') and not has_function_privilege('anon', 'public.receipt_lookalike_v1(uuid)', 'execute'), 'signed-in staff only');
select ok(not has_function_privilege('authenticated', 'public.s_receipt_lookalike_v1(public.inventory_receipt_drafts,date,jsonb)', 'execute') and not has_function_privilege('authenticated', 'public.s_inventory_receipt_confirm_core_v1(uuid,jsonb,date,text,boolean)', 'execute'), 'the private parts stay private');
select * from finish();
rollback;
