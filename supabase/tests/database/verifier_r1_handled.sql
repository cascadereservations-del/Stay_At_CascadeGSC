-- Verifier Release 1 (plan docs/verifier-fixes-20261217/PLAN-smart-verifier.md, brief r1-sql-brief.md): snooze and accept, finding events, reopen cause.
-- Synthetic V10 keys through apply_verifier_run_v1 (V10 is a daily-scope check, so a key left out of a later run resolves). Day N = t0 + N days, t0 = the transaction time,
-- which is what the acknowledge functions stamp, so "N days later" is exact. apply_verifier_run_v1 resolves every open production finding of the scoped checks:
-- that is only safe because this suite runs inside one transaction that ends in a rollback.
begin;
select plan(74);

insert into auth.users(id) values ('d8a00000-0000-4000-8000-0000000000a1'), ('d8a00000-0000-4000-8000-0000000000a2') on conflict(id) do nothing;
insert into public.staff_access_profiles(user_id, role, telegram_user_id) values
  ('d8a00000-0000-4000-8000-0000000000a1', 'owner', 994921),
  ('d8a00000-0000-4000-8000-0000000000a2', 'finance', null)
on conflict(user_id) do update set role = excluded.role, telegram_user_id = excluded.telegram_user_id, disabled_at = null, sessions_revoked_after = null;

create temp table lc on commit drop as select now() t0;
create function pg_temp.f(k text, sev text, n int, fp text default null) returns jsonb language sql as $$
  select jsonb_build_object('key', k, 'check_id', 'V10', 'severity', sev, 'title', 'R1 life cycle',
                            'detail', case when fp is null then jsonb_build_object('n', n) else jsonb_build_object('n', n, 'fp', fp) end) $$;
create function pg_temp.run(days int, f jsonb) returns jsonb language sql as $$
  select public.apply_verifier_run_v1('daily', f, (select t0 from lc) + days * interval '1 day') $$;
create function pg_temp.st(k text) returns text language sql as $$ select status from public.verifier_findings where key = k $$;
create function pg_temp.rc(k text) returns text language sql as $$ select coalesce(reopen_cause, '-') from public.verifier_findings where key = k $$;
-- the events of a key as "old>new:cause" lines in order
create function pg_temp.ev(k text) returns text language sql as $$
  select coalesce(string_agg(coalesce(old_status, '-') || '>' || new_status || ':' || cause, ' ' order by id), '') from public.verifier_finding_events where key = k $$;
create function pg_temp.clear(k text) returns boolean language sql as $$
  select acknowledged_at is null and acknowledged_by is null and ack_kind is null and ack_reason is null and ack_fp is null from public.verifier_findings where key = k $$;

-- Shape ------------------------------------------------------------------------------------------------------------------------------------------------------------------
select has_table('public', 'verifier_finding_events', 'the events table exists');
select has_function('public', 'accept_verifier_finding_v1', array['text', 'text'], 'accept_verifier_finding_v1(text, text) exists');
select has_function('public', 'verifier_fp_v1', array['jsonb'], 'verifier_fp_v1(jsonb) exists');
select ok((select count(*) = 4 from information_schema.columns where table_schema = 'public' and table_name = 'verifier_findings' and column_name in ('ack_kind', 'ack_reason', 'ack_fp', 'reopen_cause')), 'the four new columns exist');
select ok((select relrowsecurity from pg_class where oid = 'public.verifier_finding_events'::regclass) and not exists (select 1 from pg_policies where tablename = 'verifier_finding_events'), 'events: RLS on, no policies');
select ok(not has_table_privilege('anon', 'public.verifier_finding_events', 'select') and not has_table_privilege('authenticated', 'public.verifier_finding_events', 'select')
      and not has_table_privilege('authenticated', 'public.verifier_finding_events', 'insert') and has_table_privilege('service_role', 'public.verifier_finding_events', 'select'),
  'events: anon and authenticated have nothing, service_role can read');
