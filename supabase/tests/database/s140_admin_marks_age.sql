-- Release s140_admin_marks_age_20270120 (Staff 3.8.0 admin revamp): Guest in / Check-out marks per stay (staff_stay_checked_v1, the checked key of staff_stay_marks_v1)
-- and a companion's age group (set_companion_age_v1, age_group on Today through staff_guest_companions_v1 for owner and admin only).
-- Synthetic fixtures only (uuids 51400000-..., names "Zz S140 ..."); everything rolls back. Fixtures and table reads run as the owner role; only the RPC calls run as the staff roles.
--   Houses: b1 (main), b2 (another house). Staff: 01 owner (property row b1), 02 admin of b1, 03 finance, 04 cleaner, 05 laundry, 06 maintenance, 08 inspector (all b1),
--   09 admin of b2 only. staff_guest_companions_v1 has no API grant (staff_home_v1 calls it), so it is read as the owner role with each staff member's claims.
begin;
select plan(64);

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

create function pg_temp.claims(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true);
$$;
grant execute on function pg_temp.claims(uuid) to public;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select pg_temp.claims(p_uid), set_config('role', 'authenticated', true);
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
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('51400000-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.keys(p jsonb) returns text[] language sql immutable as $$ select array(select jsonb_object_keys(p) order by 1) $$;
grant execute on function pg_temp.try(text), pg_temp.id(text), pg_temp.keys(jsonb) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- =============================================================================================================================================
-- Contract
-- =============================================================================================================================================
select has_function('public', 'staff_stay_checked_v1', array['text', 'text', 'boolean'], 'staff_stay_checked_v1 has the contract signature');
select has_function('public', 'set_companion_age_v1', array['uuid', 'text'], 'set_companion_age_v1 has the contract signature');
select ok(has_function_privilege('authenticated', 'public.staff_stay_checked_v1(text,text,boolean)', 'execute')
          and not has_function_privilege('anon', 'public.staff_stay_checked_v1(text,text,boolean)', 'execute'), 'staff_stay_checked_v1: signed-in staff yes, anon no');
select ok(has_function_privilege('authenticated', 'public.set_companion_age_v1(uuid,text)', 'execute')
          and not has_function_privilege('anon', 'public.set_companion_age_v1(uuid,text)', 'execute'), 'set_companion_age_v1: signed-in staff yes, anon no');
select ok(not has_function_privilege('authenticated', 'public.staff_guest_companions_v1(uuid)', 'execute'), 'staff_guest_companions_v1 stays an internal helper');
select ok((select relrowsecurity from pg_class where oid = 'public.s140_release_objects'::regclass), 'the s140 marker table has row level security on');
select is((select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_stay_marks_v1(text,date)'::regprocedure),
  case when (public.s137_role_label_v1('laundry') = 'Supplies') then 'a886b3df77420fdaa808cbc3b7ec77d0' else '6972482dddad3eb6e212cce9446a1cba' end,
  'staff_stay_marks_v1 is the s140 body (r5: with supplies in its role list)');
select is((select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_guest_companions_v1(uuid)'::regprocedure), 'd77dc168c6e295dd4e8ecde27f3350b0',
  'staff_guest_companions_v1 is the s140 body');
select ok(exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'guest_companions' and column_name = 'age_group' and is_nullable = 'YES'),
  'guest_companions.age_group exists and is nullable');

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id, email) select pg_temp.id('0' || n), 'zz140-u' || n || '@example.com' from generate_series(1, 9) n;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S140 House', true), (pg_temp.id('b2'), 'Zz S140 Other House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('03'), 'finance'), (pg_temp.id('04'), 'cleaner'),
  (pg_temp.id('05'), 'laundry'), (pg_temp.id('06'), 'maintenance'), (pg_temp.id('08'), 'inspector'), (pg_temp.id('09'), 'admin');
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('01'), pg_temp.id('b1')), (pg_temp.id('02'), pg_temp.id('b1')), (pg_temp.id('03'), pg_temp.id('b1')),
  (pg_temp.id('04'), pg_temp.id('b1')), (pg_temp.id('05'), pg_temp.id('b1')), (pg_temp.id('06'), pg_temp.id('b1')), (pg_temp.id('08'), pg_temp.id('b1')), (pg_temp.id('09'), pg_temp.id('b2'));
