-- door_code_notices_20270206: owner/admin hear when a stay's door code is added, changed, linked from the lock or removed (owner, 24 Dec 2026 22:31 Manila:
-- "also notify marifel & admin about the code updates as well as whenever there booking or guest that have no door codes ... non critical issues should be
-- able to automatically resolved"). Rebuilt on door_lock_codes_20270206 (supersedes draft PR 163, 20270206000300, never applied).
-- DRAFT. NOT APPLIED. No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270206_door_code_notices.sql. pgTAP: supabase/tests/database/door_code_notices.sql.
--
-- WHO HEARS: the accounts with the owner or admin role whose phones have the app's alerts on (notify-staff-inbox kind door_code -> the inbox recipients,
--   unchanged). By role, from the registered accounts; no name is written anywhere. Cleaners get nothing new.
-- WHAT IS NEW (one more alert reason; two internal helpers; door_codes_tick_v1 replaced: door_lock_codes_20270206's body word for word plus the parts marked
--   DOOR CODE NOTICES):
--   code_update   one notice per stay, at most one per stay per 10 minutes, saying where the stay's code stands NOW (never a code or any digit of one):
--                   on_lock  "Door code for Guest A (26-27 Dec) is on the lock"       (linked from the lock, or written to it)
--                   changed  "Door code for Guest A (26-27 Dec) changed on the lock"  (a new code for a stay that had one, or the lock's own new digits)
--                   saved    "Door code for Guest A (26-27 Dec) was saved ..."        (a person saved a code the lock list does not show as linked yet)
--                   removed  "Door code for Guest A (26-27 Dec) was removed"          (a person removed it, or the booking was cancelled)
--                 It is raised by these door_code_events: set or changed by a person (not a code redrawn after a clash: code_clash says that), linked,
--                 taken_from_lock, on_lock, removed by a person or for a cancelled booking. NOT raised by: the codes the job draws by itself (they are
--                 suggestions until they are on the lock: the on_lock or linked that follows raises it), the routine end at check-out, the old code a new
--                 one replaced, dates or times moving, or the lock list losing an entry (lock_code_missing says that).
--                 ref cu:<12 hex of md5(stay uid)>:<the newest event id it covers>. Events of the last day only. Once pushed, a newer change of the same
--                 stay waits until 10 minutes after the last notice, then one notice covers all of them. An unsent older notice of the same stay is
--                 dropped when a newer one is claimed (the newer one says where things stand). The push carries the 12 hex as its tag, so on the phone
--                 a newer notice of a stay replaces the older one.
-- WHAT IS NOT NEW (overlap rule: live already does it): the no-code reminders stay exactly as door_code_safeguards_20270206 made them (no_code_48h,
--   no_code_24h, no_code_today: any stay, also while lock_writes is off, never once the guest is in; an unsent one is dropped once the stay has a code on the
--   lock, the guest is in, the stay is gone or a later reminder is due) and airbnb_no_code (Airbnb, 30 days, only with lock_writes on). Nothing is added for
--   a longer window. Every other alert is unchanged.
-- Nothing reaches the lock; lock_writes is read only as before.

do $g$
declare r text;
begin
  foreach r in array array['public.door_codes_tick_v1(timestamptz)', 'public.door_code_stay_v1(uuid,text)', 'public.staff_redact_v1(text)',
                           'public.door_codes_report_v4(jsonb)', 'public.door_lock_list_due_v1(uuid,timestamptz)', 'public.door_lock_protected_v1(uuid,bigint)'] loop
    if to_regprocedure(r) is null then raise exception 'door code notices: % is missing (apply door_lock_codes_20270206 first)', r using errcode = '55000'; end if;
  end loop;
  if to_regclass('public.door_code_events') is null or to_regclass('public.door_code_nudges') is null or to_regclass('public.door_lock_codes') is null then
    raise exception 'door code notices: a door code table is missing' using errcode = '55000';
  end if;
end $g$;

-- 1. One more alert reason -------------------------------------------------------------------------------------------------------------------------------------
alter table public.door_code_nudges drop constraint if exists door_code_nudges_reason_check;
alter table public.door_code_nudges add constraint door_code_nudges_reason_check check (reason in ('airbnb_no_code', 'not_sent_24h', 'not_sent_today', 'lock_failed',
  'test_failed', 'code_clash', 'battery_low', 'lock_unreachable', 'lock_back', 'booking_missing', 'window_hold', 'late_not_on_lock', 'no_code_48h', 'no_code_24h',
  'no_code_today', 'tick_error', 'checkout_recent_use', 'lock_code_no_end', 'lock_code_still_open', 'lock_code_unclear', 'lock_code_leftover',
  'lock_code_missing', 'lock_code_ends_early', 'code_update'));

-- 2. Helpers (internal, no client grant) ---------------------------------------------------------------------------------------------------------------------
-- door_code_update_counts_v1: whether one door code event raises a code update (see the header). by_user null = the server.
create or replace function public.door_code_update_counts_v1(p_kind text, p_by uuid, p_detail jsonb)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(case
    when p_kind in ('linked', 'taken_from_lock', 'on_lock') then true
    when p_kind in ('set', 'changed') then p_by is not null and (p_detail ->> 'reason') is distinct from 'clash'
    when p_kind = 'removed' then coalesce(p_detail ->> 'reason', '') not in ('changed', 'clash') and (p_by is not null or p_detail ->> 'reason' = 'cancelled')
    else false end, false);
$$;

-- door_code_updates_due_v1: the stays whose code update is due in this pass: a counting event of the last day newer than the stay's last notice, and no
--   notice for that stay claimed in the last 10 minutes. One row per stay: property, uid, the newest event id.
create or replace function public.door_code_updates_due_v1(p_now timestamptz)
returns table (property_id uuid, stay_uid text, last_ev bigint) language sql stable security definer set search_path = '' as $$
  with q as (
    select d.property_id, d.stay_uid, max(ev.id) as last_ev
      from public.door_code_events ev join public.door_codes d on d.id = ev.door_code_id
     where ev.at > p_now - interval '1 day' and ev.at <= p_now and public.door_code_update_counts_v1(ev.kind, ev.by_user, ev.detail)
     group by d.property_id, d.stay_uid),
  l as (
    select n.property_id, n.stay_uid, max(split_part(n.ref, ':', 3)::bigint) as ev,
           max(n.claimed_at) filter (where n.claimed_at > '-infinity') as at
      from public.door_code_nudges n where n.reason = 'code_update' and n.ref ~ '^cu:[0-9a-f]{12}:[0-9]{1,18}$'
     group by n.property_id, n.stay_uid)
  select q.property_id, q.stay_uid, q.last_ev from q left join l on l.property_id = q.property_id and l.stay_uid = q.stay_uid
   where q.last_ev > coalesce(l.ev, 0) and (l.at is null or l.at <= p_now - interval '10 minutes');
$$;

-- door_code_update_out_v1: one claimed code update as the door-codes job gets it: {reason, ref, stay_uid, what, first, from, to, tag}. what is where the
--   stay's code stands now: on_lock / changed (on the lock, and the events since the last notice include a new code or the lock's own digits) / saved (an
--   active code the lock list does not show as linked) / removed (no active code). first: the guest's first name, letters only, at most 20 (null: none).
--   from, to: check-in and check-out dates. tag: the 12 hex of the ref (the stay's push tag). Never a code, a phone or a lock name.
create or replace function public.door_code_update_out_v1(p_property_id uuid, p_stay_uid text, p_ref text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare e record; st record; d public.door_codes%rowtype; v_ev bigint; v_prev bigint; v_first text; v_what text;
begin
  if p_ref is null or p_ref !~ '^cu:[0-9a-f]{12}:[0-9]{1,18}$' then
    return jsonb_build_object('reason', 'code_update', 'ref', p_ref, 'stay_uid', p_stay_uid);
  end if;
  v_ev := split_part(p_ref, ':', 3)::bigint;
  select max(split_part(n.ref, ':', 3)::bigint) into v_prev from public.door_code_nudges n
   where n.reason = 'code_update' and n.property_id = p_property_id and n.stay_uid = p_stay_uid and n.ref ~ '^cu:[0-9a-f]{12}:[0-9]{1,18}$'
     and split_part(n.ref, ':', 3)::bigint < v_ev;
  select * into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_stay_uid and x.removed_at is null;
  if d.id is null then v_what := 'removed';
  elsif d.lock_status = 'on_lock' and d.ttlock_pwd_id is not null and d.lock_check is distinct from 'not_found' then
    -- changed: since the last notice the lock gave its own new digits, or a code that had been on the lock was replaced (a code the job drew by itself and
    -- that never reached the lock, replaced by a person's, is not a change on the lock: that reads on_lock)
    v_what := case when exists (select 1 from public.door_code_events ev join public.door_codes c on c.id = ev.door_code_id
                                 where c.property_id = p_property_id and c.stay_uid = p_stay_uid and ev.id > coalesce(v_prev, 0) and ev.id <= v_ev
                                   and (ev.kind = 'taken_from_lock'
                                        or (ev.kind = 'removed' and ev.detail ->> 'reason' = 'changed' and c.on_lock_at is not null)))
                   then 'changed' else 'on_lock' end;
  else v_what := 'saved';
  end if;
  select c.checkin_date, c.checkout_date, c.guest_name into e from public.calendar_events c where c.property_id = p_property_id and c.uid = p_stay_uid
   order by (c.status = 'confirmed') desc, c.checkin_date desc, c.id limit 1;
  select * into st from public.door_code_stay_v1(p_property_id, p_stay_uid);
  -- the first word of the name; a word with any digit in it is left out (then the words say "a guest")
  v_first := split_part(btrim(coalesce(st.first_name, public.staff_redact_v1(e.guest_name), '')), ' ', 1);
  v_first := case when v_first ~ '[[:digit:]]' then null else nullif(left(regexp_replace(v_first, '[^[:alpha:]''.-]', '', 'g'), 20), '') end;
  if v_first !~ '^[[:alpha:]]' then v_first := null; end if;
  return jsonb_strip_nulls(jsonb_build_object('what', v_what, 'first', v_first, 'from', e.checkin_date, 'to', e.checkout_date))
         || jsonb_build_object('reason', 'code_update', 'ref', p_ref, 'stay_uid', p_stay_uid, 'tag', split_part(p_ref, ':', 2));
end $$;

revoke all on function public.door_code_update_counts_v1(text,uuid,jsonb), public.door_code_updates_due_v1(timestamptz),
  public.door_code_update_out_v1(uuid,text,text) from public, anon, authenticated, service_role;

-- 3. No backlog on go-live: the stays whose code changed in the day before this release are marked as already told (sent now), so the first pass after it
--    pushes only what changes from here on.
insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at, sent_at)
select 'code_update', 'cu:' || left(md5(u.stay_uid), 12) || ':' || u.last_ev, u.property_id, u.stay_uid, now(), now()
  from public.door_code_updates_due_v1(now()) u
on conflict do nothing;

-- 4. Replaced: door_codes_tick_v1 = door_lock_codes_20270206's body word for word plus the parts marked DOOR CODE NOTICES (the code update claim before
--    the hourly retry; the retry gives a code update its words). The rollback puts door_lock_codes_20270206's body back word for word.
create or replace function public.door_codes_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  cfg record; r record; s record; w record; p record; m record;
  v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in');
  v_name text; v_jobs jsonb := '[]'::jsonb; v_tests jsonb; v_nudges jsonb; v_reads jsonb; v_adopt jsonb := '[]'::jsonb; v_verify jsonb := '[]'::jsonb;
  v_uses jsonb := '[]'::jsonb; v_held jsonb := '[]'::jsonb; v_one jsonb; v_new text; v_from timestamptz; v_to timestamptz;
  v_hfrom timestamptz; v_hto timestamptz; v_errors jsonb := '[]'::jsonb; v_state text; v_grace interval; v_cap timestamptz; v_made jsonb := '[]'::jsonb; v_over jsonb;
  v_read_at timestamptz; v_backfill jsonb := '[]'::jsonb; v_protect jsonb := '[]'::jsonb; v_prop uuid := public.door_lock_property_v1(null);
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
          -- DOOR LOCK CODES: the clock never ends a code whose lock entry still opens the door (the lock decides; lock_code_still_open says so)
          continue when public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now);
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
          if p_now >= r.valid_to + interval '12 hours' and not public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now) then  -- DOOR LOCK CODES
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
      if p_now >= v_to + v_grace and not public.door_lock_opens_v1(r.property_id, r.ttlock_pwd_id, p_now)  -- DOOR LOCK CODES: the lock decides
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
         and not public.door_lock_protected_v1(d.property_id, d.ttlock_pwd_id)  -- DOOR LOCK CODES: never a house, unsorted or no-end entry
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
  -- DOOR LOCK CODES: the passcode list read (hourly; every 15 minutes while a code arriving within 48 h or staying is not in it; at once when asked for)
  v_reads := coalesce(v_reads, '{}'::jsonb) || jsonb_build_object('list', coalesce(public.door_lock_list_due_v1(v_prop, p_now), true));
  -- OWNER PICK 1: the lock records are read every pass from 30 minutes before a used code's end to 15 minutes after it, so its last use is fresh when the
  -- check-out is decided (read-only; the same read the job makes hourly)
  if exists (select 1 from public.door_codes d where d.removed_at is null and d.ttlock_pwd_id is not null and d.code is not null and d.co_hold_since is null
                and d.window_hand_key is null and d.valid_from <= p_now
                and p_now >= d.valid_to - interval '30 minutes' and p_now < d.valid_to + interval '15 minutes') then
    v_reads := coalesce(v_reads, '{}'::jsonb) || '{"entry": true}'::jsonb;
  end if;
  if not cfg.lock_writes then
    -- DOOR LOCK CODES: the adopt-only step and its first-name rule go; the list read (door_codes_report_v4) links by digits, permanent entries included
    v_adopt := '[]'::jsonb;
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
       and (d.valid_to > p_now - interval '1 day' or public.door_lock_opens_v1(d.property_id, d.ttlock_pwd_id, p_now))  -- DOOR LOCK CODES
       and (d.removed_at is null or d.removed_at > p_now - interval '1 day');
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
  -- DOOR CODE NOTICES (door_code_notices_20270206): a stay's door code added, changed, linked from the lock or removed: one notice per stay, at most one
  -- per stay per 10 minutes, saying where the code stands now (door_code_update_out_v1). Then an older unsent notice of the same stay is dropped (the newer
  -- one says where things stand), so the hourly retry below never repeats an out-of-date one.
  with c as (
    insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at)
    select 'code_update', 'cu:' || left(md5(u.stay_uid), 12) || ':' || u.last_ev, u.property_id, u.stay_uid, p_now
      from public.door_code_updates_due_v1(p_now) u
    on conflict do nothing
    returning ref, stay_uid, property_id)
  select v_nudges || coalesce(jsonb_agg(public.door_code_update_out_v1(c.property_id, c.stay_uid, c.ref) order by c.ref), '[]'::jsonb) into v_nudges from c;
  update public.door_code_nudges n set claimed_at = '-infinity'
   where n.reason = 'code_update' and n.sent_at is null and n.claimed_at > '-infinity' and n.ref ~ '^cu:[0-9a-f]{12}:[0-9]{1,18}$'
     and exists (select 1 from public.door_code_nudges nw where nw.reason = 'code_update' and nw.property_id = n.property_id and nw.stay_uid = n.stay_uid
                    and nw.ref ~ '^cu:[0-9a-f]{12}:[0-9]{1,18}$' and split_part(nw.ref, ':', 3)::bigint > split_part(n.ref, ':', 3)::bigint);
  with c as (
    update public.door_code_nudges n set claimed_at = p_now
     where n.sent_at is null and n.claimed_at <= p_now - interval '1 hour' and n.claimed_at > p_now - interval '1 day'
       and (cfg.lock_writes or n.reason <> 'airbnb_no_code')
    returning n.reason, n.ref, n.stay_uid, n.property_id)
  -- DOOR CODE NOTICES: a retried code update carries its words again (where the stay's code stands at the retry)
  select v_nudges || coalesce(jsonb_agg(case when c.reason = 'code_update' then public.door_code_update_out_v1(c.property_id, c.stay_uid, c.ref)
                                             else jsonb_build_object('reason', c.reason, 'ref', c.ref, 'stay_uid', c.stay_uid) end), '[]'::jsonb) into v_nudges from c;

  -- DOOR LOCK CODES: a code just tied to its lock entry gets one records read back to the day before its start (its use history; up to 3 pages, passcode
  -- opens only); then the hourly read covers it. And the entries the job must never change or delete (house, unsorted, no end), for its own guard.
  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'code', b.code, 'since_ms', (extract(epoch from b.valid_from - interval '1 day') * 1000)::bigint)), '[]'::jsonb)
    into v_backfill
    from (select d.id, d.code, d.valid_from from public.door_codes d
           where d.removed_at is null and d.ttlock_pwd_id is not null and d.code is not null and d.uses_read_at is null and d.linked_at is not null
             and (d.linked_at > p_now - interval '15 minutes' or (v_reads -> 'entry') is distinct from 'false'::jsonb)
           order by d.linked_at limit 5) b;
  select coalesce(jsonb_agg(c.pwd_id order by c.pwd_id), '[]'::jsonb) into v_protect
    from public.door_lock_codes c where c.gone_at is null and (c.kind <> 'guest' or c.end_at is null);

  return jsonb_build_object('ok', true, 'enabled', true, 'lock_writes', cfg.lock_writes, 'jobs', v_jobs, 'tests', v_tests, 'nudges', v_nudges || v_held,
    'reads', v_reads, 'adopt', v_adopt, 'verify', v_verify, 'uses', v_uses, 'errors', jsonb_array_length(v_errors), 'made', v_made,
    'backfill', v_backfill, 'protect', v_protect);
end $$;

-- Grants as before (create or replace keeps them; stated again in full: production default privileges open new functions to anon)
revoke all on function public.door_codes_tick_v1(timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.door_codes_tick_v1(timestamptz) to service_role;
comment on function public.door_codes_tick_v1(timestamptz) is 'door_codes_20270206: the door-codes server pass (service role). door_code_safeguards_20270206: safeguards. door_lock_codes_20270206: the clock never ends a code whose lock entry still opens; reads.list, backfill, protect; no adopt list. door_code_notices_20270206: code_update (one notice per stay, at most one per 10 minutes).';
comment on function public.door_code_update_counts_v1(text,uuid,jsonb) is 'door_code_notices_20270206: whether a door code event raises a code update (internal).';
comment on function public.door_code_updates_due_v1(timestamptz) is 'door_code_notices_20270206: the stays whose code update is due (newer event, none in the last 10 minutes) (internal).';
comment on function public.door_code_update_out_v1(uuid,text,text) is 'door_code_notices_20270206: one code update for the door-codes job: what (on_lock, changed, saved, removed), first name (letters only), dates, tag; never digits (internal).';
