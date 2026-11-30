-- D-451 (owner answers 2026-11-30 / 12-01, supersedes D-450): the AUTOMATIC mid-stay guest message stops. The admin sends it by hand from a daily-digest
-- card instead, and a free mid-stay clean (5+ nights, one every 5 days) is offered the same way and reminded to the cleaners as a Staff task.
--  (1) due_guest_messages_v1 loses its whole mid_stay branch; every other branch is copied from 20261221000000_midstay_day3_9am.sql unchanged
--      (confirmation, pre_arrival, checkout_reminder, after_departure, door_code_offer). Signature, security definer, search_path and grants unchanged.
--  (2) new public.midstay_clean_task_v1(uuid, text, text, text, date): service_role-only, files ONE follow_up_tasks row per active cleaner of the property
--      (source_kind 'midstay_clean', idempotent per ref and cleaner). follow_up_tasks has a single assignee column, so one row per cleaner is the only way
--      each cleaner sees it in Tasks (tasks_rows_v1 shows a cleaner only the rows assigned to them).
--  (3) system_tasks_sweep_v1 (the s104 body) gains one kind: midstay_clean tasks close after their due date (Manila) or once a mid_stay cleaning_session is filed
--      on or after it. Closures count under the existing "info" key, so the return shape is unchanged. No new cron job.
-- No table, column, index or policy change.
-- New body md5s (md5 of replace(prosrc, chr(13), '')): due_guest_messages_v1 50b14b2c37847095fb33678ea1b81268, system_tasks_sweep_v1 9e006acc6b6e75083d20cbd9279e8b8a, midstay_clean_task_v1 ce344b01c9af61c8ff0f68e463144d66.
-- Rollback: supabase/rollbacks/20261222_midstay_no_auto.sql.


-- 0. guard: each replaced function is the live body or this release's own (55000 if it moved since) ----------------------------------------------------------
do $g$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.due_guest_messages_v1(timestamptz)');
  if v_md5 is distinct from '7fc86fadd90e77b82e75e667347ad4f6' and v_md5 is distinct from '50b14b2c37847095fb33678ea1b81268' then
    raise exception 'd451: public.due_guest_messages_v1(timestamptz) is not the body this release was cut from (md5 %)', v_md5 using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.system_tasks_sweep_v1()');
  if v_md5 is distinct from '0fdd80d252523c39cc30003475fb21bb' and v_md5 is distinct from '9e006acc6b6e75083d20cbd9279e8b8a' then
    raise exception 'd451: public.system_tasks_sweep_v1() is not the body this release was cut from (md5 %)', v_md5 using errcode = '55000';
  end if;
end $g$;

-- 1. due_guest_messages_v1 without the mid_stay branch ---------------------------------------------------------------------------------------------------------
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

-- 2. the staff-task RPC --------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.midstay_clean_task_v1(
  p_property_id uuid,
  p_source_ref  text,
  p_title       text,
  p_detail      text,
  p_due         date
)
returns jsonb
language plpgsql
volatile
security definer
set search_path to ''
as $function$
declare
  v_cleaner  uuid;
  v_n        integer;
  v_created  integer := 0;
  v_cleaners integer := 0;
  v_due_at   timestamptz;
begin
  if p_property_id is null then
    raise exception 'property is required' using errcode = '22023';
  end if;
  if p_source_ref is null or char_length(p_source_ref) not between 1 and 100 then
    raise exception 'source ref is required (1-100 characters)' using errcode = '22023';
  end if;
  if p_title is null or char_length(btrim(p_title)) not between 3 and 200 then
    raise exception 'title must be 3-200 characters' using errcode = '22023';
  end if;
  if p_due is null then
    raise exception 'due date is required' using errcode = '22023';
  end if;
  v_due_at := (p_due + time '08:00') at time zone 'Asia/Manila';

  -- follow_up_tasks has ONE assignee column, so each active cleaner of the property gets their own row; tasks_rows_v1 then shows each
  -- cleaner exactly the rows assigned to them (read_operations, redacted). The idempotency key carries the cleaner, so a rerun never duplicates.
  for v_cleaner in
    select p.user_id
      from public.staff_access_profiles p
      join public.staff_property_access a on a.user_id = p.user_id and a.property_id = p_property_id
     where p.role = 'cleaner' and p.disabled_at is null
     order by p.user_id
  loop
    v_cleaners := v_cleaners + 1;
    insert into public.follow_up_tasks
      (property_id, purpose, title, detail, assignee_user_id, due_at, priority, status, source_kind, source_ref, idempotency_key)
    values
      (p_property_id, 'other', left(btrim(p_title), 200), p_detail, v_cleaner, v_due_at, 'normal', 'open',
       'midstay_clean', p_source_ref, 'system:midstay_clean:' || p_source_ref || ':' || v_cleaner::text)
    on conflict (idempotency_key) do nothing;
    get diagnostics v_n = row_count;
    v_created := v_created + v_n;
  end loop;

  -- No active cleaner on the property: keep one unassigned row so the admin still sees the reminder (it is never lost).
  if v_cleaners = 0 then
    insert into public.follow_up_tasks
      (property_id, purpose, title, detail, assignee_user_id, due_at, priority, status, source_kind, source_ref, idempotency_key)
    values
      (p_property_id, 'other', left(btrim(p_title), 200), p_detail, null, v_due_at, 'normal', 'open',
       'midstay_clean', p_source_ref, 'system:midstay_clean:' || p_source_ref || ':unassigned')
    on conflict (idempotency_key) do nothing;
    get diagnostics v_n = row_count;
    v_created := v_created + v_n;
  end if;

  return jsonb_build_object('ok', true, 'cleaners', v_cleaners, 'created', v_created);