insert into public.calendar_events(property_id, uid, checkin_date, checkout_date, guest_name, status) values
  (pg_temp.id('b1'), 'zz140-now@airbnb.com', public.manila_today() - 1, public.manila_today() + 1, 'Zz Mira Guest', 'confirmed'),
  (pg_temp.id('b1'), 'zz140-next@airbnb.com', public.manila_today() + 1, public.manila_today() + 3, 'Zz Nico Guest', 'confirmed'),
  (pg_temp.id('b2'), 'zz140-other@airbnb.com', public.manila_today() - 1, public.manila_today() + 1, 'Zz Other Guest', 'confirmed');
insert into public.guests(id, property_id, name) values (pg_temp.id('d1'), pg_temp.id('b1'), 'Zz S140 Booker'), (pg_temp.id('d2'), pg_temp.id('b2'), 'Zz S140 Other Booker');
insert into public.guest_companions(id, guest_id, property_id, name, created_at) values
  (pg_temp.id('c1'), pg_temp.id('d1'), pg_temp.id('b1'), 'Zz Ana Companion', now() - interval '2 minutes'),
  (pg_temp.id('c2'), pg_temp.id('d1'), pg_temp.id('b1'), 'Zz Ben Companion', now() - interval '1 minute'),
  (pg_temp.id('c3'), pg_temp.id('d2'), pg_temp.id('b2'), 'Zz Other Companion', now());

-- =============================================================================================================================================
-- Guest in / Check-out: the marks read before any mark
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('r0', pg_temp.try($$select public.staff_stay_marks_v1('zz140-nowairbnbcom', public.manila_today())$$));
reset role;
select is((select pg_temp.keys(v) from _t where k = 'r0'), array['answers', 'checked', 'ok', 'room_ready', 'ticks'], 'the marks read keeps its s137 keys and adds checked');
select is((select v -> 'checked' from _t where k = 'r0'), '{"in": null, "out": null}'::jsonb, 'with no mark, checked is {in:null, out:null}');
select is((select v - 'checked' from _t where k = 'r0'), '{"ok": true, "ticks": {}, "answers": {}, "room_ready": null}'::jsonb, 'the s137 keys read as before');

