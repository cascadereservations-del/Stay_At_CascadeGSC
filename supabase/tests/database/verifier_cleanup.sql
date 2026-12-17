-- Verifier cleanup (migration 20270113000000_verifier_cleanup.sql): the finding log writes an event when an accepted finding is accepted again (R1 audit M4),
-- plus the R3 m4 case (the checkin_date fallback of cleaner_fee_dated_by_checkout).
-- Every row lives inside this transaction and goes with the closing rollback; the keys and the property are synthetic.
begin;
select plan(11);

insert into auth.users(id) values ('d8c10000-0000-4000-8000-0000000000a1') on conflict(id) do nothing;
insert into public.staff_access_profiles(user_id, role, telegram_user_id) values ('d8c10000-0000-4000-8000-0000000000a1', 'owner', 994931)
on conflict(user_id) do update set role = excluded.role, telegram_user_id = excluded.telegram_user_id, disabled_at = null, sessions_revoked_after = null;

create function pg_temp.ev(k text) returns text language sql as $$
  select coalesce(string_agg(coalesce(old_status, '-') || '>' || new_status || ':' || cause, ' ' order by id), '') from public.verifier_finding_events where key = k $$;
create function pg_temp.run(f jsonb) returns jsonb language sql as $$ select public.apply_verifier_run_v1('daily', f, now()) $$;
create function pg_temp.f(k text, n int) returns jsonb language sql as $$
  select jsonb_build_object('key', k, 'check_id', 'V10', 'severity', 'yellow', 'title', 'cleanup', 'detail', jsonb_build_object('n', n)) $$;

-- Shape ------------------------------------------------------------------------------------------------------------------------------------------------------------------
select has_function('public', 'verifier_finding_event_v1', array[]::text[], 'the event function exists');
select ok((select prosrc ~ 'cleanup M4' and prosecdef and proconfig = array['search_path=""'] from pg_proc where oid = 'public.verifier_finding_event_v1()'::regprocedure), 'the event function is the cleanup body, security definer, empty search_path');
select ok(not has_function_privilege('anon', 'public.verifier_finding_event_v1()', 'execute') and not has_function_privilege('authenticated', 'public.verifier_finding_event_v1()', 'execute')
      and not has_function_privilege('service_role', 'public.verifier_finding_event_v1()', 'execute'), 'the event function has no grants');

-- M4: accepting an accepted finding again is logged ----------------------------------------------------------------------------------------------------------------------------
select pg_temp.run(jsonb_build_array(pg_temp.f('VX:cl-acc', 1), pg_temp.f('VX:cl-snz', 1)));
select is(pg_temp.ev('VX:cl-acc'), '->open:raised', 'a new finding writes one raised event');
set local role authenticated;
set local request.jwt.claims = '{"sub":"d8c10000-0000-4000-8000-0000000000a1","aal":"aal1"}';
select is(public.accept_verifier_finding_v1('VX:cl-acc', 'first reason') ->> 'outcome', 'accepted', 'the owner accepts it');
select is(public.accept_verifier_finding_v1('VX:cl-acc', 'second reason') ->> 'outcome', 'accepted', 'and accepts it again with another reason');
select is(public.ack_verifier_finding_v1('VX:cl-snz') ->> 'outcome', 'acknowledged', 'the owner snoozes the other finding');
reset role;
set local request.jwt.claims = '';
select is(pg_temp.ev('VX:cl-acc'), '->open:raised open>acknowledged:accepted acknowledged>acknowledged:accepted', 'the second accept is logged: acknowledged to acknowledged, cause accepted');
select pg_temp.run(jsonb_build_array(pg_temp.f('VX:cl-acc', 1), pg_temp.f('VX:cl-snz', 1)));
select is(pg_temp.ev('VX:cl-acc') || ' / ' || pg_temp.ev('VX:cl-snz'), '->open:raised open>acknowledged:accepted acknowledged>acknowledged:accepted / ->open:raised open>acknowledged:snooze',
  'a run that sees both unchanged writes no event');

-- R3 m4: the fee is dated by checkin_date when there is no checkout_date --------------------------------------------------------------------------------------------------------
insert into public.properties(id, name, is_active) values ('d8c20000-0000-4000-8000-000000000001', 'Synthetic Verifier Cleanup', true);
insert into public.app_settings(key, value) values ('operating_start_date', '"2026-01-01"'::jsonb) on conflict (key) do update set value = excluded.value;
create function pg_temp.fee(n int, d date) returns void language plpgsql as $f$
declare tid uuid := ('d8c30000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid; sid uuid := ('d8c40000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
begin
  insert into public.transactions(id, property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name, external_ref, income_stage)
  values (tid, 'd8c20000-0000-4000-8000-000000000001', 'expense', 'cleaning', 'confirmed', 'cleaner_fee', d, 650, 'Fixture cleaner', 'cleanfee:' || sid, 'confirmed');
  insert into public.cleaning_sessions(id, property_id, submission_id, cleaner_name, cleaned_at, cleaning_type, fee_amount, fee_paid_at, fee_txn_id, checkin_date)
  values (sid, 'd8c20000-0000-4000-8000-000000000001', 'vcl-fee-' || n, 'Fixture', '2026-11-09 02:00+00', 'turnover', 650, '2026-11-09 02:00+00', tid, '2026-11-12');
end $f$;
create function pg_temp.hc() returns jsonb language sql as $$
  select to_jsonb(h) from jsonb_array_elements(public.health_checks_core_v1('d8c20000-0000-4000-8000-000000000001', true) -> 'checks') h where h ->> 'check_key' = 'cleaner_fee_dated_by_checkout' $$;
select pg_temp.fee(1, '2026-11-12');   -- no checkout_date: the check-in day (12 Nov) is the expected day, the fee is on it
select is(pg_temp.hc() ->> 'status', 'pass', 'a fee dated on checkin_date, with no checkout_date, passes');
select pg_temp.fee(2, '2026-11-09');   -- dated on the cleaned_at day: not the check-in day
select is(pg_temp.hc() ->> 'count' || '/' || (pg_temp.hc() -> 'detail' -> 0 ->> 'expected'), '1/2026-11-12', 'a fee off the check-in day warns and names the check-in day as expected');

select * from finish();
rollback;
