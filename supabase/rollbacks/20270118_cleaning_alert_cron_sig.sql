-- Compensating rollback for release cleaning_alert_cron_sig_20270118.
-- The normal rollback is to redeploy the previous missed-cleaning-alert (v3, the PR #92 build): an old function ignores the
-- extra header, so the cron wiring can stay. This script is only for putting the job back to sending no secret header: it strips
-- the x-cascade-cron-secret entry from the job's current command and keeps its jobid, schedule, active flag, url, Authorization,
-- body and timeout. With missed-cleaning-alert v4 still deployed the job then gets 401 and no alert is sent, so redeploy v3 FIRST.
-- It refuses (55000) when more than one job calls the function; it does nothing (notice) where pg_cron is absent or the job
-- does not sign its call. Its own begin/commit.
begin;
do $$
declare
  v_id  bigint;
  v_cmd text;
  v_n   int;
begin
  if to_regclass('cron.job') is null then
    raise notice 'pg_cron absent - nothing to roll back';
    return;
  end if;
  execute $q$select count(*)::int from cron.job where command like '%/functions/v1/missed-cleaning-alert%'$q$ into v_n;
  if v_n = 0 then
    raise notice 'no pg_cron job calls missed-cleaning-alert - nothing to roll back';
    return;
  end if;
  if v_n > 1 then
    raise exception 'more than one pg_cron job calls missed-cleaning-alert (%) - read cron.job first', v_n using errcode = '55000';
  end if;
  execute $q$select jobid, command from cron.job where command like '%/functions/v1/missed-cleaning-alert%'$q$ into v_id, v_cmd;
  if v_cmd not like '%cascade_cron_shared_secret%' then
    raise notice 'the missed-cleaning-alert job (jobid %) does not sign its call - nothing to roll back', v_id;
    return;
  end if;
  perform cron.alter_job(v_id, command := regexp_replace(v_cmd,
    $re$,\s*'x-cascade-cron-secret',\s*\(select decrypted_secret from vault\.decrypted_secrets where name = 'cascade_cron_shared_secret'\)$re$, ''));
  execute $q$select count(*)::int from cron.job where jobid = $1 and command not like '%x-cascade-cron-secret%' and command like '%/functions/v1/missed-cleaning-alert%'$q$
    into v_n using v_id;
  if v_n <> 1 then
    raise exception 'the missed-cleaning-alert job (jobid %) still carries the header', v_id using errcode = '55000';
  end if;
end $$;
commit;
