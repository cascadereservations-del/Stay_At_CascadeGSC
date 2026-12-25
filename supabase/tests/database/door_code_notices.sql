-- door_code_notices_20270206: owner/admin hear when a stay's door code is added, changed, linked from the lock or removed (code_update): one notice per
-- stay, at most one per stay per 10 minutes, saying where the code stands now; never a code. The no-code reminders are door_code_safeguards' (unchanged).
-- MADE-UP property, people, stays, lock entries and codes only (Guest A is Ana; 4821, 6390, 7254, 3168, 5913 are invented).
-- Inside begin/rollback. Dates count from today in Manila; the passes run at now() plus minutes.
begin;
select plan(48);

-- 1. Shape and rights
select ok((select pg_get_constraintdef(c.oid) like '%''code_update''%' and pg_get_constraintdef(c.oid) like '%lock_code_ends_early%'
                  and pg_get_constraintdef(c.oid) like '%no_code_48h%' and pg_get_constraintdef(c.oid) like '%checkout_recent_use%'
             from pg_constraint c where c.conname = 'door_code_nudges_reason_check' and c.conrelid = 'public.door_code_nudges'::regclass),
          'the alert reasons: code_update added, every earlier reason kept');
select ok((select bool_and(not has_function_privilege(r, f, 'execute')) from unnest(array['authenticated', 'service_role', 'anon']) r,
             unnest(array['public.door_code_update_counts_v1(text,uuid,jsonb)', 'public.door_code_updates_due_v1(timestamptz)',
                          'public.door_code_update_out_v1(uuid,text,text)']) f),
          'the three helpers are internal');
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.oid in (
             'public.door_code_updates_due_v1(timestamptz)'::regprocedure, 'public.door_code_update_out_v1(uuid,text,text)'::regprocedure,
             'public.door_codes_tick_v1(timestamptz)'::regprocedure)),
          'security definer with an empty search_path');
select ok(has_function_privilege('service_role', 'public.door_codes_tick_v1(timestamptz)', 'execute')
          and not has_function_privilege('authenticated', 'public.door_codes_tick_v1(timestamptz)', 'execute')
          and not has_function_privilege('anon', 'public.door_codes_tick_v1(timestamptz)', 'execute'), 'the pass: the service role only, as before');
select ok((select d like '%door_code_updates_due_v1%' and d like '%door_lock_opens_v1%' and d like '%door_lock_list_due_v1%' and d like '%door_lock_protected_v1%'
                  and d like '%''backfill'', v_backfill%' and d like '%checkout_recent_use%' and d like '%no_code_today%'
             from (select pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) d) x),
          'the pass carries the code updates and every part of door_lock_codes and door_code_safeguards');

-- 2. Which events raise a code update
select ok(public.door_code_update_counts_v1('linked', null, '{"how": "lock"}') and public.door_code_update_counts_v1('taken_from_lock', null, '{}')
          and public.door_code_update_counts_v1('on_lock', null, '{"op": "add"}'), 'linked, taken from the lock, written to the lock: yes');
select ok(public.door_code_update_counts_v1('set', 'd2600000-0000-4000-8000-0000000000a1', '{"kind": "custom"}')
          and public.door_code_update_counts_v1('changed', 'd2600000-0000-4000-8000-0000000000a1', '{"kind": "custom"}'), 'set or changed by a person: yes');
select ok(not public.door_code_update_counts_v1('set', null, '{"kind": "generated"}') and not public.door_code_update_counts_v1('changed', null, '{"kind": "generated"}'),
          'a code the job drew by itself: no (a suggestion until it is on the lock)');
select ok(not public.door_code_update_counts_v1('changed', 'd2600000-0000-4000-8000-0000000000a1', '{"reason": "clash"}'), 'a code redrawn after a clash: no (code_clash says it)');
select ok(public.door_code_update_counts_v1('removed', 'd2600000-0000-4000-8000-0000000000a1', '{"reason": "cancelled", "confirmed_by": "tap"}')
          and public.door_code_update_counts_v1('removed', 'd2600000-0000-4000-8000-0000000000a1', '{"reason": "ended", "held": "checkout"}')
          and public.door_code_update_counts_v1('removed', null, '{"reason": "cancelled"}'), 'removed by a person, or for a cancelled booking: yes');
