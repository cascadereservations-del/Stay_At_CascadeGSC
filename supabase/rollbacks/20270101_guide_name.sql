-- Rollback of 20270101000000_guide_name.sql (guide sign-in by name, D-471). Run by hand, only on the owner's word.
-- Name sessions are ended first, then the three replaced functions go back to the V8 bodies (20261206000000_guide_v8_messages_analytics.sql lines 161, 307, 325),
-- then the new objects are dropped. Dates and codes keep working throughout (their sessions have via null).
-- The release is not seen by the date or code paths, so no data of theirs is touched.
begin;

-- 1. no name session survives (the columns are about to go; a session without them would look like a date session)
update public.guide_sessions set expires_at = now() where name_signin_id is not null and expires_at > now();
delete from public.guide_sessions where name_signin_id is not null;

-- 2. the V8 bodies of the three replaced functions
create or replace function public.guide_token_thread_v1(p_token text) returns uuid
language sql stable security definer set search_path = '' as $fn$
  select s.thread_id from public.guide_sessions s
   where p_token is not null and char_length(p_token) between 32 and 128
     and s.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
     and s.expires_at > now()
   limit 1;
$fn$;
revoke all on function public.guide_token_thread_v1(text) from public, anon, authenticated, service_role;

create or replace function public.guide_thread_v1(p_token text, p_since timestamptz default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare v_thread uuid := public.guide_token_thread_v1(p_token); v_t public.guide_threads%rowtype;
begin
  if v_thread is null then return jsonb_build_object('ok', false, 'reason', 'session'); end if;
  update public.guide_threads set guest_read_at = now() where id = v_thread returning * into v_t;
  return jsonb_build_object('ok', true, 'thread_id', v_t.id, 'status', v_t.status, 'staff_read_at', v_t.staff_read_at,
    'messages', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'from', m.sender, 'body', m.body,
        'at', m.created_at, 'client_msg_id', m.client_msg_id) order by m.created_at)
      from (select * from public.guide_messages
             where thread_id = v_thread and (p_since is null or created_at > p_since)
             order by created_at desc limit 200) m), '[]'::jsonb));
end;
$fn$;
revoke all on function public.guide_thread_v1(text, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.guide_thread_v1(text, timestamptz) to anon, authenticated;

create or replace function public.guide_send_v1(p_token text, p_body text, p_client_msg_id text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare v_thread uuid := public.guide_token_thread_v1(p_token); v_body text := btrim(coalesce(p_body, '')); v_id uuid; v_at timestamptz; v_recent int;
begin
  if v_thread is null then return jsonb_build_object('ok', false, 'reason', 'session'); end if;
  if char_length(v_body) not between 1 and 2000 then return jsonb_build_object('ok', false, 'reason', 'length'); end if;
  if p_client_msg_id is null or char_length(p_client_msg_id) not between 8 and 80 then
    return jsonb_build_object('ok', false, 'reason', 'client_msg_id'); end if;
  select id, created_at into v_id, v_at from public.guide_messages where thread_id = v_thread and client_msg_id = p_client_msg_id;
  if found then return jsonb_build_object('ok', true, 'id', v_id, 'at', v_at, 'already', true); end if;
  select count(*) into v_recent from public.guide_messages
   where thread_id = v_thread and sender = 'guest' and created_at > now() - interval '1 hour';
  if v_recent >= 30 then return jsonb_build_object('ok', false, 'reason', 'rate'); end if;
  -- and at most 200 guest messages per thread in any rolling 24 hours (30 an hour alone would allow 720 a day)
  select count(*) into v_recent from public.guide_messages
   where thread_id = v_thread and sender = 'guest' and created_at > now() - interval '24 hours';
  if v_recent >= 200 then return jsonb_build_object('ok', false, 'reason', 'rate'); end if;
  insert into public.guide_messages(thread_id, sender, body, client_msg_id)
  values (v_thread, 'guest', v_body, p_client_msg_id) returning id, created_at into v_id, v_at;
  update public.guide_threads set last_guest_at = v_at, status = 'open' where id = v_thread;
  return jsonb_build_object('ok', true, 'id', v_id, 'at', v_at);
end;
$fn$;
revoke all on function public.guide_send_v1(text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.guide_send_v1(text, text, text) to anon, authenticated;

-- 3. the new objects
drop trigger if exists guide_name_signins_push on public.guide_name_signins;
drop function if exists public.guide_name_signins_push_trg();
drop function if exists public.staff_guide_name_mode_v1(text);
drop function if exists public.staff_guide_name_decide_v1(uuid, text, uuid);
drop function if exists public.staff_guide_names_v1(uuid);
drop function if exists public.guide_name_check_v1(text,boolean);
drop function if exists public.guide_name_v1(text, text);
drop function if exists public.guide_name_classify_v1(text);
drop function if exists public.guide_name_mint_v1(uuid, uuid, date, date, text, text, text);
drop function if exists public.guide_name_people_v1();
drop function if exists public.guide_name_devices_v1(uuid, text, uuid);
drop function if exists public.guide_name_keys_v1(jsonb);
drop function if exists public.guide_name_chain_v1(uuid);
drop function if exists public.guide_name_rate_v1(text, text);
drop function if exists public.guide_name_filler_v1(text[]);
drop function if exists public.guide_name_fold_v1(text);
drop function if exists public.guide_name_mode_v1();
drop function if exists public.guide_name_edit1_v1(text, text);
drop function if exists public.guide_name_sound_v1(text);
drop function if exists public.guide_name_words_v1(text);
alter table public.guide_sessions drop constraint if exists guide_sessions_via_chk;
drop index if exists public.guide_sessions_name_signin_idx;
alter table public.guide_sessions drop column if exists name_signin_id, drop column if exists via;
drop table if exists public.guide_name_signins;
drop policy if exists app_settings_guide_name_mode_closed_anon on public.app_settings;
drop policy if exists app_settings_guide_name_mode_closed_sel on public.app_settings;
drop policy if exists app_settings_guide_name_mode_closed_ins on public.app_settings;
drop policy if exists app_settings_guide_name_mode_closed_upd on public.app_settings;
drop policy if exists app_settings_guide_name_mode_closed_del on public.app_settings;
delete from public.app_settings where key = 'guide_name_mode';
delete from public.guide_auth_attempts where left(client, 4) in ('gna:', 'gnd:', 'gnc:');

commit;
