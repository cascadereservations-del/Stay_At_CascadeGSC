-- cleaning_alert_cron_sig_20270118: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270118000000_cleaning_alert_cron_sig.sql (Stay_At_CascadeGSC PR #94). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (10 rows).
-- No secret is selected: the Vault secret is only measured (length > 0), never returned.

with
  has as (
    select to_regclass('cron.job') is not null as cron, to_regnamespace('net') is not null as net,
           to_regclass('vault.decrypted_secrets') is not null as vault
  ),
  jobs as (
    select j.jobid, j.jobname, j.schedule, j.active, j.command
      from cron.job j
     where j.command like '%/functions/v1/missed-cleaning-alert%'
  ),
  signed_others as (
    select string_agg(j.jobname, ', ' order by j.jobname) as names, count(*) as n
      from cron.job j
     where j.command like '%cascade_cron_shared_secret%' and j.command not like '%/functions/v1/missed-cleaning-alert%'
  ),
  checks(seq, name, ok, detail) as (
    select 1, 'stay_times_fees is applied (ledger 20270117000000)',
           exists (select 1 from supabase_migrations.schema_migrations where version = '20270117000000'), 'the release this one follows'
    union all
    select 2, 'cleaning_alert_cron_sig is not applied yet (ledger 20270118000000)',
           not exists (select 1 from supabase_migrations.schema_migrations where version = '20270118000000'), case when exists (select 1 from supabase_migrations.schema_migrations where version = '20270118000000') then 'ledger row present' else 'no ledger row' end
    union all
    select 3, 'pg_cron, pg_net and vault are present',
           (select cron and net and vault from has),
           (select 'cron.job ' || cron::text || ', net ' || net::text || ', vault.decrypted_secrets ' || vault::text from has)
    union all
    select 4, 'the Vault secret cascade_cron_shared_secret is present and not empty (value not read out)',
           coalesce((select count(*) = 1 and bool_and(length(decrypted_secret) > 0) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), false),
           (select count(*)::text || ' row(s)' from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')
    union all
    select 5, 'exactly one pg_cron job calls missed-cleaning-alert',
           (select count(*) = 1 from jobs),
           coalesce((select string_agg('jobid ' || jobid || ' ' || coalesce(jobname, '(no name)') || ' at ' || schedule, '; ') from jobs), 'none')
    union all
    select 6, 'that job is active',
           coalesce((select bool_and(active) from jobs), false),
           coalesce((select string_agg('active ' || active::text, '; ') from jobs), 'no job')
    union all
    select 7, 'that job does not send the cron secret yet',
           coalesce((select bool_and(command not like '%x-cascade-cron-secret%') from jobs), false),
           coalesce((select string_agg(case when command like '%x-cascade-cron-secret%' then 'already sends it' else 'sends no secret' end, '; ') from jobs), 'no job')
    union all
    select 8, 'its url names the function (the migration carries it over)',
           coalesce((select bool_and(command ~ $re$url\s*:=\s*'https://[^']*/functions/v1/missed-cleaning-alert$re$) from jobs), false),
           coalesce((select string_agg(case when command like '%net.http_post%' then 'net.http_post' when command like '%net.http_get%' then 'net.http_get' else 'other call' end
                                       || ', Authorization ' || (command like '%Authorization%')::text || ', ' || length(command) || ' chars, md5 ' || left(md5(command), 8), '; ') from jobs), 'no job')
    union all
    select 9, 'other pg_cron jobs already send the same Vault secret (it is in use, no new secret)',
           (select n >= 1 from signed_others),
           coalesce((select names from signed_others), 'none')
    union all
    select 10, 'missed-cleaning-alert has its job_heartbeats row (read it again after the next 00:00 UTC run)',
           exists (select 1 from public.job_heartbeats where job_name = 'missed-cleaning-alert'),
           coalesce((select 'last succeeded ' || coalesce(to_char(last_succeeded_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC', 'never')
                       from public.job_heartbeats where job_name = 'missed-cleaning-alert'), 'no row')
  )
select name, ok, detail from checks order by seq;
