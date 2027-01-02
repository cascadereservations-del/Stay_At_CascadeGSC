-- door_lock_codes_20270206: smart door code handling, release 1 (reads only). The lock is the record: the passcode list copy, links by digits (timed or no
-- end), the house list by entry id, one state per code, the four alerts, the clock never ending a code the lock still opens, a sent code never swapped.
-- MADE-UP property, people, stays, lock entries and codes only (Guest A is Ana; 4821, 6390, 7254, 3168, 8547, 2709, 9436, 5913, 6402, 1357, 7319, 8264 are
-- invented).
-- Inside begin/rollback. Dates count from today in Manila.
begin;
select plan(106);
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes'; -- a copy of the live database has the owner's choice
delete from public.door_lock_codes; -- and the real lock list; the test ends with rollback

-- 1. Shape and rights
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.oid in (
  'public.door_codes_report_v4(jsonb)'::regprocedure, 'public.door_lock_token_v1()'::regprocedure, 'public.door_lock_token_put_v1(text,timestamptz)'::regprocedure,
  'public.staff_door_code_set_v2(text,text)'::regprocedure, 'public.staff_door_code_check_v1(text)'::regprocedure, 'public.staff_door_lock_codes_v1()'::regprocedure,
  'public.staff_door_lock_link_v1(text,bigint)'::regprocedure, 'public.staff_door_lock_house_v1(bigint[],boolean)'::regprocedure,
  'public.door_lock_reconcile_v1(uuid,jsonb,timestamptz)'::regprocedure, 'public.door_code_link_put_v1(uuid,text,bigint,text,text,uuid,timestamptz)'::regprocedure)),
  'security definer with an empty search_path');
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_door_code_set_v2(text,text)', 'public.staff_door_code_check_v1(text)', 'public.staff_door_lock_codes_v1()',
                               'public.staff_door_lock_link_v1(text,bigint)', 'public.staff_door_lock_house_v1(bigint[],boolean)']) f),
          'the new taps and reads: signed-in people only');
