-- Rollback of 20261227000000_booking_folio.sql. Compensating: it removes every trigger, function and policy this migration made at once,
-- puts the four replaced bodies back (two anchored replaces in staff_guest_ledger_v1, one in kpi_recompute_v1), and removes data only when nothing but this migration could have made it.
--   booking_adjustments        dropped only when every row is a base quote (key base:...) or a backfilled release (key rel:...).
--   booking_payments columns   dropped only when no row is an outgoing, deposit-method or change-tagged row; otherwise they STAY with a NOTICE.
--   booking_inquiries columns  follow the two lines above: they stay while either table holds data the old code cannot read.
--   transactions_source_check  put back without booking_adjustment only when no transaction row uses that source.
--   booking_policy row         deleted only while it still equals the seed; otherwise the row AND its closing policies stay.
-- Apply guest_match rollback (20261227_guest_match.sql) first: its functions call _folio_role_v1.
-- The old bodies below are the exact text of the live functions this migration replaced (md5 checks in the migration's section 0).
begin;

-- 1. Triggers: new guards off first, so the old bodies below run alone.
drop trigger if exists booking_deposit_required on public.booking_inquiries;
drop trigger if exists booking_base_quote on public.booking_inquiries;
drop trigger if exists booking_folio_soft_guard on public.booking_inquiries;
drop trigger if exists refund_row_guard on public.transactions;
drop trigger if exists booking_payment_rules on public.booking_payments;
drop trigger if exists booking_payment_bump on public.booking_payments;

-- 2. The replaced bodies.
create or replace function public._booking_payment_totals_v1(p_booking_id uuid, p_write boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_total numeric(12,2);
  v_paid numeric(12,2);
begin
  select round(b.total_amount, 2) into v_total from public.booking_inquiries b where b.id = p_booking_id;
  select coalesce(sum(p.amount), 0) into v_paid from public.booking_payments p
   where p.booking_id = p_booking_id and p.kind = 'stay' and p.voided_at is null;
  if v_total is not null then v_paid := least(v_paid, v_total); end if;
  if p_write and exists (select 1 from public.booking_payments p where p.booking_id = p_booking_id and p.kind = 'stay') then
    update public.booking_inquiries set deposit_amount = v_paid where id = p_booking_id and deposit_amount is distinct from v_paid;
  end if;
  return jsonb_build_object('total', v_total, 'paid', v_paid, 'owed', case when v_total is null then null else v_total - v_paid end);
end $$;

create or replace function public.guard_direct_booking_lifecycle_transition()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.source = 'direct' and new.status = 'confirmed'
    and old.status is distinct from 'confirmed' then
    if old.status in ('expired','cancelled','no_show') then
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

do $rb$
declare
  v_def text; v_new text;
  v_old constant text := $a$coalesce(sum(p.amount) filter (where p.kind = 'security_deposit'), 0)::numeric(12,2) as deposit$a$;
  v_to constant text := $a$coalesce(sum(case when p.direction = 'in' then p.amount else -p.amount end) filter (where p.kind in ('security_deposit', 'deposit_return', 'deposit_applied')), 0)::numeric(12,2) as deposit$a$;
  v_old2 constant text := $a$count(*) filter (where p.kind = 'stay')::int as pays$a$;
  v_to2 constant text := $a$count(*) filter (where p.kind = 'stay' and p.direction = 'in' and p.method is distinct from 'deposit')::int as pays$a$;
begin
  v_def := pg_get_functiondef(to_regprocedure('public.staff_guest_ledger_v1(uuid,uuid,uuid)'));
  if v_def is not null and (length(v_def) - length(replace(v_def, v_to, ''))) / length(v_to) = 1
     and (length(v_def) - length(replace(v_def, v_to2, ''))) / length(v_to2) = 1 then
    execute replace(replace(v_def, v_to, v_old), v_to2, v_old2);
  else
    raise notice 'booking_folio rollback: the ledger deposit or payment-count expression was not found exactly once; staff_guest_ledger_v1 left as it is';
  end if;
end $rb$;

-- the KPI revenue of a direct stay goes back to total_amount (the s117 body)
do $rb$
declare
  v_def text;
  v_old constant text := $a$i.checkout_date - i.checkin_date, i.total_amount$a$;
  v_to constant text := $a$i.checkout_date - i.checkin_date, i.total_amount - coalesce((select sum(ad.amount_delta) from public.booking_adjustments ad where ad.booking_id = i.id and ad.is_extra), 0)$a$;
begin
  v_def := pg_get_functiondef(to_regprocedure('public.kpi_recompute_v1(uuid,date,date)'));
  if v_def is not null and (length(v_def) - length(replace(v_def, v_to, ''))) / length(v_to) = 1 then
    execute replace(v_def, v_to, v_old);
  else
    -- an exception, not a notice: kpi_recompute_v1 is SQL-language (no dependency tracking), so dropping booking_adjustments below would break it at runtime
    raise exception 'booking_folio rollback: the kpi_recompute_v1 direct-leg expression was not found exactly once; restore kpi_recompute_v1 by hand before the rollback';
  end if;
end $rb$;

-- 3. Functions (the nine RPCs, the helpers, the trigger functions).
drop function if exists public.booking_change_v1(uuid,date,date,boolean,integer,numeric,numeric,text[],text,text);
drop function if exists public.booking_change_v1(uuid,date,date,boolean,integer,numeric,numeric,text[],text,text,uuid);
drop function if exists public.booking_cancel_v1(uuid,text,boolean,integer,numeric,numeric,text,text);
drop function if exists public.booking_reopen_v1(uuid,integer,text,text);
drop function if exists public.booking_charge_add_v1(uuid,text,numeric,numeric,numeric,text,text,uuid,integer,text);
drop function if exists public.booking_charge_reverse_v1(uuid,text,text);
drop function if exists public.booking_deposit_apply_v1(uuid,numeric,integer,text);
drop function if exists public.booking_refund_record_v1(uuid,text,numeric,text,text,date,uuid,text);
drop function if exists public.staff_booking_folio_v1(uuid,uuid,text);
drop function if exists public.booking_policy_set_v1(text,jsonb,text);
drop function if exists public._folio_conflicts_v1(uuid,date,date,text[]);
drop function if exists public._folio_night_price_v1(uuid,date);
drop function if exists public._folio_deposit_to_stay_v1(uuid,numeric,uuid,text);
drop function if exists public._folio_mark_v1(uuid);
drop function if exists public._folio_sync_v1(uuid,text);
drop function if exists public._folio_ensure_base_v1(uuid);
drop function if exists public._folio_adj_v1(uuid,uuid,text,numeric,integer,date,date,date,date,jsonb,text,text,uuid,uuid,text,uuid);
drop function if exists public._folio_floor_v1(numeric);
drop function if exists public._folio_role_v1(uuid,text);
drop function if exists public._folio_totals_json_v1(uuid);
drop function if exists public._folio_money_v1(uuid);
drop function if exists public._booking_policy_v1();
drop function if exists public.fn_booking_deposit_required();
drop function if exists public.fn_booking_base_quote();
drop function if exists public.fn_booking_folio_soft_guard();
drop function if exists public.fn_refund_row_guard();
drop function if exists public.fn_booking_payment_rules();
drop function if exists public.fn_booking_payment_bump();

-- 4. Data. Each block keeps what it cannot prove it made.
do $rb$
declare
  v_pay_keep boolean; v_adj_keep boolean; v_tx_keep boolean; v_pol_keep boolean;
begin
  -- booking_payments
  select exists (select 1 from public.booking_payments where direction <> 'in' or change_id is not null or refund_of_payment_id is not null
                    or kind in ('refund', 'deposit_return', 'deposit_applied') or method = 'deposit') into v_pay_keep;
  if v_pay_keep then
    raise notice 'booking_folio rollback: booking_payments holds outgoing, deposit-method or change-tagged rows; columns and widened checks STAY';
  else
    alter table public.booking_payments drop constraint if exists booking_payments_direction_kind_check;
    alter table public.booking_payments drop constraint if exists booking_payments_direction_check;
    alter table public.booking_payments drop constraint if exists booking_payments_kind_check;
    alter table public.booking_payments drop constraint if exists booking_payments_method_check;
    drop index if exists public.booking_payments_refund_of_idx;
    alter table public.booking_payments drop column if exists refund_of_payment_id;
    alter table public.booking_payments drop column if exists change_id;
    alter table public.booking_payments drop column if exists direction;
    alter table public.booking_payments add constraint booking_payments_kind_check check (kind in ('stay', 'security_deposit'));
    alter table public.booking_payments add constraint booking_payments_method_check check (method in ('messenger_gcash', 'gcash_qr', 'bank', 'cash', 'other'));
  end if;

  -- booking_adjustments
  select exists (select 1 from public.booking_adjustments a
                  where not ((a.kind = 'base_quote' and starts_with(a.idempotency_key, 'base:'))
                          or (a.kind = 'cancellation_release' and starts_with(a.idempotency_key, 'rel:')))) into v_adj_keep;
  if v_adj_keep then
    raise notice 'booking_folio rollback: booking_adjustments holds lines the migration did not write; the table, its append-only guard and the booking_inquiries columns STAY';
  else
    drop table public.booking_adjustments;
    drop function if exists public.fn_booking_adjustments_append_only();
  end if;

  -- booking_inquiries columns
  if v_adj_keep or v_pay_keep then
    raise notice 'booking_folio rollback: folio_version and security_deposit_required STAY';
  else
    alter table public.booking_inquiries drop column if exists folio_version;
    alter table public.booking_inquiries drop column if exists security_deposit_required;
  end if;

  -- transactions_source_check
  select exists (select 1 from public.transactions where source = 'booking_adjustment') into v_tx_keep;
  if v_tx_keep then
    raise notice 'booking_folio rollback: transactions rows use source booking_adjustment; transactions_source_check keeps it';
  else
    alter table public.transactions drop constraint if exists transactions_source_check;
    alter table public.transactions add constraint transactions_source_check
      check (source = any (array['telegram', 'ocr', 'booking', 'manual', 'import', 'airbnb', 'airbnb_email', 'airbnb_payout_email', 'direct_booking', 'cleaner_fee', 'refund', 'bill', 'inventory'])) not valid;
    alter table public.transactions validate constraint transactions_source_check;
  end if;

  -- booking_policy row and the policies that close it
  select exists (select 1 from public.app_settings where key = 'booking_policy' and value <> '{"policy_version": 1}'::jsonb) into v_pol_keep;
  if v_pol_keep then
    raise notice 'booking_folio rollback: the booking_policy row was changed after the seed; the row and its closing policies STAY';
  else
    drop policy if exists app_settings_booking_policy_closed_anon on public.app_settings;
    drop policy if exists app_settings_booking_policy_closed_staff on public.app_settings;
    drop policy if exists app_settings_booking_policy_closed_ins on public.app_settings;
    drop policy if exists app_settings_booking_policy_closed_upd on public.app_settings;
    drop policy if exists app_settings_booking_policy_closed_del on public.app_settings;
    delete from public.app_settings where key = 'booking_policy';
  end if;
end $rb$;

commit;
