-- figures_check_20270203: the nine read functions of 20270203000000_figures_check.sql. Synthetic rows on their own properties; everything rolls back.
begin;
select plan(19);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('f1900203-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.t() returns date language sql stable as $$ select public.manila_today() $$;
create function pg_temp.m(n int) returns date language sql stable as $$ select (date_trunc('month', public.manila_today()) + n * interval '1 month')::date $$;
create function pg_temp.v(p jsonb, k text) returns numeric language sql immutable as $$ select (p -> 'metrics' -> k ->> 'value')::numeric $$;

insert into auth.users(id, email) values (pg_temp.id('01'), 'zz-figures-owner@example.com');
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner');
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz Figures Bills', true), (pg_temp.id('b2'), 'Zz Figures Stays', true), (pg_temp.id('b3'), 'Zz Figures Costs', true);
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.id('01'), 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint - 60)::text, true);

-- 1. bills: the ended cycle and its estimate --------------------------------------------------------------------------------------------------
-- The last paid reading is one month and one day ago, so today the cycle has rolled over by a day and no row is open yet. Readings: on the paid day, and 3 days before the cycle ended.
insert into public.utility_rates(provider, php_per_kwh, effective_from, source) values ('socoteco2', 10, pg_temp.m(-4), 'manual'), ('socoteco2', 10, pg_temp.m(-1), 'manual'), ('socoteco2', 10, pg_temp.m(0), 'manual');
create temp table _c as select a.d0, public.utility_add_months_v1(a.d0, 1) d1 from (select max(g::date) d0 from generate_series(pg_temp.t() - 40, pg_temp.t() - 1, interval '1 day') g where public.utility_add_months_v1(g::date, 1) < pg_temp.t()) a;
insert into public.utility_bills(property_id, kind, period, estimate_php, status, paid_php, paid_at, paid_by_name, proof_verdict, reading_date)
select pg_temp.id('b1'), k, to_char(c.d0, 'YYYY-MM'), 500, 'paid', 500, now(), 'Zz Owner', 'typed', c.d0 from _c c, unnest(array['electric', 'water']) k;
insert into public.meter_readings(id, session_id, property_id, recorded_at, electric_prev, electric_curr, water_prev, water_curr, electric_delta, water_delta, meter_flag)
select gen_random_uuid(), null, pg_temp.id('b1'), (r.d + time '09:00') at time zone 'Asia/Manila', r.ep, r.ec, r.wp, r.wc, r.ec - r.ep, r.wc - r.wp, null
  from _c c, lateral (values (c.d0, 1000, 1010, 50, 51), (c.d1 - 3, 1010, 1010 + 10 * (c.d1 - 3 - c.d0), 51, 55)) r(d, ep, ec, wp, wc);
