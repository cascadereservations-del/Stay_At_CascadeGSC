-- 20261220000000_cassy_inbox.sql
-- Release cassy_inbox_20261220: the database side of Honey's limited guest inbox, Cassy draft logging and the reply templates
-- (contract: Cascade/docs/cassy-inbox-20261130/PLAN.md "Revision 2" > "Five-recent rule" and "L1 SQL"; reply templates: docs/record-booking-20261128/implementation.md B7 and templates-review.md). Additive.
-- (1) concierge_threads.last_host_at: when the host (or Cassy under host hold) last wrote in the page inbox. Nullable, no default; written by messenger-concierge and host-reply.
-- (2) airbnb_guest_messages: the masked body of an Airbnb guest message, bound to the stay by reservation_id only. Guest turns only (Airbnb e-mails carry no host turn).
--     RLS on, no policy, no anon or authenticated grant. airbnb_guest_message_store_v1 (service_role) is the only writer: false on a duplicate gmail_message_id, on a blocked text
--     (the s_cassy_text_blocked_v1 backstop of 20261215000000), or on a reservation that is not the property's. Deleted after 180 days by guest_retention_nightly_v1.
-- (3) cassy_draft_log + log_cassy_draft_v1: one row per drafted / copied / sent. No guest text and no thread id; label is cut to 40 characters and dropped when it trips the same backstop.
--     Any active named staff role may log; a global hourly cap keeps the table bounded; 180-day purge.
-- (4) s_inbox_recent_raw_v1 (service_role): the five-recent rule. Candidates are the property's stays that are not cancelled (direct booking_inquiries, airbnb_reservations,
--     and guide stays that have no booking behind them), ranked in-house, arriving within 14 days (nearest first), left within the last 7 days (newest first); the first 5 are kept.
--     A thread reaches a stay only through booking_flow.booking_id (Messenger), guide_threads.calendar_event_id (guide) or airbnb_guest_messages.reservation_id (Airbnb): never by name.
--     "Today" is the Manila date. At most 8 turns per thread, newest 8 in time order. The Edge function staff-inbox-recent masks and cuts further.
-- (5) staff_access_allowed: the cleaner role gains 'read_guest_inbox_limited'; every other role is unchanged.
-- (6) reply_templates + list / save / archive RPCs (B7) with airbnb_key, airbnb_schedule, airbnb_live_hash, airbnb_checked_on; seed = the 13 Airbnb quick replies with the approved typo
--     fixes and no PIN or Wi-Fi password (placeholders {door_pin}, {wifi_password}). Body convention: body_messenger null = follows the Airbnb text, '' = no Messenger version;
--     body_airbnb null or '' = no Airbnb version.
-- (7) guest_retention_nightly_v1: also deletes airbnb_guest_messages and cassy_draft_log rows older than 180 days, each in its own block.
-- No begin/commit: the apply runner wraps the file with its ledger row. To undo apply supabase/rollbacks/20261220_cassy_inbox.sql.

do $guard$
declare v_got text;
begin
  if to_regclass('public.airbnb_guest_messages') is not null or to_regclass('public.cassy_draft_log') is not null or to_regclass('public.reply_templates') is not null then
    raise exception 'cassy inbox: already applied (airbnb_guest_messages, cassy_draft_log or reply_templates exists)' using errcode = '55000';
  end if;
  if to_regclass('public.concierge_threads') is null or to_regclass('public.concierge_handoffs') is null or to_regclass('public.guide_threads') is null
     or to_regclass('public.guide_messages') is null or to_regclass('public.airbnb_reservations') is null or to_regclass('public.booking_inquiries') is null
     or to_regclass('public.calendar_events') is null or to_regclass('public.app_settings') is null or to_regclass('public.cassy_lessons') is null then
    raise exception 'cassy inbox: a table this release reads is missing (cassy_lessons 20261215000000 applied?)' using errcode = '55000';
  end if;
  if to_regprocedure('public.s_cassy_text_blocked_v1(text,boolean)') is null or to_regprocedure('public.current_staff_authorized(text,uuid)') is null
     or to_regprocedure('public.current_staff_active(text[])') is null or to_regprocedure('public.manila_today()') is null then
    raise exception 'cassy inbox: s_cassy_text_blocked_v1, current_staff_authorized, current_staff_active or manila_today is missing' using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_got from pg_proc p where p.oid = to_regprocedure('public.staff_access_allowed(text,text,timestamptz,text)');
  if v_got is distinct from 'bebb2297c587d0f2b7298f023cff2f5d' then
    raise exception 'cassy inbox: staff_access_allowed is not the body this release was cut from (md5 %): re-cut it from the live body', v_got using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_got from pg_proc p where p.oid = to_regprocedure('public.guest_retention_nightly_v1()');
  if v_got is distinct from '6e1afedf429fa7699f579fa19c837a3c' then
    raise exception 'cassy inbox: guest_retention_nightly_v1 is not the body this release was cut from (md5 %): re-cut it from the live body', v_got using errcode = '55000';
  end if;
end $guard$;

-- 1. page-inbox host turns -----------------------------------------------------------------------------------------------------------------------
alter table public.concierge_threads add column last_host_at timestamptz;
comment on column public.concierge_threads.last_host_at is 'When the host (or Cassy under host hold) last wrote in this page thread. Null = never recorded. Set by messenger-concierge (echo branch) and host-reply.';

