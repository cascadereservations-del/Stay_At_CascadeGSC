-- r5_server_20270128 (1 of 5): names of the registered staff accounts for the Cascade Staff app 3.9.0 (round 5, owner approval 2026-12-20:
-- "laundry, staff, admin etc should be automatically updated based on who is registered"). Every person label in the app comes from here,
-- never from a name typed in the code.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS (functions only; no table, column or row changes)
--   r5_caller_role_v1()            internal: the caller's role when the account is active and the session is current, else null. No grant.
--   r5_role_label_v1(text)         internal: the role word shown for an account with no display name ('Cleaner', 'Laundry', ... else 'Staff').
--   staff_display_name_v1(uuid)    the display name of a staff account: app_metadata display_name, user_metadata display_name, else the role
--                                  word (review fix 2026-12-20: never a piece of the e-mail address).
--                                  service_role only (notify-cleaner-payment writes the requester's name with it).
--   staff_names_v2()               any signed-in staff role. {ok, people:[{user_id, role, display_name}], by_role:{owner, admin, finance,
--                                  inspector, cleaner, laundry, maintenance: [display names]}}. Active accounts only (not disabled, not
--                                  deleted, not banned), the owners plus everyone who shares a house with the caller. Display names only:
--                                  no e-mail, no phone. staff_names_v1 (live only, not in this repo) is not touched.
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

-- review fix: an account with no display name shows its role word ('Cleaner', 'Laundry', ... else 'Staff'), never a piece of its e-mail address
create or replace function public.r5_role_label_v1(p_role text)
returns text language sql immutable security definer set search_path = '' as $$
  select case p_role when 'owner' then 'Owner' when 'admin' then 'Admin' when 'finance' then 'Finance' when 'inspector' then 'Inspector'
                     when 'cleaner' then 'Cleaner' when 'laundry' then 'Laundry' when 'maintenance' then 'Maintenance' else 'Staff' end;
$$;
revoke all on function public.r5_role_label_v1(text) from public, anon, authenticated, service_role;
comment on function public.r5_role_label_v1(text) is 'r5 (internal): the label shown for a staff account that has no display name: its role word, else Staff. Never the e-mail.';

create or replace function public.staff_display_name_v1(p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), ''),
                  public.r5_role_label_v1(p.role))
    from auth.users u join public.staff_access_profiles p on p.user_id = u.id
   where u.id = p_user_id;
$$;
revoke all on function public.staff_display_name_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_display_name_v1(uuid) to service_role;
comment on function public.staff_display_name_v1(uuid) is 'r5: the display name of a staff account (same label rule as task_assignees_v1). null for a user with no staff profile. service_role only.';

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
    select p.user_id, p.role,
           coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), ''),
                    public.r5_role_label_v1(p.role)) as display_name,
           array_position(array['owner', 'admin', 'finance', 'inspector', 'cleaner', 'laundry', 'maintenance'], p.role) as rk
      from public.staff_access_profiles p join auth.users u on u.id = p.user_id
     where p.disabled_at is null and u.deleted_at is null and (u.banned_until is null or u.banned_until <= now())
       and (p.role = 'owner' or v_role = 'owner'
            or exists (select 1 from public.staff_property_access a join mine m on m.property_id = a.property_id where a.user_id = p.user_id)))
  select coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'role', x.role, 'display_name', x.display_name) order by x.rk, x.display_name, x.user_id), '[]'::jsonb),
         '{"owner":[],"admin":[],"finance":[],"inspector":[],"cleaner":[],"laundry":[],"maintenance":[]}'::jsonb
           || coalesce((select jsonb_object_agg(g.role, g.names) from (select y.role, jsonb_agg(y.display_name order by y.display_name, y.user_id) names from ppl y group by y.role) g), '{}'::jsonb)
    into v_people, v_by
    from ppl x;
  return jsonb_build_object('ok', true, 'people', v_people, 'by_role', v_by);
end $$;
revoke all on function public.staff_names_v2() from public, anon, service_role;
grant execute on function public.staff_names_v2() to authenticated;
comment on function public.staff_names_v2() is 'r5: the registered staff accounts the caller works with (owners + everyone sharing a house): people [{user_id, role, display_name}] and by_role {role: [names]} (all seven role keys always present). Any active staff role. Display names only.';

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
