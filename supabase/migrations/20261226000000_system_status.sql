-- Staff 3.4.71 read-only System screen. Contract: docs/command-centre-20261201/CONTRACT-3471.md, section "SQL".
-- Adds ONE function, public.system_status_v1() returns jsonb: scheduled-job health from public.job_heartbeats plus the open system-verifier findings. No table, no write, no other function touched.
--
-- Who may call it: the same gate the 3.4.70 message functions use (20261225000000_message_controls.sql:905-908, message_settings_list_v1): the caller's one property from
-- message_caller_property_v1() and current_staff_authorized('manage_operations', that property). Owner and admin pass; cleaner, inspector, finance, a user with no profile and anon get SQLSTATE 42501 'not_allowed'.
-- (As with the message functions, an admin attached to two properties has no single property and is refused.)
--
-- When a job is Late or Failing: NOT invented here. It is the rule the live monitor applies, supabase/functions/job-heartbeat-monitor/logic.ts:
--   interval        job_heartbeats.expected_interval_seconds per job (the monitor's own per-job interval; a value under 60 is "not known", logic.ts:34),
--   reference       last_succeeded_at, else last_started_at (logic.ts:35-36),
--   no_signal       no reference at all (logic.ts:37-39 reports this as JOB_NEVER_SUCCEEDED),
--   failing         consecutive_failures > 0 and the last start is after the last success (logic.ts:41-44, JOB_CONSECUTIVE_FAILURE),
--   late            now - reference > 1.5 x expected interval (logic.ts:42 graceMs, :45; JOB_HEARTBEAT_STALE),
--   interval unknown and the job has reported: ok with interval_known = false (contract), never late or failing.
-- Failing is tested before late, the order the monitor reports them in (logic.ts:47-51). The per-job intervals themselves live in the rows seeded by
-- 20260828000300_job_heartbeats.sql:20-25, 20260921010000_system_verifier_phase1.sql:449-451 and the s82/s94-s97 migrations; this function reads them, it holds none.
-- Findings: public.verifier_findings rows with status 'open' (an acknowledged finding is "known" and is not listed; a resolved one is over). verifier_findings has no numeric id
-- (its primary key is the text 'key', 20260921010000_system_verifier_phase1.sql:30), so each finding carries "key" (text) instead of the contract's bigint "id". Reported to the orchestrator.
-- Findings carry no area (area is null): the verifier does not tag checks by area and none is invented.
-- Detail text is plain words built from numbers and the heartbeat's own last_error_code (a validated A-Z0-9_ code, 20260828000300_job_heartbeats.sql:5-9). It never holds a URL, key, name or message body.
-- Rollback: supabase/rollbacks/20261226_system_status.sql (drops the function).

do $g$
begin
  if to_regclass('public.job_heartbeats') is null or to_regclass('public.verifier_findings') is null then
    raise exception 'system_status: job_heartbeats or verifier_findings is missing' using errcode = '55000';
  end if;
  if to_regprocedure('public.message_caller_property_v1()') is null or to_regprocedure('public.current_staff_authorized(text, uuid)') is null then
    raise exception 'system_status: the 20261225 message_controls gate helpers are missing (apply that release first)' using errcode = '55000';
  end if;
end $g$;

create or replace function public.system_status_v1()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_prop  uuid;
  v_now   timestamptz := now();
  v_jobs  jsonb;
  v_finds jsonb;
begin
  v_prop := public.message_caller_property_v1();
  if v_prop is null or not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;

  with m(job_name, area, name) as (
    -- the one place that names a job and groups it; a job not listed here is shown under 'Other' with its key as a name
    values
      ('turnover-verifier-daily',          'Staff and cleaning',       'Turnover check'),
      ('verify-meter-photo-daily',         'Staff and cleaning',       'Meter photo check'),
      ('expire-cleaning-photos-weekly',    'Staff and cleaning',       'Cleaning photo clean-up'),
      ('guest-messages-hourly',            'Guest messages',           'Guest messages'),
      ('guest-tiers-nightly',              'Bookings and calendar',    'Guest tiers refresh'),
      ('guest-retention-nightly',          'Bookings and calendar',    'Guest data retention'),
      ('id-face-locate',                   'Bookings and calendar',    'ID photo check'),
      ('guest-id-photos-backup',           'Bookings and calendar',    'ID photo backup'),
      ('guest-id-photos-drill',            'Bookings and calendar',    'ID photo restore drill'),
      ('pay-weekly-sweep',                 'Money',                    'Weekly pay sweep'),
      ('system-verifier-hourly',           'Monitoring',               'Hourly system check'),
      ('system-verifier-daily',            'Monitoring',               'Daily system check'),
      ('job-heartbeat-monitor-every-15m',  'Monitoring',               'Job watcher'),
      ('api-governor',                     'Monitoring',               'API usage guard')
  ), j as (
    select h.job_name,
           coalesce(m.area, 'Other') as area,
           coalesce(m.name, initcap(replace(h.job_name, '-', ' '))) as name,
           h.last_succeeded_at, h.last_started_at,
           greatest(h.last_started_at, h.last_succeeded_at) as last_run_at,
           h.consecutive_failures, h.last_error_code,
           (h.expected_interval_seconds is not null and h.expected_interval_seconds >= 60) as interval_known,
           h.expected_interval_seconds,
           coalesce(h.last_succeeded_at, h.last_started_at) as ref
      from public.job_heartbeats h
      left join m on m.job_name = h.job_name
  ), s as (
    select j.*,
           case
             when j.ref is null then 'no_signal'
             when not j.interval_known then 'ok'
             when j.consecutive_failures > 0 and j.last_started_at is not null
                  and (j.last_succeeded_at is null or j.last_started_at > j.last_succeeded_at) then 'failing'
             when extract(epoch from (v_now - j.ref)) > j.expected_interval_seconds * 1.5 then 'late'
             else 'ok'
           end as state
      from j
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'key', s.job_name,
           'area', s.area,
           'name', s.name,
           'state', s.state,
           'last_success_at', s.last_succeeded_at,
           'last_run_at', s.last_run_at,
           'expected_every_minutes', case when s.interval_known then round(s.expected_interval_seconds / 60.0)::int end,
           'interval_known', s.interval_known,
           'detail', case
             when s.state = 'no_signal' then 'Has not reported yet.'
             when s.state = 'failing'   then 'The last run failed ' || s.consecutive_failures || case when s.consecutive_failures = 1 then ' time' else ' times in a row' end
                                             || coalesce(' (code ' || s.last_error_code || ')', '') || '.'
             when s.state = 'late'      then 'No successful run for ' || (extract(epoch from (v_now - s.ref)) / 3600.0)::numeric(10, 1)
                                             || ' hours; expected about every ' || round(s.expected_interval_seconds / 60.0)::int || ' minutes.'
             when not s.interval_known  then 'No expected interval is set for this job, so it is not judged late.'
             else null end
         ) order by s.area, s.name), '[]'::jsonb)
    into v_jobs
    from s;

  select coalesce(jsonb_agg(jsonb_build_object(
           'key', f.key, 'severity', f.severity, 'title', f.title, 'area', null::text, 'opened_at', f.first_seen
         ) order by (f.severity = 'red') desc, f.first_seen, f.key), '[]'::jsonb)
    into v_finds
    from public.verifier_findings f
   where f.status = 'open';

  return jsonb_build_object(
    'generated_at', v_now,
    'jobs', v_jobs,
    'findings', v_finds,
    'counts', jsonb_build_object(
      'ok',            (select count(*) from jsonb_array_elements(v_jobs) x where x ->> 'state' = 'ok'),
      'late',          (select count(*) from jsonb_array_elements(v_jobs) x where x ->> 'state' = 'late'),
      'failing',       (select count(*) from jsonb_array_elements(v_jobs) x where x ->> 'state' = 'failing'),
      'no_signal',     (select count(*) from jsonb_array_elements(v_jobs) x where x ->> 'state' = 'no_signal'),
      'open_findings', jsonb_array_length(v_finds))
  );
end;
$function$;

revoke all on function public.system_status_v1() from public, anon, authenticated, service_role;
grant execute on function public.system_status_v1() to authenticated;
comment on function public.system_status_v1() is 'Staff 3.4.71: read-only System screen. Scheduled-job health (job_heartbeats, the job-heartbeat-monitor rule) and open verifier findings. 42501 not_allowed unless the caller passes the message-controls gate (manage_operations on their one property).';
