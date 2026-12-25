-- dn-snapshot.sql: read-only. Run in PART B right before the first deploy (B.6) and at the end (B.8). Copy of door-codes-smart/ds-snapshot.sql (the X lines
-- unchanged). N C F B T: prices, card, fees, bookings and money. E: every calendar stay. P: pay requests, role rates, each cleaning report and its fee.
-- K: unit ready and the other stay marks. D: the front door press (its settings, doors, grants, default keys and its database functions). These must all be the same after.
-- X: every door code row: short hash of its id and of its stay, the stay's source and dates, state, kind, set by a person or by the pass, a short hash of its
-- TTLock id (never the id itself), its window, removed reason, held by hand, sent to the guest (yes/no) and whether digits are kept (yes/no). NEVER the digits,
-- not even hashed (four digits are easy to guess back).
-- dn-compare.mjs reads both files: every N to D line the same; every X line of before still there, unchanged or changed only in the ways the lock read
-- allows (it names each); the only new X lines are app-made Airbnb rows or a code not yet sent that took the lock's digits. No names, no codes.
-- Keep the output on the laptop (public repo).
begin transaction isolation level repeatable read read only;
set local timezone to 'Asia/Manila';
set local jit to off;
\pset format unaligned
\pset tuples_only on
\pset pager off
select l from (
select l from (select 'N ' || g::date || ' ' || coalesce(
         (select (x ->> 'nightly_rate')::numeric from jsonb_array_elements(c.card -> 'promotions') x where g::date between (x ->> 'first_night')::date and (x ->> 'last_night')::date order by x ->> 'first_night' limit 1),
         (c.card -> 'auto' ->> to_char(g, 'YYYY-MM-DD'))::numeric,
         (select (u ->> 'base')::numeric from jsonb_array_elements(c.card -> 'upcoming') u where (u ->> 'effective_from')::date <= g::date order by u ->> 'effective_from' desc limit 1),
         (c.card ->> 'base')::numeric)::text || ' added ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'price', '-') || ' ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'source', '-')
  from (select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid id, (now() at time zone 'Asia/Manila')::date today, public.get_rate_card_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid) card) c, generate_series(c.today::timestamp, (c.today + 399)::timestamp, interval '1 day') g) q(l)
union all
select l from (select 'C ' || (public.get_rate_card_v1() - array['auto', 'offers', 'fees'])::text) q(l)
union all
select l from (select 'F deposit ' || (x ->> 'deposit_required') || ' early ' || (x ->> 'early_fee_per_hour') || ' late ' || (x ->> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q) q(l)
union all
select l from (select 'B ' || left(md5(b.id::text), 10) || ' ' || b.checkin_date || ' ' || b.checkout_date || ' ' || b.status || ' total ' || coalesce(b.total_amount::text, '-') || ' down ' || coalesce(b.deposit_amount::text, '-')
       || ' deposit ' || coalesce(b.security_deposit_required::text, '-') || ' v' || coalesce(b.folio_version::text, '-')
       || ' lines ' || (select count(*) || '/' || coalesce(sum(a.amount_delta), 0) from public.booking_adjustments a where a.booking_id = b.id)
       || ' paid ' || (select count(*) || '/' || coalesce(sum(y.amount), 0) from public.booking_payments y where y.booking_id = b.id and y.voided_at is null)
       || ' money ' || md5(coalesce(public._folio_money_v1(b.id)::text, ''))
  from public.booking_inquiries b) q(l)
union all
select l from (select 'T ' || to_char(t.transaction_date, 'YYYY-MM') || ' ' || t.txn_type || ' ' || count(*) || ' ' || sum(t.gross_amount) from public.transactions t group by to_char(t.transaction_date, 'YYYY-MM'), t.txn_type) q(l)
union all
select l from (select 'E ' || left(md5(e.uid), 10) || ' ' || e.checkin_date || ' ' || e.checkout_date || ' ' || e.status || ' in ' || coalesce(e.checkin_time::text, '-') || ' out ' || coalesce(e.checkout_time::text, '-')
       || ' row ' || md5((to_jsonb(e) - 'synced_at' - 'updated_at')::text) from public.calendar_events e) q(l)
union all
select l from (select 'P request ' || left(md5(r.id::text), 10) || ' ' || r.status || ' ' || coalesce(r.total_amount::text, '-') || ' row ' || md5((to_jsonb(r) - 'updated_at')::text) from public.staff_pay_requests r) q(l)
union all
select l from (select 'P rates ' || count(*) || ' ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.staff_role_pay_rates x) q(l)
union all
select l from (select 'P clean ' || left(md5(s.id::text), 10) || ' ' || coalesce(s.cleaning_type, '-') || ' fee ' || coalesce(s.fee_amount::text, '-') || ' paid ' || (s.fee_paid_at is not null)::text || ' row ' || md5(to_jsonb(s)::text) from public.cleaning_sessions s) q(l)
union all
select l from (select 'K marks ' || count(*) || ' ' || md5(coalesce(string_agg(to_jsonb(m)::text, ',' order by to_jsonb(m)::text), '')) from public.staff_stay_marks m) q(l)
union all
select l from (select 'D settings ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.entry_settings x) q(l)
union all
select l from (select 'D points ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.entry_key::text), '')) from public.entry_points x) q(l)
union all
select l from (select 'D grants ' || count(*) || ' ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.entry_grants x) q(l)
union all
select l from (select 'D keys ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.role::text), '')) from public.entry_default_keys x) q(l)
union all
select l from (select 'D functions ' || count(*) || ' ' || md5(coalesce(string_agg(p.oid::regprocedure::text || md5(replace(pg_get_functiondef(p.oid), chr(13), '')) || coalesce(p.proacl::text, '-'), ',' order by p.oid::regprocedure::text), '')) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and p.proname like 'entry\_%') q(l)
union all
select l from (select 'X ' || left(md5(d.id::text), 10) || ' stay ' || left(md5(d.stay_uid), 10)
       || ' src ' || coalesce((select case when e.source = 'direct' or d.stay_uid ~* '^(direct:|cascade-direct-)' then 'direct' else e.source end from public.calendar_events e
                                where e.property_id = d.property_id and e.uid = d.stay_uid order by e.checkin_date desc, e.id limit 1), case when d.stay_uid ~* '^(direct:|cascade-direct-)' then 'direct' else 'none' end)
       || ' dates ' || coalesce((select e.checkin_date || '/' || e.checkout_date from public.calendar_events e where e.property_id = d.property_id and e.uid = d.stay_uid
                                order by e.checkin_date desc, e.id limit 1), '-')
       || ' ' || d.lock_status || ' ' || d.kind || ' by ' || case when d.set_by is null then 'pass' else 'person' end
       || ' pwd ' || coalesce(left(md5(d.ttlock_pwd_id::text), 8), 'none') || ' from ' || to_char(d.valid_from, 'YYYY-MM-DD HH24:MI') || ' to ' || to_char(d.valid_to, 'YYYY-MM-DD HH24:MI')
       || ' removed ' || coalesce(d.removed_reason, '-') || ' held ' || (d.window_hand_key is not null)::text
       || ' sent ' || (d.sent_at is not null)::text || ' digits ' || (d.code is not null)::text from public.door_codes d) q(l)
) s order by l;
rollback;
