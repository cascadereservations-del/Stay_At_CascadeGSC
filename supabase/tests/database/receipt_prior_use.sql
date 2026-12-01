-- Release staff_guest_ledger_20261216 (lane BQ1, Phase B / M4): receipt_prior_use_v1 is the ONE "receipt used before" rule (phase-b-plan.md 3.2, 3.4).
-- This file changes nothing: it pins the live body and proves every branch of the rule, so the caller that moves to it (upload-booking-receipt, lane BW1)
-- and the later drop of prior_receipt_use_v1 (lane BQ2) rest on tests, not on 0 repeats in history.
-- Synthetic, invented data only (public repo), on properties private to this suite; every row goes with the closing rollback.
-- The RPC is called as service_role (its only caller); booking_payment_add_v1 and booking_payment_void_v1 as the signed-in owner, for the parity cases.
--   bookings (private property P): 1 evidence image+reference   2 evidence with no reference   3 live payment, then removed (evidence withdrawn)
--            4 removed later payment   5 removed row 1   6 payment rows only   7 two rows, one per signal   8-11 four rows on one image (limit 3)
--            12 the booking being checked   13-17 reference parity cases   30 at the other property
begin;
select plan(28);

-- 0. the body this suite is about ---------------------------------------------------------------------------------------------------------------------
select is((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.receipt_prior_use_v1(uuid,text,text,uuid)'::regprocedure),
  '26c67f9d2344bb59b5294022e6eebe7d', 'receipt_prior_use_v1 is still the body the plan keeps (md5 of prosrc, CR stripped)');
select is((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public._booking_payment_totals_v1(uuid,boolean)'::regprocedure),
  'b4a2d398a675396bffb2280c56efa237', '_booking_payment_totals_v1, the one money rule the ledger reads, is the booking_folio_20261227 body (deposit figure anchored replace)');
select is((select pg_get_function_result('public.receipt_prior_use_v1(uuid,text,text,uuid)'::regprocedure)),
  'TABLE(booking_id uuid, guest_name text, seen_at timestamp with time zone, match text)', 'the four columns both callers share (PriorUse)');
select is((select concat_ws('+', case when has_function_privilege('anon', p.oid, 'execute') then 'anon' end,
                                 case when has_function_privilege('authenticated', p.oid, 'execute') then 'auth' end,
                                 case when has_function_privilege('service_role', p.oid, 'execute') then 'service' end)
             from pg_proc p where p.oid = 'public.receipt_prior_use_v1(uuid,text,text,uuid)'::regprocedure),
  'service', 'callable by service_role only');

-- fixtures -------------------------------------------------------------------------------------------------------------------------------------------
insert into public.properties(id, name, is_active) values
  ('cd2e0000-0000-4000-8000-0000000000a1', 'Synthetic Prior P', true),
  ('cd2e0000-0000-4000-8000-0000000000a2', 'Synthetic Prior Other', true);
insert into auth.users(id) values ('cd2e0000-0000-4000-8000-0000000000c1');
insert into public.staff_access_profiles(user_id, role, note) values ('cd2e0000-0000-4000-8000-0000000000c1', 'owner', 'Owner C1');
insert into public.staff_property_access(user_id, property_id) values ('cd2e0000-0000-4000-8000-0000000000c1', 'cd2e0000-0000-4000-8000-0000000000a1');

create function pg_temp.b(n integer) returns uuid language sql as $$ select md5('prior-use|' || n)::uuid $$;
create function pg_temp.h(c text) returns text language sql as $$ select repeat(c, 64) $$;
create function pg_temp.claims(p_user uuid) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;
-- "booking:match,..." in the order the function returns them; '-' for no line
create function pg_temp.prior(p_hash text, p_ref text, p_exclude uuid default null, p_prop uuid default 'cd2e0000-0000-4000-8000-0000000000a1') returns text language plpgsql as $f$
declare r text;
begin
  set local role service_role;
  select coalesce(string_agg(x.booking_id::text || ':' || x.match, ',' ), '-') into r
    from (select * from public.receipt_prior_use_v1(p_prop, p_hash, p_ref, p_exclude)) x;
  reset role;
  return r;
end $f$;
create function pg_temp.add(p_booking uuid, p_amount numeric, p_ref text, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims('cd2e0000-0000-4000-8000-0000000000c1');
  set local role authenticated;
  r := public.booking_payment_add_v1(p_booking, 'stay', p_amount, 'gcash_qr', p_ref, null, p_key);
  reset role;
  return r;
end $f$;
create function pg_temp.void(p_payment uuid) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims('cd2e0000-0000-4000-8000-0000000000c1');
  set local role authenticated;
  r := public.booking_payment_void_v1(p_payment, 'synthetic: wrong booking');
  reset role;
  return r;
end $f$;
create function pg_temp.pay(p_n integer, p_key text, p_hash text, p_ref text, p_ago interval default interval '0', p_voided boolean default false) returns void language sql as $$
  insert into public.booking_payments(property_id, booking_id, kind, amount, method, reference, received_on, content_hash, idempotency_key, voided_at, void_reason, created_at)
  values ('cd2e0000-0000-4000-8000-0000000000a1', pg_temp.b(p_n), 'stay', 10, 'gcash_qr', p_ref, (now() at time zone 'Asia/Manila')::date, p_hash, p_key,
          case when p_voided then now() end, case when p_voided then 'synthetic: removed' end, now() - p_ago)
$$;

insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, status, source, total_amount, deposit_amount)
select pg_temp.b(n), 'cd2e0000-0000-4000-8000-0000000000a1', 'Synthetic Prior ' || n, '0999000030' || n, current_date + 300 + n * 3, current_date + 302 + n * 3, 2, 'confirmed', 'direct', 100000, 0
  from generate_series(1, 17) n;
insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, status, source, total_amount, deposit_amount) values
  (pg_temp.b(30), 'cd2e0000-0000-4000-8000-0000000000a2', 'Synthetic Prior 30', '099900003030', current_date + 500, current_date + 502, 2, 'confirmed', 'direct', 100000, 0);

-- 1 evidence: image and reference on one booking; 2 evidence with a hash and no reference
select public.record_payment_evidence_candidate(pg_temp.b(1), 'receipt_ocr', 'receipt:prior-synthetic-1', pg_temp.h('a'), 'prior-synthetic-key-1', 'ocr-v1', now(), 100, 'PHP', 'SYNPRIOR0001', null, array['gcash_qr']);
select public.record_payment_evidence_candidate(pg_temp.b(2), 'receipt_ocr', 'receipt:prior-synthetic-2', pg_temp.h('2'), 'prior-synthetic-key-2', 'ocr-v1', now(), 100, 'PHP', null, null, array['gcash_qr']);
-- 4 removed later payment; 5 removed row 1; 6 payment rows only; 7 two rows (one per signal); 8-11 four rows on one image, newest first; 30 at the other property
select pg_temp.pay(4, 'prior-pay-4-0000000001', pg_temp.h('4'), 'SYNPRIOR0004', p_voided => true);
select pg_temp.pay(5, 'first:' || pg_temp.b(5)::text, pg_temp.h('5'), 'SYNPRIOR0005', p_voided => true);
select pg_temp.pay(6, 'prior-pay-6-0000000001', pg_temp.h('6'), 'SYNPRIOR0006');
select pg_temp.pay(7, 'prior-pay-7-0000000001', pg_temp.h('7'), null, interval '2 days');
select pg_temp.pay(7, 'prior-pay-7-0000000002', null, 'SYNPRIOR0007', interval '1 day');
select pg_temp.pay(8, 'prior-pay-8-0000000001', pg_temp.h('8'), 'SYNPRIOR0008', interval '1 day');
select pg_temp.pay(9, 'prior-pay-9-0000000001', pg_temp.h('8'), 'SYNPRIOR0009', interval '2 days');
select pg_temp.pay(10, 'prior-pay-10-000000001', pg_temp.h('8'), 'SYNPRIOR0010', interval '3 days');
select pg_temp.pay(11, 'prior-pay-11-000000001', pg_temp.h('8'), 'SYNPRIOR0011', interval '4 days');
insert into public.booking_payments(property_id, booking_id, kind, amount, method, reference, received_on, content_hash, idempotency_key)
values ('cd2e0000-0000-4000-8000-0000000000a2', pg_temp.b(30), 'stay', 10, 'gcash_qr', 'SYNPRIOR0030', current_date, pg_temp.h('9'), 'prior-pay-30-000000001');

-- 1. the signals --------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.prior(pg_temp.h('a'), null), pg_temp.b(1)::text || ':image', 'image: the same file on another booking''s evidence');
select is(pg_temp.prior(null, 'SYNPRIOR0001'), pg_temp.b(1)::text || ':reference', 'reference: the same reference on another booking''s evidence');
select is(pg_temp.prior(upper(pg_temp.h('a')), null), pg_temp.b(1)::text || ':image', 'the hash is compared in lower case');
select is(pg_temp.prior(null, ' synprior-0001 '), pg_temp.b(1)::text || ':reference', 'the reference is upper-cased and stripped of everything outside A-Z0-9, as booking_payment_add_v1 does');
select is(pg_temp.prior(pg_temp.h('a'), 'SYNPRIOR0001'), pg_temp.b(1)::text || ':image', 'image and reference on one booking give one line, marked image');
select is(pg_temp.prior(pg_temp.h('f'), 'SYNPRIOR0001'), pg_temp.b(1)::text || ':reference', 'an unknown image with a known reference is a reference line');
select is(concat_ws(',', pg_temp.prior(null, null), pg_temp.prior('', '   '), pg_temp.prior(pg_temp.h('f'), null), pg_temp.prior(pg_temp.h('3'), '-')), '-,-,-,-',
  'a null or empty reference matches nothing (not a booking with no reference), and an unknown image matches nothing');
