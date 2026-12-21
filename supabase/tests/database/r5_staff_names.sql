-- r5_server_20270128 (migrations 20270128000000 and 20270128000100): staff_names_v2, staff_display_name_v1, r5_caller_role_v1 and the four app_settings keys.
-- Synthetic fixtures only (uuids e5000100-...); every check is scoped to them because a real backup holds real staff. Fixture rows run as the owner role;
-- only the RPC calls run as anon / authenticated / service_role. Everything rolls back.
--   houses b1, b2.  staff  o1 owner (no house row)  a1 admin b1  c1 cleaner b1  l1 laundry b1  f1 finance b1  x2 cleaner b2 only  d1 disabled cleaner b1
--                          z1 deleted laundry b1  r1 cleaner b1 whose sessions were revoked  n1 signed in, no staff profile
begin;
select plan(30);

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
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000100-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.try(text), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- 1-6 shape and grants
select ok(has_function_privilege('authenticated', 'public.staff_names_v2()', 'execute'), 'staff_names_v2: authenticated may call');
select ok(not has_function_privilege('anon', 'public.staff_names_v2()', 'execute') and not has_function_privilege('service_role', 'public.staff_names_v2()', 'execute'), 'staff_names_v2: anon and service_role may not');
select ok(has_function_privilege('service_role', 'public.staff_display_name_v1(uuid)', 'execute')
      and not has_function_privilege('authenticated', 'public.staff_display_name_v1(uuid)', 'execute')
      and not has_function_privilege('anon', 'public.staff_display_name_v1(uuid)', 'execute'), 'staff_display_name_v1: service_role only');
select ok(not has_function_privilege('authenticated', 'public.r5_caller_role_v1()', 'execute') and not has_function_privilege('anon', 'public.r5_caller_role_v1()', 'execute')
      and not has_function_privilege('service_role', 'public.r5_caller_role_v1()', 'execute'), 'r5_caller_role_v1: no API role');
select ok((select bool_and(p.prosecdef and p.proconfig @> array['search_path=""']) from pg_proc p
            where p.oid in ('public.staff_names_v2()'::regprocedure, 'public.staff_display_name_v1(uuid)'::regprocedure, 'public.r5_caller_role_v1()'::regprocedure)), 'all three: security definer, empty search_path');
select is((select count(*)::int from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname like 'app_settings_r5_%_closed_anon' and permissive = 'RESTRICTIVE'), 4, 'four restrictive anon closers');

-- fixtures
insert into auth.users(id, email, raw_user_meta_data, raw_app_meta_data, deleted_at) values
  (pg_temp.id('01'), 'zz-r5-owner@example.com',   '{"display_name": "Zz Owner"}', '{}', null),
  (pg_temp.id('02'), 'zz-r5-admin@example.com',   '{"display_name": "Zz Admin"}', '{}', null),
  (pg_temp.id('03'), 'zz-r5-cleaner@example.com', '{"display_name": "Zz Cleaner"}', '{}', null),
  (pg_temp.id('04'), 'zz-r5-laundry@example.com', '{"display_name": "Zz User Meta"}', '{"display_name": "Zz Laundry"}', null),
  (pg_temp.id('05'), 'zz.r5.finance@example.com', '{}', '{}', null),
  (pg_temp.id('06'), 'zz-r5-other@example.com',   '{"display_name": "Zz Other House"}', '{}', null),
  (pg_temp.id('07'), 'zz-r5-disabled@example.com', '{"display_name": "Zz Disabled"}', '{}', null),
  (pg_temp.id('08'), 'zz-r5-deleted@example.com', '{"display_name": "Zz Deleted"}', '{}', now()),
  (pg_temp.id('09'), 'zz-r5-revoked@example.com', '{"display_name": "Zz Revoked"}', '{}', null),
  (pg_temp.id('0a'), 'zz-r5-nobody@example.com',  '{}', '{}', null);
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz R5 House', true), (pg_temp.id('b2'), 'Zz R5 Other House', true);
insert into public.staff_access_profiles(user_id, role, disabled_at, sessions_revoked_after) values
  (pg_temp.id('01'), 'owner', null, null), (pg_temp.id('02'), 'admin', null, null), (pg_temp.id('03'), 'cleaner', null, null),
  (pg_temp.id('04'), 'laundry', null, null), (pg_temp.id('05'), 'finance', null, null), (pg_temp.id('06'), 'cleaner', null, null),
  (pg_temp.id('07'), 'cleaner', now(), null), (pg_temp.id('08'), 'laundry', null, null), (pg_temp.id('09'), 'cleaner', null, now() + interval '1 hour');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), pg_temp.id('b1') from unnest(array['02', '03', '04', '05', '07', '08', '09']) u;
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('06'), pg_temp.id('b2'));

-- 7-16 the cleaner of b1
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('c1', pg_temp.try('select public.staff_names_v2()'));
reset role;
select is((select v ->> 'ok' from _t where k = 'c1'), 'true', 'a cleaner reads the names');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('01'), 'role', 'owner', 'display_name', 'Zz Owner')) from _t where k = 'c1'), 'the owner is listed (owners reach every house)');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('04'), 'role', 'supplies', 'display_name', 'Zz Laundry', 'needs_name', false)) from _t where k = 'c1'), 'the supplies account (old value laundry) of the same house, role written supplies, app_metadata name first');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('05'), 'role', 'finance', 'display_name', null, 'needs_name', true)) from _t where k = 'c1'), 'no display name: null and needs_name, never the role word or a piece of the e-mail');
select ok((select not (v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('06')))) from _t where k = 'c1'), 'a cleaner of another house is not listed');
select ok((select not (v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('07')))) and not (v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('08')))) from _t where k = 'c1'),
          'disabled and deleted accounts are not listed');
