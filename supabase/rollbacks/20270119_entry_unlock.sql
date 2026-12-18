-- Rollback for release entry_unlock_20270119 (supabase/migrations/20270119000000_entry_unlock.sql).
-- Drops the eight functions the release added, so no door can be opened through the database any more (the entry-unlock edge function then answers
-- every press with a refusal). The four tables stay, the add-only log above all: it is the record of every press. Roll the Staff app (3.6.0) and the
-- entry-unlock function back first, so nobody sees a button that cannot work. One transaction: a refusal changes nothing.
-- To remove the tables too (only when the release is to be applied again from scratch), see the last comment below.
begin;
do $r$
begin
  if to_regprocedure('public.entry_unlock_gate_v1(uuid,text,uuid)') is null then
    raise exception using errcode = '55000', message = 'entry_unlock rollback: entry_unlock_gate_v1 is missing, so the release is not applied here (nothing to roll back)';
  end if;
end $r$;
drop function public.entry_set_grant_v1(uuid, uuid, text, text);
drop function public.entry_set_paused_v1(uuid, boolean);
drop function public.entry_owner_overview_v1(uuid);
drop function public.entry_unlock_finish_v1(uuid, text, text);
drop function public.entry_unlock_gate_v1(uuid, text, uuid);
drop function public.entry_my_buttons_v1(uuid);
drop function public.entry_role_ok(uuid);
drop function public.entry_person_name(uuid);
do $r$
begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname in ('entry_set_grant_v1', 'entry_set_paused_v1', 'entry_owner_overview_v1', 'entry_unlock_finish_v1',
                    'entry_unlock_gate_v1', 'entry_my_buttons_v1', 'entry_role_ok', 'entry_person_name')) then
    raise exception using errcode = '55000', message = 'entry_unlock rollback: a release function is still there after the drop';
  end if;
end $r$;
commit;
-- Full removal (not part of this rollback; it deletes the press log): drop the four tables and the log guard in one transaction:
--   drop table public.entry_unlock_log, public.entry_grants, public.entry_settings, public.entry_points; drop function public.entry_unlock_log_guard();
-- then delete the ledger row version 20270119000000.
