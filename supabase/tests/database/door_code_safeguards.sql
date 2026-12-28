-- door_code_safeguards_20270206: no door code leaves without an owner/admin (missing, cancelled, changed), late check-out, evidence, alerts that repeat.
-- MADE-UP property, people, stays, codes and booking codes only (5307, 6150, 7064, 8172, 2935, 4613, 3826, 5719, 6482, 7153, 5162, 8394, 6247, 4718, 2846,
-- HMZZTEST01 and HMZZTEST02 are invented). Inside begin/rollback. Dates count from today in Manila; passes far ahead run inside savepoints.
begin;
select plan(210);

-- 1. Shape and rights
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.oid in (
  'public.staff_door_code_remove_v1(text)'::regprocedure, 'public.staff_door_codes_missing_v1()'::regprocedure, 'public.staff_door_code_v1(text)'::regprocedure,
  'public.staff_door_code_keep_v1(text)'::regprocedure, 'public.staff_door_code_hold_answer_v1(text,boolean)'::regprocedure,
  'public.staff_door_code_late_v1(text,integer)'::regprocedure, 'public.door_codes_tick_v1(timestamptz)'::regprocedure,
  'public.door_codes_report_v3(jsonb)'::regprocedure, 'public.home_presence_report_v1(uuid,boolean,timestamptz,text)'::regprocedure,
  'public.door_code_missing_facts_v1(uuid,text,timestamptz)'::regprocedure, 'public.door_code_evidence_v1(uuid,timestamptz)'::regprocedure)),
  'security definer with an empty search_path');
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_door_code_remove_v1(text)', 'public.staff_door_codes_missing_v1()', 'public.staff_door_code_v1(text)',
                               'public.staff_door_code_keep_v1(text)', 'public.staff_door_code_hold_answer_v1(text,boolean)', 'public.staff_door_code_late_v1(text,integer)']) f),
          'the staff taps and reads: signed-in people only');
select ok((select bool_and(has_function_privilege('service_role', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
             from unnest(array['public.door_codes_tick_v1(timestamptz)', 'public.door_codes_report_v3(jsonb)', 'public.home_presence_report_v1(uuid,boolean,timestamptz,text)']) f),
          'the pass, the report and the sensor: the service role only');
select ok((select bool_and(not has_function_privilege(r, f, 'execute')) from unnest(array['authenticated', 'service_role', 'anon']) r,
             unnest(array['public.door_code_missing_facts_v1(uuid,text,timestamptz)', 'public.door_code_missing_ref_v1(uuid,timestamptz)',
                          'public.door_code_missing_resolve_v1(uuid,timestamptz)', 'public.door_code_first_v1(text)', 'public.door_code_repeat_v1(text,uuid,timestamptz,uuid,text,timestamptz)',
                          'public.door_code_guest_in_v1(uuid,text)', 'public.home_presence_state_v1(uuid,timestamptz)', 'public.door_code_evidence_v1(uuid,timestamptz)',
                          'public.door_code_missing_info_v1(uuid,timestamptz)', 'public.door_code_hold_info_v1(uuid,timestamptz)', 'public.door_code_new_uid_v1(uuid,text)',
                          'public.door_code_late_info_v1(uuid,text,timestamptz)', 'public.door_code_checkout_cap_v1(uuid,text,timestamptz)',
                          'public.door_code_kept_covers_v1(uuid,text)', 'public.door_code_checkout_over_v1(uuid,text,timestamptz,timestamptz,timestamptz,timestamptz)',
                          'public.door_code_checkout_end_v1(uuid,jsonb,timestamptz)']) f), 'the helpers are internal');
select ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and column_name in ('co_answer_at', 'co_answer_by')),
          '6-hour rule: no Keep columns for a held check-out (it ends by itself or by Remove code)');
select ok((select count(*) = 12 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and is_nullable = 'YES'
             and column_name in ('missing_since', 'missing_answer_at', 'missing_answer_by', 'hold_from', 'hold_to', 'hold_since', 'hold_answer_at', 'hold_answer_by',
                                 'hand_start', 'last_used_at', 'lock_end_was', 'ext_since')), 'door_codes: twelve new nullable columns');
select ok((select relrowsecurity from pg_class where oid = 'public.home_presence'::regclass)
          and not has_table_privilege('authenticated', 'public.home_presence', 'select') and not has_table_privilege('anon', 'public.home_presence', 'select')
          and not has_table_privilege('service_role', 'public.home_presence', 'insert'), 'home_presence: RLS on, no table rights (written only by its function)');

-- 2. Fixture
create function pg_temp.mnl(d integer, t time) returns timestamptz language sql stable as $$ select ((public.manila_today() + d) + t) at time zone 'Asia/Manila' $$;
insert into public.properties(id, name, is_active) values ('db500000-0000-4000-8000-0000000000a1', 'Synthetic Safeguards', true);
insert into auth.users(id) select ('db600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 4) n;
insert into public.staff_access_profiles(user_id, role) values ('db600000-0000-4000-8000-0000000000a1', 'owner'), ('db600000-0000-4000-8000-0000000000a2', 'admin'),
  ('db600000-0000-4000-8000-0000000000a3', 'cleaner'), ('db600000-0000-4000-8000-0000000000a4', 'supplies');
insert into public.staff_property_access(user_id, property_id)
select ('db600000-0000-4000-8000-0000000000a' || n)::uuid, 'db500000-0000-4000-8000-0000000000a1' from generate_series(2, 4) n;
insert into public.airbnb_reservations(id, property_id, confirmation_code, checkin_date, checkout_date) values
  ('db800000-0000-4000-8000-0000000000c1', 'db500000-0000-4000-8000-0000000000a1', 'HMZZTEST01', public.manila_today() + 5, public.manila_today() + 7),
  ('db800000-0000-4000-8000-0000000000c2', 'db500000-0000-4000-8000-0000000000a1', 'HMZZTEST02', public.manila_today() + 15, public.manila_today() + 17);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, checkin_time, guest_name, linked_reservation_id)
select 'db500000-0000-4000-8000-0000000000a1', v.uid, v.src, 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.cit, v.name, v.res
from (values
  ('zz-sg-a@test.invalid', 'airbnb', -1, 2, null::time, 'Sa Alpha', null::uuid),                     -- in the house: drops off the calendar
  ('zz-sg-b@test.invalid', 'airbnb',  3, 5, null, 'Sb Bravo', null),                                 -- arrives in 3 days: drops off
  ('zz-sg-c@test.invalid', 'airbnb',  5, 7, null, 'Sc Charlie', 'db800000-0000-4000-8000-0000000000c1'), -- Airbnb's cancellation e-mail
  ('zz-sg-d@test.invalid', 'airbnb',  4, 6, null, 'Sd Delta', null),                                 -- never on the lock: Remove
  ('zz-sg-e@test.invalid', 'airbnb',  6, 8, null, 'Se Echo', null),                                  -- drops off and comes back
  ('direct:db700000-0000-4000-8000-0000000000d1', 'direct', 3, 4, null, 'Sf Foxtrot', null),       -- direct, cancelled in the app
  ('zz-sg-g@test.invalid', 'airbnb', -1, 2, null, 'Sg Golf', null),                                  -- in the house: check-out moved earlier
  ('zz-sg-h@test.invalid', 'airbnb', -2, 1, null, 'Sh Hotel', null),                                 -- in the house: late check-out
  ('zz-sg-i@test.invalid', 'airbnb',  1, 3, time '13:30', 'Si India', null),                         -- arrives the day H leaves, at 1:30 PM
  ('zz-sg-k@test.invalid', 'airbnb', -1, 3, null, 'Sk Kilo', null),                                  -- in the house: check-in moved later
  ('zz-sg-l@test.invalid', 'airbnb', 10, 12, null, 'Sl Lima', null),                                 -- not started: dates follow
  ('zz-sg-m@test.invalid', 'airbnb', 12, 14, null, 'Sm Mike', null),                                 -- Change the code: add before delete
  ('zz-sg-n@test.invalid', 'airbnb', 15, 17, null, 'Sn November', 'db800000-0000-4000-8000-0000000000c2'), -- Airbnb re-issues it under a new uid
  ('zz-sg-p@test.invalid', 'airbnb', 20, 22, null, 'Sp Papa', null),                                 -- adopted from the lock (hand start)
  ('zz-sg-q@test.invalid', 'airbnb', 24, 26, null, 'Sq Quebec', null),                               -- its row fails in the pass
  ('zz-sg-t@test.invalid', 'airbnb',  0, 2, time '23:00', 'St Tango', null)                         -- no code, already in (Guest in); S (no code) comes in 14
) v(uid, src, a, b, cit, name, res);

create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.pass(p_at timestamptz) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_tick_v1(p_at); reset role; return v; end $$;
create function pg_temp.report(p jsonb) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_report_v3(p); reset role; return v; end $$;
create function pg_temp.dc(u text) returns public.door_codes language sql as $$ select * from public.door_codes where stay_uid = u order by removed_at nulls first, set_at desc limit 1 $$;
create function pg_temp.jobs(j jsonb, u text) returns text language sql as $$
  select coalesce(string_agg(x ->> 'op', ',' order by x ->> 'op'), '') from jsonb_array_elements(j -> 'jobs') x
   where x ->> 'id' in (select d.id::text from public.door_codes d where d.stay_uid = u) $$;
create function pg_temp.alerts(j jsonb, p_reason text) returns jsonb language sql as $$
  select coalesce(jsonb_agg(x order by x ->> 'stay_uid', x ->> 'ref'), '[]'::jsonb) from jsonb_array_elements(j -> 'nudges') x
   where x ->> 'reason' = p_reason and (x ->> 'stay_uid' like 'zz-sg-%' or x ->> 'stay_uid' like 'direct:db7%') $$;
create function pg_temp.uids(j jsonb, p_reason text) returns text language sql as $$
  select coalesce(string_agg(distinct x ->> 'stay_uid', ','), '') from jsonb_array_elements(pg_temp.alerts(j, p_reason)) x $$;

-- the owner sets the codes; all but D go on the lock as if the job had put them there; then the lock takes codes (lock_writes on)
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok((select bool_and((public.staff_door_code_set_v1(u, c) ->> 'ok')::boolean) from (values ('zz-sg-a@test.invalid', '5307'), ('zz-sg-b@test.invalid', '6150'),
            ('zz-sg-c@test.invalid', '7064'), ('zz-sg-d@test.invalid', '8172'), ('zz-sg-e@test.invalid', '2935'), ('direct:db700000-0000-4000-8000-0000000000d1', '4613'),
            ('zz-sg-g@test.invalid', '3826'), ('zz-sg-h@test.invalid', '5719'), ('zz-sg-k@test.invalid', '6482'), ('zz-sg-l@test.invalid', '7153'),
            ('zz-sg-m@test.invalid', '5162'), ('zz-sg-n@test.invalid', '6247'), ('zz-sg-p@test.invalid', '4718'), ('zz-sg-q@test.invalid', '2846')) v(u, c)),
          'fourteen codes set (four are for stays already in)');
reset role;
update public.door_codes set lock_status = 'on_lock', on_lock_at = now(), ttlock_pwd_id = 900000 + code::int
 where (stay_uid like 'zz-sg-%' and stay_uid <> 'zz-sg-d@test.invalid') or stay_uid like 'direct:db7%';
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
select set_config('sg.p0', pg_temp.pass(now())::text, true);
select is(pg_temp.jobs(current_setting('sg.p0')::jsonb, 'zz-sg-d@test.invalid'), 'add', 'all on the calendar: the code never on the lock is added');
select ok(exists (select 1 from public.job_heartbeats h where h.job_name = 'door-codes-5m' and h.ops_risk), 'lock_writes on: the job''s heartbeat is an OPS risk');

-- 3. NO DELETE WITHOUT AN ADMIN: the feed leaves out A, B, C, D, E; Airbnb's cancellation e-mail for C; the direct booking F is cancelled in the app
update public.calendar_events set status = 'cancelled'
 where uid in ('zz-sg-a@test.invalid', 'zz-sg-b@test.invalid', 'zz-sg-c@test.invalid', 'zz-sg-d@test.invalid', 'zz-sg-e@test.invalid', 'direct:db700000-0000-4000-8000-0000000000d1');
