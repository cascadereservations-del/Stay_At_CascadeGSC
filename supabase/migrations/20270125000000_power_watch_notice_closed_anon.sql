-- 20270125000000_power_watch_notice_closed_anon.sql
-- power_watch_notice: the anon role can no longer select any power_watch_notice:* row of public.app_settings. NOT APPLIED.
-- Rollback: supabase/rollbacks/20270125_power_watch_notice_closed_anon.sql. Release: supabase/releases/power_watch_notice_closed_anon_20270125.release.json. Test: supabase/tests/database/power_watch_notice_closed_anon.sql.
--
-- Why: row level security is the only gate on app_settings (anon and authenticated both hold table privileges). The permissive "anon select public" policy is a deny-list by key pattern
-- and power_watch_notice:% matches none of its patterns. brownout.ts (_shared/cascade-core) writes one row per day with that key prefix, and the row holds guest names, so the public key could read them straight from the table.
-- No row exists today. This closes the gap before the first one is written.
--
-- What changes: one RESTRICTIVE select policy for anon, key not like 'power_watch_notice:%'. A restrictive policy is ANDed with every permissive one, so no permissive policy can reopen the rows.
-- What stays open: every other key anon could read before; the restrictive policies of s127 (bill_schedule) and s141 (wifi_password); authenticated staff reads (app_settings_staff_read);
-- admin writes; service_role (bypasses RLS, so the edge functions that write and read the rows are unchanged); the SECURITY DEFINER functions (they run as the table owner). No table, column, grant or function changes.
--
-- Guard (55000): stops with a clear message unless public.app_settings exists and has row level security enabled (without RLS a policy does nothing, so the rows would still be open).
-- Idempotent: drop policy if exists, then create. The runner wraps the file (no begin/commit here).
do $g$
begin
  if to_regclass('public.app_settings') is null then
    raise exception 'power_watch_notice: public.app_settings is missing' using errcode = '55000';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.app_settings'::regclass) then
    raise exception 'power_watch_notice: row level security is not enabled on public.app_settings, so a policy would not close the rows: enable RLS first' using errcode = '55000';
  end if;
end $g$;

drop policy if exists app_settings_power_watch_notice_closed_anon on public.app_settings;
create policy app_settings_power_watch_notice_closed_anon on public.app_settings as restrictive for select to anon using (key not like 'power_watch_notice:%');