create temp table _b as select public.today_bills_v1(pg_temp.id('b1')) v;
select is((select v #>> '{electric,last_bill,period}' || ' ' || (v #>> '{electric,last_bill,from}') || ' ' || (v #>> '{electric,last_bill,to}') || ' ' || (v #>> '{electric,last_bill,status}') || ' ' || (v #>> '{electric,last_bill,to_assumed}') from _b),
          (select to_char(d1, 'YYYY-MM') || ' ' || d0 || ' ' || d1 || ' due true' from _c), 'the ended cycle is the last bill before its row opens');
select is((select (v #>> '{electric,last_bill,estimate_php}')::numeric from _b), (select 10 * (d1 - d0) * 10 + 5.60 from _c), 'its estimate runs to the end of the cycle: 10 kWh a day for every day, not only the days with a reading');
select is((select (v #>> '{electric,last_bill,usage}')::numeric from _b), (select 10.0 * (d1 - 3 - d0) from _c), 'its usage stays what the meter counted');
select is((select (v #>> '{water,last_bill,estimate_php}')::numeric from _b), 212::numeric, 'water inside the minimum is the minimum');
select ok((select v #> '{electric,last_bill,id}' = 'null'::jsonb and v -> 'due' = '[]'::jsonb from _b), 'it is not a row: nothing to tap Pay on yet');
insert into public.utility_bills(property_id, kind, period, estimate_php, status) select pg_temp.id('b1'), 'electric', to_char(d1, 'YYYY-MM'), 777, 'due' from _c;
select is((select (public.today_bills_v1(pg_temp.id('b1')) #>> '{electric,last_bill,estimate_php}')::numeric), 777::numeric, 'once the row is open, the row is the last bill');
delete from public.utility_bills where property_id = pg_temp.id('b1');
select ok((select public.today_bills_v1(pg_temp.id('b1')) #> '{electric,last_bill}' = 'null'::jsonb), 'a house with no bill yet still has no last bill');

-- 2. key figures ------------------------------------------------------------------------------------------------------------------------------
insert into public.guests(id, property_id, name) values (pg_temp.id('a1'), pg_temp.id('b2'), 'Zz Back Again'), (pg_temp.id('a2'), pg_temp.id('b2'), 'Zz Once');
insert into public.airbnb_reservations(id, property_id, confirmation_code, source, status, guest_id, checkin_date, checkout_date, host_payout, host_service_fee, payout_amount, payout_date) values
  (pg_temp.id('e1'), pg_temp.id('b2'), 'ZZFIG1', 'airbnb', 'completed', pg_temp.id('a1'), pg_temp.t() - 60, pg_temp.t() - 58, 1600, 400, 1600, pg_temp.t() - 59),
  (pg_temp.id('e2'), pg_temp.id('b2'), 'ZZFIG2', 'airbnb', 'completed', pg_temp.id('a1'), pg_temp.t() - 30, pg_temp.t() - 28, 2400, 600, 1600, pg_temp.t() - 29),
  (pg_temp.id('e3'), pg_temp.id('b2'), 'ZZFIG3', 'airbnb', 'completed', pg_temp.id('a2'), pg_temp.t() - 1, pg_temp.t() + 2, 2400, 600, 2400, pg_temp.t()),
  (pg_temp.id('e4'), pg_temp.id('b2'), 'ZZFIG4', 'airbnb', 'cancelled', pg_temp.id('a2'), pg_temp.t() - 20, pg_temp.t() - 18, 1600, 400, null, null);
insert into public.booking_inquiries(id, property_id, status, source, guest_name, checkin_date, checkout_date, total_amount)
select pg_temp.id('d' || n), pg_temp.id('b2'), s, 'direct', 'Zz Direct', pg_temp.t() - 15 + n, pg_temp.t() - 14 + n, 1000 from (values (1, 'declined'), (2, 'cancelled'), (3, 'cancelled')) x(n, s);
insert into public.booking_payments(property_id, booking_id, kind, direction, amount, received_on, idempotency_key) values (pg_temp.id('b2'), pg_temp.id('d3'), 'stay', 'in', 500, pg_temp.t() - 20, 'zz-figures-payment-d3-0001');
create temp table _k as select public.hospitality_metrics_core_v1(pg_temp.id('b2'), pg_temp.t() - 70, pg_temp.t(), true) v;
select is((select pg_temp.v(v, 'cancellation_rate') from _k), 40.00::numeric, 'cancelled: 2 of 5 (the Airbnb one and the paid direct one); a request nobody paid for is not a booking');
select is((select pg_temp.v(v, 'returning_guest_rate') from _k), 100.00::numeric, 'a guest who came back inside the period is a returning guest');
select is(pg_temp.v(public.hospitality_metrics_core_v1(pg_temp.id('b2'), pg_temp.t() - 70, pg_temp.t() - 50, true), 'returning_guest_rate'), 0.00::numeric, 'and not in the period of the first stay');
select is((select pg_temp.v(v, 'future_booked_nights') from _k), 2::numeric, 'the nights left of the stay under way count, though its payout made it completed');
select is((select accommodation_total from public.admin_stays_v1(pg_temp.id('b2')) where code = 'ZZFIG2'), 2000::numeric, 'a stay cut short counts what its payout came to, fee added back (1,600 x 3,000 / 2,400)');
select is((select accommodation_total from public.admin_stays_v1(pg_temp.id('b2')) where code = 'ZZFIG1'), 2000::numeric, 'a stay paid as booked is unchanged');
select is((select (public.kpi_recompute_v1(pg_temp.id('b2'), pg_temp.t() - 70, pg_temp.t()) ->> 'revenue')::numeric), (select pg_temp.v(v, 'accommodation_revenue') from _k), 'the daily cross-check works the same revenue out');

-- 3. target costs and the review count --------------------------------------------------------------------------------------------------------
insert into public.transactions(property_id, txn_type, category, status, source, transaction_date, gross_amount) values
  (pg_temp.id('b3'), 'expense', 'supplies', 'confirmed', 'manual', pg_temp.m(-1), 3000), (pg_temp.id('b3'), 'expense', 'unaccounted', 'confirmed', 'manual', pg_temp.m(-1), 90000),
  (pg_temp.id('b3'), 'expense', 'cleaning', 'confirmed', 'manual', pg_temp.m(-2), 1000),
  (pg_temp.id('b3'), 'expense', 'supplies', 'pending_review', 'manual', pg_temp.t(), 250),
  (pg_temp.id('b3'), 'income', 'airbnb_income', 'pending_review', 'airbnb_email', pg_temp.t() + 3, 1500), (pg_temp.id('b3'), 'income', 'airbnb_income', 'pending_review', 'airbnb_email', pg_temp.t() - 5, 700);
select is((select (public.kpi_tab_v1(pg_temp.id('b3'), pg_temp.m(0)) #>> '{admin,target,costs_basis}')::numeric), 2000::numeric, 'the target''s monthly costs leave out the one-time catch-up entry');
select is((select public.get_admin_overview_v1(pg_temp.id('b3')) #>> '{finance,pendingReviewCount}'), '2', 'to review: the receipt and the overdue payout, not the estimate of a coming one');
select ok((select q ->> 'count' = '2' and (q ->> 'total')::numeric = 950 and (select public.get_admin_overview_v1(pg_temp.id('b3')) #>> '{finance,pendingReviewAmount}')::numeric = 950 from (select public.admin_review_queue_v1(pg_temp.id('b3')) q) x), 'the queue and Today give the same count and amount');

-- 4. a person's own pay by the month of the work ----------------------------------------------------------------------------------------------
insert into auth.users(id, email) values (pg_temp.id('02'), 'zz-figures-cleaner@example.com');
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('02'), 'cleaner');
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz House', true) on conflict do nothing; -- the pay functions serve this one house
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('02'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd');
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.id('02'), 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true);
insert into public.staff_pay_requests(property_id, payee_user_id, payee_name, status, total_amount, lines, idempotency_key)
values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('02'), 'Zz Cleaner', 'requested', 1950, '[{"kind":"clean","date":"2026-11-29","amount":650},{"kind":"clean","date":"2026-11-30","amount":650},{"kind":"clean","date":"2026-12-05","amount":650}]'::jsonb, 'zz-figures-request-0001');
create temp table _r as select public.staff_pay_my_requests_v1() v;
select is((select v -> 'requests' -> 0 -> 'months' from _r), '{"2026-11": 1300, "2026-12": 650}'::jsonb, 'a request over a month end is split by the day of each piece of work');
select ok((select (v -> 'requests' -> 0 ->> 'total')::numeric = 1950 and v -> 'requests' -> 0 ->> 'date_from' = '2026-11-29' from _r), 'its total and dates stay as they were');

select * from finish();
rollback;