select is(pg_temp.prior(pg_temp.h('2'), null), pg_temp.b(2)::text || ':image', 'evidence with no reference is still found by its image');
select is(pg_temp.prior(pg_temp.h('a'), 'SYNPRIOR0001', pg_temp.b(1)), '-', 'the booking being checked is excluded: a receipt on its own booking is not reuse');
select is((select x.guest_name from (select * from public.receipt_prior_use_v1('cd2e0000-0000-4000-8000-0000000000a1', pg_temp.h('a'), null, null)) x), 'Synthetic Prior 1',
  'the line carries the booking''s guest name (the Finance card text)');

-- 2. payments, removals ---------------------------------------------------------------------------------------------------------------------------------
select is(concat_ws(',', pg_temp.prior(pg_temp.h('6'), null), pg_temp.prior(null, 'SYNPRIOR0006')), pg_temp.b(6)::text || ':image,' || pg_temp.b(6)::text || ':reference',
  'a hit that exists only in booking_payments (no stored candidate) is found');
select is(pg_temp.prior(pg_temp.h('4'), 'SYNPRIOR0004'), '-', 'a removed later payment is skipped');
select is(concat_ws(',', pg_temp.prior(pg_temp.h('5'), null), pg_temp.prior(null, 'SYNPRIOR0005')), pg_temp.b(5)::text || ':image,' || pg_temp.b(5)::text || ':reference',
  'a removed row 1 is kept: its proof is the booking''s original receipt');
