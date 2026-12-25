-- staff_notices_20270208: the notices that still reached people only in Telegram or e-mail, in the Staff app (owner, 25 Dec 2026: "all interactions, notices should be in the
-- cascade app, not in telegram. Telegram now serves only as back up"; drawings 8 and 9, "Yes to both"). DRAFT: applying it needs the owner's own yes. Needs
-- staff_alerts_20270207 and its cron. Telegram keeps every post and button. Nothing here messages a guest or writes to Airbnb.
--
--   stay_missing_v1            what a confirmed booking still misses: names, ID photos, the refundable deposit. THE RULE IS THE GUEST'S BOOKING PAGE (stay.html, prepare):
--                              the people of intake_guest_context_v1, the booker added when absent, padded to the number of guests. The test compares the two.
--   Do now, kind 'details'     from 24 hours before check-in, in place of "Door code not sent" (a fault with the code itself keeps its own row). Ends at the check-in time.
--   staff_details_reminder_v1  "Copy reminder": a fresh link to the guest's own booking page (guest_access_tokens, as Telegram's /intake makes it) and what is missing. The app
--                              only copies. On Do now it also marks "I've got it" and keeps the phone quiet until 8 AM the next morning: only the guest can send these.
--                              Refused while the app's own arrival message to that guest is still to go (stay_arrival_message_v1), so nobody gets the same ask twice.
--   staff_notices_v1           the app's one read: missing, todo (seven kinds) and good (five kinds), each from the same facts Telegram uses. Owner and admin: all. Finance:
--                              money only. Cleaner, inspector, supplies: a cancelled arrival's date, no name.
--   staff_notice_act_v1        the buttons: OK, Blocked on Airbnb, Open the night, Keep it blocked, the answer to "what is it?", Save.
--   staff_notice_pushes_v1     two single buzzes, by day only: a cancelled arrival within 3 days, and a guest who booked the night of a power cut. Sent by the 5-minute job.
--   staff_notice_marks         who tapped OK, or copied a reminder, and when.
-- No person's name is written here; the lock-screen words carry no name, contact, amount or item.

do $g$
declare r text;
begin
  foreach r in array array['public.staff_alerts', 'public.guest_companions', 'public.guest_access_tokens', 'public.airbnb_reservations', 'public.stay_staying', 'public.booking_payments',
                           'public.ops_notices', 'public.telegram_pending', 'public.concierge_threads', 'public.guest_companion_history', 'public.job_heartbeats'] loop
    if to_regclass(r) is null then raise exception 'staff notices: % is missing', r using errcode = '55000'; end if;
  end loop;
  foreach r in array array['public.staff_alert_causes_v1(timestamptz)', 'public.staff_alerts_tick_v1(timestamptz)', 'public.staff_alert_feed_fresh_v1(uuid,timestamptz)', 'public.intake_guest_context_v1(text)',
                           'public.save_guest_profile_v1(uuid,jsonb,integer,text)', 'public.save_guest_companion_v1(uuid,uuid,jsonb,integer,text)', 'public.staff_push_claim_v1(text)', 'public._booking_policy_v1()'] loop
    if to_regprocedure(r) is null then raise exception 'staff notices: % is missing', r using errcode = '55000'; end if;
  end loop;
end $g$;

-- 1. Tables -----------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.staff_notice_marks (
  property_id uuid not null references public.properties(id),
  key         text not null check (char_length(key) between 1 and 300),   -- '<kind>:<ref>', or 'remind:<booking id>'
  at          timestamptz not null default now(),
  by          uuid references auth.users(id) on delete set null,
  primary key (property_id, key)
);
alter table public.staff_notice_marks enable row level security;
revoke all on public.staff_notice_marks from public, anon, authenticated, service_role;

alter table public.staff_alerts add column if not exists quiet_until timestamptz; -- a reminder was copied: no buzz before this
alter table public.staff_alerts drop constraint if exists staff_alerts_kind_check;
alter table public.staff_alerts add constraint staff_alerts_kind_check check (kind in ('guest', 'door_code', 'lock', 'double', 'blocks', 'receipt', 'check', 'danger', 'details'));

-- 2. What a booking still misses ------------------------------------------------------------------------------------------------------------------------------
-- The page's words(), exactName() and sameName().
create or replace function public.stay_name_words_v1(p text)
returns text[] language sql immutable set search_path = '' as $$
  select coalesce(array_agg(t.w order by t.o), '{}') from unnest(string_to_array(btrim(regexp_replace(translate(lower(coalesce(p, '')), '‘’', ''''''), '\s+', ' ', 'g')), ' ')) with ordinality t(w, o) where t.w <> '';
$$;
create or replace function public.stay_same_name_v1(a text, b text)
returns boolean language sql immutable set search_path = '' as $$
  select cardinality(z.x) > 0 and (z.x = z.y or (least(cardinality(z.x), cardinality(z.y)) >= 2 and case when cardinality(z.x) <= cardinality(z.y) then z.x <@ z.y else z.y <@ z.x end))
    from (select public.stay_name_words_v1(a) as x, public.stay_name_words_v1(b) as y) z;
$$;