select ok((select bool_and(has_function_privilege('service_role', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
             from unnest(array['public.door_codes_report_v4(jsonb)', 'public.door_lock_token_v1()', 'public.door_lock_token_put_v1(text,timestamptz)']) f),
          'the report and the sign-in cache: the service role only');
select ok((select bool_and(not has_function_privilege(r, f, 'execute')) from unnest(array['authenticated', 'service_role', 'anon']) r,
             unnest(array['public.door_lock_reconcile_v1(uuid,jsonb,timestamptz)', 'public.door_code_link_put_v1(uuid,text,bigint,text,text,uuid,timestamptz)',
                          'public.door_lock_view_v1(uuid,text,timestamptz)', 'public.door_lock_needs_v1(uuid,timestamptz)', 'public.door_lock_check_request_v1(uuid,timestamptz)',
                          'public.door_lock_entries_v1(jsonb)', 'public.door_lock_opens_v1(uuid,bigint,timestamptz)', 'public.door_lock_suggest_v1(uuid,text,timestamptz)']) f),
          'the helpers are internal');
select ok((select bool_and(c.relrowsecurity and not has_table_privilege('authenticated', c.oid, 'select') and not has_table_privilege('anon', c.oid, 'select')
                          and not has_table_privilege('service_role', c.oid, 'select'))
             from pg_class c where c.oid in ('public.door_lock_codes'::regclass, 'public.door_code_typed'::regclass, 'public.door_lock_token'::regclass)),
          'the lock copy, the typed codes and the token: RLS on, no table rights');
select ok((select count(*) = 9 from information_schema.columns where table_schema = 'public' and table_name = 'door_codes' and is_nullable = 'YES'
             and column_name in ('lock_check', 'lock_checked_at', 'lock_from', 'lock_to', 'first_used_at', 'linked_how', 'linked_at', 'uses_read_at', 'lock_ask_pwd')),
          'door_codes: nine new nullable columns');

-- 2. Fixture (this property is the lock's: the others are set inactive inside this transaction)
create function pg_temp.mnl(d integer, t time) returns timestamptz language sql stable as $$ select ((public.manila_today() + d) + t) at time zone 'Asia/Manila' $$;
create function pg_temp.ms(t timestamptz) returns bigint language sql immutable as $$ select (extract(epoch from t) * 1000)::bigint $$;
update public.properties set is_active = false where id <> 'd1500000-0000-4000-8000-0000000000a1';
insert into public.properties(id, name, is_active) values ('d1500000-0000-4000-8000-0000000000a1', 'Synthetic Lock List', true);
insert into auth.users(id) select ('d1600000-0000-4000-8000-0000000000a' || n)::uuid from generate_series(1, 3) n;
insert into public.staff_access_profiles(user_id, role) values ('d1600000-0000-4000-8000-0000000000a1', 'owner'), ('d1600000-0000-4000-8000-0000000000a2', 'admin'),
  ('d1600000-0000-4000-8000-0000000000a3', 'cleaner');
insert into public.staff_property_access(user_id, property_id)
select ('d1600000-0000-4000-8000-0000000000a' || n)::uuid, 'd1500000-0000-4000-8000-0000000000a1' from generate_series(2, 3) n;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, guest_phone)
select 'd1500000-0000-4000-8000-0000000000a1', v.uid, 'airbnb', 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.name, v.phone
from (values
  ('zz-lk-a@test.invalid', -1,  2, 'Ana Alpha',    null::text),        -- Guest A, staying: typed a permanent code by hand (4821)
  ('zz-lk-b@test.invalid',  3,  5, 'Ben Bravo',    null),              -- nobody typed: the lock entry "Ben 3-5" is suggested, Link
  ('zz-lk-c@test.invalid',  6,  8, 'Cara Charlie', null),              -- typed a timed code; sent; the lock changes it
  ('zz-lk-d@test.invalid',  9, 11, 'Dino Delta',   null),              -- typed a house code: refused
  ('zz-lk-e@test.invalid', 12, 14, 'Eli Echo',     null),              -- typed Cara's code: refused
  ('zz-lk-f@test.invalid', 15, 17, 'Fe Foxtrot',   null),              -- typed digits two entries carry: to an admin
  ('zz-lk-g@test.invalid', -6, -2, 'Gil Golf',     null),              -- left 2 days ago: a leftover permanent entry under his name
  ('zz-lk-i@test.invalid', 20, 22, 'Ivo India',    '+63 900 000 5913'),-- the app's own digits match a stranger's entry by chance
  ('zz-lk-j@test.invalid', 25, 27, 'Jo Juliet',    null)               -- after the house list: a permanent code links at once
) v(uid, a, b, name, phone);

create function pg_temp.who(u text) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true) $$;
-- the job's read of the passcode list, through the service-role report
create function pg_temp.read(e jsonb) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_report_v4(jsonb_build_object('list', jsonb_build_object('ok', true, 'entries', e))); reset role; return v; end $$;
create function pg_temp.report(p jsonb) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_report_v4(p); reset role; return v; end $$;
create function pg_temp.pass(p_at timestamptz) returns jsonb language plpgsql as $$
declare v jsonb; begin set local role service_role; v := public.door_codes_tick_v1(p_at); reset role; return v; end $$;
create function pg_temp.dc(u text) returns public.door_codes language sql as $$ select * from public.door_codes where stay_uid = u order by removed_at nulls first, set_at desc limit 1 $$;
create function pg_temp.lk(p bigint) returns public.door_lock_codes language sql as $$ select * from public.door_lock_codes where pwd_id = p $$;
create function pg_temp.card(u text) returns jsonb language plpgsql as $$
declare v jsonb; begin perform pg_temp.who('d1600000-0000-4000-8000-0000000000a1'); set local role authenticated; v := public.staff_door_code_v1(u); reset role; return v; end $$;
create function pg_temp.st(u text) returns text language sql as $$ select pg_temp.card(u) -> 'lock' ->> 'state' $$;
create function pg_temp.e(id bigint, n text, typ int, s timestamptz, en timestamptz, code text) returns jsonb language sql immutable as $$
  select jsonb_build_object('id', id, 'name', n, 'type', typ, 'start_ms', coalesce(pg_temp.ms(s), 0), 'end_ms', coalesce(pg_temp.ms(en), 0), 'code', code) $$;
create function pg_temp.base() returns jsonb language sql stable as $$ select jsonb_build_array(
  pg_temp.e(70001, 'Ana', 2, null, null, '4821'),
  pg_temp.e(70002, 'Ben 3-5', 3, pg_temp.mnl(3, '14:00'), pg_temp.mnl(5, '12:00'), '6390'),
  pg_temp.e(70003, 'Cara', 3, pg_temp.mnl(6, '14:00'), pg_temp.mnl(8, '12:00'), '7254'),
  pg_temp.e(70004, 'Front door family', 2, null, null, '3168'),
  pg_temp.e(70006, 'Spare one', 3, pg_temp.mnl(-30, '14:00'), pg_temp.mnl(60, '12:00'), '8547'),
  pg_temp.e(70007, 'Spare two', 3, pg_temp.mnl(-30, '14:00'), pg_temp.mnl(60, '12:00'), '8547'),
  pg_temp.e(70008, 'Gil', 2, null, null, '2709'),
  pg_temp.e(70009, 'Back door', 2, null, null, '9436'),
  pg_temp.e(70010, 'Zed', 3, pg_temp.mnl(40, '14:00'), pg_temp.mnl(42, '12:00'), '5913')) $$;

-- 3. Never read yet: the card says so; nothing is "not on the lock"
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v1('zz-lk-c@test.invalid', '7254') ->> 'ok' = 'true', 'a code recorded for C before any read (the old path)');
reset role;
select is(pg_temp.st('zz-lk-c@test.invalid'), 'couldnt_check', 'no read yet: "Couldn''t check the lock", never "not on the lock"');

-- 4. A failed, partial or malformed read changes nothing
select pg_temp.report('{"list": {"ok": false}}');
select ok((select list_tried_at is not null and list_read_at is null from public.door_lock_status where property_id = 'd1500000-0000-4000-8000-0000000000a1'),
          'a failed read: only the time it was tried');
select pg_temp.read(jsonb_build_array(pg_temp.e(70001, 'Ana', 2, null, null, '4821'), pg_temp.e(70001, 'Ana again', 2, null, null, '4821')));
select pg_temp.read('[{"id": "x1", "name": "bad"}]'::jsonb);
select pg_temp.read((select jsonb_agg(pg_temp.e(80000 + n, 'n' || n, 3, null, null, null)) from generate_series(1, 501) n));
select is((select count(*)::int from public.door_lock_codes), 0, 'two entries with one id, a malformed entry or a list over 500: nothing is copied');
select is(pg_temp.st('zz-lk-c@test.invalid'), 'couldnt_check', 'and the code still reads "couldn''t check"');

