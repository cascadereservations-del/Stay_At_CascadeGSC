-- staying_switches_20270202: names_set, lead_set and off on staff_stay_people_v1, box on staff_stay_id_photos_v1. Synthetic rows (the r5 who-is-staying house); everything rolls back.
begin;
select plan(21);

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
update public.guest_companions set id_face_box = '{"x":0.1,"y":0.2,"w":0.2,"h":0.4,"src":"vision"}'::jsonb where id = pg_temp.id('c1');
delete from public.stay_staying where property_id = pg_temp.id('b1');
create function pg_temp.ver() returns int language sql stable security definer as $$ select coalesce((select version from public.stay_staying where property_id = 'e5000200-0000-4000-8000-0000000000b1' and stay_uid = 'zz-r5w-cur'), 0) $$;
grant execute on function pg_temp.ver() to public;
create function pg_temp.set_names(p text, k text) returns jsonb language sql as $$
  select public.set_stay_staying_v1('e5000200-0000-4000-8000-0000000000b1', 'zz-r5w-cur', p, 'staff', pg_temp.ver(), 'Who is staying, staff app', k) $$;
grant execute on function pg_temp.set_names(text, text) to public;

select ok((select bool_and(p.prosecdef and p.proconfig @> array['search_path=""'] and has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')) and count(*) = 2
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('staff_stay_people_v1', 'staff_stay_id_photos_v1')), 'both still security definer, empty search_path, authenticated only');

-- the cleaner, with every switch
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('p0', public.staff_stay_people_v1('zz-r5w-cur'));
select pg_temp.set_names('Zz Mark Booker, Zz Rita Lead', 'zz-sw-1');
insert into _t values ('p1', public.staff_stay_people_v1('zz-r5w-cur'));
select pg_temp.set_names('Zz Rita Lead', 'zz-sw-2');
insert into _t values ('p2', public.staff_stay_people_v1('zz-r5w-cur'));
select pg_temp.set_names('', 'zz-sw-3');
insert into _t values ('p3', public.staff_stay_people_v1('zz-r5w-cur'));
select pg_temp.set_names('Zz Kid', 'zz-sw-4');
insert into _t values ('p4', public.staff_stay_people_v1('zz-r5w-cur')), ('far', pg_temp.try($$select public.staff_stay_people_v1('zz-r5w-far')$$)), ('ph', public.staff_stay_id_photos_v1('zz-r5w-cur'));
-- an admin chooses the lead, then the lead is switched off and on again
select pg_temp.as_user(pg_temp.id('01'));
select pg_temp.set_names('Zz Mark Booker, Zz Rita Lead, Zz Kid', 'zz-sw-5');
select public.set_stay_lead_v1('zz-r5w-cur', pg_temp.id('c1'));
insert into _t values ('l1', public.staff_stay_people_v1('zz-r5w-cur'));
select pg_temp.set_names('Zz Mark Booker, Zz Kid', 'zz-sw-6');
insert into _t values ('l2', public.staff_stay_people_v1('zz-r5w-cur'));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('l4', public.staff_stay_people_v1('zz-r5w-cur'));
select pg_temp.as_user(pg_temp.id('01'));
select pg_temp.set_names('Zz Mark Booker, Zz Kid, Zz Rita Lead', 'zz-sw-7');
insert into _t values ('l3', public.staff_stay_people_v1('zz-r5w-cur')), ('ph_admin', public.staff_stay_id_photos_v1('zz-r5w-cur'));
reset role;

create function pg_temp.off(p text) returns text language sql stable as $$ select coalesce(string_agg(x ->> 'name', '|' order by x ->> 'name'), '') from _t, jsonb_array_elements(v -> 'off') x where k = p $$;
create function pg_temp.lead(p text) returns text language sql stable as $$ select x ->> 'name' from _t, jsonb_array_elements(v -> 'people') x where k = p and x ->> 'is_lead' = 'true' $$;
select is((select v ->> 'names_set' from _t where k = 'p0'), 'false', 'nobody has said who is staying');
select is(pg_temp.off('p0'), '', 'and nobody is off');
select is((select v ->> 'names_set' from _t where k = 'p1'), 'true', 'one person switched off: somebody has said');
select is(pg_temp.off('p1'), 'Zz Kid', 'off holds the person switched off');
select is(pg_temp.off('p2'), 'Zz Kid|Zz Mark Booker', 'the booker too');
select is((select array_agg(y order by y) from _t, jsonb_object_keys(v #> '{off,0}') y where k = 'p2'), array['age_group', 'companion_id', 'has_id', 'name'], 'no phone number and no picture on them');
select is(pg_temp.off('p3'), 'Zz Kid|Zz Mark Booker|Zz Rita Lead', 'nobody staying: everyone is off');
select is((select v ->> 'names_set' from _t where k = 'p3'), 'true', 'and that was said, not unknown');
select is((select jsonb_array_length(v -> 'people') from _t where k = 'p4'), 1, 'one tap brings a person back');
select is((select v ->> 'err' from _t where k = 'far'), '42501', 'a cleaner is still refused for a later stay');
select is((select v ->> 'lead_set' from _t where k = 'p4'), 'false', 'nobody chose a lead');
select is((select v ->> 'lead_set' from _t where k = 'l1'), 'true', 'a chosen lead');
select is((select v ->> 'lead_locked' from _t where k = 'l2'), 'false', 'an admin may always change it');
select is((select v ->> 'lead_locked' from _t where k = 'l4'), 'true', 'a cleaner may not, also while that lead is switched off');
select is((select v ->> 'lead_set' from _t where k = 'l2'), 'false', 'the chosen lead switched off does not lead');
select is(pg_temp.lead('l2'), 'Zz Mark Booker', 'the booker leads meanwhile');
select is(pg_temp.lead('l3'), 'Zz Rita Lead', 'back on, the chosen lead leads again');
select is((select x -> 'box' ->> 'src' from _t, jsonb_array_elements(v -> 'photos') x where k = 'ph' and x ->> 'name' = 'Zz Rita Lead'), 'vision', 'the photo says where the face is');
select is((select x -> 'box' from _t, jsonb_array_elements(v -> 'photos') x where k = 'ph' and x ->> 'name' = 'Zz Mark Booker'), 'null'::jsonb, 'null when it was not looked at yet');
select is((select jsonb_agg(x order by x ->> 'path') from _t, jsonb_array_elements(v -> 'photos') x where k = 'ph_admin'), (select jsonb_agg(x order by x ->> 'path') from _t, jsonb_array_elements(v -> 'photos') x where k = 'ph'), 'the cleaner and the admin read the same photos (the main guest''s comes first)');

select * from finish();
rollback;
