-- ds_rehearsal.sql: for the rehearsal on a restored copy of the live database ONLY (migration-rehearsal-on-host.sh runs it after the migration of
-- door_lock_codes_20270206.release.json, with CASCADE_REHEARSAL_PRE_SQL=ds-rehearsal-pre.sql). It never runs on the live database.
-- On the real records, with lock_writes false: a pass as the job makes it (no lock job, the list read asked for); a failed lock read changes nothing; a
-- full lock read made up from the restored codes themselves (each code with a TTLock id as its own entry, its own digits and window, plus three made-up
-- entries that are no guest's: two with no end date, one with dates) links them and fills the copy, keeps digits only for entries tied to a stay and
-- moves no door code row except as the lock read may; a second pass protects the entries that are no guest's; the owner's reads answer without digits;
-- no message, push or to-do; every N to D line the same; the sign-in cache; then the rollback (undo-ds-db.sql's block, word for word) with the schema
-- fingerprint and every door code row back as before; then the migration again (\i of the very file the script applied) with the fingerprint as after the
-- first apply. All in one transaction that is thrown away. Nothing here prints a digit, a name or a TTLock id.
begin;
set local timezone to 'Asia/Manila';
set local jit to off;
select plan(26);
select is((select value from public.app_settings where key = 'door_codes'), '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb,
          'the switches: on, nothing written to the lock, no message sent by itself');
select ok(to_regprocedure('public.door_codes_report_v4(jsonb)') is not null and to_regclass('public.door_lock_codes') is not null
          and pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure) like '%door_lock_opens_v1%',
          'the migration is applied (report v4, the lock copy, the new pass)');
create temp table _n0 as select (select count(*) from public.automation_outbox) o, (select count(*) from public.guest_message_log) g,
  (select count(*) from public.guest_conversation_messages) m, (select count(*) from public.staff_push_claims) p, (select count(*) from public.work_orders) w;
create temp table _fp1 as select zz_ds_rehearsal.fp() fp;
select is(zz_ds_rehearsal.moved(), 0::bigint, 'the migration itself moved no door code row');
select ok((select count(*) from public.door_lock_codes) = 0 and (select count(*) from public.door_code_typed) = 0 and (select count(*) from public.door_lock_token) = 0,
          'the lock copy, the typed codes and the sign-in cache start empty');

-- pass 1, as the job makes it (the list was never read: the pass asks for it)
create temp table _t1 as select public.door_codes_tick_v1(now()) t;
select is((select t -> 'jobs' from _t1), '[]'::jsonb, 'pass 1, lock_writes false: no add, change or delete for the lock');
select is((select (t ->> 'errors')::int from _t1), 0, 'pass 1: no code or stay skipped for an error');
select ok((select (t -> 'reads' ->> 'list')::boolean and coalesce(jsonb_array_length(t -> 'adopt'), 0) = 0 from _t1), 'pass 1: the lock list read is asked for; no adopt list');

-- a lock read that failed: nothing decided from it
select lives_ok($$select public.door_codes_report_v4('{"list": {"ok": false}}'::jsonb)$$, 'report v4 takes a failed list read');
select ok((select count(*) from public.door_lock_codes) = 0 and zz_ds_rehearsal.moved() = 0
          and (select list_read_at is null and list_tried_at is not null from public.door_lock_status limit 1),
          'a failed read changes nothing but the time it was tried (no copy, no code moved, never read)');

-- a full lock read, made up from the restored codes themselves (the lock agrees with the app) plus three entries that are no guest's
create temp table _list as
  select jsonb_build_object('ok', true, 'entries', coalesce(jsonb_agg(e), '[]'::jsonb)) l from (
    select jsonb_build_object('id', d.ttlock_pwd_id, 'name', 'zz entry ' || row_number() over (order by d.id), 'type', 3,
           'start_ms', (extract(epoch from d.valid_from) * 1000)::bigint, 'end_ms', (extract(epoch from d.valid_to) * 1000)::bigint, 'code', d.code) e
      from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null and d.code ~ '^[0-9]{4,9}$'
    union all select '{"id": 8800000001, "name": "zz house one", "type": 2, "start_ms": 1766000000000, "end_ms": 0, "code": "918273645"}'::jsonb
    union all select '{"id": 8800000002, "name": "zz house two", "type": 2, "start_ms": 1766000000000, "end_ms": 0, "code": "827364591"}'::jsonb
    union all select jsonb_build_object('id', 8800000003, 'name', 'zz spare dated', 'type', 3, 'start_ms', (extract(epoch from now() - interval '30 days') * 1000)::bigint,
                                        'end_ms', (extract(epoch from now() + interval '60 days') * 1000)::bigint, 'code', '736459182')) q;
create temp table _n1 as select jsonb_array_length(l -> 'entries') n,
  (select count(*) from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null and d.code ~ '^[0-9]{4,9}$') g from _list;
select diag('the made-up lock list: ' || (select n from _n1) || ' entries (' || (select g from _n1) || ' recorded codes with a TTLock id, 3 that are no guest''s)');
select lives_ok($$select public.door_codes_report_v4(jsonb_build_object('list', (select l from _list), 'status', '{"ok": true, "battery": 40, "gateway_online": true}'::jsonb))$$,
                'report v4 takes the full list read');
select ok((select count(*) from public.door_lock_codes where gone_at is null) = (select n from _n1)
          and (select list_n from public.door_lock_status limit 1) = (select n from _n1)
          and (select list_read_at is not null from public.door_lock_status limit 1),
          'the copy holds every entry read, once, and the read time is set');
select ok(not exists (select 1 from public.door_lock_codes where digits is not null and kind <> 'guest')
          and (select count(*) from public.door_lock_codes where pwd_id in (8800000001, 8800000002, 8800000003) and kind = 'unsorted' and digits is null) = 3
          and (select count(*) from public.door_lock_codes where kind = 'house') = 0,
          'digits are kept only for entries tied to a stay; the three that are no guest''s are unsorted with no digits (no house list yet)');
select is(zz_ds_rehearsal.moved(), 0::bigint, 'every door code row of before is as before after the read (or only linked / its state filled from the lock)');
select ok((select coalesce(bool_and(d.lock_check = 'linked'), true) from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null)
          and not exists (select 1 from public.door_codes d where d.removed_at is null and d.lock_check = 'house'),
          'every code with a TTLock id reads linked; none reads house');
select diag('codes after the read: ' || coalesce((select string_agg(k || ' ' || n, ', ' order by k) from (select coalesce(lock_check, 'not read') k, count(*) n
            from public.door_codes where removed_at is null group by 1) q), 'none') || '; alerts claimed: '
            || coalesce((select string_agg(reason || ' ' || n, ', ') from (select reason, count(*) n from public.door_code_nudges where reason like 'lock_code_%' group by 1 order by 1) q), 'none'));

-- pass 2, after the read: no lock job, no error, the entries that are no guest's protected, no list read due
create temp table _t2 as select public.door_codes_tick_v1(now() + interval '1 minute') t;
select ok((select t -> 'jobs' = '[]'::jsonb and (t ->> 'errors')::int = 0 and not coalesce((t -> 'reads' ->> 'list')::boolean, false) from _t2),
          'pass 2: no lock job, no error, no list read due right after one');
select ok((select t -> 'protect' @> '[8800000001, 8800000002, 8800000003]'::jsonb from _t2), 'pass 2: the three entries that are no guest''s are protected');

-- the owner's reads on the real codes answer (as the Staff app 3.11.15 calls them), with no digit of a code in the lock list answer
select set_config('request.jwt.claims', json_build_object('sub', (select user_id from public.staff_access_profiles where role = 'owner' and disabled_at is null limit 1),
                  'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text, true);
create temp table _lc as select public.staff_door_lock_codes_v1() a;
select ok((select a ->> 'ok' = 'true' and jsonb_array_length(a -> 'entries') = (select n from _n1) from _lc)
          and not exists (select 1 from public.door_codes d, _lc where d.code is not null and position('"' || d.code || '"' in _lc.a::text) > 0)
          and position('918273645' in (select a::text from _lc)) = 0,
          'owner: the lock codes list answers with every entry and no digits');
select ok((select coalesce(bool_and(public.staff_door_code_v1(d.stay_uid) ? 'lock'), true) from public.door_codes d where d.removed_at is null),
          'owner: every active code''s card answers with the lock''s word');
select set_config('request.jwt.claims', '', true);

-- the sign-in cache (service role only on live): kept, read back, cleared
create temp table _tk as select public.door_lock_token_put_v1('zz-made-up-token-0', now() + interval '3 days') put;
select ok((select put from _tk) and public.door_lock_token_v1() ->> 'token' = 'zz-made-up-token-0', 'the sign-in cache keeps a token and gives it back');
select ok((select o = (select count(*) from public.automation_outbox) and g = (select count(*) from public.guest_message_log) and m = (select count(*) from public.guest_conversation_messages)
                  and p = (select count(*) from public.staff_push_claims) and w = (select count(*) from public.work_orders) from _n0),
          'no guest message, staff push or to-do (alerts are only claimed by the pass; the job pushes them)');
select ok(not exists (select l from zz_ds_rehearsal.before_lines except all select l from zz_ds_rehearsal.lines() l)
          and not exists (select l from zz_ds_rehearsal.lines() l except all select l from zz_ds_rehearsal.before_lines),
          'prices, bookings, calendar, pay, stay marks and the front door: every line the same');

-- the rollback, word for word: undo-ds-db.sql without its begin/commit
set local lock_timeout = '10s';

-- ---------------------------------------------------------------- supabase/rollbacks/20270206_door_lock_codes.sql, word for word
-- Compensating rollback for door_lock_codes_20270206 (smart door code handling, release 1). It puts door_codes_tick_v1 and staff_door_code_v1 back as
-- door_code_safeguards_20270206 had them, staff_door_code_sent_v1 and door_code_read_v1 as door_codes_20270206 had them and door_code_peek_at_v1 as
-- door_code_staff_read_20270206 had it (word for word, with their grants and comments), drops the release's functions and its three tables (door_lock_codes,
-- door_code_typed, door_lock_token), removes its alerts (lock_code_no_end, lock_code_still_open, lock_code_unclear, lock_code_leftover, lock_code_missing, lock_code_ends_early) and history rows
-- (linked, lock_gone, taken_from_lock), puts the two checks back and drops the new door_codes and door_lock_status columns. The 'entry' rows written by the
-- history read on link stay (that kind is older). door_codes rows linked to a lock entry keep their TTLock id and on_lock (as an adopted code would).
-- Roll back the Staff app first (3.11.15: it calls staff_door_code_set_v2 and the lock list; without them the card falls back to the old Save).
-- REFUSES while lock_writes is true (55000): the old pass would then write to the lock for codes linked to no-end entries.

do $g$
begin
  if to_regprocedure('public.door_codes_settings_v1()') is not null and (select s.lock_writes from public.door_codes_settings_v1() s) then
    raise exception 'rollback refused: lock_writes is on. Turn automatic door codes off first (undo.sql), then roll back.' using errcode = '55000';
  end if;
end $g$;

drop function if exists public.staff_door_code_set_v2(text, text);
drop function if exists public.staff_door_code_check_v1(text);
drop function if exists public.staff_door_lock_codes_v1();
drop function if exists public.staff_door_lock_link_v1(text, bigint);
drop function if exists public.staff_door_lock_house_v1(bigint[], boolean);
drop function if exists public.door_codes_report_v4(jsonb);
drop function if exists public.door_lock_token_v1();
drop function if exists public.door_lock_token_put_v1(text, timestamptz);

-- door_codes_tick_v1 as door_code_safeguards_20270206 had it (supabase/migrations/20270206000400_door_code_safeguards.sql, word for word)
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record; m record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb; v_reads jsonb; v_adopt jsonb := '[]'::jsonb; v_verify jsonb := '[]'::jsonb;
  v_uses jsonb := '[]'::jsonb; v_held jsonb := '[]'::jsonb; v_one jsonb; v_new text; v_from timestamptz; v_to timestamptz;
  v_hfrom timestamptz; v_hto timestamptz; v_errors jsonb := '[]'::jsonb; v_state text; v_grace interval; v_cap timestamptz; v_made jsonb := '[]'::jsonb; v_over jsonb;
  v_read_at timestamptz;
begin
  select * into cfg from public.door_codes_settings_v1();
  if not cfg.enabled then
    return jsonb_build_object('ok', true, 'enabled', false, 'lock_writes', cfg.lock_writes, 'jobs', '[]'::jsonb, 'tests', '[]'::jsonb, 'nudges', '[]'::jsonb,
                              'reads', '{"gateway": false, "entry": false}'::jsonb);
  end if;
  perform pg_advisory_xact_lock(hashtext('door_codes_tick'));
  -- review fix: when the lock records were last read for entries (door_lock_status, written by the job's report); a code on the lock waits for one read at or
  -- after its end before its routine end, so a use in its last minutes is seen and the check-out hold can still be decided (10 minutes at most)
  select ls.entry_read_at into v_read_at from public.door_lock_status ls where ls.property_id = public.door_lock_property_v1(null);

  -- SAFEGUARDS (6): a missed run is an OPS alert while the job writes the lock (job_heartbeats door-codes-5m ops_risk follows lock_writes)
  if to_regclass('public.job_heartbeats') is not null then
    execute 'update public.job_heartbeats h set ops_risk = $1, updated_at = now() where h.job_name = ''door-codes-5m'' and h.ops_risk is distinct from $1'
      using cfg.lock_writes;
  end if;

  -- 1. direct stays get their code (SAFEGUARDS (6): one stay's error never stops the pass). OWNER PICK 2 (25 Dec 06:15): Airbnb stays too, by the same
  --    window and digits rules; an Airbnb stay never once its check-in time has passed or it is marked Guest in (the guest came in some other way, a code set
  --    by hand on the lock maybe: it is never given a second one). A stay with a code (an adopted hand-set one too) is never given another. With lock_writes
  --    off the row waits as pending (nothing reaches the lock).
  for r in select e.property_id, e.uid, (e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)') as direct from public.calendar_events e
            where e.status = 'confirmed' and e.checkin_date >= v_today
              and ((e.source = 'direct' or e.uid ~* '^(direct:|cascade-direct-)')
                   or (e.source = 'airbnb' and p_now < ((e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila')
                       and public.door_code_guest_in_v1(e.property_id, e.uid) is null
                       -- a booking Airbnb re-issued under a new uid takes the old uid's code in step 2 (SAFEGUARDS (1)): never a second code
                       and not exists (select 1 from public.calendar_events o join public.door_codes d on d.property_id = o.property_id and d.stay_uid = o.uid
                                         and d.removed_at is null
                                        where o.property_id = e.property_id and o.uid <> e.uid and e.linked_reservation_id is not null
                                          and o.linked_reservation_id = e.linked_reservation_id)
                       -- nor while a kept code of a missing booking covers the same days (an unlinked re-issue, or a glitch): the owner/admin answers
                       -- that one first (Keep code / Remove code); the stay meanwhile gets the no-code reminders, never a silent second code
                       and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid <> e.uid and d.removed_at is null
                                         and (d.missing_since is not null or not exists (select 1 from public.calendar_events c where c.property_id = d.property_id
                                                                                           and c.uid = d.stay_uid and c.status = 'confirmed'))
                                         and d.valid_from < ((e.checkout_date + coalesce(e.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila')
                                         and d.valid_to > ((e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila'))))
              and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null)
            order by e.checkin_date, e.uid loop
    begin
      perform pg_advisory_xact_lock(hashtext('door_codes:' || r.property_id::text));
      continue when exists (select 1 from public.door_codes d where d.property_id = r.property_id and d.stay_uid = r.uid and d.removed_at is null);
      select * into w from public.door_code_window_v1(r.property_id, r.uid, p_now);
      continue when w.valid_to is null or w.valid_to <= p_now;
      select * into p from public.door_code_proposed_v1(r.property_id, r.uid);
      continue when p.code is null;
      perform public.door_code_put_v1(r.property_id, r.uid, p.code, 'generated', p.generated_from, null);
      v_made := v_made || jsonb_build_array(jsonb_build_object('stay_uid', r.uid, 'source', case when r.direct then 'direct' else 'airbnb' end));
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate;
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('step', 1, 'stay_uid', r.uid, 'property_id', r.property_id, 'sqlstate', v_state));
    end;
  end loop;

  -- 2. codes follow their stays
  for r in select d.* from public.door_codes d where d.removed_at is null order by d.set_at for update loop
    begin
      select * into s from public.door_code_stay_v1(r.property_id, r.stay_uid);
      if s.id is null then
        -- SAFEGUARDS (1): Airbnb re-issued the booking under a new uid: the code moves with it (the window and lock name follow on the next pass)
        v_new := public.door_code_new_uid_v1(r.property_id, r.stay_uid);
        if v_new is not null then
          update public.door_codes d set stay_uid = v_new, missing_since = null, missing_answer_at = null, missing_answer_by = null where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'moved_uid', null, jsonb_build_object('from', left(md5(r.stay_uid), 10), 'to', left(md5(v_new), 10)));
          if r.missing_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.missing_since); end if;
          continue;
        end if;
        -- SAFEGUARDS (1): a booking that is no longer confirmed (a feed glitch, a cancellation, Airbnb or direct) keeps its code until an owner/admin
        -- answers. Only its routine end (the window's end: check-out) removes it by itself.
        select * into m from public.door_code_missing_facts_v1(r.property_id, r.stay_uid, r.valid_from);
        -- OWNER PICK 1 here too: a missing booking's code used in the hour before its end is held at that end like any other (never ended on the clock
        -- while someone may be in), up to 6 hours, ending by itself at the first of checked out, room ready, the next guest in; a tight turnover gets the
        -- one information alert. A code set by hand on the lock keeps the lock's own end.
        if r.co_hold_since is null and r.window_hand_key is null and r.last_used_at is not null and r.valid_from <= p_now
           and p_now >= r.valid_to - interval '10 minutes' and p_now < r.valid_to + interval '30 minutes' and r.last_used_at >= r.valid_to - interval '1 hour' then
          v_cap := public.door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to);
          if v_cap > r.valid_to then
            -- already checked out, room ready or the next guest in: nothing to hold, it ends on the clock (no alert)
            if public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.valid_to, v_cap, p_now, r.last_used_at) is null then
              update public.door_codes d set co_hold_since = p_now, co_end_was = r.valid_to, co_hold_to = v_cap,
                     valid_to = v_cap, lock_status = case when d.lock_status = 'on_lock' then 'pending' else d.lock_status end,
                     lock_end_was = case when d.lock_status = 'on_lock' or d.lock_end_was is not null then coalesce(d.lock_end_was, r.valid_to) else d.lock_end_was end,
                     ext_since = case when d.lock_status = 'on_lock' or d.lock_end_was is not null then coalesce(d.ext_since, p_now) else d.ext_since end
               where d.id = r.id;
              perform public.door_code_event_v1(r.id, 'checkout_held', null, jsonb_build_object('until', v_cap));
              insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
              values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
              on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
              if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
              r.co_hold_since := p_now; r.co_end_was := r.valid_to; r.co_hold_to := v_cap; r.valid_to := v_cap;
            end if;
          else
            insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
            values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, r.valid_to) || ':tight', r.property_id, r.stay_uid, p_now)
            on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
            if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
          end if;
        end if;
        -- the held check-out ends by itself at the first of: checked out, room ready, the next guest in (Remove code is the admin's tap). One alert, no repeat.
        if r.co_hold_since is not null and p_now < r.co_hold_to then
          v_over := public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.co_end_was, r.co_hold_to, p_now, r.last_used_at);
          if v_over is not null then perform public.door_code_checkout_end_v1(r.id, v_over, p_now); continue; end if;
        end if;
        if p_now >= r.valid_to then
          -- review fix: a code on the lock (that could still be held) waits for one entry read at or after its end, 10 minutes at most, so a use in its last
          -- minutes reaches last_used_at and the hold above is decided on it (the job reads the records every pass from 30 minutes before the end)
          continue when r.ttlock_pwd_id is not null and r.co_hold_since is null and r.window_hand_key is null
                        and p_now < r.valid_to + interval '10 minutes' and (v_read_at is null or v_read_at < r.valid_to);
          update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
          if r.missing_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.missing_since); end if;
          if r.co_hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.co_hold_since); end if;
          continue;
        end if;
        if r.missing_since is null then
          update public.door_codes d set missing_since = p_now, missing_answer_at = null, missing_answer_by = null where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'booking_missing', null, jsonb_build_object('source', case when m.direct then 'direct' else 'airbnb' end,
                                                                         'cancelled_in_app', m.cancelled_in_app, 'cancel_mail', m.cancel_mail));
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
          values ('booking_missing', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          if v_one is not null then
            v_held := v_held || jsonb_build_array(v_one || jsonb_strip_nulls(jsonb_build_object('first', public.door_code_first_v1(r.lock_name),
                                                                                               'from', m.checkin_date, 'to', m.checkout_date)));
            v_one := null;
          end if;
        elsif r.missing_answer_at is null then
          -- once a day until someone answers Keep code or Remove code
          v_one := public.door_code_repeat_v1('booking_missing', r.id, r.missing_since, r.property_id, r.stay_uid, p_now);
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        end if;
        continue;   -- kept as it is (window, lock): a guest in the house is never locked out without an owner/admin tap
      end if;
      if r.missing_since is not null then
        -- the booking is back (the same uid confirmed again). The code was never removed: nothing to add back; the alert is resolved.
        update public.door_codes d set missing_since = null, missing_answer_at = null, missing_answer_by = null where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'booking_back');
        perform public.door_code_missing_resolve_v1(r.id, r.missing_since);
      end if;
      -- ADOPT ONLY: a window set by hand on the lock (adopted while lock_writes was off) stays as the lock has it while the stay's dates and agreed
      -- times are what they were then. Once they change, the hold goes and the code follows the stay again; SAFEGUARDS (3): its start stays the
      -- hand-set one (hand_start) when that is earlier on the same days.
      if r.window_hand_key is not null then
        if r.window_hand_key is not distinct from public.door_code_stay_key_v1(r.property_id, r.stay_uid) then
          -- SAFEGUARDS (4): the lock ends it at its end; the app keeps it 12 hours more, so a later check-out saved then brings it back
          if p_now >= r.valid_to + interval '12 hours' then
            update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
            perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
          end if;
          continue;
        end if;
        update public.door_codes d set window_hand_key = null, hand_start = coalesce(d.hand_start, r.valid_from) where d.id = r.id;
        r.hand_start := coalesce(r.hand_start, r.valid_from);
      end if;
      select * into w from public.door_code_window_v1(r.property_id, r.stay_uid, p_now);
      v_name := public.door_code_lock_name_v1(s.first_name, s.checkin_date, s.checkout_date, r.stay_uid);
      v_from := w.valid_from; v_to := w.valid_to;
      if r.hand_start is not null and r.hand_start < v_from and r.hand_start >= v_from - interval '1 day' then v_from := r.hand_start; end if;
      -- OWNER PICK 1 (25 Dec 06:15; 08:17 the 6-hour rule): a code used in the hour before its check-out is not ended on the clock; it is held up to 6 hours
      -- and ends by itself at the first of Remove code (the admin's tap), checked out, room ready, the next guest in; one alert. Held: the end stays at the
      -- held end (or the later end the booking now asks for). Checked from 10 minutes before the check-out (so the lock can take the held end in time) to
      -- 30 minutes after it (a missed pass). Not used in that hour, or already checked out / ready / the next guest in: it ends as today.
      if r.co_hold_since is not null then
        -- ends by itself while the held end is what keeps it (not a later check-out the booking now asks for)
        if p_now < r.co_hold_to and v_to <= r.co_hold_to then
          v_over := public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.co_end_was, r.co_hold_to, p_now, r.last_used_at);
          if v_over is not null then perform public.door_code_checkout_end_v1(r.id, v_over, p_now); continue; end if;
        end if;
        v_to := greatest(v_to, r.co_hold_to);
      -- review fix: the end tested is the code's own end (r.valid_to). A booking change that asks for an earlier end is held below (the code keeps
      -- r.valid_to), so a code under such a held change still gets the check-out hold at its own end; a later check-out the booking now asks for is no
      -- check-out yet (the code follows it).
      elsif r.missing_since is null and r.last_used_at is not null and v_to <= r.valid_to and r.valid_from <= p_now
            and p_now >= r.valid_to - interval '10 minutes' and p_now < r.valid_to + interval '30 minutes' and r.last_used_at >= r.valid_to - interval '1 hour' then
        v_cap := public.door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to);
        if v_cap > r.valid_to then
          -- already checked out, room ready or the next guest in (after the last use): nothing to hold, it ends on the clock (no alert)
          if public.door_code_checkout_over_v1(r.property_id, r.stay_uid, r.valid_to, v_cap, p_now, r.last_used_at) is null then
            update public.door_codes d set co_hold_since = p_now, co_end_was = r.valid_to, co_hold_to = v_cap where d.id = r.id;
            r.co_hold_since := p_now; r.co_hold_to := v_cap;
            perform public.door_code_event_v1(r.id, 'checkout_held', null, jsonb_build_object('until', v_cap));
            insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
            values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
            on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
            if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
            v_to := v_cap;
          end if;
        else
          -- a tight turnover (the next check-in or code starts within the hour): no hold, it ends on the clock; one alert, information only (ref :tight)
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
          values ('checkout_recent_use', public.door_code_missing_ref_v1(r.id, r.valid_to) || ':tight', r.property_id, r.stay_uid, p_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        end if;
      end if;
      -- SAFEGUARDS (2): never start later or end earlier once the code has started (a guest may be in): held for an owner/admin (Apply or Keep).
      -- A test's start goes back as before (start_why 'test': the code opened only for the cleaner's test).
      v_hfrom := null; v_hto := null;
      if r.valid_from <= p_now and v_from > r.valid_from and r.start_why is distinct from 'test' then v_hfrom := v_from; v_from := r.valid_from; end if;
      if r.valid_from <= p_now and v_to < r.valid_to then v_hto := v_to; v_to := r.valid_to; end if;
      if v_hfrom is not null or v_hto is not null then
        v_name := r.lock_name;  -- the lock name carries the dates: it stays with the window it names
        if r.hold_since is null or r.hold_from is distinct from v_hfrom or r.hold_to is distinct from v_hto then
          if r.hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.hold_since); end if;
          update public.door_codes d set hold_from = v_hfrom, hold_to = v_hto, hold_since = p_now, hold_answer_at = null, hold_answer_by = null where d.id = r.id;
          perform public.door_code_event_v1(r.id, 'window_held', null, jsonb_build_object('later_start', v_hfrom is not null, 'earlier_end', v_hto is not null));
          insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
          values ('window_hold', public.door_code_missing_ref_v1(r.id, p_now), r.property_id, r.stay_uid, p_now)
          on conflict do nothing returning jsonb_build_object('reason', reason, 'ref', ref, 'stay_uid', stay_uid) into v_one;
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        elsif r.hold_answer_at is null then
          v_one := public.door_code_repeat_v1('window_hold', r.id, r.hold_since, r.property_id, r.stay_uid, p_now);
          if v_one is not null then v_held := v_held || jsonb_build_array(v_one); v_one := null; end if;
        end if;
      elsif r.hold_since is not null then
        -- the booking no longer asks for a change that needs holding
        update public.door_codes d set hold_from = null, hold_to = null, hold_since = null, hold_answer_at = null, hold_answer_by = null where d.id = r.id;
        perform public.door_code_missing_resolve_v1(r.id, r.hold_since);
      end if;
      if v_from is distinct from r.valid_from or v_to is distinct from r.valid_to or v_name is distinct from r.lock_name then
        update public.door_codes d set valid_from = v_from, valid_to = v_to, lock_name = v_name,
               start_why = case when v_from = w.valid_from then w.start_why else d.start_why end,
               lock_status = case when d.lock_status = 'on_lock' then 'pending' else d.lock_status end,
               -- SAFEGUARDS (4): a later end than the lock has: remember the lock's end until the lock has the new one (late_not_on_lock)
               lock_end_was = case when v_to > r.valid_to and (d.lock_status = 'on_lock' or d.lock_end_was is not null) then coalesce(d.lock_end_was, r.valid_to)
                                   when d.lock_end_was is not null and v_to <= d.lock_end_was then null else d.lock_end_was end,
               ext_since = case when v_to > r.valid_to and (d.lock_status = 'on_lock' or d.lock_end_was is not null) then coalesce(d.ext_since, p_now)
                                when d.lock_end_was is not null and v_to <= d.lock_end_was then null else d.ext_since end
         where d.id = r.id;
        -- the booking moved (dates, check-in or check-out time): dates_moved. Only the start moved, by unit ready, its undo, a report, Allow or a test:
        -- start_moved with the reason. A report after the ready press moves nothing (the start is already the earlier one): no event, no lock call.
        if v_to is distinct from r.valid_to
           or (v_from is distinct from r.valid_from and w.start_why is not distinct from r.start_why and w.start_why in ('checkin', 'checkin_day', 'after_checkout')) then
          perform public.door_code_event_v1(r.id, 'dates_moved');
        elsif v_from is distinct from r.valid_from then
          perform public.door_code_event_v1(r.id, 'start_moved', null, jsonb_build_object('why', w.start_why, 'was', r.start_why, 'earlier', v_from < r.valid_from));
        end if;
      end if;
      -- the routine end. SAFEGUARDS (4): a code the lock has with this very end (on_lock) stays in the app 12 hours after it, so a later check-out saved
      -- then brings it back (the lock itself stops it at its end, as today). One the lock has with another window ends here, as before.
      -- review fix: a held check-out ends at its held end (no 12 hours on top); one on the lock that could still be held waits for one entry read at or
      -- after its end (10 minutes at most) so a use in its last minutes is seen.
      v_grace := (case when r.co_hold_since is not null then interval '0'
                       when r.lock_status = 'on_lock' and v_to = r.valid_to then interval '12 hours' else interval '0' end);
      if p_now >= v_to + v_grace
         and not (v_grace = interval '0' and r.co_hold_since is null and r.ttlock_pwd_id is not null and p_now < v_to + interval '10 minutes'
                  and (v_read_at is null or v_read_at < v_to)) then
        update public.door_codes d set removed_at = p_now, removed_reason = 'ended' where d.id = r.id;
        perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "ended"}'::jsonb);
        if r.hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.hold_since); end if;
        if r.co_hold_since is not null then perform public.door_code_missing_resolve_v1(r.id, r.co_hold_since); end if;
      end if;
    exception when others then
      -- SAFEGUARDS (6): this code is skipped this pass (its changes undone), the others go on; tick_error once a day per code
      get stacked diagnostics v_state = returned_sqlstate;
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('step', 2, 'id', r.id, 'stay_uid', r.stay_uid, 'property_id', r.property_id, 'sqlstate', v_state));
    end;
  end loop;
  update public.door_codes d set lock_status = 'removed', code = null
   where d.removed_at is not null and d.lock_status <> 'removed' and d.ttlock_pwd_id is null;
  update public.door_codes d set lock_end_was = null, ext_since = null
   where d.lock_end_was is not null and (d.lock_status = 'on_lock' or d.removed_at is not null);

  -- 3. the lock work list. SAFEGUARDS (3): adds and changes first, deletes after; the delete of a code replaced by Change the code waits until the new
  --    code is on the lock (the guest is never left without one). No add or change for a code whose booking is missing or whose window has ended.
  if cfg.lock_writes then
    select coalesce(jsonb_agg(j.x order by j.o, j.at), '[]'::jsonb) into v_jobs from (
      select case when d.removed_at is not null then 1 else 0 end o, d.set_at at,
             jsonb_build_object('id', d.id,
               'op', case when d.removed_at is not null then 'delete' when d.ttlock_pwd_id is null then 'add' else 'change' end,
               'code', case when d.removed_at is null and d.ttlock_pwd_id is null then d.code end,
               'name', d.lock_name,
               'start_ms', (extract(epoch from d.valid_from) * 1000)::bigint, 'end_ms', (extract(epoch from d.valid_to) * 1000)::bigint,
               'pwd_id', d.ttlock_pwd_id) x
        from public.door_codes d
       where d.lock_status <> 'removed'
         and (d.lock_status <> 'failed' or d.lock_tried_at is null or d.lock_tried_at <= p_now - interval '15 minutes')
         and ((d.removed_at is not null and d.ttlock_pwd_id is not null
               and not (d.removed_reason = 'changed' and exists (select 1 from public.door_codes n where n.property_id = d.property_id and n.stay_uid = d.stay_uid
                                                                 and n.removed_at is null and n.lock_status in ('pending', 'failed') and n.valid_to > p_now)))
              or (d.removed_at is null and d.lock_status in ('pending', 'failed') and (d.missing_since is null or d.co_hold_since is not null)
                  and d.valid_to > p_now))) j;
  end if;

  -- 3b. ADOPT ONLY (lock_writes off): codes recorded in the app that wait for the lock. The job reads the lock's passcode list and sends back the ones
  --     already there, set by hand (door_codes_report_v2, hand). Hourly with the entry read, and at once for a code set in the last 15 minutes.
  --     SAFEGUARDS (4) verify: a code on the lock whose window changed in the app (a later check-out) waits for the same window on the lock, set in the
  --     TTLock app by hand; the job reads the list (read-only) and sends it back as on the lock when the window matches. Hourly, in the 15 minutes after
  --     the change, and every pass in the hour before the end the lock still has.
  v_reads := public.door_lock_reads_v1(public.door_lock_property_v1(null), p_now);
  -- OWNER PICK 1: the lock records are read every pass from 30 minutes before a used code's end to 15 minutes after it, so its last use is fresh when the
  -- check-out is decided (read-only; the same read the job makes hourly)
  if exists (select 1 from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null and d.code is not null and d.co_hold_since is null
                and d.window_hand_key is null and d.valid_from <= p_now
                and p_now >= d.valid_to - interval '30 minutes' and p_now < d.valid_to + interval '15 minutes') then
    v_reads := coalesce(v_reads, '{}'::jsonb) || '{"entry": true}'::jsonb;
  end if;
  if not cfg.lock_writes then
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'name', d.lock_name) order by d.set_at), '[]'::jsonb) into v_adopt
      from public.door_codes d
     where d.removed_at is null and d.lock_status = 'pending' and d.ttlock_pwd_id is null and d.code is not null and d.valid_to > p_now
       and (d.set_at > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb);
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'pwd_id', d.ttlock_pwd_id, 'start_ms', (extract(epoch from d.valid_from) * 1000)::bigint,
                                                 'end_ms', (extract(epoch from d.valid_to) * 1000)::bigint) order by d.set_at), '[]'::jsonb) into v_verify
      from public.door_codes d
     where d.removed_at is null and d.lock_status in ('pending', 'failed') and d.ttlock_pwd_id is not null and d.valid_to > p_now
       and (d.missing_since is null or d.co_hold_since is not null)
       and (coalesce(d.ext_since, d.set_at) > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb
            or (d.lock_end_was is not null and p_now >= d.lock_end_was - interval '1 hour'));
  end if;
  -- 3c. SAFEGUARDS (5): the codes whose uses the job looks for in the lock records it reads for the last entry (hourly): on the lock, started, not over
  --     for more than a day. The job sends back [{id, at_ms}] (door_codes_report_v3): 'entry' events and last_used_at. Never logged, never shown.
  if (v_reads -> 'entry') is distinct from 'false'::jsonb then
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code) order by d.valid_from), '[]'::jsonb) into v_uses
      from public.door_codes d
     where d.ttlock_pwd_id is not null and d.code is not null and d.lock_status <> 'removed' and d.valid_from <= p_now
       and d.valid_to > p_now - interval '1 day' and (d.removed_at is null or d.removed_at > p_now - interval '1 day');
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
  -- SAFEGUARDS (6): no code yet: 48 hours and 24 hours before check-in, and from 8 AM on the check-in day (any stay, also while lock_writes is off).
  -- Never once the guest is in (the "Guest in" mark, or the check-in time has passed). A stay booked late gets only the reminder now due.
  -- An unsent one is dropped once the stay has a code, the guest is in, the stay is gone, or a later reminder is due.
  update public.door_code_nudges n set claimed_at = '-infinity'
   where n.reason in ('no_code_48h', 'no_code_24h', 'no_code_today') and n.sent_at is null and n.claimed_at > '-infinity'
     and (exists (select 1 from public.door_codes d where d.property_id = n.property_id and d.stay_uid = n.stay_uid and d.removed_at is null
                     and d.lock_status = 'on_lock')
          or public.door_code_guest_in_v1(n.property_id, n.stay_uid) is not null
          or public.door_code_kept_covers_v1(n.property_id, n.stay_uid)
          or not exists (select 1 from public.calendar_events e
                          cross join lateral (select (e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila' as at) ci
                          where e.property_id = n.property_id and e.uid = n.stay_uid and e.status = 'confirmed' and p_now < ci.at
                            and (n.reason = 'no_code_today'
                                 or (n.reason = 'no_code_24h' and not (e.checkin_date = v_today and p_now >= ((v_today + time '08:00') at time zone 'Asia/Manila')))
                                 or (n.reason = 'no_code_48h' and p_now < ci.at - interval '24 hours'))));
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select x.reason, e.uid, e.property_id, e.uid, p_now
      from public.calendar_events e
      cross join lateral (select (e.checkin_date + coalesce(e.checkin_time, v_in)) at time zone 'Asia/Manila' as at) ci
      cross join lateral (select case
               when e.checkin_date = v_today and p_now >= ((v_today + time '08:00') at time zone 'Asia/Manila') then 'no_code_today'
               when p_now >= ci.at - interval '24 hours' then 'no_code_24h'
               when p_now >= ci.at - interval '48 hours' then 'no_code_48h' end as reason) x
     where e.status = 'confirmed' and x.reason is not null and e.checkin_date between v_today and v_today + 2 and p_now < ci.at
       and public.door_code_guest_in_v1(e.property_id, e.uid) is null
       and not exists (select 1 from public.door_codes d where d.property_id = e.property_id and d.stay_uid = e.uid and d.removed_at is null
                          and d.lock_status = 'on_lock')
       and not public.door_code_kept_covers_v1(e.property_id, e.uid)
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  -- SAFEGUARDS (4): a later check-out the lock does not have yet, from 10 minutes after it was saved: every hour until the lock has it or the new end passes.
  -- Once the lock has it (or the code is gone), an unsent one is dropped. A check-out held for a recent use (pick 1) has its own alert
  -- (checkout_recent_use, once): never late_not_on_lock on top.
  update public.door_code_nudges n set claimed_at = '-infinity'
   where n.reason = 'late_not_on_lock' and n.sent_at is null and n.claimed_at > '-infinity'
     and not exists (select 1 from public.door_codes d where d.id::text = split_part(n.ref, ':', 1) and d.removed_at is null and d.lock_end_was is not null
                        and d.lock_status <> 'on_lock' and p_now < d.valid_to and d.co_hold_since is null);
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select 'late_not_on_lock', public.door_code_missing_ref_v1(d.id, d.ext_since) || ':h' || floor(extract(epoch from (p_now - d.ext_since - interval '10 minutes')) / 3600)::int,
           d.property_id, d.stay_uid, p_now
      from public.door_codes d
     where d.removed_at is null and d.lock_end_was is not null and d.lock_status <> 'on_lock' and d.missing_since is null and d.co_hold_since is null
       and p_now >= d.ext_since + interval '10 minutes' and p_now < d.valid_to
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  -- SAFEGUARDS (6): a code (or stay) skipped this pass for an error: once a day each
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select distinct on (x ->> 'id', x ->> 'stay_uid') 'tick_error', 'err:' || coalesce(x ->> 'id', md5(x ->> 'stay_uid')) || ':' || to_char(v_today, 'YYYYMMDD'),
           (x ->> 'property_id')::uuid, x ->> 'stay_uid', p_now
      from jsonb_array_elements(v_errors) x
    on conflict do nothing
    returning reason, ref, stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;
  with c as (
    update public.door_code_nudges n set claimed_at = p_now
     where n.sent_at is null and n.claimed_at <= p_now - interval '1 hour' and n.claimed_at > p_now - interval '1 day'
       and (cfg.lock_writes or n.reason <> 'airbnb_no_code')
    returning n.reason, n.ref, n.stay_uid)
  select v_nudges || coalesce(jsonb_agg(jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid)), '[]'::jsonb) into v_nudges from c;

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges || v_held,
    'reads', v_reads, 'adopt', v_adopt, 'verify', v_verify, 'uses', v_uses, 'errors', jsonb_array_length(v_errors), 'made', v_made);
