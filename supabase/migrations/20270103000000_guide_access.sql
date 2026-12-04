-- 20270103000000_guide_access.sql
-- Guest guide access (owner 2026-12-04, every option A, D-473; plan D:/Claude/Projects/Cascade/docs/guide-access-20261204/plan.md section 1 (outside this repo), rules improved-prompt.md in the same folder).
-- NOT APPLIED. Release id guide_access_20270103, phase expand, contract supabase/releases/guide_access_20270103.release.json,
-- rollback supabase/rollbacks/20270103_guide_access.sql, pgTAP supabase/tests/database/guide_access.sql.
-- No begin/commit here (the apply runner wraps the file with the ledger row). Expand phase: no row or object is removed anywhere in this file, function bodies included;
-- retention is done by UPDATE (scrub) plus the existing guide_sweep_v1 (it deletes guide_auth_attempts rows older than 2/30/95 days; guide_device_scrub_v1 calls it the way guide_name_v1 does). The status and via check lists of 20270101 stay as they are.
--
-- WHAT IT ADDS
--   cols   guide_name_signins.grant_until, grant_n, granted_by, granted_at     a staff-given pass is a pending row with grant_until in the future (no new status)
--   table  guide_devices                one table for guest keys and staff keys (RLS on, no policy, no grant to any client role)
--   key    app_settings guide_access    {"pass24":false,"staff_dev":false,"guest_dev":false}   all three OFF at apply; closed to anon and signed-in roles by five restrictive policies
--   guest  guide_device_enrol_v1(token), guide_device_open_v1(key), guide_device_forget_v1(key)                                   anon + authenticated
--   staff phone (anon side)  guide_staff_device_request_v1(staff token, name), guide_staff_device_v1(key)                         anon + authenticated
--   staff  staff_guide_devices_v1, staff_guide_device_decide_v1, staff_guide_access_flag_v1                                       authenticated, owner or admin (manage_guest_inbox)
--   REPLACED (same signatures, md5 guards in section 1): guide_name_check_v1, staff_guide_names_v1, staff_guide_name_decide_v1, guide_name_classify_v1 (sources: 20270101000000_guide_name.sql), guide_secrets_v1 (source: 20261207000000_guide_v9_secrets.sql)
--   OWNER RULE 2026-12-04: names and reservations are only looked at within the current date (check-out on or after Manila today minus 7 days, and every future date): guide_name_classify_v1 and guide_device_open_v1 use 7 days (20270101 used 14).
--   internal (postgres only): guide_access_on_v1, guide_staff_pin_fp_v1, guide_name_window_v1, guide_name_reach_v1, guide_device_end_v1, guide_device_scrub_v1, guide_addr_limited_v1
--   SWITCHES OFF = 20270101: the Earlier names list, approve on an ended or past-window row and the 30-name list all sit behind pass24; with all three switches off staff_guide_names_v1 and
--   staff_guide_name_decide_v1 reach the same rows and give the same answers as the 20270101 bodies (plus the new empty fields).
--   NOT touched: guide_name_v1, guide_name_mint_v1, guide_token_thread_v1, guide_thread_v1, guide_send_v1, guide_session_v1, guide_code_v1, guide_staff_session_v1, the push trigger.
--
-- RULES THIS FILE FOLLOWS
--   * A key is 32 random bytes made here (gen_random_bytes); only its sha256 is stored. A wrong, unknown, removed, expired or malformed key, and a switch that is off, answer exactly like no key.
--   * No anon answer names a guest, a booking or a reason. An opened stay carries the same stay keys guide_name_v1 gives (first name, dates, times, nights) and nothing else.
--   * Strong key = a stay opened by Approve (via approved) whose booking has a guest record: it opens only a new stay of that guest record that is open now. Soft key = everything else
--     (a name match, a code or date sign-in, a booking with no guest record). A soft key never stores what was typed (a first name could open another guest's stay months later, spec 3.5):
--     it stores the guest record of the matched stay when there is one (then it opens only stays of that guest record, but still obeys the name mode and counts as soft), else the cleaned FULL
--     booking name of the stay (guide_name_classify_v1 then needs every word to fit one booking name) and runs under the guess limit, as if the name were typed again.
--     guide_sessions holds no column that tells a code sign-in from a date sign-in (via is null for both), so both are soft.
--   * A key open obeys guide_name_mode_v1 (off: every key answers guest; approve_all: soft keys answer guest) and the live address + name block, as guide_name_v1 does.
--   * One key per stay token (guide_devices.session_hash is unique), at most 6 live keys per stay, 12 live staff keys, 5 open staff requests, 10 live passes, a pass 2 times per name.
--   * Keys opened stays go through guide_name_signins and guide_name_mint_v1, so cancel, move, Block, expiry and the 6-phones and 20-sessions caps apply with no new rule.

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $$
begin
  if to_regclass('public.guide_devices') is not null then
    raise exception 'guide_access: already applied (public.guide_devices exists)' using errcode = '55000'; end if;
  if to_regclass('public.guide_name_signins') is null or to_regclass('public.guide_sessions') is null or to_regclass('public.guide_threads') is null
     or to_regclass('public.guide_auth_attempts') is null or to_regclass('public.guide_staff_sessions') is null or to_regclass('public.calendar_events') is null
     or to_regclass('public.airbnb_reservations') is null or to_regclass('public.booking_inquiries') is null or to_regclass('public.guests') is null
     or to_regclass('public.app_settings') is null or to_regclass('public.admin_audit_log') is null then
    raise exception 'guide_access: a table this release reads is missing (guide name 20270101 and guide v9 applied?)' using errcode = '55000'; end if;
  if to_regprocedure('public.guide_name_classify_v1(text)') is null or to_regprocedure('public.guide_name_chain_v1(uuid)') is null
     or to_regprocedure('public.guide_name_mint_v1(uuid,uuid,date,date,text,text,text)') is null or to_regprocedure('public.guide_name_devices_v1(uuid,text,uuid)') is null
     or to_regprocedure('public.guide_name_words_v1(text)') is null or to_regprocedure('public.guide_name_filler_v1(text[])') is null
     or to_regprocedure('public.guide_name_keys_v1(jsonb)') is null or to_regprocedure('public.guide_token_thread_v1(text)') is null
     or to_regprocedure('public.guide_client_addr_v1()') is null or to_regprocedure('public.current_staff_authorized(text,uuid)') is null
     or to_regprocedure('public.stay_uid_inquiry_v1(text)') is null or to_regprocedure('extensions.gen_random_bytes(integer)') is null
     or to_regprocedure('extensions.digest(text,text)') is null then
    raise exception 'guide_access: a function this release calls is missing' using errcode = '55000'; end if;
end $$;

-- 1. md5 guards on the five bodies this file replaces: md5 of the text between the dollar quotes with CR removed (the way 20270101000000_guide_name.sql section 1 works).
--    guide_name_check_v1 / staff_guide_names_v1 / staff_guide_name_decide_v1: 20270101000000_guide_name.sql lines 743-899, 906-969, 977-1059 (no later migration replaces them).
--    guide_name_classify_v1: 20270101000000_guide_name.sql lines 352-422 (no later migration replaces it).
--    guide_secrets_v1: 20261207000000_guide_v9_secrets.sql lines 98-121 (no later migration replaces it).
do $$
declare v_c text; v_n text; v_d text; v_s text; v_k text;
begin
  select md5(replace(p.prosrc, E'\r', '')) into v_c from pg_proc p where p.oid = to_regprocedure('public.guide_name_check_v1(text,boolean)');
  if v_c is distinct from '70d85736fff93035e7e55f6098927034' then
    raise exception 'guide_access: public.guide_name_check_v1 is not the body this release was cut from (md5 %)', v_c using errcode = '55000'; end if;
  select md5(replace(p.prosrc, E'\r', '')) into v_n from pg_proc p where p.oid = to_regprocedure('public.staff_guide_names_v1(uuid)');
  if v_n is distinct from '084aeeee604bd1097659bad80a242202' then
    raise exception 'guide_access: public.staff_guide_names_v1 is not the body this release was cut from (md5 %)', v_n using errcode = '55000'; end if;
  select md5(replace(p.prosrc, E'\r', '')) into v_d from pg_proc p where p.oid = to_regprocedure('public.staff_guide_name_decide_v1(uuid,text,uuid)');
  if v_d is distinct from '0561cdd15db0c8c283d6f1892aa751ff' then
    raise exception 'guide_access: public.staff_guide_name_decide_v1 is not the body this release was cut from (md5 %)', v_d using errcode = '55000'; end if;
  select md5(replace(p.prosrc, E'\r', '')) into v_k from pg_proc p where p.oid = to_regprocedure('public.guide_name_classify_v1(text)');
  if v_k is distinct from 'ed284e5c9d6a80dc2936e2e13a7fb389' then
    raise exception 'guide_access: public.guide_name_classify_v1 is not the body this release was cut from (md5 %)', v_k using errcode = '55000'; end if;
  select md5(replace(p.prosrc, E'\r', '')) into v_s from pg_proc p where p.oid = to_regprocedure('public.guide_secrets_v1(text)');
  if v_s is distinct from '01aa27865586bbdc3fd6918269448586' then
    raise exception 'guide_access: public.guide_secrets_v1 is not the body this release was cut from (md5 %)', v_s using errcode = '55000'; end if;
end $$;

-- 2. columns, table, setting --------------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.guide_name_signins
  add column grant_until timestamptz,
  add column grant_n int not null default 0 check (grant_n between 0 and 2),
  add column granted_by uuid,
  add column granted_at timestamptz;
create index guide_name_signins_grant_idx on public.guide_name_signins(grant_until) where grant_until is not null;

create table public.guide_devices (
  id                uuid primary key default gen_random_uuid(),
  property_id       uuid not null,
  kind              text not null check (kind in ('guest', 'staff')),
  key_hash          text not null unique check (key_hash ~ '^[a-f0-9]{64}$'),      -- sha256 of the server-made 32-byte key (a scrubbed row holds a random dead value)
  status            text not null check (status in ('requested', 'active', 'removed')),
  proof             text check (proof in ('strong', 'soft')),                       -- guest keys only
  guest_id          uuid,                                                           -- strong: the guest record of the stay
  name_key          text check (name_key is null or char_length(name_key) <= 40),   -- soft: cleaned booking or typed name
  label             text check (label is null or char_length(label) <= 60),         -- staff: the picked name
  pin_fp            text check (pin_fp is null or pin_fp ~ '^[a-f0-9]{32}$'),       -- staff: md5 of the staff code setting at request (a changed code kills the key)
  signin_id         uuid,                                                           -- guest: the sign-in row of the stay token the key was enrolled from (Block reaches the key through it)
  open_signin_id    uuid,                                                           -- guest: the row the last key open minted its sessions on
  session_hash      text unique,                                                    -- guest: the stay token hash enrolled from; staff: the staff session hash that asked (one key per token)
  staff_session_hash text,                                                          -- staff: the staff session minted by the last open (Remove ends it)
  last_event_id     uuid,
  last_checkout     date,
  created_at        timestamptz not null default now(),
  last_used_at      timestamptz,
  decided_at        timestamptz,
  decided_by        uuid,
  expires_at        timestamptz not null,                                           -- guest: last check-out + 12 months; staff: last use + 90 days (a request: 7 days)
  scrubbed_at       timestamptz,
  constraint guide_devices_kind_chk check ((kind = 'guest' and proof is not null and status in ('active', 'removed')) or (kind = 'staff' and proof is null))
);
create index guide_devices_stay_idx on public.guide_devices(last_event_id) where kind = 'guest' and status = 'active';
create index guide_devices_signin_idx on public.guide_devices(signin_id) where signin_id is not null;
create index guide_devices_open_signin_idx on public.guide_devices(open_signin_id) where open_signin_id is not null;
create index guide_devices_expiry_idx on public.guide_devices(expires_at) where scrubbed_at is null;
alter table public.guide_devices enable row level security;
revoke all on public.guide_devices from public, anon, authenticated, service_role;
-- no policies and no grants: only the SECURITY DEFINER functions below (they run as the owner) touch this table.

insert into public.app_settings(key, value) values ('guide_access', '{"pass24": false, "staff_dev": false, "guest_dev": false}'::jsonb) on conflict (key) do nothing;

-- guide_access is read and written only by the server: restrictive policies close the key to anon and to every signed-in role (pattern of guide_name_mode, 20270101000000 section 2).
-- New policy names, so none has to be removed first. The switch changes only through staff_guide_access_flag_v1, which writes an audit row.
create policy app_settings_guide_access_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'guide_access');
create policy app_settings_guide_access_closed_sel on public.app_settings as restrictive for select to authenticated using (key <> 'guide_access');
create policy app_settings_guide_access_closed_ins on public.app_settings as restrictive for insert to authenticated with check (key <> 'guide_access');
create policy app_settings_guide_access_closed_upd on public.app_settings as restrictive for update to authenticated using (key <> 'guide_access') with check (key <> 'guide_access');
create policy app_settings_guide_access_closed_del on public.app_settings as restrictive for delete to authenticated using (key <> 'guide_access');