-- 5. The first full read: the copy, digits only for an entry tied to a stay; C's recorded code links by its digits
select pg_temp.read(pg_temp.base());
select is((select count(*)::int from public.door_lock_codes where gone_at is null), 9, 'the copy: every entry, by its id');
select ok((pg_temp.lk(70003)).kind = 'guest' and (pg_temp.lk(70003)).stay_uid = 'zz-lk-c@test.invalid' and (pg_temp.dc('zz-lk-c@test.invalid')).ttlock_pwd_id = 70003
          and (pg_temp.dc('zz-lk-c@test.invalid')).lock_status = 'on_lock', 'C''s recorded code is tied to its entry by digits (no keypad test)');
select is((select count(*)::int from public.door_lock_codes where digits is not null), 1, 'digits stored only for the entry tied to a stay');
select is(pg_temp.st('zz-lk-c@test.invalid'), 'on_lock', 'C: "On the lock"');
select ok((pg_temp.card('zz-lk-c@test.invalid') -> 'lock' ->> 'checked_at') is not null and pg_temp.card('zz-lk-c@test.invalid') -> 'lock' -> 'uses' = '{"n": 0}',
          'C: "checked <time>" and "No use seen yet"');
select ok(pg_temp.card('zz-lk-c@test.invalid') -> 'send' @> '{"due": true, "can": true}', 'C: To send, from a fresh read, before check-in');
select ok(pg_temp.card('zz-lk-c@test.invalid') ->> 'lock_error' is null, 'no "Waiting for the lock test"');

-- 6. Guest A typed the permanent code by hand (the house list not ticked yet): one question, then Yes links it as "no end"
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v2('zz-lk-a@test.invalid', '4821') -> 'typed' @> '{"waiting": true}', 'typed 4821: waiting for the lock read ("Checking the lock...")');
select ok((public.staff_door_code_v1('zz-lk-a@test.invalid') -> 'lock' ->> 'checking')::boolean, 'the card shows "Checking the lock..."');
reset role;
select is((pg_temp.dc('zz-lk-a@test.invalid')).id, null, 'nothing is saved before the read');
select pg_temp.read(pg_temp.base());
select is(pg_temp.card('zz-lk-a@test.invalid') -> 'typed' ->> 'answer', 'ask', 'a no-end unsorted entry before the house list: the one question');
select ok(pg_temp.card('zz-lk-a@test.invalid') -> 'lock' @> '{"state": "ask", "ask": {"pwd_id": 70001}}', 'the card asks about that entry');
select pg_temp.who('d1600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok((public.staff_door_lock_link_v1('zz-lk-a@test.invalid', 70001) ->> 'linking')::boolean is false, 'Yes, it is Ana''s: linked at once');
reset role;
select ok((pg_temp.dc('zz-lk-a@test.invalid')).code = '4821' and (pg_temp.dc('zz-lk-a@test.invalid')).ttlock_pwd_id = 70001
          and (pg_temp.dc('zz-lk-a@test.invalid')).linked_how = 'typed' and (pg_temp.lk(70001)).kind = 'guest', 'A: 4821 tied to the permanent entry');
select is(pg_temp.st('zz-lk-a@test.invalid'), 'no_end', 'A: "On the lock · no end date"');
select ok(pg_temp.card('zz-lk-a@test.invalid') -> 'lock' @> jsonb_build_object('amber', true, 'delete_after', pg_temp.mnl(2, '12:00')),
          'A: amber "Opens after check-out too. Delete it ... after check-out"');
select ok(pg_temp.card('zz-lk-a@test.invalid') -> 'send' @> '{"due": false}', 'A: the guest is staying: nothing due ("Guest is using it" once a use is seen)');
select ok(exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-lk-a@test.invalid')).id and e.kind = 'linked'), 'event linked');

-- 7. The house list, by entry id (ticked once); a house code typed for a guest is refused and its digits are never stored
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_lock_house_v1(array[70001]::bigint[]) ->> 'reason', 'is_guest', 'a code tied to a stay cannot be ticked as a house code');
select ok((public.staff_door_lock_house_v1(array[70004]::bigint[]) ->> 'ok')::boolean, 'the house list saved: Front door family');
select ok(public.staff_door_code_set_v2('zz-lk-d@test.invalid', '3168') ->> 'ok' = 'true', 'D types the house code');
reset role;
select pg_temp.read(pg_temp.base());
select is(pg_temp.card('zz-lk-d@test.invalid') -> 'typed' ->> 'answer', 'house', '"That''s a house code. Use another."');
select ok(not exists (select 1 from public.door_codes where code = '3168') and (pg_temp.lk(70004)).digits is null
          and (select digits from public.door_code_typed where stay_uid = 'zz-lk-d@test.invalid') is null, 'nothing saved; the house digits are stored nowhere');
select ok((pg_temp.lk(70004)).kind = 'house' and (select house_confirmed_at is not null from public.door_lock_status where property_id = 'd1500000-0000-4000-8000-0000000000a1'),
          'kept by entry id, house list confirmed');
-- renamed on the lock: still a house code
select pg_temp.read((select jsonb_agg(case when x ->> 'id' = '70004' then x || '{"name": "Family"}'::jsonb else x end) from jsonb_array_elements(pg_temp.base()) x));
select is((pg_temp.lk(70004)).kind, 'house', 'renamed on the lock: still a house code (no name in code)');

-- 8. After the house list: a permanent code typed for J links at once (no question)
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v2('zz-lk-j@test.invalid', '9436') ->> 'ok' = 'true', 'J types 9436');
reset role;
select pg_temp.read(pg_temp.base());
select ok(pg_temp.card('zz-lk-j@test.invalid') -> 'typed' ->> 'answer' = 'linked' and pg_temp.st('zz-lk-j@test.invalid') = 'no_end', 'house list confirmed: linked, no end date');

