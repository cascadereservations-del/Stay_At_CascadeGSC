-- Release booking_folio_20261227 (lane A of the "Edit booking" sheet). Plan: docs/booking-edit-20261201/plan.md sections 3, 4, 5, 9.
--   1. booking_adjustments   append-only money lines of a direct booking (price, extras, discounts, cancellation). The booking's money is the SUM of them.
--   2. booking_payments      gains direction (in/out), refund_of_payment_id, change_id; kinds refund, deposit_return, deposit_applied; method deposit.
--   3. booking_inquiries     folio_version (bumped by every folio write) and security_deposit_required (null on old rows).
--   4. app_settings          row booking_policy (closed to anon and to staff without manage_booking), read by _booking_policy_v1(), changed by booking_policy_set_v1.
--   5. Triggers              base quote at insert, soft guard for writers outside the sheet, Telegram /refund guard, payment rules, append-only, version bump.
--   6. Replaced bodies       _booking_payment_totals_v1, staff_guest_ledger_v1 (two anchored replaces: the deposit figure and the payment count), guard_direct_booking_lifecycle_transition
--                            (one predicate), kpi_recompute_v1 (one anchored replace: the direct leg of its revenue leaves the extras out, A1 item 8), each under an md5 guard on the live body (plan P6).
--   7. RPCs                  staff_booking_folio_v1, booking_change_v1, booking_cancel_v1, booking_reopen_v1, booking_charge_add_v1,
--                            booking_charge_reverse_v1, booking_deposit_apply_v1, booking_refund_record_v1, booking_policy_set_v1.
--   8. Backfill              section 9 of the plan: a base_quote for every direct booking with a total; a release for closed bookings with no live payment.
-- No signature of record_offline_booking_v1, booking_payment_add_v1 or booking_payment_void_v1 changes; record_booking_lifecycle_action('amend') is never called.
-- Grants are stated in full (ML-21: production default privileges open new tables and functions to anon). No begin/commit (the runner wraps it).
-- Rollback: supabase/rollbacks/20261227_booking_folio.sql.

-- 0. Guards: the bodies this file replaces must be the ones it was cut from ---------------------------------------------------------------------------
do $g$
declare v text; v_staff text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public._booking_payment_totals_v1(uuid,boolean)');
  if v is distinct from '468b48a397b8834dc1deb08e3f410f84' then
    raise exception using errcode = '55000', message = 'booking_folio: _booking_payment_totals_v1 is not the body this release was cut from (md5 ' || coalesce(v, 'missing') || '): nothing was changed; re-cut from the live body';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.guard_direct_booking_lifecycle_transition()');
  if v is distinct from '63a0028162b4ad42e83954761bc836ce' then
    raise exception using errcode = '55000', message = 'booking_folio: guard_direct_booking_lifecycle_transition is not the body this release was cut from (md5 ' || coalesce(v, 'missing') || '): nothing was changed; re-cut from the live body';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.staff_guest_ledger_v1(uuid,uuid,uuid)');
  if v is null then
    select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.proname = 'staff_guest_ledger_v1' and p.pronamespace = 'public'::regnamespace limit 1;
  end if;
  if v is distinct from '8ef150876fcb14cbc68d44e740faf680' then
    raise exception using errcode = '55000', message = 'booking_folio: staff_guest_ledger_v1 is not the body this release was cut from (md5 ' || coalesce(v, 'missing') || '): nothing was changed; re-cut from the live body';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.booking_payment_void_v1(uuid,text)');
  if v is distinct from 'dae7f1d064f84dd7a08626679ad03a4f' then
    raise exception using errcode = '55000', message = 'booking_folio: booking_payment_void_v1 is not the body this release was cut from (md5 ' || coalesce(v, 'missing') || '): the void rule below is a trigger and does not replace it, but the rules were written against that body; nothing was changed';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.kpi_recompute_v1(uuid,date,date)');
  if v is distinct from '9a3b117e1aeed18cbbbc9d5503998b38' then
    raise exception using errcode = '55000', message = 'booking_folio: kpi_recompute_v1 is not the s117 body this release was cut from (md5 ' || coalesce(v, 'missing') || '): nothing was changed; re-cut from the live body';
  end if;
  if to_regprocedure('public.record_booking_lifecycle_action(uuid,text,text,text,date,date)') is null
     or to_regprocedure('public.system_task_open_v1(uuid,text,text,text,text,text)') is null
     or to_regprocedure('public.stay_phase_v1(date,date,time without time zone,time without time zone,timestamp without time zone)') is null then
    raise exception using errcode = '55000', message = 'booking_folio: a function this release calls is missing; nothing was changed';
  end if;
end $g$;

-- 1. booking_adjustments -----------------------------------------------------------------------------------------------------------------------------
create table if not exists public.booking_adjustments (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  booking_id uuid not null references public.booking_inquiries(id),
  change_id uuid not null,
  kind text not null check (kind in ('base_quote', 'extend', 'shorten', 'date_change', 'discount', 'correction', 'cancellation_release',
                                     'cancellation_fee', 'no_show_fee', 'fee_early_checkin', 'fee_late_checkout', 'fee_other',
                                     'fee_extra_guest', 'damage_charge')),
  amount_delta numeric(12,2) not null,
  nights_delta integer not null default 0,
  checkin_before date, checkout_before date, checkin_after date, checkout_after date,
  rate_source jsonb,
  policy_clause text,
  reason text not null check (char_length(btrim(reason)) between 3 and 2000),
  reverses_id uuid references public.booking_adjustments(id),
  lifecycle_event_id uuid,
  actor uuid,
  approved_by uuid,
  idempotency_key text not null unique check (char_length(idempotency_key) between 16 and 160),
  -- extras: fees, damage, and the discounts that waive a fee (they follow the fee into the guest_fee income row)
  is_extra boolean generated always as (
    kind in ('fee_early_checkin', 'fee_late_checkout', 'fee_other', 'fee_extra_guest', 'damage_charge')
    or (kind = 'discount' and coalesce(policy_clause in ('tier_free_hours', 'fee_waiver'), false))) stored,
  created_at timestamptz not null default now()
);
create index if not exists booking_adjustments_booking_idx on public.booking_adjustments (booking_id, created_at);
create unique index if not exists booking_adjustments_one_base_quote on public.booking_adjustments (booking_id) where kind = 'base_quote';
create unique index if not exists booking_adjustments_one_reversal on public.booking_adjustments (reverses_id) where reverses_id is not null;
comment on table public.booking_adjustments is
  'Append-only money lines of a direct booking. booked_total = sum of every kind except cancellation_release, cancellation_fee, no_show_fee; total_due = sum of all kinds. Written only by the folio functions and the triggers of 20261227000000_booking_folio.';

alter table public.booking_adjustments enable row level security;
revoke all on table public.booking_adjustments from public, anon, authenticated, service_role;
grant select on table public.booking_adjustments to authenticated, service_role;
drop policy if exists booking_adjustments_manage_read on public.booking_adjustments;
create policy booking_adjustments_manage_read on public.booking_adjustments for select to authenticated
  using (public.current_staff_authorized('manage_booking', property_id));

create or replace function public.fn_booking_adjustments_append_only()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  raise exception using errcode = '55000', message = 'booking_adjustments is append only: write a reversing line instead', hint = 'append_only';
end $$;
revoke all on function public.fn_booking_adjustments_append_only() from public, anon, authenticated, service_role;
drop trigger if exists booking_adjustments_append_only on public.booking_adjustments;
create trigger booking_adjustments_append_only before update or delete on public.booking_adjustments
for each row execute function public.fn_booking_adjustments_append_only();

-- 2. booking_payments: direction, refund link, change id ---------------------------------------------------------------------------------------------
alter table public.booking_payments add column if not exists direction text not null default 'in';
alter table public.booking_payments add column if not exists refund_of_payment_id uuid references public.booking_payments(id);
alter table public.booking_payments add column if not exists change_id uuid;
do $c$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.booking_payments'::regclass and conname = 'booking_payments_direction_check') then
    alter table public.booking_payments add constraint booking_payments_direction_check check (direction in ('in', 'out'));
  end if;
  alter table public.booking_payments drop constraint if exists booking_payments_kind_check;
  alter table public.booking_payments add constraint booking_payments_kind_check
    check (kind in ('stay', 'security_deposit', 'refund', 'deposit_return', 'deposit_applied'));
  alter table public.booking_payments drop constraint if exists booking_payments_method_check;
  alter table public.booking_payments add constraint booking_payments_method_check
    check (method in ('messenger_gcash', 'gcash_qr', 'bank', 'cash', 'other', 'deposit'));
  if not exists (select 1 from pg_constraint where conrelid = 'public.booking_payments'::regclass and conname = 'booking_payments_direction_kind_check') then
    alter table public.booking_payments add constraint booking_payments_direction_kind_check
      check ((direction = 'in' and kind in ('stay', 'security_deposit')) or (direction = 'out' and kind in ('refund', 'deposit_return', 'deposit_applied')));
  end if;
end $c$;
create index if not exists booking_payments_refund_of_idx on public.booking_payments (refund_of_payment_id) where refund_of_payment_id is not null;

-- 3. booking_inquiries: version and the deposit asked ------------------------------------------------------------------------------------------------
alter table public.booking_inquiries add column if not exists folio_version integer not null default 0;
alter table public.booking_inquiries add column if not exists security_deposit_required numeric(12,2);

-- 4. transactions accepts source booking_adjustment (cut from the live constraint, as 20261204000000_s134_expenses.sql does) ---------------------------
do $c$
declare
  v_def text; v_bad text;
  v_known constant text[] := array['telegram', 'ocr', 'booking', 'manual', 'import', 'airbnb', 'airbnb_email', 'airbnb_payout_email', 'direct_booking', 'cleaner_fee', 'refund', 'bill', 'inventory'];
begin
  select pg_get_constraintdef(c.oid) into v_def from pg_constraint c where c.conrelid = 'public.transactions'::regclass and c.conname = 'transactions_source_check';
  if v_def is null then raise exception 'booking_folio: transactions_source_check is missing' using errcode = '55000'; end if;
  if v_def like '%''booking_adjustment''%' then return; end if;
  select string_agg(m[1], ', ') into v_bad from regexp_matches(v_def, '''([^'']+)''', 'g') m where m[1] <> all (v_known);
  if v_bad is not null then
    raise exception using errcode = '55000', message = 'booking_folio: transactions_source_check holds values this release does not know (' || v_bad || '): re-cut the list from the live constraint';
  end if;
  execute 'alter table public.transactions drop constraint transactions_source_check';
  execute 'alter table public.transactions add constraint transactions_source_check check (source = any (array[''telegram'', ''ocr'', ''booking'', ''manual'', ''import'', ''airbnb'', ''airbnb_email'', ''airbnb_payout_email'', ''direct_booking'', ''cleaner_fee'', ''refund'', ''bill'', ''inventory'', ''booking_adjustment''])) not valid';
  execute 'alter table public.transactions validate constraint transactions_source_check';
end $c$;

-- 5. Policy: one app_settings row, closed to anon and to staff without manage_booking ----------------------------------------------------------------
insert into public.app_settings(key, value)
select 'booking_policy', '{"policy_version": 1}'::jsonb
 where not exists (select 1 from public.app_settings a where a.key = 'booking_policy');

drop policy if exists app_settings_booking_policy_closed_anon on public.app_settings;
create policy app_settings_booking_policy_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'booking_policy');
drop policy if exists app_settings_booking_policy_closed_staff on public.app_settings;
create policy app_settings_booking_policy_closed_staff on public.app_settings as restrictive for select to authenticated
  using (key <> 'booking_policy' or coalesce(public.current_staff_authorized('manage_booking'), false) or exists (
           select 1 from public.staff_access_profiles p where p.user_id = auth.uid() and p.role in ('owner', 'admin') and p.disabled_at is null));
-- app_settings_admin_write lets manage_staff write any key: the policy row changes only through booking_policy_set_v1
drop policy if exists app_settings_booking_policy_closed_ins on public.app_settings;
create policy app_settings_booking_policy_closed_ins on public.app_settings as restrictive for insert to authenticated with check (key <> 'booking_policy');
drop policy if exists app_settings_booking_policy_closed_upd on public.app_settings;
create policy app_settings_booking_policy_closed_upd on public.app_settings as restrictive for update to authenticated using (key <> 'booking_policy') with check (key <> 'booking_policy');
drop policy if exists app_settings_booking_policy_closed_del on public.app_settings;
create policy app_settings_booking_policy_closed_del on public.app_settings as restrictive for delete to authenticated using (key <> 'booking_policy');

-- The policy defaults (plan section 5), the stored value merged over them. Internal.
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

-- 6. Money helpers (internal, no client grants) ------------------------------------------------------------------------------------------------------