-- 3. internal helpers (postgres only) -------------------------------------------------------------------------------------------------------------------------------------------

-- one switch: pass24 | staff_dev | guest_dev. An unknown flag, a missing row, a row that is not an object and a value that is not the JSON true are all false.
create function public.guide_access_on_v1(p_flag text) returns boolean
language sql stable set search_path = '' as $fn$
  select p_flag in ('pass24', 'staff_dev', 'guest_dev')
         and coalesce((select (a.value -> p_flag) = 'true'::jsonb from public.app_settings a where a.key = 'guide_access'), false);
$fn$;

-- md5 of the staff code setting (a fingerprint, never the hash itself), as guide_staff_sessions.pin_fp
create function public.guide_staff_pin_fp_v1() returns text
language sql stable set search_path = '' as $fn$
  select md5(coalesce((select a.value #>> '{}' from public.app_settings a where a.key = 'admin_pin_hash'), ''));
$fn$;

-- when a name row stops opening: 24 hours after it was first seen, or the end of a staff-given pass when that is later and the pass switch is on
create function public.guide_name_window_v1(p_first timestamptz, p_grant timestamptz) returns timestamptz
language sql stable set search_path = '' as $fn$
  select case when p_grant is not null and public.guide_access_on_v1('pass24') then greatest(p_grant, p_first + interval '24 hours') else p_first + interval '24 hours' end;
$fn$;

-- is the row on the Staff list: pending and inside its window (live), or - only while pass24 is on - closed for under 7 days (pending past its window, or ended), typed from an address or a device
-- (a row a key open made has neither and is never a typed name) and not a row that ever matched or was decided. With pass24 off this is the 20270101 list: live pending rows only.
create function public.guide_name_reach_v1(s public.guide_name_signins) returns boolean
language sql stable set search_path = '' as $fn$
  select (s.status = 'pending' and public.guide_name_window_v1(s.first_seen_at, s.grant_until) > now())
      or (public.guide_access_on_v1('pass24')
          and s.status in ('pending', 'ended')
          and public.guide_name_window_v1(s.first_seen_at, s.grant_until) <= now()
          and public.guide_name_window_v1(s.first_seen_at, s.grant_until) > now() - interval '7 days'
          and s.scrubbed_at is null and s.name_key is not null and s.decided_at is null
          and (s.addr_key is not null or s.device_hash is not null)
          and not exists (select 1 from public.guide_sessions g where g.name_signin_id = s.id));
$fn$;

-- ends one key: its sessions stop, the key hash becomes a random dead value, the name fields are cleared (the shell row stays; session_hash stays so the same token cannot enrol again)
create function public.guide_device_end_v1(p_id uuid) returns void
language plpgsql volatile set search_path = '' as $fn$
declare d public.guide_devices%rowtype;
begin
  select * into d from public.guide_devices where id = p_id for update;
  if not found or d.scrubbed_at is not null then return; end if;
  if d.kind = 'guest' then
    -- the enrol token, every session of the row it was enrolled from and of the row the last open minted on stop; a matched or approved row of either ends (a pending, blocked or passed row is left as it is)
    update public.guide_sessions set expires_at = now()
     where expires_at > now() and (token_hash = d.session_hash
        or (d.signin_id is not null and name_signin_id = d.signin_id) or (d.open_signin_id is not null and name_signin_id = d.open_signin_id));
    update public.guide_name_signins set status = 'ended'
     where id in (d.signin_id, d.open_signin_id) and status in ('matched', 'approved');
  elsif d.staff_session_hash is not null then
    update public.guide_staff_sessions set expires_at = now() where token_hash = d.staff_session_hash and expires_at > now();
  end if;
  update public.guide_devices
     set status = 'removed', key_hash = encode(extensions.digest(encode(extensions.gen_random_bytes(32), 'hex'), 'sha256'), 'hex'),
         name_key = null, guest_id = null, label = null, staff_session_hash = null, scrubbed_at = now()
   where id = p_id;
end;
$fn$;

-- retention by UPDATE, 200 rows a call: a key past expires_at, and a staff key whose staff code changed, loses its hash and name fields
create function public.guide_device_scrub_v1() returns void
language plpgsql volatile set search_path = '' as $fn$
begin
  update public.guide_devices
     set status = 'removed', key_hash = encode(extensions.digest(encode(extensions.gen_random_bytes(32), 'hex'), 'sha256'), 'hex'),
         name_key = null, guest_id = null, label = null, staff_session_hash = null, scrubbed_at = now()
   where id in (select x.id from public.guide_devices x
                 where x.scrubbed_at is null and (x.expires_at <= now() or (x.kind = 'staff' and x.pin_fp is distinct from public.guide_staff_pin_fp_v1()))
                 order by x.expires_at limit 200 for update skip locked);
  -- the gnc and gna keys the new functions write are trimmed by the existing sweep, only when a row older than 3 days exists (as guide_name_v1 does)
  if exists (select 1 from public.guide_auth_attempts where left(client, 3) in ('gna', 'gnd', 'gnc') and at < now() - interval '3 days') then
    begin
      perform public.guide_sweep_v1();
    exception when others then null;
    end;
  end if;
end;
$fn$;

-- is this address over the 30 calls in 15 minutes that guide_name_v1 and the key opens share? Count only: no row is written, the answer never depends on a key.
create function public.guide_addr_limited_v1() returns boolean
language sql stable set search_path = '' as $fn$
  select (select count(*) from public.guide_auth_attempts a
           where a.client = 'gnc:' || md5(coalesce('ip:' || public.guide_client_addr_v1(), 'anon')) and a.at > now() - interval '15 minutes') >= 30;
$fn$;

revoke all on function public.guide_access_on_v1(text), public.guide_staff_pin_fp_v1(), public.guide_name_window_v1(timestamptz, timestamptz),
  public.guide_name_reach_v1(public.guide_name_signins), public.guide_device_end_v1(uuid), public.guide_device_scrub_v1(), public.guide_addr_limited_v1()
  from public, anon, authenticated, service_role;

-- 4. guest keys -------------------------------------------------------------------------------------------------------------------------------------------------------------------

-- guide_device_enrol_v1(token): a live stay token makes ONE key, once. {ok:true,dev} the first time, {ok:true} every other time and for anything wrong (switch off, unknown or dead token,
-- a token that already enrolled, 6 keys on the stay, no usable name). The key is shown here once and never again; the server keeps only its sha256.
create function public.guide_device_enrol_v1(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_none constant jsonb := '{"ok": true}'::jsonb;
  v_hash text; s public.guide_sessions%rowtype; v_ce uuid; v_chain jsonb; v_head uuid; v_end date; v_gid uuid; v_names text[]; w text; v_n int;
  v_proof text := 'soft'; v_nk text; v_key text;
begin
  if not public.guide_access_on_v1('guest_dev') then return v_none; end if;
  if p_token is null or char_length(p_token) not between 32 and 128 then return v_none; end if;
  if public.guide_addr_limited_v1() then return v_none; end if;                           -- the address limit, count only, before any lookup
  v_hash := encode(extensions.digest(p_token, 'sha256'), 'hex');
  if public.guide_token_thread_v1(p_token) is null then return v_none; end if;           -- unknown, expired, cancelled, blocked: no key
  select * into s from public.guide_sessions where token_hash = v_hash;
  if not found then return v_none; end if;
  select t.calendar_event_id into v_ce from public.guide_threads t where t.id = s.thread_id;
  v_chain := case when v_ce is null then null else public.guide_name_chain_v1(v_ce) end;
  if v_chain is null then return v_none; end if;
  v_head := (v_chain->>'head_id')::uuid; v_end := (v_chain->>'end_checkout')::date;
  perform pg_advisory_xact_lock(hashtext('guide_device_stay:' || v_head::text));
  if exists (select 1 from public.guide_devices d where d.session_hash = v_hash) then return v_none; end if;     -- one key per stay token
  select count(*) into v_n from public.guide_devices d where d.kind = 'guest' and d.status = 'active' and d.last_event_id = v_head;
  if v_n >= 6 then return v_none; end if;                                                                       -- 6 keys per stay
  select coalesce(ar.guest_id, bi.guest_id), array[ce.guest_name, ar.guest_name, bi.guest_name, g.name] into v_gid, v_names
    from public.calendar_events ce
    left join public.airbnb_reservations ar on ar.id = ce.linked_reservation_id
    left join public.booking_inquiries bi on bi.id = public.stay_uid_inquiry_v1(ce.uid)
    left join public.guests g on g.id = coalesce(ar.guest_id, bi.guest_id)
   where ce.id = v_head;
  if s.via = 'approved' and v_gid is not null then
    v_proof := 'strong';
  elsif v_gid is null then
    -- soft with no guest record: the cleaned FULL name on the booking of the stay, never what was typed (a typed first name would open any later guest of that first name, spec 3.5)
    foreach w in array coalesce(v_names, '{}') loop
      if w is not null and cardinality(public.guide_name_words_v1(w)) > 0 and not public.guide_name_filler_v1(public.guide_name_words_v1(w)) then
        v_nk := left(array_to_string(public.guide_name_words_v1(w), ' '), 40); exit; end if;
    end loop;
    if v_nk is null or char_length(replace(v_nk, ' ', '')) < 2 then return v_none; end if;                        -- nothing to match on later: no key
  end if;
  -- (soft with a guest record keeps only that record: it opens only stays of that guest and obeys the name mode as a soft key, so approve_all answers guest; the guess limit applies to name keys only, a guest-record key has no name to guess)
  v_key := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.guide_devices(property_id, kind, key_hash, status, proof, guest_id, name_key, signin_id, session_hash, last_event_id, last_checkout, last_used_at, expires_at)
  values (v_prop, 'guest', encode(extensions.digest(v_key, 'sha256'), 'hex'), 'active', v_proof,
          v_gid, case when v_gid is null then v_nk end,
          s.name_signin_id, v_hash, v_head, v_end, now(), ((v_end::timestamp + interval '12 months') at time zone 'Asia/Manila'));
  return jsonb_build_object('ok', true, 'dev', v_key);
exception when unique_violation or lock_not_available or deadlock_detected then
  return v_none;
end;
$fn$;
revoke all on function public.guide_device_enrol_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.guide_device_enrol_v1(text) to anon, authenticated;

-- guide_device_open_v1(key): the phone shows its key when the guide opens with no live stay.
-- {ok:true,state:'active',token,pass,first_name,checkin_date,checkout_date,checkin_time,checkout_time,nights} | {ok:true,state:'guest'} (also: wrong, unknown, removed or expired key, switch off, no stay open now,
-- two stays open, a limit) | {ok:false,outcome:'slow_down'} (30 calls in 15 minutes for the address, shared with guide_name_v1, or a lock wait).
-- Strong key: exactly one confirmed chain open now (check-in minus 3 to check-out plus 1) whose booking carries the key's guest record. Soft key: guide_name_classify_v1 on the key's name finds exactly one
-- clear match open now, and the address is under 3 other names missed in 24 hours (the same tripwire as a typed name). The stay then gets a sign-in row (approved for strong, matched for soft, level clear)
-- and a session through guide_name_mint_v1, so cancel, move, Block and expiry work as for a name.
create function public.guide_device_open_v1(p_dev text) returns jsonb
language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_guest constant jsonb := '{"ok": true, "state": "guest"}'::jsonb;
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_pass text := encode(extensions.gen_random_bytes(32), 'hex');
  v_addr text; v_n int; d public.guide_devices%rowtype; r public.guide_name_signins%rowtype; c record;
  v_chain jsonb; v_chains jsonb := '[]'::jsonb; v_heads uuid[] := '{}'; v_head uuid; v_ci date; v_co date; v_cls jsonb; v_am int := 0; v_row uuid; v_token text; v_via text; v_mode text; v_new boolean := false;
begin
  if not public.guide_access_on_v1('guest_dev') then return v_guest; end if;
  if p_dev is null or p_dev !~ '^[a-f0-9]{64}$' then return v_guest; end if;
  v_addr := md5(coalesce('ip:' || public.guide_client_addr_v1(), 'anon'));
  perform pg_advisory_xact_lock(hashtext('guide_name:' || v_addr));
  -- the limit is a property of the caller's address and runs before the key is looked at, so it never depends on the key
  select count(*) into v_n from public.guide_auth_attempts where client = 'gnc:' || v_addr and at > now() - interval '15 minutes';
  if v_n >= 30 then return jsonb_build_object('ok', false, 'outcome', 'slow_down'); end if;
  insert into public.guide_auth_attempts(client, tried_date, ok) values ('gnc:' || v_addr, null, false);
  if exists (select 1 from public.guide_devices x where x.scrubbed_at is null and x.expires_at <= now()) then
    perform public.guide_device_scrub_v1(); end if;
  -- the name mode governs a key as it governs a name (20270101): off = nothing opens by itself, approve_all = a soft key waits like a name (a strong key was decided by staff and opens)
  v_mode := public.guide_name_mode_v1();
  if v_mode = 'off' then return v_guest; end if;
  select * into d from public.guide_devices
   where key_hash = encode(extensions.digest(p_dev, 'sha256'), 'hex') and kind = 'guest' and status = 'active' and scrubbed_at is null and expires_at > now() for update;
  if not found then return v_guest; end if;
  if v_mode = 'approve_all' and d.proof = 'soft' then return v_guest; end if;
  -- a live block for this address and this name (guide_name_v1 step 2): the key does not get round it
  if d.name_key is not null and exists (select 1 from public.guide_name_signins b
       where b.status = 'blocked' and b.block_until > now() and b.addr_key = v_addr and b.name_key = d.name_key) then return v_guest; end if;
  if d.guest_id is not null then
    -- a guest record (strong, or soft with the record of the stay it was enrolled from): only stays of that guest record
    for c in
      select ce.id
        from public.calendar_events ce
        left join public.airbnb_reservations ar on ar.id = ce.linked_reservation_id
        left join public.booking_inquiries bi on bi.id = public.stay_uid_inquiry_v1(ce.uid)
       where ce.property_id = v_prop and ce.status = 'confirmed' and ce.checkout_date >= v_today - 7 and ce.checkin_date <= v_today + 3
         and coalesce(ar.guest_id, bi.guest_id) = d.guest_id
    loop
      v_chain := public.guide_name_chain_v1(c.id);
      if v_chain is null then continue; end if;
      v_head := (v_chain->>'head_id')::uuid;
      if v_today >= (v_chain->>'head_checkin')::date - 3 and v_today <= (v_chain->>'end_checkout')::date + 1 and v_head <> all (v_heads) then
        v_heads := v_heads || v_head; v_chains := v_chains || v_chain; end if;
    end loop;
  else
    -- a name key: the same guess limit as a typed name
    select count(distinct split_part(a.client, ':', 3)) into v_am from public.guide_auth_attempts a
     where a.client like 'gna:' || v_addr || ':%:m' and a.at > now() - interval '24 hours';
    if v_am >= 3 then return v_guest; end if;
    v_cls := public.guide_name_classify_v1(d.name_key);
    v_chains := coalesce(v_cls->'open', '[]'::jsonb);
  end if;
  if jsonb_typeof(v_chains) is distinct from 'array' or jsonb_array_length(v_chains) <> 1 then return v_guest; end if;      -- none, or two open stays: the name page
  v_chain := v_chains->0;
  v_head := (v_chain->>'head_id')::uuid; v_ci := (v_chain->>'head_checkin')::date; v_co := (v_chain->>'end_checkout')::date;
  perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || v_head::text));
  if public.guide_name_devices_v1(v_head, null, d.open_signin_id) >= 6 then return v_guest; end if;                           -- 6 phones per stay, as for a name
  v_via := case when d.proof = 'strong' then 'approved' else 'name' end;
  select * into r from public.guide_name_signins
   where id = d.open_signin_id and status in ('matched', 'approved') and calendar_event_id = v_head and stay_checkin = v_ci for update;
  if found then
    select count(*) into v_n from public.guide_sessions s where s.name_signin_id = r.id and s.created_at > now() - interval '1 day';
    if v_n >= 6 then return v_guest; end if;                                                                                    -- 6 tokens a day per row, as for a name
    v_row := r.id;
    update public.guide_name_signins set pass_hash = encode(extensions.digest(v_pass, 'sha256'), 'hex'), stay_checkout = v_co, last_seen_at = now() where id = v_row;
  else
    v_new := true;
    insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, calendar_event_id, stay_checkin, stay_checkout, pass_hash, device_hash, addr_key, last_seen_at, decided_at)
    values (v_prop, case when d.proof = 'strong' then 'approved' else 'matched' end, 'clear', null, case when d.proof = 'soft' then d.name_key end, v_head, v_ci, v_co,
            encode(extensions.digest(v_pass, 'sha256'), 'hex'), null, null, now(), case when d.proof = 'strong' then now() end)
    returning id into v_row;
  end if;
  v_token := public.guide_name_mint_v1(v_row, v_head, v_ci, v_co, v_chain->>'first_name', v_chain->>'head_raw', v_via);
  if v_token is null then
    -- the stay holds 20 sessions today: guest, nothing minted. Only a row this call made is ended (and it never reaches the Staff list: it has no address or device); a reused row keeps its sessions.
    if v_new then update public.guide_name_signins set status = 'ended' where id = v_row; end if;
    return v_guest;
  end if;
  update public.guide_devices
     set open_signin_id = v_row, last_event_id = v_head, last_checkout = v_co, last_used_at = now(),
         expires_at = greatest(expires_at, (v_co::timestamp + interval '12 months') at time zone 'Asia/Manila')
   where id = d.id;
  return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token, 'pass', v_pass) || public.guide_name_keys_v1(v_chain);
