-- Session 136 (items 1 and 2, SQL, Staff app): release s136_stock_flags_supply_reminders_20270104. Contract: s136-contract.md "Database".
-- The two flags (constraint, inventory_item_flags_v1 as real roles), optional items dropped from every patched low-stock reader (each body holds the new rule the expected number of times
-- and the old one never; notices_v1 house list, catalogue attention and keys, the weekly Restock task run for real), the s_inventory_low_task trigger columns, supply_remind_v1
-- (gates, 1 to 10 items, 6-hour rule per item, skipped / next_at, shopping list with the Running low amount, one Follow-ups task, push now or deferred), supply_reminders_today_v1,
-- the critical-out trigger, the three jobs (arrival, daily incl. deferred and proposed_stale, Sunday) and their once-only rules, the quiet-hours helper and the grants.
-- Every expected value is hand-computed in the comment above its block.
-- Synthetic fixtures only (uuids e1360000-..., properties ...b1 and ...b2, names "Zz ..."), never the Cascade house property, so supply_push_v1 never asks the live function (push_status no_push).
-- Dates of the stay and the jobs are fixed in 2030; the Today card uses today's Manila date because the function reads it.
-- Nothing in this file can run without a Postgres that holds the Cascade schema: it is run by the rehearsal (scripts/recovery/p6/migration-rehearsal-on-host.sh <backup> <release.json> <this file>).
begin;
select plan(87);

-- baseline grants a --no-acl restore lacks (idempotent, rolled back with the suite)
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e1360000-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.as_anon() returns void language sql as $$
  select set_config('request.jwt.claims', '{}', true), set_config('role', 'anon', true);
$$;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate);
end $f$;
-- how often a text occurs in the live definition of a function
create function pg_temp.n(p_sig text, p_txt text) returns integer language sql stable as $$
  select (length(d) - length(replace(d, p_txt, ''))) / length(p_txt) from (select replace(pg_get_functiondef(to_regprocedure(p_sig)), chr(13), '') d) x
$$;
create function pg_temp.remind(p_items uuid[], p_note text default null) returns jsonb language sql as $$
  select pg_temp.try(format('select public.supply_remind_v1(%L, %L::uuid[], %L)', pg_temp.id('b1'), p_items, p_note))
$$;
-- the push word for a call made now: quiet hours (21:00 to 07:00 Manila) defer it
-- (read once as the owner: the helper is closed to the API roles; now() is fixed for the whole transaction)
select set_config('s136.push_word', case when public.supply_push_due_v1(now()) <= now() then 'now' else 'deferred' end, true);
create function pg_temp.push_word() returns text language sql stable as $$ select current_setting('s136.push_word') $$;

-- fixtures: b1 holds the items, b2 is a property the cleaner cannot reach
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S136 one', true), (pg_temp.id('b2'), 'Zz S136 two', true);
insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('a1'), 'zz.s136.admin@example.invalid', '{"display_name":"Alma Zz"}'),
  (pg_temp.id('c1'), 'zz.s136.cleaner@example.invalid', '{"display_name":"Marta Zz"}'),
  (pg_temp.id('e1'), 'zz.s136.none@example.invalid', '{}');
