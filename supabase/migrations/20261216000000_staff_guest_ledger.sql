-- Release staff_guest_ledger_20261216 (lane BQ1, Phase B / M8 "guest ledger view"). Plan: docs/guest-flow-review-20261129/phase-b-plan.md 4.1.
--   staff_guest_ledger_v1(property, guest_id, booking_id)   ONE read RPC for the Staff guest card "Stays" card, the day-sheet Payments block and the
--       Log a booking result. Exactly one of the two ids. Signed-in staff with manage_operations on the property, else 42501.
--       Stays = Airbnb reservations not cancelled + direct bookings confirmed (the two sources of staff_guest_card_v1), no date filter, newest check-in
--       first, at most 12 (stay_count is the full count; truncated says when more exist).
--       Money (total, paid, owed, deposit_paid, payments, proof) is filled only for a DIRECT stay and only when the caller also holds manage_booking
--       (the rule on booking_payments); otherwise `money` is false and those keys are null. An Airbnb stay never carries money (Lloyd 2026-11-29): all null.
--       One rule for money: _booking_payment_totals_v1(booking, false); one clock rule: stay_phase_v1 (D-443). Nothing is added up here except the
--       count of live stay payment rows and the sum of live security-deposit rows (a deposit is never part of paid).
--       Never in the answer: names, phones, references, ID paths, receipt text.
--       Outcomes (jsonb): ok true | invalid_input (not exactly one id) | not_found (guest not at the property, or booking not a direct booking at it)
--                         | no_guest (the direct booking has no guest yet).
-- No existing function is replaced, so there is no md5 guard on a body; a presence guard (55000) stops the apply if a helper this reads is missing.
-- Grants stated in full (ML-21: production default privileges open new functions to anon): execute for authenticated only.
-- No begin/commit (the runner wraps it). Rollback: supabase/rollbacks/20261216_staff_guest_ledger.sql.

do $guard$
begin
  if to_regprocedure('public._booking_payment_totals_v1(uuid,boolean)') is null
     or to_regprocedure('public.stay_phase_v1(date,date,time without time zone,time without time zone,timestamp without time zone)') is null
     or to_regprocedure('public.staff_may_see_guest_id_v1(uuid)') is null
     or to_regprocedure('public.current_staff_authorized(text,uuid)') is null then
    raise exception '20261216000000_staff_guest_ledger.sql: a helper function is missing (booking_payments 20261214 or turnover_who_is_inside 20261213 not applied); nothing changed'
      using errcode = '55000';
  end if;
end $guard$;

