-- rollback_20270125_power_watch_notice_closed_anon.sql: removes the one restrictive policy 20270125000000_power_watch_notice_closed_anon.sql added. Idempotent (a second run changes nothing).
-- After it, anon can read power_watch_notice:* rows again (the permissive "anon select public" policy does not exclude them): run it only if the lock breaks something that cannot wait.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
drop policy if exists app_settings_power_watch_notice_closed_anon on public.app_settings;
commit;
