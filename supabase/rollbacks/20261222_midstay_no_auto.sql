-- Rollback of 20261222000000_midstay_no_auto.sql (D-451): restores due_guest_messages_v1 exactly as 20261221000000_midstay_day3_9am.sql defined it
-- (md5 7fc86fadd90e77b82e75e667347ad4f6, mid_stay at day + 3 09:00), restores system_tasks_sweep_v1 exactly as 20261107000000_s104_close_gaps.sql defined it (md5 0fdd80d252523c39cc30003475fb21bb),
-- cancels any open midstay_clean reminder tasks (nothing would close them once the sweep is restored) and drops midstay_clean_task_v1.
-- One transaction (run-sql-on-host.sh runs under ON_ERROR_STOP and wants the file to wrap itself).

begin;


create or replace function public.due_guest_messages_v1(p_now timestamp with time zone DEFAULT now())
 returns table(booking_id uuid, message_key text)
 language sql
 stable security definer
 set search_path to ''
as $function$
  with t as (select (p_now at time zone 'Asia/Manila')::date as d),
  b as (
    select bi.id, bi.checkin_date, bi.checkout_date, bi.updated_at, bi.guest_id,
           bi.checkout_date - bi.checkin_date as nights,
           -- D-290, direct chains (same guest_id, confirmed direct, one ends the day the other starts). has_next: another
           -- booking of this guest starts the day this one ends. has_prev: one ends the day this one starts and was made
           -- first. A chain that cannot be proven (no guest_id, no submitted_at) behaves as before.
           exists (select 1 from public.booking_inquiries n
                    where n.id <> bi.id and bi.guest_id is not null and n.guest_id = bi.guest_id
                      and n.property_id = bi.property_id and n.status = 'confirmed' and n.source = 'direct'
                      and n.checkin_date = bi.checkout_date) as has_next,
           exists (select 1 from public.booking_inquiries p
                    where p.id <> bi.id and bi.guest_id is not null and p.guest_id = bi.guest_id
                      and p.property_id = bi.property_id and p.status = 'confirmed' and p.source = 'direct'
                      and p.checkout_date = bi.checkin_date and p.submitted_at < bi.submitted_at) as has_prev
      from public.booking_inquiries bi, t
     where bi.status = 'confirmed'
       and bi.source = 'direct'
       and bi.checkout_date >= t.d
  ), due as (
    select b.id, 'confirmation'::text as k
      from b, t
     where b.updated_at > p_now - interval '48 hours'
       and b.checkout_date > t.d
       and not b.has_prev
    union all
    select b.id, 'pre_arrival'::text
      from b
     where p_now >= ((b.checkin_date - 2) + time '15:00') at time zone 'Asia/Manila'
       and p_now <  ((b.checkin_date - 2) + time '21:00') at time zone 'Asia/Manila'
       and not b.has_prev
       and not exists (
         select 1 from public.guest_message_log c
          where c.booking_id = b.id and c.message_key = 'confirmation'
            and c.created_at > ((b.checkin_date + time '14:00') at time zone 'Asia/Manila') - interval '48 hours')
    union all
    select b.id, 'mid_stay'::text
      from b
     where b.nights >= 5
       and b.checkin_date + 3 < b.checkout_date
       and p_now >= ((b.checkin_date + 3) + time '09:00') at time zone 'Asia/Manila'
       and p_now <  ((b.checkin_date + 3) + time '15:00') at time zone 'Asia/Manila'
    union all
    select b.id, 'checkout_reminder'::text
      from b
     where p_now >= (b.checkout_date + time '09:00') at time zone 'Asia/Manila'
       and p_now <  (b.checkout_date + time '12:00') at time zone 'Asia/Manila'
       and not b.has_next
    union all
    select b.id, 'after_departure'::text
      from b
     where p_now >= (b.checkout_date + time '16:00') at time zone 'Asia/Manila'
       and p_now <  (b.checkout_date + time '22:00') at time zone 'Asia/Manila'
       and not b.has_next
    union all
    select b.id, 'door_code_offer'::text
      from b
      join public.guest_profile_details g on g.guest_id = b.guest_id, t
     where g.id_on_file
       and b.checkin_date between t.d and t.d + 7
  )
  select d.id, d.k
    from due d
   where not exists (
     select 1 from public.guest_message_log l
      where l.booking_id = d.id
        and l.message_key = case d.k when 'door_code_offer' then 'door_code' else d.k end);
$function$;

revoke all on function public.due_guest_messages_v1(timestamptz) from public, anon, authenticated;
grant execute on function public.due_guest_messages_v1(timestamptz) to service_role;

create or replace function public.system_tasks_sweep_v1()
returns jsonb
language plpgsql
volatile
security definer
set search_path to ''
as $function$
declare
  t      record;
  v_gd   integer := 0;
  v_mc   integer := 0;
  v_me   integer := 0;
  v_info integer := 0;
  v_date date;
  v_guest uuid;
  v_note text;
