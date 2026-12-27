-- staff_day_sync_20270218 (Lloyd, 27 Dec 2026): the staff cards follow the check-in by themselves, and staff keep their own tasks.
--   1. NEW unit_guest_in_v1: when the guest of a stay came in: the first use of the stay's door code (a keypad test is not a use) or the Check-in mark, whichever is first. Internal.
--   2. unit_status_at_v1 (live body patched): owner and admin get in_at also from the door code or the mark. New key guest_in (true or false, no time) on the check-in day, for the cleaner too.
--      Nothing writes a mark: the admin's Undo works as before, and room ready is not touched.
--   3. door_codes_tick_v1 (live body patched): on the check-in day the lock records are read every pass (5 minutes, read-only) until the guest is seen, at most 12 hours.
--      unit_ready_due_v1 (live body patched): no "mark the room ready" push when the door code shows that the guest is in.
--   4. tasks_list_v1: new key own (this account made it, by hand). An own task shows its text as typed.
--   5. NEW task_own_save_v1 (add, or change title, due date and note) and task_own_delete_v1 (delete, and put back). Only a task that the caller made by hand. Admin tasks stay done or not done only.
-- Rollback: supabase/rollbacks/20270218_staff_day_sync.sql. Test: supabase/tests/database/staff_day_sync.sql. No begin/commit: the apply runner wraps the file.

create or replace function public.unit_guest_in_v1(p_property_id uuid, p_uid text, p_ci timestamptz, p_now timestamptz)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select min(x.at) from (
    select m.updated_at at from public.staff_stay_marks m
     where m.property_id = p_property_id and m.kind = 'checked_in' and m.stay_key = public.s137_stay_key_v1(p_uid)
    union all
    select e.at from public.door_code_events e join public.door_codes d on d.id = e.door_code_id
     where d.property_id = p_property_id and d.stay_uid = p_uid and e.kind = 'entry' and e.at >= p_ci - interval '1 hour' and e.at <= p_now
       -- "Undo check-in": what the lock recorded up to that tap was staff
       and e.at > coalesce((select max(u.at) from public.unit_taps u where u.property_id = p_property_id and u.kind = 'not_guest' and u.undone_at is null and u.at <= p_now), '-infinity')
       -- a staff keypad test is not the guest: from its start to its result (at most 20 minutes), and the 20 minutes before a "tested" tap
       and not exists (select 1 from public.door_code_events t where t.door_code_id = d.id and (
             t.kind = 'tested' and e.at between t.at - interval '20 minutes' and t.at
             or t.kind = 'test_started' and e.at >= t.at - interval '1 minute'
                and e.at <= least(t.at + interval '20 minutes', (select min(z.at) from public.door_code_events z where z.door_code_id = d.id and z.kind = 'tested' and z.at >= t.at))))) x;
$$;
revoke all on function public.unit_guest_in_v1(uuid, text, timestamptz, timestamptz) from public, anon, authenticated, service_role;
comment on function public.unit_guest_in_v1(uuid, text, timestamptz, timestamptz) is 'staff_day_sync_20270218: when the guest of this stay came in (first door code use from 1 hour before check-in, or the Check-in mark), or null. Internal.';

do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_status_at_v1(uuid,text,timestamptz)', 'v_main text; v_since jsonb;', 'v_main text; v_in bigint; v_ci timestamptz; v_uid text; v_undo boolean := false; v_since jsonb;'),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$  if not v_mgr then return v_out; end if;
$a$, $b$  -- staff_day_sync: the stay that starts today, and when its guest came in: Home Assistant, else the door code or the Check-in mark.
  if (s.ci at time zone 'Asia/Manila')::date = (p_now at time zone 'Asia/Manila')::date and p_now >= s.ci then v_ci := s.ci; v_uid := s.uid;
  elsif (s.nx at time zone 'Asia/Manila')::date = (p_now at time zone 'Asia/Manila')::date then v_ci := s.nx; v_uid := s.next_uid; end if;
  if v_ci is not null then
    if v_fresh and v_mode in ('guest', 'checkout_check') and (p_now >= v_ci or v_early) and (j->>'in_at')::bigint >= extract(epoch from v_ci) - 43200 then v_in := (j->>'in_at')::bigint; end if;
    if v_in is null then
      v_in := extract(epoch from public.unit_guest_in_v1(p_property_id, v_uid, v_ci, p_now))::bigint;
      -- only the door code says it: staff can have used the guest's code, so "Undo check-in" is offered, also to the cleaner. The Check-in mark has its own Undo.
      -- Mode "guest" does not block it: after the check-in time Home Assistant also says "guest" from the calendar alone. Only a check-in time from the sensors blocks it, in any mode.
      v_undo := v_in is not null and not (v_fresh and coalesce(j->>'arriving', 'false') = 'true') and coalesce((j->>'in_at')::bigint, 0) < extract(epoch from v_ci) - 43200
        and not exists (select 1 from public.staff_stay_marks m where m.property_id = p_property_id and m.kind = 'checked_in' and m.stay_key = public.s137_stay_key_v1(v_uid));
    end if;
    -- yes or no for the cleaner, never the time. "No" only from the check-in time, and never while Home Assistant says that a guest (it can be the one before) is inside.
    if v_in is not null or p_now >= v_ci and not (v_fresh and (coalesce(v_mode, '') in ('guest', 'checkout_check') or coalesce(j->>'guest', 'false') = 'true')) then v_out := v_out || jsonb_build_object('guest_in', v_in is not null); end if;
  end if;
  if not v_mgr then
    if v_undo then v_out := v_out || '{"taps": {"not_guest": true}}'::jsonb; end if;
    if v_in is not null and not v_stay then v_out := v_out - array['since', 'doors', 'zones', 'zone_since']; end if; -- the guest is in: no zones for the cleaner, also when the sensors are late
    return v_out;
  end if;
