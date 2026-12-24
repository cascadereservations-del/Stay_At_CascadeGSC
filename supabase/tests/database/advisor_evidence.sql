-- advisor_evidence_20270204: what the price Advisor works from. MADE-UP properties and stays only; no figure here is the owner's. Every expected number is worked by hand beside the fixture. Inside begin/rollback.
-- The evidence function looks back from today in Manila, so the fixture's dates are counted from today. Every trigger runs as it does live: a completed stay also writes its income row, which none of these figures read.
begin;
select plan(40);

select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.oid in ('public.price_advisor_evidence_v1(uuid)'::regprocedure, 'public.price_advisor_settings_save_v1(uuid,jsonb)'::regprocedure)), 'both are security definer with an empty search_path');
select ok(not has_function_privilege('anon', 'public.price_advisor_evidence_v1(uuid)', 'execute') and has_function_privilege('authenticated', 'public.price_advisor_evidence_v1(uuid)', 'execute'), 'evidence: signed-in people only');
select ok(not has_function_privilege('anon', 'public.price_advisor_settings_save_v1(uuid,jsonb)', 'execute') and has_function_privilege('authenticated', 'public.price_advisor_settings_save_v1(uuid,jsonb)', 'execute'), 'settings: signed-in people only');
select ok(not has_function_privilege('authenticated', 'public.advisor_stays_v1(uuid)', 'execute') and not has_function_privilege('anon', 'public.advisor_stays_v1(uuid)', 'execute'), 'the stay list is internal');
select ok(not has_table_privilege('authenticated', 'public.airbnb_month_reports', 'select') and not has_table_privilege('anon', 'public.airbnb_month_reports', 'select'), 'the monthly totals are closed to every app');
select ok(not has_table_privilege('authenticated', 'public.price_advisor_settings', 'select') and not has_table_privilege('authenticated', 'public.price_advisor_settings', 'insert'), 'the settings table is reached through the functions only');
select is((select provolatile::text from pg_proc where oid = 'public.price_advisor_evidence_v1(uuid)'::regprocedure), 's', 'the evidence function only reads');

insert into public.properties(id, name, is_active) values
  ('e8500000-0000-4000-8000-0000000000a1', 'Synthetic Evidence A', true),
  ('e8500000-0000-4000-8000-0000000000a2', 'Synthetic Evidence B empty', true);
insert into auth.users(id) values ('e8600000-0000-4000-8000-0000000000a1'), ('e8600000-0000-4000-8000-0000000000a2');
insert into public.staff_access_profiles(user_id, role) values ('e8600000-0000-4000-8000-0000000000a1', 'owner'), ('e8600000-0000-4000-8000-0000000000a2', 'cleaner');
insert into public.staff_property_access(user_id, property_id) values ('e8600000-0000-4000-8000-0000000000a2', 'e8500000-0000-4000-8000-0000000000a1');

insert into public.airbnb_reservations(property_id, confirmation_code, source, status, checkin_date, checkout_date, host_service_fee, host_payout, payout_amount, cancelled_at, created_at)
select 'e8500000-0000-4000-8000-0000000000a1', v.code, v.src, v.st, public.manila_today() + v.a, public.manila_today() + v.b, v.fee, v.host, v.paid, (public.manila_today() + v.canc + time '12:00') at time zone 'Asia/Manila', (public.manila_today() + v.a - 9 + time '12:00') at time zone 'Asia/Manila'
from (values
  ('ZEVA1',     'airbnb', 'completed', -60, -57, 600::numeric, 2400::numeric, 2000::numeric, null::int),  -- 3 nights (-60,-59,-58); booked at 2400, 2000 was paid
  ('ZEVA2',     'airbnb', 'confirmed', -50, -49, 200, 800, null, null),                                     -- 1 night (-50); nothing paid yet, so the booked 800
  ('ZEVA3',     'airbnb', 'cancelled', -40, -36, 500, 2000, 700, -39),                                      -- cancelled the day after check-in: 1 night slept (-40), no price
  ('ZEVA4',     'airbnb', 'cancelled', -30, -28, 500, 2000, 900, -30),                                      -- cancelled on the check-in day: no night
  ('ZEVA5',     'airbnb', 'cancelled', -28, -26, 500, 2000, null, -33),                                     -- cancelled before: no night
  ('ZEVA6',     'airbnb', 'confirmed',  10,  12, null, 1500, null, null),                                   -- to come: listed, not in the totals so far
  ('DIRECT:zz', 'direct', 'confirmed', -20, -18, null, null, null, null)                                    -- the mirror of the direct stay below: not a second stay, and never Airbnb's
) v(code, src, st, a, b, fee, host, paid, canc);
insert into public.booking_inquiries(property_id, guest_name, guest_phone, checkin_date, checkout_date, source, status, total_amount, submitted_at) values
  ('e8500000-0000-4000-8000-0000000000a1', 'Synthetic Guest', '0000000000', public.manila_today() - 20, public.manila_today() - 18, 'direct', 'confirmed', 3000, (public.manila_today() - 22 + time '12:00') at time zone 'Asia/Manila'); -- 2 nights (-20,-19)
