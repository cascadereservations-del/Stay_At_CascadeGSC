-- Release guide_access_20270103 (guide access: staff 24 hour pass, guest phone key, staff phone key; the four replaced functions guide_name_check_v1, staff_guide_names_v1,
-- staff_guide_name_decide_v1, guide_secrets_v1). Covers plan section 6, SQL items.
-- Rehearsed on a throwaway restore of a production backup (see the release json). Fix round 1 added section 11 (GA-1 .. GA-11) and the switches-off regression.
-- Synthetic fixtures only (uuids e4730000-..., invented names, addresses 10.73.x.x, devices "zzk..."); everything rolls back. The house is the default property.
-- Needs guide v8, v9, the guide code release, the stay chains, guide_name_20270101 and this release applied first.
begin;
select plan(175);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt(), auth.role() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

create function pg_temp.as_user(p_uid uuid, p_aal text default 'aal1') returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', p_aal, 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid, text) to public;
create function pg_temp.as_anon() returns void language sql as $$ select set_config('role', 'anon', true) $$;
grant execute on function pg_temp.as_anon() to public;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e4730000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.id(text) to public;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date $$;
grant execute on function pg_temp.today() to public;
create function pg_temp.dp() returns uuid language sql immutable as $$ select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid $$;
grant execute on function pg_temp.dp() to public;
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;

-- run one statement as the current role from address p_ip; an error comes back as {err,msg}
create function pg_temp.c(p text, p_ip text default '10.73.0.1') returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform set_config('request.headers', case when p_ip is null then '{}' else json_build_object('cf-connecting-ip', p_ip)::text end, true);
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.c(text, text) to public;
create function pg_temp.v(k text) returns jsonb language sql stable as $$ select v from _t where _t.k = $1 $$;
grant execute on function pg_temp.v(text) to public;
create function pg_temp.keys(j jsonb) returns text language sql immutable as $$ select string_agg(k, ',' order by k) from jsonb_object_keys(j) k $$;
grant execute on function pg_temp.keys(jsonb) to public;
create function pg_temp.hex64(p text) returns boolean language sql immutable as $$ select p ~ '^[a-f0-9]{64}$' $$;
grant execute on function pg_temp.hex64(text) to public;
create function pg_temp.alive(p_tok text) returns boolean language sql security definer as $$ select public.guide_token_thread_v1(p_tok) is not null $$;
grant execute on function pg_temp.alive(text) to public;
create function pg_temp.sh(p text) returns text language sql immutable as $$ select encode(extensions.digest(p, 'sha256'), 'hex') $$;
grant execute on function pg_temp.sh(text) to public;
-- the row of a pass, one column / its id
create function pg_temp.col(p_pass text, p_col text) returns text language plpgsql security definer as $f$
declare r text;
begin
  execute format('select %I::text from public.guide_name_signins where pass_hash = encode(extensions.digest(%L, ''sha256''), ''hex'')', p_col, p_pass) into r;
  return r;
end $f$;
grant execute on function pg_temp.col(text, text) to public;
create function pg_temp.rowid(p_pass text) returns uuid language sql security definer as $$ select id from public.guide_name_signins where pass_hash = encode(extensions.digest(p_pass, 'sha256'), 'hex') $$;
grant execute on function pg_temp.rowid(text) to public;
-- a switch set directly (the fixture's way; the owner function has its own test)
create function pg_temp.flag(p_flag text, p_on boolean) returns void language plpgsql security definer as $f$
begin
  insert into public.app_settings(key, value) values ('guide_access', '{"pass24": false, "staff_dev": false, "guest_dev": false}'::jsonb) on conflict (key) do nothing;
  update public.app_settings set value = value || jsonb_build_object(p_flag, p_on) where key = 'guide_access';
end $f$;
grant execute on function pg_temp.flag(text, boolean) to public;
-- ids read as the owner of the tables (a rehearsal copy has no table grants, so the client roles cannot select; an RPC is called as anon or authenticated, a table is read after reset role)
create function pg_temp.evid(p_uid text) returns uuid language sql security definer as $$ select id from public.calendar_events where uid = p_uid $$;
grant execute on function pg_temp.evid(text) to public;
create function pg_temp.devid(p_kind text) returns uuid language sql security definer as $$ select id from public.guide_devices where kind = p_kind order by created_at limit 1 $$;
grant execute on function pg_temp.devid(text) to public;
create function pg_temp.devlabel(p_label text) returns uuid language sql security definer as $$ select id from public.guide_devices where label = p_label limit 1 $$;
grant execute on function pg_temp.devlabel(text) to public;
create function pg_temp.sgid(p_name_key text) returns uuid language sql security definer as $$ select id from public.guide_name_signins where name_key = p_name_key order by first_seen_at, id limit 1 $$;
grant execute on function pg_temp.sgid(text) to public;
-- one guest sign-in by name (as anon) and the check that mints the token
create function pg_temp.nm(p_name text, p_dev text, p_ip text default '10.73.1.1') returns jsonb language plpgsql as $f$
begin
  perform set_config('request.headers', json_build_object('cf-connecting-ip', p_ip)::text, true);
  return coalesce(public.guide_name_v1(p_name, p_dev), 'null'::jsonb);
exception when others then return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.nm(text, text, text) to public;
create function pg_temp.ck(p_pass text, p_need boolean default true) returns jsonb language plpgsql as $f$
begin return coalesce(public.guide_name_check_v1(p_pass, p_need), 'null'::jsonb);
exception when others then return jsonb_build_object('err', sqlstate, 'msg', sqlerrm); end $f$;
grant execute on function pg_temp.ck(text, boolean) to public;

-- =============================================================================================================================================
-- Fixtures: staff 01 owner, 03 cleaner (no manage_guest_inbox). Stays at the default house:
--   a Gideon Halvorsen      today-1 .. today+2   in house, name only on the event (soft keys)
--   b Vesper Lindqvist      today-1 .. today+2   a guest record is linked (strong key after Approve)
-- =============================================================================================================================================
insert into auth.users(id, email) values (pg_temp.id('01'), 'zz473-owner@example.com'), (pg_temp.id('03'), 'zz473-cleaner@example.com');
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('03'), 'cleaner');
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('03'), pg_temp.dp());
insert into public.guests(id, property_id, name) values (pg_temp.id('c1'), pg_temp.dp(), 'Vesper Lindqvist');
insert into public.airbnb_reservations(id, property_id, confirmation_code, guest_id, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('d2'), pg_temp.dp(), 'HMZZ473S02', pg_temp.id('c1'), null, pg_temp.today() - 1, pg_temp.today() + 2);
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary) values
  (pg_temp.dp(), 'zzk-a', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Gideon Halvorsen', 'confirmed', 'Reserved');
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary, linked_reservation_id) values
  (pg_temp.dp(), 'zzk-b', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Reserved', 'confirmed', 'Reserved', pg_temp.id('d2'));
-- a staff code and six staff sessions (a staff token makes the requests)
insert into public.app_settings(key, value) values ('admin_pin_hash', to_jsonb('zz473-pin-hash'::text)) on conflict (key) do update set value = excluded.value;
insert into public.guide_staff_sessions(token_hash, expires_at, pin_fp) values
  (pg_temp.sh(repeat('a', 64)), now() + interval '6 hours', md5('zz473-pin-hash')),
  (pg_temp.sh(repeat('b', 64)), now() + interval '6 hours', md5('zz473-pin-hash'));

-- =============================================================================================================================================
-- 1. Grants, RLS, closed setting, switches seeded off
-- =============================================================================================================================================
select ok((select bool_and(has_function_privilege('anon', f, 'execute') and has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.guide_device_enrol_v1(text)', 'public.guide_device_open_v1(text)', 'public.guide_device_forget_v1(text)', 'public.guide_staff_device_request_v1(text,text)',
               'public.guide_staff_device_v1(text)', 'public.guide_name_check_v1(text,boolean)', 'public.guide_secrets_v1(text)']) f), 'guest-side functions: anon and authenticated, not service_role');
select ok((select bool_and(not has_function_privilege('anon', f, 'execute') and has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_guide_devices_v1(uuid)', 'public.staff_guide_device_decide_v1(uuid,text)', 'public.staff_guide_access_flag_v1(text,boolean)',
               'public.staff_guide_names_v1(uuid)', 'public.staff_guide_name_decide_v1(uuid,text,uuid)']) f), 'staff functions: authenticated only');
select ok((select bool_and(not has_function_privilege('anon', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.guide_access_on_v1(text)', 'public.guide_staff_pin_fp_v1()', 'public.guide_name_window_v1(timestamptz,timestamptz)',
               'public.guide_name_reach_v1(public.guide_name_signins)', 'public.guide_device_end_v1(uuid)', 'public.guide_device_scrub_v1()']) f), 'internal helpers: no client role');
