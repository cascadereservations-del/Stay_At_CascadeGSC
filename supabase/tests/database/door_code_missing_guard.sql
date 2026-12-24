-- door_code_missing_guard_20270206: a booking that drops off the calendar never takes a guest's door code off the lock by itself.
-- MADE-UP property, people, stays, codes and booking codes only (5307, 6150, 7064, 8172, 2935, 4613 and HMZZTEST01 are invented). Inside begin/rollback.
-- Dates count from today in Manila: A is in the house (in since yesterday), the others arrive in 3 to 6 days, so the 24-hour rule never meets a check-in day.
begin;
select plan(54);

-- 1. Shape and rights
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.oid in (
  'public.staff_door_code_remove_v1(text)'::regprocedure, 'public.staff_door_codes_missing_v1()'::regprocedure, 'public.staff_door_code_v1(text)'::regprocedure,
  'public.door_codes_tick_v1(timestamptz)'::regprocedure, 'public.door_code_missing_facts_v1(uuid,text,timestamptz)'::regprocedure,
  'public.door_code_missing_resolve_v1(uuid,timestamptz)'::regprocedure)), 'security definer with an empty search_path');
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_door_code_remove_v1(text)', 'public.staff_door_codes_missing_v1()', 'public.staff_door_code_v1(text)']) f),
          'Remove, the missing list and the read: signed-in people only');
select ok(has_function_privilege('service_role', 'public.door_codes_tick_v1(timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.door_codes_tick_v1(timestamptz)', 'execute')
          and not has_function_privilege('anon', 'public.door_codes_tick_v1(timestamptz)', 'execute'), 'the pass: the service role only');
select ok((select bool_and(not has_function_privilege(r, f, 'execute')) from unnest(array['authenticated', 'service_role', 'anon']) r,
             unnest(array['public.door_code_missing_facts_v1(uuid,text,timestamptz)', 'public.door_code_missing_ref_v1(uuid,timestamptz)',
                          'public.door_code_missing_resolve_v1(uuid,timestamptz)', 'public.door_code_first_v1(text)']) f), 'the helpers are internal');
select ok((select count(*) = 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name = 'missing_since' and is_nullable = 'YES'),
          'door_codes.missing_since: new, nullable');

-- 2. Fixture: one made-up property, four made-up people, six made-up stays, one made-up Airbnb reservation and its cancellation e-mail
insert into public.properties(id, name, is_active) values ('db500000-0000-4000-8000-0000000000a1', 'Synthetic Missing Guard', true);
insert into auth.users(id) select ('db600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 4) n;
insert into public.staff_access_profiles(user_id, role) values ('db600000-0000-4000-8000-0000000000a1', 'owner'), ('db600000-0000-4000-8000-0000000000a2', 'admin'),
  ('db600000-0000-4000-8000-0000000000a3', 'cleaner'), ('db600000-0000-4000-8000-0000000000a4', 'supplies');
insert into public.staff_property_access(user_id, property_id)
select ('db600000-0000-4000-8000-0000000000a' || n)::uuid, 'db500000-0000-4000-8000-0000000000a1' from generate_series(2, 4) n;
insert into public.airbnb_reservations(id, property_id, confirmation_code, checkin_date, checkout_date)
values ('db800000-0000-4000-8000-0000000000c1', 'db500000-0000-4000-8000-0000000000a1', 'HMZZTEST01', public.manila_today() + 5, public.manila_today() + 7);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, linked_reservation_id)
select 'db500000-0000-4000-8000-0000000000a1', v.uid, v.src, 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.name, v.res
from (values
  ('zz-mg-a@test.invalid', 'airbnb', -1, 2, 'Ma Alpha', null::uuid),                                 -- in the house now
  ('zz-mg-b@test.invalid', 'airbnb',  3, 5, 'Mb Bravo', null),                                       -- arrives in 3 days: the 24-hour rule
  ('zz-mg-c@test.invalid', 'airbnb',  5, 7, 'Mc Charlie', 'db800000-0000-4000-8000-0000000000c1'),   -- Airbnb's cancellation e-mail
  ('zz-mg-d@test.invalid', 'airbnb',  4, 6, 'Md Delta', null),                                       -- never on the lock: Remove
  ('zz-mg-e@test.invalid', 'airbnb',  6, 8, 'Me Echo', null),                                        -- drops off and comes back
  ('direct:db700000-0000-4000-8000-0000000000d1', 'direct', 3, 4, 'Mf Foxtrot', null)              -- direct: removed at once, as before
) v(uid, src, a, b, name, res);

