-- Release entry_unlock_20270119: door unlock gate, add-only log and owner controls. pgTAP suite (54 assertions), one transaction that always rolls back.
-- Synthetic, invented accounts only (public repo); it never reads the real grants or log. Run by release/entry-unlock on the rehearsal copy.
-- Each check is recorded by pg_temp.ck (a failed check raises at once, so the suite stops there) and reported as TAP at the end.
begin;
create temp table _c(n serial, name text, ok boolean);
create function pg_temp.ck(p_name text, p_ok boolean) returns void language plpgsql as $$
begin insert into _c(name, ok) values (p_name, coalesce(p_ok, false)); if not coalesce(p_ok, false) then raise exception 'entry_unlock check failed: %', p_name; end if; end $$;
select plan(54);

-- fixtures: o owner (settings owner), a admin with key zz_key_a, c cleaner with key zz_key_b, l laundry with a grant (must still be refused), d disabled, n no grant
insert into auth.users (id, email, raw_app_meta_data) values
 ('e0000000-0000-4000-8000-00000000000a','zz.o@example.test','{"display_name":"Zz Owner"}'),
 ('e0000000-0000-4000-8000-00000000000b','zz.a@staff.cascade.invalid','{"display_name":"Zz Admin"}'),
 ('e0000000-0000-4000-8000-00000000000c','zz.c@staff.cascade.invalid','{"display_name":"Zz Cleaner"}'),
 ('e0000000-0000-4000-8000-00000000000d','zz.l@staff.cascade.invalid','{"display_name":"Zz Laundry"}'),
 ('e0000000-0000-4000-8000-00000000000e','zz.d@staff.cascade.invalid','{"display_name":"Zz Disabled"}'),
 ('e0000000-0000-4000-8000-00000000000f','zz.n@staff.cascade.invalid','{"display_name":"Zz None"}');
insert into public.staff_access_profiles (user_id, role, disabled_at) values
 ('e0000000-0000-4000-8000-00000000000a','owner',null),('e0000000-0000-4000-8000-00000000000b','admin',null),
 ('e0000000-0000-4000-8000-00000000000c','cleaner',null),('e0000000-0000-4000-8000-00000000000d','laundry',null),
 ('e0000000-0000-4000-8000-00000000000e','cleaner',now()),('e0000000-0000-4000-8000-00000000000f','cleaner',null);
insert into public.properties (id, name, is_active) values ('e0000000-0000-4000-8000-0000000000d1', 'Zz Synthetic Door Property', false);
insert into public.entry_points (entry_key, property_id, label) values ('zz_test_door', 'e0000000-0000-4000-8000-0000000000d1', 'Zz test door');
insert into public.entry_grants (user_id, entry_key, key_name) values
 ('e0000000-0000-4000-8000-00000000000b','zz_test_door','zz_key_a'),('e0000000-0000-4000-8000-00000000000c','zz_test_door','zz_key_b'),
 ('e0000000-0000-4000-8000-00000000000d','zz_test_door','zz_key_b'),('e0000000-0000-4000-8000-00000000000e','zz_test_door','zz_key_b');
update public.entry_settings set owner_user_id = 'e0000000-0000-4000-8000-00000000000a', paused = false where id;
-- entry_default_keys_20270121 adds role default keys; this suite checks explicit grants only, so it clears them (rolled back at the end).
do $d$ begin if to_regclass('public.entry_default_keys') is not null then execute 'delete from public.entry_default_keys'; end if; end $d$;

