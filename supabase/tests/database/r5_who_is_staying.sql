-- r5_server_20270128 (migration 20270128000200): set_stay_lead_v1, the lead in staff_primary_id_path_v1, face crops (column, setter, bucket, policy helper),
-- staff_stay_people_v1 and staff_guest_faces_v1. Synthetic fixtures only (uuids e5000200-..., names "Zz ..."); the stays sit in a synthetic house so its
-- current and next stay are these. Fixture rows run as the owner role; only the RPC calls run as the staff roles. Everything rolls back.
--   house b1 (b2 another).  staff a1 admin b1, c1 cleaner b1, l1 laundry b1, f1 finance b1, i1 inspector b1, x2 admin b2.
--   stays e1 in the house now (guest g1: booker "Zz Mark Booker", companions k1 "Zz Rita Lead", k2 "Zz Mark Booker", k3 "Zz Kid"),
--         e2 arriving next (g2, companion k4), e3 far ahead (g3, companion k5).
begin;
select plan(56);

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

-- 1-8 shape and grants
select ok(has_function_privilege('authenticated', 'public.set_stay_lead_v1(text,uuid)', 'execute') and not has_function_privilege('anon', 'public.set_stay_lead_v1(text,uuid)', 'execute'), 'set_stay_lead_v1: authenticated, not anon');
select ok(has_function_privilege('authenticated', 'public.staff_stay_people_v1(text)', 'execute') and not has_function_privilege('anon', 'public.staff_stay_people_v1(text)', 'execute'), 'staff_stay_people_v1: authenticated, not anon');
select ok(has_function_privilege('authenticated', 'public.staff_guest_faces_v1(text[])', 'execute') and not has_function_privilege('anon', 'public.staff_guest_faces_v1(text[])', 'execute'), 'staff_guest_faces_v1: authenticated, not anon');
select ok(has_function_privilege('service_role', 'public.set_id_face_thumb_v1(uuid,text,text)', 'execute') and not has_function_privilege('authenticated', 'public.set_id_face_thumb_v1(uuid,text,text)', 'execute'), 'set_id_face_thumb_v1: service_role only');
select ok((select file_size_limit = 2097152 and allowed_mime_types @> array['image/jpeg', 'image/webp', 'image/png'] and cardinality(allowed_mime_types) = 3 from storage.buckets where id = 'guest-faces'),
          'guest-faces: 2 MB, jpeg/webp/png only');
select ok((select bool_and(p.prosecdef and p.proconfig @> array['search_path=""']) from pg_proc p where p.pronamespace = 'public'::regnamespace
            and p.proname in ('set_stay_lead_v1', 'staff_stay_people_v1', 'staff_guest_faces_v1', 'set_id_face_thumb_v1', 'staff_can_view_guest_face_v1', 'staff_primary_id_path_v1')), 'all security definer, empty search_path');
select has_column('public', 'stay_staying', 'lead_companion_id', 'stay_staying.lead_companion_id exists');
select ok(exists (select 1 from storage.buckets where id = 'guest-faces' and public = false), 'guest-faces bucket is private');
select ok(exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'guest faces staff read' and cmd = 'SELECT'), 'guest faces storage read policy');

-- fixtures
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

