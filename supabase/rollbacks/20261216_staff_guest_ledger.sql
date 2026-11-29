-- Rollback of 20261216000000_staff_guest_ledger.sql. Take the callers down first (the Staff Stays card, Payments block and Log a booking result hide
-- themselves when the RPC is missing). The function is new and read-only, so dropping it loses no data and no other function depends on it.
begin;

drop function if exists public.staff_guest_ledger_v1(uuid, uuid, uuid);

commit;
