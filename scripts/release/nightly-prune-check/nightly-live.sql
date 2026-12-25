-- nightly-live.sql: read-only. What is live of the nightly log clean-up fix (20270209000000), to compare with its file.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'S ledger ' || coalesce((select version || ' ' || name from supabase_migrations.schema_migrations where version = '20270209000000'), 'absent');
select 'S jobs ' || count(*) || ', active ' || count(*) filter (where active) || ', schedule ' || coalesce(string_agg(schedule, '|'), '-') from cron.job where jobname = 'nightly-prune-logs';
select 'S called_at ' || (command like '%reconciliation_log where called_at%') || ', created_at left ' || (command like '%created_at%') || ', telegram line ' || (command like '%telegram_pending where expires_at%') from cron.job where jobname = 'nightly-prune-logs';
rollback;
