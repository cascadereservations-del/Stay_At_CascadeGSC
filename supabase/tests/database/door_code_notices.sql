-- door_code_notices_20270206: owner/admin hear about door code changes, and once about any stay in the next 7 days without a code (self-resolving).
-- MADE-UP property, people, stays and codes only (5294, 7361 and 4826 are invented). Inside begin/rollback. Every time is a Manila time on a day counted
-- from today, passed to door_codes_tick_v1 as p_now, so the suite reads the same whatever the hour it runs.
begin;
select plan(54);

-- 1. Shape and rights
select has_column('public', 'door_code_nudges', 'resolved_at', 'door_code_nudges.resolved_at exists');
select ok((select not attnotnull from pg_attribute where attrelid = 'public.door_code_nudges'::regclass and attname = 'resolved_at'), 'resolved_at is nullable (additive)');
select ok(not has_function_privilege(r, 'public.door_code_needs_code_v1(uuid,text,timestamptz)', 'execute')
          and not has_function_privilege(r, 'public.door_code_nudge_out_v1(text,text,text,uuid)', 'execute'), 'helpers: no grant to ' || r)
  from unnest(array['anon', 'authenticated', 'service_role']) r;
select ok(has_function_privilege('service_role', 'public.door_codes_tick_v1(timestamptz)', 'execute')
          and not has_function_privilege('authenticated', 'public.door_codes_tick_v1(timestamptz)', 'execute')
          and not has_function_privilege('anon', 'public.door_codes_tick_v1(timestamptz)', 'execute'), 'the server pass: service role only, as before');
select ok((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p where p.oid = 'public.door_codes_tick_v1(timestamptz)'::regprocedure),
          'the server pass: security definer, empty search_path');

-- 2. Fixture: one made-up property, four made-up accounts (owner, admin, cleaner, a switched-off admin), twelve made-up stays
insert into public.properties(id, name, is_active) values ('dd510000-0000-4000-8000-0000000000a1', 'Synthetic Door Notices', true);
insert into auth.users(id) select ('dd610000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 4) n;
insert into public.staff_access_profiles(user_id, role, disabled_at) values
  ('dd610000-0000-4000-8000-0000000000a1', 'owner', null), ('dd610000-0000-4000-8000-0000000000a2', 'admin', null),
  ('dd610000-0000-4000-8000-0000000000a3', 'cleaner', null), ('dd610000-0000-4000-8000-0000000000a4', 'admin', now() - interval '1 day');
insert into public.staff_property_access(user_id, property_id)
select ('dd610000-0000-4000-8000-0000000000a' || n)::uuid, 'dd510000-0000-4000-8000-0000000000a1' from generate_series(2, 4) n;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, guest_phone, checkin_time)
select 'dd510000-0000-4000-8000-0000000000a1', v.uid, v.src, 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.name, null, v.t
from (values
  ('zz-dn-a@test.invalid', 'airbnb',  2,  4, 'Reven Lagda', null::time),          -- no code: the reminder, then a code, a change, a cancel
  ('direct:dd810000-0000-4000-8000-0000000000b1', 'direct', 3, 5, 'Zb Bravo', null), -- direct: the job gives it a code by itself (no reminder)
  ('zz-dn-c@test.invalid', 'airbnb', 10, 12, 'Zc Far', null),                     -- 10 days away: nothing, until it moves nearer
  ('zz-dn-d@test.invalid', 'airbnb',  4,  6, 'Jackie Synth', null),               -- reminded, then cancelled
  ('zz-dn-e@test.invalid', 'airbnb',  1,  2, 'Cage Synth', null),                 -- reminded, moved away, moved back
  ('zz-dn-f@test.invalid', 'airbnb',  0,  2, 'Samuel Synth', null),               -- arrives today at the house time (2 PM)
  ('zz-dn-g@test.invalid', 'airbnb',  0,  1, 'Zg Early', '07:00'),                -- arrives today at 7 AM: in by 8 AM
  ('zz-dn-h@test.invalid', 'airbnb',  0,  3, 'Zh Marked', null),                  -- "Guest in" marked by hand
  ('zz-dn-i@test.invalid', 'airbnb', -1,  1, 'Zi Inside', null),                  -- in since yesterday
  ('zz-dn-j@test.invalid', 'airbnb',  5,  6, 'R3ven99 Num', null),                -- a name with digits in it
  ('zz-dn-k@test.invalid', 'airbnb', -2,  0, 'Justinas Synth', null),             -- in the house, leaves today: its code ends at check-out
  ('zz-dn-l@test.invalid', 'airbnb',  1,  3, 'Raymond Synth', null)               -- code set before the pass; the Sent reminder
) v(uid, src, a, b, name, t);
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by)
values ('dd510000-0000-4000-8000-0000000000a1', 'zz-dn-htestinvalid', 'checked_in', 'stay', 'done', 'dd610000-0000-4000-8000-0000000000a1');

