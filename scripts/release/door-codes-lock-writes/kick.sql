-- kick.sql: a copy of release/door-code-guest-card gc-kick.sql (7f41a471), word for word below this header. It asks for ONE door-codes run now, exactly as
-- the pg_cron job door-codes-5m does every 5 minutes (the same address, the same header with the cron secret read from Vault inside the database; the
-- secret is never printed). Prints the request id only. Waiting for the next 5-minute run is just as good. Read the answer with after.sql 30 s later.
begin;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'K request ' || net.http_post(
        url     := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cascade-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')
        ),
        body    := '{}'::jsonb,
        timeout_milliseconds := 60000
      );
commit;
