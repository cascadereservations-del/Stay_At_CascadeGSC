-- rollback_20270207_staff_alerts_cron.sql: undoes 20270207000100_staff_alerts_cron.sql. Idempotent.
-- Stops the pg_cron job staff-alerts-5m and deletes its heartbeat row. The function staff-alerts stays deployed; it then only runs by hand.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
-- The older single pushes send again by themselves: they look for this heartbeat (staff_alerts_live_v1).
begin;
do $$
begin
  if to_regclass('cron.job') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'staff-alerts-5m';
  else
    raise notice 'pg_cron absent (rehearsal copy) - nothing to unschedule';
  end if;
end $$;
delete from public.job_heartbeats where job_name = 'staff-alerts-5m';
commit;
