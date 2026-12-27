-- checkout_day_zones_20270219: the zone plan for the cleaner on the check-out day, and its push. MADE-UP property and stays only. Inside begin/rollback.
begin;
select plan(24);
insert into public.properties(id, name, is_active) values ('ee800000-0000-4000-8000-0000000000c1', 'Synthetic Zones Out', true);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee800000-0000-4000-8000-0000000000c1', 'zz-cz-1@test.invalid', 'airbnb', 'confirmed', '2028-03-08', '2028-03-10', 'Zed One'),
  ('ee800000-0000-4000-8000-0000000000c1', 'zz-cz-2@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Yan Two');
create function pg_temp.st(p_role text, p_now timestamptz, p_more jsonb default '{}', p_age interval default '30 seconds') returns jsonb language plpgsql as $f$ begin
  insert into public.unit_status(property_id, at, status) values ('ee800000-0000-4000-8000-0000000000c1', p_now - p_age,
    '{"mode": "guest", "guest": true, "net": {"s": "ok", "at": 0}, "in_at": 0, "doors": {"main": {"s": "off", "at": 5}}, "zone_since": {"1": 5}, "stay_zones": {"1": "on", "2": "off", "3": "off", "4": "off"}}'::jsonb || p_more)
    on conflict (property_id) do update set at = excluded.at, status = excluded.status;
  return public.unit_status_at_v1('ee800000-0000-4000-8000-0000000000c1', p_role, p_now); end $f$;
create function pg_temp.due(p_now timestamptz, p_more jsonb default '{}') returns bigint language plpgsql as $f$ begin
  perform pg_temp.st('cleaner', p_now, p_more); return public.unit_zones_due_v1('ee800000-0000-4000-8000-0000000000c1', p_now); end $f$;

select ok(not pg_temp.st('cleaner', '2028-03-09 23:59+08') ? 'zones', 'one minute before the check-out day: no plan');
select is(pg_temp.st('cleaner', '2028-03-10 00:00+08')->'zones', '{"1": "on", "2": "off", "3": "off", "4": "off"}'::jsonb, 'from midnight of the check-out day: the plan');
select ok(pg_temp.st('cleaner', '2028-03-10 09:00+08') @> '{"state": "occupied", "stay": true}', 'and it still says occupied');
select ok(not pg_temp.st('cleaner', '2028-03-10 09:00+08') ?| array['zone_since', 'since', 'doors', 'lux', 'stay_zones', 'name', 'in_at'], 'no times, doors, light or name');
select ok(pg_temp.st('cleaner', '2028-03-10 12:30+08', '{"mode": "checkout_check"}') ? 'zones', 'a late guest is still inside: the plan stays');
select ok(not pg_temp.st('cleaner', '2028-03-10 14:01+08') ? 'zones', 'the stay of the next guest has started: no plan');
select ok(not pg_temp.st('cleaner', '2028-03-10 13:00+08', jsonb_build_object('early', true, 'in_at', extract(epoch from '2028-03-10 12:50+08'::timestamptz)::bigint)) ? 'zones', 'the next guest came early: no plan');
select ok(not pg_temp.st('cleaner', '2028-03-11 09:00+08') ? 'zones', 'a middle day: no plan');
select ok(not pg_temp.st('finance', '2028-03-10 09:00+08') ? 'zones', 'no other role gets it');
select ok(pg_temp.st('owner', '2028-03-09 09:00+08') ? 'zones', 'the owner: every day, as before');
select ok(not pg_temp.st('cleaner', '2028-03-10 09:00+08', '{}', '6 minutes') ? 'zones', 'an old report: no plan');
select ok(not pg_temp.st('cleaner', '2028-03-10 09:00+08', '{"net": {"s": "offline", "at": 0}}') ? 'zones', 'no signal: no plan');
select ok(not pg_temp.st('cleaner', '2028-03-10 09:00+08', '{"stay_zones": null}') ? 'zones', 'Home Assistant sends no plan: none');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at) values
  ('ee800000-0000-4000-8000-0000000000c1', public.s137_stay_key_v1('zz-cz-2@test.invalid'), 'checked_in', 'stay', 'done', gen_random_uuid(), '2028-03-10 12:40+08');
select ok(not pg_temp.st('cleaner', '2028-03-10 13:00+08') ? 'zones', 'the next guest is marked as checked in: no plan');
delete from public.staff_stay_marks where property_id = 'ee800000-0000-4000-8000-0000000000c1';

select is(pg_temp.due('2028-03-10 05:59+08'), null, 'the push: not before 6 am');
select is(pg_temp.due('2028-03-10 06:00+08'), extract(epoch from '2028-03-10 06:00+08'::timestamptz)::bigint, 'due at 6 am on the check-out day');
select is(pg_temp.due('2028-03-10 06:14+08'), extract(epoch from '2028-03-10 06:00+08'::timestamptz)::bigint, 'the same moment for 15 minutes');
select is(pg_temp.due('2028-03-10 06:15+08'), null, 'then quiet');
select is(pg_temp.due('2028-03-09 06:05+08'), null, 'not on another day of the stay');
select is(pg_temp.due('2028-03-10 06:05+08', '{"stay_zones": null}'), null, 'no plan to see: no push');
select is(pg_temp.due('2028-03-10 06:05+08', '{"mode": "empty", "guest": false, "zones": {"1": "off"}}'), null, 'the guest has left already: no push about it');
select ok(position('unit_zones_due_v1' in pg_get_functiondef('public.unit_ready_push_v1(timestamptz)'::regprocedure)) > 0 and position('''kind'', r.kind' in pg_get_functiondef('public.unit_ready_push_v1(timestamptz)'::regprocedure)) > 0, 'the push job posts both kinds');
select ok(not has_function_privilege('anon', 'public.unit_zones_due_v1(uuid,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_zones_due_v1(uuid,timestamptz)', 'execute'), 'no client can run the due rule');
select ok(not has_function_privilege('anon', 'public.unit_ready_push_v1(timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_ready_push_v1(timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute'), 'the patched functions stay closed');
select * from finish();
rollback;
