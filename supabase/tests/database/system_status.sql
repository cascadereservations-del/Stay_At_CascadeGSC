-- Release system_status_20261226 (Staff 3.4.71 System screen): public.system_status_v1().
-- Synthetic, invented data only (public repo). Fixtures run as the owner role; only the RPC / privilege checks run as anon / authenticated. Everything rolls back.
-- job_heartbeats and verifier_findings are emptied inside the transaction first (a real database holds seeded rows), so every count below is exact.
--   staff  01 owner (P1)  02 admin (P1)  03 cleaner (P1)  04 admin (P1 and P2: no single property)  05 inspector (P1)  06 signed in, no profile  07 finance (P1)
--   jobs (interval 3600 s = 60 min, grace 1.5 x = 90 min; the rule is the job-heartbeat-monitor's, logic.ts:34-51):
--     pay-weekly-sweep  mapped to Money, succeeded 30 min ago                                     -> ok
--     zz-late           succeeded 100 min ago                                                     -> late
--     zz-edge           succeeded 80 min ago (inside the 90 min grace)                            -> ok
--     zz-fail           succeeded 10 min ago, started 5 min ago, 2 failures, code ZZ_BROKEN        -> failing
--     zz-failold        1 failure but the success is newer than the failed start                  -> ok
--     zz-never          never started, never succeeded                                           -> no_signal
--     zz-nonterval      no expected interval, reported 1000 days ago                              -> ok, interval_known false
--     zz-startonly      started 400 min ago, never succeeded (reference = last start)             -> late
--     zz-unkneverr      no expected interval, never reported                                      -> no_signal
--   findings: one open red, one open yellow, one acknowledged, one resolved -> two listed.
begin;
select plan(54);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint + 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid) to public;
create function pg_temp.as_anon() returns void language sql as $$ select set_config('role', 'anon', true) $$;
grant execute on function pg_temp.as_anon() to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.try(text) to public;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e3471000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.id(text) to public;
-- one job of the current result, by key (runs with the caller's role)
create function pg_temp.sj(k text) returns jsonb language sql stable as
$$ select j from jsonb_array_elements(public.system_status_v1() -> 'jobs') j where j ->> 'key' = k $$;
grant execute on function pg_temp.sj(text) to public;
-- owner-rights read of one text value (authenticated has no SELECT on these tables)
create function pg_temp.rd(p text) returns text language plpgsql security definer as $f$
declare r text;
begin
  execute p into r;
  return r;
end $f$;
grant execute on function pg_temp.rd(text) to public;

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id) values (pg_temp.id('01')), (pg_temp.id('02')), (pg_temp.id('03')), (pg_temp.id('04')), (pg_temp.id('05')), (pg_temp.id('06')), (pg_temp.id('07'));
insert into public.properties(id, name, is_active) values (pg_temp.id('f1'), 'Zz Status One', true), (pg_temp.id('f2'), 'Zz Status Two', true);
insert into public.staff_access_profiles(user_id, role, disabled_at) values
  (pg_temp.id('01'), 'owner', null), (pg_temp.id('02'), 'admin', null), (pg_temp.id('03'), 'cleaner', null), (pg_temp.id('04'), 'admin', null),
  (pg_temp.id('05'), 'inspector', null), (pg_temp.id('07'), 'finance', null);
insert into public.staff_property_access(user_id, property_id) values
  (pg_temp.id('01'), pg_temp.id('f1')), (pg_temp.id('02'), pg_temp.id('f1')), (pg_temp.id('03'), pg_temp.id('f1')), (pg_temp.id('04'), pg_temp.id('f1')),
  (pg_temp.id('04'), pg_temp.id('f2')), (pg_temp.id('05'), pg_temp.id('f1')), (pg_temp.id('07'), pg_temp.id('f1'));

delete from public.job_heartbeats;
delete from public.verifier_findings;
-- a job with no expected interval: the column carries NOT NULL and a >= 60 check; lift both here (rolled back with the file)
alter table public.job_heartbeats alter column expected_interval_seconds drop not null;
do $c$
declare r record;
begin
  for r in select c.conname from pg_constraint c
            where c.conrelid = 'public.job_heartbeats'::regclass and c.contype = 'c' and pg_get_constraintdef(c.oid) like '%expected_interval_seconds%'
  loop
    execute format('alter table public.job_heartbeats drop constraint %I', r.conname);
  end loop;
