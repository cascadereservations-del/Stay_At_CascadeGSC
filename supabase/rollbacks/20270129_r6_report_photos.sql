-- Rollback of 20270129000300_r6_report_photos.sql (r6 set A): cleaning_reports_v1, cleaning_report_v1 and staff_pay_history_v1 as they were before it
-- (the r5 bodies and PR 124's), and the two internal helpers dropped. The column cleaning_sessions.photo_manifest is KEPT with its rows (no data loss;
-- submit-cleaning keeps writing it and nothing reads it). To drop it too, after this file: alter table public.cleaning_sessions drop column photo_manifest;
-- The app keeps working: a report then has none of the r6 keys and the screen looks as it did in 3.9.2. One transaction: a refusal changes nothing.
begin;

do $r$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.cleaning_report_v1(uuid)');
  if v_md5 is distinct from 'e5008e853dffeeaa09d9cf11d632835f' and v_md5 is distinct from '9fe5e5abd1c08f4f1e8d44cb061f469f' then
    raise exception using errcode = '55000', message = format('r6 report photos rollback: cleaning_report_v1 is not the r6 body (md5 %s): re-cut this file', coalesce(v_md5, 'missing'));
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.cleaning_reports_v1(text,integer)');
  if v_md5 is distinct from 'c36c850ed5921b54013e05ea1bb0d6a5' and v_md5 is distinct from '91d4ca07e06e0774ecca042f74924da4' then
    raise exception using errcode = '55000', message = format('r6 report photos rollback: cleaning_reports_v1 is not the r6 body (md5 %s): re-cut this file', coalesce(v_md5, 'missing'));
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.staff_pay_history_v1(date)');
  if v_md5 is distinct from '85404cd944ad8430f59f6f2f79d1a116' and v_md5 is distinct from '687e4299806a6980cb8053b3171f7187' then
    raise exception using errcode = '55000', message = format('r6 report photos rollback: staff_pay_history_v1 is not the r6 body (md5 %s): re-cut this file', coalesce(v_md5, 'missing'));
  end if;
end $r$;

-- the r5 list (20270128000300_r5_reports.sql)
create or replace function public.cleaning_reports_v1(p_kind text default 'cleaning', p_limit integer default 30)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_limit int := least(greatest(coalesce(p_limit, 30), 1), 100); v_rows jsonb;
begin
  if auth.uid() is null or v_role is null or not public.staff_access_allowed(v_role, 'read_finance', null, null) then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_kind = 'laundry' then p_kind := 'supplies'; end if;  -- the old word for the same reports
  if p_kind is null or p_kind not in ('cleaning', 'supplies') then raise exception 'kind_invalid' using errcode = '22023'; end if;
  if p_kind = 'cleaning' then
    select coalesce(jsonb_agg(to_jsonb(x) order by x.submitted_at desc, x.id), '[]'::jsonb) into v_rows from (
      select cs.id, 'cleaning'::text as kind, ev.uid as stay_uid,
             nullif(split_part(btrim(coalesce(nullif(btrim(cs.last_guest_name), ''), ev.guest_name, '')), ' ', 1), '') as guest_first,
             cs.cleaned_at as submitted_at,
             coalesce(public.staff_display_name_v1(cs.submitted_by_user_id), nullif(btrim(cs.cleaner_name), '')) as by_name,
             coalesce(cs.issue_count, 0) as issues, rv.reviewed_at, public.staff_display_name_v1(rv.reviewed_by) as reviewed_by_name,
             nx.uid as next_stay_uid, nullif(split_part(btrim(coalesce(nx.guest_name, '')), ' ', 1), '') as next_guest_first
        from public.cleaning_sessions cs
        left join lateral (select e.uid, e.guest_name from public.calendar_events e
                            where e.property_id = cs.property_id and e.status = 'confirmed' and cs.checkout_date is not null and e.checkout_date = cs.checkout_date
                              and (cs.checkin_date is null or e.checkin_date = cs.checkin_date)
                            order by e.checkin_date desc, e.uid limit 1) ev on true
        left join lateral (select n.uid, n.guest_name from public.r5_report_next_stay_v1(cs.property_id, cs.checkout_date, cs.cleaned_at, ev.uid) n) nx on true
        left join public.cleaning_report_reviews rv on rv.report_id = cs.id
       where cs.property_id in (select p.id from public.properties p where public.current_staff_authorized('read_finance', p.id))
       order by cs.cleaned_at desc, cs.id limit v_limit) x;
  else
    select coalesce(jsonb_agg(to_jsonb(x) order by x.submitted_at desc, x.id), '[]'::jsonb) into v_rows from (
      select h.id, 'supplies'::text as kind, h.stay_uid,
             nullif(split_part(btrim(coalesce(ev.guest_name, '')), ' ', 1), '') as guest_first,
             h.handed_at as submitted_at, public.staff_display_name_v1(h.handed_by) as by_name,
             (select count(*) from jsonb_array_elements(h.items) i where i -> 'short' = 'true'::jsonb or i -> 'done' = 'false'::jsonb)::int as issues,
             rv.reviewed_at, public.staff_display_name_v1(rv.reviewed_by) as reviewed_by_name,
             h.stay_uid as next_stay_uid, nullif(split_part(btrim(coalesce(ev.guest_name, '')), ' ', 1), '') as next_guest_first
        from public.supplies_handoffs h
        left join public.calendar_events ev on ev.property_id = h.property_id and ev.uid = h.stay_uid
        left join public.cleaning_report_reviews rv on rv.report_id = h.id and rv.reviewed_at >= h.handed_at  -- a re-saved hand-off is unreviewed again
       where h.property_id in (select p.id from public.properties p where public.current_staff_authorized('read_finance', p.id))
       order by h.handed_at desc, h.id limit v_limit) x;
  end if;
  return jsonb_build_object('ok', true, 'kind', p_kind, 'rows', v_rows);
