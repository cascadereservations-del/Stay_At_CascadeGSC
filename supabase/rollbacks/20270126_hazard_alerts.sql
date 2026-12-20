-- rollback_20270126_hazard_alerts.sql: undoes release hazard_alerts_20270126 (20270126000000_hazard_alerts.sql and 20270126000100_daily_digest_state_closed_anon.sql). Idempotent.
-- Drops public.hazard_alerts and public.hazard_sources WITH THEIR ROWS (hazard rows are a copy of public feeds; hazard-ingest refills them on its next run once the tables exist again).
-- Stop hazard-ingest's cron first if it is scheduled (lane L3), or its runs fail until the tables return. weather-proxy v8 treats a failed read as an empty list.
-- After it, anon can read daily_digest_state again. run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
drop policy if exists app_settings_daily_digest_state_closed_anon on public.app_settings;
drop table if exists public.hazard_alerts;
drop table if exists public.hazard_sources;
commit;
