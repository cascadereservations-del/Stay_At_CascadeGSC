-- Release booking_payments_20261214 (lane A, phase 2 of "record booking", D-444). Plan: docs/record-booking-phase2-20261129/plan.md 1.3, 2.3.
--   1. booking_payments   cash received against a booking. A later payment is a row HERE, never a second income row (G-P1): this file
--                         writes no transactions row. Every add and remove sets booking_inquiries.deposit_amount to the sum of live stay
--                         payments, capped at the total. Writing row 1 does not change deposit_amount.
--                         RLS on; owner/admin read (manage_booking); every write goes through the definer functions below. No hard delete.
--   2. Payment row 1      what was paid up to the confirm: the amount on the approved review's evidence, else deposit_amount (on a
--                         site booking that is the deposit ASKED for). Written by a trigger when a direct booking is confirmed, again
--                         (a no-op once any row exists) before a later payment, and back-filled here for bookings already confirmed.
--                         One per booking (key 'first:<booking id>'); a voided row 1 is never recreated.
--   3. RPCs               booking_payment_add_v1, booking_payment_void_v1 (signed-in owner/admin);
--                         booking_payment_first_v1, booking_payment_proof_set_v1, receipt_prior_use_v1 (service_role).
--   4. Facebook details   guest_profile_details.home_city; guest_facebook_target_v1 and guest_facebook_enrich_v1 (service_role): empty
--                         fields only, never an address; AFTER UPDATE trigger that calls the guest-facebook-enrich function on confirm.
-- No existing function is replaced, so there is no md5 guard. Grants stated in full (ML-21: production default privileges open new
-- tables and functions to anon). No begin/commit (the runner wraps it). Rollback: supabase/rollbacks/20261214_booking_payments.sql.

-- 1. Table -------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.booking_payments (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  booking_id uuid not null references public.booking_inquiries(id),
  kind text not null check (kind in ('stay', 'security_deposit')),
  amount numeric(12,2) not null check (amount > 0),
  -- null = not known (a site booking confirmed from a receipt names no method)
  method text check (method in ('messenger_gcash', 'gcash_qr', 'bank', 'cash', 'other')),
  reference text check (reference ~ '^[A-Z0-9]{4,64}$'),
  received_on date not null,
  proof_path text,
  content_hash text check (content_hash ~ '^[0-9a-f]{64}$'),
  evidence_candidate_id uuid references public.payment_evidence_candidates(id),
  recorded_by uuid,
  idempotency_key text not null unique check (char_length(idempotency_key) between 16 and 160),
  voided_at timestamptz,
  voided_by uuid,
  void_reason text,
  created_at timestamptz not null default now(),
  constraint booking_payments_void_needs_reason check ((voided_at is null) = (void_reason is null))
);
create index if not exists booking_payments_booking_idx on public.booking_payments (booking_id, created_at);
create index if not exists booking_payments_reference_idx on public.booking_payments (property_id, reference) where reference is not null;
comment on table public.booking_payments is
  'Cash received against a direct booking. Not income: income stays one transactions row per booking at the total. Soft void only; rows and proof files are kept until removed by hand.';

alter table public.booking_payments enable row level security;
revoke all on table public.booking_payments from public, anon, authenticated, service_role;
grant select on table public.booking_payments to authenticated, service_role;
drop policy if exists booking_payments_manage_read on public.booking_payments;
create policy booking_payments_manage_read on public.booking_payments for select to authenticated
  using (public.current_staff_authorized('manage_booking', property_id));

-- 2. Internal helpers (no client grants) -------------------------------------------------------------------------------------------------------------