-- 9-18 the lead
select is(public.staff_primary_id_path_v1(pg_temp.id('a1')), 'zzr5w/booker.jpg', 'no lead: the booker''s own photo (old rule)');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('lead1', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', 'e5000200-0000-4000-8000-0000000000c1')$$));
insert into _t values ('lead2', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', 'e5000200-0000-4000-8000-0000000000c1')$$));
insert into _t values ('lead_other_guest', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', 'e5000200-0000-4000-8000-0000000000c4')$$));
insert into _t values ('lead_unknown_stay', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-nope', null)$$));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('lead_laundry', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', null)$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('lead_finance', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', null)$$));
reset role;
select ok((select v ->> 'ok' = 'true' and v ->> 'changed' = 'true' and (v ->> 'version')::int = 1 and v ->> 'lead_companion_id' = pg_temp.id('c1')::text from _t where k = 'lead1'), 'a cleaner sets the lead');
select ok((select v ->> 'changed' = 'false' and (v ->> 'version')::int = 1 from _t where k = 'lead2'), 'the same lead again changes nothing');
select is(public.staff_primary_id_path_v1(pg_temp.id('a1')), 'zzr5w/rita.jpg', 'the ID shown for the guest is now the lead''s');
select is((select count(*)::int from public.stay_staying_history where property_id = pg_temp.id('b1') and stay_uid = 'zz-r5w-cur' and action = 'lead'), 1, 'one history row, action lead');
select is((select v ->> 'err' from _t where k = 'lead_other_guest'), '22023', 'a companion of another guest is refused');
select is((select v ->> 'err' from _t where k = 'lead_unknown_stay'), 'P0002', 'an unknown stay is not found');
select is((select v ->> 'err' from _t where k = 'lead_laundry'), '42501', 'the laundry cannot set the lead');
select is((select v ->> 'err' from _t where k = 'lead_finance'), '42501', 'finance cannot set the lead');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('clear', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', null)$$));
reset role;
select ok((select v ->> 'changed' = 'true' and v -> 'lead_companion_id' = 'null'::jsonb from _t where k = 'clear') and public.staff_primary_id_path_v1(pg_temp.id('a1')) = 'zzr5w/booker.jpg',
          'an admin clears the lead; the old rule is back');
select pg_temp.as_user(pg_temp.id('01'));
select public.set_stay_lead_v1('zz-r5w-cur', pg_temp.id('c1'));
reset role;
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('idobj', to_jsonb(public.staff_can_view_guest_id_object_v1('zzr5w/rita.jpg')));
insert into _t values ('idobj_old', to_jsonb(public.staff_can_view_guest_id_object_v1('zzr5w/booker.jpg')));
reset role;
select ok((select v = 'true'::jsonb from _t where k = 'idobj') and (select v = 'true'::jsonb from _t where k = 'idobj_old'), 'storage: a cleaner may open the lead''s ID and the booker''s (everyone on the stay since 20270131)');

-- review fix: staff may set a lead only on the current or next stay and only while none is set; owner/admin always
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('lead_staff_change', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', 'e5000200-0000-4000-8000-0000000000c2')$$));
insert into _t values ('lead_staff_clear', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-cur', null)$$));
insert into _t values ('lead_staff_far', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-far', 'e5000200-0000-4000-8000-0000000000c5')$$));
insert into _t values ('lead_staff_next', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-next', 'e5000200-0000-4000-8000-0000000000c4')$$));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('lead_admin_far', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-far', 'e5000200-0000-4000-8000-0000000000c5')$$));
insert into _t values ('lead_admin_change', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-next', null)$$));
reset role;
select ok((select v ->> 'err' = '42501' from _t where k = 'lead_staff_change') and (select v ->> 'err' = '42501' from _t where k = 'lead_staff_clear')
          and (select lead_companion_id = pg_temp.id('c1') from public.stay_staying where property_id = pg_temp.id('b1') and stay_uid = 'zz-r5w-cur'),
          'a cleaner cannot change or clear a lead that is already set');
select is((select v ->> 'err' from _t where k = 'lead_staff_far'), '42501', 'a cleaner cannot set the lead of a stay that is neither current nor next');
select ok((select v ->> 'changed' = 'true' from _t where k = 'lead_staff_next'), 'a cleaner sets the lead of the next stay while none is set');
select ok((select v ->> 'changed' = 'true' from _t where k = 'lead_admin_far') and (select v ->> 'changed' = 'true' from _t where k = 'lead_admin_change'),
          'an admin sets the lead of any stay and changes a set one');

-- 19-31 the people of a stay
update public.stay_staying set names = 'Zz Rita Lead, Zz Guest Friend', source = 'admin' where property_id = pg_temp.id('b1') and stay_uid = 'zz-r5w-cur';
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('p_cur', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-cur')$$));
insert into _t values ('p_next', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-next')$$));
insert into _t values ('p_far', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-far')$$));
insert into _t values ('p_none', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-nope')$$));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('p_laundry', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-cur')$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('p_finance', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-cur')$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('p_inspector', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-cur')$$));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('p_admin_far', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-far')$$));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('p_other_admin', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-cur')$$));
reset role;
select ok((select v -> 'booker' = jsonb_build_object('name', 'Zz Mark Booker', 'phone', '+639170000001') from _t where k = 'p_cur'), 'in the house: the booker''s name and phone');
select ok((select v -> 'people' -> 0 @> jsonb_build_object('companion_id', pg_temp.id('c1'), 'name', 'Zz Rita Lead', 'is_lead', true, 'phone', '+639170000002',
                                                             'face_path', pg_temp.id('c1')::text || '/face.webp', 'age_group', 'adult') from _t where k = 'p_cur'), 'the lead first, with phone and face crop');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('companion_id', null, 'name', 'Zz Guest Friend', 'is_lead', false)) from _t where k = 'p_cur'), 'a typed name with no companion row is a person too');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('companion_id', pg_temp.id('c3'), 'age_group', 'child', 'phone', null, 'face_path', null)) from _t where k = 'p_cur'), 'a child with no number and no crop');
