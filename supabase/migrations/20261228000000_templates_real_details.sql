-- Release templates_real_details_20261228 (Staff 3.4.73): copied and auto-sent messages carry real details.
--  (1) set_house_details_v1: owner and admin save the Wi-Fi name and password and the on-ground partner (app_settings wifi_ssid, wifi_password,
--      onground_name, onground_phone). The password is never returned or logged. Staff Templates reads the same four keys to fill the placeholders.
--  (2) Guarded text fixes on reply_templates (compare md5 of the old text; version + 1; nothing else is touched):
--      3.1 Door Code (both bodies): one blank line before Wi-Fi, lines "Wi-Fi Name: {wifi_name}" and "Wi-Fi Password: {wifi_password}" with their icons.
--      3.2 Last Minute (both bodies): the same two lines after the guide link.
--      2. Pre-Arrival Welcome (Airbnb body): "after {checkin_time} on {checkin_date}".
--      A body that no longer equals the expected old text (someone edited it) is skipped with a NOTICE; the release verification lists it.
-- Placeholders and the secret checks are those of 20261220000000 (s_reply_template_unknown_placeholder_v1, s_reply_template_secret_kind_v1); section 3 asserts the new texts pass both.
-- Rollback: supabase/rollbacks/20261228_templates_real_details.sql

-- 1. House details -----------------------------------------------------------------------------------------------------------------------------
-- A null argument leaves that setting as it is; a given one is trimmed and must be non-empty. Returns { ok, outcome, changed: [keys] }; never a value.
create or replace function public.set_house_details_v1(p_property_id uuid, p_wifi_name text, p_wifi_password text, p_onground_name text, p_onground_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_vals text[] := array[nullif(btrim(p_wifi_name), ''), nullif(btrim(p_wifi_password), ''), nullif(btrim(p_onground_name), ''), nullif(btrim(p_onground_phone), '')];
  v_keys constant text[] := array['wifi_ssid', 'wifi_password', 'onground_name', 'onground_phone'];
  v_given boolean[] := array[p_wifi_name is not null, p_wifi_password is not null, p_onground_name is not null, p_onground_phone is not null];
  v_changed text[] := '{}'; v_i integer; v_old text;
begin
  if auth.uid() is null or p_property_id is null or coalesce(public._folio_role_v1(p_property_id, 'manage_operations'), '') not in ('owner', 'admin') then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if not (v_given[1] or v_given[2] or v_given[3] or v_given[4]) then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'none'); end if;
  for v_i in 1..4 loop
    if v_given[v_i] and (v_vals[v_i] is null or char_length(v_vals[v_i]) > case v_i when 2 then 64 when 4 then 20 else 60 end
                         or (v_i = 2 and char_length(v_vals[v_i]) < 8)) then
      return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', v_keys[v_i]);
    end if;
  end loop;
  if v_given[4] and v_vals[4] !~ '^[0-9+][0-9 ().-]{5,19}$' then return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'onground_phone'); end if;
  for v_i in 1..4 loop
    if not v_given[v_i] then continue; end if;
    select a.value #>> '{}' into v_old from public.app_settings a where a.key = v_keys[v_i];
    if v_old is not distinct from v_vals[v_i] then continue; end if;
    insert into public.app_settings (key, value, updated_at) values (v_keys[v_i], to_jsonb(v_vals[v_i]), now())
    on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
    v_changed := v_changed || v_keys[v_i];
  end loop;
  return jsonb_build_object('ok', true, 'outcome', case when cardinality(v_changed) = 0 then 'unchanged' else 'saved' end, 'changed', to_jsonb(v_changed));