-- 9. Another stay's code, and digits two entries carry
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v2('zz-lk-e@test.invalid', '7254') ->> 'ok' = 'true' and public.staff_door_code_set_v2('zz-lk-f@test.invalid', '8547') ->> 'ok' = 'true',
          'E types Cara''s code; F types digits two entries carry');
reset role;
select set_config('lk.r9', pg_temp.read(pg_temp.base())::text, true);
select ok(pg_temp.card('zz-lk-e@test.invalid') -> 'typed' @> '{"answer": "other", "other_first": "Cara"}', '"That''s Cara''s code." Nothing saved');
select is((pg_temp.dc('zz-lk-e@test.invalid')).id, null, 'E: no code saved');
select is(pg_temp.card('zz-lk-f@test.invalid') -> 'typed' ->> 'answer', 'unclear', 'two lock codes could be F''s: to an admin, nothing linked');
select ok(exists (select 1 from jsonb_array_elements(current_setting('lk.r9')::jsonb -> 'nudges') n where n ->> 'reason' = 'lock_code_unclear' and n ->> 'stay_uid' = 'zz-lk-f@test.invalid'),
          'alert lock_code_unclear');
select ok(exists (select 1 from public.door_code_nudges n where n.reason = 'lock_code_no_end' and n.stay_uid = 'zz-lk-a@test.invalid' and n.ref like 'no_end:70001:%'),
          'alert lock_code_no_end for A (claimed by the first read after the link)');
select ok(exists (select 1 from public.door_code_nudges n where n.reason = 'lock_code_leftover' and n.ref like 'leftover:70008:%' and n.stay_uid = 'zz-lk-g@test.invalid'),
          'alert lock_code_leftover: the "Gil" entry still opens two days after his stay');
select is((select count(*)::int from jsonb_array_elements(pg_temp.read(pg_temp.base()) -> 'nudges') n where n ->> 'reason' like 'lock_code_%'), 0,
          'the same day: not again');

-- 10. Nobody typed: "Looks like Ben's · Link" (one tap); no automatic takeover by name
select ok(pg_temp.card('zz-lk-b@test.invalid') -> 'lock' @> '{"state": "suggested_link", "suggestion": {"pwd_id": 70002, "name": "Ben 3-5"}}', 'B: "Looks like Ben''s · Link"');
select is((pg_temp.dc('zz-lk-b@test.invalid')).id, null, 'B: nothing linked by itself');
select pg_temp.who('d1600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok((public.staff_door_lock_link_v1('zz-lk-b@test.invalid', 70002) ->> 'linking')::boolean, 'Link: marked; the next read brings the digits');
select is(public.staff_door_lock_link_v1('zz-lk-e@test.invalid', 70004) ->> 'reason', 'house', 'a house entry is never linked to a guest');
select is(public.staff_door_lock_link_v1('zz-lk-e@test.invalid', 70003) ->> 'reason', 'other_stay', 'nor another coming stay''s');
reset role;
select pg_temp.read(pg_temp.base());
select ok((pg_temp.dc('zz-lk-b@test.invalid')).code = '6390' and (pg_temp.dc('zz-lk-b@test.invalid')).linked_how = 'admin' and pg_temp.st('zz-lk-b@test.invalid') = 'on_lock',
          'B: linked by the tap, the lock''s digits');

-- 11. The app's own digits never tie to a stranger's entry by chance
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v1('zz-lk-i@test.invalid', null) @> '{"code": "5913", "kind": "generated"}', 'I: the app''s proposal (the phone''s last 4)');
reset role;
select pg_temp.read(pg_temp.base());
select ok((pg_temp.dc('zz-lk-i@test.invalid')).ttlock_pwd_id is null and (pg_temp.dc('zz-lk-i@test.invalid')).lock_check = 'other' and (pg_temp.lk(70010)).kind = 'unsorted',
          'I: the same digits under "Zed": not linked');

-- 12. Send only from a fresh read; never for a code not in the list
update public.door_lock_status set list_read_at = now() - interval '61 minutes', list_tried_at = now() - interval '61 minutes' where property_id = 'd1500000-0000-4000-8000-0000000000a1';
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_sent_v1('zz-lk-c@test.invalid', true) ->> 'reason', 'stale', 'a read over 60 minutes old: Sent waits for a check');
select is(public.staff_door_code_sent_v1('zz-lk-i@test.invalid', true) ->> 'reason', 'not_on_lock', 'never for a code not on the lock');
reset role;
select pg_temp.read(pg_temp.base());
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select is(public.staff_door_code_sent_v1('zz-lk-c@test.invalid', true) ->> 'sent_by_role', 'owner', 'fresh read: Sent');
reset role;

