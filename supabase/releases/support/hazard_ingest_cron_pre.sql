-- Rehearsal only (CASCADE_REHEARSAL_PRE_SQL for power_watch_notice_closed_anon_20270125); never run on production.
-- A --no-acl restore drops the table and function grants production has; this is the same baseline block the s141 suite carries.
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
grant select on public.app_settings to anon, authenticated;
grant insert, update, delete on public.app_settings to authenticated;
grant execute on function public.get_public_settings() to anon, authenticated;

-- Rehearsal only (guide v9, s137): the restored copy has no pg_cron and no pg_net, so the migration skips the weather-proxy-warm job there. This shim creates the minimum
-- the migration and the forward check touch (cron.job with the columns of pg_cron 1.6, cron.schedule, cron.unschedule, an empty net schema) so the cron branch and the
-- "scheduled, active, once" check actually run. It never touches production. Appended to s136_pre_grants.sql by scripts/recovery/p6/guide-v9-rehearsal.sh (mode cron).
create schema if not exists cron;
create table cron.job (jobid bigserial primary key, schedule text not null, command text not null, nodename text default 'localhost', nodeport int default 5432,
  database text default 'rehearsal', username text default 'postgres', active boolean not null default true, jobname text);
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql as
  $$ insert into cron.job(jobname, schedule, command) values (job_name, schedule, command) returning jobid $$;
create function cron.unschedule(job_id bigint) returns boolean language sql as
  $$ with d as (delete from cron.job where jobid = job_id returning 1) select exists (select 1 from d) $$;
create schema if not exists net;

-- rehearsal only: stand-in vault with a dummy value (never the real secret)
create schema if not exists vault;
create table if not exists vault.decrypted_secrets (name text primary key, decrypted_secret text);
insert into vault.decrypted_secrets values ('cascade_cron_shared_secret', 'rehearsal-dummy') on conflict do nothing;
-- live has these (read 2026-12-20); a --no-acl restore drops them
grant select, insert, update, delete on public.hazard_alerts, public.hazard_sources to service_role;
