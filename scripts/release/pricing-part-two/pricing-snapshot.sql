-- pricing-snapshot.sql: read-only. Run right before and right after pricing_part_two, then compare the two outputs line by line: every line must be the same.
-- It works with and without the change. No names, no contact details: a booking is shown by a short hash of its id. Keep the output on this computer (the repository is public).
begin transaction isolation level repeatable read read only;
set local timezone to 'Asia/Manila';
set local jit to off;
\pset format unaligned
\pset tuples_only on
\pset pager off
-- N: what each of the next 400 nights costs, as the site works it out from the card (own price, else Automatic, else the standard rate of that day), and what an added night costs on the folio
with p as (select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid id, (now() at time zone 'Asia/Manila')::date today), c as materialized (select p.*, public.get_rate_card_v1(p.id) card from p)
select 'N ' || g::date || ' ' || coalesce(
         (select (x ->> 'nightly_rate')::numeric from jsonb_array_elements(c.card -> 'promotions') x where g::date between (x ->> 'first_night')::date and (x ->> 'last_night')::date order by x ->> 'first_night' limit 1),
         (c.card -> 'auto' ->> to_char(g, 'YYYY-MM-DD'))::numeric,
         (select (u ->> 'base')::numeric from jsonb_array_elements(c.card -> 'upcoming') u where (u ->> 'effective_from')::date <= g::date order by u ->> 'effective_from' desc limit 1),
         (c.card ->> 'base')::numeric)::text || ' added ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'price', '-') || ' ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'source', '-')
  from c, generate_series(c.today::timestamp, (c.today + 399)::timestamp, interval '1 day') g order by 1;
-- C: the card without its new keys: standard rate, downpayment share, nights discounts, coming rates, own prices
select 'C ' || (public.get_rate_card_v1() - array['auto', 'offers', 'fees'])::text;
-- F: the fees and the deposit in the settings
select 'F deposit ' || (x ->> 'deposit_required') || ' early ' || (x ->> 'early_fee_per_hour') || ' late ' || (x ->> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q;
-- B: every booking on record: its price, deposit and what its bill and payments add up to
select 'B ' || left(md5(b.id::text), 10) || ' ' || b.checkin_date || ' ' || b.checkout_date || ' ' || b.status || ' total ' || coalesce(b.total_amount::text, '-') || ' down ' || coalesce(b.deposit_amount::text, '-')
       || ' deposit ' || coalesce(b.security_deposit_required::text, '-') || ' v' || coalesce(b.folio_version::text, '-')
       || ' lines ' || (select count(*) || '/' || coalesce(sum(a.amount_delta), 0) from public.booking_adjustments a where a.booking_id = b.id)
       || ' paid ' || (select count(*) || '/' || coalesce(sum(y.amount), 0) from public.booking_payments y where y.booking_id = b.id and y.voided_at is null)
       || ' money ' || md5(coalesce(public._folio_money_v1(b.id)::text, ''))
  from public.booking_inquiries b order by 1;
-- T: the income and refund rows, per month
select 'T ' || to_char(t.transaction_date, 'YYYY-MM') || ' ' || t.txn_type || ' ' || count(*) || ' ' || sum(t.gross_amount) from public.transactions t group by to_char(t.transaction_date, 'YYYY-MM'), t.txn_type order by 1;
rollback;
