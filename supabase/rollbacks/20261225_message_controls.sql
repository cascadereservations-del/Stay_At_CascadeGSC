-- Rollback of 20261225000000_message_controls.sql (Staff 3.4.70 guest-message controls). It restores exactly what the forward step changed and nothing wider:
--   restored:  due_guest_messages_v1(timestamptz) as 20261222000000_midstay_no_auto.sql defined it (md5 50b14b2c37847095fb33678ea1b81268) with its grants (service_role only);
--              guest_message_log_message_key_check as 20261205000000_cf_confirm_flow.sql:41-43 set it (the built-in list incl. 'declined', no template keys).
--   dropped:   functions guest_timeline_v1, messages_upcoming_v1, message_settings_list_v1, message_setting_save_v1, message_skip_v1, message_unskip_v1, messages_pause_v1,
--              message_sent_by_hand_v1, message_states_v1, guest_message_schedule_v1, due_guest_messages_v2, message_setting_defaults_v1, message_auto_refusal_v1,
--              message_pause_blocks_v1, message_caller_property_v1; tables message_settings, message_skips, message_hand_sends, message_pause.
-- THE TABLES ARE DROPPED WITH THEIR ROWS: every saved setting, staff skip, hand-send mark and pause state is lost (the seed is recreated by a re-apply). Export them first if they matter.
-- It refuses (55000) when guest_message_log holds a 'tpl:<id>' row: the restored check would reject it, and deleting the row would remove the once-only lock of a message that went
-- out. Decide on those rows by hand (export, then delete them) before rolling back. Rolling back while the new guest-messages function is deployed breaks its calls to
-- due_guest_messages_v2: redeploy the old function first (it falls back to v1 when v2 is missing).
-- One transaction (run-sql-on-host.sh runs under ON_ERROR_STOP and wants the file to wrap itself).

begin;

do $g$
begin
  if exists (select 1 from public.guest_message_log where message_key like 'tpl:%') then
    raise exception 'message_controls rollback: guest_message_log holds template-key rows; export and remove them by hand first' using errcode = '55000';
  end if;
end $g$;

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

alter table public.guest_message_log drop constraint guest_message_log_message_key_check;
alter table public.guest_message_log add constraint guest_message_log_message_key_check
  check (message_key = any (array['confirmation', 'pre_arrival', 'door_code', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined']));

drop function public.guest_timeline_v1(uuid);
drop function public.messages_upcoming_v1(integer);
drop function public.message_settings_list_v1();
drop function public.message_setting_save_v1(text, text, text, integer, integer, text, integer);
drop function public.message_skip_v1(uuid, text);
drop function public.message_unskip_v1(uuid, text);
drop function public.messages_pause_v1(boolean);
drop function public.message_sent_by_hand_v1(uuid, text, text);
drop function public.message_states_v1(timestamptz, timestamptz, timestamptz, uuid, uuid);
drop function public.due_guest_messages_v2(timestamptz);
drop function public.guest_message_schedule_v1(timestamptz, timestamptz, timestamptz);
drop function public.message_auto_refusal_v1(uuid, text, uuid, text);
drop function public.message_pause_blocks_v1(uuid, timestamptz, text);
drop function public.message_caller_property_v1();
drop function public.message_setting_defaults_v1();

drop table public.message_hand_sends;
drop table public.message_skips;
drop table public.message_pause;
drop table public.message_settings;

do $v$
begin
  if (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.due_guest_messages_v1(timestamptz)')) is distinct from '50b14b2c37847095fb33678ea1b81268' then
    raise exception 'message_controls rollback: due_guest_messages_v1 is not the 20261222 body';
  end if;
  if has_function_privilege('anon', 'public.due_guest_messages_v1(timestamptz)', 'execute') or has_function_privilege('authenticated', 'public.due_guest_messages_v1(timestamptz)', 'execute')
     or not has_function_privilege('service_role', 'public.due_guest_messages_v1(timestamptz)', 'execute') then
    raise exception 'message_controls rollback: due_guest_messages_v1 grants are wrong';
  end if;
  if to_regclass('public.message_settings') is not null or to_regprocedure('public.due_guest_messages_v2(timestamptz)') is not null then
    raise exception 'message_controls rollback: the new objects are still there';
  end if;
end $v$;

commit;
