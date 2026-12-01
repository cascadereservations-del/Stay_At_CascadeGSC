-- Rollback of 20261227010000_guest_match.sql. Compensating: functions and indexes go at once; guest_prefill_log goes only while empty
-- (every row is an audit of who read a guest's contact details, so a table with rows STAYS with a NOTICE).
begin;
drop function if exists public.staff_guest_prefill_v1(uuid, uuid);
drop function if exists public.staff_guest_match_v1(uuid, text);
drop index if exists public.guests_name_key_idx;
drop index if exists public.guest_profile_details_display_key_idx;
drop function if exists public.guest_name_key(text);
do $rb$
begin
  if exists (select 1 from public.guest_prefill_log) then
    raise notice 'guest_match rollback: guest_prefill_log holds audit rows; the table STAYS';
  else
    drop table public.guest_prefill_log;
  end if;
end $rb$;
commit;