select ok((select relrowsecurity from pg_class where oid = 'public.guide_devices'::regclass) and not exists (select 1 from pg_policy where polrelid = 'public.guide_devices'::regclass), 'guide_devices: RLS on, no policy');
select ok(not (has_table_privilege('anon', 'public.guide_devices', 'select') or has_table_privilege('authenticated', 'public.guide_devices', 'select') or has_table_privilege('service_role', 'public.guide_devices', 'select')
               or has_table_privilege('anon', 'public.guide_devices', 'insert') or has_table_privilege('authenticated', 'public.guide_devices', 'update') or has_table_privilege('service_role', 'public.guide_devices', 'update')),
          'guide_devices: no client table grant');
select ok((select bool_and(p.prosecdef and exists (select 1 from unnest(p.proconfig) c where c = 'search_path=""'))
             from pg_proc p where p.proname in ('guide_device_enrol_v1', 'guide_device_open_v1', 'guide_device_forget_v1', 'guide_staff_device_request_v1', 'guide_staff_device_v1', 'staff_guide_devices_v1',
               'staff_guide_device_decide_v1', 'staff_guide_access_flag_v1', 'guide_name_check_v1', 'staff_guide_names_v1', 'staff_guide_name_decide_v1', 'guide_secrets_v1') and p.pronamespace = 'public'::regnamespace),
          'every new or replaced function is SECURITY DEFINER with an empty search_path');
select is((select value from public.app_settings where key = 'guide_access'), '{"pass24": false, "staff_dev": false, "guest_dev": false}'::jsonb, 'the three switches are seeded off');
select is((select count(*)::int from pg_policy where polrelid = 'public.app_settings'::regclass and polname like 'app_settings_guide_access_closed_%' and not polpermissive), 5, 'five restrictive policies close the switch row');
-- the closed row is proved by its policies, not by a select (a rehearsal copy has no table grants): a restrictive select policy for anon and for authenticated that hides the key
select ok((select count(*) = 2 from pg_policies where schemaname = 'public' and tablename = 'app_settings' and permissive = 'RESTRICTIVE' and cmd = 'SELECT'
             and policyname in ('app_settings_guide_access_closed_anon', 'app_settings_guide_access_closed_sel') and roles::text in ('{anon}', '{authenticated}') and qual like '%guide_access%'),
          'anon and authenticated: a restrictive select policy hides the switch row');
select ok((select count(*) = 3 from pg_policies where schemaname = 'public' and tablename = 'app_settings' and permissive = 'RESTRICTIVE' and cmd in ('INSERT', 'UPDATE', 'DELETE')
             and policyname like 'app_settings_guide_access_closed_%' and roles::text = '{authenticated}'), 'a signed-in role cannot insert, update or delete the switch row');