end $c$;

insert into public.job_heartbeats(job_name, expected_interval_seconds, last_started_at, last_succeeded_at, last_error_code, consecutive_failures) values
  ('pay-weekly-sweep', 3600, now() - interval '31 minutes', now() - interval '30 minutes', null, 0),
  ('zz-late',          3600, now() - interval '101 minutes', now() - interval '100 minutes', null, 0),
  ('zz-edge',          3600, now() - interval '81 minutes', now() - interval '80 minutes', null, 0),
  ('zz-fail',          3600, now() - interval '5 minutes',  now() - interval '10 minutes', 'ZZ_BROKEN', 2),
  ('zz-failold',       3600, now() - interval '20 minutes', now() - interval '10 minutes', 'ZZ_OLD', 1),
  ('zz-never',         3600, null, null, null, 0),
  ('zz-nonterval',     null, now() - interval '1000 days', now() - interval '1000 days', null, 0),
  ('zz-startonly',     3600, now() - interval '400 minutes', null, null, 0),
  ('zz-unkneverr',     null, null, null, null, 0);
insert into public.verifier_findings(key, check_id, severity, title, status, first_seen) values
  ('ZZ:red',      'ZZ1', 'red',    'Zz red finding',      'open',         now() - interval '2 hours'),
  ('ZZ:yellow',   'ZZ2', 'yellow', 'Zz yellow finding',   'open',         now() - interval '3 hours'),
  ('ZZ:ack',      'ZZ3', 'red',    'Zz known finding',    'acknowledged', now() - interval '4 hours'),
  ('ZZ:resolved', 'ZZ4', 'red',    'Zz resolved finding', 'resolved',     now() - interval '5 hours');

-- =============================================================================================================================================
-- A. who may call it
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
select is(jsonb_typeof(pg_temp.try('select public.system_status_v1()')), 'object', 'A1 owner: allowed, returns an object');
select pg_temp.as_user(pg_temp.id('02'));
select is(jsonb_typeof(pg_temp.try('select public.system_status_v1()')), 'object', 'A2 admin: allowed, returns an object');
select pg_temp.as_user(pg_temp.id('03'));
select is(pg_temp.try('select public.system_status_v1()') ->> 'err', '42501', 'A3 cleaner: refused 42501');
select is(pg_temp.try('select public.system_status_v1()') ->> 'msg', 'not_allowed', 'A3b cleaner: the message is not_allowed');
select pg_temp.as_user(pg_temp.id('07'));
select is(pg_temp.try('select public.system_status_v1()') ->> 'err', '42501', 'A4 finance: refused 42501');
select pg_temp.as_user(pg_temp.id('05'));
select is(pg_temp.try('select public.system_status_v1()') ->> 'err', '42501', 'A5 inspector: refused 42501');
select pg_temp.as_user(pg_temp.id('04'));
select is(pg_temp.try('select public.system_status_v1()') ->> 'err', '42501', 'A6 admin on two properties (no single property, same as the message functions): refused 42501');
select pg_temp.as_user(pg_temp.id('06'));
select is(pg_temp.try('select public.system_status_v1()') ->> 'err', '42501', 'A7 signed in with no staff profile: refused 42501');
select pg_temp.as_anon();
select is(pg_temp.try('select public.system_status_v1()') ->> 'err', '42501', 'A8 anon: refused 42501');
reset role;
select ok(has_function_privilege('authenticated', 'public.system_status_v1()', 'execute')
      and not has_function_privilege('anon', 'public.system_status_v1()', 'execute')
      and not has_function_privilege('service_role', 'public.system_status_v1()', 'execute'),
  'A9 execute: authenticated only (anon and service_role have none)');
select ok(not exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                       where p.oid = 'public.system_status_v1()'::regprocedure and a.grantee = 0),
  'A10 execute: nothing granted to public');
select ok((select p.prosecdef and p.provolatile = 's' and p.proconfig::text like '%search_path=""%' from pg_proc p where p.oid = 'public.system_status_v1()'::regprocedure),
  'A11 security definer, stable (cannot write), search_path empty');

