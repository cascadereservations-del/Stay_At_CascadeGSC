-- Release booking_payments_20261214 (lane A, phase 2 of "record booking"): booking_payments, its RPCs, the confirm triggers and the Facebook
-- detail save. Synthetic, invented data only (public repo), on a property private to this suite; every row is created here and goes with the
-- closing rollback. RPCs are called as the role that calls them in production; results are read back as the session owner.
--   users     c1 owner  c2 admin  c3 finance  c4 cleaner (all with access to the property)
--   bookings  A, B: recorded through record_offline_booking_v1 (the real confirm path, so the triggers fire)
--             C, D: confirmed rows with no payment row (older bookings)   E: pending   F: recorded, for the Facebook details
begin;
select plan(95);

-- pg_net and Vault stand-ins where the database has neither (rehearsal copy); the enqueue checks are skipped where it has the real ones.
create temp table bp_env(stubbed boolean not null);
do $stub$
begin
  if to_regnamespace('net') is null and to_regclass('vault.decrypted_secrets') is null then
    create schema net;
    create table net.bp_calls(url text, headers jsonb, body jsonb);
    create function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
                                  headers jsonb default '{}'::jsonb, timeout_milliseconds integer default 5000)
      returns bigint language sql as 'insert into net.bp_calls values ($1, $4, $2); select 1::bigint';
    create schema if not exists vault;
    create table vault.decrypted_secrets(name text, decrypted_secret text);
    insert into vault.decrypted_secrets values ('cascade_cron_shared_secret', 'synthetic-secret-value');
    insert into bp_env values (true);
  else
    insert into bp_env values (false);
  end if;
end $stub$;

insert into public.app_settings(key, value) values ('airbnb_prep_nights', '0'::jsonb) on conflict (key) do update set value = excluded.value;

-- 1. shape and grants --------------------------------------------------------------------------------------------------------------------------------
select has_table('public', 'booking_payments', 'booking_payments exists');
select ok((select relrowsecurity from pg_class where oid = 'public.booking_payments'::regclass), 'RLS is on');
select is((select string_agg(r || ':' || p, ',' order by r, p)
             from unnest(array['anon', 'authenticated', 'service_role']) r, unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) p
            where has_table_privilege(r, 'public.booking_payments', p)),
  'authenticated:SELECT,service_role:SELECT', 'table grants: read only for signed-in staff and the service role, nothing for anon');
select is((select string_agg(polname || ':' || polcmd::text, ',') from pg_policy where polrelid = 'public.booking_payments'::regclass),
  'booking_payments_manage_read:r', 'one policy, for reading');
create temp view bp_fn as
  select p.proname, p.prosecdef, p.proconfig,
         concat_ws('+', case when has_function_privilege('anon', p.oid, 'execute') then 'anon' end,
                        case when has_function_privilege('authenticated', p.oid, 'execute') then 'auth' end,
                        case when has_function_privilege('service_role', p.oid, 'execute') then 'service' end) as callers
    from pg_proc p where p.pronamespace = 'public'::regnamespace
     and p.proname in ('booking_payment_add_v1', 'booking_payment_void_v1', 'booking_payment_first_v1', 'booking_payment_proof_set_v1',
                       'receipt_prior_use_v1', 'guest_facebook_target_v1', 'guest_facebook_enrich_v1', '_booking_payment_totals_v1',
                       '_payment_evidence_withdrawn_v1', '_booking_payments_backfill_v1', 'fn_booking_confirmed_payment_first', 'fn_booking_confirmed_facebook_enrich');
select is((select string_agg(proname || '=' || callers, ',' order by proname collate "C") from bp_fn),
  '_booking_payment_totals_v1=,_booking_payments_backfill_v1=,_payment_evidence_withdrawn_v1=,booking_payment_add_v1=auth,booking_payment_first_v1=service,booking_payment_proof_set_v1=service,booking_payment_void_v1=auth,fn_booking_confirmed_facebook_enrich=,fn_booking_confirmed_payment_first=,guest_facebook_enrich_v1=service,guest_facebook_target_v1=service,receipt_prior_use_v1=service',
  'each function is callable by exactly the intended role, none by anon');
select is((select count(*)::int from bp_fn where prosecdef and proconfig = array['search_path=""']), 12,
  'all are security definer with an empty search_path');
select has_column('public', 'guest_profile_details', 'home_city', 'home_city exists');
select is((select count(*)::int from pg_trigger where tgrelid = 'public.booking_inquiries'::regclass
             and tgname in ('booking_confirmed_payment_first', 'booking_confirmed_facebook_enrich') and tgenabled = 'O'),
  2, 'both confirm triggers are enabled');

-- fixtures -------------------------------------------------------------------------------------------------------------------------------------------
insert into public.properties(id, name, is_active) values ('ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Booking Payments', true);
insert into auth.users(id) values ('ab1f0000-0000-4000-8000-0000000000c1'), ('ab1f0000-0000-4000-8000-0000000000c2'),
                                  ('ab1f0000-0000-4000-8000-0000000000c3'), ('ab1f0000-0000-4000-8000-0000000000c4');
insert into public.staff_access_profiles(user_id, role, note) values
  ('ab1f0000-0000-4000-8000-0000000000c1', 'owner',   'Owner C1'),
  ('ab1f0000-0000-4000-8000-0000000000c2', 'admin',   'Admin C2'),
  ('ab1f0000-0000-4000-8000-0000000000c3', 'finance', 'Finance C3'),
  ('ab1f0000-0000-4000-8000-0000000000c4', 'cleaner', 'Cleaner C4');
insert into public.staff_property_access(user_id, property_id)
select u, 'ab1f0000-0000-4000-8000-0000000000a1'::uuid
  from unnest(array['ab1f0000-0000-4000-8000-0000000000c1', 'ab1f0000-0000-4000-8000-0000000000c2',
                    'ab1f0000-0000-4000-8000-0000000000c3', 'ab1f0000-0000-4000-8000-0000000000c4']::uuid[]) u;

create function pg_temp.d(n integer) returns date language sql as $$ select current_date + n $$;
create function pg_temp.today() returns date language sql as $$ select (now() at time zone 'Asia/Manila')::date $$;
create function pg_temp.bid(k text) returns uuid language sql as $$ select md5('offline-v1|' || k)::uuid $$;
create function pg_temp.ref8(k text) returns text language sql as $$ select upper(left(md5('offline-v1|' || k)::uuid::text, 8)) $$;
create function pg_temp.claims(p_user uuid) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;

