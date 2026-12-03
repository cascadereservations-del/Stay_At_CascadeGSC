-- Rollback of 20261231000000_guide_code.sql (Lloyd 2026-12-03, D-465). Restores exactly the one function the release replaced and drops exactly what it added (ML-77):
-- verify_booking (body below = the live body read 2026-12-03, md5 of prosrc with CR stripped d9574e118e16ee11eaf00624abeb7503; search_path '' only, no lock_timeout; grants anon, authenticated, service_role as live),
-- then guide_code_v1, guide_code_not_yet_v1, verify_booking_core_v1 and guide_client_addr_v1, and the throttle rows the release wrote to guide_auth_attempts (client prefixes vbd:, vbf:, vbo:, gc:, gcy:;
-- guide_session_v1's own rows carry the prefix ip: and are not touched). guide_session_v1 was never replaced. Sessions and guide threads minted by guide_code_v1 stay (they are ordinary guide sessions that
-- expire by themselves).
-- Order: restore the wrapper first (it calls the core), then drop the functions that were only used by the new one. Roll the guide back to v9.1 first or leave it: v9.1 never calls guide_code_v1.
begin;

create or replace function public.verify_booking(p_checkin_date date, p_initial text default null, p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')
returns jsonb
language plpgsql
security definer
set search_path to ''
as $fn$
DECLARE
  v_cal     record;
  v_res     record;
  v_first   text;
  v_last    text;
  v_full    text;
  v_expired boolean;
  v_match   boolean;
  v_il      text;
  v_out_date date;
  v_out_nights integer;
  v_out_time time;
BEGIN
  -- Find the booking whose check-in date matches exactly. Confirmed only.
  SELECT id, guest_name, raw_summary, checkin_date, checkout_date, nights, checkin_time, checkout_time
  INTO v_cal
  FROM public.calendar_events
  WHERE property_id  = p_property_id
    AND status       = 'confirmed'
    AND checkin_date = p_checkin_date
  ORDER BY updated_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('found', false);
  END IF;

  -- Same-guest chain (D-290): follow the stays that start on the previous checkout date.
  WITH RECURSIVE chain AS (
    SELECT v_cal.id AS id, v_cal.checkout_date AS checkout_date, v_cal.nights AS nights,
           v_cal.checkout_time AS checkout_time, 0 AS depth
    UNION ALL
    SELECT n.id, n.checkout_date, coalesce(c.nights, 0) + n.nights, n.checkout_time, c.depth + 1
      FROM chain c
      JOIN LATERAL (
        SELECT ce.id, ce.checkout_date, coalesce(ce.nights, ce.checkout_date - ce.checkin_date) AS nights, ce.checkout_time
          FROM public.calendar_events ce
         WHERE ce.property_id   = p_property_id
           AND ce.status        = 'confirmed'
           AND ce.checkin_date  = c.checkout_date
           AND ce.checkout_date > c.checkout_date
           AND ce.id           <> c.id
           AND public.stay_same_guest_v1(c.id, ce.id)
         ORDER BY ce.updated_at DESC
         LIMIT 1
      ) n ON true
     WHERE c.depth < 10
  )
  SELECT checkout_date, nights, checkout_time
  INTO v_out_date, v_out_nights, v_out_time
  FROM chain
  ORDER BY depth DESC
  LIMIT 1;

  -- Expiry: checkout + 1 day grace (mirrors client computeExpiry).
  v_expired := (v_out_date + 1) < CURRENT_DATE;

  -- Expired bookings return dates only — never PII.
  IF v_expired THEN
    RETURN jsonb_build_object(
      'found', true, 'expired', true,
      'checkin_date', v_cal.checkin_date,
      'checkout_date', v_out_date,
      'nights', v_out_nights
    );
  END IF;

  -- Resolve name (mirror get_welcome_info: calendar first, else reservation cross-ref).
  IF v_cal.guest_name IS NOT NULL AND trim(v_cal.guest_name) <> '' THEN
    v_full := trim(v_cal.guest_name);
  ELSE
    SELECT guest_name INTO v_res
    FROM public.airbnb_reservations
    WHERE property_id = p_property_id
      AND status NOT IN ('cancelled')
      AND checkin_date BETWEEN v_cal.checkin_date - 2 AND v_cal.checkin_date + 2
    ORDER BY ABS(checkin_date - v_cal.checkin_date) ASC, created_at DESC
    LIMIT 1;
    v_full := CASE
      WHEN v_res.guest_name IS NOT NULL AND trim(v_res.guest_name) <> '' THEN trim(v_res.guest_name)
      ELSE coalesce(nullif(trim(v_cal.raw_summary), ''), 'Guest')
    END;
  END IF;

  v_first := trim(split_part(v_full, ' ', 1));
  v_last  := trim(split_part(v_full, ' ', 2));
  IF lower(v_first) IN ('reserved','airbnb','not','') THEN
    v_first := 'Guest'; v_last := NULL;
  END IF;

  -- Date-only step (no initial yet): dates only, no PII.
  IF p_initial IS NULL OR length(trim(p_initial)) = 0 THEN
    RETURN jsonb_build_object(
      'found', true, 'expired', false,
      'checkin_date', v_cal.checkin_date,
      'checkout_date', v_out_date,
      'nights', v_out_nights,
      'checkin_time', v_cal.checkin_time,
      'checkout_time', v_out_time
    );
  END IF;

  -- Initial match (case-insensitive, first OR last initial). Placeholder skips the check.
  v_il := lower(left(trim(p_initial), 1));
  IF lower(v_first) = 'guest' THEN
    v_match := true;
  ELSE
    v_match := (v_il = lower(left(v_first, 1)))
            OR (v_last IS NOT NULL AND v_last <> '' AND v_il = lower(left(v_last, 1)));
  END IF;

  IF NOT v_match THEN
    RETURN jsonb_build_object(
      'found', true, 'expired', false, 'match', false,
      'checkin_date', v_cal.checkin_date,
      'checkout_date', v_out_date,
      'nights', v_out_nights
    );
  END IF;

  RETURN jsonb_build_object(
    'found', true, 'expired', false, 'match', true,
    'first_name', v_first,
    'last_name',  nullif(v_last, ''),
    'full_name',  v_full,
    'checkin_date', v_cal.checkin_date,
    'checkout_date', v_out_date,
    'nights', v_out_nights,
    'checkin_time', v_cal.checkin_time,
    'checkout_time', v_out_time
  );
END;
$fn$;
revoke all on function public.verify_booking(date, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.verify_booking(date, text, uuid) to anon, authenticated, service_role;

drop function if exists public.guide_code_v1(text, text);
drop function if exists public.guide_code_not_yet_v1(text);
drop function if exists public.verify_booking_core_v1(date, text, uuid, boolean);
drop function if exists public.guide_client_addr_v1();
delete from public.guide_auth_attempts where client ~ '^(vb[dfo]|gcy?):';

do $$
begin
  if to_regprocedure('public.guide_code_v1(text,text)') is not null or to_regprocedure('public.guide_code_not_yet_v1(text)') is not null
     or to_regprocedure('public.verify_booking_core_v1(date,text,uuid,boolean)') is not null or to_regprocedure('public.guide_client_addr_v1()') is not null then
    raise exception 'guide_code rollback: something this release added is still there' using errcode = '55000'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = to_regprocedure('public.verify_booking(date,text,uuid)')) <> 'd9574e118e16ee11eaf00624abeb7503' then
    raise exception 'guide_code rollback: verify_booking is not the restored live body' using errcode = '55000'; end if;
  if not has_function_privilege('anon', 'public.verify_booking(date,text,uuid)', 'execute') or not has_function_privilege('service_role', 'public.verify_booking(date,text,uuid)', 'execute') then
    raise exception 'guide_code rollback: verify_booking grants are wrong' using errcode = '55000'; end if;
  if exists (select 1 from public.guide_auth_attempts where client ~ '^(vb[dfo]|gcy?):') then
    raise exception 'guide_code rollback: throttle rows are left' using errcode = '55000'; end if;
end $$;

commit;