-- 13. A sent code is never swapped by the app; one not sent takes the lock's digits
select pg_temp.read((select jsonb_agg(case when x ->> 'id' = '70003' then x || '{"code": "6402"}'::jsonb else x end) from jsonb_array_elements(pg_temp.base()) x));
select ok((pg_temp.dc('zz-lk-c@test.invalid')).code = '7254' and (pg_temp.dc('zz-lk-c@test.invalid')).lock_check = 'differs_sent' and pg_temp.st('zz-lk-c@test.invalid') = 'differs_sent',
          'C was sent 7254, the lock now has other digits: kept, "The lock has another code ... than the one sent"');
select ok(exists (select 1 from jsonb_array_elements(public.door_lock_needs_v1('d1500000-0000-4000-8000-0000000000a1')) n
                   where n ->> 'reason' = 'unclear' and n ->> 'stay_uid' = 'zz-lk-c@test.invalid'), 'an admin picks (Needs you)');
select pg_temp.read((select jsonb_agg(case when x ->> 'id' = '70002' then x || '{"code": "1357"}'::jsonb else x end) from jsonb_array_elements(pg_temp.base()) x));
select ok((pg_temp.dc('zz-lk-b@test.invalid')).code = '1357' and (pg_temp.dc('zz-lk-b@test.invalid')).ttlock_pwd_id = 70002 and pg_temp.st('zz-lk-b@test.invalid') = 'taken_over',
          'B not sent: takes the lock''s digits, "updated from the lock"');
select ok(exists (select 1 from public.door_code_events e join public.door_codes d on d.id = e.door_code_id where d.stay_uid = 'zz-lk-b@test.invalid' and e.kind = 'taken_from_lock')
          and (select code from public.door_codes where stay_uid = 'zz-lk-b@test.invalid' and removed_at is not null order by set_at desc limit 1) is null
          and (select ttlock_pwd_id from public.door_codes where stay_uid = 'zz-lk-b@test.invalid' and removed_at is not null order by set_at desc limit 1) is null,
          'event taken_from_lock; the earlier row is detached and its digits wiped (review fix 8: no lock delete can come from it, no old digits linger)');

-- 14. An entry that disappears: "Not in the lock's list", nothing removed in the app; the same digits under a new id relink
select pg_temp.read((select jsonb_agg(x) from jsonb_array_elements(pg_temp.base()) x where x ->> 'id' <> '70009'));
select ok((pg_temp.dc('zz-lk-j@test.invalid')).removed_at is null and (pg_temp.dc('zz-lk-j@test.invalid')).ttlock_pwd_id is null
          and pg_temp.st('zz-lk-j@test.invalid') = 'not_found' and (pg_temp.lk(70009)).gone_at is not null, 'J: gone from the list: kept, "Not in the lock''s list"');
select pg_temp.read((select jsonb_agg(x) from jsonb_array_elements(pg_temp.base()) x where x ->> 'id' <> '70009') || pg_temp.e(70019, 'Jo', 2, null, null, '9436'));
select ok((pg_temp.dc('zz-lk-j@test.invalid')).ttlock_pwd_id = 70019 and exists (select 1 from public.door_code_events e where e.door_code_id = (pg_temp.dc('zz-lk-j@test.invalid')).id
            and e.kind = 'linked' and (e.detail ->> 'relink')::boolean), 'the same digits re-added under a new id: relinked, logged');

-- 15. History: one records read on link, keyed off the link
select set_config('lk.t1', pg_temp.pass(now())::text, true);
select ok(current_setting('lk.t1')::jsonb -> 'backfill' @> jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-lk-a@test.invalid')).id, 'code', '4821')),
          'the pass asks for A''s history read (just linked)');
select pg_temp.report(jsonb_build_object('backfill', jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-lk-a@test.invalid')).id,
         'at_ms', jsonb_build_array(pg_temp.ms(pg_temp.mnl(-1, '15:10')), pg_temp.ms(pg_temp.mnl(0, '00:00')), pg_temp.ms(pg_temp.mnl(-1, '15:10')))))));
select ok(pg_temp.card('zz-lk-a@test.invalid') -> 'lock' -> 'uses' = jsonb_build_object('n', 2, 'first_at', pg_temp.mnl(-1, '15:10'), 'last_at', pg_temp.mnl(0, '00:00'))
          and (pg_temp.dc('zz-lk-a@test.invalid')).first_used_at = pg_temp.mnl(-1, '15:10'), '"Used 2 times · first ... · last ..." (one event per use)');
select ok(not (pg_temp.pass(now()) -> 'backfill' @> jsonb_build_array(jsonb_build_object('id', (pg_temp.dc('zz-lk-a@test.invalid')).id))), 'once: not asked again');
select ok(pg_temp.card('zz-lk-a@test.invalid') -> 'send' @> '{"using": true}', 'A: "Guest is using it"');
select ok(current_setting('lk.t1')::jsonb -> 'adopt' = '[]'::jsonb and (current_setting('lk.t1')::jsonb -> 'protect') @> '[70004]'::jsonb and not (current_setting('lk.t1')::jsonb -> 'protect') @> '[70001]'::jsonb,
          'no adopt list; the job is told the entries it must never change (house), and not Ana''s own code without an end (door_code_sure_end)');

