-- Release staff_guest_ledger_20261216 (lane BQ1, Phase B / M8): staff_guest_ledger_v1. Plan: docs/guest-flow-review-20261129/phase-b-plan.md 4.1.
-- Synthetic, invented data only (public repo), on properties private to this suite; every row is created here and goes with the closing rollback.
-- The RPC is called as the role that calls it in production (authenticated, with a JWT claim); results are read back as the session owner.
--   users   c1 owner  c2 admin (access to P only)  c3 cleaner  c4 finance
--   guests  b1 mixed history   b2 no stay, no ID   b3 fourteen Airbnb stays   b4 ID flag   b5 companion ID photo   bx other property
--   b1 stays, newest check-in first: D1 direct upcoming (money, two proofs), A3 Airbnb inside, A1 Airbnb departed, D2 direct departed (paid in full)
--            excluded: A2 Airbnb cancelled, D3 direct pending, D4 direct cancelled
-- manage_operations and manage_booking are held by the same roles today (owner, admin), so "operations without booking" cannot be reached with the real matrix:
-- the money-hidden cases swap in a matrix where admin lacks manage_booking, inside this transaction only (rolled back with everything else).
begin;
select plan(38);

-- 1. shape and grants --------------------------------------------------------------------------------------------------------------------------------
select is((select concat_ws('+', case when has_function_privilege('anon', p.oid, 'execute') then 'anon' end,
                                 case when has_function_privilege('authenticated', p.oid, 'execute') then 'auth' end,
                                 case when has_function_privilege('service_role', p.oid, 'execute') then 'service' end)
             from pg_proc p where p.oid = 'public.staff_guest_ledger_v1(uuid,uuid,uuid)'::regprocedure),
  'auth', 'execute for authenticated only: not anon, not service_role');
select is((select count(*)::int from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
            where p.oid = 'public.staff_guest_ledger_v1(uuid,uuid,uuid)'::regprocedure and a.grantee = 0), 0, 'nothing granted to PUBLIC');
select ok((select p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""'] from pg_proc p
            where p.oid = 'public.staff_guest_ledger_v1(uuid,uuid,uuid)'::regprocedure),
  'stable, security definer, empty search_path');

-- fixtures -------------------------------------------------------------------------------------------------------------------------------------------
insert into public.properties(id, name, is_active) values
  ('cd1e0000-0000-4000-8000-0000000000a1', 'Synthetic Ledger P', true),
  ('cd1e0000-0000-4000-8000-0000000000a2', 'Synthetic Ledger Other', true);
insert into auth.users(id) values ('cd1e0000-0000-4000-8000-0000000000c1'), ('cd1e0000-0000-4000-8000-0000000000c2'),
                                  ('cd1e0000-0000-4000-8000-0000000000c3'), ('cd1e0000-0000-4000-8000-0000000000c4');
insert into public.staff_access_profiles(user_id, role, note) values
  ('cd1e0000-0000-4000-8000-0000000000c1', 'owner',   'Owner C1'),
  ('cd1e0000-0000-4000-8000-0000000000c2', 'admin',   'Admin C2'),
  ('cd1e0000-0000-4000-8000-0000000000c3', 'cleaner', 'Cleaner C3'),
  ('cd1e0000-0000-4000-8000-0000000000c4', 'finance', 'Finance C4');
insert into public.staff_property_access(user_id, property_id)
select u, 'cd1e0000-0000-4000-8000-0000000000a1'::uuid
  from unnest(array['cd1e0000-0000-4000-8000-0000000000c1', 'cd1e0000-0000-4000-8000-0000000000c2',
                    'cd1e0000-0000-4000-8000-0000000000c3', 'cd1e0000-0000-4000-8000-0000000000c4']::uuid[]) u;

