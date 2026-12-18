-- cleaning_report_rates_20270121: the cleaning report e-mail prints the stay's utility cost (Lloyd 2026-12-17: "cost of utilites for this booking";
-- Dec 18: build it before the next deploy). submit-cleaning reads the electricity rate per month and the water tariff with the service_role key,
-- but utility_rates, utility_rate_by_month_v1 and utility_billing_cfg_v1 give service_role nothing. This adds ONE read-only function that returns both.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   service_role  cleaning_report_rates_v1() returns jsonb
--     {"rates":   [{"rate_month": "YYYY-MM-DD", "php_per_kwh": n}, ...] (utility_rate_by_month_v1: one rate per calendar month in force today, oldest first),
--      "billing": utility_billing_cfg_v1() (water minimum, cubic metres and tiers; electric cycle and fixed charge)}
--   Security definer, search_path '', stable, reads only. No grant to public, anon or authenticated.
-- What does not change: every table, row and existing function. The Staff app and the admin pages never call it.
-- Without this release the e-mail still goes out; it only leaves the cost lines out (submit-cleaning treats a missing function as "no rates").

create or replace function public.cleaning_report_rates_v1()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'rates', coalesce((select jsonb_agg(jsonb_build_object('rate_month', r.rate_month, 'php_per_kwh', r.php_per_kwh) order by r.rate_month)
                         from public.utility_rate_by_month_v1() r), '[]'::jsonb),
    'billing', public.utility_billing_cfg_v1());
$$;

comment on function public.cleaning_report_rates_v1() is
  'cleaning_report_rates_20270121: rates per month and the utility billing config for the cleaning report e-mail (submit-cleaning, service_role only).';

revoke all on function public.cleaning_report_rates_v1() from public, anon, authenticated;
grant execute on function public.cleaning_report_rates_v1() to service_role;
