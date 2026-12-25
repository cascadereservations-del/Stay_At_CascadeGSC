-- 20270209000000_nightly_prune_fix.sql
-- nightly-prune-logs has failed every night: it filters public.reconciliation_log on created_at, but that column is called_at.
-- The job is one transaction, so the failure also undid its other three deletes. This release changes that one word in the command.
-- The jobid, schedule and run history stay the same. Retention is unchanged (90 days; telegram_pending 1 day after expiry).
-- Rollback: supabase/rollbacks/20270209_nightly_prune_fix.sql. Test: supabase/tests/database/nightly_prune_fix.sql.
-- Guard (55000): stops unless exactly one job has this name and its command is the known old text (or already the fixed text).
-- No begin/commit: the apply runner wraps this file with its ledger row. pg_cron is absent from plain rehearsal copies: skipped there.
do $$
declare
  v_id  bigint;
  v_cmd text;
begin
  if to_regclass('cron.job') is null then
    raise notice 'pg_cron absent (rehearsal copy) - nightly-prune-logs skipped';
    return;
  end if;
  begin
    select jobid, command into strict v_id, v_cmd from cron.job where jobname = 'nightly-prune-logs';
  exception when no_data_found or too_many_rows then
    raise exception 'expected exactly one nightly-prune-logs job - read cron.job first' using errcode = '55000';
  end;
  if md5(v_cmd) = '91226ca16952f24434f2f6d462d6739d' then
    raise notice 'nightly-prune-logs is already fixed';
    return;
  end if;
  if md5(v_cmd) <> '5aabcf87e4074fa94d90af94eb03b6c9' then
    raise exception 'the nightly-prune-logs command is not the reviewed text - read cron.job first' using errcode = '55000';
  end if;

  v_cmd := replace(v_cmd, 'reconciliation_log where created_at', 'reconciliation_log where called_at');
  if md5(v_cmd) <> '91226ca16952f24434f2f6d462d6739d' then
    raise exception 'the new nightly-prune-logs command is not the reviewed text' using errcode = '55000';
  end if;
  perform cron.alter_job(v_id, command := v_cmd);
end $$;
