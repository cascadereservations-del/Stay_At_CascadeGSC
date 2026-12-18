-- Release stay_times_fees_20270117: early check-in and late check-out (times of a stay, the fee lines they cost, the payment that pays a fee line).
-- NOT APPLIED. Rollback: supabase/rollbacks/20270117_stay_times_fees.sql. pgTAP: supabase/tests/database/stay_times_fees.sql.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction. Expand only, and safe to run again.
--
-- WHAT IT ADDS
--   columns   booking_payments.adjustment_id (the fee line a payment pays, null = none), adjustment_linked_by, adjustment_link_reason;
--             booking_inquiries.requested_checkin_time / requested_checkout_time (what the guest asked for on the site, whole hours, null = house times).
--   table     stay_time_changes: every saved change of a stay's times (staff or the Airbnb mail), with the idempotency key of the call. RLS on; read by
--             manage_booking; no client writes.
--   policy    booking_policy keys early_max_hours = 2 and late_max_hours = 2 (the guest-facing caps: in from 12:00, out by 14:00 with the house times 14:00 / 12:00).
--             _booking_policy_v1 and booking_policy_set_v1 are replaced (md5 guarded): the folio bodies plus the two keys, whole hours 0..12.
--   helpers   _stay_house_time_v1(in|out), _stay_time_window_v1(checkin, checkout, exclude uid, property): early is open only when no other live stay
--             (Airbnb or direct row in calendar_events, not cancelled) checks out on the check-in day; late only when none checks in on the check-out day.
--   RPCs      booking_times_set_v1 (manage_booking): saves the times of one stay in calendar_events and answers the extra hours, the fee due on a direct stay
--             (hours x the policy rate; no line is written) and whether it clashes. Writes no money.
--             booking_payment_link_v1 (manage_booking): links a stay payment to a fee line, or unlinks it (null). A guard trigger keeps the link honest.
--             stay_time_quote_v1 (service_role): the window and the prices for dates, for rate-card and submit-booking.
--             airbnb_stay_times_set_v1 (service_role): the times read from an Airbnb confirmation mail, onto that stay's calendar row (never over staff times).
--   confirm   when a direct booking with requested times becomes confirmed (any path), its fee lines are written once (fee_early_checkin / fee_late_checkout,
--             policy_clause booked_on_site, hours x rate) before payment row 1 is written, and the times go onto its calendar row.
--   replaced  staff_booking_folio_v1 (md5 guarded, the full folio body plus: each line carries paid_by_payment_ids and paid, each payment its adjustment_id,
--             fees carries the two caps).
-- Grants are stated in full (ML-21: production default privileges open new tables and functions to anon).
--
-- md5 guards (md5 of prosrc with carriage returns removed). Old = the body in 20261227000000_booking_folio.sql, the last migration that sets it.
--   _booking_policy_v1()                         8781e11204ac6a34f917ce29636c8c47 -> c74106f730df12a1c576366d70b1eb38
--   booking_policy_set_v1(text,jsonb,text)       cc0b592a064efdce98935d680774273e -> 73836b24f6bfd226128e848d6eb0b1a7
--   staff_booking_folio_v1(uuid,uuid,text)       f51ea7b6679d76fbcb46488bbfb71f0d -> 26365ab47ff583a8d93e86b6ee6bdcd1

