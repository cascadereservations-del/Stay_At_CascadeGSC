-- r6 set B (Cascade Staff 3.10.0, go-live 2, owner approval 2026-12-22 "Build both"): Report a problem from the app, and pay request lines that say what they pay.
-- Boards: R6MProblem ("The problem reaches Needs you and is still posted to the Telegram OPS group, as today"), R6MPayFor ("A request lists what it pays,
-- one line each with its amount: cleaning fee per stay, mid-stay clean, transport, receipts. Same lines on Pay and expenses and on Today").
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- Before: Report a problem only copied the text and opened the team Telegram group; nothing reached the owner's Needs you. staff_pay_admin_list_v1 gave each
--   request line without its transport or receipt, and neither pay read said which stay a cleaning fee was for.
-- After:
--   staff_problem_report_v1(uuid, text, boolean, text, text)  new, authenticated. Any staff account that may report (report_supply: cleaner, supplies, inspector,
--                                     owner, admin) saves the problem as a work order (source cleaning_issue, due now, urgent and blocks_arrival when it blocks the
--                                     next guest, else high). tasks_list_v1 already lists open work orders, so it shows on the owner's and admin's Needs you as
--                                     "Due today" (then "Overdue") or, when it blocks the next guest, "At risk ... Blocks the next arrival". The optional photo is a
--                                     path upload-photo returned for this caller (<property>/<caller>/...), kept in evidence. Idempotent on the caller's key.
--                                     Returns what the report-problem function needs for the team Telegram post: the reporter's registered name (else the role
--                                     word), and the next guest's first name and check-in. The post itself is the report-problem edge function's.
--   r6b_pay_line_stay_v1(uuid, jsonb) internal: a pay line's stay {checkin_date, checkout_date}. A clean line: its report's check-out date, and the check-in of the
--                                     confirmed booking that checks out that day (else the report's own check-in when it is earlier); a paid-ahead line: its
--                                     check-out date and that booking's check-in. null when unknown. No grant.
--   staff_pay_admin_list_v1()         each request line also has transport, receipt_path (as staff_pay_history_v1), checkin_date, and checkout_date (now also for
--                                     a clean line). Every other key and the rest of the answer as before.
--   staff_pay_history_v1(date)        each line also has checkin_date and checkout_date (null when unknown). Everything else as before.
-- Each pay read is re-created only over a body it was reviewed against (main or the one-fee-per-stay body of PR 126 for the admin list; PR 124's or PR 129's for
-- the history; or this file's own): any other body stops the file. Both new bodies keep PR 126's rule (a report with no fee is not open work).
-- Rollback: supabase/rollbacks/20270129_r6b_problem_pay_lines.sql

do $g$
declare v_md5 text;
begin
  if to_regclass('public.work_orders') is null or to_regclass('public.staff_pay_requests') is null or to_regclass('public.calendar_events') is null
     or to_regprocedure('public.current_staff_authorized(text,uuid)') is null or to_regprocedure('public.staff_display_name_v1(uuid)') is null
     or to_regprocedure('public.r5_caller_role_v1()') is null or to_regprocedure('public.r5_role_label_v1(text)') is null
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cleaning_sessions' and column_name = 'fee_amount') then
    raise exception 'r6 set B: apply the r5 release, the pay tables and the work orders first' using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.staff_pay_admin_list_v1()');
  if v_md5 is distinct from 'e95f0323cd81df86f6ae324e84d42682' and v_md5 is distinct from 'ae47d0544e8a342ee7cbda9e298d530a' and v_md5 is distinct from '7a919ad3b98c3a3b1d00e9ee92ca4870' then
    raise exception 'r6 set B: staff_pay_admin_list_v1 is not a known body (md5 %): re-cut this file from the live body', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.staff_pay_history_v1(date)');
  if v_md5 is distinct from '687e4299806a6980cb8053b3171f7187' and v_md5 is distinct from '85404cd944ad8430f59f6f2f79d1a116' and v_md5 is distinct from '23230bc91c4283c299a3d18284715ad7' then
    raise exception 'r6 set B: staff_pay_history_v1 is not a known body (md5 %): re-cut this file from the live body', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
end $g$;

-- 1. Report a problem ----------------------------------------------------------------------------------------------------------------------------------
create or replace function public.staff_problem_report_v1(p_property_id uuid, p_text text, p_blocks boolean default false, p_photo_path text default null, p_key text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_text text; v_title text; v_photo text; v_key text; v_row public.work_orders%rowtype; v_created boolean := false;
  v_name text; v_next record; v_today date := public.manila_today(); v_blocks boolean := coalesce(p_blocks, false);
begin
  if v_uid is null or p_property_id is null or not public.current_staff_authorized('report_supply', p_property_id) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_text := btrim(coalesce(p_text, ''));
  if char_length(v_text) < 3 or char_length(v_text) > 1000 then return jsonb_build_object('ok', false, 'reason', 'bad_text'); end if;
  if p_key is null or p_key !~ '^[A-Za-z0-9_-]{16,120}$' then return jsonb_build_object('ok', false, 'reason', 'bad_key'); end if;
  v_photo := nullif(btrim(coalesce(p_photo_path, '')), '');
  -- only a photo upload-photo stored for this caller on this property (<property>/<caller>/<submission>/<file>)
  if v_photo is not null and (char_length(v_photo) > 300 or position('..' in v_photo) > 0
                              or v_photo !~ ('^' || p_property_id::text || '/' || v_uid::text || '/[0-9A-Za-z_][0-9A-Za-z_./-]*$')) then
    return jsonb_build_object('ok', false, 'reason', 'bad_photo_path');
  end if;
  v_key := 'problem:' || v_uid::text || ':' || p_key;
  -- the title is the first 200 characters on one line; the description keeps every word
  v_title := left(btrim(regexp_replace(v_text, '\s+', ' ', 'g')), 200);
  v_name := coalesce(public.staff_display_name_v1(v_uid), public.r5_role_label_v1(public.r5_caller_role_v1()));

  select * into v_row from public.work_orders where idempotency_key = v_key;
  if not found then
    insert into public.work_orders (property_id, source_kind, source_ref, title, description, priority, blocks_arrival, due_at, status, evidence, created_by, idempotency_key)
    values (p_property_id, 'cleaning_issue', 'staff_app:' || p_key, v_title,
            'Reported in the Staff app by ' || v_name || ' on ' || to_char(v_today, 'FMDD Mon YYYY') || case when v_blocks then '. Blocks the next guest' else '' end || ': ' || v_text,
            case when v_blocks then 'urgent' else 'high' end, v_blocks, now(), 'open',
            case when v_photo is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('kind', 'photo', 'bucket', 'cleaning-photos', 'path', v_photo)) end,
            v_uid, v_key)
    on conflict (idempotency_key) do nothing
    returning * into v_row;
    v_created := found;
    if not v_created then select * into v_row from public.work_orders where idempotency_key = v_key; end if;
  end if;

  select nullif(split_part(btrim(coalesce(e.guest_name, '')), ' ', 1), '') guest, e.checkin_date into v_next
    from public.calendar_events e
   where e.property_id = p_property_id and e.status = 'confirmed' and e.checkin_date >= v_today
   order by e.checkin_date limit 1;
  return jsonb_build_object('ok', true, 'id', v_row.id, 'created', v_created, 'title', v_row.title, 'blocks_arrival', v_row.blocks_arrival,
    'reporter', v_name, 'photo_path', v_row.evidence -> 0 ->> 'path', 'next_guest', v_next.guest, 'next_checkin', v_next.checkin_date);
end $$;
revoke all on function public.staff_problem_report_v1(uuid, text, boolean, text, text) from public, anon;
grant execute on function public.staff_problem_report_v1(uuid, text, boolean, text, text) to authenticated;
comment on function public.staff_problem_report_v1(uuid, text, boolean, text, text) is
  'r6 set B (Staff 3.10.0, board R6MProblem): a staff account that may report (report_supply) saves a problem as an open work order (cleaning_issue, due now; urgent and blocks_arrival when it blocks the next guest, else high), so it shows on Needs you through tasks_list_v1. Text 3 to 1000 characters; optional photo path of the caller''s own upload-photo folder; idempotent on (caller, key). {ok, id, created, title, blocks_arrival, reporter, photo_path, next_guest, next_checkin}; refusal {ok:false, reason: not_authorized | bad_text | bad_key | bad_photo_path}. The team Telegram post is the report-problem function''s.';

-- 2. A pay line's stay ----------------------------------------------------------------------------------------------------------------------------------
create or replace function public.r6b_pay_line_stay_v1(p_property_id uuid, p_line jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_co date; v_ci date; v_own date;
begin
  begin
    if p_line ->> 'kind' = 'clean' and (p_line ->> 'session_id') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      select cs.checkout_date, cs.checkin_date into v_co, v_own from public.cleaning_sessions cs
       where cs.id = (p_line ->> 'session_id')::uuid and cs.property_id = p_property_id;
    elsif p_line ->> 'kind' = 'advance' and (p_line ->> 'checkout_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      v_co := (p_line ->> 'checkout_date')::date;
    end if;
  exception when others then v_co := null; v_own := null; -- a line that does not read is a line with no stay
  end;
  if v_co is null then return jsonb_build_object('checkin_date', null, 'checkout_date', nullif(p_line ->> 'checkout_date', '')); end if;
  select e.checkin_date into v_ci from public.calendar_events e
   where e.property_id = p_property_id and e.checkout_date = v_co and e.status = 'confirmed' and e.checkin_date < v_co
   order by e.checkin_date desc limit 1;
  if v_ci is null and v_own < v_co then v_ci := v_own; end if;
  return jsonb_build_object('checkin_date', v_ci, 'checkout_date', v_co);
end $$;
revoke all on function public.r6b_pay_line_stay_v1(uuid, jsonb) from public, anon, authenticated, service_role;
comment on function public.r6b_pay_line_stay_v1(uuid, jsonb) is
  'r6 set B (internal): a pay request line''s stay {checkin_date, checkout_date}. A clean line: its report''s check-out date and the check-in of the confirmed booking that checks out that day (else the report''s own check-in when earlier); a paid-ahead line: its check-out date and that booking''s check-in. Both null when unknown. No client grant.';

-- 3. The pay reads say what each line pays --------------------------------------------------------------------------------------------------------------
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
      -- r6 set B (board R6MPayFor): each line also says what it pays: transport and the receipt as on Pay and expenses, and for a clean the stay's dates
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('kind', l ->> 'kind', 'date', l ->> 'date', 'type', l ->> 'type',
                                                              'description', l ->> 'description', 'amount', l -> 'amount', 'guest', l ->> 'guest', 'checkout_date', l ->> 'checkout_date',
                                                              'transport', l -> 'transport',
                                                              'receipt_path', case when l ->> 'kind' = 'claim' and (l ->> 'claim_id') ~ '^[0-9a-fA-F-]{36}$'
                                                                                   then (select c.receipt_path from public.cleaning_expense_claims c where c.id = (l ->> 'claim_id')::uuid) end)
                                          || public.r6b_pay_line_stay_v1(c_prop, l) order by l ->> 'date'), '[]'::jsonb)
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
comment on function public.staff_pay_admin_list_v1() is
  'S82, S94, r6 set B: approve_payment (owner, admin, finance) only, Cascade property. {ok, requests (waiting first, then paid in the last 14 days, 30 at most; each line kind, date, type, description, amount, guest, checkout_date, transport, receipt_path, checkin_date: for a clean or paid-ahead line the stay''s dates, null when unknown), unrequested, advance_candidates, payees}. A report with fee_amount 0 is not unpaid work. Read only. Refusal {ok:false, reason:not_authorized}.';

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
                                 -- r6 set B (board R6MPayFor): for a clean, the stay's check-in and check-out (null when unknown)
                                 || public.r6b_pay_line_stay_v1(c_prop, l)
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
  'r6 (Staff 3.9.3, Pay and expenses), r6 set B: approve_payment (owner, admin, finance) only, Cascade property. {ok, month, requests: the requests paid in that Manila month (paid_at, newest first), open: the requests still waiting (any month)}, each row in the shape of staff_pay_admin_list_v1 plus proof_path and, per line, transport, receipt_path, checkin_date and checkout_date (the stay of a clean or paid-ahead line, null when unknown). In the open list a clean line whose report has fee_amount 0 (one fee per stay) is left out. Read only. Refusal {ok:false, reason:not_authorized}.';

notify pgrst, 'reload schema';
