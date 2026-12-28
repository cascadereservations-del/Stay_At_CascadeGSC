-- door_code_sure_end_20270221: a guest's code always stops at the check-out, also one without an end date and one whose earlier end the lock did not take.
-- Family, back-up and unsorted entries are never touched. MADE-UP property, stays, entries and codes only. Inside begin/rollback.
begin;
select plan(25);
create function pg_temp.mnl(d integer, t time) returns timestamptz language sql stable as $$ select ((public.manila_today() + d) + t) at time zone 'Asia/Manila' $$;
create function pg_temp.pass(d integer, t time) returns void language sql as $$ select set_config('se.p', public.door_codes_tick_v1(pg_temp.mnl(d, t))::text, true) $$;
create function pg_temp.job(u text) returns text language sql as $$
  select string_agg(x ->> 'op', ',') from jsonb_array_elements(current_setting('se.p')::jsonb -> 'jobs') x where x ->> 'id' in (select id::text from public.door_codes where stay_uid = u) $$;
create function pg_temp.prot(p bigint) returns boolean language sql as $$ select (current_setting('se.p')::jsonb -> 'protect') @> to_jsonb(p) $$;
create function pg_temp.live(u text) returns boolean language sql as $$ select exists (select 1 from public.door_codes where stay_uid = u and removed_at is null) $$;
insert into public.properties(id, name, is_active) values ('dc500000-0000-4000-8000-0000000000e2', 'Synthetic Sure End', true);
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
select 'dc500000-0000-4000-8000-0000000000e2', v.u, 'airbnb', 'confirmed', public.manila_today() + v.a, public.manila_today() + v.b, v.n
from (values ('zz-se-a@test.invalid', 40, 42, 'Asa Alpha'), ('zz-se-b@test.invalid', 45, 47, 'Bea Bravo'), ('zz-se-c@test.invalid', 50, 52, 'Cam Charlie'),
             ('zz-se-d@test.invalid', 55, 57, 'Dee Delta'), ('zz-se-e@test.invalid', 60, 62, 'Eve Echo')) v(u, a, b, n);
update public.app_settings set value = value || '{"lock_writes": true}'::jsonb where key = 'door_codes';
select ok((public.door_codes_tick_v1(pg_temp.mnl(39, '09:00')) ->> 'ok')::boolean, 'the pass makes the codes');
do $$ declare r record; begin
  for r in select u, 'zz-se-' || u || '@test.invalid' uid, 950000 + ascii(u) pwd from unnest(array['a', 'b', 'c', 'd', 'e']) u loop
    if pg_temp.live(r.uid) then continue; end if;
    perform public.door_code_put_v1('dc500000-0000-4000-8000-0000000000e2', r.uid, (610000 + ascii(r.u) * 37)::text, 'custom', null, null);
  end loop;
end $$;
select is((select count(*)::int from public.door_codes where property_id = 'dc500000-0000-4000-8000-0000000000e2' and removed_at is null), 5, 'five stays with a code');
-- a: no end, his name. b: no end, a family name. c: no end, another name, tied by an admin. d: the lock kept a later end. e: the lock has the right end
insert into public.door_lock_codes(property_id, pwd_id, name, pwd_type, start_at, end_at, first_seen_at, seen_at, kind, stay_uid, linked_how, linked_at)
select 'dc500000-0000-4000-8000-0000000000e2', v.p, v.n, case when v.e is null then 2 else 3 end, pg_temp.mnl(v.d - 2, '14:00'), v.e, now(), now(), 'guest', 'zz-se-' || v.u || '@test.invalid', v.h, now()
from (values ('a', 950001, 'Asa 2 nights', 42, null::timestamptz, 'typed'), ('b', 950002, 'Family key', 47, null, 'typed'), ('c', 950003, 'Spare', 52, null, 'admin'),
             ('d', 950004, 'Dee', 57, pg_temp.mnl(58, '12:00'), 'typed'), ('e', 950005, 'Eve', 62, pg_temp.mnl(62, '12:00'), 'typed')) v(u, p, n, d, e, h);
update public.door_codes c set ttlock_pwd_id = l.pwd_id, lock_status = 'on_lock', on_lock_at = now(), linked_how = l.linked_how from public.door_lock_codes l where l.stay_uid = c.stay_uid and c.removed_at is null
  and l.property_id = 'dc500000-0000-4000-8000-0000000000e2';
