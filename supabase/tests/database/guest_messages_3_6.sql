-- Session 56: release guest_messages_3_6_20260927 (SPEC-05 messages 3-6, D-249). Every boundary of the four new keys.
-- D-451 (owner answers 2026-11-30 / 12-01, supersedes D-450 and D-249): mid_stay is never due. The guest message is no longer automatic;
-- the admin sends it from a daily-digest card. Every other key keeps its boundaries.
-- Every fixture goes with the closing rollback. `at(n, 'hh:mi')` = Manila wall time on current_date + n.
begin;
select plan(25);

create function pg_temp.at(n int, hm text) returns timestamptz language sql stable as
$$ select ((current_date + n) + hm::time) at time zone 'Asia/Manila' $$;
create function pg_temp.due(id uuid, k text, t timestamptz) returns boolean language sql as
$$ select exists (select 1 from public.due_guest_messages_v1(t) d where d.booking_id = id and d.message_key = k) $$;

insert into public.properties(id, name, is_active) values ('e1000000-0000-4000-8000-000000000056', 'Synthetic Guest Messages 56', true);
insert into public.guests(id, property_id, name) values
  ('e6560000-0000-4000-8000-0000000000a1', 'e1000000-0000-4000-8000-000000000056', 'Synthetic Dina'),
  ('e6560000-0000-4000-8000-0000000000a2', 'e1000000-0000-4000-8000-000000000056', 'Synthetic Noel');
insert into public.guest_profile_details(guest_id, property_id, id_on_file) values
  ('e6560000-0000-4000-8000-0000000000a1', 'e1000000-0000-4000-8000-000000000056', true),
  ('e6560000-0000-4000-8000-0000000000a2', 'e1000000-0000-4000-8000-000000000056', false);

-- F5/F7/F15/F3/E4: 5-, 7-, 15-, 3- and 4-night stays from day 10.  X: cancelled 5 nights.  O: checks out today (day 0).
-- D1: ID on file, check-in day 3.  D2: no ID, day 3.  D3: ID on file, day 10.
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, guest_email, guest_phone, checkin_date, checkout_date, status, source, submitted_at, total_amount, deposit_amount)
values
  ('e6560000-0000-4000-8000-000000000005', 'e1000000-0000-4000-8000-000000000056', null, 'Synthetic Five', 'f5@example.com', '09170000051', current_date + 10, current_date + 15, 'confirmed', 'direct', now(), 8900, 4450),
  ('e6560000-0000-4000-8000-000000000007', 'e1000000-0000-4000-8000-000000000056', null, 'Synthetic Seven', 'f7@example.com', '09170000052', current_date + 10, current_date + 17, 'confirmed', 'direct', now(), 12460, 6230),
  ('e6560000-0000-4000-8000-00000000000a', 'e1000000-0000-4000-8000-000000000056', null, 'Synthetic Fifteen', 'f15@example.com', '09170000060', current_date + 10, current_date + 25, 'confirmed', 'direct', now(), 26700, 13350),
  ('e6560000-0000-4000-8000-000000000003', 'e1000000-0000-4000-8000-000000000056', null, 'Synthetic Three', 'f3@example.com', '09170000053', current_date + 10, current_date + 13, 'confirmed', 'direct', now(), 5340, 2670),
  ('e6560000-0000-4000-8000-0000000000e4', 'e1000000-0000-4000-8000-000000000056', null, 'Synthetic Four', 'f4@example.com', '09170000059', current_date + 10, current_date + 14, 'confirmed', 'direct', now(), 7120, 3560),
  ('e6560000-0000-4000-8000-00000000000c', 'e1000000-0000-4000-8000-000000000056', null, 'Synthetic Xed', 'x@example.com', '09170000054', current_date + 10, current_date + 15, 'cancelled', 'direct', now(), 8900, 4450),
  ('e6560000-0000-4000-8000-00000000000f', 'e1000000-0000-4000-8000-000000000056', null, 'Synthetic Out', 'o@example.com', '09170000055', current_date - 2, current_date, 'confirmed', 'direct', now(), 3560, 1780),
  ('e6560000-0000-4000-8000-0000000000d1', 'e1000000-0000-4000-8000-000000000056', 'e6560000-0000-4000-8000-0000000000a1', 'Synthetic Dina', 'd1@example.com', '09170000056', current_date + 3, current_date + 5, 'confirmed', 'direct', now(), 3560, 1780),
  ('e6560000-0000-4000-8000-0000000000d2', 'e1000000-0000-4000-8000-000000000056', 'e6560000-0000-4000-8000-0000000000a2', 'Synthetic Noel', 'd2@example.com', '09170000057', current_date + 3, current_date + 5, 'confirmed', 'direct', now(), 3560, 1780),
  ('e6560000-0000-4000-8000-0000000000d3', 'e1000000-0000-4000-8000-000000000056', 'e6560000-0000-4000-8000-0000000000a1', 'Synthetic Dina', 'd3@example.com', '09170000058', current_date + 10, current_date + 12, 'confirmed', 'direct', now(), 3560, 1780);

