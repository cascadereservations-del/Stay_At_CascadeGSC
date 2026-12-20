-- r5_server_20270128 (2 of 5): four house values move out of the Staff app code into app_settings, so a change needs no app release
-- (round 5 names sweep: app.js tgOps / tgFinance, lib.js address and area).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   app_settings rows   tg_ops_chat, tg_finance_chat   the Telegram group ids the app opens (t.me/c/<id>), text in a json string.
--                       house_address, house_area      the full address (booked guests) and the location line (before booking).
--                       Seeded ONLY when the key is absent, with the values the shipped app carries today (cascade-staff cf7470f
--                       app.js:32-33, lib.js:1645-1646), so nothing changes on screen at go-live. An owner or admin edits them like any
--                       other setting (app_settings_admin_write).
--   policies            one RESTRICTIVE select policy for anon per key (like wifi_password, s141): the public key never reads them.
--                       Staff read them with their own session through app_settings_staff_read (none of the four names matches its
--                       deny patterns), so the app needs no new function ("server: true" rows, like wifi).
-- No table, column, grant or function changes. Rollback: supabase/rollbacks/20270128_r5_app_settings_keys.sql (drops the policies; the
-- rows stay, they are harmless without a reader).

do $g$
begin
  if to_regclass('public.app_settings') is null then
    raise exception 'r5 app_settings keys: public.app_settings is missing' using errcode = '55000';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.app_settings'::regclass) then
    raise exception 'r5 app_settings keys: row level security is not enabled on public.app_settings' using errcode = '55000';
  end if;
end $g$;

insert into public.app_settings (key, value, updated_at) values
  ('tg_ops_chat',     to_jsonb('3798341977'::text), now()),
  ('tg_finance_chat', to_jsonb('3819352746'::text), now()),
  ('house_address',   to_jsonb('Block 47 Lot 39, Bria Homes, Conel Road, Barangay San Isidro, General Santos City'::text), now()),
  ('house_area',      to_jsonb('Inside Bria Homes, Conel Road, Barangay San Isidro, General Santos City'::text), now())
on conflict (key) do nothing;

drop policy if exists app_settings_r5_tg_ops_chat_closed_anon on public.app_settings;
create policy app_settings_r5_tg_ops_chat_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'tg_ops_chat');
drop policy if exists app_settings_r5_tg_finance_chat_closed_anon on public.app_settings;
create policy app_settings_r5_tg_finance_chat_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'tg_finance_chat');
drop policy if exists app_settings_r5_house_address_closed_anon on public.app_settings;
create policy app_settings_r5_house_address_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'house_address');
drop policy if exists app_settings_r5_house_area_closed_anon on public.app_settings;
create policy app_settings_r5_house_area_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'house_area');