begin
  for t in
    select f.id, f.property_id, f.source_kind, f.source_ref, f.created_at
      from public.follow_up_tasks f
     where f.status in ('open', 'in_progress')
       and f.idempotency_key like 'system:%'
       and f.source_kind in ('guest_details', 'missed_cleaning', 'meter_no_photo', 'meter_estimate_waiting', 'meter_estimate_settled')
  loop
    v_note := null;
    -- a ref that does not parse (or is not a real date) is skipped, never an error
    begin
      if t.source_kind = 'guest_details' then
        if t.source_ref ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
          v_date := split_part(t.source_ref, ':', 1)::date;
          v_guest := split_part(t.source_ref, ':', 2)::uuid;
          if exists (select 1 from public.guests g where g.id = v_guest)
             and not exists (select 1 from public.guests_missing_details_v1(array[v_guest])) then
            v_note := 'Closed automatically: the guest''s ID or contact details are now on file.';
          elsif not exists (select 1 from public.calendar_events ce
                             where ce.property_id = t.property_id and ce.status = 'confirmed' and ce.checkin_date = v_date) then
            v_note := 'Closed automatically: this stay is no longer on the calendar.';
          end if;
        end if;
      elsif t.source_kind = 'missed_cleaning' then
        if t.source_ref ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          v_date := t.source_ref::date;
          if exists (select 1 from public.cleaning_sessions cs
                      where cs.property_id = t.property_id and cs.checkout_date = v_date
                        -- a mid-stay clean carries the stay's checkout date but is not the turnover report (get_missed_cleanings excludes it too)
                        and coalesce(cs.cleaning_type, 'checkout') <> 'mid_stay') then
            v_note := 'Closed automatically: the cleaning report for this checkout is now on file.';
          elsif not exists (select 1 from public.calendar_events ce
                             where ce.property_id = t.property_id and ce.status = 'confirmed' and ce.checkout_date = v_date) then
            v_note := 'Closed automatically: no confirmed stay checks out on this day any more.';
          end if;
        end if;
      elsif t.source_kind = 'meter_estimate_settled' then
        -- s104: an information-only task ("readings settled for X") has nothing left to do after 3 days
        if t.created_at < now() - interval '3 days' then
          v_note := 'Information only - closed after 3 days.';
        end if;
      else
        -- meter_no_photo / meter_estimate_waiting: the reading(s) of that session are no longer waiting for an estimate
        if t.source_ref ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
          if not exists (select 1 from public.meter_readings mr
                          -- s100 falls back to the reading id when the gap's first row has no session
                          where (mr.session_id = t.source_ref::uuid or mr.id = t.source_ref::uuid) and mr.meter_flag = 'estimate_pending') then
            v_note := 'Closed automatically: the meter readings have settled.';
          end if;
        end if;
      end if;
    exception
      -- s104: a ref that matches the pattern but is not a real date (2026-13-45) is skipped silently; only other errors raise the warning
      when invalid_datetime_format or datetime_field_overflow then
        v_note := null;
      when others then
      raise warning 's102 sweep skipped task % (%): %', t.id, t.source_kind, sqlerrm;
      v_note := null;
    end;

    if v_note is not null then
      update public.follow_up_tasks
         set status = 'done', completed_at = now(), completion_note = v_note
       where id = t.id and status in ('open', 'in_progress');
      if t.source_kind = 'guest_details' then v_gd := v_gd + 1;
      elsif t.source_kind = 'missed_cleaning' then v_mc := v_mc + 1;
      elsif t.source_kind = 'meter_estimate_settled' then v_info := v_info + 1;
      else v_me := v_me + 1;
      end if;
    end if;
  end loop;
  return jsonb_build_object('guest_details', v_gd, 'missed_cleaning', v_mc, 'meter', v_me, 'info', v_info);
end;
$function$
;

revoke all on function public.system_tasks_sweep_v1() from public, anon, authenticated, service_role;
comment on function public.system_tasks_sweep_v1() is
  's102/s104: closes open system tasks (guest_details, missed_cleaning, meter_no_photo, meter_estimate_waiting) whose problem is gone, and meter_estimate_settled information tasks after 3 days. Hourly cron system-tasks-sweep as postgres; no grants.';

update public.follow_up_tasks
   set status = 'cancelled', updated_at = now()
 where source_kind = 'midstay_clean' and idempotency_key like 'system:midstay_clean:%' and status in ('open', 'in_progress');

drop function if exists public.midstay_clean_task_v1(uuid, text, text, text, date);

do $v$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.due_guest_messages_v1(timestamptz)');
  if v_md5 is distinct from '7fc86fadd90e77b82e75e667347ad4f6' then raise exception 'd451 rollback: due_guest_messages_v1 md5 is %', v_md5; end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.system_tasks_sweep_v1()');
  if v_md5 is distinct from '0fdd80d252523c39cc30003475fb21bb' then raise exception 'd451 rollback: system_tasks_sweep_v1 md5 is %', v_md5; end if;
  if to_regprocedure('public.midstay_clean_task_v1(uuid,text,text,text,date)') is not null then raise exception 'd451 rollback: midstay_clean_task_v1 still exists'; end if;
end $v$;

commit;