insert into public.airbnb_email_events(property_id, gmail_message_id, email_type, email_date, raw_payload)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-mail-1', 'cancellation', now(), '{"cancelled_code": "HMZZTEST01"}');
select set_config('sg.p1', pg_temp.pass(now())::text, true);
select ok((select count(*) = 6 from public.door_codes where missing_since is not null and removed_at is null
             and stay_uid in ('zz-sg-a@test.invalid', 'zz-sg-b@test.invalid', 'zz-sg-c@test.invalid', 'zz-sg-d@test.invalid', 'zz-sg-e@test.invalid', 'direct:db700000-0000-4000-8000-0000000000d1')),
          'glitch, cancellation e-mail, direct cancellation, in the house or not: all six codes kept, marked missing');
select ok((select removed_at is null and code = '7064' from pg_temp.dc('zz-sg-c@test.invalid')), 'Airbnb''s cancellation e-mail no longer removes a code by itself');
select ok((select removed_at is null and code = '4613' from pg_temp.dc('direct:db700000-0000-4000-8000-0000000000d1')), 'a direct booking cancelled in the app: kept and asked (was: removed at once)');
select is(pg_temp.jobs(current_setting('sg.p1')::jsonb, 'zz-sg-a@test.invalid') || pg_temp.jobs(current_setting('sg.p1')::jsonb, 'zz-sg-c@test.invalid')
          || pg_temp.jobs(current_setting('sg.p1')::jsonb, 'zz-sg-d@test.invalid') || pg_temp.jobs(current_setting('sg.p1')::jsonb, 'direct:db700000-0000-4000-8000-0000000000d1'), '',
          'no lock job for a missing booking (no delete, no add)');
select is(pg_temp.uids(current_setting('sg.p1')::jsonb, 'booking_missing'),
          'direct:db700000-0000-4000-8000-0000000000d1,zz-sg-a@test.invalid,zz-sg-b@test.invalid,zz-sg-c@test.invalid,zz-sg-d@test.invalid,zz-sg-e@test.invalid',
          'one booking_missing alert per kept code');
select ok((select x @> jsonb_build_object('first', 'Sa', 'from', public.manila_today() - 1, 'to', public.manila_today() + 2)
             from jsonb_array_elements(pg_temp.alerts(current_setting('sg.p1')::jsonb, 'booking_missing')) x where x ->> 'stay_uid' = 'zz-sg-a@test.invalid'),
          'the first alert carries the first name and dates');
-- review fix: the refs (an id and a time in ms) are left out of this look, since a time like ...8172... matched a code by chance (failed by the clock)
select ok(coalesce((select jsonb_agg(x - 'ref') from jsonb_array_elements(current_setting('sg.p1')::jsonb -> 'nudges') x)::text, '') !~ '5307|6150|7064|8172|2935|4613',
          'no alert carries a code');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-c@test.invalid')).id and e.kind = 'booking_missing'
                    and e.detail = '{"source": "airbnb", "cancel_mail": true, "cancelled_in_app": false}')
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('direct:db700000-0000-4000-8000-0000000000d1')).id and e.kind = 'booking_missing'
                    and e.detail = '{"source": "direct", "cancel_mail": false, "cancelled_in_app": true}'), 'history: booking_missing with what was known');
select is(jsonb_array_length(pg_temp.alerts(pg_temp.pass(now() + interval '1 minute'), 'booking_missing')), 0, 'the next pass: no second alert the same day');

-- 4. Days later: still kept (no 24-hour rule), one repeat a day until answered
savepoint s_days;
select set_config('sg.p2', pg_temp.pass(now() + interval '25 hours')::text, true);
select ok((select count(*) = 6 from public.door_codes where missing_since is not null and removed_at is null), 'missing for 25 hours, before arrival too: nothing removed by itself');
select is(pg_temp.uids(current_setting('sg.p2')::jsonb, 'booking_missing'),
          'direct:db700000-0000-4000-8000-0000000000d1,zz-sg-a@test.invalid,zz-sg-b@test.invalid,zz-sg-c@test.invalid,zz-sg-d@test.invalid,zz-sg-e@test.invalid',
          'a day on: the alert again, for each unanswered code');
select ok((select bool_and(x ->> 'ref' like '%:d1') from jsonb_array_elements(pg_temp.alerts(current_setting('sg.p2')::jsonb, 'booking_missing')) x), 'the repeat is day 1 (ref :d1)');
select is(jsonb_array_length(pg_temp.alerts(pg_temp.pass(now() + interval '25 hours 30 minutes'), 'booking_missing')), 0, 'not again the same day');
select set_config('sg.p3', pg_temp.pass(now() + interval '49 hours')::text, true);
select ok((select bool_and(x ->> 'ref' like '%:d2') from jsonb_array_elements(pg_temp.alerts(current_setting('sg.p3')::jsonb, 'booking_missing')) x)
          and (select string_agg(x ->> 'stay_uid', ',' order by x ->> 'stay_uid') from jsonb_array_elements(pg_temp.alerts(current_setting('sg.p3')::jsonb, 'booking_missing')) x
                where x ->> 'stay_uid' <> 'zz-sg-a@test.invalid')
              = 'direct:db700000-0000-4000-8000-0000000000d1,zz-sg-b@test.invalid,zz-sg-c@test.invalid,zz-sg-d@test.invalid,zz-sg-e@test.invalid'
          -- review fix: A's stay ends at check-out two days on, so A is in this pass's alert exactly when the pass is before that check-out (not just ignored)
          and exists (select 1 from jsonb_array_elements(pg_temp.alerts(current_setting('sg.p3')::jsonb, 'booking_missing')) x where x ->> 'stay_uid' = 'zz-sg-a@test.invalid')
              = (now() + interval '49 hours' < pg_temp.mnl(2, public._stay_house_time_v1('out'))),
          'day 2: again (the unsent day 1 is dropped); A only while the pass is before its check-out');
-- the routine end still removes it by itself: B's window ends at check-out. Review fix 4: a code on the lock first waits for one read of the lock records
-- at or after its end (10 minutes at most), so a use in its last minutes is seen before it goes
select ok(pg_temp.pass(pg_temp.mnl(5, '12:01')) is not null and (select removed_at is null from pg_temp.dc('zz-sg-b@test.invalid')),
          'fix 4: at its end, a code on the lock waits for an entry read at or after the end');
insert into public.door_lock_status(property_id, entry_read_at) values (public.door_lock_property_v1(null), pg_temp.mnl(5, '12:02'))
on conflict (property_id) do update set entry_read_at = excluded.entry_read_at;
select set_config('sg.p4', pg_temp.pass(pg_temp.mnl(5, '12:06'))::text, true);
select ok((select removed_reason = 'ended' from pg_temp.dc('zz-sg-b@test.invalid')), 'a missing code still ends at its own end (check-out), as today');
select is(pg_temp.jobs(current_setting('sg.p4')::jsonb, 'zz-sg-b@test.invalid'), 'delete', 'then it goes off the lock');
rollback to savepoint s_days;

-- 5. What the owner/admin sees: checked in or not, the last use of the code, the sensor, the information lines
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-atestinvalid', 'checked_in', 'stay', 'yes', 'db600000-0000-4000-8000-0000000000a2');
select is(pg_temp.report(jsonb_build_object('entries', jsonb_build_array(
            jsonb_build_object('id', (pg_temp.dc('zz-sg-a@test.invalid')).id, 'at_ms', (extract(epoch from now() - interval '3 hours') * 1000)::bigint),
            jsonb_build_object('id', (pg_temp.dc('zz-sg-a@test.invalid')).id, 'at_ms', (extract(epoch from now() - interval '40 minutes') * 1000)::bigint)))) ->> 'ok', 'true',
          'the job reports two uses of A''s code (report v3)');
select is(pg_temp.report(jsonb_build_object('entries', jsonb_build_array(
            jsonb_build_object('id', (pg_temp.dc('zz-sg-a@test.invalid')).id, 'at_ms', (extract(epoch from now() - interval '40 minutes') * 1000)::bigint)))) ->> 'ok', 'true',
          'the same use reported again');
select is((select count(*)::int from public.door_code_events where door_code_id = (pg_temp.dc('zz-sg-a@test.invalid')).id and kind = 'entry'), 2, 'one entry event per use, never twice');
select ok((select last_used_at between now() - interval '41 minutes' and now() - interval '39 minutes' from pg_temp.dc('zz-sg-a@test.invalid')), 'last_used_at: the latest use');
select ok((select bool_and(detail = '{"via": "passcode"}') from public.door_code_events where door_code_id = (pg_temp.dc('zz-sg-a@test.invalid')).id and kind = 'entry'), 'no digits in an entry');
select is(pg_temp.report(jsonb_build_object('entries', jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-sg-a@test.invalid')).id,
            'at_ms', (extract(epoch from now() + interval '2 hours') * 1000)::bigint)))) ->> 'ok', 'true', 'a use in the future is ignored');
select is((select count(*)::int from public.door_code_events where door_code_id = (pg_temp.dc('zz-sg-a@test.invalid')).id and kind = 'entry'), 2, 'still two');
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select set_config('sg.l', public.staff_door_codes_missing_v1()::text, true);
select is((select string_agg(x ->> 'stay_uid', ',' order by x ->> 'stay_uid') from jsonb_array_elements(current_setting('sg.l')::jsonb -> 'stays') x where x ->> 'stay_uid' like 'zz-sg-%' or x ->> 'stay_uid' like 'direct:db7%'),
          'direct:db700000-0000-4000-8000-0000000000d1,zz-sg-a@test.invalid,zz-sg-b@test.invalid,zz-sg-c@test.invalid,zz-sg-d@test.invalid,zz-sg-e@test.invalid', 'the list: the six kept codes');
select ok((select x @> '{"first": "Sa", "in_house": true, "checked_in": {"yes": true, "how": "guest_in"}, "sensor": {"state": "not_connected"}, "cancel_mail": false, "hours_missing": 0}'
                  and (x ->> 'last_used_at') is not null
             from jsonb_array_elements(current_setting('sg.l')::jsonb -> 'stays') x where x ->> 'stay_uid' = 'zz-sg-a@test.invalid'),
          'A: checked in (the Guest in mark), its last use, the sensor not connected');
select ok((select x @> '{"first": "Sc", "in_house": false, "checked_in": {"yes": false}, "cancel_mail": true, "on_lock": true}' and x -> 'last_used_at' = 'null'::jsonb
             from jsonb_array_elements(current_setting('sg.l')::jsonb -> 'stays') x where x ->> 'stay_uid' = 'zz-sg-c@test.invalid'),
          'C: not checked in, never used, Airbnb''s cancellation e-mail as information');
select ok((select x @> '{"source": "direct", "cancelled_in_app": true}' from jsonb_array_elements(current_setting('sg.l')::jsonb -> 'stays') x
            where x ->> 'stay_uid' = 'direct:db700000-0000-4000-8000-0000000000d1'), 'F: cancelled in the app, as information');
select ok(current_setting('sg.l') !~ '5307|6150|7064|8172|2935|4613', 'the list carries no code');
select ok(public.staff_door_code_v1('zz-sg-a@test.invalid') @> '{"ok": true, "code": "5307"}' and public.staff_door_code_v1('zz-sg-a@test.invalid') -> 'missing' @> '{"first": "Sa"}',
          'owner: the missing stay''s own card reads its code and the evidence');
reset role;
-- the sensor: Home Assistant (service role) reports; nobody else can
set local role service_role;
select is(public.home_presence_report_v1('db500000-0000-4000-8000-0000000000a1', true, now() - interval '2 minutes', 'ha.binary_sensor.presence'),
          '{"ok": true, "stored": true}'::jsonb, 'Home Assistant: one reading');
select is(public.home_presence_report_v1('db500000-0000-4000-8000-0000000000a1', false, now() - interval '30 minutes', 'ha.binary_sensor.presence'),
          '{"ok": true, "stored": false}'::jsonb, 'an older reading does not replace a newer one');
select is(public.home_presence_report_v1('db500000-0000-4000-8000-0000000000a1', true, now() + interval '1 hour', 'ha'), '{"ok": false, "reason": "bad_time"}'::jsonb,
          'a reading from the future: refused');
