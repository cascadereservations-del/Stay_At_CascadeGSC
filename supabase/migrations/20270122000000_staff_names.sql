-- Release staff_names_20270122 (Staff 3.8.1): the registered display names of the house's cleaner, laundry, admin and owner accounts, for every signed-in staff role.
-- Why: Lloyd 2026-12-19 01:38 Manila: "already instructed not to hard code laundry but instead use a variable that shows registered name, at this point laundry = mama saning...
-- why its still laundry". The Staff app read names with task_assignees_v1, which is owner/admin only (manage_operations), so the cleaner's and laundry's screens got no
-- names and showed the role word ("Tell laundry what's short"). This read gives them the names, and nothing else.
-- NOT APPLIED. Rollback: supabase/rollbacks/20270122_staff_names.sql. pgTAP: supabase/tests/database/staff_names.sql.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS (one function, nothing replaced, no row written)
--   public.staff_names_v1(p_property_id uuid) -> {ok: true, staff: [{role, label}]}
--     * caller: any active staff member of the house with read_operations (owner, admin, finance, inspector, cleaner, laundry, maintenance); anon and outsiders are refused.
--     * rows: active accounts (profile not disabled, auth user not deleted) of role owner, admin, cleaner or laundry that belong to the house (owner: always, as task_assignees_v1).
--     * label: the account's display_name (app metadata first, then user metadata). An account with no display_name is left out: no email, no user id, no phone, no
--       other field ever leaves this function, so the narrowest thing a cleaner learns is the first name already printed on the admin's screens.
--   task_assignees_v1 is not touched (the admin's assignee list keeps user ids and its email fallback).

do $g$
begin
  if to_regprocedure('public.staff_names_v1(uuid)') is not null then
    raise exception using errcode = '55000', message = 'staff_names: public.staff_names_v1(uuid) exists already: compare it by hand before applying';
  end if;
  if to_regprocedure('public.admin_require(text,uuid)') is null then
    raise exception using errcode = '55000', message = 'staff_names: public.admin_require(text,uuid) is missing';
  end if;
end $g$;

create function public.staff_names_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.admin_require('read_operations', p_property_id);
  return jsonb_build_object('ok', true, 'staff', (
    select coalesce(jsonb_agg(jsonb_build_object('role', x.role, 'label', x.label) order by x.role, x.label), '[]'::jsonb)
      from (select p.role,
                   coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), '')) as label
              from public.staff_access_profiles p join auth.users u on u.id = p.user_id
             where p.disabled_at is null and u.deleted_at is null
               and p.role in ('owner', 'admin', 'cleaner', 'laundry')
               and (p.role = 'owner' or exists (select 1 from public.staff_property_access a where a.user_id = p.user_id and a.property_id = p_property_id))) x
     where x.label is not null));
end $$;

revoke all on function public.staff_names_v1(uuid) from public, anon, service_role;
grant execute on function public.staff_names_v1(uuid) to authenticated;
comment on function public.staff_names_v1(uuid) is 'Staff 3.8.1: role + display name of the house''s owner, admin, cleaner and laundry accounts, for any staff member with read_operations. Names only (no id, email or phone); accounts with no display_name are left out.';

-- forward check
do $f$
begin
  if not has_function_privilege('authenticated', 'public.staff_names_v1(uuid)', 'execute') or has_function_privilege('anon', 'public.staff_names_v1(uuid)', 'execute')
     or has_function_privilege('service_role', 'public.staff_names_v1(uuid)', 'execute') then
    raise exception 'staff_names: staff_names_v1 grants are wrong'; end if;
  if not (select p.prosecdef and coalesce(p.proconfig @> array['search_path=""'], false) from pg_proc p where p.oid = 'public.staff_names_v1(uuid)'::regprocedure) then
    raise exception 'staff_names: staff_names_v1 is not security definer with search_path '''''; end if;
end $f$;

-- PostgREST: pick up the new function now, not at the next cache reload (delivered when the apply transaction commits).
notify pgrst, 'reload schema';
