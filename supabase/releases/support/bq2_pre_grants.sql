-- Rehearsal only (CASCADE_REHEARSAL_PRE_SQL for drop_prior_receipt_use_20261217); never run on production.
-- A --no-acl restore leaves receipt_prior_use_v1 executable by anon and authenticated. Production (read 2026-11-29) is
-- {postgres=X/postgres,service_role=X/postgres}; this puts the copy back to that so receipt_prior_use.sql test 4 stays strict.
revoke all on function public.receipt_prior_use_v1(uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.receipt_prior_use_v1(uuid, text, text, uuid) to service_role;