end $$;

-- staff_door_code_v1 as door_code_safeguards_20270206 had it (word for word)
create or replace function public.staff_door_code_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason = 'stay_not_found' and c.manage then
    select * into c from public.door_code_caller_v1(p_stay_uid, true);
    if c.reason is null and not exists (select 1 from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid
                                                                          and x.removed_at is null and x.missing_since is not null) then
      return jsonb_build_object('ok', false, 'reason', 'stay_not_found');
    end if;
  end if;
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return public.door_code_read_v1(c.property_id, p_stay_uid, false); end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  return public.door_code_read_v1(c.property_id, p_stay_uid, true) || jsonb_build_object('missing_since', d.missing_since,
    'missing', case when d.missing_since is not null then public.door_code_missing_info_v1(d.id) end,
    'hold', case when d.hold_since is not null then public.door_code_hold_info_v1(d.id) end,
    'checkout', case when d.co_hold_since is not null then public.door_code_checkout_info_v1(d.id) end,
    'late', case when d.id is not null and d.missing_since is null then public.door_code_late_info_v1(c.property_id, p_stay_uid) end,
    'last_used_at', d.last_used_at);
end $$;

-- staff_door_code_sent_v1 and door_code_read_v1 as door_codes_20270206 had them (word for word)
create or replace function public.staff_door_code_sent_v1(p_stay_uid text, p_sent boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; d public.door_codes%rowtype;
begin
  select * into c from public.door_code_caller_v1(p_stay_uid);
  if c.reason is not null then return jsonb_build_object('ok', false, 'reason', c.reason); end if;
  if not c.manage then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_sent is null then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  select * into d from public.door_codes x where x.property_id = c.property_id and x.stay_uid = p_stay_uid and x.removed_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_code'); end if;
  if p_sent and d.sent_at is null then
    update public.door_codes x set sent_at = now(), sent_by = auth.uid() where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'sent', auth.uid());
  elsif not p_sent and d.sent_at is not null then
    update public.door_codes x set sent_at = null, sent_by = null where x.id = d.id;
    perform public.door_code_event_v1(d.id, 'unsent', auth.uid());
  end if;
  return public.door_code_read_v1(c.property_id, p_stay_uid, true);