insert into public.staff_access_profiles(user_id, role, disabled_at) values (pg_temp.id('a1'), 'admin', null), (pg_temp.id('c1'), 'cleaner', null);
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('a1'), pg_temp.id('b1')), (pg_temp.id('c1'), pg_temp.id('b1'));
--   i1 Zz Toilet paper  qty 1, reorder 2, par 6     low
--   i2 Zz Water         qty 3, reorder 2, critical  not low
--   i3 Zz Candles       qty 0, reorder 1, optional  low by the old rule, never by the new one
--   i4 Zz Soap          qty 5, reorder 2            not low (an approved shopping row already)
--   i5 Zz Old mop       inactive                    i6 Zz Other   on p2
insert into public.inventory_items(id, property_id, name, category, qty_on_hand, reorder_below, par_qty, is_active, is_optional, is_critical, units_per_purchase) values
  (pg_temp.id('11'), pg_temp.id('b1'), 'Zz Toilet paper', 'Zz Supplies', 1, 2, 6, true, false, false, 1),
  (pg_temp.id('12'), pg_temp.id('b1'), 'Zz Water', 'Zz Supplies', 3, 2, null, true, false, true, 1),
  (pg_temp.id('13'), pg_temp.id('b1'), 'Zz Candles', 'Zz Supplies', 0, 1, null, true, true, false, 1),
  (pg_temp.id('14'), pg_temp.id('b1'), 'Zz Soap', 'Zz Supplies', 5, 2, null, true, false, false, 1),
  (pg_temp.id('15'), pg_temp.id('b1'), 'Zz Old mop', 'Zz Supplies', 0, 1, null, false, false, false, 1),
  (pg_temp.id('16'), pg_temp.id('b2'), 'Zz Other', 'Zz Supplies', 0, 1, null, true, false, false, 1);
insert into public.inventory_shopping_list(property_id, item_id, item_name, quantity, status, idempotency_key)
values (pg_temp.id('b1'), pg_temp.id('14'), 'Zz Soap', 2, 'approved', 'zz-s136-approved-soap-row');

-- 1. shape -------------------------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select count(*)::integer from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items'
             and column_name in ('is_optional', 'is_critical') and is_nullable = 'NO' and column_default = 'false'), 2,
  'inventory_items: is_optional and is_critical are not null default false');
select is(pg_temp.try(format('update public.inventory_items set is_optional = true, is_critical = true where id = %L returning jsonb_build_object(''x'', 1)', pg_temp.id('12'))),
  '{"err":"23514"}'::jsonb, 'constraint: an item is never optional and critical');
select ok((select relrowsecurity from pg_class where oid = 'public.supply_reminders'::regclass) and (select relrowsecurity from pg_class where oid = 'public.supply_low_state'::regclass),
  'supply_reminders and supply_low_state: RLS on');
select ok(not has_table_privilege('anon', 'public.supply_reminders', 'select') and not has_table_privilege('authenticated', 'public.supply_reminders', 'select')
      and has_table_privilege('service_role', 'public.supply_reminders', 'select') and has_table_privilege('service_role', 'public.supply_reminders', 'update')
      and not has_table_privilege('service_role', 'public.supply_reminders', 'delete'),
  'supply_reminders: service_role select and update only');
select ok(not has_table_privilege('authenticated', 'public.supply_low_state', 'select') and not has_table_privilege('service_role', 'public.supply_low_state', 'select'),
  'supply_low_state: closed to every API role');
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.inventory_item_flags_v1(uuid,boolean,boolean)', 'public.supply_remind_v1(uuid,uuid[],text)', 'public.supply_reminders_today_v1(uuid)']) f),
  'the three staff functions: authenticated only');
select ok((select bool_and(not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.supply_push_v1(uuid[])', 'public.supply_push_due_v1(timestamptz)', 'public.supply_names_v1(text[])', 'public.s_supply_critical_out_v1()',
                               'public.supply_arrival_v1(date,uuid)', 'public.supply_daily_v1(date,uuid)', 'public.supply_sunday_v1(date,uuid)']) f),
  'internal supply functions: no API role');
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p
            where p.oid in ('public.inventory_item_flags_v1(uuid,boolean,boolean)'::regprocedure, 'public.supply_remind_v1(uuid,uuid[],text)'::regprocedure,
                            'public.supply_reminders_today_v1(uuid)'::regprocedure, 'public.supply_push_v1(uuid[])'::regprocedure, 'public.supply_daily_v1(date,uuid)'::regprocedure)),
  'definer functions: security definer with an empty search_path');