-- 6.1 The invariants of plan 3.2 for one booking. adjustments = how many lines it has (0 = an old or non-direct booking: total_amount rules,
--     so such a booking reads booked = due = stay = total_amount, never 0; with no lines and no total it reads 0 and every write refuses it).
create or replace function public._folio_money_v1(p_booking_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with a as (
    select coalesce(sum(x.amount_delta) filter (where x.kind not in ('cancellation_release', 'cancellation_fee', 'no_show_fee')), 0) as booked,
           coalesce(sum(x.amount_delta), 0) as due,
           coalesce(sum(x.amount_delta) filter (where not x.is_extra), 0) as stay,
           coalesce(sum(x.amount_delta) filter (where x.is_extra), 0) as extras,
           count(*) as n
      from public.booking_adjustments x where x.booking_id = p_booking_id),
  p as (
    select coalesce(sum(y.amount) filter (where y.direction = 'in' and y.kind = 'stay'), 0)
           - coalesce(sum(y.amount) filter (where y.direction = 'out' and y.kind = 'refund'), 0) as received,
           coalesce(sum(y.amount) filter (where y.direction = 'in' and y.kind = 'security_deposit'), 0)
           - coalesce(sum(y.amount) filter (where y.direction = 'out' and y.kind = 'deposit_return'), 0)
           - coalesce(sum(y.amount) filter (where y.direction = 'out' and y.kind = 'deposit_applied'), 0) as held,
           coalesce(sum(y.amount) filter (where y.direction = 'out' and y.kind = 'deposit_applied'), 0) as applied,
           coalesce(sum(y.amount) filter (where y.direction = 'out' and y.kind = 'deposit_return'), 0) as returned
      from public.booking_payments y where y.booking_id = p_booking_id and y.voided_at is null),
  b as (select i.security_deposit_required as req, round(i.total_amount, 2) as tot from public.booking_inquiries i where i.id = p_booking_id),
  z as (select a.n, a.extras,
               case when a.n = 0 and b.tot is not null then b.tot else a.booked end as booked,
               case when a.n = 0 and b.tot is not null then b.tot else a.due end as due,
               case when a.n = 0 and b.tot is not null then b.tot else a.stay end as stay
          from a left join b on true)
  select jsonb_build_object(
    'adjustments', z.n, 'booked_total', z.booked, 'total_due', z.due, 'stay_total', z.stay, 'extras_total', z.extras,
    'received', p.received, 'owed', greatest(z.due - p.received, 0), 'credit', greatest(p.received - z.due, 0),
    'deposit_held', p.held, 'deposit_applied', p.applied, 'deposit_returned', p.returned, 'deposit_required', b.req,
    'deposit_ok', (b.req is null or p.held >= b.req))
  from z, p left join b on true;
$$;
revoke all on function public._folio_money_v1(uuid) from public, anon, authenticated, service_role;

-- 6.2 The totals and deposit objects every write answer carries.
create or replace function public._folio_totals_json_v1(p_booking_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m jsonb := public._folio_money_v1(p_booking_id);
begin
  return jsonb_build_object(
    'folio_version', (select i.folio_version from public.booking_inquiries i where i.id = p_booking_id),
    'totals', jsonb_build_object('booked_total', m -> 'booked_total', 'total_due', m -> 'total_due', 'stay_total', m -> 'stay_total',
               'extras_total', m -> 'extras_total', 'received', m -> 'received',
               'paid', least(greatest((m ->> 'received')::numeric, 0), (m ->> 'total_due')::numeric),
               'owed', m -> 'owed', 'credit', m -> 'credit'),
    'deposit', jsonb_build_object('required', m -> 'deposit_required', 'held', m -> 'deposit_held', 'ok', m -> 'deposit_ok',
               'applied', m -> 'deposit_applied', 'returned', m -> 'deposit_returned'));
end $$;
revoke all on function public._folio_totals_json_v1(uuid) from public, anon, authenticated, service_role;

-- 6.3 The role of the signed-in user when it may do an action on the property (null = not allowed).
create or replace function public._folio_role_v1(p_property_id uuid, p_action text)
returns text language sql stable security definer set search_path = '' as $$
  select p.role from public.staff_access_profiles p
   where p.user_id = auth.uid() and coalesce(public.current_staff_authorized(p_action, p_property_id), false) limit 1;
$$;
revoke all on function public._folio_role_v1(uuid, text) from public, anon, authenticated, service_role;

-- 6.4 Whole pesos down (the guest's favour).
create or replace function public._folio_floor_v1(p_amount numeric)
returns numeric language sql immutable security definer set search_path = '' as $$ select floor(coalesce(p_amount, 0))::numeric; $$;
revoke all on function public._folio_floor_v1(numeric) from public, anon, authenticated, service_role;

-- 6.5 One adjustment line. The key of a line is the call's key plus a suffix, so one call can write several.
create or replace function public._folio_adj_v1(
  p_booking_id uuid, p_change uuid, p_kind text, p_delta numeric, p_nights integer,
  p_ci_before date, p_co_before date, p_ci_after date, p_co_after date,
  p_rate jsonb, p_clause text, p_reason text, p_reverses uuid, p_event uuid, p_key text, p_approved uuid
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, checkin_before, checkout_before,
                                          checkin_after, checkout_after, rate_source, policy_clause, reason, reverses_id, lifecycle_event_id,
                                          actor, approved_by, idempotency_key)
  select b.property_id, b.id, p_change, p_kind, round(p_delta, 2), coalesce(p_nights, 0), p_ci_before, p_co_before, p_ci_after, p_co_after,
         p_rate, p_clause, p_reason, p_reverses, p_event, auth.uid(), p_approved, p_key
    from public.booking_inquiries b where b.id = p_booking_id
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public._folio_adj_v1(uuid, uuid, text, numeric, integer, date, date, date, date, jsonb, text, text, uuid, uuid, text, uuid) from public, anon, authenticated, service_role;

-- 6.5b Every write needs the base quote first: a booking with no line at all gets its base_quote from total_amount now (the lines then add up to the
--      total the guest was quoted). Returns false when there is nothing to build it from (no total): the write answers invalid_state(total_unknown).
create or replace function public._folio_ensure_base_v1(p_booking_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare b public.booking_inquiries%rowtype;
begin
  if exists (select 1 from public.booking_adjustments a where a.booking_id = p_booking_id and a.kind = 'base_quote') then return true; end if;
  select * into b from public.booking_inquiries where id = p_booking_id;
  if not found or b.total_amount is null then return false; end if;
  if exists (select 1 from public.booking_adjustments a where a.booking_id = p_booking_id) then return false; end if;
  insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, checkin_after, checkout_after,
                                          policy_clause, reason, actor, idempotency_key)
  values (b.property_id, b.id, gen_random_uuid(), 'base_quote', round(b.total_amount, 2), (b.checkout_date - b.checkin_date), b.checkin_date, b.checkout_date,
          'policy:pre', 'Booked price (written when first edited)', auth.uid(), 'base:' || b.id::text)
  on conflict (idempotency_key) do nothing;
  return true;
end $$;
revoke all on function public._folio_ensure_base_v1(uuid) from public, anon, authenticated, service_role;

-- 6.6 After lines are written: the booking's total follows booked_total, the version moves, and the income rows follow the lines
--     (stay row = stay_total, left confirmed even at 0; extras rows guest_fee / damage_recovery, source booking_adjustment). The audit trigger on
--     transactions records each change with the reason set here.
create or replace function public._folio_sync_v1(p_booking_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  m jsonb;
  v_fee numeric(12,2);
  v_dmg numeric(12,2);
  v_row uuid;
  v_status text;
  v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  select * into b from public.booking_inquiries where id = p_booking_id;
  if not found then return; end if;
  -- no base quote: the lines cannot add up to the total, so the total and the income rows are left alone (only the version moves)
  if not exists (select 1 from public.booking_adjustments a where a.booking_id = p_booking_id and a.kind = 'base_quote') then
    update public.booking_inquiries set folio_version = folio_version + 1 where id = p_booking_id;
    return;
  end if;
  m := public._folio_money_v1(p_booking_id);
  perform set_config('cascade.audit_reason', coalesce(left(p_reason, 500), 'booking folio'), true);
  update public.booking_inquiries
     set total_amount = (m ->> 'booked_total')::numeric, folio_version = folio_version + 1
   where id = p_booking_id;
  -- the stay income row (an existing row only: this release never creates one)
  update public.transactions t set gross_amount = (m ->> 'stay_total')::numeric
   where t.booking_id = p_booking_id and t.source = 'direct_booking' and t.txn_type = 'income' and t.status <> 'void'
     and t.gross_amount is distinct from (m ->> 'stay_total')::numeric;
  select coalesce(sum(x.amount_delta) filter (where x.kind <> 'damage_charge'), 0), coalesce(sum(x.amount_delta) filter (where x.kind = 'damage_charge'), 0)
    into v_fee, v_dmg from public.booking_adjustments x where x.booking_id = p_booking_id and x.is_extra;
  -- fee row
  select t.id, t.status into v_row, v_status from public.transactions t where t.external_ref = p_booking_id::text || ':fee';
  if v_row is not null and v_status = 'void' and v_fee > 0 then
    -- someone voided the fee row while fee lines still stand: the lines rule (I2), so the row is opened again (the unique external_ref cannot take a second
    -- row) and a task says so
    update public.transactions t set status = 'confirmed', gross_amount = v_fee where t.id = v_row;
    perform public.system_task_open_v1(b.property_id, 'booking_folio', b.id::text || ':fee_reopened:' || to_char(now() at time zone 'Asia/Manila', 'YYYYMMDDHH24MISS'),
      'Booking ' || upper(left(b.id::text, 8)) || ': a voided fee row was opened again',
      'The guest fee income row of booking ' || upper(left(b.id::text, 8)) || ' was voided while fee lines still stand. It was opened again at the fee total (P' || v_fee::text || ').', 'normal');
  elsif v_row is not null then
    update public.transactions t set gross_amount = greatest(v_fee, 0) where t.id = v_row and t.status <> 'void' and t.gross_amount is distinct from greatest(v_fee, 0);
  elsif v_fee > 0 then
    insert into public.transactions (property_id, txn_type, category, source, status, transaction_date, gross_amount, currency, payee_name, booking_id,
                                     external_ref, notes, tax_treatment, logged_by)
    values (b.property_id, 'income', 'guest_fee', 'booking_adjustment', 'confirmed', v_today, v_fee, 'PHP', b.guest_name, b.id,
            b.id::text || ':fee', 'Guest fees on booking ' || upper(left(b.id::text, 8)), 'vat_exempt', 'booking_folio');
  end if;
  -- damage row
  v_row := null; v_status := null;
  select t.id, t.status into v_row, v_status from public.transactions t where t.external_ref = p_booking_id::text || ':damage';
  if v_row is not null and v_status = 'void' and v_dmg > 0 then
    update public.transactions t set status = 'confirmed', gross_amount = v_dmg where t.id = v_row;
    perform public.system_task_open_v1(b.property_id, 'booking_folio', b.id::text || ':damage_reopened:' || to_char(now() at time zone 'Asia/Manila', 'YYYYMMDDHH24MISS'),
      'Booking ' || upper(left(b.id::text, 8)) || ': a voided damage row was opened again',
      'The damage income row of booking ' || upper(left(b.id::text, 8)) || ' was voided while a damage charge still stands. It was opened again at the damage total (P' || v_dmg::text || ').', 'normal');
  elsif v_row is not null then
    update public.transactions t set gross_amount = greatest(v_dmg, 0) where t.id = v_row and t.status <> 'void' and t.gross_amount is distinct from greatest(v_dmg, 0);
  elsif v_dmg > 0 then
    insert into public.transactions (property_id, txn_type, category, source, status, transaction_date, gross_amount, currency, payee_name, booking_id,
                                     external_ref, notes, tax_treatment, logged_by)
    values (b.property_id, 'income', 'damage_recovery', 'booking_adjustment', 'confirmed', v_today, v_dmg, 'PHP', b.guest_name, b.id,
            b.id::text || ':damage', 'Damage recovered on booking ' || upper(left(b.id::text, 8)), 'vat_exempt', 'booking_folio');
  end if;
end $$;
revoke all on function public._folio_sync_v1(uuid, text) from public, anon, authenticated, service_role;

-- 6.7 Marks a transaction as written by a folio function (the soft guard stays quiet) and clears the mark.
create or replace function public._folio_mark_v1(p_change uuid)
returns void language sql volatile security definer set search_path = '' as $$
  select set_config('cascade.folio_change_id', coalesce(p_change::text, ''), true);
$$;
revoke all on function public._folio_mark_v1(uuid) from public, anon, authenticated, service_role;

-- 6.8 A paired transfer between stay money and deposit money (same change_id): moves p_amount from the deposit onto what is owed.
create or replace function public._folio_deposit_to_stay_v1(p_booking_id uuid, p_amount numeric, p_change uuid, p_key text)
returns void language plpgsql security definer set search_path = '' as $$
declare b public.booking_inquiries%rowtype; v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  select * into b from public.booking_inquiries where id = p_booking_id;
  insert into public.booking_payments (property_id, booking_id, direction, kind, amount, method, received_on, recorded_by, idempotency_key, change_id)
  values (b.property_id, b.id, 'out', 'deposit_applied', p_amount, 'deposit', v_today, auth.uid(), p_key || ':out', p_change),
         (b.property_id, b.id, 'in', 'stay', p_amount, 'deposit', v_today, auth.uid(), p_key || ':in', p_change);
end $$;
revoke all on function public._folio_deposit_to_stay_v1(uuid, numeric, uuid, text) from public, anon, authenticated, service_role;

-- 6.9 What a night costs when added: the promotion price if an active promotion covers it, else the base rate in force today.
create or replace function public._folio_night_price_v1(p_property_id uuid, p_night date)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select jsonb_build_object('night', p_night, 'price', public._folio_floor_v1(r.nightly_rate), 'source', 'promo')
       from public.rate_promotions r where r.active and p_night between r.first_night and r.last_night order by r.nightly_rate limit 1),
    (select jsonb_build_object('night', p_night, 'price', public._folio_floor_v1(v.nightly_rate), 'source', 'rate_card')
       from public.booking_rate_policy_versions v
      where v.property_id = p_property_id and v.effective_from <= (now() at time zone 'Asia/Manila')::date
        and (v.effective_to is null or v.effective_to >= (now() at time zone 'Asia/Manila')::date)
      order by v.effective_from desc limit 1),
    jsonb_build_object('night', p_night, 'price', null, 'source', 'rate_card'));
$$;
revoke all on function public._folio_night_price_v1(uuid, date) from public, anon, authenticated, service_role;

-- 6.10 Conflicts over the nights of a stay, in the contract's order (ROB:231-268). null = free. This booking's own rows and its own Airbnb block
--      (note carrying DIR <REF8>) are not conflicts.
create or replace function public._folio_conflicts_v1(p_booking_id uuid, p_checkin date, p_checkout date, p_override text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  v_ref text;
  v_blocks jsonb;
  v_reason text;
  v_first date;
begin
  select * into b from public.booking_inquiries where id = p_booking_id;
  if not found then return null; end if;
  v_ref := upper(left(b.id::text, 8));
  with c as (
    select 1 as ord, 'airbnb_stay'::text as reason, ce.uid as uid, ce.checkin_date as ci, ce.checkout_date as co
      from public.calendar_events ce
     where ce.property_id = b.property_id and ce.source = 'airbnb' and ce.status = 'confirmed'
       and ce.checkin_date < p_checkout and ce.checkout_date > p_checkin
    union all
    select 2, case when o.checkin_date = b.checkout_date
                        and ((o.guest_id is not null and o.guest_id = b.guest_id)
              or (o.guest_phone is not null and o.guest_phone = b.guest_phone and nullif(lower(btrim(coalesce(o.guest_email, ''))), '') is not null
                  and lower(btrim(o.guest_email)) = lower(btrim(coalesce(b.guest_email, '')))))
                   then 'own_chain_next' else 'direct_booking' end,
           'direct:' || o.id::text, o.checkin_date, o.checkout_date
      from public.booking_inquiries o
     where o.property_id = b.property_id and o.id <> b.id and o.source = 'direct' and o.status = 'confirmed'
       and o.checkin_date < p_checkout and o.checkout_date > p_checkin
    union all
    select 3, 'hold', 'hold:' || h.id::text, h.checkin_date, h.checkout_date
      from public.booking_holds h
     where h.property_id = b.property_id and h.status = 'active' and h.expires_at > now() and h.booking_id <> b.id
       and h.checkin_date < p_checkout and h.checkout_date > p_checkin
    union all
    select 4, 'brownout_hold', ce.uid, ce.checkin_date, ce.checkout_date
      from public.calendar_events ce
     where ce.property_id = b.property_id and ce.status in ('confirmed', 'blocked') and ce.source = 'manual' and ce.uid like 'brownout:%'
       and ce.checkin_date < p_checkout and ce.checkout_date > p_checkin
    union all
    select 5, 'manual_block', ce.uid, ce.checkin_date, ce.checkout_date
      from public.calendar_events ce
     where ce.property_id = b.property_id and ce.status in ('confirmed', 'blocked') and ce.source = 'manual' and ce.uid not like 'brownout:%'
       and ce.checkin_date < p_checkout and ce.checkout_date > p_checkin
    union all
    select 6, 'labelled_block', ce.uid, ce.checkin_date, ce.checkout_date
      from public.calendar_events ce
     where ce.property_id = b.property_id and ce.source = 'airbnb' and ce.status = 'blocked'
       and ce.checkin_date < p_checkout and ce.checkout_date > p_checkin
       and ce.block_reason is not null and ce.block_reason <> 'direct' and ce.block_reason_source is distinct from 'assumed'
       and not (ce.uid = any (coalesce(p_override, '{}'::text[])))
  )
  select (array_agg(c.reason order by c.ord, c.ci))[1], greatest(min(c.ci), p_checkin),
         coalesce(jsonb_agg(jsonb_build_object('uid', c.uid, 'reason', c.reason, 'from', c.ci, 'to', c.co) order by c.ord, c.ci, c.uid), '[]'::jsonb)
    into v_reason, v_first, v_blocks from c;
  if v_reason is null then return null; end if;
  return jsonb_build_object('reason', v_reason, 'blocks', v_blocks, 'first_taken_night', v_first);
end $$;
revoke all on function public._folio_conflicts_v1(uuid, date, date, text[]) from public, anon, authenticated, service_role;

-- 7. Triggers ----------------------------------------------------------------------------------------------------------------------------------------

-- 7.1 The deposit asked, set at insert from the policy (direct bookings with a total only; old rows stay null). Never blocks the insert.
create or replace function public.fn_booking_deposit_required()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.source = 'direct' and new.total_amount is not null and new.security_deposit_required is null then
    new.security_deposit_required := nullif((public._booking_policy_v1() ->> 'deposit_required')::numeric, 0);
  end if;
  return new;
exception when others then
  raise warning 'fn_booking_deposit_required error: %', sqlerrm;
  return new;
end $$;
revoke all on function public.fn_booking_deposit_required() from public, anon, authenticated, service_role;
drop trigger if exists booking_deposit_required on public.booking_inquiries;
create trigger booking_deposit_required before insert on public.booking_inquiries
for each row execute function public.fn_booking_deposit_required();

-- 7.2 The base quote: every direct booking with a total gets one line at creation, whichever path created it.
create or replace function public.fn_booking_base_quote()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.source = 'direct' and new.total_amount is not null then
    insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, checkin_after, checkout_after,
                                            policy_clause, reason, idempotency_key)
    values (new.property_id, new.id, gen_random_uuid(), 'base_quote', round(new.total_amount, 2), (new.checkout_date - new.checkin_date),
            new.checkin_date, new.checkout_date,
            'policy:v' || coalesce(public._booking_policy_v1() ->> 'policy_version', '1'), 'Booked price', 'base:' || new.id::text)
    on conflict (idempotency_key) do nothing;
  end if;
  return null;
exception when others then
  raise warning 'fn_booking_base_quote error: %', sqlerrm;
  return null;
end $$;
revoke all on function public.fn_booking_base_quote() from public, anon, authenticated, service_role;
drop trigger if exists booking_base_quote on public.booking_inquiries;
create trigger booking_base_quote after insert on public.booking_inquiries
for each row execute function public.fn_booking_base_quote();

-- 7.3 The soft guard: a writer that is not one of the folio functions (the admin dashboard cancel, the income-void cancel, Decline, hold
--     expiry, a hand edit) cannot leave the lines behind the booking. Nothing is blocked; a task asks someone to look.
create or replace function public.fn_booking_folio_soft_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_delta numeric(12,2);
  v_stay numeric(12,2);
  v_have boolean;
  v_closed constant text[] := array['cancelled', 'declined', 'expired', 'no_show'];
  v_ref text := upper(left(new.id::text, 8));
begin
  if new.source is distinct from 'direct' or coalesce(current_setting('cascade.folio_change_id', true), '') <> '' then return null; end if;
  begin
    select exists (select 1 from public.booking_adjustments a where a.booking_id = new.id and a.kind = 'base_quote') into v_have;
    if new.checkin_date is distinct from old.checkin_date or new.checkout_date is distinct from old.checkout_date
       or new.total_amount is distinct from old.total_amount then
      v_delta := coalesce(round(new.total_amount, 2), 0) - coalesce(round(old.total_amount, 2), 0);
      if not v_have then
        if new.total_amount is not null then
          insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, checkin_after, checkout_after,
                                                  policy_clause, reason, idempotency_key)
          values (new.property_id, new.id, gen_random_uuid(), 'base_quote', round(new.total_amount, 2), (new.checkout_date - new.checkin_date),
                  new.checkin_date, new.checkout_date, 'policy:outside', 'changed outside the sheet', 'base:' || new.id::text)
          on conflict (idempotency_key) do nothing;
        end if;
      else
        insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, checkin_before, checkout_before,
                                                checkin_after, checkout_after, policy_clause, reason, actor, idempotency_key)
        values (new.property_id, new.id, gen_random_uuid(), 'correction', v_delta, (new.checkout_date - new.checkin_date) - (old.checkout_date - old.checkin_date),
                old.checkin_date, old.checkout_date, new.checkin_date, new.checkout_date, 'outside_sheet', 'changed outside the sheet', auth.uid(),
                'outside:' || new.id::text || ':' || gen_random_uuid()::text);
      end if;
      update public.booking_inquiries set folio_version = folio_version + 1 where id = new.id;
      perform public.system_task_open_v1(new.property_id, 'booking_folio', new.id::text || ':edit:' || to_char(now() at time zone 'Asia/Manila', 'YYYYMMDDHH24MISS'),
        'Booking ' || v_ref || ': dates or price changed outside the sheet',
        'The dates or the total of booking ' || v_ref || ' were changed outside Edit booking. A correction line was added so the lines still add up; check the price and what the guest owes.', 'normal');
    end if;
    if new.status = any (v_closed) and old.status is distinct from new.status and old.status <> all (v_closed) then
      select coalesce(sum(a.amount_delta) filter (where not a.is_extra), 0) into v_stay from public.booking_adjustments a where a.booking_id = new.id;
      if not v_have and new.total_amount is not null then
        insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, checkin_after, checkout_after,
                                                policy_clause, reason, idempotency_key)
        values (new.property_id, new.id, gen_random_uuid(), 'base_quote', round(new.total_amount, 2), (new.checkout_date - new.checkin_date),
                new.checkin_date, new.checkout_date, 'policy:outside', 'changed outside the sheet', 'base:' || new.id::text)
        on conflict (idempotency_key) do nothing;
        v_stay := round(new.total_amount, 2);
      end if;
      if v_stay <> 0 then
        insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, policy_clause, reason, actor, idempotency_key)
        values (new.property_id, new.id, gen_random_uuid(), 'cancellation_release', -v_stay, -(new.checkout_date - new.checkin_date), 'outside_sheet',
                'changed outside the sheet', auth.uid(), 'outside:' || new.id::text || ':' || gen_random_uuid()::text);
      end if;
      update public.booking_inquiries set folio_version = folio_version + 1 where id = new.id;
      perform public.system_task_open_v1(new.property_id, 'booking_folio', new.id::text || ':closed:' || to_char(now() at time zone 'Asia/Manila', 'YYYYMMDDHH24MISS'),
        'Booking ' || v_ref || ': check what was kept',
        'Booking ' || v_ref || ' was ' || new.status || ' outside Edit booking. The price lines were released; check what the guest paid and what is kept or owed back.', 'normal');
    end if;
  exception when others then
    raise warning 'fn_booking_folio_soft_guard error: %', sqlerrm;
  end;
  return null;
