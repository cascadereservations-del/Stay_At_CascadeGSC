-- unit_in_at_20270213: the check-in of the first day, for owner and admin only. MADE-UP property and stays only. Inside begin/rollback.
begin;
select plan(14);
insert into public.properties(id, name, is_active) values ('ee500000-0000-4000-8000-0000000000c1', 'Synthetic In', true);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee500000-0000-4000-8000-0000000000c1', 'zz-ia-1@test.invalid', 'airbnb', 'confirmed', '2028-03-08', '2028-03-10', 'Zed One'),
  ('ee500000-0000-4000-8000-0000000000c1', 'zz-ia-2@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Yan Two');
create function pg_temp.ia(p_role text, p_mode text, p_in timestamptz, p_now timestamptz, p_age interval default '30 seconds', p_net text default 'ok') returns jsonb language plpgsql as $f$ begin
  insert into public.unit_status(property_id, at, status) values ('ee500000-0000-4000-8000-0000000000c1', p_now - p_age, jsonb_build_object('mode', p_mode, 'guest', p_mode = 'guest', 'net', jsonb_build_object('s', p_net, 'at', 0),
    'in_at', coalesce(extract(epoch from p_in)::bigint, 0), 'doors', '{}'::jsonb)) on conflict (property_id) do update set at = excluded.at, status = excluded.status;
  return public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000c1', p_role, p_now); end $f$;
select is((pg_temp.ia('owner', 'guest', '2028-03-10 15:42+08', '2028-03-10 16:00+08')->>'in_at')::bigint, extract(epoch from '2028-03-10 15:42+08'::timestamptz)::bigint, 'first day, check-in seen: its time');
select is((pg_temp.ia('admin', 'guest', '2028-03-10 13:10+08', '2028-03-10 14:30+08')->>'in_at')::bigint, extract(epoch from '2028-03-10 13:10+08'::timestamptz)::bigint, 'an early guest, after the check-in time');
select is(pg_temp.ia('owner', 'ready', '2028-03-08 15:00+08', '2028-03-10 14:30+08')->>'in_at', '0', 'the room is ready and waits: 0');
select is(pg_temp.ia('owner', 'guest', '2028-03-08 15:00+08', '2028-03-10 14:30+08')->>'in_at', null, 'only the check-in of the guest before is on record: not known, never 0');
select is(pg_temp.ia('owner', 'unsure', null, '2028-03-10 14:30+08')->>'in_at', null, 'the sensors cannot say it: not known');
select is(pg_temp.ia('owner', 'ready', null, '2028-03-10 14:30+08', '6 minutes')->>'in_at', null, 'an old report: not known');
select is(pg_temp.ia('owner', 'guest', '2028-03-10 15:42+08', '2028-03-11 10:00+08')->>'in_at', null, 'the second day: not sent');
select is(pg_temp.ia('owner', 'ready', null, '2028-03-10 13:00+08')->>'in_at', null, 'before the check-in time the calendar names the stay before: not sent');
select ok(not pg_temp.ia('cleaner', 'guest', '2028-03-10 15:42+08', '2028-03-10 16:00+08') ? 'in_at' and not pg_temp.ia('cleaner', 'ready', null, '2028-03-10 16:00+08') ? 'in_at', 'the cleaner never gets it');
select ok(pg_temp.ia('owner', 'ready', null, '2028-03-10 14:30+08') @> '{"state": "ready", "stay": false}', 'the state is as before');
select ok(not has_function_privilege('anon', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute'), 'no client can run it');
update public.unit_status set at = '2028-03-10 16:00+08', status = jsonb_build_object('mode', 'guest', 'net', '{"s":"ok"}'::jsonb, 'in_at', 1836286920.500000) where property_id = 'ee500000-0000-4000-8000-0000000000c1';
select is(public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000c1', 'owner', '2028-03-10 16:00+08')->>'in_at', '1836286920', 'a time with decimals');
update public.unit_status set status = status || '{"in_at": "unknown"}' where property_id = 'ee500000-0000-4000-8000-0000000000c1';
select is(public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000c1', 'owner', '2028-03-10 16:00+08')->>'in_at', null, 'a word in place of a time: not known, and the answer still comes');
update public.unit_status set status = status || '{"mode": "ready", "arriving": true}' where property_id = 'ee500000-0000-4000-8000-0000000000c1';
select is(public.unit_status_at_v1('ee500000-0000-4000-8000-0000000000c1', 'owner', '2028-03-10 16:00+08')->>'in_at', null, 'somebody can be inside (arriving): not known, never 0');
select * from finish();
rollback;
