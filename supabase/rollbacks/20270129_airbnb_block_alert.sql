-- Undo 20270129000000_airbnb_block_alert.sql: stop the hourly job and drop the two functions. Nothing else was changed.
do $$ begin
  if to_regclass('cron.job') is not null and exists (select 1 from cron.job where jobname = 'airbnb-block-alert') then perform cron.unschedule('airbnb-block-alert'); end if;
end $$;
drop function if exists public.airbnb_block_push_v1();
drop function if exists public.airbnb_block_gaps_v1();