-- a booking through the phase 1 RPC, as the owner
create function pg_temp.rec(k text, p_day integer, p_phone text, p_paid numeric, p_method text, p_ref text, p_psid text default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims('ab1f0000-0000-4000-8000-0000000000c1');
  set local role authenticated;
  r := public.record_offline_booking_v1('ab1f0000-0000-4000-8000-0000000000a1', current_date + p_day, current_date + p_day + 2, 'facebook',
         'Synthetic ' || k, p_phone, null, 2, 4000, p_paid, p_method, p_ref, case when p_method = 'cash' then 'cash handed over, synthetic' end,
         p_psid, false, null, k);
  reset role;
  return r;
end $f$;

create function pg_temp.add(p_booking uuid, p_amount numeric, p_ref text, p_key text, p_method text default 'gcash_qr', p_kind text default 'stay',
                            p_user uuid default 'ab1f0000-0000-4000-8000-0000000000c1', p_on date default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(p_user);
  set local role authenticated;
  r := public.booking_payment_add_v1(p_booking, p_kind, p_amount, p_method, p_ref, p_on, p_key);
  reset role;
  return r;
end $f$;

create function pg_temp.void(p_payment uuid, p_reason text, p_user uuid default 'ab1f0000-0000-4000-8000-0000000000c1') returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(p_user);
  set local role authenticated;
  r := public.booking_payment_void_v1(p_payment, p_reason);
  reset role;
  return r;
end $f$;

-- the service-role calls
create function pg_temp.proof(p_payment uuid, p_path text, p_hash text, p_candidate uuid default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  set local role service_role;
  r := public.booking_payment_proof_set_v1(p_payment, p_path, p_hash, p_candidate);
  reset role;
  return r;
end $f$;
create function pg_temp.enrich(p_booking uuid, p_facts jsonb) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  set local role service_role;
  r := public.guest_facebook_enrich_v1(p_booking, p_facts);
  reset role;
  return r;
end $f$;
create function pg_temp.target(p_booking uuid) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  set local role service_role;
  r := public.guest_facebook_target_v1(p_booking);
  reset role;
  return r;
end $f$;
create function pg_temp.prior(p_hash text, p_ref text, p_exclude uuid default null) returns text language plpgsql as $f$
declare r text;
begin
  set local role service_role;
  select coalesce(string_agg(x.booking_id::text || ':' || x.match, ','), '-') into r
    from public.receipt_prior_use_v1('ab1f0000-0000-4000-8000-0000000000a1', p_hash, p_ref, p_exclude) x;
  reset role;
  return r;
end $f$;

create function pg_temp.out(r jsonb) returns text language sql as $$ select concat_ws('|', r ->> 'outcome', r ->> 'field', r ->> 'reason', r ->> 'status') $$;
create function pg_temp.money(r jsonb) returns text language sql as $$ select concat_ws('|', r ->> 'total', r ->> 'paid', r ->> 'owed') $$;
create function pg_temp.dep(b uuid) returns text language sql as $$ select deposit_amount::text from public.booking_inquiries where id = b $$;
create function pg_temp.income(b uuid) returns text language sql as $$
  select count(*)::text || '|' || coalesce(sum(gross_amount), 0)::text from public.transactions where external_ref = b::text $$;
create function pg_temp.rows(b uuid) returns integer language sql as $$ select count(*)::int from public.booking_payments where booking_id = b $$;
create function pg_temp.pid(k text) returns uuid language sql as $$ select id from public.booking_payments where idempotency_key = k $$;
create function pg_temp.first(b uuid) returns uuid language sql as $$ select pg_temp.pid('first:' || b::text) $$;
create temp table bp_r(k text primary key, r jsonb);

-- 2. payment row 1 on confirm ------------------------------------------------------------------------------------------------------------------------
insert into bp_r values ('recA', pg_temp.rec('bp-key-booking-A001', 600, '09990000101', 1000, 'gcash_qr', 'SYNFIRSTA001'));
insert into bp_r values ('recB', pg_temp.rec('bp-key-booking-B001', 610, '09990000102', 1000, 'cash', null));
select is((select string_agg(r ->> 'outcome', ',' order by k) from bp_r where k in ('recA', 'recB')), 'recorded,recorded', 'fixtures: two recorded bookings');
select is((select concat_ws('|', kind, amount, method, reference, recorded_by, received_on = pg_temp.today(), evidence_candidate_id is not null, proof_path is null)
             from public.booking_payments where id = pg_temp.first(pg_temp.bid('bp-key-booking-A001'))),
  'stay|1000.00|gcash_qr|SYNFIRSTA001|ab1f0000-0000-4000-8000-0000000000c1|t|t|t',
  'confirm writes payment row 1 with method, reference, evidence and recorder');
select is((select concat_ws('|', amount, method, coalesce(reference, '-')) from public.booking_payments where id = pg_temp.first(pg_temp.bid('bp-key-booking-B001'))),
  '1000.00|cash|-', 'cash: row 1 without a reference');
select is(pg_temp.rows(pg_temp.bid('bp-key-booking-A001')) || '|' || pg_temp.income(pg_temp.bid('bp-key-booking-A001')), '1|1|4000.00',
  'one payment row; income stays one row at the total');
-- net.bp_calls exists only where the stand-in was created; a plpgsql body is planned at first call, so the real-pg_net branch never touches it
create function pg_temp.bp_enqueued(p_booking uuid) returns text language plpgsql as $f$
declare v text;
begin
  select count(*)::text || '|' || max(headers ->> 'x-cascade-cron-secret') || '|' || max((select string_agg(k, ',') from jsonb_object_keys(body) k))
    into v from net.bp_calls where url like '%/functions/v1/guest-facebook-enrich' and body ->> 'booking_id' = p_booking::text;
  return v;
end $f$;
select case when (select stubbed from bp_env) then
  is(pg_temp.bp_enqueued(pg_temp.bid('bp-key-booking-A001')),
     '1|synthetic-secret-value|booking_id', 'confirm queues one guest-facebook-enrich call with the cron secret and only the booking id')
  else skip('real pg_net or Vault present: enqueue not inspected', 1) end;

-- 3. add: gate and validation ------------------------------------------------------------------------------------------------------------------------
select is(concat_ws(',',
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNGATE00001', 'bp-pay-gate-000001', p_user => 'ab1f0000-0000-4000-8000-0000000000c4')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNGATE00002', 'bp-pay-gate-000002', p_user => 'ab1f0000-0000-4000-8000-0000000000c3')),
    pg_temp.out(pg_temp.add('ab1f0000-0000-4000-8000-00000000dead', 100, 'SYNGATE00003', 'bp-pay-gate-000003')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNGATE00004', 'bp-pay-gate-000004', p_user => null))),
  'denied,denied,denied,denied', 'cleaner, finance, unknown booking and no user are denied');
select is(concat_ws(',',
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 0, 'SYNBAD000001', 'bp-pay-bad-0000001')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), null, 'SYNBAD000002', 'bp-pay-bad-0000002')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 'NaN', 'SYNBAD000003', 'bp-pay-bad-0000003')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 0.004, 'SYNBAD000004', 'bp-pay-bad-0000004'))),
  'amount_required,amount_required,amount_required,amount_required', 'zero, null, NaN and a sub-centavo amount are refused');
