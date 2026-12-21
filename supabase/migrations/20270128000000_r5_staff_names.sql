-- r5_server_20270128 (1 of 7): names of the registered staff accounts for the Cascade Staff app 3.9.0 (round 5, owner approval 2026-12-20:
-- "laundry, staff, admin etc should be automatically updated based on who is registered"). Every person label in the app comes from here,
-- never from a name typed in the code.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS (functions only; no table, column or row changes)
--   r5_caller_role_v1()            internal: the caller's role when the account is active and the session is current, else null. No grant.
--   r5_is_supplies_role(text)      internal: true for 'supplies' and its old value 'laundry' (owner 2026-12-21: "rename laundry (word and
--                                  function) to supplies"; both values are the same role until a later cleanup). No grant.
--   r5_role_norm_v1(text)          internal: 'laundry' -> 'supplies', any other role unchanged. No grant.
--   r5_role_label_v1(text)         internal: the role word ('Cleaner', 'Supplies', ... else 'Staff'). Never used as a person's name.
--   staff_display_name_v1(uuid)    the registered display name of a staff account: app_metadata display_name, else user_metadata
--                                  display_name, else null (2026-12-21: never a role word, never a piece of the e-mail address).
--                                  service_role only (notify-cleaner-payment writes the requester's name with it).
--   staff_names_v2()               any signed-in staff role. {ok, people:[{user_id, role, display_name, needs_name}], by_role:{owner, admin,
--                                  finance, inspector, cleaner, supplies, laundry, maintenance: [display names]}}. role is normalised
--                                  ('laundry' -> 'supplies'); by_role.laundry is the same list as by_role.supplies during the transition.
--                                  An account with no registered name: display_name null, needs_name true, and it is left out of by_role
--                                  (the app shows "Supplies team" / "Cleaning team" then and offers the owner/admin "Add a name").
--                                  Active accounts only (not disabled, not deleted, not banned), the owners plus everyone who shares a
--                                  house with the caller. Display names only: no e-mail, no phone. staff_names_v1 is not touched.
--   staff_signin_list_v2()         review fix 2026-12-20: one more column, hire_date (date), for the checklist's tenure fast path. Same label, handle,
--                                  kind, team, filters, order and grants as s89 (20261022000000). hire_date = staff_details.start_date of the account,
--                                  else employees.hire_date of the one active employee whose nickname or first name is the account's label; null
--                                  when none or more than one match. Only a signed-in active staff caller gets it: anon (the sign-in screen) gets null.
--                                  The return type changes, so the function is dropped and created again (PostgREST rows gain one key).
-- Rollback: supabase/rollbacks/20270128_r5_staff_names.sql

create or replace function public.r5_caller_role_v1()
returns text language sql stable security definer set search_path = '' as $$
  select p.role
    from public.staff_access_profiles p
   where p.user_id = auth.uid()
     and p.disabled_at is null
     and (p.sessions_revoked_after is null or to_timestamp(coalesce((auth.jwt() ->> 'iat')::bigint, 0)) > p.sessions_revoked_after);
$$;
revoke all on function public.r5_caller_role_v1() from public, anon, authenticated, service_role;
comment on function public.r5_caller_role_v1() is 'r5 (internal): the signed-in caller''s staff role when the account is active and the session was not revoked, else null. No grant to any API role.';

-- supplies rename 2026-12-21: 'supplies' is the role, 'laundry' its old value; both are the same role until a later cleanup
create or replace function public.r5_is_supplies_role(p_role text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(p_role in ('supplies', 'laundry'), false);
$$;
revoke all on function public.r5_is_supplies_role(text) from public, anon, authenticated, service_role;
comment on function public.r5_is_supplies_role(text) is 'r5 (internal): true for the supplies role, under its value supplies or its old value laundry.';

create or replace function public.r5_role_norm_v1(p_role text)
returns text language sql immutable set search_path = '' as $$
  select case when p_role = 'laundry' then 'supplies' else p_role end;
$$;
revoke all on function public.r5_role_norm_v1(text) from public, anon, authenticated, service_role;
comment on function public.r5_role_norm_v1(text) is 'r5 (internal): a staff role with the old value laundry written as supplies; any other role unchanged.';

-- the role word ('Supplies' for supplies and laundry). Only for roles and teams, never as a person's name.
create or replace function public.r5_role_label_v1(p_role text)
returns text language sql immutable security definer set search_path = '' as $$
  select case p_role when 'owner' then 'Owner' when 'admin' then 'Admin' when 'finance' then 'Finance' when 'inspector' then 'Inspector'
                     when 'cleaner' then 'Cleaner' when 'supplies' then 'Supplies' when 'laundry' then 'Supplies' when 'maintenance' then 'Maintenance' else 'Staff' end;
$$;
revoke all on function public.r5_role_label_v1(text) from public, anon, authenticated, service_role;
comment on function public.r5_role_label_v1(text) is 'r5 (internal): the role word (Supplies for supplies and its old value laundry), else Staff. For roles and teams only, never a person''s name.';

-- 2026-12-21: the registered name only. No name -> null (never the role word, never the e-mail)
create or replace function public.staff_display_name_v1(p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), ''))
    from auth.users u join public.staff_access_profiles p on p.user_id = u.id
   where u.id = p_user_id;