-- =============================================================================================================================================
-- Guest in / Check-out: who may set them
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('own_in', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', true)$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('adm_out', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_out', true)$$));
insert into _t values ('adm_in_again', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', true)$$));
insert into _t values ('bad_kind1', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'room_ready', true)$$));
insert into _t values ('bad_kind2', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', null, true)$$));
insert into _t values ('bad_key', pg_temp.try($$select public.staff_stay_checked_v1('bad key!', 'checked_in', true)$$));
insert into _t values ('bad_on', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', null)$$));
insert into _t values ('no_stay', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nostay', 'checked_in', true)$$));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('fin', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nextairbnbcom', 'checked_in', true)$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('cln', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nextairbnbcom', 'checked_in', true)$$));
insert into _t values ('cln_undo', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', false)$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('lau', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nextairbnbcom', 'checked_in', true)$$));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('mnt', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nextairbnbcom', 'checked_in', true)$$));
select pg_temp.as_user(pg_temp.id('08'));
insert into _t values ('ins', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nextairbnbcom', 'checked_in', true)$$));
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('oth', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', true)$$));
select pg_temp.as_anon();
insert into _t values ('anon', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', true)$$));
reset role;

select is((select v - 'at' from _t where k = 'own_in'), jsonb_build_object('ok', true, 'kind', 'checked_in', 'on', true, 'by', pg_temp.id('01')), 'the owner sets Guest in: {ok, kind, on, at, by}');
select ok((select (v ->> 'at')::timestamptz is not null from _t where k = 'own_in'), 'Guest in carries the time it was set');
select is((select v ->> 'ok' from _t where k = 'adm_out'), 'true', 'an admin of the house sets Check-out');
select is((select v ->> 'by' from _t where k = 'adm_in_again'), pg_temp.id('01')::text, 'setting Guest in again keeps who set it first');
select is((select v ->> 'at' from _t where k = 'adm_in_again'), (select v ->> 'at' from _t where k = 'own_in'), 'setting Guest in again keeps when it was first set');
select is((select count(*)::int from public.staff_stay_marks m where m.property_id = pg_temp.id('b1') and m.stay_key = 'zz140-nowairbnbcom' and m.kind = 'checked_in'), 1,
  'one row per stay per kind');
select is((select m.item_key || '/' || m.value from public.staff_stay_marks m where m.property_id = pg_temp.id('b1') and m.stay_key = 'zz140-nowairbnbcom' and m.kind = 'checked_in'),
  'stay/done', 'the row is keyed by the stay (item_key stay), not the day');
select is((select v ->> 'reason' from _t where k = 'bad_kind1'), 'bad_kind', 'room_ready is not a check kind');
select is((select v ->> 'reason' from _t where k = 'bad_kind2'), 'bad_kind', 'a null kind is refused');
select is((select v ->> 'reason' from _t where k = 'bad_key'), 'invalid_input', 'a bad stay key is refused');
select is((select v ->> 'reason' from _t where k = 'bad_on'), 'invalid_input', 'a null on is refused');
select is((select v ->> 'reason' from _t where k = 'no_stay'), 'unknown_stay', 'a stay the house does not have is refused');
select is((select v ->> 'reason' from _t where k = 'fin'), 'not_authorized', 'finance cannot set it');
select is((select v ->> 'reason' from _t where k = 'cln'), 'not_authorized', 'a cleaner cannot set it');
select is((select v ->> 'reason' from _t where k = 'cln_undo'), 'not_authorized', 'a cleaner cannot undo it');
select is((select v ->> 'reason' from _t where k = 'lau'), 'not_authorized', 'laundry cannot set it');
select is((select v ->> 'reason' from _t where k = 'mnt'), 'not_authorized', 'maintenance cannot set it');
select is((select v ->> 'reason' from _t where k = 'ins'), 'not_authorized', 'the inspector cannot set it');
select is((select v ->> 'reason' from _t where k = 'oth'), 'unknown_stay', 'an admin of another house cannot mark this house''s stay');
select ok((select v ? 'err' from _t where k = 'anon'), 'anon cannot call it');
select is((select count(*)::int from public.staff_stay_marks m where m.stay_key = 'zz140-nextairbnbcom' and m.kind in ('checked_in', 'checked_out')), 0, 'the refused calls wrote nothing');

-- =============================================================================================================================================
-- The marks read with marks, for each role
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('r_fin', pg_temp.try($$select public.staff_stay_marks_v1('zz140-nowairbnbcom', null)$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('r_cln', pg_temp.try($$select public.staff_stay_marks_v1('zz140-nowairbnbcom', null)$$));
insert into _t values ('r_cln_next', pg_temp.try($$select public.staff_stay_marks_v1('zz140-nextairbnbcom', null)$$));
reset role;
select is((select pg_temp.keys(v -> 'checked' -> 'in') from _t where k = 'r_fin'), array['at', 'by'], 'checked.in is {at, by}');
select is((select v -> 'checked' -> 'in' ->> 'by' from _t where k = 'r_fin'), pg_temp.id('01')::text, 'checked.in.by is who set Guest in');
select is((select v -> 'checked' -> 'out' ->> 'by' from _t where k = 'r_fin'), pg_temp.id('02')::text, 'checked.out.by is who set Check-out');
select is((select v -> 'checked' -> 'in' ->> 'at' from _t where k = 'r_fin'), (select v ->> 'at' from _t where k = 'own_in'), 'checked.in.at is when Guest in was set');
select is((select v -> 'checked' from _t where k = 'r_cln'), (select v -> 'checked' from _t where k = 'r_fin'), 'every role that reads the marks reads the same checked');
select is((select v -> 'checked' from _t where k = 'r_cln_next'), '{"in": null, "out": null}'::jsonb, 'another stay''s checked stays empty');
select is((select v -> 'answers' from _t where k = 'r_cln'), '{}'::jsonb, 'answers stay owner and admin only');

-- =============================================================================================================================================
-- Undo
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('undo_in', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', false)$$));
insert into _t values ('undo_in2', pg_temp.try($$select public.staff_stay_checked_v1('zz140-nowairbnbcom', 'checked_in', false)$$));
insert into _t values ('r_after_undo', pg_temp.try($$select public.staff_stay_marks_v1('zz140-nowairbnbcom', null)$$));
reset role;
select is((select v from _t where k = 'undo_in'), '{"ok": true, "kind": "checked_in", "on": false, "at": null, "by": null}'::jsonb, 'undo answers {ok, kind, on:false, at:null, by:null}');
select is((select count(*)::int from public.staff_stay_marks m where m.stay_key = 'zz140-nowairbnbcom' and m.kind = 'checked_in'), 0, 'undo removes the row');
select is((select v ->> 'ok' from _t where k = 'undo_in2'), 'true', 'undo with nothing set is a no-op');
select ok((select v -> 'checked' -> 'in' = 'null'::jsonb and v -> 'checked' -> 'out' ->> 'by' = pg_temp.id('02')::text from _t where k = 'r_after_undo'),
  'after the undo, checked.in is null and checked.out stays');

-- =============================================================================================================================================
-- The kind check
-- =============================================================================================================================================
select is(pg_temp.try($$insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by)
                       values (pg_temp.id('b1'), 'zz140-nowairbnbcom', 'checked_maybe', 'stay', 'done', pg_temp.id('01')) returning null::jsonb$$) ->> 'err', '23514',
  'the kind check still refuses any other kind');
select ok((select pg_get_constraintdef(k.oid) like '%checked_in%checked_out%' from pg_constraint k where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c'
            and pg_get_constraintdef(k.oid) like '%prep_tick%'), 'the kind check takes checked_in and checked_out');

-- =============================================================================================================================================
-- Age group
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('age_own', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'child')$$));
insert into _t values ('age_same', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'child')$$));
insert into _t values ('age_bad', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'teen')$$));
insert into _t values ('age_none', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('cf'), 'adult')$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('age_adm', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c2'), 'adult')$$));
insert into _t values ('age_adm_tmp', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c2'), 'child')$$));
insert into _t values ('age_clear', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c2'), null)$$));
insert into _t values ('age_adm_back', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c2'), 'adult')$$));
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('age_oth', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'adult')$$));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('age_fin', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'adult')$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('age_cln', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'adult')$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('age_lau', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'adult')$$));
select pg_temp.as_anon();
insert into _t values ('age_anon', pg_temp.try($$select public.set_companion_age_v1(pg_temp.id('c1'), 'adult')$$));
reset role;

select is((select v - 'updatedAt' from _t where k = 'age_own'), jsonb_build_object('ok', true, 'id', pg_temp.id('c1'), 'version', 2, 'age_group', 'child', 'changed', true),
  'the owner sets child: version bumps from 1 to 2');
select is((select count(*)::int from public.guest_companion_history h where h.companion_id = pg_temp.id('c1') and h.reason = 's140: age group'
             and h.before_state ->> 'age_group' is null and h.after_state ->> 'age_group' = 'child'), 1, 'the change is in the companion history, before and after');
select is((select v ->> 'changed' || '/' || (v ->> 'version') from _t where k = 'age_same'), 'false/2', 'the same age again writes nothing');
select is((select count(*)::int from public.guest_companion_history h where h.companion_id = pg_temp.id('c1')), 1, 'and adds no history');
select is((select v ->> 'reason' from _t where k = 'age_bad'), 'bad_age_group', 'only adult, child or null');
select is((select v ->> 'reason' from _t where k = 'age_none'), 'not_found', 'an unknown companion is not found');
select is((select v ->> 'age_group' from _t where k = 'age_adm'), 'adult', 'an admin of the house sets adult');
select ok((select v ->> 'ok' = 'true' and v -> 'age_group' = 'null'::jsonb from _t where k = 'age_clear'), 'null clears the age group');
select is((select v ->> 'reason' from _t where k = 'age_oth'), 'not_authorized', 'an admin of another house cannot set it');
select is((select v ->> 'reason' from _t where k = 'age_fin') || (select v ->> 'reason' from _t where k = 'age_cln') || (select v ->> 'reason' from _t where k = 'age_lau'),
  'not_authorizednot_authorizednot_authorized', 'finance, a cleaner and laundry cannot set it');
select ok((select v ? 'err' from _t where k = 'age_anon'), 'anon cannot call it');
select is((select c.age_group from public.guest_companions c where c.id = pg_temp.id('c1')), 'child', 'refused calls changed nothing');
select is(pg_temp.try($$update public.guest_companions set age_group = 'teen' where id = pg_temp.id('c1') returning null::jsonb$$) ->> 'err', '23514',
  'the column check refuses any other value');

-- =============================================================================================================================================
-- Companions on Today: age_group for owner and admin only
-- =============================================================================================================================================
select pg_temp.claims(pg_temp.id('01'));
insert into _t values ('co_own', public.staff_guest_companions_v1(pg_temp.id('d1')));
select pg_temp.claims(pg_temp.id('02'));
insert into _t values ('co_adm', public.staff_guest_companions_v1(pg_temp.id('d1')));
select pg_temp.claims(pg_temp.id('03'));
insert into _t values ('co_fin', public.staff_guest_companions_v1(pg_temp.id('d1')));
select pg_temp.claims(pg_temp.id('04'));
insert into _t values ('co_cln', public.staff_guest_companions_v1(pg_temp.id('d1')));
select pg_temp.claims(pg_temp.id('05'));
insert into _t values ('co_lau', public.staff_guest_companions_v1(pg_temp.id('d1')));
select set_config('request.jwt.claims', '{"role": "anon"}', true);
insert into _t values ('co_anon', public.staff_guest_companions_v1(pg_temp.id('d1')));

select is((select v from _t where k = 'co_own'),
  jsonb_build_object('companions', jsonb_build_array(jsonb_build_object('name', 'Zz Ana Companion', 'has_photo', false, 'age_group', 'child'),
                                                     jsonb_build_object('name', 'Zz Ben Companion', 'has_photo', false, 'age_group', 'adult'))),
  'the owner gets each companion with age_group, in the s129 order');
select is((select v from _t where k = 'co_adm'), (select v from _t where k = 'co_own'), 'an admin gets the same');
select is((select v from _t where k = 'co_cln'),
  jsonb_build_object('companions', jsonb_build_array(jsonb_build_object('name', 'Zz Ana Companion', 'has_photo', false),
                                                     jsonb_build_object('name', 'Zz Ben Companion', 'has_photo', false))),
  'a cleaner gets the s129 object, no age_group key');
select ok((select v from _t where k = 'co_fin') = (select v from _t where k = 'co_cln') and (select v from _t where k = 'co_lau') = (select v from _t where k = 'co_cln'),
  'finance and laundry get no age_group key either');
select is((select v from _t where k = 'co_anon'), '{}'::jsonb, 'no staff session reads nothing');

select * from finish();
rollback;