select is(public.home_presence_report_v1('db500000-0000-4000-8000-0000000000a1', true, now(), 'Bad Source!'), '{"ok": false, "reason": "invalid_input"}'::jsonb, 'a bad source: refused');
reset role;
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select throws_ok($$select public.home_presence_report_v1(null, true, now(), 'x')$$, '42501', null, 'a signed-in person cannot write the sensor');
select ok((select x -> 'sensor' @> '{"state": "present", "source": "ha.binary_sensor.presence"}' from jsonb_array_elements(public.staff_door_codes_missing_v1() -> 'stays') x
            where x ->> 'stay_uid' = 'zz-sg-a@test.invalid'), 'the card: someone inside, with when it was seen');
reset role;
select is(public.home_presence_state_v1('db500000-0000-4000-8000-0000000000a1', now() + interval '20 minutes') ->> 'state', 'unknown', 'a reading older than 15 minutes: unknown');
select ok((select removed_at is null from pg_temp.dc('zz-sg-a@test.invalid')), 'the sensor never removes or keeps a code by itself');

-- 6. The answers: Keep code, Remove code (owner/admin only)
select pg_temp.who('db600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select is(public.staff_door_codes_missing_v1(), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'cleaner: no list');
select is(public.staff_door_code_keep_v1('zz-sg-a@test.invalid'), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'cleaner: no Keep');
select is(public.staff_door_code_remove_v1('zz-sg-a@test.invalid'), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'cleaner: no Remove');
select pg_temp.who('db600000-0000-4000-8000-0000000000a4');
select is(public.staff_door_code_remove_v1('zz-sg-a@test.invalid'), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'supplies: no Remove');
select pg_temp.who('db600000-0000-4000-8000-0000000000a2');
select ok(public.staff_door_code_keep_v1('zz-sg-a@test.invalid') @> '{"ok": true, "missing": {"kept_by_role": "admin"}}', 'admin: Keep code for A (still staying)');
select is(public.staff_door_code_keep_v1('zz-sg-g@test.invalid'), '{"ok": false, "reason": "not_missing"}'::jsonb, 'Keep on a booking on the calendar: not_missing');
select is(public.staff_door_code_remove_v1('zz-sg-d@test.invalid'), '{"ok": true, "on_lock": false, "lock_delete": false}'::jsonb, 'admin: Remove code for D (never on the lock)');
select is(public.staff_door_code_remove_v1('zz-sg-c@test.invalid'), '{"ok": true, "on_lock": true, "lock_delete": true}'::jsonb, 'admin: Remove code for C (on the lock: the job deletes it)');
reset role;
select ok((select removed_reason = 'cancelled' and lock_status = 'removed' and code is null from pg_temp.dc('zz-sg-d@test.invalid')), 'D: removed and wiped at once');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-a@test.invalid')).id and e.kind = 'missing_kept'
                    and e.by_user = 'db600000-0000-4000-8000-0000000000a2'), 'history: kept by the admin');
select ok((select bool_and(claimed_at = '-infinity') from public.door_code_nudges where reason = 'booking_missing' and stay_uid in ('zz-sg-a@test.invalid', 'zz-sg-d@test.invalid') and sent_at is null),
          'their unsent alerts are resolved');
savepoint s_ans;
select set_config('sg.p5', pg_temp.pass(now() + interval '25 hours')::text, true);
select ok(pg_temp.uids(current_setting('sg.p5')::jsonb, 'booking_missing') !~ 'zz-sg-a@|zz-sg-c@|zz-sg-d@', 'answered: no more repeats for A, C, D');
select ok(pg_temp.uids(current_setting('sg.p5')::jsonb, 'booking_missing') ~ 'zz-sg-b@', 'unanswered B: repeated');
rollback to savepoint s_ans;
select is(pg_temp.jobs(pg_temp.pass(now() + interval '1 minute'), 'zz-sg-c@test.invalid'), 'delete', 'C: the delete job');
select ok((select removed_at is null and code = '5307' from pg_temp.dc('zz-sg-a@test.invalid')), 'A: kept, its code still on the lock');

-- 7. The booking comes back; Airbnb re-issues one under a new uid
update public.calendar_events set status = 'confirmed' where uid = 'zz-sg-e@test.invalid';
select set_config('sg.e', (pg_temp.dc('zz-sg-e@test.invalid')).id::text || '|' || public.door_code_missing_ref_v1((pg_temp.dc('zz-sg-e@test.invalid')).id, (pg_temp.dc('zz-sg-e@test.invalid')).missing_since), true);
select set_config('sg.p6', pg_temp.pass(now() + interval '2 minutes')::text, true);
select ok((select id::text = split_part(current_setting('sg.e'), '|', 1) and removed_at is null and missing_since is null and code = '2935' and lock_status = 'on_lock'
             from pg_temp.dc('zz-sg-e@test.invalid')), 'back on the calendar: the same code, never removed, missing cleared');
select ok((select claimed_at = '-infinity' from public.door_code_nudges where reason = 'booking_missing' and ref = split_part(current_setting('sg.e'), '|', 2)), 'its unsent alert is resolved');
update public.calendar_events set status = 'cancelled' where uid = 'zz-sg-n@test.invalid';
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, linked_reservation_id)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-n2@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 15, public.manila_today() + 17, 'Sn November', 'db800000-0000-4000-8000-0000000000c2');
select set_config('sg.n', (pg_temp.dc('zz-sg-n@test.invalid')).id::text, true);
select set_config('sg.p7', pg_temp.pass(now() + interval '3 minutes')::text, true);
select ok((select stay_uid = 'zz-sg-n2@test.invalid' and removed_at is null and missing_since is null and code = '6247' from public.door_codes where id = current_setting('sg.n')::uuid),
          'a new uid for the same reservation: the code moves to it (never missing, never removed)');
select ok(exists (select 1 from public.door_code_events where door_code_id = current_setting('sg.n')::uuid and kind = 'moved_uid'), 'history: moved_uid');
select ok(pg_temp.uids(current_setting('sg.p7')::jsonb, 'booking_missing') !~ 'zz-sg-n', 'no missing alert for it');

-- 8. A change that would end a started code earlier, or start it later, is held for the owner/admin
update public.calendar_events set checkout_date = public.manila_today() + 1 where uid = 'zz-sg-g@test.invalid';
update public.calendar_events set checkin_date = public.manila_today() + 1 where uid = 'zz-sg-k@test.invalid';
update public.calendar_events set checkin_date = public.manila_today() + 11 where uid = 'zz-sg-l@test.invalid';
select set_config('sg.p8', pg_temp.pass(now() + interval '4 minutes')::text, true);
select ok((select valid_to = pg_temp.mnl(2, '12:00') and hold_to = pg_temp.mnl(1, '12:00') and hold_since is not null and lock_status = 'on_lock' from pg_temp.dc('zz-sg-g@test.invalid')),
          'G in the house, check-out moved a day earlier: the code keeps its end; the new end waits (hold_to)');
select ok((select valid_from = pg_temp.mnl(-1, '14:00') and hold_from = pg_temp.mnl(1, '14:00') and lock_status = 'on_lock' from pg_temp.dc('zz-sg-k@test.invalid')),
          'K in the house, check-in moved later: the code keeps its start; the new start waits (hold_from)');
select ok((select valid_from = pg_temp.mnl(11, '14:00') and hold_since is null and lock_status = 'pending' from pg_temp.dc('zz-sg-l@test.invalid')),
          'L not started: its window follows the booking as before (no hold)');
select is(pg_temp.uids(current_setting('sg.p8')::jsonb, 'window_hold'), 'zz-sg-g@test.invalid,zz-sg-k@test.invalid', 'one window_hold alert each');
select is(pg_temp.jobs(current_setting('sg.p8')::jsonb, 'zz-sg-g@test.invalid') || pg_temp.jobs(current_setting('sg.p8')::jsonb, 'zz-sg-k@test.invalid'), '', 'no lock change for a held code');
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok((select x @> '{"stay_uid": "zz-sg-g@test.invalid", "first": "Sg", "checked_in": {"yes": true, "how": "dates"}}' from jsonb_array_elements(public.staff_door_codes_missing_v1() -> 'changes') x
            where x ->> 'stay_uid' = 'zz-sg-g@test.invalid'), 'the list: the held change, with checked in');
select ok(public.staff_door_code_hold_answer_v1('zz-sg-g@test.invalid', false) -> 'hold' @> '{"kept_by_role": "owner"}', 'owner: Keep (the code keeps its end)');
select ok(public.staff_door_code_hold_answer_v1('zz-sg-k@test.invalid', true) @> '{"ok": true, "hold": null}', 'owner: Apply (the code takes the later start)');
select is(public.staff_door_code_hold_answer_v1('zz-sg-l@test.invalid', true), '{"ok": false, "reason": "no_hold"}'::jsonb, 'nothing held: no_hold');
reset role;
select ok((select valid_from = pg_temp.mnl(1, '14:00') and lock_status = 'pending' and hold_since is null from pg_temp.dc('zz-sg-k@test.invalid')), 'K: the later start, one change for the lock');
savepoint s_hold;
select set_config('sg.p9', pg_temp.pass(now() + interval '25 hours')::text, true);
select is(pg_temp.uids(current_setting('sg.p9')::jsonb, 'window_hold'), '', 'answered: no repeat');
select ok((select valid_to = pg_temp.mnl(2, '12:00') and hold_answer_at is not null from pg_temp.dc('zz-sg-g@test.invalid')), 'G: still its old end, answered');
rollback to savepoint s_hold;

-- 9. Change the code: the new one goes on the lock before the old one comes off
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v1('zz-sg-m@test.invalid', '8394') @> '{"ok": true, "code": "8394"}', 'owner: Change the code for M');
reset role;
select set_config('sg.m', (select id::text from public.door_codes where stay_uid = 'zz-sg-m@test.invalid' and code = '5162'), true);
select set_config('sg.p10', pg_temp.pass(now() + interval '5 minutes')::text, true);
select is(pg_temp.jobs(current_setting('sg.p10')::jsonb, 'zz-sg-m@test.invalid'), 'add', 'first only the add of the new code (the old one stays on the lock)');
select ok((select coalesce(max(o) filter (where x ->> 'op' <> 'delete'), 0) < coalesce(min(o) filter (where x ->> 'op' = 'delete'), 1000000)
             from jsonb_array_elements(current_setting('sg.p10')::jsonb -> 'jobs') with ordinality t(x, o)), 'adds and changes come before deletes');
