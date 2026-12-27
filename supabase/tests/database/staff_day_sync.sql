-- staff_day_sync_20270218: the check-in from the door code or the mark, and staff's own tasks. MADE-UP property, people and stays only. Inside begin/rollback.
begin;
select plan(57);
insert into public.properties(id, name, is_active) values ('ee700000-0000-4000-8000-0000000000c1', 'Synthetic Sync', true);
insert into auth.users(id) select ('ee700000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 4) n;
insert into public.staff_access_profiles(user_id, role) values ('ee700000-0000-4000-8000-0000000000a1', 'owner'), ('ee700000-0000-4000-8000-0000000000a2', 'cleaner'),
  ('ee700000-0000-4000-8000-0000000000a3', 'cleaner'), ('ee700000-0000-4000-8000-0000000000a4', 'cleaner'); -- a4: no access to the house
insert into public.staff_property_access(user_id, property_id) select ('ee700000-0000-4000-8000-0000000000a' || n)::uuid, 'ee700000-0000-4000-8000-0000000000c1' from generate_series(1, 3) n;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee700000-0000-4000-8000-0000000000c1', 'zz-ds-1@test.invalid', 'airbnb', 'confirmed', '2028-03-08', '2028-03-10', 'Zed One'),
  ('ee700000-0000-4000-8000-0000000000c1', 'zz-ds-2@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Yan Two');
insert into public.door_codes(id, property_id, stay_uid, code, kind, generated_from, valid_from, valid_to, lock_status) values
  ('ee700000-0000-4000-8000-0000000000d2', 'ee700000-0000-4000-8000-0000000000c1', 'zz-ds-2@test.invalid', '0000', 'generated', 'random', '2028-03-10 14:00+08', '2028-03-12 12:00+08', 'on_lock');
create function pg_temp.st(p_role text, p_mode text, p_now timestamptz, p_age interval default '30 seconds', p_in timestamptz default null) returns jsonb language plpgsql as $f$ begin
  insert into public.unit_status(property_id, at, status) values ('ee700000-0000-4000-8000-0000000000c1', p_now - p_age, jsonb_build_object('mode', p_mode, 'guest', p_mode = 'guest', 'net', '{"s":"ok"}'::jsonb,
    'in_at', coalesce(extract(epoch from p_in)::bigint, 0), 'doors', '{}'::jsonb, 'zones', '{"1": true}'::jsonb)) on conflict (property_id) do update set at = excluded.at, status = excluded.status;
  return public.unit_status_at_v1('ee700000-0000-4000-8000-0000000000c1', p_role, p_now); end $f$;
create function pg_temp.ev(p_kind text, p_at timestamptz) returns void language sql as $$
  insert into public.door_code_events(door_code_id, at, kind, detail) values ('ee700000-0000-4000-8000-0000000000d2', p_at, p_kind, '{}'::jsonb) $$;
create function pg_temp.ep(t timestamptz) returns text language sql immutable as $$ select extract(epoch from t)::bigint::text $$;

-- 1. the check-in
select is(pg_temp.st('owner', 'ready', '2028-03-10 15:00+08')->>'in_at', '0', 'nothing seen: the room waits');
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08')->>'guest_in', 'false', 'the cleaner: not in yet');
select ok(pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08') ? 'zones', 'and the zones as before');
select ok(not pg_temp.st('cleaner', 'empty', '2028-03-09 15:00+08') ? 'guest_in', 'no check-in this day: the key is not sent');
select pg_temp.ev('entry', '2028-03-10 12:30+08');
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08')->>'guest_in', 'false', 'a use more than 1 hour before the check-in time does not count');
select pg_temp.ev('test_started', '2028-03-10 14:05+08'); select pg_temp.ev('entry', '2028-03-10 14:06+08');
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08')->>'guest_in', 'false', 'a keypad test does not count');
select pg_temp.ev('tested', '2028-03-10 14:08+08'); select pg_temp.ev('entry', '2028-03-10 14:12+08');
select is(pg_temp.st('owner', 'ready', '2028-03-10 14:11+08')->>'in_at', '0', 'a use later than now is not read');
select is(pg_temp.st('owner', 'ready', '2028-03-10 15:00+08')->>'in_at', pg_temp.ep('2028-03-10 14:12+08'), 'the use after the test is the guest');
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08')->>'guest_in', 'true', 'the cleaner: the guest is in');
select ok(not pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08') ?| array['in_at', 'zones', 'doors', 'since'], 'with no time, and no zones when the sensors are late');
select is(pg_temp.st('owner', 'ready', '2028-03-10 15:00+08', '20 minutes')->>'in_at', pg_temp.ep('2028-03-10 14:12+08'), 'an old report of the sensors: the door code still says it');
select ok(not pg_temp.st('cleaner', 'guest', '2028-03-11 10:00+08') ? 'guest_in', 'the second day: not sent');
delete from public.door_code_events where door_code_id = 'ee700000-0000-4000-8000-0000000000d2' and kind = 'entry';
select is(public.unit_ready_due_v1('ee700000-0000-4000-8000-0000000000c1', '2028-03-10 14:05+08'), extract(epoch from '2028-03-10 14:00+08'::timestamptz)::bigint, 'not in, not ready: the reminder is due');
select pg_temp.ev('entry', '2028-03-10 13:40+08');
select is(public.unit_ready_due_v1('ee700000-0000-4000-8000-0000000000c1', '2028-03-10 14:05+08'), null, 'in by the door code: no reminder');
delete from public.door_code_events where door_code_id = 'ee700000-0000-4000-8000-0000000000d2' and kind = 'entry';
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at) values
  ('ee700000-0000-4000-8000-0000000000c1', public.s137_stay_key_v1('zz-ds-2@test.invalid'), 'checked_in', 'stay', 'done', 'ee700000-0000-4000-8000-0000000000a1', '2028-03-10 14:30+08');
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08')->>'guest_in', 'true', 'the Check-in mark alone also counts');
delete from public.staff_stay_marks where property_id = 'ee700000-0000-4000-8000-0000000000c1';
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 15:00+08')->>'guest_in', 'false', 'and Undo takes it back');
-- the morning of a turnover: the guest before is still inside, so nothing about the next one
select ok(not pg_temp.st('cleaner', 'guest', '2028-03-10 10:00+08') ? 'guest_in', 'turnover morning: "not in yet" is not sent while the guest before is inside');
select ok(not pg_temp.st('cleaner', 'empty', '2028-03-10 13:00+08') ? 'guest_in', 'or before the check-in time');
select ok(not pg_temp.st('cleaner', 'guest', '2028-03-10 15:00+08') ? 'guest_in', 'or when the guest before is late and the sensors still see a stay');
update public.unit_status set status = status || '{"mode": "unsure", "guest": true}'::jsonb where property_id = 'ee700000-0000-4000-8000-0000000000c1';
select ok(not public.unit_status_at_v1('ee700000-0000-4000-8000-0000000000c1', 'cleaner', '2028-03-10 15:00+08') ? 'guest_in', 'or when Home Assistant is not sure and still counts a guest');
-- staff used the guest's code with no Test tap: Undo check-in
select pg_temp.ev('entry', '2028-03-10 13:20+08');
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 13:30+08') #>> '{taps,not_guest}', 'true', 'in by the door code only: the cleaner can undo it');
select is(pg_temp.st('owner', 'ready', '2028-03-10 13:30+08') -> 'taps', '{"way": false, "not_guest": true}'::jsonb, 'and the owner');
select is(pg_temp.st('cleaner', 'guest', '2028-03-10 14:10+08') #>> '{taps,not_guest}', 'true', 'also after the check-in time, when Home Assistant says guest from the calendar alone');
select is(pg_temp.st('owner', 'guest', '2028-03-10 14:10+08') #>> '{taps,not_guest}', 'true', 'and the owner then');
select ok(not pg_temp.st('cleaner', 'guest', '2028-03-10 14:10+08', '30 seconds', '2028-03-10 14:05+08') ? 'taps', 'not the cleaner when the sensors saw the check-in');
select is(pg_temp.st('cleaner', 'guest', '2028-03-10 14:10+08', '30 seconds', '2028-03-10 14:05+08')->>'guest_in', 'true', 'then the guest is in');
select ok(not pg_temp.st('cleaner', 'unsure', '2028-03-10 14:20+08', '30 seconds', '2028-03-10 14:05+08') ? 'taps', 'or saw it before they got unsure');
insert into public.unit_taps(property_id, kind, at) values ('ee700000-0000-4000-8000-0000000000c1', 'not_guest', '2028-03-10 13:31+08');
select is(pg_temp.st('cleaner', 'ready', '2028-03-10 14:10+08')->>'guest_in', 'false', 'after the tap: not in');
select ok(not pg_temp.st('cleaner', 'ready', '2028-03-10 14:10+08') ? 'taps', 'and the button is gone');
select pg_temp.ev('entry', '2028-03-10 14:20+08');
select is(pg_temp.st('owner', 'ready', '2028-03-10 14:30+08')->>'in_at', pg_temp.ep('2028-03-10 14:20+08'), 'the next use of the code is the guest');
update public.unit_taps set undone_at = '2028-03-10 14:25+08' where property_id = 'ee700000-0000-4000-8000-0000000000c1';
select is(pg_temp.st('owner', 'ready', '2028-03-10 14:30+08')->>'in_at', pg_temp.ep('2028-03-10 13:20+08'), 'a tap taken back does not count');
delete from public.door_code_events where door_code_id = 'ee700000-0000-4000-8000-0000000000d2' and kind = 'entry';
select ok(position('taps,not_guest' in pg_get_functiondef('public.unit_tap_v1(text,bigint)'::regprocedure)) > 0, 'the tap of a cleaner is allowed only when the card offers it');

select ok(position('unit_guest_in_v1' in pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure)) > 0, 'the server pass reads the lock records until the guest is seen');

-- 2. own tasks
create function pg_temp.who(n int) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', 'ee700000-0000-4000-8000-0000000000a' || n, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true),
         set_config('role', 'authenticated', true) $$;
create function pg_temp.save(p_id uuid, p_title text, p_key text default null, p_note text default null) returns jsonb language sql as $$
  select public.task_own_save_v1('ee700000-0000-4000-8000-0000000000c1', p_id, p_title, null, p_note, p_key) $$;
create function pg_temp.task(p_title text) returns jsonb language sql as $$
  select t from jsonb_array_elements(public.tasks_list_v1('ee700000-0000-4000-8000-0000000000c1', true)->'tasks') t where t->>'title' = p_title $$;
select ok(has_function_privilege('authenticated', 'public.task_own_save_v1(uuid,uuid,text,timestamptz,text,text)', 'execute') and not has_function_privilege('anon', 'public.task_own_save_v1(uuid,uuid,text,timestamptz,text,text)', 'execute')
      and has_function_privilege('authenticated', 'public.task_own_delete_v1(uuid,uuid,boolean)', 'execute') and not has_function_privilege('anon', 'public.task_own_delete_v1(uuid,uuid,boolean)', 'execute')
      and not has_function_privilege('authenticated', 'public.unit_guest_in_v1(uuid,text,timestamptz,timestamptz)', 'execute'), 'signed-in people only; the check-in helper is internal');
insert into public.follow_up_tasks(id, property_id, purpose, title, assignee_user_id, status, source_kind, created_by) values
  ('ee700000-0000-4000-8000-0000000000f1', 'ee700000-0000-4000-8000-0000000000c1', 'other', 'From the owner', 'ee700000-0000-4000-8000-0000000000a2', 'open', 'manual', 'ee700000-0000-4000-8000-0000000000a1');
select pg_temp.who(2);
select ok((pg_temp.save(null, ' Buy soap P120 ', 'zz-own-key-0000001')->>'ok')::boolean, 'a cleaner adds a task');
select is(pg_temp.save(null, 'Buy soap P120', 'zz-own-key-0000001')->>'id', pg_temp.task('Buy soap P120')->>'id', 'the same send twice: one task');
select ok(pg_temp.task('Buy soap P120') @> '{"own": true, "mine": true, "status": "open"}', 'it is their own, for them, with the text as typed');
select ok(pg_temp.task('From the owner') @> '{"own": false, "mine": true}', 'the owner''s task is not');
select lives_ok($$select pg_temp.save((pg_temp.task('Buy soap P120')->>'id')::uuid, 'Buy soap and bags', null, 'two packs')$$, 'they change their own');
select is(pg_temp.task('Buy soap and bags')->>'detail', 'two packs', 'title and note are changed');
select throws_ok($$select pg_temp.save('ee700000-0000-4000-8000-0000000000f1', 'Changed by staff')$$, 'P0002', null, 'they cannot change the owner''s task');
select throws_ok($$select public.task_own_delete_v1('ee700000-0000-4000-8000-0000000000c1', 'ee700000-0000-4000-8000-0000000000f1')$$, 'P0002', null, 'or delete it');
select lives_ok($$select public.task_set_done_v1('ee700000-0000-4000-8000-0000000000c1', 'follow_up_tasks', 'ee700000-0000-4000-8000-0000000000f1', true)$$, 'but they mark it done');
select throws_ok($$select pg_temp.save(null, 'ab', 'zz-own-key-0000002')$$, '22023', null, 'a title of 2 characters is refused');
select set_config('ds.id', pg_temp.task('Buy soap and bags')->>'id', true);
select pg_temp.who(3);
select throws_ok($$select pg_temp.save(current_setting('ds.id')::uuid, 'Taken over')$$, 'P0002', null, 'another cleaner cannot change it');
select throws_ok($$select public.task_own_delete_v1('ee700000-0000-4000-8000-0000000000c1', current_setting('ds.id')::uuid)$$, 'P0002', null, 'or delete it');
select pg_temp.who(4);
select throws_ok($$select pg_temp.save(null, 'No access here', 'zz-own-key-0000003')$$, '42501', null, 'no access to the house: refused');
select pg_temp.who(2);
select public.task_own_delete_v1('ee700000-0000-4000-8000-0000000000c1', current_setting('ds.id')::uuid);
select is(pg_temp.task('Buy soap and bags'), null, 'deleted: off the list');
select public.task_own_delete_v1('ee700000-0000-4000-8000-0000000000c1', current_setting('ds.id')::uuid, true);
select is(pg_temp.task('Buy soap and bags')->>'status', 'open', 'Undo puts it back');
select pg_temp.who(1);
select ok(pg_temp.task('Buy soap and bags') @> '{"own": false}', 'the owner sees the task of the staff, not as their own');
reset role;
update public.follow_up_tasks set status = 'cancelled', updated_at = now() - interval '10 minutes' where id = current_setting('ds.id')::uuid;
select pg_temp.who(2);
select throws_ok($$select public.task_own_delete_v1('ee700000-0000-4000-8000-0000000000c1', current_setting('ds.id')::uuid, true)$$, 'P0002', null, 'a task that somebody cancelled before does not come back with Undo');
reset role;

-- 3. the tap itself: a stay that starts at this minute, and the guest's code used by staff
insert into public.unit_link(property_id, key_sha256) values ('ee700000-0000-4000-8000-0000000000c1', repeat('d', 64)) on conflict do nothing;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, checkin_time, guest_name) values
  ('ee700000-0000-4000-8000-0000000000c1', 'zz-ds-3@test.invalid', 'airbnb', 'confirmed', public.manila_today(), public.manila_today() + 2, date_trunc('minute', now() at time zone 'Asia/Manila')::time, 'Wen Three');
insert into public.door_codes(id, property_id, stay_uid, code, kind, generated_from, valid_from, valid_to, lock_status) values
  ('ee700000-0000-4000-8000-0000000000d3', 'ee700000-0000-4000-8000-0000000000c1', 'zz-ds-3@test.invalid', '0000', 'generated', 'random', now() - interval '1 hour', now() + interval '2 days', 'on_lock');
insert into public.door_code_events(door_code_id, at, kind, detail) values ('ee700000-0000-4000-8000-0000000000d3', now(), 'entry', '{}'::jsonb);
select is(pg_temp.st('cleaner', 'guest', now(), '30 seconds', now())->>'state', 'occupied', 'the sensors saw the check-in');
select pg_temp.who(2);
select is(public.unit_tap_v1('not_guest')->>'reason', 'not_authorized', 'then the cleaner cannot undo the check-in');
reset role;
select is(pg_temp.st('cleaner', 'ready', now())->>'guest_in', 'true', 'only the door code says it');
select pg_temp.who(2);
select ok((public.unit_tap_v1('not_guest')->>'ok')::boolean, 'then the cleaner can');
select is(public.unit_status_v1()->>'guest_in', 'false', 'and the cards wait for the guest again');
select is(public.unit_tap_v1('not_guest')->>'reason', 'not_authorized', 'a second tap has nothing to undo');
reset role;
select * from finish();
rollback;