-- 16. The clock never ends a code whose entry still opens; after check-out (and the hold) it says so; the read that shows it gone ends it
select set_config('lk.t2', pg_temp.pass(pg_temp.mnl(3, '06:00'))::text, true);
select ok((pg_temp.dc('zz-lk-a@test.invalid')).removed_at is null, 'A, 18 hours after check-out: the app keeps the code (the permanent entry still opens)');
select ok(exists (select 1 from jsonb_array_elements(public.door_lock_reconcile_v1('d1500000-0000-4000-8000-0000000000a1', pg_temp.base(), pg_temp.mnl(3, '06:00'))) n
                   where n ->> 'reason' = 'lock_code_still_open' and n ->> 'stay_uid' = 'zz-lk-a@test.invalid'), 'alert lock_code_still_open (after the 6-hour hold had its course)');
select is(public.door_lock_view_v1('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-a@test.invalid', pg_temp.mnl(3, '06:00')) ->> 'state', 'still_open',
          '"Ana checked out · this code still opens the door"');
update public.door_codes set co_hold_since = pg_temp.mnl(2, '11:50'), co_end_was = pg_temp.mnl(2, '12:00'), co_hold_to = pg_temp.mnl(2, '18:00') where id = (pg_temp.dc('zz-lk-a@test.invalid')).id;
select ok(not exists (select 1 from jsonb_array_elements(public.door_lock_needs_v1('d1500000-0000-4000-8000-0000000000a1', pg_temp.mnl(2, '14:00'))) n
                       where n ->> 'reason' = 'still_open' and n ->> 'stay_uid' = 'zz-lk-a@test.invalid'), 'while the 6-hour hold runs: no still-open alert');
update public.door_codes set co_hold_since = null, co_end_was = null, co_hold_to = null where id = (pg_temp.dc('zz-lk-a@test.invalid')).id;
select pg_temp.read((select jsonb_agg(x) from jsonb_array_elements(pg_temp.base()) x where x ->> 'id' <> '70001'));
select pg_temp.pass(pg_temp.mnl(3, '06:30'));
select ok((select removed_at is not null from public.door_codes where stay_uid = 'zz-lk-a@test.invalid' order by set_at desc limit 1), 'deleted on the lock (gone from the list): the app ends it');

-- 17. Cleaner: current and next guest, view only, digits only "On the lock"; no lock list
select pg_temp.who('d1600000-0000-4000-8000-0000000000a3');
set local role authenticated;
select is(public.staff_door_lock_codes_v1() ->> 'reason', 'not_authorized', 'the cleaner sees no lock list');
select is(public.staff_door_lock_house_v1(array[70008]::bigint[]) ->> 'reason', 'not_authorized', 'nor the house list');
select is(public.staff_door_code_set_v2('zz-lk-b@test.invalid', '2468') ->> 'reason', 'not_authorized', 'nor types a code');
select ok(public.staff_door_code_peek_v1('zz-lk-b@test.invalid') @> '{"ok": true, "slot": "next", "code": "6390", "lock": "on_lock"}', 'next guest: the digits, "On the lock" (B took the lock''s digits again at the last read)');
reset role;

-- 18. Owner/admin: the lock list (no digits), the reads on demand (one transaction here: the clock is moved by hand)
update public.door_lock_status set wake_at = now() - interval '3 minutes', check_requested_at = null, list_tried_at = now() - interval '4 minutes',
       list_read_at = now() - interval '4 minutes' where property_id = 'd1500000-0000-4000-8000-0000000000a1';
select pg_temp.who('d1600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select ok(public.staff_door_lock_codes_v1() -> 'entries' @> '[{"pwd_id": 70004, "kind": "house", "no_end": true}, {"pwd_id": 70002, "kind": "guest", "first": "Ben"}]'
          and position('"digits"' in public.staff_door_lock_codes_v1()::text) = 0 and position('4821' in public.staff_door_lock_codes_v1()::text) = 0,
          'the list: kinds and names, never digits');
select ok(public.staff_door_code_check_v1() @> '{"ok": true, "checking": true}', 'Check the lock: asked');
select ok(public.staff_door_code_check_v1() @> '{"ok": true, "checking": true, "reason": "already_asked"}', 'asked again before the read: the same check');
reset role;
select is((pg_temp.pass(now()) -> 'reads' ->> 'list')::boolean, true, 'the next pass reads the list');
select pg_temp.report('{"list": {"ok": false}}');
select pg_temp.who('d1600000-0000-4000-8000-0000000000a2');
set local role authenticated;
select is(public.staff_door_code_check_v1() ->> 'reason', 'rate_limited', 'one wake per 2 minutes');
reset role;
select is(pg_temp.st('zz-lk-b@test.invalid'), 'couldnt_check', 'the last read failed: "Couldn''t check the lock" (the link stays)');
select ok((pg_temp.dc('zz-lk-b@test.invalid')).ttlock_pwd_id = 70002, 'a failed read unlinks nothing');
update public.door_lock_status set list_tried_at = now() - interval '20 minutes', list_read_at = now() - interval '20 minutes', check_requested_at = null
 where property_id = 'd1500000-0000-4000-8000-0000000000a1';
select is((pg_temp.pass(now()) -> 'reads' ->> 'list')::boolean, false, 'read 20 minutes ago and nothing arriving needs it: not this pass');