-- 2. the patched low-stock readers: the new rule the expected number of times, the old rule never -------------------------------------------------------------------------------------
select is(pg_temp.n('public.staff_home_v1(uuid)', 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'), 1, 'staff_home_v1: new rule once');
select is(pg_temp.n('public.notices_v1(uuid)', 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'), 1, 'notices_v1: new rule once');
select is(pg_temp.n('public.s_inventory_low_task_v1()', 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'), 2, 's_inventory_low_task_v1: new rule twice');
select is(pg_temp.n('public.system_tasks_expire_v1(timestamp with time zone)', 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'), 1, 'system_tasks_expire_v1: new rule once');
select is(pg_temp.n('public.get_admin_overview_v1(uuid)', 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'), 2, 'get_admin_overview_v1: new rule twice');
select is((select sum(pg_temp.n(f, 'i.is_active and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'))::integer
             from unnest(array['public.staff_home_v1(uuid)', 'public.notices_v1(uuid)', 'public.s_inventory_low_task_v1()', 'public.system_tasks_expire_v1(timestamp with time zone)', 'public.get_admin_overview_v1(uuid)']) f),
  0, 'the five readers: the old rule is gone');
select is(pg_temp.n('public.get_inventory_catalogue_v1(uuid)', '''attention'', (not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below)'), 1, 'catalogue: attention skips optional');
select is(pg_temp.n('public.get_inventory_catalogue_v1(uuid)', '''optional'', i.is_optional, ''critical'', i.is_critical'), 1, 'catalogue: optional and critical keys');
select ok(exists (select 1 from information_schema.triggered_update_columns where trigger_name = 's_inventory_low_task' and event_object_table = 'inventory_items' and event_object_column = 'is_optional')
      and exists (select 1 from information_schema.triggered_update_columns where trigger_name = 's_inventory_low_task' and event_object_column = 'qty_on_hand'),
  's_inventory_low_task: fires on is_optional too');

-- the weekly Restock task of p1 counts i1 only (i3 is optional, i5 inactive, i2 and i4 not low): "Restock: 1 item is low"
select is((select t.title from public.follow_up_tasks t where t.property_id = pg_temp.id('b1') and t.source_kind = 'low_stock' and t.status in ('open', 'in_progress')),
  'Restock: 1 item is low', 'Restock task: an optional item is not counted');

-- notices_v1 house list (admin): Low stock: Zz Toilet paper, never Zz Candles
select pg_temp.as_user(pg_temp.id('a1'));
select ok(exists (select 1 from jsonb_array_elements(public.notices_v1(pg_temp.id('b1')) -> 'house') h where h ->> 'id' = pg_temp.id('11')::text)
      and not exists (select 1 from jsonb_array_elements(public.notices_v1(pg_temp.id('b1')) -> 'house') h where h ->> 'id' = pg_temp.id('13')::text),
  'notices_v1: the house list skips an optional item');
-- catalogue: i3 attention false, optional true, critical false; i1 attention true; i2 critical true
select is((select jsonb_build_object('a', e -> 'attention', 'o', e -> 'optional', 'c', e -> 'critical') from jsonb_array_elements(public.get_inventory_catalogue_v1(pg_temp.id('b1')) -> 'items') e where e ->> 'id' = pg_temp.id('13')::text),
  '{"a":false,"o":true,"c":false}'::jsonb, 'catalogue: an optional item at 0 needs no attention');
select is((select jsonb_build_object('a', e -> 'attention', 'o', e -> 'optional', 'c', e -> 'critical') from jsonb_array_elements(public.get_inventory_catalogue_v1(pg_temp.id('b1')) -> 'items') e where e ->> 'id' = pg_temp.id('11')::text),
  '{"a":true,"o":false,"c":false}'::jsonb, 'catalogue: a low item still needs attention');
select is((select e -> 'critical' from jsonb_array_elements(public.get_inventory_catalogue_v1(pg_temp.id('b1')) -> 'items') e where e ->> 'id' = pg_temp.id('12')::text), 'true'::jsonb, 'catalogue: critical key');
reset role;

-- 3. inventory_item_flags_v1 ---------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.as_anon();
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('14'))), '{"err":"42501"}'::jsonb, 'flags: anon cannot call it');
reset role;
select pg_temp.as_user(pg_temp.id('c1'));
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('14'))), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'flags: a cleaner is refused');
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('ff'))), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'flags: a cleaner never learns an item is missing');
reset role;
select pg_temp.as_user(pg_temp.id('a1'));
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('ff'))), '{"ok":false,"reason":"not_found"}'::jsonb, 'flags: unknown item');
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('16'))), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'flags: an item of a property the admin cannot reach');
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, true)', pg_temp.id('14'))), '{"ok":false,"reason":"optional_and_critical"}'::jsonb, 'flags: both true is refused');
-- i2 is critical: optional true with critical left as is would make both true
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('12'))), '{"ok":false,"reason":"optional_and_critical"}'::jsonb, 'flags: null keeps the stored critical');
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, null, true)', pg_temp.id('14'))),
  jsonb_build_object('ok', true, 'item_id', pg_temp.id('14'), 'optional', false, 'critical', true), 'flags: critical on, optional left as is');
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, null, null)', pg_temp.id('14'))),
  jsonb_build_object('ok', true, 'item_id', pg_temp.id('14'), 'optional', false, 'critical', true), 'flags: both null changes nothing');
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, false, false)', pg_temp.id('14'))),
  jsonb_build_object('ok', true, 'item_id', pg_temp.id('14'), 'optional', false, 'critical', false), 'flags: both off');
