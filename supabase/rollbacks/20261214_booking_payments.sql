-- Rollback of 20261214000000_booking_payments.sql. Compensating: it removes the triggers and functions at once, and removes data
-- only when nothing but this migration could have made it.
--   booking_payments  dropped only when every row is an untouched payment row 1 (made from deposit_amount or the approved
--                     review's evidence, both kept, so applying again writes it again). Otherwise the table
--                     STAYS (owner/admin read; nothing can write to it) and deposit_amount keeps the paid sums.
--   home_city         dropped only when empty in every row, otherwise kept.
-- Nothing in transactions, booking_inquiries, calendar or evidence rows is changed or deleted. Applying the migration again after
-- this file works. Order: take the callers down first (Staff payments block, staff-payment-proof, guest-facebook-enrich).
begin;

drop trigger if exists booking_confirmed_payment_first on public.booking_inquiries;
drop trigger if exists booking_confirmed_facebook_enrich on public.booking_inquiries;
drop function if exists public.fn_booking_confirmed_payment_first();
drop function if exists public.fn_booking_confirmed_facebook_enrich();
drop function if exists public.booking_payment_add_v1(uuid, text, numeric, text, text, date, text);
drop function if exists public.booking_payment_void_v1(uuid, text);
drop function if exists public.booking_payment_proof_set_v1(uuid, text, text, uuid);
drop function if exists public.receipt_prior_use_v1(uuid, text, text, uuid);
drop function if exists public.guest_facebook_target_v1(uuid);
drop function if exists public.guest_facebook_enrich_v1(uuid, jsonb);
drop function if exists public._booking_payments_backfill_v1();
drop function if exists public.booking_payment_first_v1(uuid);
drop function if exists public._booking_payment_totals_v1(uuid, boolean);
drop function if exists public._payment_evidence_withdrawn_v1(uuid, text);

do $payments$
declare v_kept integer;
begin
  if to_regclass('public.booking_payments') is null then return; end if;
  lock table public.booking_payments in access exclusive mode;
  select count(*) into v_kept from public.booking_payments
   where idempotency_key not like 'first:%' or proof_path is not null or voided_at is not null;
  if v_kept = 0 then
    drop table public.booking_payments;
    raise notice 'rollback 20261214: booking_payments dropped (first rows only)';
  else
    raise notice 'rollback 20261214: booking_payments KEPT, % row(s) hold payments, proofs or removals', v_kept;
  end if;
end $payments$;

do $city$
declare v_used boolean;
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'guest_profile_details' and column_name = 'home_city') then return; end if;
  execute 'select exists (select 1 from public.guest_profile_details where home_city is not null)' into v_used;
  if v_used then
    raise notice 'rollback 20261214: guest_profile_details.home_city KEPT, it holds values';
  else
    alter table public.guest_profile_details drop column home_city;
  end if;
end $city$;

commit;
