-- Rollback of 20270218000000_staff_day_sync.sql: the five bodies go back (the same list, old and new exchanged), then the new functions go.
-- The Staff app 3.11.23 still works: without guest_in and own it shows the cards as before. Tasks that staff added stay. run-sql-on-host.sh does NOT wrap a file: own begin/commit.
begin;
do $p$
declare v_def text; r record;
begin
  for r in select * from (values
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
    left join public.follow_up_tasks o on t.source = 'follow_up_tasks' and o.id::text = t.id and o.created_by = v_uid and o.source_kind = 'manual' and o.guest_id is null;$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', 'v_main text; v_since jsonb;', 'v_main text; v_in bigint; v_ci timestamptz; v_uid text; v_undo boolean := false; v_since jsonb;') -- last: the lines that use these names are gone first
  ) v(sig, new, old) loop
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    if v_def is null then raise exception '% is missing', r.sig using errcode = '55000'; end if;
    if position(replace(r.old, chr(13), '') in v_def) = 0 then continue; end if; -- already undone
    if (length(v_def) - length(replace(v_def, replace(r.old, chr(13), ''), ''))) / length(replace(r.old, chr(13), '')) <> 1 then
      raise exception '% is not the expected body', r.sig using errcode = '55000';
    end if;
    execute replace(v_def, replace(r.old, chr(13), ''), replace(r.new, chr(13), ''));
  end loop;
end $p$;
drop function if exists public.task_own_delete_v1(uuid, uuid, boolean);
drop function if exists public.task_own_save_v1(uuid, uuid, text, timestamptz, text, text);
drop function if exists public.unit_guest_in_v1(uuid, text, timestamptz, timestamptz);
delete from supabase_migrations.schema_migrations where version = '20270218000000';
commit;
