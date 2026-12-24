-- pricing_rehearsal.sql: for the rehearsal on a restored copy of the live database ONLY (migration-rehearsal-on-host.sh runs it after the two migrations). It never runs on the live database.
-- On the real records: what the change starts with, then the undo, then the change again, and every night's price and every booking's money compared between the three. All in one transaction that is thrown away.
begin;
set local timezone to 'Asia/Manila';
set local jit to off;
select plan(18);
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok((select count(*) from public.pricing_settings) = 0 and (select count(*) from public.guest_offers) = 0 and (select count(*) from public.booking_discounts) = 0, 'no setting saved, no promotion, no discount on any booking') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok(v ->> 'mode' = 'suggest' and public.get_rate_card_v1() -> 'auto' = '{}'::jsonb, 'Automatic is not on, and no night has an automatic price') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok(not (v #>> '{weekend,on}')::boolean and not (v #>> '{holiday,on}')::boolean and not (v #>> '{soon,on}')::boolean and not (v #>> '{beside,on}')::boolean, 'every raise and cut starts off') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok(v -> 'auto_tiers' = '["vip"]'::jsonb and v #> '{tiers,vip}' = '{"on": true, "pct": 5}'::jsonb and (v ->> 'tier_max')::numeric = 5, 'only VIP applies by itself, at 5%, and 5% is the most') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok(v #> '{tiers,regular}' = '{"on": true, "pct": 3}'::jsonb and not v -> 'auto_tiers' ? 'regular' and not (v #>> '{tiers,returning,on}')::boolean, 'Regular is 3% and waits for a yes; Returning has none') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok(public.get_rate_card_v1() -> 'offers' = '[]'::jsonb, 'the site is told of no promotion') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok(public.get_rate_card_v1() -> 'fees' = (select jsonb_build_object('deposit', x -> 'deposit_required', 'early', x -> 'early_fee_per_hour', 'late', x -> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q), 'the fees on the card are the ones in the settings') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok((select count(*) from public.airbnb_month_reports) = 0 and (select count(*) from public.price_advisor_settings) = 0, 'no earnings figures loaded, no Advisor figure typed') from s;
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v) select ok(not exists (select 1 from public.booking_lifecycle_events e where e.event_type in ('pricing_settings_saved', 'guest_offer_saved', 'booking_discount_decided')), 'the change wrote no history line') from s;
create temp table _with (l text);
insert into _with with p as (select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid id, (now() at time zone 'Asia/Manila')::date today), c as materialized (select p.*, public.get_rate_card_v1(p.id) card from p)
select 'N ' || g::date || ' ' || coalesce(
         (select (x ->> 'nightly_rate')::numeric from jsonb_array_elements(c.card -> 'promotions') x where g::date between (x ->> 'first_night')::date and (x ->> 'last_night')::date order by x ->> 'first_night' limit 1),
         (c.card -> 'auto' ->> to_char(g, 'YYYY-MM-DD'))::numeric,
         (select (u ->> 'base')::numeric from jsonb_array_elements(c.card -> 'upcoming') u where (u ->> 'effective_from')::date <= g::date order by u ->> 'effective_from' desc limit 1),
         (c.card ->> 'base')::numeric)::text || ' added ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'price', '-') || ' ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'source', '-')
  from c, generate_series(c.today::timestamp, (c.today + 399)::timestamp, interval '1 day') g;
insert into _with select 'C ' || (public.get_rate_card_v1() - array['auto', 'offers', 'fees'])::text;
insert into _with select 'F deposit ' || (x ->> 'deposit_required') || ' early ' || (x ->> 'early_fee_per_hour') || ' late ' || (x ->> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q;
insert into _with select 'B ' || left(md5(b.id::text), 10) || ' ' || b.checkin_date || ' ' || b.checkout_date || ' ' || b.status || ' total ' || coalesce(b.total_amount::text, '-') || ' down ' || coalesce(b.deposit_amount::text, '-')
       || ' deposit ' || coalesce(b.security_deposit_required::text, '-') || ' v' || coalesce(b.folio_version::text, '-')
       || ' lines ' || (select count(*) || '/' || coalesce(sum(a.amount_delta), 0) from public.booking_adjustments a where a.booking_id = b.id)
       || ' paid ' || (select count(*) || '/' || coalesce(sum(y.amount), 0) from public.booking_payments y where y.booking_id = b.id and y.voided_at is null)
       || ' money ' || md5(coalesce(public._folio_money_v1(b.id)::text, ''))
  from public.booking_inquiries b;
insert into _with select 'T ' || to_char(t.transaction_date, 'YYYY-MM') || ' ' || t.txn_type || ' ' || count(*) || ' ' || sum(t.gross_amount) from public.transactions t group by to_char(t.transaction_date, 'YYYY-MM'), t.txn_type;
select ok((select count(*) from _with where l like 'N %') = 400 and (select count(*) from _with where l like 'B %') = (select count(*) from public.booking_inquiries), '400 nights and every booking are in the comparison');
-- the undo, word for word
-- Rollback of 20270205000000_pricing_part_two.sql: the card and the added-night price as they were, and the new functions gone. Any time.
-- Discounts already taken off a booking stay: they are ordinary folio lines, and what is still owed back shows on the booking itself. The three tables go only while they are empty;
-- with records in them they stay, closed to everyone, and a later re-apply picks them up again. The history's longer event list stays too (rows may use it).
-- Put the site, the edge functions and the Staff app back first (they ask for the functions this removes).
drop trigger if exists booking_discounts_follow on public.booking_inquiries;
drop trigger if exists booking_discount_push on public.booking_discounts;
CREATE OR REPLACE FUNCTION public.get_rate_card_v1(p_property_id uuid DEFAULT '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with today as (select (now() at time zone 'Asia/Manila')::date d),
  v as (
    select r.* from public.booking_rate_policy_versions r, today
    where r.property_id = p_property_id and r.effective_from <= today.d and (r.effective_to is null or r.effective_to >= today.d)
    order by r.effective_from desc limit 1
  )
  select jsonb_build_object(
    'base', v.nightly_rate,
    'currency', v.currency,
    'deposit_pct', coalesce((v.terms ->> 'deposit_pct')::numeric, 50),
    'tiers', coalesce(v.terms -> 'tiers', '[]'::jsonb),
    'version_id', v.id,
    'effective_from', v.effective_from,
    'upcoming', coalesce((
      select jsonb_agg(jsonb_build_object('effective_from', u.effective_from, 'base', u.nightly_rate,
        'deposit_pct', coalesce((u.terms ->> 'deposit_pct')::numeric, 50), 'tiers', coalesce(u.terms -> 'tiers', '[]'::jsonb), 'version_id', u.id)
        order by u.effective_from)
      from public.booking_rate_policy_versions u, today
      where u.property_id = p_property_id and u.effective_from > today.d), '[]'::jsonb),
    'promotions', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.name, 'first_night', p.first_night, 'last_night', p.last_night, 'nightly_rate', p.nightly_rate) order by p.first_night)
      from public.rate_promotions p, today
      where p.property_id = p_property_id and p.active and p.last_night >= today.d), '[]'::jsonb))
  from v;
$function$
;
CREATE OR REPLACE FUNCTION public._folio_night_price_v1(p_property_id uuid, p_night date)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(
    (select jsonb_build_object('night', p_night, 'price', public._folio_floor_v1(r.nightly_rate), 'source', 'promo')
       from public.rate_promotions r where r.active and p_night between r.first_night and r.last_night order by r.nightly_rate limit 1),
    (select jsonb_build_object('night', p_night, 'price', public._folio_floor_v1(v.nightly_rate), 'source', 'rate_card')
       from public.booking_rate_policy_versions v
      where v.property_id = p_property_id and v.effective_from <= (now() at time zone 'Asia/Manila')::date
        and (v.effective_to is null or v.effective_to >= (now() at time zone 'Asia/Manila')::date)
      order by v.effective_from desc limit 1),
    jsonb_build_object('night', p_night, 'price', null, 'source', 'rate_card'));
$function$
;
drop function if exists public.pricing_review_save_v1(jsonb, uuid), public.pricing_review_v1(uuid), public._pricing_review_v1(uuid), public.pricing_desk_v1(uuid), public.booking_discounts_v1(uuid), public.booking_discount_decide_v1(uuid, text, numeric), public.booking_discount_sent_v1(uuid), public.booking_discount_upfront_v1(uuid, text),
  public.guest_offer_save_v1(jsonb, uuid), public.guest_offer_switch_v1(uuid, boolean), public.pricing_settings_save_v1(jsonb, text, uuid), public.fn_booking_discounts(), public.fn_booking_discount_push(),
  public._booking_discounts_refresh_v1(uuid), public._booking_discounts_refresh_open_v1(uuid), public._booking_discount_apply_v1(uuid), public._pricing_costs_v1(uuid), public._pricing_extras_v1(uuid, date, date, text), public._pricing_stay_nights_v1(uuid, date, date),
  public.pricing_auto_nights_v1(uuid, date, date, boolean), public._pricing_holiday_v1(jsonb, date), public._pricing_easter_v1(int), public._pricing_settings_v1(uuid), public._pricing_num_v1(jsonb, numeric, numeric);
do $$
begin
  if not exists (select 1 from public.booking_discounts) and not exists (select 1 from public.guest_offers) and not exists (select 1 from public.pricing_settings) then
    drop table public.booking_discounts, public.guest_offers, public.pricing_settings;
  end if;
end $$;

-- Compensating rollback for advisor_evidence_20270204. price_advisor_inputs_v1 goes back to its body before the release; the two new functions go.
-- The two tables stay when they hold rows (Airbnb's monthly totals, the shared settings): nothing reads them once the functions are gone, and a re-apply finds them again.
-- Roll the Staff app back first: a newer app falls back to its old Advisor when price_advisor_evidence_v1 is missing.
-- Run 20270205_pricing_part_two.sql first when it was applied: its functions read advisor_costs_v1, which goes here.

create or replace function public.price_advisor_inputs_v1(p_property_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := public.manila_today();
  v_from date; v_to date; v_hist date; v_start date;
  v_win_end date; v_win_start date; v_first_exp date; v_exp_months int;
  v_months jsonb; v_cats jsonb; v_fee jsonb;
begin
  perform public.admin_require('read_finance', p_property_id);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception using errcode = '22023', message = 'p_from and p_to must be dates with p_to on or after p_from';
  end if;
  v_from := date_trunc('month', p_from)::date;
  v_to := date_trunc('month', p_to)::date;
  if v_to > (v_from + interval '11 months')::date then
    raise exception using errcode = '22023', message = 'at most 12 months at a time';
  end if;

  -- First night on record: nothing before it is known, so it is not capacity.
  select min(d) into v_hist from (
    select min(checkin_date) d from public.airbnb_reservations where property_id = p_property_id and status in ('completed', 'confirmed')
    union all select min(checkin_date) from public.booking_inquiries where property_id = p_property_id and status = 'confirmed'
    union all select min(checkin_date) from public.calendar_events where property_id = p_property_id and status = 'confirmed'
  ) h;
  select accounting_start into v_start from public.acct_settings where property_id = p_property_id;

  with m as (
    select g::date as ms, (g + interval '1 month')::date as me, (g - interval '1 year')::date as ls, (g - interval '1 year' + interval '1 month')::date as le
    from generate_series(v_from::timestamp, v_to::timestamp, interval '1 month') g
  ),
  src as (
    select checkin_date ci, checkout_date co, 'airbnb'::text ch from public.airbnb_reservations
      where property_id = p_property_id and status in ('completed', 'confirmed')
    union all select checkin_date, checkout_date, 'direct' from public.booking_inquiries
      where property_id = p_property_id and status = 'confirmed'
    union all select checkin_date, checkout_date, case when source = 'airbnb' then 'airbnb' else 'direct' end from public.calendar_events
      where property_id = p_property_id and status = 'confirmed'
  ),
  nights as (
    select d::date as night, bool_or(s.ch = 'airbnb') as is_airbnb
    from src s, generate_series(s.ci::timestamp, (s.co - 1)::timestamp, interval '1 day') d
    where s.co > s.ci group by 1
  ),
  held as (
    select distinct d::date as night
    from public.calendar_events e, generate_series(e.checkin_date::timestamp, (e.checkout_date - 1)::timestamp, interval '1 day') d
    where e.property_id = p_property_id and e.status = 'blocked' and e.checkout_date > e.checkin_date
      and e.block_reason in ('brownout', 'maintenance', 'owner_use') and e.block_reason_source in ('auto', 'staff')
  ),
  held_free as (select h.night from held h where not exists (select 1 from nights n where n.night = h.night)),
  pay as (
    select d::date as night, r.host_payout / (r.checkout_date - r.checkin_date) as per_night
    from public.airbnb_reservations r, generate_series(r.checkin_date::timestamp, (r.checkout_date - 1)::timestamp, interval '1 day') d
    where r.property_id = p_property_id and r.status in ('completed', 'confirmed') and r.host_payout is not null and r.checkout_date > r.checkin_date
  ),
  cov as (select m.*, case when v_hist is null then 0 else greatest(0, least(m.le, v_today) - greatest(m.ls, v_hist)) end as covered from m)
  select coalesce(jsonb_agg(jsonb_build_object(
    'month', c.ms,
    'days', c.me - c.ms,
    'held_nights', (select count(*) from held_free f where f.night >= c.ms and f.night < c.me),
    'ly_month', c.ls,
    'ly_days_covered', c.covered,
    'ly_airbnb_nights', case when c.covered = 0 then null else (select count(*) from nights n where n.is_airbnb and n.night >= greatest(c.ls, v_hist) and n.night < least(c.le, v_today)) end,
    'ly_direct_nights', case when c.covered = 0 then null else (select count(*) from nights n where not n.is_airbnb and n.night >= greatest(c.ls, v_hist) and n.night < least(c.le, v_today)) end,
    'ly_held_nights', case when c.covered = 0 then null else (select count(*) from held_free f where f.night >= greatest(c.ls, v_hist) and f.night < least(c.le, v_today)) end,
    'ly_stays', (select count(*) from public.airbnb_reservations r where r.property_id = p_property_id and r.status in ('completed', 'confirmed') and r.checkin_date < c.le and r.checkout_date > c.ls)
              + (select count(*) from public.booking_inquiries b where b.property_id = p_property_id and b.status = 'confirmed' and b.checkin_date < c.le and b.checkout_date > c.ls)
              + (select count(*) from public.calendar_events e where e.property_id = p_property_id and e.status = 'confirmed' and e.source <> 'airbnb' and e.checkin_date < c.le and e.checkout_date > c.ls
                   and not exists (select 1 from public.booking_inquiries b where b.property_id = p_property_id and b.status = 'confirmed' and b.checkin_date = e.checkin_date and b.checkout_date = e.checkout_date)),
    'ly_payout_total', (select sum(p.per_night) from pay p where p.night >= c.ls and p.night < c.le),
    'ly_paid_nights', (select count(*) from pay p where p.night >= c.ls and p.night < c.le)
  ) order by c.ms), '[]'::jsonb) into v_months from cov c;

  v_win_end := least(v_from, date_trunc('month', v_today)::date);
  v_win_start := (v_win_end - interval '12 months')::date;
  select min(transaction_date) into v_first_exp from public.transactions
    where property_id = p_property_id and txn_type = 'expense' and status <> 'void' and transaction_date >= v_win_start and transaction_date < v_win_end;
  if v_first_exp is not null then
    v_exp_months := greatest(1, (extract(year from v_win_end)::int - extract(year from v_first_exp)::int) * 12 + extract(month from v_win_end)::int - extract(month from v_first_exp)::int);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'total', total, 'rows', n, 'estimate_total', est) order by category), '[]'::jsonb) into v_cats from (
    select t.category, sum(t.gross_amount) as total, count(*) as n,
           coalesce(sum(t.gross_amount) filter (where v_start is null or t.transaction_date < v_start), 0) as est
    from public.transactions t
    where t.property_id = p_property_id and t.txn_type = 'expense' and t.status <> 'void' and t.transaction_date >= v_win_start and t.transaction_date < v_win_end
    group by t.category
  ) x;

  -- The share of the gross Airbnb kept as its fee, over stays that have both figures.
  select jsonb_build_object('rate', case when sum(r.host_payout + r.host_service_fee) > 0 then sum(r.host_service_fee) / sum(r.host_payout + r.host_service_fee) end, 'stays', count(*)) into v_fee
  from public.airbnb_reservations r
  where r.property_id = p_property_id and r.status in ('completed', 'confirmed') and r.host_payout is not null and r.host_service_fee is not null
    and r.checkin_date >= v_win_start and r.checkin_date < v_win_end;

  return jsonb_build_object(
    'from', v_from, 'to', v_to, 'today', v_today, 'history_start', v_hist, 'accounting_start', v_start,
    'months', v_months,
    'expenses', jsonb_build_object('window_start', v_win_start, 'window_end', v_win_end, 'months_covered', v_exp_months, 'categories', v_cats),
    'airbnb_fee', v_fee);