end $$;

create or replace function public.door_code_read_v1(p_property_id uuid, p_uid text, p_manage boolean)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.door_codes%rowtype; s record; w record; p record; cfg record; v_today date := public.manila_today(); v_err text; v_test text; v_day boolean;
begin
  select * into cfg from public.door_codes_settings_v1();
  select * into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_uid and x.removed_at is null;
  select * into s from public.door_code_stay_v1(p_property_id, p_uid);
  v_test := public.door_code_test_state_v1(d, now());
  if not p_manage then
    v_day := public.door_code_test_day_v1(p_property_id, p_uid, v_today);
    return jsonb_build_object('ok', true,
      'code', case when d.id is not null and v_day and d.tested_at is null and (d.lock_status = 'on_lock' or v_test = 'opening') then d.code end,
      'tested_at', d.tested_at, 'test_started_at', d.test_started_at, 'test', v_test, 'test_day', v_day);
  end if;
  v_err := case when d.id is null then null when d.lock_status = 'pending' and not cfg.lock_writes then 'Waiting for the lock test' else d.lock_error end;
  select * into w from public.door_code_window_v1(p_property_id, p_uid);
  select * into p from public.door_code_proposed_v1(p_property_id, p_uid);
  return jsonb_build_object('ok', true,
    'code', d.code, 'kind', d.kind, 'generated_from', d.generated_from, 'lock_name', d.lock_name,
    'lock_status', d.lock_status, 'lock_error', v_err, 'on_lock_at', d.on_lock_at,
    'valid_from', coalesce(d.valid_from, w.valid_from), 'valid_to', coalesce(d.valid_to, w.valid_to),
    'test_started_at', d.test_started_at, 'tested_at', d.tested_at, 'test', v_test,
    'sent_at', d.sent_at, 'sent_by_role', case when d.sent_at is null then null when d.sent_by is null then 'automatic' else public.door_code_role_v1(d.sent_by) end,
    'proposed', case when d.id is null or d.code is distinct from p.code then p.code end, 'proposed_from', case when d.id is null or d.code is distinct from p.code then p.generated_from end,
    'source', s.source, 'required', d.id is null and s.checkin_date >= v_today,
    'lock_writes', cfg.lock_writes, 'auto_send_direct', cfg.auto_send_direct,
    -- when the code starts (unit ready, check-in time, Allow check-in now); the card's start line and the Allow button read it
    'start', public.door_code_start_v1(p_property_id, p_uid),
    -- the lock refused the earlier code as a duplicate and this one was picked by itself ("The lock took 7350 instead.")
    'last_clash_at', (select max(ev.at) from public.door_code_events ev where ev.door_code_id = d.id and ev.kind = 'changed' and ev.detail ->> 'reason' = 'clash'),
    -- the entries Door code history lists for this stay ("4 entries")
    'history_n', (select count(*)::int from public.door_code_events ev join public.door_codes x on x.id = ev.door_code_id
                   where x.property_id = p_property_id and x.stay_uid = p_uid));
