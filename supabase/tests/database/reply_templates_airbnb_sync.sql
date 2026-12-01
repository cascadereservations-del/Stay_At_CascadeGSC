-- 20261224000000_reply_templates_airbnb_sync.sql: the one-time sync of the 13 reply templates with the Airbnb quick replies, and its rollback.
-- pg_temp.migrate() and pg_temp.rollback_sync() hold the exact bodies of the migration's and the rollback's DO blocks (generated with them), so they can be
-- run against fixtures. The fixtures are the seed rows of 20261220000000 (text already public in this repo; no PIN, no password). Everything rolls back.
-- The CI database is row-less: the property and the 13 rows are created here. On a restore of production the existing rows are replaced inside this transaction.
begin;
select plan(36);

create function pg_temp.migrate() returns void language plpgsql as $mig$
declare
  c_property constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_rows constant jsonb := jsonb_build_array(
    jsonb_build_object('key', 'booking_confirmation',
      'seed_title', $t$Booking confirmation$t$,
      'seed_body', $t$Welcome home to Cascade Hideaway, {first_name}! 🌿 We're so happy to confirm your stay with us — your booking is all set and we're already looking forward to welcoming you! 🏡

Your Stay Details
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}

📍 Address: {address}
• Google Maps: {maps_link}
• Parking: Free roadside parking right in front of the unit

🌿 To help us prepare a smooth and hassle-free arrival for you, may we kindly request the following details for all staying guests:
• Full name of EACH guest
• Booker’s active contact number, in case of emergencies or urgent concerns during your stay

These details will allow us to pre-register your group with village security, coordinate gate access, and ensure we can reach you only if needed. You may send these details here in the chat at your earliest convenience. Once received, we will finalize your smart-lock access and prepare your personal check-in PIN, which will be shared with you as soon as it’s ready, or at least 24 hours before your arrival.

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway. If there’s anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us here. We’re always happy to help.

We’re excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$,
      'seed_schedule', $t$Scheduled: immediately after a guest books$t$,
      'new_title', $t$1. Booking confirmation$t$,
      'new_body', $t$Welcome home to Cascade Hideaway, {first_name}! 🌿

We're so happy to confirm your stay with us — your booking is all set and we're already looking forward to welcoming you!

🏡 Your Stay Details
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}

📍Address: {address}

• Google Maps: https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9
• Parking: Free roadside parking right in front of the unit

🌿 To help us prepare a smooth and hassle-free arrival for you, may we kindly request the following details for all staying guests:

• Full name of EACH guest
• Booker’s active contact number, in case of emergencies or urgent concerns during your stay

These details will allow us to pre-register your group with village security, coordinate gate access, and ensure we can reach you only if needed.

You may send these details here in the chat at your earliest convenience. Once received, we will finalize your smart-lock access and prepare your personal check-in PIN, which will be shared with you as soon as it’s ready, or at least 24 hours before your arrival.

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway. If there’s anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us here. We’re always happy to help.

We’re excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,

Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$,
      'new_schedule', $t$Scheduled: immediately after a guest books$t$),
    jsonb_build_object('key', 'pre_arrival_welcome',
      'seed_title', $t$Pre-Arrival Welcome$t$,
      'seed_body', $t$Hello {first_name}, 😊 We’re glad that your stay is just around the corner — we’re very excited to welcome you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after {checkin_time} {checkin_date}. We’ve arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we’ve prepared a thoughtfully curated Welcome Guide — from check-in details to our favorite cafés and hidden gems around GenSan.
🌿 Cascade Hideaway Welcome Guide: {guide_link}
Many guests enjoy browsing it ahead of time — planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you have any questions or requests before your arrival, we’re always just a message away. 🌿 For anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, Ms. Honey Grace {onground_contact} — she’ll be happy to assist you right away.

Thank you once again for choosing Cascade Hideaway. We’re excited to host you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$2. Pre-Arrival Welcome$t$,
      'new_body', $t$Hello {first_name}, 😊

We’re glad that your stay is just around the corner — we’re very excited to welcome you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after {checkin_time} {checkin_date}. We’ve arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we’ve prepared a thoughtfully curated Welcome Guide — from check-in details to our favorite cafés and hidden gems around GenSan.
🌿 Cascade Hideaway Welcome Guide:
{guide_link}

Many guests enjoy browsing it ahead of time — planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you have any questions or requests before your arrival, we’re always just a message away. 🌿

For anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, Ms. Honey Grace {onground_contact} — she’ll be happy to assist you right away.

Thank you once again for choosing Cascade Hideaway. We’re excited to host you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'door_code',
      'seed_title', $t$3.1 Door Code Message$t$,
      'seed_body', $t$Hi {first_name}! ☀️ Thank you very much for sending the required details — your stay is now fully verified. 🌿 Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:
🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}
Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$3.1 🟢Door Code Message$t$,
      'new_body', $t$Hi {first_name}! ☀️

Thank you very much for sending the required details — your stay is now fully verified. 🌿

Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:

🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations):
{guide_link}

Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:

📞 Ms. Honey Grace {onground_contact}

For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.

Hotel Comfort, Home Warmth 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'last_minute',
      'seed_title', $t$3.2 Last Minute Bookings$t$,
      'seed_body', $t$Hi {first_name}! ☀️ Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚 Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:
🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$3.2 🔴Last Minute Bookings$t$,
      'new_body', $t$Hi {first_name}! ☀️

Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚

Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:

🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations):
{guide_link}

📍 Complete Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}

For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.

Hotel Comfort, Home Warmth 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'midstay',
      'seed_title', $t$4. Midstay Check$t$,
      'seed_body', $t$Good Morning {first_name}! 🌿 We hope you’re settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we’re happy to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge — you’re welcome to avail of it, or simply let us know if you’d prefer to continue enjoying your privacy.

If you’d like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won’t be around during the cleaning, we kindly recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We’re always just a message away, and we hope you enjoy the rest of your stay! 💚
Cascade Hideaway 💚 Hotel Comfort. Home Warmth.$t$,
      'seed_schedule', $t$Scheduled: 4 days after check-in at 9:00 AM$t$,
      'new_title', $t$4. Midstay Check$t$,
      'new_body', $t$Good Morning {first_name}! 🌿

We hope you’re settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we’re happy to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge — you’re welcome to avail of it, or simply let us know if you’d prefer to continue enjoying your privacy.

