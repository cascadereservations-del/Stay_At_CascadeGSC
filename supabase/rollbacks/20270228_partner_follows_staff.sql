-- Undo 20270228000000_partner_follows_staff.sql. onground_phone keeps the value it has. The guide then signs its letter "The Cascade Team".
drop trigger if exists staff_details_onground_follow on public.staff_details;
drop function if exists public.onground_phone_follow_v1();
drop function if exists public.set_letter_signature_v1(uuid, text);
delete from public.app_settings where key = 'letter_signature';
