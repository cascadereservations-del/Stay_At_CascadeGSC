-- Undo 20270227000000_job_watch.sql. The monitor treats a missing function as a warning and keeps working.
do $$
begin
  if to_regclass('cron.job') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'job-watch-sync';
  end if;
end $$;
delete from public.job_heartbeats where job_name in (
  'unit-ready-5m', 'weather-proxy-warm', 'meter-settle-estimates', 'system-tasks-sweep', 'airbnb-block-alert', 'rain-alert-2h',
  'bill-daily-0800-manila', 'supply-arrival-1600', 'supply-daily-0700', 'supply-daily-1600', 'nightly-prune-logs',
  'nightly-finance-reconcile', 'airbnb-email-sync', 'storage-files-backup', 'storage-files-drill', 'database-backup',
  'database-restore-drill');
drop function if exists public.sync_derived_heartbeats_v1();
