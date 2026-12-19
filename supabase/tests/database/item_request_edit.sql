-- item_request_edit_20270124 (migration 20270124000000): admin edit / remove / restore of an extra-items request, the 'removed' filter in
-- item_requests_v1 and guest_prep_memory_v1, and the push cancel. Synthetic fixtures only (uuids 51386000-..., names "Zz I10 ..."); everything rolls back.
-- Houses: b1 (main), b2 (another). Staff: 02 admin of b1, 04 cleaner of b1, 09 admin of b2 only.
begin;
select plan(32);

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('51386000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.id(text) to public;

-- 1. shape and grants
select ok(pg_get_constraintdef((select oid from pg_constraint where conname = 'item_requests_status_check')) ~ 'removed', 'status may be removed');
select has_column('public', 'item_requests', 'edited_at', 'item_requests.edited_at exists');
select ok(has_function_privilege('authenticated', 'public.item_request_edit_v1(uuid,jsonb,text)', 'execute')
      and has_function_privilege('authenticated', 'public.item_request_remove_v1(uuid[])', 'execute')
      and has_function_privilege('authenticated', 'public.item_request_restore_v1(uuid[])', 'execute'), 'the 3 RPCs: authenticated yes');
select ok(not has_function_privilege('anon', 'public.item_request_edit_v1(uuid,jsonb,text)', 'execute')
      and not has_function_privilege('anon', 'public.item_request_remove_v1(uuid[])', 'execute')
      and not has_function_privilege('anon', 'public.item_request_restore_v1(uuid[])', 'execute'), 'the 3 RPCs: anon no');
select ok((select bool_and(prosecdef) from pg_proc where proname in ('item_request_edit_v1', 'item_request_remove_v1', 'item_request_restore_v1')), 'all security definer');

-- fixtures (owner role)
insert into auth.users(id, email) select pg_temp.id('0' || n), 'zzi10-u' || n || '@example.com' from unnest(array[2, 4, 9]) n;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz I10 House', true), (pg_temp.id('b2'), 'Zz I10 Other House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('02'), 'admin'), (pg_temp.id('04'), 'cleaner'), (pg_temp.id('09'), 'admin');
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('02'), pg_temp.id('b1')), (pg_temp.id('04'), pg_temp.id('b1')), (pg_temp.id('09'), pg_temp.id('b2'));
insert into public.inventory_items(id, property_id, name, category, qty_on_hand, reorder_below, par_qty, is_active) values
  (pg_temp.id('c1'), pg_temp.id('b1'), 'Zz I10 Water', 'consumable', 5, 1, 5, true),
  (pg_temp.id('c2'), pg_temp.id('b2'), 'Zz I10 Other Water', 'consumable', 5, 1, 5, true),
  (pg_temp.id('c3'), pg_temp.id('b1'), 'Zz I10 Old Soap', 'consumable', 5, 1, 5, false);
-- r1, r2, r3: open requests by the cleaner; r4 done
insert into public.item_requests(id, property_id, stay_key, requested_by, requester_role, items, status, resolved_at) values
  (pg_temp.id('a1'), pg_temp.id('b1'), 'zzi10', pg_temp.id('04'), 'cleaner', '[{"item_id": null, "name": "Mop", "qty": 1}]', 'open', null),
  (pg_temp.id('a2'), pg_temp.id('b1'), 'zzi10', pg_temp.id('04'), 'cleaner', '[{"item_id": null, "name": "Slippers", "qty": 2}]', 'open', null),
  (pg_temp.id('a3'), pg_temp.id('b1'), 'zzi10', pg_temp.id('04'), 'cleaner', '[{"item_id": null, "name": "Ladder", "qty": 1}]', 'open', null),
  (pg_temp.id('a4'), pg_temp.id('b1'), 'zzi10', pg_temp.id('04'), 'cleaner', '[{"item_id": null, "name": "Broom", "qty": 1}]', 'done', now());
-- pushes: p1 r1 deferred (quiet hours), p2 r2 already sent, p3 r3 due now but unsent
insert into public.supply_reminders(id, property_id, kind, ref, push_due_at, pushed_at, push_status, request_id, audience_roles, push_title, push_body) values
  (pg_temp.id('e1'), pg_temp.id('b1'), 'item_request_new', pg_temp.id('a1')::text, now() + interval '5 hours', null, null, pg_temp.id('a1'), array['admin'], 'Zz', 'Zz'),
  (pg_temp.id('e2'), pg_temp.id('b1'), 'item_request_new', pg_temp.id('a2')::text, now() - interval '1 hour', now(), 'sent', pg_temp.id('a2'), array['admin'], 'Zz', 'Zz'),
  (pg_temp.id('e3'), pg_temp.id('b1'), 'item_request_new', pg_temp.id('a3')::text, now() - interval '1 minute', null, null, pg_temp.id('a3'), array['admin'], 'Zz', 'Zz');

-- 2. who may call
select pg_temp.as_user(pg_temp.id('04'));
select is(public.item_request_edit_v1(pg_temp.id('a1'), '[{"item_id": null, "name": "Mop", "qty": 2}]', null) ->> 'reason', 'not_authorized', 'a cleaner cannot edit');
select is(public.item_request_remove_v1(array[pg_temp.id('a1')]) ->> 'reason', 'not_authorized', 'a cleaner cannot remove');
select pg_temp.as_user(pg_temp.id('09'));
select is(public.item_request_remove_v1(array[pg_temp.id('a1')]) ->> 'reason', 'not_authorized', 'an admin of another house cannot remove');
select is(public.item_request_edit_v1(pg_temp.id('ff'), '[{"item_id": null, "name": "Mop", "qty": 2}]', null) ->> 'reason', 'not_authorized', 'an unknown id answers not_authorized');
reset role;
select set_config('request.jwt.claims', '{"role": "anon"}', true);
select is(public.item_request_remove_v1(array[pg_temp.id('a1')]) ->> 'reason', 'not_authorized', 'no user: not_authorized');