-- 2. Airbnb guest messages -----------------------------------------------------------------------------------------------------------------------
create table public.airbnb_guest_messages (
  id               uuid primary key default gen_random_uuid(),
  property_id      uuid not null,
  reservation_id   uuid not null references public.airbnb_reservations(id) on delete cascade,
  gmail_message_id text not null unique,
  sent_at          timestamptz not null,
  body_masked      text not null check (char_length(body_masked) between 1 and 2000),
  created_at       timestamptz not null default now()
);
create index airbnb_guest_messages_res_sent_idx on public.airbnb_guest_messages (reservation_id, sent_at desc);
create index airbnb_guest_messages_created_idx on public.airbnb_guest_messages (created_at);
comment on table public.airbnb_guest_messages is 'Masked Airbnb guest message text, bound to the stay by reservation_id. Guest turns only. Written by airbnb_guest_message_store_v1 (service_role); read by s_inbox_recent_raw_v1. Deleted after 180 days. No anon or authenticated access.';
alter table public.airbnb_guest_messages enable row level security;
revoke all on table public.airbnb_guest_messages from public, anon, authenticated;
grant select, insert, delete on table public.airbnb_guest_messages to service_role;

create or replace function public.airbnb_guest_message_store_v1(p_property_id uuid, p_reservation_id uuid, p_gmail_message_id text, p_sent_at timestamptz, p_body_masked text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_body text; v_plain text; v_n integer;
begin
  v_body := btrim(coalesce(p_body_masked, ''), E' \t\r\n');
  if p_property_id is null or p_reservation_id is null or nullif(btrim(coalesce(p_gmail_message_id, '')), '') is null or p_sent_at is null or v_body = '' then
    return false;
  end if;
  -- backstop behind the caller's masking, judged on the whole text before it is cut (the same rule as the guest side of a Cassy lesson)
  -- guest text: the words pin / password alone do not block it (a guest asks "what is the wifi password?"; guests do not know our codes). The words are set
  -- aside (shared function untouched), then the text is refused when a code-shaped run sits next to "code", or when one of those words comes with a number
  -- of 4+ digits ("PIN 1234").
  v_plain := regexp_replace(v_body, '\y(pins?|pin[[:space:]-]?codes?|p\.[[:space:]]?i\.[[:space:]]?n|pass[[:space:]-]?codes?|pass[[:space:]-]?words?|passwd)\y', 'x', 'gi');
  if public.s_cassy_text_blocked_v1(v_plain, true)
     or (v_plain is distinct from v_body and public.s_cassy_text_blocked_v1(v_plain, false)) then
    return false;
  end if;
  if not exists (select 1 from public.airbnb_reservations r where r.id = p_reservation_id and r.property_id = p_property_id) then
    return false;
  end if;
  insert into public.airbnb_guest_messages (property_id, reservation_id, gmail_message_id, sent_at, body_masked)
  values (p_property_id, p_reservation_id, btrim(p_gmail_message_id), p_sent_at, left(v_body, 2000))
  on conflict (gmail_message_id) do nothing;
  get diagnostics v_n = row_count;
  return v_n = 1;
end;
$$;

-- 3. Cassy draft log -----------------------------------------------------------------------------------------------------------------------------
create table public.cassy_draft_log (
  id           uuid primary key default gen_random_uuid(),
  at           timestamptz not null default now(),
  user_id      uuid,
  staff_role   text not null,
  channel      text not null check (channel in ('messenger', 'guide', 'airbnb')),
  need         text not null,
  label        text,
  action       text not null check (action in ('drafted', 'copied', 'sent')),
  edited       boolean,
  wait_seconds integer
);
create index cassy_draft_log_at_idx on public.cassy_draft_log (at);
create index cassy_draft_log_user_at_idx on public.cassy_draft_log (user_id, at);
comment on table public.cassy_draft_log is 'One row per Cassy draft drafted / copied / sent. No guest text, no thread id; user_id is the signed-in staff member (only for the per-user hourly cap). Written by log_cassy_draft_v1; deleted after 180 days. No anon or authenticated access.';
alter table public.cassy_draft_log enable row level security;
revoke all on table public.cassy_draft_log from public, anon, authenticated;
grant select, insert, delete on table public.cassy_draft_log to service_role;

create or replace function public.log_cassy_draft_v1(p_channel text, p_need text, p_label text, p_action text, p_edited boolean, p_wait_seconds integer)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_role text;
begin
  if not coalesce(public.current_staff_active(null), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  if p_channel is null or p_channel not in ('messenger', 'guide', 'airbnb') then
    raise exception 'log_cassy_draft_v1: bad channel' using errcode = '22023';
  end if;
  if p_action is null or p_action not in ('drafted', 'copied', 'sent') then
    raise exception 'log_cassy_draft_v1: bad action' using errcode = '22023';
  end if;
  if p_need is null or p_need not in ('none', 'ack', 'reply', 'urgent') then
    raise exception 'log_cassy_draft_v1: bad need' using errcode = '22023';
  end if;
  select p.role into v_role from public.staff_access_profiles p where p.user_id = auth.uid() and p.disabled_at is null;
  if v_role is null then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  -- per-user hourly cap (200 per signed-in user), then the global one: past either the call is dropped, not refused
  if (select count(*) from public.cassy_draft_log l where l.user_id = auth.uid() and l.at > now() - interval '1 hour') >= 200 then
    return;
  end if;
  -- global hourly cap (abuse and size): past it the call is dropped, not refused, so a draft is never blocked by the log
  if (select count(*) from public.cassy_draft_log l where l.at > now() - interval '1 hour') >= 2000 then
    return;
  end if;
  insert into public.cassy_draft_log (user_id, staff_role, channel, need, label, action, edited, wait_seconds)
  values (auth.uid(), v_role, p_channel, p_need,
          case when nullif(btrim(coalesce(p_label, '')), '') is null or public.s_cassy_text_blocked_v1(p_label) then null else left(btrim(p_label), 40) end,
          p_action, p_edited,
          case when p_wait_seconds is null or p_wait_seconds < 0 then null else least(p_wait_seconds, 604800) end);
end;
$$;

-- 4. the five-recent read ------------------------------------------------------------------------------------------------------------------------
create or replace function public.s_inbox_recent_raw_v1(p_property_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  with t as (select public.manila_today() as d),
  direct_stays as (
    select 'b:' || b.id::text as stay_key, 'direct'::text as source, b.id as ref_id, b.checkin_date, b.checkout_date, b.guest_name
      from public.booking_inquiries b
     where b.property_id = p_property_id and b.source = 'direct' and b.status in ('confirmed', 'completed')
  ),
  airbnb_stays as (
    select 'a:' || r.id::text as stay_key, 'airbnb'::text as source, r.id as ref_id, r.checkin_date, r.checkout_date, r.guest_name
      from public.airbnb_reservations r
     where r.property_id = p_property_id and r.source is distinct from 'direct' and r.status in ('confirmed', 'completed') and r.checkin_date is not null and r.checkout_date is not null
  ),
  guide_bound as (
    select gt.id as guide_thread_id, gt.last_staff_at, gt.last_guest_at, ce.id as ce_id, ce.guest_name, ce.checkin_date, ce.checkout_date,
           coalesce(
             (select a.stay_key from airbnb_stays a where a.ref_id = ce.linked_reservation_id),
             (select d.stay_key from direct_stays d
               where ce.uid = 'cascade-direct-' || d.ref_id::text
                  or (ce.source = 'direct' and d.checkin_date = ce.checkin_date and d.checkout_date = ce.checkout_date)
               order by (ce.uid = 'cascade-direct-' || d.ref_id::text) desc, d.stay_key limit 1),
             'g:' || ce.id::text) as stay_key
      from public.guide_threads gt
      join public.calendar_events ce on ce.id = gt.calendar_event_id
     where gt.property_id = p_property_id and ce.property_id = p_property_id and ce.status = 'confirmed'
  ),
  own_guide_stays as (
    select distinct on (g.stay_key) g.stay_key, 'guide'::text as source, g.ce_id as ref_id, g.checkin_date, g.checkout_date, g.guest_name
      from guide_bound g where g.stay_key like 'g:%' order by g.stay_key
  ),
  all_stays as (
    select * from direct_stays union all select * from airbnb_stays union all select * from own_guide_stays
  ),
  ranked as (
    select s.*,
           case when s.checkin_date <= t.d and t.d < s.checkout_date then 1
                when s.checkin_date > t.d and s.checkin_date <= t.d + 14 then 2
                when s.checkout_date <= t.d and s.checkout_date >= t.d - 7 then 3 end as bucket
      from all_stays s cross join t
  ),
  top5 as (
    select r.*, row_number() over (order by r.bucket,
                                   case when r.bucket = 1 then r.checkout_date end asc nulls last,
                                   case when r.bucket = 2 then r.checkin_date end asc nulls last,
                                   case when r.bucket = 3 then r.checkout_date end desc nulls last,
                                   r.stay_key) as rk
      from ranked r where r.bucket is not null
     order by rk limit 5
  ),
  threads as (
    -- Messenger: only through booking_flow.booking_id
    select tp.stay_key, 'messenger'::text as channel, th.psid as thread_ref, th.last_host_at, null::timestamptz as last_guest_at,
           (select count(*) from public.concierge_handoffs h where h.psid = th.psid and h.status = 'open') as open_handoffs,
           (select coalesce(jsonb_agg(x.o order by x.ord), '[]'::jsonb)
              from (select e.ord,
                           jsonb_build_object('id', 'm' || e.ord, 'role', e.v ->> 'role',
                                              'from', case when e.v ->> 'role' = 'guest' then 'guest' else 'host' end,
                                              'text', left(e.v ->> 'text', 2000), 'at', e.v ->> 'at') as o
                      from jsonb_array_elements(case when jsonb_typeof(th.history) = 'array' then th.history else '[]'::jsonb end) with ordinality e(v, ord)
                     where coalesce(e.v ->> 'text', '') <> ''
                     order by e.ord desc limit 8) x) as turns
      from top5 tp
      join public.concierge_threads th on tp.source = 'direct' and (th.booking_flow ->> 'booking_id') = tp.ref_id::text
    union all
    -- guide: only through guide_threads.calendar_event_id
    select tp.stay_key, 'guide'::text, gb.guide_thread_id::text, gb.last_staff_at, gb.last_guest_at, 0::bigint,
           (select coalesce(jsonb_agg(x.o order by x.at, x.id), '[]'::jsonb)
              from (select m.id, m.created_at as at,
                           jsonb_build_object('id', m.id::text, 'role', m.sender, 'from', case when m.sender = 'guest' then 'guest' else 'host' end,
                                              'text', left(m.body, 2000), 'at', m.created_at) as o
                      from public.guide_messages m where m.thread_id = gb.guide_thread_id
                     order by m.created_at desc, m.id desc limit 8) x)
      from top5 tp join guide_bound gb on gb.stay_key = tp.stay_key
    union all
    -- Airbnb: only through airbnb_guest_messages.reservation_id (guest turns only)
    select tp.stay_key, 'airbnb'::text, tp.ref_id::text, null::timestamptz, null::timestamptz, 0::bigint,
           (select coalesce(jsonb_agg(x.o order by x.at, x.id), '[]'::jsonb)
              from (select m.id, m.sent_at as at,
                           jsonb_build_object('id', m.id::text, 'role', 'guest', 'from', 'guest', 'text', left(m.body_masked, 2000), 'at', m.sent_at) as o
                      from public.airbnb_guest_messages m where m.reservation_id = tp.ref_id
                     order by m.sent_at desc, m.id desc limit 8) x)
      from top5 tp where tp.source = 'airbnb'
  ),
  threads_ok as (select * from threads where jsonb_array_length(turns) > 0)
  select jsonb_build_object(
    'ok', true,
    'today', (select d from t),
    'stays', coalesce((
      select jsonb_agg(jsonb_build_object(
               'stay_key', tp.stay_key, 'source', tp.source, 'bucket', tp.bucket,
               'first_name', nullif(split_part(btrim(coalesce(tp.guest_name, '')), ' ', 1), ''),
               'checkin_date', tp.checkin_date, 'checkout_date', tp.checkout_date, 'has_booking', tp.source <> 'guide',
               'threads', th.arr) order by tp.rk)
        from top5 tp
        cross join lateral (select jsonb_agg(jsonb_build_object(
                                     'channel', k.channel, 'thread_ref', k.thread_ref, 'last_host_at', k.last_host_at, 'last_guest_at', k.last_guest_at,
                                     'open_handoffs', k.open_handoffs, 'has_booking', tp.source <> 'guide', 'turns', k.turns) order by k.channel, k.thread_ref) as arr
                              from threads_ok k where k.stay_key = tp.stay_key) th
       where th.arr is not null), '[]'::jsonb));
$$;

-- 5. role map: cleaner gains read_guest_inbox_limited; the rest is byte-identical to 20261112000000 ----------------------------------------------------
create or replace function public.staff_access_allowed(
  p_role text,p_action text,p_disabled_at timestamptz,p_aal text
) returns boolean language sql immutable set search_path='' as $$
  select case
    when p_disabled_at is not null then false
    when p_role in ('owner','admin') then p_action in (
      'manage_staff','approve_payment','read_finance','read_operations','manage_operations',
      'inspect_cleaning','submit_cleaning','manage_inventory','manage_maintenance',
      'manage_privacy','manage_booking','approve_refund','publish_rate_policy','manage_guest_inbox','report_supply'
    )
    when p_role='finance' then p_action in ('approve_payment','read_finance','read_operations','approve_refund')
    when p_role='inspector' then p_action in ('read_operations','inspect_cleaning','submit_cleaning','report_supply')
    when p_role='cleaner' then p_action in ('read_operations','submit_cleaning','report_supply','read_guest_inbox_limited')
    when p_role='laundry' then p_action in ('read_operations','report_supply')
    when p_role='maintenance' then p_action in ('read_operations','manage_maintenance')
    else false end;
$$;
comment on function public.staff_access_allowed(text,text,timestamptz,text) is
  'Role/action matrix for named staff. p_aal is ignored since D-094 (2026-09-13). s110: report_supply (owner, admin, inspector, cleaner, laundry); laundry = read_operations + report_supply only. cassy inbox: read_guest_inbox_limited (cleaner only: the five-recent guest inbox).';

-- 6. reply templates -----------------------------------------------------------------------------------------------------------------------------
create table public.reply_templates (
  id              uuid primary key default gen_random_uuid(),
  property_id     uuid not null,
  title           text not null check (char_length(title) between 1 and 80),
  body_airbnb     text check (char_length(body_airbnb) <= 4000),
  body_messenger  text check (char_length(body_messenger) <= 1900),
  stage           text check (stage in ('asking', 'awaiting_payment', 'booked', 'staying', 'checked_out')),
  lang            text not null default 'en' check (lang in ('en', 'tl', 'bis')),
  sort            integer not null default 0,
  archived_at     timestamptz,
  version         integer not null default 1,
  updated_by      uuid,
  updated_at      timestamptz not null default now(),
  airbnb_key      text unique,
  airbnb_schedule text,
  airbnb_live_hash text,
  airbnb_checked_on date
);
comment on table public.reply_templates is 'Reply templates (the 13 Airbnb quick replies, adapted for Messenger). body_messenger null = follows the Airbnb text, empty = no Messenger version. No PIN or Wi-Fi password: {door_pin} and {wifi_password} are placeholders. Access only through list/save/archive_reply_template_v1.';
alter table public.reply_templates enable row level security;
revoke all on table public.reply_templates from public, anon, authenticated;
grant select, insert, update, delete on table public.reply_templates to service_role;

-- secret kind of a body, or null: the current Wi-Fi password, "PIN" with 4 to 8 digits, a Philippine mobile / GCash number. Compares only; stores and returns nothing of the secret.
create or replace function public.s_reply_template_secret_kind_v1(p_body text)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare v_wifi text;
begin
  if p_body is null or p_body = '' then return null; end if;
  if p_body ~* '\ypin\y[^0-9]{0,8}[0-9]{4,8}' then return 'pin'; end if;
  select a.value #>> '{}' into v_wifi from public.app_settings a where a.key = 'wifi_password';
  if v_wifi is not null and char_length(btrim(v_wifi)) >= 4 and position(btrim(v_wifi) in p_body) > 0 then return 'wifi_password'; end if;
  if p_body ~ '(^|[^0-9])(\+?63|0)[ .-]?9[0-9]{2}[ .-]?[0-9]{3}[ .-]?[0-9]{4}([^0-9]|$)' then return 'account_number'; end if;
  return null;
end;
$$;

-- first placeholder in the body that is not on the closed list, or null
create or replace function public.s_reply_template_unknown_placeholder_v1(p_body text)
returns text
language sql
immutable
set search_path = public, pg_temp
as $$
  select m[1] from regexp_matches(coalesce(p_body, ''), '\{([A-Za-z0-9_]+)\}', 'g') m
   where lower(m[1]) <> all (array['first_name','checkin_date','checkout_date','nights','guests','checkin_time','checkout_time','total','paid','balance','balance_line',
                                   'deposit','booking_link','guide_link','address','maps_link','onground_contact','wifi_name','wifi_password','door_pin','outage_date','outage_times'])
   limit 1;
$$;

create or replace function public.list_reply_templates_v1(p_property_id uuid, p_platform text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  if p_platform is null or p_platform not in ('airbnb', 'messenger') then
    raise exception 'list_reply_templates_v1: platform must be airbnb or messenger' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', x.id, 'title', x.title, 'body', x.body, 'stage', x.stage, 'lang', x.lang, 'sort', x.sort, 'version', x.version,
             'follows_airbnb', x.follows, 'airbnb_key', x.airbnb_key, 'airbnb_schedule', x.airbnb_schedule, 'airbnb_checked_on', x.airbnb_checked_on)
           order by x.sort, x.title, x.id)
      from (select r.*,
                   case when p_platform = 'airbnb' then nullif(r.body_airbnb, '')
                        else case when r.body_messenger is null then nullif(r.body_airbnb, '') else nullif(r.body_messenger, '') end end as body,
                   (p_platform = 'messenger' and r.body_messenger is null) as follows
              from public.reply_templates r where r.property_id = p_property_id and r.archived_at is null) x
     where x.body is not null), '[]'::jsonb);
