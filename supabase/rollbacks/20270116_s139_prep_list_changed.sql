-- Rollback for release s139_prep_list_changed_20270116 (supabase/migrations/20270116000000_s139_prep_list_changed.sql).
-- Drops exactly what s139 made (public.s139_release_objects), puts the s137 body of staff_prep_tick_v1 back (md5 checked), then drops the marker.
-- The Prepare edit marks (E:...) stay in staff_stay_marks: Staff 3.5.0 ignores them, so roll the app back to 3.5.0 with this. Alert rows already sent stay in
-- supply_reminders (history). No begin/commit: run it in one transaction (the release script wraps it).
do $r$
begin
  if to_regclass('public.s139_release_objects') is null then
    raise exception using errcode = '55000', message = 's139 rollback: public.s139_release_objects is missing, so s139 is not applied here (nothing to roll back)';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_prep_tick_v1(text,text,boolean)'::regprocedure) not in ('f0a589b8a16250b8784bee352aaa03f4', 'db84adc42733cda7ead36d2dc874c736') then
    raise exception using errcode = '55000', message = 's139 rollback: staff_prep_tick_v1 was changed after s139: compare it by hand before rolling back';
  end if;
  if exists (select 1 from public.s139_release_objects where object = 'function:prep_list_changed_v1') then
    drop function if exists public.prep_list_changed_v1(uuid, text, text);
  end if;
end $r$;

create or replace function public.staff_prep_tick_v1(p_stay_key text, p_item_id text, p_done boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record;
begin
  select * into c from public.v7_staff_ctx();
  if c.role is null or c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry') or c.property_id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_stay_key is null or char_length(p_stay_key) not between 1 and 80 or p_item_id is null or char_length(p_item_id) not between 1 and 300 then
    return jsonb_build_object('ok', false, 'reason', 'invalid_input');
  end if;
  if coalesce(p_done, false) then
    insert into public.staff_stay_marks (property_id, stay_key, kind, item_key, value, updated_by) values (c.property_id, p_stay_key, 'prep_tick', p_item_id, 'done', auth.uid())
      on conflict (property_id, stay_key, kind, item_key) do update set value = 'done', updated_by = auth.uid(), updated_at = now();
  else
    delete from public.staff_stay_marks m where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'prep_tick' and m.item_key = p_item_id;
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.staff_prep_tick_v1(text, text, boolean) from public, anon, service_role;
grant execute on function public.staff_prep_tick_v1(text, text, boolean) to authenticated;
comment on function public.staff_prep_tick_v1(text, text, boolean) is 's137: every staff role (laundry included). Adds (true) or removes (false) one Prepare tick for the stay.';

drop table public.s139_release_objects;

do $c$
begin
  if to_regprocedure('public.prep_list_changed_v1(uuid,text,text)') is not null then raise exception 's139 rollback: prep_list_changed_v1 is still there'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_prep_tick_v1(text,text,boolean)'::regprocedure) <> 'db84adc42733cda7ead36d2dc874c736' then
    raise exception 's139 rollback: staff_prep_tick_v1 is not the s137 body'; end if;
end $c$;
notify pgrst, 'reload schema';
