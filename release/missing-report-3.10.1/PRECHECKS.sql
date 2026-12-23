-- missing_report_nudge_20270201: read-only pre-checks for production, run BEFORE applying 20270201000000_missing_report_nudge.sql
-- (Stay_At_CascadeGSC #149). Selects only: no writes. Release-3.10.1.ps1 wraps this file in "begin transaction read only; ... rollback;".
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (8 rows).
-- Only counts and yes/no are printed: no name, phone, address or row data leaves the database.
-- Rows 1 to 6 are stops (what the migration reads must be there, and nothing it creates may exist yet). Rows 7 and 8 are information only (always ok).

with
t as (
  select count(*) as have
  from unnest(array['public.calendar_events', 'public.cleaning_sessions', 'public.staff_access_profiles', 'public.staff_property_access', 'public.staff_push_subscriptions']) as x(rel)
  where to_regclass(x.rel) is not null
),
c as (
  select count(*) as have
  from information_schema.columns
  where table_schema = 'public'
    and (table_name, column_name) in (('calendar_events', 'id'), ('calendar_events', 'property_id'), ('calendar_events', 'status'), ('calendar_events', 'checkin_date'), ('calendar_events', 'checkout_date'),
                                      ('cleaning_sessions', 'property_id'), ('cleaning_sessions', 'cleaning_type'), ('cleaning_sessions', 'checkout_date'), ('cleaning_sessions', 'cleaned_at'),
                                      ('staff_access_profiles', 'user_id'), ('staff_access_profiles', 'role'), ('staff_access_profiles', 'disabled_at'),
                                      ('staff_property_access', 'user_id'), ('staff_property_access', 'property_id'))
),
fn as (
  select count(*) as have
  from unnest(array['public.current_staff_authorized(text,uuid)', 'public.stay_same_guest_v1(uuid,uuid)']) as x(sig)
  where to_regprocedure(x.sig) is not null
),
newobj as (
  select (select count(*) from unnest(array['public.s_missing_reports_v1(timestamptz)', 'public.staff_reports_missing_v1()', 'public.staff_missing_report_nudges_due_v1(timestamptz)',
                                            'public.staff_missing_report_nudge_claim_v1(date,smallint,uuid)', 'public.staff_missing_report_nudge_release_v1(date,smallint,uuid)',
                                            'public.staff_missing_report_nudge_sent_v1(date,smallint,uuid)']) as x(sig) where to_regprocedure(x.sig) is not null)
       + (case when to_regclass('public.staff_missing_report_nudges') is null then 0 else 1 end) as have
),
k as (select (now() at time zone 'Asia/Manila')::date as today, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid as prop)
select '1 tables the migration reads', (select have from t) = 5, (select have from t)::text || ' of 5'
union all
select '2 columns the migration reads', (select have from c) = 14, (select have from c)::text || ' of 14'
union all
select '3 functions the migration calls', (select have from fn) = 2, (select have from fn)::text || ' of 2 (current_staff_authorized, stay_same_guest_v1)'
union all
select '4 none of the new objects exists yet', (select have from newobj) = 0, (select have from newobj)::text || ' of 7 already there'
union all
select '5 3.10.0 database in the ledger (20270129000400)', exists (select 1 from supabase_migrations.schema_migrations where version = '20270129000400'), 'ledger row'
union all
select '6 this migration not in the ledger yet (20270201000000)', not exists (select 1 from supabase_migrations.schema_migrations where version = '20270201000000'), 'ledger row'
union all
select '7 info: confirmed check-outs in the last 7 Manila days', true,
       (select count(*)::text from public.calendar_events ce, k where ce.property_id = k.prop and ce.status = 'confirmed' and ce.checkout_date between k.today - 7 and k.today)
union all
select '8 info: active cleaners with access to the house', true,
       (select count(*)::text from public.staff_access_profiles p, k where p.role = 'cleaner' and p.disabled_at is null
          and exists (select 1 from public.staff_property_access s where s.user_id = p.user_id and s.property_id = k.prop));