If you’d like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won’t be around during the cleaning, we kindly recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We’re always just a message away, and we hope you enjoy the rest of your stay! 💚
Cascade Hideaway 💚
Hotel Comfort. Home Warmth.$t$,
      'new_schedule', $t$Scheduled: 4 days after check-in at 9:00 AM$t$),
    jsonb_build_object('key', 'checkout_reminder',
      'seed_title', $t$5.1 Check Out Reminder$t$,
      'seed_body', $t$Good morning, {first_name} 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is {checkout_time}, so there’s no rush — please take your time and enjoy a relaxed morning.

As you gather your belongings, we’d be so grateful if you could switch off the lights and AC and leave the space generally tidy. This gives our team enough time to carefully clean and refresh the space for our next guest. Once you’ve checked out, kindly send us a quick message as you set off.

We truly appreciate having you with us and hope the rest of your stay was comfortable. 💚 It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$5.1 Check Out Reminder$t$,
      'new_body', $t$Good morning, {first_name} 🌿

We hope you had a restful night and a wonderful stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is {checkout_time}, so there’s no rush — please take your time and enjoy a relaxed morning.

As you gather your belongings, we’d be so grateful if you could switch off the lights and AC and leave the space generally tidy. This gives our team enough time to carefully clean and refresh the space for our next guest.

Once you’ve checked out, kindly send us a quick message as you set off.

We truly appreciate having you with us and hope the rest of your stay was comfortable. 💚

It has been a privilege to host you! ☺️

Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'new_schedule', $t$Scheduled: day of checkout at 9:00 AM$t$),
    jsonb_build_object('key', 'after_departure',
      'seed_title', $t$5.2 After Departure$t$,
      'seed_body', $t$Hi {first_name}, Thank you for choosing to stay with us at Cascade Hideaway 🌿 It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we’d truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨

We look forward to welcoming you back — you’ll always have a home at Cascade.
Warm regards,
Marifel & The Cascade Team 💚$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$5.2 After Departure$t$,
      'new_body', $t$Hi {first_name},

Thank you for choosing to stay with us at Cascade Hideaway 🌿

It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we’d truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨

We look forward to welcoming you back — you’ll always have a home at Cascade.

Warm regards,
Marifel & The Cascade Team 💚$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'block_out',
      'seed_title', $t$Power interruption$t$,
      'seed_body', $t$Hi {first_name}! 🌿 We’d just like to give you a quick heads-up that our local electricity provider has scheduled a brief power interruption on {outage_date}:
⏰ {outage_times}

To help keep your stay comfortable, Cascade Hideaway is equipped with an EcoFlow backup power station conveniently located inside the cabinet near the TV. It’s available for essential devices during the interruption period. 😊
✅ WiFi/internet service is expected to remain available
✅ Emergency lighting is also provided during the scheduled outage

The backup station is perfect for charging phones, laptops, fans, lights, and other small essentials. We’ve also prepared a simple guide beside the unit for easy use.

Please don’t hesitate to message us anytime if you need assistance during your stay — we’re always happy to help. 💚$t$,
      'seed_schedule', $t$Not scheduled (Airbnb name: Block Out)$t$,
      'new_title', $t$Power interruption$t$,
      'new_body', $t$Hi {first_name}! 🌿

We’d just like to give you a quick heads-up that our local electricity provider has scheduled a brief power interruption on {outage_date}:

⏰ {outage_times}

To help keep your stay comfortable, Cascade Hideaway is equipped with an EcoFlow backup power station conveniently located inside the cabinet near the TV. It’s available for essential devices during the interruption period. 😊
✅ WiFi/internet service is expected to remain available
✅ Emergency lighting is also provided during the scheduled outage

The backup station is perfect for charging phones, laptops, fans, lights, and other small essentials. We’ve also prepared a simple guide beside the unit for easy use.

Please don’t hesitate to message us anytime if you need assistance during your stay — we’re always happy to help. 💚$t$,
      'new_schedule', $t$Not scheduled (Airbnb name: Block Out)$t$),
    jsonb_build_object('key', 'checkout_next_guest',
      'seed_title', $t$Checkout Reminder w/ Next Guest$t$,
      'seed_body', $t$Good morning, {first_name}! 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway. 💚

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check out time is at {checkout_time}. There is no rush to leave—please take your time and enjoy a relaxed morning.

As you gather your belongings, we would be SO grateful if you could switch off the lights and AC, and leave the space generally tidy. We always do our best to accommodate late check-outs whenever our schedule allows. Today, however, we’re preparing to welcome another guest, so our team will need the time to carefully clean and refresh the space to the same standard you enjoyed during your stay.

Feel free to drop us a quick message or send a text at {onground_contact} as you set off.

Thank you for treating Cascade Hideaway with such care. It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Checkout Reminder w/ Next Guest$t$,
      'new_body', $t$Good morning, {first_name}! 🌿

We hope you had a restful night and a wonderful stay here at Cascade Hideaway. 💚

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check out time is at {checkout_time}.

There is no rush to leave—please take your time and enjoy a relaxed morning.

As you gather your belongings, we would be SO grateful if you could switch off the lights and AC, and leave the space generally tidy.

We always do our best to accommodate late check-outs whenever our schedule allows. Today, however, we’re preparing to welcome another guest, so our team will need the time to carefully clean and refresh the space to the same standard you enjoyed during your stay.

Feel free to drop us a quick message or send a text at {onground_contact} as you set off.

Thank you for treating Cascade Hideaway with such care.

It has been a privilege to host you! ☺️

Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'guest_review',
      'seed_title', $t$Guest Review$t$,
      'seed_body', $t$Wonderful guest! Communication was smooth, and the space was well cared for. We’d gladly host them again and highly recommend them to other Airbnb hosts. 💚$t$,
      'seed_schedule', $t$Not scheduled (Airbnb only: your review of the guest)$t$,
      'new_title', $t$Guest Review$t$,
      'new_body', $t$Wonderful guest! Communication was smooth, and the space was well cared for. We’d gladly host them again and highly recommend them to other Airbnb hosts. 💚$t$,
      'new_schedule', $t$Not scheduled (Airbnb only: your review of the guest)$t$),
    jsonb_build_object('key', 'three_guest_underbed',
      'seed_title', $t$Three Guest Underbed$t$,
      'seed_body', $t$Hello {first_name}! 😊 Thank you again for your booking. We see that there will be 3 guests staying, so we’ll go ahead and prepare the underbed in advance for the third guest to ensure everyone has a comfortable setup upon arrival.

For your convenience, here’s a quick guide on how the underbed works:
How to Use the Underbed
1. Pull out the underbed gently from underneath the main bed.
2. Lock the wheels once the bed is fully pulled out.
• Make sure the wheel lock is pushed down to lock.
• If you need to move it again, lift the lock up to unlock.
3. Arrange the mattress and linens if needed.

We’ll gladly prepare everything ahead of your arrival so your stay feels effortless and comfortable. We’re looking forward to welcoming you to Cascade Hideaway. 💚$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Three Guest Underbed$t$,
      'new_body', $t$Hello {first_name}! 😊

Thank you again for your booking. We see that there will be 3 guests staying, so we’ll go ahead and prepare the underbed in advance for the third guest to ensure everyone has a comfortable setup upon arrival.

For your convenience, here’s a quick guide on how the underbed works:

How to Use the Underbed
1. Pull out the underbed gently from underneath the main bed.
2. Lock the wheels once the bed is fully pulled out.
• Make sure the wheel lock is pushed down to lock.
• If you need to move it again, lift the lock up to unlock.
3. Arrange the mattress and linens if needed.

We’ll gladly prepare everything ahead of your arrival so your stay feels effortless and comfortable. We’re looking forward to welcoming you to Cascade Hideaway. 💚$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'water_advisory',
      'seed_title', $t$Water Advisory$t$,
      'seed_body', $t$Hi {first_name}! 😊 We wanted to give you a quick heads-up about a scheduled water maintenance advisory that may cause low water pressure during your stay.

Since your comfort is always our priority, we’ve thoughtfully prepared five (5) gallons of water for toilet and kitchen use only should the pressure become insufficient. They’re conveniently placed behind the main door.

We hope this little preparation makes your stay a little easier. Please feel free to message us anytime — we’re just a message away! 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Water Advisory$t$,
      'new_body', $t$Hi {first_name}! 😊 We wanted to give you a quick heads-up about a scheduled water maintenance advisory that may cause low water pressure during your stay.

Since your comfort is always our priority, we’ve thoughtfully prepared five (5) gallons of water for toilet and kitchen use only should the pressure become insufficient. They’re conveniently placed behind the main door.

We hope this little preparation makes your stay a little easier. Please feel free to message us anytime — we’re just a message away! 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'wifi',
      'seed_title', $t$Wifi$t$,
      'seed_body', $t$Here are the wifi details:
Name: {wifi_name}
Password: {wifi_password}
Let me know if you have any issues connecting.$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Wifi$t$,
      'new_body', $t$Here are the wifi details:
Name: {wifi_name}
Password: {wifi_password}

Let me know if you have any issues connecting.$t$,
      'new_schedule', $t$Not scheduled$t$));
  v_ok integer;
  v_bad text;
  v_n integer;