exception when lock_not_available or deadlock_detected then
  return jsonb_build_object('ok', false, 'outcome', 'slow_down');
end;
$fn$;
revoke all on function public.guide_device_open_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.guide_device_open_v1(text) to anon, authenticated;

-- guide_device_forget_v1(key): Sign out of the guide. {ok:true} always (a wrong key too). A live key is removed and its sessions end.
create function public.guide_device_forget_v1(p_dev text) returns jsonb
language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare v_ok constant jsonb := '{"ok": true}'::jsonb; v_id uuid;
begin
  if p_dev is null or p_dev !~ '^[a-f0-9]{64}$' then return v_ok; end if;
  if public.guide_addr_limited_v1() then return v_ok; end if;                              -- the address limit, count only, before any lookup
  select d.id into v_id from public.guide_devices d
   where d.key_hash = encode(extensions.digest(p_dev, 'sha256'), 'hex') and d.status in ('active', 'requested') and d.scrubbed_at is null;
  if v_id is not null then perform public.guide_device_end_v1(v_id); end if;
  return v_ok;
exception when lock_not_available or deadlock_detected then
  return v_ok;
end;
$fn$;
revoke all on function public.guide_device_forget_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.guide_device_forget_v1(text) to anon, authenticated;

-- 5. staff phones (the guide side) ------------------------------------------------------------------------------------------------------------------------------------------------

