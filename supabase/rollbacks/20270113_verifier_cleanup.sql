-- Rollback of 20270113000000_verifier_cleanup.sql (Lloyd 2026-12-17). Restores the R1 body of verifier_finding_event_v1 (md5 of prosrc with CR stripped 5735d6d79ef8db8c559ae1d05d9d5d04).
-- Guard: refuses (55000, nothing changes) unless the live body is this release's own body (eb7dc5896eb00f35a6ff7e8c3d3714fd) or already the R1 body, so a later release is never reverted by accident.
-- Data note: nothing is stored by this release. Events already written stay.
begin;

do $$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, E'\r', '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.verifier_finding_event_v1()');
  if v_md5 is null then raise exception 'verifier cleanup rollback: public.verifier_finding_event_v1 is missing' using errcode = '55000'; end if;
  if v_md5 not in ('eb7dc5896eb00f35a6ff7e8c3d3714fd', '5735d6d79ef8db8c559ae1d05d9d5d04') then raise exception 'verifier cleanup rollback: the live body is not the cleanup body (md5 %)', v_md5 using errcode = '55000'; end if;
end $$;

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

do $$
begin
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.verifier_finding_event_v1()'::regprocedure) <> '5735d6d79ef8db8c559ae1d05d9d5d04'
    then raise exception 'verifier cleanup rollback: the R1 body did not land' using errcode = '55000'; end if;
end $$;

commit;