insert into public.door_lock_codes(property_id, pwd_id, name, pwd_type, first_seen_at, seen_at, kind) values
  ('dc500000-0000-4000-8000-0000000000e2', 950008, 'Asa old', 2, now(), now(), 'unsorted'), ('dc500000-0000-4000-8000-0000000000e2', 950009, 'Asa house', 2, now(), now(), 'house');

select ok(not public.door_lock_protected_v1('dc500000-0000-4000-8000-0000000000e2', 950001) and not public.door_lock_protected_v1('dc500000-0000-4000-8000-0000000000e2', 950003),
          'no end: the guest''s own name or an admin''s Link = the app may end it');
select ok(public.door_lock_protected_v1('dc500000-0000-4000-8000-0000000000e2', 950002) and public.door_lock_protected_v1('dc500000-0000-4000-8000-0000000000e2', 950008)
          and public.door_lock_protected_v1('dc500000-0000-4000-8000-0000000000e2', 950009), 'another name, unsorted and house entries stay protected');

select pg_temp.pass(42, '11:55');
select ok(pg_temp.live('zz-se-a@test.invalid') and pg_temp.job('zz-se-a@test.invalid') is null, 'before the check-out: nothing');
select pg_temp.pass(42, '12:15');
select ok(not pg_temp.live('zz-se-a@test.invalid') and pg_temp.job('zz-se-a@test.invalid') = 'delete', 'no end: deleted 15 minutes after the check-out');
select ok(not pg_temp.prot(950001) and not pg_temp.prot(950003), 'and the list "protect" does not hold it back: the function drops each job for an entry in it');
select ok(pg_temp.prot(950002) and pg_temp.prot(950008) and pg_temp.prot(950009), 'another name, unsorted and house entries are in "protect"');
update public.door_codes set lock_status = 'failed', lock_tried_at = pg_temp.mnl(42, '12:15') where stay_uid = 'zz-se-a@test.invalid';
select pg_temp.pass(42, '12:35');
select is(pg_temp.job('zz-se-a@test.invalid'), 'delete', 'the lock did not answer: the delete is sent again');
select pg_temp.pass(47, '12:15');
select ok(pg_temp.live('zz-se-b@test.invalid') and pg_temp.job('zz-se-b@test.invalid') is null, 'a no-end entry with another name is not touched');
select pg_temp.pass(48, '12:15');
select ok(pg_temp.live('zz-se-b@test.invalid') and pg_temp.job('zz-se-b@test.invalid') is null, 'nor a day later');
select ok(exists (select 1 from jsonb_array_elements(public.door_lock_needs_v1('dc500000-0000-4000-8000-0000000000e2', pg_temp.mnl(47, '12:15'))) x
                   where x ->> 'reason' = 'still_open' and (x ->> 'pwd_id')::bigint = 950002), 'and the owner is told that it still opens');
-- c: Airbnb gives the booking a new uid in the stay
insert into public.airbnb_reservations(id, property_id, confirmation_code, checkin_date, checkout_date) values
  ('dc800000-0000-4000-8000-0000000000c2', 'dc500000-0000-4000-8000-0000000000e2', 'HMZZTEST91', public.manila_today() + 50, public.manila_today() + 52);
update public.calendar_events set status = 'cancelled', linked_reservation_id = 'dc800000-0000-4000-8000-0000000000c2' where uid = 'zz-se-c@test.invalid';
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, linked_reservation_id)
values ('dc500000-0000-4000-8000-0000000000e2', 'zz-se-c2@test.invalid', 'airbnb', 'confirmed', public.manila_today() + 50, public.manila_today() + 52, 'Cam Charlie', 'dc800000-0000-4000-8000-0000000000c2');
select pg_temp.pass(51, '12:00');
select ok(pg_temp.live('zz-se-c2@test.invalid') and (select stay_uid = 'zz-se-c2@test.invalid' from public.door_lock_codes where pwd_id = 950003 and property_id = 'dc500000-0000-4000-8000-0000000000e2'),
          'a new uid: the code and its lock entry move together');
