-- 20270207000100_staff_alerts_cron.sql
-- staff-alerts: a heartbeat row and a pg_cron job that runs the function every 5 minutes. DRAFT. NOT APPLIED.
-- THIS IS THE SWITCH: from its first run the older senders stay quiet about what Do now has taken over (staff_alerts_live_v1 reads this heartbeat).
-- Apply ONLY after 20270207000000_staff_alerts.sql is live, the edge function staff-alerts is deployed, and the Staff app release that shows Do now is live.
-- Rollback: supabase/rollbacks/20270207_staff_alerts_cron.sql (the older pushes are back by themselves within 15 minutes). Test: supabase/tests/database/staff_alerts_cron.sql.
--
-- The function runs with verify_jwt = false and checks the header x-cascade-cron-secret, like door-codes. ops_risk = true: when this job stops, nobody hears
-- about a locked-out guest a second time, so job-heartbeat-monitor tells the team. Same cron pattern as 20270206000100_door_codes_cron.sql: the secret is read
-- from Vault when the job runs and is never written here; pg_cron, pg_net and vault are absent from rehearsal copies, where the cron block skips with a notice.
-- No begin/commit: the apply runner wraps this file with its ledger row.

do $g$
begin
  if to_regclass('public.job_heartbeats') is null then
    raise exception 'staff alerts cron: public.job_heartbeats is missing' using errcode = '55000';
  end if;
  if to_regprocedure('public.staff_alerts_tick_v1(timestamptz)') is null then
    raise exception 'staff alerts cron: apply 20270207000000_staff_alerts.sql first' using errcode = '55000';
  end if;
end $g$;

insert into public.job_heartbeats (job_name, expected_interval_seconds, ops_risk, last_succeeded_at)
values ('staff-alerts-5m', 600, true, now())
on conflict (job_name) do update
set expected_interval_seconds = excluded.expected_interval_seconds,
    ops_risk = excluded.ops_risk,
    updated_at = now();

do $$
declare
  v_id  bigint;
  v_n   int;
  v_cmd text := $cmd$select net.http_post(
        url     := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/staff-alerts',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cascade-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')
        ),
        body    := '{}'::jsonb,
        timeout_milliseconds := 60000
      ) as request_id;$cmd$;
begin
  if to_regclass('cron.job') is null or to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then
    raise notice 'pg_cron, pg_net or vault absent (rehearsal copy) - staff-alerts-5m job skipped';
    return;
  end if;
  if coalesce((select length(decrypted_secret) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), 0) < 1 then
    raise exception 'vault secret cascade_cron_shared_secret is missing or empty - the job would send an empty header' using errcode = '55000';
  end if;

  execute $q$select count(*)::int from cron.job where jobname = 'staff-alerts-5m'$q$ into v_n;
  if v_n > 1 then
    raise exception 'more than one pg_cron job named staff-alerts-5m (%) - read cron.job first', v_n using errcode = '55000';
  end if;
  if v_n = 1 then
    execute $q$select jobid from cron.job where jobname = 'staff-alerts-5m'$q$ into v_id;
    perform cron.alter_job(v_id, schedule := '*/5 * * * *', command := v_cmd, active := true);
  else
    perform cron.schedule('staff-alerts-5m', '*/5 * * * *', v_cmd);
  end if;

  -- forward check: one active job, right schedule, sends the Vault secret (never a literal)
  execute $q$select count(*)::int from cron.job where jobname = 'staff-alerts-5m' and active and schedule = '*/5 * * * *'
            and command like '%/functions/v1/staff-alerts%' and command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'
            and command !~ 'x-cascade-cron-secret''\s*,\s*''[^(]'$q$ into v_n;
  if v_n <> 1 then
    raise exception 'the staff-alerts-5m job was not scheduled correctly' using errcode = '55000';
  end if;
end $$;