begin
  -- the disposable recovery database has no property row and no seeded templates: nothing to sync there
  if not exists (select 1 from public.properties where id = c_property) then
    raise notice 'reply templates airbnb sync: the property is not in this database, nothing to do';
    return;
  end if;
  -- lock the rows first: an edit saved while this runs waits, then meets the new text
  perform 1 from public.reply_templates r where r.property_id = c_property and r.airbnb_key is not null order by r.id for update;

  select count(*) filter (where x.good), string_agg(x.key, ', ' order by x.key) filter (where not x.good)
    into v_ok, v_bad
    from (select t.key,
                 coalesce(r.id is not null and r.archived_at is null and r.version = 1
                          and replace(r.title, chr(13), '') is not distinct from replace(t.seed_title, chr(13), '')
                          and replace(r.body_airbnb, chr(13), '') is not distinct from replace(t.seed_body, chr(13), '')
                          and replace(r.airbnb_schedule, chr(13), '') is not distinct from replace(t.seed_schedule, chr(13), ''), false) as good
            from jsonb_to_recordset(v_rows) as t(key text, seed_title text, seed_body text, seed_schedule text, new_title text, new_body text, new_schedule text)
            left join public.reply_templates r on r.property_id = c_property and r.airbnb_key = t.key) x;
  if v_ok is distinct from 13 then
    raise exception 'reply templates airbnb sync: % of 13 templates are not the untouched seed (%); nothing changed', 13 - v_ok, v_bad;
  end if;

  update public.reply_templates r
     set title = t.new_title, body_airbnb = t.new_body, airbnb_schedule = t.new_schedule, airbnb_checked_on = date '2026-12-01'
    from jsonb_to_recordset(v_rows) as t(key text, seed_title text, seed_body text, seed_schedule text, new_title text, new_body text, new_schedule text)
   where r.property_id = c_property and r.airbnb_key = t.key and r.archived_at is null and r.version = 1;
  get diagnostics v_n = row_count;
  if v_n <> 13 then
    raise exception 'reply templates airbnb sync: updated % rows, expected 13; nothing changed', v_n;
  end if;
end;
$mig$;

create function pg_temp.rollback_sync() returns void language plpgsql as $rb$
declare
  c_property constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_rows constant jsonb := jsonb_build_array(
    jsonb_build_object('key', 'booking_confirmation',
      'seed_title', $t$Booking confirmation$t$,
      'seed_body', $t$Welcome home to Cascade Hideaway, {first_name}! 🌿 We're so happy to confirm your stay with us — your booking is all set and we're already looking forward to welcoming you! 🏡

Your Stay Details
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}

📍 Address: {address}
• Google Maps: {maps_link}
• Parking: Free roadside parking right in front of the unit

🌿 To help us prepare a smooth and hassle-free arrival for you, may we kindly request the following details for all staying guests:
• Full name of EACH guest
• Booker’s active contact number, in case of emergencies or urgent concerns during your stay

These details will allow us to pre-register your group with village security, coordinate gate access, and ensure we can reach you only if needed. You may send these details here in the chat at your earliest convenience. Once received, we will finalize your smart-lock access and prepare your personal check-in PIN, which will be shared with you as soon as it’s ready, or at least 24 hours before your arrival.

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway. If there’s anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us here. We’re always happy to help.

We’re excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$,
      'seed_schedule', $t$Scheduled: immediately after a guest books$t$,
      'new_title', $t$1. Booking confirmation$t$,
      'new_body', $t$Welcome home to Cascade Hideaway, {first_name}! 🌿

We're so happy to confirm your stay with us — your booking is all set and we're already looking forward to welcoming you!

🏡 Your Stay Details
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}

📍Address: {address}

• Google Maps: https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9
• Parking: Free roadside parking right in front of the unit

🌿 To help us prepare a smooth and hassle-free arrival for you, may we kindly request the following details for all staying guests:

• Full name of EACH guest
• Booker’s active contact number, in case of emergencies or urgent concerns during your stay

These details will allow us to pre-register your group with village security, coordinate gate access, and ensure we can reach you only if needed.

You may send these details here in the chat at your earliest convenience. Once received, we will finalize your smart-lock access and prepare your personal check-in PIN, which will be shared with you as soon as it’s ready, or at least 24 hours before your arrival.

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway. If there’s anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us here. We’re always happy to help.

We’re excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,

Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$,
      'new_schedule', $t$Scheduled: immediately after a guest books$t$),
    jsonb_build_object('key', 'pre_arrival_welcome',
      'seed_title', $t$Pre-Arrival Welcome$t$,
      'seed_body', $t$Hello {first_name}, 😊 We’re glad that your stay is just around the corner — we’re very excited to welcome you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after {checkin_time} {checkin_date}. We’ve arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we’ve prepared a thoughtfully curated Welcome Guide — from check-in details to our favorite cafés and hidden gems around GenSan.
🌿 Cascade Hideaway Welcome Guide: {guide_link}
Many guests enjoy browsing it ahead of time — planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you have any questions or requests before your arrival, we’re always just a message away. 🌿 For anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, Ms. Honey Grace {onground_contact} — she’ll be happy to assist you right away.

Thank you once again for choosing Cascade Hideaway. We’re excited to host you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$2. Pre-Arrival Welcome$t$,
      'new_body', $t$Hello {first_name}, 😊

We’re glad that your stay is just around the corner — we’re very excited to welcome you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after {checkin_time} {checkin_date}. We’ve arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we’ve prepared a thoughtfully curated Welcome Guide — from check-in details to our favorite cafés and hidden gems around GenSan.
🌿 Cascade Hideaway Welcome Guide:
{guide_link}

Many guests enjoy browsing it ahead of time — planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you have any questions or requests before your arrival, we’re always just a message away. 🌿

For anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, Ms. Honey Grace {onground_contact} — she’ll be happy to assist you right away.

Thank you once again for choosing Cascade Hideaway. We’re excited to host you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'door_code',
      'seed_title', $t$3.1 Door Code Message$t$,
      'seed_body', $t$Hi {first_name}! ☀️ Thank you very much for sending the required details — your stay is now fully verified. 🌿 Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:
🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}
Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$3.1 🟢Door Code Message$t$,
      'new_body', $t$Hi {first_name}! ☀️

Thank you very much for sending the required details — your stay is now fully verified. 🌿

Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:

🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations):
{guide_link}

Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:

📞 Ms. Honey Grace {onground_contact}

For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.

Hotel Comfort, Home Warmth 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'last_minute',
      'seed_title', $t$3.2 Last Minute Bookings$t$,
      'seed_body', $t$Hi {first_name}! ☀️ Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚 Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:
🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$3.2 🔴Last Minute Bookings$t$,
      'new_body', $t$Hi {first_name}! ☀️

Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚

Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:

🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations):
{guide_link}

📍 Complete Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}

For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.

Hotel Comfort, Home Warmth 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'midstay',
      'seed_title', $t$4. Midstay Check$t$,
      'seed_body', $t$Good Morning {first_name}! 🌿 We hope you’re settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we’re happy to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge — you’re welcome to avail of it, or simply let us know if you’d prefer to continue enjoying your privacy.

If you’d like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won’t be around during the cleaning, we kindly recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We’re always just a message away, and we hope you enjoy the rest of your stay! 💚
Cascade Hideaway 💚 Hotel Comfort. Home Warmth.$t$,
      'seed_schedule', $t$Scheduled: 4 days after check-in at 9:00 AM$t$,
      'new_title', $t$4. Midstay Check$t$,
      'new_body', $t$Good Morning {first_name}! 🌿