-- =============================================================================================================================================
-- 2. Switches off: nothing new is made, and every answer is the plain no-key answer
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('off_open', pg_temp.c(format('select public.guide_device_open_v1(%L)', repeat('1', 64))));
insert into _t values ('off_enrol', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', repeat('2', 40))));
insert into _t values ('off_sreq', pg_temp.c(format('select public.guide_staff_device_request_v1(%L, %L)', repeat('a', 64), 'Zed')));
insert into _t values ('off_sdev', pg_temp.c(format('select public.guide_staff_device_v1(%L)', repeat('3', 64))));
reset role;
select is(pg_temp.v('off_open'), '{"ok": true, "state": "guest"}'::jsonb, 'switch off: guide_device_open_v1 answers guest');
select is(pg_temp.v('off_enrol'), '{"ok": true}'::jsonb, 'switch off: guide_device_enrol_v1 answers plain ok');
select is(pg_temp.v('off_sreq'), '{"ok": true}'::jsonb, 'switch off: staff request answers plain ok');
select is(pg_temp.v('off_sdev'), '{"ok": false}'::jsonb, 'switch off: staff phone open answers plain false');
select is((select count(*)::int from public.guide_devices), 0, 'switch off: no row was written');

-- a stay token to enrol from, made by the name sign-in (Gideon, clear match, stay a)
select pg_temp.as_anon();
insert into _t values ('ga', pg_temp.nm('Gideon', 'zzkdev0001', '10.73.1.1'));
reset role;
select ok(pg_temp.v('ga') ->> 'state' = 'active' and pg_temp.alive(pg_temp.v('ga') ->> 'token'), 'fixture: a clear first name opens stay a');

-- =============================================================================================================================================
-- 3. The owner function for the switches
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('flag_cleaner', pg_temp.c(format('select public.staff_guide_access_flag_v1(%L, true)', 'guest_dev')));
reset role;
select is(pg_temp.v('flag_cleaner') ->> 'err', '42501', 'a cleaner cannot switch a flag');
select pg_temp.as_anon();
insert into _t values ('flag_anon', pg_temp.c(format('select public.staff_guide_access_flag_v1(%L, true)', 'guest_dev')));
reset role;
select ok(pg_temp.v('flag_anon') ? 'err', 'anon cannot switch a flag');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('flag_bad', pg_temp.c(format('select public.staff_guide_access_flag_v1(%L, true)', 'nope')));
insert into _t values ('flag_on', pg_temp.c(format('select public.staff_guide_access_flag_v1(%L, true)', 'guest_dev')));
reset role;
select is(pg_temp.v('flag_bad') ->> 'err', '22023', 'an unknown flag is refused');
select is(pg_temp.v('flag_on'), '{"ok": true, "flag": "guest_dev", "on": true, "previous": false}'::jsonb, 'the owner switches guest_dev on: answer shape');
select is((select value from public.app_settings where key = 'guide_access'), '{"pass24": false, "staff_dev": false, "guest_dev": true}'::jsonb, 'only that flag changed');
select is((select count(*)::int from public.admin_audit_log where entity_table = 'app_settings' and reason = 'Guide access guest_dev'), 1, 'the change is in the audit log');

-- =============================================================================================================================================
-- 4. Guest key: enrol
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('en1', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('ga') ->> 'token')));
insert into _t values ('en2', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('ga') ->> 'token')));
insert into _t values ('en_bad', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', repeat('9', 64))));
insert into _t values ('en_short', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', 'abc')));
reset role;
select is(pg_temp.keys(pg_temp.v('en1')), 'dev,ok', 'enrol: a live stay token gets exactly {ok, dev}');
select ok(pg_temp.hex64(pg_temp.v('en1') ->> 'dev'), 'the key is 64 hex (32 random bytes)');
select is(pg_temp.v('en2'), '{"ok": true}'::jsonb, 'enrol again from the same token: nothing');
select is(pg_temp.v('en_bad'), '{"ok": true}'::jsonb, 'enrol with an unknown token: the same plain answer');
select is(pg_temp.v('en_short'), pg_temp.v('en_bad'), 'a malformed token answers exactly like an unknown one');
select is((select count(*)::int from public.guide_devices where kind = 'guest'), 1, 'one key row exists');
select is((select proof from public.guide_devices where kind = 'guest'), 'soft', 'a name sign-in with no guest record is a soft key');
select ok((select key_hash = pg_temp.sh(pg_temp.v('en1') ->> 'dev') and key_hash <> (pg_temp.v('en1') ->> 'dev') from public.guide_devices where kind = 'guest'), 'only the sha256 of the key is stored');
select ok(not exists (select 1 from public.guide_devices d where to_jsonb(d)::text like '%' || (pg_temp.v('en1') ->> 'dev') || '%'), 'the key itself appears in no column');
select ok((select expires_at > now() + interval '11 months' and expires_at < now() + interval '13 months' from public.guide_devices where kind = 'guest'), 'a guest key lasts 12 months after the last check-out');

-- =============================================================================================================================================
-- 5. Guest key: open
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('op1', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en1') ->> 'dev'), '10.73.2.1'));
insert into _t values ('op_bad', pg_temp.c(format('select public.guide_device_open_v1(%L)', repeat('7', 64)), '10.73.2.2'));
insert into _t values ('op_short', pg_temp.c(format('select public.guide_device_open_v1(%L)', 'zz'), '10.73.2.3'));
reset role;
select is(pg_temp.keys(pg_temp.v('op1')), 'checkin_date,checkin_time,checkout_date,checkout_time,first_name,nights,ok,pass,state,token', 'open: the active answer has exactly the contract keys');
select is(pg_temp.v('op1') ->> 'state', 'active', 'a soft key opens the one stay that matches its name and is open now');
select ok(pg_temp.alive(pg_temp.v('op1') ->> 'token') and pg_temp.hex64(pg_temp.v('op1') ->> 'pass'), 'the token is a live stay token and the pass is 64 hex');
select is(pg_temp.v('op_bad'), '{"ok": true, "state": "guest"}'::jsonb, 'a wrong key answers guest');
select is(pg_temp.v('op_short'), pg_temp.v('op_bad'), 'a malformed key answers exactly like a wrong key');
select ok(not (pg_temp.v('op_bad')::text ~* '(halvorsen|gideon|booking|reason)'), 'no anon answer names a guest, a booking or a reason');
select pg_temp.as_anon();
insert into _t values ('op_secrets', pg_temp.c(format('select public.guide_secrets_v1(%L)', pg_temp.v('op1') ->> 'token')));
reset role;
select is(pg_temp.v('op_secrets') ->> 'kind', 'guest', 'the token a key opens reads the secrets as a guest');
-- the limit is on the address, never on the key: 30 calls in 15 minutes, wrong keys included
select pg_temp.as_anon();
select pg_temp.c(format('select public.guide_device_open_v1(%L)', repeat('6', 64)), '10.73.9.9') from generate_series(1, 30);
insert into _t values ('op_slow', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en1') ->> 'dev'), '10.73.9.9'));
insert into _t values ('op_slow_bad', pg_temp.c(format('select public.guide_device_open_v1(%L)', repeat('5', 64)), '10.73.9.9'));
reset role;
select is(pg_temp.v('op_slow'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'the 31st call from one address is slow_down');
select is(pg_temp.v('op_slow_bad'), pg_temp.v('op_slow'), 'and a wrong key is told exactly the same');

-- a key past its date opens nothing
insert into _t values ('kh', to_jsonb((select key_hash from public.guide_devices where kind = 'guest')));
update public.guide_devices set expires_at = now() - interval '1 minute' where kind = 'guest';
select pg_temp.as_anon();
insert into _t values ('op_exp', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en1') ->> 'dev'), '10.73.2.4'));
reset role;
select is(pg_temp.v('op_exp'), '{"ok": true, "state": "guest"}'::jsonb, 'a key past 12 months opens nothing');
select ok((select scrubbed_at is not null and status = 'removed' and key_hash <> (pg_temp.v('kh') #>> '{}') from public.guide_devices where kind = 'guest'), 'an expired key is scrubbed the first time it is looked at (hash replaced, status removed)');
-- put the key back as it was (the scrub replaced its hash and cleared its name) for the tests that follow
update public.guide_devices set expires_at = now() + interval '300 days', scrubbed_at = null, status = 'active', key_hash = (pg_temp.v('kh') #>> '{}'), name_key = 'gideon halvorsen' where kind = 'guest';

-- forget ends the sessions and the key
select pg_temp.as_anon();
insert into _t values ('fg_bad', pg_temp.c(format('select public.guide_device_forget_v1(%L)', repeat('4', 64)), '10.73.2.5'));
insert into _t values ('fg', pg_temp.c(format('select public.guide_device_forget_v1(%L)', pg_temp.v('en1') ->> 'dev'), '10.73.2.5'));
insert into _t values ('op_after', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en1') ->> 'dev'), '10.73.2.6'));
reset role;
select is(pg_temp.v('fg_bad'), '{"ok": true}'::jsonb, 'forget with a wrong key answers ok');
select is(pg_temp.v('fg'), '{"ok": true}'::jsonb, 'forget with the real key answers the same ok');
select ok(not pg_temp.alive(pg_temp.v('op1') ->> 'token'), 'forget ends the stay token the key opened');
select is(pg_temp.v('op_after'), '{"ok": true, "state": "guest"}'::jsonb, 'a forgotten key opens nothing');
select ok((select status = 'removed' and scrubbed_at is not null and name_key is null and key_hash <> pg_temp.sh(pg_temp.v('en1') ->> 'dev') from public.guide_devices where kind = 'guest'), 'the row is scrubbed: status removed, name cleared, hash replaced');

-- =============================================================================================================================================
-- 6. Strong key: a guest record, opens only a stay open now, two open stays = name page, a cancelled booking opens nothing, Block removes it
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('sv_n', pg_temp.nm('Zzyzx Quarrel', 'zzkdev0002', '10.73.3.1'));
reset role;
select is(pg_temp.v('sv_n') ->> 'state', 'guest', 'fixture: an unmatched name waits');
insert into _t values ('sv_row', jsonb_build_object('id', pg_temp.rowid(pg_temp.v('sv_n') ->> 'pass')));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sv_ap', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.v('sv_row') ->> 'id', 'approve',
  pg_temp.evid('zzk-b'))));
reset role;
select is(pg_temp.v('sv_ap') ->> 'status', 'approved', 'fixture: staff approves the name against the stay with the guest record');
select pg_temp.as_anon();
insert into _t values ('sv_ck', pg_temp.ck(pg_temp.v('sv_n') ->> 'pass'));
reset role;
select ok(pg_temp.v('sv_ck') ->> 'state' = 'active' and pg_temp.alive(pg_temp.v('sv_ck') ->> 'token'), 'fixture: the approved name is a live session');
select pg_temp.as_anon();
insert into _t values ('sv_en', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('sv_ck') ->> 'token'), '10.73.3.2'));
reset role;
select is(pg_temp.keys(pg_temp.v('sv_en')), 'dev,ok', 'strong: an approved stay token with a guest record enrols');
select is((select proof from public.guide_devices where kind = 'guest' and status = 'active'), 'strong', 'the key is strong');
select is((select guest_id from public.guide_devices where kind = 'guest' and status = 'active'), pg_temp.id('c1'), 'strong: it holds the guest record of the stay');
select pg_temp.as_anon();
insert into _t values ('sv_op', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('sv_en') ->> 'dev'), '10.73.3.3'));
reset role;
select is(pg_temp.v('sv_op') ->> 'state', 'active', 'strong: opens the stay whose booking carries the same guest record');
-- the stay ended: a key never opens an ended stay
update public.calendar_events set checkin_date = pg_temp.today() - 20, checkout_date = pg_temp.today() - 17 where uid = 'zzk-b';
select pg_temp.as_anon();
insert into _t values ('sv_old', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('sv_en') ->> 'dev'), '10.73.3.4'));
reset role;
select is(pg_temp.v('sv_old'), '{"ok": true, "state": "guest"}'::jsonb, 'a strong key never opens an ended stay');
update public.calendar_events set checkin_date = pg_temp.today() - 1, checkout_date = pg_temp.today() + 2 where uid = 'zzk-b';
-- a second open stay of the same guest: two open stays = the name page
insert into public.airbnb_reservations(id, property_id, confirmation_code, guest_id, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('d3'), pg_temp.dp(), 'HMZZ473S03', pg_temp.id('c1'), null, pg_temp.today() + 3, pg_temp.today() + 5);
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary, linked_reservation_id)
  values (pg_temp.dp(), 'zzk-b2', 'airbnb', pg_temp.today() + 3, pg_temp.today() + 5, 'Reserved', 'confirmed', 'Reserved', pg_temp.id('d3'));
select pg_temp.as_anon();
insert into _t values ('sv_two', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('sv_en') ->> 'dev'), '10.73.3.5'));
reset role;
select is(pg_temp.v('sv_two'), '{"ok": true, "state": "guest"}'::jsonb, 'two stays open at once: the key opens neither, the guest goes to the name page');
update public.calendar_events set status = 'cancelled' where uid = 'zzk-b2';
update public.calendar_events set status = 'cancelled' where uid = 'zzk-b';
select pg_temp.as_anon();
insert into _t values ('sv_can', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('sv_en') ->> 'dev'), '10.73.3.6'));
reset role;
select is(pg_temp.v('sv_can'), '{"ok": true, "state": "guest"}'::jsonb, 'a cancelled booking opens nothing');
update public.calendar_events set status = 'confirmed' where uid = 'zzk-b';
-- Block removes the key and its sessions
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sv_blk', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.v('sv_row') ->> 'id', 'block')));
reset role;
select is(pg_temp.v('sv_blk') ->> 'status', 'blocked', 'Block answers blocked');
select ok((select bool_and(status = 'removed' and scrubbed_at is not null) from public.guide_devices where proof = 'strong'), 'Block removed the key enrolled through that row');
select ok(not pg_temp.alive(pg_temp.v('sv_ck') ->> 'token'), 'and ended its sessions');
select pg_temp.as_anon();
insert into _t values ('sv_post', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('sv_en') ->> 'dev'), '10.73.3.7'));
reset role;
select is(pg_temp.v('sv_post'), '{"ok": true, "state": "guest"}'::jsonb, 'a blocked key opens nothing');

