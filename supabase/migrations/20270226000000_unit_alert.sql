-- unit_alert_20270226: the result check on the server (outcomes.py, each 5 minutes) can tell the owner's phone what did not work in the unit (tree row 17, Lloyd 29 Dec 2026).
--   NEW unit_alert_v1(p): same caller and same key as unit_sync_v1 (header x-unit-key). It checks the values and asks notify-staff-inbox for one push. It writes nothing.
-- p = {"at": epoch seconds, "code": "still_on", "things": ["tv"]}. The words, the hours, the age limit and the claim (one push for each code and time) are in the function.
-- Release order: notify-staff-inbox with kind unit_alert goes live first (before it, the post is answered bad_kind and no push is sent). The server sends last.
-- Rollback: supabase/rollbacks/20270226_unit_alert.sql. Test: supabase/tests/database/unit_alert.sql. No begin/commit: the apply runner wraps the file.

do $g$ begin
  if to_regprocedure('public.unit_sync_v1(jsonb)') is null or to_regclass('public.unit_link') is null then
    raise exception 'unit_alert needs unit_sync_v1 and unit_link' using errcode = '55000';
  end if;
end $g$;

create or replace function public.unit_alert_v1(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_pid uuid; v_secret text; v_things jsonb := p->'things';
        v_key text := nullif(current_setting('request.headers', true), '')::jsonb->>'x-unit-key';
begin
  if v_key is null or char_length(v_key) not between 40 and 200 then raise exception 'not_authorized' using errcode = '42501'; end if;
  select l.property_id into v_pid from public.unit_link l where l.key_sha256 = encode(sha256(convert_to(v_key, 'UTF8')), 'hex');
  if v_pid is null then raise exception 'not_authorized' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' or octet_length(p::text) > 1000
     or coalesce(p->>'at', '') !~ '^[1-9][0-9]{0,11}$' or coalesce(p->>'code', '') !~ '^[a-z_]{1,20}$' or jsonb_typeof(v_things) is distinct from 'array' then
    raise exception 'bad_alert' using errcode = '22023';
  end if;
  if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then return jsonb_build_object('ok', false, 'reason', 'not_set_up'); end if;
  execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
  if coalesce(v_secret, '') = '' then return jsonb_build_object('ok', false, 'reason', 'not_set_up'); end if;
  perform net.http_post(
    url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-staff-inbox',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
    body := jsonb_build_object('kind', 'unit_alert', 'property_id', v_pid, 'at', (p->>'at')::bigint, 'code', p->>'code', 'things', v_things),
    timeout_milliseconds := 20000);
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.unit_alert_v1(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.unit_alert_v1(jsonb) to anon; -- the server has the public API key and the secret key of the unit, as for unit_sync_v1
comment on function public.unit_alert_v1(jsonb) is 'unit_alert_20270226: the result check of the unit asks for one push. Needs the header x-unit-key.';
