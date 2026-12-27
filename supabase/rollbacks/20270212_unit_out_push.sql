-- Rollback of 20270212000000_unit_out_push.sql: no more "Guest left" and check-out reminder pushes. run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
drop trigger if exists unit_out_push on public.unit_status;
drop function if exists public.unit_out_push_trg();
delete from supabase_migrations.schema_migrations where version = '20270212000000';
commit;
