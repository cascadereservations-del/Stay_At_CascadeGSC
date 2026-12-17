-- Rollback of 20270113000000_s137_ready_checklist.sql (s137 ready for the next booking). NOT APPLIED.
-- Restores supply_arrival_v1 to the s136 body (md5 of prosrc e4036face20afa2e2a9cc3221e26f82b) and removes everything s137 added.
-- Data note: the Prepare ticks, request answers and room-ready marks (staff_stay_marks), every item request, every "Anything else" answer and every "Leave one out" line
-- (guest_prep_memory_hidden) are DELETED with their tables.
-- The app keeps working: it feature-detects every function and falls back to the marks on the device. Copy the three tables out first if they should be kept.
-- Shopping-list rows and Follow-ups tasks the requests made stay (they are ordinary rows); supply_reminders rows of the five s137 kinds are deleted, the in_request staff rows stay.
begin;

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

drop function if exists public.guest_prep_memory_unhide_v1(uuid, text, text);
drop function if exists public.guest_prep_memory_hide_v1(uuid, text, text);
drop function if exists public.prep_handoff_v1(uuid, text, text, text);
drop function if exists public.guest_prep_memory_v1(uuid, text);
drop function if exists public.stay_prep_answers_v1(uuid, text);
drop function if exists public.stay_prep_answer_save_v1(uuid, text, text, text[], text, text);
drop function if exists public.item_request_resolve_v1(uuid, text, text);
drop function if exists public.item_requests_v1(uuid, text);
drop function if exists public.item_request_create_v1(uuid, text, jsonb, text);
drop function if exists public.staff_push_role_recipients_v1(uuid, text[], uuid, uuid);
drop function if exists public.staff_stay_mark_set_v1(text, text, text, text);
drop function if exists public.staff_room_ready_v1(date, boolean);
drop function if exists public.staff_request_answer_v1(text, text, text);
drop function if exists public.staff_prep_tick_v1(text, text, boolean);
drop function if exists public.staff_stay_marks_v1(text, date);
drop function if exists public.v7_staff_ctx();
drop function if exists public.s137_items_text_v1(jsonb);
drop function if exists public.s137_other_side_v1(text);
drop function if exists public.s137_stay_v1(uuid, text);
drop function if exists public.s137_stay_key_v1(text);
drop function if exists public.s137_role_v1();
drop function if exists public.s137_label_norm_v1(text);
drop function if exists public.s137_role_label_v1(text);

delete from public.supply_reminders where kind in ('item_request_new', 'item_request_resolved', 'prep_ask', 'prep_laundry_ready', 'prep_tell_laundry');
drop index if exists public.supply_reminders_prep_ask_uq;
drop index if exists public.supply_reminders_handoff_idx;
drop index if exists public.supply_reminders_request_idx;
alter table public.supply_reminders drop constraint if exists supply_reminders_push_text_check;
alter table public.supply_reminders drop column if exists request_id;
alter table public.supply_reminders drop column if exists push_body;
alter table public.supply_reminders drop column if exists push_title;
alter table public.supply_reminders drop column if exists skip_user;
alter table public.supply_reminders drop column if exists to_user;
alter table public.supply_reminders drop column if exists audience_roles;
alter table public.supply_reminders drop constraint if exists supply_reminders_kind_check;
alter table public.supply_reminders add constraint supply_reminders_kind_check
  check (kind in ('staff', 'arrival', 'critical_out', 'daily_low', 'sunday_count', 'proposed_stale'));

drop table if exists public.guest_prep_memory_hidden;
drop table if exists public.stay_prep_answers;
drop table if exists public.item_requests;
drop table if exists public.staff_stay_marks;

revoke all on function public.supply_arrival_v1(date, uuid) from public, anon, authenticated, service_role;
comment on function public.supply_arrival_v1(date, uuid) is 's136: internal, pg_cron supply-arrival-1600. The day before a check-in: the items low now, one set per stay.';

do $f$
begin
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.supply_arrival_v1(date,uuid)'::regprocedure) <> 'e4036face20afa2e2a9cc3221e26f82b' then
    raise exception 's137 rollback: supply_arrival_v1 is not the s136 body'; end if;
end $f$;

commit;
