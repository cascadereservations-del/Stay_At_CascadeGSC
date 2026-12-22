-- Rollback of 20270128000700_r6_pay_history.sql (r6, Staff 3.9.3 Pay and expenses). Drops the one read staff_pay_history_v1. No data is touched.
-- The app keeps working: the screen answers PGRST202 and falls back to the last 14 days that staff_pay_admin_list_v1 keeps. One transaction.
begin;
drop function if exists public.staff_pay_history_v1(date);
commit;
