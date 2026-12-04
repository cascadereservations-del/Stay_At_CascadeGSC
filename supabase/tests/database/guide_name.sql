-- Release guide_name_20270101 (guest guide: sign in by name, D-471 and amendment A1): guide_name_v1, guide_name_check_v1, the three staff functions, the replaced guide_token_thread_v1,
-- guide_thread_v1 and guide_send_v1, the push trigger, the table, the helpers.
-- Synthetic fixtures only (uuids e4710000-..., invented names, addresses 10.x.x.x, devices "zzdev..."); everything rolls back. The house is the default property (the functions are single property).
-- Fixture rows and direct reads run as the owner role; the RPC calls run as anon / authenticated / service_role. Needs guide v8, v9, the guide code release and the stay chains applied first.
-- A rehearsal copy that holds real stays could add a stay that matches an invented name here: the names are chosen so that no real guest is likely to share them; run it on an empty or CI database first.
begin;
select plan(436);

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
create function pg_temp.as_service() returns void language sql as $$ select set_config('role', 'service_role', true) $$;
grant execute on function pg_temp.as_service() to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.try(text) to public;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e4710000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.id(text) to public;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date $$;
grant execute on function pg_temp.today() to public;
create function pg_temp.dp() returns uuid language sql immutable as $$ select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid $$;
grant execute on function pg_temp.dp() to public;
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;

-- one guest call as the current role from address p_ip (null: no header) and device p_dev
create function pg_temp.g(p_name text, p_dev text, p_ip text default '10.47.0.1') returns jsonb language plpgsql as $f$
begin
  perform set_config('request.headers', case when p_ip is null then '{}' else json_build_object('cf-connecting-ip', p_ip)::text end, true);
  return coalesce(public.guide_name_v1(p_name, p_dev), 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.g(text, text, text) to public;
create function pg_temp.ck(p_pass text) returns jsonb language plpgsql as $f$
begin
  return coalesce(public.guide_name_check_v1(p_pass), 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.ck(text) to public;
create function pg_temp.ckn(p_pass text, p_need boolean) returns jsonb language plpgsql security definer as $f$
begin return coalesce(public.guide_name_check_v1(p_pass, p_need), 'null'::jsonb); exception when others then return jsonb_build_object('err', sqlstate, 'msg', sqlerrm); end $f$;
-- owner-level read (the table has no client grant): one value as jsonb
create function pg_temp.q(p text) returns jsonb language plpgsql security definer as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
end $f$;
grant execute on function pg_temp.q(text) to public;
create function pg_temp.v(k text) returns jsonb language sql stable as $$ select v from _t where _t.k = $1 $$;
grant execute on function pg_temp.v(text) to public;
create function pg_temp.keys(j jsonb) returns text language sql immutable as $$ select string_agg(k, ',' order by k) from jsonb_object_keys(j) k $$;
grant execute on function pg_temp.keys(jsonb) to public;
create function pg_temp.ev(p_uid text) returns uuid language sql stable security definer as $$ select id from public.calendar_events where uid = p_uid and property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' $$;
grant execute on function pg_temp.ev(text) to public;
-- the row a pass belongs to, one column
create function pg_temp.col(p_pass text, p_col text) returns text language plpgsql security definer as $f$
declare r text;
begin
  execute format('select %I::text from public.guide_name_signins where pass_hash = encode(extensions.digest(%L, ''sha256''), ''hex'')', p_col, p_pass) into r;
  return r;
end $f$;
grant execute on function pg_temp.col(text, text) to public;
-- is the session token alive (the owner-only helper every name token goes through)
create function pg_temp.alive(p_tok text) returns boolean language sql security definer as $$ select public.guide_token_thread_v1(p_tok) is not null $$;
grant execute on function pg_temp.alive(text) to public;
create function pg_temp.hex64(p text) returns boolean language sql immutable as $$ select p ~ '^[a-f0-9]{64}$' $$;
grant execute on function pg_temp.hex64(text) to public;

-- =============================================================================================================================================
-- Fixtures: staff 01 owner, 03 cleaner (no manage_guest_inbox), 04 outsider. Stays at the default house (today = Manila today):
--   a  Zorro Quimby        today-1 .. today+2   in house
--   b  Yvette Zanzibar     today+3 .. today+5   window opens today
--   c  Xander Vandermeer Quill  today+10 .. +12 recognised, opens nothing yet
--   c2 Quincy Abernathy    today+15 .. +17      approve before the window
--   d  Wilma Fenwick       today-8 .. today-5   ended within 14 days
--   e1/e2 Ursula Pembroke  two stays in the window
--   f  Tobias Nightingale  today .. today+3     cancel and move
--   g  Odette Marlowe      today .. today+3     approve and block
--   h1/h2 Nell Ashgrove    two back-to-back stays of one guest (a chain)
--   i  Paolo Quenby        today-1 .. today+4   six guests on one address
--   j  Rufus Delacroix     today .. today+5     tripwire
--   k  Sylvie Okonkwo      today .. today+3     another open stay
-- =============================================================================================================================================
insert into auth.users(id, email) values (pg_temp.id('01'), 'zz471-owner@example.com'), (pg_temp.id('03'), 'zz471-cleaner@example.com'), (pg_temp.id('04'), 'zz471-outsider@example.com');
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('03'), 'cleaner');
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('03'), pg_temp.dp());
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary) values
  (pg_temp.dp(), 'zzn-a', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Zorro Quimby', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-b', 'airbnb', pg_temp.today() + 3, pg_temp.today() + 5, 'Yvette Zanzibar', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-c', 'airbnb', pg_temp.today() + 10, pg_temp.today() + 12, 'Xander Vandermeer Quill', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-c2', 'airbnb', pg_temp.today() + 15, pg_temp.today() + 17, 'Quincy Abernathy', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-d', 'airbnb', pg_temp.today() - 8, pg_temp.today() - 5, 'Wilma Fenwick', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-e1', 'airbnb', pg_temp.today(), pg_temp.today() + 2, 'Ursula Pembroke', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-e2', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 3, 'Ursula Pembroke', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-f', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Tobias Nightingale', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-g', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Odette Marlowe', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-h1', 'airbnb', pg_temp.today() - 3, pg_temp.today() - 1, 'Nell Ashgrove', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-h2', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Nell Ashgrove', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-i', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 4, 'Paolo Quenby', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-j', 'airbnb', pg_temp.today(), pg_temp.today() + 5, 'Rufus Delacroix', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-k', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Sylvie Okonkwo', 'confirmed', 'Reserved');

-- =============================================================================================================================================
-- 1. The name rules: 61 cases of guide_name_rate_v1 (2 = clear, 1 = near, 0 = none)
-- =============================================================================================================================================
select ok(public.guide_name_rate_v1(t, n) = e, 'rate ' || e || ': "' || t || '" vs "' || n || '"')
  from (values
    ('Zorro Quimby', 'Zorro Quimby', 2), ('zorro', 'Zorro Quimby', 2), ('ZORRO QUIMBY', 'Zorro Quimby', 2), ('Quimby Zorro', 'Zorro Quimby', 2),
    ('Quimby', 'Zorro Quimby', 1), ('Zorro Q', 'Zorro Quimby', 1), ('Zoro', 'Zorro Quimby', 2), ('Zorrow', 'Zorro Quimby', 1), ('Zor', 'Zorro Quimby', 1),
    ('Zo', 'Zorro Quimby', 0), ('Mike Tyson', 'Zorro Quimby', 0), ('Guest', 'Zorro Quimby', 0), ('Zorro Guest', 'Zorro Quimby', 1),
    ('Zorro Quimby Jr', 'Zorro Quimby', 2), ('Mr Zorro', 'Zorro Quimby', 2), ('Zorro-Quimby', 'Zorro Quimby', 2), (U&'Z\00F3rro Quimby', 'Zorro Quimby', 2),
    ('Zorro123', 'Zorro Quimby', 2), ('Zorro Quimbyx', 'Zorro Quimby', 1), ('Quimbyx', 'Zorro Quimby', 1), ('Zorroquimby', 'Zorro Quimby', 2),
    ('Zorro Quimby Quimby', 'Zorro Quimby', 2), ('', 'Zorro Quimby', 0), ('   ', 'Zorro Quimby', 0),
    ('Michael', 'Michael Dunmore', 2), ('Mike', 'Michael Dunmore', 1), ('Mich', 'Michael Dunmore', 1), ('Michael Smith', 'Michael Dunmore', 1),
    ('Dunmore', 'Michael Dunmore', 1), ('Michel', 'Michael Dunmore', 1), ('Micheal', 'Michael Dunmore', 1),
    ('Xander', 'Xander Vandermeer Quill', 2), ('Xander Quill', 'Xander Vandermeer Quill', 2), ('Vandermeer', 'Xander Vandermeer Quill', 1),
    ('Quill', 'Xander Vandermeer Quill', 1), ('Vandermeer Quill', 'Xander Vandermeer Quill', 1), ('XanderVandermeer', 'Xander Vandermeer Quill', 2),
    ('Xander Vandermeer Quill', 'Xander Vandermeer Quill', 2), ('Xan', 'Xander Vandermeer Quill', 1), ('Xanderr', 'Xander Vandermeer Quill', 2),
    ('Quill Xander', 'Xander Vandermeer Quill', 2),
    ('Maryann', 'Mary Ann Zephyr', 2), ('Mary Ann', 'Mary Ann Zephyr', 2), ('Ann', 'Mary Ann Zephyr', 1), ('Ann Zephyr', 'Mary Ann Zephyr', 1),
    ('Jhon', 'John Reeve', 2), ('Cristine', 'Christine Vale', 2), ('Ma Santos', 'Maria Santos', 2), ('Maria Santos', 'Ma Santos', 2),
    ('Guest', 'Reserved Guest', 0), ('Reserved', 'Reserved', 0), ('Zorro', 'Guest', 0), ('Test', 'Test User', 0), ('Admin', 'Admin', 0), ('Smith', 'Guest Smith', 0),
    ('Tony', 'Anthony Wells', 1), ('Jen', 'Jennifer Hale', 1), ('Bong', 'Ramon Cruz', 1), ('Zorro', 'Ramon Cruz', 0),
    ('JM', 'Juan Miguel Zephyr', 1), ('JZ', 'Juan Miguel Zephyr', 0),
    ('Mara', 'Maria Santos', 0), ('Mari', 'Maria Santos', 1)
  ) as x(t, n, e);

-- =============================================================================================================================================
-- 2. Grants, RLS, answers, the table
-- =============================================================================================================================================
select ok((select relrowsecurity from pg_class where oid = 'public.guide_name_signins'::regclass), 'guide_name_signins has RLS on');
select ok(not exists (select 1 from pg_policy where polrelid = 'public.guide_name_signins'::regclass), 'guide_name_signins has no policy');
select ok(not (has_table_privilege('anon', 'public.guide_name_signins', 'select') or has_table_privilege('authenticated', 'public.guide_name_signins', 'select')
               or has_table_privilege('service_role', 'public.guide_name_signins', 'select') or has_table_privilege('anon', 'public.guide_name_signins', 'insert')
               or has_table_privilege('authenticated', 'public.guide_name_signins', 'update') or has_table_privilege('service_role', 'public.guide_name_signins', 'delete')),
          'no client role has a table grant on guide_name_signins');
