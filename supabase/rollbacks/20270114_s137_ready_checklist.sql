-- Rollback of 20270114000000_s137_ready_checklist.sql (s137 ready for the next booking). NOT APPLIED.
-- Drops exactly what s137 made, as listed in its marker public.s137_release_objects (the migration refused to run if any of those objects existed before it),
-- and puts back the v7 draft objects it took over (marker rows with adopted = true): v7_staff_ctx and the four staff_* functions get their v7 definition,
-- grants and comment again, and the staff_stay_marks table is KEPT with its rows (only its grants and comment are put back).
-- and restores supply_arrival_v1 to the s136 body (md5 of prosrc e4036face20afa2e2a9cc3221e26f82b). Refuses to run when the marker is missing.
-- Data note: the Prepare ticks, request answers and room-ready marks (staff_stay_marks) are deleted only when s137 made that table (not when it was adopted); every item request, every "Anything else" answer and every "Leave one out" line
-- (guest_prep_memory_hidden) are DELETED with their tables.
-- The app keeps working: it feature-detects every function and falls back to the marks on the device. Copy the tables out first if they should be kept.
-- Follow-ups: the open item_request tasks are cancelled with a short note first (their requests are gone); closed ones and shopping-list rows stay (ordinary rows).
-- supply_reminders rows of the five s137 kinds are deleted; the in_request staff rows stay.
begin;

do $g$
begin
  if to_regclass('public.s137_release_objects') is null then
    raise exception using errcode = '55000', message = 's137 rollback: no public.s137_release_objects marker, so s137 is not applied here (or not as released): nothing was changed';
  end if;
end $g$;

