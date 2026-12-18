-- cleaning_report_rates_20270123: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270123000000_cleaning_report_rates.sql (Stay_At_CascadeGSC PR #102). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (8 rows).
-- Only counts are printed: no name, e-mail, id, rate or row data leaves the database.
-- Rows 7 and 8 are information only (always ok): this release does not depend on the door or Staff 3.8.1 releases.
-- The function calls go through query_to_xml, so a missing function shows as a failed row instead of an error.

with v as (
  select
    to_regprocedure('public.utility_rate_by_month_v1()') is not null as has_rates_fn,
    to_regprocedure('public.utility_billing_cfg_v1()') is not null as has_cfg_fn,
    case when to_regclass('public.utility_rates') is null then -1
         else (xpath('/row/c/text()', query_to_xml('select count(*) as c from public.utility_rates', false, true, '')))[1]::text::int end as rate_rows,
    case when to_regprocedure('public.utility_rate_by_month_v1()') is null then -1
         else (xpath('/row/c/text()', query_to_xml('select count(*) as c from public.utility_rate_by_month_v1()', false, true, '')))[1]::text::int end as rate_months,
    case when to_regprocedure('public.utility_billing_cfg_v1()') is null then -1
         else (xpath('/row/c/text()', query_to_xml('select case when jsonb_typeof(public.utility_billing_cfg_v1() #> ''{water,tiers}'') = ''array'' then jsonb_array_length(public.utility_billing_cfg_v1() #> ''{water,tiers}'') else -1 end as c', false, true, '')))[1]::text::int end as water_tiers,
    case when to_regprocedure('public.utility_billing_cfg_v1()') is null then false
         else (xpath('/row/c/text()', query_to_xml('select coalesce((public.utility_billing_cfg_v1() #>> ''{water,min_php}'')::numeric > 0, false) as c', false, true, '')))[1]::text::boolean end as water_min_ok
),
checks(seq, name, ok, detail) as (
  select 1, 'cleaning_report_rates is not applied yet (ledger 20270123000000, no cleaning_report_rates_v1)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270123000000') and to_regprocedure('public.cleaning_report_rates_v1()') is null,
         (select count(*)::text || ' ledger rows' from supabase_migrations.schema_migrations where version = '20270123000000')
  union all
  select 2, 'utility_rate_by_month_v1() exists (the new function reads the rate per month from it)',
         v.has_rates_fn, case when v.has_rates_fn then 'present' else 'missing' end from v
  union all
  select 3, 'utility_billing_cfg_v1() exists (the new function returns the water and electric billing settings from it)',
         v.has_cfg_fn, case when v.has_cfg_fn then 'present' else 'missing' end from v
  union all
  select 4, 'utility_rates has at least one row (an electricity rate to price the stay)',
         v.rate_rows >= 1, v.rate_rows::text || ' rows' from v
  union all
  select 5, 'utility_rate_by_month_v1() returns at least one month in force today',
         v.rate_months >= 1, v.rate_months::text || ' months' from v
  union all
  select 6, 'the water tariff has tiers and a minimum above zero (the forward check and pgTAP read them)',
         v.water_tiers >= 1 and v.water_min_ok, v.water_tiers::text || ' tiers, minimum above zero ' || v.water_min_ok::text from v
  union all
  select 7, 'info: the door release (ledger 20270121000000) is applied',
         true,
         case when exists (select 1 from supabase_migrations.schema_migrations where version = '20270121000000') then 'applied' else 'not applied (not needed by this release)' end
  union all
  select 8, 'info: the Staff 3.8.1 staff names release (ledger 20270122000000) is applied',
         true,
         case when exists (select 1 from supabase_migrations.schema_migrations where version = '20270122000000') then 'applied' else 'not applied (not needed by this release)' end
)
select name, ok, detail from checks order by seq;
