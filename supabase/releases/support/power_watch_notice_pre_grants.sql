-- Rehearsal only (CASCADE_REHEARSAL_PRE_SQL for power_watch_notice_closed_anon_20270125); never run on production.
-- A --no-acl restore drops the table and function grants production has; this is the same baseline block the s141 suite carries.
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
grant select on public.app_settings to anon, authenticated;
grant insert, update, delete on public.app_settings to authenticated;
grant execute on function public.get_public_settings() to anon, authenticated;
