-- staff_names_20270122: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270122000000_staff_names.sql (Stay_At_CascadeGSC PR #100). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (6 rows).
-- Only counts are printed: no name, e-mail, id or row data leaves the database.

with checks(seq, name, ok, detail) as (
  select 1, 'the Staff 3.8.0 release is applied (ledger 20270120000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270120000000'), 'release/admin-3.8.0 went first'
  union all
  select 2, 'the door release is applied (ledger 20270121000000, default door keys)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270121000000'), 'the door release goes first'
  union all
  select 3, 'staff_names is not applied yet (ledger 20270122000000, no staff_names_v1)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270122000000') and to_regprocedure('public.staff_names_v1(uuid)') is null,
         (select count(*)::text || ' ledger rows' from supabase_migrations.schema_migrations where version = '20270122000000')
  union all
  select 4, 'admin_require(text, uuid) exists (the new function checks the caller with it)',
         to_regprocedure('public.admin_require(text,uuid)') is not null,
         (select count(*)::text || ' function(s) with this signature' from pg_proc p where p.oid = to_regprocedure('public.admin_require(text,uuid)'))
  union all
  select 5, 'cleaner and laundry hold read_operations (so they may call staff_names_v1)',
         coalesce(public.staff_access_allowed('cleaner', 'read_operations', null, null) and public.staff_access_allowed('laundry', 'read_operations', null, null), false),
         'staff_access_allowed role matrix'
  union all
  select 6, 'info: active cleaner and laundry accounts that have a display name (the names the screens will show)',
         true,
         (select coalesce(sum((p.role = 'cleaner' and nm.label is not null)::int), 0)::text || ' of ' || coalesce(sum((p.role = 'cleaner')::int), 0)::text || ' cleaner, '
              || coalesce(sum((p.role = 'laundry' and nm.label is not null)::int), 0)::text || ' of ' || coalesce(sum((p.role = 'laundry')::int), 0)::text
              || ' laundry; an account without one keeps its role word until a name is set'
            from public.staff_access_profiles p
            join auth.users u on u.id = p.user_id
            cross join lateral (select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), '')) as label) nm
           where p.disabled_at is null and u.deleted_at is null and p.role in ('cleaner', 'laundry'))
)
select name, ok, detail from checks order by seq;