-- guide_staff_device_request_v1(staff token, picked name): a live staff session asks for its phone to be remembered. {ok:true,dev} and a requested row, or {ok:true} (switch off, dead token,
-- already asked from this session, 5 open requests, no usable name). The row opens nothing until an owner or admin approves it.
create function public.guide_staff_device_request_v1(p_token text, p_name text) returns jsonb
language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_none constant jsonb := '{"ok": true}'::jsonb;
  v_hash text; v_fp text; v_name text; v_n int; v_key text;
begin
  if not public.guide_access_on_v1('staff_dev') then return v_none; end if;
  if p_token is null or char_length(p_token) not between 32 and 128 then return v_none; end if;
  if public.guide_addr_limited_v1() then return v_none; end if;                            -- the address limit, count only, before any lookup
  v_hash := encode(extensions.digest(p_token, 'sha256'), 'hex');
  v_fp := public.guide_staff_pin_fp_v1();
  perform pg_advisory_xact_lock(hashtext('guide_staff_device'));
  if not exists (select 1 from public.guide_staff_sessions s where s.token_hash = v_hash and s.expires_at > now() and s.pin_fp = v_fp) then return v_none; end if;
  v_name := left(btrim(regexp_replace(regexp_replace(coalesce(p_name, ''), '[^A-Za-z0-9À-ɏ .''-]', '', 'g'), '\s+', ' ', 'g')), 60);
  if char_length(v_name) < 1 then return v_none; end if;
  if exists (select 1 from public.guide_devices d where d.session_hash = v_hash) then return v_none; end if;                  -- one request per staff session
  select count(*) into v_n from public.guide_devices d where d.kind = 'staff' and d.status = 'requested' and d.expires_at > now() and d.scrubbed_at is null;
  if v_n >= 5 then return v_none; end if;                                                                                    -- 5 open requests
  v_key := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.guide_devices(property_id, kind, key_hash, status, label, pin_fp, session_hash, expires_at)
  values (v_prop, 'staff', encode(extensions.digest(v_key, 'sha256'), 'hex'), 'requested', v_name, v_fp, v_hash, now() + interval '7 days');
  return jsonb_build_object('ok', true, 'dev', v_key);
exception when unique_violation or lock_not_available or deadlock_detected then
  return v_none;
end;
$fn$;
revoke all on function public.guide_staff_device_request_v1(text, text) from public, anon, authenticated, service_role;
grant execute on function public.guide_staff_device_request_v1(text, text) to anon, authenticated;

-- guide_staff_device_v1(key): an approved staff phone opens with no code. {ok:true,token,expires_at,name} (a 12 hour row in guide_staff_sessions, the same kind guide_staff_session_v1 makes, so
-- guide_secrets_v1 and the preview tools accept it) | {ok:false,waiting:true} (requested, not yet approved) | {ok:false} for everything else (wrong, unknown, removed or expired key, a changed staff code,
-- 90 days unused, switch off, 50 live staff sessions) | {ok:false,outcome:'slow_down'} (the address limit shared with guide_name_v1).
create function public.guide_staff_device_v1(p_dev text) returns jsonb
language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_no constant jsonb := '{"ok": false}'::jsonb;
  v_addr text; v_n int; v_fp text; d public.guide_devices%rowtype; v_token text; v_exp timestamptz;
begin
  if not public.guide_access_on_v1('staff_dev') then return v_no; end if;
  if p_dev is null or p_dev !~ '^[a-f0-9]{64}$' then return v_no; end if;
  v_addr := md5(coalesce('ip:' || public.guide_client_addr_v1(), 'anon'));
  perform pg_advisory_xact_lock(hashtext('guide_name:' || v_addr));
  select count(*) into v_n from public.guide_auth_attempts where client = 'gnc:' || v_addr and at > now() - interval '15 minutes';
  if v_n >= 30 then return jsonb_build_object('ok', false, 'outcome', 'slow_down'); end if;
  insert into public.guide_auth_attempts(client, tried_date, ok) values ('gnc:' || v_addr, null, false);
  select * into d from public.guide_devices
   where key_hash = encode(extensions.digest(p_dev, 'sha256'), 'hex') and kind = 'staff' and status in ('requested', 'active') and scrubbed_at is null for update;
  if not found then return v_no; end if;
  v_fp := public.guide_staff_pin_fp_v1();
  if d.expires_at <= now() or d.pin_fp is distinct from v_fp then return v_no; end if;
  if d.status = 'requested' then return jsonb_build_object('ok', false, 'waiting', true); end if;
  perform pg_advisory_xact_lock(hashtext('guide_staff_session'));                                                            -- the lock guide_staff_session_v1 takes for the 50 cap
  select count(*) into v_n from public.guide_staff_sessions s where s.expires_at > now() and s.pin_fp = v_fp;
  if v_n >= 50 then return v_no; end if;
  if d.staff_session_hash is not null then
    update public.guide_staff_sessions set expires_at = now() where token_hash = d.staff_session_hash and expires_at > now(); end if;   -- one live session per phone
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  v_exp := now() + interval '12 hours';
  insert into public.guide_staff_sessions(token_hash, expires_at, pin_fp) values (encode(extensions.digest(v_token, 'sha256'), 'hex'), v_exp, v_fp);
  update public.guide_devices set staff_session_hash = encode(extensions.digest(v_token, 'sha256'), 'hex'), last_used_at = now(), expires_at = now() + interval '90 days' where id = d.id;
  return jsonb_build_object('ok', true, 'token', v_token, 'expires_at', v_exp, 'name', d.label);
exception when unique_violation or lock_not_available or deadlock_detected then
  return v_no;
end;
$fn$;
revoke all on function public.guide_staff_device_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.guide_staff_device_v1(text) to anon, authenticated;

-- 6. staff: the phones list, approve or remove one phone, the switches -------------------------------------------------------------------------------------------------------------

-- {staff:[{id,name,status,created_at,last_used_at}] (requested first, then active), guests:[{id,guest_name,proof,last_used_at,last_checkout}] (30 newest), flags:{pass24,staff_dev,guest_dev}}
-- Owner or admin only (manage_guest_inbox), the same people who Approve a name. A staff key whose staff code changed is not listed (it is already dead and is scrubbed here).
create function public.staff_guide_devices_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_fp text := public.guide_staff_pin_fp_v1();
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', p_property_id), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_property_id is distinct from '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid then
    return jsonb_build_object('staff', '[]'::jsonb, 'guests', '[]'::jsonb, 'single_property', true,
      'flags', jsonb_build_object('pass24', public.guide_access_on_v1('pass24'), 'staff_dev', public.guide_access_on_v1('staff_dev'), 'guest_dev', public.guide_access_on_v1('guest_dev'))); end if;
  perform public.guide_device_scrub_v1();
  return jsonb_build_object(
    'staff', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.label, 'status', d.status, 'created_at', d.created_at, 'last_used_at', d.last_used_at)
                       order by (d.status = 'requested') desc, d.created_at desc, d.id)
        from (select x.* from public.guide_devices x
               where x.property_id = p_property_id and x.kind = 'staff' and x.status in ('requested', 'active') and x.scrubbed_at is null
                 and x.expires_at > now() and x.pin_fp = v_fp
               order by x.created_at desc limit 40) d), '[]'::jsonb),
    'guests', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'guest_name', coalesce(g.name, initcap(d.name_key)), 'proof', d.proof, 'last_used_at', d.last_used_at, 'last_checkout', d.last_checkout)
                       order by d.last_used_at desc nulls last, d.id)
        from (select x.* from public.guide_devices x
               where x.property_id = p_property_id and x.kind = 'guest' and x.status = 'active' and x.scrubbed_at is null and x.expires_at > now()
               order by x.last_used_at desc nulls last, x.id limit 30) d
        left join public.guests g on g.id = d.guest_id), '[]'::jsonb),
    'flags', jsonb_build_object('pass24', public.guide_access_on_v1('pass24'), 'staff_dev', public.guide_access_on_v1('staff_dev'), 'guest_dev', public.guide_access_on_v1('guest_dev')));
end;
$fn$;