select ok((select bool_and(has_function_privilege('anon', f, 'execute') and has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.guide_name_v1(text,text)', 'public.guide_name_check_v1(text,boolean)', 'public.guide_thread_v1(text,timestamptz)', 'public.guide_send_v1(text,text,text)']) f),
          'guest functions: anon and authenticated may run them, service_role may not');
select ok((select bool_and(not has_function_privilege('anon', f, 'execute') and has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_guide_names_v1(uuid)', 'public.staff_guide_name_decide_v1(uuid,text,uuid)', 'public.staff_guide_name_mode_v1(text)']) f),
          'staff functions: authenticated only');
select ok((select bool_and(not has_function_privilege('anon', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.guide_token_thread_v1(text)', 'public.guide_name_words_v1(text)', 'public.guide_name_sound_v1(text)', 'public.guide_name_edit1_v1(text,text)',
               'public.guide_name_filler_v1(text[])', 'public.guide_name_fold_v1(text)', 'public.guide_name_rate_v1(text,text)', 'public.guide_name_chain_v1(uuid)', 'public.guide_name_classify_v1(text)',
               'public.guide_name_keys_v1(jsonb)', 'public.guide_name_mint_v1(uuid,uuid,date,date,text,text,text)', 'public.guide_name_mode_v1()', 'public.guide_name_people_v1()', 'public.guide_name_devices_v1(uuid,text,uuid)', 'public.guide_name_signins_push_trg()']) f),
          'internal functions: no client role can run them');
select ok((select bool_and(p.prosecdef and exists (select 1 from unnest(p.proconfig) c where c = 'search_path=""'))
             from pg_proc p where p.oid in ('public.guide_name_v1(text,text)'::regprocedure, 'public.guide_name_check_v1(text,boolean)'::regprocedure, 'public.staff_guide_names_v1(uuid)'::regprocedure,
               'public.staff_guide_name_decide_v1(uuid,text,uuid)'::regprocedure, 'public.staff_guide_name_mode_v1(text)'::regprocedure, 'public.guide_token_thread_v1(text)'::regprocedure)),
          'the functions that read the table are SECURITY DEFINER with an empty search_path');
select ok((select prosrc like '%name_signin_id%' from pg_proc where oid = 'public.guide_token_thread_v1(text)'::regprocedure)
          and (select prosrc like '%s.via is not null%' from pg_proc where oid = 'public.guide_thread_v1(text,timestamptz)'::regprocedure)
          and (select prosrc like '%s.via is not null%' from pg_proc where oid = 'public.guide_send_v1(text,text,text)'::regprocedure),
          'the three replaced functions carry the new text (guards passed, bodies changed)');
select ok((select value #>> '{}' = 'on' from public.app_settings where key = 'guide_name_mode'), 'the mode starts as on');
select ok((select count(*) = 2 from information_schema.columns where table_schema = 'public' and table_name = 'guide_sessions' and column_name in ('via', 'name_signin_id')),
          'guide_sessions has via and name_signin_id');

-- =============================================================================================================================================
-- 3. A clear match: Zorro (stay a), phone 1
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('z1', pg_temp.g('Zorro', 'zzdev00001', '10.47.1.1'));
reset role;
select ok(pg_temp.v('z1') ->> 'ok' = 'true' and pg_temp.v('z1') ->> 'state' = 'active', 'a clear first name opens: state active');
select is(pg_temp.keys(pg_temp.v('z1')), 'checkin_date,checkin_time,checkout_date,checkout_time,first_name,nights,ok,pass,state,token', 'active answer: exactly the contract keys');
select ok(pg_temp.hex64(pg_temp.v('z1') ->> 'token') and pg_temp.hex64(pg_temp.v('z1') ->> 'pass'), 'token and pass are 64 hex');
select is(pg_temp.v('z1') ->> 'first_name', 'Zorro', 'first name is the booking''s, not the typed text');
select is((pg_temp.v('z1') ->> 'checkin_date')::date, pg_temp.today() - 1, 'check-in date of the stay');
select is((pg_temp.v('z1') ->> 'checkout_date')::date, pg_temp.today() + 2, 'check-out date of the stay');
select is((pg_temp.v('z1') ->> 'nights')::int, 3, 'nights of the stay');
select ok(pg_temp.alive(pg_temp.v('z1') ->> 'token'), 'the name token is live for secrets and track (guide_token_thread_v1 accepts it)');
select ok(not (pg_temp.v('z1')::text like '%Quimby%') and not (pg_temp.v('z1')::text like '%quimby%'), 'no last name anywhere in the answer');

select pg_temp.as_anon();
insert into _t values ('z1_thread', pg_temp.try(format('select public.guide_thread_v1(%L)', pg_temp.v('z1') ->> 'token')));
insert into _t values ('z1_send', pg_temp.try(format('select public.guide_send_v1(%L, %L, %L)', pg_temp.v('z1') ->> 'token', 'hello', 'zz471-msg-0001')));
reset role;
select is(pg_temp.v('z1_thread'), '{"ok": false, "reason": "session"}'::jsonb, 'guide_thread_v1 refuses a name token');
select is(pg_temp.v('z1_send'), '{"ok": false, "reason": "session"}'::jsonb, 'guide_send_v1 refuses a name token');
-- a date token on the same stay still works for messages
insert into public.guide_sessions(token_hash, thread_id, expires_at)
select encode(extensions.digest('zz471-date-token-0000000000000000000000', 'sha256'), 'hex'), t.id, now() + interval '1 day' from public.guide_threads t where t.calendar_event_id = pg_temp.ev('zzn-a');
select pg_temp.as_anon();
insert into _t values ('d_thread', pg_temp.try(format('select public.guide_thread_v1(%L)', 'zz471-date-token-0000000000000000000000')));
insert into _t values ('d_send', pg_temp.try(format('select public.guide_send_v1(%L, %L, %L)', 'zz471-date-token-0000000000000000000000', 'hello', 'zz471-msg-0002')));
reset role;
select ok(pg_temp.v('d_thread') ->> 'ok' = 'true' and pg_temp.v('d_send') ->> 'ok' = 'true', 'a date or code token still reads and writes messages');
select ok(pg_temp.alive('zz471-date-token-0000000000000000000000'), 'a date token has via null and stays live');

-- the pass opens the same stay on a second look, without a second token while one is live
select pg_temp.as_anon();
insert into _t values ('z1_ck', pg_temp.ck(pg_temp.v('z1') ->> 'pass'));
reset role;
select is(pg_temp.keys(pg_temp.v('z1_ck')), 'checkin_date,checkin_time,checkout_date,checkout_time,first_name,nights,ok,state,token', 'check answer: exactly the contract keys');
select ok(pg_temp.v('z1_ck') ->> 'state' = 'active' and pg_temp.v('z1_ck') -> 'token' = 'null'::jsonb, 'check on a live session: active, token null (the page already holds it)');
select is(pg_temp.col(pg_temp.v('z1') ->> 'pass', 'status'), 'matched', 'the row is matched');
select is(pg_temp.col(pg_temp.v('z1') ->> 'pass', 'typed_name'), null, 'a clear match stores no typed name');
select is(pg_temp.ck(repeat('0', 64)), '{"ok": true, "state": "guest"}'::jsonb, 'an unknown pass is guest');
select is(pg_temp.ck('not-a-pass'), '{"ok": true, "state": "guest"}'::jsonb, 'a malformed pass is guest');
select is(pg_temp.ck(null), '{"ok": true, "state": "guest"}'::jsonb, 'a null pass is guest');

-- the same name again from the same phone is free (no second cap row)
select pg_temp.as_anon();
insert into _t values ('z1b', pg_temp.g('zorro', 'zzdev00001', '10.47.1.1'));
reset role;
select ok(pg_temp.v('z1b') ->> 'state' = 'active', 'the same name again opens again');
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client like 'gna:%'$$), '1'::jsonb, 'the same name again wrote no second address row');
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client like 'gnd:%'$$), '1'::jsonb, 'the same name again wrote no second device row');
select ok(pg_temp.col(pg_temp.v('z1') ->> 'pass', 'id') is null and pg_temp.col(pg_temp.v('z1b') ->> 'pass', 'status') = 'matched', 'a retype by the same phone takes a new pass on its matched row and the old pass is replaced (A4.7)');

-- =============================================================================================================================================
-- 4. Near names, none, and the alert row
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('n1', pg_temp.g('Zorro Q', 'zzdev00002', '10.47.2.2'));
insert into _t values ('n2', pg_temp.g('Quimby', 'zzdev00003', '10.47.3.3'));
insert into _t values ('n3', pg_temp.g('Bbb Ccc', 'zzdev00004', '10.47.4.4'));
reset role;
select is(pg_temp.keys(pg_temp.v('n1')), 'ok,pass,state', 'guest answer: exactly ok, pass, state');
select is(pg_temp.v('n1') ->> 'state', 'guest', 'a near name does not open');
select is(pg_temp.col(pg_temp.v('n1') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('n1') ->> 'pass', 'level'), 'pending/near', 'a near name: pending row, level near');
select is(pg_temp.col(pg_temp.v('n1') ->> 'pass', 'typed_name'), 'Zorro Q', 'the typed text is kept only for a non-clear row');
select is(pg_temp.col(pg_temp.v('n1') ->> 'pass', 'calendar_event_id')::uuid, pg_temp.ev('zzn-a'), 'the booking is already picked for a near name');
select is(pg_temp.col(pg_temp.v('n2') ->> 'pass', 'level'), 'near', 'surname alone is near');
select is(pg_temp.col(pg_temp.v('n3') ->> 'pass', 'level'), 'none', 'a name that looks like nothing: level none');
select is(pg_temp.col(pg_temp.v('n3') ->> 'pass', 'calendar_event_id'), null, 'level none has no booking picked');
select ok(pg_temp.col(pg_temp.v('n1') ->> 'pass', 'first_seen_at')::timestamptz + interval '24 hours' > now(), 'the 24 hour pass starts at the first look');

-- 4 letter one-edit pairs are not near: Zoro/Zorro is a sound-alike, 'Zorp' vs 'Zorro' is neither
select pg_temp.as_anon();
insert into _t values ('n4', pg_temp.g('Zorp', 'zzdev00005', '10.47.5.5'));
reset role;
select is(pg_temp.col(pg_temp.v('n4') ->> 'pass', 'level'), 'none', 'a 4 letter one-edit slip is not near (needs 5 or more letters)');

-- two stays in the window with the same name: level two, no booking picked, never opens alone
select pg_temp.as_anon();
insert into _t values ('u1', pg_temp.g('Ursula', 'zzdev00006', '10.47.6.6'));
reset role;
select is(pg_temp.v('u1') ->> 'state', 'guest', 'a name on two open stays opens nothing');
select is(pg_temp.col(pg_temp.v('u1') ->> 'pass', 'level') || '/' || pg_temp.col(pg_temp.v('u1') ->> 'pass', 'status'), 'two/pending', 'level two, pending');

-- recognised but more than 3 days away: a matched row, no token; ended within 14 days: guest, nothing stored
select pg_temp.as_anon();
insert into _t values ('x1', pg_temp.g('Xander', 'zzdev00007', '10.47.7.7'));
insert into _t values ('w1', pg_temp.g('Wilma', 'zzdev00008', '10.47.8.8'));
reset role;
select is(pg_temp.v('x1') ->> 'state', 'guest', 'a stay more than 3 days away opens nothing');
select is(pg_temp.col(pg_temp.v('x1') ->> 'pass', 'status'), 'matched', 'recognised for a later stay: matched row');
select is(pg_temp.col(pg_temp.v('w1') ->> 'pass', 'status'), null, 'a stay that ended within 14 days stores nothing');
select is(pg_temp.q($$select count(*) from public.guide_sessions where via is not null$$), '2'::jsonb, 'so far exactly two name sessions exist (phone 1 twice)');

-- =============================================================================================================================================
-- 5. Amendment A1: filler words
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('f1', pg_temp.g('Guest', 'zzdev00009', '10.47.9.1'));
insert into _t values ('f2', pg_temp.g('Test', 'zzdev00010', '10.47.9.2'));
insert into _t values ('f3', pg_temp.g('Admin', 'zzdev00011', '10.47.9.3'));
reset role;
select is(pg_temp.v('f1') ->> 'state' || '/' || pg_temp.col(pg_temp.v('f1') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('f1') ->> 'pass', 'level'), 'guest/pending/none', '"guest": pending row, level none');
select is(pg_temp.v('f2') ->> 'state' || '/' || pg_temp.col(pg_temp.v('f2') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('f2') ->> 'pass', 'level'), 'guest/pending/none', '"test": pending row, level none');
select is(pg_temp.col(pg_temp.v('f3') ->> 'pass', 'level'), 'none', '"admin": level none');
select is(pg_temp.col(pg_temp.v('f1') ->> 'pass', 'calendar_event_id'), null, 'a filler name never picks a booking');
select ok(pg_temp.col(pg_temp.v('f1') ->> 'pass', 'first_seen_at')::timestamptz + interval '24 hours' > now(), 'a filler name gets the 24 hour pass');
select ok(pg_temp.ck(pg_temp.v('f1') ->> 'pass') = '{"ok": true, "state": "guest"}'::jsonb, 'the pass check for a filler name is guest');
-- a booking that really is called Guest or Test never matches a typed filler either
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-filler', 'airbnb', pg_temp.today(), pg_temp.today() + 1, 'Test Booking', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t values ('f4', pg_temp.g('Test Booking', 'zzdev00012', '10.47.9.4'));
reset role;
select ok(pg_temp.col(pg_temp.v('f4') ->> 'pass', 'status') = 'pending' and pg_temp.v('f4') ->> 'state' = 'guest', 'a typed name that is a filler word plus a placeholder booking never opens it');
-- under 2 letters, a booking code, caps, mode off: no row at all
select pg_temp.as_anon();
insert into _t values ('s1', pg_temp.g('A', 'zzdev00013', '10.47.9.5'));
insert into _t values ('s2', pg_temp.g('HM12345678', 'zzdev00013', '10.47.9.5'));
insert into _t values ('s3', pg_temp.g(null, 'zzdev00013', '10.47.9.5'));
insert into _t values ('s4', pg_temp.g('1234', 'zzdev00013', '10.47.9.5'));
reset role;
select ok(pg_temp.v('s1') ->> 'state' = 'guest' and pg_temp.v('s2') ->> 'state' = 'guest' and pg_temp.v('s3') ->> 'state' = 'guest' and pg_temp.v('s4') ->> 'state' = 'guest', 'under 2 letters, a booking code and a null name answer guest');
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client like '%' || md5('ip:10.47.9.5') || '%'$$), '0'::jsonb, 'those calls wrote no cap row');
select ok(pg_temp.hex64(pg_temp.v('s1') ->> 'pass'), 'a pass is still returned (random, unknown to the server)');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where pass_hash = encode(extensions.digest('$$ || (pg_temp.v('s1') ->> 'pass') || $$', 'sha256'), 'hex')$$), '0'::jsonb, 'and no row holds it');

-- approve a filler name against a stay: that row only, and the filler never becomes a name source
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('ap_f1', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.col(pg_temp.v('f1') ->> 'pass', 'id'), 'approve', pg_temp.ev('zzn-g'))));
reset role;
select pg_temp.as_anon();
insert into _t values ('f1b', pg_temp.g('Guest', 'zzdev00014', '10.47.9.6'));
reset role;
select ok(pg_temp.v('ap_f1') ->> 'ok' = 'true' and pg_temp.v('ap_f1') ->> 'status' = 'approved' and (pg_temp.v('ap_f1') ->> 'affected')::int = 1, 'approve of a filler row acts on that row only');
select is(pg_temp.col(pg_temp.v('f1') ->> 'pass', 'status'), 'approved', 'the approved filler row is approved');
select is(pg_temp.v('f1b') ->> 'state' || '/' || pg_temp.col(pg_temp.v('f1b') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('f1b') ->> 'pass', 'level'), 'guest/pending/none', 'after the approve, "guest" from another phone is still pending level none (never a name source)');
select is(pg_temp.col(pg_temp.v('f1b') ->> 'pass', 'calendar_event_id'), null, 'and still picks no booking');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where name_key = 'guest' and status = 'pending'$$), '1'::jsonb, 'the approve left no other "guest" row changed');
select pg_temp.as_anon();
insert into _t values ('f1_ck', pg_temp.ck(pg_temp.v('f1') ->> 'pass'));
reset role;
select is(pg_temp.v('f1_ck') ->> 'state', 'active', 'the approved filler phone is let in for the stay it was approved for');
-- the filler approve did not make "guest" match any stay for another phone, even the stay it was approved on
select is(pg_temp.q($$select public.guide_name_classify_v1('guest')$$) -> 'open', '[]'::jsonb, 'classify never returns a stay for a filler name');

-- =============================================================================================================================================
-- 6. Mode: off, approve_all, on
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('m_off', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'off')));
reset role;
select pg_temp.as_anon();
insert into _t values ('mo1', pg_temp.g('Sylvie', 'zzdev00015', '10.47.10.1'));
insert into _t values ('mo2', pg_temp.g('Zzz Nothing', 'zzdev00015', '10.47.10.1'));
reset role;
select is(pg_temp.v('m_off'), '{"ok": true, "mode": "off", "previous": "on"}'::jsonb, 'the mode switch answers mode and previous');
select ok(pg_temp.v('mo1') ->> 'state' = 'guest' and pg_temp.v('mo2') ->> 'state' = 'guest', 'mode off: even a clear name answers guest');
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client like 'gna:' || md5('ip:10.47.10.1') || '%' or client = 'gnc:' || md5('ip:10.47.10.1')$$), '0'::jsonb, 'mode off writes no cap row and no 30-call row');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where first_seen_at > now() - interval '1 minute' and name_key in ('sylvie', 'zzz nothing')$$), '0'::jsonb, 'mode off: no row, no alert');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('m_all', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'approve_all')));
reset role;
select pg_temp.as_anon();
insert into _t values ('ma1', pg_temp.g('Sylvie', 'zzdev00016', '10.47.10.2'));
reset role;
select is(pg_temp.v('ma1') ->> 'state' || '/' || pg_temp.col(pg_temp.v('ma1') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('ma1') ->> 'pass', 'level'), 'guest/pending/clear', 'approve_all: a clear match waits for a tap (pending, level clear)');
select pg_temp.as_anon();
insert into _t values ('ma1_ck', pg_temp.ck(pg_temp.v('ma1') ->> 'pass'));
reset role;
select is(pg_temp.v('ma1_ck') ->> 'state', 'guest', 'approve_all: the pass check does not open it by itself');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('ma1_ap', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.col(pg_temp.v('ma1') ->> 'pass', 'id'), 'approve')));
insert into _t values ('m_on', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'on')));
reset role;
select pg_temp.as_anon();
insert into _t values ('ma1_ck2', pg_temp.ck(pg_temp.v('ma1') ->> 'pass'));
reset role;
select ok(pg_temp.v('ma1_ap') ->> 'status' = 'approved' and pg_temp.v('ma1_ck2') ->> 'state' = 'active' and pg_temp.hex64(pg_temp.v('ma1_ck2') ->> 'token'), 'approve_all: after the tap the next check opens with a token');
select is(pg_temp.v('m_on') ->> 'previous', 'approve_all', 'the mode switch back to on reports the previous mode');