end $$;
revoke all on function public.fn_booking_folio_soft_guard() from public, anon, authenticated, service_role;
drop trigger if exists booking_folio_soft_guard on public.booking_inquiries;
create trigger booking_folio_soft_guard after update of checkin_date, checkout_date, total_amount, status on public.booking_inquiries
for each row execute function public.fn_booking_folio_soft_guard();

-- 7.4 Telegram /refund guard: a refund row that names a booking the sheet already manages is refused (the bot shows the message).
create or replace function public.fn_refund_row_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_ref text := upper(coalesce(new.external_ref, ''));
begin
  if exists (
    select 1 from public.booking_inquiries b
     where b.source = 'direct'
       and (b.id = new.booking_id
            or (v_ref <> '' and (upper(b.id::text) = v_ref or upper(left(b.id::text, 8)) = regexp_replace(v_ref, '^DIR-', ''))))
       and (exists (select 1 from public.booking_adjustments a where a.booking_id = b.id and a.kind <> 'base_quote')
            or exists (select 1 from public.booking_payments p where p.booking_id = b.id and p.direction = 'out'))
  ) then
    raise exception using errcode = '55000', message = 'This booking is managed in Edit booking: record the refund there, not with /refund.', hint = 'record_refund_in_app';
  end if;
  return new;
end $$;
revoke all on function public.fn_refund_row_guard() from public, anon, authenticated, service_role;
drop trigger if exists refund_row_guard on public.transactions;
create trigger refund_row_guard before insert on public.transactions
for each row when (new.source = 'refund') execute function public.fn_refund_row_guard();

-- 7.5 Payment rules: a refund cannot exceed the payment it names; a payment a refund rests on cannot be removed; a deposit transfer is removed
--     only by reversing the charge.
create or replace function public.fn_booking_payment_rules()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_room numeric; v_sum numeric; v_in numeric; v_out numeric;
begin
  if tg_op = 'INSERT' then
    if new.direction = 'out' and new.kind = 'refund' and new.refund_of_payment_id is not null then
      select p.amount into v_room from public.booking_payments p
       where p.id = new.refund_of_payment_id and p.booking_id = new.booking_id and p.direction = 'in' and p.kind = 'stay';
      if v_room is null then
        raise exception using errcode = '23514', message = 'a refund must name a stay payment of the same booking', hint = 'refund_target';
      end if;
      select coalesce(sum(o.amount), 0) into v_sum from public.booking_payments o
       where o.refund_of_payment_id = new.refund_of_payment_id and o.direction = 'out' and o.voided_at is null;
      if v_sum + new.amount > v_room then
        raise exception using errcode = '23514', message = 'a refund cannot exceed the payment it names', hint = 'refund_over_payment';
      end if;
    end if;
    return new;
  end if;
  if new.voided_at is not null and old.voided_at is null then
    if old.method = 'deposit' or old.kind = 'deposit_applied' then
      raise exception using errcode = '23514', message = 'a deposit transfer is undone by reversing the charge', hint = 'paired_transfer';
    end if;
    if old.direction = 'in' then
      if exists (select 1 from public.booking_payments o where o.refund_of_payment_id = old.id and o.voided_at is null) then
        raise exception using errcode = '23514', message = 'a refund is recorded against this payment', hint = 'refund_recorded';
      end if;
      if old.kind = 'stay' then
        select coalesce(sum(p.amount) filter (where p.direction = 'in' and p.kind = 'stay' and p.id <> old.id), 0),
               coalesce(sum(p.amount) filter (where p.direction = 'out' and p.kind = 'refund'), 0)
          into v_in, v_out from public.booking_payments p where p.booking_id = old.booking_id and p.voided_at is null;
        if v_in < v_out then
          raise exception using errcode = '23514', message = 'refunds are recorded that this payment pays for', hint = 'refund_recorded';
        end if;
      else
        select coalesce(sum(p.amount) filter (where p.direction = 'in' and p.kind = 'security_deposit' and p.id <> old.id), 0)
               - coalesce(sum(p.amount) filter (where p.direction = 'out' and p.kind in ('deposit_return', 'deposit_applied')), 0)
          into v_in from public.booking_payments p where p.booking_id = old.booking_id and p.voided_at is null;
        if v_in < 0 then
          raise exception using errcode = '23514', message = 'the deposit was already returned or used', hint = 'deposit_returned';
        end if;
      end if;
    end if;
  end if;
  return new;
end $$;
revoke all on function public.fn_booking_payment_rules() from public, anon, authenticated, service_role;
drop trigger if exists booking_payment_rules on public.booking_payments;
create trigger booking_payment_rules before insert or update on public.booking_payments
for each row execute function public.fn_booking_payment_rules();

