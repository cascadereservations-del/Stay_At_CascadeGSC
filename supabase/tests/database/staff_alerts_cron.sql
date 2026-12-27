-- staff_alerts_cron: 20270207000100_staff_alerts_cron.sql. Everything rolls back. The cron checks skip where pg_cron is absent (rehearsal copies).
begin;
select plan(4);

select ok(exists (select 1 from public.job_heartbeats where job_name = 'staff-alerts-5m' and expected_interval_seconds = 600 and ops_risk = true),
  'the heartbeat row exists: 600 s, ops-risk');

create function public.test_staff_alerts_cron_contract() returns setof text language plpgsql as $t$
begin
  if to_regclass('cron.job') is null then
    return query select * from skip(3, 'pg_cron is absent from the rehearsal copy');
    return;
  end if;
  return query select ok((select count(*) = 1 from cron.job where jobname = 'staff-alerts-5m' and active and schedule = '*/5 * * * *'), 'one active job every 5 minutes');
  return query select ok(exists (select 1 from cron.job where jobname = 'staff-alerts-5m' and command like '%/functions/v1/staff-alerts%' and command like '%timeout_milliseconds := 60000%'),
    'it calls staff-alerts with a 60 s timeout');
  return query select ok(exists (select 1 from cron.job where jobname = 'staff-alerts-5m' and command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'
    and command !~ 'x-cascade-cron-secret''\s*,\s*''[^(]'), 'it sends the Vault secret, never a literal');
end $t$;
select * from public.test_staff_alerts_cron_contract();

select * from finish();
rollback;
