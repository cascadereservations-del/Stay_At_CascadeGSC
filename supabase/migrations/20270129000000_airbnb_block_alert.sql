-- airbnb_block_alert (Dec 22, 2026). A phone alert to owners and admins when a confirmed direct stay is still not blocked on Airbnb.
-- Same rule as the Staff app's amber Today line (lib.js A_airbnbGaps, D-463 B), made server side so nobody has to open the app to see it:
--   a confirmed direct stay with check-out after Manila today and check-in within 90 days, booked at least 6 hours ago, whose open nights
--   (from today on) no Airbnb row (blocked or confirmed) covers, AND Airbnb's calendar has been read successfully since the stay was booked.
-- Once per stay and set of open nights: notify-airbnb-block claims 'airbnb_block:<uid>:<nights>' with staff_push_claim_v1, so a gap pushes once,
-- and a date change that leaves new open nights pushes again. Nothing here writes to calendar_events or to Airbnb.
--   airbnb_block_gaps_v1()   service role only: the open gaps, for notify-airbnb-block.
--   airbnb_block_push_v1()   hourly from pg_cron: asks notify-airbnb-block to run only when a gap exists. Guarded like supply_push_v1 (no pg_net,
--                            no vault secret = no call, never an error).

create or replace function public.airbnb_block_gaps_v1()
returns jsonb language sql stable security definer set search_path = '' as $$
  with p as (select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid as prop, (now() at time zone 'Asia/Manila')::date as today),
  sync as (select max(l.synced_at) as at from public.calendar_sync_log l, p where l.property_id = p.prop and l.source = 'airbnb' and l.status = 'ok'),
  stays as (
    select c.uid, c.checkin_date, c.checkout_date, c.created_at
      from public.calendar_events c, p, sync
     where c.property_id = p.prop and c.source = 'direct' and c.status = 'confirmed'
       and c.checkout_date > p.today and c.checkin_date <= p.today + 90
       and c.created_at <= now() - interval '6 hours'
       and sync.at is not null and sync.at > c.created_at),
  nights as (
    select s.uid, d::date as night
      from stays s, p, generate_series(greatest(s.checkin_date, p.today), s.checkout_date - 1, interval '1 day') d
     where not exists (select 1 from public.calendar_events a
                        where a.property_id = p.prop and a.source = 'airbnb' and a.status in ('blocked', 'confirmed')
                          and a.checkin_date <= d::date and d::date < a.checkout_date))
  select coalesce(jsonb_agg(jsonb_build_object('uid', g.uid, 'nights', g.nights, 'key', 'airbnb_block:' || g.uid || ':' || array_to_string(g.nights, ','))
                            order by g.nights[1]), '[]'::jsonb)
    from (select n.uid, array_agg(to_char(n.night, 'YYYY-MM-DD') order by n.night) as nights from nights n group by n.uid) g;
$$;
revoke all on function public.airbnb_block_gaps_v1() from public, anon, authenticated;
grant execute on function public.airbnb_block_gaps_v1() to service_role;
comment on function public.airbnb_block_gaps_v1() is 'Dec 22, 2026 (service role): confirmed direct stays still not blocked on Airbnb 6 hours after booking, with their open nights and a claim key. Read by notify-airbnb-block.';

create or replace function public.airbnb_block_push_v1()
returns boolean language plpgsql volatile security definer set search_path = '' as $$
declare v_secret text;
begin
  if jsonb_array_length(public.airbnb_block_gaps_v1()) = 0 then return false; end if;
  begin
    if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then return false; end if;
    execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
    if coalesce(v_secret, '') = '' then return false; end if;
    perform net.http_post(
      url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-airbnb-block',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
      body := '{}'::jsonb,
      timeout_milliseconds := 20000);
    return true;
  exception when others then
    raise warning 'airbnb_block_push_v1: could not queue the alert (%)', sqlstate;
    return false;
  end;
end $$;
revoke all on function public.airbnb_block_push_v1() from public, anon, authenticated, service_role;

-- Hourly at :20 (after calendar-sync's runs). Where pg_cron is absent (a rehearsal copy) nothing is scheduled.
do $cron$
begin
  if to_regclass('cron.job') is null then
    raise notice 'pg_cron absent (rehearsal copy) - airbnb-block-alert is not scheduled';
    return;
  end if;
  if exists (select 1 from cron.job where jobname = 'airbnb-block-alert') then perform cron.unschedule('airbnb-block-alert'); end if;
  perform cron.schedule('airbnb-block-alert', '20 * * * *', 'select public.airbnb_block_push_v1()');
end $cron$;
