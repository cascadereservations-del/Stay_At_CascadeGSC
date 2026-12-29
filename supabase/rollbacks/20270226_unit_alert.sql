-- Rollback of 20270226000000_unit_alert.sql: the server can ask for no push any more; its check goes on and writes "Error alert" in its log.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
drop function if exists public.unit_alert_v1(jsonb);
delete from supabase_migrations.schema_migrations where version = '20270226000000';
commit;