end;
$$;

drop function if exists public.price_advisor_evidence_v1(uuid);
drop function if exists public.price_advisor_settings_save_v1(uuid, jsonb);
drop function if exists public.advisor_costs_v1(uuid);
drop function if exists public.advisor_stays_v1(uuid);
do $$ begin
  if to_regclass('public.airbnb_month_reports') is not null and not exists (select 1 from public.airbnb_month_reports) then drop table public.airbnb_month_reports; end if;
  if to_regclass('public.price_advisor_settings') is not null and not exists (select 1 from public.price_advisor_settings) then drop table public.price_advisor_settings; end if;
end $$;


create temp table _without (l text);
insert into _without with p as (select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid id, (now() at time zone 'Asia/Manila')::date today), c as materialized (select p.*, public.get_rate_card_v1(p.id) card from p)
select 'N ' || g::date || ' ' || coalesce(
         (select (x ->> 'nightly_rate')::numeric from jsonb_array_elements(c.card -> 'promotions') x where g::date between (x ->> 'first_night')::date and (x ->> 'last_night')::date order by x ->> 'first_night' limit 1),
         (c.card -> 'auto' ->> to_char(g, 'YYYY-MM-DD'))::numeric,
         (select (u ->> 'base')::numeric from jsonb_array_elements(c.card -> 'upcoming') u where (u ->> 'effective_from')::date <= g::date order by u ->> 'effective_from' desc limit 1),
         (c.card ->> 'base')::numeric)::text || ' added ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'price', '-') || ' ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'source', '-')
  from c, generate_series(c.today::timestamp, (c.today + 399)::timestamp, interval '1 day') g;
