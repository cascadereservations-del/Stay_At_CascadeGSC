-- door_code_staff_read_20270206: the cleaner sees the door code on the guest card, for the stay in the house now and the next arrival only.
-- Owner, 24 Dec 2026: "note staff should also see the door code for them to be able to test and assist the guest if needed".
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_code_staff_read.sql. pgTAP: supabase/tests/database/door_code_staff_read.sql.
--
-- WHAT IT ADDS (new functions only; nothing existing changes)
--   staff_door_code_peek_v1(p_stay_uid text) -> jsonb, view only, for the cleaner role (registered staff; by role, never by name):
--     {ok, slot ('now'|'next'), code, lock_status ('pending'|'on_lock'|'failed'|null), lock_writes, tested, sent, sends_itself, required}
--     only for the two stays the app's guest cards show: staff_current_next_stays_at_v1 at Manila now (the stay in the house now by the clock, checked in
--     and not yet checked out; the next confirmed stay still to arrive). Any other stay, and a uid the cleaner may not see (unknown, cancelled, an Airbnb
--     block, another property), answers {ok:false, reason:'not_now_or_next'}, so the answer never tells whether a uid exists. Every other role (owner and
--     admin read staff_door_code_v1; supplies and its old value laundry, finance, inspector, maintenance) answers not_authorized. No history, no events,
--     no message text, no lock name, no window, no proposal. With the feature switched off: reason 'off', like every door code read.
--     The work is in door_code_peek_at_v1(uid, Manila timestamp) (internal, no client grant), so pgTAP can test the edges of the clock.
--   door_codes_report_v2(p_report jsonb) -> jsonb (service role): door_codes_report_v1 plus two answers the door-codes job gives before it adds a code:
--     adopted (the same digits are already on the lock for this stay, set by hand: keep that passcode, no second copy) and clash (the same digits under
--     another name: no add, no new code drawn, a code_clash alert). The job calls v2 and falls back to v1 while v2 is not applied.
--   staff_door_code_v1, staff_door_code_set_v1, door_codes_report_v1, the owner/admin shape and the cleaner/supplies test step are unchanged. Owner/admin
--   record a hand-set code with "Type a code" / "Change the code" (staff_door_code_set_v1), also for a stay already checked in (pgTAP covers it).
-- While lock_writes is false the digits show with lock_status 'pending' (the cleaner's card says "Not confirmed on the lock").

do $g$
declare r text;
begin
  foreach r in array array['public.door_code_caller_v1(text,boolean)', 'public.door_codes_settings_v1()', 'public.door_code_stay_v1(uuid,text)',
                           'public.staff_current_next_stays_at_v1(uuid,timestamp)', 'public.r5_caller_role_v1()',
                           'public.door_codes_report_v1(jsonb)', 'public.door_code_event_v1(uuid,text,uuid,jsonb)'] loop
    if to_regprocedure(r) is null then raise exception 'door code staff read: % is missing', r using errcode = '55000'; end if;
  end loop;
  if to_regclass('public.door_codes') is null then raise exception 'door code staff read: public.door_codes is missing' using errcode = '55000'; end if;
end $g$;

-- The read at a given Manila moment (p_at), so the time edges can be tested: the peek below passes the clock. Internal, no client grant.
-- A stay the caller may not see (unknown, cancelled, an Airbnb block, another property, two properties) answers not_now_or_next like a stay out of range,
-- so the answer never tells whether a uid exists.
create or replace function public.door_code_peek_at_v1(p_stay_uid text, p_at timestamp)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype; s record; cfg record; v_slot text;
begin
  if auth.uid() is null or public.r5_caller_role_v1() is distinct from 'cleaner' then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason in ('stay_not_found', 'stay_ambiguous') then return jsonb_build_object('ok', false, 'reason', 'not_now_or_next'); end if;
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  select case x.slot when 'current' then 'now' else 'next' end into v_slot
    from public.staff_current_next_stays_at_v1(c.property_id, p_at) x where x.uid = p_stay_uid order by x.slot limit 1;
  if v_slot is null then return jsonb_build_object('ok', false, 'reason', 'not_now_or_next'); end if;
  select * into cfg from public.door_codes_settings_v1();
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  select * into s from public.door_code_stay_v1(c.property_id, p_stay_uid);
  return jsonb_build_object('ok', true, 'slot', v_slot,
    'code', d.code, 'lock_status', d.lock_status, 'lock_writes', cfg.lock_writes,
    'tested', d.tested_at is not null, 'sent', d.sent_at is not null,
    'sends_itself', s.source = 'direct' and cfg.auto_send_direct,
    'required', d.id is null and s.checkin_date >= p_at::date);
end $$;

create or replace function public.staff_door_code_peek_v1(p_stay_uid text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select public.door_code_peek_at_v1(p_stay_uid, (now() at time zone 'Asia/Manila'));
$$;

-- What the door-codes job found on the lock before an add (DOOR CODES ADOPT; only ever used with lock_writes on). door_codes_report_v1 is unchanged;
-- this one takes the two new answers out of the report and passes everything else to it:
--   {id, op:'add', ok:true, pwd_id, adopted:true}  the same digits were already on the lock (set by hand) for this stay: the job kept that passcode (no
--        second copy), moved its start/end to the stay's window only if they differed, and this row now holds its keyboardPwdId: on_lock, event on_lock
--        {op:'adopt'}. A later change or the check-out delete then works on that passcode.
--   {id, op:'add', ok:false, clash:true}           the same digits are on the lock under another name (another stay, a family code, a permanent code):
--        nothing was added or changed and no new code is drawn. The row is failed with words for owner/admin, event lock_failed {clash:true} the first
--        time, and one code_clash alert per code. The job looks again after 15 minutes, like any failed code, so removing the other code clears it.
-- Returns what door_codes_report_v1 returns, with this pass's alerts added.
create or replace function public.door_codes_report_v2(p_report jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare x jsonb; d public.door_codes%rowtype; v_now timestamptz := now(); v_rest jsonb := '[]'::jsonb; v_one jsonb; v_nudges jsonb := '[]'::jsonb; v_out jsonb;
begin
  if jsonb_typeof(p_report) is distinct from 'object' then raise exception 'door codes report: an object is needed' using errcode = '22023'; end if;
  for x in select * from jsonb_array_elements(case when jsonb_typeof(p_report -> 'lock') = 'array' then p_report -> 'lock' else '[]'::jsonb end) loop
    if x ->> 'op' = 'add' and ((x -> 'adopted') = 'true'::jsonb or (x -> 'clash') = 'true'::jsonb)
       and coalesce(x ->> 'id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      select * into d from public.door_codes c where c.id = (x ->> 'id')::uuid for update;
      continue when not found or d.lock_status = 'removed' or d.removed_at is not null;
      if (x -> 'adopted') = 'true'::jsonb and (x -> 'ok') = 'true'::jsonb and x ->> 'pwd_id' ~ '^[0-9]{1,18}$' then
        update public.door_codes c set lock_status = 'on_lock', lock_error = null, lock_tried_at = v_now, on_lock_at = v_now, ttlock_pwd_id = (x ->> 'pwd_id')::bigint,
               test_started_at = case when c.test_open_at is not null and c.tested_at is null and v_now < c.test_open_at + interval '20 minutes'
                                           and c.valid_from <= v_now then v_now else c.test_started_at end
         where c.id = d.id;
        perform public.door_code_event_v1(d.id, 'on_lock', null, '{"op": "adopt"}'::jsonb);
      elsif (x -> 'clash') = 'true'::jsonb then
        update public.door_codes c set lock_status = 'failed', lock_tried_at = v_now,
               lock_error = 'The same digits are on the lock under another name. Change this code, or remove the other one in the TTLock app.'
         where c.id = d.id;
        if d.lock_status <> 'failed' then perform public.door_code_event_v1(d.id, 'lock_failed', null, '{"op": "add", "clash": true}'::jsonb); end if;
        insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values ('code_clash', d.id::text, d.property_id, d.stay_uid, v_now)
        on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
        v_nudges := v_nudges || coalesce(v_one, '[]'::jsonb); v_one := null;
      end if;
    else
      v_rest := v_rest || jsonb_build_array(x);
    end if;
  end loop;
  v_out := public.door_codes_report_v1(case when p_report ? 'lock' then jsonb_set(p_report, '{lock}', v_rest) else p_report end);
  return jsonb_set(v_out, '{nudges}', v_nudges || coalesce(v_out -> 'nudges', '[]'::jsonb));
end $$;

-- Grants (stated in full: production default privileges open new functions to anon)
revoke all on function public.staff_door_code_peek_v1(text), public.door_code_peek_at_v1(text,timestamp), public.door_codes_report_v2(jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_peek_v1(text) to authenticated;
grant execute on function public.door_codes_report_v2(jsonb) to service_role;

comment on function public.door_code_peek_at_v1(text,timestamp) is 'door_code_staff_read_20270206: the cleaner peek at a given Manila moment (internal; the peek passes the clock).';
comment on function public.door_codes_report_v2(jsonb) is 'door_code_staff_read_20270206: door_codes_report_v1 plus the job''s adopt (same digits already on the lock for this stay) and clash (same digits under another name) answers (service role).';
comment on function public.staff_door_code_peek_v1(text) is 'door_code_staff_read_20270206: cleaner only, view only: the door code and its state for the stay in the house now or the next arrival (the guest cards). No history.';
