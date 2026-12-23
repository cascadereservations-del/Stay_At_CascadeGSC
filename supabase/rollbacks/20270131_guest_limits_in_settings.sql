-- Undo 20270131000300_guest_limits_in_settings.sql: takes the two keys out again when they still hold the value that migration gave them, so the
-- defaults (2 hours, 4 guests) count again. A value changed by hand since stays. Its two _history lines go with it. Own begin/commit.
begin;
update public.app_settings a
   set value = (a.value
                - case when a.value -> 'early_max_hours' = '5'::jsonb and h.early then 'early_max_hours' else '' end
                - case when a.value -> 'max_guests' = '3'::jsonb and h.guests then 'max_guests' else '' end
                - '_history')
               || case when jsonb_array_length(h.rest) > 0 then jsonb_build_object('_history', h.rest) else '{}'::jsonb end,
       updated_at = now()
  from (select coalesce(bool_or(e.value ->> 'reason' = 'guest_limits_20270131' and e.value ->> 'key' = 'early_max_hours'), false) as early,
               coalesce(bool_or(e.value ->> 'reason' = 'guest_limits_20270131' and e.value ->> 'key' = 'max_guests'), false) as guests,
               coalesce(jsonb_agg(e.value order by e.ord) filter (where e.value ->> 'reason' is distinct from 'guest_limits_20270131'), '[]'::jsonb) as rest
          from public.app_settings s, jsonb_array_elements(coalesce(s.value -> '_history', '[]'::jsonb)) with ordinality e(value, ord)
         where s.key = 'booking_policy') h
 where a.key = 'booking_policy' and (h.early or h.guests);
commit;