-- =============================================================================================================================================
-- 7. Caps run before the match
-- =============================================================================================================================================
-- a device may try 3 different names; the 4th is not checked even when right
select pg_temp.as_anon();
insert into _t values ('c1', pg_temp.g('Bbb Ccc', 'zzcap0001', '10.47.20.1'));
insert into _t values ('c2', pg_temp.g('Ddd Eee', 'zzcap0001', '10.47.20.2'));
insert into _t values ('c3', pg_temp.g('Fff Ggg', 'zzcap0001', '10.47.20.3'));
insert into _t values ('c4', pg_temp.g('Sylvie', 'zzcap0001', '10.47.20.4'));
insert into _t values ('c5', pg_temp.g('Bbb Ccc', 'zzcap0001', '10.47.20.1'));
reset role;
select is(pg_temp.v('c4') ->> 'state', 'guest', 'the 4th name of a device is not checked even when right');
select is(pg_temp.col(pg_temp.v('c4') ->> 'pass', 'id'), null, 'and stores no row');
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client like 'gnd:' || md5('zzcap0001') || ':%'$$), '3'::jsonb, 'the device holds exactly 3 name rows');
select is(pg_temp.col(pg_temp.v('c5') ->> 'pass', 'status'), 'pending', 'a name the device already tried from the same address is free (not a fourth name)');
-- an address may try 8 different names; the 9th is not checked even when right
select pg_temp.as_anon();
insert into _t select 'a' || g, pg_temp.g('Nam' || chr(96 + g) || ' Unknown', 'zzadr000' || g, '10.47.30.1') from generate_series(1, 8) g;
insert into _t values ('a9', pg_temp.g('Sylvie', 'zzadr0009', '10.47.30.1'));
reset role;
select is(pg_temp.q($$select count(*) from public.guide_name_signins where addr_key = md5('ip:10.47.30.1')$$), '8'::jsonb, 'an address stores 8 names');
select is(pg_temp.v('a9') ->> 'state', 'guest', 'the 9th name of an address is not checked even when right');
select is(pg_temp.col(pg_temp.v('a9') ->> 'pass', 'id'), null, 'and stores no row');
-- 30 calls in 15 minutes: slow_down
insert into public.guide_auth_attempts(client, tried_date, ok) select 'gnc:' || md5('ip:10.47.40.1'), null, false from generate_series(1, 30);
select pg_temp.as_anon();
insert into _t values ('sd', pg_temp.g('Sylvie', 'zzdev00020', '10.47.40.1'));
insert into _t values ('sd_ok', pg_temp.g('Sylvie', 'zzdev00021', '10.47.40.2'));
reset role;
select is(pg_temp.v('sd'), '{"ok": false, "outcome": "slow_down"}'::jsonb, '30 calls in 15 minutes from one address: slow_down');
select is(pg_temp.v('sd_ok') ->> 'state', 'active', 'another address is not slowed');
-- an address with no header falls back to the device
select pg_temp.as_anon();
insert into _t values ('nohdr', pg_temp.g('Sylvie', 'zzdev00022', null));
reset role;
select is(pg_temp.v('nohdr') ->> 'state', 'active', 'a call with no address header is keyed on the device and still works');

-- =============================================================================================================================================
-- 8. Tripwire and the stay cap
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('t1', pg_temp.g('Bbb Ccc', 'zztrip001', '10.47.50.1'));
insert into _t values ('t2', pg_temp.g('Ddd Eee', 'zztrip001', '10.47.50.1'));
insert into _t values ('t3', pg_temp.g('Rufus', 'zztrip001', '10.47.50.1'));
insert into _t values ('t4', pg_temp.g('Rufus', 'zztrip002', '10.47.51.1'));
reset role;
select is(pg_temp.v('t3') ->> 'state' || '/' || pg_temp.col(pg_temp.v('t3') ->> 'pass', 'level') || '/' || pg_temp.col(pg_temp.v('t3') ->> 'pass', 'status'), 'guest/held/pending', 'tripwire: two earlier misses on the device, a clear match is held for a tap');
select is(pg_temp.v('t4') ->> 'state', 'active', 'tripwire: a clean phone opens at once');
select pg_temp.as_anon();
insert into _t values ('t3_ck', pg_temp.ck(pg_temp.v('t3') ->> 'pass'));
reset role;
select is(pg_temp.v('t3_ck') ->> 'state', 'guest', 'a held row never opens on a re-check');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('t3_ap', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.col(pg_temp.v('t3') ->> 'pass', 'id'), 'approve')));
reset role;
select pg_temp.as_anon();
insert into _t values ('t3_ck2', pg_temp.ck(pg_temp.v('t3') ->> 'pass'));
reset role;
select ok(pg_temp.v('t3_ap') ->> 'status' = 'approved' and pg_temp.v('t3_ck2') ->> 'state' = 'active', 'a held row opens after the admin taps Approve');

-- six guests on one address all open (one name key), the 7th device is held
select pg_temp.as_anon();
insert into _t select 'p' || g, pg_temp.g('Paolo', 'zzsix000' || g, '10.47.60.1') from generate_series(1, 7) g;
reset role;
select is((select count(*)::int from _t where k ~ '^p[0-9]$' and v ->> 'state' = 'active'), 6, 'six guests on one address and one name all open');
select is(pg_temp.v('p7') ->> 'state' || '/' || pg_temp.col(pg_temp.v('p7') ->> 'pass', 'level'), 'guest/held', 'the 7th phone of a stay in 24 hours is held');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where calendar_event_id = '$$ || pg_temp.ev('zzn-i') || $$' and status = 'matched'$$), '6'::jsonb, 'six matched rows for that stay');

-- =============================================================================================================================================
-- 9. The stay changes under a live token: cancel, move, chain, early window
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('f_a', pg_temp.g('Tobias', 'zzdev00030', '10.47.70.1'));
reset role;
select ok(pg_temp.alive(pg_temp.v('f_a') ->> 'token'), 'stay f: the token is live');
update public.calendar_events set status = 'cancelled' where uid = 'zzn-f';
select ok(not pg_temp.alive(pg_temp.v('f_a') ->> 'token'), 'cancel kills the token at once');
select pg_temp.as_anon();
insert into _t values ('f_a_ck', pg_temp.ck(pg_temp.v('f_a') ->> 'pass'));
reset role;
select is(pg_temp.v('f_a_ck'), '{"ok": true, "state": "guest"}'::jsonb, 'cancel: the pass check answers guest');
update public.calendar_events set status = 'confirmed', checkin_date = pg_temp.today() + 1, checkout_date = pg_temp.today() + 4 where uid = 'zzn-f';
select ok(not pg_temp.alive(pg_temp.v('f_a') ->> 'token'), 'a moved check-in date kills the old token');
select pg_temp.as_anon();
insert into _t values ('f_a_ck2', pg_temp.ck(pg_temp.v('f_a') ->> 'pass'));
reset role;
select ok(pg_temp.v('f_a_ck2') ->> 'state' = 'active' and pg_temp.hex64(pg_temp.v('f_a_ck2') ->> 'token') and (pg_temp.v('f_a_ck2') ->> 'checkin_date')::date = pg_temp.today() + 1,
          'after the move the pass check opens the stay at its new dates with a new token');
select ok(not pg_temp.alive(pg_temp.v('f_a') ->> 'token') and pg_temp.alive(pg_temp.v('f_a_ck2') ->> 'token'), 'the old token stays dead, the new one is live');
-- window of 3 days before check-in: stay b opens today, an extra day out does not
select pg_temp.as_anon();
insert into _t values ('b_a', pg_temp.g('Yvette', 'zzdev00031', '10.47.71.1'));
reset role;
select is(pg_temp.v('b_a') ->> 'state', 'active', 'a stay that checks in in 3 days opens today');
update public.calendar_events set checkin_date = pg_temp.today() + 4, checkout_date = pg_temp.today() + 6 where uid = 'zzn-b';
select ok(not pg_temp.alive(pg_temp.v('b_a') ->> 'token'), 'if the check-in moves to 4 days away the live token goes dark');
select pg_temp.as_anon();
insert into _t values ('b_a2', pg_temp.g('Yvette', 'zzdev00032', '10.47.71.2'));
reset role;
select is(pg_temp.v('b_a2') ->> 'state', 'guest', 'a stay 4 days away does not open');
-- same-guest chain
select pg_temp.as_anon();
insert into _t values ('h_a', pg_temp.g('Nell', 'zzdev00033', '10.47.72.1'));
reset role;
select ok(pg_temp.v('h_a') ->> 'state' = 'active' and (pg_temp.v('h_a') ->> 'checkin_date')::date = pg_temp.today() - 3 and (pg_temp.v('h_a') ->> 'checkout_date')::date = pg_temp.today() + 2
          and (pg_temp.v('h_a') ->> 'nights')::int = 5, 'back-to-back stays of one guest answer as one chain (first check-in, last check-out, summed nights)');
-- a stay that gets longer lets the live session follow it
update public.calendar_events set checkout_date = pg_temp.today() + 5 where uid = 'zzn-h2';
select pg_temp.as_anon();
insert into _t values ('h_ck', pg_temp.ck(pg_temp.v('h_a') ->> 'pass'));
reset role;
select ok(pg_temp.v('h_ck') ->> 'state' = 'active' and (pg_temp.v('h_ck') ->> 'checkout_date')::date = pg_temp.today() + 5, 'a longer stay shows in the next check');
select ok((select max(expires_at) > (pg_temp.today() + 6)::timestamp at time zone 'Asia/Manila' from public.guide_sessions where name_signin_id::text = pg_temp.col(pg_temp.v('h_a') ->> 'pass', 'id')),
          'and the session expiry follows the new check-out');

-- =============================================================================================================================================
-- 10. Pending names grow into matches; approve, block, reopen
-- =============================================================================================================================================
-- the near row of phone 2 (Zorro Q): the booking name gains the missing word, the next check opens
update public.calendar_events set guest_name = 'Zorro Q Quimby' where uid = 'zzn-a';
select pg_temp.as_anon();
insert into _t values ('n1_ck', pg_temp.ck(pg_temp.v('n1') ->> 'pass'));
reset role;
select ok(pg_temp.v('n1_ck') ->> 'state' = 'active' and pg_temp.hex64(pg_temp.v('n1_ck') ->> 'token'), 'a near row that becomes a clear match opens on the next check');
select is(pg_temp.col(pg_temp.v('n1') ->> 'pass', 'status') || '/' || coalesce(pg_temp.col(pg_temp.v('n1') ->> 'pass', 'typed_name'), 'null'), 'matched/null', 'and the row becomes matched with no typed text');
update public.calendar_events set guest_name = 'Zorro Quimby' where uid = 'zzn-a';

-- approve, double tap, block kills the token, same device is blocked, reopen
select pg_temp.as_anon();
insert into _t values ('o1', pg_temp.g('Zz Foo', 'zzdev00040', '10.47.80.1'));
reset role;
select is(pg_temp.col(pg_temp.v('o1') ->> 'pass', 'level'), 'none', 'a name that matches nothing: pending level none');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('o1_ap', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.col(pg_temp.v('o1') ->> 'pass', 'id'), 'approve', pg_temp.ev('zzn-g'))));
insert into _t values ('o1_ap2', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.col(pg_temp.v('o1') ->> 'pass', 'id'), 'approve', pg_temp.ev('zzn-g'))));
reset role;
select is(pg_temp.v('o1_ap'), '{"ok": true, "status": "approved", "affected": 1, "already": false}'::jsonb, 'approve answer: ok, status, affected, already false');
select is(pg_temp.v('o1_ap2'), '{"ok": true, "status": "approved", "affected": 0, "already": true}'::jsonb, 'double tap: already true, nothing changed twice');
select pg_temp.as_anon();
insert into _t values ('o1_ck', pg_temp.ck(pg_temp.v('o1') ->> 'pass'));
reset role;
select ok(pg_temp.v('o1_ck') ->> 'state' = 'active' and pg_temp.v('o1_ck') ->> 'first_name' = 'Odette', 'an approved name opens the stay it was approved for, with the booking''s first name');
-- an approved name is a source for that stay only: a third phone typing the same words matches stay g, never another stay
select pg_temp.as_anon();
insert into _t values ('o2', pg_temp.g('Zz Foo', 'zzdev00041', '10.47.80.2'));
reset role;
select ok(pg_temp.v('o2') ->> 'state' = 'active' and pg_temp.v('o2') ->> 'first_name' = 'Odette', 'the approved name now matches its own stay');
select ok(pg_temp.v('o2') ->> 'first_name' is distinct from 'Sylvie' and pg_temp.v('o2') ->> 'first_name' is distinct from 'Tobias', 'an approved name does not open another stay');
select ok(pg_temp.alive(pg_temp.v('o1_ck') ->> 'token'), 'the approved phone holds a live token');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('o1_bl', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.col(pg_temp.v('o1') ->> 'pass', 'id'), 'block')));
reset role;
select is(pg_temp.v('o1_bl') ->> 'status', 'blocked', 'block answers blocked');
select ok(not pg_temp.alive(pg_temp.v('o1_ck') ->> 'token'), 'block after approve kills the token at once');
select pg_temp.as_anon();
insert into _t values ('o1_ck3', pg_temp.ck(pg_temp.v('o1') ->> 'pass'));
insert into _t values ('o1_again', pg_temp.g('Zorro', 'zzdev00040', '10.47.80.9'));
reset role;
select is(pg_temp.v('o1_ck3'), '{"ok": true, "state": "blocked"}'::jsonb, 'a blocked pass answers blocked');
select is(pg_temp.v('o1_again'), '{"ok": true, "state": "blocked"}'::jsonb, 'a blocked device cannot sign in by any name');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('o1_re', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.col(pg_temp.v('o1') ->> 'pass', 'id'), 'reopen')));
reset role;
select is(pg_temp.v('o1_re') ->> 'status', 'pending', 'reopen puts the row back to pending');
select is(pg_temp.q($$select count(*) from public.guide_sessions where name_signin_id::text = '$$ || pg_temp.col(pg_temp.v('o1') ->> 'pass', 'id') || $$' and expires_at > now()$$), '0'::jsonb, 'reopen leaves no live session');
select pg_temp.as_anon();
insert into _t values ('o1_ck4', pg_temp.ck(pg_temp.v('o1') ->> 'pass'));
reset role;
select is(pg_temp.v('o1_ck4') ->> 'state', 'guest', 'a reopened row waits for a tap again (no approved name source now)');
-- decide on bad input
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('d_bad', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.col(pg_temp.v('o1') ->> 'pass', 'id'), 'delete')));
insert into _t values ('d_nf', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.id('ff'), 'approve')));
insert into _t values ('d_nostay', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.col(pg_temp.v('f1b') ->> 'pass', 'id'), 'approve')));
insert into _t values ('d_ended', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.col(pg_temp.v('n4') ->> 'pass', 'id'), 'approve', pg_temp.ev('zzn-d'))));
reset role;
select is(pg_temp.v('d_bad') ->> 'err', '22023', 'an unknown action is refused');
select is(pg_temp.v('d_nf'), '{"ok": false, "reason": "not_found", "status": null}'::jsonb, 'an unknown row answers not_found');
select ok(pg_temp.v('d_nostay') ->> 'ok' = 'false' and pg_temp.v('d_nostay') ->> 'reason' = 'stay', 'approve with no booking to open answers reason stay');
select ok(pg_temp.v('d_ended') ->> 'ok' = 'false' and pg_temp.v('d_ended') ->> 'reason' = 'stay', 'approve against a stay that ended answers reason stay');

-- approve before the window opens: approved, no token until the window; then the stay moves in
select pg_temp.as_anon();
insert into _t values ('q1', pg_temp.g('Qq Wxy', 'zzdev00050', '10.47.90.1'));
reset role;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('q1_ap', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L, %L)', pg_temp.col(pg_temp.v('q1') ->> 'pass', 'id'), 'approve', pg_temp.ev('zzn-c2'))));
reset role;
select pg_temp.as_anon();
insert into _t values ('q1_ck', pg_temp.ck(pg_temp.v('q1') ->> 'pass'));
reset role;
select is(pg_temp.v('q1_ap') ->> 'status', 'approved', 'approve against a stay 15 days away is accepted');
select is(pg_temp.v('q1_ck'), '{"ok": true, "state": "guest"}'::jsonb, 'and opens nothing before the window');
update public.calendar_events set checkin_date = pg_temp.today() + 2, checkout_date = pg_temp.today() + 4 where uid = 'zzn-c2';
select pg_temp.as_anon();
insert into _t values ('q1_ck2', pg_temp.ck(pg_temp.v('q1') ->> 'pass'));
reset role;
select ok(pg_temp.v('q1_ck2') ->> 'state' = 'active' and pg_temp.v('q1_ck2') ->> 'first_name' = 'Quincy', 'once the stay is inside the window the approved phone opens');
select is(pg_temp.q($$select to_jsonb(via) from public.guide_sessions where name_signin_id::text = '$$ || pg_temp.col(pg_temp.v('q1') ->> 'pass', 'id') || $$'$$), '"approved"'::jsonb, 'that session records via approved');
-- a recognised-later row opens after the stay moves into the window
update public.calendar_events set checkin_date = pg_temp.today() + 2, checkout_date = pg_temp.today() + 4 where uid = 'zzn-c';
select pg_temp.as_anon();
insert into _t values ('x1_ck', pg_temp.ck(pg_temp.v('x1') ->> 'pass'));
reset role;
select ok(pg_temp.v('x1_ck') ->> 'state' = 'active' and (pg_temp.v('x1_ck') ->> 'checkin_date')::date = pg_temp.today() + 2, 'a name recognised for a later stay opens when the stay moves into the window');

