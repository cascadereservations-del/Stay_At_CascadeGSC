-- Rollback of 20270129000400_r6b_problem_pay_lines.sql (r6 set B): staff_pay_admin_list_v1 and staff_pay_history_v1 as they were before it (the one-fee-per-stay
-- body of PR 126 and PR 129's body), and staff_problem_report_v1 and r6b_pay_line_stay_v1 dropped. The work orders the app already saved are KEPT (no data
-- loss): they stay on Tasks and Needs you until someone closes them. The 3.10.0 app keeps working: Report a problem then says it could not send and offers the
-- team group, and the pay lines show the day instead of the stay. One transaction: a refusal changes nothing.
begin;

do $r$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.staff_pay_admin_list_v1()');
  if v_md5 is distinct from '7a919ad3b98c3a3b1d00e9ee92ca4870' and v_md5 is distinct from 'ae47d0544e8a342ee7cbda9e298d530a' then
    raise exception using errcode = '55000', message = format('r6 set B rollback: staff_pay_admin_list_v1 is not the set B body (md5 %s): re-cut this file', coalesce(v_md5, 'missing'));
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.staff_pay_history_v1(date)');
  if v_md5 is distinct from '23230bc91c4283c299a3d18284715ad7' and v_md5 is distinct from '85404cd944ad8430f59f6f2f79d1a116' then
    raise exception using errcode = '55000', message = format('r6 set B rollback: staff_pay_history_v1 is not the set B body (md5 %s): re-cut this file', coalesce(v_md5, 'missing'));
  end if;
end $r$;

