-- Audit 22 Dec 2026 (migration 20270129000100): who is left off a stay, the edited phone and name, one get_missed_cleanings, and who may read the
-- cleaning-photos bucket. Fixtures are those of r5_who_is_staying.sql (synthetic house, uuids e5000200-..., names "Zz ..."). Everything rolls back.
begin;
select plan(24);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000200-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.d(n int) returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date + n $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.try(text), pg_temp.id(text), pg_temp.d(int) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

insert into auth.users(id, email) select pg_temp.id(u), 'zz-r5w-' || u || '@example.com' from unnest(array['01', '02', '03', '04', '05', '06']) u;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz R5W House', true), (pg_temp.id('b2'), 'Zz R5W Other', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'admin'), (pg_temp.id('02'), 'cleaner'), (pg_temp.id('03'), 'laundry'),
  (pg_temp.id('04'), 'finance'), (pg_temp.id('05'), 'inspector'), (pg_temp.id('06'), 'admin');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), pg_temp.id('b1') from unnest(array['01', '02', '03', '04', '05']) u;
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('06'), pg_temp.id('b2'));
insert into public.guests(id, property_id, name, phone) values (pg_temp.id('a1'), pg_temp.id('b1'), 'Zz Mark Booker', '+639170000001'),
  (pg_temp.id('a2'), pg_temp.id('b1'), 'Zz Ana Next', '+639170000003'), (pg_temp.id('a3'), pg_temp.id('b1'), 'Zz Far Guest', '+639170000004');
insert into public.guest_companions(id, guest_id, property_id, name, contact_number, id_photo_path, age_group, created_at) values
  (pg_temp.id('c2'), pg_temp.id('a1'), pg_temp.id('b1'), 'Zz Mark Booker', null, 'zzr5w/booker.jpg', 'adult', now() - interval '3 days'),
  (pg_temp.id('c1'), pg_temp.id('a1'), pg_temp.id('b1'), 'Zz Rita Lead', '+639170000002', 'zzr5w/rita.jpg', 'adult', now() - interval '2 days'),
  (pg_temp.id('c3'), pg_temp.id('a1'), pg_temp.id('b1'), 'Zz Kid', null, null, 'child', now() - interval '1 day'),
  (pg_temp.id('c4'), pg_temp.id('a2'), pg_temp.id('b1'), 'Zz Ana Next', null, 'zzr5w/ana.jpg', 'adult', now()),
  (pg_temp.id('c5'), pg_temp.id('a3'), pg_temp.id('b1'), 'Zz Far Guest', null, 'zzr5w/far.jpg', 'adult', now());
update public.guest_companions set id_face_thumb_path = id::text || '/face.webp' where id in (pg_temp.id('c1'), pg_temp.id('c4'), pg_temp.id('c5'));
insert into public.airbnb_reservations(id, property_id, confirmation_code, status, guest_name, guest_id, checkin_date, checkout_date) values
  (pg_temp.id('d1'), pg_temp.id('b1'), 'ZZR5W1', 'confirmed', 'Zz Mark Booker', pg_temp.id('a1'), pg_temp.d(-1), pg_temp.d(2)),
  (pg_temp.id('d2'), pg_temp.id('b1'), 'ZZR5W2', 'confirmed', 'Zz Ana Next', pg_temp.id('a2'), pg_temp.d(5), pg_temp.d(7)),
  (pg_temp.id('d3'), pg_temp.id('b1'), 'ZZR5W3', 'confirmed', 'Zz Far Guest', pg_temp.id('a3'), pg_temp.d(20), pg_temp.d(22));
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status, linked_reservation_id) values
  (pg_temp.id('e1'), pg_temp.id('b1'), 'zz-r5w-cur', 'airbnb', pg_temp.d(-1), pg_temp.d(2), 'Zz Mark Booker', 'confirmed', pg_temp.id('d1')),
  (pg_temp.id('e2'), pg_temp.id('b1'), 'zz-r5w-next', 'airbnb', pg_temp.d(5), pg_temp.d(7), 'Zz Ana Next', 'confirmed', pg_temp.id('d2')),
  (pg_temp.id('e3'), pg_temp.id('b1'), 'zz-r5w-far', 'airbnb', pg_temp.d(20), pg_temp.d(22), 'Zz Far Guest', 'confirmed', pg_temp.id('d3'));

create function pg_temp.names(p text) returns text language sql stable as $$
  select coalesce(string_agg(x ->> 'name', '|' order by x ->> 'name'), '') from _t, jsonb_array_elements(v -> 'people') x where k = p $$;
create function pg_temp.ver() returns int language sql stable security definer as $$ select version from public.stay_staying where property_id = 'e5000200-0000-4000-8000-0000000000b1' and stay_uid = 'zz-r5w-cur' $$;
grant execute on function pg_temp.names(text), pg_temp.ver() to public;
delete from public.stay_staying where property_id = pg_temp.id('b1');

