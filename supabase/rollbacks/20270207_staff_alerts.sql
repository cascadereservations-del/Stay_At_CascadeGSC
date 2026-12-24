-- Compensating rollback for staff_alerts_20270207. Every function of the release goes; nothing existing was changed, so nothing is put back.
-- The table is dropped when empty. When it holds rows it stays, closed to everyone (nothing reads it once the functions are gone, and a re-apply finds it again).
-- The app_settings row staff_alerts stays (nothing reads it); its anon policy goes. Tasks that closed by themselves stay closed: their cause was gone.
-- Roll back the Staff app, the sender and its cron job first, when those are live.
begin;

drop function if exists public.staff_alerts_v1();
drop function if exists public.staff_alert_take_v1(uuid, boolean);
drop function if exists public.staff_alert_sorted_v1(uuid, text);
drop function if exists public.staff_alerts_tick_v1(timestamptz);
drop function if exists public.staff_alerts_report_v1(jsonb, timestamptz);
drop function if exists public.staff_alert_push_v1(text, uuid[], timestamptz, uuid);
drop function if exists public.staff_alert_recipients_v1(text, uuid);
drop function if exists public.staff_alerts_waiting_v1(uuid, timestamptz);
drop function if exists public.staff_alerts_tasks_clear_v1(timestamptz);
drop function if exists public.staff_alerts_sync_v1(timestamptz);
drop function if exists public.staff_alert_fixed_v1(uuid, text, text, boolean, timestamptz);
drop function if exists public.staff_alert_causes_v1(timestamptz);
drop function if exists public.staff_alert_feed_fresh_v1(uuid, timestamptz);
drop function if exists public.staff_alert_guest_today_v1(uuid, timestamptz);

drop policy if exists app_settings_staff_alerts_closed_anon on public.app_settings;

do $r$
begin
  if to_regclass('public.staff_alerts') is not null and not exists (select 1 from public.staff_alerts) then drop table public.staff_alerts; end if;
end $r$;

commit;