end $$;

-- door_code_peek_at_v1 as door_code_staff_read_20270206 had it (word for word)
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

drop function if exists public.door_lock_reconcile_v1(uuid, jsonb, timestamptz);
drop function if exists public.door_lock_needs_v1(uuid, timestamptz);
drop function if exists public.door_lock_stay_live_v1(uuid, text, timestamptz);
drop function if exists public.door_lock_entries_v1(jsonb);
drop function if exists public.door_code_send_view_v1(uuid, text, jsonb, timestamptz);
drop function if exists public.door_code_typed_view_v1(uuid, text, timestamptz);
drop function if exists public.door_lock_view_v1(uuid, text, timestamptz);
drop function if exists public.door_code_uses_v1(uuid);
drop function if exists public.door_lock_list_due_v1(uuid, timestamptz);
drop function if exists public.door_lock_check_request_v1(uuid, timestamptz);
drop function if exists public.door_code_link_put_v1(uuid, text, bigint, text, text, uuid, timestamptz);
drop function if exists public.door_lock_claim_v1(text, text, uuid, text, timestamptz);
drop function if exists public.door_lock_suggest_v1(uuid, text, timestamptz);
drop function if exists public.door_lock_read_state_v1(uuid, timestamptz);
drop function if exists public.door_lock_name_has_v1(text, text);
drop function if exists public.door_lock_protected_v1(uuid, bigint);
drop function if exists public.door_lock_opens_v1(uuid, bigint, timestamptz);
drop function if exists public.door_lock_stay_at_v1(uuid, text);