end;
$$;

create or replace function public.save_reply_template_v1(p_id uuid, p_property_id uuid, p_title text, p_body_airbnb text, p_body_messenger text,
                                                          p_stage text, p_lang text, p_sort integer, p_expected_version integer)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_row public.reply_templates; v_title text; v_air text; v_msg text; v_kind text; v_name text; v_lang text; v_id uuid; v_ver integer;
begin
  if not coalesce(public.current_staff_authorized('manage_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  v_title := btrim(coalesce(p_title, ''));
  v_air := nullif(btrim(coalesce(p_body_airbnb, ''), E' \t\r\n'), '');
  v_msg := case when p_body_messenger is null then null else btrim(p_body_messenger, E' \t\r\n') end;
  v_lang := coalesce(p_lang, 'en');
  if char_length(v_title) not between 1 and 80
     or (v_air is null and coalesce(v_msg, '') = '')
     or char_length(coalesce(v_air, '')) > 4000 or char_length(coalesce(v_msg, '')) > 1900
     or (p_stage is not null and p_stage not in ('asking', 'awaiting_payment', 'booked', 'staying', 'checked_out'))
     or v_lang not in ('en', 'tl', 'bis') then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input');
  end if;
  v_kind := coalesce(public.s_reply_template_secret_kind_v1(v_air), public.s_reply_template_secret_kind_v1(v_msg), public.s_reply_template_secret_kind_v1(v_title));
  if v_kind is not null then
    return jsonb_build_object('ok', false, 'outcome', 'secret_in_text', 'kind', v_kind);
  end if;
  v_name := coalesce(public.s_reply_template_unknown_placeholder_v1(v_air), public.s_reply_template_unknown_placeholder_v1(v_msg), public.s_reply_template_unknown_placeholder_v1(v_title));
  if v_name is not null then
    return jsonb_build_object('ok', false, 'outcome', 'unknown_placeholder', 'name', v_name);
  end if;
  if v_air ~* '\{booking_link\}' then
    return jsonb_build_object('ok', false, 'outcome', 'airbnb_forbidden_placeholder', 'name', 'booking_link');
  end if;
  if p_id is null then
    insert into public.reply_templates (property_id, title, body_airbnb, body_messenger, stage, lang, sort, updated_by)
    values (p_property_id, v_title, v_air, v_msg, p_stage, v_lang, coalesce(p_sort, 0), auth.uid())
    returning id, version into v_id, v_ver;
    return jsonb_build_object('ok', true, 'outcome', 'saved', 'id', v_id, 'version', v_ver);
  end if;
  select * into v_row from public.reply_templates r where r.id = p_id for update;
  if not found or v_row.property_id is distinct from p_property_id then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input');
  end if;
  if p_expected_version is distinct from v_row.version then
    return jsonb_build_object('ok', false, 'outcome', 'version_conflict', 'current', jsonb_build_object(
             'id', v_row.id, 'title', v_row.title, 'body_airbnb', v_row.body_airbnb, 'body_messenger', v_row.body_messenger, 'stage', v_row.stage,
             'lang', v_row.lang, 'sort', v_row.sort, 'version', v_row.version, 'archived', v_row.archived_at is not null));
  end if;
  update public.reply_templates
     set title = v_title, body_airbnb = v_air, body_messenger = v_msg, stage = p_stage, lang = v_lang, sort = coalesce(p_sort, v_row.sort),
         version = v_row.version + 1, updated_by = auth.uid(), updated_at = now()
   where id = p_id
   returning version into v_ver;
  return jsonb_build_object('ok', true, 'outcome', 'saved', 'id', p_id, 'version', v_ver);
end;
$$;

create or replace function public.archive_reply_template_v1(p_id uuid, p_expected_version integer)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_row public.reply_templates;
begin
  select * into v_row from public.reply_templates r where r.id = p_id;
  if not found then
    -- no row to scope the gate to: only an active owner or admin learns that the id is unknown
    if not coalesce(public.current_staff_active(array['owner', 'admin']), false) then
      return jsonb_build_object('ok', false, 'outcome', 'denied');
    end if;
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input');
  end if;
  if not coalesce(public.current_staff_authorized('manage_operations', v_row.property_id), false) then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  select * into v_row from public.reply_templates r where r.id = p_id for update;
  if p_expected_version is distinct from v_row.version then
    return jsonb_build_object('ok', false, 'outcome', 'version_conflict');
  end if;
  update public.reply_templates set archived_at = coalesce(archived_at, now()), version = version + 1, updated_by = auth.uid(), updated_at = now() where id = p_id;
  return jsonb_build_object('ok', true, 'outcome', 'archived');
end;
$$;

-- seed: the 13 Airbnb quick replies (read 2026-11-28). Typos fixed as approved; address, map links, guide link, on-ground phone, Wi-Fi name and times are placeholders; no PIN, no password.
insert into public.reply_templates (property_id, title, body_airbnb, body_messenger, stage, lang, sort, airbnb_key, airbnb_schedule)
values
('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Booking confirmation',
$t$Welcome home to Cascade Hideaway, {first_name}! 🌿 We're so happy to confirm your stay with us — your booking is all set and we're already looking forward to welcoming you! 🏡

Your Stay Details
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}

📍 Address: {address}
• Google Maps: {maps_link}
• Parking: Free roadside parking right in front of the unit

🌿 To help us prepare a smooth and hassle-free arrival for you, may we kindly request the following details for all staying guests:
• Full name of EACH guest
• Booker’s active contact number, in case of emergencies or urgent concerns during your stay

These details will allow us to pre-register your group with village security, coordinate gate access, and ensure we can reach you only if needed. You may send these details here in the chat at your earliest convenience. Once received, we will finalize your smart-lock access and prepare your personal check-in PIN, which will be shared with you as soon as it’s ready, or at least 24 hours before your arrival.

Our goal is to make your arrival seamless, secure, and completely stress-free, so you can simply settle in and enjoy your time at Cascade Hideaway. If there’s anything we can prepare for you before your arrival, or if you need assistance at any time during your stay, please feel free to message us here. We’re always happy to help.

We’re excited to welcome you soon and hope you have a relaxing stay at Cascade Hideaway.

With warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$,
$t$Welcome home to Cascade Hideaway, {first_name}! 🌿 Your payment of {paid} is received and your booking is confirmed. 🏡

Your stay
• Check-in: {checkin_date} from {checkin_time}
• Check-out: {checkout_date} by {checkout_time}
• Guests: {guests}
• Balance: {balance_line}

📍 {address}
• Google Maps: {maps_link}
• Parking: free roadside parking right in front of the unit

To prepare a smooth arrival, may we kindly ask for:
• The full name of EACH guest
• The booker's active contact number, for emergencies during your stay

These let us pre-register your group with village security and arrange gate access. Once received, we will set up your personal check-in PIN and send it here at least 24 hours before you arrive.

If there's anything we can prepare for you, just message us here. 💚
With warm regards, Marifel & The Cascade Team
Hotel Comfort, Home Warmth 💚$t$,
'booked', 'en', 1, 'booking_confirmation', 'Scheduled: immediately after a guest books'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Pre-Arrival Welcome',
$t$Hello {first_name}, 😊 We’re glad that your stay is just around the corner — we’re very excited to welcome you to Cascade Hideaway. ✨

Your unit will be ready for you anytime after {checkin_time} {checkin_date}. We’ve arranged a simple and secure self-check-in process, so your arrival will be smooth, private, and effortless.

📖 Your Welcome Guide Awaits
To help you feel at home even before you arrive, we’ve prepared a thoughtfully curated Welcome Guide — from check-in details to our favorite cafés and hidden gems around GenSan.
🌿 Cascade Hideaway Welcome Guide: {guide_link}
Many guests enjoy browsing it ahead of time — planning where to enjoy their first coffee, or deciding which local spot to explore after settling in.

📍 Helpful Details for Your Arrival
Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you have any questions or requests before your arrival, we’re always just a message away. 🌿 For anything urgent during your journey or upon arrival, please feel free to contact our on-ground support, Ms. Honey Grace {onground_contact} — she’ll be happy to assist you right away.

Thank you once again for choosing Cascade Hideaway. We’re excited to host you soon.

Warm regards,
Marifel & The Cascade Team
Hotel Comfort, Home Warmth 🌿$t$,
null, 'booked', 'en', 2, 'pre_arrival_welcome', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '3.1 Door Code Message',
$t$Hi {first_name}! ☀️ Thank you very much for sending the required details — your stay is now fully verified. 🌿 Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:
🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}
Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
$t$Hi {first_name}! ☀️ Thank you very much for sending the required details — your stay is now fully verified. 🌿 Welcome home to Cascade Hideaway 💚

Below are your self check-in details for a seamless arrival:
🔑 Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of the number you gave us 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}
Wifi Name: {wifi_name}
Wifi Password: {wifi_password}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
'booked', 'en', 3, 'door_code', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '3.2 Last Minute Bookings',
$t$Hi {first_name}! ☀️ Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚 Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:
🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of your registered Airbnb contact number 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
$t$Hi {first_name}! ☀️ Thank you for sending your details so quickly — everything is all set, and we’re ready to welcome you to Cascade Hideaway. 💚 Since you’ll be arriving soon, here’s everything you need for a smooth and stress-free self check-in:

Below are your self check-in details for a seamless arrival:
🔑 Your Smart Lock PIN: {door_pin}
Tip: It’s the last 4 digits of the number you gave us 😊
(You’ll also find a key card on the Cascade keychain with the TV and AC remotes for easy access.)

📖 Welcome Guide (house tips, Wi-Fi, and local recommendations): {guide_link}

📍 Complete Address: {address}
📍 Google Maps (Turn-by-Turn Navigation): {maps_link}

If you need urgent assistance upon arrival or during your stay, please feel free to contact our on-ground partner — they’ll be happy to assist you:
📞 Ms. Honey Grace {onground_contact}
For non-urgent concerns, you may message us anytime here — we’ll respond as soon as possible. 💚

We’re delighted to host you! We wish you a smooth and safe journey going to General Santos City, and a truly relaxing stay here at Cascade Hideaway.
Hotel Comfort, Home Warmth 🌿$t$,
'booked', 'en', 4, 'last_minute', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '4. Midstay Check',
$t$Good Morning {first_name}! 🌿 We hope you’re settling in comfortably and enjoying your time at Cascade Hideaway.

As part of our complimentary service for long-stay guests, we’re happy to offer a free mid-stay refresh tomorrow. This is completely optional and free of charge — you’re welcome to avail of it, or simply let us know if you’d prefer to continue enjoying your privacy.