-- =============================================================================================================================================
-- 7. Guest key: the guess limit of a soft key, and the cap of six keys on a stay
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('ga2', pg_temp.nm('Gideon', 'zzkdev0003', '10.73.4.1'));
reset role;
select pg_temp.as_anon();
insert into _t values ('en_k2', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('ga2') ->> 'token'), '10.73.4.2'));
reset role;
select is(pg_temp.keys(pg_temp.v('en_k2')), 'dev,ok', 'a second soft key enrols from another token of the same stay');
-- three other names missed from address 10.73.5.1 in a day: a soft key opened from that address is shut
select pg_temp.as_anon();
select pg_temp.nm(x.n, 'zzkdev00' || x.i, '10.73.5.1') from (values ('Quentin Boddington', 11), ('Rhiannon Plimsoll', 12), ('Sebastian Caldwater', 13)) as x(n, i);
insert into _t values ('soft_trip', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_k2') ->> 'dev'), '10.73.5.1'));
insert into _t values ('soft_ok', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_k2') ->> 'dev'), '10.73.5.2'));
reset role;
select is(pg_temp.v('soft_trip'), '{"ok": true, "state": "guest"}'::jsonb, 'a soft key from an address with 3 other names missed in 24 hours opens nothing');
select is(pg_temp.v('soft_ok') ->> 'state', 'active', 'the same key from a quiet address opens');
-- six keys stand on stay a (the new key counts); a seventh is refused
insert into public.guide_devices(property_id, kind, key_hash, status, proof, name_key, session_hash, last_event_id, last_checkout, last_used_at, expires_at)
select pg_temp.dp(), 'guest', pg_temp.sh('zzfill' || g), 'active', 'soft', 'gideon halvorsen', pg_temp.sh('zzsess' || g),
       (select id from public.calendar_events where uid = 'zzk-a'), pg_temp.today() + 2, now(), now() + interval '300 days'
  from generate_series(1, 5) g;
select pg_temp.as_anon();
insert into _t values ('ga3', pg_temp.nm('Gideon', 'zzkdev0004', '10.73.4.3'));
reset role;
select pg_temp.as_anon();
insert into _t values ('en7', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('ga3') ->> 'token'), '10.73.4.4'));
reset role;
select is(pg_temp.v('en7'), '{"ok": true}'::jsonb, 'a seventh key on one stay is refused with the plain answer');
select is((select count(*)::int from public.guide_devices where kind = 'guest' and status = 'active' and last_event_id = (select id from public.calendar_events where uid = 'zzk-a')), 6, 'six keys stand on the stay');

-- =============================================================================================================================================
-- 8. Staff key
-- =============================================================================================================================================
select pg_temp.flag('staff_dev', true);
select pg_temp.as_anon();
insert into _t values ('sr_bad', pg_temp.c(format('select public.guide_staff_device_request_v1(%L, %L)', repeat('0', 64), 'Zed'), '10.73.6.1'));
insert into _t values ('sr1', pg_temp.c(format('select public.guide_staff_device_request_v1(%L, %L)', repeat('a', 64), 'Zephyrine Okafor'), '10.73.6.1'));
insert into _t values ('sr1b', pg_temp.c(format('select public.guide_staff_device_request_v1(%L, %L)', repeat('a', 64), 'Zephyrine Okafor'), '10.73.6.1'));
reset role;
select is(pg_temp.v('sr_bad'), '{"ok": true}'::jsonb, 'a request without a live staff token gets the plain answer');
select is(pg_temp.keys(pg_temp.v('sr1')), 'dev,ok', 'a live staff token gets {ok, dev}');
select is(pg_temp.v('sr1b'), '{"ok": true}'::jsonb, 'a second request from the same staff session gets nothing');
select is((select status from public.guide_devices where kind = 'staff'), 'requested', 'the row waits for approval');
select pg_temp.as_anon();
insert into _t values ('sd_wait', pg_temp.c(format('select public.guide_staff_device_v1(%L)', pg_temp.v('sr1') ->> 'dev'), '10.73.6.3'));
insert into _t values ('sd_bad', pg_temp.c(format('select public.guide_staff_device_v1(%L)', repeat('8', 64)), '10.73.6.3'));
reset role;
select is(pg_temp.v('sd_wait'), '{"ok": false, "waiting": true}'::jsonb, 'a requested key answers waiting and opens nothing');
select is(pg_temp.v('sd_bad'), '{"ok": false}'::jsonb, 'a wrong key answers plain false');
-- approve: owner or admin only
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('sa_cl', pg_temp.c(format('select public.staff_guide_device_decide_v1(%L, %L)', pg_temp.devid('staff'), 'approve')));
reset role;
select is(pg_temp.v('sa_cl') ->> 'err', '42501', 'a cleaner cannot approve a staff phone');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sa_list0', pg_temp.c('select public.staff_guide_devices_v1()'));
insert into _t values ('sa_ap', pg_temp.c(format('select public.staff_guide_device_decide_v1(%L, %L)', pg_temp.devid('staff'), 'approve')));
insert into _t values ('sa_ap2', pg_temp.c(format('select public.staff_guide_device_decide_v1(%L, %L)', pg_temp.devid('staff'), 'approve')));
reset role;
select is(pg_temp.keys(pg_temp.v('sa_list0')), 'flags,guests,staff', 'staff_guide_devices_v1 answer keys');
select is(pg_temp.v('sa_ap'), '{"ok": true, "status": "active", "already": false}'::jsonb, 'approve: answer shape');
select is(pg_temp.v('sa_ap2') ->> 'already', 'true', 'approve twice: already');
select pg_temp.as_anon();
insert into _t values ('sd1', pg_temp.c(format('select public.guide_staff_device_v1(%L)', pg_temp.v('sr1') ->> 'dev'), '10.73.6.4'));
reset role;
select is(pg_temp.keys(pg_temp.v('sd1')), 'expires_at,name,ok,token', 'an approved staff phone opens with no code: answer keys');
select is(pg_temp.v('sd1') ->> 'name', 'Zephyrine Okafor', 'it returns the picked name');
select pg_temp.as_anon();
insert into _t values ('sd1_sec', pg_temp.c(format('select public.guide_secrets_v1(%L)', pg_temp.v('sd1') ->> 'token'), '10.73.6.5'));
reset role;
select is(pg_temp.v('sd1_sec') ->> 'kind', 'staff', 'the token it gives is a staff session for guide_secrets_v1');
-- the staff code changes: the key is dead
update public.app_settings set value = to_jsonb('zz473-pin-hash-2'::text) where key = 'admin_pin_hash';
select pg_temp.as_anon();
insert into _t values ('sd_pin', pg_temp.c(format('select public.guide_staff_device_v1(%L)', pg_temp.v('sr1') ->> 'dev'), '10.73.6.6'));
reset role;
select is(pg_temp.v('sd_pin'), '{"ok": false}'::jsonb, 'a changed staff code kills the key');
update public.app_settings set value = to_jsonb('zz473-pin-hash'::text) where key = 'admin_pin_hash';
update public.guide_devices set status = 'active', scrubbed_at = null where kind = 'staff';
-- 90 days unused
update public.guide_devices set expires_at = now() - interval '1 second' where kind = 'staff';
select pg_temp.as_anon();
insert into _t values ('sd_old', pg_temp.c(format('select public.guide_staff_device_v1(%L)', pg_temp.v('sr1') ->> 'dev'), '10.73.6.7'));
reset role;
select is(pg_temp.v('sd_old'), '{"ok": false}'::jsonb, 'a key unused for 90 days is dead');
update public.guide_devices set expires_at = now() + interval '90 days', status = 'active', scrubbed_at = null where kind = 'staff';
-- Remove: the key and its 12 hour session
select pg_temp.as_anon();
insert into _t values ('sd2', pg_temp.c(format('select public.guide_staff_device_v1(%L)', pg_temp.v('sr1') ->> 'dev'), '10.73.6.8'));
reset role;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sa_rm', pg_temp.c(format('select public.staff_guide_device_decide_v1(%L, %L)', pg_temp.devid('staff'), 'remove')));
reset role;
select is(pg_temp.v('sa_rm'), '{"ok": true, "status": "removed", "already": false}'::jsonb, 'remove: answer shape');
select pg_temp.as_anon();
insert into _t values ('sd_rm', pg_temp.c(format('select public.guide_staff_device_v1(%L)', pg_temp.v('sr1') ->> 'dev'), '10.73.6.9'));
insert into _t values ('sd2_sec', pg_temp.c(format('select public.guide_secrets_v1(%L)', pg_temp.v('sd2') ->> 'token'), '10.73.6.9'));
reset role;
select is(pg_temp.v('sd_rm'), '{"ok": false}'::jsonb, 'a removed key opens nothing');
select is(pg_temp.v('sd2_sec'), '{"ok": false}'::jsonb, 'Remove ended the 12 hour staff session');
-- 13th active refused (12 active stand)
insert into public.guide_devices(property_id, kind, key_hash, status, label, pin_fp, session_hash, expires_at)
select pg_temp.dp(), 'staff', pg_temp.sh('zzstaff' || g), 'active', 'Fill ' || g, md5('zz473-pin-hash'), pg_temp.sh('zzssess' || g), now() + interval '90 days' from generate_series(1, 12) g;
insert into public.guide_devices(property_id, kind, key_hash, status, label, pin_fp, session_hash, expires_at)
values (pg_temp.dp(), 'staff', pg_temp.sh('zzstaffreq'), 'requested', 'Thirteenth', md5('zz473-pin-hash'), pg_temp.sh('zzssessreq'), now() + interval '7 days');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sa_13', pg_temp.c(format('select public.staff_guide_device_decide_v1(%L, %L)', pg_temp.devlabel('Thirteenth'), 'approve')));
reset role;
select is(pg_temp.v('sa_13'), '{"ok": false, "reason": "cap", "status": "requested"}'::jsonb, 'the 13th active staff key is refused');
-- 6th open request refused (the Thirteenth request is the first of five)
update public.guide_devices set status = 'removed' where label like 'Fill %';
insert into public.guide_devices(property_id, kind, key_hash, status, label, pin_fp, session_hash, expires_at)
select pg_temp.dp(), 'staff', pg_temp.sh('zzreq' || g), 'requested', 'Req ' || g, md5('zz473-pin-hash'), pg_temp.sh('zzrsess' || g), now() + interval '7 days' from generate_series(1, 4) g;
select pg_temp.as_anon();
insert into _t values ('sr6', pg_temp.c(format('select public.guide_staff_device_request_v1(%L, %L)', repeat('b', 64), 'Sixth'), '10.73.7.1'));
reset role;
select is(pg_temp.v('sr6'), '{"ok": true}'::jsonb, 'a sixth open request is refused with the plain answer');

