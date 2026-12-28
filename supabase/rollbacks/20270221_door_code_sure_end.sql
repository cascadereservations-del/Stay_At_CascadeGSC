-- Undo of door_code_sure_end_20270221: the live bodies of 28 Dec 2026.
do $p$
declare
  v_old text := 'public.door_lock_waits_v1(r.property_id, r.ttlock_pwd_id, p_now)';
  v_new text := 'public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now)';
  v_g1 text := 'when r.lock_status = ''on_lock'' and v_to = r.valid_to and not (cfg.lock_writes and public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, v_to + interval ''5 minutes'')) then interval ''12 hours''';
  v_g2 text := 'when r.lock_status = ''on_lock'' and v_to = r.valid_to then interval ''12 hours''';
  v_j1 text := '(d.removed_at is not null and d.ttlock_pwd_id is not null and not exists (select 1 from public.door_codes k where k.property_id = d.property_id and k.ttlock_pwd_id = d.ttlock_pwd_id and k.removed_at is null) and not exists (select 1 from public.door_lock_codes o where o.property_id = d.property_id and o.pwd_id = d.ttlock_pwd_id and o.stay_uid <> d.stay_uid)';
  v_j2 text := '(d.removed_at is not null and d.ttlock_pwd_id is not null';
  v_p1 text := 'c.gone_at is null and public.door_lock_protected_v1(c.property_id, c.pwd_id);';
  v_p2 text := 'c.gone_at is null and (c.kind <> ''guest'' or c.end_at is null);';
  v_m1 text := 'update public.door_lock_codes c set stay_uid = v_new where c.property_id = r.property_id and c.pwd_id = r.ttlock_pwd_id and c.stay_uid = r.stay_uid; perform public.door_code_event_v1(r.id, ''moved_uid'',';
  v_m2 text := 'perform public.door_code_event_v1(r.id, ''moved_uid'',';
  v_def text := replace(pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure), chr(13), '');
begin
  if position(v_old in v_def) = 0 then return; end if; -- a second run
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 3
     or (length(v_def) - length(replace(v_def, v_g1, ''))) / length(v_g1) <> 1
     or (length(v_def) - length(replace(v_def, v_j1, ''))) / length(v_j1) <> 1
     or (length(v_def) - length(replace(v_def, v_p1, ''))) / length(v_p1) <> 1
     or (length(v_def) - length(replace(v_def, v_m1, ''))) / length(v_m1) <> 1 then
    raise exception 'door_codes_tick_v1 is not the expected body' using errcode = '55000';
  end if;
  execute replace(replace(replace(replace(replace(v_def, v_old, v_new), v_g1, v_g2), v_j1, v_j2), v_p1, v_p2), v_m1, v_m2);
end $p$;
drop function if exists public.door_lock_waits_v1(uuid, bigint, timestamptz);
create or replace function public.door_lock_protected_v1(p_property_id uuid, p_pwd_id bigint)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_pwd_id is not null and exists (select 1 from public.door_lock_codes c where c.property_id = p_property_id and c.pwd_id = p_pwd_id
                                            and (c.kind <> 'guest' or c.end_at is null));
$$;
revoke all on function public.door_lock_protected_v1(uuid, bigint) from public, anon, authenticated, service_role;
