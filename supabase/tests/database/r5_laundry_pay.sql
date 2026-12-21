-- r5_server_20270128 (migration 20270128000400): the laundry asks to be paid. staff_role_pay_rates + admin_add_role_pay_rate_v1, the 'roles' key of
-- admin_pay_rates_v1, the laundry branch of staff_pay_candidates_v1 / staff_pay_request_create_v2, the 'laundry' line in staff_pay_settle_v1 and the
-- release of runs when a request is cancelled. The staff pay functions are fixed to the Cascade property, so the fixtures use it (each insert guarded,
-- the stays and runs are synthetic: uuids e5000400-..., uids zz-r5p-...). Every check is scoped to them. Everything rolls back.
--   staff l1 laundry ("Zz Laundry"), l2 laundry, c1 cleaner, a1 admin, f1 finance.  runs r1, r2 (l1), r3 (l2).
begin;
select plan(29);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000400-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.try(text), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- 1-5 shape and grants
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.staff_role_pay_rates'::regclass)
      and not has_table_privilege('authenticated', 'public.staff_role_pay_rates', 'select') and not has_table_privilege('anon', 'public.staff_role_pay_rates', 'select'), 'rates: RLS on, no client grant');
select ok(has_function_privilege('authenticated', 'public.admin_add_role_pay_rate_v1(uuid,text,date,numeric,text)', 'execute')
      and not has_function_privilege('anon', 'public.admin_add_role_pay_rate_v1(uuid,text,date,numeric,text)', 'execute'), 'admin_add_role_pay_rate_v1: authenticated only');
