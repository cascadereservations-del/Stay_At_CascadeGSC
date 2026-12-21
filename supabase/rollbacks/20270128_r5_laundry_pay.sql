-- Rollback of 20270128000400_r5_laundry_pay.sql (r5_server_20270128, 5 of 7). Roll back 7, 6, 5, 4, 3, 2, 1 in that order.
-- Takes the supplies branch out of staff_pay_candidates_v1 / staff_pay_request_create_v2, the 'supplies' line out of staff_pay_settle_v1 and the 'roles' key
-- out of admin_pay_rates_v1 (reverse anchor patches: each r5 line must occur exactly once, else the rollback refuses); drops the release trigger, the
-- supplies helpers, admin_add_role_pay_rate_v1, staff_role_pay_rates (DATA LOSS: the supplies rates) and supplies_handoffs.pay_request_id / paid_at /
-- paid_txn_id (DATA LOSS: which run was paid; the expense rows in transactions stay).
-- Refuses (55000) when the release is not applied, or while a requested or paying request carries a supplies (or laundry) line (it could not be settled any more).
-- The app keeps working: a supplies account gets not_authorized on the pay page again. One transaction: a refusal changes nothing.
begin;

do $r$
declare
  v_def text;
  c_gate constant text := '  if v_uid is null or not public.current_staff_authorized(''submit_cleaning'', c_prop) then';
  c_cand constant text := '  if v_uid is not null and public.staff_pay_supplies_caller_v1(c_prop) then return public.staff_pay_supplies_candidates_v1(c_prop); end if; -- r5 supplies' || chr(10);
  c_crea constant text := '  if v_uid is not null and public.staff_pay_supplies_caller_v1(c_prop) then -- r5 supplies' || chr(10)
                          || '    return public.staff_pay_supplies_create_v1(c_prop, p_sessions, p_claim_ids, p_extras, p_advance, p_idempotency_key);' || chr(10)
                          || '  end if;' || chr(10);
  c_s1n constant text := '    elsif v_l->>''kind'' in (''supplies'', ''laundry'') then -- r5 supplies: the run must still be held by this request and not yet paid' || chr(10)
                         || '      if not public.staff_pay_supplies_line_ok_v1(v_r.id, v_l) then' || chr(10)
                         || '        return jsonb_build_object(''ok'', false, ''reason'', ''already_paid'', ''date'', v_l->>''date'', ''status'', v_r.status);' || chr(10)
                         || '      end if;' || chr(10);
  c_s2n constant text := '    elsif v_l->>''kind'' in (''supplies'', ''laundry'') then -- r5 supplies: one expense row per run' || chr(10)
                         || '      perform public.staff_pay_supplies_settle_line_v1(v_r.id, v_r.property_id, v_r.payee_name, v_r.ref, v_l, case when v_web then p_actor else ''Telegram: '' || p_actor end);' || chr(10);
  c_ar constant text := '''history'', v_hist);';
  c_arn constant text := '''history'', v_hist, ''roles'', public.staff_role_pay_rates_json_v1(p_property_id)); -- r5 supplies';
begin
  if to_regclass('public.staff_role_pay_rates') is null then
    raise exception using errcode = '55000', message = 'r5 supplies pay rollback: staff_role_pay_rates is missing, so the release is not applied here (nothing to roll back)';
  end if;
  if exists (select 1 from public.staff_pay_requests q, jsonb_array_elements(q.lines) l where q.status in ('requested', 'paying') and l ->> 'kind' in ('supplies', 'laundry')) then
    raise exception using errcode = '55000', message = 'r5 supplies pay rollback: a requested or paying request carries a supplies line; pay or cancel it first';
  end if;
  v_def := replace(pg_get_functiondef('public.staff_pay_candidates_v1()'::regprocedure), chr(13), '');
  if (length(v_def) - length(replace(v_def, c_cand, ''))) / length(c_cand) <> 1 then raise exception using errcode = '55000', message = 'r5 supplies pay rollback: staff_pay_candidates_v1 does not carry the r5 line exactly once'; end if;
  execute replace(v_def, c_cand, '');
  v_def := replace(pg_get_functiondef('public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)'::regprocedure), chr(13), '');
  if (length(v_def) - length(replace(v_def, c_crea, ''))) / length(c_crea) <> 1 then raise exception using errcode = '55000', message = 'r5 supplies pay rollback: staff_pay_request_create_v2 does not carry the r5 lines exactly once'; end if;
  execute replace(v_def, c_crea, '');
  v_def := replace(pg_get_functiondef('public.staff_pay_settle_v1(uuid,bigint,text,text,jsonb)'::regprocedure), chr(13), '');
  if (length(v_def) - length(replace(v_def, c_s1n, ''))) / length(c_s1n) <> 1 or (length(v_def) - length(replace(v_def, c_s2n, ''))) / length(c_s2n) <> 1 then
    raise exception using errcode = '55000', message = 'r5 supplies pay rollback: staff_pay_settle_v1 does not carry the two r5 blocks exactly once';
  end if;
  execute replace(replace(v_def, c_s1n, ''), c_s2n, '');
  v_def := replace(pg_get_functiondef('public.admin_pay_rates_v1(uuid)'::regprocedure), chr(13), '');
  if (length(v_def) - length(replace(v_def, c_arn, ''))) / length(c_arn) <> 1 then raise exception using errcode = '55000', message = 'r5 supplies pay rollback: admin_pay_rates_v1 does not carry the roles key exactly once'; end if;
  execute replace(v_def, c_arn, c_ar);
end $r$;

drop trigger if exists staff_pay_release_supplies_runs on public.staff_pay_requests;
drop function if exists public.staff_pay_release_supplies_runs();
drop function if exists public.staff_pay_supplies_settle_line_v1(uuid, uuid, text, text, jsonb, text);
drop function if exists public.staff_pay_supplies_line_ok_v1(uuid, jsonb);
drop function if exists public.staff_pay_supplies_create_v1(uuid, jsonb, uuid[], jsonb, jsonb, text);
drop function if exists public.staff_pay_supplies_candidates_v1(uuid);
drop function if exists public.staff_pay_supplies_caller_v1(uuid);
drop function if exists public.admin_add_role_pay_rate_v1(uuid, text, date, numeric, text);
drop function if exists public.staff_role_pay_rates_json_v1(uuid);
drop function if exists public.staff_role_pay_rate_v1(uuid, text, date);
drop table if exists public.staff_role_pay_rates;
drop function if exists public.staff_role_pay_rates_append_only();
alter table public.supplies_handoffs drop column if exists pay_request_id, drop column if exists paid_at, drop column if exists paid_txn_id;
notify pgrst, 'reload schema';
commit;