-- One confirmed booking, direct or Airbnb. null = not a confirmed stay that is still ahead or on. ids = names without a photo, blank = guests without a name.
create or replace function public.stay_missing_v1(p_booking_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r record; c public.calendar_events%rowtype; s public.stay_staying%rowtype; v_ids text[]; v_total integer; v_ask numeric; v_paid boolean; v_has boolean;
begin
  select x.* into r from (
    select b.id, b.property_id, b.guest_id, 'direct'::text as kind, b.checkin_date, b.checkout_date, b.pax::integer as pax, coalesce(nullif(btrim(b.guest_name), ''), g.name) as guest_name, b.security_deposit_required as dep
      from public.booking_inquiries b left join public.guests g on g.id = b.guest_id where b.id = p_booking_id and b.source = 'direct' and b.status = 'confirmed'
    union all
    select a.id, a.property_id, a.guest_id, 'airbnb', a.checkin_date, a.checkout_date, a.guest_count, coalesce(g.name, a.guest_name), null
      from public.airbnb_reservations a left join public.guests g on g.id = a.guest_id where a.id = p_booking_id and a.source = 'airbnb' and a.status = 'confirmed' and a.cancelled_at is null) x limit 1;
  if not found or r.checkout_date < (now() at time zone 'Asia/Manila')::date then return null; end if;
  select * into c from public.calendar_events e
   where e.property_id = r.property_id and e.status = 'confirmed' and (e.uid = 'cascade-direct-' || r.id::text or e.linked_reservation_id = r.id)
   order by (e.uid = 'cascade-direct-' || r.id::text) desc, e.uid limit 1;
  select * into s from public.stay_staying x where x.property_id = r.property_id and x.stay_uid = c.uid;

  -- the people the guest's page lists (intake_guest_context_v1), then its own two steps: the booker when absent, and one line for each guest of the booking
  with people as (
    select w.name, w.has_id, row_number() over (order by w.k, w.at, w.o) as n
      from (select k.name, k.id_photo_path is not null as has_id, 0 as k, k.created_at as at, 0::bigint as o
              from public.guest_companions k where k.guest_id = r.guest_id and not (k.id = any (coalesce(s.left_out, '{}'::uuid[])))
            union all
            select t.x, false, 1, null, t.o from (
              select btrim(n.x) as x, n.o, row_number() over (order by n.o) as i,
                     count(*) over () + (select count(*) from unnest(string_to_array(s.names, ',')) y(z), public.guest_companions k
                                          where k.guest_id = r.guest_id and lower(btrim(k.name)) = lower(btrim(y.z)) and lower(btrim(y.z)) <> lower(btrim(coalesce(r.guest_name, ''))))
                     - (select count(*) from public.guest_companions k where k.guest_id = r.guest_id and not (k.id = any (coalesce(s.left_out, '{}'::uuid[])))
                                              and lower(btrim(k.name)) <> lower(btrim(coalesce(r.guest_name, '')))) as missing
                from unnest(string_to_array(s.names, ',')) with ordinality n(x, o)
               where r.guest_id is not null and btrim(n.x) <> '' and lower(btrim(n.x)) <> lower(btrim(coalesce(r.guest_name, '')))
                 and not exists (select 1 from public.guest_companions k where k.guest_id = r.guest_id and lower(btrim(k.name)) = lower(btrim(n.x)))) t
             where t.i <= t.missing) w),
  list as (
    select coalesce(r.guest_name, '') as name, false as has_id, 0::bigint as n where not exists (select 1 from people p where public.stay_same_name_v1(p.name, r.guest_name))
    union all select p.name, p.has_id, p.n from people p)
  select coalesce(array_agg(l.name order by l.n) filter (where not l.has_id and btrim(l.name) <> ''), '{}'), greatest(count(*), least(r.pax, 12), 1) - count(*) + count(*) filter (where not l.has_id and btrim(l.name) = '')
    into v_ids, v_total from (select * from list order by n limit 12) l;

  if r.kind = 'direct' then
    v_paid := r.dep is not null and coalesce((select sum(p.amount) from public.booking_payments p where p.booking_id = r.id and p.kind = 'security_deposit' and p.direction = 'in' and p.voided_at is null), 0) >= r.dep;
    v_ask := case when not v_paid then coalesce(r.dep, (public._booking_policy_v1() ->> 'deposit_required')::numeric) end;
  end if;
  return jsonb_build_object('id', r.id, 'property_id', r.property_id, 'kind', r.kind, 'uid', c.uid, 'name', r.guest_name, 'can_page', r.kind = 'direct' or r.guest_id is not null,
    'checkin_date', r.checkin_date, 'checkout_date', r.checkout_date, 'created_at', c.created_at,
    'at_in', (r.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila',
    'at_out', (r.checkout_date + coalesce(c.checkout_time, public._stay_house_time_v1('out'))) at time zone 'Asia/Manila',
    'ids', to_jsonb(v_ids), 'own', exists (select 1 from unnest(v_ids) i where public.stay_same_name_v1(i, r.guest_name)), 'blank', v_total, 'deposit', v_ask, 'deposit_by', r.checkin_date - 1,
    'open', cardinality(v_ids) > 0 or v_total > 0 or v_ask is not null);
end $$;

-- "2 IDs, 1 more name and ID and the deposit": the same words on Do now, on the list and nowhere else.
create or replace function public.stay_missing_words_v1(m jsonb)
returns text language sql immutable set search_path = '' as $$
  select regexp_replace(array_to_string(array_remove(array[
           case when jsonb_array_length(m -> 'ids') > 0 then jsonb_array_length(m -> 'ids') || case when jsonb_array_length(m -> 'ids') = 1 then ' ID' else ' IDs' end end,
           case when (m ->> 'blank')::integer > 0 then (m ->> 'blank') || case when (m ->> 'blank')::integer = 1 then ' more name with ID' else ' more names with ID' end end,
           case when m ->> 'deposit' is not null then 'the deposit' end], null), ', '), ', ([^,]*)$', ' and \1');
$$;

-- Every confirmed booking with something missing, up to p_days before check-in and until check-out, soonest first.
create or replace function public.stay_missing_list_v1(p_property_id uuid, p_now timestamptz default now(), p_days integer default 7)
returns setof jsonb language sql stable security definer set search_path = '' as $$
  select m.x from (
    select public.stay_missing_v1(b.id) as x from public.booking_inquiries b
     where b.property_id = p_property_id and b.source = 'direct' and b.status = 'confirmed' and b.checkin_date <= (p_now at time zone 'Asia/Manila')::date + p_days and b.checkout_date >= (p_now at time zone 'Asia/Manila')::date
    union all
    select public.stay_missing_v1(a.id) from public.airbnb_reservations a
     where a.property_id = p_property_id and a.source = 'airbnb' and a.status = 'confirmed' and a.cancelled_at is null
       and a.checkin_date <= (p_now at time zone 'Asia/Manila')::date + p_days and a.checkout_date >= (p_now at time zone 'Asia/Manila')::date) m
   where (m.x ->> 'open')::boolean and (m.x ->> 'at_out')::timestamptz > p_now order by m.x ->> 'at_in', m.x ->> 'id';
$$;

-- The arrival message the app already sends by itself carries the same ask (guest-messages, pre_arrival; direct bookings only). next = it goes out at that time,
-- sent = the guest has it, held = it waits for a person. Null = none for this booking, so a reminder is the only one.
create or replace function public.stay_arrival_message_v1(m jsonb, p_now timestamptz default now())
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('state', case when x.state = 'next' then 'next' when x.state in ('sent', 'sent_by_hand') then 'sent' else 'held' end, 'at', x.at_ts)
    from public.message_states_v1(p_now, ((m ->> 'checkin_date')::date - 40)::timestamp at time zone 'Asia/Manila', ((m ->> 'checkout_date')::date + 40)::timestamp at time zone 'Asia/Manila',
                                  (m ->> 'property_id')::uuid, (m ->> 'id')::uuid) x
   where m ->> 'kind' = 'direct' and x.message_key = 'pre_arrival' and x.state in ('next', 'sent', 'sent_by_hand', 'needs_you', 'held') limit 1;
$$;

-- The stay's guest still owes details and is due within 24 hours: the code is not late, it waits (his rule: the code goes out once everything is in).
create or replace function public.stay_waits_details_v1(p_property_id uuid, p_uid text, p_now timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.calendar_events c
                   cross join lateral public.stay_missing_v1(case when c.uid ~ '^cascade-direct-[0-9a-fA-F-]{36}$' then right(c.uid, 36)::uuid else c.linked_reservation_id end) m
                  where c.property_id = p_property_id and c.uid = p_uid and c.status = 'confirmed' and (m ->> 'open')::boolean and (m ->> 'at_in')::timestamptz > p_now);
$$;

-- 3. The other notices, each from the facts Telegram uses -------------------------------------------------------------------------------------------------------
-- Every one of these nights is closed on Airbnb's own calendar (power-watch plan.ts, airbnbBlocks). A guest's reservation is not a block.
create or replace function public.staff_notice_air_blocked_v1(p_property_id uuid, p_nights jsonb)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_array_length(p_nights), 0) > 0 and not exists (
    select 1 from jsonb_array_elements_text(p_nights) n where not exists (
      select 1 from public.calendar_events c where c.property_id = p_property_id and c.source = 'airbnb' and c.status = 'blocked' and c.checkin_date <= n::date and c.checkout_date > n::date));
$$;

-- Someone has to do something. key names the thing; data is what the app words. money = finance may read it.
create or replace function public.staff_notice_todo_v1(p_property_id uuid, p_now timestamptz default now())
returns table(kind text, key text, data jsonb, since timestamptz, money boolean) language plpgsql stable security definer set search_path = '' as $$
declare v_today date := (p_now at time zone 'Asia/Manila')::date;
begin
  -- a cancelled arrival that was 3 days away or less; an earlier one is only good to know
  return query
    select 'cancelled'::text, 'cancelled:' || z.id, jsonb_build_object('name', z.name, 'day', z.checkin_date, 'source', z.src), z.at, false
      from public.staff_notice_cancelled_v1(p_property_id, p_now) z
     where z.near and z.checkin_date >= v_today and not exists (select 1 from public.staff_notice_marks k where k.property_id = p_property_id and k.key = 'cancelled:' || z.id);

  -- "I paid" in the chat, and no receipt (messenger-concierge, paid_bump_at)
  return query
    select 'paid'::text, 'paid:' || b.id, jsonb_build_object('id', b.id, 'name', b.guest_name, 'day', b.checkin_date, 'amount', case when b.deposit_amount > 0 then b.deposit_amount else b.total_amount end), max(t.said), true
      from (select c.booking_flow ->> 'booking_id' as bid, (c.booking_flow ->> 'paid_bump_at')::timestamptz as said from public.concierge_threads c
             where c.booking_flow ->> 'paid_bump_at' is not null and c.booking_flow ->> 'booking_id' ~ '^[0-9a-fA-F-]{36}$') t
      join public.booking_inquiries b on b.id = t.bid::uuid
     where b.property_id = p_property_id and b.source = 'direct' and b.status = 'pending' and b.receipt_image_path is null and b.checkin_date >= v_today group by b.id;

  -- Airbnb pays the day after check-in (finance-watch): no payout e-mail two days on. Older than 60 days is the monthly review's.
  return query
    select 'payout'::text, 'payout:' || a.id, jsonb_build_object('name', a.guest_name, 'day', a.checkin_date, 'amount', a.host_payout, 'days', v_today - a.checkin_date), (a.checkin_date + 2)::timestamp at time zone 'Asia/Manila', true
      from public.airbnb_reservations a
     where a.property_id = p_property_id and a.source = 'airbnb' and a.status = 'confirmed' and a.payout_email_message_id is null and a.payout_date is null and a.checkin_date between v_today - 60 and v_today - 2
       and not exists (select 1 from public.staff_notice_marks k where k.property_id = p_property_id and k.key = 'payout:' || a.id);

  -- power cuts: the state power-watch keeps (app_settings power_watch_notice:<date>), and Airbnb's own calendar as the proof
  return query
    with st as (
      select s.value as v, (s.value ->> 'date')::date as d, coalesce(s.value -> 'blocked', '[]'::jsonb) as blocked, public.staff_notice_air_blocked_v1(p_property_id, s.value -> 'blocked') as closed,
             exists (select 1 from public.ops_notices o where o.property_id = p_property_id and o.notice_type = 'brownout' and o.is_active and o.effective_date = (s.value ->> 'date')::date) as on_board
        from public.app_settings s where s.key like 'power\_watch\_notice:%' and s.value ->> 'date' ~ '^20[0-9]{2}-[0-9]{2}-[0-9]{2}$' and (s.value ->> 'date')::date >= v_today)
    select 'power'::text, 'power:' || st.d, jsonb_build_object('day', st.d, 'time', st.v ->> 'time', 'hours', st.v -> 'hours', 'nights', st.blocked, 'again', st.v ->> 'doneAt' is not null),
           coalesce((st.v ->> 'cardAt')::timestamptz, p_now), false
      from st where st.v ->> 'status' = 'active' and st.on_board and jsonb_array_length(st.blocked) > 0 and not st.closed and st.v ->> 'cancelAskedAt' is null
               and coalesce(st.v #>> '{card,kind}', '') <> 'cancel' and st.v ->> 'seenAt' is null
               -- "Blocked on Airbnb" was tapped: back only when Airbnb's calendar, read since, still shows a night open three hours later
               and (st.v ->> 'doneAt' is null or ((st.v ->> 'doneAt')::timestamptz <= p_now - interval '3 hours' and public.staff_alert_feed_fresh_v1(p_property_id, p_now)))
    union all
    select 'power_off', 'power_off:' || st.d, jsonb_build_object('day', st.d, 'nights', coalesce(nullif(st.blocked, '[]'::jsonb), st.v -> 'nights'), 'here', st.v ->> 'status' = 'active'),
           coalesce((st.v ->> 'cancelAskedAt')::timestamptz, (st.v ->> 'releasedAt')::timestamptz, p_now), false
      from st where ((st.v ->> 'status' = 'active' and jsonb_array_length(st.blocked) > 0 and (st.v ->> 'cancelAskedAt' is not null or st.v #>> '{card,kind}' = 'cancel'))
                     or (st.v ->> 'status' = 'released' and public.staff_notice_air_blocked_v1(p_property_id, st.v -> 'nights')))
               and not exists (select 1 from public.staff_notice_marks k where k.property_id = p_property_id and k.key = 'power_off:' || st.d)
    union all
    select 'power_guest', 'power_guest:' || st.d || ':' || c.uid, jsonb_build_object('day', st.d, 'name', c.guest_name, 'time', st.v ->> 'time', 'hours', st.v -> 'hours'), greatest(c.created_at, (st.v ->> 'cardAt')::timestamptz), false
      from st join public.calendar_events c on c.property_id = p_property_id and c.status = 'confirmed'
       and exists (select 1 from jsonb_array_elements_text(st.blocked) n where n::date >= v_today and c.checkin_date <= n::date and c.checkout_date > n::date)
     where st.v ->> 'status' = 'active' and st.on_board and st.v ->> 'cancelAskedAt' is null and coalesce(st.v #>> '{card,kind}', '') <> 'cancel'
       and not exists (select 1 from public.staff_notice_marks k where k.property_id = p_property_id and k.key = 'power_guest:' || st.d || ':' || c.uid);

  -- a block on Airbnb nobody has explained: calendar-sync saved it as maintenance and asked once
  return query
    select 'block'::text, 'block:' || c.uid, jsonb_build_object('uid', c.uid, 'day', c.checkin_date, 'until', c.checkout_date), coalesce(c.recon_alerted_at, c.created_at), false
      from public.calendar_events c where c.property_id = p_property_id and c.source = 'airbnb' and c.status = 'blocked' and c.block_reason_source = 'assumed' and c.checkout_date > v_today;

  -- a number or names read from an Airbnb message (airbnb-email-sync), waiting for Save
  return query
    select 'contact'::text, 'contact:' || t.id, jsonb_build_object('id', t.id, 'name', t.payload #>> '{plan,guestName}', 'phone', t.payload #>> '{plan,phone}' is not null,
             'replaces', coalesce((t.payload #>> '{plan,replacesPhone}')::boolean, false), 'names', coalesce(t.payload #> '{plan,newNames}', '[]'::jsonb)), t.created_at, false
      from public.telegram_pending t
     where t.kind = 'guest_save' and t.expires_at > p_now and t.payload #>> '{plan,via}' = 'airbnb' and t.payload #>> '{plan,kind}' = 'chat'
       and exists (select 1 from public.guests g where g.id::text = t.payload #>> '{plan,guestId}' and g.property_id = p_property_id);
end $$;

-- Cancelled bookings of the last 30 days: Airbnb's own word, or a direct stay that had been confirmed. near = it was cancelled 3 days or less before check-in.
create or replace function public.staff_notice_cancelled_v1(p_property_id uuid, p_now timestamptz)
returns table(id text, name text, src text, checkin_date date, at timestamptz, near boolean) language sql stable security definer set search_path = '' as $$
  select x.id, x.name, x.src, x.checkin_date, x.at, x.checkin_date - (x.at at time zone 'Asia/Manila')::date <= 3 from (
    select a.id::text as id, a.guest_name as name, 'Airbnb'::text as src, a.checkin_date, a.cancelled_at as at from public.airbnb_reservations a
     where a.property_id = p_property_id and a.source = 'airbnb' and a.status = 'cancelled' and a.cancelled_at > p_now - interval '30 days'
    union all
    select c.uid, c.guest_name, 'Direct', c.checkin_date, c.updated_at from public.calendar_events c
     where c.property_id = p_property_id and c.uid like 'cascade-direct-%' and c.status = 'cancelled' and c.updated_at > p_now - interval '30 days') x;
$$;

-- Good to know: the last 24 hours, nobody has to do anything.
create or replace function public.staff_notice_good_v1(p_property_id uuid, p_now timestamptz default now())
returns table(kind text, data jsonb, at timestamptz, money boolean) language sql stable security definer set search_path = '' as $$
  select 'booking', jsonb_build_object('name', a.guest_name, 'day', a.checkin_date, 'nights', a.checkout_date - a.checkin_date, 'source', 'Airbnb'), a.created_at, false
    from public.airbnb_reservations a where a.property_id = p_property_id and a.source = 'airbnb' and a.status = 'confirmed' and a.created_at > p_now - interval '24 hours'
  union all
  select 'booking', jsonb_build_object('name', c.guest_name, 'day', c.checkin_date, 'nights', c.checkout_date - c.checkin_date, 'source', 'Direct'), r.at, false
    from public.calendar_events c join lateral (select min(p.created_at) as at from public.booking_payments p where p.booking_id::text = right(c.uid, 36) and p.kind = 'stay' and p.direction = 'in') r on true
   where c.property_id = p_property_id and c.uid like 'cascade-direct-%' and c.status = 'confirmed' and coalesce(r.at, c.created_at) > p_now - interval '24 hours'
  union all
  select 'ids', jsonb_build_object('name', max(g.name), 'people', count(distinct h.companion_id), 'still', (
           select public.stay_missing_words_v1(z.m) from (
             select public.stay_missing_v1(b.id) as m, b.checkin_date from public.booking_inquiries b where b.guest_id = h.guest_id and b.source = 'direct' and b.status = 'confirmed' and b.checkout_date >= (p_now at time zone 'Asia/Manila')::date
             union all
             select public.stay_missing_v1(a.id), a.checkin_date from public.airbnb_reservations a where a.guest_id = h.guest_id and a.source = 'airbnb' and a.status = 'confirmed' and a.checkout_date >= (p_now at time zone 'Asia/Manila')::date) z
            where (z.m ->> 'open')::boolean order by z.checkin_date limit 1)), max(h.changed_at), false
    from public.guest_companion_history h join public.guests g on g.id = h.guest_id and g.property_id = p_property_id
   where h.reason like 'guest form %' and h.changed_at > p_now - interval '24 hours' group by h.guest_id
  union all
  select 'payout', jsonb_build_object('name', a.guest_name, 'amount', coalesce(a.payout_amount, a.host_payout)), a.payout_date::timestamp at time zone 'Asia/Manila', true
    from public.airbnb_reservations a where a.property_id = p_property_id and a.source = 'airbnb' and a.payout_email_message_id is not null and a.payout_date >= (p_now at time zone 'Asia/Manila')::date - 1
  union all
  select 'hold', jsonb_build_object('name', b.guest_name, 'day', b.checkin_date), b.updated_at, true
    from public.booking_inquiries b where b.property_id = p_property_id and b.source = 'direct' and b.status = 'expired' and b.updated_at > p_now - interval '24 hours'
  union all
  select 'cancelled', jsonb_build_object('name', z.name, 'day', z.checkin_date, 'source', z.src), z.at, false
    from public.staff_notice_cancelled_v1(p_property_id, p_now) z where not z.near and z.at > p_now - interval '24 hours'
  union all
  -- a reading that broke the order, or a stay that used more than twice the usual (submit-cleaning: at least 3 readings in the 90 days before)
  select 'meter', jsonb_build_object('order', m.meter_flag = 'under_review', 'power', m.kwh_per_night > 2 * u.kwh, 'water', m.m3_per_night > 2 * u.m3, 'day', s.checkout_date), m.recorded_at, false
    from public.meter_readings m left join public.cleaning_sessions s on s.id = m.session_id
    left join lateral (select case when count(o.kwh_per_night) >= 3 then avg(o.kwh_per_night) end as kwh, case when count(o.m3_per_night) >= 3 then avg(o.m3_per_night) end as m3
                         from public.meter_readings o where o.property_id = m.property_id and o.id <> m.id and o.recorded_at between m.recorded_at - interval '90 days' and m.recorded_at and o.meter_flag is distinct from 'under_review') u on true
   where m.property_id = p_property_id and m.recorded_at > p_now - interval '24 hours' and (m.meter_flag = 'under_review' or m.kwh_per_night > 2 * u.kwh or m.m3_per_night > 2 * u.m3);
$$;

-- 4. The two single buzzes, by day only (7 AM to 9 PM), each claimed once ------------------------------------------------------------------------------------------
create or replace function public.staff_notice_pushes_v1(p_now timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_prop uuid := public.door_lock_property_v1(null); v_out jsonb := '[]'; r record; v_day text;
begin
  if (p_now at time zone 'Asia/Manila')::time not between time '07:00' and time '20:59' then return v_out; end if;
  for r in select t.kind, t.key, (t.data ->> 'day')::date as day from public.staff_notice_todo_v1(v_prop, p_now) t where t.kind in ('cancelled', 'power_guest') loop
    continue when not public.staff_push_claim_v1(left('notice:' || r.key, 200));
    v_day := to_char(r.day, 'FMDy FMDD FMMon');
    v_out := v_out || jsonb_build_array(jsonb_build_object('to', 'admins', 'ids', '[]'::jsonb, 'title', 'Cascade Staff', 'url', './#home', 'tag', 'notice-' || md5(r.key), 'urgent', false, 'ttl', 14400,
      'body', case r.kind when 'cancelled' then 'Cancelled: the guest who was to arrive ' || v_day || '.' else 'A guest is booked on the day of the power cut, ' || v_day || '.' end));
    -- the people who prepare: only when nobody else arrives that day
    if r.kind = 'cancelled' and not exists (select 1 from public.calendar_events c where c.property_id = v_prop and c.status = 'confirmed' and c.checkin_date = r.day) then
      v_out := v_out || jsonb_build_array(jsonb_build_object('to', 'prep', 'ids', '[]'::jsonb, 'title', 'Cascade Staff', 'url', './#home', 'tag', 'notice-prep-' || md5(r.key), 'urgent', false, 'ttl', 14400,
        'body', 'No arrival on ' || v_day || '. The booking was cancelled.'));
    end if;
  end loop;
  return v_out;
end $$;

-- 5. Do now learns "details" (the functions of staff_alerts_20270207, each patched on an anchor between two md5 guards: 55000 and nothing changes on an unknown body) ------------
do $patch$
declare r record; v_def text; v_md5 text;
begin
  for r in select * from (values
    ('public.staff_alert_causes_v1(timestamptz)', 'c12a10a6482ee526c1319deb1d96731f', '50c332ad0d423cdc0cb4ff8672134648', array[
      $a$when d.sent_at is null then 'unsent' end as why$a$, $b$when d.sent_at is null and not public.stay_waits_details_v1(c.property_id, c.uid, p_now) then 'unsent' end as why$b$,
      $a$  -- lock: opens only when$a$, $b$  -- details: a guest who arrives within 24 hours still owes names, IDs or the deposit (staff_notices_20270208)
  return query
    select v_prop, 'details'::text, m ->> 'id', 'Details missing' || coalesce(': ' || nullif(left(public.staff_redact_v1(split_part(btrim(m ->> 'name'), ' ', 1)), 20), ''), ''),
           'Arrives ' || w.d || ' at ' || to_char(w.t at time zone 'Asia/Manila', 'FMHH12:MI am') || '. Needs ' || public.stay_missing_words_v1(m),
           'a guest who arrives ' || w.d || ' still has details missing.', './#home'::text, false,
           (m ->> 'checkin_date')::date <= v_today and ((p_now at time zone 'Asia/Manila')::time >= time '07:00' or w.t <= p_now + interval '3 hours'), w.t - interval '24 hours', true
      from public.stay_missing_list_v1(v_prop, p_now, 1) m
      cross join lateral (select (m ->> 'at_in')::timestamptz as t, case when (m ->> 'checkin_date')::date <= v_today then 'today' else 'tomorrow' end as d) w
     where w.t > p_now and w.t <= p_now + interval '24 hours' and coalesce((m ->> 'created_at')::timestamptz, p_now - interval '1 day') <= p_now - interval '15 minutes';

  -- lock: opens only when$b$]),
    ('public.staff_alert_fixed_v1(uuid,text,text,boolean,timestamptz)', 'aa4a54c3be8a84329dc9c7d6227a948a', '63383cb0b77498243a6780f533fdb7ca', array[
      $a$      if public.door_code_guest_in_v1(p_property_id, p_ref) is not null then return 'The guest is in.'; end if;$a$, $b$      if public.door_code_guest_in_v1(p_property_id, p_ref) is not null then return 'The guest is in.'; end if;
      if public.stay_waits_details_v1(p_property_id, p_ref, p_now) then return 'The code waits for the guest''s details.'; end if;$b$,
      $a$    when 'danger' then return 'The warning ended.';$a$, $b$    when 'details' then
      select public.stay_missing_v1(b.id) as m into d from (select p_ref::uuid as id) b;
      return case when d.m is null then 'The stay is no longer booked.' when not (d.m ->> 'open')::boolean then 'Everything is in.' when (d.m ->> 'at_in')::timestamptz <= p_now then 'The check-in time has come.'
                  when (d.m ->> 'at_in')::timestamptz > p_now + interval '24 hours' then 'The arrival moved to a later day.' end;
    when 'danger' then return 'The warning ended.';$b$]),
    ('public.staff_alerts_waiting_v1(uuid,timestamptz)', '0b582ac498c0bfd43078d1dac6a58ae2', 'c5d8d9f44d58c25b24351d9d07d65ffc', array[
      $a$from public.verifier_findings f where f.status = 'open' and not exists$a$, $b$from public.verifier_findings f where f.status = 'open' and f.check_id <> 'V6' and not exists$b$,
      $a$coalesce(f.source_kind, '') not in ('low_stock', 'item_request'))$a$, $b$coalesce(f.source_kind, '') not in ('low_stock', 'item_request', 'guest_details', 'calendar_block'))
    union all select 'notices', (select count(*) from public.staff_notice_todo_v1(p_property_id, p_now))$b$]),
    ('public.staff_alert_recipients_v1(text,uuid)', 'c9160e7fc4d612a7bf03970dc494bb58', 'c8c5919ee8534bf84c7a497cc7d98842', array[
      $a$when 'everyone' then true$a$, $b$when 'everyone' then true when 'prep' then p.role in ('cleaner', 'inspector', 'supplies')$b$]),
    ('public.staff_alerts_tick_v1(timestamptz)', 'ae6d4803180598052e77fe576a05a931', '037d9fa5ead6f918b0594730f447a428', array[
      $a$    v_taken := a.taken_at is not null or a.gone_at is not null;$a$, $b$    continue when a.quiet_until > p_now; -- a reminder was copied: only the guest can act now
    v_taken := a.taken_at is not null or a.gone_at is not null;$b$,
      $a$  select count(*) into v_open from public.staff_alerts s where s.closed_at is null;$a$, $b$  v_pushes := v_pushes || public.staff_notice_pushes_v1(p_now);
  select count(*) into v_open from public.staff_alerts s where s.closed_at is null;$b$]),
    ('public.staff_alert_take_v1(uuid,boolean)', 'd154ed6ebfc1ce81134bd6ca0f3ed91a', 'e878f5ee0f905fab14396c84cb72af57', array[
      $a$set taken_by = null, taken_at = null where s.id = p_id$a$, $b$set taken_by = null, taken_at = null, quiet_until = null where s.id = p_id$b$]),
    ('public.staff_alerts_v1()', 'bba9627de49e8ce8f27c21c2a0825276', 'a94181980eb21466327ed85fccc0ae2b', array[
      $a$'day', case when s.kind in$a$, $b$'copied_at', case when s.kind = 'details' then (select k.at from public.staff_notice_marks k where k.property_id = s.property_id and k.key = 'remind:' || s.ref) end,
                'day', case when s.kind = 'details' then public.stay_missing_v1(s.ref::uuid) ->> 'checkin_date' when s.kind in$b$])
  ) as t(fn, md5_from, md5_to, edits) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to; -- already done
    if v_md5 is distinct from r.md5_from then
      raise exception 'staff notices: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    for i in 1 .. array_length(r.edits, 1) / 2 loop
      if (length(v_def) - length(replace(v_def, r.edits[2 * i - 1], ''))) <> length(r.edits[2 * i - 1]) then
        raise exception 'staff notices: anchor % is not in % exactly once', i, r.fn using errcode = '55000';
      end if;
      v_def := replace(v_def, r.edits[2 * i - 1], r.edits[2 * i]);
    end loop;
    execute v_def;
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 <> r.md5_to then raise exception 'staff notices: % came out as md5 %', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $patch$;

-- 6. The app -------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.staff_notices_v1()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_prop uuid := public.door_lock_property_v1(null); v_all boolean := v_role in ('owner', 'admin'); v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  if v_role is null or not public.current_staff_authorized('read_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if v_role in ('cleaner', 'inspector', 'supplies') then -- a date they were getting ready for, no name
    return jsonb_build_object('ok', true, 'off', (select coalesce(jsonb_agg(distinct z.checkin_date), '[]'::jsonb) from public.staff_notice_cancelled_v1(v_prop, now()) z
             where z.near and z.checkin_date >= v_today and not exists (select 1 from public.calendar_events c where c.property_id = v_prop and c.status = 'confirmed' and c.checkin_date = z.checkin_date)));
  end if;
  if not v_all and v_role <> 'finance' then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  return jsonb_build_object('ok', true,
    -- the older tasks for the same things (daily-digest, calendar-sync): the app leaves them out of To do, the Tasks tab keeps them
    'tasks', case when v_all then (select coalesce(jsonb_agg(f.id), '[]'::jsonb) from public.follow_up_tasks f where f.property_id = v_prop and f.status in ('open', 'in_progress')
               and (f.source_kind = 'calendar_block' or (f.source_kind = 'guest_details' and exists ( -- '<check-in>:<guest>': only while the list says it; a task that is left with the mobile number alone stays
                 select 1 from public.stay_missing_list_v1(v_prop) m left join public.booking_inquiries b on b.id::text = m ->> 'id' left join public.airbnb_reservations a on a.id::text = m ->> 'id'
                  where f.source_ref = (m ->> 'checkin_date') || ':' || coalesce(b.guest_id, a.guest_id)::text)))) else '[]'::jsonb end,
    'missing', case when v_all then (select coalesce(jsonb_agg(jsonb_build_object('id', m ->> 'id', 'name', m ->> 'name', 'day', m ->> 'checkin_date', 'needs', public.stay_missing_words_v1(m), 'msg', public.stay_arrival_message_v1(m), 'soon', (m ->> 'at_in')::timestamptz <= now() + interval '24 hours', 'here', (m ->> 'at_in')::timestamptz <= now(),
                 'copied_at', (select k.at from public.staff_notice_marks k where k.property_id = v_prop and k.key = 'remind:' || (m ->> 'id'))) order by m ->> 'at_in', m ->> 'id'), '[]'::jsonb) from public.stay_missing_list_v1(v_prop) m) else '[]'::jsonb end,
    'todo', (select coalesce(jsonb_agg(jsonb_build_object('kind', t.kind, 'key', t.key, 'data', t.data, 'since', t.since) order by t.since), '[]'::jsonb) from public.staff_notice_todo_v1(v_prop) t where v_all or t.money),
    'good', (select coalesce(jsonb_agg(jsonb_build_object('kind', g.kind, 'data', g.data, 'at', g.at) order by g.at desc), '[]'::jsonb) from public.staff_notice_good_v1(v_prop) g where v_all or g.money));
end $$;

-- "Copy reminder". The token goes to the caller once and only its hash is kept, like every link to the booking page (_shared/guest-access-token.ts).
create or replace function public.staff_details_reminder_v1(p_booking_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); m jsonb := public.stay_missing_v1(p_booking_id); v_prop uuid; v_token text; v_next timestamptz;
begin
  v_prop := (m ->> 'property_id')::uuid;
  if v_role is null or v_role not in ('owner', 'admin') or not public.current_staff_authorized('manage_operations', coalesce(v_prop, public.door_lock_property_v1(null))) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if m is null then return jsonb_build_object('ok', false, 'reason', 'not_booked'); end if;
  if not (m ->> 'open')::boolean then return jsonb_build_object('ok', false, 'reason', 'nothing_missing'); end if;
  if public.stay_arrival_message_v1(m) ->> 'state' = 'next' then return jsonb_build_object('ok', false, 'reason', 'goes_by_itself'); end if; -- the guest never gets the same words twice
  -- a link only when there is something to add on the page: it takes no deposit receipt once a booking is confirmed
  if (m ->> 'can_page')::boolean and (jsonb_array_length(m -> 'ids') > 0 or (m ->> 'blank')::integer > 0) then
    v_token := translate(rtrim(encode(extensions.gen_random_bytes(32), 'base64'), '='), E'+/\n', '-_');
    insert into public.guest_access_tokens(property_id, booking_type, booking_id, token_hash, expires_at)
    values (v_prop, m ->> 'kind', p_booking_id, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), ((m ->> 'checkout_date')::date + 7)::timestamp at time zone 'Asia/Manila');
  end if;
  insert into public.staff_notice_marks(property_id, key, at, by) values (v_prop, 'remind:' || p_booking_id, now(), auth.uid()) on conflict (property_id, key) do update set at = excluded.at, by = excluded.by;
  v_next := (((now() at time zone 'Asia/Manila')::date + 1) + time '08:00') at time zone 'Asia/Manila';
  update public.staff_alerts s set quiet_until = v_next, taken_at = case when s.taken_by = auth.uid() then s.taken_at else now() end, taken_by = auth.uid()
   where s.property_id = v_prop and s.kind = 'details' and s.ref = p_booking_id::text and s.closed_at is null;
  return jsonb_build_object('ok', true, 'name', m ->> 'name', 'day', m ->> 'checkin_date', 'soon', (m ->> 'at_in')::timestamptz <= now() + interval '24 hours',
    'ids', m -> 'ids', 'own', m -> 'own', 'blank', m -> 'blank', 'deposit', m -> 'deposit', 'deposit_by', m ->> 'deposit_by', 'kind', m ->> 'kind', 'token', v_token);
end $$;

-- The buttons. p_answer: ok | done | open | keep | save | brownout, maint, owner, direct, other.
create or replace function public.staff_notice_act_v1(p_key text, p_answer text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role text := public.r5_caller_role_v1(); v_prop uuid := public.door_lock_property_v1(null); v_kind text := split_part(coalesce(p_key, ''), ':', 1); v_ref text := substr(coalesce(p_key, ''), length(split_part(coalesce(p_key, ''), ':', 1)) + 2);
  v_me text; st jsonb; v_date date; v_free text[]; t public.telegram_pending%rowtype; v_guest uuid; v_n text; v_ver integer;
begin
  if v_role is null or v_role not in ('owner', 'admin') or not public.current_staff_authorized('manage_operations', v_prop) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  v_me := coalesce(public.s_inventory_actor_name_v1(auth.uid()), 'Staff app');

  if v_kind in ('cancelled', 'power_guest', 'payout') and p_answer = 'ok' then
    if not exists (select 1 from public.staff_notice_todo_v1(v_prop) x where x.key = p_key) then return jsonb_build_object('ok', true, 'already', true); end if;
    insert into public.staff_notice_marks(property_id, key, by) values (v_prop, p_key, auth.uid()) on conflict do nothing;
    return jsonb_build_object('ok', true);
  end if;

  if v_kind = 'block' and p_answer in ('brownout', 'maint', 'owner', 'other', 'direct') then -- telegram_answer_calendar_block_v2, for a signed-in owner or admin
    update public.calendar_events c set recon_status = case when p_answer = 'direct' then 'skipped' else 'admin_block' end, block_reason = case p_answer when 'maint' then 'maintenance' when 'owner' then 'owner_use' else p_answer end,
           block_reason_source = 'staff', block_answered_by = auth.uid(), block_answered_at = now()
     where c.property_id = v_prop and c.uid = v_ref and c.source = 'airbnb' and c.status = 'blocked' and (c.recon_status = 'pending' or c.block_reason_source = 'assumed');
    return jsonb_build_object('ok', true, 'already', not found);
  end if;

  if v_kind = 'contact' and p_answer = 'save' then
    update public.telegram_pending x set expires_at = now() where x.id::text = v_ref and x.kind = 'guest_save' and x.expires_at > now() and x.payload #>> '{plan,via}' = 'airbnb' returning * into t; -- used up: Telegram's own Save finds it expired
    if t.id is null then return jsonb_build_object('ok', true, 'already', true); end if;
    v_guest := (t.payload #>> '{plan,guestId}')::uuid;
    if t.payload #>> '{plan,phone}' is not null then
      select d.version into v_ver from public.guest_profile_details d where d.guest_id = v_guest;
      perform public.save_guest_profile_v1(v_guest, jsonb_build_object('contact_number', t.payload #>> '{plan,phone}'), v_ver, 'From the Airbnb message, saved in the Staff app');
    end if;
    for v_n in select btrim(n) from jsonb_array_elements_text(coalesce(t.payload #> '{plan,newNames}', '[]'::jsonb)) n where btrim(n) <> '' loop
      continue when exists (select 1 from public.guest_companions c where c.guest_id = v_guest and public.stay_same_name_v1(c.name, v_n));
      perform public.save_guest_companion_v1(v_guest, null, jsonb_build_object('name', left(v_n, 80)), null, 'From the Airbnb message, saved in the Staff app');
    end loop;
    return jsonb_build_object('ok', true);
  end if;

  if v_kind in ('power', 'power_off') and p_answer in ('done', 'open', 'keep') and v_ref ~ '^20[0-9]{2}-[0-9]{2}-[0-9]{2}$' then -- the pw: buttons (telegram-expense, _shared/cascade-core/brownout.ts)
    v_date := v_ref::date;
    select s.value into st from public.app_settings s where s.key = 'power_watch_notice:' || v_ref for update;
    if st is null then return jsonb_build_object('ok', true, 'already', true); end if;
    if p_answer = 'done' then
      if st ->> 'status' <> 'active' then return jsonb_build_object('ok', true, 'already', true); end if;
      update public.app_settings s set value = s.value || jsonb_build_object('doneAt', now(), 'doneBy', v_me), updated_at = now() where s.key = 'power_watch_notice:' || v_ref;
      return jsonb_build_object('ok', true);
    end if;
    if p_answer = 'keep' then
      if st ->> 'status' = 'released' then -- keepNotice: back on the board as a staff notice; power-watch blocks the nights again within 15 minutes
        update public.ops_notices o set is_active = true, source = 'staff', updated_at = now()
         where o.property_id = v_prop and case when st ->> 'noticeId' is not null then o.id::text = st ->> 'noticeId' else o.notice_type = 'brownout' and o.effective_date = v_date end;
        if not found then return jsonb_build_object('ok', false, 'reason', 'no_notice'); end if;
        -- the state steps aside under another name: power-watch then finds a notice on the board without one, as after Telegram's own Keep button
        update public.app_settings s set key = 'power_watch_kept:' || v_ref || ':' || floor(extract(epoch from clock_timestamp()))::bigint where s.key = 'power_watch_notice:' || v_ref;
      else
        insert into public.staff_notice_marks(property_id, key, by) values (v_prop, 'power_off:' || v_ref, auth.uid()) on conflict do nothing;
      end if;
      return jsonb_build_object('ok', true);
    end if;
    -- releaseNotice (open): frees our nights and takes the notice off the board. A night another active notice needs stays held.
    if st ->> 'status' = 'released' then return jsonb_build_object('ok', true, 'already', true); end if;
    select coalesce(array_agg('brownout:' || n), '{}') into v_free from jsonb_array_elements_text(coalesce(st -> 'blocked', '[]'::jsonb)) n
     where not exists (select 1 from public.app_settings o where o.key like 'power\_watch\_notice:%' and o.key <> 'power_watch_notice:' || v_ref and o.value ->> 'status' = 'active' and coalesce(o.value -> 'blocked', '[]'::jsonb) ? n);
    update public.calendar_events c set status = 'cancelled', updated_at = now() where c.property_id = v_prop and c.source = 'manual' and c.uid = any (v_free) and c.status <> 'cancelled';
    update public.ops_notices o set is_active = false, updated_at = now()
     where o.property_id = v_prop and case when st ->> 'noticeId' is not null then o.id::text = st ->> 'noticeId' else o.notice_type = 'brownout' and o.effective_date = v_date end;
    update public.app_settings s set value = s.value || jsonb_build_object('status', 'released', 'blocked', '[]'::jsonb, 'releasedAt', now(), 'releasedBy', v_me, 'card', null), updated_at = now()
     where s.key = 'power_watch_notice:' || v_ref;
    -- nothing here touches Airbnb: when its calendar still shows the block, the app says so
    return jsonb_build_object('ok', true, 'nights', cardinality(v_free));
  end if;
  return jsonb_build_object('ok', false, 'reason', 'bad_request');
end $$;

-- 7. Rights ---------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare f text;
begin
  foreach f in array array['stay_name_words_v1(text)', 'stay_same_name_v1(text,text)', 'stay_missing_v1(uuid)', 'stay_missing_words_v1(jsonb)', 'stay_missing_list_v1(uuid,timestamptz,integer)', 'stay_waits_details_v1(uuid,text,timestamptz)', 'stay_arrival_message_v1(jsonb,timestamptz)',
                           'staff_notice_air_blocked_v1(uuid,jsonb)', 'staff_notice_todo_v1(uuid,timestamptz)', 'staff_notice_cancelled_v1(uuid,timestamptz)', 'staff_notice_good_v1(uuid,timestamptz)', 'staff_notice_pushes_v1(timestamptz)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated, service_role';
  end loop;
  foreach f in array array['staff_notices_v1()', 'staff_details_reminder_v1(uuid)', 'staff_notice_act_v1(text,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, service_role';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $g$;
comment on table public.staff_notice_marks is 'staff_notices_20270208: who tapped OK on a notice or copied a reminder, and when. Read and written through functions only.';
comment on function public.stay_missing_v1(uuid) is 'What a confirmed booking still misses (names, ID photos, deposit): the rule of the guest''s booking page. Internal.';
comment on function public.staff_notices_v1() is 'The Staff app''s notices: bookings with details missing, what needs someone, good to know. By role.';
comment on function public.staff_details_reminder_v1(uuid) is 'Owner and admin: a fresh link to the guest''s booking page and what is missing, to copy. Sends nothing.';
comment on function public.staff_notice_act_v1(text, text) is 'Owner and admin: the buttons on a notice. Never writes to Airbnb and never messages a guest.';
