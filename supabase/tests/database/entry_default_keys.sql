-- Release entry_default_keys_20270121: role default keys and the staff door access switch. pgTAP suite (34 assertions), one transaction that always
-- rolls back. Synthetic, invented accounts and key names only (public repo); it never reads the real grants, log or default keys.
begin;
create temp table _c(n serial, name text, ok boolean);
create function pg_temp.ck(p_name text, p_ok boolean) returns void language plpgsql as $$
begin insert into _c(name, ok) values (p_name, coalesce(p_ok, false)); if not coalesce(p_ok, false) then raise exception 'entry_default_keys check failed: %', p_name; end if; end $$;
select plan(34);

-- fixtures: o owner (settings owner), a admin, c cleaner, m maintenance (no default), l laundry, d disabled cleaner, r cleaner the owner took the key from
insert into auth.users (id, email, raw_app_meta_data) values
 ('e1000000-0000-4000-8000-00000000000a','zy.o@example.test','{"display_name":"Zy Owner"}'),
 ('e1000000-0000-4000-8000-00000000000b','zy.a@staff.cascade.invalid','{"display_name":"Zy Admin"}'),
 ('e1000000-0000-4000-8000-00000000000c','zy.c@staff.cascade.invalid','{"display_name":"Zy Cleaner"}'),
 ('e1000000-0000-4000-8000-00000000000d','zy.m@staff.cascade.invalid','{"display_name":"Zy Maint"}'),
 ('e1000000-0000-4000-8000-00000000000e','zy.l@staff.cascade.invalid','{"display_name":"Zy Laundry"}'),
 ('e1000000-0000-4000-8000-00000000000f','zy.d@staff.cascade.invalid','{"display_name":"Zy Disabled"}');
insert into public.staff_access_profiles (user_id, role, disabled_at) values
 ('e1000000-0000-4000-8000-00000000000a','owner',null),('e1000000-0000-4000-8000-00000000000b','admin',null),
 ('e1000000-0000-4000-8000-00000000000c','cleaner',null),('e1000000-0000-4000-8000-00000000000d','maintenance',null),
 ('e1000000-0000-4000-8000-00000000000e','laundry',null),('e1000000-0000-4000-8000-00000000000f','cleaner',now());
insert into public.properties (id, name, is_active) values ('e1000000-0000-4000-8000-0000000000d1', 'Zy Synthetic Door Property', false);
update public.entry_points set active = false;
insert into public.entry_points (entry_key, property_id, label) values ('zy_test_door', 'e1000000-0000-4000-8000-0000000000d1', 'Zy test door');
update public.entry_settings set owner_user_id = 'e1000000-0000-4000-8000-00000000000a', paused = false, staff_on = true where id;
delete from public.entry_default_keys;
insert into public.entry_default_keys (role, key_name) values ('cleaner','zy_key_c'),('owner','zy_key_o'),('admin','zy_key_o');

-- shape and privileges
select pg_temp.ck('default keys table has RLS on', (select relrowsecurity from pg_class where oid = 'public.entry_default_keys'::regclass));
select pg_temp.ck('the phone cannot read default keys', not has_table_privilege('authenticated', 'public.entry_default_keys', 'select') and not has_table_privilege('anon', 'public.entry_default_keys', 'select'));
select pg_temp.ck('the phone cannot switch staff access', not has_function_privilege('authenticated', 'public.entry_set_staff_v1(uuid,boolean)', 'execute') and not has_function_privilege('anon', 'public.entry_set_staff_v1(uuid,boolean)', 'execute'));
select pg_temp.ck('service_role can switch staff access', has_function_privilege('service_role', 'public.entry_set_staff_v1(uuid,boolean)', 'execute'));
select pg_temp.ck('helpers have no phone execute', not has_function_privilege('authenticated', 'public.entry_effective_key(uuid,text)', 'execute') and not has_function_privilege('authenticated', 'public.entry_is_manager(uuid)', 'execute'));
select pg_temp.ck('staff access is on by default', (select column_default from information_schema.columns where table_schema = 'public' and table_name = 'entry_settings' and column_name = 'staff_on') = 'true');