-- approve (a staff request; at most 12 live staff keys) | remove (any live key: its sessions end, its hash is replaced). Audit row each time.
-- {ok:true,status:'active'|'removed',already} | {ok:false,reason:'not_found'|'decided'|'off'|'gone'|'cap',status}
create function public.staff_guide_device_decide_v1(p_id uuid, p_action text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  d public.guide_devices%rowtype; v_before text; v_n int; v_fp text;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_action is null or p_action not in ('approve', 'remove') then
    raise exception using errcode = '22023', message = 'guide device action'; end if;
  perform pg_advisory_xact_lock(hashtext('guide_staff_device'));
  select * into d from public.guide_devices where id = p_id and property_id = v_prop for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_found', 'status', null); end if;
  v_before := d.status;
  if p_action = 'remove' then
    if d.status = 'removed' then return jsonb_build_object('ok', true, 'status', 'removed', 'already', true); end if;
    perform public.guide_device_end_v1(p_id);
    insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
    values (v_prop, 'guide_devices', p_id, 'update', jsonb_build_object('status', v_before, 'kind', d.kind), jsonb_build_object('status', 'removed'), 'Guide device remove', auth.uid());
    return jsonb_build_object('ok', true, 'status', 'removed', 'already', false);
  end if;
  -- approve
  if d.kind <> 'staff' then return jsonb_build_object('ok', false, 'reason', 'decided', 'status', d.status); end if;
  if d.status = 'active' then return jsonb_build_object('ok', true, 'status', 'active', 'already', true); end if;
  if d.status <> 'requested' then return jsonb_build_object('ok', false, 'reason', 'decided', 'status', d.status); end if;
  if not public.guide_access_on_v1('staff_dev') then return jsonb_build_object('ok', false, 'reason', 'off', 'status', d.status); end if;
  v_fp := public.guide_staff_pin_fp_v1();
  if d.expires_at <= now() or d.pin_fp is distinct from v_fp or d.scrubbed_at is not null then
    return jsonb_build_object('ok', false, 'reason', 'gone', 'status', d.status); end if;
  select count(*) into v_n from public.guide_devices x
   where x.kind = 'staff' and x.status = 'active' and x.scrubbed_at is null and x.expires_at > now() and x.pin_fp = v_fp;
  if v_n >= 12 then return jsonb_build_object('ok', false, 'reason', 'cap', 'status', d.status); end if;
  update public.guide_devices set status = 'active', decided_at = now(), decided_by = auth.uid(), expires_at = now() + interval '90 days' where id = p_id;
  insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
  values (v_prop, 'guide_devices', p_id, 'update', jsonb_build_object('status', v_before, 'kind', 'staff'), jsonb_build_object('status', 'active'), 'Guide device approve', auth.uid());
  return jsonb_build_object('ok', true, 'status', 'active', 'already', false);
end;
$fn$;

-- the switches: pass24 | staff_dev | guest_dev. No screen in this build; run on the owner's word, like the name mode. {ok:true,flag,on,previous}
create function public.staff_guide_access_flag_v1(p_flag text, p_on boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_old boolean;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_flag is null or p_flag not in ('pass24', 'staff_dev', 'guest_dev') or p_on is null then
    raise exception using errcode = '22023', message = 'guide access flag'; end if;
  v_old := public.guide_access_on_v1(p_flag);
  insert into public.app_settings(key, value)
  values ('guide_access', jsonb_build_object('pass24', false, 'staff_dev', false, 'guest_dev', false) || jsonb_build_object(p_flag, p_on))
  on conflict (key) do update
     set value = jsonb_build_object('pass24', false, 'staff_dev', false, 'guest_dev', false)
                 || (case when jsonb_typeof(public.app_settings.value) = 'object' then public.app_settings.value else '{}'::jsonb end)
                 || jsonb_build_object(p_flag, p_on);
  insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
  values (v_prop, 'app_settings', md5('guide_access')::uuid, 'update', jsonb_build_object('flag', p_flag, 'on', v_old), jsonb_build_object('flag', p_flag, 'on', p_on),
          'Guide access ' || p_flag, auth.uid());
  return jsonb_build_object('ok', true, 'flag', p_flag, 'on', p_on, 'previous', v_old);
end;
$fn$;

-- 7. the replaced bodies (classify first, then the four) -------------------------------------------------------------------------------------------------------------------------------------------------------

-- guide_secrets_v1: V9 body plus a third kind. p_token is a staff-given pass (the 64 hex a name sign-in holds) whose row is pending with a live grant_until, while the pass24 switch is on.
-- The answer is the same four values with kind 'pass'. A guest token and a staff token are read exactly as before.
create or replace function public.guide_secrets_v1(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $fn$
declare v_kind text;
begin
  if p_token is null or char_length(p_token) not between 32 and 128 then
    return jsonb_build_object('ok', false);
  end if;
  if public.guide_token_thread_v1(p_token) is not null then
    v_kind := 'guest';
  else
    select 'staff' into v_kind from public.guide_staff_sessions s
     where s.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and s.expires_at > now()
       and s.pin_fp = md5(coalesce((select a.value #>> '{}' from public.app_settings a where a.key = 'admin_pin_hash'), ''));
  end if;
  if v_kind is null and public.guide_access_on_v1('pass24') then
    select 'pass' into v_kind from public.guide_name_signins n
     where n.pass_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and n.status = 'pending' and n.grant_until > now();
  end if;
  if v_kind is null then
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object('ok', true, 'kind', v_kind,
    'wifi_ssid',      (select a.value #>> '{}' from public.app_settings a where a.key = 'wifi_ssid'),
    'wifi_password',  (select a.value #>> '{}' from public.app_settings a where a.key = 'wifi_password'),
    'onground_name',  (select a.value #>> '{}' from public.app_settings a where a.key = 'onground_name'),
    'onground_phone', (select a.value #>> '{}' from public.app_settings a where a.key = 'onground_phone'));
end;
$fn$;
revoke all on function public.guide_secrets_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.guide_secrets_v1(text) to anon, authenticated;

-- guide_name_classify_v1: the 20270101 body with one change (owner rule 2026-12-04, only names and reservations within the current date are looked at): a stay counts only when its check-out is on or after
-- Manila today minus 7 days (20270101: 14), so "recent" now means a chain that ended within 7 days. Every future stay still matches. Signature, language, volatility, search_path and grants are as in 20270101 (internal: postgres only).
create or replace function public.guide_name_classify_v1(p_key text) returns jsonb
language plpgsql stable set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  c record; r record; v_chain jsonb; v_head uuid; v_best int; v_rows jsonb := '[]'::jsonb;
  v_open jsonb := '[]'::jsonb; v_future jsonb; v_recent boolean := false; v_near jsonb; v_ci date; v_end date;
begin
  if public.guide_name_filler_v1(public.guide_name_words_v1(p_key)) or cardinality(public.guide_name_words_v1(p_key)) = 0 then
    return jsonb_build_object('open', '[]'::jsonb, 'future', null, 'recent', false, 'near', null);
  end if;
  for c in
    select ce.id, ce.guest_name as n1, ar.guest_name as n2, bi.guest_name as n3, coalesce(ar.guest_id, bi.guest_id) as gid
      from public.calendar_events ce
      left join public.airbnb_reservations ar on ar.id = ce.linked_reservation_id
      left join public.booking_inquiries bi on bi.id = public.stay_uid_inquiry_v1(ce.uid)
     where ce.property_id = v_prop and ce.status = 'confirmed' and ce.checkout_date >= v_today - 7 and ce.checkin_date <= v_today + 400
  loop
    v_chain := public.guide_name_chain_v1(c.id);
    if v_chain is null then continue; end if;
    v_head := (v_chain->>'head_id')::uuid;
    select max(public.guide_name_rate_v1(p_key, q.x)) into v_best from (
      select c.n1 as x
      union all select c.n2
      union all select c.n3
      union all select g.name from public.guests g where g.id = c.gid
      union all select d.display_name from public.guest_profile_details d where d.guest_id = c.gid
      union all select k.name from public.guest_companions k where k.guest_id = c.gid
      union all select s.name_key from public.guide_name_signins s
                 where s.status = 'approved' and s.calendar_event_id = v_head and s.name_key ~ '^[a-z ]+$'
                   and not public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key))
    ) q where q.x is not null;
    if coalesce(v_best, 0) >= 1 then
      v_rows := v_rows || jsonb_build_object('h', v_head, 'r', v_best, 'c', v_chain);
    end if;
  end loop;
  for r in
    select t.h, max(t.r) as rate, (array_agg(t.c))[1] as c
      from jsonb_to_recordset(v_rows) as t(h uuid, r int, c jsonb)
     group by t.h
     order by (case when ((array_agg(t.c))[1]->>'head_checkin')::date <= v_today then 0 else 1 end), ((array_agg(t.c))[1]->>'head_checkin')::date, t.h
  loop
    v_ci := (r.c->>'head_checkin')::date; v_end := (r.c->>'end_checkout')::date;
    if r.rate = 2 then
      if v_today >= v_ci - 3 and v_today <= v_end + 1 then v_open := v_open || r.c;
      elsif v_today < v_ci - 3 then
        if v_future is null then v_future := r.c; end if;
      elsif v_today > v_end + 1 then v_recent := true;
      end if;
    elsif r.rate = 1 and v_near is null and v_today >= v_ci - 3 and v_today <= v_end + 1 then
      v_near := r.c;
    end if;
  end loop;
  return jsonb_build_object('open', v_open, 'future', v_future, 'recent', v_recent, 'near', v_near);
end;
$fn$;
revoke all on function public.guide_name_classify_v1(text) from public, anon, authenticated, service_role;

-- guide_name_check_v1: the 20270101 body with two changes. A pending row closes at guide_name_window_v1 (24 hours after first seen, or the end of a live staff pass), not at first seen + 24 hours,
-- and a pending row with a live pass answers {ok:true,state:'guest',pass_until} (every other answer is unchanged, state names too). An ended row that staff reopened is pending again and answers again.
create or replace function public.guide_name_check_v1(p_pass text, p_need boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_guest jsonb := '{"ok": true, "state": "guest"}'::jsonb;
  n public.guide_name_signins%rowtype; v_ce record; v_chain jsonb; v_end date; v_mode text; v_cls jsonb; v_open jsonb; v_token text; v_fut boolean; v_nh text;
  v_over boolean := false; v_n int; v_dm int := 0; v_am int := 0; v_ev uuid; v_sci date; v_sco date; v_live boolean; v_old text[]; v_exp timestamptz; v_have jsonb;
begin
  if p_pass is null or p_pass !~ '^[a-f0-9]{64}$' then return v_guest; end if;
  select * into n from public.guide_name_signins where pass_hash = encode(extensions.digest(p_pass, 'sha256'), 'hex') for update;
  if not found then return v_guest; end if;
  if n.checks_day is distinct from v_today then
    update public.guide_name_signins set checks_day = v_today, checks_n = 1, last_seen_at = now() where id = n.id;
  elsif n.checks_n >= 120 then
    v_over := true;
  else
    update public.guide_name_signins set checks_n = checks_n + 1, last_seen_at = now() where id = n.id;
  end if;

  if n.status = 'ended' then return jsonb_build_object('ok', true, 'state', 'closed'); end if;
  if n.status = 'blocked' then
    if n.block_until is null or n.block_until > now() then return jsonb_build_object('ok', true, 'state', 'blocked'); end if;
    if not v_over then update public.guide_name_signins set status = 'ended' where id = n.id; end if;
    return jsonb_build_object('ok', true, 'state', 'closed');
  end if;

  if n.status = 'pending' then
    if public.guide_name_window_v1(n.first_seen_at, n.grant_until) <= now() then
      -- past 120 checks nothing is written, the answer is the same. A row with a pass still running is not ended while pass24 is off: turning the switch back on gives the pass back.
      if not v_over and not (n.grant_until is not null and n.grant_until > now()) then update public.guide_name_signins set status = 'ended' where id = n.id; end if;
      return jsonb_build_object('ok', true, 'state', 'closed');
    end if;
    -- a live staff pass: every guest answer of this row carries when it ends (the switch off makes it plain guest again)
    if n.grant_until is not null and n.grant_until > now() and public.guide_access_on_v1('pass24') then
      v_guest := v_guest || jsonb_build_object('pass_until', n.grant_until); end if;
    if v_over then return v_guest; end if;
    v_mode := public.guide_name_mode_v1();
    -- A6.2: a key with a character outside a-z and space is a name in another script (or a mixed one): it never opens by itself, whatever its a-z letters match
    if v_mode = 'off' or n.name_key is null or n.name_key !~ '^[a-z ]*$' then return v_guest; end if;
    v_cls := public.guide_name_classify_v1(n.name_key);
    v_open := v_cls->'open';
    if jsonb_array_length(v_open) >= 2 then
      update public.guide_name_signins set level = 'two', calendar_event_id = null, stay_checkin = null, stay_checkout = null where id = n.id and (level <> 'two' or calendar_event_id is not null);
      return v_guest;
    elsif jsonb_array_length(v_open) = 1 or jsonb_typeof(v_cls->'future') = 'object' then
      v_fut := jsonb_array_length(v_open) = 0;
      v_chain := case when v_fut then v_cls->'future' else v_open->0 end;
      v_ev := (v_chain->>'head_id')::uuid; v_sci := (v_chain->>'head_checkin')::date; v_sco := (v_chain->>'end_checkout')::date;
      if v_mode = 'approve_all' or n.level = 'held' then
        -- held never opens by itself; approve_all waits for a tap. The booking picked is kept current.
        update public.guide_name_signins set calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco,
               level = case when v_mode = 'approve_all' then 'clear' else level end,
               typed_name = case when v_mode = 'approve_all' then null else typed_name end       -- a clear row stores no typed text
         where id = n.id and (calendar_event_id is distinct from v_ev or stay_checkin is distinct from v_sci or stay_checkout is distinct from v_sco);
        return v_guest;
      end if;
      -- level none, near, two or clear: the same guess limit as a typed name, not counting this row's own name (a booking that arrives after the name was typed is a late booking, not a guess)
      v_nh := case when n.name_key is not null and n.addr_key is not null then left(md5(n.name_key || n.addr_key), 16) end;
      if n.device_hash is not null then
        select count(distinct split_part(a.client, ':', 3)) into v_dm from public.guide_auth_attempts a
         where a.client like 'gnd:' || n.device_hash || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) is distinct from v_nh; end if;
      if n.addr_key is not null then
        select count(distinct split_part(a.client, ':', 3)) into v_am from public.guide_auth_attempts a
         where a.client like 'gna:' || n.addr_key || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) is distinct from v_nh; end if;
      if v_dm >= 2 or v_am >= 3 then
        update public.guide_name_signins set level = 'held', calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      if v_fut then
        -- recognised, opens nothing early
        update public.guide_name_signins set status = 'matched', level = 'clear', typed_name = null, calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      -- stay cap: 6 devices per stay per 24 hours (A3.2), counted when a token is minted
      perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || v_ev::text));
      if public.guide_name_devices_v1(v_ev, n.device_hash, n.id) >= 6 then
        update public.guide_name_signins set level = 'held', calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      update public.guide_name_signins set status = 'matched', level = 'clear', typed_name = null, calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
      v_token := public.guide_name_mint_v1(n.id, v_ev, v_sci, v_sco, v_chain->>'first_name', v_chain->>'head_raw', 'name');
      if v_token is null then return v_guest; end if;
      return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
    elsif jsonb_typeof(v_cls->'near') = 'object' and n.level = 'none' then
      v_chain := v_cls->'near';
      update public.guide_name_signins set level = 'near', calendar_event_id = (v_chain->>'head_id')::uuid, stay_checkin = (v_chain->>'head_checkin')::date,
             stay_checkout = (v_chain->>'end_checkout')::date where id = n.id;
    end if;
    return v_guest;
  end if;

  -- matched or approved: re-read the stay
  select ce.status, ce.checkin_date into v_ce from public.calendar_events ce where ce.id = n.calendar_event_id;
  v_chain := case when n.calendar_event_id is null then null else public.guide_name_chain_v1(n.calendar_event_id) end;
  if v_chain is null or v_ce.checkin_date is null then return v_guest; end if;          -- cancelled, blocked or gone: the token is already dead (liveness rule)
  v_end := (v_chain->>'end_checkout')::date;
  if v_end + 1 < v_today then
    update public.guide_name_signins set status = 'ended' where id = n.id;
    return jsonb_build_object('ok', true, 'state', 'closed');
  end if;
  if v_over then
    -- past 120 checks: no writes, no token. The stay keys only for a stay open now whose pass already holds a live session on the stay's current dates.
    if v_today >= v_ce.checkin_date - 3 and v_ce.checkin_date = n.stay_checkin
       and exists (select 1 from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now()) then
      return jsonb_build_object('ok', true, 'state', 'active', 'token', null) || public.guide_name_keys_v1(v_chain);
    end if;
    return v_guest;
  end if;
  v_exp := ((v_end + 2)::timestamp at time zone 'Asia/Manila');
  if v_ce.checkin_date is distinct from n.stay_checkin then
    -- the stay moved: its old sessions end, the row follows the new dates, a new session is minted when the new window is open
    update public.guide_sessions set expires_at = now() where name_signin_id = n.id and expires_at > now();
    update public.guide_name_signins set stay_checkin = v_ce.checkin_date, stay_checkout = v_end where id = n.id;
    n.stay_checkin := v_ce.checkin_date;
  elsif v_end is distinct from n.stay_checkout then
    -- the stay got shorter or longer: live sessions follow it
    update public.guide_sessions set expires_at = v_exp where name_signin_id = n.id and expires_at > now();
    update public.guide_name_signins set stay_checkout = v_end where id = n.id;
  end if;
  if v_today < n.stay_checkin - 3 then return v_guest; end if;
  select exists (select 1 from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now()) into v_live;
  if v_live then
    v_have := jsonb_build_object('ok', true, 'state', 'active', 'token', null) || public.guide_name_keys_v1(v_chain);
    if p_need is not true then return v_have; end if;
    -- A7.1: the phone lost its token (the pass proves it is the same phone): a fresh one replaces it, under the same limits; over a limit the old sessions are left alone
    v_mode := public.guide_name_mode_v1();
    if v_mode = 'off' or (v_mode = 'approve_all' and n.status = 'matched') then return v_have; end if;
    select count(*) into v_n from public.guide_sessions s where s.name_signin_id = n.id and s.created_at > now() - interval '1 day';
    if v_n >= 6 then return v_have; end if;
    perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || n.calendar_event_id::text));
    select array_agg(s.token_hash) into v_old from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now();
    v_token := public.guide_name_mint_v1(n.id, n.calendar_event_id, v_ce.checkin_date, v_end, v_chain->>'first_name', v_chain->>'head_raw',
                                         case when n.status = 'approved' then 'approved' else 'name' end);
    if v_token is null then return v_have; end if;
    update public.guide_sessions set expires_at = now() where token_hash = any (v_old);
    return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
  end if;
  -- no live session: a new token only when the mode allows it (A3.3), the day's 6 tokens per pass are not used up and the stay has under 6 devices (A3.2)
  v_mode := public.guide_name_mode_v1();
  if v_mode = 'off' then return v_guest; end if;
  if v_mode = 'approve_all' and n.status = 'matched' then
    -- in approve_all a name waits for a tap: the matched row goes back to pending, level clear, with a fresh 24 hours
    update public.guide_name_signins set status = 'pending', level = 'clear', first_seen_at = now() where id = n.id;
    return v_guest;
  end if;
  select count(*) into v_n from public.guide_sessions s where s.name_signin_id = n.id and s.created_at > now() - interval '1 day';
  if v_n >= 6 then return v_guest; end if;
  perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || n.calendar_event_id::text));
  -- an approved row is never refused by the 6-device cap (A4.2: an admin decided it; the 6 tokens a day and the 20 sessions a stay still hold); a matched row over it is held for a tap
  if n.status <> 'approved' and public.guide_name_devices_v1(n.calendar_event_id, n.device_hash, n.id) >= 6 then
    update public.guide_name_signins set status = 'pending', level = 'held', first_seen_at = now() where id = n.id;
    return v_guest;
  end if;
  v_token := public.guide_name_mint_v1(n.id, n.calendar_event_id, v_ce.checkin_date, v_end, v_chain->>'first_name', v_chain->>'head_raw',
                                       case when n.status = 'approved' then 'approved' else 'name' end);
  if v_token is null then return v_guest; end if;
  return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
exception when lock_not_available or deadlock_detected then
  return jsonb_build_object('ok', false, 'outcome', 'slow_down');       -- A6.1: the page keeps what is on the phone for this answer
end;
$fn$;

-- staff_guide_names_v1: the 20270101 body. Each name gains pass_until (end of a live pass, else null), pass_n (passes given to the name, all its rows), closed (true for a name whose window ended under 7 days
-- ago: the "Earlier names" fold), and closes_at is the window end. The answer gains requests (staff phone requests waiting, only while staff_dev is on). phones counts exactly the rows Approve and Pass reach.
-- Only while pass24 is on: closed names are listed and the list holds 30 names (live first); with it off the list is the 20270101 list (live pending rows, 20 names, window 24 hours).
-- The function is volatile (it runs the key scrub, 200 rows a call, so retention does not wait for a guest to open a key). Everything else is as before.
create or replace function public.staff_guide_names_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_mode text := public.guide_name_mode_v1();
  v_p boolean := public.guide_access_on_v1('pass24');
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', p_property_id), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_property_id is distinct from '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid then
    return jsonb_build_object('names', '[]'::jsonb, 'stays', '[]'::jsonb, 'requests', '[]'::jsonb, 'fuse', false, 'mode', v_mode, 'single_property', true); end if;
  perform public.guide_device_scrub_v1();
  return jsonb_build_object(
    'names', coalesce((
      with r as (
        select s.*,
               case when public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) then s.id::text else s.name_key end as gk,
               public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) as fl,
               not (s.status = 'pending' and public.guide_name_window_v1(s.first_seen_at, s.grant_until) > now()) as cl
          from public.guide_name_signins s
         where s.property_id = p_property_id and public.guide_name_reach_v1(s))
      select jsonb_agg(e.j order by e.cl, e.fl, e.fs, e.id) from (
        select x.first_seen_at as fs, x.id, x.fl, x.cl,
               jsonb_build_object(
                 'id', x.id,
                 'typed_name', coalesce(x.typed_name, initcap(x.name_key)),
                 'level', x.level,
                 'note', case x.level
                           when 'clear' then case when v_mode = 'approve_all' then 'Matches a booking. Approve-all mode is on.' else 'Matches a booking.' end
                           when 'near' then 'Close to a name on a booking.'
                           when 'two' then 'Matches two stays in the window.'
                           when 'held' then case when x.nd >= 2 or x.na >= 3 then 'Matched after ' || greatest(x.nd, x.na) || ' other names.' else 'Many phones for this stay today.' end
                           else 'No booking name looks like this.' end,
                 'first_seen_at', x.first_seen_at,
                 'closes_at', public.guide_name_window_v1(x.first_seen_at, x.grant_until),
                 'phones', x.phones,
                 'pass_until', x.pass_until,
                 'pass_n', x.pass_n,
                 'closed', x.cl,
                 'likely', case when ce.id is null then null else jsonb_build_object('calendar_event_id', ce.id, 'guest_name', ce.guest_name,
                             'checkin_date', coalesce(x.stay_checkin, ce.checkin_date), 'checkout_date', coalesce(x.stay_checkout, ce.checkout_date),
                             'in_house', v_today between coalesce(x.stay_checkin, ce.checkin_date) and coalesce(x.stay_checkout, ce.checkout_date)) end) as j
          from (
            select distinct on (p.gk) p.*,
                   (select count(distinct coalesce(q.device_hash, q.id::text)) from r q where q.gk = p.gk) as phones,
                   (select coalesce(max(q.grant_n), 0) from public.guide_name_signins q
                     where q.property_id = p.property_id and (case when p.fl then q.id = p.id else q.name_key = p.name_key end)) as pass_n,
                   (select max(q.grant_until) from r q where q.gk = p.gk and q.status = 'pending' and q.grant_until > now() and public.guide_access_on_v1('pass24')) as pass_until,
                   (select count(distinct split_part(a.client, ':', 3)) from public.guide_auth_attempts a
                     where p.device_hash is not null and a.client like 'gnd:' || p.device_hash || ':%:m' and a.at between p.first_seen_at - interval '24 hours' and p.first_seen_at) as nd,
                   (select count(distinct split_part(a.client, ':', 3)) from public.guide_auth_attempts a
                     where p.addr_key is not null and a.client like 'gna:' || p.addr_key || ':%:m' and a.at between p.first_seen_at - interval '24 hours' and p.first_seen_at) as na
              from r p
             order by p.gk, p.cl, p.first_seen_at, p.id) x
          left join public.calendar_events ce on ce.id = x.calendar_event_id
         order by x.cl, x.fl, x.first_seen_at, x.id limit (case when v_p then 30 else 20 end)) e), '[]'::jsonb),
    'stays', coalesce((
      select jsonb_agg(z.j order by z.in_house desc, z.ci, z.id) from (
        select h.id, h.checkin_date as ci, (v_today between h.checkin_date and (ch.c->>'end_checkout')::date) as in_house,
               jsonb_build_object('calendar_event_id', h.id, 'guest_name', h.guest_name, 'checkin_date', h.checkin_date, 'checkout_date', (ch.c->>'end_checkout')::date,
                 'in_house', v_today between h.checkin_date and (ch.c->>'end_checkout')::date, 'opens_on', h.checkin_date - 3) as j
          from public.calendar_events h
          cross join lateral (select public.guide_name_chain_v1(h.id) as c) ch
         where h.property_id = p_property_id and h.status = 'confirmed' and h.checkin_date <= v_today + 30 and h.checkout_date >= v_today - 120
           and not exists (select 1 from public.calendar_events a where a.property_id = h.property_id and a.status = 'confirmed' and a.id <> h.id
                              and a.checkout_date = h.checkin_date and public.stay_same_guest_v1(a.id, h.id))
           and ch.c is not null and (ch.c->>'end_checkout')::date + 1 >= v_today
         order by in_house desc, ci, h.id limit 12) z), '[]'::jsonb),
    'requests', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.label, 'created_at', d.created_at) order by d.created_at, d.id)
        from public.guide_devices d
       where d.property_id = p_property_id and d.kind = 'staff' and d.status = 'requested' and d.scrubbed_at is null and d.expires_at > now()
         and d.pin_fp = public.guide_staff_pin_fp_v1() and public.guide_access_on_v1('staff_dev')), '[]'::jsonb),
    'fuse', public.guide_name_people_v1() >= 40,
    'mode', v_mode);
