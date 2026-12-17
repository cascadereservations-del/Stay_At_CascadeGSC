-- Verifier Release 0 (plan docs/verifier-fixes-20261217/PLAN-smart-verifier.md): check fixtures.
-- Each case is one bad row set on its OWN synthetic property, and every call is scoped to that property, so this suite gives the same answers
-- on the row-less CI database and on a restored production copy. It asserts TODAY's behaviour; a line marked "R1/R2/R3 changes this" is a known
-- false alarm that a later release will change on purpose (the release then edits that line and says why).
-- Everything lives inside this transaction and goes with the closing rollback.
begin;
select plan(47);

insert into auth.users(id) values ('d7200000-0000-4000-8000-000000000001'), ('d7a00000-0000-4000-8000-0000000000a1') on conflict(id) do nothing;
insert into public.properties(id, name, is_active)
select ('d7100000-0000-4000-8000-00000000000' || n)::uuid, 'Synthetic Verifier R0 ' || n, true from generate_series(1, 9) n;

create function pg_temp.pid(p int) returns uuid language sql as $$ select ('d7100000-0000-4000-8000-00000000000' || p)::uuid $$;
create function pg_temp.mk(p int, n int, co date, nights int, ep numeric, ec numeric, wp numeric, wc numeric, rec timestamptz, flag text default null) returns void
language plpgsql as $f$
declare sid uuid := ('d7300000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
        rid uuid := ('d7400000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
begin
  insert into public.cleaning_sessions(id, submission_id, cleaner_name, property_id, submitted_by_user_id, checkout_date, nights_stayed)
  values (sid, 'vr0-test-' || n, 'Synthetic Cleaner', pg_temp.pid(p), 'd7200000-0000-4000-8000-000000000001', co, nights);
  insert into public.meter_readings(id, session_id, property_id, submitted_by_user_id, electric_prev, electric_curr, electric_delta, water_prev, water_curr, water_delta,
                                    recorded_at, read_at, read_at_source, meter_flag)
  values (rid, sid, pg_temp.pid(p), 'd7200000-0000-4000-8000-000000000001', ep, ec, ec - ep, wp, wc, wc - wp, rec, ((co + time '12:00') at time zone 'Asia/Manila'), 'checkout', flag);
end $f$;
create function pg_temp.rid(n int) returns uuid language sql as $$ select ('d7400000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
-- the findings of one property as "reading:kind/severity" lines, in reading order
create function pg_temp.mg(p int) returns text language sql as $$
  select coalesce(string_agg(right(reading_id::text, 3) || ':' || kind || '/' || severity, ',' order by reading_id), '')
    from public.meter_guard_findings_v1(pg_temp.pid(p), '2026-12-02 00:00+00') $$;

-- 1a. V24 chain, the Aug shape: one span saved twice, as 3522->3549 and as the split pair 3522->3536 + 3536->3549 (3 readings, checkout 8 and 9 Nov).
select pg_temp.mk(1, 301, '2026-11-08', 2, 3522, 3536, 100, 105, '2026-11-09 06:00+00');
select pg_temp.mk(1, 302, '2026-11-09', 2, 3522, 3549, 100, 110, '2026-11-11 06:00+00');   -- the double save, entered later
select pg_temp.mk(1, 303, '2026-11-09', 2, 3536, 3549, 105, 110, '2026-11-10 06:00+00');
select is(pg_temp.mg(1), '301:meter_span_twice/red',
  'Aug shape: the double save is ONE red meter_span_twice (keyed by the lowest id) and no chain finding');   -- R2 changed this
select is((select details->>'suggest_flag' from public.meter_guard_findings_v1(pg_temp.pid(1), '2026-12-02 00:00+00') where kind = 'meter_span_twice'), pg_temp.rid(302)::text,
  'Aug shape: the finding names the long save 3522 to 3549 as the one to flag');   -- R2 changed this
select is((select jsonb_array_length(details->'readings') from public.meter_guard_findings_v1(pg_temp.pid(1), '2026-12-02 00:00+00') where kind = 'meter_span_twice'), 3,
  'Aug shape: the finding lists all three readings of the group');   -- R2 changed this
select is((select count(*) from public.meter_guard_findings_v1(pg_temp.pid(1), '2026-12-02 00:00+00') where kind = 'meter_chain_broken'), 0::bigint,
  'Aug shape: no member of the group raises chain broken');   -- R2 changed this
select is((select count(*) from public.meter_chain_v1(pg_temp.pid(1)) where not chain_ok), 2::bigint, 'Aug shape: meter_chain_v1 (V23 and the KPI) leaves out the same two readings');

-- 1b. V24 chain, the Mar shape: a reading flagged misread sits between two counted readings, so the next counted reading shows a gap.
select pg_temp.mk(2, 401, '2026-11-10', 2, 1760, 1780, 50, 51, '2026-11-10 06:00+00');
select pg_temp.mk(2, 402, '2026-11-12', 2, 1780, 1793, 51, 53, '2026-11-12 06:00+00', 'misread');
select pg_temp.mk(2, 403, '2026-11-14', 2, 1793, 1810, 51, 52, '2026-11-14 06:00+00');
select is(pg_temp.mg(2), '402:meter_gap_by_flag/yellow', 'Mar shape: the misread is named in a yellow gap_by_flag, no red chain broken');   -- R2 changed this
select is((select trim_scale((details->>'expected_electric')::numeric)::text || '>' || trim_scale((details->>'before')::numeric)::text || '>' || (details->>'meter')
             from public.meter_guard_findings_v1(pg_temp.pid(2), '2026-12-02 00:00+00')), '1793>1780>electric',
  'Mar shape: the flagged reading should end at 1793, the last counted reading ended at 1780, electric only');   -- R2 changed this
select is((select count(*) from public.meter_chain_v1(pg_temp.pid(2)) where not chain_ok), 1::bigint, 'Mar shape: meter_chain_v1 leaves out that one reading');
select is((select count(*) from public.meter_chain_v1(pg_temp.pid(2)) where id = pg_temp.rid(402)), 0::bigint, 'Mar shape: the misread is not in the chain');

-- 1c. A clean chain finds nothing.
select pg_temp.mk(3, 501, '2026-11-10', 2, 1000, 1010, 100, 101, '2026-11-10 06:00+00');
select pg_temp.mk(3, 502, '2026-11-12', 2, 1010, 1020, 101, 102, '2026-11-12 06:00+00');
select pg_temp.mk(3, 503, '2026-11-14', 2, 1020, 1030, 102, 103, '2026-11-14 06:00+00');
select is(pg_temp.mg(3), '', 'clean chain: no finding of any kind');
select is((select count(*) from public.meter_chain_v1(pg_temp.pid(3)) where not chain_ok), 0::bigint, 'clean chain: every reading is chain_ok');

-- 2. V10 ledger_duplicates (health_checks_core_v1 writes the row, run_system_verifier_v1 daily reads it into the V10 key).
create function pg_temp.tx(p int, n int, d date, amt numeric, payee text, src text, ref text, st text default 'confirmed') returns void language sql as $$
  insert into public.transactions(id, property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name, external_ref, income_stage)
  values (('d7500000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, pg_temp.pid(p), 'expense', case when src = 'cleaner_fee' then 'cleaning' else 'supplies' end, st, src, d, amt, payee, ref, 'confirmed') $$;
create function pg_temp.hc(p int, k text) returns jsonb language sql as $$
  select to_jsonb(h) from jsonb_array_elements(public.health_checks_core_v1(pg_temp.pid(p), true) -> 'checks') h where h ->> 'check_key' = k $$;
create function pg_temp.found(p int, s text) returns jsonb language sql as $$ select public.run_system_verifier_v1(pg_temp.pid(p), s, now()) -> 'found' $$;
create function pg_temp.fkey(f jsonb, k text) returns jsonb language sql as $$ select e from jsonb_array_elements(f) e where e ->> 'key' = k $$;

-- 2a. two live rows equal in date, amount, payee, type and source (a third equal row is void and must not count)
select pg_temp.tx(4, 1, '2026-11-05', 300, 'Dup Payee', 'manual', null);
select pg_temp.tx(4, 2, '2026-11-05', 300, 'Dup Payee', 'manual', null);
select pg_temp.tx(4, 3, '2026-11-05', 300, 'Dup Payee', 'manual', null, 'void');
select is(pg_temp.hc(4, 'ledger_duplicates') ->> 'status', 'warn', 'V10 duplicates: two equal live rows make the check warn');
select is(pg_temp.hc(4, 'ledger_duplicates') ->> 'count', '1', 'V10 duplicates: one duplicate group');
select is((pg_temp.hc(4, 'ledger_duplicates') -> 'detail' -> 0 ->> 'n') || '/' || trim_scale((pg_temp.hc(4, 'ledger_duplicates') -> 'detail' -> 0 ->> 'amount')::numeric)::text,
  '2/300', 'V10 duplicates: the group holds the two live rows, the void one is not counted');
select is(pg_temp.fkey(pg_temp.found(4, 'daily'), 'V10:ledger_duplicates') ->> 'severity', 'yellow', 'V10 duplicates: the daily verifier raises V10:ledger_duplicates, yellow');
select is((pg_temp.fkey(pg_temp.found(4, 'daily'), 'V10:ledger_duplicates') -> 'detail') ? 'accepted', false, 'V10 duplicates: one group is not the K16 accepted shape');

-- 2b. five cleaner fee rows of 650 on one date, five distinct external_ref (five different cleanings by the same cleaner)
select pg_temp.tx(5, 11, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'R0-FEE-1');
select pg_temp.tx(5, 12, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'R0-FEE-2');
select pg_temp.tx(5, 13, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'R0-FEE-3');
select pg_temp.tx(5, 14, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'R0-FEE-4');
select pg_temp.tx(5, 15, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'R0-FEE-5');
select is(pg_temp.hc(5, 'ledger_duplicates') ->> 'status', 'pass', 'V10 fees: five fee rows with five distinct refs are five cleans, no finding');   -- R3 changed this (was: warn)
select is(pg_temp.hc(5, 'ledger_duplicates') ->> 'count', '0', 'V10 fees: no group is reported');   -- R3 changed this (was: one group of five)
select is(pg_temp.fkey(pg_temp.found(5, 'daily'), 'V10:ledger_duplicates'), null, 'V10 fees: the daily verifier raises nothing');   -- R3 changed this (was: a yellow V10 finding)

-- 2c. two groups (equal rows without refs, so look-alikes): R3 removed the K16 hard-coded rule that marked exactly two groups accepted
select pg_temp.tx(6, 21, '2026-11-05', 300, 'Pair One', 'manual', null);
select pg_temp.tx(6, 22, '2026-11-05', 300, 'Pair One', 'manual', null);
select pg_temp.tx(6, 23, '2026-11-07', 410, 'Pair Two', 'manual', null);
select pg_temp.tx(6, 24, '2026-11-07', 410, 'Pair Two', 'manual', null);
select pg_temp.hc(6, 'ledger_duplicates');   -- the Edge Function runs the health checks first; the verifier only reads their stored row
select is(pg_temp.fkey(pg_temp.found(6, 'daily'), 'V10:ledger_duplicates') -> 'detail' ->> 'accepted', null, 'V10 K16: two groups are no longer born accepted (the hard-coded count rule is removed)');   -- R3 changed this (K16 is removed by R3, not R1; was: true)

-- 2d. control: the same payee and date with different amounts, and none at all
select pg_temp.tx(9, 31, '2026-11-05', 300, 'Not Dup', 'manual', null);
select pg_temp.tx(9, 32, '2026-11-05', 310, 'Not Dup', 'manual', null);
select is(pg_temp.hc(9, 'ledger_duplicates') ->> 'status', 'pass', 'V10 control: different amounts do not duplicate');
select is(pg_temp.fkey(pg_temp.found(9, 'daily'), 'V10:ledger_duplicates'), null, 'V10 control: no V10:ledger_duplicates key is raised');

-- 3. V19 cleaner fee: the ledger cleaner fees against the fees on the cleaning reports, this Manila month.
insert into public.app_settings(key, value) values ('operating_start_date', '"2026-01-01"'::jsonb) on conflict (key) do update set value = excluded.value;
create temp table mfx on commit drop as select date_trunc('month', public.manila_today()::timestamp)::date m, to_char(date_trunc('month', public.manila_today()::timestamp), 'YYYY-MM') lbl;
create function pg_temp.fee(p int, n int, ledger numeric, session_fee numeric) returns void language plpgsql as $f$
declare tid uuid := ('d7600000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid; mm date := (select m from mfx);
begin
  insert into public.transactions(id, property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name, external_ref, income_stage)
  values (tid, pg_temp.pid(p), 'expense', 'cleaning', 'confirmed', 'cleaner_fee', mm, ledger, 'Fixture cleaner', null, 'confirmed');
  insert into public.cleaning_sessions(id, property_id, submission_id, cleaner_name, cleaned_at, cleaning_type, fee_amount, fee_paid_at, fee_txn_id)
  values (('d7700000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, pg_temp.pid(p), 'vr0-fee-' || n, 'Fixture', mm::timestamptz + interval '12 hours', 'turnover', session_fee, mm::timestamptz, tid);
end $f$;
select pg_temp.fee(7, 1, 650, 700);   -- ledger 650, report 700
select pg_temp.fee(8, 2, 650, 650);   -- agree
select is(public.kpi_reconcile_v1(pg_temp.pid(7), (select m from mfx)) -> 0 ->> 'key', 'V19:' || (select lbl from mfx) || ':cleaner_fee', 'V19 fee: a ledger and report mismatch gives the cleaner_fee row');
select is((public.kpi_reconcile_v1(pg_temp.pid(7), (select m from mfx)) -> 0 ->> 'severity') || '/' || (public.kpi_reconcile_v1(pg_temp.pid(7), (select m from mfx)) -> 0 -> 'detail' ->> 'diff'),
  'yellow/-50.00', 'V19 fee: yellow, ledger minus reports is -50');
select is(jsonb_array_length(public.kpi_reconcile_v1(pg_temp.pid(7), (select m from mfx))), 1, 'V19 fee: and nothing else differs in that month');
select is(pg_temp.fkey(pg_temp.found(7, 'daily'), 'V19:' || (select lbl from mfx) || ':cleaner_fee') ->> 'check_id', 'V19', 'V19 fee: the daily verifier raises it as V19');
select is(pg_temp.hc(7, 'kpi_reconciled') ->> 'status', 'warn', 'V19 fee: the health row kpi_reconciled warns');
select is(public.kpi_reconcile_v1(pg_temp.pid(8), (select m from mfx)), '[]'::jsonb, 'V19 fee: a matching month reconciles with no difference');
select is(pg_temp.hc(8, 'kpi_reconciled') ->> 'status', 'pass', 'V19 fee: a matching month passes the health row');
select is(pg_temp.fkey(pg_temp.found(8, 'daily'), 'V19:' || (select lbl from mfx) || ':cleaner_fee'), null, 'V19 fee: a matching month raises nothing');

-- 4. Handled life cycle through apply_verifier_run_v1. Synthetic V10 keys (V10 is in the daily scope, so a key left out of a later run resolves).
-- t0 = the transaction time, which is what ack_verifier_finding_v1 stamps as acknowledged_at, so "N days later" is exact.
create temp table lc on commit drop as select now() t0;
create function pg_temp.f(k text, sev text, n int) returns jsonb language sql as $$
  select jsonb_build_object('key', k, 'check_id', 'V10', 'severity', sev, 'title', 'R0 life cycle', 'detail', jsonb_build_object('n', n)) $$;
create function pg_temp.run(days int, f jsonb) returns jsonb language sql as $$
  select public.apply_verifier_run_v1('daily', f, (select t0 from lc) + days * interval '1 day') $$;
create function pg_temp.st(k text) returns text language sql as $$ select status from public.verifier_findings where key = k $$;

insert into public.staff_access_profiles(user_id, role, telegram_user_id) values ('d7a00000-0000-4000-8000-0000000000a1', 'owner', null)
on conflict(user_id) do update set role = excluded.role, disabled_at = null, sessions_revoked_after = null;

select ok(pg_temp.run(0, jsonb_build_array(pg_temp.f('VX:r0-yellow', 'yellow', 2), pg_temp.f('VX:r0-red', 'red', 1), pg_temp.f('VX:r0-gone', 'yellow', 1))) -> 'new' @> '[{"key": "VX:r0-yellow"}]'::jsonb,
  'life cycle: a new key is announced as new');
select is(pg_temp.st('VX:r0-yellow') || '/' || pg_temp.st('VX:r0-red') || '/' || pg_temp.st('VX:r0-gone'), 'open/open/open', 'life cycle: a new key is open');

set local role authenticated;
set local request.jwt.claims = '{"sub":"d7a00000-0000-4000-8000-0000000000a1","aal":"aal1"}';
select is(public.ack_verifier_finding_v1('VX:r0-yellow') ->> 'outcome', 'acknowledged', 'life cycle: the owner acknowledges the yellow finding');
select is(public.ack_verifier_finding_v1('VX:r0-red') ->> 'outcome', 'acknowledged', 'life cycle: the owner acknowledges the red finding');
select is(public.ack_verifier_finding_v1('VX:r0-gone') ->> 'outcome', 'acknowledged', 'life cycle: the owner acknowledges the third finding');
reset role;
select is(pg_temp.st('VX:r0-yellow'), 'acknowledged', 'life cycle: acknowledged is stored');

select pg_temp.run(1, jsonb_build_array(pg_temp.f('VX:r0-yellow', 'yellow', 2), pg_temp.f('VX:r0-red', 'red', 1), pg_temp.f('VX:r0-gone', 'yellow', 1)));
select is(pg_temp.st('VX:r0-yellow') || '/' || pg_temp.st('VX:r0-red'), 'acknowledged/acknowledged', 'life cycle: the same detail next run stays acknowledged (red is one day old)');

select pg_temp.run(2, jsonb_build_array(pg_temp.f('VX:r0-yellow', 'yellow', 3), pg_temp.f('VX:r0-red', 'red', 1), pg_temp.f('VX:r0-gone', 'yellow', 1)));
select is(pg_temp.st('VX:r0-yellow'), 'open', 'life cycle: a changed detail opens it again (Reopen 1)');   -- R1: the fingerprint decides; with no fp in the detail it is the whole detail, so this is unchanged
select is(pg_temp.st('VX:r0-red'), 'acknowledged', 'life cycle: the unchanged red finding is still acknowledged on day 2');

select pg_temp.run(4, jsonb_build_array(pg_temp.f('VX:r0-yellow', 'yellow', 3), pg_temp.f('VX:r0-red', 'red', 1), pg_temp.f('VX:r0-gone', 'yellow', 1)));
select is(pg_temp.st('VX:r0-red'), 'open', 'life cycle: a red finding acknowledged more than 3 days ago and still seen opens again (Reopen 2)');
select ok((select acknowledged_at is null and acknowledged_by is null and ack_kind is null and reopen_cause = 'snooze_ended' from public.verifier_findings where key = 'VX:r0-red'),
  'life cycle: Reopen 2 clears acknowledged_at and acknowledged_by and says snooze_ended (W1 fixed in R1)');
select is(pg_temp.st('VX:r0-gone'), 'acknowledged', 'life cycle: a yellow acknowledged finding is not reopened by age');

select ok(pg_temp.run(5, '[]'::jsonb) -> 'resolved' @> '[{"key": "VX:r0-gone"}]'::jsonb, 'life cycle: a key missing from a later daily run is reported resolved');
select is(pg_temp.st('VX:r0-gone') || '/' || pg_temp.st('VX:r0-yellow') || '/' || pg_temp.st('VX:r0-red'), 'resolved/resolved/resolved',
  'life cycle: open and acknowledged keys both resolve when not seen again');
select is((select resolved_by from public.verifier_findings where key = 'VX:r0-gone'), 'auto', 'life cycle: resolved by auto');

select pg_temp.run(6, jsonb_build_array(pg_temp.f('VX:r0-gone', 'yellow', 1)));
select is(pg_temp.st('VX:r0-gone'), 'open', 'life cycle: a resolved key sent again opens again');
select ok((select resolved_at is null and resolved_by is null from public.verifier_findings where key = 'VX:r0-gone'), 'life cycle: and its resolved fields are cleared');

select * from finish();
rollback;