-- 0. Guards ------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record; v text;
begin
  for r in select * from (values ('public.booking_adjustments'), ('public.booking_payments'), ('public.booking_inquiries'), ('public.calendar_events'),
                                  ('public.app_settings')) t(rel) loop
    if to_regclass(r.rel) is null then raise exception using errcode = '55000', message = 'stay_times_fees: ' || r.rel || ' is missing: apply booking_folio first'; end if;
  end loop;
  for r in select * from (values ('public._folio_adj_v1(uuid,uuid,text,numeric,integer,date,date,date,date,jsonb,text,text,uuid,uuid,text,uuid)'),
                                  ('public._folio_sync_v1(uuid,text)'), ('public._folio_mark_v1(uuid)'), ('public._folio_ensure_base_v1(uuid)'),
                                  ('public._folio_role_v1(uuid,text)'), ('public._folio_totals_json_v1(uuid)'), ('public._folio_money_v1(uuid)'),
                                  ('public._booking_payment_totals_v1(uuid,boolean)'), ('public.system_task_open_v1(uuid,text,text,text,text,text)'),
                                  ('public.current_staff_authorized(text,uuid)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 'stay_times_fees: ' || r.sig || ' is missing: apply the earlier releases first'; end if;
  end loop;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public._booking_policy_v1()');
  if v is null or v not in ('8781e11204ac6a34f917ce29636c8c47', 'c74106f730df12a1c576366d70b1eb38') then
    raise exception using errcode = '55000', message = 'stay_times_fees: _booking_policy_v1 is not the body this release was cut from (md5 ' || coalesce(v, 'missing') || '): nothing was changed';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.booking_policy_set_v1(text,jsonb,text)');
  if v is null or v not in ('cc0b592a064efdce98935d680774273e', '73836b24f6bfd226128e848d6eb0b1a7') then
    raise exception using errcode = '55000', message = 'stay_times_fees: booking_policy_set_v1 is not the body this release was cut from (md5 ' || coalesce(v, 'missing') || '): nothing was changed';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.staff_booking_folio_v1(uuid,uuid,text)');
  if v is null or v not in ('f51ea7b6679d76fbcb46488bbfb71f0d', '26365ab47ff583a8d93e86b6ee6bdcd1') then
    raise exception using errcode = '55000', message = 'stay_times_fees: staff_booking_folio_v1 is not the body this release was cut from (md5 ' || coalesce(v, 'missing') || '): nothing was changed';
  end if;
  if not exists (select 1 from pg_constraint k where k.conrelid = 'public.booking_adjustments'::regclass and pg_get_constraintdef(k.oid) like '%fee_early_checkin%') then
    raise exception using errcode = '55000', message = 'stay_times_fees: booking_adjustments does not take kind fee_early_checkin (booking_folio applied?)';
  end if;
end $g$;

-- 1. Columns -----------------------------------------------------------------------------------------------------------------------------------------
alter table public.booking_payments add column if not exists adjustment_id uuid references public.booking_adjustments(id);
alter table public.booking_payments add column if not exists adjustment_linked_by uuid;
alter table public.booking_payments add column if not exists adjustment_link_reason text;
create index if not exists booking_payments_adjustment_idx on public.booking_payments (adjustment_id) where adjustment_id is not null;
comment on column public.booking_payments.adjustment_id is
  'The fee line (fee_early_checkin, fee_late_checkout, fee_other) this stay payment pays. Null = none. Set only by booking_payment_link_v1; a trigger checks it.';

alter table public.booking_inquiries add column if not exists requested_checkin_time time;
alter table public.booking_inquiries add column if not exists requested_checkout_time time;
do $c$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.booking_inquiries'::regclass and conname = 'booking_inquiries_requested_times_whole_hours') then
    alter table public.booking_inquiries add constraint booking_inquiries_requested_times_whole_hours check (
      (requested_checkin_time is null or (extract(minute from requested_checkin_time) = 0 and extract(second from requested_checkin_time) = 0))
      and (requested_checkout_time is null or (extract(minute from requested_checkout_time) = 0 and extract(second from requested_checkout_time) = 0)));
  end if;
end $c$;
comment on column public.booking_inquiries.requested_checkin_time is
  'Check-in time the guest asked for on the site (whole hours; null = the house time). On confirm the fee line is written and the time goes onto the calendar row.';
comment on column public.booking_inquiries.requested_checkout_time is
  'Check-out time the guest asked for on the site (whole hours; null = the house time). On confirm the fee line is written and the time goes onto the calendar row.';

-- 2. The log of saved stay times ---------------------------------------------------------------------------------------------------------------------
create table if not exists public.stay_time_changes (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  uid text not null,
  booking_id uuid references public.booking_inquiries(id),
  source text not null check (source in ('staff', 'airbnb_mail')),
  checkin_time_before time, checkout_time_before time,
  checkin_time_after time, checkout_time_after time,
  reason text check (reason is null or char_length(btrim(reason)) between 3 and 500),
  params text,
  actor uuid,
  idempotency_key text not null unique check (char_length(idempotency_key) between 16 and 160),
  created_at timestamptz not null default now()
);
create index if not exists stay_time_changes_uid_idx on public.stay_time_changes (property_id, uid, created_at);
comment on table public.stay_time_changes is
  'Every saved change of the check-in / check-out time of a stay: staff through booking_times_set_v1, the Airbnb mail through airbnb_stay_times_set_v1. Written only by those functions.';
alter table public.stay_time_changes enable row level security;
revoke all on table public.stay_time_changes from public, anon, authenticated, service_role;
grant select on table public.stay_time_changes to authenticated, service_role;
drop policy if exists stay_time_changes_manage_read on public.stay_time_changes;
create policy stay_time_changes_manage_read on public.stay_time_changes for select to authenticated
  using (public.current_staff_authorized('manage_booking', property_id));

-- 3. Policy: the two caps (folio bodies plus the two keys) -------------------------------------------------------------------------------------------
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
  || jsonb_build_object('early_max_hours', 2, 'late_max_hours', 2)  -- stay_times_fees: the guest-facing caps (in from 12:00, out by 14:00)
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
    when p_key in ('early_max_hours', 'late_max_hours')  -- stay_times_fees: whole hours 0..12
      then case when jsonb_typeof(p_value) = 'number' then (p_value #>> '{}') ~ '^([0-9]|1[0-2])$' else false end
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

-- 4. Helpers (internal) ------------------------------------------------------------------------------------------------------------------------------

-- 4.1 The house check-in ('in') or check-out ('out') time: app_settings house_times, else 14:00 / 12:00 (the rule of stay_phase_v1).
create or replace function public._stay_house_time_v1(p_which text)
returns time language sql stable security definer set search_path = '' as $$
  with h as (select coalesce((select s.value from public.app_settings s where s.key = 'house_times' and jsonb_typeof(s.value) = 'object'), '{}'::jsonb) v)
  select case when p_which = 'in'
              then coalesce(case when h.v ->> 'check_in' ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then (h.v ->> 'check_in')::time end, time '14:00')
              else coalesce(case when h.v ->> 'check_out' ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then (h.v ->> 'check_out')::time end, time '12:00') end
    from h;
$$;
revoke all on function public._stay_house_time_v1(text) from public, anon, authenticated, service_role;

-- 4.2 The guest-facing window for a stay. early_open: no other live stay checks out on p_checkin (and the cap is above 0); late_open: none checks in on
--     p_checkout. A live stay is an Airbnb or direct row of calendar_events that is not cancelled (a pending direct request holds its nights as blocked).
--     earliest_in / latest_out: the house time moved by the cap when open, else the house time. p_exclude_uid: the stay's own row.
create or replace function public._stay_time_window_v1(p_checkin date, p_checkout date, p_exclude_uid text default null, p_property_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_pol jsonb := public._booking_policy_v1();
  v_in time := public._stay_house_time_v1('in');
  v_out time := public._stay_house_time_v1('out');
  v_early_cap integer := least(greatest(coalesce((v_pol ->> 'early_max_hours')::integer, 2), 0), 12);
  v_late_cap integer := least(greatest(coalesce((v_pol ->> 'late_max_hours')::integer, 2), 0), 12);
  v_early boolean;
  v_late boolean;
begin
  if p_checkin is null or p_checkout is null or p_checkout <= p_checkin then return null; end if;
  v_early := v_early_cap > 0 and not exists (
    select 1 from public.calendar_events c
     where c.checkout_date = p_checkin and c.status <> 'cancelled' and c.source in ('airbnb', 'direct')
       and (p_property_id is null or c.property_id = p_property_id) and c.uid is distinct from p_exclude_uid);
  v_late := v_late_cap > 0 and not exists (
    select 1 from public.calendar_events c
     where c.checkin_date = p_checkout and c.status <> 'cancelled' and c.source in ('airbnb', 'direct')
       and (p_property_id is null or c.property_id = p_property_id) and c.uid is distinct from p_exclude_uid);
  return jsonb_build_object(
    'early_open', v_early, 'late_open', v_late,
    'earliest_in', case when v_early then v_in - make_interval(hours => v_early_cap) else v_in end,
    'latest_out', case when v_late then v_out + make_interval(hours => v_late_cap) else v_out end,
    'check_in', v_in, 'check_out', v_out, 'early_max_hours', v_early_cap, 'late_max_hours', v_late_cap);
end $$;
revoke all on function public._stay_time_window_v1(date, date, text, uuid) from public, anon, authenticated, service_role;

-- 4.3 Hours a time sits before the house check-in (p_early) or after the house check-out. 0 when null or not outside.
create or replace function public._stay_extra_hours_v1(p_time time, p_early boolean)
returns numeric language sql stable security definer set search_path = '' as $$
  select trim_scale(round(case when p_time is null then 0::numeric
              when p_early then greatest(extract(epoch from (public._stay_house_time_v1('in') - p_time)) / 3600, 0)::numeric
              else greatest(extract(epoch from (p_time - public._stay_house_time_v1('out'))) / 3600, 0)::numeric end, 2));
$$;
revoke all on function public._stay_extra_hours_v1(time, boolean) from public, anon, authenticated, service_role;

-- 5. Service functions (edge functions) --------------------------------------------------------------------------------------------------------------

-- 5.1 rate-card and submit-booking: the window and the prices for a stay's dates. service_role only.
create or replace function public.stay_time_quote_v1(p_checkin date, p_checkout date, p_property_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_pol jsonb := public._booking_policy_v1();
  w jsonb := public._stay_time_window_v1(p_checkin, p_checkout, null, p_property_id);
begin
  if w is null then return null; end if;
  return w || jsonb_build_object('early_fee_per_hour', coalesce((v_pol ->> 'early_fee_per_hour')::numeric, 0),
                                 'late_fee_per_hour', coalesce((v_pol ->> 'late_fee_per_hour')::numeric, 0));
end $$;
revoke all on function public.stay_time_quote_v1(date, date, uuid) from public, anon, authenticated, service_role;
grant execute on function public.stay_time_quote_v1(date, date, uuid) to service_role;

-- 5.2 airbnb-email-sync: the check-in / check-out time of an Airbnb confirmation mail, onto the stay's calendar row (found by its dates). A time staff
--     saved is never overwritten; a time the mail does not carry is left as it is. Fees are Airbnb's to collect: nothing is charged here. service_role only.
--     Outcomes: saved | no_change | no_times | kept_staff_times | no_stay | ambiguous
create or replace function public.airbnb_stay_times_set_v1(p_property_id uuid, p_checkin date, p_checkout date, p_checkin_time time, p_checkout_time time)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  ce public.calendar_events%rowtype;
  v_n integer;
begin
  if p_checkin_time is null and p_checkout_time is null then return jsonb_build_object('ok', true, 'outcome', 'no_times'); end if;
  if p_property_id is null or p_checkin is null or p_checkout is null then return jsonb_build_object('ok', false, 'outcome', 'no_stay'); end if;
  select count(*) into v_n from public.calendar_events c
   where c.property_id = p_property_id and c.source = 'airbnb' and c.status = 'confirmed' and c.checkin_date = p_checkin and c.checkout_date = p_checkout;
  if v_n = 0 then
    select count(*) into v_n from public.calendar_events c
     where c.property_id = p_property_id and c.source = 'airbnb' and c.status = 'blocked' and c.checkin_date = p_checkin and c.checkout_date = p_checkout;
    if v_n = 1 then
      select * into ce from public.calendar_events c
       where c.property_id = p_property_id and c.source = 'airbnb' and c.status = 'blocked' and c.checkin_date = p_checkin and c.checkout_date = p_checkout;
    end if;
  elsif v_n = 1 then
    select * into ce from public.calendar_events c
     where c.property_id = p_property_id and c.source = 'airbnb' and c.status = 'confirmed' and c.checkin_date = p_checkin and c.checkout_date = p_checkout;
  end if;
  if v_n = 0 then return jsonb_build_object('ok', false, 'outcome', 'no_stay'); end if;
  if v_n > 1 then return jsonb_build_object('ok', false, 'outcome', 'ambiguous'); end if;
  if exists (select 1 from public.stay_time_changes s where s.property_id = p_property_id and s.uid = ce.uid and s.source = 'staff') then
    return jsonb_build_object('ok', true, 'outcome', 'kept_staff_times', 'uid', ce.uid, 'checkin_time', ce.checkin_time, 'checkout_time', ce.checkout_time);
  end if;
  if coalesce(p_checkin_time, ce.checkin_time) is not distinct from ce.checkin_time and coalesce(p_checkout_time, ce.checkout_time) is not distinct from ce.checkout_time then
    return jsonb_build_object('ok', true, 'outcome', 'no_change', 'uid', ce.uid, 'checkin_time', ce.checkin_time, 'checkout_time', ce.checkout_time);
  end if;
  update public.calendar_events c
     set checkin_time = coalesce(p_checkin_time, c.checkin_time), checkout_time = coalesce(p_checkout_time, c.checkout_time)
   where c.id = ce.id;
  insert into public.stay_time_changes (property_id, uid, source, checkin_time_before, checkout_time_before, checkin_time_after, checkout_time_after,
                                        reason, idempotency_key)
  values (p_property_id, ce.uid, 'airbnb_mail', ce.checkin_time, ce.checkout_time, coalesce(p_checkin_time, ce.checkin_time), coalesce(p_checkout_time, ce.checkout_time),
          'Airbnb confirmation mail', 'airbnb_mail:' || md5(concat_ws('|', ce.uid, coalesce(p_checkin_time::text, '-'), coalesce(p_checkout_time::text, '-'))))
  on conflict (idempotency_key) do nothing;
  return jsonb_build_object('ok', true, 'outcome', 'saved', 'uid', ce.uid,
                            'checkin_time', coalesce(p_checkin_time, ce.checkin_time), 'checkout_time', coalesce(p_checkout_time, ce.checkout_time));
end $$;
revoke all on function public.airbnb_stay_times_set_v1(uuid, date, date, time, time) from public, anon, authenticated, service_role;
grant execute on function public.airbnb_stay_times_set_v1(uuid, date, date, time, time) to service_role;

-- 6. Staff RPCs --------------------------------------------------------------------------------------------------------------------------------------

-- 6.1 Save the check-in / check-out time of one stay (a direct booking by its uid direct:<id> or cascade-direct-<id>, or an Airbnb stay by its uid).
--     Times are whole or half hours; null = back to the house time. Staff may save a time that clashes with the stay next door or runs past the guest caps:
--     the answer says so (clash, beyond_caps). It writes no money: fee_due is what a direct stay would owe at the policy rate (hours x rate, nothing waived);
--     on an Airbnb stay it is null (Airbnb collects). Outcomes: saved | denied | invalid_input(field) | invalid_state(reason) | not_found
--     A reused idempotency key must carry the same request, or the answer is invalid_input(idempotency_key).
create or replace function public.booking_times_set_v1(p_property_id uuid, p_uid text, p_checkin_time time, p_checkout_time time, p_reason text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role text;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_uid text := nullif(btrim(coalesce(p_uid, '')), '');
  v_pol jsonb := public._booking_policy_v1();
  b public.booking_inquiries%rowtype;
  ce public.calendar_events%rowtype;
  v_kind text;
  v_uids text[];
  v_params text;
  v_exist public.stay_time_changes%rowtype;
  v_already boolean := false;
  v_early numeric; v_late numeric;
  v_early_rate numeric; v_late_rate numeric;
  w jsonb;
  v_fee jsonb;
begin
  if auth.uid() is null or p_property_id is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  v_role := public._folio_role_v1(p_property_id, 'manage_booking');
  if v_role is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  if v_uid is null then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'uid'); end if;
  if v_reason is null or char_length(v_reason) < 3 or char_length(v_reason) > 500 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason');
  end if;
  if p_checkin_time is not null and (extract(second from p_checkin_time) <> 0 or extract(minute from p_checkin_time) not in (0, 30)) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'checkin_time');
  end if;
  if p_checkout_time is not null and (extract(second from p_checkout_time) <> 0 or extract(minute from p_checkout_time) not in (0, 30)) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'checkout_time');
  end if;

  if v_uid ~ '^(direct:|cascade-direct-)[0-9a-fA-F-]{36}$' then
    select * into b from public.booking_inquiries
     where id = substring(v_uid from '[0-9a-fA-F-]{36}$')::uuid and property_id = p_property_id and source = 'direct';
    if b.id is null then return jsonb_build_object('ok', false, 'outcome', 'not_found'); end if;
    if b.status not in ('pending', 'confirmed') then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'status', 'status', b.status);
    end if;
    v_kind := 'direct';
    v_uids := array['direct:' || b.id::text, 'cascade-direct-' || b.id::text];
    select * into ce from public.calendar_events c
     where c.property_id = p_property_id and c.uid = any (v_uids) and c.status <> 'cancelled'
     order by (c.status = 'confirmed') desc, (c.uid like 'cascade-direct-%') desc limit 1;
  else
    select * into ce from public.calendar_events c
     where c.property_id = p_property_id and c.uid = v_uid and c.source = 'airbnb' and c.status in ('confirmed', 'blocked') limit 1;
    v_kind := 'airbnb';
    v_uids := array[v_uid];
  end if;
  if ce.id is null then return jsonb_build_object('ok', false, 'outcome', 'not_found'); end if;

  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || p_property_id::text, 0));
  v_params := md5(concat_ws('|', p_property_id::text, v_uids[1], coalesce(p_checkin_time::text, '-'), coalesce(p_checkout_time::text, '-'), lower(v_reason)));
  select * into v_exist from public.stay_time_changes where idempotency_key = p_idempotency_key;
  if found then
    if v_exist.params is distinct from v_params then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
    end if;
    v_already := true;
  else
    begin
      update public.calendar_events c set checkin_time = p_checkin_time, checkout_time = p_checkout_time
       where c.property_id = p_property_id and c.uid = any (v_uids) and c.status <> 'cancelled';
      insert into public.stay_time_changes (property_id, uid, booking_id, source, checkin_time_before, checkout_time_before, checkin_time_after,
                                            checkout_time_after, reason, params, actor, idempotency_key)
      values (p_property_id, v_uids[1], b.id, 'staff', ce.checkin_time, ce.checkout_time, p_checkin_time, p_checkout_time, v_reason, v_params,
              auth.uid(), p_idempotency_key);
    exception when others then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
    end;
  end if;
  select * into ce from public.calendar_events c where c.id = ce.id;

  v_early := public._stay_extra_hours_v1(ce.checkin_time, true);
  v_late := public._stay_extra_hours_v1(ce.checkout_time, false);
  w := public._stay_time_window_v1(ce.checkin_date, ce.checkout_date, ce.uid, p_property_id);
  if v_kind = 'direct' then
    v_early_rate := coalesce((v_pol ->> 'early_fee_per_hour')::numeric, 0);
    v_late_rate := coalesce((v_pol ->> 'late_fee_per_hour')::numeric, 0);
    v_fee := jsonb_build_object('fee_early_checkin', public._folio_floor_v1(v_early * v_early_rate), 'fee_late_checkout', public._folio_floor_v1(v_late * v_late_rate),
                                'total', public._folio_floor_v1(v_early * v_early_rate) + public._folio_floor_v1(v_late * v_late_rate),
                                'early_per_hour', v_early_rate, 'late_per_hour', v_late_rate);
  end if;
  return jsonb_build_object('ok', true, 'outcome', 'saved', 'already_processed', v_already, 'kind', v_kind, 'uid', ce.uid,
    'checkin', ce.checkin_date, 'checkout', ce.checkout_date, 'checkin_time', ce.checkin_time, 'checkout_time', ce.checkout_time,
    'house', jsonb_build_object('check_in', w -> 'check_in', 'check_out', w -> 'check_out'),
    'early_hours', v_early, 'late_hours', v_late,
    'fee_due', v_fee, 'fees_collected_by', case when v_kind = 'airbnb' then 'airbnb' else 'cascade' end,
    'clash', (v_early > 0 and not (w ->> 'early_open')::boolean) or (v_late > 0 and not (w ->> 'late_open')::boolean),
    'clash_early', v_early > 0 and not (w ->> 'early_open')::boolean, 'clash_late', v_late > 0 and not (w ->> 'late_open')::boolean,
    'beyond_caps', v_early > (w ->> 'early_max_hours')::numeric or v_late > (w ->> 'late_max_hours')::numeric,
    'window', w);
