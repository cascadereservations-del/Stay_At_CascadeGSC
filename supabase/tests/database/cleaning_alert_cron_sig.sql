-- cleaning_alert_cron_sig_20270118 (migration 20270118000000): the one pg_cron job that calls missed-cleaning-alert sends the Vault
-- cron secret. pg_cron is absent from the schema-only recovery baseline, so every check skips there. Inside begin/rollback.
begin;
select plan(8);

create function public.test_cleaning_alert_cron_sig() returns setof text language plpgsql as $t$
declare c text;
begin
  if to_regclass('cron.job') is null or to_regclass('vault.decrypted_secrets') is null then
    return query select * from skip(8, 'pg_cron or vault is absent from the schema-only recovery baseline');
    return;
  end if;
  return query select is((select count(*)::int from cron.job where command like '%/functions/v1/missed-cleaning-alert%'), 1,
    'exactly one pg_cron job calls missed-cleaning-alert');
  c := (select command from cron.job where command like '%/functions/v1/missed-cleaning-alert%' limit 1);
  return query select ok((select active from cron.job where command like '%/functions/v1/missed-cleaning-alert%' limit 1), 'the job is active');
  return query select ok(c like '%net.http_post(%', 'the job POSTs through pg_net');
  return query select ok(c ~ $re$url\s*:=\s*'https://[^']*/functions/v1/missed-cleaning-alert'$re$, 'the url names missed-cleaning-alert');
  return query select ok(c like '%''x-cascade-cron-secret'', (select decrypted_secret from vault.decrypted_secrets where name = ''cascade_cron_shared_secret'')%',
    'the job sends x-cascade-cron-secret read from Vault cascade_cron_shared_secret at run time');
  return query select ok(c !~ $re$x-cascade-cron-secret'\s*,\s*'[^(]$re$, 'the secret is never written into the command');
  return query select ok(c like '%timeout_milliseconds := 60000%', 'the call waits up to 60 s');
  return query select ok(coalesce((select length(decrypted_secret) > 0 from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), false),
    'the Vault secret cascade_cron_shared_secret is present and not empty');
end $t$;
select * from public.test_cleaning_alert_cron_sig();
drop function public.test_cleaning_alert_cron_sig();

select * from finish();
rollback;