-- 7.6 Every payment write moves the version, so a sheet open on old numbers is told so.
create or replace function public.fn_booking_payment_bump()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.booking_inquiries set folio_version = folio_version + 1 where id = new.booking_id;
  return null;
exception when others then
  raise warning 'fn_booking_payment_bump error: %', sqlerrm;
  return null;
end $$;
revoke all on function public.fn_booking_payment_bump() from public, anon, authenticated, service_role;
drop trigger if exists booking_payment_bump on public.booking_payments;
create trigger booking_payment_bump after insert or update on public.booking_payments
for each row execute function public.fn_booking_payment_bump();

-- 8. Replaced bodies (each under the md5 guard above) ------------------------------------------------------------------------------------------------

-- 8.1 The totals every payment function and the guest ledger read: total = what is due when the booking has lines, paid = what was received net of refunds
--     (clamped to the total, so cached Staff clients read what they read today). New keys: received, credit, deposit_held, deposit_required, deposit_ok.
create or replace function public._booking_payment_totals_v1(p_booking_id uuid, p_write boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_total numeric(12,2);
  v_paid numeric(12,2);
  m jsonb := public._folio_money_v1(p_booking_id);
begin
  select case when (m ->> 'adjustments')::int > 0 then (m ->> 'total_due')::numeric else round(b.total_amount, 2) end
    into v_total from public.booking_inquiries b where b.id = p_booking_id;
  v_paid := greatest((m ->> 'received')::numeric, 0);
  if v_total is not null then v_paid := least(v_paid, v_total); end if;
  if p_write and exists (select 1 from public.booking_payments p where p.booking_id = p_booking_id and p.kind = 'stay') then
    update public.booking_inquiries set deposit_amount = v_paid where id = p_booking_id and deposit_amount is distinct from v_paid;
  end if;
  return jsonb_build_object('total', v_total, 'paid', v_paid, 'owed', case when v_total is null then null else v_total - v_paid end,
                            'received', m -> 'received', 'credit', m -> 'credit', 'deposit_held', m -> 'deposit_held',
                            'deposit_required', m -> 'deposit_required', 'deposit_ok', m -> 'deposit_ok');
end $$;
revoke all on function public._booking_payment_totals_v1(uuid, boolean) from public, anon, authenticated, service_role;

-- 8.2 The guest ledger's deposit figure nets out returns and transfers: one anchored replace of the live definition.
do $r$
declare
  v_def text; v_new text;
  v_old constant text := $a$coalesce(sum(p.amount) filter (where p.kind = 'security_deposit'), 0)::numeric(12,2) as deposit$a$;
  v_to constant text := $a$coalesce(sum(case when p.direction = 'in' then p.amount else -p.amount end) filter (where p.kind in ('security_deposit', 'deposit_return', 'deposit_applied')), 0)::numeric(12,2) as deposit$a$;
  -- the payment count: only real money in (a deposit transfer and a refund are not payments the guest made)
  v_old2 constant text := $a$count(*) filter (where p.kind = 'stay')::int as pays$a$;
  v_to2 constant text := $a$count(*) filter (where p.kind = 'stay' and p.direction = 'in' and p.method is distinct from 'deposit')::int as pays$a$;
begin
  v_def := pg_get_functiondef(to_regprocedure('public.staff_guest_ledger_v1(uuid,uuid,uuid)'));
  if v_def is null or (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'booking_folio: staff_guest_ledger_v1 deposit anchor not found exactly once; re-cut from the live body' using errcode = '55000';
  end if;
  if (length(v_def) - length(replace(v_def, v_old2, ''))) / length(v_old2) <> 1 then
    raise exception 'booking_folio: staff_guest_ledger_v1 payment-count anchor not found exactly once; re-cut from the live body' using errcode = '55000';
  end if;
  v_new := replace(replace(v_def, v_old, v_to), v_old2, v_to2);
  execute v_new;
end $r$;

-- 8.3 The lifecycle guard: a cancelled booking may be confirmed again only when booking_reopen_v1 names it.
create or replace function public.guard_direct_booking_lifecycle_transition()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.source = 'direct' and new.status = 'confirmed'
    and old.status is distinct from 'confirmed' then
    if old.status in ('expired','cancelled','no_show')
      and not (old.status = 'cancelled' and coalesce(current_setting('cascade.booking_reopen_id', true), '') = new.id::text) then
      raise exception using errcode='23514',message='terminal booking cannot be confirmed';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || new.property_id::text,0));
    if exists (
      select 1 from public.booking_holds h
      where h.property_id=new.property_id and h.status='active' and h.expires_at > now()
        and h.booking_id<>new.id and h.checkin_date<new.checkout_date and h.checkout_date>new.checkin_date
    ) then
      raise exception using errcode='23P01',message='active hold conflicts with confirmation';
    end if;
    update public.booking_holds set status='converted',updated_at=now()
      where booking_id=new.id and status='active';
  elsif new.source='direct' and new.status='cancelled'
    and old.status is distinct from 'cancelled' then
    update public.booking_holds set status='released',updated_at=now()
      where booking_id=new.id and status='active';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_direct_booking_lifecycle_transition() from public, anon, authenticated, service_role;

-- 8.4 The KPI revenue of a direct stay is the stay price alone: the extras (fees, damage, the discounts that waive them) are guest-fee and damage
--     income, counted in their own rows (A1 item 8). One anchored replace of the s117 body (md5 guarded above); the grants are restated in full.
do $k$
declare
  v_def text; v_new text;
  v_old constant text := $a$i.checkout_date - i.checkin_date, i.total_amount$a$;
  v_to constant text := $a$i.checkout_date - i.checkin_date, i.total_amount - coalesce((select sum(ad.amount_delta) from public.booking_adjustments ad where ad.booking_id = i.id and ad.is_extra), 0)$a$;
