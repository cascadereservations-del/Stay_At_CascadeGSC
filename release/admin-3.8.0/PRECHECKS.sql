-- s140_admin_marks_age_20270120: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270120000000_s140_admin_marks_age.sql (Stay_At_CascadeGSC PR #97). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (8 rows).
-- The md5 of a body is taken the way the release contract and the migration guard take it: md5 of prosrc with carriage returns removed.
-- Only counts are printed: no name, e-mail, id or row data leaves the database.

with m as (
  select (select count(*) from pg_constraint k
           where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c' and pg_get_constraintdef(k.oid) like '%kind%') as kind_checks,
         (select count(*) from pg_constraint k
           where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c' and pg_get_constraintdef(k.oid) like '%checked_in%') as kind_checked_in
), checks(seq, name, ok, detail) as (
  select 1, 'the signature release is applied (ledger 20270118000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270118000000'), 'release/cleaning-alert-sig goes first'
  union all
  select 2, 'the door release is applied (ledger 20270119000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270119000000'), 'release/entry-unlock goes first'
  union all
  select 3, 's140 is not applied yet (ledger 20270120000000, no s140_release_objects)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270120000000') and to_regclass('public.s140_release_objects') is null,
         (select count(*)::text || ' ledger rows' from supabase_migrations.schema_migrations where version = '20270120000000')
  union all
  select 4, 'staff_stay_marks_v1 is the s137 body (md5 61b1ebb5603e723786e42f8ba1425284)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_stay_marks_v1(text,date)')) = '61b1ebb5603e723786e42f8ba1425284', false),
         (select count(*)::text || ' function(s) with this signature' from pg_proc p where p.oid = to_regprocedure('public.staff_stay_marks_v1(text,date)'))
  union all
  select 5, 'staff_guest_companions_v1 is the s129 body (md5 f1dac1d94870fb2575343b796fb94485)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_guest_companions_v1(uuid)')) = 'f1dac1d94870fb2575343b796fb94485', false),
         (select count(*)::text || ' function(s) with this signature' from pg_proc p where p.oid = to_regprocedure('public.staff_guest_companions_v1(uuid)'))
  union all
  select 6, 'staff_stay_marks has exactly one kind check, the s137 one (no checked_in yet)',
         coalesce((select count(*) = 1 and bool_and(pg_get_constraintdef(k.oid) = 'CHECK ((kind = ANY (ARRAY[''prep_tick''::text, ''answer''::text, ''room_ready''::text])))')
                     from pg_constraint k where k.conrelid = 'public.staff_stay_marks'::regclass and k.contype = 'c' and pg_get_constraintdef(k.oid) like '%kind%'), false),
         (select kind_checks::text || ' kind check(s), ' || kind_checked_in::text || ' with checked_in' from m)
  union all
  select 7, 'guest_companions has no age_group column',
         not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'guest_companions' and column_name = 'age_group'),
         (select count(*)::text || ' age_group column(s)' from information_schema.columns where table_schema = 'public' and table_name = 'guest_companions' and column_name = 'age_group')
  union all
  select 8, 'the two new functions do not exist (staff_stay_checked_v1, set_companion_age_v1)',
         to_regprocedure('public.staff_stay_checked_v1(text,text,boolean)') is null and to_regprocedure('public.set_companion_age_v1(uuid,text)') is null,
         (select count(*)::text || ' of 2 present' from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('staff_stay_checked_v1', 'set_companion_age_v1'))
)
select name, ok, detail from checks order by seq;