select is((select jsonb_array_length(v -> 'people') from _t where k = 'p_cur'), 4, 'four people: three companions and one typed name');
select ok((select v::text !~ 'zzr5w/' and v::text !~* 'email' and v::text !~ '@' from _t where k = 'p_cur'), 'no ID photo path and no e-mail in the answer');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('companion_id', pg_temp.id('c1'), 'has_id', true), jsonb_build_object('companion_id', pg_temp.id('c3'), 'has_id', false),
                                                    jsonb_build_object('name', 'Zz Guest Friend', 'has_id', false))
                  and not exists (select 1 from jsonb_array_elements(v -> 'people') p where not (p ? 'has_id')) from _t where k = 'p_cur'), 'has_id: the flag on every person, true only with an ID photo on file');
select is((select v ->> 'booker_staying' from _t where k = 'p_cur'), 'true', 'the booker is staying (a companion row carries the booker''s name)');
select ok((select v -> 'booker' ->> 'phone' is null and not exists (select 1 from jsonb_array_elements(v -> 'people') p where p ->> 'phone' is not null) from _t where k = 'p_next'),
          'the next stay, days away: no phone for staff');
select is((select v ->> 'err' from _t where k = 'p_far'), '42501', 'a stay that is neither current nor next is refused to a cleaner');
select is((select v ->> 'err' from _t where k = 'p_none'), 'P0002', 'an unknown stay is not found');
select is((select v ->> 'ok' from _t where k = 'p_laundry'), 'true', 'the laundry reads the current stay');
select ok((select v ->> 'err' = '42501' from _t where k = 'p_finance') and (select v ->> 'err' = '42501' from _t where k = 'p_inspector'), 'finance and inspector are refused');
select is((select v -> 'booker' ->> 'phone' from _t where k = 'p_admin_far'), '+639170000004', 'an admin reads any stay, phones included');
select is((select v ->> 'err' from _t where k = 'p_other_admin'), 'P0002', 'an admin of another house does not find the stay');

-- review fix: check-out day. House b3: a stay leaving today at 23:59:59 (still in the house); house b4: a stay that left today at 00:00:01.
-- The b3 booker's name holds a phone-like number, so a cleaner sees it redacted; booker_staying still compares the raw names.
insert into public.properties(id, name, is_active) values (pg_temp.id('b3'), 'Zz R5W Leaving', true), (pg_temp.id('b4'), 'Zz R5W Left', true);
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('02'), pg_temp.id('b3')), (pg_temp.id('02'), pg_temp.id('b4'));
insert into public.guests(id, property_id, name, phone) values (pg_temp.id('a4'), pg_temp.id('b3'), 'Zz Dee 09170000005', '+639170000005'),
  (pg_temp.id('a5'), pg_temp.id('b4'), 'Zz Gone Guest', '+639170000006');
insert into public.guest_companions(id, guest_id, property_id, name, contact_number, id_photo_path, age_group) values
  (pg_temp.id('c6'), pg_temp.id('a4'), pg_temp.id('b3'), 'Zz Dee 09170000005', null, 'zzr5w/dee.jpg', 'adult');