select is(pg_temp.report(jsonb_build_object('lock', jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-sg-m@test.invalid')).id, 'op', 'add', 'ok', true, 'pwd_id', 908394)))) ->> 'ok', 'true',
          'the lock took the new code');
select ok(exists (select 1 from jsonb_array_elements(pg_temp.pass(now() + interval '6 minutes') -> 'jobs') x where x ->> 'id' = current_setting('sg.m') and x ->> 'op' = 'delete'),
          'only then the old one is deleted');

-- 10. Late check-out: +1 h / +2 h on the door code card (the admin)
select pg_temp.who('db600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok(public.staff_door_code_v1('zz-sg-h@test.invalid') -> 'late' @> '{"options": [{"hours": 1, "to": "13:00", "ok": true}, {"hours": 2, "to": "14:00", "ok": false, "why": "next_guest"}]}',
          'H: +1 h fits; +2 h runs past the next guest''s 1:30 PM check-in');
select is(public.staff_door_code_late_v1('zz-sg-h@test.invalid', 2) ->> 'reason', 'next_guest', '+2 h: refused (next_guest)');
select is(public.staff_door_code_late_v1('zz-sg-l@test.invalid', 1) ->> 'reason', 'not_started', 'a stay not started: refused');
select is(public.staff_door_code_late_v1('zz-sg-h@test.invalid', 3) ->> 'reason', 'invalid_input', 'only 1 or 2 hours');
select ok(public.staff_door_code_late_v1('zz-sg-h@test.invalid', 1) @> '{"ok": true, "saved_to": "13:00"}', 'admin: +1 h saved');
select pg_temp.who('db600000-0000-4000-8000-0000000000a3');
select is(public.staff_door_code_late_v1('zz-sg-h@test.invalid', 1) ->> 'reason', 'not_authorized', 'cleaner: no late check-out');
reset role;
select ok((select checkout_time = '13:00' from public.calendar_events where uid = 'zz-sg-h@test.invalid'), 'the agreed check-out on the booking: 1 PM (booking_times_set_v1)');
select ok(exists (select 1 from public.door_code_events where door_code_id = (pg_temp.dc('zz-sg-h@test.invalid')).id and kind = 'late_checkout' and detail = '{"to": "13:00", "hours": 1}'),
          'history: late check-out');
select set_config('sg.p11', pg_temp.pass(now() + interval '7 minutes')::text, true);
select ok((select valid_to = pg_temp.mnl(1, '13:00') and lock_status = 'pending' and lock_end_was = pg_temp.mnl(1, '12:00') from pg_temp.dc('zz-sg-h@test.invalid')),
          'the code follows: ends 1 PM; the lock still has noon until it takes the change');
select is(pg_temp.jobs(current_setting('sg.p11')::jsonb, 'zz-sg-h@test.invalid'), 'change', 'lock_writes on: one change for the lock');
select is(pg_temp.uids(pg_temp.pass(now() + interval '18 minutes'), 'late_not_on_lock'), 'zz-sg-h@test.invalid', 'not on the lock 10 minutes on: late_not_on_lock');
select is(pg_temp.uids(pg_temp.pass(now() + interval '30 minutes'), 'late_not_on_lock'), '', 'not again within the hour');
select is(pg_temp.uids(pg_temp.pass(now() + interval '80 minutes'), 'late_not_on_lock'), 'zz-sg-h@test.invalid', 'the next hour: again');
savepoint s_off;
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
select set_config('sg.p13', pg_temp.pass(now() + interval '81 minutes')::text, true);
select ok(current_setting('sg.p13')::jsonb -> 'verify' @> jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-sg-h@test.invalid')).id, 'pwd_id', 905719,
            'end_ms', (extract(epoch from pg_temp.mnl(1, '13:00')) * 1000)::bigint)) and current_setting('sg.p13')::jsonb -> 'jobs' = '[]'::jsonb,
          'lock_writes off: no job; the job is asked to look for the new end on the lock (set by hand in the TTLock app)');
select ok(exists (select 1 from public.job_heartbeats h where h.job_name = 'door-codes-5m' and not h.ops_risk), 'lock_writes off: the heartbeat is no OPS risk');
rollback to savepoint s_off;
select is(pg_temp.report(jsonb_build_object('lock', jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-sg-h@test.invalid')).id, 'op', 'change', 'ok', true, 'pwd_id', 905719)))) ->> 'ok', 'true',
          'the lock has the new end');
select set_config('sg.p14', pg_temp.pass(now() + interval '140 minutes')::text, true);
select ok((select lock_status = 'on_lock' and lock_end_was is null from pg_temp.dc('zz-sg-h@test.invalid')) and pg_temp.uids(current_setting('sg.p14')::jsonb, 'late_not_on_lock') = '',
          'on the lock: the alert stops (the unsent ones are dropped)');

-- 11. An ended code stays 12 hours in the app; a later check-out saved then brings it back
savepoint s_revive;
select pg_temp.pass(pg_temp.mnl(1, '14:00')) is not null as passed;
select ok((select removed_at is null from pg_temp.dc('zz-sg-h@test.invalid')), 'an hour after its end (on the lock with that end): still in the app');
update public.calendar_events set checkout_time = '15:00' where uid = 'zz-sg-h@test.invalid';
select set_config('sg.p16', pg_temp.pass(pg_temp.mnl(1, '14:05'))::text, true);
select ok((select removed_at is null and valid_to = pg_temp.mnl(1, '15:00') and lock_status = 'pending' and lock_end_was = pg_temp.mnl(1, '13:00') from pg_temp.dc('zz-sg-h@test.invalid')),
          'a later check-out saved after the end: the code comes back (one change for the lock)');
select is(pg_temp.jobs(current_setting('sg.p16')::jsonb, 'zz-sg-h@test.invalid'), 'change', 'its change job');
rollback to savepoint s_revive;
savepoint s_end;
select pg_temp.pass(pg_temp.mnl(2, '01:01')) is not null as passed;
select ok((select removed_reason = 'ended' from pg_temp.dc('zz-sg-h@test.invalid')), '12 hours after its end: removed, as before');
rollback to savepoint s_end;

-- 12. A code adopted from the lock keeps its earlier start when its hold goes
update public.door_codes set window_hand_key = public.door_code_stay_key_v1('db500000-0000-4000-8000-0000000000a1', 'zz-sg-p@test.invalid'),
       valid_from = pg_temp.mnl(20, '10:00') where stay_uid = 'zz-sg-p@test.invalid' and removed_at is null;
update public.calendar_events set checkout_time = '11:00' where uid = 'zz-sg-p@test.invalid';
select pg_temp.pass(now() + interval '8 minutes') is not null as passed;
select ok((select window_hand_key is null and hand_start = pg_temp.mnl(20, '10:00') and valid_from = pg_temp.mnl(20, '10:00') and valid_to = pg_temp.mnl(22, '11:00')
             from pg_temp.dc('zz-sg-p@test.invalid')), 'adopted code: the hold goes with the new check-out; its start stays the hand-set 10 AM');

-- 13. One code's error never stops the pass
create function public.zz_sg_fail() returns trigger language plpgsql as $$ begin raise exception 'zz test failure'; end $$;
create trigger zz_sg_fail before update on public.door_codes for each row when (old.stay_uid = 'zz-sg-q@test.invalid') execute function public.zz_sg_fail();
update public.calendar_events set checkout_date = public.manila_today() + 27 where uid = 'zz-sg-q@test.invalid';
update public.calendar_events set checkout_date = public.manila_today() + 13 where uid = 'zz-sg-l@test.invalid';
select set_config('sg.p18', pg_temp.pass(now() + interval '9 minutes')::text, true);
select ok((current_setting('sg.p18')::jsonb ->> 'errors')::int >= 1 and pg_temp.uids(current_setting('sg.p18')::jsonb, 'tick_error') = 'zz-sg-q@test.invalid',
          'Q''s row fails: counted, tick_error for it');
select ok((select valid_to = pg_temp.mnl(13, '12:00') from pg_temp.dc('zz-sg-l@test.invalid')), 'the pass went on: L still follows its booking');
select is(pg_temp.uids(pg_temp.pass(now() + interval '10 minutes'), 'tick_error'), '', 'tick_error once a day per code');
drop trigger zz_sg_fail on public.door_codes;
drop function public.zz_sg_fail();

-- 14. No code yet: reminders 48 h and 24 h before check-in and from 8 AM on the check-in day; never once the guest is in
savepoint s_rem;
-- S (no code) is booked now, so the reminders below are its first
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-s@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 2, public.manila_today() + 3, 'Ss Sierra');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-ttestinvalid', 'checked_in', 'stay', 'yes', 'db600000-0000-4000-8000-0000000000a2');
select set_config('sg.p19', pg_temp.pass(pg_temp.mnl(0, '08:05'))::text, true);
select is(pg_temp.uids(current_setting('sg.p19')::jsonb, 'no_code_today') || pg_temp.uids(current_setting('sg.p19')::jsonb, 'no_code_24h'), '', 'T already in (Guest in): no reminder');
select set_config('sg.p20', pg_temp.pass(pg_temp.mnl(0, '14:01'))::text, true);
select is(pg_temp.uids(current_setting('sg.p20')::jsonb, 'no_code_48h'), 'zz-sg-s@test.invalid', '48 hours before S''s check-in: no_code_48h');
select set_config('sg.p21', pg_temp.pass(pg_temp.mnl(1, '14:01'))::text, true);
select is(pg_temp.uids(current_setting('sg.p21')::jsonb, 'no_code_24h'), 'zz-sg-s@test.invalid', '24 hours before: no_code_24h');
select set_config('sg.p22', pg_temp.pass(pg_temp.mnl(2, '08:01'))::text, true);
select is(pg_temp.uids(current_setting('sg.p22')::jsonb, 'no_code_today'), 'zz-sg-s@test.invalid', '8 AM on the check-in day: no_code_today');
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v1('zz-sg-s@test.invalid', null) ->> 'ok' = 'true', 'S gets its code');
reset role;
select pg_temp.pass(pg_temp.mnl(2, '08:10')) is not null as passed;
select ok((select claimed_at > '-infinity' from public.door_code_nudges where reason = 'no_code_today' and stay_uid = 'zz-sg-s@test.invalid'),
          'a code that is not on the lock yet is no code for the guest: the reminder stays (owner pick 2 makes such codes by itself)');
update public.door_codes set lock_status = 'on_lock', on_lock_at = now(), ttlock_pwd_id = 949999 where stay_uid = 'zz-sg-s@test.invalid' and removed_at is null;
select pg_temp.pass(pg_temp.mnl(2, '08:15')) is not null as passed;
select ok((select claimed_at = '-infinity' from public.door_code_nudges where reason = 'no_code_today' and stay_uid = 'zz-sg-s@test.invalid'), 'an unsent reminder is dropped once the stay has a code on the lock');
rollback to savepoint s_rem;
-- S (no code) is booked now, so the reminders below are its first
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-s@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 2, public.manila_today() + 3, 'Ss Sierra');

