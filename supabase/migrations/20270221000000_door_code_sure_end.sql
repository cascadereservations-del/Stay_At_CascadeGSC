-- door_code_sure_end_20270221 (owner, 28 Dec 2026: "check out - code should be disabled or deleted within the next 30 minutes").
-- Two gaps, both closed before lock_writes goes on. While lock_writes is off no code ends in another way: the lock is the record, as today.
--  (1) A guest's code typed on the lock without an end date never stopped: the app left every no-end entry alone. Now the app deletes it at the check-out,
--      but only when the entry carries that guest's first name or an admin tied it with Link. Any other no-end entry stays protected (it can be a family or
--      back-up code) and the still_open alert asks for it.
--  (2) An earlier end that the lock did not take was not sent again after that end, so the code worked until its old end. Now the pass ends the code and the
--      delete goes to the lock, and is tried again each 15 minutes until it is gone.
create or replace function public.door_lock_protected_v1(p_property_id uuid, p_pwd_id bigint)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_pwd_id is not null and exists (select 1 from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = p_pwd_id
           and (c.kind <> 'guest'
                or c.end_at is null and c.linked_how is distinct from 'admin'
                   and not coalesce(public.door_lock_name_has_v1(c.name, (select st.first_name from public.door_lock_stay_at_v1(c.property_id, c.stay_uid) st)), false)));
$$;

-- The clock waits for the lock: the entry still opens the door and the app may not delete it (lock_writes off, or a protected entry). Internal.
create or replace function public.door_lock_waits_v1(p_property_id uuid, p_pwd_id bigint, p_now timestamptz default now())
returns boolean language sql stable security definer set search_path = '' as $$
  select public.door_lock_opens_v1(p_property_id, p_pwd_id, p_now)
         and (not (select s.lock_writes from public.door_codes_settings_v1() s) or public.door_lock_protected_v1(p_property_id, p_pwd_id));
$$;
revoke all on function public.door_lock_protected_v1(uuid, bigint), public.door_lock_waits_v1(uuid, bigint, timestamptz) from public, anon, authenticated, service_role;

-- The three places in the pass where the clock ends a code (r). The fourth use (d., the read of the uses) stays. And the 12 hours a code stays in the app
-- after its end are only for an entry the lock stops by itself: one without an end, or with an end more than 5 minutes later, goes at the check-out.
-- Two more places: a removed code sends a delete only for an entry that is still its own: not tied to another stay, and not used by an active code
-- (it would lock that guest out), and the list "protect" (the
-- door-codes function drops each job for an entry in it) follows the new rule, or the delete would never reach the lock.
-- And when Airbnb gives a booking a new uid, the lock entry now moves with the code (also while lock_writes is off), or it would belong to nobody.
do $p$
declare
  v_old text := 'public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now)';
  v_new text := 'public.door_lock_waits_v1(r.property_id, r.ttlock_pwd_id, p_now)';
  v_g1 text := 'when r.lock_status = ''on_lock'' and v_to = r.valid_to then interval ''12 hours''';
  v_g2 text := 'when r.lock_status = ''on_lock'' and v_to = r.valid_to and not (cfg.lock_writes and public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, v_to + interval ''5 minutes'')) then interval ''12 hours''';
  v_j1 text := '(d.removed_at is not null and d.ttlock_pwd_id is not null';
  v_j2 text := '(d.removed_at is not null and d.ttlock_pwd_id is not null and not exists (select 1 from public.door_codes k where k.property_id = d.property_id and k.ttlock_pwd_id = d.ttlock_pwd_id and k.removed_at is null) and not exists (select 1 from public.door_lock_codes o where o.property_id = d.property_id and o.pwd_id = d.ttlock_pwd_id and o.stay_uid <> d.stay_uid)';
  v_p1 text := 'c.gone_at is null and (c.kind <> ''guest'' or c.end_at is null);';
  v_p2 text := 'c.gone_at is null and public.door_lock_protected_v1(c.property_id, c.pwd_id);';
  v_m1 text := 'perform public.door_code_event_v1(r.id, ''moved_uid'',';
  v_m2 text := 'update public.door_lock_codes c set stay_uid = v_new where c.property_id = r.property_id and c.pwd_id = r.ttlock_pwd_id and c.stay_uid = r.stay_uid; perform public.door_code_event_v1(r.id, ''moved_uid'',';
  v_def text := replace(pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure), chr(13), '');
begin
  if position(v_new in v_def) > 0 then return; end if; -- a second run
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 3
     or (length(v_def) - length(replace(v_def, v_g1, ''))) / length(v_g1) <> 1
     or (length(v_def) - length(replace(v_def, v_j1, ''))) / length(v_j1) <> 1
     or (length(v_def) - length(replace(v_def, v_p1, ''))) / length(v_p1) <> 1
     or (length(v_def) - length(replace(v_def, v_m1, ''))) / length(v_m1) <> 1 then
    raise exception 'door_codes_tick_v1 is not the expected body' using errcode = '55000';
  end if;
  execute replace(replace(replace(replace(replace(v_def, v_old, v_new), v_g1, v_g2), v_j1, v_j2), v_p1, v_p2), v_m1, v_m2);
end $p$;
