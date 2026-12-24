-- Compensating rollback for door_code_staff_read_20270206. The release added three functions and changed nothing else, so nothing is put back.
-- Roll back the Staff app first (or leave it: the app draws no cleaner row when staff_door_code_peek_v1 is missing). The door-codes job falls back to
-- door_codes_report_v1 when door_codes_report_v2 is missing.
begin;

drop function if exists public.staff_door_code_peek_v1(text);
drop function if exists public.door_code_peek_at_v1(text, timestamp);
drop function if exists public.door_codes_report_v2(jsonb);

commit;