-- door_code_end_20270220 (owner, 28 Dec 2026) gives a used code no more time after its check-out, so no hold ever starts live (test: door_code_end.sql).
-- The hold's own steps stay in the pass; the tests from here on run them with the 6-hour limit put back, inside this begin/rollback only.
CREATE OR REPLACE FUNCTION public.door_code_checkout_cap_v1(p_property_id uuid, p_uid text, p_to timestamp with time zone)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select date_trunc('hour', least(p_to + interval '6 hours',
           (select min((c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila') from public.calendar_events c
             where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed'
               and c.checkin_date between (p_to at time zone 'Asia/Manila')::date - 1 and (p_to at time zone 'Asia/Manila')::date + 1
               and ((c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila') >= p_to),
           (select min(x.valid_from) from public.door_codes x where x.property_id = p_property_id and x.stay_uid <> p_uid
               and x.removed_at is null and x.valid_from >= p_to and x.start_why is distinct from 'test')), 'Asia/Manila');
$function$;

-- 16. THE OWNER'S TWO PICKS (25 Dec 06:15 "Build with both picks"; pick 1 as changed 25 Dec 08:17: held up to 6 hours, one alert, ending by itself at the
--     first of Remove code, checked out, room ready, the next guest in). Made-up stays far ahead (days 40 to 52); inside a savepoint.
savepoint s_picks;
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, checkin_time, guest_name, guest_phone, linked_reservation_id)
select 'db500000-0000-4000-8000-0000000000a1', v.uid, v.src, 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.cit, v.name, v.ph, v.res
from (values
  ('zz-sg-pa@test.invalid', 'airbnb', 40, 42, null::time, 'Pa Alpha', '+63 900 000 3841', null::uuid), -- Airbnb with a phone: the last 4 (3841)
  ('zz-sg-pb@test.invalid', 'airbnb', 42, 44, null, 'Pb Bravo', null, null),                            -- Airbnb, no phone: 4 random digits; arrives the day A leaves
  ('zz-sg-pc@test.invalid', 'airbnb', 46, 48, null, 'Pc Charlie', null, null),                          -- used 2 hours before check-out: ends on the clock
  ('zz-sg-pd@test.invalid', 'airbnb', 50, 52, null, 'Pd Delta', null, null),                            -- held, then Remove code
  ('zz-sg-pe@test.invalid', 'airbnb', 40, 41, null, 'Pe Echo', null, null),                             -- Guest in already marked: never a code
  ('zz-sg-pf@test.invalid', 'manual', 44, 45, null, 'Pf Foxtrot', null, null)                           -- a manual calendar row: not an Airbnb stay
) v(uid, src, a, b, cit, name, ph, res);
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-petestinvalid', 'checked_in', 'stay', 'yes', 'db600000-0000-4000-8000-0000000000a2');
select set_config('sg.k0', pg_temp.pass(pg_temp.mnl(39, '09:00'))::text, true);
select ok((select bool_and(kind = 'generated' and set_by is null and lock_status = 'pending' and ttlock_pwd_id is null) and count(*) = 4 from public.door_codes
            where stay_uid in ('zz-sg-pa@test.invalid', 'zz-sg-pb@test.invalid', 'zz-sg-pc@test.invalid', 'zz-sg-pd@test.invalid') and removed_at is null),
          'pick 2: four Airbnb stays got their code by themselves, pending (lock_writes off: nothing for the lock)');
select ok((select code = '3841' and generated_from = 'phone' from pg_temp.dc('zz-sg-pa@test.invalid'))
          and (select generated_from = 'random' and code ~ '^[0-9]{4}$' and not public.door_code_weak_v1(code) from pg_temp.dc('zz-sg-pb@test.invalid')),
          'pick 2: the digits follow the direct rule (last 4 of the phone, else random)');
select ok((select valid_from = pg_temp.mnl(40, '14:00') and valid_to = pg_temp.mnl(42, '12:00') from pg_temp.dc('zz-sg-pa@test.invalid'))
          and (select valid_from = pg_temp.mnl(42, '14:00') and start_why = 'checkin' from pg_temp.dc('zz-sg-pb@test.invalid')),
          'pick 2: the same window rule (check-in time to check-out)');
select ok(not exists (select 1 from public.door_codes where stay_uid in ('zz-sg-pe@test.invalid', 'zz-sg-pf@test.invalid')),
          'pick 2: no code for a stay marked Guest in, nor for a manual calendar row');
select is(jsonb_array_length(current_setting('sg.k0')::jsonb -> 'jobs'), 0, 'pick 2: lock_writes off, no lock job');
select ok((select count(*) = 4 from jsonb_array_elements(current_setting('sg.k0')::jsonb -> 'made') x where x ->> 'source' = 'airbnb' and x ->> 'stay_uid' like 'zz-sg-p_@%'),
          'pick 2: the pass names what it made, with the source (for the lock-writes preview)');
-- an unlinked re-issue: the old uid drops off (its code kept, missing) and a new uid with the same days appears: no second code until the admin answers
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-pg@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 44, public.manila_today() + 45, 'Pg Golf');
select pg_temp.pass(pg_temp.mnl(39, '09:02')) is not null as passed;
update public.calendar_events set status = 'cancelled' where uid = 'zz-sg-pg@test.invalid';
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-pg2@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 44, public.manila_today() + 45, 'Pg Golf');
select pg_temp.pass(pg_temp.mnl(39, '09:03')) is not null as passed;
select ok((select missing_since is not null and removed_at is null from pg_temp.dc('zz-sg-pg@test.invalid'))
          and not exists (select 1 from public.door_codes where stay_uid = 'zz-sg-pg2@test.invalid'),
          'pick 2: an unlinked re-issue (a kept code of a missing booking on the same days): no second code made by itself');
select set_config('sg.k1', pg_temp.pass(pg_temp.mnl(39, '09:05'))::text, true);
select ok((select count(*) = 1 from public.door_codes where stay_uid = 'zz-sg-pa@test.invalid')
          and jsonb_array_length(current_setting('sg.k1')::jsonb -> 'made') = 0, 'pick 2: the next pass gives no stay a second code');
select ok(not exists (select 1 from public.door_codes where stay_uid in ('zz-sg-p@test.invalid', 'zz-sg-n2@test.invalid', 'zz-sg-n@test.invalid') and set_by is null),
          'pick 2: never a code made by itself for the stay with a code set by hand on the lock (adopted), nor for a booking Airbnb re-issued (its code moved)');
-- the code goes on the lock (as the job would mark it); A's guest uses it 40 minutes before check-out
update public.door_codes set lock_status = 'on_lock', on_lock_at = now(), ttlock_pwd_id = 930000 + code::int
 where stay_uid in ('zz-sg-pa@test.invalid', 'zz-sg-pb@test.invalid', 'zz-sg-pc@test.invalid', 'zz-sg-pd@test.invalid') and removed_at is null;
update public.door_codes set last_used_at = pg_temp.mnl(42, '11:20') where stay_uid = 'zz-sg-pa@test.invalid' and removed_at is null;
update public.door_codes set last_used_at = pg_temp.mnl(48, '09:55') where stay_uid = 'zz-sg-pc@test.invalid' and removed_at is null;
update public.door_codes set last_used_at = pg_temp.mnl(52, '11:59') where stay_uid = 'zz-sg-pd@test.invalid' and removed_at is null;
select set_config('sg.k2', pg_temp.pass(pg_temp.mnl(42, '11:35'))::text, true);
select ok(current_setting('sg.k2')::jsonb #> '{reads,entry}' = 'true'::jsonb
          and exists (select 1 from jsonb_array_elements(current_setting('sg.k2')::jsonb -> 'uses') x where x ->> 'id' = (pg_temp.dc('zz-sg-pa@test.invalid')).id::text),
          'pick 1: 25 minutes before a used code''s end, the lock records are read every pass (its uses looked for)');
select ok((select co_hold_since is null and valid_to = pg_temp.mnl(42, '12:00') from pg_temp.dc('zz-sg-pa@test.invalid')), 'pick 1: not held before 10 minutes to check-out');
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
select set_config('sg.k3', pg_temp.pass(pg_temp.mnl(42, '11:52'))::text, true);
select ok((select co_hold_since = pg_temp.mnl(42, '11:52') and co_end_was = pg_temp.mnl(42, '12:00') and co_hold_to = pg_temp.mnl(42, '14:00')
                  and valid_to = pg_temp.mnl(42, '14:00') and removed_at is null and lock_status = 'pending' from pg_temp.dc('zz-sg-pa@test.invalid')),
          'pick 1: used in the last hour: held at check-out, its end moved to the next guest''s check-in (2 PM)');
select ok((select x ->> 'op' = 'change' and (x ->> 'end_ms')::bigint = (extract(epoch from pg_temp.mnl(42, '14:00')) * 1000)::bigint
             from jsonb_array_elements(current_setting('sg.k3')::jsonb -> 'jobs') x where x ->> 'id' = (pg_temp.dc('zz-sg-pa@test.invalid')).id::text),
          'pick 1: with lock_writes on, the job moves the end on the lock before the check-out');
select is(pg_temp.uids(current_setting('sg.k3')::jsonb, 'checkout_recent_use'), 'zz-sg-pa@test.invalid', 'pick 1: alert checkout_recent_use');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-pa@test.invalid')).id and e.kind = 'checkout_held'),
          'pick 1: history checkout_held');
select ok((select valid_from = pg_temp.mnl(42, '14:00') from pg_temp.dc('zz-sg-pb@test.invalid')), 'pick 1: the next guest''s code still starts at 2 PM (never overlapped)');
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(42, '12:30')), 'checkout_recent_use'), '', 'pick 1: not again within the hour');
-- the job sends it (door_codes_report_v2 marks it sent); after that nothing more is said about this hold
update public.door_code_nudges set sent_at = pg_temp.mnl(42, '11:53') where reason = 'checkout_recent_use' and stay_uid = 'zz-sg-pa@test.invalid' and sent_at is null;
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(42, '12:53')), 'checkout_recent_use') || pg_temp.uids(pg_temp.pass(pg_temp.mnl(42, '13:53')), 'checkout_recent_use'), '',
          '6-hour rule: one notice only (no hourly repeat, an hour or two on)');
select ok(not exists (select 1 from public.door_code_nudges n where n.reason = 'checkout_recent_use' and n.stay_uid = 'zz-sg-pa@test.invalid' and n.ref like '%:h%'),
          '6-hour rule: no repeat claim was ever made');
select ok((select removed_at is null and valid_to = pg_temp.mnl(42, '14:00') from pg_temp.dc('zz-sg-pa@test.invalid')), 'pick 1: the hold stays (never ended on the clock)');
-- what the owner/admin sees, and the one answer
select pg_temp.who('db600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select is(public.staff_door_code_remove_v1('zz-sg-pa@test.invalid') ->> 'reason', 'not_authorized', 'pick 1: a cleaner cannot answer');
select ok(public.staff_door_code_v1('zz-sg-pa@test.invalid') -> 'checkout' is null, 'pick 1: a cleaner reads nothing of the hold');
reset role;
select pg_temp.who('db600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok((select x -> 'checkout' @> jsonb_build_object('stay_uid', 'zz-sg-pa@test.invalid', 'first', 'Pa', 'source', 'airbnb', 'on_lock', true)
             and x #> '{checkout,checked_in,yes}' is not null and x #> '{checkout,sensor,state}' is not null
             and (x #>> '{checkout,last_used_at}')::timestamptz = pg_temp.mnl(42, '11:20') and (x #>> '{checkout,held_to}')::timestamptz = pg_temp.mnl(42, '14:00')
             and (x #>> '{checkout,checkout_was}')::timestamptz = pg_temp.mnl(42, '12:00') and (x #>> '{checkout,uses}')::int = 0
             and not (x -> 'checkout' ? 'kept_at')
             from (select public.staff_door_code_v1('zz-sg-pa@test.invalid') x) t),
          'pick 1: the admin''s card: checked in, last code use, sensor, held end (no Keep: nothing kept_at)');
select ok((select bool_or(x ->> 'stay_uid' = 'zz-sg-pa@test.invalid') from jsonb_array_elements(public.staff_door_codes_missing_v1() -> 'checkouts') x),
          'pick 1: the Needs you list names it');
select is(public.staff_door_code_keep_v1('zz-sg-pa@test.invalid') ->> 'reason', 'not_missing', '6-hour rule: no Keep code for a held check-out (Remove code is the one answer)');
reset role;
select ok((select removed_at is null and co_hold_since is not null from pg_temp.dc('zz-sg-pa@test.invalid'))
          and not exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-pa@test.invalid')).id and e.kind = 'missing_kept'),
          '6-hour rule: the refused Keep changes nothing');
-- ENDING 4, the next guest is in: B's "Guest in" mark (staff_stay_marks checked_in) at 1:55 PM, before A's held end at 2 PM
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-pbtestinvalid', 'checked_in', 'stay', 'done', 'db600000-0000-4000-8000-0000000000a2', pg_temp.mnl(42, '13:55'));
select ok((select removed_at is null from pg_temp.dc('zz-sg-pa@test.invalid')) and pg_temp.pass(pg_temp.mnl(42, '13:54')) is not null
          and (select removed_at is null from pg_temp.dc('zz-sg-pa@test.invalid')), 'ending 4: a Guest in mark later than the pass does not count yet');
select set_config('sg.k4', pg_temp.pass(pg_temp.mnl(42, '13:57'))::text, true);
select ok((select removed_reason = 'ended' and removed_at = pg_temp.mnl(42, '13:57') from pg_temp.dc('zz-sg-pa@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-pa@test.invalid')).id and e.kind = 'removed'
                        and e.by_user is null and e.detail @> '{"reason": "ended", "held": "checkout", "ended_by": "next_guest", "how": "guest_in"}'),
          'ending 4: the next guest''s Guest in mark ends the held code by itself (history: ended_by next_guest, guest_in)');
select ok((select x ->> 'op' = 'delete' from jsonb_array_elements(current_setting('sg.k4')::jsonb -> 'jobs') x where x ->> 'id' = (pg_temp.dc('zz-sg-pa@test.invalid')).id::text),
          'ending 4: with lock_writes on, the job deletes it from the lock');
select ok((select removed_at is null and valid_from = pg_temp.mnl(42, '14:00') from pg_temp.dc('zz-sg-pb@test.invalid')), 'ending 4: the next guest''s code is untouched');
-- C: used 2 hours before check-out: ends on the clock as today (the 12 hours in the app, as for any code the lock has with that end)
select set_config('sg.k5', pg_temp.pass(pg_temp.mnl(48, '11:55'))::text, true);
select ok((select co_hold_since is null and valid_to = pg_temp.mnl(48, '12:00') from pg_temp.dc('zz-sg-pc@test.invalid'))
          and pg_temp.uids(current_setting('sg.k5')::jsonb, 'checkout_recent_use') = '', 'pick 1: not used in the last hour: no hold, it ends on the clock');
-- D: no next guest, held 6 hours at most; ENDING 1: Remove code ends it now
select set_config('sg.k6', pg_temp.pass(pg_temp.mnl(52, '12:05'))::text, true);
select ok((select co_hold_to = pg_temp.mnl(52, '18:00') and valid_to = pg_temp.mnl(52, '18:00') from pg_temp.dc('zz-sg-pd@test.invalid')),
          '6-hour rule: held from a missed pass just after check-out too; no next guest: check-out + 6 hours at most (6 PM)');
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_remove_v1('zz-sg-pd@test.invalid') @> '{"ok": true, "on_lock": true, "lock_delete": true}', 'ending 1: Remove code (the app asked once)');
reset role;
select ok((select removed_reason = 'ended' from pg_temp.dc('zz-sg-pd@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-pd@test.invalid')).id and e.kind = 'removed'
                        and e.detail @> '{"confirmed_by": "tap", "held": "checkout"}')
          and not exists (select 1 from public.door_code_nudges n where n.reason = 'checkout_recent_use' and n.stay_uid = 'zz-sg-pd@test.invalid' and n.sent_at is null
                            and n.claimed_at > '-infinity'),
          'ending 1: removed now (ended, by a tap); its unsent alert is dropped');