end $$;
revoke all on function public.booking_times_set_v1(uuid, text, time, time, text, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_times_set_v1(uuid, text, time, time, text, text) to authenticated;

-- 6.2 Which fee line a payment pays. The guard: a live stay payment in, a fee line (fee_early_checkin, fee_late_checkout, fee_other) of the same booking,
--     never a reversed line or a reversing one. Unlinking (null) is always allowed.
create or replace function public.fn_booking_payment_adjustment_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare a public.booking_adjustments%rowtype;
begin
  if new.adjustment_id is null then return new; end if;
  if tg_op = 'UPDATE' and new.adjustment_id is not distinct from old.adjustment_id then return new; end if;
  select * into a from public.booking_adjustments where id = new.adjustment_id;
  if a.id is null or a.booking_id is distinct from new.booking_id then
    raise exception using errcode = '23514', message = 'a payment can pay only a fee line of its own booking', hint = 'adjustment_booking';
  end if;
  if a.kind not in ('fee_early_checkin', 'fee_late_checkout', 'fee_other') then
    raise exception using errcode = '23514', message = 'a payment can be linked only to an early check-in, late check-out or other fee line', hint = 'adjustment_kind';
  end if;
  if a.reverses_id is not null or exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id) then
    raise exception using errcode = '23514', message = 'this fee line was reversed', hint = 'adjustment_reversed';
  end if;
  if new.direction is distinct from 'in' or new.kind is distinct from 'stay' or new.voided_at is not null then
    raise exception using errcode = '23514', message = 'only a live stay payment can pay a fee line', hint = 'payment_kind';
  end if;
  return new;