create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.pass(p_at timestamptz) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_tick_v1(p_at); reset role; return v; end $$;
create function pg_temp.dc(u text) returns public.door_codes language sql as $$ select * from public.door_codes where stay_uid = u order by set_at desc limit 1 $$;
-- jobs and alerts of one pass for this suite's codes and stays only
create function pg_temp.jobs(j jsonb, u text) returns text language sql as $$
  select coalesce(string_agg(x ->> 'op', ',' order by x ->> 'op'), '') from jsonb_array_elements(j -> 'jobs') x
   where x ->> 'id' in (select d.id::text from public.door_codes d where d.stay_uid = u) $$;
create function pg_temp.alerts(j jsonb) returns jsonb language sql as $$
  select coalesce(jsonb_agg(x order by x ->> 'stay_uid'), '[]'::jsonb) from jsonb_array_elements(j -> 'nudges') x where x ->> 'stay_uid' like 'zz-mg-%' or x ->> 'stay_uid' like 'direct:db7%' $$;

-- the owner sets the six codes; five go on the lock as if the job had put them there; the lock takes codes (lock_writes on)
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok((select bool_and((public.staff_door_code_set_v1(u, c) ->> 'ok')::boolean) from (values ('zz-mg-a@test.invalid', '5307'), ('zz-mg-b@test.invalid', '6150'),
            ('zz-mg-c@test.invalid', '7064'), ('zz-mg-d@test.invalid', '8172'), ('zz-mg-e@test.invalid', '2935'), ('direct:db700000-0000-4000-8000-0000000000d1', '4613')) v(u, c)),
          'six codes set (one is for a stay already in)');
reset role;
update public.door_codes set lock_status = 'on_lock', on_lock_at = now(), ttlock_pwd_id = 900000 + right(code, 1)::int
 where stay_uid in ('zz-mg-a@test.invalid', 'zz-mg-b@test.invalid', 'zz-mg-c@test.invalid', 'zz-mg-e@test.invalid', 'direct:db700000-0000-4000-8000-0000000000d1') and removed_at is null;
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
select set_config('mg.p0', pg_temp.pass(now())::text, true);
select is(pg_temp.jobs(current_setting('mg.p0')::jsonb, 'zz-mg-d@test.invalid'), 'add', 'all on the calendar: the code never on the lock is added, nothing else');

-- 3. The feed leaves them out (and Airbnb's cancellation e-mail for C has come in)
update public.calendar_events set status = 'cancelled' where property_id = 'db500000-0000-4000-8000-0000000000a1';
insert into public.airbnb_email_events(property_id, gmail_message_id, email_type, email_date, raw_payload)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-mg-mail-1', 'cancellation', now(), '{"cancelled_code": "HMZZTEST01"}');
select set_config('mg.p1', pg_temp.pass(now())::text, true);
select ok((select removed_at is null and missing_since is not null and code = '5307' and lock_status = 'on_lock' from pg_temp.dc('zz-mg-a@test.invalid')),
          'glitch during a stay: the guest in the house keeps the code (missing, on the lock)');
select ok((select removed_at is null and missing_since is not null and code = '6150' from pg_temp.dc('zz-mg-b@test.invalid')), 'glitch before arrival: kept for now');
select ok((select removed_at is null and missing_since is not null and lock_status = 'pending' from pg_temp.dc('zz-mg-d@test.invalid')), 'a code not on the lock yet: kept, still pending');
select ok((select removed_reason = 'cancelled' and missing_since is null from pg_temp.dc('zz-mg-c@test.invalid')),
          'Airbnb''s cancellation e-mail before arrival: removed at once');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-mg-c@test.invalid')).id and e.kind = 'removed'
                    and e.detail = '{"reason": "cancelled", "confirmed_by": "cancellation_email"}'), 'its history says the e-mail confirmed it');