begin
  v_def := pg_get_functiondef(to_regprocedure('public.kpi_recompute_v1(uuid,date,date)'));
  if v_def is null or (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'booking_folio: kpi_recompute_v1 direct-leg anchor not found exactly once; re-cut from the live body' using errcode = '55000';
  end if;
  v_new := replace(v_def, v_old, v_to);
  execute v_new;
end $k$;
revoke all on function public.kpi_recompute_v1(uuid, date, date) from public, anon, authenticated, service_role;

-- 9. RPCs --------------------------------------------------------------------------------------------------------------------------------------------

-- 9.1 The folio: everything the Edit booking sheet shows for one stay. Needs manage_operations; money, lines, payments and contact only with
--     manage_booking. Outcomes: folio | denied | invalid_input | not_found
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

-- 9.2 Change the policy: owner only (an admin is told no), typed validation per key, a short history kept in the row.  Outcomes: saved | denied | invalid_input(field)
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

-- 9.3 Change the dates of a stay: extend, shorten or move. p_commit false answers a quote and writes nothing.
--     Outcomes: quote | changed | no_change | denied | invalid_input(field) | invalid_state(reason) | conflict(reason, blocks, first_taken_night)
--               | needs_reason(why) | stale(folio_version) | calendar_rows_duplicate
--     p_reverts_change_id (A1 item 3): the one-tap undo of the latest change inside reopen_window_hours; the dates must be the change's own "before" dates.
--     A reused idempotency key must carry the same request (booking, dates, price, reason, overrides, undo target) or the answer is invalid_input(idempotency_key).
-- A rehearsal database that applied the first draft (c25eeae) holds the 10-argument overload: drop it so a 10-argument call cannot become ambiguous.
drop function if exists public.booking_change_v1(uuid, date, date, boolean, integer, numeric, numeric, text[], text, text);
create or replace function public.booking_change_v1(
  p_booking_id uuid, p_checkin date, p_checkout date, p_commit boolean, p_expected_version integer, p_quoted_delta numeric,
  p_price_override numeric, p_override_uids text[], p_reason text, p_idempotency_key text, p_reverts_change_id uuid default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_pol jsonb := public._booking_policy_v1();
  b public.booking_inquiries%rowtype;
  v_role text;
  v_commit boolean := coalesce(p_commit, false);
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_phase text; v_cin time; v_cout time;
  v_kind text;
  v_old_n integer; v_new_n integer;
  v_items jsonb := '[]'::jsonb;
  v_delta numeric := 0;
  v_conf jsonb;
  v_state text := 'not_counted';
  v_clause text;
  v_used integer;
  v_last public.booking_adjustments%rowtype;
  v_exist public.booking_adjustments%rowtype;
  m jsonb;
  v_avg numeric; v_pct numeric; v_price jsonb; v_added integer; v_n date; v_amt numeric;
  v_unc jsonb; v_unb jsonb; v_msgs jsonb;
  v_ref text;
  v_change uuid := gen_random_uuid();
  v_event uuid;
  v_hash text;
  v_live integer;
  v_after jsonb;
  v_stay numeric;
  v_ans jsonb;
  v_undo boolean := false;
  v_tgt public.booking_adjustments%rowtype;
  v_params text;
  v_label text := case when p_reverts_change_id is not null then 'Change undone in Edit booking' else 'Dates changed in Edit booking' end;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  if b.id is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  v_role := public._folio_role_v1(b.property_id, 'manage_booking');
  if auth.uid() is null or v_role is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  if v_commit and (p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  if p_checkin is null or p_checkout is null or p_checkout <= p_checkin then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'dates');
  end if;

  if v_commit then
    select * into b from public.booking_inquiries where id = p_booking_id for update;
    perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
    v_params := md5(concat_ws('|', b.id::text, p_checkin::text, p_checkout::text, coalesce(round(p_price_override, 2)::text, ''),
                              coalesce(lower(btrim(v_reason)), ''),
                              (select coalesce(string_agg(u, ',' order by u), '') from unnest(coalesce(p_override_uids, '{}'::text[])) u),
                              coalesce(p_reverts_change_id::text, '')));
    select * into v_exist from public.booking_adjustments where idempotency_key = p_idempotency_key;
    if found then
      if v_exist.booking_id is distinct from b.id or v_exist.checkin_after is distinct from p_checkin or v_exist.checkout_after is distinct from p_checkout
         or v_exist.rate_source ->> 'params' is distinct from v_params then
        return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
      end if;
      return jsonb_build_object('ok', true, 'outcome', 'changed', 'already_processed', true, 'change_id', v_exist.change_id) || public._folio_totals_json_v1(b.id);
    end if;
  end if;

  if p_checkin = b.checkin_date and p_checkout = b.checkout_date then
    return jsonb_build_object('ok', false, 'outcome', 'no_change');
  end if;
  if b.status not in ('pending', 'confirmed') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'status', 'status', b.status);
  end if;
  select c.checkin_time, c.checkout_time into v_cin, v_cout from public.calendar_events c
   where c.property_id = b.property_id and c.uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text)
   order by (c.status = 'confirmed') desc, (c.uid like 'cascade-direct-%') desc limit 1;
  v_phase := public.stay_phase_v1(b.checkin_date, b.checkout_date, v_cin, v_cout, null);
  if v_phase = 'departed' then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'departed'); end if;

  v_old_n := b.checkout_date - b.checkin_date;
  v_new_n := p_checkout - p_checkin;
  if p_checkin = b.checkin_date then
    v_kind := case when p_checkout > b.checkout_date then 'extend' else 'shorten' end;
  elsif v_new_n = v_old_n then
    v_kind := 'date_change';
  else
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'one_change_at_a_time');
  end if;
  if b.status = 'pending' and v_kind <> 'date_change' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'pending_move_only');
  end if;
  if p_reverts_change_id is not null then
    -- the one-tap undo: the latest change line, not yet reversed, inside the window, going back to exactly its own "before" dates
    select * into v_tgt from public.booking_adjustments a
     where a.booking_id = b.id and a.change_id = p_reverts_change_id and a.kind in ('extend', 'shorten', 'date_change') limit 1;
    if v_tgt.id is null or v_tgt.reverses_id is not null
       or exists (select 1 from public.booking_adjustments r where r.reverses_id = v_tgt.id)
       or exists (select 1 from public.booking_adjustments u where u.booking_id = b.id and u.kind in ('extend', 'shorten', 'date_change')
                     and (u.created_at, u.id) > (v_tgt.created_at, v_tgt.id))
       or now() >= v_tgt.created_at + make_interval(hours => coalesce((v_pol ->> 'reopen_window_hours')::int, 24))
       or v_tgt.checkin_before is distinct from p_checkin or v_tgt.checkout_before is distinct from p_checkout
       or v_tgt.checkin_after is distinct from b.checkin_date or v_tgt.checkout_after is distinct from b.checkout_date then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'not_reversible');
    end if;
  end if;
  if v_phase = 'inside' then
    if p_checkin <> b.checkin_date then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'checkin_fixed'); end if;
    if p_checkout < v_today then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'night_slept'); end if;
  else
    if p_checkin < v_today or p_checkout <= v_today then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'dates'); end if;
  end if;
  if v_new_n > coalesce((v_pol ->> 'max_stay_nights')::int, 90) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'max_nights');
  end if;
  if p_price_override is not null and (p_price_override < 0 or p_price_override > 9999999 or v_kind = 'date_change' or p_reverts_change_id is not null) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'price_override');
  end if;

  select count(*) into v_live from public.calendar_events c
   where c.property_id = b.property_id and c.status = 'confirmed' and c.uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text);
  if v_live > 1 then return jsonb_build_object('ok', false, 'outcome', 'calendar_rows_duplicate'); end if;

  if v_kind <> 'shorten' then
    v_conf := public._folio_conflicts_v1(b.id, p_checkin, p_checkout, p_override_uids);
    if v_conf is not null then return jsonb_build_object('ok', false, 'outcome', 'conflict') || v_conf; end if;
  end if;

  m := public._folio_money_v1(b.id);
  if (m ->> 'adjustments')::int = 0 and b.total_amount is null then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
  end if;
  -- price
  if p_reverts_change_id is not null then
    v_delta := -v_tgt.amount_delta;
    v_items := (select coalesce(jsonb_agg(t.i || jsonb_build_object('source', 'release') order by t.ord), '[]'::jsonb)
                  from jsonb_array_elements(coalesce(v_tgt.rate_source -> 'nights', '[]'::jsonb)) with ordinality t(i, ord));
  elsif v_kind = 'extend' then
    for v_n in select g::date from generate_series(b.checkout_date, p_checkout - 1, interval '1 day') g loop
      v_price := public._folio_night_price_v1(b.property_id, v_n);
      -- a night with no rate card is refused only when no price was typed (the typed price replaces every night below)
      if (v_price ->> 'price') is null and p_price_override is null then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'rate'); end if;
      v_items := v_items || jsonb_build_array(coalesce(v_price, '{}'::jsonb) || jsonb_build_object('night', v_n));
      v_delta := v_delta + coalesce((v_price ->> 'price')::numeric, 0);
    end loop;
    if p_price_override is not null then
      if not coalesce((v_pol ->> 'price_override_allowed')::boolean, true) then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'price_override'); end if;
      if v_commit and (v_reason is null or char_length(v_reason) < 3) then return jsonb_build_object('ok', false, 'outcome', 'needs_reason', 'why', 'price_override'); end if;
      v_added := p_checkout - b.checkout_date;
      v_delta := public._folio_floor_v1(p_price_override);
      v_items := (select jsonb_agg(jsonb_build_object('night', i ->> 'night', 'price', round(v_delta / v_added, 2), 'source', 'override') order by i ->> 'night')
                    from jsonb_array_elements(v_items) i);
    end if;
  elsif v_kind = 'shorten' then
    v_avg := coalesce((m ->> 'stay_total')::numeric, 0) / greatest(v_old_n, 1);
    for v_n in select g::date from generate_series(p_checkout, b.checkout_date - 1, interval '1 day') g loop
      v_pct := case when v_n - v_today >= coalesce((v_pol ->> 'free_cancel_days')::int, 5)
                    then (v_pol ->> 'unused_night_refund_pct_early')::numeric else (v_pol ->> 'unused_night_refund_pct_late')::numeric end;
      v_amt := ceil(v_avg * v_pct / 100);
      v_items := v_items || jsonb_build_array(jsonb_build_object('night', v_n, 'price', v_amt, 'source', 'release', 'pct', v_pct));
      v_delta := v_delta - v_amt;
    end loop;
    if p_price_override is not null then
      if not coalesce((v_pol ->> 'price_override_allowed')::boolean, true) then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'price_override'); end if;
      if v_commit and (v_reason is null or char_length(v_reason) < 3) then return jsonb_build_object('ok', false, 'outcome', 'needs_reason', 'why', 'price_override'); end if;
      v_delta := -ceil(least(p_price_override, v_avg * (b.checkout_date - p_checkout)));
    end if;
  else
    -- a move: the free change counts only when the check-in moves; an exact undo of the last move gives it back
    select count(*) filter (where a.policy_clause = 'free_change') - count(*) filter (where a.policy_clause = 'free_change_undo') into v_used
      from public.booking_adjustments a where a.booking_id = b.id and a.kind = 'date_change';
    select * into v_last from public.booking_adjustments a
     where a.booking_id = b.id and a.kind = 'date_change' and a.policy_clause = 'free_change'
     order by a.created_at desc, a.id desc limit 1;
    if v_last.id is not null and v_last.checkin_before = p_checkin and v_last.checkout_before = p_checkout and v_last.checkin_after = b.checkin_date
       and not exists (select 1 from public.booking_adjustments u where u.booking_id = b.id and u.kind = 'date_change' and u.created_at > v_last.created_at) then
      v_state := 'free'; v_undo := true;
    elsif v_used >= coalesce((v_pol ->> 'free_changes')::int, 1) then
      v_state := 'used';
    elsif b.checkin_date - v_today >= coalesce((v_pol ->> 'free_change_min_days')::int, 5) then
      v_state := 'free';
    else
      v_state := 'late';
    end if;
  end if;
  v_clause := case v_kind
    when 'date_change' then case when v_undo then 'free_change_undo' when v_state = 'free' then 'free_change' else 'change_with_reason' end
    when 'extend' then case when p_price_override is not null then 'price_override' else 'rate_card' end
    else case when p_price_override is not null then 'price_override' else 'unused_night_release' end end;
  if p_reverts_change_id is not null then
    v_state := 'not_counted';
    v_clause := case when v_tgt.policy_clause = 'free_change' then 'free_change_undo' else 'change_reverted' end;
  end if;

  v_ref := upper(left(b.id::text, 8));
  select coalesce(jsonb_agg(g.n order by g.n), '[]'::jsonb) into v_unc
    from (select (p_checkin + x.i) as n from generate_series(0, v_new_n - 1) x(i)) g
   where not exists (select 1 from public.calendar_events c where c.property_id = b.property_id and c.source = 'airbnb' and c.status in ('blocked', 'confirmed')
                        and c.checkin_date <= g.n and c.checkout_date > g.n);
  select coalesce(jsonb_agg(g.n order by g.n), '[]'::jsonb) into v_unb
    from (select (b.checkin_date + x.i) as n from generate_series(0, v_old_n) x(i)) g
   where (g.n < p_checkin or g.n >= p_checkout)
     and exists (select 1 from public.calendar_events c where c.property_id = b.property_id and c.source = 'airbnb' and c.status = 'blocked'
                    and c.block_reason = 'direct' and position(v_ref in upper(coalesce(c.block_note, ''))) > 0
                    and c.checkin_date <= g.n and c.checkout_date > g.n);
  select coalesce(jsonb_agg(l.message_key order by l.created_at), '[]'::jsonb) into v_msgs
    from public.guest_message_log l where l.booking_id = b.id and l.status = 'sent';

  v_ans := jsonb_build_object('kind', v_kind, 'checkin', p_checkin, 'checkout', p_checkout, 'nights_before', v_old_n, 'nights_after', v_new_n,
      'delta', v_delta, 'nights', v_items,
      'total_before', case when (m ->> 'adjustments')::int > 0 then m -> 'booked_total' else to_jsonb(b.total_amount) end,
      'total_after', (case when (m ->> 'adjustments')::int > 0 then (m ->> 'booked_total')::numeric else coalesce(b.total_amount, 0) end) + v_delta,
      'owed_after', greatest((m ->> 'total_due')::numeric + v_delta - (m ->> 'received')::numeric, 0),
      'credit_after', greatest((m ->> 'received')::numeric - ((m ->> 'total_due')::numeric + v_delta), 0),
      'free_change', jsonb_build_object('counts', v_kind = 'date_change' and p_reverts_change_id is null, 'state', v_state),
      'policy_clause', v_clause, 'airbnb_nights_uncovered', v_unc, 'airbnb_nights_to_unblock', v_unb, 'messages_sent_with_old_dates', v_msgs,
      'folio_version', b.folio_version, 'change_id', v_change);

  if not v_commit then
    return jsonb_build_object('ok', true, 'outcome', 'quote', 'folio_version', b.folio_version, 'change', v_ans);
  end if;

  -- commit: the numbers on the sheet must still be the numbers here
  if p_expected_version is distinct from b.folio_version or p_quoted_delta is distinct from v_delta then
    return jsonb_build_object('ok', false, 'outcome', 'stale', 'folio_version', b.folio_version, 'delta', v_delta);
  end if;
  if v_kind = 'date_change' and v_state <> 'free' and p_reverts_change_id is null and (v_reason is null or char_length(v_reason) < 3) then
    return jsonb_build_object('ok', false, 'outcome', 'needs_reason', 'why', case when v_state = 'used' then 'free_change_used' else 'free_change_late' end);
  end if;
  if (m ->> 'total_due')::numeric + v_delta < 0 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'price_override');
  end if;

  if not public._folio_ensure_base_v1(b.id) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
  end if;
  perform public._folio_mark_v1(v_change);
  begin
    -- unlabelled, assumed or overridden Airbnb blocks over the new nights become this stay's own
    update public.calendar_events ce
       set block_reason = 'direct', block_reason_source = 'auto', recon_status = 'skipped', block_note = 'DIR ' || v_ref || ' confirmed',
           block_answered_by = null, block_answered_at = null, updated_at = now()
     where ce.property_id = b.property_id and ce.source = 'airbnb' and ce.status = 'blocked'
       and ce.checkin_date < p_checkout and ce.checkout_date > p_checkin
       and (ce.block_reason is null or ce.block_reason_source = 'assumed' or ce.uid = any (coalesce(p_override_uids, '{}'::text[])));

    update public.booking_inquiries set checkin_date = p_checkin, checkout_date = p_checkout where id = b.id;
    update public.booking_holds set checkin_date = p_checkin, checkout_date = p_checkout, updated_at = now() where booking_id = b.id and status = 'active';
    update public.calendar_events set checkin_date = p_checkin, checkout_date = p_checkout, updated_at = now()
     where property_id = b.property_id and uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text);

    select to_jsonb(x) into v_after from public.booking_inquiries x where x.id = b.id;
    insert into public.booking_lifecycle_events (property_id, booking_id, event_type, actor_user_id, reason, idempotency_key, before_state, after_state)
    values (b.property_id, b.id, 'amended', auth.uid(), coalesce(v_reason, v_label), p_idempotency_key, to_jsonb(b),
            v_after || jsonb_build_object('change_id', v_change, 'folio_kind', v_kind))
    returning id into v_event;

    perform public._folio_adj_v1(b.id, v_change, v_kind, v_delta, v_new_n - v_old_n, b.checkin_date, b.checkout_date, p_checkin, p_checkout,
                                 jsonb_build_object('nights', v_items, 'free_change_state', v_state, 'params', v_params, 'reverts_change_id', p_reverts_change_id), v_clause,
                                 coalesce(v_reason, v_label), v_tgt.id, v_event, p_idempotency_key,
                                 case when p_price_override is not null then auth.uid() end);
    perform public._folio_sync_v1(b.id, coalesce(v_reason, v_label));
    select (public._folio_money_v1(b.id) ->> 'stay_total')::numeric into v_stay;

    update public.airbnb_reservations set checkin_date = p_checkin, checkout_date = p_checkout, guest_paid = v_stay
     where confirmation_code = 'DIRECT:' || b.id::text;
    update public.transactions set transaction_date = p_checkin
     where booking_id = b.id and source = 'direct_booking' and txn_type = 'income' and status <> 'void' and transaction_date is distinct from p_checkin;
    update public.concierge_threads set booking_flow = booking_flow || jsonb_build_object('checkin', p_checkin, 'checkout', p_checkout,
             'total', (select i.total_amount from public.booking_inquiries i where i.id = b.id), 'updated_at', now())
     where jsonb_typeof(booking_flow) = 'object' and booking_flow ->> 'booking_id' = b.id::text;

    v_hash := encode(extensions.digest(concat_ws('|', b.id::text, 'amend', p_checkin::text, p_checkout::text), 'sha256'), 'hex');
    insert into public.automation_outbox (event_type, aggregate_type, aggregate_id, idempotency_key, payload, route_class, template_key)
    values ('calendar.projection_requested', 'booking_inquiry', b.id, 'calendar.projection_requested:' || b.id::text || ':' || v_hash,
            jsonb_build_object('schema_version', 1, 'booking_type', 'direct', 'booking_id', b.id, 'operation', 'upsert', 'sync_hash', v_hash),
            'internal', 'internal.calendar_projection')
    on conflict (idempotency_key) do nothing;
  exception when others then
    perform public._folio_mark_v1(null);
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
  end;
  perform public._folio_mark_v1(null);
  return jsonb_build_object('ok', true, 'outcome', 'changed', 'already_processed', false, 'change_id', v_change, 'change', v_ans) || public._folio_totals_json_v1(b.id);
