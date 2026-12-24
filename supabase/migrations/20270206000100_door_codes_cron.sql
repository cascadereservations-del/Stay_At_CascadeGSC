-- 20270206000100_door_codes_cron.sql
-- door-codes: a heartbeat row and a pg_cron job that runs the function every 5 minutes. DRAFT. NOT APPLIED.
-- Apply ONLY after 20270206000000_door_codes.sql is live and the edge function door-codes is deployed (its own release, its own yes).
-- Rollback: supabase/rollbacks/20270206_door_codes_cron.sql. Test: supabase/tests/database/door_codes_cron.sql.
--
-- The function door-codes runs with verify_jwt = false and checks the header x-cascade-cron-secret (CASCADE_CRON_SHARED_SECRET), like hazard-ingest.
-- It calls record_job_heartbeat('door-codes-5m', ...), so the row must exist: the recorder refuses an unknown job name.
-- Heartbeat: expected_interval_seconds = 600 (two runs). ops_risk = false: a missed run only delays a code reaching the lock or an alert
-- (Finance alert only, no OPS alert).
-- Cron job: same pattern as 20270127000000_hazard_ingest_cron.sql. The secret is read from Vault when the job runs and is never written here.
-- pg_net timeout 60000 ms: one run is a few TTLock calls (each with a 20 s limit).
-- Guard (55000): stops unless public.job_heartbeats exists and, where pg_cron exists, the Vault secret is present and not empty.
-- Idempotent: the job is found by name; if it exists it is altered, else it is created. No second job.
-- pg_cron, pg_net and vault are absent from rehearsal copies: the cron block skips there with a notice.
-- No begin/commit: the apply runner wraps this file with its ledger row.

do $g$
begin
  if to_regclass('public.job_heartbeats') is null then
    raise exception 'door-codes cron: public.job_heartbeats is missing' using errcode = '55000';
  end if;
  if to_regprocedure('public.door_codes_tick_v1(timestamptz)') is null then
    raise exception 'door-codes cron: apply 20270206000000_door_codes.sql first' using errcode = '55000';
  end if;
end $g$;

insert into public.job_heartbeats (job_name, expected_interval_seconds, ops_risk, last_succeeded_at)
values ('door-codes-5m', 600, false, now())
on conflict (job_name) do update
set expected_interval_seconds = excluded.expected_interval_seconds,
    ops_risk = excluded.ops_risk,
    updated_at = now();

do $$
declare
  v_id  bigint;
  v_n   int;
  v_cmd text := $cmd$select net.http_post(
        url     := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cascade-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')
        ),
        body    := '{}'::jsonb,
        timeout_milliseconds := 60000
      ) as request_id;$cmd$;
begin
  if to_regclass('cron.job') is null or to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then
    raise notice 'pg_cron, pg_net or vault absent (rehearsal copy) - door-codes-5m job skipped';
    return;
  end if;
  if coalesce((select length(decrypted_secret) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), 0) < 1 then
    raise exception 'vault secret cascade_cron_shared_secret is missing or empty - the job would send an empty header' using errcode = '55000';
  end if;

  execute $q$select count(*)::int from cron.job where jobname = 'door-codes-5m'$q$ into v_n;
  if v_n > 1 then
    raise exception 'more than one pg_cron job named door-codes-5m (%) - read cron.job first', v_n using errcode = '55000';
  end if;
  if v_n = 1 then
    execute $q$select jobid from cron.job where jobname = 'door-codes-5m'$q$ into v_id;
    perform cron.alter_job(v_id, schedule := '*/5 * * * *', command := v_cmd, active := true);
  else
    perform cron.schedule('door-codes-5m', '*/5 * * * *', v_cmd);
  end if;

  -- forward check: one active job, right schedule, sends the Vault secret (never a literal)
  execute $q$select count(*)::int from cron.job where jobname = 'door-codes-5m' and active and schedule = '*/5 * * * *'
            and command like '%/functions/v1/door-codes%' and command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'
            and command !~ 'x-cascade-cron-secret''\s*,\s*''[^(]'$q$ into v_n;
  if v_n <> 1 then
    raise exception 'the door-codes-5m job was not scheduled correctly' using errcode = '55000';
  end if;
end $$;
