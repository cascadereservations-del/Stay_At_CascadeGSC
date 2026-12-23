-- Rollback of 20270201000000_missing_report_nudge.sql: drops its new objects. Nothing else changed, so nothing is restored.
-- The Staff app keeps working: without staff_reports_missing_v1 the Today card and the Needs you row fall back to what 3.10.0 showed before.
-- The push ledger (who was nudged for which check-out) goes with the table.
begin;
drop function if exists public.staff_missing_report_nudge_sent_v1(date, smallint, uuid);
drop function if exists public.staff_missing_report_nudge_release_v1(date, smallint, uuid);
drop function if exists public.staff_missing_report_nudge_claim_v1(date, smallint, uuid);
drop function if exists public.staff_missing_report_nudges_due_v1(timestamptz);
drop table if exists public.staff_missing_report_nudges;
drop function if exists public.staff_reports_missing_v1();
drop function if exists public.s_missing_reports_v1(timestamptz);
commit;
