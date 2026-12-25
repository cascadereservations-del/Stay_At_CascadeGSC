-- Rehearsal only (CASCADE_REHEARSAL_PRE_SQL for nightly_prune_fix_20270209); never run on production.
-- The restored copy has no pg_cron. This is the minimum the release touches, with the live job seeded as read on 2026-12-24 (jobid 18).
create schema cron;
create table cron.job (jobid bigint primary key, schedule text not null, command text not null, active boolean not null default true, jobname text);
create table cron.job_run_details (runid bigserial primary key, jobid bigint, status text, start_time timestamptz, end_time timestamptz);
create function cron.alter_job(job_id bigint, schedule text default null, command text default null, database text default null, username text default null, active boolean default null)
  returns void language sql as
  $f$ update cron.job j set schedule = coalesce($2, j.schedule), command = coalesce($3, j.command), active = coalesce($6, j.active) where j.jobid = $1 $f$;
insert into cron.job (jobid, jobname, schedule, command) values (18, 'nightly-prune-logs', '0 17 * * *', $cmd$
    delete from cron.job_run_details where end_time < now() - interval '90 days';
    delete from public.reconciliation_log where created_at < now() - interval '90 days';
    delete from public.calendar_sync_log where synced_at < now() - interval '90 days';
    delete from public.telegram_pending where expires_at < now() - interval '1 day';
    analyze public.calendar_events; analyze public.airbnb_transactions; analyze public.guests;
    analyze public.transactions; analyze public.cleaning_sessions; analyze public.inventory_items;
  $cmd$);