We hope you’re settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we’re happy to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge — you’re welcome to avail of it, or simply let us know if you’d prefer to continue enjoying your privacy.

If you’d like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won’t be around during the cleaning, we kindly recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We’re always just a message away, and we hope you enjoy the rest of your stay! 💚
Cascade Hideaway 💚
Hotel Comfort. Home Warmth.$t$,
      'new_schedule', $t$Scheduled: 4 days after check-in at 9:00 AM$t$),
    jsonb_build_object('key', 'checkout_reminder',
      'seed_title', $t$5.1 Check Out Reminder$t$,
      'seed_body', $t$Good morning, {first_name} 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is {checkout_time}, so there’s no rush — please take your time and enjoy a relaxed morning.

As you gather your belongings, we’d be so grateful if you could switch off the lights and AC and leave the space generally tidy. This gives our team enough time to carefully clean and refresh the space for our next guest. Once you’ve checked out, kindly send us a quick message as you set off.

We truly appreciate having you with us and hope the rest of your stay was comfortable. 💚 It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$5.1 Check Out Reminder$t$,
      'new_body', $t$Good morning, {first_name} 🌿

We hope you had a restful night and a wonderful stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is {checkout_time}, so there’s no rush — please take your time and enjoy a relaxed morning.

As you gather your belongings, we’d be so grateful if you could switch off the lights and AC and leave the space generally tidy. This gives our team enough time to carefully clean and refresh the space for our next guest.

Once you’ve checked out, kindly send us a quick message as you set off.

We truly appreciate having you with us and hope the rest of your stay was comfortable. 💚

It has been a privilege to host you! ☺️

Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'new_schedule', $t$Scheduled: day of checkout at 9:00 AM$t$),
    jsonb_build_object('key', 'after_departure',
      'seed_title', $t$5.2 After Departure$t$,
      'seed_body', $t$Hi {first_name}, Thank you for choosing to stay with us at Cascade Hideaway 🌿 It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we’d truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨

We look forward to welcoming you back — you’ll always have a home at Cascade.
Warm regards,
Marifel & The Cascade Team 💚$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$5.2 After Departure$t$,
      'new_body', $t$Hi {first_name},

Thank you for choosing to stay with us at Cascade Hideaway 🌿

It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we’d truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨

We look forward to welcoming you back — you’ll always have a home at Cascade.

Warm regards,
Marifel & The Cascade Team 💚$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'block_out',
      'seed_title', $t$Power interruption$t$,
      'seed_body', $t$Hi {first_name}! 🌿 We’d just like to give you a quick heads-up that our local electricity provider has scheduled a brief power interruption on {outage_date}:
⏰ {outage_times}

To help keep your stay comfortable, Cascade Hideaway is equipped with an EcoFlow backup power station conveniently located inside the cabinet near the TV. It’s available for essential devices during the interruption period. 😊
✅ WiFi/internet service is expected to remain available
✅ Emergency lighting is also provided during the scheduled outage

The backup station is perfect for charging phones, laptops, fans, lights, and other small essentials. We’ve also prepared a simple guide beside the unit for easy use.

Please don’t hesitate to message us anytime if you need assistance during your stay — we’re always happy to help. 💚$t$,
      'seed_schedule', $t$Not scheduled (Airbnb name: Block Out)$t$,
      'new_title', $t$Power interruption$t$,
      'new_body', $t$Hi {first_name}! 🌿

We’d just like to give you a quick heads-up that our local electricity provider has scheduled a brief power interruption on {outage_date}:

⏰ {outage_times}

To help keep your stay comfortable, Cascade Hideaway is equipped with an EcoFlow backup power station conveniently located inside the cabinet near the TV. It’s available for essential devices during the interruption period. 😊
✅ WiFi/internet service is expected to remain available
✅ Emergency lighting is also provided during the scheduled outage

The backup station is perfect for charging phones, laptops, fans, lights, and other small essentials. We’ve also prepared a simple guide beside the unit for easy use.

Please don’t hesitate to message us anytime if you need assistance during your stay — we’re always happy to help. 💚$t$,
      'new_schedule', $t$Not scheduled (Airbnb name: Block Out)$t$),
    jsonb_build_object('key', 'checkout_next_guest',
      'seed_title', $t$Checkout Reminder w/ Next Guest$t$,
      'seed_body', $t$Good morning, {first_name}! 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway. 💚

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check out time is at {checkout_time}. There is no rush to leave—please take your time and enjoy a relaxed morning.

As you gather your belongings, we would be SO grateful if you could switch off the lights and AC, and leave the space generally tidy. We always do our best to accommodate late check-outs whenever our schedule allows. Today, however, we’re preparing to welcome another guest, so our team will need the time to carefully clean and refresh the space to the same standard you enjoyed during your stay.

Feel free to drop us a quick message or send a text at {onground_contact} as you set off.

Thank you for treating Cascade Hideaway with such care. It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Checkout Reminder w/ Next Guest$t$,
      'new_body', $t$Good morning, {first_name}! 🌿

We hope you had a restful night and a wonderful stay here at Cascade Hideaway. 💚

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check out time is at {checkout_time}.

There is no rush to leave—please take your time and enjoy a relaxed morning.

As you gather your belongings, we would be SO grateful if you could switch off the lights and AC, and leave the space generally tidy.

We always do our best to accommodate late check-outs whenever our schedule allows. Today, however, we’re preparing to welcome another guest, so our team will need the time to carefully clean and refresh the space to the same standard you enjoyed during your stay.

Feel free to drop us a quick message or send a text at {onground_contact} as you set off.

Thank you for treating Cascade Hideaway with such care.

It has been a privilege to host you! ☺️

Warmest regards,
Marifel & The Cascade Team 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'guest_review',
      'seed_title', $t$Guest Review$t$,
      'seed_body', $t$Wonderful guest! Communication was smooth, and the space was well cared for. We’d gladly host them again and highly recommend them to other Airbnb hosts. 💚$t$,
      'seed_schedule', $t$Not scheduled (Airbnb only: your review of the guest)$t$,
      'new_title', $t$Guest Review$t$,
      'new_body', $t$Wonderful guest! Communication was smooth, and the space was well cared for. We’d gladly host them again and highly recommend them to other Airbnb hosts. 💚$t$,
      'new_schedule', $t$Not scheduled (Airbnb only: your review of the guest)$t$),
    jsonb_build_object('key', 'three_guest_underbed',
      'seed_title', $t$Three Guest Underbed$t$,
      'seed_body', $t$Hello {first_name}! 😊 Thank you again for your booking. We see that there will be 3 guests staying, so we’ll go ahead and prepare the underbed in advance for the third guest to ensure everyone has a comfortable setup upon arrival.

For your convenience, here’s a quick guide on how the underbed works:
How to Use the Underbed
1. Pull out the underbed gently from underneath the main bed.
2. Lock the wheels once the bed is fully pulled out.
• Make sure the wheel lock is pushed down to lock.
• If you need to move it again, lift the lock up to unlock.
3. Arrange the mattress and linens if needed.

We’ll gladly prepare everything ahead of your arrival so your stay feels effortless and comfortable. We’re looking forward to welcoming you to Cascade Hideaway. 💚$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Three Guest Underbed$t$,
      'new_body', $t$Hello {first_name}! 😊

Thank you again for your booking. We see that there will be 3 guests staying, so we’ll go ahead and prepare the underbed in advance for the third guest to ensure everyone has a comfortable setup upon arrival.

For your convenience, here’s a quick guide on how the underbed works:

How to Use the Underbed
1. Pull out the underbed gently from underneath the main bed.
2. Lock the wheels once the bed is fully pulled out.
• Make sure the wheel lock is pushed down to lock.
• If you need to move it again, lift the lock up to unlock.
3. Arrange the mattress and linens if needed.

We’ll gladly prepare everything ahead of your arrival so your stay feels effortless and comfortable. We’re looking forward to welcoming you to Cascade Hideaway. 💚$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'water_advisory',
      'seed_title', $t$Water Advisory$t$,
      'seed_body', $t$Hi {first_name}! 😊 We wanted to give you a quick heads-up about a scheduled water maintenance advisory that may cause low water pressure during your stay.

Since your comfort is always our priority, we’ve thoughtfully prepared five (5) gallons of water for toilet and kitchen use only should the pressure become insufficient. They’re conveniently placed behind the main door.

We hope this little preparation makes your stay a little easier. Please feel free to message us anytime — we’re just a message away! 🌿$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Water Advisory$t$,
      'new_body', $t$Hi {first_name}! 😊 We wanted to give you a quick heads-up about a scheduled water maintenance advisory that may cause low water pressure during your stay.

Since your comfort is always our priority, we’ve thoughtfully prepared five (5) gallons of water for toilet and kitchen use only should the pressure become insufficient. They’re conveniently placed behind the main door.

We hope this little preparation makes your stay a little easier. Please feel free to message us anytime — we’re just a message away! 🌿$t$,
      'new_schedule', $t$Not scheduled$t$),
    jsonb_build_object('key', 'wifi',
      'seed_title', $t$Wifi$t$,
      'seed_body', $t$Here are the wifi details:
Name: {wifi_name}
Password: {wifi_password}
Let me know if you have any issues connecting.$t$,
      'seed_schedule', $t$Not scheduled$t$,
      'new_title', $t$Wifi$t$,
      'new_body', $t$Here are the wifi details:
Name: {wifi_name}
Password: {wifi_password}

Let me know if you have any issues connecting.$t$,
      'new_schedule', $t$Not scheduled$t$));
  v_ok integer;
  v_bad text;
  v_n integer;
