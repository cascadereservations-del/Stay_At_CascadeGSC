-- door_codes_cron: 20270206000100_door_codes_cron.sql. Everything rolls back. The cron checks skip where pg_cron is absent (rehearsal copies).
begin;
select plan(4);

select ok(exists (select 1 from public.job_heartbeats where job_name = 'door-codes-5m' and expected_interval_seconds = 600
             and ops_risk = (select (value ->> 'lock_writes')::boolean from public.app_settings where key = 'door_codes')),
  'the heartbeat row exists: 600 s, ops-risk only while the job writes the lock');

create function public.test_door_codes_cron_contract() returns setof text language plpgsql as $t$
begin
  if to_regclass('cron.job') is null then
    return query select * from skip(3, 'pg_cron is absent from the rehearsal copy');
    return;
  end if;
  return query select ok((select count(*) = 1 from cron.job where jobname = 'door-codes-5m' and active and schedule = '*/5 * * * *'), 'one active job every 5 minutes');
  return query select ok(exists (select 1 from cron.job where jobname = 'door-codes-5m' and command like '%/functions/v1/door-codes%' and command like '%timeout_milliseconds := 60000%'),
    'it calls door-codes with a 60 s timeout');
  return query select ok(exists (select 1 from cron.job where jobname = 'door-codes-5m' and command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'
    and command !~ 'x-cascade-cron-secret''\s*,\s*''[^(]'), 'it sends the Vault secret, never a literal');
end $t$;
select * from public.test_door_codes_cron_contract();

select * from finish();
rollback;