create or replace function public.staff_guest_ledger_v1(p_property_id uuid, p_guest_id uuid default null, p_booking_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_guest uuid;
  v_money boolean;
  v_count integer;
  v_stays jsonb;
  v_on_file boolean;
begin
  if auth.uid() is null or p_property_id is null or not coalesce(public.current_staff_authorized('manage_operations', p_property_id), false) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  -- exactly one of the two ids
  if (p_guest_id is null) = (p_booking_id is null) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input');
  end if;

  if p_booking_id is not null then
    select b.guest_id into v_guest from public.booking_inquiries b
     where b.id = p_booking_id and b.source = 'direct' and b.property_id = p_property_id;
    if not found then
      return jsonb_build_object('ok', false, 'outcome', 'not_found');
    end if;
    if v_guest is null then
      return jsonb_build_object('ok', false, 'outcome', 'no_guest');
    end if;
  else
    select g.id into v_guest from public.guests g where g.id = p_guest_id and g.property_id = p_property_id;
    if not found then
      return jsonb_build_object('ok', false, 'outcome', 'not_found');
    end if;
  end if;

  v_money := coalesce(public.current_staff_authorized('manage_booking', p_property_id), false);

  with s as (
    select 'airbnb'::text as source, a.id as ref_id, null::uuid as booking_id, a.checkin_date, a.checkout_date,
           coalesce(a.nights, a.checkout_date - a.checkin_date) as nights
      from public.airbnb_reservations a
     where a.guest_id = v_guest and a.property_id = p_property_id and a.status is distinct from 'cancelled'
    union all
    select 'direct'::text, b.id, b.id, b.checkin_date, b.checkout_date, coalesce(b.nights, b.checkout_date - b.checkin_date)
      from public.booking_inquiries b
     where b.guest_id = v_guest and b.property_id = p_property_id and b.source = 'direct' and b.status = 'confirmed'
  ), top as (
    select * from s order by checkin_date desc, checkout_date desc, source, ref_id limit 12
  )
  select (select count(*) from s),
         coalesce((select jsonb_agg(x.j order by x.checkin_date desc, x.checkout_date desc, x.source, x.ref_id)
                     from (
                       select t.checkin_date, t.checkout_date, t.source, t.ref_id,
                              jsonb_build_object(
                                'source', t.source,
                                'booking_id', t.booking_id,
                                'uid', cal.uid,
                                'checkin_date', t.checkin_date,
                                'checkout_date', t.checkout_date,
                                'nights', t.nights,
                                'phase', public.stay_phase_v1(t.checkin_date, t.checkout_date, cal.checkin_time, cal.checkout_time),
                                'total',        case when v_money and t.source = 'direct' then m.j -> 'total' end,
                                'paid',         case when v_money and t.source = 'direct' then m.j -> 'paid' end,
                                'owed',         case when v_money and t.source = 'direct' then m.j -> 'owed' end,
                                'deposit_paid', case when v_money and t.source = 'direct' then to_jsonb(pm.deposit) end,
                                'payments',     case when v_money and t.source = 'direct' then to_jsonb(pm.pays) end,
                                'proof',        case when v_money and t.source = 'direct' and pr.id is not null
                                                     then jsonb_build_object('payment_id', pr.id, 'path', pr.proof_path) end) as j
                         from top t
                         -- the calendar row of the stay: both live uid shapes for a direct stay, the linked row for an Airbnb stay
                         left join lateral (
                           select c.uid, c.checkin_time, c.checkout_time from (
                             select e.uid, e.status, e.checkin_time, e.checkout_time from public.calendar_events e
                              where t.source = 'direct' and e.property_id = p_property_id
                                and e.uid = any (array['direct:' || t.ref_id::text, 'cascade-direct-' || t.ref_id::text])
                             union all
                             select e.uid, e.status, e.checkin_time, e.checkout_time from public.calendar_events e
                              where t.source = 'airbnb' and e.property_id = p_property_id and e.linked_reservation_id = t.ref_id) c
                           order by coalesce(c.status = 'confirmed', false) desc, (c.uid like 'direct:%') desc, c.uid limit 1) cal on true
                         left join lateral (select public._booking_payment_totals_v1(t.booking_id, false) as j
                                             where v_money and t.source = 'direct') m on true
                         left join lateral (select count(*) filter (where p.kind = 'stay')::int as pays,
                                                   coalesce(sum(p.amount) filter (where p.kind = 'security_deposit'), 0)::numeric(12,2) as deposit
                                              from public.booking_payments p
                                             where p.booking_id = t.booking_id and p.voided_at is null
                                               and v_money and t.source = 'direct') pm on true
                         left join lateral (select p.id, p.proof_path from public.booking_payments p
                                             where p.booking_id = t.booking_id and p.voided_at is null and p.proof_path is not null
                                               and v_money and t.source = 'direct'
                                             order by p.created_at desc, p.id desc limit 1) pr on true
                     ) x), '[]'::jsonb)
    into v_count, v_stays;

  -- the profile flag, or any companion row with a photo: the rule Staff already uses
  select coalesce((select d.id_on_file from public.guest_profile_details d where d.guest_id = v_guest), false)
         or exists (select 1 from public.guest_companions c where c.guest_id = v_guest and c.id_photo_path is not null)
    into v_on_file;

  return jsonb_build_object(
    'ok', true,
    'guest_id', v_guest,
    'money', v_money,
    'id', jsonb_build_object('on_file', v_on_file, 'may_add', coalesce(public.staff_may_see_guest_id_v1(p_property_id), false)),
    'stay_count', v_count,
    'truncated', v_count > 12,
    'stays', v_stays);
end $$;
revoke all on function public.staff_guest_ledger_v1(uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_guest_ledger_v1(uuid, uuid, uuid) to authenticated;
comment on function public.staff_guest_ledger_v1(uuid, uuid, uuid) is
  'Staff (manage_operations): one guest''s stays, newest first, at most 12, for the guest card, the Payments block and Log a booking. Money only for a direct stay and only with manage_booking; an Airbnb stay carries none. No names, phones, references or ID paths.';
