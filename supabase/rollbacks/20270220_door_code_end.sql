-- Undo of door_code_end_20270220: the live body of 28 Dec 2026 (the hold of up to 6 hours).
CREATE OR REPLACE FUNCTION public.door_code_checkout_cap_v1(p_property_id uuid, p_uid text, p_to timestamp with time zone)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select date_trunc('hour', least(p_to + interval '6 hours',
           (select min((c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila') from public.calendar_events c
             where c.property_id = p_property_id and c.uid <> p_uid and c.status = 'confirmed'
               and c.checkin_date between (p_to at time zone 'Asia/Manila')::date - 1 and (p_to at time zone 'Asia/Manila')::date + 1
               and ((c.checkin_date + coalesce(c.checkin_time, public._stay_house_time_v1('in'))) at time zone 'Asia/Manila') >= p_to),
           (select min(x.valid_from) from public.door_codes x where x.property_id = p_property_id and x.stay_uid <> p_uid
               and x.removed_at is null and x.valid_from >= p_to and x.start_why is distinct from 'test')), 'Asia/Manila');
$function$;
comment on function public.door_code_checkout_cap_v1(uuid, text, timestamptz) is null;