select is(concat_ws(',',
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNBAD000005', 'bp-pay-bad-0000005', p_kind => 'tip')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNBAD000006', 'bp-pay-bad-0000006', p_method => 'card')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNBAD000007', 'bp-pay-bad-0000007', p_on => pg_temp.today() + 1)),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNBAD000008', 'short')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'SYNBAD000009', 'first:' || pg_temp.bid('bp-key-booking-A001')::text))),
  'invalid_input|kind,invalid_input|method,invalid_input|received_on,invalid_input|idempotency_key,invalid_input|idempotency_key',
  'bad kind, method, future date, short key and a reserved key are refused by field');
select is(concat_ws(',',
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, null, 'bp-pay-noref-000001')),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 100, 'ab', 'bp-pay-noref-000002', p_method => 'bank'))),
  'reference_required,reference_required', 'a GCash or bank payment needs a usable reference');
select is(pg_temp.rows(pg_temp.bid('bp-key-booking-A001')) || '|' || pg_temp.dep(pg_temp.bid('bp-key-booking-A001')), '1|1000.00', 'refused calls write nothing');

-- 4. add: money --------------------------------------------------------------------------------------------------------------------------------------
insert into bp_r values ('a1', pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 1500, ' syn-later a001 ', 'bp-pay-A-00000001', p_user => 'ab1f0000-0000-4000-8000-0000000000c2'));
select is((select concat_ws('|', r ->> 'ok', r ->> 'outcome', r ->> 'already_processed', pg_temp.money(r)) from bp_r where k = 'a1'),
  'true|recorded|false|4000.00|2500.00|1500.00', 'an admin adds a later payment: total, paid, owed');
select is((select concat_ws('|', p.reference, p.recorded_by, p.received_on = pg_temp.today(), e.source_type, e.normalized_reference, e.source_artifact_id = 'payment:' || p.id::text)
             from public.booking_payments p join public.payment_evidence_candidates e on e.id = p.evidence_candidate_id
            where p.id = pg_temp.pid('bp-pay-A-00000001')),
  'SYNLATERA001|ab1f0000-0000-4000-8000-0000000000c2|t|manual_evidence|SYNLATERA001|t', 'the reference is normalised and put on an evidence record');
select is(pg_temp.dep(pg_temp.bid('bp-key-booking-A001')) || '|' || pg_temp.income(pg_temp.bid('bp-key-booking-A001')), '2500.00|1|4000.00',
  'G-P1: paid moves, no second income row');
insert into bp_r values ('a1again', pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 1500, 'SYNLATERA001', 'bp-pay-A-00000001'));
select is((select concat_ws('|', r ->> 'outcome', r ->> 'already_processed', r ->> 'voided', (r ->> 'payment_id') = pg_temp.pid('bp-pay-A-00000001')::text) from bp_r where k = 'a1again')
          || '|' || pg_temp.rows(pg_temp.bid('bp-key-booking-A001')), 'recorded|true|false|t|2', 'the same key again answers with the stored payment');
select is(concat_ws(',', pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 1600, 'SYNLATERA001', 'bp-pay-A-00000001')),
                         pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-B001'), 1500, 'SYNLATERA001', 'bp-pay-A-00000001'))),
  'invalid_input|idempotency_key,invalid_input|idempotency_key', 'a key reused for another amount or booking writes nothing');
select is(concat_ws(',', pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 1500, 'SYNLATERA001', 'bp-pay-A-00000002')),
                         pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 200, 'SYNFIRSTA001', 'bp-pay-A-00000003'))),
  'duplicate_payment,duplicate_payment', 'the same reference twice on one booking for the same thing is a double entry');
insert into bp_r values ('adep', pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 1000, 'SYNLATERA001', 'bp-pay-A-00000004', p_kind => 'security_deposit'));
select is((select concat_ws('|', r ->> 'outcome', pg_temp.money(r)) from bp_r where k = 'adep') || '|' || pg_temp.dep(pg_temp.bid('bp-key-booking-A001')),
  'recorded|4000.00|2500.00|1500.00|2500.00', 'a security deposit is recorded and never counts as paid (same transfer allowed)');
select is(pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 2501, 'SYNOVER00001', 'bp-pay-A-00000005')),
  'over_total|amount', 'stay payments may not pass the total plus 1,000');
insert into bp_r values ('afill', pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 2500, null, 'bp-pay-A-00000006', p_method => 'cash', p_on => pg_temp.today() - 3));
select is((select concat_ws('|', r ->> 'outcome', pg_temp.money(r)) from bp_r where k = 'afill') || '|' || pg_temp.dep(pg_temp.bid('bp-key-booking-A001')),
  'recorded|4000.00|4000.00|0.00|4000.00', 'paid is capped at the total; cash needs no reference');
select is((select concat_ws('|', coalesce(reference, '-'), coalesce(evidence_candidate_id::text, '-'), received_on = pg_temp.today() - 3)
             from public.booking_payments where id = pg_temp.pid('bp-pay-A-00000006')), '-|-|t', 'cash keeps the day it was received and makes no evidence record');
select is(pg_temp.income(pg_temp.bid('bp-key-booking-A001')), '1|4000.00', 'G-P1: still one income row after four payments');

-- 5. a reused reference ------------------------------------------------------------------------------------------------------------------------------
insert into bp_r values ('reuse', pg_temp.add(pg_temp.bid('bp-key-booking-B001'), 500, 'SYNLATERA001', 'bp-pay-B-00000001'));
select is((select concat_ws('|', r ->> 'ok', r ->> 'outcome', r ->> 'prior_ref') from bp_r where k = 'reuse'),
  'false|reference_reused|' || pg_temp.ref8('bp-key-booking-A001'), 'a later payment cannot reuse another booking''s reference');
select is(pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-B001'), 500, 'SYNFIRSTA001', 'bp-pay-B-00000002')),
  'reference_reused', 'nor the reference of another booking''s first payment');
select is(pg_temp.rec('bp-key-booking-X001', 620, '09990000109', 1000, 'gcash_qr', 'SYNLATERA001') ->> 'outcome',
  'reference_reused', 'Log a booking also refuses a reference used by a later payment');

