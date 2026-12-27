-- unit_ready_push_20270215: remind the staff phones when check-in is near and nobody marked the room ready (Lloyd, 27 Dec 2026).
-- Two moments for one arrival: 1 hour before the check-in time, and at the check-in time. Nothing is sent when the room is ready (the mark or the cleaning report,
-- door_code_ready_v1) or when the guest is already in (the Check-in mark of a person, or the sensors).
-- pg_cron asks every 5 minutes for 15 minutes after each moment. notify-staff-inbox claims unit_ready:<property>:<at>, so each moment is one push. It also holds the quiet hours and the words.
-- Release order: notify-staff-inbox with the kind unit_ready goes live first (before it, the post is answered with an error and no push is sent).
-- Rollback: supabase/rollbacks/20270215_unit_ready_push.sql. Test: supabase/tests/database/unit_ready_push.sql. No begin/commit: the apply runner wraps the file.
do $g$ begin
  if to_regprocedure('public.unit_stay_times_v1(uuid,timestamptz)') is null or to_regprocedure('public.door_code_ready_v1(uuid,text)') is null
     or to_regprocedure('public.s137_stay_key_v1(text)') is null or to_regclass('public.unit_link') is null then
    raise exception 'unit_ready_push needs unit_status (20270210000000), door_codes (20270206000000) and s137 (20270114000000)' using errcode = '55000';
  end if;
end $g$;

-- The moment (epoch seconds) a reminder is due now, or null.
create or replace function public.unit_ready_due_v1(p_property_id uuid, p_now timestamptz) returns bigint
language plpgsql stable security definer set search_path = '' as $$
declare s record; v_at timestamptz; v_uid text;
begin
  select * into s from public.unit_stay_times_v1(p_property_id, p_now);
  if p_now >= s.nx - interval '60 minutes' and p_now < s.nx - interval '45 minutes' then v_at := s.nx - interval '60 minutes'; v_uid := s.next_uid;
  elsif p_now >= s.ci and p_now < s.ci + interval '15 minutes' then v_at := s.ci; v_uid := s.uid;
  else return null; end if;
  if (public.door_code_ready_v1(p_property_id, v_uid)).ready_at is not null then return null; end if;
  if exists (select 1 from public.staff_stay_marks m where m.property_id = p_property_id and m.kind = 'checked_in' and m.stay_key = public.s137_stay_key_v1(v_uid)) then return null; end if;
  -- the sensors saw this guest come in (a fresh report, and in at most 2 hours before the check-in time, so the guest before never counts)
  if exists (select 1 from public.unit_status u where u.property_id = p_property_id and u.at > p_now - interval '5 minutes' and u.status->>'mode' = 'guest'
               and (u.status->>'in_at') ~ '^[1-9][0-9]{0,11}$' and (u.status->>'in_at')::numeric >= extract(epoch from coalesce(case when v_uid = s.next_uid then s.nx end, s.ci)) - 7200) then return null; end if;
  return extract(epoch from v_at)::bigint;
end $$;
revoke all on function public.unit_ready_due_v1(uuid, timestamptz) from public, anon, authenticated, service_role;

create or replace function public.unit_ready_push_v1(p_now timestamptz default now()) returns integer
language plpgsql volatile security definer set search_path = '' as $$
declare v_secret text; r record; v_n integer := 0;
begin
  if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then return 0; end if;
  for r in select x.property_id, x.at from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at from public.unit_link l) x where x.at is not null loop
    execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
    if coalesce(v_secret, '') = '' then return v_n; end if;
    perform net.http_post(
      url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-staff-inbox',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
      body := jsonb_build_object('kind', 'unit_ready', 'property_id', r.property_id, 'at', r.at),
      timeout_milliseconds := 20000);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
revoke all on function public.unit_ready_push_v1(timestamptz) from public, anon, authenticated, service_role;

-- Where pg_cron is absent (a rehearsal copy) nothing is scheduled.
do $cron$ begin
  if to_regclass('cron.job') is null then raise notice 'pg_cron absent (rehearsal copy) - unit-ready-5m is not scheduled'; return; end if;
  if exists (select 1 from cron.job where jobname = 'unit-ready-5m') then perform cron.unschedule('unit-ready-5m'); end if;
  perform cron.schedule('unit-ready-5m', '*/5 * * * *', 'select public.unit_ready_push_v1()');
end $cron$;