end $$;
revoke all on function public.fn_booking_payment_adjustment_guard() from public, anon, authenticated, service_role;
drop trigger if exists booking_payment_adjustment_guard on public.booking_payments;
create trigger booking_payment_adjustment_guard before insert or update of adjustment_id on public.booking_payments
for each row execute function public.fn_booking_payment_adjustment_guard();

-- 6.3 Link a payment to a fee line, or unlink it (p_adjustment_id null). Outcomes: linked | unlinked | no_change | denied | invalid_input(field, rule)
--     | invalid_state(reason)
create or replace function public.booking_payment_link_v1(p_payment_id uuid, p_adjustment_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  p public.booking_payments%rowtype;
  v_role text;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_hint text;
begin
  select * into p from public.booking_payments where id = p_payment_id;
  if p.id is null or auth.uid() is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  v_role := public._folio_role_v1(p.property_id, 'manage_booking');
  if v_role is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  if v_reason is null or char_length(v_reason) < 3 or char_length(v_reason) > 500 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason');
  end if;
  select * into p from public.booking_payments where id = p_payment_id for update;
  if p.voided_at is not null then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'voided'); end if;
  if p.adjustment_id is not distinct from p_adjustment_id then
    return jsonb_build_object('ok', true, 'outcome', 'no_change', 'payment_id', p.id, 'adjustment_id', p.adjustment_id) || public._folio_totals_json_v1(p.booking_id);
  end if;
  begin
    update public.booking_payments set adjustment_id = p_adjustment_id, adjustment_linked_by = auth.uid(), adjustment_link_reason = left(v_reason, 500)
     where id = p.id;
  exception when check_violation then
    get stacked diagnostics v_hint = pg_exception_hint;
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'adjustment_id', 'rule', v_hint);
  when foreign_key_violation then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'adjustment_id', 'rule', 'adjustment_booking');
  end;
  return jsonb_build_object('ok', true, 'outcome', case when p_adjustment_id is null then 'unlinked' else 'linked' end,
                            'payment_id', p.id, 'adjustment_id', p_adjustment_id) || public._folio_totals_json_v1(p.booking_id);