begin
  -- lock the rows first: an edit saved while this runs waits, then meets the new text
  perform 1 from public.reply_templates r where r.property_id = c_property and r.airbnb_key is not null order by r.id for update;

  select count(*) filter (where x.good), string_agg(x.key, ', ' order by x.key) filter (where not x.good)
    into v_ok, v_bad
    from (select t.key,
                 coalesce(r.id is not null and r.archived_at is null and r.version = 1 and r.airbnb_checked_on = date '2026-12-01'
                          and replace(r.title, chr(13), '') is not distinct from replace(t.new_title, chr(13), '')
                          and replace(r.body_airbnb, chr(13), '') is not distinct from replace(t.new_body, chr(13), '')
                          and replace(r.airbnb_schedule, chr(13), '') is not distinct from replace(t.new_schedule, chr(13), ''), false) as good
            from jsonb_to_recordset(v_rows) as t(key text, seed_title text, seed_body text, seed_schedule text, new_title text, new_body text, new_schedule text)
            left join public.reply_templates r on r.property_id = c_property and r.airbnb_key = t.key) x;
  if v_ok is distinct from 13 then
    raise exception 'reply templates airbnb sync rollback: % of 13 templates no longer hold what the sync wrote and would have to be skipped (%); nothing restored, no edit overwritten', 13 - v_ok, v_bad;
  end if;

  update public.reply_templates r
     set title = t.seed_title, body_airbnb = t.seed_body, airbnb_schedule = t.seed_schedule, airbnb_checked_on = null
    from jsonb_to_recordset(v_rows) as t(key text, seed_title text, seed_body text, seed_schedule text, new_title text, new_body text, new_schedule text)
   where r.property_id = c_property and r.airbnb_key = t.key and r.archived_at is null and r.version = 1;
  get diagnostics v_n = row_count;
  if v_n <> 13 then
    raise exception 'reply templates airbnb sync rollback: restored % rows, expected 13; nothing restored', v_n;
  end if;
end;
$rb$;

create temp table _seed(key text primary key, title text, air text, msg text, stage text, sort integer, schedule text);
insert into _seed values
  ('booking_confirmation', $t$Booking confirmation$t$, $t$Welcome home to Cascade Hideaway, {first_name}! 🌿 We're so happy to confirm your stay with us — your booking is all set and we're already looking forward to welcoming you! 🏡

Your Stay Details
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}

📍 Address: {address}
• Google Maps: {maps_link}
• Parking: Free roadside parking right in front of the unit

🌿 To help us prepare a smooth and hassle-free arrival for you, may we kindly request the following details for all staying guests:
• Full name of EACH guest
• Booker’s active contact number, in case of emergencies or urgent concerns during your stay

These details will allow us to pre-register your group with village security, coordinate gate access, and ensure we can reach you only if needed. You may send these details here in the chat at your earliest convenience. Once received, we will finalize your smart-lock access and prepare your personal check-in PIN, which will be shared with you as soon as it’s ready, or at least 24 hours before your arrival.

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway. If there’s anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us here. We’re always happy to help.

We’re excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$, $t$Welcome home to Cascade Hideaway, {first_name}! 🌿 Your payment of {paid} is received and your booking is confirmed. 🏡

Your stay
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}
• Balance: {balance_line}

📍 {address}
• Google Maps: {maps_link}
• Parking: free roadside parking right in front of the unit

To prepare a smooth arrival, may we kindly ask for:
• The full name of EACH guest
• The booker's active contact number, for emergencies during your stay

These let us pre-register your group with village security and arrange gate access. Once received, we will set up your personal check-in PIN and send it here at least 24 hours before you arrive.