-- the one-fee-per-stay body (PR 126: 20270129000200_one_fee_per_stay.sql over 20261027000000_s94_pay_ahead.sql)
create or replace function public.staff_pay_admin_list_v1() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare c_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'; v_rows jsonb; v_unreq jsonb; v_adv jsonb; v_payees jsonb;
begin
  if auth.uid() is null or not public.current_staff_authorized('approve_payment', c_prop) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', q.id, 'ref', q.ref, 'status', q.status, 'payee_name', q.payee_name, 'total', q.total_amount, 'created_at', q.created_at,
      'paying_by_name', q.paying_by_name, 'paying_by_user_id', case when q.status = 'paying' then q.paying_by_user_id end, 'paying_at', q.paying_at, 'sent_said_at', q.sent_said_at, 'paid_at', q.paid_at, 'paid_by_name', q.paid_by_name,
      'has_proof', q.proof_file_unique_id is not null, 'bank_reference', q.proof_reference,
      'has_qr', exists (select 1 from public.staff_details d where d.user_id = q.payee_user_id and d.payout_qrph is not null),
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('kind', l ->> 'kind', 'date', l ->> 'date', 'type', l ->> 'type',
                                                              'description', l ->> 'description', 'amount', l -> 'amount', 'guest', l ->> 'guest', 'checkout_date', l ->> 'checkout_date') order by l ->> 'date'), '[]'::jsonb)
                  from jsonb_array_elements(q.lines) l)
    ) order by (q.status in ('requested', 'paying')) desc, q.created_at desc), '[]'::jsonb)
    into v_rows
    from (select * from public.staff_pay_requests r
           where r.property_id = c_prop
             and (r.status in ('requested', 'paying') or (r.status = 'paid' and r.paid_at > now() - interval '14 days'))
           order by (r.status in ('requested', 'paying')) desc, r.created_at desc limit 30) q;
  -- S82: unpaid work that is in no request, one entry per staff member. The same rule as staff_pay_candidates_v1 (a clean is open while
  -- fee_paid_at and pay_request_id are null, priced by the rate row in force on its pay day; a claim while pending_review or approved and in no
  -- request); a clean with no rate row is left out, as there. total = bases + claims (transport is counted only when chosen at create time).
  with ses as (
    select cs.submitted_by_user_id uid, cs.id, d.d, coalesce(cs.cleaning_type, 'turnover') typ, r.base, r.transport, cs.cleaned_at
      from public.cleaning_sessions cs
      cross join lateral (select public.s_pay_day_v1(cs.checkout_date, cs.checkin_date, cs.cleaned_at) d) d
      cross join lateral public.s_pay_price_v1(cs.cleaning_type, d.d) r
     where cs.property_id = c_prop and cs.submitted_by_user_id is not null and cs.fee_paid_at is null and cs.pay_request_id is null and cs.fee_amount is distinct from 0
  ), clm as (
    select k.submitted_by_user_id uid, k.id, k.expense_date d, k.description, k.amount, k.receipt_path is not null receipt, k.created_at
      from public.cleaning_expense_claims k
     where k.property_id = c_prop and k.submitted_by_user_id is not null
       and k.status in ('pending_review', 'approved') and k.pay_request_id is null
  ), who as (
    select w.uid, coalesce((select nullif(btrim(c.cleaner_name), '') from public.cleaning_sessions c
                             where c.property_id = c_prop and c.submitted_by_user_id = w.uid order by c.cleaned_at desc limit 1), 'Staff') name
      from (select uid from ses union select uid from clm) w
      join public.staff_access_profiles p on p.user_id = w.uid
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'payee_user_id', w.uid, 'payee_name', w.name, 'self', w.uid = auth.uid(),
      'has_qr', exists (select 1 from public.staff_details d where d.user_id = w.uid and d.payout_qrph is not null),
      'total', coalesce((select sum(s.base) from ses s where s.uid = w.uid), 0) + coalesce((select sum(k.amount) from clm k where k.uid = w.uid), 0),
      'sessions', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'date', s.d, 'type', s.typ, 'base', s.base, 'transport', s.transport)
                                             order by s.d, s.cleaned_at) from ses s where s.uid = w.uid), '[]'::jsonb),
      'claims', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'date', k.d, 'description', k.description, 'amount', k.amount, 'receipt', k.receipt)
                                           order by k.d, k.created_at) from clm k where k.uid = w.uid), '[]'::jsonb)
    ) order by lower(w.name), w.uid), '[]'::jsonb)
    into v_unreq from who w;
  -- S94: checkouts with no report yet (30 days, a named guest) that no live request already pays ahead. Rate = turnover on that date, as create_v2 prices it.
  select coalesce(jsonb_agg(jsonb_build_object('checkout_date', m.d, 'guest', m.g, 'base', r.base, 'transport', r.transport) order by m.d), '[]'::jsonb)
    into v_adv
    from (select g.checkout_date d, min(nullif(split_part(btrim(g.guest_name), ' ', 1), '')) g
            from public.get_missed_cleanings(c_prop, 30) g where nullif(btrim(coalesce(g.guest_name, '')), '') is not null group by g.checkout_date) m
    cross join lateral public.s_pay_price_v1('turnover', m.d) r
   where not exists (select 1 from public.staff_pay_requests q, jsonb_array_elements(q.lines) l
                      where q.property_id = c_prop and q.status <> 'cancelled' and l ->> 'kind' = 'advance' and l ->> 'checkout_date' = m.d::text);
  -- S94: everyone who may be paid (current staff allowed to submit cleanings, not disabled), so pay-ahead can pick someone with no unpaid session
  select coalesce(jsonb_agg(jsonb_build_object('user_id', p.user_id,
      'name', coalesce((select nullif(btrim(c.cleaner_name), '') from public.cleaning_sessions c where c.property_id = c_prop and c.submitted_by_user_id = p.user_id order by c.cleaned_at desc limit 1),
                       (select nullif(btrim(u.raw_app_meta_data ->> 'display_name'), '') from auth.users u where u.id = p.user_id),
                       (select nullif(btrim(u.raw_user_meta_data ->> 'display_name'), '') from auth.users u where u.id = p.user_id), 'Staff'),
      'has_qr', exists (select 1 from public.staff_details d where d.user_id = p.user_id and d.payout_qrph is not null)) order by p.user_id), '[]'::jsonb)
    into v_payees
    from public.staff_access_profiles p
   where p.disabled_at is null and public.staff_access_allowed(p.role, 'submit_cleaning', p.disabled_at, null)
     and exists (select 1 from public.staff_property_access a where a.user_id = p.user_id and a.property_id = c_prop);
  return jsonb_build_object('ok', true, 'requests', v_rows, 'unrequested', v_unreq, 'advance_candidates', v_adv, 'payees', v_payees);
end $$;
revoke all on function public.staff_pay_admin_list_v1() from public, anon;
grant execute on function public.staff_pay_admin_list_v1() to authenticated;
comment on function public.staff_pay_admin_list_v1() is null;

-- PR 129's body (20270129000300_r6_report_photos.sql)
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
                  from jsonb_array_elements(q.lines) l
                 -- r6 (one fee per stay, PR 126): in a waiting request, a clean line whose report has no fee is not open work
                 where not (q.is_open and l ->> 'kind' = 'clean' and (l ->> 'session_id') ~ '^[0-9a-fA-F-]{36}$'
                            and exists (select 1 from public.cleaning_sessions cs where cs.id = (l ->> 'session_id')::uuid and cs.fee_amount = 0)))) row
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
  'r6 (Staff 3.9.3, Pay and expenses): approve_payment (owner, admin, finance) only, Cascade property. {ok, month, requests: the requests paid in that Manila month (paid_at, newest first), open: the requests still waiting (any month)}, each row in the shape of staff_pay_admin_list_v1 plus proof_path and, per line, transport and receipt_path. In the open list a clean line whose report has fee_amount 0 (one fee per stay) is left out. Read only. Refusal {ok:false, reason:not_authorized}.';

drop function if exists public.staff_problem_report_v1(uuid, text, boolean, text, text);
drop function if exists public.r6b_pay_line_stay_v1(uuid, jsonb);
notify pgrst, 'reload schema';
commit;