end $$;
revoke all on function public.booking_change_v1(uuid, date, date, boolean, integer, numeric, numeric, text[], text, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.booking_change_v1(uuid, date, date, boolean, integer, numeric, numeric, text[], text, text, uuid) to authenticated;

-- 9.4 Cancel (or no-show) a stay. Reason codes guest | host | calamity | no_show. p_commit false answers a quote and writes nothing.
--     Write order: lifecycle cancel -> adjustments (release, then fee) -> stay income row = what is kept (left confirmed, even at 0) -> audit.
--     No refund row: the answer carries refund_due and deposit_return_due; the money row is written when the host records that it was sent.
--     Outcomes: quote | cancelled | denied | invalid_input(field) | invalid_state(reason, from) | needs_reason(why) | stale | calendar_rows_duplicate
create or replace function public.booking_cancel_v1(
  p_booking_id uuid, p_reason_code text, p_commit boolean, p_expected_version integer, p_quoted_kept numeric, p_override_kept numeric,
  p_note text, p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_now timestamp := (now() at time zone 'Asia/Manila');
  v_pol jsonb := public._booking_policy_v1();
  b public.booking_inquiries%rowtype;
  v_commit boolean := coalesce(p_commit, false);
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_exist public.booking_adjustments%rowtype;
  m jsonb;
  v_stay numeric; v_extras numeric; v_received numeric; v_held numeric;
  v_rule text; v_clause text; v_pct numeric; v_share numeric; v_kept numeric; v_refund numeric;
  v_clock timestamptz; v_clock_src text;
  v_noshow timestamp;
  v_live integer;
  v_nights jsonb; v_unb jsonb;
  v_ref text;
  v_change uuid := gen_random_uuid();
  v_res jsonb; v_event uuid;
  v_ans jsonb;
  v_method text;
  v_until timestamptz;
  v_n integer;
  v_role text;
  v_params text;
  v_extras_due numeric; v_damage numeric;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  v_role := case when b.id is not null and auth.uid() is not null then public._folio_role_v1(b.property_id, 'manage_booking') end;
  if b.id is null or auth.uid() is null or v_role is null then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if p_reason_code is null or p_reason_code not in ('guest', 'host', 'calamity', 'no_show') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason_code');
  end if;
  if v_commit and (p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  if p_override_kept is not null and (p_override_kept < 0 or p_override_kept > 9999999) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'override_kept');
  end if;

  if v_commit then
    select * into b from public.booking_inquiries where id = p_booking_id for update;
    perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
    v_params := md5(concat_ws('|', b.id::text, p_reason_code, coalesce(round(p_override_kept, 2)::text, ''), coalesce(lower(btrim(v_note)), '')));
    select * into v_exist from public.booking_adjustments where idempotency_key = p_idempotency_key || ':rel';
    if found then
      if v_exist.booking_id is distinct from b.id or v_exist.rate_source ->> 'params' is distinct from v_params then
        return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
      end if;
      return jsonb_build_object('ok', true, 'outcome', 'cancelled', 'already_processed', true, 'change_id', v_exist.change_id) || public._folio_totals_json_v1(b.id);
    end if;
  end if;

  if (p_reason_code = 'no_show' and b.status <> 'confirmed') or (p_reason_code <> 'no_show' and b.status not in ('pending', 'confirmed')) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'status', 'from', b.status);
  end if;
  v_noshow := (b.checkin_date + coalesce((v_pol ->> 'no_show_day_offset')::int, 1))::timestamp + coalesce((v_pol ->> 'no_show_after_time')::time, time '12:00');
  if p_reason_code = 'no_show' and v_now < v_noshow then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'no_show_too_early', 'from', v_noshow);
  end if;
  select count(*) into v_live from public.calendar_events c
   where c.property_id = b.property_id and c.status = 'confirmed' and c.uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text);
  if v_live > 1 then return jsonb_build_object('ok', false, 'outcome', 'calendar_rows_duplicate'); end if;

  m := public._folio_money_v1(b.id);
  if (m ->> 'adjustments')::int = 0 and b.total_amount is null then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
  end if;
  v_stay := (m ->> 'stay_total')::numeric;
  v_extras := (m ->> 'extras_total')::numeric;
  v_received := (m ->> 'received')::numeric;
  v_held := (m ->> 'deposit_held')::numeric;

  if p_reason_code = 'host' then
    v_rule := 'host'; v_clause := 'host_cancel_refund_pct'; v_pct := 100 - (v_pol ->> 'host_cancel_refund_pct')::numeric;
  elsif p_reason_code = 'calamity' then
    v_rule := 'calamity'; v_clause := 'calamity_refund_pct'; v_pct := 100 - (v_pol ->> 'calamity_refund_pct')::numeric;
  elsif p_reason_code = 'no_show' then
    v_rule := 'no_show'; v_clause := 'no_show_keep_pct'; v_pct := (v_pol ->> 'no_show_keep_pct')::numeric;
  else
    select d.created_at into v_clock from public.booking_decisions d
     where d.booking_id = b.id and d.action = 'confirm' and d.outcome = 'confirmed' order by d.created_at desc limit 1;
    v_clock_src := 'decision';
    if v_clock is null then
      select min(p.created_at) into v_clock from public.booking_payments p where p.booking_id = b.id and p.direction = 'in';
      v_clock_src := 'first_payment';
    end if;
    if b.checkin_date - v_today >= coalesce((v_pol ->> 'free_cancel_days')::int, 5) then
      v_rule := 'free'; v_clause := 'free_cancel_days'; v_pct := 0;
    elsif v_clock is not null and now() - v_clock < make_interval(hours => coalesce((v_pol ->> 'grace_hours')::int, 24))
          and b.checkin_date - v_today >= coalesce((v_pol ->> 'grace_min_days')::int, 7) then
      v_rule := 'grace'; v_clause := 'grace_hours:' || v_clock_src; v_pct := 0;
    else
      v_rule := 'late'; v_clause := 'late_cancel_keep_pct'; v_pct := (v_pol ->> 'late_cancel_keep_pct')::numeric;
    end if;
  end if;
  v_share := public._folio_floor_v1(v_stay * v_pct / 100);
  v_kept := least(v_share, greatest(v_received, 0));
  if p_override_kept is not null then
    v_rule := 'override'; v_clause := 'override';
    v_kept := public._folio_floor_v1(least(p_override_kept, v_stay, case when v_role = 'owner' then v_stay else greatest(v_received, 0) end));
  end if;
  -- a host or calamity cancel waives the fee extras with the stay
  -- damage is guest-caused money, not a stay fee: a cancel never waives it (it stays due and is not refunded)
  select coalesce(sum(x.amount_delta), 0) into v_damage from public.booking_adjustments x where x.booking_id = b.id and x.is_extra and x.kind = 'damage_charge';
  v_extras_due := case when p_reason_code in ('host', 'calamity') then v_damage else v_extras end;
  v_refund := greatest(v_received - v_kept - v_extras_due, 0);

  select coalesce(jsonb_agg(g.n order by g.n), '[]'::jsonb) into v_nights
    from (select b.checkin_date + x.i as n from generate_series(0, b.checkout_date - b.checkin_date - 1) x(i)) g where g.n >= v_today;
  v_ref := upper(left(b.id::text, 8));
  select coalesce(jsonb_agg(g.n order by g.n), '[]'::jsonb) into v_unb
    from (select b.checkin_date + x.i as n from generate_series(0, b.checkout_date - b.checkin_date) x(i)) g
   where g.n >= v_today and exists (select 1 from public.calendar_events c where c.property_id = b.property_id and c.source = 'airbnb' and c.status = 'blocked'
                                      and c.block_reason = 'direct' and position(v_ref in upper(coalesce(c.block_note, ''))) > 0
                                      and c.checkin_date <= g.n and c.checkout_date > g.n);
  select p.method into v_method from public.booking_payments p
   where p.booking_id = b.id and p.direction = 'in' and p.kind = 'stay' and p.voided_at is null and p.method is distinct from 'deposit'
   order by p.created_at desc, p.id desc limit 1;
  v_until := case when p_reason_code = 'no_show' then null else now() + make_interval(hours => coalesce((v_pol ->> 'reopen_window_hours')::int, 24)) end;
  v_ans := jsonb_build_object('rule', v_rule, 'kept_stay', v_kept, 'extras_due', v_extras_due, 'received', v_received, 'refund_due', v_refund,
      'deposit_return_due', v_held, 'refund_method', v_method, 'policy_clause', v_clause, 'nights_released', v_nights,
      'airbnb_nights_to_unblock', v_unb, 'reopen_until', v_until, 'folio_version', b.folio_version, 'change_id', v_change);

  if not v_commit then
    return jsonb_build_object('ok', true, 'outcome', 'quote', 'folio_version', b.folio_version, 'cancel', v_ans);
  end if;
  if p_expected_version is distinct from b.folio_version or p_quoted_kept is distinct from v_kept then
    return jsonb_build_object('ok', false, 'outcome', 'stale', 'folio_version', b.folio_version, 'kept_stay', v_kept);
  end if;
  if v_rule = 'override' and (v_note is null or char_length(v_note) < 3) then
    return jsonb_build_object('ok', false, 'outcome', 'needs_reason', 'why', 'override_kept');
  end if;

  if not public._folio_ensure_base_v1(b.id) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
  end if;
  perform public._folio_mark_v1(v_change);
  begin
    v_res := public.record_booking_lifecycle_action(b.id, case when p_reason_code = 'no_show' then 'no_show' else 'cancel' end, p_idempotency_key,
               coalesce(v_note, 'Cancelled in Edit booking (' || v_rule || ')'), null, null);
    v_event := nullif(v_res ->> 'event_id', '')::uuid;
    if p_reason_code = 'no_show' then
      -- the no_show branch changes the status only: the nights, the mirror and the holds are released here
      update public.booking_holds set status = 'released', updated_at = now() where booking_id = b.id and status = 'active';
      update public.airbnb_reservations set status = 'cancelled', cancelled_at = now() where confirmation_code = 'DIRECT:' || b.id::text;
      update public.calendar_events set status = 'cancelled', updated_at = now()
       where property_id = b.property_id and uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text);
    end if;
    perform public._folio_adj_v1(b.id, v_change, 'cancellation_release', -v_stay, -(b.checkout_date - b.checkin_date), b.checkin_date, b.checkout_date, null, null,
                                 jsonb_build_object('reason_code', p_reason_code, 'params', v_params), v_clause, coalesce(v_note, 'Stay released (' || v_rule || ')'),
                                 null, v_event, p_idempotency_key || ':rel', null);
    if v_kept > 0 then
      perform public._folio_adj_v1(b.id, v_change, case when p_reason_code = 'no_show' then 'no_show_fee' else 'cancellation_fee' end, v_kept, 0,
                                   null, null, null, null, jsonb_build_object('rule', v_rule, 'received', v_received, 'share', v_share), v_clause,
                                   coalesce(v_note, 'Kept (' || v_rule || ')'), null, v_event, p_idempotency_key || ':fee',
                                   case when v_rule = 'override' then auth.uid() end);
    end if;
    if v_extras - v_damage > 0 and p_reason_code in ('host', 'calamity') then
      perform public._folio_adj_v1(b.id, v_change, 'discount', -(v_extras - v_damage), 0, null, null, null, null, jsonb_build_object('waived_extras', v_extras - v_damage, 'damage_kept', v_damage), 'fee_waiver',
                                   'Extras waived (' || v_rule || ' cancel)', null, v_event, p_idempotency_key || ':xw', null);
    end if;
    perform public._folio_sync_v1(b.id, coalesce(v_note, 'Cancelled in Edit booking (' || v_rule || ')'));
  exception when others then
    perform public._folio_mark_v1(null);
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'from', b.status, 'detail', sqlerrm);
  end;
  perform public._folio_mark_v1(null);
  return jsonb_build_object('ok', true, 'outcome', 'cancelled', 'already_processed', false, 'change_id', v_change, 'cancel', v_ans) || public._folio_totals_json_v1(b.id);
end $$;
revoke all on function public.booking_cancel_v1(uuid, text, boolean, integer, numeric, numeric, text, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_cancel_v1(uuid, text, boolean, integer, numeric, numeric, text, text) to authenticated;

-- 9.5 Undo a cancel made through the sheet: within reopen_window_hours, nights still free, no refund recorded yet. Reversing lines, the calendar, the
--     mirror and the income row come back. Outcomes: reopened | denied | invalid_state(reason) | conflict(reason) | stale
create or replace function public.booking_reopen_v1(p_booking_id uuid, p_expected_version integer, p_reason text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_pol jsonb := public._booking_policy_v1();
  v_today date := (now() at time zone 'Asia/Manila')::date;
  b public.booking_inquiries%rowtype;
  v_rel public.booking_adjustments%rowtype;
  v_line public.booking_adjustments%rowtype;
  v_reason text := coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'Cancel undone in Edit booking');
  v_conf jsonb;
  v_change uuid := gen_random_uuid();
  v_event uuid;
  v_uid text;
  v_stay numeric;
  v_hash text;
  v_prior text;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  if b.id is null or auth.uid() is null or public._folio_role_v1(b.property_id, 'manage_booking') is null then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  select * into b from public.booking_inquiries where id = p_booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
  if exists (select 1 from public.booking_adjustments a where a.booking_id = b.id and starts_with(a.idempotency_key, p_idempotency_key || ':rv:')) then
    return jsonb_build_object('ok', true, 'outcome', 'reopened', 'already_processed', true) || public._folio_totals_json_v1(b.id);
  end if;
  if b.status <> 'cancelled' then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'status', 'from', b.status); end if;
  select a.* into v_rel from public.booking_adjustments a
   where a.booking_id = b.id and a.kind = 'cancellation_release' and a.policy_clause is distinct from 'outside_sheet'
     and not exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id)
   order by a.created_at desc limit 1;
  if v_rel.id is null then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'not_sheet_cancel'); end if;
  -- only a stay that was confirmed before the cancel comes back (a cancelled request must not turn into a confirmed stay that was never confirmed)
  select e.before_state ->> 'status' into v_prior from public.booking_lifecycle_events e where e.id = v_rel.lifecycle_event_id;
  if v_prior is distinct from 'confirmed' then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'not_reopenable'); end if;
  if now() >= v_rel.created_at + make_interval(hours => coalesce((v_pol ->> 'reopen_window_hours')::int, 24)) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'window_passed');
  end if;
  if exists (select 1 from public.booking_payments p where p.booking_id = b.id and p.direction = 'out' and p.kind in ('refund', 'deposit_return')
                and p.voided_at is null and p.created_at >= v_rel.created_at) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'refund_sent');
  end if;
  if b.checkout_date <= v_today then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'departed'); end if;
  if p_expected_version is distinct from b.folio_version then
    return jsonb_build_object('ok', false, 'outcome', 'stale', 'folio_version', b.folio_version);
  end if;
  v_conf := public._folio_conflicts_v1(b.id, b.checkin_date, b.checkout_date, null);
  if v_conf is not null then return jsonb_build_object('ok', false, 'outcome', 'conflict') || v_conf; end if;

  perform public._folio_mark_v1(v_change);
  begin
    perform set_config('cascade.booking_reopen_id', b.id::text, true);
    update public.booking_inquiries set status = 'confirmed' where id = b.id;
    perform set_config('cascade.booking_reopen_id', '', true);

    insert into public.booking_lifecycle_events (property_id, booking_id, event_type, actor_user_id, reason, idempotency_key, before_state, after_state)
    values (b.property_id, b.id, 'amended', auth.uid(), v_reason, p_idempotency_key, to_jsonb(b),
            (select to_jsonb(x) from public.booking_inquiries x where x.id = b.id) || jsonb_build_object('reopened', true, 'change_id', v_change))
    returning id into v_event;

    for v_line in select a.* from public.booking_adjustments a
                   where a.booking_id = b.id and a.change_id = v_rel.change_id
                     and (a.kind in ('cancellation_release', 'cancellation_fee', 'no_show_fee') or (a.kind = 'discount' and a.policy_clause = 'fee_waiver'))
                     and not exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id) order by a.created_at, a.id loop
      perform public._folio_adj_v1(b.id, v_change, v_line.kind, -v_line.amount_delta, -v_line.nights_delta, v_line.checkin_after, v_line.checkout_after,
                                   v_line.checkin_before, v_line.checkout_before, jsonb_build_object('reopen', true), case when v_line.is_extra then v_line.policy_clause else 'reopen' end, v_reason, v_line.id, v_event,
                                   p_idempotency_key || ':rv:' || v_line.id::text, null);
    end loop;

    select c.uid into v_uid from public.calendar_events c
     where c.property_id = b.property_id and c.uid in ('direct:' || b.id::text, 'cascade-direct-' || b.id::text)
     order by (c.uid like 'cascade-direct-%') desc limit 1;
    if v_uid is not null then
      update public.calendar_events set status = 'confirmed', checkin_date = b.checkin_date, checkout_date = b.checkout_date, updated_at = now()
       where property_id = b.property_id and uid = v_uid;
    end if;
    perform public._folio_sync_v1(b.id, v_reason);
    select (public._folio_money_v1(b.id) ->> 'stay_total')::numeric into v_stay;
    update public.airbnb_reservations set status = 'confirmed', cancelled_at = null, guest_paid = v_stay where confirmation_code = 'DIRECT:' || b.id::text;

    v_hash := encode(extensions.digest(concat_ws('|', b.id::text, 'amend', b.checkin_date::text, b.checkout_date::text), 'sha256'), 'hex');
    insert into public.automation_outbox (event_type, aggregate_type, aggregate_id, idempotency_key, payload, route_class, template_key)
    values ('calendar.projection_requested', 'booking_inquiry', b.id, 'calendar.projection_requested:' || b.id::text || ':' || v_hash,
            jsonb_build_object('schema_version', 1, 'booking_type', 'direct', 'booking_id', b.id, 'operation', 'upsert', 'sync_hash', v_hash),
            'internal', 'internal.calendar_projection')
    on conflict (idempotency_key) do nothing;
  exception when others then
    perform public._folio_mark_v1(null);
    perform set_config('cascade.booking_reopen_id', '', true);
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
  end;
  perform public._folio_mark_v1(null);
  return jsonb_build_object('ok', true, 'outcome', 'reopened', 'already_processed', false, 'change_id', v_change) || public._folio_totals_json_v1(b.id);