end;
$function$;

revoke all on function public.midstay_clean_task_v1(uuid, text, text, text, date) from public, anon, authenticated;
grant execute on function public.midstay_clean_task_v1(uuid, text, text, text, date) to service_role;
comment on function public.midstay_clean_task_v1(uuid, text, text, text, date) is
  'D-451: the daily digest files the staff reminder for a free mid-stay clean: one Follow-ups task per active cleaner of the property (idempotent per ref and cleaner; one unassigned row when there is no cleaner). The hourly system_tasks_sweep_v1 closes it after its due date or once a mid_stay cleaning session is filed. service_role only.';

-- 3. system_tasks_sweep_v1: the s104 body plus the midstay_clean kind -----------------------------------------------------------------------------------------------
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
    select f.id, f.property_id, f.source_kind, f.source_ref, f.created_at, f.due_at
      from public.follow_up_tasks f
     where f.status in ('open', 'in_progress')
       and f.idempotency_key like 'system:%'
       and f.source_kind in ('guest_details', 'missed_cleaning', 'meter_no_photo', 'meter_estimate_waiting', 'meter_estimate_settled', 'midstay_clean')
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
      elsif t.source_kind = 'midstay_clean' then
        -- D-451: the staff reminder for a free mid-stay clean closes itself once its clean day has passed (Manila date of due_at), or as soon as a
        -- mid_stay cleaning session is filed for the property on or after that day. Counted in "info" so the return keys stay the same.
        if t.due_at is not null then
          if (t.due_at at time zone 'Asia/Manila')::date < (now() at time zone 'Asia/Manila')::date then
            v_note := 'Closed automatically: the clean day has passed.';
          elsif exists (select 1 from public.cleaning_sessions cs
                         where cs.property_id = t.property_id and cs.cleaning_type = 'mid_stay'
                           and (cs.cleaned_at at time zone 'Asia/Manila')::date >= (t.due_at at time zone 'Asia/Manila')::date) then
            v_note := 'Closed automatically: the mid-stay clean has been filed.';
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
      elsif t.source_kind in ('meter_estimate_settled', 'midstay_clean') then v_info := v_info + 1;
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
  's102/s104/D-451: closes open system tasks (guest_details, missed_cleaning, meter_no_photo, meter_estimate_waiting) whose problem is gone, meter_estimate_settled information tasks after 3 days, and midstay_clean reminders after their clean day or once a mid_stay clean is filed. Hourly cron system-tasks-sweep as postgres; no grants.';

-- 4. post-conditions -----------------------------------------------------------------------------------------------------------------------------------------------
do $v$
begin
  if position('''mid_stay''' in (select prosrc from pg_proc where oid = to_regprocedure('public.due_guest_messages_v1(timestamptz)'))) > 0 then
    raise exception 'd451: due_guest_messages_v1 still mentions mid_stay';
  end if;
  if has_function_privilege('anon', 'public.midstay_clean_task_v1(uuid,text,text,text,date)', 'execute')
     or has_function_privilege('authenticated', 'public.midstay_clean_task_v1(uuid,text,text,text,date)', 'execute')
     or not has_function_privilege('service_role', 'public.midstay_clean_task_v1(uuid,text,text,text,date)', 'execute') then
    raise exception 'd451: midstay_clean_task_v1 grants are wrong';
  end if;
  if has_function_privilege('anon', 'public.system_tasks_sweep_v1()', 'execute') or has_function_privilege('authenticated', 'public.system_tasks_sweep_v1()', 'execute')
     or has_function_privilege('service_role', 'public.system_tasks_sweep_v1()', 'execute') then
    raise exception 'd451: system_tasks_sweep_v1 must have no execute grant';
  end if;
end $v$;

