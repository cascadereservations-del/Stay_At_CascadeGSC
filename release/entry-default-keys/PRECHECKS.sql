-- entry_default_keys_20270121: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270121000000_entry_default_keys.sql (Stay_At_CascadeGSC PR #98). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (9 rows).
-- No person is named: default keys go by role (cleaner -> honey key; owner and admin -> lloyd key). Only counts are printed:
-- no name, e-mail or id leaves the database.

with m as (
  select (select count(*) from public.staff_access_profiles where role = 'cleaner' and disabled_at is null) as cleaners,
         (select count(*) from public.staff_access_profiles where role in ('owner', 'admin') and disabled_at is null) as managers,
         (select count(*) from public.staff_access_profiles where role = 'owner' and disabled_at is null) as owners
), checks(seq, name, ok, detail) as (
  select 1, 'admin marks age is applied (ledger 20270120000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270120000000'), 'the newest live release before this one'
  union all
  select 2, 'entry unlock is applied (ledger 20270119000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270119000000'), 'this release builds on it'
  union all
  select 3, 'entry default keys is not applied yet (ledger 20270121000000)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270121000000'), 'no ledger row'
  union all
  select 4, 'no entry_default_keys table and no staff switch columns yet',
         to_regclass('public.entry_default_keys') is null
           and not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'entry_settings'
                             and column_name in ('staff_on', 'staff_changed_at', 'staff_changed_by')),
         (select count(*)::text || ' of 3 switch columns present' from information_schema.columns where table_schema = 'public'
            and table_name = 'entry_settings' and column_name in ('staff_on', 'staff_changed_at', 'staff_changed_by'))
  union all
  select 5, 'none of the four new functions exists',
         to_regprocedure('public.entry_is_manager(uuid)') is null and to_regprocedure('public.entry_effective_key(uuid,text)') is null
           and to_regprocedure('public.entry_staff_ok(uuid)') is null and to_regprocedure('public.entry_set_staff_v1(uuid,boolean)') is null,
         'entry_is_manager, entry_effective_key, entry_staff_ok, entry_set_staff_v1'
  union all
  select 6, 'the four door functions it replaces are there with the same signatures',
         to_regprocedure('public.entry_my_buttons_v1(uuid)') is not null and to_regprocedure('public.entry_unlock_gate_v1(uuid,text,uuid)') is not null
           and to_regprocedure('public.entry_owner_overview_v1(uuid)') is not null
           and to_regprocedure('public.entry_set_grant_v1(uuid,uuid,text,text)') is not null
           and to_regprocedure('public.entry_role_ok(uuid)') is not null and to_regprocedure('public.entry_person_name(uuid)') is not null,
         'entry_my_buttons_v1, entry_unlock_gate_v1, entry_owner_overview_v1, entry_set_grant_v1 (plus entry_role_ok, entry_person_name)'
  union all
  select 7, 'exactly one door settings row and an active front door',
         (select count(*) = 1 from public.entry_settings) and exists (select 1 from public.entry_points where active),
         (select count(*)::text || ' settings rows, ' from public.entry_settings) || (select count(*)::text || ' active doors' from public.entry_points where active)
  union all
  select 8, 'at least one active cleaner account and one active owner (they get a button by default)',
         (select cleaners >= 1 and owners = 1 from m),
         (select cleaners::text || ' active cleaner accounts, ' || managers::text || ' active owner or admin accounts' from m)
  union all
  select 9, 'the client roles exist (anon, authenticated, service_role)',
         (select count(*) = 3 from pg_roles where rolname in ('anon', 'authenticated', 'service_role')),
         (select count(*)::text || ' of 3' from pg_roles where rolname in ('anon', 'authenticated', 'service_role'))
)
select name, ok, detail from checks order by seq;