insert into _without select 'C ' || (public.get_rate_card_v1() - array['auto', 'offers', 'fees'])::text;
insert into _without select 'F deposit ' || (x ->> 'deposit_required') || ' early ' || (x ->> 'early_fee_per_hour') || ' late ' || (x ->> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q;
insert into _without select 'B ' || left(md5(b.id::text), 10) || ' ' || b.checkin_date || ' ' || b.checkout_date || ' ' || b.status || ' total ' || coalesce(b.total_amount::text, '-') || ' down ' || coalesce(b.deposit_amount::text, '-')
       || ' deposit ' || coalesce(b.security_deposit_required::text, '-') || ' v' || coalesce(b.folio_version::text, '-')
       || ' lines ' || (select count(*) || '/' || coalesce(sum(a.amount_delta), 0) from public.booking_adjustments a where a.booking_id = b.id)
       || ' paid ' || (select count(*) || '/' || coalesce(sum(y.amount), 0) from public.booking_payments y where y.booking_id = b.id and y.voided_at is null)
       || ' money ' || md5(coalesce(public._folio_money_v1(b.id)::text, ''))
  from public.booking_inquiries b;
insert into _without select 'T ' || to_char(t.transaction_date, 'YYYY-MM') || ' ' || t.txn_type || ' ' || count(*) || ' ' || sum(t.gross_amount) from public.transactions t group by to_char(t.transaction_date, 'YYYY-MM'), t.txn_type;
select is((select string_agg(l, chr(10) order by l) from (select l from _with except all select l from _without) q), null, 'nothing costs more or less with the change than without it');
select is((select string_agg(l, chr(10) order by l) from (select l from _without except all select l from _with) q), null, 'and nothing is missing');
select is((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.get_rate_card_v1(uuid)'::regprocedure), 'fc03264c76741f0abcb107400f7e7e39', 'the undo puts the rate card back');
select is((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public._folio_night_price_v1(uuid,date)'::regprocedure), '11eee3f63a22e421f6f7b1dabbd8df4e', 'the undo puts the added night back');
select is((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.price_advisor_inputs_v1(uuid,date,date)'::regprocedure), 'd37cc091e44d46aae28dcc4da1d1c077', 'the undo puts the Advisor figures back');
select is((select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace and proname ~ '^(_?pricing_|_?booking_discount|guest_offer|fn_booking_discount|advisor_|price_advisor_evidence|price_advisor_settings)')
        + (select count(*)::int from pg_class where relnamespace = 'public'::regnamespace and relname in ('pricing_settings', 'guest_offers', 'booking_discounts', 'airbnb_month_reports', 'price_advisor_settings')), 0, 'the undo leaves no new function and no new table');
-- and it can be applied again
-- advisor_evidence_20270204: what the price Advisor works from (owner, 24 Dec 2026: "how would the advisor sound advise if it does not any solid reference or data to base on").
-- It only adds, except that price_advisor_inputs_v1 is replaced (same signature, same keys) with its known faults fixed. The Pricing part two release carries this file in its own release.
--
--   advisor_stays_v1            internal: every stay once, as slept. Airbnb and direct; a direct stay's mirror row counts as direct; a stay cancelled after check-in keeps the nights slept.
--   price_advisor_inputs_v1     uses it. Expenses: confirmed only, without the rows Airbnb itself deducted (they are in the payout already).
--   airbnb_month_reports        Airbnb's own monthly totals, one row a month, loaded privately from the owner's earnings reports. NO FIGURE OF THE OWNER IS IN THIS FILE: the repository is public.
--   price_advisor_settings      the figures someone typed for the Advisor (what to keep, fixed costs, supplies), shared by every phone. Limits and price rules live in pricing_settings (20270205), which Automatic reads.
--   advisor_costs_v1            internal: what a stay costs, one figure for the Advisor and the loss warnings.
--   price_advisor_evidence_v1   read_finance: the stays (no names, no codes), closed nights, what a stay costs, Airbnb's months beside the app's payouts, and the server's own totals for the app to check its sums against.
--   price_advisor_settings_save_v1  whoever may publish rates.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270204_advisor_evidence.sql

-- Guard (55000, nothing changes): price_advisor_inputs_v1 must be the known live body or this release's.
do $guard$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.price_advisor_inputs_v1(uuid,date,date)');
  if v_md5 is null or v_md5 not in ('d37cc091e44d46aae28dcc4da1d1c077', '6e033955119cc7bc1b814019ab62551c') then
    raise exception 'advisor evidence: price_advisor_inputs_v1 is not a known body (md5 %): re-cut it from the live body', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
end $guard$;

create table if not exists public.airbnb_month_reports (
  property_id uuid not null references public.properties(id),
  month       date not null check (month = date_trunc('month', month)::date),
  gross       numeric(12,2) not null check (gross >= 0),
  taken_back  numeric(12,2) not null default 0 check (taken_back >= 0),
  fee         numeric(12,2) not null check (fee >= 0),
  tax         numeric(12,2) not null default 0 check (tax >= 0),
  paid        numeric(12,2) not null,
  nights      integer not null check (nights >= 0),
  loaded_at   timestamptz not null default now(),
  primary key (property_id, month),
  constraint airbnb_month_reports_adds_up check (gross - taken_back - fee - tax = paid) -- a mistyped figure is refused
);
create table if not exists public.price_advisor_settings (
  property_id uuid primary key references public.properties(id),
  settings    jsonb not null check (jsonb_typeof(settings) = 'object' and pg_column_size(settings) < 8192),
  review      jsonb not null default '{}', -- the answers to the monthly review (pricing_review_v1, 20270205); never overwritten by a phone that saves its figures
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);
alter table public.airbnb_month_reports enable row level security;
alter table public.price_advisor_settings enable row level security;
revoke all on public.airbnb_month_reports, public.price_advisor_settings from public, anon, authenticated, service_role;

create or replace function public.advisor_stays_v1(p_property_id uuid)
returns table(ci date, co date, ch text, booked date, paid numeric, cut boolean)
language sql stable set search_path = '' as $$
  select r.checkin_date, r.checkout_date, 'airbnb',
         coalesce((select min(t.booking_date) from public.airbnb_transactions t where t.property_id = r.property_id and t.row_type = 'reservation' and t.confirmation_code = r.confirmation_code),
                  (r.created_at at time zone 'Asia/Manila')::date),
         -- a finished stay is worth what was paid for it; long stays are paid in parts, so they keep the booked payout
         case when r.status = 'completed' and r.payout_amount > 0 and r.checkout_date - r.checkin_date < 28 then r.payout_amount else r.host_payout end, false
    from public.airbnb_reservations r
   where r.property_id = p_property_id and r.source = 'airbnb' and r.status in ('completed', 'confirmed') and r.checkout_date > r.checkin_date
  union all
  -- cancelled after check-in: the nights slept count as sold, and what was paid says nothing about a price
  select r.checkin_date, least(r.checkout_date, (r.cancelled_at at time zone 'Asia/Manila')::date), 'airbnb', (r.created_at at time zone 'Asia/Manila')::date, null, true
    from public.airbnb_reservations r
   where r.property_id = p_property_id and r.source = 'airbnb' and r.status = 'cancelled' and (r.cancelled_at at time zone 'Asia/Manila')::date > r.checkin_date and r.checkout_date > r.checkin_date
  union all
  select b.checkin_date, b.checkout_date, 'direct', (b.submitted_at at time zone 'Asia/Manila')::date, b.total_amount, false
    from public.booking_inquiries b
   where b.property_id = p_property_id and b.status = 'confirmed' and b.checkout_date > b.checkin_date
$$;
revoke all on function public.advisor_stays_v1(uuid) from public, anon, authenticated, service_role;

create or replace function public.price_advisor_inputs_v1(p_property_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := public.manila_today();
  v_from date; v_to date; v_hist date; v_start date;
  v_win_end date; v_win_start date; v_first_exp date; v_exp_months int;
  v_months jsonb; v_cats jsonb; v_fee jsonb;
begin
  perform public.admin_require('read_finance', p_property_id);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception using errcode = '22023', message = 'p_from and p_to must be dates with p_to on or after p_from';
  end if;
  v_from := date_trunc('month', p_from)::date;
  v_to := date_trunc('month', p_to)::date;
  if v_to > (v_from + interval '11 months')::date then
    raise exception using errcode = '22023', message = 'at most 12 months at a time';
  end if;

  -- First night on record: nothing before it is known, so it is not capacity.
  select min(d) into v_hist from (
    select min(checkin_date) d from public.airbnb_reservations where property_id = p_property_id and status in ('completed', 'confirmed')
    union all select min(checkin_date) from public.booking_inquiries where property_id = p_property_id and status = 'confirmed'
    union all select min(checkin_date) from public.calendar_events where property_id = p_property_id and status = 'confirmed'
  ) h;
  select accounting_start into v_start from public.acct_settings where property_id = p_property_id;

  with m as (
    select g::date as ms, (g + interval '1 month')::date as me, (g - interval '1 year')::date as ls, (g - interval '1 year' + interval '1 month')::date as le
    from generate_series(v_from::timestamp, v_to::timestamp, interval '1 month') g
  ),
  src as (
    select s.ci, s.co, s.ch from public.advisor_stays_v1(p_property_id) s -- a direct stay's mirror row in airbnb_reservations is direct, and a stay cancelled after its first night keeps the nights slept
    union all select checkin_date, checkout_date, case when source = 'airbnb' then 'airbnb' else 'direct' end from public.calendar_events
      where property_id = p_property_id and status = 'confirmed'
  ),
  nights as (
    select d::date as night, bool_or(s.ch = 'airbnb') as is_airbnb
    from src s, generate_series(s.ci::timestamp, (s.co - 1)::timestamp, interval '1 day') d
    where s.co > s.ci group by 1
  ),
  held as (
    select distinct d::date as night
    from public.calendar_events e, generate_series(e.checkin_date::timestamp, (e.checkout_date - 1)::timestamp, interval '1 day') d
    where e.property_id = p_property_id and e.status = 'blocked' and e.checkout_date > e.checkin_date
      and e.block_reason in ('brownout', 'maintenance', 'owner_use') and e.block_reason_source in ('auto', 'staff')
  ),
  held_free as (select h.night from held h where not exists (select 1 from nights n where n.night = h.night)),
  pay as (
    select d::date as night, s.paid / (s.co - s.ci) as per_night -- what was really paid, once it is
    from public.advisor_stays_v1(p_property_id) s, generate_series(s.ci::timestamp, (s.co - 1)::timestamp, interval '1 day') d
    where s.ch = 'airbnb' and s.paid is not null
  ),
  cov as (select m.*, case when v_hist is null then 0 else greatest(0, least(m.le, v_today) - greatest(m.ls, v_hist)) end as covered from m)
  select coalesce(jsonb_agg(jsonb_build_object(
    'month', c.ms,
    'days', c.me - c.ms,
    'held_nights', (select count(*) from held_free f where f.night >= c.ms and f.night < c.me),
    'ly_month', c.ls,
    'ly_days_covered', c.covered,
    'ly_airbnb_nights', case when c.covered = 0 then null else (select count(*) from nights n where n.is_airbnb and n.night >= greatest(c.ls, v_hist) and n.night < least(c.le, v_today)) end,
    'ly_direct_nights', case when c.covered = 0 then null else (select count(*) from nights n where not n.is_airbnb and n.night >= greatest(c.ls, v_hist) and n.night < least(c.le, v_today)) end,
    'ly_held_nights', case when c.covered = 0 then null else (select count(*) from held_free f where f.night >= greatest(c.ls, v_hist) and f.night < least(c.le, v_today)) end,
    'ly_stays', (select count(*) from public.advisor_stays_v1(p_property_id) s where s.ci < c.le and s.co > c.ls)
              + (select count(*) from public.calendar_events e where e.property_id = p_property_id and e.status = 'confirmed' and e.source <> 'airbnb' and e.checkin_date < c.le and e.checkout_date > c.ls
                   and not exists (select 1 from public.advisor_stays_v1(p_property_id) s where s.ci = e.checkin_date and s.co = e.checkout_date)),
    'ly_payout_total', (select sum(p.per_night) from pay p where p.night >= c.ls and p.night < c.le),
    'ly_paid_nights', (select count(*) from pay p where p.night >= c.ls and p.night < c.le)
  ) order by c.ms), '[]'::jsonb) into v_months from cov c;

  v_win_end := least(v_from, date_trunc('month', v_today)::date);
  -- the last three full months, never earlier than the books: before them most costs were not written down, and a yearly average of those months is far too low. The KPI tab counts the same way.
  v_win_start := greatest((v_win_end - interval '3 months')::date, least(coalesce(date_trunc('month', v_start)::date, '-infinity'::date), (v_win_end - interval '1 month')::date));
  select min(transaction_date) into v_first_exp from public.transactions
    where property_id = p_property_id and txn_type = 'expense' and status = 'confirmed' and source <> 'airbnb' and transaction_date >= v_win_start and transaction_date < v_win_end;
  if v_first_exp is not null then
    v_exp_months := greatest(1, (extract(year from v_win_end)::int - extract(year from v_first_exp)::int) * 12 + extract(month from v_win_end)::int - extract(month from v_first_exp)::int);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'total', total, 'rows', n, 'estimate_total', est, 'months', mon) order by category), '[]'::jsonb) into v_cats from (
    select t.category, sum(t.gross_amount) as total, count(*) as n, count(distinct date_trunc('month', t.transaction_date)) as mon, -- in how many of the months: a bill in one of three is probably missing in two
           coalesce(sum(t.gross_amount) filter (where v_start is null or t.transaction_date < v_start), 0) as est
    from public.transactions t
    where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.source <> 'airbnb' and t.transaction_date >= v_win_start and t.transaction_date < v_win_end
    group by t.category
  ) x;

  -- The share of the gross Airbnb kept as its fee, over a year of stays that have both figures.
  select jsonb_build_object('rate', case when sum(r.host_payout + r.host_service_fee) > 0 then sum(r.host_service_fee) / sum(r.host_payout + r.host_service_fee) end, 'stays', count(*)) into v_fee
  from public.airbnb_reservations r
  where r.property_id = p_property_id and r.status in ('completed', 'confirmed') and r.host_payout is not null and r.host_service_fee is not null
    and r.checkin_date >= (v_win_end - interval '12 months')::date and r.checkin_date < v_win_end;

  return jsonb_build_object(
    'from', v_from, 'to', v_to, 'today', v_today, 'history_start', v_hist, 'accounting_start', v_start,
    'months', v_months,
    'expenses', jsonb_build_object('window_start', v_win_start, 'window_end', v_win_end, 'months_covered', v_exp_months, 'categories', v_cats),
    'airbnb_fee', v_fee);
end;
$$;

-- What a stay costs: cleaning and transport at today's rate, supplies from the stock list (what one booking uses at the last price), power from the meter over the last 90 days.
-- One figure for the whole app: the Advisor and every loss warning (_pricing_costs_v1) read it here.
create or replace function public.advisor_costs_v1(p_property_id uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
declare v_today date := public.manila_today(); v_rate record; v_sup record; v_a date; v_b date; v_kwh numeric; v_sold integer; v_php numeric; v_own text;
begin
  select s.settings ->> 'clean' into v_own from public.price_advisor_settings s where s.property_id = p_property_id; -- cleaning and transport as the owner accepted it in the monthly review; the pay rate itself is not touched
  select c.regular_rate clean, c.transport_rate transport into v_rate from public.cleaner_rate_schedule c
   where c.property_id = p_property_id and c.effective_from <= v_today order by c.effective_from desc limit 1;
  select round(sum(i.consumption_per_booking * i.unit_cost), 2) php, count(*) filter (where i.unit_cost is null) unpriced into v_sup from public.inventory_items i
   where i.property_id = p_property_id and i.is_active and i.is_consumable and not coalesce(i.is_optional, false) and i.consumption_per_booking > 0;
  select sum(u.kwh), min(u.d), max(u.d) into v_kwh, v_a, v_b from public.utility_daily_use_v1(p_property_id, v_today - 90, v_today - 1) u;
  select count(distinct d::date) into v_sold from public.advisor_stays_v1(p_property_id) s, generate_series(s.ci::timestamp, (s.co - 1)::timestamp, interval '1 day') d where d::date >= v_a and d::date <= v_b;
  select u.php_per_kwh into v_php from public.utility_rates u where u.effective_from <= v_today order by u.effective_from desc, u.created_at desc limit 1;
  if v_own ~ '^[0-9]{1,6}([.][0-9]+)?$' then v_rate.clean := v_own::numeric; v_rate.transport := 0; else v_own := null; end if;
  return jsonb_build_object('clean', v_rate.clean, 'transport', v_rate.transport, 'clean_own', v_own is not null, 'supplies', v_sup.php, 'supplies_unpriced', v_sup.unpriced,
    -- Airbnb's fee as it is now: the last 5 stays that show both figures, so a change shows within weeks
    'fee', (select round(sum(x.host_service_fee) / nullif(sum(x.host_payout + x.host_service_fee), 0), 5) from (select r.host_service_fee, r.host_payout from public.airbnb_reservations r
              where r.property_id = p_property_id and r.source = 'airbnb' and r.status in ('completed', 'confirmed') and r.host_payout > 0 and r.host_service_fee > 0 order by r.checkin_date desc limit 5) x),
    'power_night', case when v_sold >= 20 then round(v_kwh * v_php / v_sold, 2) end, 'power_from', v_a, 'power_to', v_b);
end;
$$;
revoke all on function public.advisor_costs_v1(uuid) from public, anon, authenticated, service_role;

create or replace function public.price_advisor_evidence_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := public.manila_today();
  v_hist date; v_stays jsonb; v_held jsonb; v_maybe jsonb; v_check jsonb; v_months jsonb;
begin
  perform public.admin_require('read_finance', p_property_id);
  select min(s.ci) into v_hist from public.advisor_stays_v1(p_property_id) s;

  select coalesce(jsonb_agg(jsonb_build_object('a', s.ci, 'b', s.co, 'ch', s.ch, 'on', s.booked, 'paid', s.paid, 'cut', s.cut) order by s.ci, s.co), '[]'::jsonb)
    into v_stays from public.advisor_stays_v1(p_property_id) s;

  -- nights that were closed: held = the reason is known, maybe = Airbnb shows the night as blocked and nobody said why
  with x as (
    select d::date n, bool_or(e.block_reason in ('brownout', 'maintenance', 'owner_use') and e.block_reason_source in ('auto', 'staff')) known
      from public.calendar_events e, generate_series(e.checkin_date::timestamp, (e.checkout_date - 1)::timestamp, interval '1 day') d
     where e.property_id = p_property_id and e.status = 'blocked' and e.checkout_date > e.checkin_date and d::date >= v_hist and d::date < v_today
     group by 1),
  f as (select x.* from x where not exists (select 1 from public.advisor_stays_v1(p_property_id) s where s.ci <= x.n and s.co > x.n))
  select coalesce(jsonb_agg(f.n order by f.n) filter (where f.known), '[]'::jsonb), coalesce(jsonb_agg(f.n order by f.n) filter (where f.known is not true), '[]'::jsonb) into v_held, v_maybe from f;

  -- the server's own totals, worked out apart from the list above: the app adds the list up again and shows no advice when the two differ
  select jsonb_build_object('nights', count(distinct d::date), 'paid', (select coalesce(sum(s.paid), 0) from public.advisor_stays_v1(p_property_id) s where s.ci < v_today))
    into v_check from public.advisor_stays_v1(p_property_id) t, generate_series(t.ci::timestamp, (t.co - 1)::timestamp, interval '1 day') d where d::date < v_today;

  -- Airbnb's months beside the payouts its e-mails announced, month by month as the money was sent
  select coalesce(jsonb_agg(jsonb_build_object('month', r.month, 'gross', r.gross, 'fee', r.fee, 'paid', r.paid, 'nights', r.nights,
           'app_paid', (select coalesce(sum(t.gross_amount), 0) from public.transactions t where t.property_id = p_property_id and t.txn_type = 'income' and t.status = 'confirmed' and t.source = 'airbnb_payout_email'
                          and t.transaction_date >= r.month and t.transaction_date < (r.month + interval '1 month')::date)) order by r.month), '[]'::jsonb)
    into v_months from public.airbnb_month_reports r where r.property_id = p_property_id;

  return jsonb_build_object('today', v_today, 'history_start', v_hist, 'stays', v_stays, 'held', v_held, 'maybe_closed', v_maybe, 'check', v_check, 'months', v_months,
    'costs', public.advisor_costs_v1(p_property_id),
    'settings', (select s.settings from public.price_advisor_settings s where s.property_id = p_property_id));
end;
$$;
revoke all on function public.price_advisor_evidence_v1(uuid) from public, anon, service_role;
grant execute on function public.price_advisor_evidence_v1(uuid) to authenticated;
comment on function public.price_advisor_evidence_v1(uuid) is 'What the price Advisor works from: stays without names or codes, closed nights, stay costs, Airbnb months beside the app payouts, shared settings. Read-only; read_finance only.';

create or replace function public.price_advisor_settings_save_v1(p_property_id uuid, p_settings jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.current_staff_authorized('publish_rate_policy', p_property_id) then
    raise exception using errcode = '42501', message = 'advisor settings denied';
  end if;
  if p_settings is null or jsonb_typeof(p_settings) <> 'object' or pg_column_size(p_settings) >= 8192 or p_settings - array['keep', 'over', 'sup', 'useExp', 'clean'] <> '{}'::jsonb
     or exists (select 1 from jsonb_each_text(p_settings) e where e.key in ('keep', 'over', 'sup', 'clean') and btrim(e.value) !~ '^([\u20b1]?[0-9][0-9, ]{0,9}([.][0-9]{1,2})?)?$') then -- a figure below nothing would hide a loss
    raise exception using errcode = '22023', message = 'invalid advisor settings';
  end if;
  insert into public.price_advisor_settings(property_id, settings, updated_by) values (p_property_id, p_settings, auth.uid())
    on conflict (property_id) do update set settings = price_advisor_settings.settings || excluded.settings, updated_at = now(), updated_by = excluded.updated_by;
  return (select s.settings from public.price_advisor_settings s where s.property_id = p_property_id);
end;
$$;
revoke all on function public.price_advisor_settings_save_v1(uuid, jsonb) from public, anon, service_role;
grant execute on function public.price_advisor_settings_save_v1(uuid, jsonb) to authenticated;

-- pricing_part_two_20270205: promotions, guest tier discounts, Automatic pricing and editable fees for the Staff app's Pricing tab (owner, 24 Dec 2026).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- The owner's rule: only the nights discount and the highest tier's discount (VIP, at most 5%) apply by themselves. The Regular discount, every promotion and every free night
-- wait for an owner's or admin's yes, booking by booking, and are then sent back or offered by hand. Returning guests get the standard price and the nights discount. Everything
-- here is a setting in the app; one switch turns all extra discounts off.
--
--   pricing_settings        one row a house: the switch, the tier discounts, the price limits, Off / Suggest / Automatic and its rules (only what differs from the defaults is stored)
--   guest_offers            the promotions: % off, pesos off each night, or "stay 7, pay 6"; dates, weekdays, who for, shortest stay
--   booking_discounts       the extra discount a booking has earned: waiting for a yes, to send back, offered by hand, not this time, sent
--   get_rate_card_v1        + auto (nights Automatic prices, by date), + offers (what guests may be told: no amount), + fees (deposit, early, late). Older readers ignore the keys
--   _folio_night_price_v1   an added night costs the automatic price when there is one and the owner set no price of his own
--   pricing_review_v1       once a month: which figures behind the prices no longer match the records, and which bills or prices are missing. pricing_review_save_v1 takes one answer at a time, with an undo.
--                           It changes only the Advisor's figures (price_advisor_settings): never a price, never what a cleaner is paid
-- How much: the nights discount first, then only the bigger of a promotion and the guest's tier, never on a night with its own price, and the stay never averages under the lowest
-- price. A discount becomes a line on the booking's folio, so the total, the income row and the refund follow the rules that are already there.
-- Rollback: supabase/rollbacks/20270205_pricing_part_two.sql

do $guard$
declare r record; v_md5 text;
begin
  for r in select * from (values
    ('public.get_rate_card_v1(uuid)', 'fc03264c76741f0abcb107400f7e7e39'),
    ('public._folio_night_price_v1(uuid,date)', '11eee3f63a22e421f6f7b1dabbd8df4e')) as t(fn, md5) loop
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5 then
      raise exception 'pricing part two: % is not the known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
  end loop;
end $guard$;

-- ---------------------------------------------------------------- tables
create table if not exists public.pricing_settings (
  property_id uuid primary key references public.properties(id) on delete restrict,
  value jsonb not null default '{}'::jsonb check (jsonb_typeof(value) = 'object'),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists public.guest_offers (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id) on delete restrict,
  name text not null check (char_length(btrim(name)) between 3 and 60),
  kind text not null check (kind in ('pct', 'php', 'free')),
  amount numeric(10,2),
  stay_nights integer,
  pay_nights integer,
  first_night date not null,
  last_night date not null check (last_night >= first_night),
  weekdays smallint[] not null default '{0,1,2,3,4,5,6}' check (cardinality(weekdays) between 1 and 7 and weekdays <@ '{0,1,2,3,4,5,6}'::smallint[]),
  audience text not null default 'everyone' check (audience in ('everyone', 'returning', 'regular', 'vip')),
  min_nights integer not null default 1 check (min_nights between 1 and 27),
  tell_guests boolean not null default true,
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint guest_offers_what check (
    (kind = 'pct' and amount > 0 and amount <= 90 and stay_nights is null and pay_nights is null)
    or (kind = 'php' and amount > 0 and amount < 100000 and stay_nights is null and pay_nights is null)
    or (kind = 'free' and amount is null and stay_nights between 2 and 27 and pay_nights >= 1 and pay_nights < stay_nights))
);
create index if not exists guest_offers_live_idx on public.guest_offers (property_id, last_night) where active;

create table if not exists public.booking_discounts (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id) on delete restrict,
  booking_id uuid not null references public.booking_inquiries(id),
  needs_yes boolean not null,
  source text not null check (source in ('offer', 'tier')),
  offer_id uuid references public.guest_offers(id),
  tier text check (tier in ('returning', 'regular', 'vip')),
  label text not null check (char_length(label) between 2 and 80),
  amount numeric(12,2) not null check (amount > 0),
  held boolean not null default false,
  status text not null check (status in ('waiting', 'due', 'offer', 'declined', 'sent', 'closed')),
  adjustment_id uuid references public.booking_adjustments(id),
  upfront boolean not null default false,
  decided_by uuid references auth.users(id) on delete set null,
  decided_at timestamptz,
  sent_by uuid references auth.users(id) on delete set null,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (booking_id, needs_yes)
);
create index if not exists booking_discounts_open_idx on public.booking_discounts (property_id, status) where status in ('waiting', 'due');

alter table public.pricing_settings enable row level security;
alter table public.guest_offers enable row level security;
alter table public.booking_discounts enable row level security;
revoke all on public.pricing_settings, public.guest_offers, public.booking_discounts from public, anon, authenticated, service_role; -- read and written through the functions below only

-- the history these functions write (the check keeps every value it has)
do $events$
declare v_def text;
begin
  select pg_get_constraintdef(oid) into v_def from pg_constraint where conrelid = 'public.booking_lifecycle_events'::regclass and conname = 'booking_lifecycle_events_event_type_check';
  if v_def is null or position('::text])' in v_def) = 0 then raise exception 'pricing part two: the event list of booking_lifecycle_events is not the known one' using errcode = '55000'; end if;
  if position('pricing_settings_saved' in v_def) = 0 then
    execute 'alter table public.booking_lifecycle_events drop constraint booking_lifecycle_events_event_type_check';
    execute 'alter table public.booking_lifecycle_events add constraint booking_lifecycle_events_event_type_check '
         || replace(v_def, '::text])', '::text, ''pricing_settings_saved''::text, ''guest_offer_saved''::text, ''booking_discount_decided''::text])');
  end if;
end $events$;

-- ---------------------------------------------------------------- settings
-- Days: 0 = Sunday to 6 = Saturday. Every raise and cut starts switched off (owner, 24 Dec 2026: hold the Saturday raise until the closed nights are known), so Automatic moves no price until he switches one on; the weekend raise then begins with Saturday. The starting values; the app stores only what someone changes.
create function public._pricing_settings_v1(p_property_id uuid) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'discounts_on', true,
    'tiers', '{"returning":{"on":false,"pct":0},"regular":{"on":true,"pct":3},"vip":{"on":true,"pct":5}}'::jsonb,
    'tier_max', 5, 'auto_tiers', '["vip"]'::jsonb,
    'lo', 1300, 'hi', 2400, 'mode', 'suggest',
    'weekend', '{"on":false,"pct":10,"days":[6]}'::jsonb, 'holiday', '{"on":false,"pct":0}'::jsonb,
    'soon', '{"on":false,"pct":10,"days":2}'::jsonb, 'beside', '{"on":false,"pct":5}'::jsonb,
    'holidays', '[{"n":"Christmas","a":"12-24","b":"12-25"},{"n":"New Year","a":"12-30","b":"01-01"},{"n":"Holy Week","k":"easter"}]'::jsonb)
  || coalesce((select s.value from public.pricing_settings s where s.property_id = p_property_id), '{}'::jsonb);
$$;

create function public.pricing_settings_save_v1(p_changes jsonb, p_reason text, p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_was jsonb; v_new jsonb; k text; v jsonb; v_ok boolean;
begin
  if auth.uid() is null or not coalesce(public.current_staff_authorized('publish_rate_policy', p_property_id), false) then
    raise exception using errcode = '42501', message = 'pricing settings denied';
  end if;
  if jsonb_typeof(p_changes) is distinct from 'object' or p_changes = '{}'::jsonb or p_reason is null or char_length(btrim(p_reason)) not between 3 and 500 then
    return jsonb_build_object('ok', false, 'field', 'changes');
  end if;
  perform pg_advisory_xact_lock(hashtextextended('cascade-pricing-settings:' || p_property_id::text, 0));
  v_was := public._pricing_settings_v1(p_property_id);
  for k, v in select * from jsonb_each(p_changes) loop
    v_ok := case k
      when 'discounts_on' then jsonb_typeof(v) = 'boolean'
      when 'mode' then v in ('"off"'::jsonb, '"suggest"'::jsonb, '"auto"'::jsonb)
      when 'lo' then public._pricing_num_v1(v, 1, 99999)
      when 'hi' then public._pricing_num_v1(v, 1, 99999)
      when 'tier_max' then public._pricing_num_v1(v, 0, 50)
      when 'auto_tiers' then jsonb_typeof(v) = 'array' and v <@ '["regular","vip"]'::jsonb
      when 'tiers' then jsonb_typeof(v) = 'object' and v ?& array['returning', 'regular', 'vip'] and (select count(*) = 3 from jsonb_object_keys(v))
           and (select bool_and(jsonb_typeof(e.value) = 'object' and coalesce(jsonb_typeof(e.value -> 'on'), '') = 'boolean' and public._pricing_num_v1(e.value -> 'pct', 0, 50)) from jsonb_each(v) e)
      when 'weekend' then jsonb_typeof(v) = 'object' and coalesce(jsonb_typeof(v -> 'on'), '') = 'boolean' and public._pricing_num_v1(v -> 'pct', 0, 60)
           and coalesce(jsonb_typeof(v -> 'days'), '') = 'array' and v -> 'days' <@ '[0,1,2,3,4,5,6]'::jsonb
      when 'holiday' then jsonb_typeof(v) = 'object' and coalesce(jsonb_typeof(v -> 'on'), '') = 'boolean' and public._pricing_num_v1(v -> 'pct', 0, 60)
      when 'soon' then jsonb_typeof(v) = 'object' and coalesce(jsonb_typeof(v -> 'on'), '') = 'boolean' and public._pricing_num_v1(v -> 'pct', 0, 60) and public._pricing_num_v1(v -> 'days', 0, 14)
      when 'beside' then jsonb_typeof(v) = 'object' and coalesce(jsonb_typeof(v -> 'on'), '') = 'boolean' and public._pricing_num_v1(v -> 'pct', 0, 60)
      when 'holidays' then jsonb_typeof(v) = 'array' and jsonb_array_length(v) <= 60 and coalesce((select bool_and(
             jsonb_typeof(h.value) = 'object' and coalesce(char_length(h.value ->> 'n'), 0) between 3 and 40
             and (coalesce(h.value ->> 'k', '') = 'easter' or (coalesce(h.value ->> 'a', '') ~ '^(\d{4}-)?(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$' and coalesce(h.value ->> 'b', '') ~ '^(\d{4}-)?(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$'
                  and char_length(h.value ->> 'a') = char_length(h.value ->> 'b')))) from jsonb_array_elements(v) h), true)
      else false end;
    if not coalesce(v_ok, false) then return jsonb_build_object('ok', false, 'field', k); end if;
  end loop;
  v_new := v_was || p_changes;
  if (v_new ->> 'lo')::numeric > (v_new ->> 'hi')::numeric then return jsonb_build_object('ok', false, 'field', 'limits'); end if;
  insert into public.pricing_settings as s (property_id, value, updated_by) values (p_property_id, p_changes, auth.uid())
    on conflict (property_id) do update set value = s.value || excluded.value, updated_by = excluded.updated_by, updated_at = now();
  insert into public.booking_lifecycle_events (property_id, booking_id, event_type, actor_user_id, reason, idempotency_key, before_state, after_state)
  values (p_property_id, null, 'pricing_settings_saved', auth.uid(), btrim(p_reason), 'pset:' || gen_random_uuid()::text,
          (select coalesce(jsonb_object_agg(x.key, v_was -> x.key), '{}'::jsonb) from jsonb_object_keys(p_changes) x(key)), p_changes);
  if p_changes ?| array['tiers', 'tier_max', 'auto_tiers', 'lo'] then perform public._booking_discounts_refresh_open_v1(p_property_id); end if;
  return jsonb_build_object('ok', true, 'settings', v_new);
end $$;

create function public._pricing_num_v1(p jsonb, p_lo numeric, p_hi numeric) returns boolean
language sql immutable set search_path to '' as $$ select case when jsonb_typeof(p) = 'number' then (p #>> '{}')::numeric between p_lo and p_hi else false end $$;

-- ---------------------------------------------------------------- prices
create function public._pricing_easter_v1(y int) returns date language plpgsql immutable set search_path to '' as $$
declare a int := y % 19; b int := y / 100; c int := y % 100; h int; l int; m int; q int;
begin
  h := (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30;
  l := (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7;
  m := (a + 11 * h + 22 * l) / 451;
  q := h + l - 7 * m + 114;
  return make_date(y, q / 31, q % 31 + 1);
end $$;

create function public._pricing_holiday_v1(p_list jsonb, d date) returns text language sql immutable set search_path to '' as $$
  select h.value ->> 'n' from jsonb_array_elements(case when jsonb_typeof(p_list) = 'array' then p_list else '[]'::jsonb end) with ordinality h(value, i)
   where case when h.value ->> 'k' = 'easter' then d between public._pricing_easter_v1(extract(year from d)::int) - 3 and public._pricing_easter_v1(extract(year from d)::int) - 1 -- Thursday to Saturday night
              when char_length(h.value ->> 'a') = 5 then case when h.value ->> 'a' <= h.value ->> 'b' then to_char(d, 'MM-DD') between h.value ->> 'a' and h.value ->> 'b'
                                                              else to_char(d, 'MM-DD') >= h.value ->> 'a' or to_char(d, 'MM-DD') <= h.value ->> 'b' end
              else to_char(d, 'YYYY-MM-DD') between h.value ->> 'a' and h.value ->> 'b' end
   order by h.i limit 1;
$$;

-- What Automatic charges, only for the nights that differ from the standard rate: { "2027-01-09": 1960 }. Empty unless the mode is Automatic (p_any: work it out in any mode).
-- The same sums as the app's suggestions (PR_LIB.suggest), so what the owner sees before he turns it on is what the site charges after.
create function public.pricing_auto_nights_v1(p_property_id uuid, p_from date, p_to date, p_any boolean default false) returns jsonb
language sql stable security definer set search_path to '' as $$
  with s as (select public._pricing_settings_v1(p_property_id) v, (now() at time zone 'Asia/Manila')::date today),
  d as (
    select g::date d, s.v, s.today, public._pricing_holiday_v1(s.v -> 'holidays', g::date) hol,
           (select r.nightly_rate from public.booking_rate_policy_versions r where r.property_id = p_property_id and r.effective_from <= greatest(g::date, s.today) order by r.effective_from desc limit 1) base
      from s, generate_series(greatest(p_from, s.today)::timestamp, least(p_to, s.today + 400)::timestamp, interval '1 day') g
     where p_any or s.v ->> 'mode' = 'auto'),
  m as (
    select d.d, d.base, d.v,
           greatest(case when d.hol is not null and (d.v #>> '{holiday,on}')::boolean then (d.v #>> '{holiday,pct}')::numeric else 0 end, -- a holiday on a raised weekday takes the bigger raise, never both
                    case when (d.v #>> '{weekend,on}')::boolean and d.v #> '{weekend,days}' @> to_jsonb(extract(dow from d.d)::int) then (d.v #>> '{weekend,pct}')::numeric else 0 end)
         - case when (d.v #>> '{soon,on}')::boolean and d.d <= d.today + (d.v #>> '{soon,days}')::int then (d.v #>> '{soon,pct}')::numeric else 0 end
         + case when (d.v #>> '{beside,on}')::boolean and exists (select 1 from public.calendar_events e where e.property_id = p_property_id and e.status in ('blocked', 'confirmed')
                       and e.checkout_date > e.checkin_date and (d.d - 1 between e.checkin_date and e.checkout_date - 1 or d.d + 1 between e.checkin_date and e.checkout_date - 1))
                then (d.v #>> '{beside,pct}')::numeric else 0 end pct
      from d where d.base is not null),
  p as (select m.d, m.base, m.pct, least((m.v ->> 'hi')::numeric, greatest((m.v ->> 'lo')::numeric, round(m.base * (1 + m.pct / 100) / 10) * 10)) price from m where m.pct <> 0)
  select coalesce(jsonb_object_agg(to_char(p.d, 'YYYY-MM-DD'), p.price order by p.d), '{}'::jsonb) from p where (p.pct > 0 and p.price > p.base) or (p.pct < 0 and p.price < p.base); -- a raise never lowers a night and a cut never raises one, whatever the limits say
$$;

-- One stay, night by night, as quote() in _shared/cascade-core/pricing.ts prices it: own price, else Automatic, else the standard rate, less the discount of the stay's length.
create function public._pricing_stay_nights_v1(p_property_id uuid, p_checkin date, p_checkout date) returns table (night date, rate numeric, own boolean)
language sql stable security definer set search_path to '' as $$
  with c as (
    select r.nightly_rate base, coalesce(r.terms -> 'tiers', '[]'::jsonb) tiers from public.booking_rate_policy_versions r
     where r.property_id = p_property_id and r.effective_from <= greatest(p_checkin, (now() at time zone 'Asia/Manila')::date) order by r.effective_from desc limit 1),
  k as (select coalesce((select (t ->> 'pct')::numeric from jsonb_array_elements(c.tiers) t where (t ->> 'min_nights')::int <= p_checkout - p_checkin order by (t ->> 'min_nights')::int desc limit 1), 0) pct from c),
  a as materialized (select public.pricing_auto_nights_v1(p_property_id, p_checkin, p_checkout - 1) m)
  select g::date, coalesce(o.nightly_rate, round(coalesce((a.m ->> to_char(g, 'YYYY-MM-DD'))::numeric, c.base) * (1 - k.pct / 100))), o.nightly_rate is not null
    from c, k, a, generate_series(p_checkin::timestamp, (p_checkout - 1)::timestamp, interval '1 day') g
    left join lateral (select r.nightly_rate from public.rate_promotions r where r.property_id = p_property_id and r.active and g::date between r.first_night and r.last_night order by r.first_night limit 1) o on true
   order by 1;
$$;

-- The extra discounts one stay has earned. auto: applies by itself (a tier on the owner's list). ask: waits for a yes; with an auto one beside it, only what it adds.
create function public._pricing_extras_v1(p_property_id uuid, p_checkin date, p_checkout date, p_tier text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare
  s jsonb := public._pricing_settings_v1(p_property_id);
  v_n int := p_checkout - p_checkin;
  v_room numeric; v_auto numeric := 0; v_pct numeric; v_try numeric; v_best numeric := 0; v_ask jsonb; v_a jsonb; o record; v_tname text;
begin
  if not (s ->> 'discounts_on')::boolean or v_n < 1 or v_n >= 28 then return '{}'::jsonb; end if; -- 28 nights or more: the host arranges the price
  select coalesce(sum(n.rate - least(n.rate, (s ->> 'lo')::numeric)), 0) into v_room from public._pricing_stay_nights_v1(p_property_id, p_checkin, p_checkout) n; -- what can come off before the stay averages under the lowest price
  if v_room <= 0 then return '{}'::jsonb; end if;
  if p_tier is not null and coalesce((s #>> array['tiers', p_tier, 'on'])::boolean, false) then
    v_pct := least((s #>> array['tiers', p_tier, 'pct'])::numeric, (s ->> 'tier_max')::numeric);
    v_tname := case p_tier when 'vip' then 'VIP' else initcap(p_tier) end || ' ' || trim_scale(v_pct)::text || '%';
    select coalesce(sum(n.rate - round(n.rate * (1 - v_pct / 100))), 0) into v_try from public._pricing_stay_nights_v1(p_property_id, p_checkin, p_checkout) n where not n.own;
    if v_try > 0 then
      v_a := jsonb_build_object('source', 'tier', 'tier', p_tier, 'label', v_tname, 'amount', trim_scale(least(v_try, v_room)), 'held', v_try > v_room);
      if s -> 'auto_tiers' ? p_tier then v_auto := least(v_try, v_room); else v_best := v_try; v_ask := v_a; v_a := null; end if;
    end if;
  end if;
  for o in select * from public.guest_offers g where g.property_id = p_property_id and g.active and g.min_nights <= v_n and g.last_night >= p_checkin and g.first_night < p_checkout
             and (g.audience = 'everyone' or g.audience = p_tier) order by g.created_at, g.id loop
    with e as (select n.rate from public._pricing_stay_nights_v1(p_property_id, p_checkin, p_checkout) n
                where not n.own and n.night between o.first_night and o.last_night and extract(dow from n.night)::smallint = any (o.weekdays))
    select case o.kind when 'pct' then (select sum(e.rate - round(e.rate * (1 - o.amount / 100))) from e)
                       when 'php' then (select sum(least(e.rate, o.amount)) from e)
                       else case when (select count(*) from e) >= o.stay_nights then (select sum(x.rate) from (select e.rate from e order by e.rate limit o.stay_nights - o.pay_nights) x) end end into v_try;
    if coalesce(v_try, 0) > v_best then
      v_best := v_try;
      v_ask := jsonb_build_object('source', 'offer', 'offer_id', o.id, 'label', o.name);
    end if;
  end loop;
  if v_ask is not null and least(v_best, v_room) - v_auto > 0 then
    v_ask := v_ask || jsonb_build_object('amount', trim_scale(least(v_best, v_room) - v_auto), 'held', v_best > v_room);
  else v_ask := null; end if;
  return jsonb_strip_nulls(jsonb_build_object('auto', v_a, 'ask', v_ask));
end $$;

-- ---------------------------------------------------------------- the card everyone reads
create or replace function public.get_rate_card_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid)
 returns jsonb language sql stable security definer set search_path to '' as $function$
  with today as (select (now() at time zone 'Asia/Manila')::date d),
  v as (
    select r.* from public.booking_rate_policy_versions r, today
    where r.property_id = p_property_id and r.effective_from <= today.d and (r.effective_to is null or r.effective_to >= today.d)
    order by r.effective_from desc limit 1
  )
  select jsonb_build_object(
    'base', v.nightly_rate,
    'currency', v.currency,
    'deposit_pct', coalesce((v.terms ->> 'deposit_pct')::numeric, 50),
    'tiers', coalesce(v.terms -> 'tiers', '[]'::jsonb),
    'version_id', v.id,
    'effective_from', v.effective_from,
    'upcoming', coalesce((
      select jsonb_agg(jsonb_build_object('effective_from', u.effective_from, 'base', u.nightly_rate,
        'deposit_pct', coalesce((u.terms ->> 'deposit_pct')::numeric, 50), 'tiers', coalesce(u.terms -> 'tiers', '[]'::jsonb), 'version_id', u.id)
        order by u.effective_from)
      from public.booking_rate_policy_versions u, today
      where u.property_id = p_property_id and u.effective_from > today.d), '[]'::jsonb),
    'promotions', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.name, 'first_night', p.first_night, 'last_night', p.last_night, 'nightly_rate', p.nightly_rate) order by p.first_night)
      from public.rate_promotions p, today
      where p.property_id = p_property_id and p.active and p.last_night >= today.d), '[]'::jsonb),
    'auto', public.pricing_auto_nights_v1(p_property_id, (select d from today), (select d + 400 from today)),
    -- what a guest may be told: that it is on and for which stays. Never the amount, and never an offer for one tier: the host gives it after the booking
    'offers', coalesce((
      select jsonb_agg(jsonb_build_object('name', g.name, 'first_night', g.first_night, 'last_night', g.last_night, 'weekdays', to_jsonb(g.weekdays), 'min_nights', greatest(g.min_nights, coalesce(g.stay_nights, 1))) order by g.created_at)
      from public.guest_offers g, today
      where g.property_id = p_property_id and g.active and g.tell_guests and g.audience = 'everyone' and g.last_night >= today.d
        and (public._pricing_settings_v1(p_property_id) ->> 'discounts_on')::boolean), '[]'::jsonb),
    'fees', (select jsonb_build_object('deposit', x.p -> 'deposit_required', 'early', x.p -> 'early_fee_per_hour', 'late', x.p -> 'late_fee_per_hour') from (select public._booking_policy_v1() p) x))
  from v;
$function$;

create or replace function public._folio_night_price_v1(p_property_id uuid, p_night date)
 returns jsonb language sql stable security definer set search_path to '' as $function$
  select coalesce(
    (select jsonb_build_object('night', p_night, 'price', public._folio_floor_v1(r.nightly_rate), 'source', 'promo')
       from public.rate_promotions r where r.active and p_night between r.first_night and r.last_night order by r.nightly_rate limit 1),
    (select jsonb_build_object('night', p_night, 'price', public._folio_floor_v1(x.price), 'source', 'rate_card')
       from (select (public.pricing_auto_nights_v1(p_property_id, p_night, p_night) ->> to_char(p_night, 'YYYY-MM-DD'))::numeric price) x where x.price is not null),
    (select jsonb_build_object('night', p_night, 'price', public._folio_floor_v1(v.nightly_rate), 'source', 'rate_card')
       from public.booking_rate_policy_versions v
      where v.property_id = p_property_id and v.effective_from <= (now() at time zone 'Asia/Manila')::date
        and (v.effective_to is null or v.effective_to >= (now() at time zone 'Asia/Manila')::date)
      order by v.effective_from desc limit 1),
    jsonb_build_object('night', p_night, 'price', null, 'source', 'rate_card'));
$function$;

-- ---------------------------------------------------------------- promotions
create function public.guest_offer_save_v1(p_offer jsonb, p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_id uuid := nullif(p_offer ->> 'id', '')::uuid; v_was jsonb; g public.guest_offers%rowtype; v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  if auth.uid() is null or not coalesce(public.current_staff_authorized('publish_rate_policy', p_property_id), false) then
    raise exception using errcode = '42501', message = 'guest offer denied';
  end if;
  if v_id is not null then
    select * into g from public.guest_offers where id = v_id and property_id = p_property_id for update;
    if g.id is null then return jsonb_build_object('ok', false, 'field', 'id'); end if;
    v_was := to_jsonb(g);
  end if;
  begin
    g := jsonb_populate_record(g, p_offer - array['id', 'property_id', 'created_by', 'created_at', 'updated_at', 'active']);
    if g.last_night < v_today then return jsonb_build_object('ok', false, 'field', 'last_night'); end if;
    if v_id is null then
      insert into public.guest_offers (property_id, name, kind, amount, stay_nights, pay_nights, first_night, last_night, weekdays, audience, min_nights, tell_guests, created_by)
      values (p_property_id, btrim(g.name), g.kind, g.amount, g.stay_nights, g.pay_nights, g.first_night, g.last_night, coalesce(g.weekdays, '{0,1,2,3,4,5,6}'), coalesce(g.audience, 'everyone'), coalesce(g.min_nights, 1),
              coalesce(g.tell_guests, true), auth.uid()) returning * into g;
    else
      update public.guest_offers set name = btrim(g.name), kind = g.kind, amount = g.amount, stay_nights = g.stay_nights, pay_nights = g.pay_nights, first_night = g.first_night, last_night = g.last_night, weekdays = g.weekdays,
             audience = g.audience, min_nights = g.min_nights, tell_guests = g.tell_guests, updated_at = now() where id = v_id returning * into g;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range or array_subscript_error then
    return jsonb_build_object('ok', false, 'field', 'offer');
  end;
  insert into public.booking_lifecycle_events (property_id, booking_id, event_type, actor_user_id, reason, idempotency_key, before_state, after_state)
  values (p_property_id, null, 'guest_offer_saved', auth.uid(), case when v_was is null then 'Promotion started' else 'Promotion changed' end, 'offer:' || gen_random_uuid()::text, coalesce(v_was, '{}'::jsonb), to_jsonb(g));
  if v_was is not null then perform public._booking_discounts_refresh_open_v1(p_property_id); end if;
  return jsonb_build_object('ok', true, 'offer', to_jsonb(g) - 'created_by');
end $$;

create function public.guest_offer_switch_v1(p_id uuid, p_on boolean) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare g public.guest_offers%rowtype;
begin
  select * into g from public.guest_offers where id = p_id for update;
  if auth.uid() is null or g.id is null or p_on is null or not coalesce(public.current_staff_authorized('publish_rate_policy', g.property_id), false) then
    raise exception using errcode = '42501', message = 'guest offer denied';
  end if;
  if g.active is distinct from p_on then
    update public.guest_offers set active = p_on, updated_at = now() where id = p_id;
    insert into public.booking_lifecycle_events (property_id, booking_id, event_type, actor_user_id, reason, idempotency_key, before_state, after_state)
    values (g.property_id, null, 'guest_offer_saved', auth.uid(), case when p_on then 'Promotion switched on' else 'Promotion switched off' end, 'offer:' || gen_random_uuid()::text, to_jsonb(g), jsonb_build_object('id', p_id, 'active', p_on));
    perform public._booking_discounts_refresh_open_v1(g.property_id);
  end if;
  return jsonb_build_object('ok', true, 'active', p_on);
end $$;

-- ---------------------------------------------------------------- the discount a booking has earned
-- Works a booking's discounts out again until someone has answered: when the request comes in, when the guest is recognised, when the dates move.
create function public._booking_discounts_refresh_v1(p_booking_id uuid) returns void
language plpgsql security definer set search_path to '' set jit to off as $$ -- compiling the price query takes far longer than running it
declare b public.booking_inquiries%rowtype; x jsonb; e jsonb; v_yes boolean;
begin
  select * into b from public.booking_inquiries where id = p_booking_id;
  -- a price the host typed himself (walk-in, phone, an earlier record) is his own deal and earns nothing by itself
  if b.id is null or b.source is distinct from 'direct' or b.channel not in ('site', 'messenger') or b.status not in ('pending', 'confirmed') then return; end if;
  if b.checkout_date <= (now() at time zone 'Asia/Manila')::date then return; end if;
  x := public._pricing_extras_v1(b.property_id, b.checkin_date, b.checkout_date, (select g.tier from public.guests g where g.id = b.guest_id));
  foreach v_yes in array array[false, true] loop
    e := x -> case when v_yes then 'ask' else 'auto' end;
    if e is null then
      update public.booking_discounts set status = 'closed', updated_at = now() where booking_id = b.id and needs_yes = v_yes and adjustment_id is null and status = case when v_yes then 'waiting' else 'due' end; -- no longer earned; nothing is ever deleted
    else
      insert into public.booking_discounts as d (property_id, booking_id, needs_yes, source, offer_id, tier, label, amount, held, status)
      values (b.property_id, b.id, v_yes, e ->> 'source', (e ->> 'offer_id')::uuid, e ->> 'tier', e ->> 'label', (e ->> 'amount')::numeric, (e ->> 'held')::boolean, case when v_yes then 'waiting' else 'due' end)
      on conflict (booking_id, needs_yes) do update set source = excluded.source, offer_id = excluded.offer_id, tier = excluded.tier, label = excluded.label, amount = excluded.amount, held = excluded.held, status = excluded.status, decided_by = null, decided_at = null, updated_at = now()
        where d.adjustment_id is null and d.status in (excluded.status, 'closed'); -- earned again after it was closed: it comes back
    end if;
  end loop;
end $$;

-- A rule changed: what still waits is worked out again, so the list never offers what the owner has just stopped. Bookings without a waiting discount are left alone, and so is everything while the
-- switch is off (the list is hidden then, and comes back with the switch).
create function public._booking_discounts_refresh_open_v1(p_property_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare r record;
begin
  if not (public._pricing_settings_v1(p_property_id) ->> 'discounts_on')::boolean then return; end if;
  for r in select distinct d.booking_id from public.booking_discounts d where d.property_id = p_property_id and d.adjustment_id is null and d.status in ('waiting', 'due') loop
    perform public._booking_discounts_refresh_v1(r.booking_id);
  end loop;
end $$;

-- Takes a decided discount off the booking's price: one folio line, so the total, the income row and what is owed back all follow. Only once.
create function public._booking_discount_apply_v1(p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare d public.booking_discounts%rowtype; m jsonb; v_amount numeric; v_change uuid := gen_random_uuid(); v_adj uuid;
begin
  select * into d from public.booking_discounts where id = p_id for update;
  if d.id is null or d.status <> 'due' or d.adjustment_id is not null then return; end if;
  if not public._folio_ensure_base_v1(d.booking_id) then raise exception 'the booking has no price yet' using errcode = '22023'; end if;
  m := public._folio_money_v1(d.booking_id);
  v_amount := least(d.amount, (m ->> 'stay_total')::numeric);
  if v_amount <= 0 then return; end if;
  perform public._folio_mark_v1(v_change);
  v_adj := public._folio_adj_v1(d.booking_id, v_change, 'discount', -v_amount, 0, null, null, null, null, jsonb_build_object('booking_discount', d.id, 'source', d.source, 'tier', d.tier, 'offer_id', d.offer_id),
                                'pricing_' || d.source, d.label, null, null, 'bdisc:' || d.id::text, d.decided_by);
  perform public._folio_sync_v1(d.booking_id, d.label);
  perform public._booking_payment_totals_v1(d.booking_id, true);
  perform public._folio_mark_v1(null);
  update public.booking_discounts set adjustment_id = v_adj, amount = v_amount, updated_at = now() where id = d.id;
exception when others then
  perform public._folio_mark_v1(null);
  raise;
end $$;

create function public.fn_booking_discounts() returns trigger
language plpgsql security definer set search_path to '' as $$
declare r record; v_folio boolean := coalesce(current_setting('cascade.folio_change_id', true), '') <> ''; v_moved boolean;
begin
  -- a discount never stops a booking: whatever goes wrong here is a warning, and the booking goes on
  begin
    if new.source is distinct from 'direct' then return null; end if;
    v_moved := tg_op = 'UPDATE' and (new.checkin_date is distinct from old.checkin_date or new.checkout_date is distinct from old.checkout_date);
    if v_folio and not v_moved and new.status in ('pending', 'confirmed') then return null; end if; -- a folio change that cancels the booking closes its discounts like any other cancel
    if new.status in ('pending', 'confirmed') then
      if v_moved then -- a yes was for the old dates: it is asked again with the new amount. A discount already on the bill follows the bill's own change lines.
        update public.booking_discounts set status = 'waiting', decided_by = null, decided_at = null, updated_at = now() where booking_id = new.id and needs_yes and status = 'due' and adjustment_id is null;
      end if;
      if tg_op = 'INSERT' or new.guest_id is distinct from old.guest_id or v_moved or old.status is distinct from new.status then -- also at the confirmation: a switch, a tier or a promotion may have changed since
        perform public._booking_discounts_refresh_v1(new.id);
      end if;
      if new.status = 'confirmed' and not v_folio and (tg_op = 'INSERT' or old.status is distinct from 'confirmed' or new.guest_id is distinct from old.guest_id) then
        for r in select id from public.booking_discounts where booking_id = new.id and status = 'due' and adjustment_id is null order by needs_yes loop
          perform public._booking_discount_apply_v1(r.id);
        end loop;
      end if;
    elsif tg_op = 'UPDATE' and old.status is distinct from new.status then
      update public.booking_discounts set status = 'closed', updated_at = now() where booking_id = new.id and status in ('waiting', 'due');
    end if;
  exception when others then
    raise warning 'fn_booking_discounts: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end $$;
-- after booking_confirmed_payment_first (the payment is on record) and before booking_folio_soft_guard
create trigger booking_discounts_follow after insert or update of guest_id, checkin_date, checkout_date, status on public.booking_inquiries for each row execute function public.fn_booking_discounts();

-- one push to the owner's and admins' phones, without a name or an amount
create function public.fn_booking_discount_push() returns trigger
language plpgsql security definer set search_path to '' as $$
declare v_secret text;
begin
  if tg_op = 'UPDATE' and (old.status <> 'closed' or new.status not in ('waiting', 'due')) then return null; end if; -- only a new one, or one that is earned again
  if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then return null; end if;
  begin
    execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
    if coalesce(v_secret, '') = '' then return null; end if;
    perform net.http_post(
      url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-staff-inbox',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
      body := jsonb_build_object('kind', 'discount', 'booking_id', new.booking_id),
      timeout_milliseconds := 20000);
  exception when others then raise warning 'fn_booking_discount_push: could not queue the push (%)', sqlstate;
  end;
  return null;
end $$;
create trigger booking_discount_push after insert or update of status on public.booking_discounts for each row execute function public.fn_booking_discount_push();

-- What waits for a yes and what is to be sent back. Owner and admin.
create function public.booking_discounts_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  if auth.uid() is null or not coalesce(public.current_staff_authorized('manage_booking', p_property_id), false) then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  return (
    with r as (
      select d.*, b.guest_name, b.checkin_date, b.checkout_date, b.status bstatus, b.total_amount, b.submitted_at, g.total_stays, (public._folio_money_v1(b.id) ->> 'credit')::numeric credit,
             sum(d.amount) filter (where d.status = 'due' and d.adjustment_id is not null) over (partition by d.booking_id order by d.needs_yes rows unbounded preceding) run
        from public.booking_discounts d join public.booking_inquiries b on b.id = d.booking_id left join public.guests g on g.id = b.guest_id
       where d.property_id = p_property_id and (d.status in ('waiting', 'due') or d.updated_at > now() - interval '60 days')),
    j as (
      select r.*, greatest(0, least(r.amount, r.credit - (r.run - r.amount))) back, -- a guest who already paid the lower price has nothing coming
             jsonb_build_object('id', r.id, 'booking_id', r.booking_id, 'guest', r.guest_name, 'label', r.label, 'source', r.source, 'tier', r.tier, 'amount', r.amount, 'held', r.held, 'checkin', r.checkin_date, 'checkout', r.checkout_date,
                                'nights', r.checkout_date - r.checkin_date, 'total', r.total_amount, 'stays', coalesce(r.total_stays, 0), 'confirmed', r.bstatus = 'confirmed', 'status', r.status, 'by_itself', not r.needs_yes) o
        from r)
    select jsonb_build_object('ok', true,
      'waiting', coalesce(jsonb_agg(j.o order by j.checkin_date, j.id) filter (where j.status = 'waiting' and (public._pricing_settings_v1(p_property_id) ->> 'discounts_on')::boolean), '[]'::jsonb),
      'to_send', coalesce(jsonb_agg(j.o || jsonb_build_object('amount', j.back) order by j.checkin_date, j.id) filter (where j.status = 'due' and j.adjustment_id is not null and j.back > 0), '[]'::jsonb),
      'coming', coalesce(jsonb_agg(j.o order by j.checkin_date, j.id) filter (where j.status = 'due' and j.adjustment_id is null), '[]'::jsonb),
      'answered', coalesce(jsonb_agg(j.o order by j.updated_at desc) filter (where j.status in ('offer', 'declined', 'sent')), '[]'::jsonb))
    from j);
end $$;

-- The yes, the no, or "I'll offer it myself". The first answer counts; reopen takes an answer back while no money has moved.
-- p_seen: the amount on the screen that asked. When it is not today's amount nothing is given, and the answer carries the new one.
create function public.booking_discount_decide_v1(p_id uuid, p_answer text, p_seen numeric default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare d public.booking_discounts%rowtype; v_was public.booking_discounts%rowtype; b public.booking_inquiries%rowtype; v_status text;
begin
  select * into d from public.booking_discounts where id = p_id;
  if d.id is null or auth.uid() is null or not coalesce(public.current_staff_authorized('manage_booking', d.property_id), false) then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  if p_answer is null or p_answer not in ('refund', 'offer', 'no', 'reopen') then return jsonb_build_object('ok', false, 'outcome', 'invalid_input'); end if;
  select * into b from public.booking_inquiries where id = d.booking_id for update; -- the booking first, as every folio change does
  select * into d from public.booking_discounts where id = p_id for update;
  if p_answer = 'refund' and d.status = 'waiting' then -- the yes is to today's amount: worked out once more, and shown again if it moved
    perform public._booking_discounts_refresh_v1(b.id);
    v_was := d;
    select * into d from public.booking_discounts where id = p_id;
    if d.id is null or d.status = 'closed' or b.status not in ('pending', 'confirmed') then return jsonb_build_object('ok', false, 'outcome', 'gone'); end if;
    if (d.amount, d.label) is distinct from (coalesce(p_seen, v_was.amount), v_was.label) then return jsonb_build_object('ok', false, 'outcome', 'changed', 'amount', d.amount, 'label', d.label); end if;
  end if;
  if p_answer = 'reopen' then
    if not (d.needs_yes and d.status in ('offer', 'declined', 'due') and d.adjustment_id is null and b.status in ('pending', 'confirmed')) then return jsonb_build_object('ok', false, 'outcome', 'already', 'status', d.status); end if;
    v_status := 'waiting';
  else
    if d.status <> 'waiting' then return jsonb_build_object('ok', false, 'outcome', 'already', 'status', d.status); end if;
    v_status := case p_answer when 'refund' then 'due' when 'offer' then 'offer' else 'declined' end;
  end if;
  update public.booking_discounts set status = v_status, decided_by = case when v_status = 'waiting' then null else auth.uid() end, decided_at = case when v_status = 'waiting' then null else now() end, updated_at = now() where id = d.id;
  if v_status = 'due' and b.status = 'confirmed' then -- a request still waiting gets its line when it is confirmed
    begin perform public._booking_discount_apply_v1(d.id);
    exception when others then
      update public.booking_discounts set status = 'waiting', decided_by = null, decided_at = null where id = d.id;
      return jsonb_build_object('ok', false, 'outcome', 'write_refused', 'detail', sqlerrm);
    end;
  end if;
  insert into public.booking_lifecycle_events (property_id, booking_id, event_type, actor_user_id, reason, idempotency_key, before_state, after_state)
  values (d.property_id, d.booking_id, 'booking_discount_decided', auth.uid(), d.label || ': ' || p_answer, 'bdisc:' || gen_random_uuid()::text, jsonb_build_object('status', d.status), jsonb_build_object('status', v_status, 'amount', d.amount));
  return jsonb_build_object('ok', true, 'status', v_status);
end $$;

-- The money went back by hand: it goes on the booking as a refund, so nothing stays owed.
create function public.booking_discount_sent_v1(p_id uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare d public.booking_discounts%rowtype; b public.booking_inquiries%rowtype; v_amount numeric; v_method text;
begin
  select * into d from public.booking_discounts where id = p_id;
  if d.id is null or auth.uid() is null or not coalesce(public.current_staff_authorized('manage_booking', d.property_id), false) or not coalesce(public.current_staff_authorized('approve_refund', d.property_id), false) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  select * into b from public.booking_inquiries where id = d.booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
  select * into d from public.booking_discounts where id = p_id for update;
  if d.status = 'sent' then return jsonb_build_object('ok', true, 'already', true); end if;
  if d.status <> 'due' or d.adjustment_id is null then return jsonb_build_object('ok', false, 'outcome', 'already', 'status', d.status); end if;
  v_amount := least(d.amount, (public._folio_money_v1(b.id) ->> 'credit')::numeric);
  if v_amount > 0 then
    select p.method into v_method from public.booking_payments p where p.booking_id = b.id and p.direction = 'in' and p.kind = 'stay' and p.voided_at is null and p.method is distinct from 'deposit' order by p.created_at desc, p.id desc limit 1;
    insert into public.booking_payments (property_id, booking_id, direction, kind, amount, method, received_on, recorded_by, idempotency_key, change_id)
    values (b.property_id, b.id, 'out', 'refund', v_amount, coalesce(v_method, 'other'), (now() at time zone 'Asia/Manila')::date, auth.uid(), 'bdisc-sent:' || d.id::text, gen_random_uuid());
    perform public._booking_payment_totals_v1(b.id, true);
  end if;
  update public.booking_discounts set status = 'sent', sent_by = auth.uid(), sent_at = now(), updated_at = now() where id = d.id;
  return jsonb_build_object('ok', true, 'amount', v_amount);
end $$;

-- Cassy, before the guest pays: a guest writing from the Messenger chat of an earlier confirmed stay of theirs pays the lower price at once. Anyone else pays the standard price and the
-- discount goes on the list to send back, so a phone number typed into a chat never tells a stranger what someone else's tier is.
create function public.booking_discount_upfront_v1(p_booking_id uuid, p_psid text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare b public.booking_inquiries%rowtype; d public.booking_discounts%rowtype;
begin
  if p_psid is null or p_psid !~ '^[0-9]{5,30}$' then return jsonb_build_object('ok', false); end if;
  select * into b from public.booking_inquiries where id = p_booking_id for update;
  if b.id is null or b.status <> 'pending' or b.guest_id is null or b.receipt_image_path is not null or position('(psid ' || p_psid || ')' in coalesce(b.notes, '')) = 0
     or exists (select 1 from public.booking_payments p where p.booking_id = b.id)
     or not exists (select 1 from public.booking_inquiries o where o.guest_id = b.guest_id and o.id <> b.id and o.status = 'confirmed' and position('(psid ' || p_psid || ')' in coalesce(o.notes, '')) > 0) then
    return jsonb_build_object('ok', false);
  end if;
  perform public._booking_discounts_refresh_v1(b.id); -- the switch or the tier may have changed since the request
  select * into d from public.booking_discounts where booking_id = b.id and not needs_yes for update;
  if d.id is null or d.status <> 'due' then return jsonb_build_object('ok', false); end if;
  if d.adjustment_id is null then
    perform public._booking_discount_apply_v1(d.id);
    update public.booking_discounts set upfront = true where id = d.id returning * into d;
    update public.booking_inquiries set deposit_amount = deposit_amount - d.amount where id = b.id;
  end if;
  select * into b from public.booking_inquiries where id = b.id;
  return jsonb_build_object('ok', true, 'label', d.label, 'amount', d.amount, 'total', b.total_amount, 'due', b.deposit_amount);
end $$;

-- ---------------------------------------------------------------- what a stay costs, for the loss warnings
-- A stay and a night: the Advisor's own figures (advisor_costs_v1, with the supplies someone typed), so both speak from one number. Where the cleaning rate or the meter is not known yet, the last three
-- full months of confirmed expenses stand in: cleaning, transport and supplies by stay, power and water by night. Internet and subscriptions are by month. A direct booking's mirror row (DIRECT:...) is
-- not an Airbnb stay, and rows Airbnb's own e-mails wrote are not house costs.
create function public._pricing_costs_v1(p_property_id uuid) returns jsonb
language sql stable security definer set search_path to '' as $$
  with w as (select date_trunc('month', t.d)::date b, (date_trunc('month', t.d) - interval '3 months')::date a, t.d today from (select (now() at time zone 'Asia/Manila')::date d) t),
  st as (
    select r.checkin_date ci, r.checkout_date co, case when r.status = 'completed' and r.payout_amount > 0 and r.checkout_date - r.checkin_date < 28 then r.payout_amount else r.host_payout end pay from public.airbnb_reservations r where r.property_id = p_property_id and r.status in ('completed', 'confirmed') and r.confirmation_code not like 'DIRECT:%' and r.checkout_date > r.checkin_date
    union all select b.checkin_date, b.checkout_date, null from public.booking_inquiries b where b.property_id = p_property_id and b.source = 'direct' and b.status = 'confirmed' and b.checkout_date > b.checkin_date),
  s as (select count(*) stays, coalesce(sum(st.co - st.ci), 0) nights, sum(st.pay) / nullif(sum(st.co - st.ci) filter (where st.pay is not null), 0) bnb from st, w where st.ci >= w.a and st.ci < w.b),
  x as (
    select sum(t.gross_amount) filter (where t.category in ('cleaning', 'laundry', 'supplies', 'transport')) stay, sum(t.gross_amount) filter (where t.category in ('utilities', 'electric', 'electricity', 'water')) night
      from public.transactions t, w where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.source not like 'airbnb%' and t.transaction_date >= w.a and t.transaction_date < w.b),
  mo as (select sum(q.v) v from (select sum(t.gross_amount) / count(distinct date_trunc('month', t.transaction_date)) v from public.transactions t, w
          where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.category in ('internet', 'subscription', 'subscriptions') and t.transaction_date >= w.a and t.transaction_date < w.b group by t.category) q),
  k as (select c.v, (select a.settings ->> 'sup' from public.price_advisor_settings a where a.property_id = p_property_id) sup from (select public.advisor_costs_v1(p_property_id) v) c),
  h as (select greatest(min(st.ci), (select today - 180 from w)) a from st),
  sold as (select extract(dow from g)::int dow, count(distinct g) n from st, h, w, generate_series(greatest(st.ci, h.a)::timestamp, least(st.co - 1, w.today - 1)::timestamp, interval '1 day') g group by 1),
  have as (select extract(dow from g)::int dow, count(*) n from h, w, generate_series(h.a::timestamp, (w.today - 1)::timestamp, interval '1 day') g group by 1)
  select jsonb_build_object('from', w.a, 'to', w.b - 1, 'stays', s.stays, 'nights', s.nights,
    'stay', coalesce(round((k.v ->> 'clean')::numeric + coalesce((k.v ->> 'transport')::numeric, 0) + case when k.sup ~ '^[0-9]{1,6}([.][0-9]+)?$' then k.sup::numeric else coalesce((k.v ->> 'supplies')::numeric, 0) end), case when s.stays > 0 then round(x.stay / s.stays) end),
    'night', coalesce(round((k.v ->> 'power_night')::numeric), case when s.nights > 0 then round(x.night / s.nights) end), 'month', round(mo.v), 'airbnb', round(s.bnb),
    'sells', (select jsonb_agg(coalesce(round(sold.n::numeric / nullif(have.n, 0), 2), 0) order by d.i) from generate_series(0, 6) d(i) left join have on have.dow = d.i left join sold on sold.dow = d.i))
  from w, s, x, mo, k;
$$;

-- Everything the Pricing tab needs beside the card, in one read. Finance sees the settings and the costs, never a guest.
create function public.pricing_desk_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_mgr boolean; v_pol jsonb;
begin
  v_mgr := coalesce(public.current_staff_authorized('publish_rate_policy', p_property_id), false);
  if auth.uid() is null or not (v_mgr or coalesce(public.current_staff_authorized('read_finance', p_property_id), false)) then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  v_pol := public._booking_policy_v1();
  return jsonb_build_object('ok', true, 'settings', public._pricing_settings_v1(p_property_id), 'costs', public._pricing_costs_v1(p_property_id),
    'auto_preview', public.pricing_auto_nights_v1(p_property_id, (now() at time zone 'Asia/Manila')::date, (now() at time zone 'Asia/Manila')::date + 60, true),
    'fees', jsonb_build_object('deposit', v_pol -> 'deposit_required', 'early', v_pol -> 'early_fee_per_hour', 'late', v_pol -> 'late_fee_per_hour',
                               'can_edit', exists (select 1 from public.staff_access_profiles p where p.user_id = auth.uid() and p.role = 'owner' and p.disabled_at is null)),
    'offers', case when v_mgr then coalesce((select jsonb_agg(to_jsonb(g) - array['created_by', 'property_id'] order by g.active desc, g.last_night desc, g.created_at) from public.guest_offers g where g.property_id = p_property_id), '[]'::jsonb) end,
    'discounts', case when v_mgr then public.booking_discounts_v1(p_property_id) end);
end $$;

-- ---------------------------------------------------------------- the monthly review
-- Once a month the figures someone typed are held against the records: only what moved by more than a tenth, a bill that is not on record, a supply without a price and an old Airbnb price are listed.
-- Nothing changes until someone taps. What was kept comes back only when it moves again. "Three months" = the last three full months, never before the books started, as in the running costs.
create function public._pricing_review_v1(p_property_id uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare
  v_today date := public.manila_today(); v_m text := to_char(v_today, 'YYYY-MM'); v_b date := date_trunc('month', v_today)::date; v_a date; v_k int; c jsonb; v_set jsonb := '{}'; v_rev jsonb := '{}'; v_cfg jsonb;
  v_fig jsonb := '[]'; v_mis jsonb := '[]'; v_paid numeric; v_n int; v_from numeric; v_to numeric; v_kept numeric; v_on timestamptz; v_site jsonb; v_state text; r record; v_list numeric; v_rate record; v_start date; v_short int; v_mon jsonb;
begin
  select s.settings, s.review, s.updated_at into v_set, v_rev, v_on from public.price_advisor_settings s where s.property_id = p_property_id;
  v_set := coalesce(v_set, '{}'); v_rev := coalesce(v_rev, '{}'); c := public.advisor_costs_v1(p_property_id); v_cfg := public.bill_schedule_cfg_v1();
  select a.accounting_start into v_start from public.acct_settings a where a.property_id = p_property_id;
  v_a := greatest((v_b - interval '3 months')::date, least(coalesce(date_trunc('month', v_start)::date, '-infinity'::date), (v_b - interval '1 month')::date));
  v_k := (extract(year from v_b)::int - extract(year from v_a)::int) * 12 + extract(month from v_b)::int - extract(month from v_a)::int;

  -- new figures: what a cleaning really cost (the middle one, so a deep clean does not move it), and the stock list against a supplies figure someone typed
  select count(*), round(percentile_cont(0.5) within group (order by t.gross_amount)::numeric) into v_n, v_paid from public.transactions t
   where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.category = 'cleaning' and t.transaction_date >= v_a and t.transaction_date < v_b;
  v_list := case when coalesce((c ->> 'supplies_unpriced')::int, 0) = 0 then round((c ->> 'supplies')::numeric) end;
  for r in select * from (values ('sup', case when v_set ->> 'sup' ~ '^[0-9]{1,6}([.][0-9]+)?$' then round((v_set ->> 'sup')::numeric) end, v_list),
                                 ('clean', round((c ->> 'clean')::numeric + coalesce((c ->> 'transport')::numeric, 0)), case when v_n >= 5 then v_paid end)) t(k, f, t) loop
    v_kept := (v_rev -> 'kept' ->> r.k)::numeric;
    if r.f > 0 and r.t > 0 and abs(r.t - r.f) > r.f / 10 and (v_kept is null or abs(r.t - v_kept) > v_kept / 10) then
      v_fig := v_fig || jsonb_build_object('k', r.k, 'from', r.f, 'to', r.t, 'big', abs(r.t - r.f) > r.f / 3); -- a big jump is not in the button for all: it needs its own tap
    end if;
  end loop;

  -- bills: one a month for every bill in the bill schedule. A payment made this month counts, so a bill paid on the 2nd is not missing for long
  for r in select g.k, g.kinds, g.cats, coalesce(g.label, v_cfg -> 'bills' -> g.kinds[1] ->> 'label') label,
                  v_k * cardinality(g.kinds) - (select count(*) from public.transactions t where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.category = any (g.cats) and t.transaction_date >= v_a and t.transaction_date <= v_today)::int n
             from (values ('utilities', 'Power and water', array['electric', 'water'], array['utilities', 'electric', 'electricity', 'water']), ('internet', null, array['internet'], array['internet']),
                          ('netflix', null, array['netflix'], array['subscription', 'subscriptions'])) g(k, label, kinds, cats) loop
    v_n := greatest(0, coalesce((v_rev -> 'none' -> r.k ->> 'n')::int, 0) - coalesce((extract(year from v_b)::int - left(v_rev -> 'none' -> r.k ->> 'm', 4)::int) * 12 + extract(month from v_b)::int - right(v_rev -> 'none' -> r.k ->> 'm', 2)::int, 0)); -- "no bill" holds while those months are looked at
    if r.n > v_n then
      -- the months without their bill, by name, when they add up to the number missing; a late payment can leave them apart, and then no month is named
      select coalesce(sum(x.s), 0)::int, jsonb_agg(x.m order by x.m) filter (where x.s > 0) into v_short, v_mon from (
        select g::date m, greatest(0, cardinality(r.kinds) - (select count(*) from public.transactions t where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.category = any (r.cats)
                 and t.transaction_date >= g::date and t.transaction_date < (g + interval '1 month')::date)) s from generate_series(v_a::timestamp, (v_b - 1)::timestamp, interval '1 month') g) x;
      v_mis := v_mis || jsonb_build_object('k', r.k, 'label', r.label, 'n', r.n, 'months', case when v_short = r.n then v_mon else '[]' end, 'open', exists (select 1 from public.utility_bills u where u.property_id = p_property_id and u.kind = any (r.kinds) and u.status in ('due', 'paying')));
    end if;
  end loop;
  if coalesce(v_set ->> 'sup', '') = '' and (c ->> 'supplies_unpriced')::int > 0 and v_rev -> 'none' -> 'prices' ->> 'm' is distinct from v_m then
    v_mis := v_mis || jsonb_build_object('k', 'prices', 'n', (c ->> 'supplies_unpriced')::int);
  end if;
  select case when jsonb_typeof(a.value) = 'object' then a.value end into v_site from public.app_settings a where a.key = 'airbnb_price';
  if v_site ->> 'seen' ~ '^\d{4}-\d{2}-\d{2}$' and public.utility_safe_date_v1(v_site ->> 'seen') < v_today - 30 and v_rev -> 'none' -> 'site' ->> 'm' is distinct from v_m then
    v_mis := v_mis || jsonb_build_object('k', 'site', 'seen', v_site ->> 'seen', 'n', 1);
  end if;

  if v_rev ->> 'done' = v_m then v_state := 'done'; v_fig := '[]'; v_mis := '[]'; -- answered for this month: nothing new until the 1st
  else v_state := case when v_fig <> '[]' or v_mis <> '[]' then 'todo' when v_rev ->> 'm' = v_m then 'done' else 'none' end; end if;
  select x.effective_from, x.regular_rate into v_rate from public.cleaner_rate_schedule x where x.property_id = p_property_id and x.effective_from <= v_today order by x.effective_from desc limit 1;
  return jsonb_build_object('ok', true, 'state', v_state, 'on', v_b, 'next', (v_b + interval '1 month')::date, 'from', v_a, 'to', v_b - 1, 'figures', v_fig, 'missing', v_mis, 'undo', v_rev ? 'prev',
    'src', jsonb_build_object('clean_on', v_rate.effective_from, 'typed_on', (v_on at time zone 'Asia/Manila')::date, 'site', v_site,
      'power', (select jsonb_build_object('php', u.php_per_kwh, 'on', u.effective_from) from public.utility_rates u where u.effective_from <= v_today order by u.effective_from desc, u.created_at desc limit 1),
      'limits_on', (select (s.updated_at at time zone 'Asia/Manila')::date from public.pricing_settings s where s.property_id = p_property_id),
      'report', (select max(m.month) from public.airbnb_month_reports m where m.property_id = p_property_id)));
end $$;

create function public.pricing_review_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  if auth.uid() is null or not coalesce(public.current_staff_authorized('publish_rate_policy', p_property_id), false) then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  return public._pricing_review_v1(p_property_id);
end $$;

-- One answer: {"use": {"sup": 115}} | {"keep": {"sup": 115}} | {"none": ["internet"]} | {"undo": true}. The amounts are the ones on the screen: when a figure has moved since, nothing is saved and the new list comes back.
create function public.pricing_review_save_v1(p_answer jsonb, p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') returns jsonb
language plpgsql security definer set search_path to '' as $$
declare s public.price_advisor_settings%rowtype; v jsonb; v_set jsonb; v_rev jsonb; v_m text := to_char(public.manila_today(), 'YYYY-MM'); r record; f jsonb; v_rate numeric; v_act text;
begin
  if auth.uid() is null or not coalesce(public.current_staff_authorized('publish_rate_policy', p_property_id), false) then raise exception using errcode = '42501', message = 'pricing review denied'; end if;
  if p_answer is null or jsonb_typeof(p_answer) <> 'object' or (select count(*) from jsonb_object_keys(p_answer)) <> 1 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input'); end if;
  select k into v_act from jsonb_object_keys(p_answer) k;
  insert into public.price_advisor_settings (property_id, settings, updated_by) values (p_property_id, '{}', auth.uid()) on conflict (property_id) do nothing;
  select * into s from public.price_advisor_settings where property_id = p_property_id for update;
  v := public._pricing_review_v1(p_property_id); v_set := s.settings; v_rev := (s.review - 'prev') || jsonb_build_object('m', v_m);
  if v_act = 'undo' then
    if not s.review ? 'prev' then return jsonb_build_object('ok', false, 'outcome', 'already', 'review', v); end if;
    v_set := (v_set - array['sup', 'clean']) || jsonb_strip_nulls(jsonb_build_object('sup', s.review #> '{prev,sup}', 'clean', s.review #> '{prev,clean}')); v_rev := s.review #> '{prev,review}'; -- only what the answer changed: a figure typed since stays
  elsif v_act in ('use', 'keep') and jsonb_typeof(p_answer -> v_act) = 'object' and p_answer -> v_act <> '{}' then
    select c.regular_rate + coalesce(c.transport_rate, 0) into v_rate from public.cleaner_rate_schedule c where c.property_id = p_property_id and c.effective_from <= public.manila_today() order by c.effective_from desc limit 1;
    for r in select key, value from jsonb_each_text(p_answer -> v_act) loop
      f := (select x from jsonb_array_elements(v -> 'figures') x where x ->> 'k' = r.key);
      if f is null or r.value !~ '^[0-9]{1,6}$' or (f ->> 'to')::numeric <> r.value::numeric then return jsonb_build_object('ok', false, 'outcome', 'changed', 'review', v); end if;
      if v_act = 'keep' then v_rev := v_rev || jsonb_build_object('kept', coalesce(v_rev -> 'kept', '{}') || jsonb_build_object(r.key, r.value::numeric));
      else
        v_rev := v_rev || jsonb_build_object('kept', coalesce(v_rev -> 'kept', '{}') - r.key);
        v_set := case when r.key = 'clean' and r.value::numeric = v_rate then v_set - 'clean' else v_set || jsonb_build_object(r.key, r.value) end; -- the same as the pay rate again: follow the rate
      end if;
    end loop;
  elsif v_act = 'none' and jsonb_typeof(p_answer -> 'none') = 'array' and p_answer -> 'none' <> '[]' then
    for r in select value from jsonb_array_elements_text(p_answer -> 'none') loop
      f := (select x from jsonb_array_elements(v -> 'missing') x where x ->> 'k' = r.value);
      if f is null then return jsonb_build_object('ok', false, 'outcome', 'changed', 'review', v); end if;
      v_rev := v_rev || jsonb_build_object('none', coalesce(v_rev -> 'none', '{}') || jsonb_build_object(r.value, jsonb_build_object('n', f -> 'n', 'm', v_m)));
    end loop;
  else return jsonb_build_object('ok', false, 'outcome', 'invalid_input'); end if;
  if v_act <> 'undo' then v_rev := v_rev || jsonb_build_object('prev', jsonb_build_object('sup', s.settings -> 'sup', 'clean', s.settings -> 'clean', 'review', s.review - 'prev')); end if;
  update public.price_advisor_settings set settings = v_set, review = v_rev, updated_at = now(), updated_by = auth.uid() where property_id = p_property_id;
  v := public._pricing_review_v1(p_property_id);
  if v_act <> 'undo' and v ->> 'state' = 'done' then update public.price_advisor_settings set review = review || jsonb_build_object('done', v_m) where property_id = p_property_id; end if;
  insert into public.booking_lifecycle_events (property_id, booking_id, event_type, actor_user_id, reason, idempotency_key, before_state, after_state)
  values (p_property_id, null, 'pricing_settings_saved', auth.uid(), 'Monthly review: ' || v_act, 'prev:' || gen_random_uuid()::text, s.settings, v_set);
  return jsonb_build_object('ok', true, 'review', v, 'settings', v_set);
end $$;

-- ---------------------------------------------------------------- who may call what
revoke all on function public._pricing_settings_v1(uuid), public.pricing_settings_save_v1(jsonb, text, uuid), public._pricing_num_v1(jsonb, numeric, numeric), public._pricing_easter_v1(int), public._pricing_holiday_v1(jsonb, date),
  public.pricing_auto_nights_v1(uuid, date, date, boolean), public._pricing_stay_nights_v1(uuid, date, date), public._pricing_extras_v1(uuid, date, date, text), public.guest_offer_save_v1(jsonb, uuid),
  public.guest_offer_switch_v1(uuid, boolean), public._booking_discounts_refresh_v1(uuid), public._booking_discounts_refresh_open_v1(uuid), public._booking_discount_apply_v1(uuid), public.fn_booking_discounts(), public.fn_booking_discount_push(),
  public.booking_discounts_v1(uuid), public.booking_discount_decide_v1(uuid, text, numeric), public.booking_discount_sent_v1(uuid), public.booking_discount_upfront_v1(uuid, text), public._pricing_costs_v1(uuid), public.pricing_desk_v1(uuid),
  public._pricing_review_v1(uuid), public.pricing_review_v1(uuid), public.pricing_review_save_v1(jsonb, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.pricing_settings_save_v1(jsonb, text, uuid), public.guest_offer_save_v1(jsonb, uuid), public.guest_offer_switch_v1(uuid, boolean), public.booking_discounts_v1(uuid),
  public.booking_discount_decide_v1(uuid, text, numeric), public.booking_discount_sent_v1(uuid), public.pricing_desk_v1(uuid), public.pricing_review_v1(uuid), public.pricing_review_save_v1(jsonb, uuid) to authenticated;
grant execute on function public.booking_discount_upfront_v1(uuid, text) to service_role;

create temp table _again (l text);
insert into _again with p as (select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid id, (now() at time zone 'Asia/Manila')::date today), c as materialized (select p.*, public.get_rate_card_v1(p.id) card from p)
select 'N ' || g::date || ' ' || coalesce(
         (select (x ->> 'nightly_rate')::numeric from jsonb_array_elements(c.card -> 'promotions') x where g::date between (x ->> 'first_night')::date and (x ->> 'last_night')::date order by x ->> 'first_night' limit 1),
         (c.card -> 'auto' ->> to_char(g, 'YYYY-MM-DD'))::numeric,
         (select (u ->> 'base')::numeric from jsonb_array_elements(c.card -> 'upcoming') u where (u ->> 'effective_from')::date <= g::date order by u ->> 'effective_from' desc limit 1),
         (c.card ->> 'base')::numeric)::text || ' added ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'price', '-') || ' ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'source', '-')
  from c, generate_series(c.today::timestamp, (c.today + 399)::timestamp, interval '1 day') g;
insert into _again select 'C ' || (public.get_rate_card_v1() - array['auto', 'offers', 'fees'])::text;
insert into _again select 'F deposit ' || (x ->> 'deposit_required') || ' early ' || (x ->> 'early_fee_per_hour') || ' late ' || (x ->> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q;
insert into _again select 'B ' || left(md5(b.id::text), 10) || ' ' || b.checkin_date || ' ' || b.checkout_date || ' ' || b.status || ' total ' || coalesce(b.total_amount::text, '-') || ' down ' || coalesce(b.deposit_amount::text, '-')
       || ' deposit ' || coalesce(b.security_deposit_required::text, '-') || ' v' || coalesce(b.folio_version::text, '-')
       || ' lines ' || (select count(*) || '/' || coalesce(sum(a.amount_delta), 0) from public.booking_adjustments a where a.booking_id = b.id)
       || ' paid ' || (select count(*) || '/' || coalesce(sum(y.amount), 0) from public.booking_payments y where y.booking_id = b.id and y.voided_at is null)
       || ' money ' || md5(coalesce(public._folio_money_v1(b.id)::text, ''))
  from public.booking_inquiries b;
insert into _again select 'T ' || to_char(t.transaction_date, 'YYYY-MM') || ' ' || t.txn_type || ' ' || count(*) || ' ' || sum(t.gross_amount) from public.transactions t group by to_char(t.transaction_date, 'YYYY-MM'), t.txn_type;
select ok(not exists (select l from _with except all select l from _again) and not exists (select l from _again except all select l from _with), 'applied again after the undo, everything is the same');
select is((select count(*)::int from public.booking_discounts), 0, 'and still no discount on any booking');
select * from finish();
rollback;
