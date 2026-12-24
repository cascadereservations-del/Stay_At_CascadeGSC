-- gc-record.sql: records ONE door code put on the lock by hand, through the app's own path: staff_door_code_set_v1(stay, digits), called as the
-- OWNER account (found by its role in staff_access_profiles, never by name), in one transaction. Nothing here talks to the lock.
-- Run it three times (step 6), once per stay. NEVER edit this file with real values and never commit it: on the laptop, make a temp copy with the three
-- placeholders replaced by the values typed into that one command, run it, delete the copy at once (RUN.md step 6 has the exact command).
--   __NAME__  the guest's first name exactly as the app shows it (the first word of the name on the booking) and as the lock's code name holds it
--   __IN__    the check-in date, YYYY-MM-DD
--   __CODE__  the digits on the lock, without the # key
-- Stops (nothing recorded) when: a placeholder is left, there is not exactly one active owner account, not exactly one confirmed stay has that first
-- name and that check-in date, or the app refuses the digits (invalid, weak, in_use: the same digits are another stay's code, ended).
-- Prints only: the stay's short hash (for the X lines of gc-snapshot.sql), whether it had a code before, and what the app now holds (state, kind).
-- Never prints the name, the digits or the owner's id.
begin;
\pset format unaligned
\pset tuples_only on
\pset pager off
do $find$
declare v_n int; v_owner uuid; v_uid text; v_name text := btrim('__NAME__'); v_in text := btrim('__IN__'); v_code text := btrim('__CODE__');
begin
  if v_name like '\_\_%' or v_in like '\_\_%' or v_code like '\_\_%' then raise exception 'gc-record: a placeholder was not replaced' using errcode = '22023'; end if;
  if v_in !~ '^20[0-9]{2}-[01][0-9]-[0-3][0-9]$' then raise exception 'gc-record: the check-in date must be YYYY-MM-DD' using errcode = '22023'; end if;
  if v_code !~ '^[0-9]{4,9}$' then raise exception 'gc-record: the code must be 4 to 9 digits, without #' using errcode = '22023'; end if;
  if char_length(v_name) not between 1 and 20 or v_name ~ '\s' then raise exception 'gc-record: the first name must be one word' using errcode = '22023'; end if;
  select count(*), min(p.user_id::text)::uuid into v_n, v_owner from public.staff_access_profiles p where p.role = 'owner' and p.disabled_at is null;
  if v_n <> 1 then raise exception 'gc-record: % active owner accounts, exactly 1 is needed', v_n using errcode = '55000'; end if;
  select count(*), min(c.uid) into v_n, v_uid
    from public.calendar_events c cross join lateral public.door_code_stay_v1(c.property_id, c.uid) s
   where c.status = 'confirmed' and c.checkin_date = v_in::date and lower(s.first_name) = lower(v_name);
  if v_n <> 1 then raise exception 'gc-record: % confirmed stays with that first name and check-in date, exactly 1 is needed', v_n using errcode = '55000'; end if;
  perform set_config('gc.uid', v_uid, true);
  perform set_config('gc.code', v_code, true);
  perform set_config('gc.before', coalesce((select case when d.code = v_code then 'yes, the same digits' else 'yes, other digits (replaced now)' end
                                              from public.door_codes d where d.stay_uid = v_uid and d.removed_at is null), 'no'), true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated', 'iat', extract(epoch from now())::bigint)::text, true);
end $find$;
select 'G stay ' || left(md5(current_setting('gc.uid')), 10) || ': exactly one stay found; it had a code before: ' || current_setting('gc.before');

-- the app's own path, as the owner, with the signed-in role's rights
set local role authenticated;
do $set$
declare r jsonb;
begin
  r := public.staff_door_code_set_v1(current_setting('gc.uid'), current_setting('gc.code'));
  if (r -> 'ok') is distinct from 'true'::jsonb then
    raise exception 'gc-record: the app refused it: %', coalesce(r ->> 'reason', 'no reason') using errcode = '55000';
  end if;
  if r ->> 'code' is distinct from current_setting('gc.code') then raise exception 'gc-record: the app holds other digits than typed' using errcode = '55000'; end if;
end $set$;
reset role;

select 'G stay ' || left(md5(current_setting('gc.uid')), 10) || ': recorded, ' || d.lock_status || ', ' || d.kind
    || ', active codes for the stay ' || (select count(*) from public.door_codes x where x.stay_uid = d.stay_uid and x.removed_at is null)
  from public.door_codes d where d.stay_uid = current_setting('gc.uid') and d.removed_at is null;
commit;
