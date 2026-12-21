-- Release s139_prep_list_changed_20270116 (build-dec18): the one "Prepare list changed" alert, and only an owner or admin may write an edit mark (E:...) on the Prepare list.
-- Synthetic fixtures only (uuids 51390000-..., names "Zz S139 ..."); everything rolls back. Fixtures and table reads run as the owner role; only the RPC calls run as the staff roles.
--   Houses: b1 (main), b2 (another house). Staff: 01 owner (no property row: reaches every house), 02 admin of b1, 04 cleaner, 05 laundry, 08 inspector, 09 admin of b2 only.
begin;
select plan(30);

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid) to public;
create function pg_temp.as_anon() returns void language sql as $$
  select set_config('request.jwt.claims', '{"role": "anon"}', true), set_config('role', 'anon', true);
$$;
grant execute on function pg_temp.as_anon() to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('51390000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.try(text), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- =============================================================================================================================================
-- Contract
-- =============================================================================================================================================
select has_function('public', 'prep_list_changed_v1', array['uuid', 'text', 'text'], 'prep_list_changed_v1 has the contract signature');
select ok(has_function_privilege('authenticated', 'public.prep_list_changed_v1(uuid,text,text)', 'execute'), 'signed-in staff may call prep_list_changed_v1');
select ok(not has_function_privilege('anon', 'public.prep_list_changed_v1(uuid,text,text)', 'execute'), 'anon may not call prep_list_changed_v1');
select ok((select relrowsecurity from pg_class where oid = 'public.s139_release_objects'::regclass), 'the s139 marker table has row level security on');
select ok(exists (select 1 from public.s139_release_objects where object = 'function:prep_list_changed_v1'), 'the marker lists prep_list_changed_v1');
select is((select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_prep_tick_v1(text,text,boolean)'::regprocedure),
  case when (public.s137_role_label_v1('laundry') = 'Supplies') then '96ea4d6e70af2cd9def2fe4453e9a565' else 'f0a589b8a16250b8784bee352aaa03f4' end, 'staff_prep_tick_v1 is the s139 body (r5: with supplies in its role list)');

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id, email) select pg_temp.id('0' || n), 'zz139-u' || n || '@example.com' from generate_series(1, 9) n;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S139 House', true), (pg_temp.id('b2'), 'Zz S139 Other House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('04'), 'cleaner'), (pg_temp.id('05'), 'laundry'),
  (pg_temp.id('08'), 'inspector'), (pg_temp.id('09'), 'admin');
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('02'), pg_temp.id('b1')), (pg_temp.id('04'), pg_temp.id('b1')), (pg_temp.id('05'), pg_temp.id('b1')),
  (pg_temp.id('08'), pg_temp.id('b1')), (pg_temp.id('09'), pg_temp.id('b2'));
insert into public.calendar_events(property_id, uid, checkin_date, checkout_date, guest_name, status) values
  (pg_temp.id('b1'), 'zz139-next@airbnb.com', public.manila_today() + 1, public.manila_today() + 3, 'Zz Mira Guest', 'confirmed');

