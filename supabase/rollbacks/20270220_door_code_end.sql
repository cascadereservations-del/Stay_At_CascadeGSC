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

-- The pass as it was on 28 Dec 2026.
do $p$
declare
  v_old text := replace($a$r.last_used_at >= r.valid_to - interval '1 hour'
            and public.door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to) is not null then$a$, chr(13), '');
  v_new text := replace($b$r.last_used_at >= r.valid_to - interval '1 hour' then$b$, chr(13), '');
  v_def text := replace(pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure), chr(13), '');
begin
  if position('door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to) is not null' in v_def) = 0 then return; end if; -- a second run
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 2 then
    raise exception 'door_codes_tick_v1 is not the expected body' using errcode = '55000';
  end if;
  execute replace(v_def, v_old, v_new);
end $p$;
