-- door_code_end_20270220 (owner, 28 Dec 2026: "check out - code should be disabled or deleted within the next 30 minutes").
-- Before: a code used in the last hour before its check-out stayed on up to 6 hours (owner, 25 Dec). Now it always ends at the check-out time the app has
-- (an agreed late check-out counts), and the lock job deletes it on one of its next passes (10 minutes at most after the end, every 5 minutes).
-- The live body was read on 28 Dec before this change. Only this function changes: with no time to hold, door_codes_tick_v1 never starts a hold.
CREATE OR REPLACE FUNCTION public.door_code_checkout_cap_v1(p_property_id uuid, p_uid text, p_to timestamp with time zone)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select p_to;
$function$;
comment on function public.door_code_checkout_cap_v1(uuid, text, timestamptz) is 'How long a code used in the last hour before its check-out may stay on. Owner 28 Dec 2026: not at all, it ends at the check-out time.';
