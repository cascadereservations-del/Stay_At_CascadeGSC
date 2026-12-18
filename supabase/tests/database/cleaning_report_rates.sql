-- cleaning_report_rates_20270121 (migration 20270121000000): the read-only rates function for the cleaning report e-mail. Inside begin/rollback.
begin;
select plan(9);

select has_function('public', 'cleaning_report_rates_v1', array[]::text[], 'cleaning_report_rates_v1() exists');
select ok((select prosecdef from pg_proc where oid = 'public.cleaning_report_rates_v1()'::regprocedure), 'it is security definer');
select ok((select provolatile = 's' from pg_proc where oid = 'public.cleaning_report_rates_v1()'::regprocedure), 'it is stable (reads only)');
select ok(has_function_privilege('service_role', 'public.cleaning_report_rates_v1()', 'execute'), 'service_role can call it');
select ok(not has_function_privilege('anon', 'public.cleaning_report_rates_v1()', 'execute')
      and not has_function_privilege('authenticated', 'public.cleaning_report_rates_v1()', 'execute'), 'anon and authenticated cannot');

-- a known rate in a past month (rolled back with the test)
insert into public.utility_rates (effective_from, php_per_kwh, source) values ('2026-11-02', 12.0508, 'manual') on conflict do nothing;
set local role service_role;
select is(jsonb_typeof(public.cleaning_report_rates_v1() -> 'rates'), 'array', 'rates is an array');
select ok(public.cleaning_report_rates_v1() -> 'rates' @> '[{"rate_month": "2026-11-01"}]'::jsonb, 'the November rate is keyed by its month');
select is((public.cleaning_report_rates_v1() #>> '{billing,water,min_php}')::numeric > 0, true, 'billing carries the water minimum');
select is(jsonb_typeof(public.cleaning_report_rates_v1() #> '{billing,water,tiers}'), 'array', 'billing carries the water tiers');
reset role;

select * from finish();
rollback;
