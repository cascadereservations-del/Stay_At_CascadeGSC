-- Rollback of 20270128000000_r5_staff_names.sql (r5_server_20270128, 1 of 5). Roll back 5, 4 and 3 first (they call r5_caller_role_v1).
-- Drops staff_names_v2, staff_display_name_v1 and r5_caller_role_v1. No data. The app falls back to staff_names_v1. One transaction.
begin;
do $r$
begin
  if to_regprocedure('public.staff_stay_people_v1(text)') is not null or to_regclass('public.laundry_handoffs') is not null then
    raise exception using errcode = '55000', message = 'r5 staff names rollback: roll back 20270128_r5_laundry_pay, 20270128_r5_reports and 20270128_r5_who_is_staying first';
  end if;
end $r$;
drop function if exists public.staff_names_v2();
drop function if exists public.staff_display_name_v1(uuid);
drop function if exists public.r5_caller_role_v1();
notify pgrst, 'reload schema';
commit;