delete from public.door_code_nudges where reason in ('lock_code_no_end', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_leftover', 'lock_code_missing',
  'lock_code_ends_early');
delete from public.door_code_events where kind in ('linked', 'lock_gone', 'taken_from_lock');
alter table public.door_code_nudges drop constraint if exists door_code_nudges_reason_check;
alter table public.door_code_nudges add constraint door_code_nudges_reason_check check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed',
  'test_failed', 'code_clash', 'battery_low', 'lock_unreachable', 'lock_back', 'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h',
  'no_code_today', 'tick_error', 'checkout_recent_use'));
alter table public.door_code_events drop constraint if exists door_code_events_kind_check;
alter table public.door_code_events add constraint door_code_events_kind_check check (kind in ('set', 'changed', 'dates_moved', 'on_lock', 'lock_failed', 'test_started',
  'tested', 'test_failed', 'sent', 'unsent', 'removed', 'entry', 'start_moved', 'allowed_early', 'booking_missing', 'booking_back', 'missing_kept', 'window_held',
  'window_kept', 'window_applied', 'late_checkout', 'moved_uid', 'checkout_held'));

drop table if exists public.door_lock_codes;
drop table if exists public.door_code_typed;
drop table if exists public.door_lock_token;
alter table public.door_codes drop column if exists lock_check, drop column if exists lock_checked_at, drop column if exists lock_from, drop column if exists lock_to,
  drop column if exists first_used_at, drop column if exists linked_how, drop column if exists linked_at, drop column if exists uses_read_at,
  drop column if exists lock_ask_pwd;
