-- Release templates_real_details_20261228: set_house_details_v1 (owner/admin only, never returns a value) and the guarded template text fixes.
-- Synthetic, invented data only (public repo), on properties private to this suite; everything rolls back at the end.
--   users  c1 owner  c2 admin  c3 cleaner (all with access to property a1); property a2 has no staff access at all
-- NOT RUN by the lane that wrote it (no database on that machine): the orchestrator runs it in the rehearsal and fixes any fixture drift.
begin;
select plan(28);

insert into public.properties(id, name, is_active) values ('ab3a0000-0000-4000-8000-0000000000a1', 'Synthetic House Details', true), ('ab3a0000-0000-4000-8000-0000000000a2', 'Synthetic Other', true);
insert into auth.users(id) values ('ab3a0000-0000-4000-8000-0000000000c1'), ('ab3a0000-0000-4000-8000-0000000000c2'), ('ab3a0000-0000-4000-8000-0000000000c3');
insert into public.staff_access_profiles(user_id, role, note) values
  ('ab3a0000-0000-4000-8000-0000000000c1', 'owner',   'Owner C1'),
  ('ab3a0000-0000-4000-8000-0000000000c2', 'admin',   'Admin C2'),
  ('ab3a0000-0000-4000-8000-0000000000c3', 'cleaner', 'Cleaner C3');
insert into public.staff_property_access(user_id, property_id)
select u, 'ab3a0000-0000-4000-8000-0000000000a1'::uuid
  from unnest(array['ab3a0000-0000-4000-8000-0000000000c1', 'ab3a0000-0000-4000-8000-0000000000c2', 'ab3a0000-0000-4000-8000-0000000000c3']::uuid[]) u;

create function pg_temp.claims(p_user uuid) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;
create function pg_temp.u(n integer) returns uuid language sql as $$ select ('ab3a0000-0000-4000-8000-0000000000c' || n)::uuid $$;
-- the call as the role that makes it in production; args: property 1 or 2, then the four values (null = leave as is)
create function pg_temp.hd(p_user integer, p_prop integer, p_wn text, p_wp text, p_gn text, p_gp text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user));
  set local role authenticated;
  r := public.set_house_details_v1(('ab3a0000-0000-4000-8000-0000000000a' || p_prop)::uuid, p_wn, p_wp, p_gn, p_gp);
  reset role;
  return r;
end $f$;
create function pg_temp.anon_hd() returns jsonb language plpgsql as $f$
begin
  perform set_config('request.jwt.claims', '', true);
  set local role anon;
  return public.set_house_details_v1('ab3a0000-0000-4000-8000-0000000000a1', 'x', null, null, null);
end $f$;
create function pg_temp.setting(k text) returns text language sql as $$ select value #>> '{}' from public.app_settings where key = k $$;

-- the four keys start as the suite's own synthetic values
insert into public.app_settings(key, value) values ('wifi_ssid', '"Synthetic Net"'::jsonb), ('wifi_password', '"synthetic-pass-0"'::jsonb), ('onground_name', '"Syn Partner"'::jsonb), ('onground_phone', '"0900 000 0000"'::jsonb)
on conflict (key) do update set value = excluded.value;

-- shape and grants --------------------------------------------------------------------------------------------------------------------------------
select has_function('public', 'set_house_details_v1', array['uuid', 'text', 'text', 'text', 'text'], 'the function exists');
select is((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p where p.oid = 'public.set_house_details_v1(uuid, text, text, text, text)'::regprocedure), true, 'security definer with an empty search_path');
select is((select has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
             and not has_function_privilege('public', p.oid, 'execute') from pg_proc p where p.oid = 'public.set_house_details_v1(uuid, text, text, text, text)'::regprocedure), true, 'execute for authenticated only');

-- who may ---------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.hd(3, 1, 'Hacked', null, null, null) ->> 'outcome', 'denied', 'a cleaner is denied');
-- an owner is authorized on every property by design (current_staff_authorized: p.role = 'owner'), so the property-scoped admin is the one to deny
select is(pg_temp.hd(2, 2, 'Hacked', null, null, null) ->> 'outcome', 'denied', 'the admin is denied on a property they have no access to');
select is(pg_temp.setting('wifi_ssid'), 'Synthetic Net', 'a denied call wrote nothing');
select throws_ok('select pg_temp.anon_hd()', '42501', null, 'anon cannot call it');

