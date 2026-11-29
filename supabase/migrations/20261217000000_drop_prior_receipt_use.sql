-- Release drop_prior_receipt_use_20261217 (lane BQ2, Phase B contract step). Plan: docs/guest-flow-review-20261129/phase-b-plan.md 3.4.
--   Drops public.prior_receipt_use_v1(uuid) (SPEC-10, 20260920010000). Its one caller, upload-booking-receipt, now calls
--   receipt_prior_use_v1(property, hash, reference, exclude_booking) instead (lane BW1, live from waves b5ef5bc since 2026-11-29 09:02Z).
--   The two indexes of 20260920010000 stay: receipt_prior_use_v1 uses them. No table, row, policy or other function changes.
-- Guards (55000, nothing changed): the replacement RPC must exist with its reviewed body (md5 26c67f9d...), the old body must be the one
--   the rollback restores (md5 02747ee9...), and no view, policy, cron job, other function body or catalogue dependency may name it.
--   If the old function is already gone the drop is a no-op.
-- No begin/commit (the runner wraps it). Rollback: supabase/rollbacks/20261217_drop_prior_receipt_use.sql (recreates it byte for byte).

do $guard$
declare
  v_old regprocedure := to_regprocedure('public.prior_receipt_use_v1(uuid)');
  v_new regprocedure := to_regprocedure('public.receipt_prior_use_v1(uuid,text,text,uuid)');
  v_cron boolean;
begin
  if v_new is null
     or (select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = v_new) <> '26c67f9d2344bb59b5294022e6eebe7d' then
    raise exception '20261217000000_drop_prior_receipt_use.sql: receipt_prior_use_v1 is missing or its body changed; nothing changed'
      using errcode = '55000';
  end if;

  if v_old is null then
    return;
  end if;

  if (select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = v_old) <> '02747ee9c4296f41e44721421a758977' then
    raise exception '20261217000000_drop_prior_receipt_use.sql: prior_receipt_use_v1 body differs from the one the rollback restores; nothing changed'
      using errcode = '55000';
  end if;

  if exists (select 1 from pg_depend where refobjid = v_old and deptype <> 'i')
     or exists (select 1 from pg_proc where prosrc ilike '%prior_receipt_use_v1%' and oid <> v_old)
     or exists (select 1 from pg_views where definition ilike '%prior_receipt_use_v1%')
     or exists (select 1 from pg_policies where coalesce(qual, '') || coalesce(with_check, '') ilike '%prior_receipt_use_v1%') then
    raise exception '20261217000000_drop_prior_receipt_use.sql: something in the database still names prior_receipt_use_v1; nothing changed'
      using errcode = '55000';
  end if;

  -- cron.job is read dynamically so a copy without pg_cron still plans this block.
  if to_regclass('cron.job') is not null then
    execute 'select exists (select 1 from cron.job where command ilike ''%prior_receipt_use_v1%'')' into v_cron;
    if v_cron then
      raise exception '20261217000000_drop_prior_receipt_use.sql: a cron job still names prior_receipt_use_v1; nothing changed'
        using errcode = '55000';
    end if;
  end if;
end
$guard$;

drop function if exists public.prior_receipt_use_v1(uuid);
