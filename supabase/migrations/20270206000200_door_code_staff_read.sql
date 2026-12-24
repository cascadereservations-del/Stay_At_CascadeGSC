-- door_code_staff_read_20270206: the cleaner sees the door code on the guest card, for the stay in the house now and the next arrival only.
-- Owner, 24 Dec 2026: "note staff should also see the door code for them to be able to test and assist the guest if needed".
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_code_staff_read.sql. pgTAP: supabase/tests/database/door_code_staff_read.sql.
--
-- WHAT IT ADDS (one new function; nothing existing changes)
--   staff_door_code_peek_v1(p_stay_uid text) -> jsonb, view only, for the cleaner role (registered staff; by role, never by name):
--     {ok, slot ('now'|'next'), code, lock_status ('pending'|'on_lock'|'failed'|null), lock_writes, tested, sent, sends_itself, required}
--     only for the two stays the app's guest cards show: staff_current_next_stays_v1 (the stay in the house now by the clock, checked in and not yet
--     checked out; the next confirmed stay still to arrive). Any other stay answers {ok:false, reason:'not_now_or_next'}. Every other role (owner and
--     admin read staff_door_code_v1; supplies, finance, inspector, maintenance) answers not_authorized. No history, no events, no message text,
--     no lock name, no window, no proposal. With the feature switched off: reason 'off', like every door code read.
--   staff_door_code_v1, the owner/admin shape and the cleaner/supplies test step are unchanged: setting, changing, sending, Test and Allow stay where they were.
-- While lock_writes is false the digits show with lock_status 'pending' (the app says "Waiting for the lock test", as it does for owner and admin).

do $g$
declare r text;
begin
  foreach r in array array['public.door_code_caller_v1(text,boolean)', 'public.door_codes_settings_v1()', 'public.door_code_stay_v1(uuid,text)',
                           'public.staff_current_next_stays_v1(uuid)', 'public.r5_caller_role_v1()', 'public.manila_today()'] loop
    if to_regprocedure(r) is null then raise exception 'door code staff read: % is missing', r using errcode = '55000'; end if;
  end loop;
  if to_regclass('public.door_codes') is null then raise exception 'door code staff read: public.door_codes is missing' using errcode = '55000'; end if;
end $g$;

create or replace function public.staff_door_code_peek_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; s record; cfg record; v_slot text;
begin
  if auth.uid() is null or public.r5_caller_role_v1() is distinct from 'cleaner' then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  select case x.slot when 'current' then 'now' else 'next' end into v_slot
    from public.staff_current_next_stays_v1(c.property_id) x where x.uid = p_stay_uid order by x.slot limit 1;
  if v_slot is null then return jsonb_build_object('ok', false, 'reason', 'not_now_or_next'); end if;
  select * into cfg from public.door_codes_settings_v1();
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  select * into s from public.door_code_stay_v1(c.property_id, p_stay_uid);
  return jsonb_build_object('ok', true, 'slot', v_slot,
    'code', d.code, 'lock_status', d.lock_status, 'lock_writes', cfg.lock_writes,
    'tested', d.tested_at is not null, 'sent', d.sent_at is not null,
    'sends_itself', s.source = 'direct' and cfg.auto_send_direct,
    'required', d.id is null and s.checkin_date >= public.manila_today());
end $$;

-- Grants (stated in full: production default privileges open new functions to anon)
revoke all on function public.staff_door_code_peek_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_peek_v1(text) to authenticated;

comment on function public.staff_door_code_peek_v1(text) is 'door_code_staff_read_20270206: cleaner only, view only: the door code and its state for the stay in the house now or the next arrival (the guest cards). No history.';