end $$;
revoke all on function public.booking_reopen_v1(uuid, integer, text, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_reopen_v1(uuid, integer, text, text) to authenticated;

-- 9.6 Add a charge or a discount. Kinds fee_early_checkin, fee_late_checkout, fee_other, damage_charge, discount. take_from guest | deposit (damage only:
--     the paired transfer closes what is owed from the deposit). Outcomes: added | denied | invalid_input(field) | invalid_state(reason) | photo_required
--     | over_limit(limit, needs) | deposit_short(held) | stale
create or replace function public.booking_charge_add_v1(
  p_booking_id uuid, p_kind text, p_amount numeric, p_hours numeric, p_waive_hours numeric, p_reason text, p_take_from text,
  p_damage_report_id uuid, p_expected_version integer, p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_pol jsonb := public._booking_policy_v1();
  b public.booking_inquiries%rowtype;
  v_role text;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_exist public.booking_adjustments%rowtype;
  v_take text := coalesce(nullif(btrim(coalesce(p_take_from, '')), ''), 'guest');
  m jsonb;
  v_rate numeric; v_gross numeric; v_tier text; v_tier_free numeric; v_tier_waive numeric; v_extra_waive numeric;
  v_amount numeric;
  v_change uuid := gen_random_uuid();
  v_base numeric; v_used numeric; v_pct numeric; v_limit numeric;
  v_held numeric;
  v_photo text; v_undone timestamptz; v_rep_booking uuid;
  v_clause text;
  v_params text;
  v_tw numeric; v_ew numeric;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  if b.id is null or auth.uid() is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  v_role := public._folio_role_v1(b.property_id, 'manage_booking');
  if v_role is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  if p_kind is null or p_kind not in ('fee_early_checkin', 'fee_late_checkout', 'fee_other', 'damage_charge', 'discount') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'kind');
  end if;
  if v_take not in ('guest', 'deposit') or (v_take = 'deposit' and p_kind <> 'damage_charge') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'take_from');
  end if;

  select * into b from public.booking_inquiries where id = p_booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
  v_params := md5(concat_ws('|', b.id::text, p_kind, coalesce(round(p_amount, 2)::text, ''), coalesce(p_hours::text, ''), coalesce(p_waive_hours::text, ''),
                            coalesce(lower(btrim(v_reason)), ''), v_take, coalesce(p_damage_report_id::text, '')));
  select * into v_exist from public.booking_adjustments where idempotency_key = p_idempotency_key || ':c';
  if found then
    if v_exist.booking_id is distinct from b.id or v_exist.kind is distinct from p_kind or v_exist.rate_source ->> 'params' is distinct from v_params then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
    end if;
    return jsonb_build_object('ok', true, 'outcome', 'added', 'already_processed', true, 'adjustment_id', v_exist.id, 'change_id', v_exist.change_id)
           || public._folio_totals_json_v1(b.id);
  end if;
  if b.status <> 'confirmed' and not (p_kind = 'discount' and b.status = 'pending') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'status', 'status', b.status);
  end if;
  if p_expected_version is distinct from b.folio_version then
    return jsonb_build_object('ok', false, 'outcome', 'stale', 'folio_version', b.folio_version);
  end if;
  if not public._folio_ensure_base_v1(b.id) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
  end if;
  m := public._folio_money_v1(b.id);

  begin
  if p_kind in ('fee_early_checkin', 'fee_late_checkout') then
    if p_hours is null or p_hours <= 0 or p_hours > 24 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'hours'); end if;
    if p_waive_hours is not null and (p_waive_hours < 0 or p_waive_hours > p_hours) then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'waive_hours'); end if;
    v_rate := (v_pol ->> case when p_kind = 'fee_early_checkin' then 'early_fee_per_hour' else 'late_fee_per_hour' end)::numeric;
    v_gross := public._folio_floor_v1(p_hours * v_rate);
    select g.tier into v_tier from public.guests g where g.id = b.guest_id;
    v_tier_free := coalesce((v_pol -> 'tier_free_hours' ->> v_tier)::numeric, 0);
    v_tier_waive := least(p_hours, v_tier_free);
    v_extra_waive := least(coalesce(p_waive_hours, 0), p_hours - v_tier_waive);
    if v_extra_waive > 0 and (not coalesce((v_pol ->> 'fee_waiver_allowed')::boolean, true) or v_reason is null or char_length(v_reason) < 3) then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason');
    end if;
    perform public._folio_mark_v1(v_change);
    perform public._folio_adj_v1(b.id, v_change, p_kind, v_gross, 0, null, null, null, null, jsonb_build_object('hours', p_hours, 'per_hour', v_rate, 'params', v_params),
                                 case when p_kind = 'fee_early_checkin' then 'early_fee_per_hour' else 'late_fee_per_hour' end,
                                 coalesce(v_reason, case when p_kind = 'fee_early_checkin' then 'Early check-in' else 'Late check-out' end || ' (' || p_hours::text || ' h)'),
                                 null, null, p_idempotency_key || ':c', null);
    -- a waiver is the guest's favour, so it rounds up, and the waivers together never exceed the fee
    v_tw := least(ceil(v_tier_waive * v_rate), v_gross);
    v_ew := least(ceil(v_extra_waive * v_rate), v_gross - v_tw);
    if v_tier_waive > 0 then
      perform public._folio_adj_v1(b.id, v_change, 'discount', -v_tw, 0, null, null, null, null,
                                   jsonb_build_object('tier', v_tier, 'free_hours', v_tier_waive), 'tier_free_hours',
                                   'Free hours for a ' || coalesce(v_tier, 'guest') || ' (' || v_tier_waive::text || ' h)', null, null, p_idempotency_key || ':t', null);
    end if;
    if v_extra_waive > 0 then
      perform public._folio_adj_v1(b.id, v_change, 'discount', -v_ew, 0, null, null, null, null,
                                   jsonb_build_object('waived_hours', v_extra_waive), 'fee_waiver', v_reason, null, null, p_idempotency_key || ':w', auth.uid());
    end if;
  elsif p_kind = 'fee_other' then
    v_amount := case when p_amount > 0 and p_amount <= 9999999 then public._folio_floor_v1(p_amount) end;
    if v_amount is null or v_amount <= 0 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'amount'); end if;
    if v_reason is null or char_length(v_reason) < 3 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason'); end if;
    perform public._folio_mark_v1(v_change);
    perform public._folio_adj_v1(b.id, v_change, 'fee_other', v_amount, 0, null, null, null, null, jsonb_build_object('params', v_params), 'fee_other', v_reason, null, null, p_idempotency_key || ':c', null);
  elsif p_kind = 'damage_charge' then
    v_amount := case when p_amount > 0 and p_amount <= 9999999 then round(p_amount, 2) end;
    if v_amount is null then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'amount'); end if;
    if v_reason is null or char_length(v_reason) < 3 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason'); end if;
    if coalesce((v_pol ->> 'damage_photo_required')::boolean, true) or p_damage_report_id is not null then
      select r.photo_path, r.undone_at, r.booking_id into v_photo, v_undone, v_rep_booking from public.inventory_damage_reports r where r.id = p_damage_report_id;
      if p_damage_report_id is null or v_rep_booking is distinct from b.id or v_undone is not null or v_photo is null then
        return jsonb_build_object('ok', false, 'outcome', 'photo_required');
      end if;
    end if;
    v_held := (m ->> 'deposit_held')::numeric;
    if v_take = 'deposit' and v_amount > v_held then
      return jsonb_build_object('ok', false, 'outcome', 'deposit_short', 'held', v_held);
    end if;
    if v_take = 'guest' and v_amount > v_held and v_role <> coalesce(v_pol ->> 'damage_above_deposit_needs', 'owner') and v_role <> 'owner' then
      return jsonb_build_object('ok', false, 'outcome', 'over_limit', 'limit', v_held, 'needs', coalesce(v_pol ->> 'damage_above_deposit_needs', 'owner'));
    end if;
    perform public._folio_mark_v1(v_change);
    perform public._folio_adj_v1(b.id, v_change, 'damage_charge', v_amount, 0, null, null, null, null,
                                 jsonb_build_object('damage_report_id', p_damage_report_id, 'taken_from', v_take, 'params', v_params), 'damage_from_' || v_take, v_reason, null, null,
                                 p_idempotency_key || ':c', case when v_take = 'guest' and v_amount > v_held then auth.uid() end);
    if v_take = 'deposit' then
      perform public._folio_deposit_to_stay_v1(b.id, v_amount, v_change, p_idempotency_key);
    end if;
  else
    -- discount: a reason always; admin up to a share of the stay lines, the owner up to the owner share (a typed discount is the guest's favour: it rounds up)
    v_amount := case when p_amount > 0 and p_amount <= 9999999 then ceil(p_amount) end;
    if v_amount is null or v_amount <= 0 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'amount'); end if;
    if v_reason is null or char_length(v_reason) < 3 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason'); end if;
    select coalesce(sum(a.amount_delta) filter (where not a.is_extra and a.kind <> 'discount' and a.kind not in ('cancellation_release', 'cancellation_fee', 'no_show_fee')), 0),
           coalesce(-sum(a.amount_delta) filter (where a.kind = 'discount' and not a.is_extra), 0)
      into v_base, v_used from public.booking_adjustments a where a.booking_id = b.id;
    v_pct := case when v_role = 'owner' then (v_pol ->> 'discount_limit_pct_owner')::numeric else (v_pol ->> 'discount_limit_pct_admin')::numeric end;
    v_limit := greatest(public._folio_floor_v1(v_base * v_pct / 100) - v_used, 0);
    if v_amount > (m ->> 'stay_total')::numeric then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'amount'); end if;
    if v_amount > v_limit then
      return jsonb_build_object('ok', false, 'outcome', 'over_limit', 'limit', v_limit, 'needs', 'owner');
    end if;
    perform public._folio_mark_v1(v_change);
    perform public._folio_adj_v1(b.id, v_change, 'discount', -v_amount, 0, null, null, null, null, jsonb_build_object('limit', v_limit, 'role', v_role, 'params', v_params),
                                 'discount_limit_pct_' || case when v_role = 'owner' then 'owner' else 'admin' end, v_reason, null, null, p_idempotency_key || ':c',
                                 case when v_role = 'owner' then auth.uid() end);
  end if;

  perform public._folio_sync_v1(b.id, coalesce(v_reason, p_kind));
  perform public._booking_payment_totals_v1(b.id, true);
  exception when others then
    perform public._folio_mark_v1(null);
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
  end;
  perform public._folio_mark_v1(null);
  return jsonb_build_object('ok', true, 'outcome', 'added', 'already_processed', false, 'change_id', v_change,
                            'adjustment_id', (select a.id from public.booking_adjustments a where a.idempotency_key = p_idempotency_key || ':c'))
         || public._folio_totals_json_v1(b.id);
