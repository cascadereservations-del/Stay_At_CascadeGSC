-- Rollback of unit_history_20270304. The history is lost; the job can send it again from stay.db.
drop function if exists public.unit_history_v1();
drop function if exists public.unit_history_put_v1(jsonb);
drop table if exists public.unit_history;
