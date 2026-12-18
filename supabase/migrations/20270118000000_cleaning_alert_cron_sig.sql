-- cleaning_alert_cron_sig_20270118: the pg_cron job that calls missed-cleaning-alert now signs its call.
-- missed-cleaning-alert v4 (codex/cascade-waves-0-1-sol, PR stacked on #92) requires the x-cascade-cron-secret header
-- (CASCADE_CRON_SHARED_SECRET, constant-time cronAuthFailure, fails closed when unset); until now any POST could send OPS
-- Telegram alerts and open Follow-ups tasks. Its only caller is its own pg_cron job (runbook heartbeat-stale: id 7, 00:00 UTC
-- = 08:00 Manila; created by hand before the migration history, so its exact command is read here, not assumed).
-- This migration re-points that job so it also sends the Vault secret 'cascade_cron_shared_secret', read when the job runs and
-- never written here: the same pattern as release-expired-holds-hourly (20261007150000) and rain-alert-2h (20261016000000).
-- No new secret: the Vault secret and the edge secret already exist and are used by those jobs.
-- ORDER: apply this FIRST, then deploy missed-cleaning-alert v4. The old function ignores the extra header; the new function
-- without it is a 401 and no alert.
-- What changes: only the job's command (cron.alter_job keeps its jobid, jobname, schedule and active flag). The job is found by
-- the function it calls, not by name. Its live url, Authorization value and body are carried over when present (the function
-- reads neither the body nor the Authorization); the call becomes net.http_post with a 60 s timeout (pg_net's default is 5 s).
-- A job that already reads the Vault secret is left alone (re-runnable). No table, column or function change.
-- pg_cron, pg_net and vault are absent from rehearsal and CI copies: the block skips there with a notice.
-- No begin/commit: the apply runner wraps this file with its ledger row.

do $$
declare
  v_id     bigint;
  v_cmd    text;
  v_n      int;
  v_url    text;
  v_auth   text;
  v_body   text;
  v_new    text;
begin
  if to_regclass('cron.job') is null or to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then
    raise notice 'pg_cron, pg_net or vault absent (rehearsal copy) - missed-cleaning-alert job signing skipped';
    return;
  end if;
  if coalesce((select length(decrypted_secret) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), 0) < 1 then
    raise exception 'vault secret cascade_cron_shared_secret is missing or empty - the job would send an empty header' using errcode = '55000';
  end if;

  execute $q$select count(*)::int from cron.job where command like '%/functions/v1/missed-cleaning-alert%'$q$ into v_n;
  if v_n <> 1 then
    raise exception 'expected exactly one pg_cron job calling missed-cleaning-alert, found % - read cron.job before going on', v_n using errcode = '55000';
  end if;
  execute $q$select jobid, command from cron.job where command like '%/functions/v1/missed-cleaning-alert%'$q$ into v_id, v_cmd;

  if v_cmd like '%cascade_cron_shared_secret%' then
    raise notice 'the missed-cleaning-alert job (jobid %) already signs its call', v_id;
    return;
  end if;

  -- Carried over from the live command when present: the url (must name the function), the Authorization value and a jsonb body.
  v_url  := coalesce(substring(v_cmd from $re$url\s*:=\s*'(https://[^']*/functions/v1/missed-cleaning-alert[^']*)'$re$),
                     'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/missed-cleaning-alert');
  v_auth := coalesce(substring(v_cmd from $re$'Authorization'\s*,\s*'([^']+)'$re$),
                     substring(v_cmd from $re$"Authorization"\s*:\s*"([^"]+)"$re$));
  v_body := coalesce(substring(v_cmd from $re$body\s*:=\s*'(\{[^']*\})'\s*::\s*jsonb$re$), '{}');
  if v_url ~ '[''\\]' or coalesce(v_auth, '') ~ '[''\\]' then
    raise exception 'the live missed-cleaning-alert job command could not be read safely' using errcode = '55000';
  end if;

  v_new := format($cmd$select net.http_post(
        url     := %1$L,
        headers := jsonb_build_object(
          'Content-Type', 'application/json',%2$s
          'x-cascade-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')
        ),
        body    := %3$L::jsonb,
        timeout_milliseconds := 60000
      ) as request_id;$cmd$,
    v_url,
    case when v_auth is null then '' else format(E'\n          ''Authorization'', %L,', v_auth) end,
    v_body);

  perform cron.alter_job(v_id, command := v_new);

  -- forward check: still one active job on the same jobid, unchanged schedule, now sending the Vault secret (never a literal)
  execute $q$select count(*)::int from cron.job where jobid = $1 and command like '%/functions/v1/missed-cleaning-alert%'
            and command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'
            and command !~ 'x-cascade-cron-secret''\s*,\s*''[^(]'$q$ into v_n using v_id;
  if v_n <> 1 then
    raise exception 'the missed-cleaning-alert job (jobid %) was not re-pointed', v_id using errcode = '55000';
  end if;
  raise notice 'missed-cleaning-alert job (jobid %) now sends x-cascade-cron-secret from Vault', v_id;
end $$;