-- =============================================================================================================================================
-- B. shape and counts (as the admin)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('02'));
select is((select array_agg(k order by k) from jsonb_object_keys(public.system_status_v1()) k), array['counts', 'findings', 'generated_at', 'jobs'], 'B1 top-level keys are generated_at, jobs, findings, counts');
select ok((public.system_status_v1() ->> 'generated_at')::timestamptz between now() - interval '1 minute' and now() + interval '1 minute', 'B2 generated_at is a timestamp of now');
select is((select array_agg(k order by k) from jsonb_object_keys(public.system_status_v1() -> 'counts') k), (select array_agg(k order by k) from unnest(array['ok', 'late', 'failing', 'no_signal', 'open_findings']) k), 'B3 counts keys are ok, late, failing, no_signal, open_findings');
select is((select array_agg(k order by k) from jsonb_object_keys(pg_temp.sj('zz-late')) k),
          (select array_agg(k order by k) from unnest(array['key', 'area', 'name', 'state', 'last_success_at', 'last_run_at', 'expected_every_minutes', 'interval_known', 'detail']) k),
  'B4 a job carries key, area, name, state, last_success_at, last_run_at, expected_every_minutes, interval_known, detail');
select is((select array_agg(k order by k) from jsonb_object_keys(public.system_status_v1() -> 'findings' -> 0) k),
          (select array_agg(k order by k) from unnest(array['key', 'severity', 'title', 'area', 'opened_at']) k),
  'B5 a finding carries key, severity, title, area, opened_at (key replaces the contract id: verifier_findings has no numeric id)');
select is(jsonb_array_length(public.system_status_v1() -> 'jobs'), 9, 'B6 nine fixture jobs listed');
select is((public.system_status_v1() -> 'counts')::jsonb, jsonb_build_object('ok', 4, 'late', 2, 'failing', 1, 'no_signal', 2, 'open_findings', 2), 'B7 counts: 4 ok, 2 late, 1 failing, 2 no_signal, 2 open findings');
select is((select sum(v::int) from jsonb_each_text((public.system_status_v1() -> 'counts') - 'open_findings') e(k, v)), 9::bigint, 'B8 the four state counts add up to the number of jobs');
select ok(not exists (select 1 from jsonb_array_elements(public.system_status_v1() -> 'jobs') j where j ->> 'state' not in ('ok', 'late', 'failing', 'no_signal')), 'B9 only the four states appear');

-- =============================================================================================================================================
-- C. the state rules, one fixture each
-- =============================================================================================================================================
select is(pg_temp.sj('pay-weekly-sweep') ->> 'state', 'ok', 'C1 succeeded inside the interval: ok');
select is(pg_temp.sj('zz-edge') ->> 'state', 'ok', 'C2 80 min on a 60 min job is inside the 1.5 x grace: ok');
select is(pg_temp.sj('zz-late') ->> 'state', 'late', 'C3 100 min on a 60 min job is past the grace: late');
select is(pg_temp.sj('zz-fail') ->> 'state', 'failing', 'C4 failures after the last success: failing');
select is(pg_temp.sj('zz-failold') ->> 'state', 'ok', 'C5 an old failure with a newer success: ok');
select is(pg_temp.sj('zz-never') ->> 'state', 'no_signal', 'C6 never started, never succeeded: no_signal');
select is(pg_temp.sj('zz-startonly') ->> 'state', 'late', 'C7 started but never succeeded, last start past the grace: late');
select is(pg_temp.sj('zz-nonterval') ->> 'state', 'ok', 'C8 no interval, has reported (1000 days ago): ok, never late');
select is((pg_temp.sj('zz-nonterval') ->> 'interval_known')::boolean, false, 'C9 no interval: interval_known false');
select is(pg_temp.sj('zz-nonterval') -> 'expected_every_minutes', 'null'::jsonb, 'C10 no interval: expected_every_minutes is null');
select is(pg_temp.sj('zz-unkneverr') ->> 'state', 'no_signal', 'C11 no interval and never reported: no_signal');
select is((pg_temp.sj('pay-weekly-sweep') ->> 'expected_every_minutes')::int, 60, 'C12 3600 s is reported as 60 minutes');
select is((pg_temp.sj('pay-weekly-sweep') ->> 'interval_known')::boolean, true, 'C13 a job with an interval: interval_known true');
select is(pg_temp.sj('zz-fail') ->> 'detail', 'The last run failed 2 times in a row (code ZZ_BROKEN).', 'C14 failing detail is plain words with the code');
select is(pg_temp.sj('zz-late') ->> 'detail', 'No successful run for 1.7 hours; expected about every 60 minutes.', 'C15 late detail is plain words with hours and the interval');
select is(pg_temp.sj('zz-never') ->> 'detail', 'Has not reported yet.', 'C16 no_signal detail');
select is(pg_temp.sj('pay-weekly-sweep') -> 'detail', 'null'::jsonb, 'C17 an ok job with a known interval has no detail');
select ok((pg_temp.sj('zz-fail') ->> 'last_success_at')::timestamptz < (pg_temp.sj('zz-fail') ->> 'last_run_at')::timestamptz, 'C18 last_run_at is the later of last start and last success');
select is(pg_temp.sj('zz-never') -> 'last_success_at', 'null'::jsonb, 'C19 a job that never succeeded has last_success_at null');
select ok(not exists (select 1 from jsonb_array_elements(public.system_status_v1() -> 'jobs') j where coalesce(j ->> 'detail', '') ~* '(https?:|://|key|secret|token|password|@)'),
  'C20 no detail holds a URL, key, secret, token, password or address');