-- 1-9 who is left off
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('p0', public.staff_stay_people_v1('zz-r5w-cur'));
select public.set_stay_staying_v1(pg_temp.id('b1'), 'zz-r5w-cur', 'Zz Rita Lead, Zz Mark Booker', 'admin', (select (v ->> 'version')::int from _t where k = 'p0'), 'Removed from this stay in the staff app', 'zz-dec22-1');
insert into _t values ('p1', public.staff_stay_people_v1('zz-r5w-cur'));
select public.set_stay_staying_v1(pg_temp.id('b1'), 'zz-r5w-cur', 'Zz Rita Lead', 'admin', pg_temp.ver(), 'Who is staying, staff app', 'zz-dec22-2');
insert into _t values ('p2', public.staff_stay_people_v1('zz-r5w-cur'));
select public.save_guest_companion_v1(pg_temp.id('a1'), null, '{"name":"Zz New Friend"}', null, 'test');
insert into _t values ('p3', public.staff_stay_people_v1('zz-r5w-cur'));
select public.set_stay_staying_v1(pg_temp.id('b1'), 'zz-r5w-cur', 'Zz Rita Lead, Zz New Friend, Zz Mark Booker', 'admin', pg_temp.ver(), 'Who is staying, staff app', 'zz-dec22-3');
insert into _t values ('p4', public.staff_stay_people_v1('zz-r5w-cur'));
select public.set_stay_staying_v1(pg_temp.id('b1'), 'zz-r5w-cur', '', 'admin', pg_temp.ver(), 'cleared', 'zz-dec22-4');
insert into _t values ('p5', public.staff_stay_people_v1('zz-r5w-cur'));
select public.set_stay_staying_v1(pg_temp.id('b1'), 'zz-r5w-cur', 'Zz Rita Lead', 'admin', pg_temp.ver(), 'only Rita', 'zz-dec22-5');
select public.set_stay_staying_v1(pg_temp.id('b1'), 'zz-r5w-cur', '', 'admin', pg_temp.ver(), 'Removed from this stay in the staff app', 'zz-dec22-6');
insert into _t values ('p6', public.staff_stay_people_v1('zz-r5w-cur'));
reset role;
select is(pg_temp.names('p0'), 'Zz Kid|Zz Mark Booker|Zz Rita Lead', 'nothing saved yet: every companion is listed, as before');
select is(pg_temp.names('p1'), 'Zz Mark Booker|Zz Rita Lead', 'the person removed stays removed');
select is(pg_temp.names('p2'), 'Zz Rita Lead', 'the booker switched off stays off');
select is((select v ->> 'booker_staying' from _t where k = 'p2'), 'false', 'and booker_staying says so');
select is(pg_temp.names('p3'), 'Zz New Friend|Zz Rita Lead', 'a companion added after the save shows');
select is(pg_temp.names('p4'), 'Zz Mark Booker|Zz New Friend|Zz Rita Lead', 'the booker switched on again shows, the removed one does not');
select is(pg_temp.names('p5'), 'Zz Kid|Zz Mark Booker|Zz New Friend|Zz Rita Lead', 'clearing the typed names with several people showing lists everyone again');
select is(pg_temp.names('p6'), '', 'taking off the last person leaves nobody');
select is((select count(*)::int from public.guest_companions where guest_id = pg_temp.id('a1')), 4, 'the guest''s own record keeps every companion');

-- 10-16 the edited phone and name
update public.guests set phone = '+639170009999', phone_e164 = '+639170009999' where id = pg_temp.id('a1');
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, guest_phone, guest_email, checkin_date, checkout_date, pax, total_amount, status, channel)
  values (pg_temp.id('f1'), pg_temp.id('b1'), pg_temp.id('a1'), 'Zz Form Name', '+639170001111', 'zz@example.invalid', pg_temp.d(40), pg_temp.d(42), 2, 5000, 'pending', 'facebook');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('c0', public.staff_stay_people_v1('zz-r5w-cur')), ('f0', public.staff_booking_folio_v1(pg_temp.id('b1'), pg_temp.id('f1'), null));