select ok((select prosecdef and proconfig = array['search_path=""'] from pg_proc where oid = 'public.accept_verifier_finding_v1(text,text)'::regprocedure), 'accept is security definer with an empty search_path');
select ok(has_function_privilege('authenticated', 'public.accept_verifier_finding_v1(text,text)', 'execute') and has_function_privilege('service_role', 'public.accept_verifier_finding_v1(text,text)', 'execute')
      and not has_function_privilege('anon', 'public.accept_verifier_finding_v1(text,text)', 'execute')
      and not exists (select 1 from aclexplode((select proacl from pg_proc where oid = 'public.accept_verifier_finding_v1(text,text)'::regprocedure)) a where a.grantee = 0),
  'accept: authenticated and service_role may call it, anon and PUBLIC may not');
select ok(has_function_privilege('authenticated', 'public.ack_verifier_finding_v1(text)', 'execute') and not has_function_privilege('anon', 'public.ack_verifier_finding_v1(text)', 'execute')
      and has_function_privilege('authenticated', 'public.staff_verifier_findings_v1()', 'execute') and not has_function_privilege('anon', 'public.staff_verifier_findings_v1()', 'execute'),
  'ack and the staff list keep their grants');
select ok(has_function_privilege('service_role', 'public.apply_verifier_run_v1(text,jsonb,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.apply_verifier_run_v1(text,jsonb,timestamptz)', 'execute')
      and has_function_privilege('service_role', 'public.telegram_ack_verifier_finding_v1(bigint,text)', 'execute') and not has_function_privilege('authenticated', 'public.telegram_ack_verifier_finding_v1(bigint,text)', 'execute'),
  'apply and the Telegram ack stay service_role only');
select is(public.verifier_fp_v1('{"n": 1, "fp": "abc"}'), 'abc', 'verifier_fp_v1: the fp key wins');
select is(public.verifier_fp_v1('{"n": 1}'), md5('{"n": 1}'), 'verifier_fp_v1: without fp it is the hash of the whole detail');
select is(public.verifier_fp_v1('{"n": 1}'), public.verifier_fp_v1('{"n":   1}'), 'verifier_fp_v1: the same detail written differently gives the same fingerprint');

-- Day 0: raise ----------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.run(0, jsonb_build_array(
  pg_temp.f('VX:r1-red', 'red', 1), pg_temp.f('VX:r1-yellow', 'yellow', 2), pg_temp.f('VX:r1-acc-red', 'red', 1), pg_temp.f('VX:r1-acc-chg', 'yellow', 1),
  pg_temp.f('VX:r1-fp', 'yellow', 1, 'a'), pg_temp.f('VX:r1-accfp', 'yellow', 1, 'a'), pg_temp.f('VX:r1-gone', 'yellow', 1),
  jsonb_build_object('key', 'VX:r1-born', 'check_id', 'V10', 'severity', 'yellow', 'title', 'R1 born accepted', 'detail', jsonb_build_object('n', 2, 'accepted', true))));
select is(pg_temp.st('VX:r1-red') || '/' || pg_temp.st('VX:r1-yellow') || '/' || pg_temp.rc('VX:r1-red'), 'open/open/-', 'a new finding is open with no reopen cause');
select is(pg_temp.ev('VX:r1-red'), '->open:raised', 'a new finding writes one raised event');
select is(pg_temp.st('VX:r1-born') || '/' || (select ack_kind from public.verifier_findings where key = 'VX:r1-born') || '/' || (select ack_fp = public.verifier_fp_v1(detail) from public.verifier_findings where key = 'VX:r1-born'),
  'acknowledged/accepted/true', 'a born-accepted finding is acknowledged as accepted with its fingerprint');
select is(pg_temp.ev('VX:r1-born'), '->acknowledged:accepted_shape', 'a born-accepted finding writes accepted_shape');
select ok((select acknowledged_at is null from public.verifier_findings where key = 'VX:r1-born'), 'a born-accepted finding has no acknowledged_at, as before');

