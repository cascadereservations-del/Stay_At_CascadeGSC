-- gw-dry.sql: asks the LIVE guest-messages for ONE dry run (?dry=1), with the same header the hourly job sends (the cron secret is read from Vault inside the
-- database and never printed). A dry run lists what is due and how each would go (channel, hold); it sends nothing, writes no message log row, makes no
-- private link and sends no Telegram card (index.ts: every "if (dry)" stop comes before the once-only lock and before any send). The only write is the
-- job's own heartbeat (started, succeeded), the same as every hourly run. Prints the request id only; gw-dry-read.sql reads the answer.
begin;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'K request ' || net.http_post(
        url     := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/guest-messages?dry=1',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cascade-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')
        ),
        body    := '{}'::jsonb,
        timeout_milliseconds := 60000
      );
commit;