select ok((select removed_reason = 'cancelled' from pg_temp.dc('direct:db700000-0000-4000-8000-0000000000d1')), 'a direct booking cancelled in the app: removed at once, as before');
select is(pg_temp.jobs(current_setting('mg.p1')::jsonb, 'zz-mg-a@test.invalid') || '|' || pg_temp.jobs(current_setting('mg.p1')::jsonb, 'zz-mg-b@test.invalid')
          || '|' || pg_temp.jobs(current_setting('mg.p1')::jsonb, 'zz-mg-e@test.invalid') || '|' || pg_temp.jobs(current_setting('mg.p1')::jsonb, 'zz-mg-d@test.invalid'), '|||',
          'no lock job for a code whose booking is missing (no delete, and no add for the one not on the lock)');
select is(pg_temp.jobs(current_setting('mg.p1')::jsonb, 'zz-mg-c@test.invalid'), 'delete', 'the removed code goes off the lock (delete job)');
select is((select jsonb_agg(x - 'ref' order by x ->> 'stay_uid') from jsonb_array_elements(pg_temp.alerts(current_setting('mg.p1')::jsonb)) x),
          jsonb_build_array(
            jsonb_build_object('reason', 'booking_missing', 'stay_uid', 'zz-mg-a@test.invalid', 'first', 'Ma', 'from', public.manila_today() - 1, 'to', public.manila_today() + 2),
            jsonb_build_object('reason', 'booking_missing', 'stay_uid', 'zz-mg-b@test.invalid', 'first', 'Mb', 'from', public.manila_today() + 3, 'to', public.manila_today() + 5),
            jsonb_build_object('reason', 'booking_missing', 'stay_uid', 'zz-mg-d@test.invalid', 'first', 'Md', 'from', public.manila_today() + 4, 'to', public.manila_today() + 6),
            jsonb_build_object('reason', 'booking_missing', 'stay_uid', 'zz-mg-e@test.invalid', 'first', 'Me', 'from', public.manila_today() + 6, 'to', public.manila_today() + 8)),
          'one booking_missing alert per kept code, with the first name and dates; none for the removed ones');
select ok(pg_temp.alerts(current_setting('mg.p1')::jsonb)::text !~ '5307|6150|8172|2935', 'no alert carries a code');
select ok((select bool_and(x ->> 'ref' = (pg_temp.dc(x ->> 'stay_uid')).id::text || ':' || (extract(epoch from (pg_temp.dc(x ->> 'stay_uid')).missing_since) * 1000)::bigint)
             from jsonb_array_elements(pg_temp.alerts(current_setting('mg.p1')::jsonb)) x), 'each alert names its code and the moment it went missing');
select ok((select count(*) = 4 from public.door_code_events e join public.door_codes d on d.id = e.door_code_id where d.stay_uid like 'zz-mg-%' and e.kind = 'booking_missing'),
          'history: booking_missing on the four kept codes');
select is(jsonb_array_length(pg_temp.alerts(pg_temp.pass(now() + interval '1 minute'))), 0, 'the next pass: no second alert');

-- 4. Reads
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_v1('zz-mg-a@test.invalid') @> '{"ok": true, "code": "5307", "lock_status": "on_lock"}'
          and public.staff_door_code_v1('zz-mg-a@test.invalid') ->> 'missing_since' is not null, 'owner: the stay whose booking is missing still shows its code, with missing_since');