-- =============================================================================================================================================
-- 9. The pass
-- =============================================================================================================================================
select pg_temp.flag('pass24', true);
select pg_temp.as_anon();
insert into _t values ('pn', pg_temp.nm('Wolfgang Strathmore', 'zzkdev0020', '10.73.8.1'));
reset role;
select is(pg_temp.v('pn') ->> 'state', 'guest', 'fixture: a name with no booking is guest');
select ok(not (pg_temp.v('pn') ? 'pass_until'), 'and carries no pass_until before a pass');
select pg_temp.as_anon();
insert into _t values ('pn_sec0', pg_temp.c(format('select public.guide_secrets_v1(%L)', pg_temp.v('pn') ->> 'pass'), '10.73.8.2'));
reset role;
select is(pg_temp.v('pn_sec0'), '{"ok": false}'::jsonb, 'secrets are refused before a pass');
insert into _t values ('pn_id', jsonb_build_object('id', pg_temp.rowid(pg_temp.v('pn') ->> 'pass')));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('pg_cl', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.v('pn_id') ->> 'id', 'pass')));
reset role;
select is(pg_temp.v('pg_cl') ->> 'err', '42501', 'a cleaner cannot give a pass');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('pg1', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.v('pn_id') ->> 'id', 'pass')));
reset role;
select is(pg_temp.keys(pg_temp.v('pg1')), 'affected,already,ok,pass_n,pass_until,status', 'pass: answer keys');
select is(pg_temp.v('pg1') ->> 'pass_n', '1', 'the first pass is pass 1');
select ok((pg_temp.v('pg1') ->> 'pass_until')::timestamptz between now() + interval '23 hours 59 minutes' and now() + interval '24 hours 1 minute', 'the pass ends 24 hours after the tap');
select is(pg_temp.col(pg_temp.v('pn') ->> 'pass', 'status'), 'pending', 'a pass is a pending row (no new status)');
select pg_temp.as_anon();
insert into _t values ('pn_ck', pg_temp.ck(pg_temp.v('pn') ->> 'pass', false));
insert into _t values ('pn_sec1', pg_temp.c(format('select public.guide_secrets_v1(%L)', pg_temp.v('pn') ->> 'pass'), '10.73.8.3'));
reset role;
select ok(pg_temp.v('pn_ck') ->> 'state' = 'guest' and (pg_temp.v('pn_ck') ->> 'pass_until') is not null, 'check: a live pass answers guest with pass_until');
select is(pg_temp.v('pn_sec1') ->> 'kind', 'pass', 'secrets: the pass reads them, kind pass');
select ok(pg_temp.v('pn_sec1') ? 'wifi_password' and pg_temp.v('pn_sec1') ? 'onground_phone', 'secrets: the pass answer has the same four values');
-- second pass, third refused
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('pg2', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.v('pn_id') ->> 'id', 'pass')));
insert into _t values ('pg3', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.v('pn_id') ->> 'id', 'pass')));
reset role;
select is(pg_temp.v('pg2') ->> 'pass_n', '2', 'a second pass is allowed');
select is(pg_temp.v('pg3') ->> 'reason', 'limit', 'a third pass is refused');
select is(pg_temp.col(pg_temp.v('pn') ->> 'pass', 'grant_n'), '2', 'and grant_n stays at 2');
-- an expired pass: secrets stop, the row stays on the list 7 days and can get its second pass
update public.guide_name_signins set grant_until = now() - interval '1 minute', first_seen_at = now() - interval '25 hours', grant_n = 1 where id = (pg_temp.v('pn_id') ->> 'id')::uuid;
select pg_temp.as_anon();
insert into _t values ('pn_sec2', pg_temp.c(format('select public.guide_secrets_v1(%L)', pg_temp.v('pn') ->> 'pass'), '10.73.8.4'));
reset role;
select is(pg_temp.v('pn_sec2'), '{"ok": false}'::jsonb, 'secrets stop when the pass ends');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('pn_list', pg_temp.c('select public.staff_guide_names_v1()'));
insert into _t values ('pg4', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.v('pn_id') ->> 'id', 'pass')));
reset role;
select ok((select bool_or((e ->> 'closed')::boolean) from jsonb_array_elements(pg_temp.v('pn_list') -> 'names') e where e ->> 'typed_name' ilike 'Wolfgang%'), 'a row closed under 7 days is on the list, marked closed');
select is(pg_temp.v('pg4') ->> 'pass_n', '2', 'a closed row can get its pass (the phone picks it up on the next call)');
select pg_temp.as_anon();
insert into _t values ('pn_ck2', pg_temp.ck(pg_temp.v('pn') ->> 'pass', false));
reset role;
select is(pg_temp.v('pn_ck2') ->> 'state', 'guest', 'the next check answers guest again with the pass live');
-- 11th live pass refused (ten other names hold a live pass; Wolfgang already holds one, so Eleventh is the 12th row but the 11th name)
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, first_seen_at, pass_hash, grant_until, grant_n)
select pg_temp.dp(), 'pending', 'none', 'Passname ' || chr(96 + g), 'passname ' || chr(96 + g), now(), pg_temp.sh('zzpass' || g), now() + interval '10 hours', 1 from generate_series(1, 10) g;
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, first_seen_at, pass_hash)
values (pg_temp.dp(), 'pending', 'none', 'Eleventh Tarn', 'eleventh tarn', now(), pg_temp.sh('zzpass11'));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('pg11', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.sgid('eleventh tarn'), 'pass')));
reset role;
select is(pg_temp.v('pg11') ->> 'reason', 'cap', 'the 11th live pass is refused');
-- Block during a pass ends it
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('pb', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.sgid('passname a'), 'block')));
reset role;
select is(pg_temp.v('pb') ->> 'status', 'blocked', 'Block on a passed name answers blocked');
select is((select status from public.guide_name_signins where name_key = 'passname a'), 'blocked', 'the row is blocked, so its pass opens nothing');
-- a booking arrives during a pass: the stay opens by itself (the check re-runs the match)
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzk-w', 'airbnb', pg_temp.today(), pg_temp.today() + 2, 'Wolfgang Strathmore', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t values ('pn_ck3', pg_temp.ck(pg_temp.v('pn') ->> 'pass', true));
reset role;
select is(pg_temp.v('pn_ck3') ->> 'state', 'active', 'a booking that arrives during a pass opens the stay by itself');
-- switch off: the pass stops and nothing new is made
select pg_temp.flag('pass24', false);
select pg_temp.as_anon();
reset role;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('pg_off', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.sgid('passname b'), 'pass')));
reset role;
select is(pg_temp.v('pg_off') ->> 'reason', 'off', 'pass24 off: no new pass is made');
select ok((select count(*) from public.guide_name_signins where grant_until is not null) >= 11, 'switch off: the rows stay');
select pg_temp.as_anon();
insert into _t values ('pn_off2', pg_temp.c(format('select public.guide_secrets_v1(%L)', pg_temp.v('pn') ->> 'pass'), '10.73.8.6'));
reset role;
select is(pg_temp.v('pn_off2'), '{"ok": false}'::jsonb, 'pass24 off: a pass reads no secrets at the next call');

-- =============================================================================================================================================
-- 10. Old callers, the list, retention and the replaced bodies
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('old_secrets', pg_temp.c(format('select public.guide_secrets_v1(%L)', repeat('0', 40)), '10.73.8.7'));
reset role;
select is(pg_temp.v('old_secrets'), '{"ok": false}'::jsonb, 'guide_secrets_v1: an unknown token still answers {ok:false}');
select is(pg_temp.keys(pg_temp.v('ga')), 'checkin_date,checkin_time,checkout_date,checkout_time,first_name,nights,ok,pass,state,token', 'guide_name_v1 (not replaced): the active answer shape is unchanged');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('lst', pg_temp.c('select public.staff_guide_names_v1()'));
reset role;
select is(pg_temp.keys(pg_temp.v('lst')), 'fuse,mode,names,requests,stays', 'staff_guide_names_v1: answer keys (requests is new)');
select ok((select bool_and(e ? 'pass_until' and e ? 'pass_n' and e ? 'closed' and e ? 'closes_at') from jsonb_array_elements(pg_temp.v('lst') -> 'names') e), 'every name carries pass_until, pass_n, closed and closes_at');
select ok(jsonb_array_length(pg_temp.v('lst') -> 'names') <= 30, 'the list holds at most 30 names');
select ok((select count(*) = 0 from public.guide_devices where kind = 'guest' and status = 'removed' and scrubbed_at is not null and (name_key is not null or guest_id is not null or label is not null)), 'retention: every scrubbed key has its name fields cleared');
select ok((select bool_and(key_hash ~ '^[a-f0-9]{64}$') from public.guide_devices), 'every key hash, scrubbed ones included, is 64 hex');
select ok(position('delete' in lower((select string_agg(prosrc, ' ') from pg_proc where proname in ('guide_device_enrol_v1', 'guide_device_open_v1', 'guide_device_forget_v1', 'guide_staff_device_request_v1',
            'guide_staff_device_v1', 'staff_guide_devices_v1', 'staff_guide_device_decide_v1', 'staff_guide_access_flag_v1', 'guide_device_end_v1', 'guide_device_scrub_v1') and pronamespace = 'public'::regnamespace))) = 0,
          'no new function body contains the word delete (retention is by UPDATE)');