-- Acknowledge and accept as people ---------------------------------------------------------------------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"d8a00000-0000-4000-8000-0000000000a2","aal":"aal1"}';
select throws_ok($$select public.ack_verifier_finding_v1('VX:r1-red')$$, '42501', null, 'finance cannot snooze');
select throws_ok($$select public.accept_verifier_finding_v1('VX:r1-acc-red', 'known and fine')$$, '42501', null, 'finance cannot accept (42501)');
set local request.jwt.claims = '{"sub":"d8a00000-0000-4000-8000-0000000000a1","aal":"aal1"}';
select throws_ok($$select public.accept_verifier_finding_v1('VX:r1-acc-red', 'ab')$$, '22023', null, 'a reason of 2 characters is refused (22023)');
select throws_ok($$select public.accept_verifier_finding_v1('VX:r1-acc-red', '   a  ')$$, '22023', null, 'a reason that trims below 3 characters is refused (22023)');
select throws_ok($$select public.accept_verifier_finding_v1('VX:r1-acc-red', null)$$, '22023', null, 'a null reason is refused (22023)');
select is(public.ack_verifier_finding_v1('VX:r1-red') ->> 'outcome', 'acknowledged', 'the owner snoozes the red finding');
select is(public.ack_verifier_finding_v1('VX:r1-yellow') ->> 'outcome', 'acknowledged', 'the owner snoozes the yellow finding');
select is(public.ack_verifier_finding_v1('VX:r1-fp') ->> 'outcome', 'acknowledged', 'the owner snoozes the fp finding');
select is(public.ack_verifier_finding_v1('VX:r1-gone') ->> 'outcome', 'acknowledged', 'the owner snoozes the finding that will go');
select is(public.accept_verifier_finding_v1('VX:r1-acc-red', '  known and fine  ') ->> 'outcome', 'accepted', 'the owner accepts the red finding');
select is(public.accept_verifier_finding_v1('VX:r1-acc-chg', 'known too') ->> 'outcome', 'accepted', 'the owner accepts the second finding');
select is(public.accept_verifier_finding_v1('VX:r1-accfp', 'known three') ->> 'outcome', 'accepted', 'the owner accepts the fp finding');
select is(public.accept_verifier_finding_v1('VX:r1-nope', 'no such key') ->> 'outcome', 'not_found', 'accepting an unknown key says not_found');
select is(public.ack_verifier_finding_v1('VX:r1-red') ->> 'outcome', 'not_open', 'a second snooze says not_open');
reset role;
set local request.jwt.claims = '';   -- a service_role call carries no sub, so the actor is derived from the row

select is((select ack_kind || '/' || (ack_fp = public.verifier_fp_v1(detail))::text || '/' || coalesce(ack_reason, '-') || '/' || (acknowledged_by = 'd8a00000-0000-4000-8000-0000000000a1')::text from public.verifier_findings where key = 'VX:r1-red'),
  'snooze/true/-/true', 'a snooze records kind, fingerprint and who, and no reason');
select is((select ack_kind || '/' || (ack_fp = public.verifier_fp_v1(detail))::text || '/' || ack_reason || '/' || (acknowledged_by = 'd8a00000-0000-4000-8000-0000000000a1')::text || '/' || (acknowledged_at is not null)::text
             from public.verifier_findings where key = 'VX:r1-acc-red'),
  'accepted/true/known and fine/true/true', 'an accept records kind, fingerprint, the trimmed reason, who and when');
select is(pg_temp.ev('VX:r1-red'), '->open:raised open>acknowledged:snooze', 'events: raised, then a snooze');
select is(pg_temp.ev('VX:r1-acc-red'), '->open:raised open>acknowledged:accepted', 'events: raised, then accepted');
select is((select actor from public.verifier_finding_events where key = 'VX:r1-red' and new_status = 'acknowledged'), 'd8a00000-0000-4000-8000-0000000000a1', 'the snooze event names the person');
select is((select actor from public.verifier_finding_events where key = 'VX:r1-red' and new_status = 'open'), 'verifier', 'the raise event names the verifier');
select is(public.telegram_ack_verifier_finding_v1(994921, 'VX:r1-nope') ->> 'reason', 'not_open', 'the Telegram tap on an unknown key says not_open');

-- Day 1: same detail keeps everything handled ---------------------------------------------------------------------------------------------------------------------------
create function pg_temp.all_run(days int, chg boolean default false, fpb text default 'a', accfp text default 'a', gone boolean default true) returns jsonb language sql as $$
  select pg_temp.run(days, jsonb_build_array(
    pg_temp.f('VX:r1-red', 'red', 1), pg_temp.f('VX:r1-yellow', 'yellow', case when chg then 3 else 2 end), pg_temp.f('VX:r1-acc-red', 'red', 1),
    pg_temp.f('VX:r1-acc-chg', 'yellow', case when chg then 2 else 1 end), pg_temp.f('VX:r1-fp', 'yellow', case when chg then 9 else 1 end, fpb),
    pg_temp.f('VX:r1-accfp', 'yellow', case when chg then 9 else 1 end, accfp), pg_temp.f('VX:r1-gone', 'yellow', 1),
    jsonb_build_object('key', 'VX:r1-born', 'check_id', 'V10', 'severity', 'yellow', 'title', 'R1 born accepted', 'detail', jsonb_build_object('n', 2, 'accepted', true)))) $$;