If you’d like the refresh, we can arrange a convenient time for you. It includes light housekeeping, fresh towels and linens, and replenished toiletries to keep your stay comfortable and refreshed. ✨

If you won’t be around during the cleaning, we kindly recommend securing any valuables and personal belongings beforehand, simply for your peace of mind.

Please let us know what works best for you. We’re always just a message away, and we hope you enjoy the rest of your stay! 💚
Cascade Hideaway 💚 Hotel Comfort. Home Warmth.$t$,
null, 'staying', 'en', 5, 'midstay', 'Scheduled: 4 days after check-in at 9:00 AM'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '5.1 Check Out Reminder',
$t$Good morning, {first_name} 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway.

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check-out time is {checkout_time}, so there’s no rush — please take your time and enjoy a relaxed morning.

As you gather your belongings, we’d be so grateful if you could switch off the lights and AC and leave the space generally tidy. This gives our team enough time to carefully clean and refresh the space for our next guest. Once you’ve checked out, kindly send us a quick message as you set off.

We truly appreciate having you with us and hope the rest of your stay was comfortable. 💚 It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$,
null, 'staying', 'en', 6, 'checkout_reminder', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '5.2 After Departure',
$t$Hi {first_name}, Thank you for choosing to stay with us at Cascade Hideaway 🌿 It was such a pleasure hosting you, and we hope your stay was relaxing, comfortable, and wonderfully worry-free.