alter table public.door_lock_status drop column if exists list_read_at, drop column if exists list_tried_at, drop column if exists list_n,
  drop column if exists check_requested_at, drop column if exists wake_at, drop column if exists wake_day, drop column if exists wake_n,
  drop column if exists house_confirmed_at, drop column if exists house_confirmed_by, drop column if exists list_empty_at;

revoke all on function public.door_codes_tick_v1(timestamptz), public.staff_door_code_v1(text), public.staff_door_code_sent_v1(text,boolean),
  public.door_code_read_v1(uuid,text,boolean), public.door_code_peek_at_v1(text,timestamp) from public, anon, authenticated, service_role;
grant execute on function public.staff_door_code_v1(text), public.staff_door_code_sent_v1(text,boolean) to authenticated;
grant execute on function public.door_codes_tick_v1(timestamptz) to service_role;
comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). Booking changes, direct codes, lock jobs (only with lock_writes), tests, alerts. door_code_staff_read_20270206: a window set by hand is kept; adopt (lock_writes off). door_code_safeguards_20270206: no delete without an owner/admin (missing, cancelled), held changes, add before delete, late check-out, uses, per-row errors, no-code reminders; owner picks: a check-out held for a use in the last hour (up to 6 hours, ending by itself at checked out, room ready or the next guest in), Airbnb stays get their code.';
comment on function public.staff_door_code_v1(text) is 'door_codes_20270206: one stay''s door code for the caller''s role (owner/admin full; cleaner/supplies the test step only). door_code_safeguards_20270206: owner/admin also read a missing booking''s code, missing, hold, late, last_used_at.';
comment on function public.door_code_peek_at_v1(text,timestamp) is 'door_code_staff_read_20270206: the cleaner peek at a given Manila moment (internal; the peek passes the clock).';
comment on function public.staff_door_code_sent_v1(text,boolean) is 'door_codes_20270206: owner/admin Sent switch.';
-- ---------------------------------------------------------------- the ledger row of the release
do $$ begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute $q$delete from supabase_migrations.schema_migrations where version = '20270206000500'$q$;
  end if;