-- 2.1 Payment row 1. Writes nothing unless the booking is a confirmed direct booking with no payment row at all and a positive
--     amount. With an approved review (the newest one) the amount is its evidence: the host's own paid_outside / reattest
--     entry, else the receipt as read. With no evidence amount it is deposit_amount. Capped at the total. Method and reference come
--     from the same review's evidence, the host's entry first. Returns the live row 1 of the booking (null when there is none or it
--     was removed), so staff-payment-proof can call it and attach the first proof. service_role only.
create or replace function public.booking_payment_first_v1(p_booking_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  v_ids uuid[];
  v_amount numeric(12,2);
  v_amount_candidate uuid;
  v_candidate uuid;
  v_ref text;
  v_method text;
  v_actor uuid;
  v_at timestamptz;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct' and status = 'confirmed';
  if not found or exists (select 1 from public.booking_payments p where p.booking_id = b.id) then
    return (select p.id from public.booking_payments p where p.idempotency_key = 'first:' || p_booking_id::text and p.voided_at is null);
  end if;

  select r.reviewer_user_id, r.reviewed_at, c.evidence_candidate_ids into v_actor, v_at, v_ids
    from public.payment_finance_reviews r
    join public.payment_evidence_comparisons c on c.id = r.comparison_id
   where r.booking_id = b.id and r.outcome = 'approved'
   order by r.created_at desc, r.id
   limit 1;

  select e.id, e.normalized_amount into v_amount_candidate, v_amount
    from public.payment_evidence_candidates e
   where e.id = any (v_ids) and e.booking_id = b.id and e.normalized_amount is not null and coalesce(e.normalized_currency, 'PHP') = 'PHP'
     and (e.source_type = 'receipt_ocr'
          or (e.source_type = 'manual_evidence' and e.advisory_labels && array['paid_outside', 'reattest']))
   order by (e.source_type = 'manual_evidence') desc, e.created_at desc, e.id
   limit 1;

  -- each value from the first record that has one, the host's own entry first: a re-attest may name no reference while the receipt does
  select (array_agg(e.id order by (e.source_type = 'manual_evidence') desc, e.created_at desc, e.id))[1],
         (array_agg(e.normalized_reference order by (e.source_type = 'manual_evidence') desc, e.created_at desc, e.id)
            filter (where e.normalized_reference is not null))[1],
         (array_agg(m.label order by (e.source_type = 'manual_evidence') desc, e.created_at desc, e.id)
            filter (where m.label is not null))[1]
    into v_candidate, v_ref, v_method
    from public.payment_evidence_candidates e
    left join lateral (select l as label from unnest(e.advisory_labels) l
                        where l in ('messenger_gcash', 'gcash_qr', 'bank', 'cash', 'other') limit 1) m on true
   where e.id = any (v_ids) and e.booking_id = b.id;

  v_amount := coalesce(v_amount, round(b.deposit_amount, 2));
  if v_amount is null or v_amount <= 0 or (b.total_amount is not null and round(b.total_amount, 2) <= 0) then
    return null;
  end if;

  insert into public.booking_payments (property_id, booking_id, kind, amount, method, reference, received_on,
                                       evidence_candidate_id, recorded_by, idempotency_key)
  values (b.property_id, b.id, 'stay', least(v_amount, coalesce(round(b.total_amount, 2), v_amount)),
          v_method, v_ref, (coalesce(v_at, b.submitted_at, now()) at time zone 'Asia/Manila')::date,
          coalesce(v_amount_candidate, v_candidate), v_actor, 'first:' || b.id::text)
  on conflict (idempotency_key) do nothing;
  return (select p.id from public.booking_payments p where p.idempotency_key = 'first:' || b.id::text and p.voided_at is null);
end $$;
revoke all on function public.booking_payment_first_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.booking_payment_first_v1(uuid) to service_role;

-- 2.2 The money of one booking; p_write puts the paid sum into deposit_amount, only once the booking has a stay payment row (live or
--     removed): without one, an unknown (null) deposit_amount stays unknown. A security deposit never counts as paid.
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
revoke all on function public._booking_payment_totals_v1(uuid, boolean) from public, anon, authenticated, service_role;

-- 2.3 Evidence that a removed payment itself brought in: it no longer blocks its reference, so a payment typed on the wrong
--     booking can be entered on the right one. That is the record booking_payment_add_v1 made for it, or a proof attached to a
--     later payment. What the booking already had (row 1's evidence, anything an approved review rests on) is never withdrawn.
create or replace function public._payment_evidence_withdrawn_v1(p_candidate_id uuid, p_artifact_id text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.booking_payments p
                  where p.voided_at is not null
                    and (p_artifact_id = 'payment:' || p.id::text
                         or (p.evidence_candidate_id = p_candidate_id and p.idempotency_key not like 'first:%'
                             and not exists (select 1 from public.payment_finance_reviews r
                                               join public.payment_evidence_comparisons c on c.id = r.comparison_id
                                              where r.booking_id = p.booking_id and r.outcome = 'approved'
                                                and p_candidate_id = any (c.evidence_candidate_ids))
                             and not exists (select 1 from public.booking_payments f
                                              where f.idempotency_key like 'first:%' and f.evidence_candidate_id = p_candidate_id))));
$$;
revoke all on function public._payment_evidence_withdrawn_v1(uuid, text) from public, anon, authenticated, service_role;

-- 3. RPCs --------------------------------------------------------------------------------------------------------------------------------------------

-- 3.1 Add a later payment. Outcomes: recorded | denied | invalid_input(field) | invalid_state(status or reason) |
--     amount_required | over_total | reference_required | reference_reused(prior_ref) | duplicate_payment(payment_id)
create or replace function public.booking_payment_add_v1(
  p_booking_id uuid, p_kind text, p_amount numeric, p_method text, p_reference text, p_received_on date, p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_today date := (now() at time zone 'Asia/Manila')::date;
  b public.booking_inquiries%rowtype;
  v_exist public.booking_payments%rowtype;
  v_amount numeric(12,2);
  v_method text := nullif(lower(btrim(coalesce(p_method, ''))), '');
  v_ref text := nullif(regexp_replace(upper(btrim(coalesce(p_reference, ''))), '[^A-Z0-9]', '', 'g'), '');
  v_on date;
  v_prior uuid;
  v_dup uuid;
  v_sum numeric(12,2);
  v_id uuid := gen_random_uuid();
  v_candidate uuid;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  -- an unknown booking answers like a forbidden one
  if v_uid is null or b.id is null or not coalesce(public.current_staff_authorized('manage_booking', b.property_id), false) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 or p_idempotency_key like 'first:%' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
  end if;

  -- The lock order of _confirm_direct_booking_core: the booking row, then the property (which serializes the reference check).
  select * into b from public.booking_inquiries where id = p_booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || b.property_id::text, 0));
  v_amount := case when p_amount > 0 and p_amount <= 99999999 then round(p_amount, 2) end;

  select * into v_exist from public.booking_payments where idempotency_key = p_idempotency_key;
  if found then
    if v_exist.booking_id is distinct from b.id or v_exist.kind is distinct from p_kind or v_exist.amount is distinct from v_amount then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'idempotency_key');
    end if;
    -- a replay of a payment since removed says so; it is not written again
    return jsonb_build_object('ok', true, 'outcome', 'recorded', 'already_processed', true, 'voided', v_exist.voided_at is not null,
                              'payment_id', v_exist.id, 'booking_id', b.id)
           || public._booking_payment_totals_v1(b.id, false);
  end if;

  if b.status is distinct from 'confirmed' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'status', b.status);
  end if;
  if p_kind is null or p_kind not in ('stay', 'security_deposit') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'kind');
  end if;
  if v_amount is null or v_amount <= 0 then
    return jsonb_build_object('ok', false, 'outcome', 'amount_required');
  end if;
  if v_method is null or v_method not in ('messenger_gcash', 'gcash_qr', 'bank', 'cash', 'other') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'method');
  end if;
  if char_length(coalesce(p_reference, '')) > 100 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reference');
  end if;
  -- The core's rule: cash may go without a reference (a malformed one is dropped); every other method needs a usable one.
  if v_ref is not null and v_ref !~ '^[A-Z0-9]{4,64}$' then
    v_ref := null;
  end if;
  if v_ref is null and v_method <> 'cash' then
    return jsonb_build_object('ok', false, 'outcome', 'reference_required');
  end if;
  v_on := coalesce(p_received_on, v_today);
  if v_on > v_today or v_on < v_today - 730 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'received_on');
  end if;

  -- Row 1 first, or the new sum would drop what was already paid.
  perform public.booking_payment_first_v1(b.id);

  if v_ref is not null then
    select x.booking_id into v_prior from (
      select e.booking_id, e.created_at from public.payment_evidence_candidates e
       where e.property_id = b.property_id and e.booking_id <> b.id and e.normalized_reference = v_ref
         and not public._payment_evidence_withdrawn_v1(e.id, e.source_artifact_id)
      union all
      select p.booking_id, p.created_at from public.booking_payments p
       where p.property_id = b.property_id and p.booking_id <> b.id and p.reference = v_ref and p.voided_at is null
    ) x order by x.created_at desc limit 1;
    if v_prior is not null then
      return jsonb_build_object('ok', false, 'outcome', 'reference_reused', 'prior_ref', upper(left(v_prior::text, 8)));
    end if;
    -- One transfer may pay both the stay and the deposit; the same reference twice for the same thing is a double entry.
    select p.id into v_dup from public.booking_payments p
     where p.booking_id = b.id and p.kind = p_kind and p.reference = v_ref and p.voided_at is null limit 1;
    if v_dup is not null then
      return jsonb_build_object('ok', false, 'outcome', 'duplicate_payment', 'payment_id', v_dup);
    end if;
  end if;

  if p_kind = 'stay' then
    if b.total_amount is null then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'total_unknown');
    end if;
    select coalesce(sum(p.amount), 0) into v_sum from public.booking_payments p
     where p.booking_id = b.id and p.kind = 'stay' and p.voided_at is null;
    -- phase 1 limit: the total plus PHP 1,000
    if v_sum + v_amount > b.total_amount + 1000 then
      return jsonb_build_object('ok', false, 'outcome', 'over_total', 'field', 'amount');
    end if;
  end if;

  insert into public.booking_payments (id, property_id, booking_id, kind, amount, method, reference, received_on, recorded_by, idempotency_key)
  values (v_id, b.property_id, b.id, p_kind, v_amount, v_method, v_ref, v_on, v_uid, p_idempotency_key);

  -- The reference goes on the evidence record too: the confirm core only looks there for a reused reference.
  if v_ref is not null then
    v_candidate := public.record_payment_evidence_candidate(
      b.id, 'manual_evidence', 'payment:' || v_id::text,
      encode(extensions.digest('staff-payment-v1|' || v_id::text, 'sha256'), 'hex'), 'staff-payment:' || v_id::text,
      'staff-payment-v1', now(), v_amount, 'PHP', v_ref, null, array['staff_payment', v_method], 'not_applicable', null);
    update public.booking_payments set evidence_candidate_id = v_candidate where id = v_id;
  end if;

  return jsonb_build_object('ok', true, 'outcome', 'recorded', 'already_processed', false, 'voided', false, 'payment_id', v_id, 'booking_id', b.id)
         || public._booking_payment_totals_v1(b.id, true);