If there's anything we can prepare for you, just message us here. 💚
With warm regards, Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$, 'booked', 1, $t$Scheduled: immediately after a guest books$t$),
  ('pre_arrival_welcome', $t$Pre-Arrival Welcome$t$, $t$Hello {first_name}, 😊 We’re glad that your stay is just around the corner — we’re very excited to welcome you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after {checkin_time} {checkin_date}. We’ve arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we’ve prepared a thoughtfully curated Welcome Guide — from check-in details to our favorite cafés and hidden gems around GenSan.
🌿 Cascade Hideaway Welcome Guide: {guide_link}
Many guests enjoy browsing it ahead of time — planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you have any questions or requests before your arrival, we’re always just a message away. 🌿 For anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, Ms. Honey Grace {onground_contact} — she’ll be happy to assist you right away.

Thank you once again for choosing Cascade Hideaway. We’re excited to host you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 🌿$t$, null, 'booked', 2, $t$Not scheduled$t$),
  ('door_code', $t$3.1 Door Code Message$t$, $t$Hi {first_name}! ☀️ Thank you very much for sending the required details — your stay is now fully verified. 🌿 Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:
🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}
Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$, $t$Hi {first_name}! ☀️ Thank you very much for sending the required details — your stay is now fully verified. 🌿 Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:
🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of the number you gave us 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}
Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$, 'booked', 3, $t$Not scheduled$t$),
  ('last_minute', $t$3.2 Last Minute Bookings$t$, $t$Hi {first_name}! ☀️ Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚 Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:
🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$, $t$Hi {first_name}! ☀️ Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚 Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:
🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of the number you gave us 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$, 'booked', 4, $t$Not scheduled$t$),
  ('midstay', $t$4. Midstay Check$t$, $t$Good Morning {first_name}! 🌿 We hope you’re settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we’re happy to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge — you’re welcome to avail of it, or simply let us know if you’d prefer to continue enjoying your privacy.

If you’d like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won’t be around during the cleaning, we kindly recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We’re always just a message away, and we hope you enjoy the rest of your stay! 💚
Cascade Hideaway 💚 Hotel Comfort. Home Warmth.$t$, null, 'staying', 5, $t$Scheduled: 4 days after check-in at 9:00 AM$t$),
  ('checkout_reminder', $t$5.1 Check Out Reminder$t$, $t$Good morning, {first_name} 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is {checkout_time}, so there’s no rush — please take your time and enjoy a relaxed morning.

As you gather your belongings, we’d be so grateful if you could switch off the lights and AC and leave the space generally tidy. This gives our team enough time to carefully clean and refresh the space for our next guest. Once you’ve checked out, kindly send us a quick message as you set off.

We truly appreciate having you with us and hope the rest of your stay was comfortable. 💚 It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$, null, 'staying', 6, $t$Not scheduled$t$),
  ('after_departure', $t$5.2 After Departure$t$, $t$Hi {first_name}, Thank you for choosing to stay with us at Cascade Hideaway 🌿 It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we’d truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨

We look forward to welcoming you back — you’ll always have a home at Cascade.
Warm regards,
Marifel & The Cascade Team 💚$t$, $t$Hi {first_name}, thank you for staying with us at Cascade Hideaway 🌿 It was a pleasure hosting you, and we hope your stay was relaxing and worry-free.

If you have a minute, a recommendation on our Facebook page would mean a lot to us, and any gentle suggestions are welcome too. ✨

Next time, you can book us directly here: {booking_link}. You'll always have a home at Cascade.
Warm regards, Marifel & The Cascade Team 💚$t$, 'checked_out', 7, $t$Not scheduled$t$),
  ('block_out', $t$Power interruption$t$, $t$Hi {first_name}! 🌿 We’d just like to give you a quick heads-up that our local electricity provider has scheduled a brief power interruption on {outage_date}:
⏰ {outage_times}

To help keep your stay comfortable, Cascade Hideaway is equipped with an EcoFlow backup power station conveniently located inside the cabinet near the TV. It’s available for essential devices during the interruption period. 😊
✅ WiFi/internet service is expected to remain available
✅ Emergency lighting is also provided during the scheduled outage

The backup station is perfect for charging phones, laptops, fans, lights, and other small essentials. We’ve also prepared a simple guide beside the unit for easy use.

Please don’t hesitate to message us anytime if you need assistance during your stay — we’re always happy to help. 💚$t$, null, 'staying', 8, $t$Not scheduled (Airbnb name: Block Out)$t$),
  ('checkout_next_guest', $t$Checkout Reminder w/ Next Guest$t$, $t$Good morning, {first_name}! 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway. 💚

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check out time is at {checkout_time}. There is no rush to leave—please take your time and enjoy a relaxed morning.

As you gather your belongings, we would be SO grateful if you could switch off the lights and AC, and leave the space generally tidy. We always do our best to accommodate late check-outs whenever our schedule allows. Today, however, we’re preparing to welcome another guest, so our team will need the time to carefully clean and refresh the space to the same standard you enjoyed during your stay.

Feel free to drop us a quick message or send a text at {onground_contact} as you set off.

Thank you for treating Cascade Hideaway with such care. It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$, null, 'staying', 9, $t$Not scheduled$t$),
  ('guest_review', $t$Guest Review$t$, $t$Wonderful guest! Communication was smooth, and the space was well cared for. We’d gladly host them again and highly recommend them to other Airbnb hosts. 💚$t$, $t$$t$, 'checked_out', 10, $t$Not scheduled (Airbnb only: your review of the guest)$t$),
  ('three_guest_underbed', $t$Three Guest Underbed$t$, $t$Hello {first_name}! 😊 Thank you again for your booking. We see that there will be 3 guests staying, so we’ll go ahead and prepare the underbed in advance for the third guest to ensure everyone has a comfortable setup upon arrival.

For your convenience, here’s a quick guide on how the underbed works:
How to Use the Underbed
1. Pull out the underbed gently from underneath the main bed.
2. Lock the wheels once the bed is fully pulled out.
• Make sure the wheel lock is pushed down to lock.
• If you need to move it again, lift the lock up to unlock.
3. Arrange the mattress and linens if needed.

We’ll gladly prepare everything ahead of your arrival so your stay feels effortless and comfortable. We’re looking forward to welcoming you to Cascade Hideaway. 💚$t$, null, 'booked', 11, $t$Not scheduled$t$),
  ('water_advisory', $t$Water Advisory$t$, $t$Hi {first_name}! 😊 We wanted to give you a quick heads-up about a scheduled water maintenance advisory that may cause low water pressure during your stay.

Since your comfort is always our priority, we’ve thoughtfully prepared five (5) gallons of water for toilet and kitchen use only should the pressure become insufficient. They’re conveniently placed behind the main door.

We hope this little preparation makes your stay a little easier. Please feel free to message us anytime — we’re just a message away! 🌿$t$, null, 'staying', 12, $t$Not scheduled$t$),
  ('wifi', $t$Wifi$t$, $t$Here are the wifi details:
Name: {wifi_name}
Password: {wifi_password}
Let me know if you have any issues connecting.$t$, null, 'booked', 13, $t$Not scheduled$t$);

create temp table _want(key text primary key, title text, air text, schedule text);
insert into _want values
  ('booking_confirmation', $t$1. Booking confirmation$t$, $t$Welcome home to Cascade Hideaway, {first_name}! 🌿

We're so happy to confirm your stay with us — your booking is all set and we're already looking forward to welcoming you!

🏡 Your Stay Details
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}

📍Address: {address}

• Google Maps: https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9
• Parking: Free roadside parking right in front of the unit

🌿 To help us prepare a smooth and hassle-free arrival for you, may we kindly request the following details for all staying guests:

• Full name of EACH guest
• Booker’s active contact number, in case of emergencies or urgent concerns during your stay

These details will allow us to pre-register your group with village security, coordinate gate access, and ensure we can reach you only if needed.

You may send these details here in the chat at your earliest convenience. Once received, we will finalize your smart-lock access and prepare your personal check-in PIN, which will be shared with you as soon as it’s ready, or at least 24 hours before your arrival.

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway. If there’s anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us here. We’re always happy to help.

We’re excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,

Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$, $t$Scheduled: immediately after a guest books$t$),
  ('pre_arrival_welcome', $t$2. Pre-Arrival Welcome$t$, $t$Hello {first_name}, 😊

We’re glad that your stay is just around the corner — we’re very excited to welcome you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after {checkin_time} {checkin_date}. We’ve arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we’ve prepared a thoughtfully curated Welcome Guide — from check-in details to our favorite cafés and hidden gems around GenSan.
🌿 Cascade Hideaway Welcome Guide:
{guide_link}

Many guests enjoy browsing it ahead of time — planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you have any questions or requests before your arrival, we’re always just a message away. 🌿

For anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, Ms. Honey Grace {onground_contact} — she’ll be happy to assist you right away.

Thank you once again for choosing Cascade Hideaway. We’re excited to host you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 🌿$t$, $t$Not scheduled$t$),
  ('door_code', $t$3.1 🟢Door Code Message$t$, $t$Hi {first_name}! ☀️

Thank you very much for sending the required details — your stay is now fully verified. 🌿

Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:

🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations):
{guide_link}

Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:

📞 Ms. Honey Grace {onground_contact}

For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.

Hotel Comfort, Home Warmth 🌿$t$, $t$Not scheduled$t$),
  ('last_minute', $t$3.2 🔴Last Minute Bookings$t$, $t$Hi {first_name}! ☀️

Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚

Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:

🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations):
{guide_link}

📍 Complete Address:
{address}
https://maps.app.goo.gl/9vn8KyDwNrXPmJqT9