-- =============================================================================================================================================
-- D. area and name mapping, findings
-- =============================================================================================================================================
select is(pg_temp.sj('pay-weekly-sweep') ->> 'area', 'Money', 'D1 a known job is grouped (pay-weekly-sweep is Money)');
select is(pg_temp.sj('pay-weekly-sweep') ->> 'name', 'Weekly pay sweep', 'D2 a known job has a plain-words name');
select is(pg_temp.sj('zz-late') ->> 'area', 'Other', 'D3 an unmapped job falls under Other');
select is(pg_temp.sj('zz-late') ->> 'name', 'Zz Late', 'D4 an unmapped job is named from its key in words');
select is((select array_agg(f ->> 'key' order by ord) from jsonb_array_elements(public.system_status_v1() -> 'findings') with ordinality t(f, ord)), array['ZZ:red', 'ZZ:yellow'],
  'D5 only open findings, red first (acknowledged and resolved are not listed)');
select is(public.system_status_v1() -> 'findings' -> 0 -> 'area', 'null'::jsonb, 'D6 a finding has area null (none is invented)');
select is(public.system_status_v1() -> 'findings' -> 0 ->> 'title', 'Zz red finding', 'D7 a finding carries its title');
select ok(not exists (select 1 from (select j ->> 'key' as k from jsonb_array_elements(public.system_status_v1() -> 'jobs') j) a group by k having count(*) > 1), 'D8 each job is listed once');

-- =============================================================================================================================================
-- E. it changes nothing
-- =============================================================================================================================================
reset role;
create temp table zz_before as select
  (select md5(coalesce(string_agg(h::text, '|' order by h.job_name), '')) from public.job_heartbeats h) as hb,
  (select md5(coalesce(string_agg(f::text, '|' order by f.key), '')) from public.verifier_findings f) as vf;
select pg_temp.as_user(pg_temp.id('01'));
select pg_temp.try('select public.system_status_v1()');
select pg_temp.try('select public.system_status_v1()');
reset role;
select is((select hb from zz_before), (select md5(coalesce(string_agg(h::text, '|' order by h.job_name), '')) from public.job_heartbeats h), 'E1 job_heartbeats is byte-for-byte unchanged after two calls');
select is((select vf from zz_before), (select md5(coalesce(string_agg(f::text, '|' order by f.key), '')) from public.verifier_findings f), 'E2 verifier_findings is byte-for-byte unchanged after two calls');
select is((select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'system_status_v1'), 1::bigint, 'E3 exactly one system_status function exists (no overload)');
-- the stable marking is enforced by the server: a write inside a stable function is refused (25006), so the body cannot write
select ok((select p.provolatile = 's' from pg_proc p where p.oid = 'public.system_status_v1()'::regprocedure), 'E4 marked stable: a write inside it would be refused by the server');
select ok((select position('insert' in lower(p.prosrc)) = 0 and position('update ' in lower(p.prosrc)) = 0 and position('delete' in lower(p.prosrc)) = 0 and position('perform' in lower(p.prosrc)) = 0
             from pg_proc p where p.oid = 'public.system_status_v1()'::regprocedure), 'E5 the body holds no insert, update, delete or perform');

select * from finish();
rollback;