end $$;
revoke all on function public.booking_charge_add_v1(uuid, text, numeric, numeric, numeric, text, text, uuid, integer, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_charge_add_v1(uuid, text, numeric, numeric, numeric, text, text, uuid, integer, text) to authenticated;

-- 9.7 Reverse a charge or a discount with a reversing line (a line is never deleted). A damage charge taken from the deposit puts the money back.
--     Outcomes: reversed | denied | invalid_input(field) | invalid_state(reason: already_reversed, not_reversible)
create or replace function public.booking_charge_reverse_v1(p_adjustment_id uuid, p_reason text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  a public.booking_adjustments%rowtype;
  s public.booking_adjustments%rowtype;
  b public.booking_inquiries%rowtype;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_change uuid := gen_random_uuid();
  v_dep numeric; v_pair uuid; v_received numeric;
  v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  select * into a from public.booking_adjustments where id = p_adjustment_id;
  if a.id is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  select * into b from public.booking_inquiries where id = a.booking_id;
  if auth.uid() is null or public._folio_role_v1(b.property_id, 'manage_booking') is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  if v_reason is null or char_length(v_reason) < 3 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason'); end if;
  select * into b from public.booking_inquiries where id = a.booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
  if exists (select 1 from public.booking_adjustments r where starts_with(r.idempotency_key, p_idempotency_key || ':rv')) then
    if not exists (select 1 from public.booking_adjustments r where r.idempotency_key = p_idempotency_key || ':rv:' || a.id::text) then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
    end if;
    return jsonb_build_object('ok', true, 'outcome', 'reversed', 'already_processed', true,
             'adjustment_id', (select r.id from public.booking_adjustments r where r.idempotency_key = p_idempotency_key || ':rv:' || a.id::text))
           || public._folio_totals_json_v1(b.id);
  end if;
  if a.reverses_id is not null or a.kind not in ('fee_early_checkin', 'fee_late_checkout', 'fee_other', 'damage_charge', 'discount') or (a.kind = 'discount' and a.is_extra) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'not_reversible');
  end if;
  if exists (select 1 from public.booking_adjustments r where r.reverses_id = a.id) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'already_reversed');
  end if;

  select p.amount, p.id into v_dep, v_pair from public.booking_payments p
   where p.change_id = a.change_id and p.direction = 'out' and p.kind = 'deposit_applied' and p.voided_at is null limit 1;
  if a.kind = 'damage_charge' and v_dep is not null then
    v_received := (public._folio_money_v1(b.id) ->> 'received')::numeric;
    if v_received < v_dep then return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'not_reversible'); end if;
  end if;

  perform public._folio_mark_v1(v_change);
  begin
  perform public._folio_adj_v1(b.id, v_change, a.kind, -a.amount_delta, 0, null, null, null, null, jsonb_build_object('reverses', a.id), a.policy_clause, v_reason,
                               a.id, null, p_idempotency_key || ':rv:' || a.id::text, null);
  -- the waivers that rode on a fee go with it
  for s in select x.* from public.booking_adjustments x
            where x.booking_id = b.id and x.change_id = a.change_id and x.id <> a.id and x.kind = 'discount' and x.is_extra
              and a.kind in ('fee_early_checkin', 'fee_late_checkout') and not exists (select 1 from public.booking_adjustments r where r.reverses_id = x.id) loop
    perform public._folio_adj_v1(b.id, v_change, s.kind, -s.amount_delta, 0, null, null, null, null, jsonb_build_object('reverses', s.id), s.policy_clause, v_reason,
                                 s.id, null, p_idempotency_key || ':rv:' || s.id::text, null);
  end loop;
  if a.kind = 'damage_charge' and v_dep is not null then
    select p.id into v_pair from public.booking_payments p
     where p.change_id = a.change_id and p.direction = 'in' and p.kind = 'stay' and p.method = 'deposit' and p.voided_at is null limit 1;
    insert into public.booking_payments (property_id, booking_id, direction, kind, amount, method, received_on, recorded_by, idempotency_key, change_id, refund_of_payment_id)
    values (b.property_id, b.id, 'in', 'security_deposit', v_dep, 'deposit', v_today, auth.uid(), p_idempotency_key || ':rv:in', v_change, null),
           (b.property_id, b.id, 'out', 'refund', v_dep, 'deposit', v_today, auth.uid(), p_idempotency_key || ':rv:out', v_change, v_pair);
  end if;
  perform public._folio_sync_v1(b.id, v_reason);
  perform public._booking_payment_totals_v1(b.id, true);
  exception when others then
    perform public._folio_mark_v1(null);
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
  end;
  perform public._folio_mark_v1(null);
  return jsonb_build_object('ok', true, 'outcome', 'reversed', 'already_processed', false, 'change_id', v_change,
           'adjustment_id', (select r.id from public.booking_adjustments r where r.idempotency_key = p_idempotency_key || ':rv:' || a.id::text))
         || public._folio_totals_json_v1(b.id);
end $$;
revoke all on function public.booking_charge_reverse_v1(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_charge_reverse_v1(uuid, text, text) to authenticated;

-- 9.8 Take what is owed from the deposit (the paired transfer, on a confirmed stay; it writes no adjustment line, so adjustment_id is null).
--     Outcomes: applied | denied | invalid_input(field) | invalid_state(reason) | nothing_owed | deposit_short(held) | stale
create or replace function public.booking_deposit_apply_v1(p_booking_id uuid, p_amount numeric, p_expected_version integer, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  m jsonb;
  v_amount numeric;
  v_change uuid := gen_random_uuid();
  v_exist public.booking_payments%rowtype;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  if b.id is null or auth.uid() is null or public._folio_role_v1(b.property_id, 'manage_booking') is null then return jsonb_build_object('ok', false, 'outcome', 'denied'); end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  select * into b from public.booking_inquiries where id = p_booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
  select * into v_exist from public.booking_payments where idempotency_key = p_idempotency_key || ':in';
  if found then
    if v_exist.booking_id is distinct from b.id or (p_amount is not null and v_exist.amount is distinct from round(p_amount, 2)) then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
    end if;
    return jsonb_build_object('ok', true, 'outcome', 'applied', 'already_processed', true, 'adjustment_id', null) || public._folio_totals_json_v1(b.id);
  end if;
  if b.status <> 'confirmed' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'status', 'status', b.status);
  end if;
  if p_expected_version is distinct from b.folio_version then
    return jsonb_build_object('ok', false, 'outcome', 'stale', 'folio_version', b.folio_version);
  end if;
  if not public._folio_ensure_base_v1(b.id) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
  end if;
  m := public._folio_money_v1(b.id);
  if (m ->> 'owed')::numeric <= 0 then return jsonb_build_object('ok', false, 'outcome', 'nothing_owed'); end if;
  v_amount := coalesce(round(p_amount, 2), least((m ->> 'owed')::numeric, (m ->> 'deposit_held')::numeric));
  if v_amount <= 0 or v_amount > (m ->> 'owed')::numeric then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'amount'); end if;
  if v_amount > (m ->> 'deposit_held')::numeric then
    return jsonb_build_object('ok', false, 'outcome', 'deposit_short', 'held', m -> 'deposit_held');
  end if;
  begin
    perform public._folio_deposit_to_stay_v1(b.id, v_amount, v_change, p_idempotency_key);
    perform public._booking_payment_totals_v1(b.id, true);
  exception when others then
    perform public._folio_mark_v1(null);
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
  end;
  return jsonb_build_object('ok', true, 'outcome', 'applied', 'already_processed', false, 'change_id', v_change, 'adjustment_id', null) || public._folio_totals_json_v1(b.id);
end $$;
revoke all on function public.booking_deposit_apply_v1(uuid, numeric, integer, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_deposit_apply_v1(uuid, numeric, integer, text) to authenticated;

-- 9.9 Record money sent back: a refund (stay money, any booking status, up to the credit) or the deposit's return. Needs manage_booking AND approve_refund.
--     Outcomes: recorded | denied | invalid_input(field) | invalid_state(reason) | over_credit(credit) | over_deposit(held) | owed_first(owed) | too_early | reference_required
create or replace function public.booking_refund_record_v1(
  p_booking_id uuid, p_kind text, p_amount numeric, p_method text, p_reference text, p_sent_on date, p_refund_of_payment_id uuid, p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_pol jsonb := public._booking_policy_v1();
  b public.booking_inquiries%rowtype;
  m jsonb;
  v_amount numeric(12,2);
  v_method text := nullif(lower(btrim(coalesce(p_method, ''))), '');
  v_ref text := nullif(regexp_replace(upper(btrim(coalesce(p_reference, ''))), '[^A-Z0-9]', '', 'g'), '');
  v_on date;
  v_pay public.booking_payments%rowtype;
  v_room numeric;
  v_exist public.booking_payments%rowtype;
  v_change uuid := gen_random_uuid();
  v_id uuid := gen_random_uuid();
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  if b.id is null or auth.uid() is null or public._folio_role_v1(b.property_id, 'manage_booking') is null
     or not coalesce(public.current_staff_authorized('approve_refund', b.property_id), false) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;
  if p_kind is null or p_kind not in ('refund', 'deposit_return') then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'kind'); end if;
  v_amount := case when p_amount > 0 and p_amount <= 99999999 then round(p_amount, 2) end;
  if v_amount is null then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'amount'); end if;

  select * into b from public.booking_inquiries where id = p_booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
  select * into v_exist from public.booking_payments where idempotency_key = p_idempotency_key;
  if found then
    if v_exist.booking_id is distinct from b.id or v_exist.kind is distinct from p_kind or v_exist.amount is distinct from v_amount
         or v_exist.refund_of_payment_id is distinct from (case when p_kind = 'refund' then p_refund_of_payment_id end) then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
    end if;
    return jsonb_build_object('ok', true, 'outcome', 'recorded', 'already_processed', true, 'payment_id', v_exist.id) || public._folio_totals_json_v1(b.id);
  end if;
  if not public._folio_ensure_base_v1(b.id) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
  end if;
  m := public._folio_money_v1(b.id);

  v_on := coalesce(p_sent_on, v_today);
  if v_on > v_today or v_on < v_today - 730 then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'sent_on'); end if;

  if p_kind = 'refund' then
    if v_amount > (m ->> 'credit')::numeric then return jsonb_build_object('ok', false, 'outcome', 'over_credit', 'credit', m -> 'credit'); end if;
    if p_refund_of_payment_id is not null then
      select * into v_pay from public.booking_payments p
       where p.id = p_refund_of_payment_id and p.booking_id = b.id and p.direction = 'in' and p.kind = 'stay' and p.voided_at is null;
      if v_pay.id is null then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'refund_of_payment_id'); end if;
      select v_pay.amount - coalesce(sum(o.amount), 0) into v_room from public.booking_payments o
       where o.refund_of_payment_id = v_pay.id and o.direction = 'out' and o.voided_at is null;
      if v_amount > v_room then return jsonb_build_object('ok', false, 'outcome', 'over_credit', 'credit', v_room); end if;
    else
      select * into v_pay from public.booking_payments p
       where p.booking_id = b.id and p.direction = 'in' and p.kind = 'stay' and p.voided_at is null and p.method is distinct from 'deposit'
       order by p.created_at desc, p.id desc limit 1;
    end if;
  else
    if v_amount > (m ->> 'deposit_held')::numeric then return jsonb_build_object('ok', false, 'outcome', 'over_deposit', 'held', m -> 'deposit_held'); end if;
    if (m ->> 'owed')::numeric > 0 then return jsonb_build_object('ok', false, 'outcome', 'owed_first', 'owed', m -> 'owed'); end if;
    if b.status = 'confirmed' and v_today < b.checkout_date and not coalesce((v_pol ->> 'deposit_return_before_checkout')::boolean, false) then
      return jsonb_build_object('ok', false, 'outcome', 'too_early');
    end if;
    select * into v_pay from public.booking_payments p
     where p.booking_id = b.id and p.direction = 'in' and p.voided_at is null and p.method is distinct from 'deposit'
     order by (p.kind = 'security_deposit') desc, p.created_at desc, p.id desc limit 1;
  end if;

  v_method := coalesce(v_method, v_pay.method);
  if v_method is null or v_method not in ('messenger_gcash', 'gcash_qr', 'bank', 'cash', 'other') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'method');
  end if;
  if v_ref is not null and v_ref !~ '^[A-Z0-9]{4,64}$' then v_ref := null; end if;
  if v_ref is null and v_method <> 'cash' then return jsonb_build_object('ok', false, 'outcome', 'reference_required'); end if;

  begin
    insert into public.booking_payments (id, property_id, booking_id, direction, kind, amount, method, reference, received_on, recorded_by, idempotency_key,
                                         change_id, refund_of_payment_id)
    values (v_id, b.property_id, b.id, 'out', p_kind, v_amount, v_method, v_ref, v_on, auth.uid(), p_idempotency_key, v_change,
            case when p_kind = 'refund' then p_refund_of_payment_id end);
    perform public._booking_payment_totals_v1(b.id, true);
  exception when others then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'write_refused', 'detail', sqlerrm);
  end;
  return jsonb_build_object('ok', true, 'outcome', 'recorded', 'already_processed', false, 'payment_id', v_id) || public._folio_totals_json_v1(b.id);
end $$;
revoke all on function public.booking_refund_record_v1(uuid, text, numeric, text, text, date, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_refund_record_v1(uuid, text, numeric, text, text, date, uuid, text) to authenticated;

-- 10. Backfill (plan section 9) -------------------------------------------------------------------------------------------------------------------------
-- Every direct booking with a total and no line gets its base_quote; a booking that is cancelled, declined, expired or a no-show and holds no live payment
-- also gets a cancellation_release for the same amount (net 0). A closed booking WITH a live payment gets the base_quote only (the folio flags needs_review).
-- No income row, payment row or booking row is changed; security_deposit_required stays null on old rows.
insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, checkin_after, checkout_after, policy_clause, reason, idempotency_key)
select b.property_id, b.id, gen_random_uuid(), 'base_quote', round(b.total_amount, 2), coalesce(b.checkout_date - b.checkin_date, 0), b.checkin_date, b.checkout_date,
       'policy:pre', 'Booked price (before the booking folio)', 'base:' || b.id::text
  from public.booking_inquiries b
 where b.source = 'direct' and b.total_amount is not null
   and not exists (select 1 from public.booking_adjustments a where a.booking_id = b.id)
on conflict (idempotency_key) do nothing;

insert into public.booking_adjustments (property_id, booking_id, change_id, kind, amount_delta, nights_delta, policy_clause, reason, idempotency_key)
select b.property_id, b.id, gen_random_uuid(), 'cancellation_release', -round(b.total_amount, 2), -coalesce(b.checkout_date - b.checkin_date, 0),
       'policy:pre', 'Closed before the booking folio', 'rel:' || b.id::text
  from public.booking_inquiries b
 where b.source = 'direct' and b.total_amount is not null and b.status in ('cancelled', 'declined', 'expired', 'no_show')
   and not exists (select 1 from public.booking_payments p where p.booking_id = b.id and p.voided_at is null and p.direction = 'in')
   and not exists (select 1 from public.booking_adjustments a where a.booking_id = b.id and a.kind = 'cancellation_release')
on conflict (idempotency_key) do nothing;