end $$;
revoke all on function public.cleaning_reports_v1(text, integer) from public, anon, service_role;
grant execute on function public.cleaning_reports_v1(text, integer) to authenticated;
comment on function public.cleaning_reports_v1(text, integer) is 'r5: the latest cleaning (cleaning_sessions) or supplies (supplies_handoffs; p_kind laundry = supplies) reports, newest first, at most 100: {id, kind, stay_uid, guest_first, submitted_at, by_name, issues, reviewed_at, reviewed_by_name, next_stay_uid, next_guest_first}. next_stay_uid = the arriving stay the clean prepared (a hand-off: its own stay). owner/admin/finance.';

-- the r5 report (20270128000300_r5_reports.sql)
create or replace function public.cleaning_report_v1(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := public.r5_caller_role_v1();
  cs public.cleaning_sessions%rowtype; h public.supplies_handoffs%rowtype; rv public.cleaning_report_reviews%rowtype;
  v_uid text; v_guest text; v_sections jsonb; v_photos jsonb; v_meter_photos jsonb; v_meters jsonb; v_prefix text; v_next_uid text; v_next_guest text;
begin
  if auth.uid() is null or v_role is null or not public.staff_access_allowed(v_role, 'read_finance', null, null) then raise exception 'forbidden' using errcode = '42501'; end if;
  select * into cs from public.cleaning_sessions s where s.id = p_id and s.property_id is not null and public.current_staff_authorized('read_finance', s.property_id);
  if found then
    select e.uid, e.guest_name into v_uid, v_guest from public.calendar_events e
     where e.property_id = cs.property_id and e.status = 'confirmed' and cs.checkout_date is not null and e.checkout_date = cs.checkout_date
       and (cs.checkin_date is null or e.checkin_date = cs.checkin_date) order by e.checkin_date desc, e.uid limit 1;
    select n.uid, n.guest_name into v_next_uid, v_next_guest from public.r5_report_next_stay_v1(cs.property_id, cs.checkout_date, cs.cleaned_at, v_uid) n;
    select coalesce(jsonb_agg(jsonb_build_object(
             'name', coalesce(nullif(btrim(x.s ->> 'title'), ''), 'Checklist'),
             'done', (select count(*) from jsonb_array_elements(x.s -> 'items') i where i -> 'checked' = 'true'::jsonb),
             'total', jsonb_array_length(x.s -> 'items'),
             'issues', (select coalesce(jsonb_agg(jsonb_build_object('text', i ->> 'text', 'photo_path', null) order by o), '[]'::jsonb)
                          from jsonb_array_elements(x.s -> 'items') with ordinality t(i, o) where i -> 'checked' is distinct from 'true'::jsonb))
           order by x.ord), '[]'::jsonb)
      into v_sections
      from jsonb_array_elements(case when jsonb_typeof(cs.checklist_details) = 'array' then cs.checklist_details else '[]'::jsonb end) with ordinality x(s, ord)
     where jsonb_typeof(x.s) = 'object' and jsonb_typeof(x.s -> 'items') = 'array';
    -- photos still in storage (expire-cleaning-photos removes them once Drive holds them): the session folder <property>/<user>/<submission>/
    v_prefix := cs.property_id::text || '/' || coalesce(cs.submitted_by_user_id::text, '-') || '/' || cs.submission_id || '/';
    select coalesce(jsonb_agg(o.name order by o.created_at, o.name), '[]'::jsonb),
           coalesce(jsonb_agg(o.name order by o.created_at, o.name) filter (where o.name ~* 'meter'), '[]'::jsonb)
      into v_photos, v_meter_photos
      from (select ob.name, ob.created_at from storage.objects ob
             where cs.submitted_by_user_id is not null and ob.bucket_id = 'cleaning-photos' and left(ob.name, length(v_prefix)) = v_prefix
             order by ob.created_at, ob.name limit 80) o;
    select jsonb_build_object('power', m.electric_curr, 'water', m.water_curr, 'power_used', m.electric_delta, 'water_used', m.water_delta,
                              'flag', m.meter_flag, 'photo_paths', v_meter_photos)
      into v_meters from public.meter_readings m where m.session_id = cs.id order by m.recorded_at desc limit 1;
    select * into rv from public.cleaning_report_reviews r where r.report_id = cs.id;
    return jsonb_build_object('ok', true, 'report', jsonb_build_object(
      'id', cs.id, 'kind', 'cleaning', 'stay_uid', v_uid,
      'next_stay_uid', v_next_uid, 'next_guest_first', nullif(split_part(btrim(coalesce(v_next_guest, '')), ' ', 1), ''),
      'guest_first', nullif(split_part(btrim(coalesce(nullif(btrim(cs.last_guest_name), ''), v_guest, '')), ' ', 1), ''),
      'submitted_at', cs.cleaned_at,
      'by_name', coalesce(public.staff_display_name_v1(cs.submitted_by_user_id), nullif(btrim(cs.cleaner_name), '')),
      'cleaning_type', coalesce(cs.cleaning_type, 'turnover'), 'completion_pct', cs.completion_pct, 'is_complete', cs.is_complete,
      'incomplete_reasons', to_jsonb(cs.incomplete_reasons), 'notes', cs.notes, 'issues', coalesce(cs.issue_count, 0),
      'sections', v_sections,
      'meters', coalesce(v_meters, jsonb_build_object('power', null, 'water', null, 'photo_paths', v_meter_photos)),
      'photos', v_photos,
      'reviewed_at', rv.reviewed_at, 'reviewed_by_name', public.staff_display_name_v1(rv.reviewed_by),
      'email_sent_at', null, 'email_archived', cs.session_folder_id is not null));
  end if;

  select * into h from public.supplies_handoffs x where x.id = p_id and public.current_staff_authorized('read_finance', x.property_id);
  if found then
    select e.guest_name into v_guest from public.calendar_events e where e.property_id = h.property_id and e.uid = h.stay_uid;
    select * into rv from public.cleaning_report_reviews r where r.report_id = h.id and r.reviewed_at >= h.handed_at;  -- a re-save voids an older mark
    return jsonb_build_object('ok', true, 'report', jsonb_build_object(
      'id', h.id, 'kind', 'supplies', 'stay_uid', h.stay_uid,
      'next_stay_uid', h.stay_uid, 'next_guest_first', nullif(split_part(btrim(coalesce(v_guest, '')), ' ', 1), ''),
      'guest_first', nullif(split_part(btrim(coalesce(v_guest, '')), ' ', 1), ''),
      'submitted_at', h.handed_at, 'by_name', public.staff_display_name_v1(h.handed_by), 'notes', h.note,
      'issues', (select count(*) from jsonb_array_elements(h.items) i where i -> 'short' = 'true'::jsonb or i -> 'done' = 'false'::jsonb),
      'sections', jsonb_build_array(jsonb_build_object('name', 'Supplies',
         'done', (select count(*) from jsonb_array_elements(h.items) i where i -> 'done' is distinct from 'false'::jsonb and i -> 'short' is distinct from 'true'::jsonb),
         'total', jsonb_array_length(h.items),
         'issues', (select coalesce(jsonb_agg(jsonb_build_object('text', (i ->> 'name') || case when i -> 'short' = 'true'::jsonb then ' (short)' else ' (not packed)' end, 'photo_path', null) order by o), '[]'::jsonb)
                      from jsonb_array_elements(h.items) with ordinality t(i, o) where i -> 'short' = 'true'::jsonb or i -> 'done' = 'false'::jsonb))),
      'items', h.items,
      'meters', null, 'photos', '[]'::jsonb,
      'reviewed_at', rv.reviewed_at, 'reviewed_by_name', public.staff_display_name_v1(rv.reviewed_by),
      'email_sent_at', null));
  end if;
  raise exception 'report_not_found' using errcode = 'P0002';
end $$;
revoke all on function public.cleaning_report_v1(uuid) from public, anon, service_role;
grant execute on function public.cleaning_report_v1(uuid) to authenticated;
comment on function public.cleaning_report_v1(uuid) is 'r5: one cleaning or supplies report: sections (done/total/issues), meters, photo paths still in the cleaning-photos bucket, review mark. owner/admin/finance. email_sent_at is null (not recorded); email_archived = Drive archive stored.';

-- PR 124's pay history (20270128000700_r6_pay_history.sql)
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

drop function if exists public.r6_report_photos_v1(uuid, uuid, text, jsonb);
drop function if exists public.r6_report_reason_line_v1(text);
notify pgrst, 'reload schema';
commit;
