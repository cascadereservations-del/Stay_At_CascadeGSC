-- door_code_end_20270220 (owner, 28 Dec 2026): a guest's code starts when the room is ready, from 00:00 of the arrival day at the earliest, and stops at the
-- check-out, also when it was used just before; the lock is cleaned of it 12 hours later. MADE-UP property, stays and codes only. Inside begin/rollback.
begin;
select plan(12);
create function pg_temp.mnl(d integer, t time) returns timestamptz language sql stable as $$ select ((public.manila_today() + d) + t) at time zone 'Asia/Manila' $$;
create function pg_temp.dc(u text) returns public.door_codes language sql as $$ select * from public.door_codes where stay_uid = u order by removed_at nulls first, set_at desc limit 1 $$;
create function pg_temp.job(j jsonb, u text) returns text language sql as $$
  select string_agg(x ->> 'op', ',') from jsonb_array_elements(j -> 'jobs') x where x ->> 'id' = (select id::text from public.door_codes where stay_uid = u order by set_at desc limit 1) $$;
insert into public.properties(id, name, is_active) values ('dc500000-0000-4000-8000-0000000000e1', 'Synthetic Code End', true);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-a@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 40, public.manila_today() + 42, 'Ca Alpha'),
  ('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-b@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 42, public.manila_today() + 44, 'Cb Bravo'),
  ('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-c@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 50, public.manila_today() + 52, 'Cc Charlie');
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';

select ok(public.door_code_checkout_cap_v1('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-a@test.invalid', pg_temp.mnl(42, '12:00')) is null, 'no hold rule');
select ok(not has_function_privilege('authenticated', 'public.door_code_checkout_cap_v1(uuid,text,timestamptz)', 'execute')
          and not has_function_privilege('anon', 'public.door_code_checkout_cap_v1(uuid,text,timestamptz)', 'execute'), 'the helper stays internal');
select ok((public.door_codes_tick_v1(pg_temp.mnl(39, '09:00')) ->> 'ok')::boolean, 'the pass makes the codes');

-- the end: used 40 minutes before the check-out
update public.door_codes set lock_status = 'on_lock', on_lock_at = now(), ttlock_pwd_id = 940001, last_used_at = pg_temp.mnl(42, '11:20') where stay_uid = 'zz-ce-a@test.invalid';
select ok((public.door_codes_tick_v1(pg_temp.mnl(42, '11:52')) ->> 'ok')::boolean
          and (select co_hold_since is null and valid_to = pg_temp.mnl(42, '12:00') from pg_temp.dc('zz-ce-a@test.invalid')), 'used in the last hour: the end stays at the check-out');
select is((select count(*)::int from public.door_code_nudges where stay_uid = 'zz-ce-a@test.invalid' and reason = 'checkout_recent_use'), 0, 'and no alert about the late use');
select set_config('ce.off', public.door_codes_tick_v1(pg_temp.mnl(42, '12:15'))::text, true);
select ok((select removed_at is null and co_hold_since is null and valid_to = pg_temp.mnl(42, '12:00') from public.door_codes where stay_uid = 'zz-ce-a@test.invalid')
          and pg_temp.job(current_setting('ce.off')::jsonb, 'zz-ce-a@test.invalid') is null, '15 minutes after: the lock keeps the check-out as its end, nothing is made longer');
select set_config('ce.off', public.door_codes_tick_v1(pg_temp.mnl(43, '00:05'))::text, true);
select ok((select removed_reason = 'ended' from public.door_codes where stay_uid = 'zz-ce-a@test.invalid')
          and pg_temp.job(current_setting('ce.off')::jsonb, 'zz-ce-a@test.invalid') = 'delete', '12 hours after: deleted from the lock');
select is((select count(*)::int from public.door_code_nudges where stay_uid = 'zz-ce-a@test.invalid' and reason = 'checkout_recent_use'), 0, 'still no alert after the end');

-- the start: a day with a check-out before it, then a vacant day before
select is((select w.start_why from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-b@test.invalid', pg_temp.mnl(42, '12:20')) w), 'checkin', 'not marked ready: the check-in time');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_at, updated_by) values
  ('dc500000-0000-4000-8000-0000000000e1', (public.manila_today() + 42)::text, 'room_ready', (public.manila_today() + 42)::text, 'ready', pg_temp.mnl(42, '13:10'), gen_random_uuid());
select is((select w.valid_from from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-b@test.invalid', pg_temp.mnl(42, '13:11')) w), pg_temp.mnl(42, '13:00'),
          'marked ready at 1:10 PM: it starts at once (the lock counts in full hours)');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_at, updated_by) values
  ('dc500000-0000-4000-8000-0000000000e1', (public.manila_today() + 44)::text, 'room_ready', (public.manila_today() + 44)::text, 'ready', pg_temp.mnl(44, '15:00'), gen_random_uuid());
select is((select w.valid_from from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-c@test.invalid', pg_temp.mnl(49, '15:00')) w), pg_temp.mnl(50, '00:00'),
          'ready since an earlier day, nobody in before: from the start of the arrival day');
select is((select w.start_why from public.door_code_window_v1('dc500000-0000-4000-8000-0000000000e1', 'zz-ce-c@test.invalid', pg_temp.mnl(49, '15:00')) w), 'checkin_day', 'and it says why');
select * from finish();
rollback;