reset role;
select ok((select i.updated_by = pg_temp.id('a1') and not i.is_critical and not i.is_optional from public.inventory_items i where i.id = pg_temp.id('14')), 'flags: updated_by is the admin');

-- 4. supply_remind_v1 ------------------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.as_user(pg_temp.id('e1'));
select is(pg_temp.remind(array[pg_temp.id('11')]), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'remind: a user with no staff profile is refused');
reset role;
select pg_temp.as_user(pg_temp.id('c1'));
select is(pg_temp.remind('{}'::uuid[]), '{"ok":false,"reason":"bad_items"}'::jsonb, 'remind: no item');
select is(pg_temp.remind(array[pg_temp.id('11'), pg_temp.id('16')]), '{"ok":false,"reason":"bad_items"}'::jsonb, 'remind: an item of another property');
select is(pg_temp.remind(array[pg_temp.id('15')]), '{"ok":false,"reason":"bad_items"}'::jsonb, 'remind: an inactive item');
select is(pg_temp.remind(array_fill(pg_temp.id('11'), array[11])), '{"ok":false,"reason":"bad_items"}'::jsonb, 'remind: more than 10 items');
select is(pg_temp.try(format('select public.supply_remind_v1(%L, %L::uuid[], null)', pg_temp.id('b2'), array[pg_temp.id('16')])), '{"ok":false,"reason":"not_authorized"}'::jsonb,
  'remind: a property the cleaner cannot reach');
-- call A: Zz Soap and Zz Toilet paper (sorted by name), note trimmed
select is(pg_temp.remind(array[pg_temp.id('11'), pg_temp.id('14'), pg_temp.id('11')], '  Please buy today  '),
  jsonb_build_object('ok', true, 'sent', jsonb_build_array(pg_temp.id('14'), pg_temp.id('11')), 'skipped', '[]'::jsonb, 'push', pg_temp.push_word()), 'remind: two items sent (a repeated id counts once)');