📍Google Maps (Turn-by-Turn Navigation):
{maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}

For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.

Hotel Comfort, Home Warmth 🌿$t$, $t$Not scheduled$t$),
  ('midstay', $t$4. Midstay Check$t$, $t$Good Morning {first_name}! 🌿

We hope you’re settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we’re happy to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge — you’re welcome to avail of it, or simply let us know if you’d prefer to continue enjoying your privacy.

If you’d like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won’t be around during the cleaning, we kindly recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We’re always just a message away, and we hope you enjoy the rest of your stay! 💚
Cascade Hideaway 💚
Hotel Comfort. Home Warmth.$t$, $t$Scheduled: 4 days after check-in at 9:00 AM$t$),
  ('checkout_reminder', $t$5.1 Check Out Reminder$t$, $t$Good morning, {first_name} 🌿

We hope you had a restful night and a wonderful stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is {checkout_time}, so there’s no rush — please take your time and enjoy a relaxed morning.

As you gather your belongings, we’d be so grateful if you could switch off the lights and AC and leave the space generally tidy. This gives our team enough time to carefully clean and refresh the space for our next guest.

Once you’ve checked out, kindly send us a quick message as you set off.

We truly appreciate having you with us and hope the rest of your stay was comfortable. 💚

It has been a privilege to host you! ☺️

Warmest regards,
Marifel & The Cascade Team 🌿$t$, $t$Scheduled: day of checkout at 9:00 AM$t$),
  ('after_departure', $t$5.2 After Departure$t$, $t$Hi {first_name},

Thank you for choosing to stay with us at Cascade Hideaway 🌿

It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we’d truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨

We look forward to welcoming you back — you’ll always have a home at Cascade.

Warm regards,
Marifel & The Cascade Team 💚$t$, $t$Not scheduled$t$),
  ('block_out', $t$Power interruption$t$, $t$Hi {first_name}! 🌿

We’d just like to give you a quick heads-up that our local electricity provider has scheduled a brief power interruption on {outage_date}:

⏰ {outage_times}

To help keep your stay comfortable, Cascade Hideaway is equipped with an EcoFlow backup power station conveniently located inside the cabinet near the TV. It’s available for essential devices during the interruption period. 😊
✅ WiFi/internet service is expected to remain available
✅ Emergency lighting is also provided during the scheduled outage

The backup station is perfect for charging phones, laptops, fans, lights, and other small essentials. We’ve also prepared a simple guide beside the unit for easy use.

Please don’t hesitate to message us anytime if you need assistance during your stay — we’re always happy to help. 💚$t$, $t$Not scheduled (Airbnb name: Block Out)$t$),
  ('checkout_next_guest', $t$Checkout Reminder w/ Next Guest$t$, $t$Good morning, {first_name}! 🌿

We hope you had a restful night and a wonderful stay here at Cascade Hideaway. 💚

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check out time is at {checkout_time}.

There is no rush to leave—please take your time and enjoy a relaxed morning.

As you gather your belongings, we would be SO grateful if you could switch off the lights and AC, and leave the space generally tidy.

We always do our best to accommodate late check-outs whenever our schedule allows. Today, however, we’re preparing to welcome another guest, so our team will need the time to carefully clean and refresh the space to the same standard you enjoyed during your stay.

Feel free to drop us a quick message or send a text at {onground_contact} as you set off.

Thank you for treating Cascade Hideaway with such care.

It has been a privilege to host you! ☺️

Warmest regards,
Marifel & The Cascade Team 🌿$t$, $t$Not scheduled$t$),
  ('guest_review', $t$Guest Review$t$, $t$Wonderful guest! Communication was smooth, and the space was well cared for. We’d gladly host them again and highly recommend them to other Airbnb hosts. 💚$t$, $t$Not scheduled (Airbnb only: your review of the guest)$t$),
  ('three_guest_underbed', $t$Three Guest Underbed$t$, $t$Hello {first_name}! 😊

Thank you again for your booking. We see that there will be 3 guests staying, so we’ll go ahead and prepare the underbed in advance for the third guest to ensure everyone has a comfortable setup upon arrival.

For your convenience, here’s a quick guide on how the underbed works:

How to Use the Underbed
1. Pull out the underbed gently from underneath the main bed.
2. Lock the wheels once the bed is fully pulled out.
• Make sure the wheel lock is pushed down to lock.
• If you need to move it again, lift the lock up to unlock.
3. Arrange the mattress and linens if needed.

We’ll gladly prepare everything ahead of your arrival so your stay feels effortless and comfortable. We’re looking forward to welcoming you to Cascade Hideaway. 💚$t$, $t$Not scheduled$t$),
  ('water_advisory', $t$Water Advisory$t$, $t$Hi {first_name}! 😊 We wanted to give you a quick heads-up about a scheduled water maintenance advisory that may cause low water pressure during your stay.

Since your comfort is always our priority, we’ve thoughtfully prepared five (5) gallons of water for toilet and kitchen use only should the pressure become insufficient. They’re conveniently placed behind the main door.

We hope this little preparation makes your stay a little easier. Please feel free to message us anytime — we’re just a message away! 🌿$t$, $t$Not scheduled$t$),
  ('wifi', $t$Wifi$t$, $t$Here are the wifi details:
Name: {wifi_name}
Password: {wifi_password}

Let me know if you have any issues connecting.$t$, $t$Not scheduled$t$);

-- a fresh seed; p_eol is the line ending the seed was applied with
create function pg_temp.reseed(p_eol text default chr(10)) returns void language plpgsql as $f$
begin
  delete from public.reply_templates where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' or airbnb_key in (select key from _seed);
  insert into public.reply_templates (property_id, title, body_airbnb, body_messenger, stage, lang, sort, airbnb_key, airbnb_schedule, updated_at)
  select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', s.title, replace(s.air, chr(10), p_eol), replace(s.msg, chr(10), p_eol), s.stage, 'en', s.sort, s.key, s.schedule, '2026-11-28 00:00:00+00'
    from _seed s;
end $f$;

create function pg_temp.at_target() returns bigint language sql as $f$
  select count(*) from public.reply_templates r join _want w on w.key = r.airbnb_key
   where r.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and r.title = w.title and r.body_airbnb = w.air and r.airbnb_schedule = w.schedule and r.airbnb_checked_on = date '2026-12-01'
$f$;
create function pg_temp.at_seed() returns bigint language sql as $f$
  select count(*) from public.reply_templates r join _seed s on s.key = r.airbnb_key
   where r.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and r.title = s.title and replace(r.body_airbnb, chr(13), '') = s.air and r.airbnb_schedule = s.schedule and r.airbnb_checked_on is null
$f$;
create function pg_temp.snapshot() returns jsonb language sql as $f$
  select coalesce(jsonb_agg(to_jsonb(r) order by r.airbnb_key), '[]'::jsonb) from public.reply_templates r where r.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'
$f$;
create function pg_temp.untouched() returns jsonb language sql as $f$
  select jsonb_agg((to_jsonb(r) - 'title' - 'body_airbnb' - 'airbnb_schedule' - 'airbnb_checked_on') order by r.airbnb_key)
    from public.reply_templates r where r.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'
$f$;
create temp table _t(k text primary key, v jsonb);