$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$  v_out := v_out || jsonb_build_object('in_at', case
    when not v_fresh or s.ci is null or p_now < s.ci or (s.ci at time zone 'Asia/Manila')::date <> (p_now at time zone 'Asia/Manila')::date then null
    when v_mode = 'ready' and coalesce(j->>'arriving', 'false') <> 'true' then 0
    when v_mode in ('guest', 'checkout_check') and (j->>'in_at')::bigint >= extract(epoch from s.ci) - 43200 then (j->>'in_at')::bigint end);$a$,
     $b$  v_out := v_out || jsonb_build_object('in_at', case
    when v_ci is null or p_now < v_ci then null
    when v_in is not null then v_in
    when v_fresh and v_mode = 'ready' and coalesce(j->>'arriving', 'false') <> 'true' then 0 end);$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$'way', v_mode = 'ready' and v_fresh, 'not_guest', coalesce($a$, $b$'way', v_mode = 'ready' and v_fresh and v_in is null, 'not_guest', v_undo or coalesce($b$),
    ('public.unit_tap_v1(text,bigint)', $a$if p_kind <> 'left' and c.role = 'cleaner' then$a$, $b$if p_kind <> 'left' and c.role = 'cleaner' and not (p_kind = 'not_guest' and coalesce(public.unit_status_at_v1(c.property_id, 'cleaner', now()) #>> '{taps,not_guest}', 'false') = 'true') then$b$),
    ('public.unit_ready_due_v1(uuid,timestamptz)', $a$  if exists (select 1 from public.staff_stay_marks m where m.property_id = p_property_id and m.kind = 'checked_in' and m.stay_key = public.s137_stay_key_v1(v_uid)) then return null; end if;$a$,
     $b$  if public.unit_guest_in_v1(p_property_id, v_uid, case when v_uid = s.next_uid then s.nx else s.ci end, p_now) is not null then return null; end if;$b$),
    ('public.door_codes_tick_v1(timestamptz)', $a$  if not cfg.lock_writes then
    -- DOOR LOCK CODES: the adopt-only step$a$, $b$  -- staff_day_sync: from 1 hour before the check-in time until the guest is seen (at most 12 hours) the records are read every pass, so the staff cards follow the check-in
  if exists (select 1 from public.door_codes d cross join lateral public.door_lock_stay_at_v1(d.property_id, d.stay_uid) st
              where d.removed_at is null and d.ttlock_pwd_id is not null and d.code is not null and d.lock_status = 'on_lock' and d.valid_from <= p_now
                and p_now >= st.checkin_at - interval '1 hour' and p_now < st.checkin_at + interval '12 hours'
                and public.unit_guest_in_v1(d.property_id, d.stay_uid, st.checkin_at, p_now) is null) then
    v_reads := coalesce(v_reads, '{}'::jsonb) || '{"entry": true}'::jsonb;
  end if;
  if not cfg.lock_writes then
    -- DOOR LOCK CODES: the adopt-only step$b$),
    ('public.tasks_list_v1(uuid,boolean)', $a$'title', t.title, 'detail', t.detail,$a$, $b$'title', coalesce(o.title, t.title), 'detail', case when o.id is not null then o.detail else t.detail end, 'own', o.id is not null,$b$),
    ('public.tasks_list_v1(uuid,boolean)', $a$coalesce(p_include_done, false)) limit 200) t;$a$, $b$coalesce(p_include_done, false)) limit 200) t
    left join public.follow_up_tasks o on t.source = 'follow_up_tasks' and o.id::text = t.id and o.created_by = v_uid and o.source_kind = 'manual' and o.guest_id is null;$b$)
  ) v(sig, old, new) loop
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    if v_def is null then raise exception '% is missing', r.sig using errcode = '55000'; end if;
    if position(replace(r.new, chr(13), '') in v_def) > 0 then continue; end if; -- a second run
    if (length(v_def) - length(replace(v_def, replace(r.old, chr(13), ''), ''))) / length(replace(r.old, chr(13), '')) <> 1 then
      raise exception '% is not the expected body', r.sig using errcode = '55000';
    end if;
    execute replace(v_def, replace(r.old, chr(13), ''), replace(r.new, chr(13), ''));
  end loop;
