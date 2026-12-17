-- Rollback of 20270110000000_verifier_r1_handled.sql (Lloyd 2026-12-17). Restores the four function bodies the release replaced and drops exactly what it added (ML-77).
-- The bodies below are the live bodies read 2026-12-17 (docs/verifier-fixes-20261217/live-bodies), CR stripped. md5 of prosrc with CR stripped: apply_verifier_run_v1 3c6f92c08cb44f6aa42208ebfa296ad7; ack_verifier_finding_v1 ab4a1f471bd403334600db15da0fb6c6; telegram_ack_verifier_finding_v1 1a25ab60f9f354eed719d77b8fef5736; staff_verifier_findings_v1 a3105f802f8bec48bedf3da5af0df0fb.
-- Data note: the event log, ack_kind, ack_reason, ack_fp and reopen_cause are dropped with their objects. A finding accepted under R1 stays acknowledged; under the restored bodies a
-- changed detail reopens it and a red one reopens after 3 days like any snooze. Run the Edge Function / Staff rollback first (they call accept and read reopen_cause), then this file.
begin;

-- Guard (cleanup R1 M7 / R3 minor 2): refuse (55000, nothing changes) unless each function is still the body this release wrote, or already the restored body. A later release that replaced one is never reverted by accident.
do $$
declare r record; v_md5 text;
begin
  for r in select * from (values
    ('apply_verifier_run_v1', 'af22e5144024e1bc5a0448d10465377d', '3c6f92c08cb44f6aa42208ebfa296ad7'),
    ('ack_verifier_finding_v1', 'a156453a4008a6aaffd2f52acf179e8e', 'ab4a1f471bd403334600db15da0fb6c6'),
    ('telegram_ack_verifier_finding_v1', 'b0fea62212966862b8e8790293d0dc8d', '1a25ab60f9f354eed719d77b8fef5736'),
    ('staff_verifier_findings_v1', '92153aa52f56fa3d1c2934876c0ddf51', 'a3105f802f8bec48bedf3da5af0df0fb')
  ) as t(fn, release_md5, restored_md5) loop
    select md5(replace(p.prosrc, E'\r', '')) into v_md5 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = r.fn;
    if v_md5 is null then raise exception 'verifier r1 rollback: public.% is missing', r.fn using errcode = '55000'; end if;
    if v_md5 not in (r.release_md5, r.restored_md5) then raise exception 'verifier r1 rollback: public.% is not the body this release wrote (md5 %)', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $$;

drop trigger if exists verifier_finding_event_trg on public.verifier_findings;

