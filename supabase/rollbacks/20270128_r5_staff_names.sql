-- Rollback of 20270128000000_r5_staff_names.sql (r5_server_20270128, 1 of 7). Roll back 7, 6, 5, 4 and 3 first (they call r5_caller_role_v1).
-- Drops staff_names_v2, staff_display_name_v1, r5_role_label_v1, r5_role_norm_v1, r5_is_supplies_role and r5_caller_role_v1, and puts staff_signin_list_v2 back to the s89 body (no hire_date;
-- the app then reads no hire date and the checklist skips the tenure fast path). No data. The app falls back to staff_names_v1. One transaction.
begin;
do $r$
begin
  if to_regprocedure('public.staff_stay_people_v1(text)') is not null or to_regclass('public.supplies_handoffs') is not null
     or to_regclass('public.r5_supplies_role_audit') is not null then
    raise exception using errcode = '55000', message = 'r5 staff names rollback: roll back 20270128_r5_supplies_role_data, 20270128_r5_supplies_role, 20270128_r5_laundry_pay, 20270128_r5_reports and 20270128_r5_who_is_staying first';
  end if;
end $r$;
-- staff_signin_list_v2 back to the s89 body (20261022000000): four columns, no hire_date
drop function if exists public.staff_signin_list_v2();
create function public.staff_signin_list_v2()
returns table (label text, handle text, kind text, team text)
language sql stable security definer set search_path to '' as $$
  select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''),
                  nullif(btrim(u.raw_user_meta_data ->> 'display_name'), ''),
                  initcap(replace(split_part(u.email, '@', 1), '.', ' '))) as label,
         lower(u.email) as handle,
         case when u.raw_app_meta_data ->> 'signin_kind' = 'pin' or lower(u.email) like '%@staff.cascade.invalid' then 'pin' else 'password' end as kind,
         case when p.role in ('owner', 'admin', 'finance') then 'admin' else 'staff' end as team
    from public.staff_access_profiles p
    join auth.users u on u.id = p.user_id
   where p.disabled_at is null
     and u.deleted_at is null
     and (u.banned_until is null or u.banned_until <= now())
     and u.email is not null and u.email <> ''
   order by 1, 2;
$$;

revoke all on function public.staff_signin_list_v2() from public;
grant execute on function public.staff_signin_list_v2() to anon, authenticated;

comment on function public.staff_signin_list_v2() is
  'S88/S89: names for the Cascade Staff sign-in screen, grouped. (label, handle, kind pin|password, team staff|admin). kind is pin when app_metadata.signin_kind = pin or the e-mail is a staff-domain login. Active staff only. No roles, no ids.';

drop function if exists public.staff_names_v2();
drop function if exists public.staff_display_name_v1(uuid);
drop function if exists public.r5_role_label_v1(text);
drop function if exists public.r5_role_norm_v1(text);
drop function if exists public.r5_is_supplies_role(text);
drop function if exists public.r5_caller_role_v1();
notify pgrst, 'reload schema';
commit;
