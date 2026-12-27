-- Rollback of 20270211000000_supplies_4pm.sql: the 7:00 am and Sunday 5:00 pm pushes come back. Run with scripts/migrations/run-sql-on-host.sh.
begin;
do $cron$
begin
  if to_regclass('cron.job') is null then return; end if;
  perform cron.alter_job((select jobid from cron.job where jobname = 'supply-daily-0700'), command := 'select public.supply_daily_v1()');
  if exists (select 1 from cron.job where jobname = 'supply-daily-1600') then perform cron.unschedule('supply-daily-1600'); end if;
  perform cron.alter_job((select jobid from cron.job where jobname = 'supply-sunday-1700'), active := true);
end $cron$;
drop function if exists public.supply_deferred_v1();
delete from supabase_migrations.schema_migrations where version = '20270211000000';
commit;