-- 3. edit
select pg_temp.as_user(pg_temp.id('02'));
select is(public.item_request_edit_v1(pg_temp.id('a1'), format('[{"item_id": "%s", "name": "typed", "qty": 3}, {"item_id": null, "name": " Big\nMop ", "qty": 1}]', pg_temp.id('c1'))::jsonb, ' be quick ') ->> 'ok', 'true', 'admin edits an open request');
select is(public.item_request_edit_v1(pg_temp.id('a4'), '[{"item_id": null, "name": "Broom", "qty": 2}]', null) ->> 'reason', 'not_open', 'a done request cannot be edited');
select is(public.item_request_edit_v1(pg_temp.id('a1'), format('[{"item_id": "%s", "name": "x", "qty": 1}]', pg_temp.id('c2'))::jsonb, null) ->> 'reason', 'bad_items', 'an item of another house is refused');
select is(public.item_request_edit_v1(pg_temp.id('a1'), format('[{"item_id": "%s", "name": "x", "qty": 1}]', pg_temp.id('c3'))::jsonb, null) ->> 'reason', 'bad_items', 'an inactive item is refused');
select is(public.item_request_edit_v1(pg_temp.id('a1'), format('[{"item_id": "%1$s", "qty": 1}, {"item_id": "%1$s", "qty": 2}]', pg_temp.id('c1'))::jsonb, null) ->> 'reason', 'bad_items', 'a duplicate item is refused');
select is(public.item_request_edit_v1(pg_temp.id('a1'), '[{"item_id": null, "name": "Mop", "qty": 21}]', null) ->> 'reason', 'bad_items', 'qty over 20 is refused');
select is(public.item_request_edit_v1(pg_temp.id('a1'), '[{"item_id": null, "name": "Mop", "qty": 1.5}]', null) ->> 'reason', 'bad_items', 'a fractional qty is refused');
select is(public.item_request_edit_v1(pg_temp.id('a1'), '[{"item_id": "not-a-uuid", "name": "Mop", "qty": 1}]', null) ->> 'reason', 'bad_items', 'a bad item_id is refused');
select is(public.item_request_edit_v1(pg_temp.id('a1'), '[]', null) ->> 'reason', 'bad_items', 'an empty list is refused');
reset role;
select is((select items from public.item_requests where id = pg_temp.id('a1')),
          format('[{"item_id": "%s", "name": "Zz I10 Water", "qty": 3}, {"item_id": null, "name": "Big Mop", "qty": 1}]', pg_temp.id('c1'))::jsonb,
          'stored: the catalogue name, a cleaned free line');
select ok((select note = 'be quick' and edited_at is not null from public.item_requests where id = pg_temp.id('a1')), 'note trimmed, edited_at set');

-- 4. remove
select pg_temp.as_user(pg_temp.id('02'));
select is(public.item_request_remove_v1(array[pg_temp.id('a1'), pg_temp.id('a2'), pg_temp.id('a3'), pg_temp.id('a4'), pg_temp.id('ff')]) ->> 'removed', '3', 'removes the 3 open ones; done and unknown are skipped');
select is((public.item_requests_v1(pg_temp.id('b1'), 'recent') -> 'requests') @> format('[{"id": "%s"}]', pg_temp.id('a1'))::jsonb, false, 'item_requests_v1 hides a removed request');
reset role;
select pg_temp.as_user(pg_temp.id('04'));
select is(jsonb_array_length(public.item_requests_v1(pg_temp.id('b1'), 'mine') -> 'requests'), 1, 'the requester''s mine list keeps only the done one');
reset role;
select is((select status from public.item_requests where id = pg_temp.id('a4')), 'done', 'the done request is untouched');
select is((select push_status from public.supply_reminders where id = pg_temp.id('e1')), 'request_removed', 'an unsent deferred push is cancelled');
select is((select push_status from public.supply_reminders where id = pg_temp.id('e2')), 'sent', 'a sent push is left alone');

-- 5. restore (Undo)
update public.item_requests set resolved_at = now() - interval '2 hours' where id = pg_temp.id('a2');  -- r2 removed too long ago
select pg_temp.as_user(pg_temp.id('02'));
select is(public.item_request_restore_v1(array[pg_temp.id('a1'), pg_temp.id('a2'), pg_temp.id('a3'), pg_temp.id('a4')]) ->> 'restored', '2', 'restores r1 and r3; r2 is past the hour, r4 was never removed');
reset role;
select is((select status from public.item_requests where id = pg_temp.id('a1')), 'open', 'r1 is open again');
select is((select push_status from public.supply_reminders where id = pg_temp.id('e1')), null, 'the deferred push is back in the queue');
select ok((select push_status is distinct from 'request_removed' from public.supply_reminders where id = pg_temp.id('e3')), 'the due push was handed to supply_push_v1 (no_push on a copy)');
select is((select status from public.item_requests where id = pg_temp.id('a2')), 'removed', 'r2 stays removed');

select * from finish();
rollback;
