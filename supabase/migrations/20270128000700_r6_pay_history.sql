-- r6 (Cascade Staff 3.9.3, round 6, owner approval 2026-12-22: "create a tab to easily review staff payments and expenses including those which
-- were previously released"; his pick "Today and more": the Pay and expenses screen opens from the Today Pay staff tile and More > Money).
-- Before: staff_pay_admin_list_v1 keeps only the last 14 days of paid requests, so a month further back had no paid staff requests to show.
-- After: one read, staff_pay_history_v1(p_month), with the same role guard and the same row shape as staff_pay_admin_list_v1:
--   requests  the requests PAID in that Manila month (paid_at), newest first, each with its lines
--   open      the requests still waiting (requested, paying), any month, newest first, each with its lines
-- Each line also carries transport (clean lines, when stored) and receipt_path (claim lines with a receipt in the private cleaning-photos bucket);
-- each request carries proof_path (the payment screenshot in cleaning-photos, when it was added in the app). Read only: no table, no row changes.
-- The app leaves out the ledger rows that a paid request already wrote (source cleaner_fee, "Pay request <ref>."), so nothing counts twice.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction. Rollback: supabase/rollbacks/20270128_r6_pay_history.sql

do $g$
begin
  if to_regclass('public.staff_pay_requests') is null or to_regprocedure('public.current_staff_authorized(text,uuid)') is null
     or to_regprocedure('public.staff_pay_admin_list_v1()') is null then
    raise exception 'r6 pay history: staff_pay_requests, current_staff_authorized and staff_pay_admin_list_v1 must exist first' using errcode = '55000';
  end if;
end $g$;

create or replace function public.staff_pay_history_v1(p_month date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  c_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_m0 date; v_m1 date; v_paid jsonb; v_open jsonb;
begin
  if auth.uid() is null or not public.current_staff_authorized('approve_payment', c_prop) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_m0 := date_trunc('month', coalesce(p_month, (now() at time zone 'Asia/Manila')::date))::date;
  v_m1 := (v_m0 + interval '1 month')::date;

  with q as (
    select r.*, (r.status in ('requested', 'paying')) is_open
      from public.staff_pay_requests r
     where r.property_id = c_prop
       and (r.status in ('requested', 'paying')
            or (r.status = 'paid' and r.paid_at >= (v_m0::timestamp at time zone 'Asia/Manila') and r.paid_at < (v_m1::timestamp at time zone 'Asia/Manila')))
  ), j as (
    select q.is_open, q.created_at, q.paid_at, jsonb_build_object(
      'id', q.id, 'ref', q.ref, 'status', q.status, 'payee_name', q.payee_name, 'total', q.total_amount, 'created_at', q.created_at,
      'paying_by_name', q.paying_by_name, 'paying_by_user_id', case when q.status = 'paying' then q.paying_by_user_id end, 'paying_at', q.paying_at,
      'sent_said_at', q.sent_said_at, 'paid_at', q.paid_at, 'paid_by_name', q.paid_by_name,
      'has_proof', q.proof_file_unique_id is not null, 'bank_reference', q.proof_reference,
      'proof_path', coalesce(q.proof_path, case when q.proof_file_unique_id like 'web:%' then q.proof_file_id end),
      'has_qr', exists (select 1 from public.staff_details d where d.user_id = q.payee_user_id and d.payout_qrph is not null),
      'lines', (select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('kind', l ->> 'kind', 'date', l ->> 'date', 'type', l ->> 'type',
                                 'description', l ->> 'description', 'amount', l -> 'amount', 'transport', l -> 'transport', 'guest', l ->> 'guest',
                                 'checkout_date', l ->> 'checkout_date',
                                 'receipt_path', case when l ->> 'kind' = 'claim' and (l ->> 'claim_id') ~ '^[0-9a-fA-F-]{36}$'
                                                      then (select c.receipt_path from public.cleaning_expense_claims c where c.id = (l ->> 'claim_id')::uuid) end))
                                 order by l ->> 'date'), '[]'::jsonb)
                  from jsonb_array_elements(q.lines) l)) row
      from q
  )
  select coalesce(jsonb_agg(j.row order by j.paid_at desc) filter (where not j.is_open), '[]'::jsonb),
         coalesce(jsonb_agg(j.row order by j.created_at desc) filter (where j.is_open), '[]'::jsonb)
    into v_paid, v_open
    from j;

  return jsonb_build_object('ok', true, 'month', v_m0, 'requests', v_paid, 'open', v_open);
end $$;

revoke all on function public.staff_pay_history_v1(date) from public, anon;
grant execute on function public.staff_pay_history_v1(date) to authenticated;
comment on function public.staff_pay_history_v1(date) is
  'r6 (Staff 3.9.3, Pay and expenses): approve_payment (owner, admin, finance) only, Cascade property. {ok, month, requests: the requests paid in that Manila month (paid_at, newest first), open: the requests still waiting (any month)}, each row in the shape of staff_pay_admin_list_v1 plus proof_path and, per line, transport and receipt_path. Read only. Refusal {ok:false, reason:not_authorized}.';