end;
$fn$;

-- staff_guide_name_decide_v1: the 20270101 body with these changes. New action pass. While pass24 is on, approve also reaches rows closed under 7 days (pending past their window, or ended); with it off
-- approve is the 20270101 approve (a pending row inside its 24 hours; an ended row answers decided). block and reopen also remove the keys enrolled through (or opened on) the rows they reach and end their sessions.
--   pass  this row and the rows of the same name that are on the Staff list (a filler name: that row only): status pending, grant_until = now() + 24 hours, grant_n + 1, granted_by, granted_at.
--         Refused (nothing written) when the switch is off ('off'), when the name already had 2 passes on any row ('limit'), when 10 passes are live for other names ('cap'), or the row is not on the list ('decided').
create or replace function public.staff_guide_name_decide_v1(p_id uuid, p_action text, p_calendar_event_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  n public.guide_name_signins%rowtype; v_filler boolean; v_ids uuid[]; v_aff int := 0; v_new text; v_before text; v_chain jsonb; v_ev uuid; v_end date; v_head uuid; v_ci date;
  d record; dv record; v_cls jsonb; v_gmax int := 0; v_lp int; v_pu timestamptz; v_p boolean;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_action is null or p_action not in ('approve', 'block', 'reopen', 'pass') then
    raise exception using errcode = '22023', message = 'guide name action'; end if;
  select * into n from public.guide_name_signins where id = p_id;
  if not found or n.property_id <> v_prop then return jsonb_build_object('ok', false, 'reason', 'not_found', 'status', null); end if;
  v_p := public.guide_access_on_v1('pass24');
  if p_action = 'pass' and not v_p then
    return jsonb_build_object('ok', false, 'reason', 'off', 'status', n.status); end if;
  v_filler := n.name_key is not null and public.guide_name_filler_v1(public.guide_name_words_v1(n.name_key));
  perform 1 from public.guide_name_signins s
   where s.id = p_id or (not v_filler and n.name_key is not null and s.name_key = n.name_key and s.property_id = v_prop)
   order by s.id for update;
  select * into n from public.guide_name_signins where id = p_id;       -- re-read under the lock: a second admin may have decided first
  v_before := n.status;
  if (p_action = 'approve' and n.status = 'approved') or (p_action = 'block' and n.status = 'blocked') or (p_action = 'reopen' and n.status = 'pending') then
    return jsonb_build_object('ok', true, 'status', n.status, 'affected', 0, 'already', true); end if;
  if (p_action in ('approve', 'pass') and n.status <> 'pending' and not (v_p and n.status = 'ended')) or (p_action = 'block' and n.status not in ('pending', 'approved', 'matched'))
     or (p_action = 'reopen' and n.status not in ('blocked', 'approved')) then
    return jsonb_build_object('ok', false, 'reason', 'decided', 'status', n.status); end if;

  -- the rows this action reaches (this row always; the same name only for a name that is not a filler)
  select array_agg(s.id order by s.id) into v_ids from public.guide_name_signins s
   where s.id = p_id
      or (not v_filler and n.name_key is not null and s.property_id = v_prop and s.name_key = n.name_key and (
            (p_action in ('approve', 'pass') and s.status in ('pending', 'ended') and public.guide_name_reach_v1(s))
         or (p_action = 'block' and n.status = 'pending' and s.status = 'pending')
         or (p_action = 'block' and n.status <> 'pending' and s.status in ('approved', 'matched') and s.calendar_event_id is not distinct from n.calendar_event_id)
         or (p_action = 'reopen' and n.status = 'blocked' and s.status = 'blocked' and s.decided_at is not distinct from n.decided_at)
         or (p_action = 'reopen' and n.status = 'approved' and s.status = 'approved' and s.calendar_event_id is not distinct from n.calendar_event_id)));

  if p_action = 'approve' then
    if not public.guide_name_reach_v1(n) then
      update public.guide_name_signins set status = 'ended' where id = p_id and status = 'pending' and not (grant_until is not null and grant_until > now());
      return jsonb_build_object('ok', false, 'reason', 'decided', 'status', 'ended'); end if;
    v_ev := coalesce(p_calendar_event_id, n.calendar_event_id);
    v_chain := case when v_ev is null then null else public.guide_name_chain_v1(v_ev) end;
    if v_chain is null or (v_chain->>'end_checkout')::date + 1 < v_today then
      return jsonb_build_object('ok', false, 'reason', 'stay', 'status', n.status); end if;
    v_head := (v_chain->>'head_id')::uuid; v_end := (v_chain->>'end_checkout')::date; v_ci := (v_chain->>'head_checkin')::date;
    update public.guide_name_signins set status = 'approved', calendar_event_id = v_head, stay_checkin = v_ci, stay_checkout = v_end,
           decided_at = now(), decided_by = auth.uid(), block_until = null
     where id = any (v_ids) and status in ('pending', 'ended');
    get diagnostics v_aff = row_count;
    v_new := 'approved'; v_ev := v_head;
  elsif p_action = 'pass' then
    if not public.guide_name_reach_v1(n) then
      update public.guide_name_signins set status = 'ended' where id = p_id and status = 'pending';
      return jsonb_build_object('ok', false, 'reason', 'decided', 'status', 'ended'); end if;
    perform pg_advisory_xact_lock(hashtext('guide_pass_cap'));
    -- passes given to this name on ANY row (a row from last week restarts nothing)
    select coalesce(max(s.grant_n), 0) into v_gmax from public.guide_name_signins s
     where s.id = any (v_ids) or (not v_filler and n.name_key is not null and s.property_id = v_prop and s.name_key = n.name_key);
    if v_gmax >= 2 then return jsonb_build_object('ok', false, 'reason', 'limit', 'status', n.status); end if;
    select count(distinct case when public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) then s.id::text else coalesce(s.name_key, s.id::text) end) into v_lp
      from public.guide_name_signins s
     where s.property_id = v_prop and s.status = 'pending' and s.grant_until > now() and s.id <> all (v_ids);
    if v_lp >= 10 then return jsonb_build_object('ok', false, 'reason', 'cap', 'status', n.status); end if;
    v_pu := now() + interval '24 hours';
    update public.guide_name_signins set status = 'pending', grant_until = v_pu, grant_n = v_gmax + 1, granted_by = auth.uid(), granted_at = now()
     where id = any (v_ids) and status in ('pending', 'ended');
    get diagnostics v_aff = row_count;
    v_new := 'pending'; v_ev := n.calendar_event_id;
  elsif p_action = 'block' then
    update public.guide_name_signins set status = 'blocked', block_until = now() + interval '7 days', decided_at = now(), decided_by = auth.uid()
     where id = any (v_ids) and status in ('pending', 'approved', 'matched');
    get diagnostics v_aff = row_count;
    update public.guide_sessions set expires_at = now() where name_signin_id = any (v_ids) and expires_at > now();
    -- the phones remembered through these rows are forgotten (a blocked name signs in by name again after the block ends)
    for dv in select x.id from public.guide_devices x
               where x.kind = 'guest' and x.status = 'active' and (x.signin_id = any (v_ids) or x.open_signin_id = any (v_ids)) order by x.id loop
      perform public.guide_device_end_v1(dv.id);
    end loop;
    v_new := 'blocked'; v_ev := n.calendar_event_id;
  else
    update public.guide_name_signins set status = 'pending', block_until = null, decided_at = null, decided_by = null, first_seen_at = now()
     where id = any (v_ids) and status in ('blocked', 'approved');
    get diagnostics v_aff = row_count;
    update public.guide_sessions set expires_at = now() where name_signin_id = any (v_ids) and expires_at > now();
    -- a phone key enrolled through or opened on a reopened row no longer opens that stay: it is removed like a blocked one
    for dv in select x.id from public.guide_devices x
               where x.kind = 'guest' and x.status = 'active' and (x.signin_id = any (v_ids) or x.open_signin_id = any (v_ids)) order by x.id loop
      perform public.guide_device_end_v1(dv.id);
    end loop;
    v_new := 'pending'; v_ev := n.calendar_event_id;
  end if;
  if p_action in ('block', 'reopen') and v_before = 'approved' and n.calendar_event_id is not null then
    -- A3.7: a row that matched this stay only through the approved name goes back to pending and its sessions end. Each matched row of the stay is matched again without the approved name.
    for d in select s.id, s.name_key from public.guide_name_signins s
              where s.status = 'matched' and s.calendar_event_id = n.calendar_event_id and s.name_key is not null and s.id <> all (v_ids)
              order by s.id for update loop
      v_cls := public.guide_name_classify_v1(d.name_key);
      if not (exists (select 1 from jsonb_array_elements(v_cls->'open') e where (e->>'head_id')::uuid = n.calendar_event_id)
              or (jsonb_typeof(v_cls->'future') = 'object' and (v_cls->'future'->>'head_id')::uuid = n.calendar_event_id)) then
        update public.guide_name_signins set status = 'pending', level = 'none', first_seen_at = now() where id = d.id;
        update public.guide_sessions set expires_at = now() where name_signin_id = d.id and expires_at > now();
        v_aff := v_aff + 1;
      end if;
    end loop;
  end if;
  insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
  values (v_prop, 'guide_name_signins', p_id, 'update', jsonb_build_object('status', v_before),
          jsonb_build_object('status', v_new, 'calendar_event_id', v_ev, 'affected', v_aff) || case when p_action = 'pass' then jsonb_build_object('pass_until', v_pu) else '{}'::jsonb end,
          'Guide name ' || p_action, auth.uid());
  return jsonb_build_object('ok', true, 'status', v_new, 'affected', v_aff, 'already', false)
         || case when p_action = 'pass' then jsonb_build_object('pass_until', v_pu, 'pass_n', v_gmax + 1) else '{}'::jsonb end;
