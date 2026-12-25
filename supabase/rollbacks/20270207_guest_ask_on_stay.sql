-- rollback_20270207_guest_ask_on_stay.sql: undoes 20270207000050_guest_ask_on_stay.sql. Idempotent.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
-- The requests already on a stay stay there as ordinary guest requests (their channel goes from 'site' to none); nothing a guest asked for is lost.
begin;
drop trigger if exists calendar_guest_ask on public.calendar_events;
drop function if exists public.fn_calendar_guest_ask();
drop function if exists public.guest_ask_to_stay_v1(uuid, text, boolean);
drop function if exists public.guest_site_ask_v1(text);
drop index if exists public.item_requests_site_uq;
update public.item_requests set channel = null where channel = 'site';
alter table public.item_requests drop constraint if exists item_requests_channel_check;
alter table public.item_requests add constraint item_requests_channel_check check (channel is null or channel in ('airbnb', 'messenger', 'call'));
comment on column public.item_requests.channel is 's138: where the guest asked (airbnb, messenger, call), or null. Staff requests: null.';
commit;