-- 1. no property: the migration does nothing (this is what the row-less recovery database sees)
do $d$
begin
  if not exists (select 1 from public.properties where id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') then
    perform pg_temp.migrate();
    insert into _t select 'rowless', to_jsonb((select count(*) from public.reply_templates where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'));
  end if;
end $d$;
select ok(coalesce((select v = '0'::jsonb from _t where k = 'rowless'), true), 'no property: the migration returns without writing (trivially true where the property exists)');

insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Template Sync', true) on conflict (id) do nothing;

-- 2. forward
select pg_temp.reseed();
select is(pg_temp.at_seed(), 13::bigint, 'fixture: 13 seed rows');
insert into _t values ('before', pg_temp.untouched());
select lives_ok('select pg_temp.migrate()', 'forward: applies on the untouched seed');
select is(pg_temp.at_target(), 13::bigint, 'forward: all 13 rows hold the target title, Airbnb body and schedule byte for byte, checked on 2026-12-01');
select is(pg_temp.untouched(), (select v from _t where k = 'before'), 'forward: every other column is unchanged (body_messenger, version, updated_by, updated_at, stage, lang, sort)');
select is((select count(*) from public.reply_templates where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and version = 1 and updated_by is null), 13::bigint, 'forward: all rows stay at version 1 with no updated_by');
select is((select count(*) from _want w where public.s_reply_template_secret_kind_v1(w.air) is not null or public.s_reply_template_secret_kind_v1(w.title) is not null), 0::bigint,
          'targets: no title or body is a secret by s_reply_template_secret_kind_v1');
select is((select count(*) from _want w where public.s_reply_template_unknown_placeholder_v1(w.air) is not null or public.s_reply_template_unknown_placeholder_v1(w.title) is not null), 0::bigint,
          'targets: every placeholder is on the closed list');
select is((select count(*) from _want w where w.air ~* '\{booking_link\}' or char_length(w.air) > 4000 or char_length(w.title) not between 1 and 80), 0::bigint,
          'targets: no {booking_link}, each body within 4000 and each title within 80 characters');
select is((select count(*) from public.reply_templates where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and body_messenger is null and char_length(body_airbnb) > 1900), 0::bigint,
          'targets: every body that Messenger follows fits 1900 characters');
select is((select count(*) from _want w where w.air ~ '[0-9]{4}'), 0::bigint, 'targets: no run of four or more digits');
select is((select airbnb_schedule from public.reply_templates where airbnb_key = 'checkout_reminder'), 'Scheduled: day of checkout at 9:00 AM', 'forward: 5.1 is scheduled on the day of checkout at 9:00 AM');

-- 3. rerun
insert into _t values ('after', pg_temp.snapshot());
-- guest_review and water_advisory are the same before and after the sync, so a rerun counts only the other 11.
select throws_like('select pg_temp.migrate()', 'reply templates airbnb sync: 11 of 13 templates are not the untouched seed%nothing changed', 'rerun: aborts');
create function pg_temp.rerun_error() returns text language plpgsql as $x$ begin perform pg_temp.migrate(); return ''; exception when others then return sqlerrm; end $x$;
select ok(pg_temp.rerun_error() ~ 'wifi' and pg_temp.rerun_error() !~ 'guest_review|water_advisory', 'rerun: the two unchanged rows are not named');
select is(pg_temp.snapshot(), (select v from _t where k = 'after'), 'rerun: nothing changed');

-- 4. rollback
select lives_ok('select pg_temp.rollback_sync()', 'rollback: runs while all rows equal the targets');
select is(pg_temp.at_seed(), 13::bigint, 'rollback: all 13 rows hold the seed again, airbnb_checked_on null');
select is(pg_temp.untouched(), (select v from _t where k = 'before'), 'rollback: every other column is unchanged');
select throws_like('select pg_temp.rollback_sync()', 'reply templates airbnb sync rollback:%13 of 13%nothing restored%', 'rollback rerun: aborts');

-- 5. a seed applied with CRLF line endings is recognised; the new text is stored with LF
select pg_temp.reseed(chr(13) || chr(10));
select lives_ok('select pg_temp.migrate()', 'crlf seed: applies');
select is(pg_temp.at_target(), 13::bigint, 'crlf seed: all 13 rows end at the LF targets');

-- 6. forward guard: one bad row stops everything
select pg_temp.reseed();
update public.reply_templates set version = 2 where airbnb_key = 'wifi';
insert into _t values ('g_version', pg_temp.snapshot());
select throws_like('select pg_temp.migrate()', 'reply templates airbnb sync: 1 of 13%(wifi)%', 'guard: a row at version 2 aborts and names the row');
select is(pg_temp.snapshot(), (select v from _t where k = 'g_version'), 'guard: a row at version 2: nothing changed');
select pg_temp.reseed();
update public.reply_templates set body_airbnb = body_airbnb || ' x' where airbnb_key = 'wifi';
insert into _t values ('g_body', pg_temp.snapshot());
select throws_like('select pg_temp.migrate()', 'reply templates airbnb sync: 1 of 13%(wifi)%', 'guard: an edited Airbnb body aborts and names the row');
select is(pg_temp.snapshot(), (select v from _t where k = 'g_body'), 'guard: an edited Airbnb body: nothing changed');
select pg_temp.reseed();
update public.reply_templates set title = 'Zz renamed' where airbnb_key = 'wifi';
insert into _t values ('g_title', pg_temp.snapshot());
select throws_like('select pg_temp.migrate()', 'reply templates airbnb sync: 1 of 13%(wifi)%', 'guard: an edited title aborts and names the row');
select is(pg_temp.snapshot(), (select v from _t where k = 'g_title'), 'guard: an edited title: nothing changed');
select pg_temp.reseed();
update public.reply_templates set airbnb_schedule = 'Zz other' where airbnb_key = 'wifi';
insert into _t values ('g_schedule', pg_temp.snapshot());
select throws_like('select pg_temp.migrate()', 'reply templates airbnb sync: 1 of 13%(wifi)%', 'guard: an edited schedule aborts and names the row');
select is(pg_temp.snapshot(), (select v from _t where k = 'g_schedule'), 'guard: an edited schedule: nothing changed');
select pg_temp.reseed();
update public.reply_templates set archived_at = now() where airbnb_key = 'wifi';
insert into _t values ('g_archived', pg_temp.snapshot());
select throws_like('select pg_temp.migrate()', 'reply templates airbnb sync: 1 of 13%(wifi)%', 'guard: an archived row aborts and names the row');
select is(pg_temp.snapshot(), (select v from _t where k = 'g_archived'), 'guard: an archived row: nothing changed');
select pg_temp.reseed();
delete from public.reply_templates where airbnb_key = 'wifi';
insert into _t values ('g_missing', pg_temp.snapshot());
select throws_like('select pg_temp.migrate()', 'reply templates airbnb sync: 1 of 13%(wifi)%', 'guard: a missing row aborts and names the row');
select is(pg_temp.snapshot(), (select v from _t where k = 'g_missing'), 'guard: a missing row: nothing changed');

-- 7. rollback guard: an owner edit after the sync is never overwritten
select pg_temp.reseed();
select pg_temp.migrate();
update public.reply_templates set body_airbnb = 'Zz owner text', version = 2 where airbnb_key = 'wifi';
insert into _t values ('r_edit', pg_temp.snapshot());
select throws_like('select pg_temp.rollback_sync()', 'reply templates airbnb sync rollback:%1 of 13%(wifi)%nothing restored%', 'rollback guard: an owner edit aborts and is counted and named');
select is(pg_temp.snapshot(), (select v from _t where k = 'r_edit'), 'rollback guard: the edit and the other 12 rows are left as they are');
select pg_temp.reseed();
select pg_temp.migrate();
update public.reply_templates set body_messenger = 'Zz owner messenger', version = 2 where airbnb_key = 'midstay';
select throws_like('select pg_temp.rollback_sync()', 'reply templates airbnb sync rollback:%1 of 13%(midstay)%', 'rollback guard: a Messenger-only edit (version 2) also stops it');

select * from finish();
rollback;
