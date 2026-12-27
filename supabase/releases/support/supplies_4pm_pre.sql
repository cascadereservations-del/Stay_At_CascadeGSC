-- Rehearsal only (CASCADE_REHEARSAL_PRE_SQL for supplies_4pm_20270211); never run on production. Copy of s137_cron_net_shim.sql plus cron.alter_job and the three
-- supply jobs as read live on 2026-12-27.
create schema if not exists cron;
create table cron.job (jobid bigserial primary key, schedule text not null, command text not null, nodename text default 'localhost', nodeport int default 5432,
  database text default 'rehearsal', username text default 'postgres', active boolean not null default true, jobname text);
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql as
  $$ insert into cron.job(jobname, schedule, command) values (job_name, schedule, command) returning jobid $$;
create function cron.unschedule(job_id bigint) returns boolean language sql as
  $$ with d as (delete from cron.job where jobid = job_id returning 1) select exists (select 1 from d) $$;
create schema if not exists net;
create function cron.alter_job(job_id bigint, schedule text default null, command text default null, database text default null, username text default null, active boolean default null)
  returns void language sql as
  $f$ update cron.job j set schedule = coalesce($2, j.schedule), command = coalesce($3, j.command), active = coalesce($6, j.active) where j.jobid = $1 $f$;
insert into cron.job(jobname, schedule, command) values ('supply-arrival-1600', '0 8 * * *', 'select public.supply_arrival_v1()'),
  ('supply-daily-0700', '0 23 * * *', 'select public.supply_daily_v1()'), ('supply-sunday-1700', '0 9 * * 0', 'select public.supply_sunday_v1()');