end $p$;

create or replace function public.task_own_save_v1(p_property_id uuid, p_id uuid, p_title text, p_due_at timestamptz, p_note text, p_idempotency_key text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_title text := btrim(coalesce(p_title, '')); v_note text := nullif(btrim(coalesce(p_note, '')), ''); v_id uuid; v_key text;
begin
  if v_uid is null or not (public.current_staff_authorized('manage_operations', p_property_id) or public.current_staff_authorized('read_operations', p_property_id)) then
    raise exception using errcode = '42501', message = 'tasks denied';
  end if;
  if char_length(v_title) not between 3 and 200 then raise exception using errcode = '22023', message = 'the title must be 3 to 200 characters'; end if;
  if char_length(v_note) > 1000 then raise exception using errcode = '22023', message = 'the note is at most 1,000 characters'; end if;
  if p_id is null then
    if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 100 then raise exception using errcode = '22023', message = 'the idempotency key must be 16 to 100 characters'; end if;
    v_key := 'own:' || v_uid || ':' || p_idempotency_key;
    perform public.admin_audit_context_v1('own task added', null, null);
    insert into public.follow_up_tasks(property_id, purpose, title, detail, assignee_user_id, due_at, priority, status, source_kind, created_by, idempotency_key)
    values (p_property_id, 'other', v_title, v_note, v_uid, p_due_at, 'normal', 'open', 'manual', v_uid, v_key)
    on conflict do nothing returning id into v_id;
    if v_id is null then select f.id into v_id from public.follow_up_tasks f where f.idempotency_key = v_key and f.created_by = v_uid; end if;
    return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  perform public.admin_audit_context_v1('own task changed', null, null);
  update public.follow_up_tasks f set title = v_title, detail = v_note, due_at = p_due_at, updated_at = now(), version = f.version + 1
   where f.id = p_id and f.property_id = p_property_id and f.created_by = v_uid and f.source_kind = 'manual' and f.guest_id is null and f.status in ('open', 'in_progress')
   returning f.id into v_id;
  if v_id is null then raise exception using errcode = 'P0002', message = 'task not found'; end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.task_own_delete_v1(p_property_id uuid, p_id uuid, p_undo boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_id uuid;
begin
  if v_uid is null or not (public.current_staff_authorized('manage_operations', p_property_id) or public.current_staff_authorized('read_operations', p_property_id)) then
    raise exception using errcode = '42501', message = 'tasks denied';
  end if;
  perform public.admin_audit_context_v1(case when p_undo then 'own task put back' else 'own task deleted' end, null, null);
  -- cancelled = off every list; the row stays for the audit and for Undo
  update public.follow_up_tasks f set status = case when not coalesce(p_undo, false) then 'cancelled' when f.completed_at is not null then 'done' else 'open' end, updated_at = now(), version = f.version + 1
   where f.id = p_id and f.property_id = p_property_id and f.created_by = v_uid and f.source_kind = 'manual' and f.guest_id is null
     and (f.status = 'cancelled') = coalesce(p_undo, false)
     and (not coalesce(p_undo, false) or f.updated_at > now() - interval '5 minutes') -- Undo is for the tap just made, not for a task that an admin cancelled long ago
   returning f.id into v_id;
  if v_id is null and not exists (select 1 from public.follow_up_tasks f where f.id = p_id and f.property_id = p_property_id and f.created_by = v_uid and f.source_kind = 'manual' and f.guest_id is null
      and (not coalesce(p_undo, false) or f.status <> 'cancelled')) then
    raise exception using errcode = 'P0002', message = 'task not found';
  end if;
  return jsonb_build_object('ok', true, 'id', p_id, 'changed', v_id is not null); -- a double tap is a quiet success
end $$;
revoke all on function public.task_own_save_v1(uuid, uuid, text, timestamptz, text, text), public.task_own_delete_v1(uuid, uuid, boolean) from public, anon, service_role;
grant execute on function public.task_own_save_v1(uuid, uuid, text, timestamptz, text, text), public.task_own_delete_v1(uuid, uuid, boolean) to authenticated;
comment on function public.task_own_save_v1(uuid, uuid, text, timestamptz, text, text) is 'staff_day_sync_20270218: any staff account of the house adds a task for itself (p_id null), or changes the title, due date and note of an open task it made by hand.';
comment on function public.task_own_delete_v1(uuid, uuid, boolean) is 'staff_day_sync_20270218: takes a task that the caller made by hand off the lists (status cancelled), or puts it back (p_undo).';