-- 6. void --------------------------------------------------------------------------------------------------------------------------------------------
select is(concat_ws(',', pg_temp.out(pg_temp.void(pg_temp.pid('bp-pay-A-00000001'), 'synthetic reason', 'ab1f0000-0000-4000-8000-0000000000c4')),
                         pg_temp.out(pg_temp.void(pg_temp.pid('bp-pay-A-00000001'), 'synthetic reason', 'ab1f0000-0000-4000-8000-0000000000c3')),
                         pg_temp.out(pg_temp.void('ab1f0000-0000-4000-8000-00000000dead', 'synthetic reason')),
                         pg_temp.out(pg_temp.void(pg_temp.pid('bp-pay-A-00000001'), '  ')),
                         pg_temp.out(pg_temp.void(pg_temp.pid('bp-pay-A-00000001'), null))),
  'denied,denied,denied,invalid_input|reason,invalid_input|reason', 'void: owner or admin only, with a reason');
insert into bp_r values ('v1', pg_temp.void(pg_temp.pid('bp-pay-A-00000006'), 'typed twice, synthetic', 'ab1f0000-0000-4000-8000-0000000000c2'));
select is((select concat_ws('|', r ->> 'outcome', r ->> 'already_processed', pg_temp.money(r)) from bp_r where k = 'v1') || '|' || pg_temp.dep(pg_temp.bid('bp-key-booking-A001')),
  'voided|false|4000.00|2500.00|1500.00|2500.00', 'removing a payment recomputes paid');
select is((select concat_ws('|', voided_at is not null, voided_by, void_reason) from public.booking_payments where id = pg_temp.pid('bp-pay-A-00000006'))
          || '|' || (select status from public.booking_inquiries where id = pg_temp.bid('bp-key-booking-A001')) || '|' || pg_temp.income(pg_temp.bid('bp-key-booking-A001')),
  't|ab1f0000-0000-4000-8000-0000000000c2|typed twice, synthetic|confirmed|1|4000.00', 'the row stays crossed out; the booking and its income are untouched');
select is((select concat_ws('|', r ->> 'outcome', r ->> 'already_processed') from (select pg_temp.void(pg_temp.pid('bp-pay-A-00000006'), 'again') r) x)
          || '|' || (select void_reason from public.booking_payments where id = pg_temp.pid('bp-pay-A-00000006')),
  'voided|true|typed twice, synthetic', 'a second void changes nothing');
select is((select concat_ws('|', r ->> 'already_processed', r ->> 'voided') from (select pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 2500, null, 'bp-pay-A-00000006', p_method => 'cash') r) x)
          || '|' || pg_temp.dep(pg_temp.bid('bp-key-booking-A001')), 'true|true|2500.00', 'replaying a removed payment''s key does not write it again');
-- wrong booking: remove it, then it can be entered on the right one
select pg_temp.void(pg_temp.pid('bp-pay-A-00000001'), 'wrong booking, synthetic');
select pg_temp.void(pg_temp.pid('bp-pay-A-00000004'), 'wrong booking, synthetic');
insert into bp_r values ('moved', pg_temp.add(pg_temp.bid('bp-key-booking-B001'), 1500, 'SYNLATERA001', 'bp-pay-B-00000003'));
select is((select concat_ws('|', r ->> 'outcome', pg_temp.money(r)) from bp_r where k = 'moved'), 'recorded|4000.00|2500.00|1500.00',
  'once removed, the payment can be entered on the right booking');
select pg_temp.void(pg_temp.first(pg_temp.bid('bp-key-booking-B001')), 'first payment wrong, synthetic');
insert into bp_r values ('norevive', pg_temp.add(pg_temp.bid('bp-key-booking-B001'), 100, null, 'bp-pay-B-00000004', p_method => 'cash'));
select is((select pg_temp.money(r) from bp_r where k = 'norevive') || '|' || pg_temp.rows(pg_temp.bid('bp-key-booking-B001'))
          || '|' || coalesce(public.booking_payment_first_v1(pg_temp.bid('bp-key-booking-B001'))::text, 'none'),
  '4000.00|1600.00|2400.00|3|none', 'a removed first payment is never written again');

-- 7. older bookings and states -----------------------------------------------------------------------------------------------------------------------
insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, status, source, total_amount, deposit_amount) values
  ('ab1f0c00-0000-4000-8000-00000000000c', 'ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Older C', '09990000103', pg_temp.d(630), pg_temp.d(632), 2, 'confirmed', 'direct', 4000, 2000),
  ('ab1f0d00-0000-4000-8000-00000000000d', 'ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Older D', '09990000104', pg_temp.d(640), pg_temp.d(642), 2, 'confirmed', 'direct', null, null),
  ('ab1f0e00-0000-4000-8000-00000000000e', 'ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Pending E', '09990000105', pg_temp.d(650), pg_temp.d(652), 2, 'pending', 'direct', 4000, 2000);
insert into bp_r values ('c1', pg_temp.add('ab1f0c00-0000-4000-8000-00000000000c', 500, 'SYNOLDERC001', 'bp-pay-C-00000001'));
select is((select pg_temp.money(r) from bp_r where k = 'c1') || '|' || pg_temp.rows('ab1f0c00-0000-4000-8000-00000000000c'), '4000.00|2500.00|1500.00|2',
  'a booking with no row 1 gets it first, so what was already paid is kept');
select is((select concat_ws('|', amount, coalesce(method, '-'), coalesce(reference, '-'), coalesce(recorded_by::text, '-'))
             from public.booking_payments where id = pg_temp.first('ab1f0c00-0000-4000-8000-00000000000c')),
  '2000.00|-|-|-', 'with no review on file, row 1 claims no method, reference or recorder');
select is(public.booking_payment_first_v1('ab1f0c00-0000-4000-8000-00000000000c'), pg_temp.first('ab1f0c00-0000-4000-8000-00000000000c'),
  'booking_payment_first_v1 returns the existing row 1 and adds nothing');
select is(concat_ws(',', pg_temp.out(pg_temp.add('ab1f0e00-0000-4000-8000-00000000000e', 100, null, 'bp-pay-E-00000001', p_method => 'cash')),
                         coalesce(public.booking_payment_first_v1('ab1f0e00-0000-4000-8000-00000000000e')::text, 'none')),
  'invalid_state|pending,none', 'a pending booking takes no payment and gets no row 1');
select is(pg_temp.out(pg_temp.add('ab1f0d00-0000-4000-8000-00000000000d', 100, null, 'bp-pay-D-00000001', p_method => 'cash')),
  'invalid_state|total_unknown', 'no stay payment while the total is unknown');
select is(pg_temp.add('ab1f0d00-0000-4000-8000-00000000000d', 1000, null, 'bp-pay-D-00000002', p_method => 'cash', p_kind => 'security_deposit') ->> 'outcome',
  'recorded', 'a security deposit needs no total');
