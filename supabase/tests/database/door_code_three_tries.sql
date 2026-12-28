-- door_code_three_tries_20270222: an ended code is taken off the lock in 3 tries at most, then owner/admin are told. MADE-UP property, stays and codes. Inside begin/rollback.
begin;
select plan(25);
create function pg_temp.pr() returns uuid language sql immutable as $$ select 'dc600000-0000-4000-8000-0000000000e3'::uuid $$;
create function pg_temp.pass(m int) returns void language sql as $$ select set_config('tt.p', public.door_codes_tick_v1(now() + make_interval(mins => m))::text, true) $$;
create function pg_temp.job(u text) returns jsonb language sql as $$
  select x from jsonb_array_elements(current_setting('tt.p')::jsonb -> 'jobs') x where x ->> 'id' in (select id::text from public.door_codes where stay_uid = 'zz-tt-' || u || '@test.invalid') limit 1 $$;
create function pg_temp.answer(u text, v_op text, v_ok boolean, v_err int default -3003) returns void language sql as $$
  select set_config('tt.r', public.door_codes_report_v1(jsonb_build_object('lock', (select jsonb_agg(jsonb_build_object('id', id, 'op', v_op, 'ok', v_ok, 'errcode', v_err, 'errmsg', 'busy'))
    from public.door_codes where stay_uid = 'zz-tt-' || u || '@test.invalid')))::text, true) $$;
create function pg_temp.told() returns int language sql as $$ select count(*)::int from jsonb_array_elements(current_setting('tt.r')::jsonb -> 'nudges') x where x ->> 'reason' = 'lock_code_still_open' $$;
create function pg_temp.c(u text) returns public.door_codes language sql as $$ select d from public.door_codes d where d.stay_uid = 'zz-tt-' || u || '@test.invalid' $$;
create function pg_temp.need(m int) returns boolean language sql as $$
  select exists (select 1 from jsonb_array_elements(public.door_lock_needs_v1(pg_temp.pr(), now() + make_interval(mins => m))) x where x ->> 'reason' = 'still_open' and x ->> 'pwd_id' = '960001') $$;
insert into public.properties(id, name, is_active) values (pg_temp.pr(), 'Synthetic Three Tries', true);
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
-- three codes that ended 20 minutes ago and still open the door; a: refused each time. b: the third try works. d: the lock was away
insert into public.door_codes(property_id, stay_uid, kind, code, valid_from, valid_to, lock_name, ttlock_pwd_id, lock_status, removed_at, removed_reason)
select pg_temp.pr(), 'zz-tt-' || u || '@test.invalid', 'custom', c, now() - interval '2 days', now() - interval '20 minutes', 'Tia', p, 'pending', now() - interval '5 minutes', 'ended'
from (values ('a', '620001', 960001), ('b', '620002', 960002), ('d', '620004', 960004)) v(u, c, p);
insert into public.door_lock_codes(property_id, pwd_id, name, pwd_type, start_at, end_at, first_seen_at, seen_at, kind, stay_uid, linked_how, linked_at)
select property_id, ttlock_pwd_id, 'Tia', 3, valid_from, now() + interval '1 day', now(), now(), 'guest', stay_uid, 'typed', now() from public.door_codes where property_id = pg_temp.pr();
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, checkout_time, guest_name)
values (pg_temp.pr(), 'zz-tt-a@test.invalid', 'airbnb', 'confirmed', ((now() - interval '20 minutes') at time zone 'Asia/Manila')::date - 2, ((now() - interval '20 minutes') at time zone 'Asia/Manila')::date,
        ((now() - interval '20 minutes') at time zone 'Asia/Manila')::time, 'Tia Tango');