create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.mnl(d integer, t time) returns timestamptz language sql stable as $$ select ((public.manila_today() + d) + t) at time zone 'Asia/Manila' $$;
create function pg_temp.mine(j jsonb, r text) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(n ->> 'stay_uid' order by n ->> 'stay_uid'), '[]'::jsonb) from jsonb_array_elements(j -> 'nudges') n
   where n ->> 'reason' = r and (n ->> 'stay_uid' like 'zz-dn-%' or n ->> 'stay_uid' = 'direct:dd810000-0000-4000-8000-0000000000b1') $$;
create function pg_temp.upd(j jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(jsonb_build_object('uid', n ->> 'stay_uid', 'what', n ->> 'what') order by n ->> 'stay_uid', n ->> 'what'), '[]'::jsonb)
    from jsonb_array_elements(j -> 'nudges') n where n ->> 'reason' = 'code_update' and (n ->> 'stay_uid' like 'zz-dn-%' or n ->> 'stay_uid' like 'direct:dd81%') $$;
create function pg_temp.sent(j jsonb) returns void language sql as $$
  select null::void from (select public.door_codes_report_v1(jsonb_build_object('nudges_sent',
    coalesce((select jsonb_agg(jsonb_build_object('reason', n ->> 'reason', 'ref', n ->> 'ref')) from jsonb_array_elements(j -> 'nudges') n), '[]'::jsonb)))) x $$;

