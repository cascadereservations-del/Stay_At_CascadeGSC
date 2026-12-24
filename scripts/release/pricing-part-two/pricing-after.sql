-- pricing-after.sql: read-only, right after pricing_part_two. Every line must read ok. It shows that the change started nothing by itself and that the rules start as the owner set them.
-- Usage note: "since" is one hour back; the M lines are only counts, for reading, and hold no text and no names.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
with s as (select public._pricing_settings_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') v)
select case when ok then 'ok    ' else 'FAIL  ' end || what from s, lateral (values
  (1, 'no setting saved, no promotion, no discount on any booking', (select count(*) from public.pricing_settings) = 0 and (select count(*) from public.guest_offers) = 0 and (select count(*) from public.booking_discounts) = 0),
  (2, 'Automatic is not on, and no night has an automatic price', v ->> 'mode' = 'suggest' and public.get_rate_card_v1() -> 'auto' = '{}'::jsonb),
  (3, 'every raise and cut starts off', not (v #>> '{weekend,on}')::boolean and not (v #>> '{holiday,on}')::boolean and not (v #>> '{soon,on}')::boolean and not (v #>> '{beside,on}')::boolean),
  (4, 'only VIP applies by itself, at 5%, and 5% is the most', v -> 'auto_tiers' = '["vip"]'::jsonb and v #> '{tiers,vip}' = '{"on": true, "pct": 5}'::jsonb and (v ->> 'tier_max')::numeric = 5),
  (5, 'Regular is 3% and waits for a yes; Returning has none', v #> '{tiers,regular}' = '{"on": true, "pct": 3}'::jsonb and not v -> 'auto_tiers' ? 'regular' and not (v #>> '{tiers,returning,on}')::boolean),
  (6, 'the site is told of no promotion', public.get_rate_card_v1() -> 'offers' = '[]'::jsonb),
  (7, 'the fees on the card are the ones in the settings', public.get_rate_card_v1() -> 'fees' = (select jsonb_build_object('deposit', x -> 'deposit_required', 'early', x -> 'early_fee_per_hour', 'late', x -> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q)),
  (8, 'no earnings figures loaded, no Advisor figure typed', (select count(*) from public.airbnb_month_reports) = 0 and (select count(*) from public.price_advisor_settings) = 0),
  (9, 'the change wrote no history line', not exists (select 1 from public.booking_lifecycle_events e where e.event_type in ('pricing_settings_saved', 'guest_offer_saved', 'booking_discount_decided')))
) as t(n, what, ok) order by n;
select 'M queued ' || event_type || ' ' || count(*) from public.automation_outbox where created_at > now() - interval '1 hour' group by event_type order by 1;
select 'M guest message ' || message_key || ' ' || channel || ' ' || status || ' ' || count(*) from public.guest_message_log where created_at > now() - interval '1 hour' group by message_key, channel, status order by 1;
select 'M chat ' || direction || ' ' || sender_kind || ' ' || count(*) from public.guest_conversation_messages where created_at > now() - interval '1 hour' group by direction, sender_kind order by 1;
rollback;
