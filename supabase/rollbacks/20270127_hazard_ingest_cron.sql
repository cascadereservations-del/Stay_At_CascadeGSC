-- rollback_20270127_hazard_ingest_cron.sql: undoes release hazard_ingest_cron_20270127 (20270127000000_hazard_ingest_cron.sql). Idempotent.
-- Stops the pg_cron job hazard-ingest-10m and deletes its heartbeat row. The function hazard-ingest stays deployed; it then only runs by hand.
-- Without the heartbeat row, a manual run logs a warning ("unknown scheduled job") and goes on.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
do $$
begin
  if to_regclass('cron.job') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'hazard-ingest-10m';
  else
    raise notice 'pg_cron absent (rehearsal copy) - nothing to unschedule';
  end if;
end $$;
delete from public.job_heartbeats where job_name = 'hazard-ingest-10m';
commit;
