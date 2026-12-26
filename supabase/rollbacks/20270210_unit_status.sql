-- Undoes release unit_status_20270210: removes the unit page functions and tables. The unit report is one live row and the taps are notes: nothing else reads them.
-- Turn off the Home Assistant link first (it only gets an error each minute if you do not). run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
drop function if exists public.unit_tap_v1(text, bigint);
drop function if exists public.unit_status_v1();
drop function if exists public.unit_status_at_v1(uuid, text, timestamptz);
drop function if exists public.unit_caller_v1();
drop function if exists public.unit_sync_v1(jsonb);
drop function if exists public.unit_planned_cut_v1(uuid, timestamptz);
drop function if exists public.unit_stay_times_v1(uuid, timestamptz);
drop table if exists public.unit_taps;
drop table if exists public.unit_status;
drop table if exists public.unit_link;
commit;
