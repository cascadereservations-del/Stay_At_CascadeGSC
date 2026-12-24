-- rollback_20270205_door_codes_cron.sql: undoes 20270205000100_door_codes_cron.sql. Idempotent.
-- Stops the pg_cron job door-codes-5m and deletes its heartbeat row. The function door-codes stays deployed; it then only runs by hand.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
do $$
begin
  if to_regclass('cron.job') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'door-codes-5m';
  else
    raise notice 'pg_cron absent (rehearsal copy) - nothing to unschedule';
  end if;
end $$;
delete from public.job_heartbeats where job_name = 'door-codes-5m';
commit;