select ok((select x ->> 'op' = 'delete' from jsonb_array_elements(pg_temp.pass(pg_temp.mnl(52, '12:10')) -> 'jobs') x where x ->> 'id' = (pg_temp.dc('zz-sg-pd@test.invalid')).id::text),
          'ending 1: with lock_writes on, the job deletes it from the lock');
-- 17. REVIEW FIXES (25 Dec), then the 6-hour rule's endings (days 76 to 96, after fix 6): a tight turnover still alerts; a held check-out is never late_not_on_lock as well; a missing booking's code used before its
--     end is held there too; a kept code covering a stay stops its no-code reminders. Made-up stays far ahead (days 56 to 74), same savepoint.
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, checkin_time, guest_name)
select 'db500000-0000-4000-8000-0000000000a1', v.uid, 'airbnb', 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.cit, v.name
from (values
  ('zz-sg-ta@test.invalid', 56, 58, null::time, 'Ta Alpha'),    -- used before check-out; the next guest arrives 30 minutes after it: a tight turnover
  ('zz-sg-tb@test.invalid', 58, 60, time '12:30', 'Tb Bravo'),  -- arrives at 12:30 the day A leaves
  ('zz-sg-tc@test.invalid', 62, 64, null, 'Tc Charlie'),        -- held with lock_writes off: the lock lacks the held end
  ('zz-sg-td@test.invalid', 66, 68, null, 'Td Delta'),          -- its booking goes missing; used before its end; ending 2: marked checked out
  ('zz-sg-te@test.invalid', 72, 74, null, 'Te Echo'),           -- its booking goes missing and is kept; Airbnb re-issues it unlinked (F)
  -- the 6-hour rule (owner 25 Dec 08:17): each held, then one ending
  ('zz-sg-ua@test.invalid', 76, 78, null, 'Ua Alpha'),          -- ending 3: a sent turnover cleaning report (a mid-stay clean does not count)
  ('zz-sg-ub@test.invalid', 80, 82, null, 'Ub Bravo'),          -- ending 3: Mark room ready (an older ready mark from its arrival day does not count)
  ('zz-sg-ud@test.invalid', 88, 90, null, 'Ud Delta'),          -- capped at the next guest's check-in (5 PM); ending 4: the next guest's code starts early
  ('zz-sg-ue@test.invalid', 90, 92, time '17:00', 'Ue Echo'),   -- arrives at 5 PM the day D leaves
  ('zz-sg-uf@test.invalid', 94, 96, null, 'Uf Foxtrot')         -- already marked checked out before the check-out: no hold at all
) v(uid, a, b, cit, name);
select pg_temp.pass(pg_temp.mnl(55, '09:00')) is not null as passed;
update public.door_codes set lock_status = 'on_lock', on_lock_at = now(), ttlock_pwd_id = 950000 + code::int
 where (stay_uid like 'zz-sg-t_@test.invalid' or stay_uid like 'zz-sg-u_@test.invalid') and removed_at is null;
select ok((select count(*) = 5 from public.door_codes where stay_uid like 'zz-sg-t_@test.invalid' and removed_at is null and lock_status = 'on_lock')
          and (select count(*) = 5 from public.door_codes where stay_uid like 'zz-sg-u_@test.invalid' and removed_at is null and lock_status = 'on_lock')
          and (select valid_from = pg_temp.mnl(58, '12:00') from pg_temp.dc('zz-sg-tb@test.invalid')), 'fixes: ten codes on the lock; B''s starts as A''s ends (12:30 rounded down)');
-- fix 2: a tight turnover (the next code starts at the check-out: B's 12:30 is rounded down to 12:00): no hold, it ends on the clock, but one alert says the code was used just before it
update public.door_codes set last_used_at = pg_temp.mnl(58, '11:30') where stay_uid = 'zz-sg-ta@test.invalid' and removed_at is null;
select set_config('sg.t1', pg_temp.pass(pg_temp.mnl(58, '11:52'))::text, true);
select ok((select co_hold_since is null and valid_to = pg_temp.mnl(58, '12:00') from pg_temp.dc('zz-sg-ta@test.invalid'))
          and not exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-ta@test.invalid')).id and e.kind = 'checkout_held'),
          'fix 2: a tight turnover: no hold, the code still ends at check-out');
select ok((select count(*) = 1 and bool_and(x ->> 'ref' like '%:tight') from jsonb_array_elements(pg_temp.alerts(current_setting('sg.t1')::jsonb, 'checkout_recent_use')) x
            where x ->> 'stay_uid' = 'zz-sg-ta@test.invalid'), 'fix 2: still one checkout_recent_use alert, marked tight (ref :tight)');
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(58, '11:58')), 'checkout_recent_use'), '', 'fix 2: the tight alert is said once');
select ok((select valid_from = pg_temp.mnl(58, '12:00') from pg_temp.dc('zz-sg-tb@test.invalid')), 'fix 2: the next guest''s code is untouched');
-- fix 3: a check-out held while lock_writes is off: the one checkout_recent_use alert only, never late_not_on_lock on top; no next guest: 6 hours, then it
--        ends by itself at the held end
update public.door_codes set last_used_at = pg_temp.mnl(64, '11:40') where stay_uid = 'zz-sg-tc@test.invalid' and removed_at is null;
select set_config('sg.t2', pg_temp.pass(pg_temp.mnl(64, '11:52'))::text, true);
select ok((select co_hold_since is not null and valid_to = pg_temp.mnl(64, '18:00') and lock_end_was = pg_temp.mnl(64, '12:00') and lock_status = 'pending'
             from pg_temp.dc('zz-sg-tc@test.invalid')), 'fix 3: held, the lock still has the check-out end (lock_writes off)');
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(64, '12:05')), 'late_not_on_lock'), '', 'fix 3: no late_not_on_lock for the held check-out');
update public.door_code_nudges set sent_at = pg_temp.mnl(64, '11:53') where reason = 'checkout_recent_use' and stay_uid = 'zz-sg-tc@test.invalid' and sent_at is null;
select set_config('sg.t3', pg_temp.pass(pg_temp.mnl(64, '12:53'))::text, true);
select ok(pg_temp.uids(current_setting('sg.t3')::jsonb, 'late_not_on_lock') = '' and pg_temp.uids(current_setting('sg.t3')::jsonb, 'checkout_recent_use') = '',
          'fix 3: an hour on, nothing more (no repeat, no late_not_on_lock)');
select ok(not exists (select 1 from public.door_code_nudges n where n.reason = 'late_not_on_lock' and n.stay_uid = 'zz-sg-tc@test.invalid'),
          'fix 3: no late_not_on_lock claim was ever made for it');
select ok((select removed_at is null from pg_temp.dc('zz-sg-tc@test.invalid')) and pg_temp.pass(pg_temp.mnl(64, '17:59')) is not null
          and (select removed_at is null from pg_temp.dc('zz-sg-tc@test.invalid')), '6-hour rule: still held a minute before the held end (nothing ended it)');
select pg_temp.pass(pg_temp.mnl(64, '18:01')) is not null as passed;
select ok((select removed_reason = 'ended' and removed_at = pg_temp.mnl(64, '18:01') from pg_temp.dc('zz-sg-tc@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-tc@test.invalid')).id and e.kind = 'removed'
                        and e.detail = '{"reason": "ended"}'::jsonb),
          '6-hour rule: no ending came, it ends by itself at check-out + 6 hours (the routine end)');
-- fix 5: a missing booking's code used in the hour before its end is held at that end too (not ended on the clock)
update public.calendar_events set status = 'cancelled' where uid = 'zz-sg-td@test.invalid';
select pg_temp.pass(pg_temp.mnl(67, '09:00')) is not null as passed;
update public.door_codes set last_used_at = pg_temp.mnl(68, '11:45') where stay_uid = 'zz-sg-td@test.invalid' and removed_at is null;
select set_config('sg.t4', pg_temp.pass(pg_temp.mnl(68, '11:52'))::text, true);
select ok((select missing_since is not null and co_hold_since = pg_temp.mnl(68, '11:52') and co_end_was = pg_temp.mnl(68, '12:00') and co_hold_to = pg_temp.mnl(68, '18:00')
                  and valid_to = pg_temp.mnl(68, '18:00') and removed_at is null and lock_status = 'pending' from pg_temp.dc('zz-sg-td@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-td@test.invalid')).id and e.kind = 'checkout_held'),
          'fix 5: a missing booking''s code used before its end is held (6 hours at most), history checkout_held');
select is(pg_temp.uids(current_setting('sg.t4')::jsonb, 'checkout_recent_use'), 'zz-sg-td@test.invalid', 'fix 5: alert checkout_recent_use');
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
select set_config('sg.t5', pg_temp.pass(pg_temp.mnl(68, '12:10'))::text, true);
select ok((select removed_at is null from pg_temp.dc('zz-sg-td@test.invalid')) and pg_temp.jobs(current_setting('sg.t5')::jsonb, 'zz-sg-td@test.invalid') = 'change',
          'fix 5: still there after its end; with lock_writes on the job moves the end on the lock');
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
update public.door_code_nudges set sent_at = pg_temp.mnl(68, '11:53') where reason = 'checkout_recent_use' and stay_uid = 'zz-sg-td@test.invalid' and sent_at is null;
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(68, '12:53')), 'checkout_recent_use'), '', 'fix 5: one notice only (no hourly repeat)');
select pg_temp.who('db600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok(public.staff_door_code_keep_v1('zz-sg-td@test.invalid') @> '{"ok": true}', 'fix 5: Keep code (for the missing booking)');
reset role;
select ok((select missing_answer_at is not null and co_hold_since is not null and removed_at is null from pg_temp.dc('zz-sg-td@test.invalid')),
          'fix 5: Keep answers the missing booking; the held check-out goes on (it ends by itself)');
-- ENDING 2 for a missing booking's held code: the unit card's Check-out mark for its stay (staff_stay_marks checked_out) at 3 PM
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-tdtestinvalid', 'checked_out', 'stay', 'done', 'db600000-0000-4000-8000-0000000000a2', pg_temp.mnl(68, '15:00'));
select ok(pg_temp.pass(pg_temp.mnl(68, '14:00')) is not null and (select removed_at is null from pg_temp.dc('zz-sg-td@test.invalid')),
          'ending 2: not before the mark');
select pg_temp.pass(pg_temp.mnl(68, '15:05')) is not null as passed;
select ok((select removed_reason = 'ended' and removed_at = pg_temp.mnl(68, '15:05') from pg_temp.dc('zz-sg-td@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-td@test.invalid')).id and e.kind = 'removed'
                        and e.detail @> '{"ended_by": "checked_out", "how": "mark", "held": "checkout"}'),
          'ending 2: the Check-out mark ends the missing booking''s held code by itself (history: ended_by checked_out, mark)');
-- fix 6: a kept code (Keep code on a missing booking, on the lock) covering a re-issued stay's days: no no-code reminders for that stay
update public.calendar_events set status = 'cancelled' where uid = 'zz-sg-te@test.invalid';
select pg_temp.pass(pg_temp.mnl(69, '09:00')) is not null as passed;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-tf@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 72, public.manila_today() + 74, 'Te Echo');
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(70, '15:00')), 'no_code_48h'), 'zz-sg-tf@test.invalid',
          'fix 6: before anyone answers, the re-issued stay gets its no-code reminder (as drawn)');
