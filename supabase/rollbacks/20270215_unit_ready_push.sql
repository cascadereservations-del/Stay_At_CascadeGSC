-- Rollback of 20270215000000_unit_ready_push.sql: no more "room is not marked ready" reminders. run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
do $cron$ begin
  if to_regclass('cron.job') is not null and exists (select 1 from cron.job where jobname = 'unit-ready-5m') then perform cron.unschedule('unit-ready-5m'); end if;
end $cron$;
drop function if exists public.unit_ready_push_v1(timestamptz);
drop function if exists public.unit_ready_due_v1(uuid, timestamptz);
delete from supabase_migrations.schema_migrations where version = '20270215000000';
commit;
