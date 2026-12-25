-- staff_alerts_20270207: one place for the alerts that need a person now (owner, 24 Dec 2026: "Build it as drawn"; plan version 2). DRAFT: applying it needs the
-- owner's own yes. New objects only. No cron, no edge function and no app change here: until those ship, nothing calls the tick, so nothing buzzes.
--
--   app_settings 'staff_alerts'   {"repeat": true}, seeded only when absent. Owner/admin change it like any other setting. false = every alert buzzes once.
--   staff_alerts                  one row per alert: opened, last buzz, who has it, when and why it closed (it is also the history).
--   staff_alert_causes_v1         the open causes, read from facts that exist already. Eight kinds:
--     guest      Cassy handed a chat over (concierge_handoffs open)          door_code  a guest arrives within 24 h and the code is not on the lock, not sent or ends too soon
--     lock       the door lock has been offline 30 minutes                   double     two confirmed stays overlap, or a direct stay is open on Airbnb
--     blocks     a problem that blocks the next guest (work_orders)          receipt    a guest's payment receipt has waited 3 hours
--     check      a red system check on bookings, money or credit             danger     tsunami warning, quake of M6+ here, wind signal 3+
--   staff_alert_fixed_v1          why an alert may close by itself: a fact, or null. No fact and no cause = it stays until a person closes it.
--   staff_alerts_sync_v1          opens, updates, closes and reopens rows from the two above. Safe to run at any time, sends nothing.
--   staff_alerts_tick_v1          the 5-minute job (service role): sync, close finished tasks, then claim the buzzes that are due and return them. A buzz is
--                                 claimed before it is sent: a crash loses one buzz (the next is 15 minutes later) and never sends one twice.
--   staff_alerts_report_v1        how many phones each push reached. None = the owner and Telegram at once.
--   staff_alerts_live_v1          is that job alive? The older senders ask before a push it has taken over (the switch-over and the way back).
--   staff_alerts_v1, staff_alert_take_v1, staff_alert_sorted_v1   the app: the list (open, and cleared in the last 30 days), "I've got it", "Sorted".
--
-- THE RULES. Buzz at the start, after 15 and after 30 minutes (the owner joins, Telegram with sound), then every 30 until someone takes it. Lockout and safety: the
-- owner at once. Taken: hourly, to the person who has it, only while a guest is in or arrives today. 21:00 to 07:00 Manila: only what touches a guest who is in
-- or arrives today, or danger. A guest chat that is not lockout or safety waits for 07:00. Money and lockouts never close by themselves.
-- The words for a phone (push) carry no guest name, code, contact or amount. title and detail are for the owner/admin list and may hold a first name.
-- No person's name is written here: roles and registered accounts only.

do $g$
declare r text;
begin
  foreach r in array array['public.concierge_handoffs', 'public.calendar_events', 'public.door_codes', 'public.door_lock_status', 'public.verifier_findings',
                           'public.work_orders', 'public.follow_up_tasks', 'public.booking_inquiries', 'public.payment_finance_reviews', 'public.hazard_alerts',
                           'public.calendar_sync_log', 'public.supply_reminders', 'public.inventory_items', 'public.inventory_stock_movements', 'public.item_requests',
                           'public.meter_readings', 'public.cleaning_sessions', 'public.staff_push_subscriptions', 'public.staff_push_claims', 'public.staff_pay_requests',
                           'public.booking_discounts', 'public.guide_name_signins'] loop
    if to_regclass(r) is null then raise exception 'staff alerts: % is missing', r using errcode = '55000'; end if;
  end loop;
  foreach r in array array['public.r5_caller_role_v1()', 'public.current_staff_authorized(text,uuid)', 'public._stay_house_time_v1(text)', 'public.staff_redact_v1(text)',
                           'public.door_codes_settings_v1()', 'public.door_lock_property_v1(uuid)', 'public.door_code_stay_v1(uuid,text)', 'public.door_lock_needs_v1(uuid,timestamptz)',
                           'public.door_code_guest_in_v1(uuid,text)', 'public.door_code_kept_covers_v1(uuid,text)', 'public.airbnb_block_gaps_v1()',
                           'public.staff_push_claim_v1(text)', 'public.s_inventory_actor_name_v1(uuid)', 'public.stay_continues_v1(uuid,date)', 'public.s137_stay_v1(uuid,text)'] loop
    if to_regprocedure(r) is null then raise exception 'staff alerts: % is missing', r using errcode = '55000'; end if;
  end loop;
end $g$;

-- 1. Setting and table ------------------------------------------------------------------------------------------------------------------------------------
insert into public.app_settings (key, value, updated_at) values ('staff_alerts', '{"repeat": true}'::jsonb, now()) on conflict (key) do nothing;
-- Not a secret (true or false), so it needs no policy of its own; owner and admin write it through the settings policy that exists.

create table if not exists public.staff_alerts (
  id            uuid primary key default gen_random_uuid(),
  property_id   uuid not null references public.properties(id),
  kind          text not null check (kind in ('guest', 'door_code', 'lock', 'double', 'blocks', 'receipt', 'check', 'danger')),
  ref           text not null check (char_length(ref) between 1 and 200),   -- the thing it is about; with the kind it names the alert
  title         text not null,
  detail        text,
  push          text not null,                                               -- the lock-screen words: no name, code, contact or amount
  url           text not null default './#home',
  at_once       boolean not null default false,                              -- lockout, safety, danger: the owner from the first buzz
  hot           boolean not null default false,                              -- a guest is in or arrives today: may buzz at night, and hourly once taken
  since         timestamptz not null,                                        -- when the cause last began (a newer one after a person closed it is a new alert)
  opened_at     timestamptz not null default now(),
  gone_at       timestamptz,                                                 -- the cause is gone but nothing shows it was solved; on a closed row: gone after the close
  buzz_count    integer not null default 0,
  last_buzz_at  timestamptz,
  owner_at      timestamptz,                                                 -- the owner joined
  telegram_at   timestamptz,                                                 -- told on Telegram with sound, once
  taken_by      uuid references auth.users(id) on delete set null,
  taken_at      timestamptz,
  closed_at     timestamptz,
  closed_how    text check (closed_how in ('fact', 'person')),
  closed_by     uuid references auth.users(id) on delete set null,
  closed_note   text,
  constraint staff_alerts_closed_ck check ((closed_at is null) = (closed_how is null))
);
create unique index if not exists staff_alerts_open_uq on public.staff_alerts(property_id, kind, ref) where closed_at is null;
create index if not exists staff_alerts_closed_ix on public.staff_alerts(closed_at desc) where closed_at is not null;
alter table public.staff_alerts enable row level security;
revoke all on public.staff_alerts from public, anon, authenticated, service_role;

