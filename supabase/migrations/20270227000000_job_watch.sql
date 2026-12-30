-- job_watch (Dec 30, 2026). A watch for the jobs that report nothing themselves, plus the backup and restore-drill jobs.
--   sync_derived_heartbeats_v1()  service role only. Copies into job_heartbeats what the database already knows: pg_cron's run
--                                 history for the SQL jobs, and the newest row of airbnb_email_events for the Airbnb e-mail sync.
--                                 The pg_cron job 'job-watch-sync' runs it every 5 minutes, so the rows stay fresh with the
--                                 monitor that is live now as well as with a newer one (either may be installed first).
--                                 If that job stops, these rows go stale and alert.
-- Limits (alarm = 1.5 x expected interval), from the run history on 30 Dec: every 5 to 60 minute jobs never ran later than
-- schedule + 5 s, daily jobs + 2 s; the longest quiet gap between Airbnb e-mails since July was 5 days 12 hours, so the sync
-- alarms after 7.5 days.
-- rain-alert, the backups and the drills report themselves; their rows start as "succeeded". rain-alert must be deployed within
-- 3 hours (1.5 x its interval), or its row alerts.
-- The database backup and drill rows start at their last real success (29 Dec; 1 Nov, which is overdue and will alert).

create or replace function public.sync_derived_heartbeats_v1()
returns integer language plpgsql volatile security definer set search_path = '' as $$
declare v_rows integer := 0; v_more integer := 0;
begin
  if to_regclass('cron.job') is not null then
    with runs as (
      select j.jobname, d.status, d.start_time
        from cron.job j join cron.job_run_details d on d.jobid = j.jobid
       where j.jobname in ('airbnb-block-alert', 'bill-daily-0800-manila', 'meter-settle-estimates', 'nightly-finance-reconcile',
                           'nightly-prune-logs', 'supply-arrival-1600', 'supply-daily-0700', 'supply-daily-1600',
                           'system-tasks-sweep', 'unit-ready-5m', 'weather-proxy-warm')
         and d.status in ('succeeded', 'failed') and d.start_time > now() - interval '8 days'),
    last_ok as (select jobname, max(start_time) as at from runs where status = 'succeeded' group by jobname),
    seen as (
      select r.jobname, max(r.start_time) as started, o.at as ok,
             count(*) filter (where r.status = 'failed' and (o.at is null or r.start_time > o.at))::integer as failures
        from runs r left join last_ok o on o.jobname = r.jobname
       group by r.jobname, o.at)
    update public.job_heartbeats h
       set last_started_at = s.started,
           last_succeeded_at = coalesce(s.ok, h.last_succeeded_at),
           consecutive_failures = s.failures,
           last_error_code = case when s.failures > 0 then 'CRON_RUN_FAILED' end,
           updated_at = now()
      from seen s
     where h.job_name = s.jobname;
    get diagnostics v_rows = row_count;
  end if;

  update public.job_heartbeats h
     set last_started_at = m.at, last_succeeded_at = m.at, updated_at = now()
    from (select max(created_at) as at from public.airbnb_email_events) m
   where h.job_name = 'airbnb-email-sync' and m.at is not null;
  get diagnostics v_more = row_count;

  return v_rows + v_more;
end $$;
revoke all on function public.sync_derived_heartbeats_v1() from public, anon, authenticated;
grant execute on function public.sync_derived_heartbeats_v1() to service_role;
comment on function public.sync_derived_heartbeats_v1() is 'Dec 30, 2026 (service role): refreshes job_heartbeats rows for jobs that do not report themselves, from pg_cron history and airbnb_email_events.';

insert into public.job_heartbeats (job_name, expected_interval_seconds, ops_risk, last_succeeded_at)
values
  ('unit-ready-5m',              1200, false, now()),
  ('weather-proxy-warm',         1800, false, now()),
  ('meter-settle-estimates',     3600, false, now()),
  ('system-tasks-sweep',         7200, false, now()),
  ('airbnb-block-alert',         7200, true,  now()),
  ('rain-alert-2h',              7200, true,  now()),
  ('bill-daily-0800-manila',    86400, false, now()),
  ('supply-arrival-1600',       86400, false, now()),
  ('supply-daily-0700',         86400, false, now()),
  ('supply-daily-1600',         86400, false, now()),
  ('nightly-prune-logs',        86400, false, now()),
  ('nightly-finance-reconcile', 86400, false, now()),
  ('airbnb-email-sync',        432000, true,  now()),
  ('storage-files-backup',     172800, false, now()),
  ('storage-files-drill',     2678400, false, now()),
  ('database-backup',          604800, false, timestamptz '2026-12-29 10:17:00+00'),
  ('database-restore-drill',  2678400, false, timestamptz '2026-11-01 01:01:00+00')
on conflict (job_name) do nothing;

select public.sync_derived_heartbeats_v1();

do $$
begin
  if to_regclass('cron.job') is not null then
    perform cron.schedule('job-watch-sync', '*/5 * * * *', 'select public.sync_derived_heartbeats_v1()');
  end if;
end $$;