create temp table pr_r(k text primary key, r jsonb);
insert into pr_r values ('add3', pg_temp.add(pg_temp.b(3), 10, 'SYNPRIOR0003', 'prior-add-3-00000000001'));
select is((select r ->> 'outcome' from pr_r where k = 'add3') || '|' || pg_temp.prior(null, 'SYNPRIOR0003'), 'recorded|' || pg_temp.b(3)::text || ':reference',
  'a payment typed in the app (payment row and its own evidence record) is found');
select pg_temp.void((select id from public.booking_payments where idempotency_key = 'prior-add-3-00000000001'));
select is(pg_temp.prior(null, 'SYNPRIOR0003'), '-', 'removing that payment withdraws its evidence record too: nothing is found');
select is(pg_temp.prior(pg_temp.h('7'), 'SYNPRIOR0007'), pg_temp.b(7)::text || ':image', 'two rows on one booking, one per signal: one line, marked image');
select is(pg_temp.prior(pg_temp.h('9'), 'SYNPRIOR0030') || '|' || pg_temp.prior(pg_temp.h('9'), 'SYNPRIOR0030', null, 'cd2e0000-0000-4000-8000-0000000000a2'),
  '-|' || pg_temp.b(30)::text || ':image', 'another property never matches; its own property does');

-- 3. at most three lines, newest first ----------------------------------------------------------------------------------------------------------------
select is(pg_temp.prior(pg_temp.h('8'), null), pg_temp.b(8)::text || ':image,' || pg_temp.b(9)::text || ':image,' || pg_temp.b(10)::text || ':image',
  'four bookings on one image: three lines, newest first');
select is(pg_temp.prior(pg_temp.h('8'), null, pg_temp.b(8)), pg_temp.b(9)::text || ':image,' || pg_temp.b(10)::text || ':image,' || pg_temp.b(11)::text || ':image',
  'excluding the newest brings the fourth into the three');