-- privileges: the phone's roles reach nothing; service_role reads but cannot write the log directly
select pg_temp.ck('anon cannot read the log', not has_table_privilege('anon', 'public.entry_unlock_log', 'select'));
select pg_temp.ck('authenticated cannot read grants', not has_table_privilege('authenticated', 'public.entry_grants', 'select'));
select pg_temp.ck('authenticated cannot call the gate', not has_function_privilege('authenticated', 'public.entry_unlock_gate_v1(uuid,text,uuid,text)', 'execute'));
select pg_temp.ck('anon cannot call my buttons', not has_function_privilege('anon', 'public.entry_my_buttons_v1(uuid)', 'execute'));
select pg_temp.ck('service_role can call the gate', has_function_privilege('service_role', 'public.entry_unlock_gate_v1(uuid,text,uuid,text)', 'execute'));
select pg_temp.ck('service_role cannot insert log lines directly', not has_table_privilege('service_role', 'public.entry_unlock_log', 'insert'));
select pg_temp.ck('service_role cannot update log lines directly', not has_table_privilege('service_role', 'public.entry_unlock_log', 'update'));
select pg_temp.ck('service_role cannot delete log lines', not has_table_privilege('service_role', 'public.entry_unlock_log', 'delete'));
select pg_temp.ck('service_role cannot change grants', not has_table_privilege('service_role', 'public.entry_grants', 'insert'));
select pg_temp.ck('RLS on for the log', (select relrowsecurity from pg_class where oid = 'public.entry_unlock_log'::regclass));

-- my buttons
select pg_temp.ck('admin sees one button', jsonb_array_length(public.entry_my_buttons_v1('e0000000-0000-4000-8000-00000000000b') -> 'buttons') >= 1);
select pg_temp.ck('button carries no key name', not (public.entry_my_buttons_v1('e0000000-0000-4000-8000-00000000000b')::text ~ 'key_name|zz_key'));
select pg_temp.ck('laundry sees no button', jsonb_array_length(public.entry_my_buttons_v1('e0000000-0000-4000-8000-00000000000d') -> 'buttons') = 0);
select pg_temp.ck('disabled sees no button', jsonb_array_length(public.entry_my_buttons_v1('e0000000-0000-4000-8000-00000000000e') -> 'buttons') = 0);
select pg_temp.ck('owner flag only for the settings owner', (public.entry_my_buttons_v1('e0000000-0000-4000-8000-00000000000a') ->> 'owner')::boolean
  and not (public.entry_my_buttons_v1('e0000000-0000-4000-8000-00000000000b') ->> 'owner')::boolean);