-- =============================================================================================================================================
-- 11. 24 hour pass, same-address clock, retention scrub
-- =============================================================================================================================================
select pg_temp.as_anon();
insert into _t values ('k1', pg_temp.g('Zz Bar', 'zzdev00060', '10.47.91.1'));
reset role;
update public.guide_name_signins set first_seen_at = now() - interval '23 hours' where pass_hash = encode(extensions.digest(pg_temp.v('k1') ->> 'pass', 'sha256'), 'hex');
select pg_temp.as_anon();
insert into _t values ('k2', pg_temp.g('Zz Bar', 'zzdev00061', '10.47.91.1'));
reset role;
select ok(pg_temp.col(pg_temp.v('k2') ->> 'pass', 'first_seen_at')::timestamptz < now() - interval '22 hours', 'clearing the browser does not restart the 24 hour pass: the new row copies the oldest sibling''s clock');
update public.guide_name_signins set first_seen_at = now() - interval '25 hours' where pass_hash = encode(extensions.digest(pg_temp.v('k1') ->> 'pass', 'sha256'), 'hex');
select pg_temp.as_anon();
insert into _t values ('k1_ck', pg_temp.ck(pg_temp.v('k1') ->> 'pass'));
reset role;
select is(pg_temp.v('k1_ck'), '{"ok": true, "state": "closed"}'::jsonb, 'a pending pass older than 24 hours answers closed');
select is(pg_temp.col(pg_temp.v('k1') ->> 'pass', 'status'), 'ended', 'and the row ends');
-- 120 checks per pass per day, then the last state is repeated
select pg_temp.as_anon();
insert into _t values ('k3', pg_temp.g('Zz Baz', 'zzdev00062', '10.47.91.2'));
reset role;
update public.guide_name_signins set checks_day = pg_temp.today(), checks_n = 120 where pass_hash = encode(extensions.digest(pg_temp.v('k3') ->> 'pass', 'sha256'), 'hex');
select pg_temp.as_anon();
insert into _t values ('k3_ck', pg_temp.ck(pg_temp.v('k3') ->> 'pass'));
reset role;
select is(pg_temp.v('k3_ck'), '{"ok": true, "state": "guest"}'::jsonb, 'past 120 checks a day the last state (guest) is repeated');
select is(pg_temp.col(pg_temp.v('k3') ->> 'pass', 'checks_n'), '120', 'and the counter stops at 120');
-- scrub: a row older than 30 days loses every personal field; one whose stay has not finished stays intact
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, pass_hash, device_hash, addr_key, first_seen_at)
values (pg_temp.dp(), 'pending', 'none', 'Zzold Name', 'zzold name', encode(extensions.digest('zz471-old-1', 'sha256'), 'hex'), md5('x'), md5('y'), now() - interval '31 days');
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, pass_hash, device_hash, addr_key, first_seen_at, calendar_event_id, stay_checkin, stay_checkout)
values (pg_temp.dp(), 'matched', 'clear', null, 'zzlive name', encode(extensions.digest('zz471-old-2', 'sha256'), 'hex'), md5('x'), md5('y'), now() - interval '31 days', pg_temp.ev('zzn-g'), pg_temp.today(), pg_temp.today() + 3);
select pg_temp.as_anon();
insert into _t values ('sc', pg_temp.g('Zz Qux', 'zzdev00063', '10.47.91.3'));
reset role;
select ok(pg_temp.col('zz471-old-1', 'typed_name') is null and pg_temp.col('zz471-old-1', 'name_key') is null and pg_temp.col('zz471-old-1', 'device_hash') is null
          and pg_temp.col('zz471-old-1', 'addr_key') is null and pg_temp.col('zz471-old-1', 'scrubbed_at') is not null and pg_temp.col('zz471-old-1', 'status') = 'ended', 'a row older than 30 days is scrubbed of every personal field');
select ok(pg_temp.col('zz471-old-2', 'name_key') = 'zzlive name' and pg_temp.col('zz471-old-2', 'scrubbed_at') is null, 'a row whose stay has not finished is not scrubbed');
select ok(pg_temp.q($$select count(*) from public.guide_name_signins where first_seen_at < now() - interval '30 days' and scrubbed_at is not null$$) = '1'::jsonb, 'exactly one row was scrubbed');

-- =============================================================================================================================================
-- 12. Staff
-- =============================================================================================================================================
-- the list shows the oldest 20: put the rows this section looks at first
update public.guide_name_signins set first_seen_at = now() - interval '23 hours' where status = 'pending' and name_key in ('quimby', 'test', 'admin', 'guest');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('st', pg_temp.try('select public.staff_guide_names_v1()'));
reset role;
select is(pg_temp.keys(pg_temp.v('st')), 'fuse,mode,names,requests,stays', 'staff_guide_names_v1: exact top-level keys (requests added by guide_access_20270103)');
select is(pg_temp.q($$select to_jsonb(jsonb_array_length(public.staff_guide_names_v1() -> 'names') between 1 and 20)$$), 'true'::jsonb, 'the list holds 1 to 20 names');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.v('st') -> 'names' -> 0) k), 'closed,closes_at,first_seen_at,id,level,likely,note,pass_n,pass_until,phones,typed_name', 'a names entry has exactly the contract keys (closed, pass_n, pass_until added by guide_access_20270103)');
select ok((select bool_and(jsonb_typeof(e -> 'likely') in ('object', 'null')) from jsonb_array_elements(pg_temp.v('st') -> 'names') e), 'likely is an object or null');
select ok((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.v('st') -> 'stays' -> 0) k) = 'calendar_event_id,checkin_date,checkout_date,guest_name,in_house,opens_on', 'a stays entry has exactly the contract keys');
select ok(jsonb_array_length(pg_temp.v('st') -> 'stays') between 1 and 12, 'at most 12 stays');
select is(pg_temp.v('st') ->> 'mode', 'on', 'mode is reported');
select is(pg_temp.v('st') ->> 'fuse', 'false', 'the fuse is off');
-- one entry per name: two phones with one name
select pg_temp.as_anon();
insert into _t values ('pr1', pg_temp.g('Zz Pair', 'zzdev00070', '10.47.92.1'));
insert into _t values ('pr2', pg_temp.g('Zz Pair', 'zzdev00071', '10.47.92.2'));
reset role;
update public.guide_name_signins set first_seen_at = now() - interval '23 hours' where status = 'pending' and name_key = 'zz pair';
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('st2', pg_temp.try('select public.staff_guide_names_v1()'));
reset role;
select is((select count(*)::int from jsonb_array_elements(pg_temp.v('st2') -> 'names') e where e ->> 'typed_name' = 'Zz Pair'), 1, 'two phones with one name are one entry');
select is((select (e ->> 'phones')::int from jsonb_array_elements(pg_temp.v('st2') -> 'names') e where e ->> 'typed_name' = 'Zz Pair'), 2, 'with phones 2');
select is((select count(*)::int from jsonb_array_elements(pg_temp.v('st2') -> 'names') e where e ->> 'typed_name' in ('Guest', 'Test', 'Admin')),
          least(3, 20 - (select count(*)::int from jsonb_array_elements(pg_temp.v('st2') -> 'names') e where e ->> 'typed_name' not in ('Guest', 'Test', 'Admin'))),
          'filler names are listed one per row, after the real names, as far as the 20 places go (Guest, Test, Admin; the approved Guest left the list)');
select ok(not exists (select 1 from jsonb_array_elements(pg_temp.v('st2') -> 'names') with ordinality a(e, i), jsonb_array_elements(pg_temp.v('st2') -> 'names') with ordinality b(e, j)
                       where a.e ->> 'typed_name' in ('Guest', 'Test', 'Admin') and b.e ->> 'typed_name' not in ('Guest', 'Test', 'Admin') and a.i < b.j), 'no filler name comes before a real name');
select ok((select (e -> 'likely' ->> 'calendar_event_id')::uuid = pg_temp.ev('zzn-a') from jsonb_array_elements(pg_temp.v('st') -> 'names') e where e ->> 'typed_name' = 'Quimby'), 'a near name lists the booking it is close to');
-- who may call
select pg_temp.as_anon();
insert into _t values ('an1', pg_temp.try('select public.staff_guide_names_v1()'));
insert into _t values ('an2', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.id('ff'), 'approve')));
insert into _t values ('an3', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'off')));
reset role;
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('cl1', pg_temp.try('select public.staff_guide_names_v1()'));
insert into _t values ('cl2', pg_temp.try(format('select public.staff_guide_name_decide_v1(%L, %L)', pg_temp.id('ff'), 'approve')));
insert into _t values ('cl3', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'off')));
reset role;
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('ou1', pg_temp.try('select public.staff_guide_names_v1()'));
insert into _t values ('ou3', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'off')));
reset role;
select ok(pg_temp.v('an1') ->> 'err' = '42501' and pg_temp.v('an2') ->> 'err' = '42501' and pg_temp.v('an3') ->> 'err' = '42501', 'anon cannot call any staff function');
select ok(pg_temp.v('cl1') ->> 'err' = '42501' and pg_temp.v('cl2') ->> 'err' = '42501' and pg_temp.v('cl3') ->> 'err' = '42501', 'a cleaner (no manage_guest_inbox) is refused by all three');
select ok(pg_temp.v('ou1') ->> 'err' = '42501' and pg_temp.v('ou3') ->> 'err' = '42501', 'a signed-in user with no staff profile is refused');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('mode_bad', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'sometimes')));
insert into _t values ('other_prop', pg_temp.try(format('select public.staff_guide_names_v1(%L)', pg_temp.id('b1'))));
reset role;
select is(pg_temp.v('mode_bad') ->> 'err', '22023', 'an unknown mode is refused');
select ok(pg_temp.v('other_prop') ->> 'err' = '42501' or (pg_temp.v('other_prop') -> 'names' = '[]'::jsonb), 'another property answers nothing (single property)');
select ok((select count(*) >= 5 from public.admin_audit_log where entity_table in ('guide_name_signins', 'app_settings') and created_at >= now() - interval '1 hour' and reason like 'Guide name%'), 'approve, block, reopen and mode switches are in the audit log');

