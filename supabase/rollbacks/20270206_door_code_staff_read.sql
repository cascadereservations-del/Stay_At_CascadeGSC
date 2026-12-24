-- Compensating rollback for door_code_staff_read_20270206. The release added one function and changed nothing else, so nothing is put back.
-- Roll back the Staff app first (or leave it: the app draws no cleaner row when staff_door_code_peek_v1 is missing).
begin;

drop function if exists public.staff_door_code_peek_v1(text);

commit;