select ok((select bool_and(not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute'))
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('staff_pay_supplies_caller_v1', 'staff_pay_supplies_candidates_v1', 'staff_pay_supplies_create_v1',
               'staff_pay_supplies_line_ok_v1', 'staff_pay_supplies_settle_line_v1', 'staff_role_pay_rate_v1', 'staff_role_pay_rates_json_v1')), 'the laundry helpers: no API role');
select ok(has_function_privilege('authenticated', 'public.staff_pay_candidates_v1()', 'execute') and has_function_privilege('authenticated', 'public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)', 'execute')
      and not has_function_privilege('anon', 'public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)', 'execute'), 'the patched staff functions keep their grants');
select ok(exists (select 1 from pg_trigger where tgrelid = 'public.staff_pay_requests'::regclass and tgname = 'staff_pay_release_supplies_runs' and tgenabled = 'O'), 'the release trigger is on staff_pay_requests');

-- fixtures
insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('01'), 'zz-r5p-01@example.com', '{"display_name": "Zz Laundry"}'), (pg_temp.id('02'), 'zz-r5p-02@example.com', '{"display_name": "Zz Laundry Two"}'),
  (pg_temp.id('03'), 'zz-r5p-03@example.com', '{"display_name": "Zz Cleaner"}'), (pg_temp.id('04'), 'zz-r5p-04@example.com', '{"display_name": "Zz Admin"}'),
  (pg_temp.id('05'), 'zz-r5p-05@example.com', '{"display_name": "Zz Finance"}');
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'laundry'), (pg_temp.id('02'), 'laundry'), (pg_temp.id('03'), 'cleaner'), (pg_temp.id('04'), 'admin'), (pg_temp.id('05'), 'finance');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' from unnest(array['01', '02', '03', '04', '05']) u;
insert into public.staff_role_pay_rates(property_id, role, effective_from, rate, note)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'supplies', date '1900-01-01', 300, 'zz r5 baseline'
 where not exists (select 1 from public.staff_role_pay_rates where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and role = 'supplies');
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status) values
  (pg_temp.id('e1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5p-1', 'airbnb', date '2026-01-10', date '2026-01-12', 'Zz Ana Reyes', 'confirmed'),
  (pg_temp.id('e2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5p-2', 'airbnb', date '2026-01-14', date '2026-01-16', 'Zz Ben Cruz', 'confirmed'),
  (pg_temp.id('e3'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5p-3', 'airbnb', date '2026-01-18', date '2026-01-20', 'Zz Cy Lim', 'confirmed');
insert into public.supplies_handoffs(id, property_id, stay_uid, items, handed_by, handed_at) values
  (pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5p-1', '[]', pg_temp.id('01'), timestamptz '2026-01-10 03:00:00+00'),
  (pg_temp.id('a2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5p-2', '[]', pg_temp.id('01'), timestamptz '2026-01-14 03:00:00+00'),
  (pg_temp.id('a3'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5p-3', '[]', pg_temp.id('02'), timestamptz '2026-01-18 03:00:00+00');
insert into _t select 'rate', to_jsonb(public.staff_role_pay_rate_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'supplies', date '2026-01-10'));

-- 6-9 candidates
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('cand1', pg_temp.try('select public.staff_pay_candidates_v1()'));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('cand_cleaner', pg_temp.try('select public.staff_pay_candidates_v1()'));
reset role;
select ok((select v ->> 'ok' = 'true' and v ->> 'role' = 'supplies' and v ->> 'payee_name' = 'Zz Laundry' from _t where k = 'cand1'), 'the laundry gets candidates under the account name');
select ok((select v -> 'sessions' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('a1'), 'date', '2026-01-10', 'type', 'supplies', 'base', (select v from _t where k = 'rate')),
                                                       jsonb_build_object('id', pg_temp.id('a2'), 'type', 'supplies')) from _t where k = 'cand1'), 'the two runs of the account at the laundry rate');
select ok((select not (v -> 'sessions' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('a3')))) from _t where k = 'cand1'), 'not the run of the other laundry account');
select ok((select v ->> 'ok' = 'true' and not (v ? 'role') from _t where k = 'cand_cleaner'), 'a cleaner still gets the cleaner answer');

-- 10-17 create
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('cr1', pg_temp.try($$select public.staff_pay_request_create_v2('[{"id": "e5000400-0000-4000-8000-0000000000a2"}, {"id": "e5000400-0000-4000-8000-0000000000a1"}]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-1')$$));
insert into _t values ('cr_replay', pg_temp.try($$select public.staff_pay_request_create_v2('[{"id": "e5000400-0000-4000-8000-0000000000a1"}, {"id": "e5000400-0000-4000-8000-0000000000a2"}]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-1')$$));
insert into _t values ('cr_taken', pg_temp.try($$select public.staff_pay_request_create_v2('[{"id": "e5000400-0000-4000-8000-0000000000a1"}]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-2')$$));
insert into _t values ('cr_notyours', pg_temp.try($$select public.staff_pay_request_create_v2('[{"id": "e5000400-0000-4000-8000-0000000000a3"}]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-3')$$));
insert into _t values ('cr_extra', pg_temp.try($$select public.staff_pay_request_create_v2('[]'::jsonb, '{}'::uuid[], '[{"description": "Zz soap", "amount": 50}]'::jsonb, '[]'::jsonb, 'zz-r5p-key-4')$$));
insert into _t values ('cr_none', pg_temp.try($$select public.staff_pay_request_create_v2('[]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-5')$$));
insert into _t values ('cand2', pg_temp.try('select public.staff_pay_candidates_v1()'));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('cr_finance', pg_temp.try($$select public.staff_pay_request_create_v2('[]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-6')$$));
reset role;
select ok((select v ->> 'ok' = 'true' and (v ->> 'total')::numeric = 2 * (select v from _t where k = 'rate')::numeric and v ->> 'payee_name' = 'Zz Laundry' from _t where k = 'cr1'),
          'a request for two runs: the total is two runs at the rate, the account name');
select ok((select v -> 'lines' -> 0 @> jsonb_build_object('kind', 'supplies', 'run_id', pg_temp.id('a1'), 'date', '2026-01-10', 'guest', 'Zz') and v -> 'lines' -> 1 ->> 'run_id' = pg_temp.id('a2')::text
             from _t where k = 'cr1'), 'laundry lines in date order, guest first name');
select is((select count(*)::int from public.supplies_handoffs where id in (pg_temp.id('a1'), pg_temp.id('a2')) and pay_request_id = (select (v ->> 'request_id')::uuid from _t where k = 'cr1')), 2, 'both runs are held by the request');
select ok((select v ->> 'replay' = 'true' and v ->> 'request_id' = (select v ->> 'request_id' from _t where k = 'cr1') from _t where k = 'cr_replay'), 'the same key again is a replay');
select ok((select v ->> 'reason' = 'session_taken' from _t where k = 'cr_taken') and (select v ->> 'reason' = 'session_not_yours' from _t where k = 'cr_notyours'),
          'a held run cannot go in a second request; the run of another laundry account is refused');
select ok((select v ->> 'reason' = 'bad_request' from _t where k = 'cr_extra') and (select v ->> 'reason' = 'no_lines' from _t where k = 'cr_none'), 'extras are refused; an empty request has no lines');
select is((select jsonb_array_length(v -> 'sessions') from _t where k = 'cand2'), 0, 'held runs leave the candidates');
select is((select v ->> 'reason' from _t where k = 'cr_finance'), 'not_authorized', 'finance cannot ask (no submit_cleaning, not laundry)');

-- 18-21 cancel frees the runs
select public.telegram_staff_pay_step_v1((select (v ->> 'request_id')::uuid from _t where k = 'cr1'), 'cancel', null, 'zz test', null);
select is((select count(*)::int from public.supplies_handoffs where id in (pg_temp.id('a1'), pg_temp.id('a2')) and pay_request_id is null), 2, 'a cancelled request frees its runs');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('cr2', pg_temp.try($$select public.staff_pay_request_create_v2('[{"id": "e5000400-0000-4000-8000-0000000000a1"}, {"id": "e5000400-0000-4000-8000-0000000000a2"}]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-7')$$));
insert into _t values ('cr_cancelled_key', pg_temp.try($$select public.staff_pay_request_create_v2('[{"id": "e5000400-0000-4000-8000-0000000000a1"}]'::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5p-key-1')$$));
reset role;
select is((select v ->> 'ok' from _t where k = 'cr2'), 'true', 'the freed runs can be asked for again');
select is((select v ->> 'reason' from _t where k = 'cr_cancelled_key'), 'key_cancelled', 'the cancelled request keeps its key');

-- 22-25 settle writes one expense per run and stamps the run
update public.staff_pay_requests set status = 'paying', proof_file_unique_id = 'zz-r5p-proof', proof_sha256 = repeat('a', 64) where id = (select (v ->> 'request_id')::uuid from _t where k = 'cr2');
insert into _t values ('settle', public.staff_pay_settle_v1((select (v ->> 'request_id')::uuid from _t where k = 'cr2'), null, 'Zz Admin', 'override', null));
select ok((select v ->> 'ok' = 'true' and v ->> 'status' = 'paid' from _t where k = 'settle'), 'the request with laundry lines settles');
select is((select count(*)::int from public.transactions where external_ref in ('suppliesrun:' || pg_temp.id('a1'), 'suppliesrun:' || pg_temp.id('a2')) and txn_type = 'expense' and status = 'confirmed'), 2, 'one expense row per run');
select is((select count(*)::int from public.supplies_handoffs h join public.transactions t on t.id = h.paid_txn_id where h.id in (pg_temp.id('a1'), pg_temp.id('a2')) and h.paid_at is not null), 2, 'each run is stamped paid with its row');
update public.staff_pay_requests set status = 'paying' where id = (select (v ->> 'request_id')::uuid from _t where k = 'cr2');
select is((select public.staff_pay_settle_v1((select (v ->> 'request_id')::uuid from _t where k = 'cr2'), null, 'Zz Admin', 'override', null) ->> 'reason'), 'already_paid', 'a second settle refuses a paid run');

-- 26-30 rates
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('rates', pg_temp.try($$select public.admin_pay_rates_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')$$));
insert into _t values ('add', pg_temp.try(format('select public.admin_add_role_pay_rate_v1(%L, %L, %L, 350, %L)', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'laundry', (now() at time zone 'Asia/Manila')::date + 365, 'zz r5 next rate')));
insert into _t values ('add_cleaner', pg_temp.try(format('select public.admin_add_role_pay_rate_v1(%L, %L, %L, 350, %L)', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'cleaner', (now() at time zone 'Asia/Manila')::date + 365, 'zz r5 next rate')));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('add_laundry', pg_temp.try(format('select public.admin_add_role_pay_rate_v1(%L, %L, %L, 350, %L)', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'laundry', (now() at time zone 'Asia/Manila')::date + 300, 'zz r5 next rate')));
reset role;
select ok((select v ->> 'ok' = 'true' and v -> 'roles' -> 'supplies' -> 'in_force' ? 'rate' and v -> 'roles' -> 'laundry' = v -> 'roles' -> 'supplies' and v ? 'in_force' and v ? 'history' from _t where k = 'rates'), 'admin_pay_rates_v1 keeps its keys and adds roles.laundry');
select ok((select v ->> 'ok' = 'true' and (v ->> 'rate')::numeric = 350 and v ->> 'replayed' = 'false' from _t where k = 'add'), 'an admin adds a laundry rate');
select is((select v ->> 'err' from _t where k = 'add_cleaner'), '22023', 'the cleaning rate is not set here');
select is((select v ->> 'err' from _t where k = 'add_laundry'), '42501', 'the laundry cannot set its own rate');
select is((select v ->> 'err' from _t where k = 'rate'), null, 'the rate helper reads the row in force');

select * from finish();
rollback;
