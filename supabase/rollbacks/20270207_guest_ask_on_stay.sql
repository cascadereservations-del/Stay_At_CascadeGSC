-- rollback_20270207_guest_ask_on_stay.sql: undoes 20270207000050_guest_ask_on_stay.sql. Idempotent.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
-- The requests already on a stay stay there: nothing a guest asked for is lost. The channel 'site' and its index stay too, so applying the migration again adds no second
-- request; an older app shows such a request as an ordinary guest request.
begin;
drop trigger if exists calendar_guest_ask on public.calendar_events;
drop function if exists public.fn_calendar_guest_ask();
drop function if exists public.guest_ask_to_stay_v1(uuid, text, boolean);
drop function if exists public.guest_site_ask_v1(text);
commit;