select is((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.guide_session_v1(date,text,text,uuid)'::regprocedure), '5233ddc1f1233084b8c87ea60794e02f', 'guide_session_v1 is the unchanged body');
select isnt((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.guide_name_check_v1(text,boolean)'::regprocedure), '70d85736fff93035e7e55f6098927034', 'guide_name_check_v1 is no longer the old body');
select isnt((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.guide_secrets_v1(text)'::regprocedure), '01aa27865586bbdc3fd6918269448586', 'guide_secrets_v1 is no longer the V9 body');

-- =============================================================================================================================================
-- 11. Fix round 1 (audit GA-1 .. GA-11). State here: guest_dev and staff_dev on, pass24 off, name mode on.
-- =============================================================================================================================================
select pg_temp.flag('pass24', false);

-- 11.1 GA-5 / ML-13: with every switch for the pass off, the Staff list and Approve answer as 20270101 does
select pg_temp.flag('staff_dev', false);
select pg_temp.flag('guest_dev', false);
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, first_seen_at, pass_hash, addr_key, device_hash) values
  (pg_temp.dp(), 'pending', 'none', 'Barnaby Quill', 'barnaby quill', now() - interval '3 days', pg_temp.sh(repeat('d', 64)), 'zza1', 'zzd1'),
  (pg_temp.dp(), 'ended', 'none', 'Cosmo Thrupp', 'cosmo thrupp', now() - interval '3 days', pg_temp.sh(repeat('e', 64)), 'zza2', 'zzd2'),
  (pg_temp.dp(), 'pending', 'none', 'Dulcie Fairbank', 'dulcie fairbank', now() - interval '25 hours', pg_temp.sh(repeat('c', 64)), 'zza3', 'zzd3');
update public.guide_name_signins set grant_until = now() + interval '10 hours', grant_n = 1 where pass_hash = pg_temp.sh(repeat('c', 64));
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, first_seen_at, pass_hash)
select pg_temp.dp(), 'pending', 'none', 'Fillname ' || chr(96 + g), 'fillname ' || chr(96 + g), now() - (g || ' minutes')::interval, pg_temp.sh('zzfn' || g) from generate_series(1, 25) g;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('off_list', pg_temp.c('select public.staff_guide_names_v1()'));
insert into _t values ('off_ap1', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.sgid('barnaby quill'), 'approve', pg_temp.evid('zzk-a'))));
insert into _t values ('off_ap2', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.sgid('cosmo thrupp'), 'approve', pg_temp.evid('zzk-a'))));
reset role;
select is(pg_temp.keys(pg_temp.v('off_list')), 'fuse,mode,names,requests,stays', 'switches off: the list answer has the 20270101 keys plus an empty requests');
select is(jsonb_array_length(pg_temp.v('off_list') -> 'names'), 20, 'switches off: the list holds 20 names, as in 20270101');
select ok(not exists (select 1 from jsonb_array_elements(pg_temp.v('off_list') -> 'names') e where e ->> 'typed_name' in ('Barnaby Quill', 'Cosmo Thrupp', 'Dulcie Fairbank')),
          'switches off: no closed name and no name past its 24 hours (a live pass included) is listed');
select ok((select bool_and(not (e ->> 'closed')::boolean and (e ->> 'closes_at')::timestamptz = (e ->> 'first_seen_at')::timestamptz + interval '24 hours') from jsonb_array_elements(pg_temp.v('off_list') -> 'names') e),
          'switches off: every name is live and closes 24 hours after first seen');
select is(pg_temp.v('off_ap1'), '{"ok": false, "reason": "decided", "status": "ended"}'::jsonb, 'switches off: Approve on a pending row past its 24 hours answers decided/ended, as in 20270101');
select is(pg_temp.v('off_ap2'), '{"ok": false, "reason": "decided", "status": "ended"}'::jsonb, 'switches off: Approve on an ended row answers decided/ended, as in 20270101');
select is((select status from public.guide_name_signins where name_key = 'cosmo thrupp'), 'ended', 'switches off: an ended row is not reopened by Approve');
-- the 25 filler names pushed the people count past the fuse of 40 (guide_name_people_v1 counts every row first seen in 24 hours that is not matched, ended ones too; new names are not stored past it): age them
update public.guide_name_signins set first_seen_at = now() - interval '9 days' where name_key like 'fillname %';
-- GA-6: a pass still running is not ended while the switch is off
select pg_temp.as_anon();
insert into _t values ('off_ck', pg_temp.ck(repeat('c', 64), false));
reset role;
select is(pg_temp.v('off_ck'), '{"ok": true, "state": "closed"}'::jsonb, 'pass24 off: a pending row past 24 hours answers closed');
select is(pg_temp.col(repeat('c', 64), 'status'), 'pending', 'GA-6: and a row with a pass still running is not written ended');
select pg_temp.flag('pass24', true);
select pg_temp.as_anon();
insert into _t values ('on_ck', pg_temp.ck(repeat('c', 64), false));
reset role;
select ok(pg_temp.v('on_ck') ->> 'state' = 'guest' and (pg_temp.v('on_ck') ->> 'pass_until') is not null, 'GA-6: pass24 back on gives the pass back (guest with pass_until)');
select pg_temp.flag('pass24', false);
select pg_temp.flag('staff_dev', true);
select pg_temp.flag('guest_dev', true);