select is((select deposit_amount from public.booking_inquiries where id = 'ab1f0d00-0000-4000-8000-00000000000d'), null::numeric,
  'a security deposit alone leaves an unknown paid amount null');
select pg_temp.void(pg_temp.pid('bp-pay-D-00000002'), 'synthetic void then re-add');
select is((select deposit_amount from public.booking_inquiries where id = 'ab1f0d00-0000-4000-8000-00000000000d'), null::numeric,
  'and removing it leaves it null');
insert into bp_r values ('dagain', pg_temp.add('ab1f0d00-0000-4000-8000-00000000000d', 1000, null, 'bp-pay-D-00000003', p_method => 'cash', p_kind => 'security_deposit'));

-- 8. proof -------------------------------------------------------------------------------------------------------------------------------------------
create temp table bp_ids as select pg_temp.pid('bp-pay-C-00000001') as pay, 'staff/ab1f0c00-0000-4000-8000-00000000000c/'::text as dir;
select is(concat_ws(',',
    pg_temp.out(pg_temp.proof('ab1f0000-0000-4000-8000-00000000dead', (select dir from bp_ids) || '11111111-aaaa.jpg', repeat('a', 64))),
    pg_temp.out(pg_temp.proof((select pay from bp_ids), 'staff/' || pg_temp.bid('bp-key-booking-A001')::text || '/11111111-aaaa.jpg', repeat('a', 64))),
    pg_temp.out(pg_temp.proof((select pay from bp_ids), (select dir from bp_ids) || '../11111111-aaaa.jpg', repeat('a', 64))),
    pg_temp.out(pg_temp.proof((select pay from bp_ids), (select dir from bp_ids) || '11111111-aaaa.exe', repeat('a', 64))),
    pg_temp.out(pg_temp.proof((select pay from bp_ids), (select dir from bp_ids) || '11111111-aaaa.jpg', 'nothex')),
    pg_temp.out(pg_temp.proof((select pay from bp_ids), (select dir from bp_ids) || '11111111-aaaa.jpg', repeat('a', 64),
                              (select evidence_candidate_id from public.booking_payments where id = pg_temp.first(pg_temp.bid('bp-key-booking-A001')))))),
  'invalid_input|payment_id,invalid_input|path,invalid_input|path,invalid_input|path,invalid_input|hash,invalid_input|candidate_id',
  'proof: unknown payment, another booking''s folder, traversal, wrong type, bad hash and another booking''s evidence are refused');
select is(pg_temp.proof((select pay from bp_ids), (select dir from bp_ids) || '11111111-aaaa.jpg', upper(repeat('a', 64))) ->> 'outcome', 'attached', 'proof attaches');
select is((select concat_ws('|', p.proof_path = i.dir || '11111111-aaaa.jpg', p.content_hash = repeat('a', 64), b.receipt_image_path = p.proof_path)
             from public.booking_payments p join bp_ids i on i.pay = p.id join public.booking_inquiries b on b.id = p.booking_id),
  't|t|t', 'the first stay proof also becomes the booking''s receipt');
select is(concat_ws(',',
    (select concat_ws('|', r ->> 'outcome', r ->> 'already_processed') from (select pg_temp.proof((select pay from bp_ids), (select dir from bp_ids) || '11111111-aaaa.jpg', repeat('a', 64)) r) x),
    pg_temp.out(pg_temp.proof((select pay from bp_ids), (select dir from bp_ids) || '22222222-bbbb.jpg', repeat('b', 64)))),
  'attached|true,proof_exists', 'a retry is harmless; a payment keeps its first proof');
select pg_temp.proof(pg_temp.first('ab1f0c00-0000-4000-8000-00000000000c'), (select dir from bp_ids) || '33333333-cccc.png', repeat('c', 64));
select is((select receipt_image_path = (select dir from bp_ids) || '11111111-aaaa.jpg' from public.booking_inquiries where id = 'ab1f0c00-0000-4000-8000-00000000000c'),
  true, 'a later proof does not replace the booking''s receipt');
select pg_temp.proof(pg_temp.pid('bp-pay-D-00000003'), 'staff/ab1f0d00-0000-4000-8000-00000000000d/44444444-dddd.pdf', repeat('d', 64));
select is((select coalesce(receipt_image_path, '-') from public.booking_inquiries where id = 'ab1f0d00-0000-4000-8000-00000000000d'), '-',
  'a security deposit proof is not the booking''s receipt');
select is(pg_temp.out(pg_temp.proof(pg_temp.pid('bp-pay-A-00000006'), 'staff/' || pg_temp.bid('bp-key-booking-A001')::text || '/55555555-eeee.jpg', repeat('e', 64))),
  'invalid_state|voided', 'a removed payment takes no proof');

-- 9. prior use ---------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.prior(repeat('a', 64), null), 'ab1f0c00-0000-4000-8000-00000000000c:image', 'prior use finds the same image');
select is(pg_temp.prior(null, 'syn-older c001'), 'ab1f0c00-0000-4000-8000-00000000000c:reference', 'and the same reference, normalised');
select is(pg_temp.prior(repeat('a', 64), 'SYNOLDERC001', 'ab1f0c00-0000-4000-8000-00000000000c'), '-', 'the booking in hand is left out');
select is(pg_temp.prior(null, 'SYNLATERA001'), pg_temp.bid('bp-key-booking-B001')::text || ':reference', 'a removed payment is not reported; the live one is');
select is(concat_ws(',', pg_temp.prior(null, null), pg_temp.prior('', '  ')), '-,-', 'nothing asked, nothing found');

-- 10. who can read -----------------------------------------------------------------------------------------------------------------------------------
create function pg_temp.visible(p_user uuid) returns integer language plpgsql as $f$
declare n integer;
begin
  perform pg_temp.claims(p_user);
  set local role authenticated;
  select count(*)::int into n from public.booking_payments where property_id = 'ab1f0000-0000-4000-8000-0000000000a1';
  reset role;
  return n;
end $f$;
select ok(pg_temp.visible('ab1f0000-0000-4000-8000-0000000000c1') > 0 and pg_temp.visible('ab1f0000-0000-4000-8000-0000000000c2') = pg_temp.visible('ab1f0000-0000-4000-8000-0000000000c1'),
  'owner and admin read the payments');
select is(concat_ws(',', pg_temp.visible('ab1f0000-0000-4000-8000-0000000000c3'), pg_temp.visible('ab1f0000-0000-4000-8000-0000000000c4'),
                         pg_temp.visible('ab1f0000-0000-4000-8000-00000000dead')), '0,0,0', 'finance, cleaner and a stranger see none');