select ok((select v -> 'by_role' ?& array['owner', 'admin', 'finance', 'inspector', 'cleaner', 'supplies', 'laundry', 'maintenance'] from _t where k = 'c1'), 'by_role carries the seven role keys plus laundry (the old word)');
select ok((select (v -> 'by_role' -> 'supplies') @> '["Zz Laundry"]'::jsonb and v -> 'by_role' -> 'laundry' = v -> 'by_role' -> 'supplies' and v -> 'by_role' -> 'finance' = '[]'::jsonb and (v -> 'by_role' -> 'cleaner') @> '["Zz Cleaner"]'::jsonb and (v -> 'by_role' -> 'admin') @> '["Zz Admin"]'::jsonb from _t where k = 'c1'),
          'by_role groups the names');
select ok((select position('@' in v::text) = 0 from _t where k = 'c1'), 'no e-mail address anywhere in the answer');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('06'))) from _t where k = 'c1') is false, 'house scope holds');

-- 17-20 who may not call
select pg_temp.as_user(pg_temp.id('07'));
insert into _t values ('disabled', pg_temp.try('select public.staff_names_v2()'));
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('revoked', pg_temp.try('select public.staff_names_v2()'));
select pg_temp.as_user(pg_temp.id('0a'));
insert into _t values ('nobody', pg_temp.try('select public.staff_names_v2()'));
select set_config('request.jwt.claims', '', true), set_config('role', 'anon', true);
insert into _t values ('anon', pg_temp.try('select public.staff_names_v2()'));
reset role;
select is((select v ->> 'err' from _t where k = 'disabled'), '42501', 'a disabled account is refused');
select is((select v ->> 'err' from _t where k = 'revoked'), '42501', 'a revoked session is refused');
select is((select v ->> 'err' from _t where k = 'nobody'), '42501', 'a signed-in user with no staff profile is refused');
select is((select v ->> 'err' from _t where k = 'anon'), '42501', 'anon is refused');

-- 21-22 the owner sees every house; the display name helper
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('o1', pg_temp.try('select public.staff_names_v2()'));
reset role;
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('06'))) from _t where k = 'o1'), 'the owner sees the staff of every house');
select is(public.staff_display_name_v1(pg_temp.id('04')) || '/' || coalesce(public.staff_display_name_v1(pg_temp.id('0a')), 'null'), 'Zz Laundry/null', 'staff_display_name_v1: the name, null without a staff profile');

-- 23-24 app_settings keys: staff read them, anon does not
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('st', to_jsonb((select count(*) from public.app_settings where key in ('tg_ops_chat', 'tg_finance_chat', 'house_address', 'house_area'))));
select set_config('request.jwt.claims', '', true), set_config('role', 'anon', true);
insert into _t values ('an', to_jsonb((select count(*) from public.app_settings where key in ('tg_ops_chat', 'tg_finance_chat', 'house_address', 'house_area'))));
reset role;
select is((select v::int from _t where k = 'st'), 4, 'a signed-in cleaner reads the four keys');
select is((select v::int from _t where k = 'an'), 0, 'anon reads none of them');

-- 25-30 review fixes: the display name fallback; staff_signin_list_v2 carries hire_date for a signed-in staff caller only
select is(public.staff_display_name_v1(pg_temp.id('05')), null, 'staff_display_name_v1: no display name gives null, never the role word');
select is(pg_get_function_result('public.staff_signin_list_v2()'::regprocedure), 'TABLE(label text, handle text, kind text, team text, hire_date date)', 'staff_signin_list_v2: hire_date column added');
insert into public.staff_details(user_id, start_date) values (pg_temp.id('03'), date '2026-05-07');
insert into public.employees(id, property_id, full_name, nickname, hire_date, is_active) values
  (pg_temp.id('e1'), pg_temp.id('b1'), 'Zz Laundry Person', 'Zz Laundry', date '2026-06-01', true),
  (pg_temp.id('e2'), pg_temp.id('b1'), 'Zz Admin', 'Zz Admin', date '2026-01-01', true),
  (pg_temp.id('e3'), pg_temp.id('b1'), 'Zz Admin Two', 'Zz Admin', date '2026-02-01', true);
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'sl_' || handle, jsonb_build_object('hire_date', hire_date) from public.staff_signin_list_v2() where handle like 'zz-r5-%';
select set_config('request.jwt.claims', '', true), set_config('role', 'anon', true);
insert into _t select 'sla_' || handle, jsonb_build_object('hire_date', hire_date) from public.staff_signin_list_v2() where handle like 'zz-r5-%';
reset role;
select is((select v ->> 'hire_date' from _t where k = 'sl_zz-r5-cleaner@example.com'), '2026-05-07', 'hire_date: the account''s staff_details start date');
select is((select v ->> 'hire_date' from _t where k = 'sl_zz-r5-laundry@example.com'), '2026-06-01', 'hire_date: else the one active employee whose nickname is the label');
select ok((select v -> 'hire_date' = 'null'::jsonb from _t where k = 'sl_zz-r5-admin@example.com'), 'hire_date: two matching employees give null, never a guess');
select ok((select count(*) > 0 and bool_and(v -> 'hire_date' = 'null'::jsonb) from _t where k like 'sla_%'), 'hire_date: anon (the sign-in screen) gets null');

select * from finish();
rollback;