-- mid_stay (D-451): never due. The automatic message is stopped; the admin sends it from a daily-digest card. Each probe is a time the D-450 rule
-- (and the D-249 rule before it) would have returned the key.
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000005', 'mid_stay', pg_temp.at(13, '09:00')), 'mid_stay 5 nights: not due 09:00 on day 3 (the D-450 time)');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000005', 'mid_stay', pg_temp.at(13, '14:59'))
      and not pg_temp.due('e6560000-0000-4000-8000-000000000005', 'mid_stay', pg_temp.at(13, '15:00')), 'mid_stay 5 nights: not due anywhere in the old window on day 3');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000005', 'mid_stay', pg_temp.at(14, '09:00'))
      and not pg_temp.due('e6560000-0000-4000-8000-000000000005', 'mid_stay', pg_temp.at(14, '15:00')), 'mid_stay 5 nights: not due on day 4');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000007', 'mid_stay', pg_temp.at(13, '09:00'))
      and not pg_temp.due('e6560000-0000-4000-8000-000000000007', 'mid_stay', pg_temp.at(13, '15:00')), 'mid_stay 7 nights: not due on day 3');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000007', 'mid_stay', pg_temp.at(14, '09:00'))
      and not pg_temp.due('e6560000-0000-4000-8000-000000000007', 'mid_stay', pg_temp.at(14, '15:00')), 'mid_stay 7 nights: not due on day 4 (the D-249 time)');
select ok(not pg_temp.due('e6560000-0000-4000-8000-00000000000a', 'mid_stay', pg_temp.at(13, '09:00'))
      and not pg_temp.due('e6560000-0000-4000-8000-00000000000a', 'mid_stay', pg_temp.at(18, '09:00'))
      and not pg_temp.due('e6560000-0000-4000-8000-00000000000a', 'mid_stay', pg_temp.at(23, '09:00')), 'mid_stay 15 nights: not due on day 3, 8 or 13');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'mid_stay', pg_temp.at(13, '09:00'))
      and not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'mid_stay', pg_temp.at(12, '09:00')), 'mid_stay: a 3-night stay gets none');
select ok(not exists (select 1 from public.due_guest_messages_v1(pg_temp.at(13, '09:00')) where message_key = 'mid_stay'
                         and booking_id in ('e6560000-0000-4000-8000-000000000005', 'e6560000-0000-4000-8000-000000000007', 'e6560000-0000-4000-8000-00000000000a', 'e6560000-0000-4000-8000-0000000000e4')),
  'mid_stay: no booking of any length is ever due mid_stay');

