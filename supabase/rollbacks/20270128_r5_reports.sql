-- Rollback of 20270128000300_r5_reports.sql (r5_server_20270128, 4 of 7). Roll back 7, 6 and 5 first (5 adds columns to supplies_handoffs).
-- Drops cleaning_report_review_v1, cleaning_report_v1, cleaning_reports_v1, supplies_handoff_log_v1, its old-name wrapper laundry_handoff_log_v1, r5_report_next_stay_v1, the tables cleaning_report_reviews and supplies_handoffs
-- (DATA LOSS by design: every saved hand-off and every review mark) and the index cleaning_sessions_property_cleaned_idx. cleaning_sessions rows are untouched.
-- The app keeps working: the Reports screen answers PGRST202. One transaction: a refusal changes nothing.
begin;

do $r$
begin
  if to_regclass('public.supplies_handoffs') is null then
    raise exception using errcode = '55000', message = 'r5 reports rollback: supplies_handoffs is missing, so the release is not applied here (nothing to roll back)';
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'supplies_handoffs' and column_name = 'pay_request_id') then
    raise exception using errcode = '55000', message = 'r5 reports rollback: roll back 20270128_r5_laundry_pay.sql first';
  end if;
end $r$;

drop function if exists public.cleaning_report_review_v1(uuid);
drop function if exists public.cleaning_report_v1(uuid);
drop function if exists public.cleaning_reports_v1(text, integer);
drop function if exists public.laundry_handoff_log_v1(text, jsonb, text);
drop function if exists public.supplies_handoff_log_v1(text, jsonb, text);
drop function if exists public.r5_report_next_stay_v1(uuid, date, timestamptz, text);
drop table if exists public.cleaning_report_reviews;
drop table if exists public.supplies_handoffs;
drop index if exists public.cleaning_sessions_property_cleaned_idx;
notify pgrst, 'reload schema';
commit;