select pg_temp.pass(51, '12:05');
select pg_temp.pass(52, '12:15');
select is(pg_temp.job('zz-se-c2@test.invalid'), 'delete', 'tied by an admin, booking re-issued: deleted at the check-out');
-- g: an old removed code that still points at d's entry (a link moved to another booking)
insert into public.door_codes(property_id, stay_uid, kind, code, valid_from, valid_to, lock_name, ttlock_pwd_id, lock_status, removed_at, removed_reason)
select property_id, 'zz-se-g@test.invalid', kind, '619999', valid_from, valid_to, lock_name, ttlock_pwd_id, 'pending', pg_temp.mnl(55, '09:00'), 'cancelled' from public.door_codes
 where stay_uid = 'zz-se-d@test.invalid' and removed_at is null;
select pg_temp.pass(56, '12:00');
select ok(pg_temp.live('zz-se-d@test.invalid') and pg_temp.job('zz-se-g@test.invalid') is null, 'a removed code sends no delete while a guest uses the same entry');
select is((select lock_status from public.door_codes where stay_uid = 'zz-se-d@test.invalid' and removed_at is null), 'on_lock', 'd is on the lock, with a later end there');
select pg_temp.pass(57, '12:15');
select ok(not pg_temp.live('zz-se-d@test.invalid') and pg_temp.job('zz-se-d@test.invalid') = 'delete', 'the lock kept a later end: deleted, not left until that end');
select is(pg_temp.job('zz-se-g@test.invalid'), null, 'the old code of another booking never sends it');
-- h: the entry of a cancelled booking (h) was just tied by an admin to a new one (e2); the code row of the new one comes with the next list read
insert into public.door_lock_codes(property_id, pwd_id, name, pwd_type, first_seen_at, seen_at, kind, stay_uid, linked_how, linked_at)
values ('dc500000-0000-4000-8000-0000000000e2', 950010, 'Spare 2', 2, now(), now(), 'guest', 'zz-se-h@test.invalid', 'admin', now());
insert into public.door_codes(property_id, stay_uid, kind, code, valid_from, valid_to, lock_name, ttlock_pwd_id, lock_status, removed_at, removed_reason)
values ('dc500000-0000-4000-8000-0000000000e2', 'zz-se-h@test.invalid', 'custom', '619998', pg_temp.mnl(58, '14:00'), pg_temp.mnl(60, '12:00'), 'H', 950010, 'pending', pg_temp.mnl(57, '09:00'), 'cancelled');
select pg_temp.pass(58, '13:00');
select is(pg_temp.job('zz-se-h@test.invalid'), 'delete', 'cancelled, and the entry is still its own: deleted');
update public.door_lock_codes set stay_uid = 'zz-se-e2@test.invalid' where property_id = 'dc500000-0000-4000-8000-0000000000e2' and pwd_id = 950010;
select pg_temp.pass(58, '13:05');
select is(pg_temp.job('zz-se-h@test.invalid'), null, 'tied to another booking that has no code row yet: not deleted');
select pg_temp.pass(62, '12:15');
select ok(pg_temp.live('zz-se-e@test.invalid') and pg_temp.job('zz-se-e@test.invalid') is null, 'the right end on the lock: kept 12 hours in the app, as before');

-- lock_writes off: the lock is the record, nothing is ended while its entry opens
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb where key = 'door_codes';
select pg_temp.pass(48, '13:00');
select ok(pg_temp.live('zz-se-b@test.invalid'), 'lock_writes off: the clock waits for the lock, as before');
select is(jsonb_array_length(coalesce(current_setting('se.p')::jsonb -> 'jobs', '[]'::jsonb)), 0, 'lock_writes off: no job');
select ok(public.door_lock_waits_v1('dc500000-0000-4000-8000-0000000000e2', 950003, pg_temp.mnl(53, '12:00')), 'lock_writes off: also one that the app may end');
select ok((select bool_and(not has_function_privilege(r, f, 'execute')) from unnest(array['authenticated', 'anon', 'service_role']) r,
  unnest(array['public.door_lock_waits_v1(uuid,bigint,timestamptz)', 'public.door_lock_protected_v1(uuid,bigint)']) f), 'the helpers stay internal');
select * from finish();
rollback;