-- 2. Facts ------------------------------------------------------------------------------------------------------------------------------------------------
-- A guest is in, or arrives today (Manila; before 7 AM only an arrival within 3 hours counts, so nothing buzzes at midnight for 2 PM). Until the check-out time of the last day.
create or replace function public.staff_alert_guest_today_v1(p_property_id uuid, p_now timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.calendar_events c
                  where c.property_id = p_property_id and c.status = 'confirmed' and c.checkin_date <= (p_now at time zone 'Asia/Manila')::date
                    and ((p_now at time zone 'Asia/Manila')::time >= time '07:00' or (c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila' <= p_now + interval '3 hours')
                    and (c.checkout_date + coalesce(c.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila' > p_now);
$$;

-- The Airbnb calendar was read in the last 3 hours, so what it no longer shows is really gone.
create or replace function public.staff_alert_feed_fresh_v1(p_property_id uuid, p_now timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.calendar_sync_log l where l.property_id = p_property_id and l.source = 'airbnb' and l.status = 'ok' and l.synced_at > p_now - interval '3 hours');
$$;

-- Every open cause. opens = may start a new alert (old leftovers may keep one open but never start one).
create or replace function public.staff_alert_causes_v1(p_now timestamptz default now())
returns table(property_id uuid, kind text, ref text, title text, detail text, push text, url text, at_once boolean, hot boolean, since timestamptz, opens boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_prop uuid := public.door_lock_property_v1(null); v_today date := (p_now at time zone 'Asia/Manila')::date;
  v_in time := public._stay_house_time_v1('in'); v_out time := public._stay_house_time_v1('out'); v_busy boolean; v_soon boolean; s record;
begin
  if v_prop is null then return; end if;
  v_busy := public.staff_alert_guest_today_v1(v_prop, p_now);
  v_soon := exists (select 1 from public.calendar_events c where c.property_id = v_prop and c.status = 'confirmed'
                       and (c.checkin_date + coalesce(c.checkin_time, v_in)) at time zone 'Asia/Manila' between p_now and p_now + interval '24 hours');
  select * into s from public.door_codes_settings_v1();

  -- guest: one alert per guest, however many times Cassy asks for a person
  return query
    select v_prop, 'guest'::text, h.psid,
           case when h.risky then case when h.risk = 'safety' then 'A guest may not be safe' else 'A guest can''t get in' end else 'A guest needs a person' end || coalesce(': ' || h.who, ''),
           'Cassy handed this chat over.'::text,
           case when h.risky then case when h.risk = 'safety' then 'A guest may not be safe.' else 'A guest can''t get in.' end else 'A guest needs a person.' end,
           './#inbox'::text, h.risky, h.risky or v_busy, h.last_at, h.last_at > p_now - interval '14 days'
      from (select g.psid, bool_or(g.risk in ('access', 'safety')) as risky, max(g.created_at) as last_at,
                   (array_agg(g.risk order by (g.risk in ('access', 'safety')) desc, g.created_at desc))[1] as risk,
                   (array_agg(nullif(left(public.staff_redact_v1(split_part(btrim(coalesce(g.guest_name, '')), ' ', 1)), 20), '') order by g.created_at desc))[1] as who
              from public.concierge_handoffs g where g.status = 'open' group by g.psid) h;

  -- door_code: the lock is the record (door_lock_codes_20270206). From 24 hours before check-in until the guest leaves: no code on the lock, a code not sent,
  -- a code that is gone from the lock or ends before check-out. "Guest in" (or an earlier code kept for these days) settles a missing or unsent one.
  -- A stay first seen after check-in opens one only when it was booked in the last day, or when the lock itself lost the code.
  if s.enabled then
    return query
      select v_prop, 'door_code'::text, x.uid,
             case x.why when 'none' then 'No door code on the lock' when 'gone' then 'The door code is no longer on the lock' when 'early' then 'The door code ends before check-out'
                        when 'refused' then 'The lock refused the door code' else 'Door code not sent' end || coalesce(': ' || (select st.first_name from public.door_code_stay_v1(v_prop, x.uid) st), ''),
             'Arrives ' || to_char(x.at_in at time zone 'Asia/Manila', 'FMDy FMDD FMMon') || ' at ' || to_char(x.at_in at time zone 'Asia/Manila', 'FMHH12:MI am') || '.',
             case x.why when 'none' then 'no door code on the lock.' when 'gone' then 'a door code is no longer on the lock.' when 'early' then 'a door code ends before check-out.'
                        when 'refused' then 'the lock refused a door code.' else 'door code not sent.' end || ' The guest '
               || case when x.at_in <= p_now then 'should be in already.' when (x.at_in at time zone 'Asia/Manila')::date = v_today then 'arrives today at ' || to_char(x.at_in at time zone 'Asia/Manila', 'FMHH12:MI am') || '.' else 'arrives tomorrow.' end,
             './#home'::text, false, x.checkin_date <= v_today and ((p_now at time zone 'Asia/Manila')::time >= time '07:00' or x.at_in <= p_now + interval '3 hours'), x.at_in - interval '24 hours',
             x.at_in > p_now or x.created_at > p_now - interval '24 hours' or x.why in ('gone', 'early')
        from (select c.uid, c.checkin_date, c.created_at, (c.checkin_date + coalesce(c.checkin_time, v_in)) at time zone 'Asia/Manila' as at_in,
                     (c.checkout_date + coalesce(c.checkout_time, v_out)) at time zone 'Asia/Manila' as at_out,
                     case when k.reason = 'missing' then 'gone' when k.reason = 'ends_early' then 'early'
                          when public.door_code_guest_in_v1(c.property_id, c.uid) is not null or public.door_code_kept_covers_v1(c.property_id, c.uid) then null
                          when s.lock_writes and d.lock_status = 'failed' then 'refused' when d.id is null or d.lock_status <> 'on_lock' then 'none' when d.sent_at is null then 'unsent' end as why
                from public.calendar_events c
                left join public.door_codes d on d.property_id = c.property_id and d.stay_uid = c.uid and d.removed_at is null
                left join lateral (select n ->> 'reason' as reason from jsonb_array_elements(public.door_lock_needs_v1(v_prop, p_now)) n
                                    where n ->> 'stay_uid' = c.uid and n ->> 'reason' in ('missing', 'ends_early') order by 1 desc limit 1) k on true
               where c.property_id = v_prop and c.status = 'confirmed' and c.checkin_date between v_today - 60 and v_today + 2) x
       where x.why is not null and x.at_in <= p_now + interval '24 hours' and x.at_out > p_now and x.created_at <= p_now - interval '15 minutes';

    -- two stays with the same code at the same time (the app and the lock refuse this, so it means something went round them)
    return query
      select v_prop, 'door_code'::text, 'same:' || least(a.stay_uid, b.stay_uid), 'Two stays have the same door code'::text, 'Change one of them.'::text, 'two stays have the same door code.'::text,
             './#home'::text, false, a.valid_from <= p_now, greatest(a.set_at, b.set_at), true
        from public.door_codes a join public.door_codes b on b.property_id = a.property_id and b.code = a.code and b.stay_uid > a.stay_uid and b.removed_at is null
         and b.valid_from < a.valid_to and a.valid_from < b.valid_to
       where a.property_id = v_prop and a.removed_at is null and a.code is not null and greatest(a.valid_to, b.valid_to) > p_now and least(a.valid_from, b.valid_from) <= p_now + interval '24 hours'
       limit 1;
  end if;

  -- lock: opens only when a guest is in or arrives within 24 hours; once open it stays until the lock answers
  return query
    select v_prop, 'lock'::text, 'lock'::text, 'The door lock is offline'::text, 'Since ' || to_char(l.down_since at time zone 'Asia/Manila', 'FMDD FMMon, FMHH12:MI am') || '. Codes already on the lock still open the door.',
           'the door lock is offline.'::text, './#home'::text, false, v_busy, l.down_since, v_busy or v_soon
      from public.door_lock_status l where l.property_id = v_prop and l.down_since <= p_now - interval '30 minutes';

  -- double: the hourly check found two confirmed stays on the same night, or a direct stay's nights are still open on Airbnb
  return query
    select v_prop, 'double'::text, left(f.key, 200), 'Two stays overlap'::text,
           case when concat_ws(' ', f.detail #>> '{a,from}', f.detail #>> '{a,to}', f.detail #>> '{b,from}', f.detail #>> '{b,to}') ~ '^(20[0-9]{2}-[0-9]{2}-[0-9]{2} ?){4}$'
                then to_char((f.detail #>> '{a,from}')::date, 'FMDD FMMon') || ' to ' || to_char((f.detail #>> '{a,to}')::date, 'FMDD FMMon') || ' and '
                  || to_char((f.detail #>> '{b,from}')::date, 'FMDD FMMon') || ' to ' || to_char((f.detail #>> '{b,to}')::date, 'FMDD FMMon') end,
           'two stays are booked for the same night.'::text, './#calendar'::text, false,
           coalesce(greatest(f.detail #>> '{a,from}', f.detail #>> '{b,from}') <= v_today::text and least(f.detail #>> '{a,to}', f.detail #>> '{b,to}') > v_today::text, false),
           f.first_seen, true
      from public.verifier_findings f
     where f.check_id = 'V1' and f.severity = 'red' and (f.status = 'open' or (f.status = 'acknowledged' and f.ack_kind = 'snooze'));
  return query
    select v_prop, 'double'::text, 'air:' || c.uid, 'A direct stay is still open on Airbnb'::text,
           to_char(c.checkin_date, 'FMDD FMMon') || ' to ' || to_char(c.checkout_date, 'FMDD FMMon') || '. Block these nights on Airbnb.',
           'a direct stay is still open on Airbnb. Block the nights.'::text, './#calendar'::text, false, c.checkin_date <= v_today, c.created_at, true
      from jsonb_array_elements(public.airbnb_block_gaps_v1()) g
      join public.calendar_events c on c.uid = g ->> 'uid' and c.status = 'confirmed' and c.source = 'direct' and c.property_id = v_prop
     where c.created_at <= p_now - interval '24 hours' or c.checkin_date <= v_today + 7;

  -- blocks: a person reported it as blocking, a person closes it
  return query
    select w.property_id, 'blocks'::text, w.id::text, left(public.staff_redact_v1(w.title), 200), 'Blocks the next guest.'::text, 'a problem blocks the next guest.'::text, './#home'::text, false,
           public.staff_alert_guest_today_v1(w.property_id, p_now), w.created_at, true
      from public.work_orders w where w.blocks_arrival and w.status in ('open', 'in_progress', 'awaiting_external');

  -- receipt: the same rule as unreviewed_booking_receipts_v1, on the job's own clock
  return query
    select v_prop, 'receipt'::text, b.id::text, 'Payment to check' || coalesce(': ' || nullif(left(public.staff_redact_v1(split_part(btrim(b.guest_name), ' ', 1)), 20), ''), ''),
           'The receipt came ' || to_char(b.updated_at at time zone 'Asia/Manila', 'FMDD FMMon, FMHH12:MI am') || '.', 'a guest''s payment has waited 3 hours.'::text, './#bookings'::text,
           false, false, b.updated_at, b.updated_at > p_now - interval '14 days'
      from public.booking_inquiries b
     where b.source = 'direct' and b.status = 'pending' and b.receipt_image_path is not null and b.updated_at <= p_now - interval '3 hours'
       and not exists (select 1 from public.payment_finance_reviews r where r.booking_id = b.id and r.outcome in ('approved', 'rejected'));

  -- check: receipt used twice (V8), confirmed stay not on the calendar (V2), Airbnb feed quiet (V12), AI credit nearly gone (V17, V22)
  return query
    select v_prop, 'check'::text, left(f.key, 200), left(public.staff_redact_v1(f.title), 200), 'Found by the hourly check.'::text,
           case f.check_id when 'V8' then 'a payment receipt was used twice.' when 'V2' then 'a confirmed stay is not on the calendar.' when 'V12' then 'the Airbnb calendar has gone quiet.' else 'the AI credit is nearly gone.' end,
           './#home'::text, false, false, f.first_seen, true
      from public.verifier_findings f
     where f.check_id in ('V2', 'V8', 'V12', 'V17', 'V22') and f.severity = 'red' and (f.status = 'open' or (f.status = 'acknowledged' and f.ack_kind = 'snooze'));

  -- danger: the same three cases hazard-ingest calls urgent (isUrgent in ingest.ts); each level is its own alert, as there
  return query
    select v_prop, 'danger'::text, left(z.id || ':' || z.lv, 200), left(z.title, 200), left(z.do_now, 400),
           case z.kind when 'tsunami' then 'Tsunami warning. Move to high ground now.' when 'quake' then 'Strong earthquake. Check that everyone is safe.' else 'Wind signal ' || z.lv || '. Stay inside.' end,
           './#home'::text, true, true, z.issued_at, z.kind = 'tcws' or z.issued_at > p_now - interval '6 hours'
      from (select h.*, case h.kind when 'tcws' then substring(h.level from '([1-5])') when 'quake' then coalesce(substring(h.level from 'Magnitude ([0-9]+)'), '') else lower(coalesce(h.level, 'any')) end as lv
              from public.hazard_alerts h where h.kind in ('tcws', 'quake', 'tsunami') and h.expires_at > p_now) z
     where (z.kind = 'tcws' and z.lv in ('3', '4', '5')) or (z.kind = 'tsunami' and z.lv <> 'green')
        or (z.kind = 'quake' and z.lv ~ '^[0-9]{1,2}$' and z.lv::integer >= 6 and z.lat between 4 and 21.5 and z.lon between 116 and 127);
end $$;

-- Why an alert whose cause is gone may close by itself, in the words the app shows. null = nothing proves it: it stays until a person closes it.
create or replace function public.staff_alert_fixed_v1(p_property_id uuid, p_kind text, p_ref text, p_at_once boolean, p_now timestamptz default now())
returns text language plpgsql stable security definer set search_path = '' as $$
declare v_status text; v_ack text; v_blocks boolean; d record; l record;
begin
  case p_kind
    when 'guest' then
      -- a reply does not prove that a locked-out guest got in
      return case when not p_at_once then case when (select g.status from public.concierge_handoffs g where g.psid = p_ref order by g.created_at desc limit 1) = 'dismissed' then 'A person closed the chat.' else 'Someone answered the guest.' end end;
    when 'door_code' then
      if not (select x.enabled from public.door_codes_settings_v1() x) then return 'Door codes are switched off.'; end if;
      if p_ref like 'same:%' then return 'The two stays no longer share a code.'; end if;
      if not exists (select 1 from public.calendar_events c where c.property_id = p_property_id and c.uid = p_ref and c.status = 'confirmed') then return 'The stay is no longer booked.'; end if;
      if public.door_code_guest_in_v1(p_property_id, p_ref) is not null then return 'The guest is in.'; end if;
      if public.door_code_kept_covers_v1(p_property_id, p_ref) then return 'An earlier code covers this stay.'; end if;
      select x.sent_at, x.lock_status into d from public.door_codes x where x.property_id = p_property_id and x.stay_uid = p_ref order by x.removed_at desc nulls first, x.set_at desc limit 1;
      if d.sent_at is not null and d.lock_status = 'on_lock' and exists (select 1 from public.calendar_events c where c.property_id = p_property_id and c.uid = p_ref and c.status = 'confirmed'
                    and (c.checkout_date + coalesce(c.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila' > p_now) then return 'The code is on the lock and sent.'; end if;
      if exists (select 1 from public.calendar_events c where c.property_id = p_property_id and c.uid = p_ref and c.status = 'confirmed'
                    and (c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila' > p_now + interval '24 hours') then return 'The arrival moved to a later day.'; end if;
      return null;
    when 'lock' then
      select x.down_since, x.last_ok_at into l from public.door_lock_status x where x.property_id = p_property_id;
      return case when l.last_ok_at is not null and (l.down_since is null or l.down_since > p_now - interval '30 minutes') then 'The lock answered again.' end;
    when 'double' then
      if p_ref like 'air:%' then
        if not exists (select 1 from public.calendar_events c where c.property_id = p_property_id and c.uid = substr(p_ref, 5) and c.status = 'confirmed') then return 'The direct stay is no longer booked.'; end if;
        return case when public.staff_alert_feed_fresh_v1(p_property_id, p_now) then 'Airbnb shows the nights as blocked.' end;
      end if;
      select f.status, f.ack_kind into v_status, v_ack from public.verifier_findings f where left(f.key, 200) = p_ref limit 1;
      if v_status = 'acknowledged' and v_ack = 'accepted' then return 'A person marked it as fine.'; end if;
      return case when v_status = 'resolved' and public.staff_alert_feed_fresh_v1(p_property_id, p_now) then 'The stays no longer overlap.' end;
    when 'blocks' then
      select w.status, w.blocks_arrival into v_status, v_blocks from public.work_orders w where w.id::text = p_ref;
      return case when v_status in ('resolved', 'cancelled') then 'A person closed the problem.' when v_status is not null and not v_blocks then 'It no longer blocks the next guest.' end;
    when 'receipt' then
      -- money: only a person's decision. A booking that ran out with a receipt on it stays.
      return case when exists (select 1 from public.payment_finance_reviews r where r.booking_id::text = p_ref and r.outcome in ('approved', 'rejected'))
                    or exists (select 1 from public.booking_inquiries b where b.id::text = p_ref and b.status = 'confirmed') then 'A person checked the payment.' end;
    when 'check' then
      select f.status, f.ack_kind into v_status, v_ack from public.verifier_findings f where left(f.key, 200) = p_ref limit 1;
      return case when v_status = 'acknowledged' and v_ack = 'accepted' then 'A person marked it as fine.' when v_status = 'resolved' then 'The next check passed.'
                  when v_status is not null then 'It is no longer urgent.' end;
    when 'danger' then return 'The warning ended.';
    else return null;
  end case;
end $$;

-- 3. Open, update, close, reopen --------------------------------------------------------------------------------------------------------------------------
create or replace function public.staff_alerts_sync_v1(p_now timestamptz default now())
returns void language plpgsql security definer set search_path = '' as $$
declare v_causes jsonb; c record; a public.staff_alerts%rowtype; v_note text;
begin
  perform pg_advisory_xact_lock(hashtext('staff_alerts'));
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_causes from public.staff_alert_causes_v1(p_now) x;

  for c in select * from jsonb_to_recordset(v_causes) as x(property_id uuid, kind text, ref text, title text, detail text, push text, url text, at_once boolean, hot boolean, since timestamptz, opens boolean) loop
    select * into a from public.staff_alerts s where s.property_id = c.property_id and s.kind = c.kind and s.ref = c.ref and s.closed_at is null;
    if found then
      update public.staff_alerts s set title = case when s.at_once and not c.at_once then s.title else c.title end, detail = c.detail, push = case when s.at_once and not c.at_once then s.push else c.push end, url = c.url, at_once = s.at_once or c.at_once, hot = c.hot, since = c.since, gone_at = null where s.id = a.id;
      -- it became a lockout, or an answered guest asks again: start over, whoever had it
      if (c.at_once and not a.at_once) or (c.kind = 'guest' and a.gone_at is not null) then
        update public.staff_alerts s set buzz_count = 0, last_buzz_at = null, taken_by = null, taken_at = null, telegram_at = null where s.id = a.id;
      end if;
      continue;
    end if;
    select * into a from public.staff_alerts s where s.property_id = c.property_id and s.kind = c.kind and s.ref = c.ref order by s.closed_at desc limit 1;
    if found then
      -- a person closed it and nothing new has happened: leave it closed
      continue when a.closed_how = 'person' and a.gone_at is null and c.since <= a.closed_at;
      -- back within the hour: the same alert, with its buzzes and whoever has it
      if a.closed_how = 'fact' and a.closed_at > p_now - interval '1 hour' and c.kind in ('lock', 'double', 'check') then
        update public.staff_alerts s set closed_at = null, closed_how = null, closed_note = null, gone_at = null, title = c.title, detail = c.detail, push = c.push, hot = c.hot, since = c.since where s.id = a.id;
        continue;
      end if;
    end if;
    if c.opens then
      insert into public.staff_alerts(property_id, kind, ref, title, detail, push, url, at_once, hot, since, opened_at)
      values (c.property_id, c.kind, c.ref, c.title, c.detail, c.push, c.url, c.at_once, c.hot, c.since, p_now);
    end if;
  end loop;

  for a in select s.* from public.staff_alerts s
            where (s.closed_at is null or (s.closed_how = 'person' and s.gone_at is null and s.closed_at > p_now - interval '60 days'))
              and not exists (select 1 from jsonb_array_elements(v_causes) x where x ->> 'property_id' = s.property_id::text and x ->> 'kind' = s.kind and x ->> 'ref' = s.ref) loop
    v_note := case when a.closed_at is null then public.staff_alert_fixed_v1(a.property_id, a.kind, a.ref, a.at_once, p_now) end;
    if v_note is not null then
      update public.staff_alerts s set closed_at = p_now, closed_how = 'fact', closed_note = v_note where s.id = a.id;
    elsif a.gone_at is null then
      update public.staff_alerts s set gone_at = p_now where s.id = a.id;
    end if;
  end loop;
end $$;

-- 4. Tasks that close by themselves, each on a fact (the hourly system_tasks_sweep_v1 keeps its own six kinds). An unreadable ref is left alone. -------------------
create or replace function public.staff_alerts_tasks_clear_v1(p_now timestamptz default now())
returns integer language plpgsql security definer set search_path = '' as $$
declare t record; v_note text; v_n integer := 0; v_uuid constant text := '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'; v_day date;
begin
  -- what a guest asked for is over with the stay: off the lists, and its task closes below
  update public.item_requests q set status = 'done', resolved_at = p_now, resolved_note = 'The stay is over.'
   where q.status = 'open' and q.source = 'guest' and exists (select 1 from public.s137_stay_v1(q.property_id, q.stay_key) st where st.checkout_date < (p_now at time zone 'Asia/Manila')::date);
  for t in select f.id, f.property_id, f.source_kind, lower(f.source_ref) as ref, f.created_at from public.follow_up_tasks f
            where f.status in ('open', 'in_progress') and f.idempotency_key like 'system:%'
              and f.source_kind in ('supply_reminder', 'restock_reminder', 'stay_continues', 'meter_estimate_blocked', 'item_request') loop
    v_note := null;
    if t.source_kind = 'supply_reminder' then
      -- every item of the reminder was counted after it was sent, and is above its level (a level that is not set: above zero)
      if exists (select 1 from public.supply_reminders r where r.ref = t.ref and r.item_id is not null)
         and not exists (select 1 from public.supply_reminders r join public.inventory_items i on i.id = r.item_id
                          where r.ref = t.ref and i.is_active and not (i.qty_on_hand > coalesce(i.reorder_below, 0)
                            and exists (select 1 from public.inventory_stock_movements m where m.item_id = i.id and m.created_at > t.created_at))) then
        v_note := 'Closed automatically: the stock was counted above its level.';
      end if;
    elsif t.source_kind = 'restock_reminder' and t.ref ~ ('^' || v_uuid || ':') then
      if exists (select 1 from public.inventory_items i where i.id = split_part(t.ref, ':', 1)::uuid
                    and (not i.is_active or (i.qty_on_hand > coalesce(i.reorder_below, 0) and exists (select 1 from public.inventory_stock_movements m where m.item_id = i.id and m.created_at > t.created_at)))) then
        v_note := 'Closed automatically: the stock was counted above its level.';
      end if;
    elsif t.source_kind = 'stay_continues' and t.ref ~ '^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]):' then
      v_day := left(t.ref, 10)::date;
      if exists (select 1 from public.cleaning_sessions cs where cs.property_id = t.property_id and cs.checkout_date > v_day and coalesce(cs.cleaning_type, 'checkout') <> 'mid_stay') then
        v_note := 'Closed automatically: the check-out of this stay was done.';
      elsif not public.stay_continues_v1(t.property_id, v_day) then
        v_note := 'Closed automatically: the two bookings no longer join up.';
      end if;
    elsif t.source_kind = 'meter_estimate_blocked' and t.ref ~ ('^' || v_uuid || '$') then
      if not exists (select 1 from public.meter_readings r where r.id = t.ref::uuid and r.meter_flag = 'estimate_pending') then v_note := 'Closed automatically: the meter reading has settled.'; end if;
    elsif t.source_kind = 'item_request' and t.ref ~ ('^' || v_uuid || '$') then
      if exists (select 1 from public.item_requests q where q.id = t.ref::uuid and q.status <> 'open') then v_note := 'Closed automatically: the extra items were answered.'; end if;
    end if;
    if v_note is not null then
      update public.follow_up_tasks f set status = 'done', completed_at = p_now, completion_note = v_note where f.id = t.id and f.status in ('open', 'in_progress');
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end $$;

-- 5. What can wait: one entry per row on Today, for the 8 AM line. ----------------------------------------------------------------------------------------------
create or replace function public.staff_alerts_waiting_v1(p_property_id uuid, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path = '' as $$
  with t as (select (p_now at time zone 'Asia/Manila')::date as d),
  n(k, v) as (
    select 'door_codes', (select count(*) from public.calendar_events c, t where c.property_id = p_property_id and c.status = 'confirmed' and c.checkin_date between t.d + 1 and t.d + 30
                             and (select s.enabled from public.door_codes_settings_v1() s)
                             and not exists (select 1 from public.door_codes x where x.property_id = c.property_id and x.stay_uid = c.uid and x.removed_at is null and x.lock_status = 'on_lock')
                             and not public.door_code_kept_covers_v1(c.property_id, c.uid)
                             and not exists (select 1 from public.staff_alerts a where a.kind = 'door_code' and a.ref = c.uid and a.closed_at is null))
    union all select 'bookings', (select count(*) from public.booking_inquiries b, t where b.status = 'pending' and b.source = 'direct' and b.checkin_date >= t.d
                             and not exists (select 1 from public.staff_alerts a where a.kind = 'receipt' and a.ref = b.id::text and a.closed_at is null))
    union all select 'pay_requests', (select count(*) from public.staff_pay_requests r where r.property_id = p_property_id and r.status in ('requested', 'paying'))
    union all select 'guide_names', (select count(*) from public.guide_name_signins g where g.property_id = p_property_id and g.status = 'pending')
    union all select 'discounts', (select count(*) from public.booking_discounts b where b.property_id = p_property_id and b.status in ('waiting', 'due'))
    union all select 'item_requests', (select count(*) from public.item_requests q where q.property_id = p_property_id and q.status = 'open')
    union all select 'low_stock', (select count(*) from public.inventory_items i where i.property_id = p_property_id and i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below)
    union all select 'checks', (select count(*) from public.verifier_findings f where f.status = 'open' and not exists (select 1 from public.staff_alerts a where a.ref = left(f.key, 200) and a.closed_at is null))
    union all select 'problems', (select count(*) from public.work_orders w where w.property_id = p_property_id and w.status in ('open', 'in_progress', 'awaiting_external') and not w.blocks_arrival)
    union all select 'tasks', (select count(*) from public.follow_up_tasks f, t where f.property_id = p_property_id and f.status in ('open', 'in_progress') and coalesce((f.due_at at time zone 'Asia/Manila')::date, t.d) <= t.d
                             and coalesce(f.source_kind, '') not in ('low_stock', 'item_request'))
    union all select 'lock', (select count(*) from public.door_lock_status l where l.property_id = p_property_id and l.down_since <= p_now - interval '30 minutes'
                             and not exists (select 1 from public.staff_alerts a where a.kind = 'lock' and a.closed_at is null)))
  select coalesce(jsonb_object_agg(n.k, n.v), '{}'::jsonb) from n where n.v > 0;
$$;

-- 6. The 5-minute job ---------------------------------------------------------------------------------------------------------------------------------------
-- Phones for a buzz: whoever switched phone alerts on, whatever topics they chose. admins | owner | everyone | user (one person).
create or replace function public.staff_alert_recipients_v1(p_to text, p_user_id uuid default null)
returns table(id uuid, endpoint text, p256dh text, auth text) language sql stable security definer set search_path = '' as $$
  select s.id, s.endpoint, s.p256dh, s.auth
    from public.staff_push_subscriptions s join public.staff_access_profiles p on p.user_id = s.user_id
   where p.disabled_at is null
     and case p_to when 'admins' then p.role = 'admin' when 'owner' then p.role = 'owner' when 'everyone' then true when 'user' then s.user_id = p_user_id else false end
   order by s.created_at, s.id;
$$;

-- One push for these alerts. The words of the first, and how many more. Every buzz has its own tag, so a phone never replaces one in silence.
create or replace function public.staff_alert_push_v1(p_to text, p_ids uuid[], p_now timestamptz, p_user_id uuid default null)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object('to', p_to, 'user_id', p_user_id, 'ids', to_jsonb(p_ids), 'title', 'Cascade Staff',
           'body', case when a.kind = 'danger' then a.push else 'Do now: ' || a.push end || case when cardinality(p_ids) > 1 then ' And ' || (cardinality(p_ids) - 1) || ' more.' else '' end,
           'url', case when cardinality(p_ids) = 1 then a.url else './#home' end, 'tag', 'do-now-' || p_to || '-' || extract(epoch from p_now)::bigint, 'urgent', true, 'ttl', 900))
    from public.staff_alerts a where a.id = p_ids[1];
$$;

create or replace function public.staff_alerts_tick_v1(p_now timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_prop uuid := public.door_lock_property_v1(null); v_local timestamp := p_now at time zone 'Asia/Manila'; v_night boolean; v_repeat boolean; v_admin_phones boolean; v_cleared integer;
  a record; v_due boolean; v_taken boolean; v_quiet_ok boolean; v_n integer; v_u uuid;
  v_admins uuid[] := '{}'; v_owner uuid[] := '{}'; v_tg uuid[] := '{}'; v_mine jsonb := '{}'; v_pushes jsonb := '[]'; v_morning jsonb; v_wait jsonb; v_open integer;
begin
  perform public.staff_alerts_sync_v1(p_now);
  v_cleared := public.staff_alerts_tasks_clear_v1(p_now);
  v_night := v_local::time >= time '21:00' or v_local::time < time '07:00';
  v_repeat := coalesce((select s.value -> 'repeat' from public.app_settings s where s.key = 'staff_alerts' and jsonb_typeof(s.value) = 'object'), 'true'::jsonb) <> 'false'::jsonb;
  v_admin_phones := exists (select 1 from public.staff_alert_recipients_v1('admins'));

  for a in select s.*, exists (select 1 from public.staff_alert_recipients_v1('user', s.taken_by)) as taker_phone
             from public.staff_alerts s where s.closed_at is null order by s.at_once desc, s.opened_at, s.id loop
    -- an answered lockout waits for someone to tap Sorted: reminded like a taken one. Any other alert whose cause is gone is only on the screen.
    continue when a.gone_at is not null and not (a.kind = 'guest' and a.at_once);
    v_taken := a.taken_at is not null or a.gone_at is not null;
    v_quiet_ok := not v_night or a.kind = 'danger' or a.hot;
    v_n := a.buzz_count + 1;
    if a.kind = 'danger' then v_due := a.buzz_count = 0;
    elsif not v_quiet_ok then v_due := false;
    elsif v_taken then
      v_due := v_repeat and (a.hot and (a.gone_at is null or public.staff_alert_guest_today_v1(a.property_id, p_now)))
               and greatest(a.taken_at, a.gone_at, a.last_buzz_at) <= p_now - interval '58 minutes';
    elsif a.buzz_count = 0 then v_due := true;
    else v_due := v_repeat and a.last_buzz_at <= p_now - case when a.buzz_count < 3 then interval '13 minutes' else interval '28 minutes' end; -- 15 and 30, less the job's own drift
    end if;
    continue when not v_due;

    update public.staff_alerts s set buzz_count = v_n, last_buzz_at = p_now where s.id = a.id;
    if a.kind = 'danger' then v_pushes := v_pushes || jsonb_build_array(public.staff_alert_push_v1('everyone', array[a.id], p_now)); continue; end if;
    if a.taken_at is not null and a.taker_phone then
      v_mine := jsonb_set(v_mine, array[a.taken_by::text], coalesce(v_mine -> a.taken_by::text, '[]'::jsonb) || to_jsonb(a.id)); continue;
    end if;
    if v_admin_phones then v_admins := v_admins || a.id; end if;
    if a.at_once or not v_admin_phones or (not v_taken and v_n >= 3) then
      v_owner := v_owner || a.id;
      update public.staff_alerts s set owner_at = coalesce(s.owner_at, p_now) where s.id = a.id;
    end if;
    if a.telegram_at is null and not v_taken and (v_n >= 3 or not v_admin_phones) then
      v_tg := v_tg || a.id; update public.staff_alerts s set telegram_at = p_now where s.id = a.id;
    end if;
  end loop;

  if cardinality(v_admins) > 0 then v_pushes := v_pushes || jsonb_build_array(public.staff_alert_push_v1('admins', v_admins, p_now)); end if;
  if cardinality(v_owner) > 0 then v_pushes := v_pushes || jsonb_build_array(public.staff_alert_push_v1('owner', v_owner, p_now)); end if;
  for v_u in select k::uuid from jsonb_object_keys(v_mine) k loop
    v_pushes := v_pushes || jsonb_build_array(public.staff_alert_push_v1('user', array(select x::uuid from jsonb_array_elements_text(v_mine -> v_u::text) x), p_now, v_u));
  end loop;

  select count(*) into v_open from public.staff_alerts s where s.closed_at is null;
  -- one line a day, from 8 AM; a job that was down at 8 still sends it before noon
  if v_local::time >= time '08:00' and v_local::time < time '12:00' then
    v_wait := public.staff_alerts_waiting_v1(v_prop, p_now);
    v_n := (select count(*) from jsonb_object_keys(v_wait));
    if v_n + v_open > 0 and public.staff_push_claim_v1('alerts_morning:' || v_local::date) then
      v_morning := jsonb_build_object('to', 'admins', 'title', 'Cascade Staff', 'url', './#home', 'tag', 'morning', 'urgent', false, 'ttl', 14400, 'body',
        case when v_n = 0 then v_open || ' still open on Do now' else v_n || case when v_n = 1 then ' thing' else ' things' end || ' to do today, ' || case when v_open = 0 then 'none urgent' else v_open || ' more on Do now' end end || '. Tap to see them.');
    end if;
  end if;
  return jsonb_build_object('ok', true, 'open', v_open, 'cleared_tasks', v_cleared, 'pushes', v_pushes, 'morning', v_morning, 'telegram',
           (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'text', 'Do now: ' || s.push || ' Nobody has taken it yet.') order by s.opened_at), '[]'::jsonb) from public.staff_alerts s where s.id = any (v_tg)));
end $$;

-- p_results: [{to, ids, sent}]. "Skipped" and "no phones" are sent 0. Nobody reached: the next people, at once.
create or replace function public.staff_alerts_report_v1(p_results jsonb, p_now timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; v_ids uuid[]; v_owner uuid[] := '{}'; v_admins uuid[] := '{}'; v_tg uuid[] := '{}'; v_pushes jsonb := '[]';
begin
  if p_results is null or jsonb_typeof(p_results) <> 'array' then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  for r in select x ->> 'to' as sent_to, x -> 'ids' as ids from jsonb_array_elements(p_results) x where coalesce(x ->> 'sent', '0') = '0' and jsonb_typeof(x -> 'ids') = 'array' loop
    select coalesce(array_agg(s.id order by s.at_once desc, s.opened_at), '{}') into v_ids from public.staff_alerts s where s.closed_at is null and s.id::text in (select jsonb_array_elements_text(r.ids));
    if r.sent_to = 'admins' then
      v_owner := v_owner || array(select s.id from public.staff_alerts s where s.id = any (v_ids) and s.owner_at is null);
      v_tg := v_tg || v_ids;
    elsif r.sent_to = 'user' then v_admins := v_admins || v_ids;
    elsif r.sent_to in ('owner', 'everyone') then v_tg := v_tg || v_ids;
    end if;
  end loop;
  update public.staff_alerts s set owner_at = p_now where s.id = any (v_owner);
  v_tg := array(select s.id from public.staff_alerts s where s.id = any (v_tg) and s.telegram_at is null);
  update public.staff_alerts s set telegram_at = p_now where s.id = any (v_tg);
  if cardinality(v_admins) > 0 then v_pushes := v_pushes || jsonb_build_array(public.staff_alert_push_v1('admins', v_admins, p_now)); end if;
  if cardinality(v_owner) > 0 then v_pushes := v_pushes || jsonb_build_array(public.staff_alert_push_v1('owner', v_owner, p_now)); end if;
  return jsonb_build_object('ok', true, 'pushes', v_pushes, 'telegram',
           (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'text', 'Do now: ' || s.push || ' No phone could be reached.') order by s.opened_at), '[]'::jsonb) from public.staff_alerts s where s.id = any (v_tg)));
end $$;

-- The 5-minute job ran in the last 15 minutes. The other senders ask this before a push that Do now (or the 8 AM line) has taken over: while the job is alive
-- they stay quiet, and when it stops, or was never installed, they send as before. That is the whole switch-over, and the way back.
create or replace function public.staff_alerts_live_v1()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.job_heartbeats h where h.job_name = 'staff-alerts-5m' and h.last_succeeded_at > now() - interval '15 minutes');
$$;

-- 7. The app ------------------------------------------------------------------------------------------------------------------------------------------------
-- owner and admin: everything. finance: payments only. Reading brings the list up to date first, so a thing done a minute ago is already gone.
create or replace function public.staff_alerts_v1()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_prop uuid := public.door_lock_property_v1(null); v_all boolean := v_role in ('owner', 'admin');
begin
  if v_role is null or v_role not in ('owner', 'admin', 'finance') or not public.current_staff_authorized('read_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  perform public.staff_alerts_sync_v1();
  return jsonb_build_object('ok', true,
    'repeat', coalesce((select s.value -> 'repeat' from public.app_settings s where s.key = 'staff_alerts' and jsonb_typeof(s.value) = 'object'), 'true'::jsonb) <> 'false'::jsonb,
    'open', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'kind', s.kind, 'title', s.title, 'detail', s.detail,
                -- what it is about, so the app shows the thing once and opens the right day. A chat has no ref here.
                'ref', case when s.kind <> 'guest' then s.ref end,
                'day', case when s.kind in ('door_code', 'double') then coalesce((select c.checkin_date::text from public.calendar_events c where c.property_id = s.property_id and c.uid = regexp_replace(s.ref, '^air:', '') limit 1),
                  (select greatest(f.detail #>> '{a,from}', f.detail #>> '{b,from}') from public.verifier_findings f where f.key = s.ref limit 1)) end,
                'url', s.url, 'at_once', s.at_once, 'opened_at', s.opened_at, 'gone', s.gone_at is not null,
                'taken_at', s.taken_at, 'taken_by', public.s_inventory_actor_name_v1(s.taken_by), 'mine', coalesce(s.taken_by = auth.uid(), false), 'can_sort', v_all and s.kind <> 'danger' and (s.kind = 'guest' or s.gone_at is not null))
              order by s.at_once desc, s.taken_at is not null, s.opened_at), '[]'::jsonb) from public.staff_alerts s where s.closed_at is null and (v_all or s.kind = 'receipt')),
    'cleared', (select coalesce(jsonb_agg(jsonb_build_object('title', q.title, 'why', q.why, 'at', q.at, 'by', q.by) order by q.at desc), '[]'::jsonb) from (
                  select * from (
                    select s.title, s.closed_note as why, s.closed_at as at, case when s.closed_how = 'person' then public.s_inventory_actor_name_v1(s.closed_by) end as by
                      from public.staff_alerts s where s.closed_at > now() - interval '30 days' and (v_all or s.kind = 'receipt')
                    union all
                    select public.staff_redact_v1(f.title), regexp_replace(f.completion_note, '^Closed automatically: *', ''), f.completed_at, null from public.follow_up_tasks f
                     where v_all and f.property_id = v_prop and f.status = 'done' and f.completed_by is null and f.completed_at > now() - interval '30 days' and f.completion_note ~ '^(Closed automatically|Information only)'
                    union all
                    select public.staff_redact_v1(v.title), 'The next check passed.', v.resolved_at, null from public.verifier_findings v
                     where v_all and v.status = 'resolved' and v.resolved_at > now() - interval '30 days' and not exists (select 1 from public.staff_alerts s where s.ref = left(v.key, 200))
                  ) u order by u.at desc limit 100) q));
end $$;

-- "I've got it". A second person may take it over; p_on false gives it back.
create or replace function public.staff_alert_take_v1(p_id uuid, p_on boolean default true)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); a public.staff_alerts%rowtype;
begin
  select * into a from public.staff_alerts s where s.id = p_id for update;
  if v_role is null or a.id is null or not (v_role in ('owner', 'admin') or (v_role = 'finance' and a.kind = 'receipt')) or not public.current_staff_authorized('read_operations', a.property_id) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if a.closed_at is not null then return jsonb_build_object('ok', false, 'reason', 'closed', 'why', a.closed_note); end if;
  if coalesce(p_on, true) then
    update public.staff_alerts s set taken_at = case when s.taken_by = auth.uid() then s.taken_at else now() end, taken_by = auth.uid() where s.id = p_id returning * into a;
  elsif a.taken_by = auth.uid() then
    update public.staff_alerts s set taken_by = null, taken_at = null where s.id = p_id returning * into a;
  end if;
  return jsonb_build_object('ok', true, 'taken_at', a.taken_at, 'taken_by', public.s_inventory_actor_name_v1(a.taken_by), 'mine', coalesce(a.taken_by = auth.uid(), false));
end $$;

-- "Sorted": a guest chat, or an alert whose cause is gone without proof (a missed door code, a receipt on a booking that ran out). The rest close on the fact.
create or replace function public.staff_alert_sorted_v1(p_id uuid, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); a public.staff_alerts%rowtype;
begin
  perform public.staff_alerts_sync_v1();
  select * into a from public.staff_alerts s where s.id = p_id for update;
  if a.id is null or v_role is null or v_role not in ('owner', 'admin') or not public.current_staff_authorized('manage_operations', a.property_id) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if a.closed_at is not null then return jsonb_build_object('ok', true, 'already', true); end if;
  if a.kind = 'danger' or (a.kind <> 'guest' and a.gone_at is null) then return jsonb_build_object('ok', false, 'reason', 'still_open'); end if;
  update public.staff_alerts s set closed_at = now(), closed_how = 'person', closed_by = auth.uid(), closed_note = coalesce(nullif(left(public.staff_redact_v1(btrim(coalesce(p_note, ''))), 200), ''), 'Sorted.') where s.id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- 8. Rights ---------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare f text;
begin
  foreach f in array array['staff_alert_guest_today_v1(uuid,timestamptz)', 'staff_alert_feed_fresh_v1(uuid,timestamptz)', 'staff_alert_causes_v1(timestamptz)', 'staff_alert_fixed_v1(uuid,text,text,boolean,timestamptz)',
                           'staff_alerts_sync_v1(timestamptz)', 'staff_alerts_tasks_clear_v1(timestamptz)', 'staff_alerts_waiting_v1(uuid,timestamptz)', 'staff_alert_push_v1(text,uuid[],timestamptz,uuid)',
                           'staff_alert_recipients_v1(text,uuid)', 'staff_alerts_tick_v1(timestamptz)', 'staff_alerts_report_v1(jsonb,timestamptz)', 'staff_alerts_live_v1()',
                           'staff_alerts_v1()', 'staff_alert_take_v1(uuid,boolean)', 'staff_alert_sorted_v1(uuid,text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated, service_role', f);
  end loop;
end $g$;
grant execute on function public.staff_alert_recipients_v1(text, uuid), public.staff_alerts_tick_v1(timestamptz), public.staff_alerts_report_v1(jsonb, timestamptz), public.staff_alerts_live_v1() to service_role;
grant execute on function public.staff_alerts_v1(), public.staff_alert_take_v1(uuid, boolean), public.staff_alert_sorted_v1(uuid, text) to authenticated;