select ok(not exists (select 1 from public.door_codes where stay_uid = 'zz-sg-tf@test.invalid'), 'fix 6: and no second code is made by itself');
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_keep_v1('zz-sg-te@test.invalid') @> '{"ok": true}', 'fix 6: Keep code on the missing booking');
reset role;
select set_config('sg.t6', pg_temp.pass(pg_temp.mnl(71, '15:00'))::text, true);
select is(pg_temp.uids(current_setting('sg.t6')::jsonb, 'no_code_24h') || pg_temp.uids(current_setting('sg.t6')::jsonb, 'no_code_48h'), '',
          'fix 6: once the kept code covers its days, no no-code reminder for the re-issued stay');
select ok((select claimed_at = '-infinity' from public.door_code_nudges where reason = 'no_code_48h' and stay_uid = 'zz-sg-tf@test.invalid'),
          'fix 6: its unsent reminder is dropped');
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(72, '08:05')), 'no_code_today'), '', 'fix 6: none on the arrival day either');
update public.door_codes set lock_status = 'pending' where stay_uid = 'zz-sg-te@test.invalid' and removed_at is null;
select is(pg_temp.uids(pg_temp.pass(pg_temp.mnl(72, '09:05')), 'no_code_today'), 'zz-sg-tf@test.invalid',
          'fix 6: a kept code that is not on the lock does not count (the reminder comes back)');
-- ENDING 3 (the report): U-A held at check-out, then a sent turnover cleaning report (cleaning_sessions) at 1 PM; a mid-stay clean just before does not count
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
update public.door_codes set last_used_at = pg_temp.mnl(78, '11:30') where stay_uid = 'zz-sg-ua@test.invalid' and removed_at is null;
select pg_temp.pass(pg_temp.mnl(78, '11:52')) is not null as passed;
select ok((select co_hold_since is not null and co_hold_to = pg_temp.mnl(78, '18:00') from pg_temp.dc('zz-sg-ua@test.invalid')), 'ending 3: U-A held (6 hours, no next guest)');
insert into public.cleaning_sessions(submission_id, cleaner_name, cleaned_at, property_id, cleaning_type, checkout_date)
values ('zz-sg-mid', 'Cleaner A', pg_temp.mnl(78, '12:20'), 'db500000-0000-4000-8000-0000000000a1', 'mid_stay', null);
select ok(pg_temp.pass(pg_temp.mnl(78, '12:30')) is not null and (select removed_at is null from pg_temp.dc('zz-sg-ua@test.invalid')),
          'ending 3: a mid-stay clean is not the unit declared ready');
insert into public.cleaning_sessions(submission_id, cleaner_name, cleaned_at, property_id, cleaning_type, checkout_date)
values ('zz-sg-turn', 'Cleaner A', pg_temp.mnl(78, '13:00'), 'db500000-0000-4000-8000-0000000000a1', 'turnover', public.manila_today() + 78);
select set_config('sg.u1', pg_temp.pass(pg_temp.mnl(78, '13:05'))::text, true);
select ok((select removed_reason = 'ended' and removed_at = pg_temp.mnl(78, '13:05') from pg_temp.dc('zz-sg-ua@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-ua@test.invalid')).id and e.kind = 'removed'
                        and e.detail @> '{"ended_by": "room_ready", "how": "report"}')
          and (select x ->> 'op' = 'delete' from jsonb_array_elements(current_setting('sg.u1')::jsonb -> 'jobs') x where x ->> 'id' = (pg_temp.dc('zz-sg-ua@test.invalid')).id::text),
          'ending 3: the cleaning report ends it by itself (history: room_ready, report); with lock_writes on the job deletes it from the lock');
select ok(not exists (select 1 from public.door_code_nudges n where n.stay_uid = 'zz-sg-ua@test.invalid' and n.reason = 'checkout_recent_use' and n.sent_at is null and n.claimed_at > '-infinity'),
          'ending 3: its unsent alert is dropped');
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
-- ENDING 3: U-B, the room marked ready (Mark room ready: staff_stay_marks room_ready, the day as its key). The ready mark from its own arrival day does not count.
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', (public.manila_today() + 80)::text, 'room_ready', (public.manila_today() + 80)::text, 'ready', 'db600000-0000-4000-8000-0000000000a3', pg_temp.mnl(80, '10:00'));
update public.door_codes set last_used_at = pg_temp.mnl(82, '11:15') where stay_uid = 'zz-sg-ub@test.invalid' and removed_at is null;
select set_config('sg.u2', pg_temp.pass(pg_temp.mnl(82, '11:52'))::text, true);
select ok((select co_hold_since is not null and co_hold_to = pg_temp.mnl(82, '18:00') and removed_at is null from pg_temp.dc('zz-sg-ub@test.invalid'))
          and pg_temp.uids(current_setting('sg.u2')::jsonb, 'checkout_recent_use') = 'zz-sg-ub@test.invalid',
          'ending 3: U-B held (an older ready mark from its arrival day does not count), one alert');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', (public.manila_today() + 82)::text, 'room_ready', (public.manila_today() + 82)::text, 'ready', 'db600000-0000-4000-8000-0000000000a3', pg_temp.mnl(82, '14:20'));
select pg_temp.pass(pg_temp.mnl(82, '14:25')) is not null as passed;
select ok((select removed_reason = 'ended' and removed_at = pg_temp.mnl(82, '14:25') from pg_temp.dc('zz-sg-ub@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-ub@test.invalid')).id and e.kind = 'removed'
                        and e.detail @> '{"ended_by": "room_ready", "how": "ready"}'),
          'ending 3: Mark room ready ends it by itself (history: ended_by room_ready, ready)');
-- the cap at the next guest: U-D's next guest arrives at 5 PM, before check-out + 6 hours; ENDING 4: the next guest's code starts early (Allow check-in now)
update public.door_codes set last_used_at = pg_temp.mnl(90, '11:40') where stay_uid = 'zz-sg-ud@test.invalid' and removed_at is null;
select pg_temp.pass(pg_temp.mnl(90, '11:52')) is not null as passed;
select ok((select co_hold_to = pg_temp.mnl(90, '17:00') and valid_to = pg_temp.mnl(90, '17:00') from pg_temp.dc('zz-sg-ud@test.invalid'))
          and (select valid_from = pg_temp.mnl(90, '17:00') from pg_temp.dc('zz-sg-ue@test.invalid')),
          '6-hour rule: capped at the next guest''s check-in (5 PM), never over the next code''s start');
update public.door_codes set allowed_at = pg_temp.mnl(90, '15:00') where stay_uid = 'zz-sg-ue@test.invalid' and removed_at is null;
select pg_temp.pass(pg_temp.mnl(90, '15:05')) is not null and pg_temp.pass(pg_temp.mnl(90, '15:06')) is not null as passed;
select ok((select valid_from <= pg_temp.mnl(90, '15:05') and removed_at is null from pg_temp.dc('zz-sg-ue@test.invalid'))
          and (select removed_reason = 'ended' and removed_at <= pg_temp.mnl(90, '15:06') from pg_temp.dc('zz-sg-ud@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-ud@test.invalid')).id and e.kind = 'removed'
                        and e.detail @> '{"ended_by": "next_guest", "how": "code_started"}'),
          'ending 4: the next guest''s code started (Allow check-in now) ends the held code by itself (history: ended_by next_guest, code_started)');
-- already checked out before the check-out: nothing to hold (no hold, no alert), it ends on the clock
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-uftestinvalid', 'checked_out', 'stay', 'done', 'db600000-0000-4000-8000-0000000000a2', pg_temp.mnl(96, '11:40'));
update public.door_codes set last_used_at = pg_temp.mnl(96, '11:30') where stay_uid = 'zz-sg-uf@test.invalid' and removed_at is null;
select set_config('sg.u3', pg_temp.pass(pg_temp.mnl(96, '11:52'))::text, true);
select ok((select co_hold_since is null and valid_to = pg_temp.mnl(96, '12:00') from pg_temp.dc('zz-sg-uf@test.invalid'))
          and pg_temp.uids(current_setting('sg.u3')::jsonb, 'checkout_recent_use') = ''
          and not exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-uf@test.invalid')).id and e.kind = 'checkout_held'),
          '6-hour rule: already checked out at the check-out (after the last use): no hold, no alert, it ends on the clock');
-- 18. REVIEW FIXES 2 (25 Dec): ending 4 never on a test start or an early hand-set start; endings 2 and 3 only after the last use and for this turnover; a
--     code under a held change still held at check-out; a use in the last minutes seen before the code goes; a held code ends at its held end. Days 100-140.
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, checkin_time, guest_name)
select 'db500000-0000-4000-8000-0000000000a1', v.uid, 'airbnb', 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.cit, v.name
from (values
  ('zz-sg-va@test.invalid', 100, 102, null::time, 'Va Alpha'),   -- held; the next guest's code opens for a cleaner's test: not ending 4
  ('zz-sg-vb@test.invalid', 102, 104, time '17:00', 'Vb Bravo'), -- arrives at 5 PM the day A leaves
  ('zz-sg-vc@test.invalid', 106, 108, null, 'Vc Charlie'),       -- the next code was set by hand on the lock from 10 AM: held all the same
  ('zz-sg-vd@test.invalid', 108, 110, null, 'Vd Delta'),         -- that next stay (2 PM)
  ('zz-sg-wa@test.invalid', 114, 116, null, 'Wa Alpha'),         -- marked checked out, then the code used again: held; endings 2/3 after the last use only
  ('zz-sg-wb@test.invalid', 120, 122, null, 'Wb Bravo'),         -- its check-out moved earlier during the stay (held change), then used before its own end
  ('zz-sg-wc@test.invalid', 126, 128, null, 'Wc Charlie'),       -- missing booking, used 3 minutes before its end (not read yet)
  ('zz-sg-wd@test.invalid', 130, 132, null, 'Wd Delta'),         -- a change waiting for the lock, used 4 minutes before its end (not read yet)
  ('zz-sg-we@test.invalid', 134, 136, null, 'We Echo'),          -- a change waiting for the lock, no read comes: it ends 10 minutes after its end
  ('zz-sg-wf@test.invalid', 138, 140, null, 'Wf Foxtrot')        -- held, the lock takes the held end: it ends at the held end (no 12 hours more)
) v(uid, a, b, cit, name);
select pg_temp.pass(pg_temp.mnl(99, '09:00')) is not null as passed;
update public.door_codes set lock_status = 'on_lock', on_lock_at = now(), ttlock_pwd_id = 960000 + code::int
 where (stay_uid like 'zz-sg-v_@test.invalid' or stay_uid like 'zz-sg-w_@test.invalid') and removed_at is null;
select ok((select count(*) = 10 from public.door_codes where (stay_uid like 'zz-sg-v_@test.invalid' or stay_uid like 'zz-sg-w_@test.invalid') and removed_at is null
             and lock_status = 'on_lock'), 'fixes 2: ten codes on the lock');
-- fix 1: V-A held to the next guest's check-in (5 PM); then the next guest's code opens for a cleaner's test (start_why test, from noon)
update public.door_codes set last_used_at = pg_temp.mnl(102, '11:40') where stay_uid = 'zz-sg-va@test.invalid' and removed_at is null;
select pg_temp.pass(pg_temp.mnl(102, '11:52')) is not null as passed;
select ok((select co_hold_to = pg_temp.mnl(102, '17:00') from pg_temp.dc('zz-sg-va@test.invalid')), 'fix 1: V-A held to the next guest''s check-in (5 PM)');
update public.door_codes set test_open_at = pg_temp.mnl(102, '12:20') where stay_uid = 'zz-sg-vb@test.invalid' and removed_at is null;
select pg_temp.pass(pg_temp.mnl(102, '12:22')) is not null and pg_temp.pass(pg_temp.mnl(102, '12:25')) is not null as passed;
select ok((select start_why = 'test' and valid_from = pg_temp.mnl(102, '12:00') from pg_temp.dc('zz-sg-vb@test.invalid'))
          and (select removed_at is null and co_hold_since is not null from pg_temp.dc('zz-sg-va@test.invalid')),
          'fix 1: the next code opened for a cleaner''s test is not the next guest in: the hold goes on');
