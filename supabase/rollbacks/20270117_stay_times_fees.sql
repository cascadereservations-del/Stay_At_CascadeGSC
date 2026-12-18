-- Rollback for release stay_times_fees_20270117 (supabase/migrations/20270117000000_stay_times_fees.sql).
-- Drops the three triggers and every function the release added, and puts the booking_folio bodies of _booking_policy_v1, booking_policy_set_v1 and
-- staff_booking_folio_v1 back (md5 checked before and after). Data stays: booking_payments.adjustment_id (and who/why), the requested times on
-- booking_inquiries, the times on calendar_events, the stay_time_changes log and every fee line already written (they are real money lines; reverse one
-- with booking_charge_reverse_v1 if it should go). A cap the owner saved (early_max_hours, late_max_hours) stays in app_settings.booking_policy and is
-- ignored by the old bodies. Roll the edge functions back first, so nothing calls the dropped RPCs. One transaction: any refusal changes nothing.
begin;
do $r$
declare v text;
begin
  if to_regprocedure('public._stay_time_fees_add_v1(uuid)') is null then
    raise exception using errcode = '55000', message = 'stay_times_fees rollback: _stay_time_fees_add_v1 is missing, so the release is not applied here (nothing to roll back)';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = 'public._booking_policy_v1()'::regprocedure;
  if v not in ('c74106f730df12a1c576366d70b1eb38', '8781e11204ac6a34f917ce29636c8c47') then
    raise exception using errcode = '55000', message = 'stay_times_fees rollback: _booking_policy_v1 was changed after the release: compare it by hand before rolling back';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = 'public.booking_policy_set_v1(text,jsonb,text)'::regprocedure;
  if v not in ('73836b24f6bfd226128e848d6eb0b1a7', 'cc0b592a064efdce98935d680774273e') then
    raise exception using errcode = '55000', message = 'stay_times_fees rollback: booking_policy_set_v1 was changed after the release: compare it by hand before rolling back';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = 'public.staff_booking_folio_v1(uuid,uuid,text)'::regprocedure;
  if v not in ('26365ab47ff583a8d93e86b6ee6bdcd1', 'f51ea7b6679d76fbcb46488bbfb71f0d') then
    raise exception using errcode = '55000', message = 'stay_times_fees rollback: staff_booking_folio_v1 was changed after the release: compare it by hand before rolling back';
  end if;
end $r$;

drop trigger if exists booking_add_stay_time_fees on public.booking_inquiries;
drop trigger if exists calendar_direct_stay_times on public.calendar_events;
drop trigger if exists booking_payment_adjustment_guard on public.booking_payments;
drop function if exists public.fn_booking_stay_time_fees();
drop function if exists public.fn_calendar_direct_stay_times();
drop function if exists public.fn_booking_payment_adjustment_guard();
drop function if exists public._stay_time_fees_add_v1(uuid);
drop function if exists public.booking_payment_link_v1(uuid, uuid, text);
drop function if exists public.booking_times_set_v1(uuid, text, time, time, text, text);
drop function if exists public.airbnb_stay_times_set_v1(uuid, date, date, time, time);
drop function if exists public.stay_time_quote_v1(date, date, uuid);
drop function if exists public._stay_extra_hours_v1(time, boolean);
drop function if exists public._stay_time_window_v1(date, date, text, uuid);
drop function if exists public._stay_house_time_v1(text);