select pg_temp.all_run(1);
select is((select count(*) from public.verifier_findings where key like 'VX:r1-%' and status = 'acknowledged'), 8::bigint, 'day 1: the same details leave all eight acknowledged');

-- Day 2: the details change; fp is the same for VX:r1-fp and VX:r1-accfp --------------------------------------------------------------------------------------------------
select pg_temp.all_run(2, true);
select is(pg_temp.st('VX:r1-yellow') || '/' || pg_temp.rc('VX:r1-yellow'), 'open/changed', 'a snoozed finding whose detail changed opens with cause changed');
select ok(pg_temp.clear('VX:r1-yellow'), 'and its acknowledgement fields are cleared (W1)');
select is(pg_temp.st('VX:r1-acc-chg') || '/' || pg_temp.rc('VX:r1-acc-chg'), 'open/changed', 'an accepted finding whose detail changed opens with cause changed');
select ok(pg_temp.clear('VX:r1-acc-chg'), 'and its accept fields are cleared (reason and fingerprint too)');
select is(pg_temp.st('VX:r1-fp') || '/' || pg_temp.st('VX:r1-accfp'), 'acknowledged/acknowledged', 'a detail change under the same fp stays handled, snoozed or accepted');
select is((select detail ->> 'n' from public.verifier_findings where key = 'VX:r1-fp'), '9', 'and the stored detail still follows the new run');
select is(pg_temp.ev('VX:r1-yellow'), '->open:raised open>acknowledged:snooze acknowledged>open:changed', 'events: the reopen is logged as changed');
select is((select actor from public.verifier_finding_events where key = 'VX:r1-yellow' and cause = 'changed'), 'verifier', 'and the verifier is the actor');

-- staff_verifier_findings_v1 shows the cause
set local role authenticated;
set local request.jwt.claims = '{"sub":"d8a00000-0000-4000-8000-0000000000a1","aal":"aal1"}';
select is((select f ->> 'reopen_cause' from jsonb_array_elements(public.staff_verifier_findings_v1() -> 'findings') f where f ->> 'key' = 'VX:r1-yellow'), 'changed', 'staff_verifier_findings_v1 returns reopen_cause for a reopened finding');
select is((select count(*) from jsonb_array_elements(public.staff_verifier_findings_v1() -> 'findings') f where f ->> 'key' = 'VX:r1-red'), 0::bigint, 'staff_verifier_findings_v1: an acknowledged finding is still not listed');
reset role;
set local request.jwt.claims = '';   -- a service_role call carries no sub, so the actor is derived from the row

-- Day 4: red snooze ends by age, accept does not, yellow snooze and born-accepted do not ------------------------------------------------------------------------------------------
select pg_temp.all_run(4, true);
select is(pg_temp.st('VX:r1-red') || '/' || pg_temp.rc('VX:r1-red'), 'open/snooze_ended', 'a red snooze older than 3 days opens with cause snooze_ended');
select ok(pg_temp.clear('VX:r1-red'), 'and its acknowledgement fields are cleared (W1)');
select is(pg_temp.st('VX:r1-acc-red') || '/' || pg_temp.rc('VX:r1-acc-red'), 'acknowledged/-', 'a red accept stays acknowledged past 3 days');
select ok((select ack_kind = 'accepted' and ack_reason = 'known and fine' from public.verifier_findings where key = 'VX:r1-acc-red'), 'and keeps its kind and reason');
select is(pg_temp.st('VX:r1-gone'), 'acknowledged', 'a yellow snooze is not reopened by age');
select is(pg_temp.st('VX:r1-born'), 'acknowledged', 'a born-accepted finding is not reopened by age');
select is(pg_temp.ev('VX:r1-red'), '->open:raised open>acknowledged:snooze acknowledged>open:snooze_ended', 'events: the age reopen is logged as snooze_ended');

