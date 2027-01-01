-- staff_guide_open_20270305: the guide opens signed in from the Staff app. MADE-UP people only. Inside begin/rollback.
begin;
select plan(15);

select ok(has_function_privilege('authenticated', 'public.staff_guide_open_v1()', 'execute') and not has_function_privilege('anon', 'public.staff_guide_open_v1()', 'execute')
  and not has_function_privilege('service_role', 'public.staff_guide_open_v1()', 'execute'), 'signed-in people only');
select ok(not has_table_privilege('authenticated', 'public.guide_staff_sessions', 'select') and not has_table_privilege('anon', 'public.guide_staff_sessions', 'select')
  and (select relrowsecurity from pg_class where oid = 'public.guide_staff_sessions'::regclass), 'the sessions stay closed to clients');

insert into auth.users(id, raw_app_meta_data) select ('ee800000-0000-4000-8000-0000000000a' || n)::uuid, jsonb_build_object('display_name', 'Synthetic ' || n) from generate_series(1, 5) n;
insert into public.staff_access_profiles(user_id, role, disabled_at, sessions_revoked_after) values
  ('ee800000-0000-4000-8000-0000000000a1', 'cleaner', null, null), ('ee800000-0000-4000-8000-0000000000a2', 'supplies', null, null),
  ('ee800000-0000-4000-8000-0000000000a3', 'admin', now() - interval '1 day', null), ('ee800000-0000-4000-8000-0000000000a4', 'admin', null, now() + interval '1 hour');
delete from public.guide_staff_sessions; -- rolled back
create function pg_temp.open_as(n int) returns jsonb language plpgsql as $$ begin
  perform set_config('request.jwt.claims', json_build_object('sub', 'ee800000-0000-4000-8000-0000000000a' || n, 'role', 'authenticated', 'iat', extract(epoch from now())::bigint)::text, true);
  return public.staff_guide_open_v1(); end $$;
create temp table t as select 1 n, pg_temp.open_as(1) j;

select ok((select j->>'ok' = 'true' and j->>'name' = 'Synthetic 1' and j->>'token' ~ '^[a-f0-9]{64}$' from t), 'cleaner: a token and the registered name');
select is((select s.expires_at from public.guide_staff_sessions s, t where s.token_hash = encode(extensions.digest(t.j->>'token', 'sha256'), 'hex')), now() + interval '2 hours', 'two hours, only the hash is kept');
select is((select public.guide_secrets_v1(j->>'token')->>'ok' from t), 'true', 'the guide accepts the token');
insert into t select 2, pg_temp.open_as(1);
select is((select count(*)::int from public.guide_staff_sessions where expires_at > now()), 1, 'one live session for each account');
select is((select public.guide_secrets_v1(j->>'token')->>'ok' from t where n = 1), 'false', 'the last token ended');
insert into t select 3, pg_temp.open_as(2);
select is((select j->>'ok' from t where n = 3), 'true', 'supplies: a token too');
select is((select count(*)::int from public.guide_staff_sessions where expires_at > now()), 2, 'another account does not end the first');
select is(pg_temp.open_as(3), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'disabled account: refused');
select is(pg_temp.open_as(4), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'revoked session: refused');
select is(pg_temp.open_as(5), '{"ok": false, "reason": "not_authorized"}'::jsonb, 'an account with no staff profile: refused');
insert into public.guide_staff_sessions(token_hash, expires_at, pin_fp) select encode(extensions.digest('x' || g, 'sha256'), 'hex'), now() + interval '1 hour', public.guide_staff_pin_fp_v1() from generate_series(1, 48) g;
select is(pg_temp.open_as(1)->>'ok', 'true', 'the 50th session');
insert into public.guide_staff_sessions(token_hash, expires_at, pin_fp) select encode(extensions.digest('y', 'sha256'), 'hex'), now() + interval '1 hour', public.guide_staff_pin_fp_v1();
select is(pg_temp.open_as(1)->>'reason', 'busy', 'over the cap: busy');
insert into t select 4, jsonb_build_object('before', public.guide_secrets_v1(j->>'token')->>'ok') from t where n = 3;
insert into public.app_settings(key, value) values ('admin_pin_hash', to_jsonb('synthetic'::text)) on conflict (key) do update set value = excluded.value;
select is((select j->>'before' from t where n = 4) || ' ' || (select public.guide_secrets_v1(j->>'token')->>'ok' from t where n = 3), 'true false', 'a changed staff code ends it');

select * from finish();
rollback;