create or replace function public._booking_policy_v1()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'extension_price_source', 'rate_card', 'price_override_allowed', true, 'free_change_counts', 'checkin_move',
    'unused_night_refund_pct_late', 50, 'unused_night_refund_pct_early', 100, 'extension_due', 'before_original_checkout',
    'extension_same_booking', true, 'host_cancel_refund_pct', 100, 'damage_from_deposit', true, 'damage_photo_required', true,
    'damage_above_deposit_needs', 'owner', 'discount_limit_pct_admin', 10, 'discount_limit_pct_owner', 100, 'off_account_discount_pct', 0,
    'extra_guest_fee', 0, 'guests_included', 3, 'max_guests', 4, 'long_stay_reminder_days', 3, 'balance_due_days_before', 1,
    'cancel_keep_rule', 'least_paid_or_share', 'no_show_after_time', '12:00', 'no_show_day_offset', 1, 'rounding', 'down_to_peso',
    'max_stay_nights', 90, 'reopen_window_hours', 24, 'deposit_return_before_checkout', false,
    'late_cancel_keep_pct', 50, 'no_show_keep_pct', 50, 'free_cancel_days', 5, 'grace_hours', 24, 'grace_min_days', 7,
    'free_changes', 1, 'free_change_min_days', 5, 'calamity_refund_pct', 100, 'deposit_required', 800, 'deposit_return_business_days', 3,
    'early_fee_per_hour', 100, 'late_fee_per_hour', 200, 'fee_waiver_allowed', true,
    'tier_free_hours', jsonb_build_object('returning', 1, 'regular', 2, 'vip', 2), 'long_stay_min_nights', 28, 'policy_version', 1)
  || coalesce((select (a.value - '_history') from public.app_settings a where a.key = 'booking_policy' and jsonb_typeof(a.value) = 'object'), '{}'::jsonb);
$$;
revoke all on function public._booking_policy_v1() from public, anon, authenticated, service_role;

