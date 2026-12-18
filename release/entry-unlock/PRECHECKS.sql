-- entry_unlock_20270119: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270119000000_entry_unlock.sql (Stay_At_CascadeGSC PR #95). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (8 rows).
-- No person is named: the settings owner is the one active owner account (by role), and the owner gives door keys
-- to registered staff on Door settings after go-live. Only counts are printed: no name, e-mail or id leaves the database.

with m as (
  select (select count(*) from public.staff_access_profiles where role = 'owner' and disabled_at is null) as owners,
         (select count(*) from public.staff_access_profiles where role <> 'laundry' and disabled_at is null) as staff
), checks(seq, name, ok, detail) as (
  select 1, 'stay_times_fees is applied (ledger 20270117000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270117000000'), 'the newest live release before this one'
  union all
  select 2, 'entry_unlock is not applied yet (ledger 20270119000000)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270119000000'), 'no ledger row'
  union all
  select 3, 'none of the four entry_ tables exists',
         to_regclass('public.entry_points') is null and to_regclass('public.entry_settings') is null
           and to_regclass('public.entry_grants') is null and to_regclass('public.entry_unlock_log') is null,
         (select count(*)::text || ' of 4 present' from (values ('public.entry_points'), ('public.entry_settings'), ('public.entry_grants'), ('public.entry_unlock_log')) t(n)
           where to_regclass(t.n) is not null)
  union all
  select 4, 'none of the entry_ functions exists',
         not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'entry\_%'),
         (select count(*)::text || ' present' from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'entry\_%')
  union all
  select 5, 'the front door goes on the house (first active property is 6ae230f4)',
         coalesce((select id::text from public.properties where is_active order by id limit 1), 'none') = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd',
         (select count(*)::text || ' active properties' from public.properties where is_active)
  union all
  select 6, 'exactly one active owner account (owns the door settings and gets every alert)', (select owners = 1 from m),
         (select owners::text || ' active owner accounts, ' || staff::text || ' active non-laundry staff accounts' from m)
  union all
  select 7, 'the client roles exist (anon, authenticated, service_role)',
         (select count(*) = 3 from pg_roles where rolname in ('anon', 'authenticated', 'service_role')),
         (select count(*)::text || ' of 3' from pg_roles where rolname in ('anon', 'authenticated', 'service_role'))
  union all
  select 8, 'staff push subscriptions table is there (owner alerts)',
         to_regclass('public.staff_push_subscriptions') is not null, 'public.staff_push_subscriptions'
)
select name, ok, detail from checks order by seq;