end $$;
revoke all on function public.booking_payment_link_v1(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_payment_link_v1(uuid, uuid, text) to authenticated;

-- 7. On confirm: the fees the guest booked on the site, and the times on the calendar row -------------------------------------------------------------

-- 7.1 Writes the fee lines of the requested times once (keys stay_times:<id>:early / :late), then copies the times onto the booking's confirmed calendar
--     row(s) where they are still empty. Runs inside the confirm, before payment row 1 (so row 1 is capped at the total with the fees). Internal.
create or replace function public._stay_time_fees_add_v1(p_booking_id uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  v_pol jsonb := public._booking_policy_v1();
  v_early numeric; v_late numeric; v_rate numeric;
  v_change uuid := gen_random_uuid();
  v_prev text := coalesce(current_setting('cascade.folio_change_id', true), '');
  v_n integer := 0;
  v_key text;
begin
  select * into b from public.booking_inquiries where id = p_booking_id;
  if b.id is null or b.source is distinct from 'direct' or b.status <> 'confirmed'
     or (b.requested_checkin_time is null and b.requested_checkout_time is null) then
    return 0;
  end if;
  update public.calendar_events c
     set checkin_time = coalesce(c.checkin_time, b.requested_checkin_time), checkout_time = coalesce(c.checkout_time, b.requested_checkout_time)
   where c.property_id = b.property_id and c.uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text) and c.status = 'confirmed'
     and ((c.checkin_time is null and b.requested_checkin_time is not null) or (c.checkout_time is null and b.requested_checkout_time is not null));
  v_early := public._stay_extra_hours_v1(b.requested_checkin_time, true);
  v_late := public._stay_extra_hours_v1(b.requested_checkout_time, false);
  if v_early = 0 and v_late = 0 then return 0; end if;
  if not public._folio_ensure_base_v1(b.id) then
    perform public.system_task_open_v1(b.property_id, 'booking_folio', b.id::text || ':stay_time_fees',
      'Booking ' || upper(left(b.id::text, 8)) || ': add the early / late fee by hand',
      'The guest booked an early check-in or a late check-out on the site, but the booking has no price lines to add the fee to. Add it in Edit booking.', 'normal');
    return 0;
  end if;
  perform public._folio_mark_v1(v_change);
  if v_early > 0 then
    v_key := 'stay_times:' || b.id::text || ':early';
    if not exists (select 1 from public.booking_adjustments a where a.idempotency_key = v_key) then
      v_rate := coalesce((v_pol ->> 'early_fee_per_hour')::numeric, 0);
      perform public._folio_adj_v1(b.id, v_change, 'fee_early_checkin', public._folio_floor_v1(v_early * v_rate), 0, null, null, null, null,
                                   jsonb_build_object('hours', v_early, 'per_hour', v_rate, 'requested_time', b.requested_checkin_time),
                                   'booked_on_site', 'Early check-in booked on the site (from ' || to_char(b.requested_checkin_time, 'HH24:MI') || ', ' || v_early::text || ' h)',
                                   null, null, v_key, null);
      v_n := v_n + 1;
    end if;
  end if;
  if v_late > 0 then
    v_key := 'stay_times:' || b.id::text || ':late';
    if not exists (select 1 from public.booking_adjustments a where a.idempotency_key = v_key) then
      v_rate := coalesce((v_pol ->> 'late_fee_per_hour')::numeric, 0);
      perform public._folio_adj_v1(b.id, v_change, 'fee_late_checkout', public._folio_floor_v1(v_late * v_rate), 0, null, null, null, null,
                                   jsonb_build_object('hours', v_late, 'per_hour', v_rate, 'requested_time', b.requested_checkout_time),
                                   'booked_on_site', 'Late check-out booked on the site (until ' || to_char(b.requested_checkout_time, 'HH24:MI') || ', ' || v_late::text || ' h)',
                                   null, null, v_key, null);
      v_n := v_n + 1;
    end if;
  end if;
  if v_n > 0 then
    perform public._folio_sync_v1(b.id, 'Early / late fees booked on the site');
    perform public._booking_payment_totals_v1(b.id, true);
  end if;
  perform set_config('cascade.folio_change_id', v_prev, true);
  return v_n;
end $$;
revoke all on function public._stay_time_fees_add_v1(uuid) from public, anon, authenticated, service_role;

-- 7.2 The confirm hook. Named booking_add_* so it runs before booking_confirmed_payment_first (AFTER triggers run in name order). Never blocks a confirm.
create or replace function public.fn_booking_stay_time_fees()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  begin
    perform public._stay_time_fees_add_v1(new.id);
  exception when others then
    raise warning 'fn_booking_stay_time_fees %: %', new.id, sqlerrm;
  end;
  return null;
end $$;
revoke all on function public.fn_booking_stay_time_fees() from public, anon, authenticated, service_role;
drop trigger if exists booking_add_stay_time_fees on public.booking_inquiries;
create trigger booking_add_stay_time_fees
after update of status on public.booking_inquiries
for each row when (new.source = 'direct' and new.status = 'confirmed' and old.status is distinct from 'confirmed'
                   and (new.requested_checkin_time is not null or new.requested_checkout_time is not null))
execute function public.fn_booking_stay_time_fees();

-- 7.3 A direct calendar row that becomes confirmed after its booking (the confirm writes the row last on some paths) takes the requested times
--     where its own are empty. Never blocks the write.
create or replace function public.fn_calendar_direct_stay_times()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_in time; v_out time;
begin
  if tg_op = 'UPDATE' and old.status = 'confirmed' then return new; end if;
  begin
    select b.requested_checkin_time, b.requested_checkout_time into v_in, v_out
      from public.booking_inquiries b
     where b.id = substring(new.uid from '[0-9a-fA-F-]{36}$')::uuid and b.property_id = new.property_id and b.source = 'direct' and b.status = 'confirmed';
    new.checkin_time := coalesce(new.checkin_time, v_in);
    new.checkout_time := coalesce(new.checkout_time, v_out);
  exception when others then
    raise warning 'fn_calendar_direct_stay_times %: %', new.uid, sqlerrm;
  end;
  return new;
end $$;
revoke all on function public.fn_calendar_direct_stay_times() from public, anon, authenticated, service_role;
drop trigger if exists calendar_direct_stay_times on public.calendar_events;
create trigger calendar_direct_stay_times before insert or update of status, uid on public.calendar_events
for each row when (new.source = 'direct' and new.status = 'confirmed' and (new.checkin_time is null or new.checkout_time is null)
                   and new.uid ~ '^(direct:|cascade-direct-)[0-9a-fA-F-]{36}$')
execute function public.fn_calendar_direct_stay_times();

-- 8. The folio read: which payment pays which fee line (the folio body plus three additions) ---------------------------------------------------------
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
                          'reversed', exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id), 'change_id', a.change_id,
                          -- stay_times_fees: the live stay payments linked to this line, and whether they cover it (net of the waivers of the same change)
                          'paid_by_payment_ids', coalesce((select jsonb_agg(lp.id order by lp.created_at, lp.id) from public.booking_payments lp
                                                             where lp.adjustment_id = a.id and lp.voided_at is null), '[]'::jsonb),
                          'paid', a.kind in ('fee_early_checkin', 'fee_late_checkout', 'fee_other') and a.reverses_id is null
                                  and not exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id)
                                  and coalesce((select sum(lp.amount) from public.booking_payments lp where lp.adjustment_id = a.id and lp.voided_at is null), 0)
                                      >= a.amount_delta + coalesce((select sum(d.amount_delta) from public.booking_adjustments d where d.change_id = a.change_id and d.kind = 'discount'
                                                                       and d.policy_clause in ('tier_free_hours', 'fee_waiver') and d.reverses_id is null), 0))
                          order by a.created_at, a.id) from public.booking_adjustments a where a.booking_id = b.id), '[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'direction', p.direction, 'kind', p.kind, 'amount', p.amount, 'method', p.method,
                          'reference', p.reference, 'on', p.received_on, 'voided', p.voided_at is not null, 'refund_of_payment_id', p.refund_of_payment_id,
                          'change_id', p.change_id, 'adjustment_id', p.adjustment_id) order by p.created_at, p.id) from public.booking_payments p where p.booking_id = b.id), '[]'::jsonb),
    'fees', jsonb_build_object('early_per_hour', v_pol -> 'early_fee_per_hour', 'late_per_hour', v_pol -> 'late_fee_per_hour',
              'free_hours', coalesce(v_pol -> 'tier_free_hours' -> v_tier, to_jsonb(0)),
              'early_max_hours', v_pol -> 'early_max_hours', 'late_max_hours', v_pol -> 'late_max_hours'),
    'damage_reports', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'at', d.created_at, 'note', d.note, 'has_photo', d.photo_path is not null)
                                  order by d.created_at desc) from (select * from public.inventory_damage_reports r where r.booking_id = b.id and r.undone_at is null
                                  order by r.created_at desc limit 10) d), '[]'::jsonb),
    'contact', jsonb_build_object('phone', b.guest_phone, 'email', b.guest_email),
    'policy', v_pol);