-- checkout_reminder and after_departure (F3 checks out on day 13)
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'checkout_reminder', pg_temp.at(13, '08:59')), 'checkout_reminder: not at 08:59');
select ok(pg_temp.due('e6560000-0000-4000-8000-000000000003', 'checkout_reminder', pg_temp.at(13, '09:00')), 'checkout_reminder: due 09:00 on check-out day');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'checkout_reminder', pg_temp.at(13, '12:00')), 'checkout_reminder: never after the noon check-out');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'after_departure', pg_temp.at(13, '15:59')), 'after_departure: not at 15:59');
select ok(pg_temp.due('e6560000-0000-4000-8000-000000000003', 'after_departure', pg_temp.at(13, '16:00')), 'after_departure: due 16:00 on check-out day');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'after_departure', pg_temp.at(13, '22:00'))
      and not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'after_departure', pg_temp.at(14, '16:00')), 'after_departure: the window closes at 22:00');
select ok(not pg_temp.due('e6560000-0000-4000-8000-00000000000f', 'confirmation', pg_temp.at(0, '10:00'))
      and pg_temp.due('e6560000-0000-4000-8000-00000000000f', 'checkout_reminder', pg_temp.at(0, '10:00')), 'check-out day: the reminder is due, a confirmation is not');

-- cancelled, logged
select ok(not exists (select 1 from public.due_guest_messages_v1(pg_temp.at(13, '09:00')) where booking_id = 'e6560000-0000-4000-8000-00000000000c')
      and not exists (select 1 from public.due_guest_messages_v1(pg_temp.at(15, '09:30')) where booking_id = 'e6560000-0000-4000-8000-00000000000c'), 'a cancelled booking is due nothing');
insert into public.guest_message_log(booking_id, message_key, channel, status) values ('e6560000-0000-4000-8000-000000000003', 'checkout_reminder', 'email', 'failed');
select ok(not pg_temp.due('e6560000-0000-4000-8000-000000000003', 'checkout_reminder', pg_temp.at(13, '10:00')), 'a logged key is never due twice, even a failed one');

-- door_code_offer
select ok(pg_temp.due('e6560000-0000-4000-8000-0000000000d1', 'door_code_offer', pg_temp.at(0, '10:00')), 'door_code_offer: ID on file, check-in in 3 days');
select ok(not pg_temp.due('e6560000-0000-4000-8000-0000000000d2', 'door_code_offer', pg_temp.at(0, '10:00')), 'door_code_offer: never without the ID');
select ok(not pg_temp.due('e6560000-0000-4000-8000-0000000000d3', 'door_code_offer', pg_temp.at(0, '10:00'))
      and pg_temp.due('e6560000-0000-4000-8000-0000000000d3', 'door_code_offer', pg_temp.at(3, '10:00')), 'door_code_offer: from 7 days before check-in');
insert into public.guest_message_log(booking_id, message_key, channel, status, detail) values ('e6560000-0000-4000-8000-0000000000d1', 'door_code', 'card_only', 'skipped', 'card offered');
select ok(not pg_temp.due('e6560000-0000-4000-8000-0000000000d1', 'door_code_offer', pg_temp.at(1, '10:00')), 'door_code_offer: once (the door_code row locks it)');

-- messages 1 and 2 unchanged; grants; settings
select ok(pg_temp.due('e6560000-0000-4000-8000-000000000005', 'confirmation', now()), 'confirmation still due for a booking touched now');
select ok(pg_temp.due('e6560000-0000-4000-8000-000000000005', 'pre_arrival', pg_temp.at(8, '15:00')), 'pre_arrival still due on check-in day - 2 at 15:00');
select ok(has_function_privilege('service_role', 'public.due_guest_messages_v1(timestamptz)', 'execute')
      and not has_function_privilege('anon', 'public.due_guest_messages_v1(timestamptz)', 'execute')
      and not has_function_privilege('authenticated', 'public.due_guest_messages_v1(timestamptz)', 'execute'), 'only service_role asks what is due');
select ok((select value #>> '{}' from public.app_settings where key = 'review_airbnb_url') = 'https://airbnb.com/h/cascadesgsc'
      and exists (select 1 from public.app_settings where key = 'review_facebook_url')
      and exists (select 1 from public.app_settings where key = 'review_google_url'), 'the three review links exist');

select * from finish();
rollback;