-- 11.2 GA-3: a soft key stores the FULL booking name, never the typed first name; two guests with one first name stay apart
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzk-p', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Prudence Wetherby', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t values ('p_n', pg_temp.nm('Prudence', 'zzkdev0030', '10.73.10.1'));
reset role;
select ok(pg_temp.v('p_n') ->> 'state' = 'active' and pg_temp.alive(pg_temp.v('p_n') ->> 'token'), 'fixture: the first name Prudence opens stay p');
select pg_temp.as_anon();
insert into _t values ('en_p', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('p_n') ->> 'token'), '10.73.10.2'));
reset role;
select is(pg_temp.keys(pg_temp.v('en_p')), 'dev,ok', 'enrol from a first-name sign-in gives a key');
select is((select name_key from public.guide_devices where key_hash = pg_temp.sh(pg_temp.v('en_p') ->> 'dev')), 'prudence wetherby', 'GA-3: the soft key holds the full booking name, not the typed first name');
select ok((select proof = 'soft' and guest_id is null from public.guide_devices where key_hash = pg_temp.sh(pg_temp.v('en_p') ->> 'dev')), 'and it is soft with no guest record');
-- a second Prudence in the house: the full-name key opens only its own stay
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzk-q', 'airbnb', pg_temp.today(), pg_temp.today() + 2, 'Prudence Quillfeather', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t values ('op_both', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_p') ->> 'dev'), '10.73.10.3'));
reset role;
select is(pg_temp.v('op_both') ->> 'checkin_date', (pg_temp.today() - 1)::text, 'GA-3: with two Prudences open, the key opens the stay of Wetherby only');
update public.calendar_events set status = 'cancelled' where uid = 'zzk-p';
select pg_temp.as_anon();
insert into _t values ('op_q', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_p') ->> 'dev'), '10.73.10.4'));
reset role;
select is(pg_temp.v('op_q'), '{"ok": true, "state": "guest"}'::jsonb, 'GA-3: with Wetherby gone, the key does not open the stay of another Prudence');
update public.calendar_events set status = 'confirmed' where uid = 'zzk-p';
update public.calendar_events set status = 'cancelled' where uid = 'zzk-q';

-- 11.3 GA-1: a key obeys the name mode and a live block for the address and name
update public.app_settings set value = '"off"'::jsonb where key = 'guide_name_mode';
select pg_temp.as_anon();
insert into _t values ('op_moff', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_p') ->> 'dev'), '10.73.10.5'));
reset role;
update public.app_settings set value = '"approve_all"'::jsonb where key = 'guide_name_mode';
select pg_temp.as_anon();
insert into _t values ('op_maa', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_p') ->> 'dev'), '10.73.10.6'));
reset role;
update public.app_settings set value = '"on"'::jsonb where key = 'guide_name_mode';
select pg_temp.as_anon();
insert into _t values ('op_mon', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_p') ->> 'dev'), '10.73.10.7'));
reset role;
select is(pg_temp.v('op_moff'), '{"ok": true, "state": "guest"}'::jsonb, 'GA-1: name mode off: a key answers guest');
select is(pg_temp.v('op_maa'), '{"ok": true, "state": "guest"}'::jsonb, 'GA-1: approve_all: a soft key answers guest (it waits like a name)');
select is(pg_temp.v('op_mon') ->> 'state', 'active', 'GA-1: mode on again: the same key opens');
insert into public.guide_name_signins(property_id, status, level, name_key, addr_key, block_until, first_seen_at, pass_hash)
values (pg_temp.dp(), 'blocked', 'none', 'prudence wetherby', md5('ip:10.73.10.9'), now() + interval '1 day', now(), pg_temp.sh('zzblock1'));
select pg_temp.as_anon();
insert into _t values ('op_blk', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_p') ->> 'dev'), '10.73.10.9'));
reset role;
select is(pg_temp.v('op_blk'), '{"ok": true, "state": "guest"}'::jsonb, 'GA-1: a live block for this address and name stops the key from that address');

-- 11.4 GA-3: a soft key of a stay with a guest record keeps the record (and obeys the mode like a soft key)
insert into public.guests(id, property_id, name) values (pg_temp.id('c2'), pg_temp.dp(), 'Ottoline Brackenridge');
insert into public.airbnb_reservations(id, property_id, confirmation_code, guest_id, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('d5'), pg_temp.dp(), 'HMZZ473S05', pg_temp.id('c2'), null, pg_temp.today() - 1, pg_temp.today() + 2);
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary, linked_reservation_id) values
  (pg_temp.dp(), 'zzk-o', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Ottoline Brackenridge', 'confirmed', 'Reserved', pg_temp.id('d5'));
select pg_temp.as_anon();
insert into _t values ('o_n', pg_temp.nm('Ottoline Brackenridge', 'zzkdev0033', '10.73.15.1'));
reset role;
select pg_temp.as_anon();
insert into _t values ('en_o', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('o_n') ->> 'token'), '10.73.15.2'));
reset role;
select ok((select proof = 'soft' and guest_id = pg_temp.id('c2') and name_key is null from public.guide_devices where key_hash = pg_temp.sh(pg_temp.v('en_o') ->> 'dev')), 'GA-3: soft key of a stay with a guest record holds the record, no name');
update public.app_settings set value = '"approve_all"'::jsonb where key = 'guide_name_mode';
select pg_temp.as_anon();
insert into _t values ('op_o_aa', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_o') ->> 'dev'), '10.73.15.3'));
reset role;
update public.app_settings set value = '"on"'::jsonb where key = 'guide_name_mode';
select pg_temp.as_anon();
insert into _t values ('op_o_on', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_o') ->> 'dev'), '10.73.15.4'));
reset role;
select is(pg_temp.v('op_o_aa'), '{"ok": true, "state": "guest"}'::jsonb, 'GA-3: a soft key with a guest record still waits in approve_all');
select is(pg_temp.v('op_o_on') ->> 'state', 'active', 'GA-3: and opens the stay of its guest record when the mode is on');

-- 11.5 GA-8: the Staff list runs the key scrub (retention does not wait for a guest to open a key)
insert into _t values ('o_dev', jsonb_build_object('id', (select id from public.guide_devices where key_hash = pg_temp.sh(pg_temp.v('en_o') ->> 'dev'))));
update public.guide_devices set expires_at = now() - interval '1 minute' where id = (pg_temp.v('o_dev') ->> 'id')::uuid;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('scrub_list', pg_temp.c('select public.staff_guide_names_v1()'));
reset role;
select ok((select scrubbed_at is not null and status = 'removed' and guest_id is null and name_key is null from public.guide_devices where id = (pg_temp.v('o_dev') ->> 'id')::uuid),
          'GA-8: staff_guide_names_v1 scrubbed the expired key');

-- 11.6 GA-7: Sign out (forget) ends the row the key was enrolled from and every session on it
select pg_temp.as_anon();
insert into _t values ('fg_p', pg_temp.c(format('select public.guide_device_forget_v1(%L)', pg_temp.v('en_p') ->> 'dev'), '10.73.10.10'));
reset role;
select ok(not pg_temp.alive(pg_temp.v('p_n') ->> 'token') and pg_temp.col(pg_temp.v('p_n') ->> 'pass', 'status') = 'ended', 'GA-7: forget ends the enrol row and its sessions');

-- 11.7 GA-9: enrol, forget and a staff request obey the address limit (count only, before any lookup)
select pg_temp.as_anon();
insert into _t values ('p2_n', pg_temp.nm('Prudence Wetherby', 'zzkdev0032', '10.73.14.1'));
reset role;
insert into public.guide_auth_attempts(client, tried_date, ok) select 'gnc:' || md5('ip:10.73.13.1'), null, false from generate_series(1, 30);
select pg_temp.as_anon();
insert into _t values ('lim_en', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('p2_n') ->> 'token'), '10.73.13.1'));
reset role;
select is(pg_temp.v('lim_en'), '{"ok": true}'::jsonb, 'GA-9: enrol from an address over its limit answers the plain ok');
select is((select count(*)::int from public.guide_devices where session_hash = pg_temp.sh(pg_temp.v('p2_n') ->> 'token')), 0, 'GA-9: and made no key');
select pg_temp.as_anon();
insert into _t values ('ok_en', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('p2_n') ->> 'token'), '10.73.14.2'));
insert into _t values ('lim_fg', pg_temp.c(format('select public.guide_device_forget_v1(%L)', pg_temp.v('ok_en') ->> 'dev'), '10.73.13.1'));
reset role;
select is(pg_temp.keys(pg_temp.v('ok_en')), 'dev,ok', 'GA-9: the same token enrols from a quiet address');
select is((select status from public.guide_devices where key_hash = pg_temp.sh(pg_temp.v('ok_en') ->> 'dev')), 'active', 'GA-9: forget from an address over its limit removes nothing');
select pg_temp.as_anon();
insert into _t values ('lim_sr', pg_temp.c(format('select public.guide_staff_device_request_v1(%L, %L)', repeat('a', 64), 'Limited Lyle'), '10.73.13.1'));
reset role;
select is(pg_temp.v('lim_sr'), '{"ok": true}'::jsonb, 'GA-9: a staff request from an address over its limit answers the plain ok');
select is((select count(*)::int from public.guide_devices where label = 'Limited Lyle'), 0, 'GA-9: and made no request');

-- 11.8 GA-2: Reopen removes the keys of the rows it reopens
insert into public.guests(id, property_id, name) values (pg_temp.id('c3'), pg_temp.dp(), 'Yarrow Pennington');
insert into public.airbnb_reservations(id, property_id, confirmation_code, guest_id, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('d6'), pg_temp.dp(), 'HMZZ473S06', pg_temp.id('c3'), null, pg_temp.today() - 1, pg_temp.today() + 2);
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary, linked_reservation_id) values
  (pg_temp.dp(), 'zzk-x', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Reserved', 'confirmed', 'Reserved', pg_temp.id('d6'));
select pg_temp.as_anon();
insert into _t values ('y_n', pg_temp.nm('Xqzv Plimpton', 'zzkdev0034', '10.73.16.1'));
reset role;
insert into _t values ('y_row', jsonb_build_object('id', pg_temp.rowid(pg_temp.v('y_n') ->> 'pass')));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('y_ap', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.v('y_row') ->> 'id', 'approve', pg_temp.evid('zzk-x'))));
reset role;
select pg_temp.as_anon();
insert into _t values ('y_ck', pg_temp.ck(pg_temp.v('y_n') ->> 'pass'));
reset role;
select pg_temp.as_anon();
insert into _t values ('y_en', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('y_ck') ->> 'token'), '10.73.16.2'));
insert into _t values ('y_op', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('y_en') ->> 'dev'), '10.73.16.3'));
reset role;
select ok(pg_temp.v('y_ap') ->> 'status' = 'approved' and pg_temp.v('y_ck') ->> 'state' = 'active' and pg_temp.keys(pg_temp.v('y_en')) = 'dev,ok' and pg_temp.v('y_op') ->> 'state' = 'active',
          'fixture: an approved name enrols a strong key and the key opens the stay');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('y_ro', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.v('y_row') ->> 'id', 'reopen')));
reset role;
select pg_temp.as_anon();
insert into _t values ('y_after', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('y_en') ->> 'dev'), '10.73.16.4'));
reset role;
select is(pg_temp.v('y_ro') ->> 'status', 'pending', 'Reopen answers pending');
select is(pg_temp.v('y_after'), '{"ok": true, "state": "guest"}'::jsonb, 'GA-2: after Reopen the key opens nothing (it does not approve itself again)');
select ok((select bool_and(status = 'removed' and scrubbed_at is not null) from public.guide_devices where proof = 'strong' and session_hash = pg_temp.sh(pg_temp.v('y_ck') ->> 'token')), 'GA-2: the key of the reopened row is removed');
select ok(not pg_temp.alive(pg_temp.v('y_op') ->> 'token') and not pg_temp.alive(pg_temp.v('y_ck') ->> 'token'), 'GA-2: and the sessions of the key and of the row end');

