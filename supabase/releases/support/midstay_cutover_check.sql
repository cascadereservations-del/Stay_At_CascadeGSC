-- Read-only cut-over check for release midstay_day3_9am_20261221 (D-450). Lists confirmed direct stays of 7+ nights that
-- the old rule would still message on day 4 at 15:00 but the new rule (day 3, 09:00-15:00) never will: Manila now is
-- between day 3 15:00 and day 4 15:00, and no mid_stay row is logged. Expect 0 rows. Booking ids only, no guest data.
select bi.id as booking_id, bi.checkin_date, bi.checkout_date - bi.checkin_date as nights
  from public.booking_inquiries bi
 where bi.status = 'confirmed' and bi.source = 'direct'
   and bi.checkout_date - bi.checkin_date >= 7
   and now() >= ((bi.checkin_date + 3) + time '15:00') at time zone 'Asia/Manila'
   and now() <  ((bi.checkin_date + 4) + time '15:00') at time zone 'Asia/Manila'
   and not exists (select 1 from public.guest_message_log l where l.booking_id = bi.id and l.message_key = 'mid_stay');
