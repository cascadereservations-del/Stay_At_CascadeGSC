-- Rollback of 20261226000000_system_status.sql (Staff 3.4.71 System screen): drops public.system_status_v1(). The function writes and owns nothing, so no data is lost.
-- Take the Staff 3.4.71 app down first (its System screen calls this function and shows "could not load" without it). One transaction.

begin;

drop function if exists public.system_status_v1();

do $v$
begin
  if to_regprocedure('public.system_status_v1()') is not null then
    raise exception 'system_status rollback: the function is still there';
  end if;
end $v$;

commit;