-- =============================================================================================================================================
-- 12b. Fix round 1 (audit A round 1, contract amendment A3): helpers, fixtures and one block per finding
-- =============================================================================================================================================
create function pg_temp.ga(p_name text, p_dev text, p_ip text default '10.47.0.1') returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.as_anon(); r := pg_temp.g(p_name, p_dev, p_ip); execute 'reset role'; return r;
end $f$;
grant execute on function pg_temp.ga(text, text, text) to public;
create function pg_temp.cka(p_pass text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.as_anon(); r := pg_temp.ck(p_pass); execute 'reset role'; return r;
end $f$;
grant execute on function pg_temp.cka(text) to public;
create function pg_temp.dec(p_id text, p_act text, p_ev uuid default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.as_user(pg_temp.id('01'));
  begin r := public.staff_guide_name_decide_v1(p_id::uuid, p_act, p_ev);
  exception when others then r := jsonb_build_object('err', sqlstate, 'msg', sqlerrm); end;
  execute 'reset role'; return r;
end $f$;
grant execute on function pg_temp.dec(text, text, uuid) to public;
create function pg_temp.mode(p_mode text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.as_user(pg_temp.id('01'));
  begin r := public.staff_guide_name_mode_v1(p_mode);
  exception when others then r := jsonb_build_object('err', sqlstate, 'msg', sqlerrm); end;
  execute 'reset role'; return r;
end $f$;
grant execute on function pg_temp.mode(text) to public;
create function pg_temp.staff() returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.as_user(pg_temp.id('01'));
  begin r := public.staff_guide_names_v1();
  exception when others then r := jsonb_build_object('err', sqlstate, 'msg', sqlerrm); end;
  execute 'reset role'; return r;
end $f$;
grant execute on function pg_temp.staff() to public;
create function pg_temp.rid(p_pass text) returns text language sql stable as $$ select pg_temp.col(p_pass, 'id') $$;
grant execute on function pg_temp.rid(text) to public;
-- live sessions of the row a pass belongs to
create function pg_temp.sess(p_pass text) returns bigint language sql security definer as $$
  select count(*) from public.guide_sessions s where s.expires_at > now()
     and s.name_signin_id::text = (select n.id::text from public.guide_name_signins n where n.pass_hash = encode(extensions.digest(p_pass, 'sha256'), 'hex')) $$;
grant execute on function pg_temp.sess(text) to public;
create function pg_temp.secrets(p_tok text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.as_anon();
  begin r := public.guide_secrets_v1(p_tok); exception when others then r := jsonb_build_object('err', sqlstate); end;
  execute 'reset role'; return r;
end $f$;
grant execute on function pg_temp.secrets(text) to public;
create function pg_temp.nop(j jsonb) returns void language sql as $$ select $$;
grant execute on function pg_temp.nop(jsonb) to public;
create function pg_temp.num(j jsonb) returns int language sql immutable as $$ select case when jsonb_typeof(j) = 'number' then (j #>> '{}')::int end $$;
grant execute on function pg_temp.num(jsonb) to public;
create function pg_temp.hasv(j jsonb, k text) returns boolean language sql immutable as $$ select j ? k $$;
grant execute on function pg_temp.hasv(jsonb, text) to public;
-- a row of the table with a known pass (64 hex); level/status/name are the caller's
create function pg_temp.mkrow(p_hex text, p_status text, p_level text, p_key text, p_ev uuid, p_ci date, p_co date, p_seen interval default interval '0', p_chk int default 0) returns void language plpgsql security definer as $f$
begin
  insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, calendar_event_id, stay_checkin, stay_checkout, pass_hash, device_hash, addr_key, first_seen_at, checks_day, checks_n)
  values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', p_status, p_level, case when p_status = 'pending' and p_level <> 'clear' then initcap(p_key) end, p_key, p_ev, p_ci, p_co,
          encode(extensions.digest(repeat(p_hex, 32), 'sha256'), 'hex'), md5('dv' || p_hex), md5('ad' || p_hex), now() - p_seen, case when p_chk > 0 then (now() at time zone 'Asia/Manila')::date end, p_chk);
end $f$;
grant execute on function pg_temp.mkrow(text, text, text, text, uuid, date, date, interval, int) to public;
create function pg_temp.pass(p_hex text) returns text language sql immutable as $$ select repeat(p_hex, 32) $$;
grant execute on function pg_temp.pass(text) to public;

-- earlier sections left many pending names inside the last 24 hours: age them so the 40-name fuse (section 13) is not reached early
update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';

-- fixtures for this block (stays today-relative; names invented)
insert into public.guests(id, property_id, name) values (pg_temp.id('c1'), pg_temp.dp(), 'Philomena Vance');
insert into public.guest_profile_details(guest_id, property_id, display_name) values (pg_temp.id('c1'), pg_temp.dp(), 'Wendeline Brightwater');
insert into public.guest_companions(guest_id, property_id, name) values (pg_temp.id('c1'), pg_temp.dp(), 'Barnaby Oakhurst');
insert into public.airbnb_reservations(id, property_id, confirmation_code, guest_id, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('d1'), pg_temp.dp(), 'HMZZ471S01', null, 'Ignatius Pell', pg_temp.today(), pg_temp.today() + 3),
  (pg_temp.id('d2'), pg_temp.dp(), 'HMZZ471S02', pg_temp.id('c1'), null, pg_temp.today(), pg_temp.today() + 3);
insert into public.booking_inquiries(id, property_id, source, status, guest_name, guest_id, guest_phone, checkin_date, checkout_date, pax) values (pg_temp.id('c3'), pg_temp.dp(), 'direct', 'pending', 'Cosmo Fairweather', null, '09990000471', pg_temp.today() + 800, pg_temp.today() + 803, 2);
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary, linked_reservation_id) values
  (pg_temp.dp(), 'zzn-s1', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Reserved', 'confirmed', 'Reserved', pg_temp.id('d1')),
  (pg_temp.dp(), 'zzn-s2', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Reserved', 'confirmed', 'Reserved', pg_temp.id('d2'));
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary) values
  (pg_temp.dp(), 'direct:e4710000-0000-4000-8000-0000000000c3', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Reserved', 'confirmed', 'Direct booking'),
  (pg_temp.dp(), 'zzn-gid', 'airbnb', pg_temp.today() + 200, pg_temp.today() + 203, 'Gideon Hartwell', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-ern', 'airbnb', pg_temp.today() - 10, pg_temp.today() - 6, 'Ernestine Holloway', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-luc', 'airbnb', pg_temp.today() + 5, pg_temp.today() + 7, 'Lucinda Farrow', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-fen', 'airbnb', pg_temp.today() + 5, pg_temp.today() + 7, 'Fenella Rook', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-del', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Delphine Marsh', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-odi', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Odile Fenn', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-iso', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Isolde Crane', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-kit', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Kit Larkin', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-nig1', 'airbnb', pg_temp.today() - 9, pg_temp.today() - 4, 'Nigel Ashcombe', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-nig2', 'airbnb', pg_temp.today() - 4, pg_temp.today() + 2, 'Nigel Ashcombe', 'confirmed', 'Reserved');

-- ---- the real guide functions this release must not change, and the secrets function that a name token opens ----
select is((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.guide_session_v1(date,text,text,uuid)'::regprocedure), '5233ddc1f1233084b8c87ea60794e02f', 'guide_session_v1 is the unchanged body');
select is((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.guide_code_v1(text,text)'::regprocedure), '59afef258ae1ec7397f174d71954cc23', 'guide_code_v1 is the unchanged body');
select is(pg_temp.secrets(pg_temp.v('z1') ->> 'token') ->> 'ok', 'true', 'guide_secrets_v1 accepts a name token (the real body, kind guest)');
select is(pg_temp.secrets(pg_temp.v('z1') ->> 'token') ->> 'kind', 'guest', 'and answers kind guest');
select is(pg_temp.secrets(pg_temp.v('o1_ck') ->> 'token') ->> 'ok', 'false', 'guide_secrets_v1 refuses the token of a blocked name');
select is(pg_temp.secrets(repeat('0', 40)) ->> 'ok', 'false', 'guide_secrets_v1 refuses an unknown token');
select is((select pg_temp.try('select public.guide_code_v1(''HM00000000'', ''zzdev-code1'')') ->> 'state'), 'not_yet', 'the date-less code sign-in still answers (real guide_code_v1, an unknown code is not_yet)');
select is((select pg_temp.try(format('select public.guide_session_v1(%L::date, %L)', pg_temp.today() + 50, 'A')) ->> 'reason'), 'too_early', 'the date sign-in still answers (real guide_session_v1, a far date is too_early)');

-- ---- F11 name sources: reservation name, guest record, profile display name, companion, direct inquiry ----
insert into _t values ('src1', pg_temp.ga('Ignatius', 'zzsrc00001', '10.47.120.1')), ('src2', pg_temp.ga('Philomena', 'zzsrc00002', '10.47.120.2')),
  ('src3', pg_temp.ga('Wendeline', 'zzsrc00003', '10.47.120.3')), ('src4', pg_temp.ga('Barnaby', 'zzsrc00004', '10.47.120.4')), ('src5', pg_temp.ga('Cosmo', 'zzsrc00005', '10.47.120.5'));
select is(pg_temp.v('src1') ->> 'state' || '/' || coalesce(pg_temp.v('src1') ->> 'first_name', ''), 'active/Ignatius', 'name source: the linked reservation name opens (calendar name is a placeholder)');
select is(pg_temp.v('src2') ->> 'state', 'active', 'name source: the guest record name opens');
select is(pg_temp.v('src3') ->> 'state', 'active', 'name source: the guest profile display name opens');
select is(pg_temp.v('src4') ->> 'state', 'active', 'name source: a companion on file opens');
select is(pg_temp.v('src5') ->> 'state' || '/' || coalesce(pg_temp.v('src5') ->> 'first_name', ''), 'active/Cosmo', 'name source: booking_inquiries.guest_name opens, and is the first name shown');
select is(pg_temp.v('src2') ->> 'first_name', 'Philomena', 'the first name shown is the booking''s own, not the companion''s typed name');

-- ---- F18 the sweep fires only for a gn row older than 3 days ----
insert into public.guide_auth_attempts(client, tried_date, ok, at) values ('gnc:' || md5('zzsw1'), null, false, now() - interval '60 hours');
select pg_temp.nop(pg_temp.ga('Zz Sweep', 'zzsw00001', '10.47.113.1'));
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client = 'gnc:' || md5('zzsw1')$$), '1'::jsonb, 'sweep: a gn row 2.5 days old does not start the sweep');
insert into public.guide_auth_attempts(client, tried_date, ok, at) values ('gnc:' || md5('zzsw2'), null, false, now() - interval '80 hours');
select pg_temp.nop(pg_temp.ga('Zz Sweep', 'zzsw00001', '10.47.113.1'));
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client in ('gnc:' || md5('zzsw1'), 'gnc:' || md5('zzsw2'))$$), '0'::jsonb, 'sweep: a gn row 3.3 days old starts it, and it trims every attempt older than 2 days');

-- ---- F17 at 30 days the device and address keys go even when the stay still runs; the name stays until the stay ends ----
select ok(pg_temp.col('zz471-old-2', 'device_hash') is null and pg_temp.col('zz471-old-2', 'addr_key') is null, 'scrub: a row older than 30 days whose stay still runs loses device and address keys');
select ok(pg_temp.col('zz471-old-2', 'name_key') = 'zzlive name' and pg_temp.col('zz471-old-2', 'status') = 'matched' and pg_temp.col('zz471-old-2', 'scrubbed_at') is null, 'scrub: and keeps the name key, its status and no scrubbed_at until the stay ends');

-- ---- F20 / F21 / single letters: the name rules ----
select ok(public.guide_name_rate_v1(t, n) = e, 'rate ' || e || ': "' || t || '" vs "' || n || '"')
  from (values
    ('Jhon', 'John Reeve', 2), ('John', 'Jhon Reeve', 2), ('Johan', 'Joan Reeve', 0), ('Joan', 'Johan Reeve', 0), ('Sarah', 'Sara Lim', 2), ('Jhonny', 'Johnny Reeve', 2),
    ('Dela', 'DELA CRUZ, JUAN', 1), ('Juan', 'DELA CRUZ, JUAN', 2), ('Cruz', 'DELA CRUZ, JUAN', 1), ('Juan Dela Cruz', 'DELA CRUZ, JUAN', 2), ('Dela Cruz', 'Dela Cruz, Juan', 1),
    ('J J', 'J Santos', 1), ('Santos J', 'J Santos', 1), ('Q Maria', 'Maria Santos', 1)
  ) as x(t, n, e);

-- ---- F19 a name in another script is level none: row and alert ----
insert into _t values ('ko1', pg_temp.ga(U&'\AE40\BBFC\C900', 'zzscr00001', '10.47.121.1')), ('ru1', pg_temp.ga(U&'\0418\0432\0430\043D', 'zzscr00002', '10.47.121.2')),
  ('ko2', pg_temp.ga(U&'\AE40', 'zzscr00003', '10.47.121.3'));
select is(pg_temp.v('ko1') ->> 'state' || '/' || coalesce(pg_temp.col(pg_temp.v('ko1') ->> 'pass', 'status'), 'norow') || '/' || coalesce(pg_temp.col(pg_temp.v('ko1') ->> 'pass', 'level'), 'norow'), 'guest/pending/none', 'a Korean name: pending row, level none');
select is(pg_temp.col(pg_temp.v('ko1') ->> 'pass', 'typed_name'), U&'\AE40\BBFC\C900', 'and the typed text is kept for the admin');
select is(coalesce(pg_temp.col(pg_temp.v('ru1') ->> 'pass', 'level'), 'norow'), 'none', 'a Cyrillic name: pending row, level none');
select is(pg_temp.col(pg_temp.v('ko2') ->> 'pass', 'id'), null, 'one letter of another script: no row (under 2 letters)');

-- ---- F13 guide_name_mode is closed to anon and to signed-in staff (read and write) ----
select is(pg_temp.q($$select to_jsonb(public.guide_name_mode_v1())$$), '"on"'::jsonb, 'the mode is on before the policy checks');
select pg_temp.as_anon();
insert into _t values ('pol1', pg_temp.try($$select count(*) from public.app_settings where key = 'guide_name_mode'$$));
reset role;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('pol2', pg_temp.try($$select count(*) from public.app_settings where key = 'guide_name_mode'$$));
insert into _t values ('pol3', pg_temp.try($$with u as (update public.app_settings set value = '"off"'::jsonb where key = 'guide_name_mode' returning 1) select count(*) from u$$));
insert into _t values ('pol4', pg_temp.try($$with u as (delete from public.app_settings where key = 'guide_name_mode' returning 1) select count(*) from u$$));
reset role;
select ok(pg_temp.v('pol1') in ('0'::jsonb) or pg_temp.v('pol1') ->> 'err' = '42501', 'anon cannot read guide_name_mode');
select is(pg_temp.v('pol2'), '0'::jsonb, 'a signed-in owner cannot read it directly either (the server reads it)');
select is(pg_temp.v('pol3'), '0'::jsonb, 'nor update it directly');
select is(pg_temp.v('pol4'), '0'::jsonb, 'nor delete it');
select pg_temp.nop(pg_temp.mode('on'));
select is(pg_temp.q($$select to_jsonb(public.guide_name_mode_v1())$$), '"on"'::jsonb, 'and the mode is still on');

-- ---- F1 over 120 checks: no dates and no stay keys unless the stay is open now and the pass holds a live session ----
insert into _t values ('o120a', pg_temp.ga('Gideon', 'zzo120001', '10.47.122.1'));
update public.guide_name_signins set checks_day = pg_temp.today(), checks_n = 120 where pass_hash = encode(extensions.digest(pg_temp.v('o120a') ->> 'pass', 'sha256'), 'hex');
select is(pg_temp.v('o120a') ->> 'state' || '/' || coalesce(pg_temp.col(pg_temp.v('o120a') ->> 'pass', 'status'), 'norow'), 'guest/matched', 'a stay 200 days away: matched, answers guest');
select is(pg_temp.cka(pg_temp.v('o120a') ->> 'pass'), '{"ok": true, "state": "guest"}'::jsonb, 'past 120 checks a future stay still answers guest with no dates');
select pg_temp.mkrow('e1', 'matched', 'clear', 'ernestine', pg_temp.ev('zzn-ern'), pg_temp.today() - 10, pg_temp.today() - 6, interval '3 days', 120);
select is(pg_temp.cka(pg_temp.pass('e1')), '{"ok": true, "state": "closed"}'::jsonb, 'past 120 checks an ended stay answers closed, not active');
select pg_temp.mkrow('e2', 'matched', 'clear', 'sylvie', pg_temp.ev('zzn-k'), pg_temp.today(), pg_temp.today() + 3, interval '1 hour', 120);
select is(pg_temp.cka(pg_temp.pass('e2')), '{"ok": true, "state": "guest"}'::jsonb, 'past 120 checks an open stay with no live session answers guest (no keys, no token)');
update public.guide_name_signins set checks_day = pg_temp.today(), checks_n = 120 where pass_hash = encode(extensions.digest(pg_temp.v('z1b') ->> 'pass', 'sha256'), 'hex');
insert into _t values ('o120z', pg_temp.cka(pg_temp.v('z1b') ->> 'pass'));
select ok(pg_temp.v('o120z') ->> 'state' = 'active' and pg_temp.v('o120z') -> 'token' = 'null'::jsonb and pg_temp.hasv(pg_temp.v('o120z'), 'checkin_date'), 'past 120 checks a live session on an open stay: active, token null, keys');
select is(pg_temp.col(pg_temp.v('z1b') ->> 'pass', 'checks_n'), '120', 'and the counter stays at 120');

-- ---- F2 the guess limit also holds before a future match is stored; F6 the phone limit is applied when a token is minted ----
insert into _t values ('fg1', pg_temp.ga('Vxa Wzb', 'zzfut00001', '10.47.123.1')), ('fg2', pg_temp.ga('Vxc Wzd', 'zzfut00001', '10.47.123.1')), ('fg3', pg_temp.ga('Gideon', 'zzfut00001', '10.47.123.1'));
select is(pg_temp.col(pg_temp.v('fg3') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('fg3') ->> 'pass', 'level'), 'pending/held', 'two misses on the device, then a future stay: held for a tap, not stored as matched');
insert into _t values ('fa1', pg_temp.ga('Vxe Wzf', 'zzfut00002', '10.47.123.2')), ('fa2', pg_temp.ga('Vxg Wzh', 'zzfut00003', '10.47.123.2')), ('fa3', pg_temp.ga('Vxi Wzj', 'zzfut00004', '10.47.123.2')),
  ('fa4', pg_temp.ga('Gideon', 'zzfut00005', '10.47.123.2'));
select is(pg_temp.col(pg_temp.v('fa4') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('fa4') ->> 'pass', 'level'), 'pending/held', 'three misses on the address, then a future stay: held');
insert into _t select 'l' || g, pg_temp.ga('Lucinda', 'zzluc000' || g, '10.47.124.' || g) from generate_series(1, 8) g;
select is((select count(*)::int from _t where k ~ '^l[0-9]$' and v ->> 'state' = 'guest' and pg_temp.col(v ->> 'pass', 'status') = 'matched'), 8, 'eight phones typed a stay 5 days away: eight matched rows, no token');
update public.calendar_events set checkin_date = pg_temp.today(), checkout_date = pg_temp.today() + 2 where uid = 'zzn-luc';
insert into _t select 'lc' || g, pg_temp.cka(pg_temp.v('l' || g) ->> 'pass') from generate_series(1, 8) g;
select is((select count(*)::int from _t where k ~ '^lc[0-9]$' and pg_temp.hex64(v ->> 'token')), 6, 'the stay moves into the window: 6 phones get a token, not 8 (6 devices per stay)');
select is((select count(*)::int from _t where k ~ '^lc[0-9]$' and v ->> 'state' = 'guest'), 2, 'the other two answer guest');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where calendar_event_id = '$$ || pg_temp.ev('zzn-luc') || $$' and level = 'held' and status = 'pending'$$), '2'::jsonb, 'and are held for a tap');

-- ---- F3 the mode is read before any automatic mint ----
insert into _t values ('mdA', pg_temp.ga('Fenella', 'zzfen00001', '10.47.125.1')), ('mdB', pg_temp.ga('Zz Fen', 'zzfen00002', '10.47.125.2'));
insert into _t values ('mdB_ap', pg_temp.dec(pg_temp.rid(pg_temp.v('mdB') ->> 'pass'), 'approve', pg_temp.ev('zzn-fen')));
select is(pg_temp.v('mdB_ap') ->> 'status', 'approved', 'a name is approved for a stay that is not open yet');
update public.calendar_events set checkin_date = pg_temp.today(), checkout_date = pg_temp.today() + 2 where uid = 'zzn-fen';
select pg_temp.nop(pg_temp.mode('off'));
insert into _t values ('mdA1', pg_temp.cka(pg_temp.v('mdA') ->> 'pass')), ('mdB1', pg_temp.cka(pg_temp.v('mdB') ->> 'pass'));
select ok(pg_temp.v('mdA1') ->> 'state' = 'guest' and pg_temp.v('mdB1') ->> 'state' = 'guest', 'mode off: a matched row and an approved row get no token');
select is(pg_temp.sess(pg_temp.v('mdA') ->> 'pass') + pg_temp.sess(pg_temp.v('mdB') ->> 'pass'), 0::bigint, 'and no session was minted');
select pg_temp.nop(pg_temp.mode('approve_all'));
insert into _t values ('mdA2', pg_temp.cka(pg_temp.v('mdA') ->> 'pass')), ('mdB2', pg_temp.cka(pg_temp.v('mdB') ->> 'pass'));
select is(pg_temp.v('mdA2') ->> 'state' || '/' || pg_temp.col(pg_temp.v('mdA') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('mdA') ->> 'pass', 'level'), 'guest/pending/clear', 'approve_all: a matched row waits for a tap (pending, clear)');
select ok(pg_temp.v('mdB2') ->> 'state' = 'active' and pg_temp.hex64(pg_temp.v('mdB2') ->> 'token'), 'approve_all: an approved row still opens');
select pg_temp.nop(pg_temp.mode('on'));
select is(pg_temp.q($$select to_jsonb(public.guide_name_mode_v1())$$), '"on"'::jsonb, 'the mode is back on');

-- ---- F4 the 2,000 fuse counts distinct names per address, not the per-call rows ----
insert into public.guide_auth_attempts(client, tried_date, ok) select 'gnc:' || md5('zzfz'), null, false from generate_series(1, 2100);
insert into public.guide_auth_attempts(client, tried_date, ok) select 'gnd:' || md5('zzfd' || (g % 3)) || ':' || left(md5(g::text), 16) || ':m', null, false from generate_series(1, 20) g;
insert into _t values ('fz_a', pg_temp.ga('Sylvie', 'zzfz00001', '10.47.126.1'));
select is(pg_temp.v('fz_a') ->> 'state', 'active', 'one address making 2,100 calls does not stop a real guest from a fresh address (the fuse counts names)');
update public.guide_auth_attempts set at = now() - interval '40 hours' where client = 'gnc:' || md5('zzfz');

-- ---- F5 / A3.4 the same name from the same phone reuses its open row; people are counted once ----
insert into _t select 'rp' || g, pg_temp.ga('Zz Repeat', 'zzrep00001', '10.47.127.1') from generate_series(1, 25) g;
select is(pg_temp.q($$select count(*) from public.guide_name_signins where device_hash = md5('zzrep00001') and name_key = 'zz repeat'$$), '1'::jsonb, '25 calls of one name from one phone: one row');
select ok(pg_temp.col(pg_temp.v('rp1') ->> 'pass', 'id') is null and pg_temp.col(pg_temp.v('rp25') ->> 'pass', 'status') = 'pending', 'the row holds the newest pass; the first one is gone');
select is(pg_temp.cka(pg_temp.v('rp25') ->> 'pass'), '{"ok": true, "state": "guest"}'::jsonb, 'and the newest pass checks as guest');
create temp table _p(n jsonb);
grant all on _p to public;
insert into _p values (pg_temp.try('select public.guide_name_people_v1()'));
select pg_temp.nop(pg_temp.ga('Zz Nodev', null, '10.47.127.2'));
select pg_temp.nop(pg_temp.ga('Zz Nodev', null, '10.47.127.2'));
select pg_temp.nop(pg_temp.ga('Zz Nodev', null, '10.47.127.2'));
select is(pg_temp.q($$select count(*) from public.guide_name_signins where name_key = 'zz nodev'$$), '3'::jsonb, 'with no device id a new row is allowed each time');
select ok(pg_temp.num(pg_temp.try('select public.guide_name_people_v1()')) = pg_temp.num((select n from _p)) + 1, 'but the fuse counts that address and name once');
select ok(pg_temp.q($$select count(*) from public.guide_name_signins where name_key = 'zz nodev' and first_seen_at >= now() - interval '1 minute'$$) = '3'::jsonb, 'the three rows are all new');

update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';   -- earlier blocks must not use up the 40-name fuse of the block below
-- ---- F6 one phone retyping its name never uses up the stay''s phones ----
insert into _t select 'dl' || g, pg_temp.ga('Delphine', 'zzdel00001', '10.47.128.1') from generate_series(1, 3) g;
insert into _t values ('dlc', pg_temp.ga('Delphine', 'zzdel00002', '10.47.128.2'));
select is((select count(*)::int from _t where k ~ '^dl[0-9]$' and v ->> 'state' = 'active'), 3, 'one phone typing its name 3 times: every call opens (A6.4: a 7th in a day gets guest)');
select is(pg_temp.v('dlc') ->> 'state', 'active', 'and its companion (another phone) still opens');
insert into _t select 'dm' || g, pg_temp.ga('Delphine', 'zzdel00001', '10.47.128.1') from generate_series(1, 3) g;
insert into _t select 'dn' || g, pg_temp.ga('Delphine', 'zzdel0000' || g, '10.47.128.' || g) from generate_series(3, 6) g;
select is((select count(*)::int from _t where k ~ '^d[mn][0-9]$' and v ->> 'state' = 'active'), 7, 'six opens on one phone count as one phone: phones 3 to 6 of the stay still open');

update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';   -- earlier blocks must not use up the 40-name fuse of the block below
-- ---- F7 Block on a stranger''s held row never touches the real guest ----
insert into _t values ('bk_r', pg_temp.ga('Odile', 'zzodi00001', '10.47.129.1'));
insert into _t values ('bk_s1', pg_temp.ga('Vxk Wzl', 'zzodi00002', '10.47.129.2')), ('bk_s2', pg_temp.ga('Vxm Wzn', 'zzodi00002', '10.47.129.2')), ('bk_s', pg_temp.ga('Odile', 'zzodi00002', '10.47.129.2'));
select is(pg_temp.col(pg_temp.v('bk_s') ->> 'pass', 'level'), 'held', 'the stranger''s clear match is held');
insert into _t values ('bk_blk', pg_temp.dec(pg_temp.rid(pg_temp.v('bk_s') ->> 'pass'), 'block'));
select is((pg_temp.v('bk_blk') ->> 'affected')::int, 1, 'Block on the stranger''s row changes that row only');
insert into _t values ('bk_rck', pg_temp.cka(pg_temp.v('bk_r') ->> 'pass'));
select ok(pg_temp.v('bk_rck') ->> 'state' = 'active' and pg_temp.col(pg_temp.v('bk_r') ->> 'pass', 'status') = 'matched', 'the real guest''s pass still opens and her row is still matched');
select ok(pg_temp.alive(pg_temp.v('bk_r') ->> 'token'), 'and her token is live');
insert into _t values ('bk_re', pg_temp.dec(pg_temp.rid(pg_temp.v('bk_s') ->> 'pass'), 'reopen'));
select is(pg_temp.col(pg_temp.v('bk_r') ->> 'pass', 'status'), 'matched', 'Undo does not touch her either');
select is(pg_temp.col(pg_temp.v('bk_s') ->> 'pass', 'status'), 'pending', 'it puts the stranger''s row back to pending');
-- Block on a matched row: that row and the same name on the same stay only
insert into _t values ('bk_m', pg_temp.dec(pg_temp.rid(pg_temp.v('bk_r') ->> 'pass'), 'block'));
select ok((pg_temp.v('bk_m') ->> 'affected')::int = 1 and not pg_temp.alive(pg_temp.v('bk_r') ->> 'token'), 'Block on a real matched guest: her row and her token only');

update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';   -- earlier blocks must not use up the 40-name fuse of the block below
-- ---- F8 Approve does not reach pending rows the list hides (older than 24 hours) ----
insert into _t values ('hd_a', pg_temp.ga('Zz Hidden', 'zzhid00001', '10.47.130.1'));
select pg_temp.mkrow('b2', 'pending', 'none', 'zz hidden', null, null, null, interval '10 days');
insert into _t values ('hd_ap', pg_temp.dec(pg_temp.rid(pg_temp.v('hd_a') ->> 'pass'), 'approve', pg_temp.ev('zzn-g')));
select is((pg_temp.v('hd_ap') ->> 'affected')::int, 1, 'Approve changes the visible row only');
select is(pg_temp.col(pg_temp.pass('b2'), 'status'), 'pending', 'the 10-day-old row with the same name is not approved');

update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';   -- earlier blocks must not use up the 40-name fuse of the block below
-- ---- F9 / A3.7 undo of Approve closes the phones that got in through the approved name ----
insert into _t values ('is_a', pg_temp.ga('Zz Isolde', 'zziso00001', '10.47.131.1'));
insert into _t values ('is_ap', pg_temp.dec(pg_temp.rid(pg_temp.v('is_a') ->> 'pass'), 'approve', pg_temp.ev('zzn-iso')));
insert into _t values ('is_a1', pg_temp.cka(pg_temp.v('is_a') ->> 'pass'));
insert into _t values ('is_b', pg_temp.ga('Zz Isolde', 'zziso00002', '10.47.131.2')), ('is_d', pg_temp.ga('Isolde', 'zziso00003', '10.47.131.3'));
select pg_temp.mkrow('c2', 'approved', 'none', 'zz isolde', pg_temp.ev('zzn-ern'), pg_temp.today() - 10, pg_temp.today() - 6, interval '1 hour');
select ok(pg_temp.v('is_a1') ->> 'state' = 'active' and pg_temp.v('is_b') ->> 'state' = 'active' and pg_temp.v('is_d') ->> 'state' = 'active', 'before the undo: the approved phone, a phone typing the approved name and the real guest all open');
insert into _t values ('is_re', pg_temp.dec(pg_temp.rid(pg_temp.v('is_a') ->> 'pass'), 'reopen'));
select is(pg_temp.col(pg_temp.v('is_a') ->> 'pass', 'status'), 'pending', 'undo: the approved row is pending again');
insert into _t values ('is_b2', pg_temp.cka(pg_temp.v('is_b') ->> 'pass'));
select ok(pg_temp.v('is_b2') ->> 'state' = 'guest' and not pg_temp.alive(pg_temp.v('is_b') ->> 'token') and pg_temp.col(pg_temp.v('is_b') ->> 'pass', 'status') = 'pending',
          'undo: the phone that got in through the approved name goes back to pending, its token dead, the next check says guest');
select ok(pg_temp.col(pg_temp.v('is_d') ->> 'pass', 'status') = 'matched' and pg_temp.alive(pg_temp.v('is_d') ->> 'token'), 'undo: the guest whose own name matches the booking keeps her match and her token');
select is(pg_temp.col(pg_temp.pass('c2'), 'status'), 'approved', 'undo: the same name approved for another stay is not touched');

update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';   -- earlier blocks must not use up the 40-name fuse of the block below
-- ---- F10 / A3.8 a name typed before the booking exists opens when the booking arrives (under the guess limit) ----
insert into _t values ('lt_a', pg_temp.ga('Wystan', 'zzwys00001', '10.47.132.1'));
select is(pg_temp.col(pg_temp.v('lt_a') ->> 'pass', 'level'), 'none', 'no booking yet: pending level none');
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-wys', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Wystan Lowell', 'confirmed', 'Reserved');
insert into _t values ('lt_c', pg_temp.cka(pg_temp.v('lt_a') ->> 'pass'));
select ok(pg_temp.v('lt_c') ->> 'state' = 'active' and pg_temp.hex64(pg_temp.v('lt_c') ->> 'token'), 'the booking syncs late: the next check opens');
-- but not when the phone has been guessing (own name is not counted as a miss, the others are)
insert into _t values ('lt_g1', pg_temp.ga('Vxo Wzp', 'zzwys00002', '10.47.132.2')), ('lt_g2', pg_temp.ga('Vxq Wzr', 'zzwys00002', '10.47.132.2')), ('lt_g3', pg_temp.ga('Hesper', 'zzwys00002', '10.47.132.2'));
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-hes', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Hesper Quill', 'confirmed', 'Reserved');
insert into _t values ('lt_gc', pg_temp.cka(pg_temp.v('lt_g3') ->> 'pass'));
select is(pg_temp.v('lt_gc') ->> 'state', 'guest', 'a phone that already missed twice does not open on a late booking (held)');

-- ---- F12 the Staff stays list shows a guest whose first stay has ended, by the chain end ----
insert into _t values ('st3', pg_temp.staff());
select ok((select bool_or((e ->> 'calendar_event_id')::uuid = pg_temp.ev('zzn-nig1') and (e ->> 'checkout_date')::date = pg_temp.today() + 2) from jsonb_array_elements(pg_temp.v('st3') -> 'stays') e), 'Staff stays: a chained guest whose first leg ended is listed, with the chain end as check-out');
select is((select count(*)::int from jsonb_array_elements(pg_temp.v('st3') -> 'stays') e where (e ->> 'calendar_event_id')::uuid = pg_temp.ev('zzn-nig2')), 0, 'and the second leg is not listed on its own');

-- ---- F15 Undo of Block restarts the 24 hour pass; decided answers ----
select pg_temp.mkrow('a2', 'pending', 'none', 'zz stale', null, null, null, interval '30 hours');
insert into _t values ('sl_b', pg_temp.dec(pg_temp.rid(pg_temp.pass('a2')), 'block'));
insert into _t values ('sl_ap', pg_temp.dec(pg_temp.rid(pg_temp.pass('a2')), 'approve', pg_temp.ev('zzn-g')));
insert into _t values ('sl_r', pg_temp.dec(pg_temp.rid(pg_temp.pass('a2')), 'reopen'));
insert into _t values ('sl_ck', pg_temp.cka(pg_temp.pass('a2')));
select is(pg_temp.v('sl_b') ->> 'status', 'blocked', 'a pending row older than 24 hours can be blocked');
select ok(pg_temp.v('sl_ap') ->> 'ok' = 'false' and pg_temp.v('sl_ap') ->> 'reason' = 'decided' and pg_temp.v('sl_ap') ->> 'status' = 'blocked', 'Approve on a blocked row answers decided');
select ok(pg_temp.col(pg_temp.pass('a2'), 'first_seen_at')::timestamptz > now() - interval '1 minute', 'Undo restarts the 24 hour clock');
select is(pg_temp.v('sl_ck') ->> 'state', 'guest', 'and the next check says guest, not closed');
insert into _t values ('sl_b1', pg_temp.dec(pg_temp.rid(pg_temp.pass('a2')), 'block'));
insert into _t values ('sl_b2', pg_temp.dec(pg_temp.rid(pg_temp.pass('a2')), 'block'));
select ok(pg_temp.v('sl_b1') ->> 'already' = 'false' and pg_temp.v('sl_b2') ->> 'already' = 'true', 'Block twice (double tap): the second answers already');
select pg_temp.mkrow('a3', 'ended', 'none', 'zz gone', null, null, null, interval '1 hour');
select is(pg_temp.dec(pg_temp.rid(pg_temp.pass('a3')), 'block') ->> 'reason', 'decided', 'Block on an ended row answers decided');

-- ---- F14 / F16 / filler order: what the Staff list shows ----
select pg_temp.mkrow('b1', 'pending', 'clear', 'benjamin hale', pg_temp.ev('zzn-g'), pg_temp.today(), pg_temp.today() + 3, interval '23 hours 50 minutes');
update public.guide_name_signins set first_seen_at = now() - interval '23 hours 59 minutes' where pass_hash = encode(extensions.digest(pg_temp.v('p7') ->> 'pass', 'sha256'), 'hex');
select pg_temp.mkrow(lpad(g::text, 2, '0'), 'pending', 'none', 'zzreal' || chr(97 + (g - 10) / 26) || chr(97 + (g - 10) % 26), null, null, null, interval '1 hour') from generate_series(10, 40) g;
insert into _t values ('st4', pg_temp.staff());
select is(jsonb_array_length(pg_temp.v('st4') -> 'names'), 20, 'the list holds 20 names');
select is((select e ->> 'typed_name' from jsonb_array_elements(pg_temp.v('st4') -> 'names') e where e ->> 'id' = pg_temp.rid(pg_temp.pass('b1'))), 'Benjamin Hale', 'a row with no typed text shows the name that was typed (not the booking''s first name)');
select is((select e ->> 'note' from jsonb_array_elements(pg_temp.v('st4') -> 'names') e where e ->> 'id' = pg_temp.rid(pg_temp.pass('b1'))), 'Matches a booking.', 'and its note does not claim approve-all mode when it is not on');
select is((select e ->> 'note' from jsonb_array_elements(pg_temp.v('st4') -> 'names') e where e ->> 'id' = pg_temp.rid(pg_temp.v('p7') ->> 'pass')), 'Many phones for this stay today.', 'a row held by the 6-phone limit says so');
select is((select count(*)::int from jsonb_array_elements(pg_temp.v('st4') -> 'names') e where e ->> 'typed_name' in ('Guest', 'Test', 'Admin')), 0, 'with 20 real names waiting, no filler name takes a place');

-- =============================================================================================================================================
-- 12b. Clean-up round for audit A round 2 (14 findings, amendment A4)
-- =============================================================================================================================================
update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';   -- the 40-name fuse below must start from an empty day

-- ---- r2-2 / A4.2: the tap on the 7th phone held by the 6-phone cap opens it ----
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-sv', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 3, 'Cornelius Pennywhistle', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t select 'sv' || g, pg_temp.g('Cornelius', 'zzsv000' || g, '10.47.151.1') from generate_series(1, 7) g;
reset role;
select is(pg_temp.v('sv7') ->> 'state' || '/' || pg_temp.col(pg_temp.v('sv7') ->> 'pass', 'level'), 'guest/held', 'six phones open the stay, the 7th is held');
insert into _t values ('sv_ap', pg_temp.dec(pg_temp.rid(pg_temp.v('sv7') ->> 'pass'), 'approve'));
insert into _t values ('sv_ck', pg_temp.cka(pg_temp.v('sv7') ->> 'pass'));
select is(pg_temp.v('sv_ap') ->> 'status', 'approved', 'the admin approves the 7th phone');
select ok(pg_temp.v('sv_ck') ->> 'state' = 'active' and pg_temp.hex64(pg_temp.v('sv_ck') ->> 'token') and pg_temp.alive(pg_temp.v('sv_ck') ->> 'token'), 'and the next check opens it with a token: the approval is not stopped by the 6-phone cap');

-- ---- r2-3 / A4.3 / A4.5: a long name with the Ma. expansion never raises to the guest ----
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-ma', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Ma. Theresa Concepcion Villanueva Delacruz', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t values ('ma_a', pg_temp.g('Ma. Cristina Evangeline Dela Cruz Santos', 'zzma000001', '10.47.152.1'));
insert into _t values ('ma_b', pg_temp.g('Ma. Theresa Concepcion Villanueva Delacruz', 'zzma000002', '10.47.152.2'));
reset role;
select ok(pg_temp.v('ma_a') ->> 'err' is null and pg_temp.v('ma_a') ->> 'state' = 'guest' and char_length(pg_temp.col(pg_temp.v('ma_a') ->> 'pass', 'name_key')) between 30 and 40, '"Ma. Cristina Evangeline Dela Cruz Santos" (40 characters) is stored with a key of at most 40, no error');
select ok(pg_temp.v('ma_b') ->> 'err' is null and pg_temp.v('ma_b') ->> 'state' = 'active', 'the same long name on the booking still opens it');

-- ---- r2-5 / A4.5: a one-letter anchor or a one-letter sound form never makes a Clear ----
select is(public.guide_name_rate_v1('Jj', 'J Santos'), 0, '"Jj" does not open "J Santos"');
select is(public.guide_name_rate_v1('Ah', 'A Reyes'), 0, '"Ah" does not open "A Reyes"');
select is(public.guide_name_rate_v1('Maria J Santos', 'Maria J Santos'), 2, 'a middle initial typed as on the booking is still clear');
select is(public.guide_name_rate_v1('Jhon', 'John Santos'), 2, 'Jhon still opens John Santos');

-- ---- r2-6 / A4.4: any other script is level none with a row and an alert ----
select pg_temp.as_anon();
insert into _t values ('sc1', pg_temp.g(U&'\0531\0580\0561\0574', 'zzsc000001', '10.47.153.1')),
  ('sc2', pg_temp.g(U&'\10D2\10D8\10DD\10E0\10D2\10D8', 'zzsc000002', '10.47.153.2')),
  ('sc3', pg_temp.g(U&'\1007\1031\102C', 'zzsc000003', '10.47.153.3')),
  ('sc4', pg_temp.g(U&'\179F\17BB\1782\17B6', 'zzsc000004', '10.47.153.4')),
  ('sc5', pg_temp.g(U&'\FF2D\FF41\FF52\FF49\FF41', 'zzsc000005', '10.47.153.5')),
  ('sc6', pg_temp.g(U&'\0110\1ED7', 'zzsc000006', '10.47.153.6'));
reset role;
select is((select count(*)::int from _t where k ~ '^sc[0-9]$' and pg_temp.col(v ->> 'pass', 'status') = 'pending' and pg_temp.col(v ->> 'pass', 'level') = 'none'), 6,
  'Armenian, Georgian, Burmese, Khmer, full-width and Vietnamese names each get a pending row at level none');

-- ---- r2-8 / A4.1 of A3.1: a pending row past 24 hours answers closed even over its 120 checks ----
select pg_temp.mkrow('f0', 'pending', 'none', 'zzover name', null, null, null, interval '25 hours', 120);
insert into _t values ('ov1', pg_temp.cka(pg_temp.pass('f0')));
select is(pg_temp.v('ov1') ->> 'state', 'closed', 'a pending row past 24 hours over 120 checks answers closed');
select is(pg_temp.col(pg_temp.pass('f0'), 'status'), 'pending', 'and writes nothing while over the check cap');

-- ---- r2-9: approve_all keeps no typed text on a row it sets to level clear ----
select pg_temp.as_anon();
insert into _t values ('ac0', pg_temp.g('Zzlatecomer', 'zzac000001', '10.47.154.1'));
reset role;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('ac_m', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'approve_all')));
reset role;
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-ac', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Zzlatecomer Quill', 'confirmed', 'Reserved');
insert into _t values ('ac1', pg_temp.cka(pg_temp.v('ac0') ->> 'pass'));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('ac_m2', pg_temp.try(format('select public.staff_guide_name_mode_v1(%L)', 'on')));
reset role;
select is(pg_temp.col(pg_temp.v('ac0') ->> 'pass', 'level'), 'clear', 'approve_all: a late booking sets the pending row to level clear');
select is(pg_temp.col(pg_temp.v('ac0') ->> 'pass', 'typed_name'), null, 'and the typed text is gone (a clear row stores none)');