-- 19. Lock writes (later): never a change or delete of a no-end, house or unsorted entry
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
update public.door_codes set lock_status = 'pending' where id = (pg_temp.dc('zz-lk-j@test.invalid')).id;
select ok(not exists (select 1 from jsonb_array_elements(pg_temp.pass(now()) -> 'jobs') j where (j ->> 'pwd_id')::bigint = 70019), 'J''s no-end entry: no lock job');
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';

-- 21. Review fixes (made-up K "Kai", staying; L "Lu", arriving tomorrow)
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-k@test.invalid', 'airbnb', 'confirmed', public.manila_today() - 1, public.manila_today() + 1, 'Kai Kilo'),
       ('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-l@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 1, public.manila_today() + 3, 'Lu Lima');
create function pg_temp.kl() returns jsonb language sql stable as $$ select pg_temp.base() || jsonb_build_array(
  pg_temp.e(70020, 'Kai', 3, pg_temp.mnl(-1, '14:00'), pg_temp.mnl(1, '12:00'), '7319'),
  pg_temp.e(70021, 'Lu', 3, pg_temp.mnl(1, '14:00'), pg_temp.mnl(2, '12:00'), '8264')) $$;   -- Lu's lock entry ends a day before her check-out
create function pg_temp.needs(p_at timestamptz) returns text language sql as $$
  select coalesce(string_agg((n ->> 'reason') || ':' || (n ->> 'stay_uid'), ',' order by n ->> 'reason', n ->> 'stay_uid'), '')
    from jsonb_array_elements(public.door_lock_needs_v1('d1500000-0000-4000-8000-0000000000a1', p_at)) n where n ->> 'stay_uid' in ('zz-lk-k@test.invalid', 'zz-lk-l@test.invalid') $$;
update public.door_lock_status set wake_at = null, check_requested_at = null where property_id = 'd1500000-0000-4000-8000-0000000000a1';
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok(public.staff_door_code_set_v2('zz-lk-k@test.invalid', '7319') ->> 'ok' = 'true' and public.staff_door_code_set_v2('zz-lk-l@test.invalid', '8264') ->> 'ok' = 'true',
          'K and L type the codes the lock has');
reset role;
select pg_temp.read(pg_temp.kl());
select ok((pg_temp.dc('zz-lk-k@test.invalid')).ttlock_pwd_id = 70020 and (pg_temp.dc('zz-lk-l@test.invalid')).ttlock_pwd_id = 70021, 'both linked by digits');
-- fix 1: Lu's lock end is before her check-out: a Needs you row and a critical alert while she is within 24 hours of arriving (or staying)
select ok(pg_temp.needs((select checkin_at - interval '23 hours' from public.door_lock_stay_at_v1('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-l@test.invalid')))
            = 'ends_early:zz-lk-l@test.invalid'
          and pg_temp.needs((select checkin_at - interval '25 hours' from public.door_lock_stay_at_v1('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-l@test.invalid'))) = '',
          'fix 1: "Lu''s code ends on the lock before check-out": within 24 h of arriving, not earlier');
select ok(exists (select 1 from jsonb_array_elements(public.door_lock_reconcile_v1('d1500000-0000-4000-8000-0000000000a1', pg_temp.kl(),
                    (select checkin_at - interval '2 hours' from public.door_lock_stay_at_v1('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-l@test.invalid')))) n
                   where n ->> 'reason' = 'lock_code_ends_early' and n ->> 'ref' like 'ends_early:70021:%'), 'fix 1: alert lock_code_ends_early (critical push)');
-- fix 1: Kai's linked entry disappears from the lock while he is staying
select set_config('lk.r21', pg_temp.read((select jsonb_agg(x) from jsonb_array_elements(pg_temp.kl()) x where x ->> 'id' <> '70020'))::text, true);
select ok((pg_temp.dc('zz-lk-k@test.invalid')).lock_check = 'not_found' and pg_temp.needs(now()) like '%missing:zz-lk-k@test.invalid%',
          'fix 1: "Kai''s code is no longer on the lock": a Needs you row');
select ok(exists (select 1 from jsonb_array_elements(current_setting('lk.r21')::jsonb -> 'nudges') n where n ->> 'reason' = 'lock_code_missing' and n ->> 'stay_uid' = 'zz-lk-k@test.invalid'),
          'fix 1: alert lock_code_missing (critical push)');
select ok(pg_temp.needs(pg_temp.mnl(1, '12:30')) not like '%missing:zz-lk-k%', 'fix 1: after his check-out: no missing row');
select pg_temp.read(pg_temp.kl());
select ok((pg_temp.dc('zz-lk-k@test.invalid')).ttlock_pwd_id = 70020 and pg_temp.needs(now()) not like '%missing:zz-lk-k%', 'fix 1: back on the lock: relinked, the row goes');
-- fix 2: lock times that differ count as on the lock only while the entry's end is ahead and it starts by check-in
select ok(pg_temp.st('zz-lk-l@test.invalid') = 'window_differs' and pg_temp.card('zz-lk-l@test.invalid') -> 'send' @> '{"can": true, "on_lock": true}',
          'fix 2: Lu''s entry starts at check-in and ends ahead: Send allowed (with "Lock ends before check-out")');
select pg_temp.read((select jsonb_agg(case when x ->> 'id' = '70021' then x || jsonb_build_object('start_ms', pg_temp.ms(pg_temp.mnl(1, '18:00'))) else x end) from jsonb_array_elements(pg_temp.kl()) x));
select ok(pg_temp.st('zz-lk-l@test.invalid') = 'window_differs' and pg_temp.card('zz-lk-l@test.invalid') -> 'send' @> '{"can": false, "on_lock": false}',
          'fix 2: an entry that starts hours after check-in: no Send');
select pg_temp.read(pg_temp.kl());
select ok(public.door_lock_view_v1('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-l@test.invalid', pg_temp.mnl(2, '18:00')) @> '{"state": "ended_on_lock", "amber": true}'
          and public.door_code_send_view_v1('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-l@test.invalid',
                public.door_lock_view_v1('d1500000-0000-4000-8000-0000000000a1', 'zz-lk-l@test.invalid', pg_temp.mnl(2, '18:00')), pg_temp.mnl(2, '18:00')) @> '{"on_lock": false}',
          'fix 2: the lock end passed before check-out: "Ended on the lock", never on the lock for Send');
-- fix 4: an error inside the reconcile is a read that couldn't be used; the rest of the report still runs
update public.door_lock_status set list_read_at = now() - interval '30 minutes', list_tried_at = now() - interval '30 minutes', battery = 50 where property_id = 'd1500000-0000-4000-8000-0000000000a1';
create function pg_temp.boom() returns trigger language plpgsql as $$ begin raise exception 'made-up failure'; end $$;
create trigger zz_boom before update on public.door_lock_codes for each row execute function pg_temp.boom();
select lives_ok($$select pg_temp.report(jsonb_build_object('list', jsonb_build_object('ok', true, 'entries', pg_temp.kl()),
                                                           'status', jsonb_build_object('ok', true, 'battery', 77, 'gateway_online', true)))$$,
                'fix 4: an error in the reconcile does not stop the report');
drop trigger zz_boom on public.door_lock_codes;
select ok((select battery = 77 and list_read_at < now() - interval '29 minutes' and list_tried_at >= now() - interval '1 minute' from public.door_lock_status
            where property_id = 'd1500000-0000-4000-8000-0000000000a1') and pg_temp.st('zz-lk-k@test.invalid') = 'couldnt_check',
          'fix 4: the battery still reported; the list counts as "couldn''t check" (its read time unchanged)');
-- fix 9: after a failed read, the next try comes 10 minutes later while the last try failed
select ok(public.door_lock_list_due_v1('d1500000-0000-4000-8000-0000000000a1', now() + interval '10 minutes')
          and not public.door_lock_list_due_v1('d1500000-0000-4000-8000-0000000000a1', now() + interval '5 minutes'), 'fix 9: retried 10 minutes after a failed read, not 5');
-- fix 7: any entry not tied to a stay can be ticked as a house code, timed too; the save un-houses only entries still on the lock
select pg_temp.read(pg_temp.kl() || jsonb_build_array(pg_temp.e(70030, 'Old spare', 3, pg_temp.mnl(-30, '14:00'), pg_temp.mnl(30, '12:00'), null)));
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select ok((public.staff_door_lock_house_v1(array[70004, 70006, 70030]::bigint[]) ->> 'ok')::boolean, 'fix 7: timed entries (Spare one, Old spare) ticked as house codes');
reset role;
select pg_temp.read(pg_temp.kl());   -- Old spare is deleted on the lock
select pg_temp.who('d1600000-0000-4000-8000-0000000000a1');
set local role authenticated;
select public.staff_door_lock_house_v1(array[70004, 70006]::bigint[]);
reset role;
select ok((pg_temp.lk(70006)).kind = 'house' and (pg_temp.lk(70030)).kind = 'house' and (pg_temp.lk(70030)).gone_at is not null,
          'fix 7: Spare one stays house; the save leaves the gone entry''s tick as it was');
-- fix 5: an empty list right after one with entries is not believed; a second empty read in a row is
update public.door_lock_status set list_read_at = now() - interval '30 minutes', list_tried_at = now() - interval '30 minutes' where property_id = 'd1500000-0000-4000-8000-0000000000a1';
select pg_temp.read('[]'::jsonb);
select ok((pg_temp.dc('zz-lk-k@test.invalid')).ttlock_pwd_id = 70020 and pg_temp.st('zz-lk-k@test.invalid') = 'couldnt_check'
          and (select count(*) from public.door_lock_codes where gone_at is null) > 0, 'fix 5: one empty read after a full one: nothing changed, "couldn''t check"');
select pg_temp.read('[]'::jsonb);
select ok((select count(*) from public.door_lock_codes where gone_at is null) = 0 and (pg_temp.dc('zz-lk-k@test.invalid')).lock_check = 'not_found',
          'fix 5: a second empty read in a row: the lock really has none');

-- 20. The sign-in cache
set local role service_role;
select public.door_lock_token_put_v1('tok-abcdefgh', now() + interval '80 days');
select is(public.door_lock_token_v1() ->> 'token', 'tok-abcdefgh', 'kept and given back');
select public.door_lock_token_put_v1('tok-abcdefgh', now() + interval '12 hours');
select ok(public.door_lock_token_v1() is null, 'not with less than a day left');
reset role;

select * from finish();
rollback;
