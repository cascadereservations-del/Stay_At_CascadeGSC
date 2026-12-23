-- staff_see_companion_ids_20270131: staff open the ID photo of everyone on the current or next stay, and only there. Synthetic rows (the r5 who-is-staying house); everything rolls back.
begin;
select plan(16);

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


update public.guest_companions set id_photo_path = 'zzr5w/kid.jpg' where id = pg_temp.id('c3');
select ok(has_function_privilege('authenticated', 'public.staff_stay_id_photos_v1(text)', 'execute') and not has_function_privilege('anon', 'public.staff_stay_id_photos_v1(text)', 'execute')
          and not has_function_privilege('anon', 'public.staff_can_view_guest_id_object_v1(text)', 'execute'), 'authenticated only');
select ok((select bool_and(p.prosecdef and p.proconfig @> array['search_path=""']) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('staff_stay_id_photos_v1', 'staff_can_view_guest_id_object_v1')), 'security definer, empty search_path');

select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 'c_' || n, to_jsonb(public.staff_can_view_guest_id_object_v1('zzr5w/' || n || '.jpg')) from unnest(array['booker', 'rita', 'kid', 'ana', 'far', 'none']) n;
insert into _t values ('p_cur', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-cur')$$)), ('p_next', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-next')$$)),
  ('p_far', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-far')$$)), ('p_nope', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-nope')$$));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('p_laundry', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-cur')$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('p_finance', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-cur')$$));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('p_other', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-cur')$$)), ('c_other', to_jsonb(public.staff_can_view_guest_id_object_v1('zzr5w/booker.jpg')));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('p_admin_far', pg_temp.try($$select public.staff_stay_id_photos_v1('zz-r5w-far')$$));
reset role;

select ok((select bool_and(v = 'true'::jsonb) from _t where k in ('c_booker', 'c_rita', 'c_kid')), 'a cleaner may open every ID photo of the stay in the house');
select is((select v from _t where k = 'c_ana'), 'true'::jsonb, 'and of the next stay');
select is((select v from _t where k = 'c_far'), 'false'::jsonb, 'not of a later stay');
select is((select v from _t where k = 'c_none'), 'false'::jsonb, 'not an unknown file');
select is((select v from _t where k = 'c_other'), 'false'::jsonb, 'not from another house');
select is((select jsonb_path_query_array(v, '$.photos[*].path') from _t where k = 'p_cur'), '["zzr5w/booker.jpg", "zzr5w/rita.jpg", "zzr5w/kid.jpg"]'::jsonb, 'the list: the main guest first, then the others');
select is((select array_agg(x order by x) from _t, jsonb_object_keys(v #> '{photos,0}') x where k = 'p_cur'), array['box', 'companion_id', 'name', 'path'], 'a row holds the person, the name, the file and where the face is on it, nothing else');
select is((select jsonb_array_length(v -> 'photos') from _t where k = 'p_next'), 1, 'the next stay lists its one photo');
select is((select v ->> 'err' from _t where k = 'p_far'), '42501', 'a cleaner is refused for a later stay');
select is((select v ->> 'err' from _t where k = 'p_nope'), 'P0002', 'an unknown stay is not found');
select is((select jsonb_array_length(v -> 'photos') from _t where k = 'p_laundry'), 3, 'supplies staff get the same list');
select is((select v ->> 'err' from _t where k = 'p_finance'), '42501', 'finance is refused');
select is((select v ->> 'err' from _t where k = 'p_other'), 'P0002', 'an admin of another house finds no such stay');
select is((select jsonb_array_length(v -> 'photos') from _t where k = 'p_admin_far'), 1, 'an admin may list any stay of the house');

select * from finish();
rollback;
