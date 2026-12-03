-- Release guide_name_20270101 (guest guide: sign in by name, D-471 and amendment A1): guide_name_v1, guide_name_check_v1, the three staff functions, the replaced guide_token_thread_v1,
-- guide_thread_v1 and guide_send_v1, the push trigger, the table, the helpers.
-- Synthetic fixtures only (uuids e4710000-..., invented names, addresses 10.x.x.x, devices "zzdev..."); everything rolls back. The house is the default property (the functions are single property).
-- Fixture rows and direct reads run as the owner role; the RPC calls run as anon / authenticated / service_role. Needs guide v8, v9, the guide code release and the stay chains applied first.
-- A rehearsal copy that holds real stays could add a stay that matches an invented name here: the names are chosen so that no real guest is likely to share them; run it on an empty or CI database first.
begin;
select plan(226);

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
             from unnest(array['public.guide_name_v1(text,text)', 'public.guide_name_check_v1(text)', 'public.guide_thread_v1(text,timestamptz)', 'public.guide_send_v1(text,text,text)']) f),
          'guest functions: anon and authenticated may run them, service_role may not');
select ok((select bool_and(not has_function_privilege('anon', f, 'execute') and has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.staff_guide_names_v1(uuid)', 'public.staff_guide_name_decide_v1(uuid,text,uuid)', 'public.staff_guide_name_mode_v1(text)']) f),
          'staff functions: authenticated only');
select ok((select bool_and(not has_function_privilege('anon', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.guide_token_thread_v1(text)', 'public.guide_name_words_v1(text)', 'public.guide_name_sound_v1(text)', 'public.guide_name_edit1_v1(text,text)',
               'public.guide_name_filler_v1(text[])', 'public.guide_name_rate_v1(text,text)', 'public.guide_name_chain_v1(uuid)', 'public.guide_name_classify_v1(text)',
               'public.guide_name_keys_v1(jsonb)', 'public.guide_name_mint_v1(uuid,uuid,date,date,text,text,text)', 'public.guide_name_mode_v1()', 'public.guide_name_signins_push_trg()']) f),
          'internal functions: no client role can run them');
select ok((select bool_and(p.prosecdef and exists (select 1 from unnest(p.proconfig) c where c = 'search_path=""'))
             from pg_proc p where p.oid in ('public.guide_name_v1(text,text)'::regprocedure, 'public.guide_name_check_v1(text)'::regprocedure, 'public.staff_guide_names_v1(uuid)'::regprocedure,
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
select ok(pg_temp.col(pg_temp.v('z1') ->> 'pass', 'pass_hash') is distinct from pg_temp.col(pg_temp.v('z1b') ->> 'pass', 'pass_hash'), 'each call gets its own pass');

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
select is(pg_temp.keys(pg_temp.v('st')), 'fuse,mode,names,stays', 'staff_guide_names_v1: exact top-level keys');
select is(pg_temp.q($$select to_jsonb(jsonb_array_length(public.staff_guide_names_v1() -> 'names') between 1 and 20)$$), 'true'::jsonb, 'the list holds 1 to 20 names');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.v('st') -> 'names' -> 0) k), 'closes_at,first_seen_at,id,level,likely,note,phones,typed_name', 'a names entry has exactly the contract keys');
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
select is((select count(*)::int from jsonb_array_elements(pg_temp.v('st2') -> 'names') e where e ->> 'typed_name' in ('Guest', 'Test', 'Admin')), 3, 'filler names are listed one per row (Guest, Test, Admin; the approved Guest left the list)');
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
-- 13. Fuses: 40 pending rows in 24 hours, 2,000 gn rows in 24 hours (last: they add many rows)
-- =============================================================================================================================================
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
