-- pgTAP for 20270131000300_guest_limits_in_settings.sql: 9:00 AM is the earliest a direct guest can ask for, 3 is the most guests.
begin;
select plan(6);
select is((public._booking_policy_v1() ->> 'early_max_hours')::int, 5, 'a direct guest may ask up to 5 hours before the check-in time');
select is((public._booking_policy_v1() ->> 'max_guests')::int, 3, 'the booking settings hold 3 guests');
select is((public._booking_policy_v1() ->> 'late_max_hours')::int, 2, 'the late check-out limit is unchanged');
select is((select count(*)::int from public.app_settings a, jsonb_array_elements(a.value -> '_history') e
            where a.key = 'booking_policy' and e ->> 'reason' = 'guest_limits_20270131'), 2, 'both changes are in the settings history');
insert into public.app_settings(key, value) values ('house_times', '{"check_in": "14:00", "check_out": "12:00"}'::jsonb)
  on conflict (key) do update set value = excluded.value;
select is(public.stay_time_quote_v1(date '2031-03-10', date '2031-03-12') ->> 'earliest_in', '09:00:00', 'on a free day the earliest check-in is 9:00 AM');
select is((public.stay_time_quote_v1(date '2031-03-10', date '2031-03-12') ->> 'early_fee_per_hour')::numeric * 5, 500::numeric, '9:00 AM comes to PHP 500');
select * from finish();
rollback;