-- =============================================================================================================================================
-- The alert
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('a1', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Removed Coffee (3-in-1);   Added Baby crib')$$));
insert into _t values ('a2', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Removed Coffee (3-in-1); Added Baby crib')$$));
insert into _t values ('ph', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Added towel, guest number 0917 123 4567')$$));
insert into _t values ('unk', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nostay', 'Added Extra water')$$));
insert into _t values ('bk', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'bad key!', 'Added Extra water')$$));
insert into _t values ('bs0', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', '   ')$$));
insert into _t values ('bs1', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', repeat('x', 301))$$));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('own', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Added Chocolates')$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('cl', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Added Chocolates x')$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('la', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Added Chocolates y')$$));
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('ot', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Added Chocolates z')$$));
select pg_temp.as_anon();
insert into _t values ('an', pg_temp.try($$select public.prep_list_changed_v1(pg_temp.id('b1'), 'zz139-nextairbnbcom', 'Added Chocolates w')$$));
reset role;

select is((select v ->> 'ok' from _t where k = 'a1'), 'true', 'an admin of the house sends the alert');
select ok((select v ->> 'push' in ('now', 'deferred') from _t where k = 'a1'), 'the alert pushes now, or at 07:00 in quiet hours');
select is((select v ->> 'push' from _t where k = 'a2'), 'skipped', 'the same change within 10 minutes is a double tap and is skipped');
select is((select count(*)::int from public.supply_reminders s where s.property_id = pg_temp.id('b1') and s.ref = 'zz139-nextairbnbcom' and s.push_body like '%Baby crib'), 1,
  'the double tap made no second row');
select is((select s.push_title from public.supply_reminders s where s.ref = 'zz139-nextairbnbcom' and s.push_body like '%Baby crib'), 'Prepare list changed', 'title is Prepare list changed');
select ok((select s.push_body ~ '^For .+ \([A-Z][a-z]{2}\): Removed Coffee \(3-in-1\); Added Baby crib$' from public.supply_reminders s where s.ref = 'zz139-nextairbnbcom' and s.push_body like '%Baby crib'),
  'body names the guest and arrival day, then the change with spaces folded');
select is((select s.audience_roles from public.supply_reminders s where s.ref = 'zz139-nextairbnbcom' and s.push_body like '%Baby crib'), case when (public.s137_role_label_v1('laundry') = 'Supplies') then array['cleaner', 'inspector', 'supplies', 'laundry'] else array['cleaner', 'inspector', 'laundry'] end,
  'laundry, the cleaner and the inspector get it (r5: supplies too)');
select ok((select s.skip_user = pg_temp.id('02') and s.request_id is null and s.kind = 'item_request_new' from public.supply_reminders s where s.ref = 'zz139-nextairbnbcom' and s.push_body like '%Baby crib'),
  'the sender is skipped and the row is never counted as an item request');
select ok((select s.push_body like '%[hidden]%' and s.push_body !~ '[0-9]{4}' from public.supply_reminders s where s.ref = 'zz139-nextairbnbcom' and s.push_body like '%towel%'),
  'a phone number in the summary is hidden');
select is((select s.push_body from public.supply_reminders s where s.ref = 'zz139-nostay'), 'For the next guest: Added Extra water', 'a stay the calendar does not know says the next guest');
select is((select v ->> 'reason' from _t where k = 'bk'), 'bad_stay_key', 'a bad stay key is refused');
select is((select v ->> 'reason' from _t where k = 'bs0'), 'bad_summary', 'an empty summary is refused');
select is((select v ->> 'reason' from _t where k = 'bs1'), 'bad_summary', 'a summary over 300 characters is refused');
select is((select v ->> 'ok' from _t where k = 'own'), 'true', 'the owner sends the alert for any house');
select is((select v ->> 'reason' from _t where k = 'cl'), 'not_authorized', 'a cleaner cannot send it');
select is((select v ->> 'reason' from _t where k = 'la'), 'not_authorized', 'laundry cannot send it');
select is((select v ->> 'reason' from _t where k = 'ot'), 'not_authorized', 'an admin of another house cannot send it');
select ok((select v ? 'err' from _t where k = 'an'), 'anon cannot call it');

-- =============================================================================================================================================
-- Only an owner or admin writes an edit mark
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('tc1', pg_temp.try($$select public.staff_prep_tick_v1('zz139-nextairbnbcom', 'E:x:Sabc', true)$$));
insert into _t values ('tc2', pg_temp.try($$select public.staff_prep_tick_v1('zz139-nextairbnbcom', 'p:Welcome note', true)$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('tl1', pg_temp.try($$select public.staff_prep_tick_v1('zz139-nextairbnbcom', 'E:a:crib1:-:Baby crib', true)$$));
insert into _t values ('tl2', pg_temp.try($$select public.staff_prep_tick_v1('zz139-nextairbnbcom', 'p:Bath towel', true)$$));
select pg_temp.as_user(pg_temp.id('08'));
insert into _t values ('ti1', pg_temp.try($$select public.staff_prep_tick_v1('zz139-nextairbnbcom', 'E:q:Sabc:2', true)$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('ta1', pg_temp.try($$select public.staff_prep_tick_v1('zz139-nextairbnbcom', 'E:x:Sabc', true)$$));
reset role;

select is((select v ->> 'reason' from _t where k = 'tc1'), 'not_authorized', 'a cleaner cannot remove an item from the list');
select is((select v ->> 'ok' from _t where k = 'tc2'), 'true', 'a cleaner still ticks an item');
select is((select v ->> 'reason' from _t where k = 'tl1'), 'not_authorized', 'laundry cannot add an item to the list');
select is((select v ->> 'ok' from _t where k = 'tl2'), 'true', 'laundry still ticks an item');
select is((select v ->> 'reason' from _t where k = 'ti1'), 'not_authorized', 'the inspector cannot change a count');
select is((select v ->> 'ok' from _t where k = 'ta1'), 'true', 'an admin edits the list');

select * from finish();
rollback;
