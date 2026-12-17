-- Verifier cleanup (Lloyd 2026-12-17): the SQL minors left open by the R1, R2 and R3 audits that are safe and small. Tier A (it touches the finding log; no stored finding changes).
-- Audits: docs/verifier-fixes-20261217/r1-audit.md, r2-audit.md, r3-audit.md.
--
--   verifier_finding_event_v1   REPLACED (R1 audit M4). Accepting an already accepted finding again (another reason, or at another time) now writes an 'acknowledged>acknowledged:accepted' event.
--                               Before, the status and the kind did not change, so the re-accept left no trace. The trigger itself is unchanged.
--   R1 M1 (race) SKIP: one loop iteration, pre-existing class, and a row lock would add lock waits to the hourly run; it cannot be tested without two sessions.
--   R1 M2 SKIP: moot (rows snoozed live). R1 M3 SKIP: a grant or UI decision. R1 M5 SKIP: a new cause word needs a reader and a name from the owner. R1 M6 done earlier.
--   R1 M7 FIXED in supabase/rollbacks/20270110_verifier_r1_handled.sql (md5 pre-guard). R3 minor 2 FIXED in supabase/rollbacks/20270112_verifier_r3_ledger.sql (md5 pre-guard).
--   R2: the duplicate '-- 8.' comment is fixed in the suite; the Edge wording and deno.lock items are not SQL; the rest are accepted notes.
--   R3: minors 1 (Edge), 4, 5, 6 and m1 to m3 SKIP (Edge, edge cases, a data or rule decision, or a refactor with no defect); m4 is a new pgTAP case (checkin_date fallback). m2 note: no guard reads it.
-- Not touched: apply_verifier_run_v1, the ack and accept functions, meter_guard_findings_v1, health_checks_core_v1, run_system_verifier_v1. No table, row or grant changes.
-- Guard (55000, nothing changes): the function must be the live body this was cut from (R1, 2026-12-17, md5 of prosrc with CR stripped) or this release's own body (a second run). Grants restated: no one but the owner (a trigger function), as live.
-- Rollback: supabase/rollbacks/20270113_verifier_cleanup.sql (refuses unless the live body is this release's body).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.

-- 1. guard ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $$
declare r record; v_md5 text;
begin
  for r in select * from (values
    ('verifier_finding_event_v1', '5735d6d79ef8db8c559ae1d05d9d5d04', 'eb7dc5896eb00f35a6ff7e8c3d3714fd')
  ) as t(fn, live_md5, new_md5) loop
    select md5(replace(p.prosrc, E'\r', '')) into v_md5
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = r.fn;
    if v_md5 is null then raise exception 'verifier cleanup: public.% is missing', r.fn using errcode = '55000'; end if;
    if v_md5 not in (r.live_md5, r.new_md5) then raise exception 'verifier cleanup: public.% is not the body this release was cut from (md5 %)', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $$;

-- 2. the function -------------------------------------------------------------------------------------------------------------------------------------------------------------------------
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
    -- cleanup M4: an accepted finding accepted again (another reason, or at another time) is logged too, though the status and the kind stay the same
    if new.status = old.status and not (new.status = 'acknowledged' and (new.ack_kind is distinct from old.ack_kind
         or (new.ack_kind = 'accepted' and (new.ack_reason is distinct from old.ack_reason or new.acknowledged_at is distinct from old.acknowledged_at)))) then return null; end if;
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

-- 3. read-back: the release must have landed as written (a failure rolls everything back) ----------------------------------------------------------------------------------------------------
do $$
begin
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.verifier_finding_event_v1()'::regprocedure) <> 'eb7dc5896eb00f35a6ff7e8c3d3714fd'
    then raise exception 'verifier cleanup: the event function is not the cleanup body' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.verifier_finding_event_v1()', 'execute') or has_function_privilege('authenticated', 'public.verifier_finding_event_v1()', 'execute')
     or has_function_privilege('service_role', 'public.verifier_finding_event_v1()', 'execute')
    then raise exception 'verifier cleanup: the event function grants are wrong' using errcode = '55000'; end if;
  if not exists (select 1 from pg_trigger where tgrelid = 'public.verifier_findings'::regclass and tgname = 'verifier_finding_event_trg' and not tgisinternal)
    then raise exception 'verifier cleanup: the event trigger is missing' using errcode = '55000'; end if;
end $$;