-- gate refusals
select pg_temp.ck('no grant refused', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000f','zz_test_door', gen_random_uuid()) ->> 'reason' = 'no_grant');
select pg_temp.ck('laundry refused even with a grant', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000d','zz_test_door', gen_random_uuid()) ->> 'reason' = 'not_allowed');
select pg_temp.ck('disabled refused', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000e','zz_test_door', gen_random_uuid()) ->> 'reason' = 'not_allowed');
select pg_temp.ck('wrong door refused', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000b','front_doorx', gen_random_uuid()) ->> 'reason' = 'no_grant');

-- a good press: pending, the right key, then finished once; a second finish and any edit or delete fail
create temp table _r as select public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000b','zz_test_door','e1000000-0000-4000-8000-000000000001') as g;
select pg_temp.ck('admin passes the gate with key zz_key_a', (select (g ->> 'ok')::boolean and g ->> 'key_name' = 'zz_key_a' and g ->> 'name' = 'Zz Admin' from _r));
select pg_temp.ck('gate names the settings owner', (select g ->> 'owner_user_id' = 'e0000000-0000-4000-8000-00000000000a' from _r));
select pg_temp.ck('same request id is a duplicate', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000b','zz_test_door','e1000000-0000-4000-8000-000000000001') ->> 'reason' = 'duplicate');
select pg_temp.ck('second press within 20 s refused', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000b','zz_test_door', gen_random_uuid()) ->> 'reason' = 'too_soon');
select pg_temp.ck('finish opened', (public.entry_unlock_finish_v1('e1000000-0000-4000-8000-000000000001','opened') ->> 'ok')::boolean);
select pg_temp.ck('finish only once', public.entry_unlock_finish_v1('e1000000-0000-4000-8000-000000000001','not_opened') ->> 'reason' = 'not_pending');
select pg_temp.ck('finish rejects an unknown result', public.entry_unlock_finish_v1('e1000000-0000-4000-8000-000000000001','pending') ->> 'reason' = 'bad_result');
do $$ begin
  begin update public.entry_unlock_log set result = 'not_opened' where request_id = 'e1000000-0000-4000-8000-000000000001'; perform pg_temp.ck('finished line cannot be edited', false);
  exception when insufficient_privilege then perform pg_temp.ck('finished line cannot be edited', true); end;
  begin delete from public.entry_unlock_log where request_id = 'e1000000-0000-4000-8000-000000000001'; perform pg_temp.ck('log line cannot be deleted', false);
  exception when insufficient_privilege then perform pg_temp.ck('log line cannot be deleted', true); end;
end $$;

-- three wrong PINs lock the button (older presses are written straight in, as the table owner, to step past the 20 s limit)
insert into public.entry_unlock_log (request_id, user_id, entry_key, key_name, result, started_at, finished_at) values
 (gen_random_uuid(),'e0000000-0000-4000-8000-00000000000c','zz_test_door','zz_key_b','wrong_pin', now() - interval '9 minutes', now());
select pg_temp.ck('a wrong PIN can be tried again at once', (public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000c','zz_test_door','e1000000-0000-4000-8000-000000000003') ->> 'ok')::boolean);
select pg_temp.ck('that try is a wrong PIN too', (public.entry_unlock_finish_v1('e1000000-0000-4000-8000-000000000003','wrong_pin') ->> 'wrong_15m')::int = 2);
select pg_temp.ck('cleaner passes after two wrong PINs', (public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000c','zz_test_door','e1000000-0000-4000-8000-000000000002') ->> 'ok')::boolean);
select pg_temp.ck('third wrong PIN counted', (public.entry_unlock_finish_v1('e1000000-0000-4000-8000-000000000002','wrong_pin') ->> 'wrong_15m')::int = 3);
select pg_temp.ck('locked after three wrong PINs', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000c','zz_test_door', gen_random_uuid()) ->> 'reason' = 'locked');

-- three presses in 10 minutes
insert into public.entry_unlock_log (request_id, user_id, entry_key, key_name, result, started_at, finished_at) values
 (gen_random_uuid(),'e0000000-0000-4000-8000-00000000000b','zz_test_door','zz_key_a','opened', now() - interval '5 minutes', now()),
 (gen_random_uuid(),'e0000000-0000-4000-8000-00000000000b','zz_test_door','zz_key_a','opened', now() - interval '4 minutes', now());
update public.entry_unlock_log set started_at = started_at where false;
select pg_temp.ck('fourth press in 10 min refused', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000b','zz_test_door', gen_random_uuid()) ->> 'reason' in ('too_soon','too_many'));

-- pause: only the settings owner; paused refuses everyone
select pg_temp.ck('admin cannot pause', public.entry_set_paused_v1('e0000000-0000-4000-8000-00000000000b', true) ->> 'reason' = 'not_owner');
select pg_temp.ck('owner pauses', (public.entry_set_paused_v1('e0000000-0000-4000-8000-00000000000a', true) ->> 'ok')::boolean);
select pg_temp.ck('paused refuses', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000a','zz_test_door', gen_random_uuid()) ->> 'reason' in ('no_grant','paused'));
insert into public.entry_grants (user_id, entry_key, key_name) values ('e0000000-0000-4000-8000-00000000000f','zz_test_door','zz_key_b');
select pg_temp.ck('paused refuses a fresh grant', public.entry_unlock_gate_v1('e0000000-0000-4000-8000-00000000000f','zz_test_door', gen_random_uuid()) ->> 'reason' = 'paused');
select pg_temp.ck('owner resumes', (public.entry_set_paused_v1('e0000000-0000-4000-8000-00000000000a', false) ->> 'ok')::boolean);

-- overview: owner only, names and results, never a key or link
select pg_temp.ck('admin gets no overview', public.entry_owner_overview_v1('e0000000-0000-4000-8000-00000000000b') ->> 'reason' = 'not_owner');
select pg_temp.ck('owner overview lists grants', (public.entry_owner_overview_v1('e0000000-0000-4000-8000-00000000000a') -> 'grants')::text ~ 'Zz Cleaner');
select pg_temp.ck('overview log lists the refused presses too', (public.entry_owner_overview_v1('e0000000-0000-4000-8000-00000000000a') -> 'log')::text ~ 'refused');
select pg_temp.ck('overview has no link', not ((public.entry_owner_overview_v1('e0000000-0000-4000-8000-00000000000a'))::text ~* 'https?://'));

-- keys from the registered staff list: owner only, laundry and disabled never, old grants kept as history, no name in code
select pg_temp.ck('set grant is service_role only', not has_function_privilege('authenticated', 'public.entry_set_grant_v1(uuid,uuid,text,text)', 'execute')
  and has_function_privilege('service_role', 'public.entry_set_grant_v1(uuid,uuid,text,text)', 'execute'));
select pg_temp.ck('admin cannot give keys', public.entry_set_grant_v1('e0000000-0000-4000-8000-00000000000b','e0000000-0000-4000-8000-00000000000f','zz_test_door','zz_key_a') ->> 'reason' = 'not_owner');
select pg_temp.ck('owner gives a registered cleaner a key', (public.entry_set_grant_v1('e0000000-0000-4000-8000-00000000000a','e0000000-0000-4000-8000-00000000000f','zz_test_door','zz_key_a') ->> 'ok')::boolean);
select pg_temp.ck('one live grant with the new key', (select count(*) = 1 and bool_and(key_name = 'zz_key_a' and granted_by = 'e0000000-0000-4000-8000-00000000000a') from public.entry_grants
  where user_id = 'e0000000-0000-4000-8000-00000000000f' and entry_key = 'zz_test_door' and revoked_at is null));
select pg_temp.ck('the old grant is kept, revoked by the owner', (select count(*) = 1 from public.entry_grants
  where user_id = 'e0000000-0000-4000-8000-00000000000f' and key_name = 'zz_key_b' and revoked_by = 'e0000000-0000-4000-8000-00000000000a'));
select pg_temp.ck('laundry cannot be given a key', public.entry_set_grant_v1('e0000000-0000-4000-8000-00000000000a','e0000000-0000-4000-8000-00000000000d','zz_test_door','zz_key_a') ->> 'reason' = 'not_allowed');
select pg_temp.ck('a disabled account cannot be given a key', public.entry_set_grant_v1('e0000000-0000-4000-8000-00000000000a','e0000000-0000-4000-8000-00000000000e','zz_test_door','zz_key_a') ->> 'reason' = 'not_allowed');
select pg_temp.ck('a bad key name is refused', public.entry_set_grant_v1('e0000000-0000-4000-8000-00000000000a','e0000000-0000-4000-8000-00000000000f','zz_test_door','Bad Key') ->> 'reason' = 'bad_request');
create temp table _t as select public.entry_set_grant_v1('e0000000-0000-4000-8000-00000000000a','e0000000-0000-4000-8000-00000000000f','zz_test_door', null) as g;
select pg_temp.ck('owner takes a key away', (select (g ->> 'ok')::boolean from _t)
  and not exists (select 1 from public.entry_grants where user_id = 'e0000000-0000-4000-8000-00000000000f' and revoked_at is null));
select pg_temp.ck('staff list: registered staff, no laundry, no disabled', (select x::text ~ 'Zz None' and x::text ~ 'Zz Admin' and x::text !~ 'Zz Laundry' and x::text !~ 'Zz Disabled'
  from (select public.entry_owner_overview_v1('e0000000-0000-4000-8000-00000000000a') -> 'staff' as x) t));
select pg_temp.ck('my buttons names the owner from the account', public.entry_my_buttons_v1('e0000000-0000-4000-8000-00000000000b') ->> 'owner_name' = 'Zz Owner');

select ok(ok, name) from _c order by n;
select * from finish();
rollback;