reset role;
select is((select count(*)::integer from public.supply_reminders s where s.property_id = pg_temp.id('b1') and s.kind = 'staff'), 2, 'remind: one row per item');
select is((select count(distinct s.ref)::integer from public.supply_reminders s where s.property_id = pg_temp.id('b1') and s.kind = 'staff'), 1, 'remind: one ref for the call');
select ok((select bool_and(s.note = 'Please buy today' and s.sent_by = pg_temp.id('c1') and s.push_due_at = public.supply_push_due_v1(s.created_at)
                           and s.push_status is not distinct from case when pg_temp.push_word() = 'now' then 'no_push' end)
             from public.supply_reminders s where s.property_id = pg_temp.id('b1') and s.kind = 'staff'),
  'remind: note trimmed, sender, due time, no live push for a synthetic property');
-- shopping: Toilet paper par 6 - qty 1 = 5 packs; Soap already approved, so not added again
select is((select jsonb_build_object('q', l.quantity, 'r', l.reason, 's', l.status, 'by', l.proposed_by) from public.inventory_shopping_list l where l.item_id = pg_temp.id('11')),
  jsonb_build_object('q', 5, 'r', 'Running low (from the staff app)', 's', 'proposed', 'by', pg_temp.id('c1')), 'remind: Toilet paper on the shopping list, 5 packs, proposed');
select is((select count(*)::integer from public.inventory_shopping_list l where l.item_id = pg_temp.id('14')), 1, 'remind: an item already on the list is not added again');
select is((select jsonb_build_object('t', t.title, 'd', t.detail) from public.follow_up_tasks t where t.property_id = pg_temp.id('b1') and t.source_kind = 'supply_reminder'),
  jsonb_build_object('t', 'Supplies running low: Zz Soap, Zz Toilet paper',
                     'd', E'Reminder from Marta in the Staff app.\nAdded to the shopping list: Zz Toilet paper.\nNote: Please buy today'), 'remind: one Follow-ups task');
-- call B: Toilet paper again within 6 hours -> too_soon with next_at = A + 6 hours
select pg_temp.as_user(pg_temp.id('c1'));
select is(pg_temp.remind(array[pg_temp.id('11')]) - 'skipped',
  jsonb_build_object('ok', false, 'reason', 'too_soon', 'next_at', now() + interval '6 hours'), 'remind: the same item within 6 hours is too soon');
-- call C: Toilet paper (skipped) and Water (sent; added at 2 x reorder 2 - qty 3 = 1 pack)
select is(pg_temp.remind(array[pg_temp.id('11'), pg_temp.id('12')]),
  jsonb_build_object('ok', true, 'sent', jsonb_build_array(pg_temp.id('12')), 'skipped', jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('11'), 'next_at', now() + interval '6 hours')),
                     'push', pg_temp.push_word()), 'remind: one sent, one skipped with its next time');
reset role;
select is((select l.quantity from public.inventory_shopping_list l where l.item_id = pg_temp.id('12')), 1.00::numeric(10,2), 'remind: Water on the list, 1 pack');
select is((select count(*)::integer from public.follow_up_tasks t where t.property_id = pg_temp.id('b1') and t.source_kind = 'supply_reminder'), 2, 'remind: a second call, a second task');
-- 7 hours later the Toilet paper may go again; a 250-character note keeps 200
update public.supply_reminders set created_at = created_at - interval '7 hours' where property_id = pg_temp.id('b1') and kind = 'staff' and item_id = pg_temp.id('11');
select pg_temp.as_user(pg_temp.id('c1'));
select is(pg_temp.remind(array[pg_temp.id('11')], repeat('x', 250)) -> 'sent', jsonb_build_array(pg_temp.id('11')), 'remind: after 6 hours the item may go again');
reset role;
select is((select char_length(s.note) from public.supply_reminders s where s.kind = 'staff' and s.item_id = pg_temp.id('11') order by s.created_at desc limit 1), 200, 'remind: the note is cut to 200');
select is((select count(*)::integer from public.inventory_shopping_list l where l.item_id = pg_temp.id('11')), 1, 'remind: the item already proposed is not listed twice');

