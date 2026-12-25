-- Undoes release nightly_prune_fix_20270209: puts the old command text back. The old command fails every night, so this also stops the clean-up.
-- It does not bring back log rows that the fixed job already deleted; those are only in the backup taken before the apply.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit. Changes nothing unless the command is the fixed text.
begin;
do $$
begin
  perform cron.alter_job(jobid, command := replace(command, 'reconciliation_log where called_at', 'reconciliation_log where created_at'))
    from cron.job where jobname = 'nightly-prune-logs' and md5(command) = '91226ca16952f24434f2f6d462d6739d';
end $$;
commit;