insert into _t values ('s1', pg_temp.try($$select public.save_guest_profile_v1('e5000200-0000-4000-8000-0000000000a1', '{"display_name":"Zz Edited Name","contact_number":"+639170002222"}', null, 'test')$$));
insert into _t values ('c1', public.staff_stay_people_v1('zz-r5w-cur')), ('f1', public.staff_booking_folio_v1(pg_temp.id('b1'), pg_temp.id('f1'), null));
insert into _t values ('s2_null', pg_temp.try($$select public.save_guest_profile_v1('e5000200-0000-4000-8000-0000000000a1', '{"contact_number":"+639170003333"}', null, 'test')$$));
insert into _t select 's2', public.save_guest_profile_v1('e5000200-0000-4000-8000-0000000000a1', '{"contact_number":"+639170003333"}', (select (v -> 'contact' ->> 'version')::int from _t where k = 'f1'), 'test');
reset role;
select is((select v -> 'booker' ->> 'phone' from _t where k = 'c0'), '+639170009999', 'no typed number: the one on the guest');
select is((select v -> 'booker' ->> 'phone' from _t where k = 'c1'), '+639170002222', 'the typed number wins for the stay''s Call');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t select 'folio2', public.staff_booking_folio_v1(pg_temp.id('b1'), pg_temp.id('f1'), null);
reset role;
select ok((select v -> 'booking' ->> 'guest_name' = 'Zz Form Name' and v -> 'contact' ->> 'phone' = '+639170001111' from _t where k = 'f0'), 'Edit booking before an edit: the booking form''s name and phone');
select ok((select v -> 'booking' ->> 'guest_name' = 'Zz Edited Name' and v -> 'contact' ->> 'phone' = '+639170002222' from _t where k = 'f1'), 'after an edit: the edited ones');
select is((select v ->> 'err' from _t where k = 's2_null'), '40001', 'a second edit without the version is refused (why contact.version is sent)');
select is((select v ->> 'ok' from _t where k = 's2'), 'true', 'a second edit with contact.version saves');
select ok((select prosrc like '%coalesce(nullif(btrim(d.contact_number)%' from pg_proc where oid = 'public.staff_guest_contact_v1(uuid)'::regprocedure), 'staff_guest_contact_v1 (Today''s Call) reads the typed number first');

-- 17-18 one get_missed_cleanings
select is((select count(*)::int from pg_proc where proname = 'get_missed_cleanings' and pronamespace = 'public'::regnamespace), 1, 'one get_missed_cleanings');
select lives_ok($$select * from public.get_missed_cleanings(p_property_id => 'e5000200-0000-4000-8000-0000000000b1')$$, 'the alert''s call, with only p_property_id, runs');

-- 19-24 the cleaning-photos bucket
insert into storage.objects(bucket_id, name) values
  ('cleaning-photos', pg_temp.id('b1') || '/' || pg_temp.id('01') || '/' || gen_random_uuid() || '/pay-proof.jpg'),
  ('cleaning-photos', pg_temp.id('b1') || '/' || pg_temp.id('02') || '/' || gen_random_uuid() || '/kitchen.jpg'),
  ('cleaning-photos', '2026-07-25/zz-legacy.jpg');
create function pg_temp.seen() returns text language sql stable as $$ select coalesce(string_agg(regexp_replace(name, '^.*/', ''), '|' order by regexp_replace(name, '^.*/', '')), '') from storage.objects where bucket_id = 'cleaning-photos' and (name like 'e5000200%' or name like '%zz-legacy%') $$;
grant execute on function pg_temp.seen() to public;
select pg_temp.as_user(pg_temp.id('01')); insert into _t values ('o_admin', to_jsonb(pg_temp.seen()));
select pg_temp.as_user(pg_temp.id('02')); insert into _t values ('o_cleaner', to_jsonb(pg_temp.seen()));
select pg_temp.as_user(pg_temp.id('03')); insert into _t values ('o_supplies', to_jsonb(pg_temp.seen()));
select pg_temp.as_user(pg_temp.id('04')); insert into _t values ('o_finance', to_jsonb(pg_temp.seen()));
select pg_temp.as_user(pg_temp.id('05')); insert into _t values ('o_inspector', to_jsonb(pg_temp.seen()));
select pg_temp.as_user(pg_temp.id('06')); insert into _t values ('o_other', to_jsonb(pg_temp.seen()));
reset role;
select is((select v #>> '{}' from _t where k = 'o_admin'), 'kitchen.jpg|pay-proof.jpg', 'an admin reads every photo of the house');
select is((select v #>> '{}' from _t where k = 'o_cleaner'), 'kitchen.jpg', 'a cleaner reads only what they uploaded, not the payment screenshot');
select is((select v #>> '{}' from _t where k = 'o_supplies'), '', 'supplies read nothing of others');
select is((select v #>> '{}' from _t where k = 'o_finance'), 'kitchen.jpg|pay-proof.jpg', 'finance reads them');
select is((select v #>> '{}' from _t where k = 'o_inspector'), 'kitchen.jpg|pay-proof.jpg', 'an inspector still reads the cleaning photos');
select is((select v #>> '{}' from _t where k = 'o_other'), '', 'staff of another house read nothing');

select * from finish();
rollback;
