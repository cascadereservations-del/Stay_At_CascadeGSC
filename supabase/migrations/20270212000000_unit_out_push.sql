-- unit_out_push_20270212: when Home Assistant reports a departure, a due check-out reminder or a long absence in the stay, ask notify-staff-inbox for one push to the staff.
-- Fields of unit_status.status: left (epoch seconds of the departure, 0 = none), left_early (boolean), check (epoch seconds the reminder became due, 0 = none),
-- away (epoch seconds since when the guest is out, reported after 3 hours, 0 = none).
-- Rollback: supabase/rollbacks/20270212_unit_out_push.sql. Test: supabase/tests/database/unit_out_push.sql. No begin/commit: the apply runner wraps the file.
-- Release order: the function notify-staff-inbox with kinds unit_out, unit_check and unit_away goes live first (before it, the post is answered bad_kind and no push is sent).
-- Quiet hours, the claim (one push per event) and the words are in the function. The trigger never fails or delays unit_sync_v1: net.http_post only queues.

do $g$ begin
  if to_regclass('public.unit_status') is null or to_regclass('public.unit_taps') is null then
    raise exception 'unit_out_push needs unit_status (20270210000000)' using errcode = '55000';
  end if;
end $g$;

create or replace function public.unit_out_push_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_secret text; r record; v_at timestamptz;
begin
  if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then return null; end if;
  -- one row for each field: how old a value may be, and which "left" tap of staff silences it
  for r in select * from (values ('left', 'unit_out', interval '12 hours'), ('check', 'unit_check', interval '1 hour'), ('away', 'unit_away', interval '24 hours')) x(key, kind, back) loop
    begin
      if new.status->r.key is not distinct from old.status->r.key or jsonb_typeof(new.status->r.key) is distinct from 'number'
         or (new.status->>r.key) !~ '^[1-9][0-9]{0,11}$' then continue; end if;
      -- only a later event is news: a value that goes back is a correction
      if jsonb_typeof(old.status->r.key) = 'number' and (new.status->>r.key)::numeric <= (old.status->>r.key)::numeric then continue; end if;
      v_at := to_timestamp((new.status->>r.key)::bigint);
      if v_at not between now() - r.back and now() + interval '5 minutes' then continue; end if;
      -- first report after the upgrade of Home Assistant: an old value is history, not news
      if not old.status ? r.key and v_at < now() - interval '10 minutes' then continue; end if;
      -- staff tapped "left": they know. A departure or an absence: a tap since that time. A reminder: a tap in the last 12 hours.
      if exists (select 1 from public.unit_taps t where t.property_id = new.property_id and t.kind = 'left' and t.undone_at is null
                    and t.at >= case r.key when 'check' then now() - interval '12 hours' else v_at end) then continue; end if;
      execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
      if coalesce(v_secret, '') = '' then return null; end if;
      perform net.http_post(
        url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-staff-inbox',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
        body := jsonb_build_object('kind', r.kind, 'property_id', new.property_id, 'at', (new.status->>r.key)::bigint)
          || case r.key when 'left' then jsonb_build_object('early', coalesce(new.status->'left_early' = 'true'::jsonb, false)) else '{}'::jsonb end,
        timeout_milliseconds := 20000);
    exception when others then
      raise warning 'unit_out_push_trg: could not queue % (%)', r.kind, sqlstate;
    end;
  end loop;
  return null;
end $$;
revoke all on function public.unit_out_push_trg() from public, anon, authenticated, service_role;

-- AFTER UPDATE only: the first report of a unit (insert) never sends. unit_sync_v1 upserts, so each later report is an update.
drop trigger if exists unit_out_push on public.unit_status;
create trigger unit_out_push after update on public.unit_status
  for each row when (new.status->'left' is distinct from old.status->'left' or new.status->'check' is distinct from old.status->'check'
    or new.status->'away' is distinct from old.status->'away')
  execute function public.unit_out_push_trg();
