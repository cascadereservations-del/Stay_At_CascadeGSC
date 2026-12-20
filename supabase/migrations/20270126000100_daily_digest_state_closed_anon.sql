-- 20270126000100_daily_digest_state_closed_anon.sql
-- daily_digest_state: the anon role can no longer select the daily_digest_state row of public.app_settings. NOT APPLIED. Owner yes 2026-12-20 ("proceed what you assess as best").
-- Rollback: supabase/rollbacks/20270126_hazard_alerts.sql (same release). Test: supabase/tests/database/hazard_alerts.sql.
--
-- Why: the permissive "anon select public" policy is a deny-list by key pattern and daily_digest_state matches none of its patterns, so the public key reads it
-- (verified 2026-12-20 with the publishable key). The row holds booking/guest ids. Only the daily-digest function reads and writes it, with the service role.
-- get_public_settings() is an allow-list without this key (20261207000000_guide_v9_secrets.sql:126), so nothing a guest page uses changes.
-- Kept open on purpose: onground_name and onground_phone (the guest guide shows the on-ground contact to guests).
--
-- Same pattern as 20270125000000 (power_watch_notice): one RESTRICTIVE select policy for anon. A restrictive policy is ANDed with every permissive one.
-- Guard (55000): stops unless public.app_settings exists with row level security enabled. Idempotent: drop policy if exists, then create.
do $g$
begin
  if to_regclass('public.app_settings') is null then
    raise exception 'daily_digest_state: public.app_settings is missing' using errcode = '55000';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.app_settings'::regclass) then
    raise exception 'daily_digest_state: row level security is not enabled on public.app_settings, so a policy would not close the row: enable RLS first' using errcode = '55000';
  end if;
end $g$;

drop policy if exists app_settings_daily_digest_state_closed_anon on public.app_settings;
create policy app_settings_daily_digest_state_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'daily_digest_state');