end;
$fn$;

-- grants of the replaced and new functions, restated in full (ML-21)
revoke all on function public.guide_name_check_v1(text, boolean), public.staff_guide_names_v1(uuid), public.staff_guide_name_decide_v1(uuid, text, uuid),
  public.staff_guide_devices_v1(uuid), public.staff_guide_device_decide_v1(uuid, text), public.staff_guide_access_flag_v1(text, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.guide_name_check_v1(text, boolean) to anon, authenticated;
grant execute on function public.staff_guide_names_v1(uuid), public.staff_guide_name_decide_v1(uuid, text, uuid),
  public.staff_guide_devices_v1(uuid), public.staff_guide_device_decide_v1(uuid, text), public.staff_guide_access_flag_v1(text, boolean) to authenticated;

-- 8. read-back: the release must have landed as written (a failure rolls everything back) --------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['public.guide_device_enrol_v1(text)', 'public.guide_device_open_v1(text)', 'public.guide_device_forget_v1(text)', 'public.guide_staff_device_request_v1(text,text)',
      'public.guide_staff_device_v1(text)', 'public.guide_name_check_v1(text,boolean)', 'public.guide_secrets_v1(text)'] loop
    if not has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_access: grants are wrong on %', f using errcode = '55000'; end if;
  end loop;
  foreach f in array array['public.staff_guide_devices_v1(uuid)', 'public.staff_guide_device_decide_v1(uuid,text)', 'public.staff_guide_access_flag_v1(text,boolean)',
      'public.staff_guide_names_v1(uuid)', 'public.staff_guide_name_decide_v1(uuid,text,uuid)'] loop
    if has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_access: grants are wrong on %', f using errcode = '55000'; end if;
  end loop;
  foreach f in array array['public.guide_access_on_v1(text)', 'public.guide_staff_pin_fp_v1()', 'public.guide_name_window_v1(timestamptz,timestamptz)',
      'public.guide_name_reach_v1(public.guide_name_signins)', 'public.guide_device_end_v1(uuid)', 'public.guide_device_scrub_v1()', 'public.guide_addr_limited_v1()', 'public.guide_name_classify_v1(text)'] loop
    if has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_access: a client role can run the internal function %', f using errcode = '55000'; end if;
  end loop;
  if has_table_privilege('anon', 'public.guide_devices', 'select') or has_table_privilege('authenticated', 'public.guide_devices', 'select')
     or has_table_privilege('service_role', 'public.guide_devices', 'select') or has_table_privilege('anon', 'public.guide_devices', 'insert')
     or has_table_privilege('authenticated', 'public.guide_devices', 'update') or has_table_privilege('service_role', 'public.guide_devices', 'update')
     or not (select relrowsecurity from pg_class where oid = 'public.guide_devices'::regclass)
     or exists (select 1 from pg_policy where polrelid = 'public.guide_devices'::regclass) then
    raise exception 'guide_access: guide_devices is open to a client role, has a policy or has no RLS' using errcode = '55000'; end if;
  if (select count(*) from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname like 'app_settings_guide_access_closed_%' and permissive = 'RESTRICTIVE') <> 5 then
    raise exception 'guide_access: the guide_access policies are missing' using errcode = '55000'; end if;
  if not exists (select 1 from public.app_settings where key = 'guide_access' and jsonb_typeof(value) = 'object'
                    and value -> 'pass24' = 'false'::jsonb and value -> 'staff_dev' = 'false'::jsonb and value -> 'guest_dev' = 'false'::jsonb) then
    raise exception 'guide_access: the three switches are not all off' using errcode = '55000'; end if;
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'guide_name_signins' and column_name in ('grant_until', 'grant_n', 'granted_by', 'granted_at')) <> 4 then
    raise exception 'guide_access: guide_name_signins is missing a pass column' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.guide_name_v1(text,text)', 'execute') is not true or has_function_privilege('anon', 'public.guide_session_v1(date,text,text,uuid)', 'execute') is not true then
    raise exception 'guide_access: guide_name_v1 or guide_session_v1 changed' using errcode = '55000'; end if;
end $$;
