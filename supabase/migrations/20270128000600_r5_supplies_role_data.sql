-- r5_server_20270128 (7 of 7): the stored role value 'laundry' becomes 'supplies' (owner 2026-12-21: "rename laundry (word and function) to
-- supplies"). Its own release step, run AFTER Staff app 3.9.0 is live (confirm word ROLE); 20270128000500_r5_supplies_role.sql must be applied
-- first (every check, function and push route then takes both values, so nothing depends on which value a row holds).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT CHANGES (rows only; checks keep both values, so an old writer still passes)
--   staff_access_profiles.role          'laundry' -> 'supplies' (sessions are not revoked: the role is the same, only its value changes)
--   auth.users raw_app_meta_data.role   'laundry' -> 'supplies' (the copy staff-users keeps in app_metadata; no policy reads this value)
--   item_requests.requester_role        'laundry' -> 'supplies'
--   stay_prep_answers.role              'laundry' -> 'supplies'
--   cassy_draft_log.staff_role          'laundry' -> 'supplies'
--   supply_reminders.audience_roles     'laundry' -> 'supplies' inside the array (no repeats, order kept)
--   r5_supplies_role_audit              NEW: one row per changed row with its old value, so the rollback is exact. RLS on, no grant.
-- Not changed: staff_access_audit (history), staff_role_pay_rates and cleaning_report_reviews (already 'supplies'), employees (no such role).
-- Rollback: supabase/rollbacks/20270128_r5_supplies_role_data.sql (puts back exactly the rows recorded here, then drops the audit table).

do $g$
begin
  if to_regprocedure('public.r5_is_supplies_role(text)') is null
     or (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_access_allowed(text,text,timestamptz,text)')) is distinct from '81991a28a4b680830a1c5582d6af2b66'
     or (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_push_role_recipients_v1(uuid,text[],uuid,uuid)')) is distinct from 'b02cdbb0d84eb7abc2309c47910c1d2a'
     or not exists (select 1 from pg_constraint c where c.conrelid = 'public.staff_access_profiles'::regclass and c.conname = 'staff_access_profiles_role_check'
                     and pg_get_constraintdef(c.oid) like '%''supplies''%' and pg_get_constraintdef(c.oid) like '%''laundry''%') then
    raise exception 'r5 supplies role data: apply 20270128000500_r5_supplies_role.sql first' using errcode = '55000';
  end if;
end $g$;

create table if not exists public.r5_supplies_role_audit (
  id         bigserial primary key,
  tbl        text not null check (tbl in ('staff_access_profiles', 'auth.users', 'item_requests', 'stay_prep_answers', 'cassy_draft_log', 'supply_reminders')),
  row_id     text not null,
  old_value  text,
  old_roles  text[],
  new_roles  text[],
  changed_at timestamptz not null default now()
);
alter table public.r5_supplies_role_audit enable row level security;
revoke all on public.r5_supplies_role_audit from public, anon, authenticated, service_role;
comment on table public.r5_supplies_role_audit is 'r5: the rows 20270128000600_r5_supplies_role_data.sql changed from laundry to supplies, with the old value, so its rollback is exact. Dropped by that rollback.';

with u as (update public.staff_access_profiles set role = 'supplies' where role = 'laundry' returning user_id)
insert into public.r5_supplies_role_audit(tbl, row_id, old_value) select 'staff_access_profiles', u.user_id::text, 'laundry' from u;

with u as (update auth.users set raw_app_meta_data = jsonb_set(raw_app_meta_data, '{role}', '"supplies"'::jsonb)
            where raw_app_meta_data ->> 'role' = 'laundry' returning id)
insert into public.r5_supplies_role_audit(tbl, row_id, old_value) select 'auth.users', u.id::text, 'laundry' from u;

with u as (update public.item_requests set requester_role = 'supplies' where requester_role = 'laundry' returning id)
insert into public.r5_supplies_role_audit(tbl, row_id, old_value) select 'item_requests', u.id::text, 'laundry' from u;

with u as (update public.stay_prep_answers set role = 'supplies' where role = 'laundry' returning id)
insert into public.r5_supplies_role_audit(tbl, row_id, old_value) select 'stay_prep_answers', u.id::text, 'laundry' from u;

with u as (update public.cassy_draft_log set staff_role = 'supplies' where staff_role = 'laundry' returning id)
insert into public.r5_supplies_role_audit(tbl, row_id, old_value) select 'cassy_draft_log', u.id::text, 'laundry' from u;

with s as (select r.id, r.audience_roles as old_roles,
                  array(select x from unnest(array_replace(r.audience_roles, 'laundry', 'supplies')) with ordinality t(x, o) group by x order by min(o)) as new_roles
             from public.supply_reminders r where 'laundry' = any(r.audience_roles)),
u as (update public.supply_reminders r set audience_roles = s.new_roles from s where r.id = s.id returning r.id, s.old_roles, s.new_roles)
insert into public.r5_supplies_role_audit(tbl, row_id, old_roles, new_roles) select 'supply_reminders', u.id::text, u.old_roles, u.new_roles from u;

do $c$
begin
  if exists (select 1 from public.staff_access_profiles where role = 'laundry') or exists (select 1 from public.item_requests where requester_role = 'laundry')
     or exists (select 1 from public.stay_prep_answers where role = 'laundry') then
    raise exception 'r5 supplies role data: a laundry value is left' using errcode = '55000';
  end if;
end $c$;
