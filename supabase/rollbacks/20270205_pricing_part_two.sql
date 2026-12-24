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
