-- Two guest limits in the booking settings (Dec 23 2026, second app audit).
--   early_max_hours 2 -> 5   a direct guest may ask to come in from 9:00 AM (PHP 100 for each hour before 2:00 PM, so 9:00 AM is PHP 500),
--                            and only on a day no other guest checks out (_stay_time_window_v1 already checks that).
--   max_guests      4 -> 3   the booking site and the house rules say up to 3 guests; submit-booking reads this number.
-- Data only: app_settings 'booking_policy', the same row and the same _history entries booking_policy_set_v1 writes. No function, table or right changes.
-- A key someone already set by hand is left as it is. Safe to run again. No begin/commit here: the release runner wraps it with its ledger row.
do $m$
declare
  v_def jsonb := public._booking_policy_v1();
  v jsonb;
  k text;
  n jsonb;
begin
  insert into public.app_settings(key, value) values ('booking_policy', '{"policy_version": 1}'::jsonb) on conflict (key) do nothing;
  select a.value into v from public.app_settings a where a.key = 'booking_policy' for update;
  if jsonb_typeof(v) is distinct from 'object' then
    raise exception using errcode = '55000', message = 'guest_limits: app_settings booking_policy is not an object: nothing was changed';
  end if;
  for k, n in select * from (values ('early_max_hours', '5'::jsonb), ('max_guests', '3'::jsonb)) x(k, n) loop
    if v ? k then continue; end if;
    v := jsonb_set(v || jsonb_build_object(k, n), '{_history}', coalesce(v -> '_history', '[]'::jsonb) || jsonb_build_array(
           jsonb_build_object('key', k, 'old', v_def -> k, 'new', n, 'reason', 'guest_limits_20270131', 'by', null, 'at', now())));
  end loop;
  update public.app_settings set value = v, updated_at = now() where key = 'booking_policy' and value is distinct from v;
end $m$;