-- 4. parity with the hard refusal on a typed reference -------------------------------------------------------------------------------------------------
--   reference reused (evidence only), reused (payment only), free (removed payment with its evidence), free (removed later payment), free (nobody has it)
select public.record_payment_evidence_candidate(pg_temp.b(13), 'receipt_ocr', 'receipt:prior-synthetic-13', pg_temp.h('d'), 'prior-synthetic-key-13', 'ocr-v1', now(), 100, 'PHP', 'SYNPAR000013', null, array['gcash_qr']);
select pg_temp.pay(14, 'prior-pay-14-000000001', pg_temp.h('e'), 'SYNPAR000014');
insert into pr_r values ('add15', pg_temp.add(pg_temp.b(15), 10, 'SYNPAR000015', 'prior-add-15-0000000001'));
select pg_temp.void((select id from public.booking_payments where idempotency_key = 'prior-add-15-0000000001'));
select pg_temp.pay(16, 'prior-pay-16-000000001', null, 'SYNPAR000016', p_voided => true);
create temp table pr_par(ref text primary key, via_prior text, via_add text);
insert into pr_par(ref) values ('SYNPAR000013'), ('SYNPAR000014'), ('SYNPAR000015'), ('SYNPAR000016'), ('SYNPAR000099');
-- the reference half of receipt_prior_use_v1 first (for the booking being checked, 12), then the add on the same booking
create function pg_temp.via_prior(p_ref text) returns text language plpgsql as $f$
declare r text;
begin
  set local role service_role;
  select upper(left(x.booking_id::text, 8)) into r from (select * from public.receipt_prior_use_v1('cd2e0000-0000-4000-8000-0000000000a1', null, p_ref, pg_temp.b(12))) x where x.match = 'reference' limit 1;
  reset role;
  return coalesce(r, 'free');
end $f$;
update pr_par set via_prior = pg_temp.via_prior(ref);
update pr_par set via_add = (select coalesce(case when a ->> 'outcome' = 'reference_reused' then a ->> 'prior_ref' end, 'free')
                               from (select pg_temp.add(pg_temp.b(12), 10, ref, 'prior-par-' || ref) as a) s);
select is((select string_agg(ref || '=' || via_prior, ',' order by ref) from pr_par), (select string_agg(ref || '=' || via_add, ',' order by ref) from pr_par),
  'parity: the reference half of receipt_prior_use_v1 and the reference_reused outcome of booking_payment_add_v1 name the same booking, or both say free');
select is((select string_agg(ref || '=' || via_add, ',' order by ref) from pr_par),
  'SYNPAR000013=' || upper(left(pg_temp.b(13)::text, 8)) || ',SYNPAR000014=' || upper(left(pg_temp.b(14)::text, 8)) || ',SYNPAR000015=free,SYNPAR000016=free,SYNPAR000099=free',
  'parity, by value: evidence-only and payment-only references are reused; a removed payment''s and an unknown reference are free');
select is((select count(*)::int from public.booking_payments where booking_id = pg_temp.b(12)), 3,
  'the three free references were recorded on the booking being checked (the add is the real one, not a stub)');

-- 5. the documented difference: a removed row 1 -----------------------------------------------------------------------------------------------------
--   receipt_prior_use_v1 keeps a removed row 1 (above); booking_payment_add_v1 reads live payment rows only, so on a booking whose removed row 1 has no evidence
--   record of its own a typed reference is not refused. The advisory check is the stricter of the two; the hard refusal is deliberately not merged (plan 3.2).
select pg_temp.pay(17, 'first:' || pg_temp.b(17)::text, null, 'SYNPAR000017', p_voided => true);
select is(pg_temp.prior(null, 'SYNPAR000017') || '|' || (pg_temp.add(pg_temp.b(12), 10, 'SYNPAR000017', 'prior-par-SYNPAR000017') ->> 'outcome'),
  pg_temp.b(17)::text || ':reference|recorded', 'removed row 1: the advisory check finds its reference; the hard refusal does not (documented, not merged)');

-- 6. reading writes nothing -----------------------------------------------------------------------------------------------------------------------------
create temp table pr_before as select (select count(*) from public.booking_payments) as p, (select count(*) from public.payment_evidence_candidates) as e;
select pg_temp.prior(pg_temp.h('8'), 'SYNPRIOR0001');
select is((select p::text || '|' || e::text from pr_before),
  (select (select count(*) from public.booking_payments)::text || '|' || (select count(*) from public.payment_evidence_candidates)::text),
  'the check writes no payment and no evidence record');

select * from finish();
rollback;