-- A fingerprint change reopens an accept and a snooze --------------------------------------------------------------------------------------------------------------------------
select pg_temp.all_run(5, true, 'b', 'b');
select is(pg_temp.st('VX:r1-fp') || '/' || pg_temp.rc('VX:r1-fp') || '/' || pg_temp.st('VX:r1-accfp') || '/' || pg_temp.rc('VX:r1-accfp'), 'open/changed/open/changed',
  'a changed fp reopens both the snoozed and the accepted finding');

-- Snooze the reopened one again: a snooze after a reopen clears the cause ---------------------------------------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims = '{"sub":"d8a00000-0000-4000-8000-0000000000a1","aal":"aal1"}';
select is(public.ack_verifier_finding_v1('VX:r1-red') ->> 'outcome', 'acknowledged', 'the reopened red finding can be snoozed again');
select is(public.accept_verifier_finding_v1('VX:r1-red', 'now accepted') ->> 'outcome', 'accepted', 'and a snooze can be turned into an accept');
reset role;
set local request.jwt.claims = '';   -- a service_role call carries no sub, so the actor is derived from the row
select ok((select reopen_cause is null and ack_kind = 'accepted' from public.verifier_findings where key = 'VX:r1-red'), 'acknowledging clears reopen_cause');
select is(pg_temp.ev('VX:r1-red'), '->open:raised open>acknowledged:snooze acknowledged>open:snooze_ended open>acknowledged:snooze acknowledged>acknowledged:accepted',
  'events: the snooze turned into an accept is logged though the status stays acknowledged');

-- Gone and came back ----------------------------------------------------------------------------------------------------------------------------------------------------------
select ok(pg_temp.run(6, '[]'::jsonb) -> 'resolved' @> '[{"key": "VX:r1-gone"}]'::jsonb, 'a key missing from a later daily run is reported resolved');
select is(pg_temp.st('VX:r1-gone'), 'resolved', 'it is resolved');
select is(pg_temp.ev('VX:r1-gone'), '->open:raised open>acknowledged:snooze acknowledged>resolved:gone', 'events: an auto resolve is logged as gone');
select is((select count(*) from public.verifier_findings where key like 'VX:r1-%' and status <> 'resolved'), 0::bigint, 'every synthetic finding resolved, acknowledged or open alike');
select pg_temp.run(7, jsonb_build_array(pg_temp.f('VX:r1-gone', 'yellow', 1)));
select is(pg_temp.st('VX:r1-gone') || '/' || pg_temp.rc('VX:r1-gone'), 'open/came_back', 'a resolved key sent again opens with cause came_back');
select ok(pg_temp.clear('VX:r1-gone') and (select resolved_at is null and resolved_by is null from public.verifier_findings where key = 'VX:r1-gone'), 'and its resolved and acknowledgement fields are cleared');
select is(pg_temp.ev('VX:r1-gone'), '->open:raised open>acknowledged:snooze acknowledged>resolved:gone resolved>open:came_back', 'events: came_back is logged');
select is((select count(*) from public.verifier_finding_events where key = 'VX:r1-fp'), 4::bigint, 'a run that changes nothing writes no event (raised, snooze, changed, resolved)');
select pg_temp.run(8, jsonb_build_array(pg_temp.f('VX:r1-gone', 'yellow', 1)));
select is((select count(*) from public.verifier_finding_events where key = 'VX:r1-gone'), 4::bigint, 'seeing an open finding again writes no event');

-- Telegram path ---------------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.run(9, jsonb_build_array(pg_temp.f('VX:r1-tg', 'yellow', 1)));
select is(public.telegram_ack_verifier_finding_v1(994921, 'VX:r1-tg') ->> 'ok', 'true', 'the Telegram tap still snoozes');
select is((select ack_kind || '/' || (ack_fp = public.verifier_fp_v1(detail))::text || '/' || (acknowledged_by = 'd8a00000-0000-4000-8000-0000000000a1')::text || '/' || coalesce(reopen_cause, '-') from public.verifier_findings where key = 'VX:r1-tg'),
  'snooze/true/true/-', 'and records kind, fingerprint and who');
select is((select actor from public.verifier_finding_events where key = 'VX:r1-tg' and new_status = 'acknowledged'), 'd8a00000-0000-4000-8000-0000000000a1', 'the Telegram event names the person');

select * from finish();
rollback;
