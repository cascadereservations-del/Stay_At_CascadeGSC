-- Rollback of 20270128000100_r5_app_settings_keys.sql (r5_server_20270128, 2 of 7). Drops the four restrictive anon policies, so the public key can read
-- tg_ops_chat, tg_finance_chat, house_address and house_area again. The four rows stay (they hold what the old app shipped in its code); delete them by
-- hand only once no app reads them. One transaction.
begin;
drop policy if exists app_settings_r5_tg_ops_chat_closed_anon on public.app_settings;
drop policy if exists app_settings_r5_tg_finance_chat_closed_anon on public.app_settings;
drop policy if exists app_settings_r5_house_address_closed_anon on public.app_settings;
drop policy if exists app_settings_r5_house_area_closed_anon on public.app_settings;
commit;