select is(public.staff_door_code_v1('zz-mg-c@test.invalid'), '{"ok": false, "reason": "stay_not_found"}'::jsonb, 'owner: a cancelled stay whose code is gone reads as before');
select set_config('mg.l', public.staff_door_codes_missing_v1()::text, true);
select is((select string_agg(x ->> 'stay_uid', ',' order by x ->> 'checkin_date') from jsonb_array_elements(current_setting('mg.l')::jsonb -> 'stays') x where x ->> 'stay_uid' like 'zz-mg-%'),
          'zz-mg-a@test.invalid,zz-mg-b@test.invalid,zz-mg-d@test.invalid,zz-mg-e@test.invalid', 'the missing list: the four kept codes, by check-in');
select ok((select x @> '{"first": "Ma", "in_house": true, "auto_remove_at": null}' from jsonb_array_elements(current_setting('mg.l')::jsonb -> 'stays') x where x ->> 'stay_uid' = 'zz-mg-a@test.invalid'),
          'the guest in the house: never goes by itself');
select ok((select x @> '{"first": "Mb", "in_house": false}' and (x ->> 'auto_remove_at')::timestamptz = (x ->> 'missing_since')::timestamptz + interval '24 hours'
             from jsonb_array_elements(current_setting('mg.l')::jsonb -> 'stays') x where x ->> 'stay_uid' = 'zz-mg-b@test.invalid'), 'not in yet: goes by itself 24 hours after it went missing');
select ok(current_setting('mg.l')::jsonb::text !~ '5307|6150|8172|2935', 'the list carries no code');
select pg_temp.who('db600000-0000-4000-8000-0000000000a3');
select is(public.staff_door_code_v1('zz-mg-a@test.invalid'), '{"ok": false, "reason": "stay_not_found"}'::jsonb, 'cleaner: as before (no card for a stay off the calendar)');
select is(public.staff_door_codes_missing_v1(), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'cleaner: no missing list');
select is(public.staff_door_code_remove_v1('zz-mg-a@test.invalid'), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'cleaner: no Remove');
select pg_temp.who('db600000-0000-4000-8000-0000000000a4');
select is(public.staff_door_code_remove_v1('zz-mg-a@test.invalid'), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'supplies: no Remove');
reset role;
select ok((select removed_at is null from pg_temp.dc('zz-mg-a@test.invalid')), 'still kept after the refused taps');

-- 5. The booking comes back (the same uid confirmed again)
update public.calendar_events set status = 'confirmed' where uid = 'zz-mg-e@test.invalid';
select set_config('mg.e', (pg_temp.dc('zz-mg-e@test.invalid')).id::text || '|' || public.door_code_missing_ref_v1((pg_temp.dc('zz-mg-e@test.invalid')).id, (pg_temp.dc('zz-mg-e@test.invalid')).missing_since), true);
select set_config('mg.p2', pg_temp.pass(now() + interval '2 minutes')::text, true);
select ok((select id::text = split_part(current_setting('mg.e'), '|', 1) and removed_at is null and missing_since is null and code = '2935' and lock_status = 'on_lock'
             from pg_temp.dc('zz-mg-e@test.invalid')), 'back on the calendar: the same code, never removed, missing cleared');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = split_part(current_setting('mg.e'), '|', 1)::uuid and e.kind = 'booking_back'), 'history: booking_back');
select ok((select claimed_at = '-infinity' and sent_at is null from public.door_code_nudges where reason = 'booking_missing' and ref = split_part(current_setting('mg.e'), '|', 2)),
          'its unsent alert is resolved (never sent or taken again)');
select is(pg_temp.jobs(current_setting('mg.p2')::jsonb, 'zz-mg-e@test.invalid'), '', 'nothing to put back on the lock');
select is((select count(*)::int from public.door_code_nudges n where n.reason = 'booking_missing' and n.claimed_at > '-infinity' and n.sent_at is null
             and n.claimed_at <= now() + interval '2 hours' - interval '1 hour' and n.stay_uid = 'zz-mg-e@test.invalid'), 0, 'and it is not among the alerts taken again later');

