-- undo-pricing-db.sql: takes 20270205 and then 20270204 back in ONE transaction (the two files of supabase/rollbacks, word for word), and removes their two ledger rows so a later apply is not skipped.
-- Run it with scripts/migrations/run-sql-on-host.sh, AFTER the Staff app, the site and the functions are back. Only when a live check fails.
begin;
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


do $$ begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute $q$delete from supabase_migrations.schema_migrations where version in ('20270204000000', '20270205000000')$q$;
  end if;
end $$;
commit;
