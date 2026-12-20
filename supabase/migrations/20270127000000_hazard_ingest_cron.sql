-- 20270127000000_hazard_ingest_cron.sql
-- hazard-ingest: a heartbeat row and a pg_cron job that runs the function every 10 minutes. NOT APPLIED.
-- Rollback: supabase/rollbacks/20270127_hazard_ingest_cron.sql (same release). Test: supabase/tests/database/hazard_ingest_cron.sql.
--
-- The function hazard-ingest is live (verify_jwt = false). It checks the header x-cascade-cron-secret (CASCADE_CRON_SHARED_SECRET).
-- It calls record_job_heartbeat('hazard-ingest-10m', ...), so the row must exist: the recorder refuses an unknown job name.
-- Heartbeat: expected_interval_seconds = 1200 (two runs). job-heartbeat-monitor treats a job as stale after 1.5 x the interval (30 min),
-- so one late or slow run (up to about 150 s) raises no alert. ops_risk = false: a missed run only delays public hazard copies
-- (Finance alert only, no OPS alert). Same style as guest-messages-hourly (2 x its schedule).
-- Cron job: same pattern as 20260909160000 and 20261016000000. The project URL is written in the command like those jobs.
-- The secret is read from Vault when the job runs and is never written here. No Authorization header (verify_jwt = false).
-- pg_net timeout 150000 ms: the function can run about 140 s (pg_net default is 5 s).
-- Guard (55000): stops unless public.job_heartbeats exists and, where pg_cron exists, the Vault secret is present and not empty.
-- Idempotent: the job is found by name; if it exists it is altered, else it is created. No second job.
-- pg_cron, pg_net and vault are absent from rehearsal copies: the cron block skips there with a notice.
-- No begin/commit: the apply runner wraps this file with its ledger row.

do $g$
begin
  if to_regclass('public.job_heartbeats') is null then
    raise exception 'hazard-ingest cron: public.job_heartbeats is missing' using errcode = '55000';
  end if;
end $g$;

insert into public.job_heartbeats (job_name, expected_interval_seconds, ops_risk, last_succeeded_at)
values ('hazard-ingest-10m', 1200, false, now())
on conflict (job_name) do update
set expected_interval_seconds = excluded.expected_interval_seconds,
    ops_risk = excluded.ops_risk,
    updated_at = now();

do $$
declare
  v_id  bigint;
  v_n   int;
  v_cmd text := $cmd$select net.http_post(
        url     := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/hazard-ingest',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cascade-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')
        ),
        body    := '{}'::jsonb,
        timeout_milliseconds := 150000
      ) as request_id;$cmd$;
begin
  if to_regclass('cron.job') is null or to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then
    raise notice 'pg_cron, pg_net or vault absent (rehearsal copy) - hazard-ingest-10m job skipped';
    return;
  end if;
  if coalesce((select length(decrypted_secret) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), 0) < 1 then
    raise exception 'vault secret cascade_cron_shared_secret is missing or empty - the job would send an empty header' using errcode = '55000';
  end if;

  execute $q$select count(*)::int from cron.job where jobname = 'hazard-ingest-10m'$q$ into v_n;
  if v_n > 1 then
    raise exception 'more than one pg_cron job named hazard-ingest-10m (%) - read cron.job first', v_n using errcode = '55000';
  end if;
  if v_n = 1 then
    execute $q$select jobid from cron.job where jobname = 'hazard-ingest-10m'$q$ into v_id;
    perform cron.alter_job(v_id, schedule := '*/10 * * * *', command := v_cmd, active := true);
  else
    perform cron.schedule('hazard-ingest-10m', '*/10 * * * *', v_cmd);
  end if;

  -- forward check: one active job, right schedule, sends the Vault secret (never a literal)
  execute $q$select count(*)::int from cron.job where jobname = 'hazard-ingest-10m' and active and schedule = '*/10 * * * *'
            and command like '%/functions/v1/hazard-ingest%' and command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'
            and command !~ 'x-cascade-cron-secret''\s*,\s*''[^(]'$q$ into v_n;
  if v_n <> 1 then
    raise exception 'the hazard-ingest-10m job was not scheduled correctly' using errcode = '55000';
  end if;
end $$;