select ok(not public.door_code_update_counts_v1('removed', null, '{"reason": "ended"}')
          and not public.door_code_update_counts_v1('removed', 'd2600000-0000-4000-8000-0000000000a1', '{"reason": "changed"}')
          and not public.door_code_update_counts_v1('removed', null, '{"reason": "clash"}'),
          'the routine end at check-out, the old code a new one replaced: no');
select ok(not public.door_code_update_counts_v1('dates_moved', null, '{}') and not public.door_code_update_counts_v1('lock_gone', null, '{}')
          and not public.door_code_update_counts_v1('sent', 'd2600000-0000-4000-8000-0000000000a1', '{}') and not public.door_code_update_counts_v1('entry', null, '{}')
          and not public.door_code_update_counts_v1(null, null, null), 'dates moving, an entry gone from the list, Sent, a door opening: no');

-- 3. Fixture (this property is the lock's: the others are set inactive inside this transaction)
create function pg_temp.mnl(d integer, t time) returns timestamptz language sql stable as $$ select ((public.manila_today() + d) + t) at time zone 'Asia/Manila' $$;
update public.properties set is_active = false where id <> 'd2500000-0000-4000-8000-0000000000a1';
insert into public.properties(id, name, is_active) values ('d2500000-0000-4000-8000-0000000000a1', 'Synthetic Notices', true);
insert into auth.users(id) select ('d2600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 3) n;
insert into public.staff_access_profiles(user_id, role) values ('d2600000-0000-4000-8000-0000000000a1', 'owner'), ('d2600000-0000-4000-8000-0000000000a2', 'admin'),
  ('d2600000-0000-4000-8000-0000000000a3', 'cleaner');
insert into public.staff_property_access(user_id, property_id)
select ('d2600000-0000-4000-8000-0000000000a' || n)::uuid, 'd2500000-0000-4000-8000-0000000000a1' from generate_series(2, 3) n;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
select 'd2500000-0000-4000-8000-0000000000a1', v.uid, 'airbnb', 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.name
from (values
  ('zz-cn-a@test.invalid',  3,  5, 'Ana Alpha'),      -- Guest A: a code saved, then linked from the lock
  ('zz-cn-b@test.invalid',  6,  8, 'Ben Bravo'),      -- two codes typed in a row, then linked: one notice
  ('zz-cn-c@test.invalid',  9, 11, 'Cara Charlie'),   -- on the lock, then changed on the lock
  ('zz-cn-d@test.invalid', 12, 14, 'Dino Delta'),     -- on the lock; the booking is cancelled; an admin removes the code
  ('zz-cn-f@test.invalid', 15, 17, 'Fe Foxtrot'),     -- only the job's own code and a clash redraw: no notice
  ('zz-cn-g@test.invalid', 18, 20, 'G1l Golf')        -- a name with a digit: "a guest"
) v(uid, a, b, name);
create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
create function pg_temp.pass(p_at timestamptz) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_tick_v1(p_at); reset role; return v; end $$;
create function pg_temp.report(p jsonb) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_report_v4(p); reset role; return v; end $$;
-- the code updates of one pass
create function pg_temp.cu(t jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(x order by x ->> 'stay_uid'), '[]'::jsonb) from jsonb_array_elements(t -> 'nudges') x where x ->> 'reason' = 'code_update' $$;
create function pg_temp.cu1(t jsonb, u text) returns jsonb language sql immutable as $$
  select x from jsonb_array_elements(t -> 'nudges') x where x ->> 'reason' = 'code_update' and x ->> 'stay_uid' = u $$;
-- a person (the owner) saves a code; a lock entry; a link to it
create function pg_temp.put(u text, code text) returns uuid language sql as $$
  select public.door_code_put_v1('d2500000-0000-4000-8000-0000000000a1', u, code, 'custom', null, 'd2600000-0000-4000-8000-0000000000a1', 'changed') $$;
create function pg_temp.link(u text, pwd bigint, code text) returns uuid language plpgsql as $$
begin
  insert into public.door_lock_codes(property_id, pwd_id, name, pwd_type, start_at, end_at, kind)
  values ('d2500000-0000-4000-8000-0000000000a1', pwd, 'Made-up entry', 3, now(), now() + interval '30 days', 'unsorted') on conflict do nothing;
  return public.door_code_link_put_v1('d2500000-0000-4000-8000-0000000000a1', u, pwd, code, 'typed', 'd2600000-0000-4000-8000-0000000000a1', now());
end $$;

-- 4. The job's own codes: no notice
select set_config('cn.t0', pg_temp.pass(now())::text, true);
select ok((select count(*) = 6 from public.door_codes where property_id = 'd2500000-0000-4000-8000-0000000000a1' and removed_at is null and set_by is null),
          'the pass drew a code for each coming stay by itself (owner pick 2; pending while lock_writes is off)');
select is(pg_temp.cu(current_setting('cn.t0')::jsonb), '[]'::jsonb, 'no code update for the codes the job drew by itself');

-- 5. Guest A: a person saves a code -> one notice "saved"; once only
select pg_temp.put('zz-cn-a@test.invalid', '4821');
select set_config('cn.t1', pg_temp.pass(now() + interval '1 minute')::text, true);
select set_config('cn.a1', pg_temp.cu1(current_setting('cn.t1')::jsonb, 'zz-cn-a@test.invalid')::text, true);
select is(jsonb_array_length(pg_temp.cu(current_setting('cn.t1')::jsonb)), 1, 'one code update in the pass (Guest A only)');
select ok(current_setting('cn.a1')::jsonb @> jsonb_build_object('what', 'saved', 'first', 'Ana', 'from', public.manila_today() + 3, 'to', public.manila_today() + 5,
                                                                'tag', left(md5('zz-cn-a@test.invalid'), 12)),
          'Guest A: saved, her first name, the stay''s dates, the stay''s tag');
select ok(current_setting('cn.a1')::jsonb ->> 'ref' ~ ('^cu:' || left(md5('zz-cn-a@test.invalid'), 12) || ':[0-9]+$'), 'ref cu:<stay hash>:<event id>');
select ok(pg_temp.cu(current_setting('cn.t1')::jsonb)::text !~ '4821', 'never the code in the notice');
select is(pg_temp.cu(pg_temp.pass(now() + interval '2 minutes')), '[]'::jsonb, 'the same change is never told twice');

-- 6. Guest A: linked from the lock within 10 minutes -> waits; after 10 minutes one notice "on the lock"; the older unsent one is dropped
select pg_temp.link('zz-cn-a@test.invalid', 91001, '4821');
select is(pg_temp.cu(pg_temp.pass(now() + interval '6 minutes')), '[]'::jsonb, 'a newer change of the same stay waits: at most one notice per stay per 10 minutes');
select set_config('cn.t2', pg_temp.pass(now() + interval '12 minutes')::text, true);
select ok(pg_temp.cu1(current_setting('cn.t2')::jsonb, 'zz-cn-a@test.invalid') @> '{"what": "on_lock", "first": "Ana"}',
          'after 10 minutes: Guest A''s code is on the lock (linked from the lock)');
select ok((select count(*) = 2 and count(*) filter (where claimed_at = '-infinity' and sent_at is null) = 1
             from public.door_code_nudges where reason = 'code_update' and stay_uid = 'zz-cn-a@test.invalid'),
          'the older unsent notice of the same stay is dropped (never retried)');
select set_config('cn.aref', pg_temp.cu1(current_setting('cn.t2')::jsonb, 'zz-cn-a@test.invalid') ->> 'ref', true);
select is(pg_temp.report(jsonb_build_object('nudges_sent', jsonb_build_array(jsonb_build_object('reason', 'code_update', 'ref', current_setting('cn.aref'))))) ->> 'ok',
          'true', 'the job reports it pushed');
select ok((select sent_at is not null from public.door_code_nudges where reason = 'code_update' and ref = current_setting('cn.aref')), 'that notice is sent');

-- 7. Guest B: two codes typed in a row and linked, all inside one pass -> one notice, on the lock (the job's own code was never on the lock: not "changed")
select pg_temp.put('zz-cn-b@test.invalid', '6390');
select pg_temp.put('zz-cn-b@test.invalid', '7254');
select pg_temp.link('zz-cn-b@test.invalid', 91002, '7254');
select set_config('cn.t3', pg_temp.pass(now() + interval '13 minutes')::text, true);
select is(jsonb_array_length(pg_temp.cu(current_setting('cn.t3')::jsonb)), 1, 'one notice for three changes of one stay');
select ok(pg_temp.cu1(current_setting('cn.t3')::jsonb, 'zz-cn-b@test.invalid') @> '{"what": "on_lock", "first": "Ben"}', 'Guest B: on the lock');
select ok(pg_temp.cu(current_setting('cn.t3')::jsonb)::text !~ '(6390|7254)', 'no digits of either code in the notice');

-- 8. Guest C: on the lock (told), then a new code on the lock 20 minutes later -> "changed"
select pg_temp.put('zz-cn-c@test.invalid', '3168');
select pg_temp.link('zz-cn-c@test.invalid', 91003, '3168');
select ok(pg_temp.cu1(pg_temp.pass(now() + interval '14 minutes'), 'zz-cn-c@test.invalid') @> '{"what": "on_lock"}', 'Guest C: on the lock');
update public.door_code_nudges set sent_at = now() where reason = 'code_update' and stay_uid = 'zz-cn-c@test.invalid';
select pg_temp.put('zz-cn-c@test.invalid', '5913');
select pg_temp.link('zz-cn-c@test.invalid', 91004, '5913');
select is(pg_temp.cu1(pg_temp.pass(now() + interval '20 minutes'), 'zz-cn-c@test.invalid'), null, 'Guest C''s new code waits (6 minutes after the last notice)');
select set_config('cn.t4', pg_temp.pass(now() + interval '25 minutes')::text, true);
select ok(pg_temp.cu1(current_setting('cn.t4')::jsonb, 'zz-cn-c@test.invalid') @> '{"what": "changed", "first": "Cara"}',
          'Guest C: changed on the lock (the code on the lock was replaced)');
select ok(pg_temp.cu(current_setting('cn.t4')::jsonb)::text !~ '(3168|5913)', 'no digits of the old or the new code in the notice');

-- 9. The lock's own new digits for a code not sent yet (taken_from_lock): "changed"
update public.door_code_nudges set sent_at = now() where reason = 'code_update' and stay_uid = 'zz-cn-b@test.invalid';
select public.door_code_event_v1((select id from public.door_codes where stay_uid = 'zz-cn-b@test.invalid' and removed_at is null), 'taken_from_lock', null, '{}'::jsonb);
select ok(pg_temp.cu1(pg_temp.pass(now() + interval '26 minutes'), 'zz-cn-b@test.invalid') @> '{"what": "changed"}', 'taken from the lock: changed on the lock');

-- 10. Guest D: on the lock; the booking is cancelled; the code is kept (missing) until an admin removes it -> "removed", with the stay's dates
select pg_temp.put('zz-cn-d@test.invalid', '6390');
select pg_temp.link('zz-cn-d@test.invalid', 91005, '6390');
select ok(pg_temp.cu1(pg_temp.pass(now() + interval '27 minutes'), 'zz-cn-d@test.invalid') @> '{"what": "on_lock", "first": "Dino"}', 'Guest D: on the lock');
update public.door_code_nudges set sent_at = now() where reason = 'code_update' and stay_uid = 'zz-cn-d@test.invalid';
update public.calendar_events set status = 'cancelled' where uid = 'zz-cn-d@test.invalid';
select set_config('cn.t5', pg_temp.pass(now() + interval '30 minutes')::text, true);
select ok((select missing_since is not null and removed_at is null from public.door_codes where stay_uid = 'zz-cn-d@test.invalid' and removed_at is null)
          and pg_temp.cu1(current_setting('cn.t5')::jsonb, 'zz-cn-d@test.invalid') is null,
          'cancelled: the code is kept and marked missing (safeguards); that is booking_missing''s, not a code update');
select pg_temp.who('d2600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok(public.staff_door_code_remove_v1('zz-cn-d@test.invalid') @> '{"ok": true}', 'the admin removes the code');
reset role;
select set_config('cn.t6', pg_temp.pass(now() + interval '41 minutes')::text, true);
select ok(pg_temp.cu1(current_setting('cn.t6')::jsonb, 'zz-cn-d@test.invalid') @> jsonb_build_object('what', 'removed', 'first', 'Dino',
            'from', public.manila_today() + 12, 'to', public.manila_today() + 14), 'Guest D: removed, with the cancelled stay''s name and dates');

-- 11. No notice: the job's own code and a clash redraw (Guest F); events older than a day; the routine end at check-out
select public.door_code_event_v1((select id from public.door_codes where stay_uid = 'zz-cn-f@test.invalid' and removed_at is null), 'changed', null, '{"reason": "clash"}'::jsonb);
select public.door_code_event_v1((select id from public.door_codes where stay_uid = 'zz-cn-f@test.invalid' and removed_at is null), 'removed', null, '{"reason": "ended"}'::jsonb);
select ok(not exists (select 1 from public.door_code_updates_due_v1(now() + interval '42 minutes') u where u.stay_uid = 'zz-cn-f@test.invalid'),
          'Guest F: a clash redraw, the job''s own code, a routine end: no code update');
select public.door_code_event_v1((select id from public.door_codes where stay_uid = 'zz-cn-f@test.invalid' and removed_at is null), 'set',
                                 'd2600000-0000-4000-8000-0000000000a1', '{"kind": "custom"}'::jsonb);
update public.door_code_events set at = now() - interval '2 days' where id = (select max(id) from public.door_code_events);
select ok(not exists (select 1 from public.door_code_updates_due_v1(now() + interval '42 minutes') u where u.stay_uid = 'zz-cn-f@test.invalid'),
          'a change older than a day: no code update');
select ok(exists (select 1 from public.door_code_updates_due_v1(now() - interval '2 days' + interval '1 hour') u where u.stay_uid = 'zz-cn-f@test.invalid')
          and not exists (select 1 from public.door_code_updates_due_v1(now() + interval '50 minutes') u where u.stay_uid = 'zz-cn-a@test.invalid'),
          'inside its day it is due; a stay already told is not');

-- 12. A name with a digit reads "a guest" (no first); words come from the calendar when the guest has no profile
select pg_temp.put('zz-cn-g@test.invalid', '4821');
select set_config('cn.t7', pg_temp.pass(now() + interval '43 minutes')::text, true);
select ok(pg_temp.cu1(current_setting('cn.t7')::jsonb, 'zz-cn-g@test.invalid') @> '{"what": "saved"}'
          and not (pg_temp.cu1(current_setting('cn.t7')::jsonb, 'zz-cn-g@test.invalid') ? 'first'), 'a name with a digit is left out (the push says "a guest")');
select ok((select bool_and(x ->> 'first' ~ '^[[:alpha:]][[:alpha:]''.-]*$') from public.door_code_nudges n
             cross join lateral public.door_code_update_out_v1(n.property_id, n.stay_uid, n.ref) x
            where n.reason = 'code_update' and x ? 'first'), 'every first name: letters only');

-- 13. The hourly retry: an unsent latest notice is claimed again with its words; a dropped one never
select set_config('cn.t8', pg_temp.pass(now() + interval '105 minutes')::text, true);
select ok(pg_temp.cu1(current_setting('cn.t8')::jsonb, 'zz-cn-g@test.invalid') @> '{"what": "saved"}'
          and pg_temp.cu1(current_setting('cn.t8')::jsonb, 'zz-cn-g@test.invalid') ? 'tag',
          'an unsent notice is retried after an hour, with its words and tag');
select ok(not exists (select 1 from jsonb_array_elements(current_setting('cn.t8')::jsonb -> 'nudges') x
                       where x ->> 'reason' = 'code_update' and x ->> 'stay_uid' = 'zz-cn-a@test.invalid'),
          'Guest A''s dropped older notice is never retried (and the sent one never again)');
select ok(not exists (select 1 from jsonb_array_elements(current_setting('cn.t8')::jsonb -> 'nudges') x
                       where x ->> 'reason' = 'code_update' and not (x ? 'what')), 'a retried code update always carries what to say');

-- 14. Nothing else changes: no codes in any notice, the no-code reminders as before, the off switch
select ok((select bool_and(public.door_code_update_out_v1(n.property_id, n.stay_uid, n.ref)::text !~ '(4821|6390|7254|3168|5913)')
             from public.door_code_nudges n where n.reason = 'code_update'), 'no notice ever carries a door code');
select ok(not exists (select 1 from public.door_code_events e where (e.detail - 'errcode')::text ~ '[0-9]{4}'), 'no event holds a code');
select ok(pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%when p_now >= ci.at - interval ''48 hours'' then ''no_code_48h''%',
          'the no-code reminders (48 h, 24 h, arrival day) are door_code_safeguards'' word for word');
update public.app_settings set value = value || '{"enabled": false}'::jsonb where key = 'door_codes';
select pg_temp.put('zz-cn-a@test.invalid', '7254');
select is(pg_temp.pass(now() + interval '3 hours') -> 'nudges', '[]'::jsonb, 'door codes off: no notices');

select * from finish();
rollback;