insert into public.airbnb_transactions(property_id, row_type, txn_date, confirmation_code, booking_date, row_hash) values
  ('e8500000-0000-4000-8000-0000000000a1', 'reservation', public.manila_today() - 57, 'ZEVA1', public.manila_today() - 75, 'zz-advisor-evidence-1'); -- Airbnb's own booking date wins over the day the row was made
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, block_reason, block_reason_source) values
  ('e8500000-0000-4000-8000-0000000000a1', 'zev-brown', 'airbnb', 'blocked', public.manila_today() - 15, public.manila_today() - 13, 'brownout', 'auto'),      -- held: -15,-14
  ('e8500000-0000-4000-8000-0000000000a1', 'zev-why',   'airbnb', 'blocked', public.manila_today() - 12, public.manila_today() - 11, null, null),              -- maybe closed: -12
  ('e8500000-0000-4000-8000-0000000000a1', 'zev-guess', 'airbnb', 'blocked', public.manila_today() - 10, public.manila_today() - 9, 'maintenance', 'assumed'),  -- maybe closed: -10 (nobody confirmed the reason)
  ('e8500000-0000-4000-8000-0000000000a1', 'zev-sold',  'airbnb', 'blocked', public.manila_today() - 59, public.manila_today() - 58, null, null),              -- a guest slept there: neither
  ('e8500000-0000-4000-8000-0000000000a1', 'zev-later', 'airbnb', 'blocked', public.manila_today() + 5, public.manila_today() + 6, null, null);                -- still to come: neither
insert into public.airbnb_month_reports(property_id, month, gross, taken_back, fee, paid, nights) values
  ('e8500000-0000-4000-8000-0000000000a1', '2025-02-01', 3000, 100, 500, 2400, 3), ('e8500000-0000-4000-8000-0000000000a1', '2025-03-01', 1000, 0, 200, 800, 1);
insert into public.transactions(property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name) values
  ('e8500000-0000-4000-8000-0000000000a1', 'income', 'airbnb_income', 'confirmed', 'airbnb_payout_email', '2025-02-10', 1500, 'Zz V1'),
  ('e8500000-0000-4000-8000-0000000000a1', 'income', 'airbnb_income', 'confirmed', 'airbnb_payout_email', '2025-02-28', 900, 'Zz V2'),   -- Feb = 2400: matches
  ('e8500000-0000-4000-8000-0000000000a1', 'income', 'airbnb_income', 'confirmed', 'airbnb_payout_email', '2025-03-05', 750, 'Zz V3'),   -- Mar = 750 of 800: does not
  ('e8500000-0000-4000-8000-0000000000a1', 'income', 'airbnb_income', 'void',      'airbnb_payout_email', '2025-03-06', 50, 'Zz V4'),
  ('e8500000-0000-4000-8000-0000000000a1', 'income', 'airbnb_income', 'confirmed', 'airbnb_email',        '2025-03-07', 50, 'Zz V5'),    -- the estimate made at booking is not a payout
  ('e8500000-0000-4000-8000-0000000000a1', 'expense', 'supplies', 'confirmed', 'manual', public.manila_today() - 70, 400, 'Zz V6'),
  ('e8500000-0000-4000-8000-0000000000a1', 'expense', 'supplies', 'pending_review', 'manual', public.manila_today() - 70, 9999, 'Zz V7'), -- nobody has confirmed it
  ('e8500000-0000-4000-8000-0000000000a1', 'expense', 'cohost_fee', 'confirmed', 'airbnb', public.manila_today() - 70, 555, 'Zz V8');     -- Airbnb took it before paying: the payout already shows it

select throws_ok($$insert into public.airbnb_month_reports(property_id, month, gross, fee, paid, nights) values ('e8500000-0000-4000-8000-0000000000a1', '2025-04-01', 1000, 200, 900, 1)$$, '23514', null, 'a month that does not add up is refused');
select throws_ok($$insert into public.airbnb_month_reports(property_id, month, gross, fee, paid, nights) values ('e8500000-0000-4000-8000-0000000000a1', '2025-04-15', 1000, 200, 800, 1)$$, '23514', null, 'a month is its first day');

create function pg_temp.ev(p uuid default 'e8500000-0000-4000-8000-0000000000a1') returns jsonb language sql as $$ select public.price_advisor_evidence_v1(p) $$;
create function pg_temp.stay(a integer) returns jsonb language sql as $$ select s from jsonb_array_elements(pg_temp.ev() -> 'stays') s where (s ->> 'a')::date = public.manila_today() + a $$;
create function pg_temp.off(k text) returns integer[] language sql as $$ select array_agg(d.v::date - public.manila_today() order by d.v) from jsonb_array_elements_text(pg_temp.ev() -> k) d(v) $$;