-- 5. supply_reminders_today_v1 ---------------------------------------------------------------------------------------------------------------------------------------------------
-- put the three calls on today's Manila date at 08:00 (A), 09:00 (C), 10:00 (D, the 200-character note); A holds Soap (not low, drops out) and Toilet paper (low)
update public.supply_reminders s set created_at = (public.manila_today() + time '08:00') at time zone 'Asia/Manila'
 where s.kind = 'staff' and s.ref = (select x.ref from public.supply_reminders x where x.item_id = pg_temp.id('14') and x.kind = 'staff');
update public.supply_reminders s set created_at = (public.manila_today() + time '09:00') at time zone 'Asia/Manila' where s.kind = 'staff' and s.item_id = pg_temp.id('12');
update public.supply_reminders s set created_at = (public.manila_today() + time '10:00') at time zone 'Asia/Manila' where s.kind = 'staff' and s.item_id = pg_temp.id('11') and s.note <> 'Please buy today';
-- Water is at 3 with reorder 2: not low, so call C drops out completely; set the Toilet paper to 0: out
update public.inventory_items set qty_on_hand = 0 where id = pg_temp.id('11');
select pg_temp.as_user(pg_temp.id('c1'));
select is(jsonb_array_length(public.supply_reminders_today_v1(pg_temp.id('b1'))), 2, 'today: a reminder with every item restocked drops out');
select is(public.supply_reminders_today_v1(pg_temp.id('b1')) -> 1,
  jsonb_build_object('at', (public.manila_today() + time '08:00') at time zone 'Asia/Manila', 'by_name', 'Marta',
                     'items', jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('11'), 'name', 'Zz Toilet paper', 'level', 'out')), 'note', 'Please buy today'),
  'today: the older reminder, Soap dropped out, Toilet paper out');
select is((public.supply_reminders_today_v1(pg_temp.id('b1')) -> 0 ->> 'at')::timestamptz, (public.manila_today() + time '10:00') at time zone 'Asia/Manila', 'today: newest first');
select is(pg_temp.try(format('select public.supply_reminders_today_v1(%L)', pg_temp.id('b2'))), '{"err":"42501"}'::jsonb, 'today: another property is refused');
reset role;
select pg_temp.as_anon();
select is(pg_temp.try(format('select public.supply_reminders_today_v1(%L)', pg_temp.id('b1'))), '{"err":"42501"}'::jsonb, 'today: anon is refused');
reset role;
update public.inventory_items set qty_on_hand = 1 where id = pg_temp.id('11');

-- 6. critical out ----------------------------------------------------------------------------------------------------------------------------------------------------------------
-- Water (critical) 3 -> 0: one row; 0 -> 0: none; 0 -> 4 -> 0: a second; Soap (not critical) 5 -> 0: none
update public.inventory_items set qty_on_hand = 0 where id = pg_temp.id('12');
select is((select count(*)::integer from public.supply_reminders s where s.kind = 'critical_out' and s.item_id = pg_temp.id('12')), 1, 'critical: reaching 0 writes one reminder');
select ok((select s.push_due_at = public.supply_push_due_v1(s.created_at) and s.property_id = pg_temp.id('b1') from public.supply_reminders s where s.kind = 'critical_out' and s.item_id = pg_temp.id('12')),
  'critical: due now, or 07:00 in quiet hours');
update public.inventory_items set qty_on_hand = 0 where id = pg_temp.id('12');
select is((select count(*)::integer from public.supply_reminders s where s.kind = 'critical_out' and s.item_id = pg_temp.id('12')), 1, 'critical: staying at 0 writes nothing');
update public.inventory_items set qty_on_hand = 4 where id = pg_temp.id('12');
update public.inventory_items set qty_on_hand = 0 where id = pg_temp.id('12');
select is((select count(*)::integer from public.supply_reminders s where s.kind = 'critical_out' and s.item_id = pg_temp.id('12')), 2, 'critical: a new drop to 0 writes again');
update public.inventory_items set qty_on_hand = 0 where id = pg_temp.id('14');
select is((select count(*)::integer from public.supply_reminders s where s.kind = 'critical_out' and s.item_id = pg_temp.id('14')), 0, 'critical: a normal item writes nothing');
update public.inventory_items set qty_on_hand = case id when pg_temp.id('12') then 3 else 5 end where id in (pg_temp.id('12'), pg_temp.id('14'));