-- out of the box: role defaults, no setup step
select pg_temp.ck('cleaner has a button by default', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000c') -> 'buttons') = 1);
select pg_temp.ck('admin has a button by default', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000b') -> 'buttons') = 1);
select pg_temp.ck('owner has a button by default', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000a') -> 'buttons') = 1);
select pg_temp.ck('a role with no default has no button', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000d') -> 'buttons') = 0);
select pg_temp.ck('laundry never has a button', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000e') -> 'buttons') = 0);
select pg_temp.ck('a disabled account has no button', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000f') -> 'buttons') = 0);
select pg_temp.ck('buttons carry no key name', not (public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000c')::text ~ 'zy_key'));
select pg_temp.ck('the cleaner gate passes with the cleaner default key', public.entry_unlock_gate_v1('e1000000-0000-4000-8000-00000000000c','zy_test_door', gen_random_uuid()) ->> 'key_name' = 'zy_key_c');
select pg_temp.ck('the admin gate passes with the owner and admin default key', public.entry_unlock_gate_v1('e1000000-0000-4000-8000-00000000000b','zy_test_door', gen_random_uuid()) ->> 'key_name' = 'zy_key_o');
select pg_temp.ck('laundry gate refused', public.entry_unlock_gate_v1('e1000000-0000-4000-8000-00000000000e','zy_test_door', gen_random_uuid()) ->> 'reason' = 'not_allowed');
select pg_temp.ck('only managers may switch', (public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000b') ->> 'can_switch')::boolean
  and (public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000a') ->> 'can_switch')::boolean
  and not (public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000c') ->> 'can_switch')::boolean);

-- the switch
select pg_temp.ck('a cleaner cannot switch staff access', public.entry_set_staff_v1('e1000000-0000-4000-8000-00000000000c', false) ->> 'reason' = 'not_manager');
select pg_temp.ck('admin switches staff access off', (public.entry_set_staff_v1('e1000000-0000-4000-8000-00000000000b', false) ->> 'ok')::boolean);
select pg_temp.ck('off is stored with who switched it', not (select staff_on from public.entry_settings where id) and (select staff_changed_by from public.entry_settings where id) = 'e1000000-0000-4000-8000-00000000000b');
select pg_temp.ck('off: the cleaner sees no button', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000c') -> 'buttons') = 0
  and not (public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000c') ->> 'staff_on')::boolean);
select pg_temp.ck('off: the cleaner gate refuses with staff_off', public.entry_unlock_gate_v1('e1000000-0000-4000-8000-00000000000c','zy_test_door', gen_random_uuid()) ->> 'reason' = 'staff_off');
select pg_temp.ck('off: the refusal is logged', exists (select 1 from public.entry_unlock_log where user_id = 'e1000000-0000-4000-8000-00000000000c' and result = 'refused' and reason = 'staff_off'));
select pg_temp.ck('off: owner and admin keep their buttons', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000a') -> 'buttons') = 1
  and jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000b') -> 'buttons') = 1);
select pg_temp.ck('owner switches staff access back on', (public.entry_set_staff_v1('e1000000-0000-4000-8000-00000000000a', true) ->> 'ok')::boolean);
select pg_temp.ck('on again: the cleaner has the button', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000c') -> 'buttons') = 1);
select pg_temp.ck('a bad switch call is refused', public.entry_set_staff_v1('e1000000-0000-4000-8000-00000000000a', null) ->> 'reason' = 'bad_request');

-- the owner's choice beats the default
select pg_temp.ck('owner takes the default key away', (public.entry_set_grant_v1('e1000000-0000-4000-8000-00000000000a','e1000000-0000-4000-8000-00000000000c','zy_test_door', null) ->> 'ok')::boolean);
select pg_temp.ck('taken away: no button', jsonb_array_length(public.entry_my_buttons_v1('e1000000-0000-4000-8000-00000000000c') -> 'buttons') = 0);
select pg_temp.ck('taking it away is recorded, not live', exists (select 1 from public.entry_grants where user_id = 'e1000000-0000-4000-8000-00000000000c' and revoked_at is not null)
  and not exists (select 1 from public.entry_grants where user_id = 'e1000000-0000-4000-8000-00000000000c' and revoked_at is null));
select pg_temp.ck('owner gives another key', (public.entry_set_grant_v1('e1000000-0000-4000-8000-00000000000a','e1000000-0000-4000-8000-00000000000c','zy_test_door', 'zy_key_x') ->> 'ok')::boolean);
select pg_temp.ck('the given key wins over the default', public.entry_effective_key('e1000000-0000-4000-8000-00000000000c','zy_test_door') = 'zy_key_x');
select pg_temp.ck('the overview lists the default key for a staff member with no grant', exists (select 1 from jsonb_array_elements(public.entry_owner_overview_v1('e1000000-0000-4000-8000-00000000000a') -> 'staff') s
  where s ->> 'user_id' = 'e1000000-0000-4000-8000-00000000000b' and s ->> 'key_name' = 'zy_key_o'));
select pg_temp.ck('the overview shows the staff switch', (public.entry_owner_overview_v1('e1000000-0000-4000-8000-00000000000a') ->> 'staff_on')::boolean);

select ok(c.ok, c.name) from _c c order by c.n;
select * from finish();
rollback;
