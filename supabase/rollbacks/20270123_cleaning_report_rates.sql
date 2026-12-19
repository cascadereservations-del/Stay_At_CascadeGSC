-- Rollback for release cleaning_report_rates_20270123 (supabase/migrations/20270123000000_cleaning_report_rates.sql).
-- Drops the one read-only function. submit-cleaning then sends no costs and the e-mail leaves the cost lines out; nothing else changes.
-- One transaction: a refusal changes nothing.
begin;
do $r$
begin
  if to_regprocedure('public.cleaning_report_rates_v1()') is null then
    raise exception using errcode = '55000', message = 'cleaning_report_rates rollback: cleaning_report_rates_v1 is missing, so the release is not applied here (nothing to roll back)';
  end if;
end $r$;
drop function public.cleaning_report_rates_v1();
commit;
