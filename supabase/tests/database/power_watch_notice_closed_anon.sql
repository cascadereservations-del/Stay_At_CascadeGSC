-- power_watch_notice: 20270125000000 closes the power_watch_notice:* rows of public.app_settings to the anon role (restrictive select policy), with its rollback. Everything rolls back.
-- Fixtures: a row power_watch_notice:2099-01-01 holding a FAKE guest name is inserted ONLY when absent. On a production copy no real row is selected as a value or printed.
-- wifi_password, wifi_ssid and bill_schedule are likewise inserted (fake) only when absent, to prove the s127 and s141 closures still hold.
-- The migration and rollback statements are held verbatim in the temp table pwn_sql (the release JSON pins the file hash, so a file edited without this copy changing is caught at the restamp).
-- Run on a rehearsal restore (migration-rehearsal-on-host.sh) before release.
begin;
select plan(22);

-- baseline grants a --no-acl restore lacks (idempotent, rolled back with the suite; same block as s141_wifi_password_closed_anon.sql)
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
grant select on public.app_settings to anon, authenticated, service_role;
grant execute on function public.get_public_settings() to anon, authenticated;

insert into public.app_settings(key, value)
select 'power_watch_notice:2099-01-01', '{"guests":["Zz Fake Guest"]}'::jsonb where not exists (select 1 from public.app_settings where key = 'power_watch_notice:2099-01-01');
insert into public.app_settings(key, value)
select 'wifi_password', to_jsonb('zz-pass'::text) where not exists (select 1 from public.app_settings where key = 'wifi_password');
insert into public.app_settings(key, value)
select 'wifi_ssid', to_jsonb('zz-net'::text) where not exists (select 1 from public.app_settings where key = 'wifi_ssid');
insert into public.app_settings(key, value)
select 'bill_schedule', '{"zz":1}'::jsonb where not exists (select 1 from public.app_settings where key = 'bill_schedule');
insert into auth.users(id) values ('e1250000-0000-4000-8000-000000000125') on conflict (id) do nothing;
insert into public.staff_access_profiles(user_id, role) values ('e1250000-0000-4000-8000-000000000125', 'admin') on conflict do nothing;

create temp table pwn_sql (name text primary key, body text not null) on commit drop;
insert into pwn_sql values
('mig', $t$
do $g$
begin
  if to_regclass('public.app_settings') is null then
    raise exception 'power_watch_notice: public.app_settings is missing' using errcode = '55000';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.app_settings'::regclass) then
    raise exception 'power_watch_notice: row level security is not enabled on public.app_settings, so a policy would not close the rows: enable RLS first' using errcode = '55000';
  end if;
end $g$;
drop policy if exists app_settings_power_watch_notice_closed_anon on public.app_settings;
create policy app_settings_power_watch_notice_closed_anon on public.app_settings as restrictive for select to anon using (key not like 'power_watch_notice:%');
$t$),
('rb', $t$
drop policy if exists app_settings_power_watch_notice_closed_anon on public.app_settings;
$t$);

-- the migration is applied (as the runner would): run it, and run it a second time (idempotent) ------------------------------------------------------------------------------------
select lives_ok((select body from pwn_sql where name = 'mig'), 'migration statements run');
select lives_ok((select body from pwn_sql where name = 'mig'), 'migration is idempotent: a second run also passes');

-- policy shape --------------------------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select count(*)::int from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname = 'app_settings_power_watch_notice_closed_anon'), 1, 'exactly one such policy');
select ok((select permissive = 'RESTRICTIVE' and cmd = 'SELECT' and roles = array['anon']::name[] and qual = '(key !~~ ''power_watch_notice:%''::text)'
             from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname = 'app_settings_power_watch_notice_closed_anon'),
  'the policy is RESTRICTIVE, for SELECT, to anon only, with the exact qual (key !~~ power_watch_notice:%)');
select ok((select relrowsecurity from pg_class where oid = 'public.app_settings'::regclass), 'RLS is on for app_settings');
select ok(exists (select 1 from public.app_settings where key = 'power_watch_notice:2099-01-01'), 'the fixture power_watch_notice row exists (presence only)');

-- anon ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
set local role anon;
select is((select count(*)::int from public.app_settings where key = 'power_watch_notice:2099-01-01'), 0, 'anon selects 0 rows for the power_watch_notice fixture key');
select is((select count(*)::int from public.app_settings where key like 'power_watch_notice:%'), 0, 'anon selects 0 rows for any power_watch_notice:% key');
select is((select count(*)::int from public.app_settings where key ilike 'power_watch_notice%'), 0, 'anon selects 0 rows for any key that starts with power_watch_notice (any case)');
select is((select count(*)::int from public.app_settings where key = 'wifi_ssid'), 1, 'anon still selects a normal key (wifi_ssid)');
select is((select count(*)::int from public.app_settings where key = 'wifi_password'), 0, 's141 closure holds: anon cannot select wifi_password');
select is((select count(*)::int from public.app_settings where key = 'bill_schedule'), 0, 's127 closure holds: anon cannot select bill_schedule');
select ok((public.get_public_settings() ? 'wifi_ssid') and not exists (select 1 from jsonb_object_keys(public.get_public_settings()) k where k like 'power_watch_notice%'),
  'get_public_settings() as anon still returns wifi_ssid and no power_watch_notice key');
reset role;

-- authenticated staff -------------------------------------------------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
select set_config('request.jwt.claims', json_build_object('sub','e1250000-0000-4000-8000-000000000125','role','authenticated','aal','aal1','iat',extract(epoch from now())::bigint)::text, true);
select is((select count(*)::int from public.app_settings where key = 'power_watch_notice:2099-01-01'), 1, 'authenticated staff can still select the power_watch_notice row');
select is((select count(*)::int from public.app_settings where key = 'wifi_ssid'), 1, 'authenticated staff can still select wifi_ssid');
reset role;

-- service_role (bypasses RLS: the edge functions that write and read the rows) and the table owner ------------------------------------------------------------------------------------
set local role service_role;
select is((select count(*)::int from public.app_settings where key = 'power_watch_notice:2099-01-01'), 1, 'service_role still selects the power_watch_notice row');
reset role;
select ok(not (select relforcerowsecurity from pg_class where oid = 'public.app_settings'::regclass), 'RLS is not FORCED on app_settings, so the table owner (definer functions) is not subject to the anon policy');

-- rollback, twice (idempotent); the row is open to anon again; re-apply closes it again -------------------------------------------------------------------------------------------------
select lives_ok((select body from pwn_sql where name = 'rb'), 'rollback statement runs');
select lives_ok((select body from pwn_sql where name = 'rb'), 'rollback is idempotent: a second run also passes');
set local role anon;
select is((select count(*)::int from public.app_settings where key = 'power_watch_notice:2099-01-01'), 1, 'after the rollback anon reads the row again (state before this release)');
reset role;
select lives_ok((select body from pwn_sql where name = 'mig'), 're-applying the migration works after a rollback');
set local role anon;
select is((select count(*)::int from public.app_settings where key = 'power_watch_notice:2099-01-01'), 0, 'and anon is shut out again');
reset role;

select * from finish();
rollback;