select is(public.door_code_checkout_cap_v1('db500000-0000-4000-8000-0000000000a1', 'zz-sg-va@test.invalid', pg_temp.mnl(102, '12:00')), pg_temp.mnl(102, '17:00'),
          'fix 1: the cap never counts a test start (it stays the next check-in, not a tight turnover)');
-- fix 1: an early start set by hand on the lock for the next stay (10 AM, before V-C's noon check-out) is not the next guest in
update public.door_codes set window_hand_key = public.door_code_stay_key_v1('db500000-0000-4000-8000-0000000000a1', 'zz-sg-vd@test.invalid'),
       valid_from = pg_temp.mnl(108, '10:00') where stay_uid = 'zz-sg-vd@test.invalid' and removed_at is null;
update public.door_codes set last_used_at = pg_temp.mnl(108, '11:30') where stay_uid = 'zz-sg-vc@test.invalid' and removed_at is null;
select set_config('sg.v1', pg_temp.pass(pg_temp.mnl(108, '11:52'))::text, true);
select ok((select co_hold_since is not null and co_hold_to = pg_temp.mnl(108, '14:00') from pg_temp.dc('zz-sg-vc@test.invalid'))
          and (select valid_from = pg_temp.mnl(108, '10:00') from pg_temp.dc('zz-sg-vd@test.invalid'))
          and pg_temp.uids(current_setting('sg.v1')::jsonb, 'checkout_recent_use') = 'zz-sg-vc@test.invalid',
          'fix 1: an earlier hand-set start of the next code does not end the hold: held to the next check-in (2 PM), one alert');
select ok(public.door_code_checkout_over_v1('db500000-0000-4000-8000-0000000000a1', 'zz-sg-vc@test.invalid', pg_temp.mnl(108, '12:00'), pg_temp.mnl(108, '14:00'),
            pg_temp.mnl(108, '13:00'), pg_temp.mnl(108, '11:30')) is null, 'fix 1: ending 4 counts only a next code started at or after the check-out');
-- fix 2: W-A marked checked out at 11:20, then the code used at 11:40: someone came in after the mark, so it is held
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', 'zz-sg-watestinvalid', 'checked_out', 'stay', 'done', 'db600000-0000-4000-8000-0000000000a2', pg_temp.mnl(116, '11:20'));
update public.door_codes set last_used_at = pg_temp.mnl(116, '11:40') where stay_uid = 'zz-sg-wa@test.invalid' and removed_at is null;
select set_config('sg.w1', pg_temp.pass(pg_temp.mnl(116, '11:52'))::text, true);
select ok((select co_hold_since is not null and co_hold_to = pg_temp.mnl(116, '18:00') from pg_temp.dc('zz-sg-wa@test.invalid'))
          and pg_temp.uids(current_setting('sg.w1')::jsonb, 'checkout_recent_use') = 'zz-sg-wa@test.invalid',
          'fix 2: a Check-out mark before the last use does not count: held, one alert');
-- a ready mark keyed to another day and a report of an earlier turnover are not this turnover
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', (public.manila_today() + 115)::text, 'room_ready', (public.manila_today() + 115)::text, 'ready', 'db600000-0000-4000-8000-0000000000a3', pg_temp.mnl(116, '12:30'));
insert into public.cleaning_sessions(submission_id, cleaner_name, cleaned_at, property_id, cleaning_type, checkout_date)
values ('zz-sg-old-turn', 'Cleaner A', pg_temp.mnl(116, '12:40'), 'db500000-0000-4000-8000-0000000000a1', 'turnover', public.manila_today() + 114);
select ok(pg_temp.pass(pg_temp.mnl(116, '12:45')) is not null and (select removed_at is null from pg_temp.dc('zz-sg-wa@test.invalid')),
          'fix 2: a ready mark keyed to another day, or a report of an earlier turnover, does not end it');
-- the code used again at 1 PM; this turnover's ready mark (12:50) and report (12:55) came before that use: they do not end it
update public.door_codes set last_used_at = pg_temp.mnl(116, '13:00') where stay_uid = 'zz-sg-wa@test.invalid' and removed_at is null;
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at)
values ('db500000-0000-4000-8000-0000000000a1', (public.manila_today() + 116)::text, 'room_ready', (public.manila_today() + 116)::text, 'ready', 'db600000-0000-4000-8000-0000000000a3', pg_temp.mnl(116, '12:50'));
insert into public.cleaning_sessions(submission_id, cleaner_name, cleaned_at, property_id, cleaning_type, checkout_date)
values ('zz-sg-wa-turn', 'Cleaner A', pg_temp.mnl(116, '12:55'), 'db500000-0000-4000-8000-0000000000a1', 'turnover', public.manila_today() + 116);
select ok(pg_temp.pass(pg_temp.mnl(116, '13:05')) is not null and (select removed_at is null from pg_temp.dc('zz-sg-wa@test.invalid')),
          'fix 2: room ready (mark or report) before the last use does not end it');
update public.staff_stay_marks set updated_at = pg_temp.mnl(116, '13:10') where stay_key = 'zz-sg-watestinvalid' and kind = 'checked_out';
select pg_temp.pass(pg_temp.mnl(116, '13:15')) is not null as passed;
select ok((select removed_reason = 'ended' and removed_at = pg_temp.mnl(116, '13:15') from pg_temp.dc('zz-sg-wa@test.invalid'))
          and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-sg-wa@test.invalid')).id and e.kind = 'removed'
                        and e.detail @> '{"ended_by": "checked_out", "how": "mark"}'),
          'fix 2: a Check-out mark after the last use ends it by itself');
-- fix 3: W-B's check-out moved a day earlier during the stay (held: the code keeps its end); used before its own end: still held at that end
update public.calendar_events set checkout_date = public.manila_today() + 121 where uid = 'zz-sg-wb@test.invalid';
select pg_temp.pass(pg_temp.mnl(121, '09:00')) is not null as passed;
select ok((select hold_since is not null and hold_to = pg_temp.mnl(121, '12:00') and valid_to = pg_temp.mnl(122, '12:00') from pg_temp.dc('zz-sg-wb@test.invalid')),
          'fix 3: the earlier check-out is held (the code keeps its own end)');
update public.door_codes set last_used_at = pg_temp.mnl(122, '11:40') where stay_uid = 'zz-sg-wb@test.invalid' and removed_at is null;
select set_config('sg.w2', pg_temp.pass(pg_temp.mnl(122, '11:52'))::text, true);
select ok((select co_hold_since is not null and co_end_was = pg_temp.mnl(122, '12:00') and co_hold_to = pg_temp.mnl(122, '18:00') and valid_to = pg_temp.mnl(122, '18:00')
                  and hold_since is null from pg_temp.dc('zz-sg-wb@test.invalid'))
          and pg_temp.uids(current_setting('sg.w2')::jsonb, 'checkout_recent_use') = 'zz-sg-wb@test.invalid',
          'fix 3: under a held change, a use in the last hour still holds the code at its own end (the held check-out replaces the moot held change)');
-- fix 4: W-C's booking goes missing; its guest uses the code at 11:57, after the last read; the pass at noon keeps it until a read at or after noon
update public.calendar_events set status = 'cancelled' where uid = 'zz-sg-wc@test.invalid';
select pg_temp.pass(pg_temp.mnl(127, '09:00')) is not null as passed;
select ok(pg_temp.pass(pg_temp.mnl(128, '12:00')) is not null and (select removed_at is null and co_hold_since is null from pg_temp.dc('zz-sg-wc@test.invalid')),
          'fix 4: a missing booking''s code at its end waits for an entry read at or after the end');
update public.door_codes set last_used_at = pg_temp.mnl(128, '11:57') where stay_uid = 'zz-sg-wc@test.invalid' and removed_at is null;
update public.door_lock_status set entry_read_at = pg_temp.mnl(128, '12:01') where property_id = public.door_lock_property_v1(null);
select set_config('sg.w3', pg_temp.pass(pg_temp.mnl(128, '12:05'))::text, true);
select ok((select removed_at is null and co_hold_since = pg_temp.mnl(128, '12:05') and co_hold_to = pg_temp.mnl(128, '18:00') from pg_temp.dc('zz-sg-wc@test.invalid'))
          and pg_temp.uids(current_setting('sg.w3')::jsonb, 'checkout_recent_use') = 'zz-sg-wc@test.invalid',
          'fix 4: the read brings the 11:57 use: the missing booking''s code is held at its end');
-- fix 4: W-D waits for the lock (a change, lock_writes off); used at 11:56, not read yet: kept at noon, held once the read brings the use
update public.door_codes set lock_status = 'pending' where stay_uid = 'zz-sg-wd@test.invalid' and removed_at is null;
select ok(pg_temp.pass(pg_temp.mnl(132, '12:00')) is not null and (select removed_at is null from pg_temp.dc('zz-sg-wd@test.invalid')),
          'fix 4: a code on the lock waiting for a change, at its end: waits for an entry read at or after the end');
update public.door_codes set last_used_at = pg_temp.mnl(132, '11:56') where stay_uid = 'zz-sg-wd@test.invalid' and removed_at is null;
update public.door_lock_status set entry_read_at = pg_temp.mnl(132, '12:01') where property_id = public.door_lock_property_v1(null);
select pg_temp.pass(pg_temp.mnl(132, '12:04')) is not null as passed;
select ok((select removed_at is null and co_hold_since = pg_temp.mnl(132, '12:04') from pg_temp.dc('zz-sg-wd@test.invalid')), 'fix 4: then held for the use');
-- fix 4: W-E waits for the lock and no read comes (the lock unreachable): it ends 10 minutes after its end at the latest
update public.door_codes set lock_status = 'pending' where stay_uid = 'zz-sg-we@test.invalid' and removed_at is null;
select ok(pg_temp.pass(pg_temp.mnl(136, '12:05')) is not null and (select removed_at is null from pg_temp.dc('zz-sg-we@test.invalid'))
          and pg_temp.pass(pg_temp.mnl(136, '12:11')) is not null and (select removed_reason = 'ended' from pg_temp.dc('zz-sg-we@test.invalid')),
          'fix 4: no read after the end: it still ends, 10 minutes after its end at most');
-- fix 5: W-F held with lock_writes on; the lock takes the held end (on the lock); it ends at the held end, not 12 hours later
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
update public.door_codes set last_used_at = pg_temp.mnl(140, '11:40') where stay_uid = 'zz-sg-wf@test.invalid' and removed_at is null;
select set_config('sg.w4', pg_temp.pass(pg_temp.mnl(140, '11:52'))::text, true);
select is(pg_temp.jobs(current_setting('sg.w4')::jsonb, 'zz-sg-wf@test.invalid'), 'change', 'fix 5: held, the job moves the end on the lock');
select is(pg_temp.report(jsonb_build_object('lock', jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-sg-wf@test.invalid')).id, 'op', 'change', 'ok', true,
            'pwd_id', (pg_temp.dc('zz-sg-wf@test.invalid')).ttlock_pwd_id)))) ->> 'ok', 'true', 'fix 5: the lock has the held end');
select ok((select lock_status = 'on_lock' and valid_to = pg_temp.mnl(140, '18:00') from pg_temp.dc('zz-sg-wf@test.invalid')), 'fix 5: on the lock with the held end');
select set_config('sg.w5', pg_temp.pass(pg_temp.mnl(140, '18:01'))::text, true);
select ok((select removed_reason = 'ended' and removed_at = pg_temp.mnl(140, '18:01') from pg_temp.dc('zz-sg-wf@test.invalid'))
          and pg_temp.jobs(current_setting('sg.w5')::jsonb, 'zz-sg-wf@test.invalid') = 'delete',
          'fix 5: a held check-out ends at its held end (no 12 hours more), and goes off the lock');
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
rollback to savepoint s_picks;

-- 15. The feature switch
update public.app_settings set value = value || '{"enabled": false}'::jsonb where key = 'door_codes';
select pg_temp.who('db600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_codes_missing_v1() ->> 'reason', 'off', 'off: no list');
select is(public.staff_door_code_keep_v1('zz-sg-b@test.invalid') ->> 'reason', 'off', 'off: no Keep');
reset role;

select * from finish();
rollback;
