-- nightly_prune_fix: release nightly_prune_fix_20270209. Runs the job's real command on a rehearsal copy. Everything rolls back.
-- Needs supabase/releases/support/nightly_prune_fix_pre.sql; skips where pg_cron is absent.
begin;
select plan(9);

create function public.test_nightly_prune_fix() returns setof text language plpgsql as $t$
declare
  v_cmd text;
  v_recon_new bigint; v_sync_new bigint;
begin
  if to_regclass('cron.job') is null then
    return query select * from skip(9, 'pg_cron is absent from the rehearsal copy');
    return;
  end if;
  select command into v_cmd from cron.job where jobname = 'nightly-prune-logs' and active and schedule = '0 17 * * *' and jobid = 18;
  return query select is(md5(v_cmd), '91226ca16952f24434f2f6d462d6739d', 'the same active job has the reviewed command');

  insert into public.reconciliation_log (confirmation_code, action, result, called_at) values
    ('PRUNE_OLD', 'test', 'test', now() - interval '91 days'), ('PRUNE_NEW', 'test', 'test', now() - interval '89 days');
  insert into cron.job_run_details (jobid, status, end_time) values (1, 'old', now() - interval '91 days'), (1, 'new', now() - interval '89 days');
  select count(*) into v_recon_new from public.reconciliation_log where called_at >= now() - interval '90 days';
  select count(*) into v_sync_new from public.calendar_sync_log where synced_at >= now() - interval '90 days';

  return query select throws_ok(replace(v_cmd, 'reconciliation_log where called_at', 'reconciliation_log where created_at'), '42703', null, 'the old command fails (the bug)');
  return query select lives_ok(v_cmd, 'the fixed command runs to the end');
  return query select is((select count(*) from public.reconciliation_log where called_at < now() - interval '90 days'), 0::bigint, 'no reconciliation row older than 90 days is left');
  return query select is((select count(*) from public.reconciliation_log), v_recon_new, 'every reconciliation row of the last 90 days is kept');
  return query select is((select count(*) from public.calendar_sync_log where synced_at < now() - interval '90 days'), 0::bigint, 'no sync row older than 90 days is left');
  return query select is((select count(*) from public.calendar_sync_log), v_sync_new, 'every sync row of the last 90 days is kept');
  return query select is((select string_agg(status, ',') from cron.job_run_details), 'new', 'only the recent run record is kept');
  return query select is((select count(*) from public.telegram_pending where expires_at < now() - interval '1 day'), 0::bigint, 'no long-expired prompt is left');
end $t$;
select * from public.test_nightly_prune_fix();

select * from finish();
rollback;
