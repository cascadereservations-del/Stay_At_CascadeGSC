-- Verifier Release 3 (plan docs/verifier-fixes-20261217/PLAN-smart-verifier.md, Release 3): ledger duplicates by identity, cleaner fee dates, cleaner fees for all months.
-- Each case is one row set on its OWN synthetic property and every call is scoped to it, so the answers are the same on the row-less CI database and on a restored production copy.
-- Everything lives inside this transaction and goes with the closing rollback.
begin;
select plan(42);

insert into public.properties(id, name, is_active)
select ('d8100000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'Synthetic Verifier R3 ' || n, true from generate_series(1, 13) n;
insert into public.app_settings(key, value) values ('operating_start_date', '"2026-01-01"'::jsonb) on conflict (key) do update set value = excluded.value;

create function pg_temp.pid(p int) returns uuid language sql as $$ select ('d8100000-0000-4000-8000-0000000000' || lpad(p::text, 2, '0'))::uuid $$;
create function pg_temp.tx(p int, n int, d date, amt numeric, payee text, src text, ref text, st text default 'confirmed') returns void language sql as $$
  insert into public.transactions(id, property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name, external_ref, income_stage)
  values (('d8500000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, pg_temp.pid(p), 'expense', case when src = 'cleaner_fee' then 'cleaning' else 'supplies' end, st, src, d, amt, payee, ref, 'confirmed') $$;
create function pg_temp.hc(p int, k text) returns jsonb language sql as $$
  select to_jsonb(h) from jsonb_array_elements(public.health_checks_core_v1(pg_temp.pid(p), true) -> 'checks') h where h ->> 'check_key' = k $$;
create function pg_temp.found(p int, s text) returns jsonb language sql as $$ select public.run_system_verifier_v1(pg_temp.pid(p), s, now()) -> 'found' $$;
create function pg_temp.fkey(f jsonb, k text) returns jsonb language sql as $$ select e from jsonb_array_elements(f) e where e ->> 'key' = k $$;
-- a cleaning session with a fee row linked to it: cleaned_at in Manila time, fee row dated d, ref cleanfee:<session>
create function pg_temp.fee(p int, n int, cleaned timestamptz, d date, ledger numeric, session_fee numeric, checkout date default null) returns void language plpgsql as $f$
declare tid uuid := ('d8600000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid; sid uuid := ('d8700000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
begin
  insert into public.transactions(id, property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name, external_ref, income_stage)
  values (tid, pg_temp.pid(p), 'expense', 'cleaning', 'confirmed', 'cleaner_fee', d, ledger, 'Fixture cleaner', 'cleanfee:' || sid, 'confirmed');
  insert into public.cleaning_sessions(id, property_id, submission_id, cleaner_name, cleaned_at, cleaning_type, fee_amount, fee_paid_at, fee_txn_id, checkout_date)
  values (sid, pg_temp.pid(p), 'vr3-fee-' || n, 'Fixture', cleaned, 'turnover', session_fee, cleaned, tid, checkout);
end $f$;

-- 1. five fees on one date with five distinct cleanfee refs: five cleans, no finding
select pg_temp.tx(1, 1, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'cleanfee:r3-a');
select pg_temp.tx(1, 2, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'cleanfee:r3-b');
select pg_temp.tx(1, 3, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'cleanfee:r3-c');
select pg_temp.tx(1, 4, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'cleanfee:r3-d');
select pg_temp.tx(1, 5, '2026-11-06', 650, 'Honey', 'cleaner_fee', 'cleanfee:r3-e');
select is(pg_temp.hc(1, 'ledger_duplicates') ->> 'status', 'pass', 'five fees, five refs, one date: pass');
select is(pg_temp.hc(1, 'ledger_duplicates') ->> 'count', '0', 'five fees, five refs, one date: no group');
select is(pg_temp.fkey(pg_temp.found(1, 'daily'), 'V10:ledger_duplicates'), null, 'five fees, five refs: the daily verifier raises nothing');

-- 2. two live rows with one ref: a true duplicate (a third equal row is void and does not count)
select pg_temp.tx(2, 11, '2026-11-05', 300, 'Dup Payee', 'manual', 'INV-1');
select pg_temp.tx(2, 12, '2026-11-09', 310, 'Dup Payee', 'manual', 'INV-1');
select pg_temp.tx(2, 13, '2026-11-05', 300, 'Dup Payee', 'manual', 'INV-1', 'void');
select is(pg_temp.hc(2, 'ledger_duplicates') ->> 'status', 'fail', 'two rows with one ref: fail');
select is(pg_temp.hc(2, 'ledger_duplicates') -> 'detail' -> 0 ->> 'kind', 'duplicate', 'two rows with one ref: kind duplicate (the amounts and dates may differ)');
select is(jsonb_array_length(pg_temp.hc(2, 'ledger_duplicates') -> 'detail' -> 0 -> 'ids'), 2, 'two rows with one ref: the group names the 2 live rows, the void one is not counted');
select is(pg_temp.hc(2, 'ledger_duplicates') ->> 'count', '1', 'two rows with one ref: one group');
select is(pg_temp.fkey(pg_temp.found(2, 'daily'), 'V10:ledger_duplicates') ->> 'severity', 'red', 'two rows with one ref: the daily verifier raises it red');

-- 3. two look-alikes without refs: a warning
select pg_temp.tx(3, 21, '2026-11-05', 300, 'Alike Payee', 'manual', null);
select pg_temp.tx(3, 22, '2026-11-05', 300, 'Alike Payee', 'manual', null);
select is(pg_temp.hc(3, 'ledger_duplicates') ->> 'status', 'warn', 'two look-alikes without refs: warn');
select is(pg_temp.hc(3, 'ledger_duplicates') -> 'detail' -> 0 ->> 'kind', 'lookalike', 'two look-alikes without refs: kind lookalike');
select is(pg_temp.fkey(pg_temp.found(3, 'daily'), 'V10:ledger_duplicates') ->> 'severity', 'yellow', 'two look-alikes: the daily verifier raises it yellow');
-- 3b. one with a ref and one without is still a look-alike; the same ref twice on one date is ONE duplicate, not also a look-alike
select pg_temp.tx(4, 31, '2026-11-05', 80, 'Half', 'manual', 'H-1');
select pg_temp.tx(4, 32, '2026-11-05', 80, 'Half', 'manual', null);
select pg_temp.tx(4, 33, '2026-11-06', 90, 'Same', 'manual', 'S-1');
select pg_temp.tx(4, 34, '2026-11-06', 90, 'Same', 'manual', 'S-1');
select is((select string_agg(e ->> 'kind', ',' order by e ->> 'identity') from jsonb_array_elements(pg_temp.hc(4, 'ledger_duplicates') -> 'detail') e), 'duplicate,lookalike',
  'a ref on one row only is a look-alike; the same ref twice is one duplicate and not also a look-alike');
select is(pg_temp.hc(4, 'ledger_duplicates') ->> 'status', 'fail', 'a duplicate and a look-alike together: fail');

-- 4. the count is the full count; the list stops at 20 in stable order
select pg_temp.tx(5, 100 + g * 2, '2026-10-01'::date + g, 100 + g, 'Many', 'manual', null) from generate_series(1, 25) g;
select pg_temp.tx(5, 101 + g * 2, '2026-10-01'::date + g, 100 + g, 'Many', 'manual', null) from generate_series(1, 25) g;
select is(pg_temp.hc(5, 'ledger_duplicates') ->> 'count', '25', '25 look-alike groups: n is the full count');
select is(jsonb_array_length(pg_temp.hc(5, 'ledger_duplicates') -> 'detail'), 20, '25 look-alike groups: the list holds 20');
select is((select jsonb_agg(e ->> 'identity') from jsonb_array_elements(pg_temp.hc(5, 'ledger_duplicates') -> 'detail') e),
          (select jsonb_agg(e ->> 'identity' order by e ->> 'identity') from jsonb_array_elements(pg_temp.hc(5, 'ledger_duplicates') -> 'detail') e), '25 look-alike groups: the list is in identity order');
select is(pg_temp.hc(5, 'ledger_duplicates') -> 'detail', pg_temp.hc(5, 'ledger_duplicates') -> 'detail', 'the list is the same on a second run');

-- 5. no K16 accept: two groups are an ordinary open finding. fp = the group identities and the full count
select pg_temp.tx(6, 41, '2026-11-05', 300, 'Pair One', 'manual', 'P-1');
select pg_temp.tx(6, 42, '2026-11-05', 300, 'Pair One', 'manual', 'P-1');
select pg_temp.tx(6, 43, '2026-11-07', 410, 'Pair Two', 'manual', 'P-2');
select pg_temp.tx(6, 44, '2026-11-07', 410, 'Pair Two', 'manual', 'P-2');
select pg_temp.hc(6, 'ledger_duplicates');
select is(pg_temp.fkey(pg_temp.found(6, 'daily'), 'V10:ledger_duplicates') -> 'detail' ? 'accepted', false, 'two groups: no accepted mark any more (K16 is gone)');
select is(pg_temp.fkey(pg_temp.found(6, 'daily'), 'V10:ledger_duplicates') -> 'detail' ->> 'fp', 'dup:manual:P-1|dup:manual:P-2#2', 'two groups: fp is the sorted identities and the group count');
select pg_temp.tx(6, 45, '2026-11-12', 300, 'Pair One', 'manual', 'P-1');
select pg_temp.hc(6, 'ledger_duplicates');
select is(pg_temp.fkey(pg_temp.found(6, 'daily'), 'V10:ledger_duplicates') -> 'detail' ->> 'fp', 'dup:manual:P-1|dup:manual:P-2#2', 'a third row in a known group: fp does not change');
select pg_temp.tx(6, 46, '2026-11-14', 55, 'Pair Three', 'manual', 'P-3');
select pg_temp.tx(6, 47, '2026-11-14', 55, 'Pair Three', 'manual', 'P-3');
select pg_temp.hc(6, 'ledger_duplicates');
select is(pg_temp.fkey(pg_temp.found(6, 'daily'), 'V10:ledger_duplicates') -> 'detail' ->> 'fp', 'dup:manual:P-1|dup:manual:P-2|dup:manual:P-3#3', 'a new group: fp changes');
select is(pg_temp.fkey(pg_temp.found(6, 'daily'), 'V10:ledger_duplicates') ->> 'title', 'Ledger rows entered twice or alike', 'the finding carries the new plain title');

-- 6. control: same payee and date, different amounts
select pg_temp.tx(7, 51, '2026-11-05', 300, 'Not Dup', 'manual', null);
select pg_temp.tx(7, 52, '2026-11-05', 310, 'Not Dup', 'manual', null);
select is(pg_temp.hc(7, 'ledger_duplicates') ->> 'status', 'pass', 'control: different amounts do not duplicate');

-- 7. cleaner_fee_dated_by_checkout: the fee is dated by the stay's checkout day (owner 2026-12-17, the pay writer's rule); cleaned_at is the last fallback
select pg_temp.fee(8, 61, '2026-11-05 17:30+00', '2026-11-06', 650, 650, '2026-11-06');   -- checkout 06 Nov, dated 06 Nov: right
select pg_temp.fee(8, 62, '2026-11-10 02:00+00', '2026-11-12', 650, 650, '2026-11-12');   -- cleaned 10 Nov, checkout 12 Nov, dated 12 Nov (the checkout day): right
select pg_temp.fee(8, 65, '2026-11-14 02:00+00', '2026-11-14', 650, 650, '2026-11-16');   -- checkout 16 Nov, moved by hand to the cleaning day 14 Nov: wrong
select is(pg_temp.hc(8, 'cleaner_fee_dated_by_checkout') ->> 'status', 'warn', 'a fee moved by hand off the checkout day: warn');
select is(pg_temp.hc(8, 'cleaner_fee_dated_by_checkout') ->> 'count', '1', 'a fee dated on checkout passes even when cleaned_at is another day: only the moved row counts');
select is((pg_temp.hc(8, 'cleaner_fee_dated_by_checkout') -> 'detail' -> 0 ->> 'expected') || '/' || (pg_temp.hc(8, 'cleaner_fee_dated_by_checkout') -> 'detail' -> 0 ->> 'ledger') || '/' || trim_scale((pg_temp.hc(8, 'cleaner_fee_dated_by_checkout') -> 'detail' -> 0 ->> 'amount')::numeric)::text,
  '2026-11-16/2026-11-14/650', 'the row names the checkout day, the ledger date and the amount');
select is(pg_temp.hc(8, 'cleaner_fee_dated_by_checkout') -> 'detail' -> 0 ->> 'session', 'd8700000-0000-4000-8000-000000000065', 'the row names the session');
select is(pg_temp.fkey(pg_temp.found(8, 'daily'), 'V10:cleaner_fee_dated_by_checkout') ->> 'title', 'Cleaner fee not dated by its checkout day', 'the daily verifier raises it with its plain title');
select pg_temp.fee(9, 63, '2026-11-05 17:30+00', '2026-11-06', 650, 650);   -- no checkout or checkin date: the Manila day of cleaned_at (06 Nov) is used
select is(pg_temp.hc(9, 'cleaner_fee_dated_by_checkout') ->> 'status', 'pass', 'a fee dated by the fallback day (no checkout date): pass');
-- an advance without a cleanfee: ref and a void row are not compared
select pg_temp.tx(9, 64, '2026-11-20', 650, 'Advance', 'cleaner_fee', 'cleanadv:x');
select is(pg_temp.hc(9, 'cleaner_fee_dated_by_checkout') ->> 'status', 'pass', 'an advance (cleanadv: ref) is not compared');
-- newest first: with more than 20 misdated fees the list shows the newest, so a new one is never hidden
select pg_temp.fee(13, 200 + g, ('2026-10-01'::date + g)::timestamptz, ('2026-10-01'::date + g)::date, 650, 650, ('2026-10-02'::date + g)::date) from generate_series(1, 22) g;
select is(pg_temp.hc(13, 'cleaner_fee_dated_by_checkout') -> 'detail' -> 0 ->> 'ledger', '2026-10-23', 'more than 20 misdated fees: the list starts with the newest');

-- 8. cleaner_fees_all_months: a mismatch six months back; the current month belongs to V19
insert into public.acct_settings(property_id, accounting_start) values (pg_temp.pid(10), (date_trunc('month', public.manila_today()::timestamp) - interval '8 months')::date);
insert into public.acct_settings(property_id, accounting_start) values (pg_temp.pid(11), (date_trunc('month', public.manila_today()::timestamp) - interval '8 months')::date);
insert into public.acct_settings(property_id, accounting_start) values (pg_temp.pid(12), (date_trunc('month', public.manila_today()::timestamp) - interval '8 months')::date);
select pg_temp.fee(10, 71, (date_trunc('month', public.manila_today()::timestamp) - interval '6 months' + interval '10 days 12 hours') at time zone 'Asia/Manila',
                   (date_trunc('month', public.manila_today()::timestamp) - interval '6 months' + interval '10 days')::date, 650, 700);   -- ledger 650, report 700, six months back
select pg_temp.fee(11, 72, (date_trunc('month', public.manila_today()::timestamp) - interval '6 months' + interval '10 days 12 hours') at time zone 'Asia/Manila',
                   (date_trunc('month', public.manila_today()::timestamp) - interval '6 months' + interval '10 days')::date, 650, 650);   -- agree
select pg_temp.fee(12, 73, (date_trunc('month', public.manila_today()::timestamp) + interval '1 day 12 hours') at time zone 'Asia/Manila',
                   (date_trunc('month', public.manila_today()::timestamp) + interval '1 day')::date, 650, 700);   -- mismatch in the current month: V19's, not this check's
select is(pg_temp.hc(10, 'cleaner_fees_all_months') ->> 'status', 'warn', 'a month six months back with a fee mismatch: warn');
select is((pg_temp.hc(10, 'cleaner_fees_all_months') -> 'detail' -> 0 ->> 'month') || '/' || (pg_temp.hc(10, 'cleaner_fees_all_months') -> 'detail' -> 0 ->> 'diff'),
  to_char(date_trunc('month', public.manila_today()::timestamp) - interval '6 months', 'YYYY-MM') || '/-50.00', 'it names the month and ledger minus reports');
select is(pg_temp.hc(10, 'cleaner_fees_all_months') ->> 'count', '1', 'and only that month');
select is(pg_temp.hc(11, 'cleaner_fees_all_months') ->> 'status', 'pass', 'a matching old month: pass');
select is(pg_temp.hc(12, 'cleaner_fees_all_months') ->> 'status', 'pass', 'a mismatch in the current month is left to V19: pass here');
select is(pg_temp.hc(12, 'kpi_reconciled') ->> 'status', 'warn', 'and V19 (kpi_reconciled) does warn on it');
select is(pg_temp.fkey(pg_temp.found(10, 'daily'), 'V10:cleaner_fees_all_months') ->> 'title', 'Cleaner fees differ from the reports in an older month', 'the daily verifier raises it with its plain title');

-- 9. the V23 block and the K16 text are gone from the daily verifier
select is((select count(*) from jsonb_array_elements(pg_temp.found(2, 'daily')) e where e ->> 'check_id' = 'V23'), 0::bigint, 'the daily verifier emits no V23 finding');
select ok((select p.prosrc !~ 'V23:meter_chain' and p.prosrc !~ 'K16' from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'run_system_verifier_v1'), 'the verifier body holds neither the V23 block nor the K16 rule');

-- 10. the two new checks are finance only; grants
select is((select count(*) from jsonb_array_elements(public.health_checks_core_v1(pg_temp.pid(10), false) -> 'checks') e
            where e ->> 'check_key' in ('cleaner_fee_dated_by_checkout', 'cleaner_fees_all_months', 'ledger_duplicates')), 0::bigint, 'without finance the two new checks and the duplicates check are withheld');
select ok(not has_function_privilege('anon', 'public.health_checks_core_v1(uuid,boolean)', 'execute') and not has_function_privilege('authenticated', 'public.health_checks_core_v1(uuid,boolean)', 'execute')
          and has_function_privilege('service_role', 'public.health_checks_core_v1(uuid,boolean)', 'execute'), 'the core is service_role only, as live');

select * from finish();
rollback;
