-- Verifier Release 1 (Lloyd 2026-12-17; plan docs/verifier-fixes-20261217/PLAN-smart-verifier.md 2.1, brief r1-sql-brief.md): "handled" that stays handled.
-- A snooze ("Mark handled", the old button) still ends after 3 days for a red finding or when the finding changes. A new accept ("Known, stop reminding") ends only when the finding changes.
-- Every status change is written to a log, and an open finding says why it is open.
--
--   verifier_finding_events   one row per status change of a finding: key, at, old_status, new_status, cause, actor. RLS on, no policies, service_role reads.
--   verifier_findings         + ack_kind (snooze | accepted), ack_reason, ack_fp (fingerprint at the time it was handled), reopen_cause (snooze_ended | changed | came_back).
--   verifier_finding_event_v1 trigger on verifier_findings (insert, update of status or ack_kind): writes the event row; the cause is derived from the row itself.
--   verifier_fp_v1(jsonb)     detail->>'fp', else md5 of the whole detail. No check sends 'fp' yet (R2 and R3 add it), so today the full detail is compared, as before.
--   apply_verifier_run_v1     REPLACED. Reopen 1 compares fingerprints (snooze: old against new; accepted: the accepted fingerprint against new) and sets reopen_cause 'changed'.
--                             resolved -> open sets 'came_back'. Reopen 2 (red, 3 days) applies to snoozes only and sets 'snooze_ended'. Every reopen clears acknowledged_at, acknowledged_by,
--                             ack_kind, ack_reason, ack_fp (W1: a reopened row used to keep them). A born-accepted finding (K16) is stored as ack_kind 'accepted' with its fingerprint.
--                             Reopen 1 is now a separate update before the upsert (the upsert only handles resolved -> open); the rest of the body is the live text.
--   ack_verifier_finding_v1 / telegram_ack_verifier_finding_v1   REPLACED: same outcomes, plus ack_kind 'snooze', ack_fp, reopen_cause null.
--   accept_verifier_finding_v1(p_key, p_reason)   NEW: owner or admin, reason of 3 or more characters (22023), open or acknowledged -> acknowledged as 'accepted'.
--   staff_verifier_findings_v1  REPLACED: each finding also returns reopen_cause. Nothing else changes.
-- Not touched: run_system_verifier_v1, meter_guard_findings_v1, health_checks_core_v1 (R2 and R3).
-- Readers of acknowledged_at on an open row: none found in the Edge Functions or the Staff app (see the lane report); the reopen now clears it.
-- Guard (55000, nothing changes): each replaced function must be the live body this was cut from (2026-12-17, md5 of prosrc with CR stripped) or this release's own body (a second run). Grants restated (ML-21).
-- Rollback: supabase/rollbacks/20270110_verifier_r1_handled.sql.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Release order: this SQL first (columns are nullable, old callers keep working), then the Edge Function and Staff UI that use accept and reopen_cause.

-- 1. guard ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $$
declare r record; v_md5 text;
begin
  for r in select * from (values
    ('apply_verifier_run_v1', '3c6f92c08cb44f6aa42208ebfa296ad7', 'af22e5144024e1bc5a0448d10465377d'),
    ('ack_verifier_finding_v1', 'ab4a1f471bd403334600db15da0fb6c6', 'a156453a4008a6aaffd2f52acf179e8e'),
    ('telegram_ack_verifier_finding_v1', '1a25ab60f9f354eed719d77b8fef5736', 'b0fea62212966862b8e8790293d0dc8d'),
    ('staff_verifier_findings_v1', 'a3105f802f8bec48bedf3da5af0df0fb', '92153aa52f56fa3d1c2934876c0ddf51')
  ) as t(fn, live_md5, new_md5) loop
    select md5(replace(p.prosrc, E'\r', '')) into v_md5
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = r.fn;
    if v_md5 is null then raise exception 'verifier r1: public.% is missing', r.fn using errcode = '55000'; end if;
    if v_md5 not in (r.live_md5, r.new_md5) then raise exception 'verifier r1: public.% is not the body this release was cut from (md5 %)', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $$;

-- 2. columns, log table, helper -----------------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.verifier_findings
  add column if not exists ack_kind     text check (ack_kind in ('snooze', 'accepted')),
  add column if not exists ack_reason   text,
  add column if not exists ack_fp       text,
  add column if not exists reopen_cause text check (reopen_cause in ('snooze_ended', 'changed', 'came_back'));

create table if not exists public.verifier_finding_events (
  id         bigint generated always as identity primary key,
  key        text not null,
  at         timestamptz not null default now(),
  old_status text,
  new_status text not null,
  cause      text not null,
  actor      text
);
create index if not exists verifier_finding_events_key_at_idx on public.verifier_finding_events (key, at);
alter table public.verifier_finding_events enable row level security;
revoke all on table public.verifier_finding_events from public, anon, authenticated;
revoke all on sequence public.verifier_finding_events_id_seq from public, anon, authenticated;
grant select on table public.verifier_finding_events to service_role;