-- ---- r2-10 / A4.6: Block of an approved name ends a phone that matched only through it ----
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-bk', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 3, 'Mirabel Thornfield', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t values ('bk_a', pg_temp.g('Karlo', 'zzbk000001', '10.47.155.1'));
reset role;
insert into _t values ('bk_ap', pg_temp.dec(pg_temp.rid(pg_temp.v('bk_a') ->> 'pass'), 'approve', pg_temp.ev('zzn-bk')));
select pg_temp.as_anon();
insert into _t values ('bk_b', pg_temp.g('Carlo', 'zzbk000002', '10.47.155.2'));
reset role;
select ok(pg_temp.v('bk_b') ->> 'state' = 'active' and pg_temp.alive(pg_temp.v('bk_b') ->> 'token'), 'a second phone opens through the approved sound-alike name');
insert into _t values ('bk_bl', pg_temp.dec(pg_temp.rid(pg_temp.v('bk_a') ->> 'pass'), 'block'));
select ok(not pg_temp.alive(pg_temp.v('bk_b') ->> 'token'), 'Block of the approved name ends that phone''s session');
select is(pg_temp.col(pg_temp.v('bk_b') ->> 'pass', 'status'), 'pending', 'and its row goes back to pending');

-- ---- r2-11 / A4.7: a retype ends or reuses this phone's old row ----
select pg_temp.as_anon();
insert into _t values ('rt0', pg_temp.g('Zzretype', 'zzrt000001', '10.47.156.1'));
reset role;
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary)
values (pg_temp.dp(), 'zzn-rt', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Zzretype Holloway', 'confirmed', 'Reserved'),
       (pg_temp.dp(), 'zzn-rf', 'airbnb', pg_temp.today() + 20, pg_temp.today() + 22, 'Zzfuture Pendleton', 'confirmed', 'Reserved');
select pg_temp.as_anon();
insert into _t values ('rt1', pg_temp.g('Zzretype', 'zzrt000001', '10.47.156.1'));
insert into _t select 'rf' || g, pg_temp.g('Zzfuture', 'zzrf000001', '10.47.156.2') from generate_series(1, 5) g;
reset role;
select is(pg_temp.v('rt1') ->> 'state', 'active', 'the retype after the booking arrived opens');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where name_key = 'zzretype' and status = 'pending'$$), '0'::jsonb, 'and the old pending row is gone from the Staff list');
select is(pg_temp.cka(pg_temp.v('rt0') ->> 'pass') ->> 'state', 'closed', 'the old pass answers closed');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where name_key = 'zzfuture'$$), '1'::jsonb, 'five calls for a booking more than 3 days away from one phone make one matched row');

