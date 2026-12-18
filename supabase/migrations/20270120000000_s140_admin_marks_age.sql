-- Session 140 (SQL, Staff app): release s140_admin_marks_age_20270120. Staff 3.8.0 admin revamp (Lloyd 2026-12-18 20:40 Manila: "proceed to build"; his words on the
-- mockup: "build, keep KPIs tab"). Plan: Cascade/admin-3.8.0/PLAN.md section 1 (v2 after the Fable pre-mortem).
-- NOT APPLIED. Rollback: supabase/rollbacks/20270120_s140_admin_marks_age.sql. pgTAP: supabase/tests/database/s140_admin_marks_age.sql.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Release order: after cleaning_alert_cron_sig (20270118000000) and entry_unlock (20270119000000); neither touches an object below.
--
-- WHAT IT ADDS
--   1. staff_stay_marks.kind check widened: 'prep_tick', 'answer', 'room_ready' plus 'checked_in', 'checked_out' (the unit card's "Guest in" and "Check-out" stops).
--      These two are keyed by the STAY, not the day: stay_key = the stay key (CS.V7_stayKey, or the arrival day for a stay without uid, as s137_stay_v1 reads it) and
--      item_key = the fixed sentinel 'stay'. The primary key (property_id, stay_key, kind, item_key) then holds at most one row per stay per kind, whatever night it is
--      and on back-to-back days. Why a sentinel and not the arrival day: item_key is not null (1..300 chars) so it must hold something, and a day would make a second row
--      if the stay's dates move; 'stay' never changes. value is always 'done'; updated_at / updated_by are the "at" / "by" the app shows.
--      The constraint keeps its name (staff_stay_marks_kind_check on a fresh s137 table; the adopted v7 draft table keeps whatever name it has).
--   2. staff  staff_stay_checked_v1(p_stay_key text, p_kind text, p_on boolean)   owner, admin (v7_staff_ctx, like staff_request_answer_v1).
--             p_kind 'checked_in' | 'checked_out'; p_on true sets it (a confirmed stay of the caller's property, s137_stay_v1), false removes it (the Undo toast; no stay
--             check, so a mark on a stay that was cancelled since can still be taken off). Setting an existing mark keeps its first at/by.
--             {ok:true, kind, on:true, at, by} | {ok:true, kind, on:false, at:null, by:null} | {ok:false, reason: not_authorized | bad_kind | invalid_input | unknown_stay}.
--             by is the auth user id (uuid) of the person who set it; the app names them from the registered accounts (S7_who), never a typed name.
--   3. REPLACED staff_stay_marks_v1(text, date): the s137 body plus one key, checked: {"in": {at, by} | null, "out": {at, by} | null} for p_stay_key. Every role that
--             reads the marks gets it (finance reads the unit card). Every other key is unchanged. md5 guarded.
--   4. guest_companions.age_group text null, check age_group in ('adult', 'child') (constraint guest_companions_age_group_check). Existing rows stay null.
--   5. staff  set_companion_age_v1(p_companion_id uuid, p_age_group text)   owner, admin (s137_role_v1 and manage_operations on the companion's house, as
--             save_guest_companion_v1). null clears it. Locks the row, bumps version, writes guest_companion_history (before/after, reason 's140: age group'), like
--             save_guest_companion_v1. The same value again writes nothing.
--             {ok:true, id, version, updatedAt, age_group, changed} | {ok:false, reason: not_authorized | bad_age_group | not_found}.
--   6. REPLACED staff_guest_companions_v1(uuid) (the s129 body, the companions on Today through staff_home_v1, which is NOT touched): each companion object gains
--             age_group ('adult' | 'child' | null) for an owner or admin session only; every other role gets exactly the s129 object {name, has_photo}. md5 guarded.
--             list_guest_companions_v1 returns the table row, so it carries the column with no change.
--   marker    table s140_release_objects: what this release made. On a first run the guard REFUSES if any of it already exists; the rollback drops exactly those.
--   ends with notify pgrst, 'reload schema'.
--
-- md5 guards (md5 of prosrc with carriage returns removed, as s137 and s139):
--   staff_stay_marks_v1(text,date)      s137 61b1ebb5603e723786e42f8ba1425284 -> s140 6972482dddad3eb6e212cce9446a1cba
--   staff_guest_companions_v1(uuid)     s129 f1dac1d94870fb2575343b796fb94485 -> s140 d77dc168c6e295dd4e8ecde27f3350b0
--   (the old values are the bodies in 20270114000000_s137_ready_checklist.sql and 20261129000000_s129_staying_companions.sql, the last migrations that set them on main
--    cc657b97; read the live ones before release: select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = '<signature>'::regprocedure;)

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record; v_found text; v_n int; v_def text;
begin
  for r in select * from (values ('public.staff_stay_marks'), ('public.guest_companions'), ('public.guest_companion_history'), ('public.staff_access_profiles'),
                                  ('public.s137_release_objects'), ('public.s139_release_objects')) t(rel) loop
    if to_regclass(r.rel) is null then raise exception using errcode = '55000', message = 's140: ' || r.rel || ' is missing: apply the earlier releases (s137, s139) first'; end if;
  end loop;
  for r in select * from (values ('public.v7_staff_ctx()'), ('public.s137_role_v1()'), ('public.s137_stay_v1(uuid,text)'), ('public.current_staff_authorized(text,uuid)'),
                                  ('public.staff_redact_v1(text)'), ('public.staff_stay_marks_v1(text,date)'), ('public.staff_guest_companions_v1(uuid)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 's140: ' || r.sig || ' is missing: apply the earlier releases first'; end if;
  end loop;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_stay_marks_v1(text,date)'::regprocedure)
       not in ('61b1ebb5603e723786e42f8ba1425284', '6972482dddad3eb6e212cce9446a1cba') then
    raise exception using errcode = '55000', message = 's140: public.staff_stay_marks_v1 is not the s137 body this release was cut from: re-cut section 3 from the live body';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_guest_companions_v1(uuid)'::regprocedure)
       not in ('f1dac1d94870fb2575343b796fb94485', 'd77dc168c6e295dd4e8ecde27f3350b0') then
    raise exception using errcode = '55000', message = 's140: public.staff_guest_companions_v1 is not the s129 body this release was cut from: re-cut section 6 from the live body';
  end if;
  -- the kind check: exactly one check constraint on staff_stay_marks.kind, and it is the s137 one (or this release's on a re-run)
  select count(*), min(pg_get_constraintdef(k.oid)) into v_n, v_def from pg_constraint k
   where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c'
     and k.conkey = array[(select a.attnum from pg_attribute a where a.attrelid = 'public.staff_stay_marks'::regclass and a.attname = 'kind')]::int2[];
  if v_n <> 1 or v_def not in ('CHECK ((kind = ANY (ARRAY[''prep_tick''::text, ''answer''::text, ''room_ready''::text])))',
                               'CHECK ((kind = ANY (ARRAY[''prep_tick''::text, ''answer''::text, ''room_ready''::text, ''checked_in''::text, ''checked_out''::text])))') then
    raise exception using errcode = '55000', message = 's140: staff_stay_marks.kind has ' || v_n || ' check constraint(s), not the s137 one (' || coalesce(v_def, 'none') || ')';
  end if;
  if to_regclass('public.s140_release_objects') is null then
    select string_agg(x, ', ' order by x) into v_found from (
      select distinct 'function ' || p.proname as x from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.proname in ('staff_stay_checked_v1', 'set_companion_age_v1')
      union all
      select 'column guest_companions.age_group' from information_schema.columns where table_schema = 'public' and table_name = 'guest_companions' and column_name = 'age_group'
      union all
      select 'rows of kind checked_in / checked_out' where exists (select 1 from public.staff_stay_marks m where m.kind in ('checked_in', 'checked_out'))) z;
    if v_found is not null then
      raise exception using errcode = '55000', message = 's140: these exist already and were not made by s140 (no s140_release_objects marker): ' || v_found
        || '. The s140 rollback would drop them, so this release refuses: compare them with s140 and remove or rename them first';
    end if;
  end if;
end $g$;

-- 0b. the marker: what s140 made, so the rollback drops exactly that. RLS on, no policy, no API grant. ------------------------------------------------------------------------------
create table if not exists public.s140_release_objects (
  object     text primary key check (object ~ '^(function|column|constraint):[a-z0-9_.]{1,80}$'),
  created_at timestamptz not null default now()
);
alter table public.s140_release_objects enable row level security;
revoke all on public.s140_release_objects from public, anon, authenticated, service_role;
comment on table public.s140_release_objects is 's140: the objects release s140_admin_marks_age_20270120 created. The rollback drops exactly these, then this table.';
insert into public.s140_release_objects(object) values ('function:staff_stay_checked_v1'), ('function:set_companion_age_v1'), ('column:guest_companions.age_group'),
  ('constraint:staff_stay_marks.kind_check_widened') on conflict (object) do nothing;

-- 1. staff_stay_marks.kind takes checked_in and checked_out (same constraint name; a re-run finds the widened check and leaves it) --------------------------------------------
do $k$
declare v_name text; v_def text;
begin
  select k.conname, pg_get_constraintdef(k.oid) into v_name, v_def from pg_constraint k
   where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c'
     and k.conkey = array[(select a.attnum from pg_attribute a where a.attrelid = 'public.staff_stay_marks'::regclass and a.attname = 'kind')]::int2[];
  if v_def = 'CHECK ((kind = ANY (ARRAY[''prep_tick''::text, ''answer''::text, ''room_ready''::text])))' then
    execute format('alter table public.staff_stay_marks drop constraint %I', v_name);
    execute format('alter table public.staff_stay_marks add constraint %I check (kind in (''prep_tick'', ''answer'', ''room_ready'', ''checked_in'', ''checked_out''))', v_name);
  end if;
end $k$;
comment on table public.staff_stay_marks is 's137 (v7 Today marks): Prepare ticks, request answers, room ready. s140: checked_in / checked_out, one row per stay (item_key ''stay''). Written and read only through the staff_*_v1 functions. RLS on, no policy.';

-- 2. the unit card's Guest in / Check-out, set by hand (owner, admin) ---------------------------------------------------------------------------------------------------------------
create or replace function public.staff_stay_checked_v1(p_stay_key text, p_kind text, p_on boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; v_st record; v_at timestamptz; v_by uuid;
begin
  select * into c from public.v7_staff_ctx();
  if c.role is null or c.role not in ('owner', 'admin') or c.property_id is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_kind is null or p_kind not in ('checked_in', 'checked_out') then return jsonb_build_object('ok', false, 'reason', 'bad_kind'); end if;
  if p_stay_key is null or p_stay_key !~ '^[0-9A-Za-z_-]{1,80}$' or p_on is null then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  if not p_on then
    delete from public.staff_stay_marks m where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = p_kind;
    return jsonb_build_object('ok', true, 'kind', p_kind, 'on', false, 'at', null, 'by', null);
  end if;
  select * into v_st from public.s137_stay_v1(c.property_id, p_stay_key);
  if v_st.uid is null then return jsonb_build_object('ok', false, 'reason', 'unknown_stay'); end if;
  insert into public.staff_stay_marks (property_id, stay_key, kind, item_key, value, updated_by) values (c.property_id, p_stay_key, p_kind, 'stay', 'done', auth.uid())
    on conflict (property_id, stay_key, kind, item_key) do nothing;
  select m.updated_at, m.updated_by into v_at, v_by from public.staff_stay_marks m
   where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = p_kind and m.item_key = 'stay';
  return jsonb_build_object('ok', true, 'kind', p_kind, 'on', true, 'at', v_at, 'by', v_by);
end $$;
comment on function public.staff_stay_checked_v1(text, text, boolean) is 's140: owner, admin. Guest in (checked_in) or Check-out (checked_out) for a stay of the caller''s house, set by hand (true) or undone (false). One row per stay per kind. {ok, kind, on, at, by} or {ok:false, reason}.';

-- 3. staff_stay_marks_v1: the s137 body plus the key checked (md5 guarded above and in the forward check) ------------------------------------------------------------------------
create or replace function public.staff_stay_marks_v1(p_stay_key text, p_day date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; t jsonb; a jsonb; r jsonb; k jsonb;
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
  -- s140: Guest in / Check-out for this stay (one row per stay per kind, item_key 'stay'), or null
  k := jsonb_build_object(
    'in', (select jsonb_build_object('at', m.updated_at, 'by', m.updated_by) from public.staff_stay_marks m
            where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'checked_in' and m.item_key = 'stay'),
    'out', (select jsonb_build_object('at', m.updated_at, 'by', m.updated_by) from public.staff_stay_marks m
             where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'checked_out' and m.item_key = 'stay'));
  return jsonb_build_object('ok', true, 'ticks', t, 'answers', a, 'room_ready', r, 'checked', k);
end $$;
comment on function public.staff_stay_marks_v1(text, date) is 's137: every staff role (laundry included). {ok, ticks:{id:true}, answers (owner, admin), room_ready:{day, at}|null} or {ok:false, reason:not_authorized}. s140: checked:{in:{at,by}|null, out:{at,by}|null} for the stay.';

-- 4. guest_companions.age_group ---------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.guest_companions add column if not exists age_group text null constraint guest_companions_age_group_check check (age_group in ('adult', 'child'));
comment on column public.guest_companions.age_group is 's140: adult | child | null (not told). Set by an owner or admin through set_companion_age_v1; shown on Today to owner and admin only.';

-- 5. set a companion's age group (owner, admin), audited like save_guest_companion_v1 -----------------------------------------------------------------------------------------------
create or replace function public.set_companion_age_v1(p_companion_id uuid, p_age_group text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_prop uuid; v_before jsonb; v_row public.guest_companions%rowtype;
begin
  if auth.uid() is null or coalesce(public.s137_role_v1(), '') not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_age_group is not null and p_age_group not in ('adult', 'child') then return jsonb_build_object('ok', false, 'reason', 'bad_age_group'); end if;
  if p_companion_id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  select c.* into v_row from public.guest_companions c where c.id = p_companion_id;
  if v_row.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  select g.property_id into v_prop from public.guests g where g.id = v_row.guest_id;
  if v_prop is null or not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  select c.* into v_row from public.guest_companions c where c.id = p_companion_id for update;
  if v_row.age_group is not distinct from p_age_group then
    return jsonb_build_object('ok', true, 'id', v_row.id, 'version', v_row.version, 'updatedAt', v_row.updated_at, 'age_group', v_row.age_group, 'changed', false);
  end if;
  v_before := to_jsonb(v_row);
  update public.guest_companions set age_group = p_age_group, updated_by = auth.uid(), updated_at = now(), version = version + 1
   where id = v_row.id returning * into v_row;
  insert into public.guest_companion_history(companion_id, guest_id, changed_by, before_state, after_state, reason)
  values (v_row.id, v_row.guest_id, auth.uid(), v_before, to_jsonb(v_row), 's140: age group');
  return jsonb_build_object('ok', true, 'id', v_row.id, 'version', v_row.version, 'updatedAt', v_row.updated_at, 'age_group', v_row.age_group, 'changed', true);
end $$;
comment on function public.set_companion_age_v1(uuid, text) is 's140: owner, admin (manage_operations on the companion''s house). adult | child | null (clear). Bumps version and writes guest_companion_history like save_guest_companion_v1. {ok, id, version, updatedAt, age_group, changed} or {ok:false, reason}.';

-- 6. staff_guest_companions_v1: the s129 body plus age_group for owner and admin sessions only (md5 guarded above and in the forward check) ----------------------------------------
create or replace function public.staff_guest_companions_v1(p_guest_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select case when p_guest_id is not null
               and exists (select 1 from public.staff_access_profiles p
                            where p.user_id = auth.uid() and p.disabled_at is null)
    then jsonb_build_object('companions', coalesce((
           select jsonb_agg(jsonb_build_object('name', public.staff_redact_v1(c.name), 'has_photo', c.id_photo_path is not null)
                            || case when exists (select 1 from public.staff_access_profiles p
                                                  where p.user_id = auth.uid() and p.disabled_at is null and p.role in ('owner', 'admin'))
                                    then jsonb_build_object('age_group', c.age_group) else '{}'::jsonb end
                            order by c.created_at, c.id)
             from public.guest_companions c where c.guest_id = p_guest_id), '[]'::jsonb))
    else '{}'::jsonb end;
$$;

-- 7. grants (ML-21: restated, rehearsal restores are --no-acl) --------------------------------------------------------------------------------------------------------------------
revoke all on function public.staff_stay_checked_v1(text, text, boolean) from public, anon, service_role;
grant execute on function public.staff_stay_checked_v1(text, text, boolean) to authenticated;
revoke all on function public.set_companion_age_v1(uuid, text) from public, anon, service_role;
grant execute on function public.set_companion_age_v1(uuid, text) to authenticated;
revoke all on function public.staff_stay_marks_v1(text, date) from public, anon, service_role;
grant execute on function public.staff_stay_marks_v1(text, date) to authenticated;
-- internal helper, staff_home_v1 (its owner) is the only caller; no API role (as s129)
revoke all on function public.staff_guest_companions_v1(uuid) from public, anon, authenticated, service_role;

-- forward check -------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $f$
declare r record;
begin
  if not (select relrowsecurity from pg_class where oid = 'public.s140_release_objects'::regclass)
     or has_table_privilege('anon', 'public.s140_release_objects', 'select') or has_table_privilege('authenticated', 'public.s140_release_objects', 'select') then
    raise exception 's140: the marker table is reachable or has RLS off'; end if;
  for r in select * from (values ('public.staff_stay_checked_v1(text,text,boolean)'), ('public.set_companion_age_v1(uuid,text)'), ('public.staff_stay_marks_v1(text,date)')) t(sig) loop
    if not has_function_privilege('authenticated', r.sig, 'execute') or has_function_privilege('anon', r.sig, 'execute') or has_function_privilege('service_role', r.sig, 'execute') then
      raise exception 's140: % grants are wrong', r.sig; end if;
    if not (select p.prosecdef and coalesce(p.proconfig @> array['search_path=""'], false) from pg_proc p where p.oid = r.sig::regprocedure) then
      raise exception 's140: % is not security definer with search_path ''''', r.sig; end if;
  end loop;
  if has_function_privilege('anon', 'public.staff_guest_companions_v1(uuid)', 'execute') or has_function_privilege('authenticated', 'public.staff_guest_companions_v1(uuid)', 'execute')
     or has_function_privilege('service_role', 'public.staff_guest_companions_v1(uuid)', 'execute') then
    raise exception 's140: staff_guest_companions_v1 is reachable by a client role'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_stay_marks_v1(text,date)'::regprocedure) <> '6972482dddad3eb6e212cce9446a1cba'
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_guest_companions_v1(uuid)'::regprocedure) <> 'd77dc168c6e295dd4e8ecde27f3350b0' then
    raise exception 's140: a replaced body is not this release''s body'; end if;
  if not exists (select 1 from pg_constraint k where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c' and pg_get_constraintdef(k.oid) like '%checked_out%') then
    raise exception 's140: staff_stay_marks.kind does not take checked_out'; end if;
  if not exists (select 1 from pg_constraint k where k.conrelid = 'public.guest_companions'::regclass and k.conname = 'guest_companions_age_group_check') then
    raise exception 's140: guest_companions.age_group has no check'; end if;
end $f$;

-- PostgREST: pick up the new functions now, not at the next cache reload (delivered when the apply transaction commits).
notify pgrst, 'reload schema';