-- the owner saves all four; the answer holds no value ---------------------------------------------------------------------------------------------
create temp table hd_r as select pg_temp.hd(1, 1, '  Fake Net 5G ', 'fake-pass-9', 'Ms. Fake Partner', '0911 111 1111') j;
select is((select j ->> 'outcome' from hd_r), 'saved', 'the owner saves');
select is((select j -> 'changed' from hd_r), '["wifi_ssid", "wifi_password", "onground_name", "onground_phone"]'::jsonb, 'all four keys changed');
select is((select position('fake-pass-9' in j::text) from hd_r), 0, 'the answer never holds the password');
select is((select position('0911' in j::text) + position('Fake Net' in j::text) from hd_r), 0, 'nor any other value');
select is(pg_temp.setting('wifi_ssid'), 'Fake Net 5G', 'the name is trimmed and stored');
select is((select jsonb_typeof(value) from public.app_settings where key = 'wifi_password'), 'string', 'stored as a json string, like the other readers expect');
select is(pg_temp.setting('wifi_password') || '|' || pg_temp.setting('onground_name') || '|' || pg_temp.setting('onground_phone'), 'fake-pass-9|Ms. Fake Partner|0911 111 1111', 'the other three are stored');

-- null leaves a setting alone; the same value again is "unchanged" ---------------------------------------------------------------------------------
select is(pg_temp.hd(2, 1, null, null, null, '0922 222 2222') -> 'changed', '["onground_phone"]'::jsonb, 'the admin saves only the phone');
select is(pg_temp.setting('wifi_ssid') || '|' || pg_temp.setting('wifi_password'), 'Fake Net 5G|fake-pass-9', 'the null ones stayed');
select is(pg_temp.hd(2, 1, 'Fake Net 5G', 'fake-pass-9', null, '0922 222 2222') ->> 'outcome', 'unchanged', 'the same values again change nothing');

-- invalid input writes nothing ------------------------------------------------------------------------------------------------------------------
select is(pg_temp.hd(1, 1, '   ', null, null, null), '{"ok": false, "outcome": "invalid_input", "field": "wifi_ssid"}'::jsonb, 'a blank name is refused');
select is(pg_temp.hd(1, 1, null, repeat('x', 65), null, null) ->> 'field', 'wifi_password', 'a 65 character password is refused');
select is(pg_temp.hd(1, 1, null, repeat('x', 7), null, null) ->> 'field', 'wifi_password', 'a 7 character password is refused');
select is(pg_temp.hd(1, 1, null, null, repeat('x', 61), null) ->> 'field', 'onground_name', 'a 61 character name is refused');
select is(pg_temp.hd(1, 1, null, null, null, 'call me') ->> 'field', 'onground_phone', 'a phone with letters is refused');
select is(pg_temp.hd(1, 1, null, null, null, '12') ->> 'field', 'onground_phone', 'a 2 digit phone is refused');
select is(pg_temp.hd(1, 1, null, null, null, null) ->> 'field', 'none', 'nothing to save is refused');
select is(pg_temp.setting('wifi_ssid') || '|' || pg_temp.setting('wifi_password') || '|' || pg_temp.setting('onground_name') || '|' || pg_temp.setting('onground_phone'),
          'Fake Net 5G|fake-pass-9|Ms. Fake Partner|0922 222 2222', 'the refused calls left all four as they were');

-- the template text fixes (the rows exist in a restore of production; on an empty database these checks hold trivially) ---------------------------------------
create temp table tpl_new(id uuid, ea text, em text);
insert into tpl_new values ('a4629737-4381-4bf8-bf35-25ba36f51ad6', '2df3590974bb251287a2bacbd454915a', '7acb02f76ad586205504d4c3a10a526d'),
  ('af62ca62-f3a9-49e5-9de1-00aa74cde7cf', '62bbd76225934ac446610885cd3de84e', 'ffe6f5688b8bbcad6bd9a49a19a96bac'), ('3c9f9eb6-652c-4104-9aad-709b73ab234f', '13936129bb9d9e3cad0e5d940891abd3', null);
select is((select count(*)::int from tpl_new n join public.reply_templates t on t.id = n.id where md5(t.body_airbnb) = n.ea and (n.em is null or md5(t.body_messenger) = n.em)),
          (select count(*)::int from public.reply_templates t where t.id in (select id from tpl_new)), 'every fixed template holds exactly the expected new text (or is absent)');
select is((select count(*)::int from public.reply_templates t where t.id in (select id from tpl_new)
            and (public.s_reply_template_unknown_placeholder_v1(t.body_airbnb) is not null or public.s_reply_template_unknown_placeholder_v1(t.body_messenger) is not null
              or public.s_reply_template_secret_kind_v1(t.body_airbnb) is not null or public.s_reply_template_secret_kind_v1(t.body_messenger) is not null)), 0, 'none has an unknown placeholder or a secret');
select is((select count(*)::int from public.reply_templates t where t.id in ('a4629737-4381-4bf8-bf35-25ba36f51ad6', 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf')
            and (t.body_airbnb !~ '📶 Wi-Fi Name: \{wifi_name\}\n🔒 Wi-Fi Password: \{wifi_password\}' or t.body_messenger !~ '📶 Wi-Fi Name: \{wifi_name\}\n🔒 Wi-Fi Password: \{wifi_password\}'
              or t.body_airbnb ~ E'\n\n\n' or t.body_airbnb ~ 'Wifi Name')), 0, '3.1 and 3.2 carry the two Wi-Fi lines in both bodies, with no triple line break');

select * from finish();
rollback;
