-- r6 (migration 20270128000700): staff_pay_history_v1(p_month), the Pay and expenses screen's paid months. Same guard and row shape as
-- staff_pay_admin_list_v1. The staff pay functions are fixed to the Cascade property, so the fixtures use it (uuids e6000700-..., names zz-r6h-...).
-- Every check is scoped to them. Everything rolls back.
--   staff c1 cleaner, a1 admin, f1 finance, s1 supplies.  requests a1 paid 2026-01-31 23:30 Manila (January), a2 paid 2026-02-01 00:30 Manila
--   (February), a3 requested (open), a4 cancelled (never shown).
begin;
select plan(14);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e6000700-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- 1-3 shape and grants
select ok(to_regprocedure('public.staff_pay_history_v1(date)') is not null, 'staff_pay_history_v1(date) exists');
select ok(has_function_privilege('authenticated', 'public.staff_pay_history_v1(date)', 'execute')
      and not has_function_privilege('anon', 'public.staff_pay_history_v1(date)', 'execute'), 'authenticated only, never anon');
select ok((select p.prosecdef and p.provolatile = 's' and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=%' from pg_proc p where p.oid = 'public.staff_pay_history_v1(date)'::regprocedure),
          'security definer, stable, search_path pinned');

-- fixtures
insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('01'), 'zz-r6h-01@example.com', '{"display_name": "Zz Cleaner"}'), (pg_temp.id('02'), 'zz-r6h-02@example.com', '{"display_name": "Zz Admin"}'),
  (pg_temp.id('03'), 'zz-r6h-03@example.com', '{"display_name": "Zz Finance"}'), (pg_temp.id('04'), 'zz-r6h-04@example.com', '{"display_name": "Zz Supplies"}');
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'cleaner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('03'), 'finance'), (pg_temp.id('04'), 'supplies');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' from unnest(array['01', '02', '03', '04']) u;
insert into public.cleaning_sessions(id, submission_id, property_id, cleaner_name, checkout_date, cleaning_type, last_guest_name, submitted_by_user_id) values
  (pg_temp.id('b1'), 'zz-r6h-b1', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Cleaner', date '2026-01-28', 'turnover', 'Zz Guest', pg_temp.id('01'));
insert into public.cleaning_expense_claims(id, property_id, cleaning_session_id, submitted_by_user_id, expense_date, description, amount, receipt_path, status)
values (pg_temp.id('c1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('b1'), pg_temp.id('01'), date '2026-01-29', 'zz dish soap', 75, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/e6000700-0000-4000-8000-0000000000b1/receipt-1.jpg', 'paid');
insert into public.staff_pay_requests(id, property_id, payee_user_id, payee_name, idempotency_key, status, lines, total_amount, created_at,
                                      proof_file_unique_id, proof_file_id, proof_sha256, proof_verdict, proof_reference, paid_at, paid_by_name) values
  (pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('01'), 'Zz Cleaner', 'zz-r6h-q1-key', 'paid',
   jsonb_build_array(jsonb_build_object('kind', 'clean', 'date', '2026-01-28', 'type', 'turnover', 'amount', 575, 'transport', 75),
                     jsonb_build_object('kind', 'claim', 'claim_id', pg_temp.id('c1')::text, 'date', '2026-01-29', 'description', 'zz dish soap', 'amount', 75)),
   650, timestamptz '2026-01-30 01:00:00+00', 'web:zz-r6h/proof-1.jpg', 'zz-r6h/proof-1.jpg', repeat('b', 64), 'match', 'ZZR6H-REF-1',
   timestamptz '2026-01-31 15:30:00+00', 'Zz Admin'),
  (pg_temp.id('a2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('01'), 'Zz Cleaner', 'zz-r6h-q2-key', 'paid',
   jsonb_build_array(jsonb_build_object('kind', 'clean', 'date', '2026-01-31', 'type', 'turnover', 'amount', 500)),
   500, timestamptz '2026-01-31 02:00:00+00', 'zz-r6h-tg-2', null, repeat('c', 64), 'match', 'ZZR6H-REF-2',
   timestamptz '2026-01-31 16:30:00+00', 'Zz Admin'),
  (pg_temp.id('a3'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('04'), 'Zz Supplies', 'zz-r6h-q3-key', 'requested',
   jsonb_build_array(jsonb_build_object('kind', 'supplies', 'date', '2026-01-20', 'type', 'supplies', 'amount', 300)),
   300, timestamptz '2026-01-21 02:00:00+00', null, null, null, null, null, null, null),
  (pg_temp.id('a4'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('01'), 'Zz Cleaner', 'zz-r6h-q4-key', 'cancelled',
   jsonb_build_array(jsonb_build_object('kind', 'clean', 'date', '2026-01-05', 'type', 'turnover', 'amount', 500)),
   500, timestamptz '2026-01-06 02:00:00+00', null, null, null, null, null, null, null);

-- 4-5 the guard: a cleaner and a supplies account are refused
select pg_temp.as_user(pg_temp.id('01'));
select is(public.staff_pay_history_v1(date '2026-01-01') ->> 'reason', 'not_authorized', 'a cleaner is refused');
select pg_temp.as_user(pg_temp.id('04'));
select is(public.staff_pay_history_v1(date '2026-01-01') ->> 'reason', 'not_authorized', 'a supplies account is refused');

-- 6-12 the admin reads January
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('jan', public.staff_pay_history_v1(date '2026-01-15')), ('feb', public.staff_pay_history_v1(date '2026-02-01'));
reset role;
select is((select v ->> 'month' from _t where k = 'jan'), '2026-01-01', 'the month is the first day of the month asked for');
select is((select count(*)::int from _t, jsonb_array_elements(v -> 'requests') r where k = 'jan' and r ->> 'payee_name' like 'Zz %'), 1,
          'January: only the request paid on 31 Jan in Manila (a2 was paid at 00:30 on 1 Feb in Manila)');
select is((select r ->> 'id' from _t, jsonb_array_elements(v -> 'requests') r where k = 'feb' and r ->> 'payee_name' like 'Zz %'), pg_temp.id('a2')::text,
          'February: the request paid at 00:30 Manila on 1 Feb');
select is((select r ->> 'proof_path' from _t, jsonb_array_elements(v -> 'requests') r where k = 'jan' and r ->> 'id' = pg_temp.id('a1')::text), 'zz-r6h/proof-1.jpg',
          'a screenshot added in the app gives its storage path');
select is((select l ->> 'receipt_path' from _t, jsonb_array_elements(v -> 'requests') r, jsonb_array_elements(r -> 'lines') l
            where k = 'jan' and r ->> 'id' = pg_temp.id('a1')::text and l ->> 'kind' = 'claim'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/e6000700-0000-4000-8000-0000000000b1/receipt-1.jpg', 'a claim line carries its receipt path');
select is((select (l ->> 'transport')::numeric from _t, jsonb_array_elements(v -> 'requests') r, jsonb_array_elements(r -> 'lines') l
            where k = 'jan' and r ->> 'id' = pg_temp.id('a1')::text and l ->> 'kind' = 'clean'), 75::numeric, 'a clean line carries its stored transport');
select ok((select bool_and(r ? 'ref' and r ? 'status' and r ? 'total' and r ? 'paid_by_name' and r ? 'bank_reference' and r ? 'has_proof' and r ? 'lines')
             from _t, jsonb_array_elements(v -> 'requests') r where k = 'jan' and r ->> 'payee_name' like 'Zz %'), 'the row shape of staff_pay_admin_list_v1');

-- 13-14 open requests (any month), never a cancelled one; finance may read
select ok((select bool_or(r ->> 'id' = pg_temp.id('a3')::text) and not bool_or(r ->> 'id' = pg_temp.id('a4')::text)
             from _t, jsonb_array_elements(v -> 'open') r where k = 'feb'), 'open: the waiting request whatever the month; a cancelled one never shows');
select pg_temp.as_user(pg_temp.id('03'));
select is(public.staff_pay_history_v1(null) ->> 'ok', 'true', 'finance may read (approve_payment)');
reset role;

select * from finish();
rollback;