create or replace function public.apply_verifier_run_v1(p_scope text, p_found jsonb, p_now timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $fn$
declare
  v_checks text[];
  v_new      jsonb := '[]'::jsonb;
  v_remind   jsonb := '[]'::jsonb;
  v_resolved jsonb := '[]'::jsonb;
  r record;
begin
  if p_scope not in ('hourly', 'daily') then
    raise exception 'scope must be hourly or daily' using errcode = '22023';
  end if;
  if p_found is null or jsonb_typeof(p_found) <> 'array' then
    raise exception 'p_found must be a json array' using errcode = '22023';
  end if;

  v_checks := case p_scope
    -- V13 (model budget) is raised by the system-verifier Edge Function in both scopes (D-227).
    -- V14-V18 (API governor, D-294) are raised by the Edge Function in the daily scope; V14-V15 hourly too (urgent).
    -- V8 (receipt reused on two live bookings, s78) runs in both scopes, so a finding that is gone resolves either way.
    -- V19 (month KPIs against the raw books, s91) is raised by run_system_verifier_v1 in the daily scope only.
    -- s143b / meter guard (D-461): V24 (meter guard findings, meter_guard_findings_v1) is raised by the system-verifier Edge Function in the daily scope only, so it resolves in the daily scope only.
    -- s115: V20 (pay records vs calendar and reports) and V22 (paid API credit gone) are raised by run_system_verifier_v1 in both scopes, V21 (calendar vs reservations) in the daily scope.
    when 'hourly' then array['V1','V2','V3','V4','V5','V7','V7b','V8','V11','V12','V13','V14','V15','V20','V22','V23']
    else                array['V1','V2','V3','V4','V5','V6','V7','V7b','V8','V10','V11','V12','V13','V14','V15','V16','V17','V18','V19','V20','V21','V22','V23','V24']
  end;

  -- Everything seen in this run: insert it, or mark it seen again. A finding
  -- that has been acknowledged stays acknowledged unless its shape changed,
  -- which is what the design's detail->>'n' comparison is for; here the whole
  -- detail is compared, because these checks carry ids rather than a count.
  for r in select value as v from jsonb_array_elements(p_found) loop
    -- An ALREADY-ACCEPTED finding is born acknowledged and never alerts. Only
    -- V10 sets detail.accepted, and only for K16's ledger_duplicates n=2. The
    -- on-conflict branch below still flips it back to open the moment the
    -- detail changes, which is what makes this safe: accepting a shape is not
    -- accepting the check forever.
    insert into public.verifier_findings as f
      (key, check_id, severity, title, detail, status, first_seen, last_seen)
    values (r.v->>'key', r.v->>'check_id', r.v->>'severity', r.v->>'title',
            coalesce(r.v->'detail', '{}'::jsonb),
            case when coalesce(r.v->'detail'->>'accepted', '') = 'true'
                 then 'acknowledged' else 'open' end,
            p_now, p_now)
    on conflict (key) do update
      set last_seen = p_now,
          severity  = excluded.severity,
          title     = excluded.title,
          detail    = excluded.detail,
          status    = case
                        when f.status = 'resolved' then 'open'
                        when f.status = 'acknowledged' and f.detail <> excluded.detail then 'open'
                        else f.status
                      end,
          resolved_at = null,
          resolved_by = null;
  end loop;

  -- s115: an acknowledged RED finding that is still being seen re-opens after 3 days, so one old "Mark handled" cannot hide an outage for good (the alert step then re-announces it).
  -- The alert step below then sends it again (red repeats after 24 hours). Yellow stays acknowledged; an accepted finding (acknowledged_at null) is untouched.
  update public.verifier_findings f set status = 'open'
   where f.status = 'acknowledged' and f.severity = 'red' and f.last_seen = p_now and f.acknowledged_at < p_now - interval '3 days';

  -- Auto-resolution 1: a ghost hold whose inquiry is already expired or
  -- cancelled. This writes exactly what expire_booking_holds_v1 writes, on
  -- exactly the rows it would have written to, and nothing else.
  for r in
    select f.key, (f.detail->>'event')::uuid as event_id
      from public.verifier_findings f
     where f.check_id = 'V3' and f.status = 'open'
       and f.last_seen = p_now
       and (f.detail->>'auto_safe')::boolean is true
  loop
    update public.calendar_events set status = 'cancelled'
     where id = r.event_id and status = 'blocked';
    if found then
      update public.verifier_findings
         set status = 'resolved', resolved_at = p_now, resolved_by = 'auto',
             detail = detail || jsonb_build_object('auto', 'The booking behind this hold had already expired, so the hold was cancelled the same way the hold releaser would have.')
       where key = r.key;
      v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', 'Calendar hold with no live booking behind it', 'auto', true));
    end if;
  end loop;

  -- Auto-resolution 2: a stuck Messenger flow whose booking is already dead.
  -- The thread carries no booking id, so the match is the guest's e-mail AND
  -- both dates, and all three must be present. No match means no change: the
  -- safe direction is always to leave the flow alone and tell a person.
  for r in
    select f.key, f.detail->>'psid' as psid
      from public.verifier_findings f
     where f.check_id = 'V4' and f.status = 'open'
       and f.last_seen = p_now
       and coalesce(f.detail->>'email', '') <> ''
       and coalesce(f.detail->>'from', '')  <> ''
       and coalesce(f.detail->>'to', '')    <> ''
       and exists (
         select 1 from public.booking_inquiries b
          where lower(b.guest_email) = lower(f.detail->>'email')
            and b.checkin_date  = (f.detail->>'from')::date
            and b.checkout_date = (f.detail->>'to')::date
            and b.status in ('expired', 'cancelled'))
  loop
    update public.concierge_threads
       set booking_flow = booking_flow || jsonb_build_object('step', 'cancelled', 'updated_at', p_now)
     where psid = r.psid;
    if found then
      update public.verifier_findings
         set status = 'resolved', resolved_at = p_now, resolved_by = 'auto',
             detail = detail || jsonb_build_object('auto', 'The booking this conversation was waiting on had already expired, so the flow was closed and the guest can start again.')
       where key = r.key;
      v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', 'Messenger booking stuck at the payment step', 'auto', true));
    end if;
  end loop;

  -- Auto-resolution 3 (D-235): the Airbnb calendar is the primary record. A confirmed reservation
  -- whose dates disagree with its confirmed calendar row takes the calendar's dates (nights is generated
  -- from them). Money is never touched: the payout e-mail reconciles it, and payout_totals_agree judges it.
  for r in
    select f.key, (f.detail->>'reservation')::uuid as res_id,
           (f.detail->>'calendar_from')::date as cal_from, (f.detail->>'calendar_to')::date as cal_to,
           (f.detail->>'email_from')::date as em_from, (f.detail->>'email_to')::date as em_to
      from public.verifier_findings f
     where f.check_id = 'V7' and f.status = 'open'
       and f.last_seen = p_now
       and (f.detail->>'auto_safe')::boolean is true
  loop
    update public.airbnb_reservations
       set checkin_date = r.cal_from, checkout_date = r.cal_to
     where id = r.res_id and status = 'confirmed';
    if found then
      update public.verifier_findings
         set status = 'resolved', resolved_at = p_now, resolved_by = 'auto',
             detail = detail || jsonb_build_object('auto', format(
               'The Airbnb calendar is the primary record, so the reservation dates were corrected from it: %s to %s became %s to %s.',
               coalesce(to_char(r.em_from, 'Mon FMDD'), 'no date'), coalesce(to_char(r.em_to, 'Mon FMDD'), 'no date'),
               to_char(r.cal_from, 'Mon FMDD'), to_char(r.cal_to, 'Mon FMDD')))
       where key = r.key;
      v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', 'Reservation dates corrected from the Airbnb calendar', 'auto', true));
    end if;
  end loop;

  -- V7b is a weekly line plus ONE Follow-ups task per stay (D-218); the task closes itself below.
  for r in
    select f.detail->>'uid' as uid, f.detail->>'code' as code, f.detail->>'from' as d_from, f.detail->>'to' as d_to
      from public.verifier_findings f
     where f.check_id = 'V7b' and f.status = 'open' and f.last_seen = p_now
  loop
    perform public.system_task_open_v1(
      (select ce.property_id from public.calendar_events ce where ce.uid = r.uid limit 1),
      'airbnb_unmatched', r.uid,
      'Find the booking e-mail for Airbnb ' || coalesce(r.code, 'stay') || ' (' || r.d_from || ' to ' || r.d_to || ')',
      'The Airbnb calendar shows this stay but no booking e-mail matched it in 24 hours. Check the cascadereservations inbox, or the reservation on Airbnb.',
      'normal');
  end loop;

  -- Gone: open findings of a check this scope ran, that this run did not see.
  for r in
    update public.verifier_findings f
       set status = 'resolved', resolved_at = p_now, resolved_by = 'auto'
     where f.status in ('open', 'acknowledged')
       and f.check_id = any (v_checks)
       and f.last_seen < p_now
    returning f.key, f.title, f.severity
  loop
    v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', r.title, 'auto', false));
  end loop;

  perform public.system_task_close_missing_v1('airbnb_unmatched',
    array(select f.detail->>'uid' from public.verifier_findings f where f.check_id = 'V7b' and f.status in ('open', 'acknowledged')),
    null, 'Closed automatically: the booking e-mail arrived and the stay is linked.');

  -- s117: system tasks whose subject is decided, restocked or stale close themselves (hourly). A sweep problem must never block the verifier run.
  begin
    perform public.system_tasks_expire_v1(p_now);
  exception when others then
    raise warning 's117 system_tasks_expire_v1: % (%)', sqlerrm, sqlstate;
  end;

  -- Worth saying out loud: never alerted, or alerted long enough ago to be
  -- worth repeating. Acknowledged findings are never reminded about; that is
  -- the whole point of the button.
  for r in
    update public.verifier_findings f
       set last_alerted_at = p_now
     where f.status = 'open'
       and f.last_seen = p_now
       and (f.last_alerted_at is null
            or f.last_alerted_at < p_now - (case when f.severity = 'red' then interval '24 hours' else interval '7 days' end))
    returning f.key, f.check_id, f.severity, f.title, f.detail, f.first_seen
  loop
    if r.first_seen = p_now then
      v_new := v_new || jsonb_build_array(jsonb_build_object('key', r.key, 'check_id', r.check_id, 'severity', r.severity, 'title', r.title, 'detail', r.detail));
    else
      v_remind := v_remind || jsonb_build_array(jsonb_build_object('key', r.key, 'check_id', r.check_id, 'severity', r.severity, 'title', r.title, 'detail', r.detail));
    end if;
  end loop;

  return jsonb_build_object('new', v_new, 'remind', v_remind, 'resolved', v_resolved);