end $$;
revoke all on function public.booking_payment_add_v1(uuid, text, numeric, text, text, date, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_payment_add_v1(uuid, text, numeric, text, text, date, text) to authenticated;
comment on function public.booking_payment_add_v1(uuid, text, numeric, text, text, date, text) is
  'Owner/admin: record cash received on a confirmed direct booking. Never writes income. deposit_amount = live stay payments, capped at the total.';

-- 3.2 Remove a payment entered by mistake. Crossed out, never deleted; the booking and its income row are not touched.
--     Outcomes: voided | denied | invalid_input(field)
create or replace function public.booking_payment_void_v1(p_payment_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  p public.booking_payments%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
  v_status text;
begin
  select * into p from public.booking_payments where id = p_payment_id;
  if v_uid is null or p.id is null or not coalesce(public.current_staff_authorized('manage_booking', p.property_id), false) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  select b.status into v_status from public.booking_inquiries b where b.id = p.booking_id for update;
  perform pg_advisory_xact_lock(hashtextextended('cascade-booking-property:' || p.property_id::text, 0));
  select * into p from public.booking_payments where id = p_payment_id for update;
  if p.voided_at is not null then
    return jsonb_build_object('ok', true, 'outcome', 'voided', 'already_processed', true, 'payment_id', p.id, 'booking_id', p.booking_id)
           || public._booking_payment_totals_v1(p.booking_id, false);
  end if;
  if char_length(v_reason) not between 3 and 500 then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'reason');
  end if;
  update public.booking_payments set voided_at = now(), voided_by = v_uid, void_reason = v_reason where id = p.id;
  return jsonb_build_object('ok', true, 'outcome', 'voided', 'already_processed', false, 'payment_id', p.id, 'booking_id', p.booking_id)
         || public._booking_payment_totals_v1(p.booking_id, true);
end $$;
revoke all on function public.booking_payment_void_v1(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.booking_payment_void_v1(uuid, text) to authenticated;

-- 3.3 Attach the stored proof (staff-payment-proof, after it authorised the caller). A payment keeps its first proof for good.
--     Outcomes: attached | invalid_input(field) | invalid_state(reason) | proof_exists
create or replace function public.booking_payment_proof_set_v1(p_payment_id uuid, p_path text, p_hash text, p_candidate_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  p public.booking_payments%rowtype;
  v_hash text := lower(coalesce(p_hash, ''));
begin
  select * into p from public.booking_payments where id = p_payment_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'payment_id');
  end if;
  -- only this booking's own folder in the booking-receipts bucket
  if p_path is null or p_path !~ ('^staff/' || p.booking_id::text || '/[A-Za-z0-9-]{8,64}\.(jpg|jpeg|png|webp|pdf)$') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'path');
  end if;
  if v_hash !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'hash');
  end if;
  if p_candidate_id is not null and not exists (select 1 from public.payment_evidence_candidates e
                                                 where e.id = p_candidate_id and e.booking_id = p.booking_id) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'candidate_id');
  end if;
  if p.proof_path is not null then
    if p.proof_path = p_path and p.content_hash = v_hash then
      return jsonb_build_object('ok', true, 'outcome', 'attached', 'already_processed', true, 'payment_id', p.id, 'booking_id', p.booking_id);
    end if;
    return jsonb_build_object('ok', false, 'outcome', 'proof_exists', 'payment_id', p.id, 'booking_id', p.booking_id);
  end if;
  if p.voided_at is not null then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', 'voided');
  end if;
  update public.booking_payments
     set proof_path = p_path, content_hash = v_hash, evidence_candidate_id = coalesce(p_candidate_id, evidence_candidate_id)
   where id = p.id;
  -- has_receipt on the booking: the first stay proof, only while the booking has no receipt of its own
  if p.kind = 'stay' then
    update public.booking_inquiries set receipt_image_path = p_path where id = p.booking_id and receipt_image_path is null;
  end if;
  return jsonb_build_object('ok', true, 'outcome', 'attached', 'already_processed', false, 'payment_id', p.id, 'booking_id', p.booking_id);