end;
$$;
revoke all on function public.set_house_details_v1(uuid, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.set_house_details_v1(uuid, text, text, text, text) to authenticated;
comment on function public.set_house_details_v1(uuid, text, text, text, text) is 'Owner or admin. Saves the House details (app_settings wifi_ssid, wifi_password, onground_name, onground_phone). null = leave as is. Outcomes: saved, unchanged, invalid_input, denied. Never returns a value.';

-- 2. Guarded text fixes ------------------------------------------------------------------------------------------------------------------------
do $fix$
declare
  wifi constant text := E'📶 Wi-Fi Name: {wifi_name}\n🔒 Wi-Fi Password: {wifi_password}';
  n integer;
begin
  -- A row whose body still matches the old text but which the replace would leave unchanged must stop the migration, never get a version bump for nothing.
  if exists (select 1 from public.reply_templates t where t.id = 'a4629737-4381-4bf8-bf35-25ba36f51ad6' and t.archived_at is null
               and md5(t.body_airbnb) = '044e144875dbc756fdef01b9e62155de' and md5(t.body_messenger) = '3f907442fe61d9150b64037073f9231f'
               and (replace(t.body_airbnb, E'{guide_link}\n\n\nWifi Name: {wifi_name}\nWifi Password: {wifi_password}\n', E'{guide_link}\n\n' || wifi || E'\n') = t.body_airbnb
                    or replace(t.body_messenger, E'{guide_link}\nWifi Name: {wifi_name}\nWifi Password: {wifi_password}\n', E'{guide_link}\n\n' || wifi || E'\n') = t.body_messenger)) then
    raise exception 'templates_real_details: 3.1 Door Code Message matches the old text but the replace changed nothing';
  end if;
  if exists (select 1 from public.reply_templates t where t.id = 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf' and t.archived_at is null
               and md5(t.body_airbnb) = '8d274403dc3861d7157b74beb3aaf6cc' and md5(t.body_messenger) = '851697ea62b3de060978fc12d6495add'
               and (replace(t.body_airbnb, E'{guide_link}\n\n📍 Complete Address:', E'{guide_link}\n\n' || wifi || E'\n\n📍 Complete Address:') = t.body_airbnb
                    or replace(t.body_messenger, E'{guide_link}\n\n📍 Complete Address:', E'{guide_link}\n\n' || wifi || E'\n\n📍 Complete Address:') = t.body_messenger)) then
    raise exception 'templates_real_details: 3.2 Last Minute Bookings matches the old text but the replace changed nothing';
  end if;
  if exists (select 1 from public.reply_templates t where t.id = '3c9f9eb6-652c-4104-9aad-709b73ab234f' and t.archived_at is null
               and md5(t.body_airbnb) = 'bcba23fbc44b0b4f860a742fb5b46581'
               and replace(t.body_airbnb, 'after {checkin_time} {checkin_date}', 'after {checkin_time} on {checkin_date}') = t.body_airbnb) then
    raise exception 'templates_real_details: 2. Pre-Arrival Welcome matches the old text but the replace changed nothing';
  end if;
  -- 3.1 Door Code Message (id a4629737...): both bodies
  update public.reply_templates t set
    body_airbnb = replace(t.body_airbnb, E'{guide_link}\n\n\nWifi Name: {wifi_name}\nWifi Password: {wifi_password}\n', E'{guide_link}\n\n' || wifi || E'\n'),
    body_messenger = replace(t.body_messenger, E'{guide_link}\nWifi Name: {wifi_name}\nWifi Password: {wifi_password}\n', E'{guide_link}\n\n' || wifi || E'\n'),
    version = t.version + 1, updated_at = now()
   where t.id = 'a4629737-4381-4bf8-bf35-25ba36f51ad6' and t.archived_at is null
     and md5(t.body_airbnb) = '044e144875dbc756fdef01b9e62155de' and md5(t.body_messenger) = '3f907442fe61d9150b64037073f9231f';
  get diagnostics n = row_count; if n = 0 then raise notice 'templates_real_details: 3.1 Door Code Message differs from the expected old text; left as it is'; end if;
  -- 3.2 Last Minute Bookings (id af62ca62...): both bodies
  update public.reply_templates t set
    body_airbnb = replace(t.body_airbnb, E'{guide_link}\n\n📍 Complete Address:', E'{guide_link}\n\n' || wifi || E'\n\n📍 Complete Address:'),
    body_messenger = replace(t.body_messenger, E'{guide_link}\n\n📍 Complete Address:', E'{guide_link}\n\n' || wifi || E'\n\n📍 Complete Address:'),
    version = t.version + 1, updated_at = now()
   where t.id = 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf' and t.archived_at is null
     and md5(t.body_airbnb) = '8d274403dc3861d7157b74beb3aaf6cc' and md5(t.body_messenger) = '851697ea62b3de060978fc12d6495add';
  get diagnostics n = row_count; if n = 0 then raise notice 'templates_real_details: 3.2 Last Minute Bookings differs from the expected old text; left as it is'; end if;
  -- 2. Pre-Arrival Welcome (id 3c9f9eb6...): Airbnb body only
  update public.reply_templates t set
    body_airbnb = replace(t.body_airbnb, 'after {checkin_time} {checkin_date}', 'after {checkin_time} on {checkin_date}'),
    version = t.version + 1, updated_at = now()
   where t.id = '3c9f9eb6-652c-4104-9aad-709b73ab234f' and t.archived_at is null and md5(t.body_airbnb) = 'bcba23fbc44b0b4f860a742fb5b46581';
  get diagnostics n = row_count; if n = 0 then raise notice 'templates_real_details: 2. Pre-Arrival Welcome differs from the expected old text; left as it is'; end if;
end
$fix$;

-- 3. Asserts: every row this migration wrote holds exactly the expected new text, with no unknown placeholder and no secret --------------------------
do $chk$
declare r record;
begin
  for r in
    select t.id, t.body_airbnb a, t.body_messenger m,
           case t.id when 'a4629737-4381-4bf8-bf35-25ba36f51ad6' then '2df3590974bb251287a2bacbd454915a' when 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf' then '62bbd76225934ac446610885cd3de84e'
                     else '13936129bb9d9e3cad0e5d940891abd3' end ea,
           case t.id when 'a4629737-4381-4bf8-bf35-25ba36f51ad6' then '7acb02f76ad586205504d4c3a10a526d' when 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf' then 'ffe6f5688b8bbcad6bd9a49a19a96bac' end em
      from public.reply_templates t where t.id in ('a4629737-4381-4bf8-bf35-25ba36f51ad6', 'af62ca62-f3a9-49e5-9de1-00aa74cde7cf', '3c9f9eb6-652c-4104-9aad-709b73ab234f')
  loop
    if md5(r.a) = r.ea then -- this migration wrote the row (the Airbnb body changes in all three)
      if r.id <> '3c9f9eb6-652c-4104-9aad-709b73ab234f' and md5(r.m) is distinct from r.em then
        raise exception 'templates_real_details: % is not the expected new text', r.id;
      end if;
      if public.s_reply_template_unknown_placeholder_v1(r.a) is not null or public.s_reply_template_unknown_placeholder_v1(r.m) is not null
         or public.s_reply_template_secret_kind_v1(r.a) is not null or public.s_reply_template_secret_kind_v1(r.m) is not null then
        raise exception 'templates_real_details: the new text of % fails the placeholder or secret check', r.id;
      end if;
    end if;
  end loop;
end
$chk$;