set local role authenticated;
select throws_ok($$update public.booking_payments set amount = 1$$, '42501', null, 'a signed-in user cannot write the table directly');
reset role;
set local role anon;
select throws_ok($$select count(*) from public.booking_payments$$, '42501', null, 'anon cannot read it');
reset role;

-- 11. Facebook details -------------------------------------------------------------------------------------------------------------------------------
insert into bp_r values ('recF', pg_temp.rec('bp-key-booking-F001', 660, '09990000106', 1000, 'cash', null, 'bp-psid-synthetic-f'));
create temp table bp_f as select pg_temp.bid('bp-key-booking-F001') as b, (select guest_id from public.booking_inquiries where id = pg_temp.bid('bp-key-booking-F001')) as g;
select is((select concat_ws('|', r ->> 'outcome', r ->> 'psid', (r ->> 'guest_id')::uuid = f.g) from (select pg_temp.target(f.b) r, f.g from bp_f f) f),
  'found|bp-psid-synthetic-f|t', 'target: the chat of this booking');
select is(concat_ws(',', pg_temp.out(pg_temp.target('ab1f0e00-0000-4000-8000-00000000000e')), pg_temp.out(pg_temp.target('ab1f0000-0000-4000-8000-00000000dead'))),
  'invalid_state|not_confirmed,invalid_state|not_found', 'target: only a confirmed booking');
-- start from an empty profile
delete from public.guest_profile_details where guest_id = (select g from bp_f);
update public.guests set email = null, email_normalized = null where id = (select g from bp_f);
select is(concat_ws(',', pg_temp.out(pg_temp.enrich((select b from bp_f), '{"phone":"09990000111","address":"synthetic"}')),
                         pg_temp.out(pg_temp.enrich((select b from bp_f), '{"home_address":"synthetic"}')),
                         pg_temp.out(pg_temp.enrich((select b from bp_f), '["phone"]')),
                         pg_temp.out(pg_temp.enrich((select b from bp_f), null))),
  'invalid_input|unknown_key,invalid_input|unknown_key,invalid_input|facts,invalid_input|facts', 'an address, an unknown key or a non-object refuses the whole call');
select is((select count(*)::int from public.guest_profile_details where guest_id = (select g from bp_f)), 0, 'and writes nothing');
insert into bp_r values ('junk', pg_temp.enrich((select b from bp_f), jsonb_build_object(
  'phone', 9990000111, 'email', 'not-an-email', 'birthday', '1991-02-31', 'city', 'Blk 4 Lot 2 Synthetic Street',
  'messenger_link', 'https://example.test/m.me/x', 'psid', 'bad psid!', 'name', null)));
select is((select concat_ws('|', r ->> 'ok', r ->> 'outcome', jsonb_array_length(r -> 'filled'),
                  (select string_agg(s ->> 'field', ',' order by s ->> 'field') from jsonb_array_elements(r -> 'skipped') s)) from bp_r where k = 'junk'),
  'true|unchanged|0|birthday,city,email,messenger_link,phone,psid', 'malformed values are skipped by name without an error');
select is(concat_ws(',',
    pg_temp.enrich((select b from bp_f), jsonb_build_object('birthday', (pg_temp.today() + 1)::text)) -> 'skipped' -> 0 ->> 'reason',
    pg_temp.enrich((select b from bp_f), '{"birthday":"next June"}') -> 'skipped' -> 0 ->> 'reason',
    jsonb_array_length(pg_temp.enrich((select b from bp_f), '{"city":"12 Sampaguita, Synthetic"}') -> 'skipped'),
    jsonb_array_length(pg_temp.enrich((select b from bp_f), '{"city":"Purok Uno"}') -> 'skipped'),
    jsonb_array_length(pg_temp.enrich((select b from bp_f), '{"city":"Synthetic Village, Testtown"}') -> 'skipped')),
  'future,invalid,1,1,1', 'a future or unreadable birthday and anything like an address are refused');
select is(pg_temp.enrich((select b from bp_f), '{"city":"Camella Homes Lagao"}') -> 'skipped' -> 0 ->> 'reason', 'invalid',
  'a development name is not a city: Camella Homes Lagao');
select is(pg_temp.enrich((select b from bp_f), '{"city":"Avida Residences Tower"}') -> 'skipped' -> 0 ->> 'reason', 'invalid',
  'a development name is not a city: Avida Residences Tower');
select is((select count(*)::int from public.guest_profile_details where guest_id = (select g from bp_f) and (home_city is not null or birthday is not null)), 0,
  'nothing refused was stored');
insert into bp_r values ('good', pg_temp.enrich((select b from bp_f), jsonb_build_object(
  'psid', 'bp-psid-synthetic-f', 'name', 'Synthetic Facebook Name', 'messenger_link', 'https://business.facebook.com/latest/inbox/synthetic',
  'phone', '+63 999 000 0111', 'email', ' Synthetic.F@Example.Test ', 'birthday', '1991-02-27', 'city', 'Testtown, Sample Province')));
select is((select concat_ws('|', r ->> 'outcome', (select string_agg(x, ',' order by x) from jsonb_array_elements_text(r -> 'filled') x), jsonb_array_length(r -> 'skipped')) from bp_r where k = 'good'),
  'saved|birthday,city,email,messenger_link,name,phone,preferred_channel,psid|0', 'good values fill the empty fields');
select is((select concat_ws('|', messenger_psid, display_name, preferred_channel, contact_number, birthday, home_city, coalesce(address, '-'), g.email, g.email_normalized)
             from public.guest_profile_details p join public.guests g on g.id = p.guest_id where p.guest_id = (select g from bp_f)),
  'bp-psid-synthetic-f|Synthetic Facebook Name|messenger|+639990000111|1991-02-27|Testtown, Sample Province|-|synthetic.f@example.test|synthetic.f@example.test',
  'stored cleaned; the address stays empty');
select is((select concat_ws('|', contact_provenance ->> 'name', contact_provenance ->> 'phone', contact_provenance ->> 'email', contact_provenance ->> 'birthday',
                            contact_provenance ->> 'city', contact_provenance ->> 'facebook_name', contact_provenance ? 'at')
             from public.guest_profile_details where guest_id = (select g from bp_f)),
  'facebook|chat|chat|chat|chat|Synthetic Facebook Name|t', 'where each value came from is kept');
select ok((select r::text !~ '999|@|Testtown|Synthetic|1991' from (select r - 'booking_id' - 'guest_id' as r from bp_r where k = 'good') x),
  'the answer names fields and never repeats a value');
create temp table bp_v as select version, (select count(*) from public.guest_profile_history h where h.guest_id = p.guest_id) as history
  from public.guest_profile_details p where p.guest_id = (select g from bp_f);
