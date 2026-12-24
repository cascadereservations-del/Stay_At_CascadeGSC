-- door_code_staff_read_20270206: the cleaner sees the door code on the guest card, for the stay in the house now and the next arrival only.
-- Owner, 24 Dec 2026: "note staff should also see the door code for them to be able to test and assist the guest if needed".
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_code_staff_read.sql. pgTAP: supabase/tests/database/door_code_staff_read.sql.
--
-- WHAT IT ADDS (new functions; and, for ADOPT ONLY below, one new nullable column and door_codes_tick_v1 replaced)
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
-- While lock_writes is false the digits show with lock_status 'pending' (the cleaner's card says "Not confirmed on the lock"), unless ADOPT ONLY finds them.
--
-- ADOPT ONLY (owner, 24 Dec 2026 23:25 and 23:36 Manila: "Yes, live with codes", "Yes when ready and issues fixed"; codes put on the lock by hand)
--   door_codes.window_hand_key (new, nullable): the stay's dates and agreed times when the lock's own window, set by hand, was adopted. While they are the
--     same the door-codes pass keeps valid_from/valid_to as the lock has them and never moves them (also once lock_writes is on); the code ends at that
--     window's end. When the stay's dates or agreed times change, the hold goes and the code follows the stay as any code (dates_moved, pending; with
--     lock_writes on, one change of that same passcode, never a second add).
--   door_code_stay_key_v1(property, uid) (internal): that key.
--   door_codes_tick_v1 (REPLACED; body of door_codes_20270206 plus two parts, marked ADOPT ONLY): the hold above, and 'adopt': while lock_writes is false,
--     the codes recorded in the app that wait for the lock ({id, code, name}; hourly with the entry read, at once for a code set in the last 15 minutes).
--     With lock_writes on, adopt is empty and everything else is as before.
--   door_codes_report_v2: the job's adopt-only answer {id, op:'add', ok:true, adopted:true, hand:true, pwd_id, start_ms, end_ms} (the same digits on
--     the lock as a timed code under this guest's first name): on_lock, its keyboardPwdId, the lock's start/end as valid_from/valid_to, window_hand_key,
--     event on_lock {op:'adopt', hand_window:true}. Only for a pending code never on the lock, a sane window that has not ended. No push, no message.
--   The job never adds, changes or deletes anything while lock_writes is false (the door-codes function; Deno tests).

do $g$
declare r text;
begin
  foreach r in array array['public.door_code_caller_v1(text,boolean)', 'public.door_codes_settings_v1()', 'public.door_code_stay_v1(uuid,text)',
                           'public.staff_current_next_stays_at_v1(uuid,timestamp)', 'public.r5_caller_role_v1()',
                           'public.door_codes_report_v1(jsonb)', 'public.door_code_event_v1(uuid,text,uuid,jsonb)'] loop
    if to_regprocedure(r) is null then raise exception 'door code staff read: % is missing', r using errcode = '55000'; end if;
  end loop;
  if to_regclass('public.door_codes') is null then raise exception 'door code staff read: public.door_codes is missing' using errcode = '55000'; end if;
  if to_regprocedure('public.door_codes_tick_v1(timestamptz)') is null or to_regprocedure('public.door_lock_reads_v1(uuid,timestamptz)') is null then
    raise exception 'door code staff read: the door-codes pass functions are missing' using errcode = '55000';
  end if;
end $g$;

-- ADOPT ONLY: the hold on a window set by hand (see the header). Null = the code follows its stay (every code until now).
alter table public.door_codes add column if not exists window_hand_key text check (char_length(window_hand_key) <= 80);
comment on column public.door_codes.window_hand_key is
  'door_code_staff_read_20270206: the stay''s dates and agreed times (door_code_stay_key_v1) when the lock''s own window, set by hand, was adopted; while equal the pass keeps valid_from/valid_to as the lock has them. Null = follows the stay.';

-- The stay's dates and agreed times, as one text (the confirmed calendar row door_code_window_v1 reads). Internal, no client grant.
create or replace function public.door_code_stay_key_v1(p_property_id uuid, p_uid text)
returns text language sql stable security definer set search_path = '' as $$
  select c.checkin_date::text || '|' || c.checkout_date::text || '|' || coalesce(c.checkin_time::text, '-') || '|' || coalesce(c.checkout_time::text, '-')
    from public.calendar_events c
   where c.property_id = p_property_id and c.uid = p_uid and c.status = 'confirmed' order by c.checkin_date desc, c.id limit 1;
$$;

-- The door-codes pass: door_codes_20270206's body with the two ADOPT ONLY parts (the hold in step 2, the adopt list in step 3b, 'adopt' in the answer).
-- The rollback puts door_codes_20270206's body back word for word.
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb; v_reads jsonb; v_adopt jsonb := '[]'::jsonb;
begin
  select * into cfg from public.door_codes_settings_v1();
  if not cfg.enabled then
    return jsonb_build_object('ok', true, 'enabled', false, 'lock_writes', cfg.lock_writes, 'jobs', '[]'::jsonb, 'tests', '[]'::jsonb, 'nudges', '[]'::jsonb,
                              'reads', '{"gateway": false, "entry": false}'::jsonb);
  end if;
  perform pg_advisory_xact_lock(hashtext('door_codes_tick'));

  -- 1. direct stays get their code
  for r in select e.property_id, e.uid from public.calendar_events e
            where e.status = 'confirmed' and (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)') and e.checkin_date >= v_today
              and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null)
            order by e.checkin_date, e.uid loop
    perform pg_advisory_xact_lock(hashtext('door_codes:' || r.property_id::text));
    select * into w from public.door_code_window_v1(r.property_id, r.uid, p_now);
    continue when w.valid_to is null or w.valid_to <= p_now;
    select * into p from public.door_code_proposed_v1(r.property_id, r.uid);
    continue when p.code is null;
    perform public.door_code_put_v1(r.property_id, r.uid, p.code, 'generated', p.generated_from, null);
  end loop;

  -- 2. codes follow their stays
  for r in select d.* from public.door_codes d where d.removed_at is null order by d.set_at for update loop
    select * into s from public.door_code_stay_v1(r.property_id, r.stay_uid);
    if s.id is null then
      update public.door_codes d set removed_at = p_now, removed_reason = 'cancelled' where d.id = r.id;
      perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "cancelled"}'::jsonb);
      continue;
    end if;
    -- ADOPT ONLY: a window set by hand on the lock (adopted while lock_writes was off) stays as the lock has it while the stay's dates and agreed
    -- times are what they were then; it ends at that window's end. Once they change, the hold goes and the code follows the stay again (below:
    -- dates_moved, pending, and with lock_writes on one change of that passcode).
    if r.window_hand_key is not null then
      if r.window_hand_key is not distinct from public.door_code_stay_key_v1(r.property_id, r.stay_uid) then
        if p_now >= r.valid_to then
          update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
        end if;
        continue;
      end if;
      update public.door_codes d set window_hand_key = null where d.id = r.id;
    end if;
    select * into w from public.door_code_window_v1(r.property_id, r.stay_uid, p_now);
    v_name := public.door_code_lock_name_v1(s.first_name, s.checkin_date, s.checkout_date, r.stay_uid);
    if w.valid_from is distinct from r.valid_from or w.valid_to is distinct from r.valid_to or v_name is distinct from r.lock_name then
      update public.door_codes d set valid_from = w.valid_from, valid_to = w.valid_to, lock_name = v_name, start_why = w.start_why,
             lock_status = case when d.lock_status = 'on_lock' then 'pending' else d.lock_status end
       where d.id = r.id;
      -- the booking moved (dates, check-in or check-out time): dates_moved. Only the start moved, by unit ready, its undo, a report, Allow or a test:
      -- start_moved with the reason. A report after the ready press moves nothing (the start is already the earlier one): no event, no lock call.
      if w.valid_to is distinct from r.valid_to
         or (w.valid_from is distinct from r.valid_from and w.start_why is not distinct from r.start_why and w.start_why in ('checkin', 'checkin_day', 'after_checkout')) then
        perform public.door_code_event_v1(r.id, 'dates_moved');
      elsif w.valid_from is distinct from r.valid_from then
        perform public.door_code_event_v1(r.id, 'start_moved', null, jsonb_build_object('why', w.start_why, 'was', r.start_why, 'earlier', w.valid_from < r.valid_from));
      end if;
    end if;
    if p_now >= w.valid_to then
      update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
      perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
    end if;
  end loop;
  update public.door_codes d set lock_status = 'removed', code = null
   where d.removed_at is not null and d.lock_status <> 'removed' and d.ttlock_pwd_id is null;

  -- 3. the lock work list
  if cfg.lock_writes then
    select coalesce(jsonb_agg(j.x order by j.o, j.at), '[]'::jsonb) into v_jobs from (
      select case when d.removed_at is not null then 0 else 1 end o, d.set_at at,
             jsonb_build_object('id', d.id,
               'op', case when d.removed_at is not null then 'delete' when d.ttlock_pwd_id is null then 'add' else 'change' end,
               'code', case when d.removed_at is null and d.ttlock_pwd_id is null then d.code end,
               'name', d.lock_name,
               'start_ms', (extract(epoch from d.valid_from) * 1000)::bigint, 'end_ms', (extract(epoch from d.valid_to) * 1000)::bigint,
               'pwd_id', d.ttlock_pwd_id) x
        from public.door_codes d
       where d.lock_status <> 'removed'
         and (d.lock_status <> 'failed' or d.lock_tried_at is null or d.lock_tried_at <= p_now - interval '15 minutes')
         and ((d.removed_at is not null and d.ttlock_pwd_id is not null)
              or (d.removed_at is null and d.lock_status in ('pending', 'failed')))) j;
  end if;

  -- 3b. ADOPT ONLY (lock_writes off): codes recorded in the app that wait for the lock. The job reads the lock's passcode list and sends back the ones
  --     already there, set by hand (door_codes_report_v2, hand). Hourly with the entry read, and at once for a code set in the last 15 minutes.
  v_reads := public.door_lock_reads_v1(public.door_lock_property_v1(null), p_now);
  if not cfg.lock_writes then
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'name', d.lock_name) order by d.set_at), '[]'::jsonb) into v_adopt
      from public.door_codes d
     where d.removed_at is null and d.lock_status = 'pending' and d.ttlock_pwd_id is null and d.code is not null and d.valid_to > p_now
       and (d.set_at > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb);
  end if;

  -- 4. tests to look for
  select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'since_ms', (extract(epoch from coalesce(d.test_first_at, d.test_started_at)) * 1000)::bigint,
                                               'expired', p_now >= d.test_started_at + interval '5 minutes') order by d.test_started_at), '[]'::jsonb)
    into v_tests
    from public.door_codes d
   where d.removed_at is null and d.lock_status = 'on_lock' and d.tested_at is null and d.valid_from <= p_now
     and d.test_started_at > p_now - interval '15 minutes' and d.test_started_at <= p_now
     and not exists (select 1 from public.door_code_nudges n where n.reason = 'test_failed' and n.ref = d.id::text || ':' || (extract(epoch from d.test_started_at) * 1000)::bigint);

  -- 5. alerts: claimed in this pass (new, or unsent for over an hour and less than a day)
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select 'airbnb_no_code', e.uid, e.property_id, e.uid, p_now from public.calendar_events e
     where cfg.lock_writes and e.status = 'confirmed' and not (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)')
       and e.checkin_date >= v_today and e.checkin_date <= v_today + 30
       and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null)
    on conflict do nothing
    returning reason, ref, stay_uid)
  select coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select x.reason, e.uid, e.property_id, e.uid, p_now
      from public.calendar_events e
      cross join lateral (select case
               when e.checkin_date > v_today and p_now >= ((e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila') - interval '24 hours' then 'not_sent_24h'
               when e.checkin_date = v_today and p_now >= ((v_today + time '08:00') at time zone 'Asia/Manila') then 'not_sent_today' end as reason) x
     where e.status = 'confirmed' and x.reason is not null and e.checkin_date >= v_today
       and (not cfg.auto_send_direct or not (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)'))
       and exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null
                      and d.lock_status = 'on_lock' and d.sent_at is null)
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  with c as (
    update public.door_code_nudges n set claimed_at = p_now
     where n.sent_at is null and n.claimed_at <= p_now - interval '1 hour' and n.claimed_at > p_now - interval '1 day'
       and (cfg.lock_writes or n.reason <> 'airbnb_no_code')
    returning n.reason, n.ref, n.stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges,
    'reads', v_reads, 'adopt', v_adopt);
end $$;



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

-- What the door-codes job found on the lock before an add (DOOR CODES ADOPT, lock_writes on; ADOPT ONLY, hand, lock_writes off: see the header). door_codes_report_v1 is unchanged;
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
    if x ->> 'op' = 'add' and ((x -> 'adopted') = 'true'::jsonb or (x -> 'clash') = 'true'::jsonb or (x -> 'hand') = 'true'::jsonb)
       and coalesce(x ->> 'id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      select * into d from public.door_codes c where c.id = (x ->> 'id')::uuid for update;
      continue when not found or d.lock_status = 'removed' or d.removed_at is not null;
      if (x -> 'hand') = 'true'::jsonb then
        -- ADOPT ONLY (lock_writes off): the lock already has these digits for this guest, set by hand with its own window: keep that window
        if (x -> 'adopted') = 'true'::jsonb and (x -> 'ok') = 'true'::jsonb and x ->> 'pwd_id' ~ '^[0-9]{1,18}$'
           and x ->> 'start_ms' ~ '^[0-9]{10,15}$' and x ->> 'end_ms' ~ '^[0-9]{10,15}$' and (x ->> 'end_ms')::bigint > (x ->> 'start_ms')::bigint
           and to_timestamp((x ->> 'end_ms')::bigint / 1000.0) > v_now and d.lock_status = 'pending' and d.ttlock_pwd_id is null then
          update public.door_codes c set lock_status = 'on_lock', lock_error = null, lock_tried_at = v_now, on_lock_at = v_now, ttlock_pwd_id = (x ->> 'pwd_id')::bigint,
                 valid_from = to_timestamp((x ->> 'start_ms')::bigint / 1000.0), valid_to = to_timestamp((x ->> 'end_ms')::bigint / 1000.0),
                 window_hand_key = public.door_code_stay_key_v1(d.property_id, d.stay_uid)
           where c.id = d.id;
          perform public.door_code_event_v1(d.id, 'on_lock', null, '{"op": "adopt", "hand_window": true}'::jsonb);
        end if;
      elsif (x -> 'adopted') = 'true'::jsonb and (x -> 'ok') = 'true'::jsonb and x ->> 'pwd_id' ~ '^[0-9]{1,18}$' then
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
revoke all on function public.staff_door_code_peek_v1(text), public.door_code_peek_at_v1(text,timestamp), public.door_codes_report_v2(jsonb),
  public.door_code_stay_key_v1(uuid,text), public.door_codes_tick_v1(timestamptz)
  from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_peek_v1(text) to authenticated;
grant execute on function public.door_codes_report_v2(jsonb), public.door_codes_tick_v1(timestamptz) to service_role;

comment on function public.door_code_peek_at_v1(text,timestamp) is 'door_code_staff_read_20270206: the cleaner peek at a given Manila moment (internal; the peek passes the clock).';
comment on function public.door_codes_report_v2(jsonb) is 'door_code_staff_read_20270206: door_codes_report_v1 plus the job''s adopt (same digits already on the lock for this stay) and clash (same digits under another name) answers (service role).';
comment on function public.staff_door_code_peek_v1(text) is 'door_code_staff_read_20270206: cleaner only, view only: the door code and its state for the stay in the house now or the next arrival (the guest cards). No history.';
comment on function public.door_code_stay_key_v1(uuid,text) is 'door_code_staff_read_20270206: the stay''s dates and agreed times as one text (internal), for the hold on a window set by hand.';
comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts. door_code_staff_read_20270206: a window set by hand is kept; adopt (lock_writes off).';