end;
$fn$;

revoke all on function public.apply_verifier_run_v1(text, jsonb, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.apply_verifier_run_v1(text, jsonb, timestamptz) to service_role;

create or replace function public.ack_verifier_finding_v1(p_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $fn$
begin
  if not public.current_staff_active(array['owner', 'admin']) then
    raise exception 'only an owner or admin can acknowledge a finding' using errcode = '42501';
  end if;
  update public.verifier_findings
     set status = 'acknowledged', acknowledged_at = now(), acknowledged_by = auth.uid()::text
   where key = p_key and status = 'open';
  if not found then return jsonb_build_object('ok', true, 'outcome', 'not_open'); end if;
  return jsonb_build_object('ok', true, 'outcome', 'acknowledged');
end;
$fn$;

revoke all on function public.ack_verifier_finding_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.ack_verifier_finding_v1(text) to authenticated, service_role;

create or replace function public.telegram_ack_verifier_finding_v1(p_telegram_user_id bigint, p_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $fn$
declare p public.staff_access_profiles%rowtype;
begin
  if p_telegram_user_id is null then return jsonb_build_object('ok', false, 'reason', 'unmapped_telegram_user'); end if;
  select * into p from public.staff_access_profiles where telegram_user_id = p_telegram_user_id;
  if not found then return jsonb_build_object('ok', false, 'reason', 'unmapped_telegram_user'); end if;
  if p.role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p.disabled_at is not null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;

  update public.verifier_findings
     set status = 'acknowledged', acknowledged_at = now(), acknowledged_by = p.user_id::text
   where key = p_key and status = 'open';
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_open'); end if;

  return jsonb_build_object('ok', true, 'key', p_key, 'by', p.user_id);
end;
$fn$;

revoke all on function public.telegram_ack_verifier_finding_v1(bigint, text) from public, anon, authenticated, service_role;
grant execute on function public.telegram_ack_verifier_finding_v1(bigint, text) to service_role;

create or replace function public.staff_verifier_findings_v1()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_keys constant text[] := array['before','checkout','days','kind','kwh_per_day','m3_per_day','meter','prev','reading','reading_id','session_id','source','taken','water_before','water_prev',
    'diff','direction','d','fail_band','from','to','left_pct','limit','metric','month','n','pct','projected','provider','recomputed','risk','shown','since','status','step',
    'stay_from','stay_to','block_from','block_to','calendar_from','calendar_to','email_from','email_to','arrives','unit'];
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  return jsonb_build_object('ok', true, 'findings', coalesce((
    select jsonb_agg(jsonb_build_object('key', x.key, 'check_id', x.check_id, 'severity', x.severity, 'title', public.staff_redact_v1(x.title), 'detail', x.detail,
                                        'first_seen', x.first_seen, 'last_seen', x.last_seen) order by x.last_seen desc, x.key)
      from (select f.key, f.check_id, f.severity, f.title, f.first_seen, f.last_seen,
                   case when jsonb_typeof(f.detail) = 'object'
                        then coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(f.detail) e
                                        where e.key = any (v_keys) and jsonb_typeof(e.value) in ('string', 'number', 'boolean')
                                          and (jsonb_typeof(e.value) <> 'string' or char_length(e.value #>> '{}') <= 40)), '{}'::jsonb)
                        else '{}'::jsonb end detail
              from public.verifier_findings f
             where f.status = 'open'
             order by f.last_seen desc, f.key
             limit 200) x), '[]'::jsonb));
end;
$fn$;

revoke all on function public.staff_verifier_findings_v1() from public, anon, authenticated, service_role;
grant execute on function public.staff_verifier_findings_v1() to authenticated, service_role;

drop function if exists public.accept_verifier_finding_v1(text, text);
drop function if exists public.verifier_finding_event_v1();
drop function if exists public.verifier_fp_v1(jsonb);
drop table if exists public.verifier_finding_events;
alter table public.verifier_findings drop column if exists ack_kind, drop column if exists ack_reason, drop column if exists ack_fp, drop column if exists reopen_cause;

commit;