end $$;
revoke all on function public.booking_payment_proof_set_v1(uuid, text, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.booking_payment_proof_set_v1(uuid, text, text, uuid) to service_role;

-- 3.4 "Was this receipt used before?" without a stored candidate (the read mode of staff-payment-proof, where the booking may
--     not exist yet). Same columns and matching as prior_receipt_use_v1; nothing is written.
create or replace function public.receipt_prior_use_v1(p_property_id uuid, p_content_hash text, p_reference text, p_exclude_booking_id uuid default null)
returns table (booking_id uuid, guest_name text, seen_at timestamptz, match text)
language sql stable security definer set search_path = '' as $$
  with q as (
    select lower(nullif(btrim(coalesce(p_content_hash, '')), '')) as hash,
           nullif(regexp_replace(upper(btrim(coalesce(p_reference, ''))), '[^A-Z0-9]', '', 'g'), '') as ref
  ), hits as (
    select e.booking_id, e.created_at, case when e.content_hash = q.hash then 'image' else 'reference' end as match
      from q join public.payment_evidence_candidates e
        on e.property_id = p_property_id and (e.content_hash = q.hash or e.normalized_reference = q.ref)
     where not public._payment_evidence_withdrawn_v1(e.id, e.source_artifact_id)
    union all
    select p.booking_id, p.created_at, case when p.content_hash = q.hash then 'image' else 'reference' end
      from q join public.booking_payments p
        on p.property_id = p_property_id and (p.content_hash = q.hash or p.reference = q.ref)
     -- a removed row 1 still counts: its proof is the booking's original receipt, and may live only on this row
     where p.voided_at is null or p.idempotency_key like 'first:%'
  ), one as (
    select distinct on (h.booking_id) h.booking_id, h.created_at, h.match
      from hits h
     where h.booking_id is distinct from p_exclude_booking_id
     order by h.booking_id, (h.match = 'image') desc, h.created_at desc
  )
  select o.booking_id, b.guest_name, o.created_at, o.match
    from one o join public.booking_inquiries b on b.id = o.booking_id
   order by o.created_at desc
   limit 3;
$$;
revoke all on function public.receipt_prior_use_v1(uuid, text, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.receipt_prior_use_v1(uuid, text, text, uuid) to service_role;

-- 4. Facebook details --------------------------------------------------------------------------------------------------------------------------------
alter table public.guest_profile_details add column if not exists home_city text;
comment on column public.guest_profile_details.home_city is
  'City or town the guest typed or shared in the chat (D-444). Never a street address.';

-- 4.1 Which chat belongs to this booking. The function may not read guest_profile_details itself.
--     Outcomes: found | invalid_state(reason) | no_guest | no_thread
create or replace function public.guest_facebook_target_v1(p_booking_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  v_psid text;
begin
  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  if not found or b.status is distinct from 'confirmed' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', case when b.id is null then 'not_found' else 'not_confirmed' end);
  end if;
  if b.guest_id is null then
    return jsonb_build_object('ok', false, 'outcome', 'no_guest', 'booking_id', b.id);
  end if;
  select t.psid into v_psid from public.concierge_threads t
   where t.booking_flow ->> 'booking_id' = b.id::text order by t.updated_at desc, t.psid limit 1;
  if v_psid is null then
    select nullif(btrim(g.messenger_psid), '') into v_psid from public.guest_profile_details g where g.guest_id = b.guest_id;
  end if;
  if v_psid is null then
    return jsonb_build_object('ok', false, 'outcome', 'no_thread', 'booking_id', b.id);
  end if;
  return jsonb_build_object('ok', true, 'outcome', 'found', 'booking_id', b.id, 'guest_id', b.guest_id, 'psid', v_psid);
end $$;
revoke all on function public.guest_facebook_target_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.guest_facebook_target_v1(uuid) to service_role;

-- 4.2 Save what Messenger and the guest's own words gave. p_facts keys, all optional strings: psid, name, messenger_link, phone,
--     email, birthday (YYYY-MM-DD), city. Any other key (an address above all) refuses the whole call. Only empty fields are
--     filled; the Facebook name is also kept in contact_provenance.facebook_name so the app can offer it beside a different one.
--     A value that fails its check is skipped by name; the answer never repeats a value.
--     Outcomes: saved | unchanged | invalid_input(field) | invalid_state(reason) | no_guest
create or replace function public.guest_facebook_enrich_v1(p_booking_id uuid, p_facts jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  v_guest public.guests%rowtype;
  v_row public.guest_profile_details%rowtype;
  v_before jsonb;
  f jsonb := '{}'::jsonb;
  v_key text;
  v_value jsonb;
  v_text text;
  v_skipped jsonb := '[]'::jsonb;
  v_filled text[] := '{}'::text[];
  v_prov jsonb := '{}'::jsonb;
  v_birthday date;
  v_fb_name_new boolean := false;
begin
  if p_facts is null or jsonb_typeof(p_facts) <> 'object' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'facts');
  end if;
  if exists (select 1 from jsonb_object_keys(p_facts) k
              where k not in ('psid', 'name', 'messenger_link', 'phone', 'email', 'birthday', 'city')) then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'unknown_key');
  end if;

  select * into b from public.booking_inquiries where id = p_booking_id and source = 'direct';
  if not found or b.status is distinct from 'confirmed' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_state', 'reason', case when b.id is null then 'not_found' else 'not_confirmed' end);
  end if;
  select * into v_guest from public.guests where id = b.guest_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'outcome', 'no_guest', 'booking_id', b.id);
  end if;

  -- 1. Check each value. null or blank = not known: ignored.
  for v_key, v_value in select e.key, e.value from jsonb_each(p_facts) e order by e.key loop
    continue when jsonb_typeof(v_value) = 'null';
    if jsonb_typeof(v_value) <> 'string' then
      v_skipped := v_skipped || jsonb_build_object('field', v_key, 'reason', 'invalid');
      continue;
    end if;
    v_text := nullif(btrim(regexp_replace(v_value #>> '{}', '\s+', ' ', 'g')), '');
    continue when v_text is null;
    if v_key = 'phone' then v_text := regexp_replace(v_text, '[ ()-]', '', 'g'); end if;
    if v_key = 'email' then v_text := lower(v_text); end if;
    if v_key = 'birthday' then
      v_birthday := null;
      if v_text ~ '^\d{4}-\d{2}-\d{2}$' then
        begin v_birthday := v_text::date; exception when others then v_birthday := null; end;
      end if;
      if v_birthday is null or v_birthday < date '1900-01-01' then
        v_skipped := v_skipped || jsonb_build_object('field', v_key, 'reason', 'invalid');
        continue;
      end if;
      if v_birthday > (now() at time zone 'Asia/Manila')::date then
        v_skipped := v_skipped || jsonb_build_object('field', v_key, 'reason', 'future');
        continue;
      end if;
    elsif not coalesce(case v_key
        when 'psid' then v_text ~ '^[A-Za-z0-9_-]{1,200}$'
        when 'name' then char_length(v_text) between 2 and 120 and v_text !~ '[0-9]{4}|@'
        when 'messenger_link' then char_length(v_text) <= 500
             and v_text ~ '^https://((www[.])?(messenger[.]com|facebook[.]com|m[.]me)|business[.]facebook[.]com)/'
        when 'phone' then v_text ~ '^[+]?[0-9]{7,15}$'
        when 'email' then char_length(v_text) <= 200 and v_text ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$'
        -- a city or town and at most its province: anything that reads like an address is dropped
        when 'city' then char_length(v_text) between 2 and 60 and v_text !~ '[0-9#@/:]' and v_text !~ ',.*,'
             and v_text !~* '\m(blk|block|lot|street|road|avenue|purok|prk|brgy|bgy|barangay|subdivision|subd|village|phase|sitio|zone|house|unit|apartment|apt|building|bldg|floor|highway|drive|homes|heights|residence|residences|residencia|tower|towers|estate|estates|villa|villas|garden|gardens|park|hills|ville|place|court|townhomes|town ?house|condo)\M'
             and v_text !~* '\m(st|rd|ave|dr)[.]'
      end, false) then
      v_skipped := v_skipped || jsonb_build_object('field', v_key, 'reason', 'invalid');
      continue;
    end if;
    f := f || jsonb_build_object(v_key, v_text);
  end loop;

  -- 2. Fill what is empty. A profile row is made only when there is something to say.
  if f = '{}'::jsonb then
    return jsonb_build_object('ok', true, 'outcome', 'unchanged', 'booking_id', b.id, 'guest_id', v_guest.id,
                              'filled', '[]'::jsonb, 'skipped', v_skipped);
  end if;
  insert into public.guest_profile_details(guest_id, property_id) values (v_guest.id, v_guest.property_id) on conflict (guest_id) do nothing;
  select * into v_row from public.guest_profile_details where guest_id = v_guest.id for update;
  v_before := to_jsonb(v_row);

  if f ? 'psid' and nullif(btrim(v_row.messenger_psid), '') is null then
    v_row.messenger_psid := f ->> 'psid'; v_filled := v_filled || 'psid'::text;
  end if;
  if f ? 'messenger_link' and nullif(btrim(v_row.messenger_link), '') is null then
    v_row.messenger_link := f ->> 'messenger_link'; v_filled := v_filled || 'messenger_link'::text;
  end if;
  if (f ? 'psid' or f ? 'messenger_link') and v_row.preferred_channel is null then
    v_row.preferred_channel := 'messenger'; v_filled := v_filled || 'preferred_channel'::text;
  end if;
  if f ? 'name' then
    if nullif(btrim(v_row.display_name), '') is null then
      v_row.display_name := f ->> 'name'; v_filled := v_filled || 'name'::text;
      v_prov := v_prov || jsonb_build_object('name', 'facebook');
    end if;
    if v_row.contact_provenance ->> 'facebook_name' is distinct from f ->> 'name' then
      v_fb_name_new := true;
      v_prov := v_prov || jsonb_build_object('facebook_name', f ->> 'name');
    end if;
  end if;
  if f ? 'phone' and nullif(btrim(v_row.contact_number), '') is null then
    v_row.contact_number := f ->> 'phone'; v_filled := v_filled || 'phone'::text;
    v_prov := v_prov || jsonb_build_object('phone', 'chat');
  end if;
  if f ? 'birthday' and v_row.birthday is null then
    v_row.birthday := (f ->> 'birthday')::date; v_filled := v_filled || 'birthday'::text;
    v_prov := v_prov || jsonb_build_object('birthday', 'chat');
  end if;
  if f ? 'city' and nullif(btrim(v_row.home_city), '') is null then
    v_row.home_city := f ->> 'city'; v_filled := v_filled || 'city'::text;
    v_prov := v_prov || jsonb_build_object('city', 'chat');
  end if;
  if f ? 'email' and nullif(btrim(v_guest.email), '') is null then
    -- the value passed the e-mail pattern and is lower case: record_offline_booking_v1's rule for email_normalized
    update public.guests set email = f ->> 'email', email_normalized = coalesce(nullif(btrim(email_normalized), ''), f ->> 'email')
     where id = v_guest.id;
    v_filled := v_filled || 'email'::text;
    v_prov := v_prov || jsonb_build_object('email', 'chat');
  end if;

  if cardinality(v_filled) = 0 and not v_fb_name_new then
    return jsonb_build_object('ok', true, 'outcome', 'unchanged', 'booking_id', b.id, 'guest_id', v_guest.id,
                              'filled', '[]'::jsonb, 'skipped', v_skipped);
  end if;
  -- address is not in this list, on purpose
  update public.guest_profile_details set
    messenger_psid = v_row.messenger_psid, messenger_link = v_row.messenger_link, preferred_channel = v_row.preferred_channel,
    display_name = v_row.display_name, contact_number = v_row.contact_number, birthday = v_row.birthday, home_city = v_row.home_city,
    contact_provenance = contact_provenance || v_prov || jsonb_build_object('at', now()),
    updated_at = now(), version = version + 1
  where guest_id = v_guest.id returning * into v_row;
  insert into public.guest_profile_history(guest_id, changed_by, before_state, after_state, reason)
  values (v_guest.id, null, v_before, to_jsonb(v_row), 'facebook details on booking confirm');
  return jsonb_build_object('ok', true, 'outcome', 'saved', 'booking_id', b.id, 'guest_id', v_guest.id,
                            'filled', to_jsonb(v_filled), 'skipped', v_skipped);
end $$;
revoke all on function public.guest_facebook_enrich_v1(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.guest_facebook_enrich_v1(uuid, jsonb) to service_role;

-- 5. On confirm (every path flips booking_inquiries.status) ---------------------------------------------------------------------------------------------
-- 5.1 Payment row 1. A failure never blocks the confirm; booking_payment_add_v1 writes the row before the first later payment.
create or replace function public.fn_booking_confirmed_payment_first()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  begin
    perform public.booking_payment_first_v1(new.id);
  exception when others then
    raise warning 'fn_booking_confirmed_payment_first %: %', new.id, sqlstate;
  end;
  return null;
end $$;
revoke all on function public.fn_booking_confirmed_payment_first() from public, anon, authenticated, service_role;

-- 5.2 Facebook details, as the confirm core queues the confirmation message: pg_net sends only if the confirm commits. A missing
--     pg_net or Vault (rehearsal, CI) or a failed enqueue never blocks the confirm. The function skips what is already saved.
create or replace function public.fn_booking_confirmed_facebook_enrich()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_secret text;
begin
  begin
    if to_regnamespace('net') is not null and to_regclass('vault.decrypted_secrets') is not null then
      select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret';
      if coalesce(length(v_secret), 0) > 0 then
        perform net.http_post(
          url     := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/guest-facebook-enrich',
          headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
          body    := jsonb_build_object('booking_id', new.id),
          timeout_milliseconds := 45000);
      end if;
    end if;
  exception when others then
    raise warning 'fn_booking_confirmed_facebook_enrich %: not queued (%)', new.id, sqlstate;
  end;
  return null;
end $$;
revoke all on function public.fn_booking_confirmed_facebook_enrich() from public, anon, authenticated, service_role;

drop trigger if exists booking_confirmed_payment_first on public.booking_inquiries;
create trigger booking_confirmed_payment_first
after update of status on public.booking_inquiries
for each row when (new.source = 'direct' and new.status = 'confirmed' and old.status is distinct from 'confirmed')
execute function public.fn_booking_confirmed_payment_first();

drop trigger if exists booking_confirmed_facebook_enrich on public.booking_inquiries;
create trigger booking_confirmed_facebook_enrich
after update of status on public.booking_inquiries
for each row when (new.source = 'direct' and new.status = 'confirmed' and old.status is distinct from 'confirmed')
execute function public.fn_booking_confirmed_facebook_enrich();

-- 6. Back-fill payment row 1 for bookings already confirmed (no proof). Cancelled bookings get none. A function so the suite can run
--    the same loop on a fixture; no client role may call it. Safe to run again: a booking with any payment row is left alone.
create or replace function public._booking_payments_backfill_v1()
returns integer language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  for r in select b.id from public.booking_inquiries b where b.source = 'direct' and b.status = 'confirmed' order by b.id loop
    perform public.booking_payment_first_v1(r.id);
  end loop;
  return (select count(*)::integer from public.booking_payments p where p.idempotency_key like 'first:%');
end $$;
revoke all on function public._booking_payments_backfill_v1() from public, anon, authenticated, service_role;

do $backfill$
begin
  raise notice 'booking_payments back-fill: % first payment row(s)', public._booking_payments_backfill_v1();
end $backfill$;