When you have time, we’d truly appreciate it if you could leave a brief review and share what stood out for you during your stay (and any gentle suggestions, too). Your thoughtful feedback really matters to us and helps us keep improving. ✨

We look forward to welcoming you back — you’ll always have a home at Cascade.
Warm regards,
Marifel & The Cascade Team 💚$t$,
$t$Hi {first_name}, thank you for staying with us at Cascade Hideaway 🌿 It was a pleasure hosting you, and we hope your stay was relaxing and worry-free.

If you have a minute, a recommendation on our Facebook page would mean a lot to us, and any gentle suggestions are welcome too. ✨

Next time, you can book us directly here: {booking_link}. You'll always have a home at Cascade.
Warm regards, Marifel & The Cascade Team 💚$t$,
'checked_out', 'en', 7, 'after_departure', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Power interruption',
$t$Hi {first_name}! 🌿 We’d just like to give you a quick heads-up that our local electricity provider has scheduled a brief power interruption on {outage_date}:
⏰ {outage_times}

To help keep your stay comfortable, Cascade Hideaway is equipped with an EcoFlow backup power station conveniently located inside the cabinet near the TV. It’s available for essential devices during the interruption period. 😊
✅ WiFi/internet service is expected to remain available
✅ Emergency lighting is also provided during the scheduled outage