-- 3. Codes set before the first pass: owner sets Raymond's (tomorrow); the stay leaving today has one from before (made here directly)
select pg_temp.who('dd610000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_set_v1('zz-dn-l@test.invalid', '4826') ->> 'code', '4826', 'owner sets a code for tomorrow''s stay');
reset role;
select lives_ok($$select public.door_code_put_v1('dd510000-0000-4000-8000-0000000000a1', 'zz-dn-k@test.invalid', '3719', 'custom', null, 'dd610000-0000-4000-8000-0000000000a1')$$,
                'the stay in the house has a code');

-- 4. The first pass, lock writes off (as live): the reminder for every stay in the next 7 days without a code, in one pass; code updates
set local role service_role;
select set_config('dn.t1', public.door_codes_tick_v1(pg_temp.mnl(0, '08:00'))::text, true);
reset role;
select ok(current_setting('dn.t1')::jsonb @> '{"lock_writes": false, "jobs": []}', 'lock writes are off: no lock work, the reminder still runs');
select is(pg_temp.mine(current_setting('dn.t1')::jsonb, 'airbnb_no_code'),
          '["zz-dn-a@test.invalid", "zz-dn-d@test.invalid", "zz-dn-e@test.invalid", "zz-dn-f@test.invalid", "zz-dn-j@test.invalid"]'::jsonb,
          'reminder: the stays in the next 7 days with no code, all in this one pass (batched into one push by the job)');
select ok(not (pg_temp.mine(current_setting('dn.t1')::jsonb, 'airbnb_no_code') ? 'zz-dn-c@test.invalid'), 'not a stay 10 days away');
select ok(not (pg_temp.mine(current_setting('dn.t1')::jsonb, 'airbnb_no_code') ?| array['zz-dn-g@test.invalid', 'zz-dn-h@test.invalid', 'zz-dn-i@test.invalid', 'zz-dn-k@test.invalid']),
          'never a stay already in: check-in time passed today, "Guest in" marked, in since yesterday, leaving today');
select ok(not (pg_temp.mine(current_setting('dn.t1')::jsonb, 'airbnb_no_code') ?| array['direct:dd810000-0000-4000-8000-0000000000b1', 'zz-dn-l@test.invalid']),
          'not a stay with a code (the direct stay got one in the same pass; Raymond''s was set by the owner)');
select is((select n - 'ref' from jsonb_array_elements(current_setting('dn.t1')::jsonb -> 'nudges') n where n ->> 'stay_uid' = 'zz-dn-a@test.invalid'),
          jsonb_build_object('reason', 'airbnb_no_code', 'stay_uid', 'zz-dn-a@test.invalid', 'first', 'Reven', 'from', public.manila_today() + 2, 'to', public.manila_today() + 4),
          'the reminder carries the first name and the dates only');
select is((select n ->> 'first' from jsonb_array_elements(current_setting('dn.t1')::jsonb -> 'nudges') n where n ->> 'stay_uid' = 'zz-dn-j@test.invalid'), 'Rven',
          'a name with digits in it: the digits are taken out');
select is(pg_temp.upd(current_setting('dn.t1')::jsonb),
          '[{"uid": "direct:dd810000-0000-4000-8000-0000000000b1", "what": "set"}, {"uid": "zz-dn-k@test.invalid", "what": "set"}, {"uid": "zz-dn-l@test.invalid", "what": "set"}]'::jsonb,
          'code updates: the job''s code for the direct stay, and the two codes set by hand');
select is((select n ->> 'first' from jsonb_array_elements(current_setting('dn.t1')::jsonb -> 'nudges') n where n ->> 'reason' = 'code_update' and n ->> 'stay_uid' = 'zz-dn-l@test.invalid'),
          'Raymond', 'a code update names the guest''s first name');
select ok((select bool_and((select array_agg(k order by k) from jsonb_object_keys(n) k) <@ array['first', 'from', 'reason', 'ref', 'stay_uid', 'to', 'what'])
             from jsonb_array_elements(current_setting('dn.t1')::jsonb -> 'nudges') n), 'no other key in any nudge');
select ok((select bool_and(coalesce(n ->> 'first', '') !~ '[0-9]' and coalesce(n ->> 'what', '') !~ '[0-9]') from jsonb_array_elements(current_setting('dn.t1')::jsonb -> 'nudges') n),
          'no digit in a name or a word');
select ok(not exists (select 1 from public.door_codes d, jsonb_array_elements(current_setting('dn.t1')::jsonb -> 'nudges') n
                       where d.code is not null and position(d.code in (n - 'ref' - 'stay_uid' - 'from' - 'to')::text) > 0),
          'no code''s digits anywhere in what the job gets to say');

-- 5. Once only
set local role service_role;
select set_config('dn.t2', public.door_codes_tick_v1(pg_temp.mnl(0, '08:05'))::text, true);
reset role;
select is(pg_temp.mine(current_setting('dn.t2')::jsonb, 'airbnb_no_code'), '[]'::jsonb, 'a second pass: no reminder said twice');
select is(pg_temp.upd(current_setting('dn.t2')::jsonb), '[]'::jsonb, 'a second pass: no code update said twice');
-- the job reports what went, all but Reven's reminder (left unsent, to show a resolved claim is never taken again)
select pg_temp.sent(jsonb_build_object('nudges', (select jsonb_agg(n) from jsonb_array_elements(current_setting('dn.t1')::jsonb -> 'nudges') n
                                                   where not (n ->> 'reason' = 'airbnb_no_code' and n ->> 'stay_uid' = 'zz-dn-a@test.invalid'))));
select is((select count(*)::int from public.door_code_nudges where sent_at is null and (stay_uid like 'zz-dn-%' or stay_uid like 'direct:dd81%')), 1, 'all went but one');

-- 6. It clears by itself: a code set, the booking cancelled, the dates moved away
select pg_temp.who('dd610000-0000-4000-8000-0000000000a2');
set local role authenticated;
select is(public.staff_door_code_set_v1('zz-dn-a@test.invalid', '5294') ->> 'code', '5294', 'admin sets Reven''s code');
reset role;
update public.calendar_events set status = 'cancelled' where uid = 'zz-dn-d@test.invalid';
update public.calendar_events set checkin_date = public.manila_today() + 12, checkout_date = public.manila_today() + 13 where uid = 'zz-dn-e@test.invalid';
update public.calendar_events set checkin_date = public.manila_today() + 5, checkout_date = public.manila_today() + 6 where uid = 'zz-dn-c@test.invalid';
set local role service_role;
select set_config('dn.t3', public.door_codes_tick_v1(pg_temp.mnl(0, '09:30'))::text, true);
reset role;
select ok((select resolved_at = pg_temp.mnl(0, '09:30') from public.door_code_nudges where reason = 'airbnb_no_code' and stay_uid = 'zz-dn-a@test.invalid'),
          'code set: the reminder is marked resolved');
select ok((select resolved_at is not null from public.door_code_nudges where reason = 'airbnb_no_code' and stay_uid = 'zz-dn-d@test.invalid'), 'booking cancelled: resolved');
select ok((select resolved_at is not null from public.door_code_nudges where reason = 'airbnb_no_code' and stay_uid = 'zz-dn-e@test.invalid'), 'dates moved past 7 days: resolved');
select ok((select bool_and(resolved_at is null) from public.door_code_nudges where reason = 'airbnb_no_code' and stay_uid in ('zz-dn-f@test.invalid', 'zz-dn-j@test.invalid')),
          'the stays still without a code stay open');
select is(pg_temp.mine(current_setting('dn.t3')::jsonb, 'airbnb_no_code'), '["zz-dn-c@test.invalid"]'::jsonb,
          'only the stay that moved into the 7 days is said; Reven''s unsent reminder is resolved, so it is not taken again after the hour');
select is(pg_temp.upd(current_setting('dn.t3')::jsonb), '[{"uid": "zz-dn-a@test.invalid", "what": "set"}]'::jsonb, 'and the admin''s new code is said once');
select pg_temp.sent(current_setting('dn.t3')::jsonb);
update public.calendar_events set checkin_date = public.manila_today() + 1, checkout_date = public.manila_today() + 2 where uid = 'zz-dn-e@test.invalid';
set local role service_role;
select is(pg_temp.mine(public.door_codes_tick_v1(pg_temp.mnl(0, '09:35')), 'airbnb_no_code'), '[]'::jsonb, 'moved back into the 7 days: not said again (once per stay)');
reset role;
select ok(public.door_code_needs_code_v1('dd510000-0000-4000-8000-0000000000a1', 'zz-dn-e@test.invalid', pg_temp.mnl(0, '09:35')),
          '(it still needs a code: the app''s Needs you row shows it)');

-- 7. Changed, cancelled, ended
select pg_temp.who('dd610000-0000-4000-8000-0000000000a2');
set local role authenticated;
select is(public.staff_door_code_set_v1('zz-dn-a@test.invalid', '7361') ->> 'code', '7361', 'admin changes Reven''s code');
reset role;
set local role service_role;
select set_config('dn.t4', public.door_codes_tick_v1(pg_temp.mnl(0, '09:40'))::text, true);
reset role;
select is(pg_temp.upd(current_setting('dn.t4')::jsonb), '[{"uid": "zz-dn-a@test.invalid", "what": "changed"}]'::jsonb,
          'a changed code: one notice (not a second one for the old code it replaced)');
select is((select n ->> 'first' from jsonb_array_elements(current_setting('dn.t4')::jsonb -> 'nudges') n where n ->> 'reason' = 'code_update'), 'Reven', 'with the first name');
select ok(not exists (select 1 from jsonb_array_elements(current_setting('dn.t4')::jsonb -> 'nudges') n where position('7361' in n::text) > 0 or position('5294' in n::text) > 0),
          'neither the new nor the old digits');
select pg_temp.sent(current_setting('dn.t4')::jsonb);
update public.calendar_events set status = 'cancelled' where uid = 'zz-dn-a@test.invalid';
set local role service_role;
select set_config('dn.t5', public.door_codes_tick_v1(pg_temp.mnl(0, '09:50'))::text, true);
reset role;
select is(pg_temp.upd(current_setting('dn.t5')::jsonb), '[{"uid": "zz-dn-a@test.invalid", "what": "cancelled"}]'::jsonb, 'booking cancelled: its code is removed, said once');
select is((select n ->> 'first' from jsonb_array_elements(current_setting('dn.t5')::jsonb -> 'nudges') n where n ->> 'reason' = 'code_update'), 'Reven',
          'the cancelled stay is still named (read from the booking whatever its status)');
select pg_temp.sent(current_setting('dn.t5')::jsonb);
set local role service_role;
select set_config('dn.t6', public.door_codes_tick_v1(pg_temp.mnl(0, '13:00'))::text, true);
reset role;
select is(pg_temp.upd(current_setting('dn.t6')::jsonb), '[{"uid": "zz-dn-k@test.invalid", "what": "removed"}]'::jsonb, 'the stay in the house checked out at noon: its code removed, said once');
select ok((select resolved_at is null from public.door_code_nudges where reason = 'airbnb_no_code' and stay_uid = 'zz-dn-f@test.invalid'),
          'Samuel arrives at 2 PM with no code: still open at 1 PM');
select pg_temp.sent(current_setting('dn.t6')::jsonb);

-- 8. The guest is in: the reminder clears; a code nobody needed to hear about: none
set local role service_role;
select set_config('dn.t7', public.door_codes_tick_v1(pg_temp.mnl(0, '14:30'))::text, true);
reset role;
select ok((select resolved_at = pg_temp.mnl(0, '14:30') from public.door_code_nudges where reason = 'airbnb_no_code' and stay_uid = 'zz-dn-f@test.invalid'),
          'check-in time passed: the guest is in, the reminder is resolved');
select pg_temp.sent(current_setting('dn.t7')::jsonb);
-- the lock refused the direct stay's generated code as a duplicate: a new code is drawn; code_clash says it, not a code update
select set_config('dn.b', (select id::text from public.door_codes where stay_uid = 'direct:dd810000-0000-4000-8000-0000000000b1' and removed_at is null), true);
select set_config('dn.l', (select id::text from public.door_codes where stay_uid = 'zz-dn-l@test.invalid' and removed_at is null), true);
set local role service_role;
select is((select jsonb_agg(n ->> 'reason') from jsonb_array_elements(public.door_codes_report_v1(jsonb_build_object('lock', jsonb_build_array(jsonb_build_object(
             'id', current_setting('dn.b'), 'op', 'add', 'ok', false, 'errcode', -3007, 'errmsg', 'duplicate')))) -> 'nudges') n), '["code_clash"]'::jsonb,
          'a refused duplicate: code_clash');
select is(pg_temp.upd(public.door_codes_tick_v1(pg_temp.mnl(0, '14:35'))), '[]'::jsonb, 'and no code update for the redrawn code');
-- the job adopts a hand-set code already on the lock for Raymond: nothing new to say
select lives_ok(format($$select public.door_codes_report_v2('{"lock": [{"id": "%s", "op": "add", "ok": true, "pwd_id": 910001, "adopted": true}]}')$$,
                       current_setting('dn.l')), 'the job adopts the code already on the lock');
select set_config('dn.t8', public.door_codes_tick_v1(pg_temp.mnl(0, '14:40'))::text, true);
select is(pg_temp.upd(current_setting('dn.t8')::jsonb), '[]'::jsonb, 'adopted: no second notice (the digits did not change)');
reset role;

-- 9. The Sent reminder clears itself too
select is(pg_temp.mine(current_setting('dn.t8')::jsonb, 'not_sent_24h'), '["zz-dn-l@test.invalid"]'::jsonb,
          'now on the lock, not sent, check-in tomorrow: the Sent reminder (as before)');
select pg_temp.who('dd610000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_sent_v1('zz-dn-l@test.invalid', true) ->> 'ok', 'true', 'owner marks it sent');
reset role;
set local role service_role;
select is(pg_temp.mine(public.door_codes_tick_v1(pg_temp.mnl(0, '16:30')), 'not_sent_24h'), '[]'::jsonb, 'not taken again after the hour');
reset role;
select ok((select resolved_at = pg_temp.mnl(0, '16:30') from public.door_code_nudges where reason = 'not_sent_24h' and stay_uid = 'zz-dn-l@test.invalid'), 'sent: resolved');

-- 10. The other alerts are as before: no name, no dates
select ok((select bool_and(not (n ? 'first') and not (n ? 'from') and not (n ? 'what')) from jsonb_array_elements(
             public.door_codes_report_v1('{"status": {"ok": true, "battery": 20, "gateway_online": true}}') -> 'nudges') n), 'the lock''s own alerts carry no stay details');

-- 11. Who hears: the phones of active owner/admin accounts with the alerts on (by role, from the accounts; nobody named)
insert into public.staff_push_subscriptions(user_id, endpoint, p256dh, auth, topics)
select ('dd610000-0000-4000-8000-0000000000a' || n)::uuid, 'https://push.example.invalid/dn' || n, repeat('p', 87), repeat('a', 22), array['paid', 'inbox', 'notices']
  from generate_series(1, 4) n;
set local role service_role;
select is((select array_agg(endpoint order by endpoint) from public.staff_push_inbox_recipients_v1() where endpoint like 'https://push.example.invalid/dn%'),
          array['https://push.example.invalid/dn1', 'https://push.example.invalid/dn2'], 'owner and admin only: not the cleaner, not a switched-off admin');
reset role;
update public.staff_access_profiles set role = 'admin' where user_id = 'dd610000-0000-4000-8000-0000000000a3';
set local role service_role;
select is((select count(*)::int from public.staff_push_inbox_recipients_v1() where endpoint like 'https://push.example.invalid/dn%'), 3,
          'an account given the admin role hears at once (no code change, no name)');
reset role;

-- 12. Switched off: nothing
update public.app_settings set value = value || '{"enabled": false}'::jsonb where key = 'door_codes';
update public.calendar_events set status = 'confirmed' where uid = 'zz-dn-d@test.invalid';
set local role service_role;
select ok(public.door_codes_tick_v1(pg_temp.mnl(0, '17:00')) @> '{"enabled": false, "nudges": []}', 'door codes off: no reminder, no notice');
reset role;

select * from finish();
rollback;
