-- Rollback of 20261228000000_templates_real_details.sql. Compensating.
--  * set_house_details_v1 is dropped. The four app_settings values stay (they are data the owner entered; nothing else reads them as a gate).
--  * The text fixes are put back only where the body still equals the exact text the migration wrote (md5 of the new text); a body edited since stays as it is
--    with a NOTICE. The version goes up by one again (never back down), so an editor holding the old version still gets a conflict.
-- Take the Staff 3.4.73 Templates screen down first: it calls set_house_details_v1.
begin;

drop function if exists public.set_house_details_v1(uuid, text, text, text, text);

do $rb$
declare
  wifi constant text := E'📶 Wi-Fi Name: {wifi_name}\n🔒 Wi-Fi Password: {wifi_password}';
  n integer;
begin
  update public.reply_templates t set
    body_airbnb = replace(t.body_airbnb, E'{guide_link}\n\n' || wifi || E'\n', E'{guide_link}\n\n\nWifi Name: {wifi_name}\nWifi Password: {wifi_password}\n'),
    body_messenger = replace(t.body_messenger, E'{guide_link}\n\n' || wifi || E'\n', E'{guide_link}\nWifi Name: {wifi_name}\nWifi Password: {wifi_password}\n'),
    version = t.version + 1, updated_at = now()
   where t.id = 'a4629737-4381-4bf8-bf35-25ba36f51ad6'
     and md5(t.body_airbnb) = '2df3590974bb251287a2bacbd454915a' and md5(t.body_messenger) = '7acb02f76ad586205504d4c3a10a526d';
  get diagnostics n = row_count; if n = 0 then raise notice 'rollback: 3.1 Door Code Message is not the text the migration wrote; left as it is'; end if;
  update public.reply_templates t set
    body_airbnb = replace(t.body_airbnb, E'{guide_link}\n\n' || wifi || E'\n\n📍 Complete Address:', E'{guide_link}\n\n📍 Complete Address:'),
    body_messenger = replace(t.body_messenger, E'{guide_link}\n\n' || wifi || E'\n\n📍 Complete Address:', E'{guide_link}\n\n📍 Complete Address:'),
    version = t.version + 1, updated_at = now()
   where t.id = 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf'
     and md5(t.body_airbnb) = '62bbd76225934ac446610885cd3de84e' and md5(t.body_messenger) = 'ffe6f5688b8bbcad6bd9a49a19a96bac';
  get diagnostics n = row_count; if n = 0 then raise notice 'rollback: 3.2 Last Minute Bookings is not the text the migration wrote; left as it is'; end if;
  update public.reply_templates t set
    body_airbnb = replace(t.body_airbnb, 'after {checkin_time} on {checkin_date}', 'after {checkin_time} {checkin_date}'),
    version = t.version + 1, updated_at = now()
   where t.id = '3c9f9eb6-652c-4104-9aad-709b73ab234f' and md5(t.body_airbnb) = '13936129bb9d9e3cad0e5d940891abd3';
  get diagnostics n = row_count; if n = 0 then raise notice 'rollback: 2. Pre-Arrival Welcome is not the text the migration wrote; left as it is'; end if;
end
$rb$;

-- the old texts are back exactly where the migration had written new ones
do $chk$
begin
  if exists (select 1 from public.reply_templates t where t.id = 'a4629737-4381-4bf8-bf35-25ba36f51ad6' and md5(t.body_airbnb) = '2df3590974bb251287a2bacbd454915a' and md5(t.body_messenger) = '7acb02f76ad586205504d4c3a10a526d') then
    raise exception 'rollback: 3.1 was not reverted';
  end if;
  if exists (select 1 from public.reply_templates t where t.id = 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf' and md5(t.body_airbnb) = '62bbd76225934ac446610885cd3de84e' and md5(t.body_messenger) = 'ffe6f5688b8bbcad6bd9a49a19a96bac') then
    raise exception 'rollback: 3.2 was not reverted';
  end if;
  if exists (select 1 from public.reply_templates t where t.id = '3c9f9eb6-652c-4104-9aad-709b73ab234f' and md5(t.body_airbnb) = '13936129bb9d9e3cad0e5d940891abd3') then
    raise exception 'rollback: 2. Pre-Arrival Welcome was not reverted';
  end if;
end
$chk$;

commit;
