-- hazard_alerts: release hazard_alerts_20270126 (20270126000000_hazard_alerts.sql + 20270126000100_daily_digest_state_closed_anon.sql) and its rollback. Everything rolls back.
-- Fixtures are FAKE and inserted only when absent: a hazard row, app_settings daily_digest_state and onground_name. No real row is selected as a value or printed.
-- Run on a rehearsal restore (migration-rehearsal-on-host.sh) after the release migrations are applied.
begin;
select plan(24);

-- baseline grants a --no-acl restore lacks (idempotent, rolled back with the suite; same block as power_watch_notice_closed_anon.sql)
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant select on public.app_settings to anon, authenticated, service_role;

-- 1-6 shape and row level security
select has_table('public', 'hazard_alerts', 'hazard_alerts exists');
select has_table('public', 'hazard_sources', 'hazard_sources exists');
select ok((select relrowsecurity from pg_class where oid = 'public.hazard_alerts'::regclass), 'RLS on hazard_alerts');
select ok((select relrowsecurity from pg_class where oid = 'public.hazard_sources'::regclass), 'RLS on hazard_sources');
select is((select count(*)::int from pg_policies where schemaname = 'public' and tablename in ('hazard_alerts', 'hazard_sources')), 0, 'no policy on the hazard tables (service_role only)');
select has_column('public', 'hazard_alerts', 'notified_ref', 'notified_ref column for lane L3b');

-- 7-12 privileges: anon and authenticated hold none, service_role reads and writes
select ok(not has_table_privilege('anon', 'public.hazard_alerts', 'select, insert, update, delete'), 'anon has no privilege on hazard_alerts');
select ok(not has_table_privilege('authenticated', 'public.hazard_alerts', 'select, insert, update, delete'), 'authenticated has no privilege on hazard_alerts');
select ok(not has_table_privilege('anon', 'public.hazard_sources', 'select, insert, update, delete'), 'anon has no privilege on hazard_sources');
select ok(not has_table_privilege('authenticated', 'public.hazard_sources', 'select, insert, update, delete'), 'authenticated has no privilege on hazard_sources');
select ok(has_table_privilege('service_role', 'public.hazard_alerts', 'select') and has_table_privilege('service_role', 'public.hazard_alerts', 'insert') and has_table_privilege('service_role', 'public.hazard_alerts', 'update') and has_table_privilege('service_role', 'public.hazard_alerts', 'delete'), 'service_role reads and writes hazard_alerts');
select ok(has_table_privilege('service_role', 'public.hazard_sources', 'select') and has_table_privilege('service_role', 'public.hazard_sources', 'insert') and has_table_privilege('service_role', 'public.hazard_sources', 'update'), 'service_role reads and writes hazard_sources');

-- 13-15 writes as service_role, checks hold
set local role service_role;
select lives_ok($q$insert into public.hazard_alerts (id, kind, level, title, what, where_text, when_text, do_now, source, issued_at, bulletin, distance_km)
  values ('zz-test-quake', 'quake', 'M4.6', 'Zz test', 'Zz', 'Zz', 'Zz', 'Zz', 'usgs', now(), 'zz', 120) on conflict (id) do nothing$q$, 'service_role inserts a hazard');
select throws_ok($q$insert into public.hazard_alerts (id, kind, title, what, where_text, when_text, do_now, source, issued_at, bulletin) values ('zz-bad', 'meteor', 'z', 'z', 'z', 'z', 'z', 'z', now(), 'z')$q$, '23514', null, 'an unknown kind is refused');
select lives_ok($q$insert into public.hazard_sources (source, last_ok_at) values ('zz-source', now()) on conflict (source) do update set last_ok_at = excluded.last_ok_at$q$, 'service_role upserts a source health row');
reset role;

-- 16-17 anon and authenticated cannot read the hazard tables
set local role anon;
select throws_ok('select 1 from public.hazard_alerts', '42501', null, 'anon select on hazard_alerts is a permission error');
reset role;
set local role authenticated;
select throws_ok('select 1 from public.hazard_sources', '42501', null, 'authenticated select on hazard_sources is a permission error');
reset role;

-- 18-21 daily_digest_state closed to anon, onground contact still open
insert into public.app_settings(key, value) select 'daily_digest_state', '{"zz":["00000000-0000-4000-8000-000000000000"]}'::jsonb where not exists (select 1 from public.app_settings where key = 'daily_digest_state');
insert into public.app_settings(key, value) select 'onground_name', to_jsonb('Zz Staff'::text) where not exists (select 1 from public.app_settings where key = 'onground_name');
select ok(exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname = 'app_settings_daily_digest_state_closed_anon'
  and permissive = 'RESTRICTIVE' and cmd = 'SELECT' and roles = array['anon']::name[] and qual = '(key <> ''daily_digest_state''::text)'), 'restrictive anon policy for daily_digest_state');
set local role anon;
select is((select count(*)::int from public.app_settings where key = 'daily_digest_state'), 0, 'anon cannot see daily_digest_state');
select is((select count(*)::int from public.app_settings where key = 'onground_name'), 1, 'anon still sees onground_name (guest guide contact)');
reset role;
select is((select count(*)::int from public.app_settings where key = 'daily_digest_state'), 1, 'the owner role still sees daily_digest_state');

-- 22-24 rollback body (supabase/rollbacks/20270126_hazard_alerts.sql without its begin/commit)
drop policy if exists app_settings_daily_digest_state_closed_anon on public.app_settings;
drop table if exists public.hazard_alerts;
drop table if exists public.hazard_sources;
select hasnt_table('public', 'hazard_alerts', 'rollback drops hazard_alerts');
select hasnt_table('public', 'hazard_sources', 'rollback drops hazard_sources');
select is((select count(*)::int from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname = 'app_settings_daily_digest_state_closed_anon'), 0, 'rollback drops the daily_digest_state policy');

select * from finish();
rollback;