-- ---- r2-12: a suffix after a comma is dropped ----
select is(public.guide_name_rate_v1('Juan', 'Santos, Juan, Jr'), 2, '"Juan" opens "Santos, Juan, Jr"');
select is(public.guide_name_rate_v1('Juan', 'Juan Santos, MD'), 2, '"Juan" opens "Juan Santos, MD"');
select is(public.guide_name_rate_v1('Juan Santos', 'Juan Santos, CPA'), 2, '"Juan Santos" opens "Juan Santos, CPA"');
select is(public.guide_name_rate_v1('Santos', 'Santos, Juan, Jr'), 1, 'and a surname alone stays near');

-- ---- r2-13 / A4.5: Clear compares at most the first 6 typed words ----
select is(public.guide_name_rate_v1('maria maria maria maria maria maria zzzz', 'Maria Santos'), 2, 'the 7th typed word is not compared');

-- ---- r2-1 / A4.1: fuse 1 counts one address and one name once, however many device ids it invents ----
select pg_temp.as_anon();
insert into _t select 'rot' || g, pg_temp.g('Zzrotname', 'zzrot' || lpad(g::text, 5, '0'), '10.47.150.1') from generate_series(1, 25) g;
reset role;
update public.guide_auth_attempts set at = at - interval '16 minutes' where client like 'gnc:%';
select pg_temp.as_anon();
insert into _t select 'rotb' || g, pg_temp.g('Zzrotname', 'zzrot' || lpad((g + 25)::text, 5, '0'), '10.47.150.1') from generate_series(1, 25) g;
insert into _t values ('rot_real', pg_temp.g('Zzrealwalker', 'zzrot90001', '10.47.150.2'));
reset role;
insert into _t values ('rot_st', pg_temp.staff());
select is(pg_temp.v('rot_st') ->> 'fuse', 'false', 'one address and one name with 50 invented device ids does not blow the 40 fuse');
select isnt(pg_temp.col(pg_temp.v('rot_real') ->> 'pass', 'id'), null, 'and the next real unmatched guest still gets a row and an alert');

-- ---- r3 / A6: round 3 of audit A ----
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary) values
  (pg_temp.dp(), 'zzn-a6lk', 'airbnb', pg_temp.today(), pg_temp.today() + 3, U&'Zluka Kova\010D', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-a6mr', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Zmaria Zantos', 'confirmed', 'Reserved'),
  (pg_temp.dp(), 'zzn-a6rt', 'airbnb', pg_temp.today() - 1, pg_temp.today() + 2, 'Zqretype Quimble', 'confirmed', 'Reserved');

-- A6.2: European Latin letters are folded the same way on both sides and stay ordinary names
select ok(public.guide_name_rate_v1(t, n) = e, 'A6.2 rate ' || e || ': "' || t || '" vs "' || n || '"')
  from (values
    (U&'Zluka Kova\010D', 'Zluka Kovac', 2), ('Zluka Kovac', U&'Zluka Kova\010D', 2), (U&'Zluka Kova\010D', U&'Zluka Kova\010D', 2),
    (U&'\0141ukasz Nowak', 'Lukasz Nowak', 2), (U&'\00D8yvind Hansen', 'Oyvind Hansen', 2), (U&'Ze\00DFa Quirk', 'Zessa Quirk', 2)
  ) as x(t, n, e);
insert into _t values ('a6_lk1', pg_temp.ga(U&'Zluka Kova\010D', 'zza6lk0001', '10.47.160.1')), ('a6_lk2', pg_temp.ga('Zluka Kovac', 'zza6lk0002', '10.47.160.2')),
  ('a6_mr1', pg_temp.ga(U&'Zmaria \674E', 'zza6mr0001', '10.47.160.3'));
select is(pg_temp.v('a6_lk1') ->> 'state', 'active', 'A6.2 "Zluka Kovač" typed opens the booking spelled the same');
select is(pg_temp.v('a6_lk2') ->> 'state', 'active', 'A6.2 and "Zluka Kovac" opens it too');
-- A6.7: an approved mixed-script name never becomes a name source for its stay
select ok((select bool_or(prosrc like '%s.name_key ~ ''^[a-z ]+$''%') from pg_proc where proname = 'guide_name_classify_v1'), 'A6.7 only plain a-z approved names feed the classifier');
-- A6.2: a mixed-script name never opens by itself, on entry or on check
select is(pg_temp.v('a6_mr1') ->> 'state', 'guest', 'A6.2 "Zmaria" plus a Chinese character does not open "Zmaria Zantos" on entry');
select is(coalesce(pg_temp.col(pg_temp.v('a6_mr1') ->> 'pass', 'status'), 'norow') || '/' || coalesce(pg_temp.col(pg_temp.v('a6_mr1') ->> 'pass', 'level'), 'norow'), 'pending/none', 'A6.2 it makes a pending row at level none');
insert into _t values ('a6_mr1c', pg_temp.cka(pg_temp.v('a6_mr1') ->> 'pass'));
select is(pg_temp.v('a6_mr1c') ->> 'state', 'guest', 'A6.2 and the first check does not open it either');
select is(pg_temp.col(pg_temp.v('a6_mr1') ->> 'pass', 'status') || '/' || pg_temp.col(pg_temp.v('a6_mr1') ->> 'pass', 'level') || '/' || pg_temp.sess(pg_temp.v('a6_mr1') ->> 'pass'), 'pending/none/0', 'A6.2 the row stays pending at level none with no session');

-- A6.3: typed_name holds letters and spaces only, in the constraint and in the function
create function pg_temp.typed_ok(p text) returns text language plpgsql security definer as $f$
begin
  insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, pass_hash)
  values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'ended', 'none', p, 'zza6', encode(extensions.digest(gen_random_uuid()::text, 'sha256'), 'hex'));
  return 'ok';
exception when check_violation then return 'refused';
end $f$;
grant execute on function pg_temp.typed_ok(text) to public;
select ok(pg_temp.typed_ok('Zq' || c || 'ab') = e, 'A6.3 constraint, ' || l || ': ' || e)
  from (values
    ('multiplication sign', U&'\00D7', 'refused'), ('division sign', U&'\00F7', 'refused'), ('Arabic-Indic digit', U&'\0663', 'refused'), ('Devanagari digit', U&'\0967', 'refused'),
    ('Thai digit', U&'\0E53', 'refused'), ('Burmese digit', U&'\1041', 'refused'), ('Khmer digit', U&'\17E1', 'refused'), ('Armenian comma', U&'\055D', 'refused'),
    ('Arabic comma', U&'\060C', 'refused'), ('Greek question mark', U&'\037E', 'refused'), ('katakana middle dot', U&'\30FB', 'refused'),
    ('Hangul filler', U&'\115F', 'refused'), ('Khmer inherent vowel', U&'\17B4', 'refused'), ('Arabic letter mark', U&'\061C', 'refused'),
    ('Latin letters with marks', U&'\0141\010D', 'ok'), ('Cyrillic letters', U&'\0418\0432', 'ok'), ('Thai letters', U&'\0E2A\0E21', 'ok')
  ) as x(l, c, e);