end $$;

select is(zz_ds_rehearsal.fp(), (select fp from zz_ds_rehearsal.before_fp), 'after the rollback the schema, settings keys, ledger and heartbeats are as before the release');
select is(zz_ds_rehearsal.moved(), 0::bigint, 'after the rollback every door code row of before is as before (links kept, as an adopted code)');
select ok(not exists (select l from zz_ds_rehearsal.before_lines except all select l from zz_ds_rehearsal.lines() l)
          and not exists (select l from zz_ds_rehearsal.lines() l except all select l from zz_ds_rehearsal.before_lines),
          'and every comparison line the same after the rollback');

-- the migration again (the file the script applied), as a re-apply after a rollback would run it
\i /work/migrations/20270206000500_door_lock_codes.sql
select is(zz_ds_rehearsal.fp(), (select fp from _fp1), 're-applied: the schema fingerprint is the one after the first apply');
create temp table _t3 as select public.door_codes_tick_v1(now() + interval '2 minutes') t;
select ok((select t -> 'jobs' = '[]'::jsonb and (t ->> 'errors')::int = 0 from _t3) and zz_ds_rehearsal.moved() = 0
          and (select count(*) from public.door_lock_codes) = 0,
          're-applied: a pass gives no lock job and no error; the copy starts empty again; every door code row of before still as before');
select * from finish();
rollback;