-- 6. Remove (owner/admin)
select pg_temp.who('db600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select is(public.staff_door_code_remove_v1('zz-mg-e@test.invalid'), '{"ok": false, "reason": "not_missing"}'::jsonb, 'admin: a booking on the calendar: not_missing (Change the code covers it)');
select is(public.staff_door_code_remove_v1('zz-mg-c@test.invalid'), '{"ok": false, "reason": "no_code"}'::jsonb, 'admin: a code already removed: no_code');
select is(public.staff_door_code_remove_v1('zz-mg-nobody@test.invalid'), '{"ok": false, "reason": "stay_not_found"}'::jsonb, 'admin: an unknown stay: stay_not_found');
select is(public.staff_door_code_remove_v1('zz-mg-d@test.invalid'), '{"ok": true, "on_lock": false, "lock_delete": false}'::jsonb, 'admin: Remove on a code never on the lock');
reset role;
select ok((select removed_reason = 'cancelled' and lock_status = 'removed' and code is null from pg_temp.dc('zz-mg-d@test.invalid')), 'removed and wiped at once');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-mg-d@test.invalid')).id and e.kind = 'removed'
                    and e.by_user = 'db600000-0000-4000-8000-0000000000a2' and e.detail = '{"reason": "cancelled", "confirmed_by": "tap"}'), 'history: removed by the admin''s tap');
select ok((select claimed_at = '-infinity' from public.door_code_nudges where reason = 'booking_missing' and stay_uid = 'zz-mg-d@test.invalid'), 'its alert is resolved');

-- 7. The 24-hour rule: before arrival only
select set_config('mg.p3', pg_temp.pass(now() + interval '23 hours')::text, true);
select ok((select removed_at is null from pg_temp.dc('zz-mg-b@test.invalid')), 'before arrival, 23 hours missing: still kept');
select set_config('mg.p4', pg_temp.pass(now() + interval '25 hours')::text, true);
select ok((select removed_reason = 'cancelled' from pg_temp.dc('zz-mg-b@test.invalid')), 'before arrival, missing for a day: removed');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-mg-b@test.invalid')).id and e.kind = 'removed'
                    and e.detail = '{"reason": "cancelled", "confirmed_by": "missing_24h"}'), 'history: confirmed by a day gone');
select is(pg_temp.jobs(current_setting('mg.p4')::jsonb, 'zz-mg-b@test.invalid'), 'delete', 'and only now it goes off the lock (delete job)');
select ok((select removed_at is null and code = '5307' from pg_temp.dc('zz-mg-a@test.invalid')) and pg_temp.jobs(current_setting('mg.p4')::jsonb, 'zz-mg-a@test.invalid') = '',
          'the guest in the house, missing for a day: still kept, no delete job');

-- 8. The tap during a stay
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_remove_v1('zz-mg-a@test.invalid'), '{"ok": true, "on_lock": true, "lock_delete": true}'::jsonb, 'owner: Remove during the stay (on the lock: the job deletes it)');
reset role;
select ok((select removed_reason = 'cancelled' and code = '5307' and lock_status = 'on_lock' from pg_temp.dc('zz-mg-a@test.invalid')),
          'removed; the digits stay until the lock confirms the delete, as for any code on the lock');
select is(pg_temp.jobs(pg_temp.pass(now() + interval '26 hours'), 'zz-mg-a@test.invalid'), 'delete', 'the next pass: delete job');

-- 9. Gone for good, then back: a new episode gets its own alert
update public.calendar_events set status = 'confirmed' where uid = 'zz-mg-e@test.invalid';
update public.calendar_events set status = 'cancelled' where uid = 'zz-mg-e@test.invalid';
select is(jsonb_array_length(pg_temp.alerts(pg_temp.pass(now() + interval '27 hours'))), 1, 'dropping off again later: one new alert');

-- 10. The feature switch
update public.app_settings set value = value || '{"enabled": false}'::jsonb where key = 'door_codes';
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_codes_missing_v1() ->> 'reason', 'off', 'off: no missing list');
select is(public.staff_door_code_remove_v1('zz-mg-e@test.invalid') ->> 'reason', 'off', 'off: no Remove');
reset role;

select * from finish();
rollback;