end $$;
revoke all on function public.staff_booking_folio_v1(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.staff_booking_folio_v1(uuid, uuid, text) to authenticated;

-- 9. Forward check -----------------------------------------------------------------------------------------------------------------------------------
do $f$
declare r record;
begin
  for r in select * from (values ('public.booking_times_set_v1(uuid,text,time,time,text,text)'), ('public.booking_payment_link_v1(uuid,uuid,text)'),
                                  ('public.staff_booking_folio_v1(uuid,uuid,text)'), ('public.booking_policy_set_v1(text,jsonb,text)')) t(sig) loop
    if not has_function_privilege('authenticated', r.sig, 'execute') or has_function_privilege('anon', r.sig, 'execute') then
      raise exception 'stay_times_fees: % grants are wrong', r.sig; end if;
  end loop;
  for r in select * from (values ('public.stay_time_quote_v1(date,date,uuid)'), ('public.airbnb_stay_times_set_v1(uuid,date,date,time,time)')) t(sig) loop
    if not has_function_privilege('service_role', r.sig, 'execute') or has_function_privilege('anon', r.sig, 'execute')
       or has_function_privilege('authenticated', r.sig, 'execute') then
      raise exception 'stay_times_fees: % grants are wrong', r.sig; end if;
  end loop;
  for r in select * from (values ('public._stay_time_window_v1(date,date,text,uuid)'), ('public._stay_house_time_v1(text)'), ('public._stay_extra_hours_v1(time,boolean)'),
                                  ('public._stay_time_fees_add_v1(uuid)'), ('public._booking_policy_v1()')) t(sig) loop
    if has_function_privilege('anon', r.sig, 'execute') or has_function_privilege('authenticated', r.sig, 'execute') or has_function_privilege('service_role', r.sig, 'execute') then
      raise exception 'stay_times_fees: % is reachable by a client role', r.sig; end if;
  end loop;
  if (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public._booking_policy_v1()'::regprocedure) <> 'c74106f730df12a1c576366d70b1eb38'
     or (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.booking_policy_set_v1(text,jsonb,text)'::regprocedure) <> '73836b24f6bfd226128e848d6eb0b1a7'
     or (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.staff_booking_folio_v1(uuid,uuid,text)'::regprocedure) <> '26365ab47ff583a8d93e86b6ee6bdcd1' then
    raise exception 'stay_times_fees: a replaced body is not this release''s body';
  end if;
  if not (select relrowsecurity from pg_class where oid = 'public.stay_time_changes'::regclass)
     or has_table_privilege('anon', 'public.stay_time_changes', 'select') or has_table_privilege('authenticated', 'public.stay_time_changes', 'insert') then
    raise exception 'stay_times_fees: stay_time_changes is reachable or has RLS off'; end if;
end $f$;

-- PostgREST: pick up the new functions now, not at the next cache reload (delivered when the apply transaction commits).
notify pgrst, 'reload schema';