select set_config('request.jwt.claims', json_build_object('sub', 'e8600000-0000-4000-8000-0000000000a2', 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true);
select set_config('role', 'authenticated', true);
select throws_ok($$select public.price_advisor_evidence_v1('e8500000-0000-4000-8000-0000000000a1')$$, '42501', 'read_finance denied', 'a cleaner cannot read it');
select throws_ok($$select public.price_advisor_settings_save_v1('e8500000-0000-4000-8000-0000000000a1', '{}')$$, '42501', 'advisor settings denied', 'a cleaner cannot change the settings');
select set_config('request.jwt.claims', json_build_object('sub', 'e8600000-0000-4000-8000-0000000000a1', 'role', 'authenticated', 'aal', 'aal2', 'app_metadata', json_build_object('role', 'owner'), 'iat', extract(epoch from now())::bigint)::text, true);

select is(jsonb_array_length(pg_temp.ev() -> 'stays'), 5, 'five stays: ZEVA1, ZEVA2, the night slept of ZEVA3, the direct stay, ZEVA6');
select is((pg_temp.ev() ->> 'history_start')::date, public.manila_today() - 60, 'history starts at the first stay');
select is((pg_temp.stay(-60) ->> 'paid')::numeric, 2000::numeric, 'a finished stay counts what was paid, not the first price');
select is((pg_temp.stay(-60) ->> 'on')::date, public.manila_today() - 75, 'booked on: Airbnb''s own date');
select is((pg_temp.stay(-50) ->> 'paid')::numeric, 800::numeric, 'a stay not paid yet counts the booked payout');
select is((pg_temp.stay(-50) ->> 'on')::date, public.manila_today() - 59, 'booked on: the day the row was made, in Manila');
select is((pg_temp.stay(-40) ->> 'b')::date, public.manila_today() - 39, 'a stay cancelled the day after check-in keeps one night');
select is(pg_temp.stay(-40) -> 'paid', 'null'::jsonb, 'and says nothing about a price');
select is(pg_temp.stay(-40) -> 'cut', 'true'::jsonb, 'and is marked');
select is(pg_temp.stay(-30), null, 'cancelled on the check-in day: no stay');
select is(pg_temp.stay(-20) ->> 'ch', 'direct', 'the direct stay is there once, as direct');
select is((pg_temp.stay(-20) ->> 'paid')::numeric, 3000::numeric, 'with what the guest pays');
select ok(pg_temp.ev()::text !~ 'ZEVA|Synthetic Guest|0000000000', 'no code, name or phone number leaves the server');
select is(pg_temp.off('held'), array[-15, -14], 'held: the brownout nights');
select is(pg_temp.off('maybe_closed'), array[-12, -10], 'maybe closed: blocked without a reason somebody gave, never a night a guest slept or one still to come');
select is((pg_temp.ev() #>> '{check,nights}')::integer, 7, 'nights sold so far: 3 + 1 + 1 + 2');
select is((pg_temp.ev() #>> '{check,paid}')::numeric, 5800::numeric, 'paid so far: 2000 + 800 + 3000');
select is((pg_temp.ev() #>> '{months,0,app_paid}')::numeric, 2400::numeric, 'February: the payouts match Airbnb''s report');
select is((pg_temp.ev() #>> '{months,1,app_paid}')::numeric, 750::numeric, 'March: they do not (void rows and booking estimates are not payouts)');
-- Fee: ZEVA1 600 of 3000, ZEVA2 200 of 1000 = 800 / 4000
select is((pg_temp.ev() #>> '{costs,fee}')::numeric, 0.2::numeric, 'Airbnb''s fee now: 800 of 4000');
select is(pg_temp.ev() #> '{costs,power_night}', 'null'::jsonb, 'no meter reading: the power of a night is unknown, never 0');
select is(jsonb_array_length(pg_temp.ev('e8500000-0000-4000-8000-0000000000a2') -> 'stays'), 0, 'a property without stays has none');
select is((select string_agg((c ->> 'category') || ' ' || (c ->> 'total'), ',') from jsonb_array_elements(public.price_advisor_inputs_v1('e8500000-0000-4000-8000-0000000000a1', public.manila_today(), public.manila_today()) -> 'expenses' -> 'categories') c), 'supplies 400.00', 'price_advisor_inputs_v1: unconfirmed expenses and Airbnb''s own deductions are not running costs');

select is(pg_temp.ev() -> 'settings', 'null'::jsonb, 'no shared settings yet');
select lives_ok($$select public.price_advisor_settings_save_v1('e8500000-0000-4000-8000-0000000000a1', '{"sup":"150","keep":"20,000","useExp":1}')$$, 'the owner saves them');
select is(pg_temp.ev() #>> '{settings,sup}', '150', 'and every phone reads them');
select throws_ok($$select public.price_advisor_settings_save_v1('e8500000-0000-4000-8000-0000000000a1', '{"sup":"-900"}')$$, '22023', 'invalid advisor settings', 'a cost below nothing would hide a loss');
select throws_ok($$select public.price_advisor_settings_save_v1('e8500000-0000-4000-8000-0000000000a1', '{"lo":"1000"}')$$, '22023', 'invalid advisor settings', 'limits live in the pricing settings, not here');
select throws_ok($$select public.price_advisor_settings_save_v1('e8500000-0000-4000-8000-0000000000a1', '[1]')$$, '22023', 'invalid advisor settings', 'anything but an object is refused');

reset role;
select * from finish();
rollback;