-- 7. arrival (the day before a check-in) ----------------------------------------------------------------------------------------------------------------------------------------------
-- stay Zz-A checks in 2030-03-02, a blocked range the same day; on 2030-03-01 the low items are Toilet paper (1 <= 2) only (Candles optional, Old mop inactive)
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  (pg_temp.id('b1'), 'zz-s136-stay-a', 'direct', 'confirmed', '2030-03-02', '2030-03-04', 'Zz Guest'),
  (pg_temp.id('b1'), 'zz-s136-block', 'airbnb', 'blocked', '2030-03-02', '2030-03-03', null);
select is(public.supply_arrival_v1('2030-03-01', pg_temp.id('b1')) - 'asks', '{"on":"2030-03-01","stays":1,"reminders":1}'::jsonb, 'arrival: one stay, one low item');
select is((select jsonb_agg(s.item_id) from public.supply_reminders s where s.kind = 'arrival' and s.ref = 'zz-s136-stay-a'), jsonb_build_array(pg_temp.id('11')), 'arrival: the row names the stay');
select is(public.supply_arrival_v1('2030-03-01', pg_temp.id('b1')) - 'asks', '{"on":"2030-03-01","stays":0,"reminders":0}'::jsonb, 'arrival: once per stay');
select is(public.supply_arrival_v1('2030-03-05', pg_temp.id('b1')) - 'asks', '{"on":"2030-03-05","stays":0,"reminders":0}'::jsonb, 'arrival: no check-in tomorrow, nothing');

-- 8. the 07:00 job --------------------------------------------------------------------------------------------------------------------------------------------------------------
-- (a) one staff row deferred to an hour ago (written at 21:30 yesterday) and never asked: picked up, push_status no_push (synthetic property)
insert into public.supply_reminders(id, property_id, item_id, kind, ref, sent_by, created_at, push_due_at)
values (pg_temp.id('f1'), pg_temp.id('b1'), pg_temp.id('11'), 'staff', 'zz-s136-deferred', pg_temp.id('c1'), now() - interval '10 hours', now() - interval '1 hour');
-- (c) shopping rows: one proposed 3 days ago (stale), one proposed 1 day ago (not yet)
insert into public.inventory_shopping_list(id, property_id, item_id, item_name, quantity, status, proposed_at, idempotency_key) values
  (pg_temp.id('f2'), pg_temp.id('b1'), pg_temp.id('14'), 'Zz Soap', 1, 'proposed', now() - interval '3 days', 'zz-s136-stale-row-1'),
  (pg_temp.id('f3'), pg_temp.id('b1'), null, 'Zz Matches', 1, 'proposed', now() - interval '1 day', 'zz-s136-fresh-row-2');