The backup station is perfect for charging phones, laptops, fans, lights, and other small essentials. We’ve also prepared a simple guide beside the unit for easy use.

Please don’t hesitate to message us anytime if you need assistance during your stay — we’re always happy to help. 💚$t$,
null, 'staying', 'en', 8, 'block_out', 'Not scheduled (Airbnb name: Block Out)'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Checkout Reminder w/ Next Guest',
$t$Good morning, {first_name}! 🌿 We hope you had a restful night and a wonderful stay here at Cascade Hideaway. 💚

As your stay comes to a close, we want to ensure your departure is as seamless as your arrival. Our standard check out time is at {checkout_time}. There is no rush to leave—please take your time and enjoy a relaxed morning.

As you gather your belongings, we would be SO grateful if you could switch off the lights and AC, and leave the space generally tidy. We always do our best to accommodate late check-outs whenever our schedule allows. Today, however, we’re preparing to welcome another guest, so our team will need the time to carefully clean and refresh the space to the same standard you enjoyed during your stay.

Feel free to drop us a quick message or send a text at {onground_contact} as you set off.

Thank you for treating Cascade Hideaway with such care. It has been a privilege to host you! ☺️
Warmest regards,
Marifel & The Cascade Team 🌿$t$,
null, 'staying', 'en', 9, 'checkout_next_guest', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Guest Review',
$t$Wonderful guest! Communication was smooth, and the space was well cared for. We’d gladly host them again and highly recommend them to other Airbnb hosts. 💚$t$,
'', 'checked_out', 'en', 10, 'guest_review', 'Not scheduled (Airbnb only: your review of the guest)'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Three Guest Underbed',
$t$Hello {first_name}! 😊 Thank you again for your booking. We see that there will be 3 guests staying, so we’ll go ahead and prepare the underbed in advance for the third guest to ensure everyone has a comfortable setup upon arrival.

For your convenience, here’s a quick guide on how the underbed works:
How to Use the Underbed
1. Pull out the underbed gently from underneath the main bed.
2. Lock the wheels once the bed is fully pulled out.
• Make sure the wheel lock is pushed down to lock.
• If you need to move it again, lift the lock up to unlock.
3. Arrange the mattress and linens if needed.

We’ll gladly prepare everything ahead of your arrival so your stay feels effortless and comfortable. We’re looking forward to welcoming you to Cascade Hideaway. 💚$t$,
null, 'booked', 'en', 11, 'three_guest_underbed', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Water Advisory',
$t$Hi {first_name}! 😊 We wanted to give you a quick heads-up about a scheduled water maintenance advisory that may cause low water pressure during your stay.

Since your comfort is always our priority, we’ve thoughtfully prepared five (5) gallons of water for toilet and kitchen use only should the pressure become insufficient. They’re conveniently placed behind the main door.