select is((select pg_temp.out(pg_temp.enrich((select b from bp_f), jsonb_build_object('psid', 'bp-psid-other', 'name', 'Synthetic Facebook Name',
            'phone', '09990000222', 'email', 'other@example.test', 'birthday', '1980-01-01', 'city', 'Elsewhere')))), 'unchanged',
  'a second pass changes no filled field');
select is((select concat_ws('|', p.messenger_psid, p.contact_number, p.birthday, p.home_city, g.email, p.version = v.version,
                            (select count(*) from public.guest_profile_history h where h.guest_id = p.guest_id) = v.history)
             from public.guest_profile_details p join public.guests g on g.id = p.guest_id cross join bp_v v where p.guest_id = (select g from bp_f)),
  'bp-psid-synthetic-f|+639990000111|1991-02-27|Testtown, Sample Province|synthetic.f@example.test|t|t', 'no value, version or history row moves');
update public.guest_profile_details set display_name = 'Synthetic Typed Name', contact_provenance = contact_provenance - 'facebook_name' where guest_id = (select g from bp_f);
insert into bp_r values ('fbname', pg_temp.enrich((select b from bp_f), '{"name":"Synthetic Facebook Name"}'));
select is((select pg_temp.out(r) from bp_r where k = 'fbname') || '|'
          || (select concat_ws('|', display_name, contact_provenance ->> 'facebook_name') from public.guest_profile_details where guest_id = (select g from bp_f)),
  'saved|Synthetic Typed Name|Synthetic Facebook Name', 'a different Facebook name is kept beside the typed one, never over it');
select is((select concat_ws('|', count(*) >= 2, bool_and(changed_by is null)) from public.guest_profile_history
            where guest_id = (select g from bp_f) and reason = 'facebook details on booking confirm'), 't|t', 'each save leaves a history row with no staff author');
update public.booking_inquiries set guest_id = null where id = 'ab1f0c00-0000-4000-8000-00000000000c';
select is(concat_ws(',', pg_temp.out(pg_temp.enrich('ab1f0c00-0000-4000-8000-00000000000c', '{"city":"Testtown"}')),
                         pg_temp.out(pg_temp.target('ab1f0c00-0000-4000-8000-00000000000c')),
                         pg_temp.out(pg_temp.enrich('ab1f0e00-0000-4000-8000-00000000000e', '{"city":"Testtown"}'))),
  'no_guest,no_guest,invalid_state|not_confirmed', 'no guest record, or not confirmed: nothing to save');

-- 12. a failing side effect never blocks the confirm ------------------------------------------------------------------------------------------------
alter table public.booking_payments add constraint bp_synthetic_break check (amount <> 1234.56) not valid;
do $break$
begin
  if (select stubbed from bp_env) then
    create or replace function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
                                             headers jsonb default '{}'::jsonb, timeout_milliseconds integer default 5000)
      returns bigint language plpgsql as 'begin raise exception ''synthetic enqueue failure''; end';
  end if;
end $break$;
insert into bp_r values ('recG', pg_temp.rec('bp-key-booking-G001', 670, '09990000107', 1234.56, 'cash', null));
select is((select r ->> 'outcome' from bp_r where k = 'recG') || '|' || pg_temp.rows(pg_temp.bid('bp-key-booking-G001')), 'recorded|0',
  'the booking is confirmed even when payment row 1 (and the enqueue, where stood in) fail');
alter table public.booking_payments drop constraint bp_synthetic_break;
insert into bp_r values ('lateG', pg_temp.add(pg_temp.bid('bp-key-booking-G001'), 100, null, 'bp-pay-G-00000001', p_method => 'cash'));
select is((select pg_temp.money(r) from bp_r where k = 'lateG') || '|' || pg_temp.rows(pg_temp.bid('bp-key-booking-G001')), '4000.00|1334.56|2665.44|2',
  'the next payment writes the missed row 1 first');

-- 13. a site booking confirmed from its receipt, for less than the deposit asked for ----------------------------------------------------------------
--   H: the site asked 2,000; the guest's receipt says 1,500; the host confirms on the receipt path
insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, status, source, total_amount, deposit_amount, receipt_image_path) values
  ('ab1f1100-0000-4000-8000-000000000011', 'ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Site H', '09990000108', pg_temp.d(680), pg_temp.d(682), 2, 'pending', 'direct', 4000, 2000, 'receipts/bp-synthetic-h.jpg');
create temp table bp_h as select 'ab1f1100-0000-4000-8000-000000000011'::uuid as b,
  public.record_payment_evidence_candidate('ab1f1100-0000-4000-8000-000000000011', 'receipt_ocr', 'receipt:bp-synthetic-h-0001', repeat('9', 64),
    'bp-synthetic-receipt-h-0001', 'ocr-v1', now(), 1500, 'PHP', 'SYNSITEH0001', null, array['gcash_qr']) as e;
