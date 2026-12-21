-- Rollback of 20270128000600_r5_supplies_role_data.sql (r5_server_20270128, 7 of 7). Run it first of the seven.
-- Puts 'laundry' back on exactly the rows r5_supplies_role_audit recorded, where the row still holds what the release wrote (a row changed since,
-- for example an account moved to another role, is left as it is), then drops the audit table. Rows that were 'supplies' before the release
-- (accounts made by the new staff-users) are not touched. Every check keeps both values, so the app works the whole time. One transaction.
begin;

do $r$
begin
  if to_regclass('public.r5_supplies_role_audit') is null then
    raise exception using errcode = '55000', message = 'r5 supplies role data rollback: r5_supplies_role_audit is missing, so the data step is not applied here (nothing to roll back)';
  end if;
end $r$;

update public.staff_access_profiles p set role = 'laundry'
  from public.r5_supplies_role_audit a where a.tbl = 'staff_access_profiles' and p.user_id::text = a.row_id and p.role = 'supplies';
update auth.users u set raw_app_meta_data = jsonb_set(u.raw_app_meta_data, '{role}', '"laundry"'::jsonb)
  from public.r5_supplies_role_audit a where a.tbl = 'auth.users' and u.id::text = a.row_id and u.raw_app_meta_data ->> 'role' = 'supplies';
update public.item_requests r set requester_role = 'laundry'
  from public.r5_supplies_role_audit a where a.tbl = 'item_requests' and r.id::text = a.row_id and r.requester_role = 'supplies';
update public.stay_prep_answers r set role = 'laundry'
  from public.r5_supplies_role_audit a where a.tbl = 'stay_prep_answers' and r.id::text = a.row_id and r.role = 'supplies';
update public.cassy_draft_log r set staff_role = 'laundry'
  from public.r5_supplies_role_audit a where a.tbl = 'cassy_draft_log' and r.id::text = a.row_id and r.staff_role = 'supplies';
update public.supply_reminders r set audience_roles = a.old_roles
  from public.r5_supplies_role_audit a where a.tbl = 'supply_reminders' and r.id::text = a.row_id and r.audience_roles = a.new_roles;

drop table public.r5_supplies_role_audit;
notify pgrst, 'reload schema';
commit;