We hope this little preparation makes your stay a little easier. Please feel free to message us anytime — we’re just a message away! 🌿$t$,
null, 'staying', 'en', 12, 'water_advisory', 'Not scheduled'),

('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Wifi',
$t$Here are the wifi details:
Name: {wifi_name}
Password: {wifi_password}
Let me know if you have any issues connecting.$t$,
null, 'booked', 'en', 13, 'wifi', 'Not scheduled')
on conflict (airbnb_key) do nothing;

-- 7. nightly retention: the body of 20261215000000 plus one block each for the Airbnb messages and the draft log ---------------------------------------
create or replace function public.guest_retention_nightly_v1()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_n integer := 0; v_lessons integer; v_airbnb integer; v_log integer; v_error text;
begin
  perform public.record_job_heartbeat('guest-retention-nightly', 'started');
  begin
    v_n := public.purge_guest_topics_v1();
  exception when others then
    v_error := 'TOPIC_PURGE_FAILED';
  end;
  begin
    delete from public.cassy_lessons where created_at < now() - interval '180 days' and not (status = 'taught' and restored_at is null);
    get diagnostics v_lessons = row_count;
  exception when others then
    v_error := coalesce(v_error, 'LESSON_PURGE_FAILED');
  end;
  begin
    delete from public.airbnb_guest_messages where created_at < now() - interval '180 days';
    get diagnostics v_airbnb = row_count;
  exception when others then
    v_error := coalesce(v_error, 'AIRBNB_MESSAGE_PURGE_FAILED');
  end;
  begin
    delete from public.cassy_draft_log where at < now() - interval '180 days';
    get diagnostics v_log = row_count;
  exception when others then
    v_error := coalesce(v_error, 'DRAFT_LOG_PURGE_FAILED');
  end;
  if v_error is not null then
    perform public.record_job_heartbeat('guest-retention-nightly', 'failed', v_error);
    return -1;
  end if;
  perform public.record_job_heartbeat('guest-retention-nightly', 'succeeded');
  return v_n + v_lessons + v_airbnb + v_log;
end;
$$;

-- 8. grants (restated in full, ML-21) ------------------------------------------------------------------------------------------------------------
revoke all on function public.airbnb_guest_message_store_v1(uuid, uuid, text, timestamptz, text) from public, anon, authenticated, service_role;
grant execute on function public.airbnb_guest_message_store_v1(uuid, uuid, text, timestamptz, text) to service_role;
revoke all on function public.s_inbox_recent_raw_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.s_inbox_recent_raw_v1(uuid) to service_role;
revoke all on function public.log_cassy_draft_v1(text, text, text, text, boolean, integer) from public, anon, authenticated, service_role;
grant execute on function public.log_cassy_draft_v1(text, text, text, text, boolean, integer) to authenticated;
revoke all on function public.staff_access_allowed(text, text, timestamptz, text) from public, anon, authenticated, service_role;
grant execute on function public.staff_access_allowed(text, text, timestamptz, text) to service_role;
revoke all on function public.s_reply_template_secret_kind_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.s_reply_template_unknown_placeholder_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.list_reply_templates_v1(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.list_reply_templates_v1(uuid, text) to authenticated;
revoke all on function public.save_reply_template_v1(uuid, uuid, text, text, text, text, text, integer, integer) from public, anon, authenticated, service_role;
grant execute on function public.save_reply_template_v1(uuid, uuid, text, text, text, text, text, integer, integer) to authenticated;
revoke all on function public.archive_reply_template_v1(uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.archive_reply_template_v1(uuid, integer) to authenticated;
revoke all on function public.guest_retention_nightly_v1() from public, anon, authenticated, service_role;

comment on function public.airbnb_guest_message_store_v1(uuid, uuid, text, timestamptz, text) is 'Stores one masked Airbnb guest message bound to a reservation of the property. False on a duplicate gmail_message_id, a blocked text (pin, password, 4+ digit code) or an unknown reservation. service_role only.';
comment on function public.s_inbox_recent_raw_v1(uuid) is 'Honey inbox, raw: the five-recent stays (in-house, arriving within 14 days, left within 7 days; Manila today) with their bound threads (booking_flow.booking_id, guide_threads.calendar_event_id, airbnb_guest_messages.reservation_id; never by name), at most 8 turns per thread. service_role only; staff-inbox-recent masks and cuts it.';
comment on function public.log_cassy_draft_v1(text, text, text, text, boolean, integer) is 'Logs one Cassy draft event (drafted, copied or sent) without guest text. Any active named staff role; 42501 otherwise, 22023 on a bad channel, need or action.';
comment on function public.list_reply_templates_v1(uuid, text) is 'Reply templates for one platform (airbnb or messenger), not archived, with the Airbnb body as the Messenger fallback (follows_airbnb). Staff with read_operations on the property.';
comment on function public.save_reply_template_v1(uuid, uuid, text, text, text, text, text, integer, integer) is 'Creates (p_id null) or updates a reply template. Owner or admin. Outcomes: saved, version_conflict, secret_in_text, unknown_placeholder, airbnb_forbidden_placeholder, invalid_input, denied.';
comment on function public.archive_reply_template_v1(uuid, integer) is 'Archives a reply template at the expected version. Owner or admin. Outcomes: archived, version_conflict, invalid_input, denied.';
comment on function public.guest_retention_nightly_v1() is 'S96 + cassy lessons + cassy inbox: nightly (pg_cron guest-retention-nightly) purge of guest topics (365 days), lessons never taught or since restored, Airbnb guest messages and the Cassy draft log (180 days each) with started / succeeded / failed heartbeats; returns rows deleted, or -1 after a failure.';
