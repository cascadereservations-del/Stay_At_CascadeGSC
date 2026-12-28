-- door_code_end_20270220 (owner, 28 Dec 2026: "check out - code should be disabled or deleted within the next 30 minutes").
-- Before: a code used in the last hour before its check-out stayed on up to 6 hours (owner, 25 Dec). Now it always ends at the check-out time the app has
-- (an agreed late check-out counts): the lock itself stops it at that time. The app deletes it from the lock 12 hours later, as before, so a late
-- check-out saved after the end can still bring it back.
-- The live bodies were read on 28 Dec before this change. The helper now answers null = no hold rule, and door_codes_tick_v1 then skips the hold AND its
-- alert: without that second step every normal check-out would send "used just before check-out, with the next guests right after".
CREATE OR REPLACE FUNCTION public.door_code_checkout_cap_v1(p_property_id uuid, p_uid text, p_to timestamp with time zone)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select null::timestamptz;
$function$;
comment on function public.door_code_checkout_cap_v1(uuid, text, timestamptz) is 'How long a code used in the last hour before its check-out may stay on. Null = no hold (owner 28 Dec 2026): it ends at the check-out time.';

-- The two places in the pass that start a hold or send its alert.
do $p$
declare
  v_old text := replace($a$r.last_used_at >= r.valid_to - interval '1 hour' then$a$, chr(13), '');
  v_new text := replace($b$r.last_used_at >= r.valid_to - interval '1 hour'
            and public.door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to) is not null then$b$, chr(13), '');
  v_def text := replace(pg_get_functiondef('public.door_codes_tick_v1(timestamptz)'::regprocedure), chr(13), '');
begin
  if position('door_code_checkout_cap_v1(r.property_id, r.stay_uid, r.valid_to) is not null' in v_def) > 0 then return; end if; -- a second run
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 2 then
    raise exception 'door_codes_tick_v1 is not the expected body' using errcode = '55000';
  end if;
  execute replace(v_def, v_old, v_new);
end $p$;