-- 11.9 pass24 on: GA-4 (the count is what Approve reaches), GA-10 (no ghost names), GA-11 (the 2-pass cap holds across rows)
select pg_temp.flag('pass24', true);
-- the earlier fixtures leave many live names: close them so the 30-name list shows the closed rows this section tests
update public.guide_name_signins set status = 'ended', scrubbed_at = now() where status = 'pending';
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, first_seen_at, pass_hash, addr_key, device_hash) values
  (pg_temp.dp(), 'pending', 'none', 'Winifred Oakes', 'winifred oakes', now(), pg_temp.sh('zzwin1'), 'zzaw1', 'zzdw1'),
  (pg_temp.dp(), 'pending', 'none', 'Winifred Oakes', 'winifred oakes', now() - interval '1 hour', pg_temp.sh('zzwin2'), 'zzaw2', 'zzdw2'),
  (pg_temp.dp(), 'pending', 'none', 'Winifred Oakes', 'winifred oakes', now() - interval '3 days', pg_temp.sh('zzwin3'), 'zzaw3', 'zzdw3'),
  (pg_temp.dp(), 'ended', 'none', 'Ignatius Pell', 'ignatius pell', now() - interval '3 days', pg_temp.sh('zzign1'), null, null),
  (pg_temp.dp(), 'ended', 'none', 'Jocasta Dunne', 'jocasta dunne', now() - interval '3 days', pg_temp.sh('zzjoc1'), 'zzaj1', 'zzdj1'),
  (pg_temp.dp(), 'ended', 'none', 'Hortensia Vale', 'hortensia vale', now() - interval '10 days', pg_temp.sh('zzhor1'), 'zzah1', 'zzdh1'),
  (pg_temp.dp(), 'pending', 'none', 'Hortensia Vale', 'hortensia vale', now(), pg_temp.sh(repeat('f', 64)), 'zzah2', 'zzdh2');
update public.guide_name_signins set grant_n = 2 where pass_hash = pg_temp.sh('zzhor1');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('on_list', pg_temp.c('select public.staff_guide_names_v1()'));
reset role;
select is((select (e ->> 'phones')::int from jsonb_array_elements(pg_temp.v('on_list') -> 'names') e where e ->> 'typed_name' = 'Winifred Oakes'), 3, 'GA-4: the card counts the 3 phones of Winifred, live and closed together');
select ok(not exists (select 1 from jsonb_array_elements(pg_temp.v('on_list') -> 'names') e where e ->> 'typed_name' = 'Ignatius Pell'), 'GA-10: a closed row with no address and no device is not a name on the list');
select ok((select (e ->> 'closed')::boolean from jsonb_array_elements(pg_temp.v('on_list') -> 'names') e where e ->> 'typed_name' = 'Jocasta Dunne'), 'a closed row typed from an address is listed, marked closed');
select is((select (e ->> 'pass_n')::int from jsonb_array_elements(pg_temp.v('on_list') -> 'names') e where e ->> 'typed_name' = 'Hortensia Vale'), 2, 'GA-11: pass_n counts the passes of every row of the name');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('win_ap', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.sgid('winifred oakes'), 'approve', pg_temp.evid('zzk-p'))));
insert into _t values ('hor_pass', pg_temp.c(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.rowid(repeat('f', 64)), 'pass')));
reset role;
select is((pg_temp.v('win_ap') ->> 'affected')::int, 3, 'GA-4: Approve reaches exactly the 3 phones the card showed');
select is(pg_temp.v('hor_pass') ->> 'reason', 'limit', 'GA-11: a name that already had 2 passes on an older row gets no third');
select pg_temp.flag('pass24', false);

-- =============================================================================================================================================
-- 12. Fix round 2: owner rule 2026-12-04, only names and reservations within the current date are looked at (check-out on or after Manila today minus 7 days, and every future date).
--     State here: guest_dev and staff_dev on, pass24 off, name mode on.
-- =============================================================================================================================================
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary) values
  (pg_temp.dp(), 'zzk-r8', 'airbnb', pg_temp.today() - 11, pg_temp.today() - 8, 'Zebulon Quillgrave', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzk-r7', 'airbnb', pg_temp.today() - 10, pg_temp.today() - 7, 'Ignatius Pemberton', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzk-r6', 'airbnb', pg_temp.today() - 9, pg_temp.today() - 6, 'Barnaby Thistlewick', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzk-f10', 'airbnb', pg_temp.today() + 10, pg_temp.today() + 12, 'Cordelia Fenwhistle', 'confirmed', 'Reserved');
select is(public.guide_name_classify_v1('zebulon quillgrave'), '{"open": [], "future": null, "recent": false, "near": null}'::jsonb, 'GR-1: a booking that checked out 8 days ago never matches a typed name');
select is(public.guide_name_classify_v1('ignatius pemberton') ->> 'recent', 'true', 'GR-1: a booking that checked out exactly 7 days ago still counts as recent');
select is(public.guide_name_classify_v1('barnaby thistlewick') ->> 'recent', 'true', 'GR-1: a booking that checked out 6 days ago still counts as recent');
select ok((public.guide_name_classify_v1('cordelia fenwhistle') -> 'future') is not null and public.guide_name_classify_v1('cordelia fenwhistle') -> 'open' = '[]'::jsonb, 'GR-1: a future booking still matches (future, not open)');
select pg_temp.as_anon();
insert into _t values ('r8_nm', pg_temp.nm('Zebulon Quillgrave', 'zzkdev0040', '10.73.20.1'));
insert into _t values ('none_nm', pg_temp.nm('Xanthippe Nobookingatall', 'zzkdev0041', '10.73.20.2'));
reset role;
select ok(pg_temp.v('r8_nm') ->> 'state' is distinct from 'active' and pg_temp.v('r8_nm') ->> 'state' is not distinct from pg_temp.v('none_nm') ->> 'state', 'GR-1: typing the name of an 8-day-old booking answers exactly like a name with no booking');
-- a key: a stay open now gives a key; the same booking moved to 8 days ago opens nothing
insert into public.guests(id, property_id, name) values (pg_temp.id('c4'), pg_temp.dp(), 'Leopold Ashgrove');
insert into public.airbnb_reservations(id, property_id, confirmation_code, guest_id, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('d7'), pg_temp.dp(), 'HMZZ473S07', pg_temp.id('c4'), null, pg_temp.today() - 1, pg_temp.today() + 2);
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary, linked_reservation_id) values
  (pg_temp.dp(), 'zzk-l', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Leopold Ashgrove', 'confirmed', 'Reserved', pg_temp.id('d7'));
select pg_temp.as_anon();
insert into _t values ('w_n', pg_temp.nm('Leopold Ashgrove', 'zzkdev0042', '10.73.20.3'));
reset role;
select pg_temp.as_anon();
insert into _t values ('en_w', pg_temp.c(format('select public.guide_device_enrol_v1(%L)', pg_temp.v('w_n') ->> 'token'), '10.73.20.4'));
reset role;
select ok(pg_temp.v('en_w') ->> 'ok' = 'true' and (select guest_id = pg_temp.id('c4') from public.guide_devices where key_hash = pg_temp.sh(pg_temp.v('en_w') ->> 'dev')), 'fixture: a key with the guest record of Leopold');
select pg_temp.as_anon();
insert into _t values ('w_op1', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_w') ->> 'dev'), '10.73.20.5'));
reset role;
select is(pg_temp.v('w_op1') ->> 'state', 'active', 'GR-1: the key opens the stay while it is open now');
update public.calendar_events set checkin_date = pg_temp.today() - 11, checkout_date = pg_temp.today() - 8 where uid = 'zzk-l';
select pg_temp.as_anon();
insert into _t values ('w_op2', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_w') ->> 'dev'), '10.73.20.6'));
reset role;
select is(pg_temp.v('w_op2'), '{"ok": true, "state": "guest"}'::jsonb, 'GR-1: the key never opens a booking that checked out 8 days ago');
-- a name key (no guest record) over the same old booking: the match window is the same 7 days
update public.guide_devices set guest_id = null, name_key = 'leopold ashgrove', proof = 'soft' where key_hash = pg_temp.sh(pg_temp.v('en_w') ->> 'dev');
select pg_temp.as_anon();
insert into _t values ('w_op3', pg_temp.c(format('select public.guide_device_open_v1(%L)', pg_temp.v('en_w') ->> 'dev'), '10.73.20.7'));
reset role;
select is(pg_temp.v('w_op3'), '{"ok": true, "state": "guest"}'::jsonb, 'GR-1: a name key never matches a booking that checked out 8 days ago');
-- the Staff booking-pick list keeps its own wider window (staff only; Approve refuses ended stays)
select is((select count(*)::int from public.calendar_events where uid = 'zzk-l' and checkout_date >= pg_temp.today() - 120), 1, 'GR-1: the Staff pick list window (120 days) is unchanged');
select pg_temp.flag('pass24', false);

select * from finish();
rollback;