select pg_temp.pass(0);
select is(pg_temp.job('a') ->> 'op', 'delete', 'try 1: delete');
select ok(not pg_temp.need(0), 'the app still tries: no "delete it in TTLock" yet');
update public.door_lock_status set list_tried_at = now(), list_read_at = now() where property_id = pg_temp.pr();
insert into public.door_lock_status(property_id, list_tried_at, list_read_at) values (pg_temp.pr(), now(), now()) on conflict (property_id) do nothing;
select ok(not public.door_lock_list_due_v1(pg_temp.pr(), now()), 'the list was just read');
select pg_temp.answer('a', 'delete', false); select pg_temp.answer('b', 'delete', false);
select is((pg_temp.c('a')).lock_fails, 1::smallint, 'one failed try');
select ok(public.door_lock_list_due_v1(pg_temp.pr(), now()), 'after a failed try the list is read again at once');
select is(pg_temp.told(), 0, 'nobody is told after try 1');
select ok(not exists (select 1 from public.door_code_nudges where property_id = pg_temp.pr() and reason = 'lock_failed'), 'nor with the wrong words "did not reach the lock"');
select pg_temp.pass(5);
select is(pg_temp.job('a'), null, 'not before 15 minutes');
select pg_temp.pass(16);
select is(pg_temp.job('a') ->> 'op', 'delete', 'try 2: delete');
select pg_temp.answer('a', 'delete', false); select pg_temp.answer('b', 'delete', false);
select is(pg_temp.told(), 0, 'nobody is told after try 2');
select pg_temp.pass(32);
select is(pg_temp.job('a') ->> 'op', 'change', 'try 3: an end date instead');
select ok((pg_temp.job('a') ->> 'end_ms')::bigint between (extract(epoch from now() + interval '32 minutes') * 1000)::bigint and (extract(epoch from now() + interval '34 minutes') * 1000)::bigint
          and (pg_temp.job('a') ->> 'start_ms')::bigint < (pg_temp.job('a') ->> 'end_ms')::bigint, 'the end is now');
insert into public.door_codes(property_id, stay_uid, kind, code, valid_from, valid_to, lock_name, lock_status)
values (pg_temp.pr(), 'zz-tt-n@test.invalid', 'custom', '620001', now(), now() + interval '2 days', 'Tia', 'pending');
select ok(not public.door_lock_end_now_v1((pg_temp.c('a')).id), 'the same digits wait for the lock for a new guest: never "end it now"');
delete from public.door_codes where stay_uid = 'zz-tt-n@test.invalid';
select pg_temp.answer('b', 'change', true);
select ok((pg_temp.c('b')).lock_status = 'removed' and (pg_temp.c('b')).code is null and not public.door_lock_opens_v1(pg_temp.pr(), 960002, now() + interval '2 minutes'), 'try 3 worked: the code opens no more');
select pg_temp.answer('a', 'change', false);
select is(pg_temp.told(), 1, 'try 3 failed: owner/admin are told');
select ok(pg_temp.need(35), 'and the list of what needs a person has it');
select pg_temp.pass(60);
select is(pg_temp.job('a'), null, 'no try 4');
select pg_temp.pass(600);
select is(pg_temp.job('a'), null, 'nor later');
-- d: gave up while the lock was away; the lock comes back
update public.door_codes set lock_status = 'failed', lock_fails = 3, lock_tried_at = now() - interval '1 hour' where stay_uid = 'zz-tt-d@test.invalid';
select pg_temp.pass(1);
select is(pg_temp.job('d'), null, 'gave up');
insert into public.door_code_nudges(reason, ref, property_id, claimed_at) values ('lock_back', 'down:zz-tt', pg_temp.pr(), now() - interval '1 minute');
select pg_temp.pass(1);
select is(pg_temp.job('d'), null, 'an alert that waits (night) is claimed again each hour: no new tries from that');
update public.door_code_nudges set sent_at = now() where ref = 'down:zz-tt';
select pg_temp.pass(2);
select is(pg_temp.job('d') ->> 'op', 'delete', 'the lock is back: the tries start again');
select ok(pg_temp.job('a') is null, 'a, tried after that, does not');
-- an admin deleted it by hand: the next list read closes it
do $$ begin perform public.door_lock_reconcile_v1(pg_temp.pr(), '[]'::jsonb, now() + interval '40 minutes'); end $$;
select is((pg_temp.c('a')).lock_status, 'removed', 'deleted by hand in TTLock: closed at the next list read');
select ok(not pg_temp.need(45), 'and the alert ends');
select ok((select bool_and(not has_function_privilege(r, f, 'execute')) from unnest(array['authenticated', 'anon', 'service_role']) r,
  unnest(array['public.door_lock_end_now_v1(uuid)', 'public.door_lock_tries_v1(uuid,bigint,timestamptz,timestamptz)']) f), 'the helpers stay internal');
select * from finish();
rollback;