create function pg_temp.today() returns date language sql as $$ select (now() at time zone 'Asia/Manila')::date $$;
create function pg_temp.d(n integer) returns date language sql as $$ select pg_temp.today() + n $$;
create function pg_temp.claims(p_user uuid) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;
-- the RPC as a signed-in user; an error comes back as {"err": "<sqlstate>"} so the role is always reset
create function pg_temp.led(p_user uuid, p_prop uuid, p_guest uuid, p_booking uuid default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(p_user);
  set local role authenticated;
  begin
    r := public.staff_guest_ledger_v1(p_prop, p_guest, p_booking);
  exception when others then
    r := jsonb_build_object('err', sqlstate);
  end;
  reset role;
  return r;
end $f$;
create function pg_temp.own(p_guest uuid, p_booking uuid default null) returns jsonb language sql as $$
  select pg_temp.led('cd1e0000-0000-4000-8000-0000000000c1', 'cd1e0000-0000-4000-8000-0000000000a1', p_guest, p_booking) $$;
create function pg_temp.k(r jsonb, i integer, key text) returns text language sql as $$ select r -> 'stays' -> i ->> key $$;

insert into public.guests(id, property_id, name, phone) values
  ('cd1e0000-0000-4000-8000-0000000000b1', 'cd1e0000-0000-4000-8000-0000000000a1', 'Synthetic Ledger Guest One', '09990000201'),
  ('cd1e0000-0000-4000-8000-0000000000b2', 'cd1e0000-0000-4000-8000-0000000000a1', 'Synthetic Ledger Guest Two', '09990000202'),
  ('cd1e0000-0000-4000-8000-0000000000b3', 'cd1e0000-0000-4000-8000-0000000000a1', 'Synthetic Ledger Guest Three', '09990000203'),
  ('cd1e0000-0000-4000-8000-0000000000b4', 'cd1e0000-0000-4000-8000-0000000000a1', 'Synthetic Ledger Guest Four', '09990000204'),
  ('cd1e0000-0000-4000-8000-0000000000b5', 'cd1e0000-0000-4000-8000-0000000000a1', 'Synthetic Ledger Guest Five', '09990000205'),
  ('cd1e0000-0000-4000-8000-0000000000bf', 'cd1e0000-0000-4000-8000-0000000000a2', 'Synthetic Ledger Guest Other', '09990000209');
insert into public.guest_profile_details(guest_id, property_id, id_on_file) values
  ('cd1e0000-0000-4000-8000-0000000000b4', 'cd1e0000-0000-4000-8000-0000000000a1', true),
  ('cd1e0000-0000-4000-8000-0000000000b5', 'cd1e0000-0000-4000-8000-0000000000a1', false);
insert into public.guest_companions(id, guest_id, property_id, name, id_photo_path) values
  ('cd1e0000-0000-4000-8000-0000000000e5', 'cd1e0000-0000-4000-8000-0000000000b5', 'cd1e0000-0000-4000-8000-0000000000a1', 'Synthetic Ledger Companion',
   'cd1e0000-0000-4000-8000-0000000000e5/ledger-id-path-0001.jpg');

-- Airbnb: A1 departed, A2 cancelled, A3 inside now; G3 has fourteen
insert into public.airbnb_reservations(id, property_id, confirmation_code, source, status, guest_id, guest_name, checkin_date, checkout_date) values
  ('cd1e0000-0000-4000-8000-0000000000f1', 'cd1e0000-0000-4000-8000-0000000000a1', 'SYNLEDGER-A1', 'airbnb', 'completed', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', pg_temp.d(-60), pg_temp.d(-58)),
  ('cd1e0000-0000-4000-8000-0000000000f2', 'cd1e0000-0000-4000-8000-0000000000a1', 'SYNLEDGER-A2', 'airbnb', 'cancelled', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', pg_temp.d(10), pg_temp.d(12)),
  ('cd1e0000-0000-4000-8000-0000000000f3', 'cd1e0000-0000-4000-8000-0000000000a1', 'SYNLEDGER-A3', 'airbnb', 'confirmed', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', pg_temp.d(-1), pg_temp.d(1)),
  ('cd1e0000-0000-4000-8000-0000000000f4', 'cd1e0000-0000-4000-8000-0000000000a2', 'SYNLEDGER-AX', 'airbnb', 'completed', 'cd1e0000-0000-4000-8000-0000000000bf', 'Synthetic Ledger Guest Other', pg_temp.d(-30), pg_temp.d(-28));
insert into public.airbnb_reservations(property_id, confirmation_code, source, status, guest_id, guest_name, checkin_date, checkout_date)
select 'cd1e0000-0000-4000-8000-0000000000a1', 'SYNLEDGER-G3-' || i, 'airbnb', 'completed', 'cd1e0000-0000-4000-8000-0000000000b3', 'Synthetic Ledger Guest Three',
       pg_temp.d(-10 * i - 20), pg_temp.d(-10 * i - 18)
  from generate_series(1, 14) i;

-- direct bookings: D1 upcoming, D2 departed, D3 pending, D4 cancelled, D5 no guest, DX at the other property, NA a non-direct row of guest one
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, guest_phone, checkin_date, checkout_date, pax, status, source, total_amount, deposit_amount) values
  ('cd1e0000-0000-4000-8000-0000000000d1', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', '09990000201', pg_temp.d(30), pg_temp.d(32), 2, 'confirmed', 'direct', 5400, 2700),
  ('cd1e0000-0000-4000-8000-0000000000d2', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', '09990000201', pg_temp.d(-90), pg_temp.d(-88), 2, 'confirmed', 'direct', 4000, 4000),
  ('cd1e0000-0000-4000-8000-0000000000d3', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', '09990000201', pg_temp.d(50), pg_temp.d(52), 2, 'pending', 'direct', 4000, 0),
  ('cd1e0000-0000-4000-8000-0000000000d4', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', '09990000201', pg_temp.d(60), pg_temp.d(62), 2, 'cancelled', 'direct', 4000, 0),
  ('cd1e0000-0000-4000-8000-0000000000d5', 'cd1e0000-0000-4000-8000-0000000000a1', null, 'Synthetic Ledger Nobody', '09990000206', pg_temp.d(70), pg_temp.d(72), 2, 'confirmed', 'direct', 4000, 0),
  ('cd1e0000-0000-4000-8000-0000000000d6', 'cd1e0000-0000-4000-8000-0000000000a2', 'cd1e0000-0000-4000-8000-0000000000bf', 'Synthetic Ledger Guest Other', '09990000209', pg_temp.d(80), pg_temp.d(82), 2, 'confirmed', 'direct', 4000, 0),
  ('cd1e0000-0000-4000-8000-0000000000d7', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1', 'Synthetic Ledger Guest One', '09990000201', pg_temp.d(90), pg_temp.d(92), 2, 'confirmed', 'synthetic_other', 4000, 0);
-- the calendar rows: both live uid shapes for direct stays, a linked row for A3; A1 has none
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('cd1e0000-0000-4000-8000-0000000000a1', 'direct:cd1e0000-0000-4000-8000-0000000000d1', 'direct', 'confirmed', pg_temp.d(30), pg_temp.d(32), 'Synthetic Ledger Guest One'),
  ('cd1e0000-0000-4000-8000-0000000000a1', 'cascade-direct-cd1e0000-0000-4000-8000-0000000000d2', 'direct', 'confirmed', pg_temp.d(-90), pg_temp.d(-88), 'Synthetic Ledger Guest One')
on conflict (uid, property_id) do nothing;
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, linked_reservation_id) values
  ('cd1e0000-0000-4000-8000-0000000000a1', 'ledger-link-a3', 'airbnb', 'confirmed', pg_temp.d(-1), pg_temp.d(1), 'Synthetic Ledger Guest One', 'cd1e0000-0000-4000-8000-0000000000f3');
-- payments of D1: a stay payment with a proof, a newer security deposit with a proof, a voided stay payment and a voided newer proof (both ignored); D2 paid in full
insert into public.booking_payments(id, property_id, booking_id, kind, amount, method, reference, received_on, proof_path, content_hash, idempotency_key, voided_at, void_reason, created_at) values
  ('cd1e0000-0000-4000-8000-0000000001a1', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000d1', 'stay', 2700, 'gcash_qr', 'SYNLEDGERREF001', pg_temp.d(-3),
   'staff/cd1e0000-0000-4000-8000-0000000000d1/aaaaaaaa-1111.jpg', repeat('a', 64), 'ledger-pay-d1-stay-0001', null, null, now() - interval '3 days'),
  ('cd1e0000-0000-4000-8000-0000000001a2', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000d1', 'security_deposit', 500, 'cash', null, pg_temp.d(-2),
   'staff/cd1e0000-0000-4000-8000-0000000000d1/bbbbbbbb-2222.jpg', repeat('b', 64), 'ledger-pay-d1-dep-0002', null, null, now() - interval '2 days'),
  ('cd1e0000-0000-4000-8000-0000000001a3', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000d1', 'stay', 1000, 'cash', null, pg_temp.d(-1),
   null, null, 'ledger-pay-d1-void-0003', now(), 'synthetic: wrong booking', now() - interval '1 day'),
  ('cd1e0000-0000-4000-8000-0000000001a4', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000d1', 'stay', 100, 'bank', 'SYNLEDGERREF002', pg_temp.d(-1),
   'staff/cd1e0000-0000-4000-8000-0000000000d1/cccccccc-3333.jpg', repeat('c', 64), 'ledger-pay-d1-void-0004', now(), 'synthetic: wrong booking', now() - interval '1 hour'),
  ('cd1e0000-0000-4000-8000-0000000001b1', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000d2', 'stay', 4000, 'cash', null, pg_temp.d(-95),
   null, null, 'ledger-pay-d2-stay-0001', null, null, now() - interval '95 days');
create temp table lg_before as select deposit_amount from public.booking_inquiries where id = 'cd1e0000-0000-4000-8000-0000000000d1';

-- 2. gate: signed in, manage_operations on the property ---------------------------------------------------------------------------------------------
select is(concat_ws(',',
    pg_temp.led(null, 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1') ->> 'err',
    pg_temp.led('cd1e0000-0000-4000-8000-0000000000c3', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1') ->> 'err',
    pg_temp.led('cd1e0000-0000-4000-8000-0000000000c4', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1') ->> 'err',
    pg_temp.led('cd1e0000-0000-4000-8000-0000000000c1', null, 'cd1e0000-0000-4000-8000-0000000000b1') ->> 'err'),
  '42501,42501,42501,42501', 'no user, cleaner, finance and a missing property are refused with 42501');
select is(pg_temp.led('cd1e0000-0000-4000-8000-0000000000c2', 'cd1e0000-0000-4000-8000-0000000000a2', 'cd1e0000-0000-4000-8000-0000000000bf') ->> 'err', '42501',
  'an admin with access to P only is refused for the other property');
select is(concat_ws(',', pg_temp.own('cd1e0000-0000-4000-8000-0000000000b1') ->> 'ok',
                         pg_temp.led('cd1e0000-0000-4000-8000-0000000000c2', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1') ->> 'ok'),
  'true,true', 'owner and admin read it');

-- 3. input rule and not_found ------------------------------------------------------------------------------------------------------------------------
select is(concat_ws(',', pg_temp.own('cd1e0000-0000-4000-8000-0000000000b1', 'cd1e0000-0000-4000-8000-0000000000d1') ->> 'outcome', pg_temp.own(null, null) ->> 'outcome'),
  'invalid_input,invalid_input', 'both ids or neither: invalid_input');
select is(concat_ws(',',
    pg_temp.own('cd1e0000-0000-4000-8000-0000000000bf') ->> 'outcome',
    pg_temp.own('cd1e0000-0000-4000-8000-00000000dead') ->> 'outcome',
    pg_temp.own(null, 'cd1e0000-0000-4000-8000-0000000000d7') ->> 'outcome',
    pg_temp.own(null, 'cd1e0000-0000-4000-8000-0000000000d6') ->> 'outcome',
    pg_temp.own(null, 'cd1e0000-0000-4000-8000-00000000beef') ->> 'outcome'),
  'not_found,not_found,not_found,not_found,not_found',
  'a guest of another property, an unknown guest, a non-direct booking id, a direct booking of another property and an unknown booking are not_found');
select is(concat_ws(',', pg_temp.own(null, 'cd1e0000-0000-4000-8000-0000000000d5') ->> 'outcome', (pg_temp.own(null, 'cd1e0000-0000-4000-8000-0000000000d5') ->> 'ok')),
  'no_guest,false', 'a direct booking with no guest yet: no_guest');

-- 4. one guest with a mixed history ------------------------------------------------------------------------------------------------------------------
create temp table lg_r(k text primary key, r jsonb);
insert into lg_r values ('g1', pg_temp.own('cd1e0000-0000-4000-8000-0000000000b1')),
                        ('d1', pg_temp.own(null, 'cd1e0000-0000-4000-8000-0000000000d1'));
select is((select concat_ws('|', r ->> 'ok', r ->> 'guest_id', r ->> 'money', r ->> 'stay_count', r ->> 'truncated', jsonb_array_length(r -> 'stays')) from lg_r where k = 'g1'),
  'true|cd1e0000-0000-4000-8000-0000000000b1|true|4|false|4', 'shape: ok, guest, money, four stays (cancelled, pending and cancelled direct left out), not truncated');
select is((select string_agg(pg_temp.k(r, i, 'source') || ':' || pg_temp.k(r, i, 'phase'), ',' order by i) from lg_r, generate_series(0, 3) i where k = 'g1'),
  'direct:upcoming,airbnb:inside,airbnb:departed,direct:departed', 'newest check-in first, each stay with its phase');
select is((select string_agg(pg_temp.k(r, i, 'checkin_date'), ',' order by i) from lg_r, generate_series(0, 3) i where k = 'g1'),
  pg_temp.d(30)::text || ',' || pg_temp.d(-1)::text || ',' || pg_temp.d(-60)::text || ',' || pg_temp.d(-90)::text, 'the check-in dates, descending');
select is((select concat_ws('|', pg_temp.k(r, 0, 'nights'), pg_temp.k(r, 1, 'nights'), pg_temp.k(r, 3, 'nights')) from lg_r where k = 'g1'), '2|2|2', 'nights');
select is((select concat_ws('|', pg_temp.k(r, 0, 'booking_id'), (r -> 'stays' -> 1 -> 'booking_id')::text, pg_temp.k(r, 3, 'booking_id')) from lg_r where k = 'g1'),
  'cd1e0000-0000-4000-8000-0000000000d1|null|cd1e0000-0000-4000-8000-0000000000d2', 'a direct stay carries its booking id, an Airbnb stay null');
select is((select concat_ws('|', pg_temp.k(r, 0, 'uid'), pg_temp.k(r, 1, 'uid'), coalesce(pg_temp.k(r, 2, 'uid'), '-'), pg_temp.k(r, 3, 'uid')) from lg_r where k = 'g1'),
  'direct:cd1e0000-0000-4000-8000-0000000000d1|ledger-link-a3|-|cascade-direct-cd1e0000-0000-4000-8000-0000000000d2',
  'uid: both direct shapes, the linked row of an Airbnb stay, null when there is no calendar row');
select is((select r -> 'stays' from lg_r where k = 'd1'), (select r -> 'stays' from lg_r where k = 'g1'), 'by booking id: the same stays as by the guest of that booking');
select is((select r ->> 'guest_id' from lg_r where k = 'd1'), 'cd1e0000-0000-4000-8000-0000000000b1', 'by booking id: the booking''s guest');

-- 5. money -------------------------------------------------------------------------------------------------------------------------------------------
select is((select concat_ws('|', pg_temp.k(r, 0, 'total'), pg_temp.k(r, 0, 'paid'), pg_temp.k(r, 0, 'owed'), pg_temp.k(r, 0, 'deposit_paid'), pg_temp.k(r, 0, 'payments')) from lg_r where k = 'g1'),
  '5400.00|2700.00|2700.00|500.00|1', 'D1: total, paid, owed from the one money rule; the deposit is apart from paid; the voided payments count for nothing');
select is((select concat_ws('|', pg_temp.k(r, 3, 'total'), pg_temp.k(r, 3, 'paid'), pg_temp.k(r, 3, 'owed'), pg_temp.k(r, 3, 'deposit_paid'), pg_temp.k(r, 3, 'payments')) from lg_r where k = 'g1'),
  '4000.00|4000.00|0.00|0.00|1', 'D2: paid in full, nothing owed, no deposit');
select is((select concat_ws('|', r -> 'stays' -> 0 -> 'proof' ->> 'payment_id', r -> 'stays' -> 0 -> 'proof' ->> 'path') from lg_r where k = 'g1'),
  'cd1e0000-0000-4000-8000-0000000001a2|staff/cd1e0000-0000-4000-8000-0000000000d1/bbbbbbbb-2222.jpg',
  'D1 proof: the newest live payment row with a proof (the voided newer one is ignored)');
select is((select r -> 'stays' -> 3 -> 'proof' from lg_r where k = 'g1'), 'null'::jsonb, 'D2 has no proof row: proof is null');
select is((select count(*)::int from lg_r, jsonb_array_elements(r -> 'stays') s
            where k = 'g1' and s ->> 'source' = 'airbnb'
              and s -> 'total' = 'null'::jsonb and s -> 'paid' = 'null'::jsonb and s -> 'owed' = 'null'::jsonb
              and s -> 'deposit_paid' = 'null'::jsonb and s -> 'payments' = 'null'::jsonb and s -> 'proof' = 'null'::jsonb),
  2, 'an Airbnb stay carries no money even for the owner: all six money keys are present and null');

-- 6. limit 12, newest first, truncated ---------------------------------------------------------------------------------------------------------------
insert into lg_r values ('g3', pg_temp.own('cd1e0000-0000-4000-8000-0000000000b3')), ('g2', pg_temp.own('cd1e0000-0000-4000-8000-0000000000b2'));
select is((select concat_ws('|', r ->> 'stay_count', r ->> 'truncated', jsonb_array_length(r -> 'stays')) from lg_r where k = 'g3'), '14|true|12',
  'fourteen stays: stay_count 14, truncated, twelve rows');
select is((select string_agg(pg_temp.k(r, i, 'checkin_date'), ',' order by i) from lg_r, generate_series(0, 11) i where k = 'g3'),
  (select string_agg(pg_temp.d(-10 * n - 20)::text, ',' order by n) from generate_series(1, 12) n),
  'the twelve rows are the twelve newest, in order');
select is((select concat_ws('|', r ->> 'stay_count', r ->> 'truncated', r -> 'stays') from lg_r where k = 'g2'), '0|false|[]', 'a guest with no stay: empty list, not truncated');

-- 7. ID flags ----------------------------------------------------------------------------------------------------------------------------------------
select is((select concat_ws('|',
    (pg_temp.own('cd1e0000-0000-4000-8000-0000000000b4') -> 'id' ->> 'on_file'),
    (pg_temp.own('cd1e0000-0000-4000-8000-0000000000b5') -> 'id' ->> 'on_file'),
    (r -> 'id' ->> 'on_file'), (r -> 'id' ->> 'may_add')) from lg_r where k = 'g2'),
  'true|true|false|true', 'on_file: the profile flag, or a companion photo; neither: false. may_add for staff who may see IDs');

-- 8. only what the plan names ------------------------------------------------------------------------------------------------------------------------
select is((select string_agg(key, ',' order by key) from lg_r, jsonb_object_keys(r) key where k = 'g1'),
  'guest_id,id,money,ok,stay_count,stays,truncated', 'top-level keys');
select is((select string_agg(key, ',' order by key) from lg_r, jsonb_object_keys(r -> 'id') key where k = 'g1'), 'may_add,on_file', 'id keys');
select is((select string_agg(distinct key, ',' order by key) from lg_r, jsonb_array_elements(r -> 'stays') s, jsonb_object_keys(s) key where k = 'g1'),
  'booking_id,checkin_date,checkout_date,deposit_paid,nights,owed,paid,payments,phase,proof,source,total,uid',
  'stay keys: no name, phone, reference or ID path');
select is((select string_agg(key, ',' order by key) from lg_r, jsonb_object_keys(r -> 'stays' -> 0 -> 'proof') key where k = 'g1'), 'path,payment_id', 'proof keys');
select ok((select bool_and(position(needle in lower(r::text)) = 0) from lg_r,
            unnest(array['synthetic ledger', '0999000020', 'synledgerref', 'ledger-id-path', 'cccccccc', 'receipt']) needle where k in ('g1', 'g3')),
  'no guest name, phone, reference, ID photo path or voided proof appears in the answer');

-- 9. reading writes nothing --------------------------------------------------------------------------------------------------------------------------
select is((select deposit_amount from public.booking_inquiries where id = 'cd1e0000-0000-4000-8000-0000000000d1'), (select deposit_amount from lg_before),
  'reading the ledger leaves deposit_amount alone (the totals rule is called read-only)');

-- 10. without manage_booking: dates and phase only ---------------------------------------------------------------------------------------------------
-- a matrix where admin lacks manage_booking (the live one gives it to owner and admin alike); rolled back with the rest
create or replace function public.staff_access_allowed(p_role text, p_action text, p_disabled_at timestamptz, p_aal text)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when p_disabled_at is not null then false
    when p_role = 'owner' then p_action in (
      'manage_staff','approve_payment','read_finance','read_operations','manage_operations','inspect_cleaning','submit_cleaning','manage_inventory','manage_maintenance',
      'manage_privacy','manage_booking','approve_refund','publish_rate_policy','manage_guest_inbox','report_supply')
    when p_role = 'admin' then p_action in (
      'manage_staff','approve_payment','read_finance','read_operations','manage_operations','inspect_cleaning','submit_cleaning','manage_inventory','manage_maintenance',
      'manage_privacy','approve_refund','publish_rate_policy','manage_guest_inbox','report_supply')
    when p_role = 'finance' then p_action in ('approve_payment','read_finance','read_operations','approve_refund')
    when p_role = 'cleaner' then p_action in ('read_operations','submit_cleaning','report_supply')
    else false end;
$$;
insert into lg_r values ('adm', pg_temp.led('cd1e0000-0000-4000-8000-0000000000c2', 'cd1e0000-0000-4000-8000-0000000000a1', 'cd1e0000-0000-4000-8000-0000000000b1')),
                        ('adm_d1', pg_temp.led('cd1e0000-0000-4000-8000-0000000000c2', 'cd1e0000-0000-4000-8000-0000000000a1', null, 'cd1e0000-0000-4000-8000-0000000000d1')),
                        ('own2', pg_temp.own('cd1e0000-0000-4000-8000-0000000000b1'));
select is((select concat_ws('|', r ->> 'ok', r ->> 'money', r ->> 'stay_count', jsonb_array_length(r -> 'stays')) from lg_r where k = 'adm'), 'true|false|4|4',
  'without manage_booking: the stays are listed and money is false');
select is((select count(*)::int from lg_r, jsonb_array_elements(r -> 'stays') s
            where k = 'adm' and s -> 'total' = 'null'::jsonb and s -> 'paid' = 'null'::jsonb and s -> 'owed' = 'null'::jsonb
              and s -> 'deposit_paid' = 'null'::jsonb and s -> 'payments' = 'null'::jsonb and s -> 'proof' = 'null'::jsonb),
  4, 'without manage_booking: amounts, payment count and proof are null on every stay, the direct ones too');
select is((select concat_ws('|', pg_temp.k(r, 0, 'source'), pg_temp.k(r, 0, 'phase'), pg_temp.k(r, 0, 'checkin_date'), pg_temp.k(r, 0, 'booking_id'), pg_temp.k(r, 0, 'uid'))
             from lg_r where k = 'adm'),
  'direct|upcoming|' || pg_temp.d(30)::text || '|cd1e0000-0000-4000-8000-0000000000d1|direct:cd1e0000-0000-4000-8000-0000000000d1',
  'without manage_booking: dates, phase, booking id and uid are still there');
select is((select r -> 'stays' from lg_r where k = 'adm_d1'), (select r -> 'stays' from lg_r where k = 'adm'), 'by booking id, the same, still without money');
select is((select concat_ws('|', r ->> 'money', pg_temp.k(r, 0, 'paid')) from lg_r where k = 'own2'), 'true|2700.00', 'the owner, under the same matrix, still sees the money');
select is((select r -> 'id' from lg_r where k = 'adm'), (select r -> 'id' from lg_r where k = 'own2'), 'the ID flags do not depend on manage_booking');

select * from finish();
rollback;