insert into public.airbnb_reservations(id, property_id, confirmation_code, status, guest_name, guest_id, checkin_date, checkout_date) values
  (pg_temp.id('d4'), pg_temp.id('b3'), 'ZZR5W4', 'confirmed', 'Zz Dee 09170000005', pg_temp.id('a4'), pg_temp.d(-2), pg_temp.d(0)),
  (pg_temp.id('d5'), pg_temp.id('b4'), 'ZZR5W5', 'confirmed', 'Zz Gone Guest', pg_temp.id('a5'), pg_temp.d(-2), pg_temp.d(0));
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, checkout_time, guest_name, status, linked_reservation_id) values
  (pg_temp.id('e4'), pg_temp.id('b3'), 'zz-r5w-leaving', 'airbnb', pg_temp.d(-2), pg_temp.d(0), time '23:59:59', 'Zz Dee 09170000005', 'confirmed', pg_temp.id('d4')),
  (pg_temp.id('e5'), pg_temp.id('b4'), 'zz-r5w-left', 'airbnb', pg_temp.d(-2), pg_temp.d(0), time '00:00:01', 'Zz Gone Guest', 'confirmed', pg_temp.id('d5'));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('p_leaving', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-leaving')$$));
insert into _t values ('p_left', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-left')$$));
insert into _t values ('lead_leaving', pg_temp.try($$select public.set_stay_lead_v1('zz-r5w-leaving', 'e5000200-0000-4000-8000-0000000000c6')$$));
reset role;
select ok((select v ->> 'ok' = 'true' and v -> 'booker' ->> 'phone' = '+639170000005' from _t where k = 'p_leaving'), 'check-out day, before check-out time: the stay is current and staff get the phone');
select ok((select v -> 'booker' ->> 'name' <> 'Zz Dee 09170000005' and v ->> 'booker_staying' = 'true' from _t where k = 'p_leaving'), 'booker_staying compares raw names, not the redacted ones');
select ok((select v -> 'people' -> 0 ->> 'has_id' = 'true' and v -> 'people' -> 0 ->> 'is_lead' = 'true' from _t where k = 'p_leaving'), 'the booker''s own companion row is the lead, with an ID on file');
select is((select v ->> 'err' from _t where k = 'p_left'), '42501', 'check-out day, after check-out time: the stay is no longer current for staff');
select ok((select v ->> 'changed' = 'true' from _t where k = 'lead_leaving'), 'a cleaner sets the lead of the departing stay until its check-out time');
select is((select count(*)::int from public.staff_current_next_stays_v1(pg_temp.id('b3')) s where s.slot = 'current' and s.uid = 'zz-r5w-leaving'), 1,
          'staff_current_next_stays_v1: the departing stay is current until its check-out time');

-- 32-35 faces in one batch
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('f_cleaner', pg_temp.try($$select public.staff_guest_faces_v1(array['zz-r5w-cur', 'zz-r5w-next', 'zz-r5w-far'])$$));
insert into _t values ('f_many', pg_temp.try($$select public.staff_guest_faces_v1(array(select 'x' || g from generate_series(1, 61) g))$$));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('f_admin', pg_temp.try($$select public.staff_guest_faces_v1(array['zz-r5w-far'])$$));
reset role;
select is((select v -> 'faces' from _t where k = 'f_cleaner'), jsonb_build_array(
            jsonb_build_object('stay_uid', 'zz-r5w-cur', 'companion_id', pg_temp.id('c1'), 'path', pg_temp.id('c1')::text || '/face.webp'),
            jsonb_build_object('stay_uid', 'zz-r5w-next', 'companion_id', pg_temp.id('c4'), 'path', pg_temp.id('c4')::text || '/face.webp')),
          'a cleaner gets the crops of the current and next stay only');
select is((select v -> 'faces' -> 0 ->> 'companion_id' from _t where k = 'f_admin'), pg_temp.id('c5')::text, 'an admin gets a crop of any stay');
select is((select v ->> 'err' from _t where k = 'f_many'), '22023', 'more than 60 stays is refused');
select ok((select v::text !~ 'zzr5w/' from _t where k = 'f_cleaner'), 'never an ID photo path');

-- 36-42 the crop setter, the reset, the storage helper
select is(public.set_id_face_thumb_v1(pg_temp.id('c2'), 'zzr5w/other.jpg', pg_temp.id('c2')::text || '/face.webp'), false, 'setter: a replaced photo is not written');
select is(public.set_id_face_thumb_v1(pg_temp.id('c2'), 'zzr5w/booker.jpg', pg_temp.id('c1')::text || '/face.webp'), false, 'setter: a crop of another companion is refused');
select is(public.set_id_face_thumb_v1(pg_temp.id('c2'), 'zzr5w/booker.jpg', pg_temp.id('c2')::text || '/face.webp'), true, 'setter: written while the photo is the same');
update public.guest_companions set id_photo_path = 'zzr5w/ana2.jpg' where id = pg_temp.id('c4');
select is((select id_face_thumb_path from public.guest_companions where id = pg_temp.id('c4')), null, 'a new ID photo clears the crop');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('sv_cur', to_jsonb(public.staff_can_view_guest_face_v1(pg_temp.id('c1')::text || '/face.webp')));
insert into _t values ('sv_far', to_jsonb(public.staff_can_view_guest_face_v1(pg_temp.id('c5')::text || '/face.webp')));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sv_admin', to_jsonb(public.staff_can_view_guest_face_v1(pg_temp.id('c5')::text || '/face.webp')));
reset role;
select is((select v from _t where k = 'sv_cur'), 'true'::jsonb, 'storage: a cleaner may read the crop of the guest in the house');
select is((select v from _t where k = 'sv_far'), 'false'::jsonb, 'storage: not the crop of a guest far ahead');
select is((select v from _t where k = 'sv_admin'), 'true'::jsonb, 'storage: an admin may read any crop of the house');

select * from finish();
rollback;