create or replace function public.booking_policy_set_v1(p_key text, p_value jsonb, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_ok boolean;
  v_defaults jsonb := public._booking_policy_v1();
  v_old jsonb;
  v_hist jsonb;
  v_num numeric;
begin
  if auth.uid() is null or not exists (
       select 1 from public.staff_access_profiles p
        where p.user_id = auth.uid() and p.role = 'owner' and p.disabled_at is null
          and public.staff_access_allowed(p.role, 'manage_booking', p.disabled_at, auth.jwt() ->> 'aal')) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if p_reason is null or char_length(btrim(p_reason)) < 3 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason'); end if;
  if p_key is null or p_key = 'policy_version' or p_key like '\_%' or not (v_defaults ? p_key) or p_value is null then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'key');
  end if;
  v_ok := case
    when p_key in ('price_override_allowed', 'extension_same_booking', 'damage_from_deposit', 'damage_photo_required', 'deposit_return_before_checkout', 'fee_waiver_allowed')
      then jsonb_typeof(p_value) = 'boolean'
    when p_key in ('extension_price_source') then p_value in ('"rate_card"'::jsonb)
    when p_key = 'free_change_counts' then p_value in ('"checkin_move"'::jsonb, '"any"'::jsonb)
    when p_key = 'extension_due' then p_value in ('"before_original_checkout"'::jsonb, '"at_checkin"'::jsonb, '"at_checkout"'::jsonb)
    when p_key = 'damage_above_deposit_needs' then p_value in ('"owner"'::jsonb, '"admin"'::jsonb)
    when p_key = 'cancel_keep_rule' then p_value in ('"least_paid_or_share"'::jsonb)
    when p_key = 'rounding' then p_value in ('"down_to_peso"'::jsonb)
    when p_key = 'no_show_after_time' then case when jsonb_typeof(p_value) = 'string' then (p_value #>> '{}') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' else false end
    when p_key = 'tier_free_hours' then jsonb_typeof(p_value) = 'object' and p_value ?& array['returning', 'regular', 'vip']
         and (select bool_and(case when jsonb_typeof(e.value) = 'number' then (e.value #>> '{}')::numeric between 0 and 24 else false end) from jsonb_each(p_value) e)
    when p_key like '%\_pct%' then case when jsonb_typeof(p_value) = 'number' then (p_value #>> '{}')::numeric between 0 and 100 else false end
    when p_key in ('free_cancel_days', 'grace_hours', 'grace_min_days', 'free_changes', 'free_change_min_days', 'max_stay_nights', 'reopen_window_hours',
                   'guests_included', 'max_guests', 'long_stay_reminder_days', 'balance_due_days_before', 'no_show_day_offset',
                   'deposit_return_business_days', 'long_stay_min_nights')
      then case when jsonb_typeof(p_value) = 'number' then (p_value #>> '{}') ~ '^[0-9]{1,4}$' else false end
    when p_key in ('deposit_required', 'early_fee_per_hour', 'late_fee_per_hour', 'extra_guest_fee')
      then case when jsonb_typeof(p_value) = 'number' then (p_value #>> '{}')::numeric between 0 and 100000 else false end
    else false end;
  if not coalesce(v_ok, false) then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'value'); end if;
  if p_key = 'max_stay_nights' and (p_value #>> '{}')::int < 1 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'value'); end if;

  select a.value into v_old from public.app_settings a where a.key = 'booking_policy' for update;
  if v_old is null then
    insert into public.app_settings(key, value) values ('booking_policy', '{"policy_version": 1}'::jsonb) on conflict (key) do nothing;
    v_old := '{"policy_version": 1}'::jsonb;
  end if;
  v_hist := coalesce(v_old -> '_history', '[]'::jsonb);
  v_hist := (select coalesce(jsonb_agg(e.value order by e.ord), '[]'::jsonb) from jsonb_array_elements(
              v_hist || jsonb_build_array(jsonb_build_object('key', p_key, 'old', v_defaults -> p_key, 'new', p_value, 'reason', left(btrim(p_reason), 300),
                                                              'by', auth.uid(), 'at', now())))
              with ordinality e(value, ord) where e.ord > jsonb_array_length(v_hist) + 1 - 20);
  begin
    update public.app_settings set value = jsonb_set(jsonb_set(v_old, array[p_key], p_value), '{_history}', v_hist), updated_at = now() where key = 'booking_policy';
  exception when others then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
  end;
  return jsonb_build_object('ok', true, 'outcome', 'saved', 'key', p_key, 'value', p_value);
end $$;
revoke all on function public.booking_policy_set_v1(text, jsonb, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_policy_set_v1(text, jsonb, text) to authenticated;

create or replace function public.staff_booking_folio_v1(p_property_id uuid, p_booking_id uuid default null, p_uid text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_money boolean;
  v_role text;
  v_id uuid;
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_now timestamp := (now() at time zone 'Asia/Manila');
  v_pol jsonb := public._booking_policy_v1();
  b public.booking_inquiries%rowtype;
  ce public.calendar_events%rowtype;
  m jsonb;
  v_phase text;
  v_closed boolean;
  v_cin time; v_cout time;
  v_uid text; v_sc bigint; v_sv bigint; v_prior text;
  v_before int; v_after int;
  v_rel public.booking_adjustments%rowtype;
  v_noshow timestamp;
  v_can jsonb;
  v_flags jsonb;
  v_unc jsonb;
  v_base numeric; v_used numeric; v_limit numeric; v_pct numeric;
  v_refund_ok boolean;
  v_tier text;
  v_out jsonb;
begin
  if auth.uid() is null or p_property_id is null or not coalesce(public.current_staff_authorized('manage_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if p_booking_id is null and nullif(btrim(coalesce(p_uid, '')), '') is null then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'booking_id');
  end if;
  v_money := coalesce(public.current_staff_authorized('manage_booking', p_property_id), false);
  v_role := public._folio_role_v1(p_property_id, 'manage_operations');

  v_id := p_booking_id;
  if v_id is null and p_uid ~ '^(direct:|cascade-direct-)[0-9a-fA-F-]{36}$' then
    v_id := substring(p_uid from '[0-9a-fA-F-]{36}$')::uuid;
  end if;
  if v_id is not null then
    select * into b from public.booking_inquiries where id = v_id and property_id = p_property_id and source = 'direct';
  end if;

  if b.id is null then
    -- an Airbnb stay: read only, no money
    select * into ce from public.calendar_events c
     where c.property_id = p_property_id and c.uid = p_uid and c.source = 'airbnb' and c.status in ('confirmed', 'blocked') limit 1;
    if ce.id is null then return jsonb_build_object('ok', false, 'outcome', 'not_found'); end if;
    v_phase := public.stay_phase_v1(ce.checkin_date, ce.checkout_date, ce.checkin_time, ce.checkout_time, null);
    select s.guest_count, s.version into v_sc, v_sv from public.stay_staying s where s.property_id = p_property_id and s.stay_uid = ce.uid;
    return jsonb_build_object('ok', true, 'outcome', 'folio', 'kind', 'airbnb', 'money', false, 'folio_version', 0,
      'booking', jsonb_build_object('id', ce.id, 'ref', upper(left(ce.uid, 8)), 'uid', ce.uid, 'status', ce.status, 'channel', 'Airbnb',
                  'checkin', ce.checkin_date, 'checkout', ce.checkout_date, 'nights', ce.checkout_date - ce.checkin_date, 'phase', v_phase,
                  'pax', null, 'staying', v_phase = 'inside' and ce.status = 'confirmed', 'staying_count', v_sc, 'staying_version', v_sv, 'guest_id', null, 'guest_name', ce.guest_name, 'chain', null),
      'can', jsonb_build_object('change_dates', false, 'extend', false, 'shorten', false, 'cancel', false, 'no_show', false, 'no_show_from', null,
                  'reopen', false, 'reopen_until', null, 'add_charge', false, 'add_discount', false, 'discount_limit', 0, 'apply_deposit', false,
                  'return_deposit', false, 'record_refund', false, 'confirm', false, 'decline', false),
      'flags', jsonb_build_object('needs_review', false, 'changed_outside', false, 'airbnb_nights_uncovered', '[]'::jsonb));
  end if;

  select ce2.uid, ce2.checkin_time, ce2.checkout_time into v_uid, v_cin, v_cout from public.calendar_events ce2
   where ce2.property_id = b.property_id and ce2.uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text)
   order by (ce2.status = 'confirmed') desc, (ce2.uid like 'cascade-direct-%') desc limit 1;
  v_uid := coalesce(v_uid, 'direct:' || b.id::text);
  select s.guest_count, s.version into v_sc, v_sv from public.stay_staying s where s.property_id = b.property_id and s.stay_uid = v_uid;
  v_phase := public.stay_phase_v1(b.checkin_date, b.checkout_date, v_cin, v_cout, null);
  v_closed := b.status in ('cancelled', 'declined', 'expired', 'no_show');
  m := public._folio_money_v1(b.id);
  v_noshow := (b.checkin_date + coalesce((v_pol ->> 'no_show_day_offset')::int, 1))::timestamp + coalesce((v_pol ->> 'no_show_after_time')::time, time '12:00');

  select count(*) - 1 into v_before from (with recursive pv as (
      select o.id, o.checkin_date from public.booking_inquiries o where o.id = b.id
      union all
      select o.id, o.checkin_date from public.booking_inquiries o join pv on o.checkout_date = pv.checkin_date
       where o.property_id = b.property_id and o.source = 'direct' and o.status = 'confirmed'
         and ((o.guest_id is not null and o.guest_id = b.guest_id)
              or (o.guest_phone is not null and o.guest_phone = b.guest_phone and nullif(lower(btrim(coalesce(o.guest_email, ''))), '') is not null
                  and lower(btrim(o.guest_email)) = lower(btrim(coalesce(b.guest_email, ''))))))
    select 1 from pv) q;
  select count(*) - 1 into v_after from (with recursive nx as (
      select o.id, o.checkout_date from public.booking_inquiries o where o.id = b.id
      union all
      select o.id, o.checkout_date from public.booking_inquiries o join nx on o.checkin_date = nx.checkout_date
       where o.property_id = b.property_id and o.source = 'direct' and o.status = 'confirmed'
         and ((o.guest_id is not null and o.guest_id = b.guest_id)
              or (o.guest_phone is not null and o.guest_phone = b.guest_phone and nullif(lower(btrim(coalesce(o.guest_email, ''))), '') is not null
                  and lower(btrim(o.guest_email)) = lower(btrim(coalesce(b.guest_email, ''))))))
    select 1 from nx) q;

  select coalesce(jsonb_agg(g.n order by g.n), '[]'::jsonb) into v_unc
    from (select b.checkin_date + x.i as n from generate_series(0, greatest(b.checkout_date - b.checkin_date - 1, 0)) x(i)) g
   where b.status in ('pending', 'confirmed') and g.n >= v_today
     and not exists (select 1 from public.calendar_events c where c.property_id = b.property_id and c.source = 'airbnb' and c.status in ('blocked', 'confirmed')
                        and c.checkin_date <= g.n and c.checkout_date > g.n);

  -- the latest cancel made through the sheet, still in force
  select a.* into v_rel from public.booking_adjustments a
   where a.booking_id = b.id and a.kind = 'cancellation_release' and a.policy_clause is distinct from 'outside_sheet'
     and not exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id)
   order by a.created_at desc limit 1;
  -- a cancel is undone only when the booking was confirmed before it (a pending request that was cancelled is not brought back as confirmed)
  select e.before_state ->> 'status' into v_prior from public.booking_lifecycle_events e where e.id = v_rel.lifecycle_event_id;

  v_refund_ok := v_money and coalesce(public.current_staff_authorized('approve_refund', b.property_id), false);
  select g.tier into v_tier from public.guests g where g.id = b.guest_id;

  -- discount room: admin and owner limits are a share of the stay lines before discounts
  select coalesce(sum(a.amount_delta) filter (where not a.is_extra and a.kind <> 'discount'
                                                    and a.kind not in ('cancellation_release', 'cancellation_fee', 'no_show_fee')), 0),
         coalesce(-sum(a.amount_delta) filter (where a.kind = 'discount' and not a.is_extra), 0)
    into v_base, v_used from public.booking_adjustments a where a.booking_id = b.id;
  v_pct := case when v_role = 'owner' then (v_pol ->> 'discount_limit_pct_owner')::numeric else (v_pol ->> 'discount_limit_pct_admin')::numeric end;
  v_limit := greatest(public._folio_floor_v1(v_base * v_pct / 100) - v_used, 0);

  v_can := jsonb_build_object(
    'change_dates', v_money and b.status in ('pending', 'confirmed') and v_phase <> 'departed',
    'extend', v_money and b.status = 'confirmed' and v_phase <> 'departed',
    'shorten', v_money and b.status = 'confirmed' and v_phase <> 'departed' and b.checkout_date - b.checkin_date > 1,
    'cancel', v_money and b.status in ('pending', 'confirmed'),
    'no_show', v_money and b.status = 'confirmed' and v_now >= v_noshow,
    'no_show_from', v_noshow,
    'reopen', v_money and b.status = 'cancelled' and v_rel.id is not null and v_prior = 'confirmed'
              and now() < v_rel.created_at + make_interval(hours => coalesce((v_pol ->> 'reopen_window_hours')::int, 24))
              and not exists (select 1 from public.booking_payments p where p.booking_id = b.id and p.direction = 'out'
                                 and p.kind in ('refund', 'deposit_return') and p.voided_at is null and p.created_at >= v_rel.created_at),
    'reopen_until', case when v_rel.id is not null then v_rel.created_at + make_interval(hours => coalesce((v_pol ->> 'reopen_window_hours')::int, 24)) end,
    'add_charge', v_money and b.status = 'confirmed',
    'add_discount', v_money and b.status in ('pending', 'confirmed') and v_limit > 0,
    'discount_limit', v_limit,
    'apply_deposit', v_money and b.status = 'confirmed' and (m ->> 'owed')::numeric > 0 and (m ->> 'deposit_held')::numeric > 0,
    'return_deposit', v_money and (m ->> 'deposit_held')::numeric > 0 and (m ->> 'owed')::numeric = 0
                      and (v_closed or v_today >= b.checkout_date or coalesce((v_pol ->> 'deposit_return_before_checkout')::boolean, false)),
    'record_refund', v_refund_ok and (m ->> 'credit')::numeric > 0,
    'confirm', v_money and b.status = 'pending',
    'decline', v_money and b.status = 'pending');
  v_flags := jsonb_build_object(
    'needs_review', v_closed and exists (select 1 from public.booking_payments p where p.booking_id = b.id and p.direction = 'in' and p.voided_at is null)
                    and not exists (select 1 from public.booking_adjustments a where a.booking_id = b.id and a.kind = 'cancellation_release'),
    'changed_outside', exists (select 1 from public.booking_adjustments a where a.booking_id = b.id and a.policy_clause in ('outside_sheet', 'policy:outside')),
    'airbnb_nights_uncovered', v_unc);

  v_out := jsonb_build_object('ok', true, 'outcome', 'folio', 'kind', 'direct', 'money', v_money, 'folio_version', b.folio_version,
    'booking', jsonb_build_object('id', b.id, 'ref', upper(left(b.id::text, 8)), 'uid', v_uid, 'status', b.status,
                'channel', coalesce(b.channel, 'Direct'), 'checkin', b.checkin_date, 'checkout', b.checkout_date, 'nights', b.checkout_date - b.checkin_date,
                'phase', v_phase, 'pax', b.pax, 'staying', v_phase = 'inside' and b.status = 'confirmed', 'staying_count', v_sc, 'staying_version', v_sv, 'guest_id', b.guest_id, 'guest_name', b.guest_name,
                'chain', case when v_before + v_after > 0 then jsonb_build_object('part', v_before + 1, 'of', v_before + v_after + 1) end),
    'can', v_can, 'flags', v_flags);
  if not v_money then return v_out; end if;

  return v_out || jsonb_build_object(
    'totals', (public._folio_totals_json_v1(b.id) -> 'totals'),
    'deposit', (public._folio_totals_json_v1(b.id) -> 'deposit'),
    'due', jsonb_build_object('refund', m -> 'credit',
             'deposit_return', case when v_closed or v_today >= b.checkout_date then m -> 'deposit_held' else to_jsonb(0) end,
             'refund_method', (select p.method from public.booking_payments p where p.booking_id = b.id and p.direction = 'in' and p.kind = 'stay'
                                  and p.voided_at is null and p.method is distinct from 'deposit' order by p.created_at desc, p.id desc limit 1)),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'amount', a.amount_delta, 'nights_delta', a.nights_delta, 'reason', a.reason,
                          'policy_clause', a.policy_clause, 'actor_name', case when a.actor is null then 'System' else coalesce((select r.role from public.staff_access_profiles r where r.user_id = a.actor), 'Staff') end,
                          'at', a.created_at, 'reverses_id', a.reverses_id,
                          'reversed', exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id), 'change_id', a.change_id)
                          order by a.created_at, a.id) from public.booking_adjustments a where a.booking_id = b.id), '[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'direction', p.direction, 'kind', p.kind, 'amount', p.amount, 'method', p.method,
                          'reference', p.reference, 'on', p.received_on, 'voided', p.voided_at is not null, 'refund_of_payment_id', p.refund_of_payment_id,
                          'change_id', p.change_id) order by p.created_at, p.id) from public.booking_payments p where p.booking_id = b.id), '[]'::jsonb),
    'fees', jsonb_build_object('early_per_hour', v_pol -> 'early_fee_per_hour', 'late_per_hour', v_pol -> 'late_fee_per_hour',
              'free_hours', coalesce(v_pol -> 'tier_free_hours' -> v_tier, to_jsonb(0))),
    'damage_reports', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'at', d.created_at, 'note', d.note, 'has_photo', d.photo_path is not null)
                                  order by d.created_at desc) from (select * from public.inventory_damage_reports r where r.booking_id = b.id and r.undone_at is null
                                  order by r.created_at desc limit 10) d), '[]'::jsonb),
    'contact', jsonb_build_object('phone', b.guest_phone, 'email', b.guest_email),
    'policy', v_pol);
end $$;
revoke all on function public.staff_booking_folio_v1(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.staff_booking_folio_v1(uuid, uuid, text) to authenticated;

do $c$
begin
  if (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public._booking_policy_v1()'::regprocedure) <> '8781e11204ac6a34f917ce29636c8c47'
     or (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.booking_policy_set_v1(text,jsonb,text)'::regprocedure) <> 'cc0b592a064efdce98935d680774273e'
     or (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.staff_booking_folio_v1(uuid,uuid,text)'::regprocedure) <> 'f51ea7b6679d76fbcb46488bbfb71f0d' then
    raise exception using errcode = '55000', message = 'stay_times_fees rollback: a restored body does not match the booking_folio release';
  end if;
end $c$;
notify pgrst, 'reload schema';
commit;
