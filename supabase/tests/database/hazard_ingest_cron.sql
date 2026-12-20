-- hazard_ingest_cron: release hazard_ingest_cron_20270127 (20270127000000_hazard_ingest_cron.sql). Everything rolls back.
-- Run on a rehearsal restore after the migration is applied. The cron checks skip where pg_cron is absent.
begin;
select plan(7);

select ok(exists (select 1 from public.job_heartbeats where job_name = 'hazard-ingest-10m' and expected_interval_seconds = 1200 and ops_risk = false),
  'the heartbeat row exists: 1200 s, not ops-risk');

set local role service_role;
select lives_ok($$select public.record_job_heartbeat('hazard-ingest-10m', 'failed', 'ALL_SOURCES_FAILED')$$, 'service_role can record ALL_SOURCES_FAILED');
select throws_ok($$select public.record_job_heartbeat('hazard-ingest-10m', 'failed', 'all_sources_failed')$$, '23514', null, 'a lowercase error code is refused by the column check');
reset role;
select ok((select consecutive_failures >= 1 and last_error_code = 'ALL_SOURCES_FAILED' from public.job_heartbeats where job_name = 'hazard-ingest-10m'),
  'the failure is counted with its code');

create function public.test_hazard_ingest_cron_contract() returns setof text language plpgsql as $t$
begin
  if to_regclass('cron.job') is null then
    return query select * from skip(3, 'pg_cron is absent from the rehearsal copy');
    return;
  end if;
  return query select ok((select count(*) = 1 from cron.job where jobname = 'hazard-ingest-10m' and active and schedule = '*/10 * * * *'), 'one active job every 10 minutes');
  return query select ok(exists (select 1 from cron.job where jobname = 'hazard-ingest-10m' and command like '%/functions/v1/hazard-ingest%' and command like '%timeout_milliseconds := 150000%'),
    'it calls hazard-ingest with a 150 s timeout');
  return query select ok(exists (select 1 from cron.job where jobname = 'hazard-ingest-10m' and command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'
    and command !~ 'x-cascade-cron-secret''\s*,\s*''[^(]'), 'it sends the Vault secret, never a literal');
end $t$;
select * from public.test_hazard_ingest_cron_contract();

select * from finish();
rollback;