alter table bp_h add column c uuid;
update bp_h set c = public.compare_booking_payment_evidence(b, array[e]);
create function pg_temp.confirm_receipt(p_booking uuid, p_amount numeric, p_comparison uuid, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims('ab1f0000-0000-4000-8000-0000000000c1');
  set local role authenticated;
  r := public.staff_confirm_direct_booking_v1(p_booking, null, null, p_amount, null, p_comparison, p_key);
  reset role;
  return r;
end $f$;
insert into bp_r select 'confH', pg_temp.confirm_receipt(b, 1500, c, 'bp-onetap-key-site-h-0001') from bp_h;
select is((select r ->> 'outcome' from bp_r where k = 'confH'), 'confirmed', 'the site booking confirms on the receipt path');
select is((select concat_ws('|', p.amount, p.method, p.reference, p.recorded_by, p.evidence_candidate_id = h.e)
             from public.booking_payments p cross join bp_h h where p.id = pg_temp.first(h.b)),
  '1500.00|gcash_qr|SYNSITEH0001|ab1f0000-0000-4000-8000-0000000000c1|t',
  'row 1 is what the receipt says, not the deposit asked for, with its method and reference');
select is(pg_temp.dep((select b from bp_h)), '2000.00', 'writing row 1 leaves deposit_amount as the confirm left it');
select pg_temp.void(pg_temp.first((select b from bp_h)), 'synthetic: remove row 1');
select is(concat_ws(',', pg_temp.prior(repeat('9', 64), null), pg_temp.prior(null, 'SYNSITEH0001')),
  'ab1f1100-0000-4000-8000-000000000011:image,ab1f1100-0000-4000-8000-000000000011:reference',
  'removing row 1 does not hide the booking''s own receipt');
select is(pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-B001'), 100, 'SYNSITEH0001', 'bp-pay-B-00000005')),
  'reference_reused', 'nor free its reference for another booking');
-- the same when row 1's proof exists only on the payment row
select pg_temp.proof(pg_temp.first(pg_temp.bid('bp-key-booking-F001')), 'staff/' || pg_temp.bid('bp-key-booking-F001')::text || '/66666666-ffff.jpg', repeat('8', 64));
select pg_temp.void(pg_temp.first(pg_temp.bid('bp-key-booking-F001')), 'synthetic: remove row 1 with a proof');
select is(pg_temp.prior(repeat('8', 64), null), pg_temp.bid('bp-key-booking-F001')::text || ':image', 'a removed row 1 keeps its proof findable');
-- a proof record that a later payment brought in goes with it; evidence the review rests on never does
insert into bp_r values ('hcash', pg_temp.add((select b from bp_h), 100, null, 'bp-pay-H-00000001', p_method => 'cash'));
insert into bp_r values ('hcash2', pg_temp.add((select b from bp_h), 100, null, 'bp-pay-H-00000002', p_method => 'cash'));
create temp table bp_h2 as select public.record_payment_evidence_candidate((select b from bp_h), 'receipt_ocr', 'receipt:bp-synthetic-h-0002',
  repeat('7', 64), 'bp-synthetic-receipt-h-0002', 'ocr-v1', now(), 100, 'PHP', 'SYNLATERH002') as e;
select pg_temp.proof(pg_temp.pid('bp-pay-H-00000001'), 'staff/ab1f1100-0000-4000-8000-000000000011/77777777-aaaa.jpg', repeat('7', 64), (select e from bp_h2));
select pg_temp.proof(pg_temp.pid('bp-pay-H-00000002'), 'staff/ab1f1100-0000-4000-8000-000000000011/88888888-bbbb.jpg', repeat('6', 64), (select e from bp_h));
select pg_temp.void(pg_temp.pid('bp-pay-H-00000001'), 'synthetic: wrong booking');
select pg_temp.void(pg_temp.pid('bp-pay-H-00000002'), 'synthetic: wrong booking');
select is(concat_ws(',', pg_temp.prior(null, 'SYNLATERH002'),
            (select public._payment_evidence_withdrawn_v1(e, 'receipt:bp-synthetic-h-0001')::text from bp_h)),
  '-,false', 'a later payment''s own proof record goes with it; the reviewed receipt stays');

-- 14. limits -----------------------------------------------------------------------------------------------------------------------------------------
select is(concat_ws(',',
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 10, 'SYNLIMIT0001', 'bp-pay-lim-0000001', p_on => pg_temp.today() - 731)),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 10, 'SYNLIMIT0002', rpad('bp-pay-lim-', 101, '0'))),
    pg_temp.out(pg_temp.add(pg_temp.bid('bp-key-booking-A001'), 10, repeat('A', 101), 'bp-pay-lim-0000003'))),
  'invalid_input|received_on,invalid_input|idempotency_key,invalid_input|reference',
  'older than 730 days, a key over 100 characters and a reference over 100 characters are refused');
select is(pg_temp.add('ab1f0d00-0000-4000-8000-00000000000d', 10, null, rpad('bp-pay-lim-ok-', 100, '0'), p_method => 'cash', p_kind => 'security_deposit',
            p_on => pg_temp.today() - 730) ->> 'outcome', 'recorded', '730 days and a 100 character key are still accepted');

-- 15. the back-fill loop -----------------------------------------------------------------------------------------------------------------------------
--   I: confirmed before this release, over-total deposit; J: cancelled; K: confirmed, nothing paid
insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, status, source, total_amount, deposit_amount) values
  ('ab1f1200-0000-4000-8000-000000000012', 'ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Backfill I', '09990000110', pg_temp.d(690), pg_temp.d(692), 2, 'confirmed', 'direct', 4000, 4500),
  ('ab1f1300-0000-4000-8000-000000000013', 'ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Backfill J', '09990000112', pg_temp.d(700), pg_temp.d(702), 2, 'cancelled', 'direct', 4000, 2000),
  ('ab1f1400-0000-4000-8000-000000000014', 'ab1f0000-0000-4000-8000-0000000000a1', 'Synthetic Backfill K', '09990000113', pg_temp.d(710), pg_temp.d(712), 2, 'confirmed', 'direct', 4000, 0);
select public._booking_payments_backfill_v1();
select is(concat_ws(',', pg_temp.rows('ab1f1200-0000-4000-8000-000000000012'), pg_temp.rows('ab1f1300-0000-4000-8000-000000000013'),
            pg_temp.rows('ab1f1400-0000-4000-8000-000000000014'),
            (select amount::text || '|' || (proof_path is null)::text from public.booking_payments where id = pg_temp.first('ab1f1200-0000-4000-8000-000000000012'))),
  '1,0,0,4000.00|true', 'back-fill: one capped row for a confirmed paid booking; none when cancelled or nothing paid');
create temp table bp_n as select count(*)::int as n, coalesce(sum(amount), 0) as total from public.booking_payments;
select public._booking_payments_backfill_v1();
select is((select count(*)::int || '|' || coalesce(sum(amount), 0)::text from public.booking_payments), (select n::text || '|' || total::text from bp_n),
  'running the back-fill again adds nothing and revives nothing');

-- 16. an unreviewed proof record that row 1 also rests on ----------------------------------------------------------------------------------------------
create temp table bp_i as select public.record_payment_evidence_candidate('ab1f1200-0000-4000-8000-000000000012', 'receipt_ocr', 'receipt:bp-synthetic-i-0001',
  repeat('5', 64), 'bp-synthetic-receipt-i-0001', 'ocr-v1', now(), 4000, 'PHP', 'SYNFIRSTI001') as e;
select pg_temp.proof(pg_temp.first('ab1f1200-0000-4000-8000-000000000012'), 'staff/ab1f1200-0000-4000-8000-000000000012/55555555-aaaa.jpg', repeat('5', 64), (select e from bp_i));
insert into bp_r values ('icash', pg_temp.add('ab1f1200-0000-4000-8000-000000000012', 10, null, 'bp-pay-I-00000001', p_method => 'cash', p_kind => 'security_deposit'));
select pg_temp.proof(pg_temp.pid('bp-pay-I-00000001'), 'staff/ab1f1200-0000-4000-8000-000000000012/44444444-bbbb.jpg', repeat('4', 64), (select e from bp_i));
select pg_temp.void(pg_temp.pid('bp-pay-I-00000001'), 'synthetic: wrong booking');
select is(concat_ws(',', (select r ->> 'outcome' from bp_r where k = 'icash'),
            (select public._payment_evidence_withdrawn_v1(e, 'receipt:bp-synthetic-i-0001')::text from bp_i)),
  'recorded,false', 'a proof record row 1 rests on is never withdrawn by a later payment that shared it');

select * from finish();
rollback;