create or replace function public.verifier_fp_v1(detail jsonb)
returns text
language sql
immutable
set search_path to ''
as $fn$ select coalesce(detail->>'fp', md5(detail::text)) $fn$;
revoke all on function public.verifier_fp_v1(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.verifier_fp_v1(jsonb) to service_role;

-- 3. the log trigger ----------------------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.verifier_finding_event_v1()
returns trigger
language plpgsql
security definer
set search_path to ''
as $fn$
declare v_old text; v_cause text;
begin
  if tg_op = 'INSERT' then
    v_cause := case when new.status = 'acknowledged' then 'accepted_shape' else 'raised' end;
  else
    -- a status change, or a snooze turned into an accept on a row that stays acknowledged
    if new.status = old.status and not (new.status = 'acknowledged' and new.ack_kind is distinct from old.ack_kind) then return null; end if;
    v_old := old.status;
    v_cause := case new.status
                 when 'open' then coalesce(new.reopen_cause, 'reopened')
                 when 'acknowledged' then coalesce(new.ack_kind, 'snooze')
                 else case when new.resolved_by = 'auto' then 'gone' else coalesce(new.resolved_by, 'resolved') end
               end;
  end if;
  insert into public.verifier_finding_events (key, old_status, new_status, cause, actor)
  values (new.key, v_old, new.status, v_cause,
          coalesce(auth.uid()::text, case new.status when 'acknowledged' then new.acknowledged_by when 'resolved' then new.resolved_by end, 'verifier'));
  return null;
end;
$fn$;
revoke all on function public.verifier_finding_event_v1() from public, anon, authenticated, service_role;

drop trigger if exists verifier_finding_event_trg on public.verifier_findings;
create trigger verifier_finding_event_trg
  after insert or update of status, ack_kind on public.verifier_findings
  for each row execute function public.verifier_finding_event_v1();

-- 4. replaced functions -------------------------------------------------------------------------------------------------------------------------------------------------------------------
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
    -- R1 (Reopen 1): an acknowledged finding opens again when its fingerprint changed. A snoozed one compares the old and new fingerprint;
    -- an accepted one compares the fingerprint it was accepted at. verifier_fp_v1 is detail->>'fp' when a check sends one, else a hash of the whole detail
    -- (so today every check still compares the full detail). This runs before the upsert below, which then sees an open row. The reopen clears the acknowledgement (W1).
    update public.verifier_findings f
       set status = 'open', reopen_cause = 'changed',
           acknowledged_at = null, acknowledged_by = null, ack_kind = null, ack_reason = null, ack_fp = null
     where f.key = r.v->>'key' and f.status = 'acknowledged'
       and case when f.ack_kind = 'accepted'
                then f.ack_fp is distinct from public.verifier_fp_v1(coalesce(r.v->'detail', '{}'::jsonb))
                else public.verifier_fp_v1(f.detail) <> public.verifier_fp_v1(coalesce(r.v->'detail', '{}'::jsonb)) end;
    -- An ALREADY-ACCEPTED finding is born acknowledged and never alerts. Only
    -- V10 sets detail.accepted, and only for K16's ledger_duplicates n=2. The
    -- on-conflict branch below still flips it back to open the moment the
    -- detail changes, which is what makes this safe: accepting a shape is not
    -- accepting the check forever.
    insert into public.verifier_findings as f
      (key, check_id, severity, title, detail, status, first_seen, last_seen, ack_kind, ack_fp)
    values (r.v->>'key', r.v->>'check_id', r.v->>'severity', r.v->>'title',
            coalesce(r.v->'detail', '{}'::jsonb),
            case when coalesce(r.v->'detail'->>'accepted', '') = 'true'
                 then 'acknowledged' else 'open' end,
            p_now, p_now,
            case when coalesce(r.v->'detail'->>'accepted', '') = 'true' then 'accepted' end,
            case when coalesce(r.v->'detail'->>'accepted', '') = 'true' then public.verifier_fp_v1(coalesce(r.v->'detail', '{}'::jsonb)) end)
    on conflict (key) do update
      set last_seen = p_now,
          severity  = excluded.severity,
          title     = excluded.title,
          detail    = excluded.detail,
          status    = case when f.status = 'resolved' then 'open' else f.status end,
          -- R1: a finding that comes back after it was resolved opens with its own cause and a clean acknowledgement (W1)
          reopen_cause    = case when f.status = 'resolved' then 'came_back' else f.reopen_cause end,
          acknowledged_at = case when f.status = 'resolved' then null else f.acknowledged_at end,
          acknowledged_by = case when f.status = 'resolved' then null else f.acknowledged_by end,
          ack_kind        = case when f.status = 'resolved' then null else f.ack_kind end,
          ack_reason      = case when f.status = 'resolved' then null else f.ack_reason end,
          ack_fp          = case when f.status = 'resolved' then null else f.ack_fp end,
          resolved_at = null,
          resolved_by = null;
  end loop;

  -- s115: an acknowledged RED finding that is still being seen re-opens after 3 days, so one old "Mark handled" cannot hide an outage for good (the alert step then re-announces it).
  -- The alert step below then sends it again (red repeats after 24 hours). Yellow stays acknowledged; a born-accepted finding (acknowledged_at null) is untouched.
  -- R1: only a snooze ends by age; an accepted finding (ack_kind 'accepted') stays handled until its fingerprint changes. The reopen clears the acknowledgement (W1).
  update public.verifier_findings f
     set status = 'open', reopen_cause = 'snooze_ended',
         acknowledged_at = null, acknowledged_by = null, ack_kind = null, ack_reason = null, ack_fp = null
   where f.status = 'acknowledged' and f.severity = 'red' and f.last_seen = p_now and coalesce(f.ack_kind, 'snooze') = 'snooze'
     and f.acknowledged_at < p_now - interval '3 days';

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
     set status = 'acknowledged', acknowledged_at = now(), acknowledged_by = auth.uid()::text,
         ack_kind = 'snooze', ack_fp = public.verifier_fp_v1(detail), ack_reason = null, reopen_cause = null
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
     set status = 'acknowledged', acknowledged_at = now(), acknowledged_by = p.user_id::text,
         ack_kind = 'snooze', ack_fp = public.verifier_fp_v1(detail), ack_reason = null, reopen_cause = null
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
                                        'first_seen', x.first_seen, 'last_seen', x.last_seen, 'reopen_cause', x.reopen_cause) order by x.last_seen desc, x.key)
      from (select f.key, f.check_id, f.severity, f.title, f.first_seen, f.last_seen, f.reopen_cause,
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

-- 5. accept ("Known, stop reminding") -----------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.accept_verifier_finding_v1(p_key text, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $fn$
declare v_reason text := btrim(coalesce(p_reason, ''));
begin
  if not public.current_staff_active(array['owner', 'admin']) then
    raise exception 'only an owner or admin can accept a finding' using errcode = '42501';
  end if;
  if char_length(v_reason) < 3 then
    raise exception 'a reason of at least 3 characters is required' using errcode = '22023';
  end if;
  update public.verifier_findings
     set status = 'acknowledged', ack_kind = 'accepted', ack_reason = left(v_reason, 500), ack_fp = public.verifier_fp_v1(detail),
         acknowledged_at = now(), acknowledged_by = auth.uid()::text, reopen_cause = null
   where key = p_key and status in ('open', 'acknowledged');
  if not found then return jsonb_build_object('ok', true, 'outcome', 'not_found'); end if;
  return jsonb_build_object('ok', true, 'outcome', 'accepted');
end;
$fn$;
revoke all on function public.accept_verifier_finding_v1(text, text) from public, anon, authenticated, service_role;
grant execute on function public.accept_verifier_finding_v1(text, text) to authenticated, service_role;

-- 6. read-back: the release must have landed as written (a failure rolls everything back) ----------------------------------------------------------------------------------------------------
do $$
begin
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'verifier_findings' and column_name in ('ack_kind', 'ack_reason', 'ack_fp', 'reopen_cause')) <> 4
    then raise exception 'verifier r1: the four columns are not all there' using errcode = '55000'; end if;
  if not exists (select 1 from pg_trigger where tgrelid = 'public.verifier_findings'::regclass and tgname = 'verifier_finding_event_trg' and not tgisinternal)
    then raise exception 'verifier r1: the event trigger is missing' using errcode = '55000'; end if;
  if not (select relrowsecurity from pg_class where oid = 'public.verifier_finding_events'::regclass)
    then raise exception 'verifier r1: the events table has no RLS' using errcode = '55000'; end if;
  if has_table_privilege('anon', 'public.verifier_finding_events', 'select') or has_table_privilege('authenticated', 'public.verifier_finding_events', 'select')
     or not has_table_privilege('service_role', 'public.verifier_finding_events', 'select')
    then raise exception 'verifier r1: events table grants are wrong' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.accept_verifier_finding_v1(text,text)', 'execute') or not has_function_privilege('authenticated', 'public.accept_verifier_finding_v1(text,text)', 'execute')
     or not has_function_privilege('service_role', 'public.accept_verifier_finding_v1(text,text)', 'execute')
    then raise exception 'verifier r1: accept grants are wrong' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.apply_verifier_run_v1(text,jsonb,timestamptz)', 'execute') or has_function_privilege('authenticated', 'public.apply_verifier_run_v1(text,jsonb,timestamptz)', 'execute')
     or not has_function_privilege('service_role', 'public.apply_verifier_run_v1(text,jsonb,timestamptz)', 'execute')
    then raise exception 'verifier r1: apply grants are wrong' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.ack_verifier_finding_v1(text)', 'execute') or not has_function_privilege('authenticated', 'public.ack_verifier_finding_v1(text)', 'execute')
     or has_function_privilege('anon', 'public.staff_verifier_findings_v1()', 'execute') or not has_function_privilege('authenticated', 'public.staff_verifier_findings_v1()', 'execute')
     or has_function_privilege('anon', 'public.telegram_ack_verifier_finding_v1(bigint,text)', 'execute') or has_function_privilege('authenticated', 'public.telegram_ack_verifier_finding_v1(bigint,text)', 'execute')
    then raise exception 'verifier r1: ack or staff grants are wrong' using errcode = '55000'; end if;
end $$;
