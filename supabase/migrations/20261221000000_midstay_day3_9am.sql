-- D-450 (owner answer 2026-11-30, supersedes the D-249 mid_stay timing): the direct-booking mid_stay message is due on
-- check-in day + 3 at 09:00 Asia/Manila (window 09:00-15:00), for stays of 5+ nights, and never on or after check-out day.
-- The old rule (5-6 nights day + 3 15:00, 7+ nights day + 4 15:00, 6-hour window) is replaced. Only the mid_stay branch of
-- due_guest_messages_v1 changes; every other branch is copied from 20261002010000_stay_chains.sql unchanged.
-- Rollback: supabase/rollbacks/20261221_midstay_day3_9am.sql.

create or replace function public.due_guest_messages_v1(p_now timestamp with time zone DEFAULT now())
 returns table(booking_id uuid, message_key text)
 language sql
 stable security definer
 set search_path to ''
as $function$
  with t as (select (p_now at time zone 'Asia/Manila')::date as d),
  b as (
    select bi.id, bi.checkin_date, bi.checkout_date, bi.updated_at, bi.guest_id,
           bi.checkout_date - bi.checkin_date as nights,
           -- D-290, direct chains (same guest_id, confirmed direct, one ends the day the other starts). has_next: another
           -- booking of this guest starts the day this one ends. has_prev: one ends the day this one starts and was made
           -- first. A chain that cannot be proven (no guest_id, no submitted_at) behaves as before.
           exists (select 1 from public.booking_inquiries n
                    where n.id <> bi.id and bi.guest_id is not null and n.guest_id = bi.guest_id
                      and n.property_id = bi.property_id and n.status = 'confirmed' and n.source = 'direct'
                      and n.checkin_date = bi.checkout_date) as has_next,
           exists (select 1 from public.booking_inquiries p
                    where p.id <> bi.id and bi.guest_id is not null and p.guest_id = bi.guest_id
                      and p.property_id = bi.property_id and p.status = 'confirmed' and p.source = 'direct'
                      and p.checkout_date = bi.checkin_date and p.submitted_at < bi.submitted_at) as has_prev
      from public.booking_inquiries bi, t
     where bi.status = 'confirmed'
       and bi.source = 'direct'
       and bi.checkout_date >= t.d
  ), due as (
    select b.id, 'confirmation'::text as k
      from b, t
     where b.updated_at > p_now - interval '48 hours'
       and b.checkout_date > t.d
       and not b.has_prev
    union all
    select b.id, 'pre_arrival'::text
      from b
     where p_now >= ((b.checkin_date - 2) + time '15:00') at time zone 'Asia/Manila'
       and p_now <  ((b.checkin_date - 2) + time '21:00') at time zone 'Asia/Manila'
       and not b.has_prev
       and not exists (
         select 1 from public.guest_message_log c
          where c.booking_id = b.id and c.message_key = 'confirmation'
            and c.created_at > ((b.checkin_date + time '14:00') at time zone 'Asia/Manila') - interval '48 hours')
    union all
    select b.id, 'mid_stay'::text
      from b
     where b.nights >= 5
       and b.checkin_date + 3 < b.checkout_date
       and p_now >= ((b.checkin_date + 3) + time '09:00') at time zone 'Asia/Manila'
       and p_now <  ((b.checkin_date + 3) + time '15:00') at time zone 'Asia/Manila'
    union all
    select b.id, 'checkout_reminder'::text
      from b
     where p_now >= (b.checkout_date + time '09:00') at time zone 'Asia/Manila'
       and p_now <  (b.checkout_date + time '12:00') at time zone 'Asia/Manila'
       and not b.has_next
    union all
    select b.id, 'after_departure'::text
      from b
     where p_now >= (b.checkout_date + time '16:00') at time zone 'Asia/Manila'
       and p_now <  (b.checkout_date + time '22:00') at time zone 'Asia/Manila'
       and not b.has_next
    union all
    select b.id, 'door_code_offer'::text
      from b
      join public.guest_profile_details g on g.guest_id = b.guest_id, t
     where g.id_on_file
       and b.checkin_date between t.d and t.d + 7
  )
  select d.id, d.k
    from due d
   where not exists (
     select 1 from public.guest_message_log l
      where l.booking_id = d.id
        and l.message_key = case d.k when 'door_code_offer' then 'door_code' else d.k end);
$function$;

revoke all on function public.due_guest_messages_v1(timestamptz) from public, anon, authenticated;
grant execute on function public.due_guest_messages_v1(timestamptz) to service_role;