create or replace function public.supply_arrival_v1(p_on date default null, p_property_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := coalesce(p_on, public.manila_today()); v_prop uuid; v_due timestamptz := public.supply_push_due_v1(now());
  v_ids uuid[]; v_stays integer := 0; v_rows integer := 0; v_ps integer; v_pr integer; e record;
begin
  for v_prop in select p.id from public.properties p where p.is_active and (p_property_id is null or p.id = p_property_id) order by p.id loop
    begin
      v_ps := 0; v_pr := 0;
      for e in select c.uid from public.calendar_events c
                where c.property_id = v_prop and c.status = 'confirmed' and c.checkin_date = v_today + 1 and c.uid is not null and char_length(c.uid) <= 200
                order by c.uid loop
        if exists (select 1 from public.supply_reminders s where s.property_id = v_prop and s.kind = 'arrival' and s.ref = e.uid) then continue; end if;
        with ins as (
          insert into public.supply_reminders(property_id, item_id, kind, ref, push_due_at)
          select v_prop, i.id, 'arrival', e.uid, v_due from public.inventory_items i
           where i.property_id = v_prop and i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below
           order by i.name, i.id
          on conflict do nothing returning id)
        select array_agg(id) into v_ids from ins;
        if v_ids is null then continue; end if;
        v_ps := v_ps + 1; v_pr := v_pr + cardinality(v_ids);
        if v_due <= now() then perform public.supply_push_v1(v_ids); end if;
      end loop;
      v_stays := v_stays + v_ps; v_rows := v_rows + v_pr;
    exception when others then
      raise warning 'supply_arrival_v1: property % skipped (sqlstate %)', v_prop, sqlstate;
    end;
  end loop;
  return jsonb_build_object('on', v_today, 'stays', v_stays, 'reminders', v_rows);
end $$;

-- open item_request Follow-ups tasks: cancelled with a note before their requests go (closed ones stay as they are)
do $t$
begin
  if exists (select 1 from public.s137_release_objects where object = 'table:item_requests') and to_regclass('public.item_requests') is not null then
    update public.follow_up_tasks t
       set status = 'cancelled', completion_note = left(coalesce(t.completion_note || ' ', '') || 'Closed: item requests were taken out of the Staff app (s137 rollback).', 500),
           updated_at = now(), version = t.version + 1
     where t.source_kind = 'item_request' and t.idempotency_key like 'system:item_request:%' and t.status in ('open', 'in_progress');
  end if;
end $t$;

delete from public.supply_reminders where kind in ('item_request_new', 'item_request_resolved', 'prep_ask', 'prep_laundry_ready', 'prep_tell_laundry');

-- exactly the marker's objects: functions (every signature of a listed name), indexes, the constraint, the columns, then the tables
do $d$
declare r record;
begin
  for r in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in (select substr(o.object, 10) from public.s137_release_objects o where o.object like 'function:%' and not o.adopted)
            order by p.proname loop
    execute format('drop function %s', r.sig);
  end loop;
  for r in select substr(o.object, 7) n from public.s137_release_objects o where o.object like 'index:%' loop
    execute format('drop index if exists public.%I', r.n);
  end loop;
  if exists (select 1 from public.s137_release_objects o where o.object = 'constraint:supply_reminders_push_text_check') then
    alter table public.supply_reminders drop constraint if exists supply_reminders_push_text_check;
  end if;
  for r in select substr(o.object, 25) n from public.s137_release_objects o where o.object like 'column:supply_reminders.%' order by o.object loop
    execute format('alter table public.supply_reminders drop column if exists %I', r.n);
  end loop;
  for r in select substr(o.object, 7) n from public.s137_release_objects o where o.object like 'table:%' and not o.adopted
            order by array_position(array['guest_prep_memory_hidden', 'stay_prep_answers', 'item_requests', 'staff_stay_marks'], substr(o.object, 7)) loop
    execute format('drop table if exists public.%I', r.n);
  end loop;
end $d$;

-- the adopted v7 draft objects: definition (functions), grants and comment as they were before s137
do $a$
declare r record; g record; v_sig regprocedure; v_owner oid;
begin
  for r in select o.object, o.prior_def, o.prior_acl, o.prior_comment from public.s137_release_objects o where o.adopted and o.object like 'function:%' order by o.object loop
    execute r.prior_def;
    select p.oid::regprocedure, p.proowner into v_sig, v_owner from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.proname = substr(r.object, 10);
    execute format('revoke all on function %s from public, anon, authenticated, service_role', v_sig);
    for g in select distinct a.grantee from aclexplode(r.prior_acl::aclitem[]) a where a.privilege_type = 'EXECUTE' and a.grantee <> v_owner loop
      execute format('grant execute on function %s to %s', v_sig, case when g.grantee = 0 then 'public' else quote_ident(pg_get_userbyid(g.grantee)) end);
    end loop;
    execute format('comment on function %s is %L', v_sig, r.prior_comment);
  end loop;
  for r in select o.object, o.prior_acl, o.prior_comment from public.s137_release_objects o where o.adopted and o.object = 'table:staff_stay_marks' loop
    select c.relowner into v_owner from pg_class c where c.oid = 'public.staff_stay_marks'::regclass;
    revoke all on public.staff_stay_marks from public, anon, authenticated, service_role;
    for g in select a.grantee, a.privilege_type from aclexplode(r.prior_acl::aclitem[]) a where a.grantee <> v_owner loop
      execute format('grant %s on public.staff_stay_marks to %s', g.privilege_type, case when g.grantee = 0 then 'public' else quote_ident(pg_get_userbyid(g.grantee)) end);
    end loop;
    execute format('comment on table public.staff_stay_marks is %L', r.prior_comment);
  end loop;
end $a$;

alter table public.supply_reminders drop constraint if exists supply_reminders_kind_check;
alter table public.supply_reminders add constraint supply_reminders_kind_check
  check (kind in ('staff', 'arrival', 'critical_out', 'daily_low', 'sunday_count', 'proposed_stale'));

drop table public.s137_release_objects;

revoke all on function public.supply_arrival_v1(date, uuid) from public, anon, authenticated, service_role;
comment on function public.supply_arrival_v1(date, uuid) is 's136: internal, pg_cron supply-arrival-1600. The day before a check-in: the items low now, one set per stay.';

do $f$
begin
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.supply_arrival_v1(date,uuid)'::regprocedure) <> 'e4036face20afa2e2a9cc3221e26f82b' then
    raise exception 's137 rollback: supply_arrival_v1 is not the s136 body'; end if;
end $f$;

notify pgrst, 'reload schema';

commit;