insert into _t select 'a6tc' || i, pg_temp.ga('Zqwx' || c || 'ab', 'zza6tc' || lpad(i::text, 4, '0'), '10.47.161.' || i)
  from (values (1, U&'\00D7'), (2, U&'\00F7'), (3, U&'\0663'), (4, U&'\0967'), (5, U&'\0E53'), (6, U&'\1041'), (7, U&'\17E1'), (8, U&'\055D'),
               (9, U&'\060C'), (10, U&'\037E'), (11, U&'\30FB'), (12, U&'\115F'), (13, U&'\17B4'), (14, U&'\061C')) as y(i, c);
select is(pg_temp.col(pg_temp.v('a6tc' || i) ->> 'pass', 'typed_name'), 'Zqwxab', 'A6.3 function, class ' || i || ': the character is not kept in typed_name')
  from generate_series(1, 14) i;

-- A6.4: a retype respects 6 tokens a day per device and stay
insert into _t select 'a6r' || g, pg_temp.ga('Zqretype', 'zza6rt0001', '10.47.160.4') from generate_series(1, 8) g;
insert into _t values ('a6rb', pg_temp.ga('Zqretype', 'zza6rt0002', '10.47.160.5'));
select is((select string_agg(v ->> 'state', ',' order by k) from _t where k ~ '^a6r[0-9]$'), 'active,active,active,active,active,active,guest,guest', 'A6.4 retyping one name from one phone: 6 tokens, then guest');
select is(pg_temp.q($$select count(*) from public.guide_sessions s join public.guide_name_signins n on n.id = s.name_signin_id where n.device_hash = md5('zza6rt0001')$$), '6'::jsonb, 'A6.4 and the phone holds 6 sessions, not 8');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where device_hash = md5('zza6rt0001')$$), '1'::jsonb, 'A6.4 on one row');
select is(pg_temp.v('a6rb') ->> 'state', 'active', 'A6.4 another phone on the same stay still opens');
-- A7.1: a phone that lost its token gets a fresh one with its pass; the old token dies; the day's limit holds
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary) values
  (pg_temp.dp(), 'zza7-need', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Zqneeda Zed', 'confirmed', 'Reserved');
insert into _t values ('a7a', pg_temp.ga('Zqneeda', 'zza7nd0001', '10.47.170.1'));
insert into _t values ('a7p', pg_temp.ckn(pg_temp.v('a7a') ->> 'pass', false));
select is(pg_temp.v('a7p') ->> 'state' || '/' || coalesce(pg_temp.v('a7p') ->> 'token', 'null'), 'active/null', 'A7.1 without need a held session answers active with no token');
insert into _t values ('a7n', pg_temp.ckn(pg_temp.v('a7a') ->> 'pass', true));
select ok(pg_temp.v('a7n') ->> 'state' = 'active' and length(pg_temp.v('a7n') ->> 'token') > 20 and pg_temp.v('a7n') ->> 'token' <> pg_temp.v('a7a') ->> 'token', 'A7.1 with need the phone gets a fresh token');
select is(pg_temp.secrets(pg_temp.v('a7n') ->> 'token') ->> 'ok', 'true', 'A7.1 the fresh token works');
select is(pg_temp.secrets(pg_temp.v('a7a') ->> 'token') ->> 'ok', 'false', 'A7.1 and the lost one is dead');
insert into _t select 'a7m' || g, pg_temp.ckn(pg_temp.v('a7a') ->> 'pass', true) from generate_series(1, 6) g;
select is((select count(*)::int from _t where k ~ '^a7m[0-9]$' and v ->> 'token' is not null), 4, 'A7.1 six tokens a day in all, then active with no token');
select is((select count(*)::int from _t where k ~ '^a7m[0-9]$' and v ->> 'state' = 'active'), 6, 'A7.1 and never guest');
select is(pg_temp.sess(pg_temp.v('a7a') ->> 'pass'), 1::bigint, 'A7.1 over the limit the last token is left alive');
select is(pg_temp.ckn(repeat('0', 64), true) ->> 'state', 'guest', 'A7.1 an unknown pass with need answers guest');
insert into _t values ('a7b', pg_temp.ga('Zqneeda', 'zza7nd0002', '10.47.170.2'));
update public.guide_name_signins set status = 'blocked', block_until = now() + interval '1 day' where device_hash = md5('zza7nd0002');
select is(pg_temp.ckn(pg_temp.v('a7b') ->> 'pass', true) ->> 'state', 'blocked', 'A7.1 need never opens a blocked name');
insert into _t values ('a7c', pg_temp.ga('Zqneeda', 'zza7nd0003', '10.47.170.3'));
update public.guide_name_signins set status = 'approved' where device_hash = md5('zza7nd0003');
update public.calendar_events set status = 'cancelled' where uid = 'zza7-need';
select is(pg_temp.ckn(pg_temp.v('a7c') ->> 'pass', true) ->> 'state', 'guest', 'A7.1 nor a cancelled stay');
update public.calendar_events set status = 'confirmed' where uid = 'zza7-need';
select ok(pg_temp.ckn(pg_temp.v('a7c') ->> 'pass', true) ->> 'token' is not null, 'A7.1 an approved name recovers too');
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary) values
  (pg_temp.dp(), 'zza7-prb', 'airbnb', pg_temp.today(), pg_temp.today() + 3, 'Zqprobe Zed', 'confirmed', 'Reserved');
insert into _t values ('pa', pg_temp.ga('Zqprobe', 'zzprb00001', '10.47.171.1'));
insert into _t values ('pc', pg_temp.ga('Zqprobe', 'zzprb00002', '10.47.171.2'));
select ok(pg_temp.ckn(pg_temp.v('pa')->>'pass', null)->'token' = 'null'::jsonb, 'A7.1 audit: null need');
update public.app_settings set value = '"off"' where key='guide_name_mode';
select is(pg_temp.ckn(pg_temp.v('pa')->>'pass', true)->'token', 'null'::jsonb, 'A7.1 audit: off');
update public.app_settings set value = '"approve_all"' where key='guide_name_mode';
select is(pg_temp.ckn(pg_temp.v('pa')->>'pass', true)->'token', 'null'::jsonb, 'A7.1 audit: approve_all matched');
select is(pg_temp.secrets(pg_temp.v('pa')->>'token')->>'ok','true','A7.1 audit: old alive');
update public.guide_name_signins set status='approved' where device_hash=md5('zzprb00002');
select ok(pg_temp.ckn(pg_temp.v('pc')->>'pass', true)->>'token' is not null, 'A7.1 audit: approve_all approved mints');
select is((select count(*)::int from public.guide_sessions s join public.guide_name_signins n on n.id=s.name_signin_id where n.device_hash=md5('zzprb00002') and s.via='approved' and s.expires_at>now()),1,'A7.1 audit: via approved');
update public.app_settings set value = '"on"' where key='guide_name_mode';
update public.guide_name_signins set checks_n=120 where device_hash=md5('zzprb00001');
select is(pg_temp.ckn(pg_temp.v('pa')->>'pass', true)->'token', 'null'::jsonb, 'A7.1 audit: over 120');
update public.guide_name_signins set checks_n=1 where device_hash=md5('zzprb00001');
insert into public.guide_sessions(token_hash, thread_id, expires_at) select md5('prb'||g)||md5('x'||g), (select s.thread_id from public.guide_sessions s join public.guide_name_signins n on n.id=s.name_signin_id where n.device_hash=md5('zzprb00001') limit 1), now()+interval '1 day' from generate_series(1,17) g;
select is(pg_temp.ckn(pg_temp.v('pa')->>'pass', true)->>'state', 'active', 'A7.1 audit: 20 cap');
select is(pg_temp.secrets(pg_temp.v('pa')->>'token')->>'ok','true','A7.1 audit: 20 cap old alive');
select is((select count(*)::int from public.guide_sessions where token_hash in (select md5('prb'||g)||md5('x'||g) from generate_series(1,17) g) and expires_at>now()),17,'A7.1 audit: code sessions untouched');
select is((select count(distinct thread_id)::int from public.guide_sessions s join public.guide_name_signins n on n.id=s.name_signin_id where n.device_hash in (md5('zzprb00001'),md5('zzprb00002'))),1,'A7.1 audit: one thread');
select is((select count(*)::int from pg_proc where proname='guide_name_check_v1'),1,'A7.1 audit: no overload');
-- a fourth token in one day with no live session (the old limit was 3)
update public.guide_sessions set expires_at = now() where name_signin_id in (select id from public.guide_name_signins where device_hash = md5('zza7nd0003'));
insert into _t values ('a7d3', pg_temp.ckn(pg_temp.v('a7c') ->> 'pass', false));
update public.guide_sessions set expires_at = now() where name_signin_id in (select id from public.guide_name_signins where device_hash = md5('zza7nd0003'));
insert into _t values ('a7d4', pg_temp.ckn(pg_temp.v('a7c') ->> 'pass', false));
select ok(pg_temp.v('a7d3') ->> 'token' is not null and pg_temp.v('a7d4') ->> 'token' is not null, 'A7.1 a third and fourth token of the day still open when no session is live');

-- A6.1 / A4.3: a lock wait or a deadlock never raises to the guest: slow_down from both functions
create function public.zz_a6_boom() returns trigger language plpgsql as $f$
begin
  if coalesce(current_setting('zz.a6', true), '') <> '' then raise exception 'zz boom' using errcode = current_setting('zz.a6'); end if;
  return new;
end $f$;
create trigger zz_a6_t1 before insert on public.guide_auth_attempts for each row execute function public.zz_a6_boom();
create trigger zz_a6_t2 before update on public.guide_name_signins for each row execute function public.zz_a6_boom();
insert into _t values ('a6_lkp', pg_temp.ga('Zqretype', 'zza6rt0003', '10.47.160.6'));
select set_config('zz.a6', '40P01', true);
insert into _t values ('a6_dl_n', pg_temp.ga('Zqsomeone Else', 'zza6dl0001', '10.47.162.1')), ('a6_dl_c', pg_temp.cka(pg_temp.v('a6_lkp') ->> 'pass'));
select set_config('zz.a6', '55P03', true);
insert into _t values ('a6_lt_n', pg_temp.ga('Zqsomeone Else', 'zza6dl0002', '10.47.162.2')), ('a6_lt_c', pg_temp.cka(pg_temp.v('a6_lkp') ->> 'pass'));
select set_config('zz.a6', '', true);
drop trigger zz_a6_t1 on public.guide_auth_attempts;
drop trigger zz_a6_t2 on public.guide_name_signins;
drop function public.zz_a6_boom();
select is(pg_temp.v('a6_dl_n') ->> 'outcome', 'slow_down', 'A6.1 a deadlock in guide_name_v1 answers slow_down');
select is(pg_temp.v('a6_lt_n') ->> 'outcome', 'slow_down', 'A6.1 a lock timeout in guide_name_v1 answers slow_down');
select is(pg_temp.v('a6_dl_c') ->> 'outcome', 'slow_down', 'A6.1 a deadlock in guide_name_check_v1 answers slow_down');
select is(pg_temp.v('a6_lt_c') ->> 'outcome', 'slow_down', 'A6.1 a lock timeout in guide_name_check_v1 answers slow_down');

-- A4.3 / A6.5: every key is cut to 40 after the last expansion
select ok(char_length(array_to_string(public.guide_name_words_v1('Ma ' || repeat('x', 39)), ' ')) <= 40, 'A6.5 "Ma" growing to "maria" does not push the key past 40');
select ok(position('left(lower(v_typed), 40)' in (select prosrc from pg_proc where oid = 'public.guide_name_v1(text,text)'::regprocedure)) > 0, 'A6.5 the key of a name in another script is cut to 40');

update public.guide_name_signins set first_seen_at = first_seen_at - interval '3 days' where status <> 'matched';   -- the rows above must not count towards the fuse below

-- =============================================================================================================================================
-- 13. Fuses: 40 pending rows in 24 hours, 2,000 gn rows in 24 hours (last: they add many rows)
-- =============================================================================================================================================
insert into _t values ('fu_rp0', pg_temp.ga('Zz Reopen', 'zzrpo00001', '10.47.133.1'));
insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, pass_hash, device_hash, addr_key, first_seen_at)
select pg_temp.dp(), 'pending', 'none', 'Zzfuse', 'zzfuse' || g, encode(extensions.digest('zz471-fuse-' || g, 'sha256'), 'hex'), md5('fd' || g), md5('fa' || g), now()
  from generate_series(1, 40) g;
select pg_temp.as_anon();
insert into _t values ('fu1', pg_temp.g('Zz Over Fuse', 'zzdev00080', '10.47.93.1'));
insert into _t values ('fu2', pg_temp.g('Sylvie', 'zzdev00081', '10.47.93.2'));
reset role;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('fu_st', pg_temp.try('select public.staff_guide_names_v1()'));
reset role;
select is(pg_temp.col(pg_temp.v('fu1') ->> 'pass', 'id'), null, 'past 40 pending rows an unmatched name stores no row');
select is(pg_temp.v('fu1') ->> 'state', 'guest', 'and answers guest');
select ok(pg_temp.v('fu2') ->> 'state' = 'active', 'a clear match from an address under its caps is served while the first fuse is blown');
select is(pg_temp.v('fu_st') ->> 'fuse', 'true', 'staff sees fuse true');
-- a repeated name from a phone that already has an open row still takes its new pass on that row while the first fuse is blown (A3.4)
insert into _t values ('fu_rp', pg_temp.ga('Zz Reopen', 'zzrpo00001', '10.47.133.1'));
select ok(pg_temp.col(pg_temp.v('fu_rp0') ->> 'pass', 'id') is null and pg_temp.col(pg_temp.v('fu_rp') ->> 'pass', 'status') = 'pending', 'with the first fuse blown, a phone that already has an open row gets its new pass on that row, and the old pass is gone');
select is(pg_temp.q($$select count(*) from public.guide_name_signins where name_key = 'zz reopen' and device_hash = md5('zzrpo00001')$$), '1'::jsonb, 'and the row count did not grow');
select pg_temp.nop(pg_temp.ga('Zz Reopen Two', 'zzrpo00002', '10.47.133.2'));
select is(pg_temp.q($$select count(*) from public.guide_name_signins where name_key = 'zz reopen two' and device_hash = md5('zzrpo00002')$$), '0'::jsonb, 'while another phone with a new name still stores nothing (the fuse holds)');

insert into public.guide_auth_attempts(client, tried_date, ok) select 'gna:' || md5('fz' || g) || ':aaaaaaaaaaaaaaaa:m', null, false from generate_series(1, 2000) g;
select pg_temp.as_anon();
insert into _t values ('fz1', pg_temp.g('Sylvie', 'zzdev00090', '10.47.94.1'));
insert into _t values ('fz2', pg_temp.g('Sylvie', 'zzdev00091', '10.47.30.1'));
reset role;
select is(pg_temp.v('fz1') ->> 'state', 'guest', 'past 2,000 gn rows an address with no row today is not checked');
select is(pg_temp.q($$select count(*) from public.guide_auth_attempts where client like '%' || md5('ip:10.47.94.1') || '%'$$), '0'::jsonb, 'and nothing is written for it');
select ok(pg_temp.v('fz2') ->> 'state' = 'guest' and pg_temp.v('fz2') ->> 'outcome' is null, 'an address that already has rows today is still processed (here it is over its own name cap)');

select * from finish();
rollback;
