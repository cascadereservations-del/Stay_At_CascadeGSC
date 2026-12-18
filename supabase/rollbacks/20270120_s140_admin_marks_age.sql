-- Rollback for release s140_admin_marks_age_20270120 (supabase/migrations/20270120000000_s140_admin_marks_age.sql).
-- Drops exactly what s140 made (public.s140_release_objects): the two RPCs staff_stay_checked_v1 and set_companion_age_v1 and the column guest_companions.age_group.
-- Deletes every staff_stay_marks row of kind checked_in / checked_out (DATA LOSS by design: the Guest in / Check-out marks set by hand), puts the s137 kind check back
-- (same constraint name), and puts back the s137 body of staff_stay_marks_v1 and the s129 body of staff_guest_companions_v1 verbatim (md5 checked before and after).
-- Ages already saved are lost with the column; guest_companion_history keeps them inside before_state / after_state (history). Roll the app back to Staff 3.7.0 with this:
-- 3.8.0 calls the dropped RPCs. One transaction: any refusal changes nothing.
begin;
do $r$
begin
  if to_regclass('public.s140_release_objects') is null then
    raise exception using errcode = '55000', message = 's140 rollback: public.s140_release_objects is missing, so s140 is not applied here (nothing to roll back)';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_stay_marks_v1(text,date)'::regprocedure)
       not in ('6972482dddad3eb6e212cce9446a1cba', '61b1ebb5603e723786e42f8ba1425284') then
    raise exception using errcode = '55000', message = 's140 rollback: staff_stay_marks_v1 was changed after s140: compare it by hand before rolling back';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_guest_companions_v1(uuid)'::regprocedure)
       not in ('d77dc168c6e295dd4e8ecde27f3350b0', 'f1dac1d94870fb2575343b796fb94485') then
    raise exception using errcode = '55000', message = 's140 rollback: staff_guest_companions_v1 was changed after s140: compare it by hand before rolling back';
  end if;
  if exists (select 1 from public.s140_release_objects where object = 'function:staff_stay_checked_v1') then
    drop function if exists public.staff_stay_checked_v1(text, text, boolean);
  end if;
  if exists (select 1 from public.s140_release_objects where object = 'function:set_companion_age_v1') then
    drop function if exists public.set_companion_age_v1(uuid, text);
  end if;
end $r$;

-- the Guest in / Check-out marks go, then the s137 kind check comes back under the same name
delete from public.staff_stay_marks where kind in ('checked_in', 'checked_out');
do $k$
declare v_name text; v_def text;
begin
  select k.conname, pg_get_constraintdef(k.oid) into v_name, v_def from pg_constraint k
   where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c'
     and k.conkey = array[(select a.attnum from pg_attribute a where a.attrelid = 'public.staff_stay_marks'::regclass and a.attname = 'kind')]::int2[];
  if v_def = 'CHECK ((kind = ANY (ARRAY[''prep_tick''::text, ''answer''::text, ''room_ready''::text, ''checked_in''::text, ''checked_out''::text])))' then
    execute format('alter table public.staff_stay_marks drop constraint %I', v_name);
    execute format('alter table public.staff_stay_marks add constraint %I check (kind in (''prep_tick'', ''answer'', ''room_ready''))', v_name);
  elsif v_def is distinct from 'CHECK ((kind = ANY (ARRAY[''prep_tick''::text, ''answer''::text, ''room_ready''::text])))' then
    raise exception using errcode = '55000', message = 's140 rollback: staff_stay_marks.kind check is neither s140''s nor s137''s (' || coalesce(v_def, 'none') || ')';
  end if;
end $k$;
comment on table public.staff_stay_marks is 's137 (v7 Today marks): Prepare ticks, request answers, room ready. Written and read only through the staff_*_v1 functions. RLS on, no policy.';

-- staff_stay_marks_v1: the s137 body (20270114000000_s137_ready_checklist.sql), verbatim
create or replace function public.staff_stay_marks_v1(p_stay_key text, p_day date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; t jsonb; a jsonb; r jsonb;
begin
  select * into c from public.v7_staff_ctx();
  if c.role is null or c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry') or c.property_id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  select coalesce(jsonb_object_agg(m.item_key, true), '{}'::jsonb) into t from public.staff_stay_marks m
   where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'prep_tick';
  if c.role in ('owner', 'admin') then
    select coalesce(jsonb_object_agg(m.item_key, m.value), '{}'::jsonb) into a from public.staff_stay_marks m
     where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'answer';
  else a := '{}'::jsonb; end if;
  if p_day is not null then
    select jsonb_build_object('day', m.item_key, 'at', m.updated_at) into r from public.staff_stay_marks m
     where m.property_id = c.property_id and m.stay_key = p_day::text and m.kind = 'room_ready' and m.item_key = p_day::text;
  end if;
  return jsonb_build_object('ok', true, 'ticks', t, 'answers', a, 'room_ready', r);
end $$;
revoke all on function public.staff_stay_marks_v1(text, date) from public, anon, service_role;
grant execute on function public.staff_stay_marks_v1(text, date) to authenticated;
comment on function public.staff_stay_marks_v1(text, date) is 's137: every staff role (laundry included). {ok, ticks:{id:true}, answers (owner, admin), room_ready:{day, at}|null} or {ok:false, reason:not_authorized}.';

-- staff_guest_companions_v1: the s129 body (20261129000000_s129_staying_companions.sql), verbatim; restored before the column goes, since it is a SQL body
create or replace function public.staff_guest_companions_v1(p_guest_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select case when p_guest_id is not null
               and exists (select 1 from public.staff_access_profiles p
                            where p.user_id = auth.uid() and p.disabled_at is null)
    then jsonb_build_object('companions', coalesce((
           select jsonb_agg(jsonb_build_object('name', public.staff_redact_v1(c.name), 'has_photo', c.id_photo_path is not null)
                            order by c.created_at, c.id)
             from public.guest_companions c where c.guest_id = p_guest_id), '[]'::jsonb))
    else '{}'::jsonb end;
$$;

revoke all on function public.staff_guest_companions_v1(uuid) from public, anon, authenticated, service_role;

do $c$
begin
  if exists (select 1 from public.s140_release_objects where object = 'column:guest_companions.age_group') then
    alter table public.guest_companions drop column if exists age_group;
  end if;
end $c$;

drop table public.s140_release_objects;

do $v$
begin
  if to_regprocedure('public.staff_stay_checked_v1(text,text,boolean)') is not null then raise exception 's140 rollback: staff_stay_checked_v1 is still there'; end if;
  if to_regprocedure('public.set_companion_age_v1(uuid,text)') is not null then raise exception 's140 rollback: set_companion_age_v1 is still there'; end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'guest_companions' and column_name = 'age_group') then
    raise exception 's140 rollback: guest_companions.age_group is still there'; end if;
  if exists (select 1 from pg_constraint k where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c' and pg_get_constraintdef(k.oid) like '%checked_in%') then
    raise exception 's140 rollback: staff_stay_marks.kind still takes checked_in'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_stay_marks_v1(text,date)'::regprocedure) <> '61b1ebb5603e723786e42f8ba1425284' then
    raise exception 's140 rollback: staff_stay_marks_v1 is not the s137 body'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_guest_companions_v1(uuid)'::regprocedure) <> 'f1dac1d94870fb2575343b796fb94485' then
    raise exception 's140 rollback: staff_guest_companions_v1 is not the s129 body'; end if;
end $v$;
notify pgrst, 'reload schema';
commit;