-- (b) low now: Toilet paper only (Candles optional) -> daily_low 1. The Toilet paper and Water rows proposed by supply_remind_v1 are less than 48 hours old.
select is(public.supply_daily_v1('2030-03-01', pg_temp.id('b1')), '{"on":"2030-03-01","deferred":1,"daily_low":1,"proposed_stale":1}'::jsonb, 'daily: deferred, newly low, stale');
select is((select s.push_status from public.supply_reminders s where s.id = pg_temp.id('f1')), 'no_push', 'daily: the deferred row was asked (no live push for a synthetic property)');
select is((select jsonb_agg(st.item_id) from public.supply_low_state st where st.property_id = pg_temp.id('b1')), jsonb_build_array(pg_temp.id('11')), 'daily: supply_low_state holds the told item');
select is((select s.ref from public.supply_reminders s where s.kind = 'proposed_stale' and s.item_id = pg_temp.id('14')), pg_temp.id('f2')::text, 'daily: stale names the shopping row');
select is(public.supply_daily_v1('2030-03-02', pg_temp.id('b1')), '{"on":"2030-03-02","deferred":0,"daily_low":0,"proposed_stale":0}'::jsonb, 'daily: a second run says nothing new');
-- Toilet paper restocked: it leaves supply_low_state; low again later: newly low again
update public.inventory_items set qty_on_hand = 10 where id = pg_temp.id('11');
select is(public.supply_daily_v1('2030-03-03', pg_temp.id('b1')) -> 'daily_low', '0'::jsonb, 'daily: nothing low, nothing said');
select is((select count(*)::integer from public.supply_low_state st where st.property_id = pg_temp.id('b1')), 0, 'daily: a restocked item leaves supply_low_state');
update public.inventory_items set qty_on_hand = 1 where id = pg_temp.id('11');
select is(public.supply_daily_v1('2030-03-04', pg_temp.id('b1')) -> 'daily_low', '1'::jsonb, 'daily: low again is newly low again');
-- an optional item that is low is never daily_low
select is((select count(*)::integer from public.supply_reminders s where s.kind = 'daily_low' and s.item_id = pg_temp.id('13')), 0, 'daily: an optional item is never told');

-- 9. Sunday count ---------------------------------------------------------------------------------------------------------------------------------------------------------------
-- active items of p1: Toilet paper, Water, Candles (optional included), Soap. Toilet paper was counted yesterday (reconcile movement): 3 rows.
insert into public.inventory_stock_movements(item_id, property_id, kind, quantity_before, quantity_after, reason, actor_user_id, idempotency_key)
values (pg_temp.id('11'), pg_temp.id('b1'), 'reconcile', 1, 1, 'Zz s136 count', pg_temp.id('a1'), 'zz-s136-count-movement-1');
select is(public.supply_sunday_v1('2030-03-03', pg_temp.id('b1')), '{"on":"2030-03-03","week":"2030-W09","reminders":3}'::jsonb, 'sunday: three items not counted in 7 days');
select ok(exists (select 1 from public.supply_reminders s where s.kind = 'sunday_count' and s.item_id = pg_temp.id('13')), 'sunday: an optional item is still in the count');
select is(public.supply_sunday_v1('2030-03-03', pg_temp.id('b1')) -> 'reminders', '0'::jsonb, 'sunday: once per item per week');

-- 10. helpers --------------------------------------------------------------------------------------------------------------------------------------------------------------------
-- Manila is UTC+8: 21:30 Manila -> 07:00 next day; 06:00 -> 07:00 the same day; 21:00 exactly is quiet; 07:00 and 10:00 are not
select is(public.supply_push_due_v1('2026-12-16 13:30+00'), '2026-12-16 23:00+00'::timestamptz, 'quiet: 21:30 waits for 07:00');
select is(public.supply_push_due_v1('2026-12-16 22:00+00'), '2026-12-16 23:00+00'::timestamptz, 'quiet: 06:00 waits for 07:00');
select is(public.supply_push_due_v1('2026-12-16 13:00+00'), '2026-12-16 23:00+00'::timestamptz, 'quiet: 21:00 is quiet');
select is(public.supply_push_due_v1('2026-12-16 23:00+00'), '2026-12-16 23:00+00'::timestamptz, 'quiet: 07:00 goes at once');
select is(public.supply_push_due_v1('2026-12-16 02:00+00'), '2026-12-16 02:00+00'::timestamptz, 'quiet: 10:00 goes at once');
select is(public.supply_names_v1(array['A', 'B', 'C', 'D', 'E']), 'A, B, C and 2 more', 'names: three, then and N more');
select is(public.supply_names_v1(array['A', 'B']), 'A, B', 'names: two');
select is(public.supply_push_v1(array[pg_temp.id('f1')]), false, 'push: a synthetic property is never sent');

select * from finish();
rollback;
