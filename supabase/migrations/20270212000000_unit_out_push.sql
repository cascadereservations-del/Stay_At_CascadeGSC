-- unit_out_push_20270212: when the report of the unit changes to "empty" (the guest has left), ask notify-staff-inbox for ONE push to the staff.
-- Rollback: supabase/rollbacks/20270212_unit_out_push.sql. Test: supabase/tests/database/unit_out_push.sql. No begin/commit: the apply runner wraps the file.
-- Release order: the function notify-staff-inbox with kind unit_out goes live first (before it, the post is answered bad_kind and no push is sent).
-- Quiet hours, the claim (one push per check-out) and the words are in the function. The trigger never fails or delays unit_sync_v1: net.http_post only queues.

do $g$ begin
  if to_regclass('public.unit_status') is null or to_regclass('public.unit_taps') is null then
    raise exception 'unit_out_push needs unit_status (20270210000000)' using errcode = '55000';
  end if;
end $g$;

create or replace function public.unit_out_push_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_secret text; v_since bigint;
begin
  if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then return null; end if;
  begin
    if coalesce(new.status->>'since', '') !~ '^[0-9]{1,12}$' then return null; end if;
    v_since := (new.status->>'since')::bigint; -- the check-out time, epoch seconds
    if to_timestamp(v_since) not between now() - interval '90 minutes' and now() + interval '5 minutes' then return null; end if;
    -- staff tapped "left": they know, no message
    if exists (select 1 from public.unit_taps t where t.property_id = new.property_id and t.kind = 'left' and t.undone_at is null and t.at > now() - interval '90 minutes') then return null; end if;
    execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
    if coalesce(v_secret, '') = '' then return null; end if;
    perform net.http_post(
      url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-staff-inbox',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
      body := jsonb_build_object('kind', 'unit_out', 'property_id', new.property_id, 'at', v_since),
      timeout_milliseconds := 20000);
  exception when others then
    raise warning 'unit_out_push_trg: could not queue the push (%)', sqlstate;
  end;
  return null;
end $$;
revoke all on function public.unit_out_push_trg() from public, anon, authenticated, service_role;

-- AFTER UPDATE only: the first report of a unit (insert) has no old mode, so it never sends. unit_sync_v1 upserts, so each later report is an update.
drop trigger if exists unit_out_push on public.unit_status;
create trigger unit_out_push after update on public.unit_status
  for each row when (new.status->>'mode' = 'empty' and old.status->>'mode' is distinct from 'empty')
  execute function public.unit_out_push_trg();