$$;
revoke all on function public.staff_display_name_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_display_name_v1(uuid) to service_role;
comment on function public.staff_display_name_v1(uuid) is 'r5: the registered display name of a staff account (app_metadata, else user_metadata display_name). null when the account has no name or no staff profile: never a role word or a piece of the e-mail. service_role only.';

create or replace function public.staff_names_v2()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.r5_caller_role_v1();
  v_people jsonb; v_by jsonb;
begin
  if v_uid is null or v_role is null then raise exception 'forbidden' using errcode = '42501'; end if;
  with mine as (select a.property_id from public.staff_access_profiles p0 join public.staff_property_access a on a.user_id = p0.user_id where p0.user_id = v_uid),
  ppl as (
    select p.user_id, public.r5_role_norm_v1(p.role) as role,
           coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), '')) as display_name,
           array_position(array['owner', 'admin', 'finance', 'inspector', 'cleaner', 'supplies', 'maintenance'], public.r5_role_norm_v1(p.role)) as rk
      from public.staff_access_profiles p join auth.users u on u.id = p.user_id
     where p.disabled_at is null and u.deleted_at is null and (u.banned_until is null or u.banned_until <= now())
       and (p.role = 'owner' or v_role = 'owner'
            or exists (select 1 from public.staff_property_access a join mine m on m.property_id = a.property_id where a.user_id = p.user_id)))
  select coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'role', x.role, 'display_name', x.display_name, 'needs_name', x.display_name is null)
                            order by x.rk, x.display_name nulls last, x.user_id), '[]'::jsonb),
         '{"owner":[],"admin":[],"finance":[],"inspector":[],"cleaner":[],"supplies":[],"maintenance":[]}'::jsonb
           || coalesce((select jsonb_object_agg(g.role, g.names) from (select y.role, jsonb_agg(y.display_name order by y.display_name, y.user_id) names
                                                                        from ppl y where y.display_name is not null group by y.role) g), '{}'::jsonb)
    into v_people, v_by
    from ppl x;
  return jsonb_build_object('ok', true, 'people', v_people, 'by_role', v_by || jsonb_build_object('laundry', v_by -> 'supplies'));
end $$;
revoke all on function public.staff_names_v2() from public, anon, service_role;
grant execute on function public.staff_names_v2() to authenticated;
comment on function public.staff_names_v2() is 'r5: the registered staff accounts the caller works with (owners + everyone sharing a house): people [{user_id, role, display_name, needs_name}] (role laundry is written supplies; no registered name: display_name null, needs_name true) and by_role {role: [registered names]} with the keys owner, admin, finance, inspector, cleaner, supplies, maintenance always present and laundry = supplies during the transition. Any active staff role. Display names only, never a role word.';

-- review fix 2026-12-20: staff_signin_list_v2 carries hire_date (guard: the s89 body, or this release's on a re-run) -----------------------------------
do $g$
declare v text := (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_signin_list_v2()'));
begin
  if v is null or (v <> '903c4e6b40fa2d24aa42f0fb14789797' and pg_get_function_result('public.staff_signin_list_v2()'::regprocedure) <> 'TABLE(label text, handle text, kind text, team text, hire_date date)') then
    raise exception 'r5 staff names: staff_signin_list_v2 is not the s89 body (md5 %): re-cut it from the live body', coalesce(v, 'missing') using errcode = '55000';
  end if;
end $g$;

drop function if exists public.staff_signin_list_v2();
create function public.staff_signin_list_v2()
returns table (label text, handle text, kind text, team text, hire_date date)
language sql stable security definer set search_path to '' as $$
  with me as (select public.r5_caller_role_v1() is not null as staff),
  l as (
    select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''),
                    nullif(btrim(u.raw_user_meta_data ->> 'display_name'), ''),
                    initcap(replace(split_part(u.email, '@', 1), '.', ' '))) as label,
           lower(u.email) as handle,
           case when u.raw_app_meta_data ->> 'signin_kind' = 'pin' or lower(u.email) like '%@staff.cascade.invalid' then 'pin' else 'password' end as kind,
           case when p.role in ('owner', 'admin', 'finance') then 'admin' else 'staff' end as team,
           p.user_id
      from public.staff_access_profiles p
      join auth.users u on u.id = p.user_id
     where p.disabled_at is null
       and u.deleted_at is null
       and (u.banned_until is null or u.banned_until <= now())
       and u.email is not null and u.email <> '')
  select l.label, l.handle, l.kind, l.team,
         case when me.staff then coalesce(
           (select d.start_date from public.staff_details d where d.user_id = l.user_id),
           (select min(e.hire_date) from public.employees e
             where e.is_active and e.hire_date is not null
               and (lower(btrim(e.nickname)) = lower(btrim(l.label)) or lower(split_part(btrim(e.full_name), ' ', 1)) = lower(btrim(l.label)))
            having count(*) = 1)) end as hire_date
    from l cross join me
   order by 1, 2;
$$;

revoke all on function public.staff_signin_list_v2() from public;
grant execute on function public.staff_signin_list_v2() to anon, authenticated;

comment on function public.staff_signin_list_v2() is
  'S88/S89/r5: names for the Cascade Staff sign-in screen, grouped. (label, handle, kind pin|password, team staff|admin, hire_date). kind is pin when app_metadata.signin_kind = pin or the e-mail is a staff-domain login. hire_date (staff_details.start_date, else the one matching active employees row) only for a signed-in staff caller, null for anon. Active staff only. No roles, no ids.';
