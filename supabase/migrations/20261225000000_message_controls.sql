-- Staff 3.4.70 guest-message controls (D-451, D-454, D-456). Contract: docs/command-centre-20261201/CONTRACT.md sections 1 and 3. The app shows and sets; the server decides and sends.
--  (1) guest_message_log.message_key CHECK also accepts 'tpl:<reply_templates.id>' (an editable template is a message). The built-in list is unchanged. Validated, not NOT VALID.
--  (2) four tables, RLS on, no client grant (service_role select/insert/update): message_settings (per property and key: mode, anchor, offset, hour, window, text source),
--      message_skips, message_hand_sends, message_pause. App access only through the RPCs below. message_settings is seeded with today's rules, so the schedule reproduces
--      20261222000000 exactly; a property without rows falls back to the same defaults (message_setting_defaults_v1), so a new property behaves the same.
--  (3) ONE schedule: guest_message_schedule_v1(p_now, p_from, p_to) is the only place a due time is computed. due_guest_messages_v2(p_now) returns what the sender may act on now
--      (mode auto or remind). due_guest_messages_v1(p_now) keeps its signature, grants and result set: select from v2 where mode = 'auto' and text_source = 'builtin' and the key is not a
--      'tpl:' key (ruling 7: the old sender, live until the new one deploys and again after a sender-only rollback, never sees a template row).
--  (4) eight app RPCs (authenticated, gate current_staff_authorized('manage_operations') inside, 42501 otherwise): guest_timeline_v1, messages_upcoming_v1, message_settings_list_v1,
--      message_setting_save_v1, message_skip_v1, message_unskip_v1, messages_pause_v1, message_sent_by_hand_v1. None of them sends anything.
--  (5) internal helpers, no grants (the definer functions call them as owner): message_setting_defaults_v1, message_auto_refusal_v1, message_pause_blocks_v1,
--      message_caller_property_v1, message_states_v1.
-- Never automatic (contract section 3, one helper message_auto_refusal_v1 used by the save RPC, the list and the schedule): door_code_offer, declined, mid_stay, a template whose text holds
-- {door_pin} or {wifi_password}, a template with no Messenger version, the guest review template (reply_templates.airbnb_key 'guest_review'), a missing or archived template, a built-in message
-- that follows a template whose row is gone (template_id set null by the foreign key: 'template_missing').
-- The schedule downgrades such a row from auto to remind. door_code_offer stays automatic in the schedule exactly as today (parity with v1: it is a fixed built-in rule, never settable).
-- Rulings built here (CONTRACT.md, 2026-12-01): 1 and 13 'I sent it' also on not_sent_window_passed and skipped_paused rows (it only records); 2 mid_stay is a by_hand row in message_states_v1 only
-- (never in the schedule, v2 or v1), markable from check-in day through checkout day (Manila); 7 v1 as above; 8 a door code row logged 'card offered' is state sent, 'Offered to Finance', never markable;
-- 9 states use v2's never-back-send gate (due_at < settings updated_at = not_sent_window_passed, 'Changed after its time: not sent', markable); 10 anchor 'confirmed' is refused by the save RPC for every key
-- except confirmation (bookings carry no confirmed_at; updated_at moves on every edit); 11 held rows (host handling, open complaint) stay markable: the host may have sent it themself;
-- 12 a template with no Messenger version is downgraded to remind for every booking, with or without an e-mail (safer than an e-mail check).
-- Known differences, accepted: (a) the new confirmation rule is due_at = booking updated_at <= p_now, the 20261222 rule is updated_at > p_now - 48 h; they differ only for a p_now BEFORE a booking's updated_at
-- (a past hour queried after a booking edit). The live sender (p_now = now()) and a future-hour parity run never see it; the test records it. (b) This migration is one-shot: it is not re-runnable
-- (create table without if not exists). The guard also accepts this release's own v1 md5 only so a manual replay stops at the first create table (42P07) instead of at the guard.
-- New body md5s (md5 of replace(prosrc, chr(13), '')):
--   due_guest_messages_v1 44845b82d3e6f021c91f330d6f110380 | due_guest_messages_v2 5317a0a8c2c5588d85a2ee1ebada2750 | guest_message_schedule_v1 10b4b67aacf974d3b392093f5b8db1d4 | message_setting_defaults_v1 c08bcdc4a1770525fccc6ec8ae883929 | message_auto_refusal_v1 a97d7600b8eb0d8876612ef23215d202
--   message_pause_blocks_v1 05875d9d369333e90579580e4b40478c | message_caller_property_v1 132d28adf13182452e0c37a3cce113d5 | message_states_v1 b67e54569017e32e73a4db116332adfb | guest_timeline_v1 880d003c67c2e59c2630ca81ea6f7a59 | messages_upcoming_v1 fef9ddbc43a25d51038f875adcfee5f3
--   message_settings_list_v1 9707fa96db732d58c8dd5719c6df16a9 | message_setting_save_v1 d4e3296b8df052a91b652dfac2ab5dbf | message_skip_v1 9a0b449eb830d51370f1913dcd86caeb | message_unskip_v1 1d6324c2d484662b4b98bdfb2ff5eb29 | messages_pause_v1 5afd6f8504f6af6299023db9a28a663c | message_sent_by_hand_v1 2431915743487ae9bbf88f622cc4b0d0
-- Rollback: supabase/rollbacks/20261225_message_controls.sql (restores the 20261222 due_guest_messages_v1 body and the 20261205 key check; drops the new functions and tables).
-- Apply notes: no pg_net, no cron, no heartbeat change. The old guest-messages function keeps working on v1 until the new one deploys.


-- 0. guard: due_guest_messages_v1 is the live body or this release's own (55000 if it moved since) --------------------------------------------------------------
do $g$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.due_guest_messages_v1(timestamptz)');
  if v_md5 is distinct from '50b14b2c37847095fb33678ea1b81268' and v_md5 is distinct from '44845b82d3e6f021c91f330d6f110380' then
    raise exception 'message_controls: public.due_guest_messages_v1(timestamptz) is not the body this release was cut from (md5 %)', v_md5 using errcode = '55000';
  end if;
  if to_regclass('public.reply_templates') is null or to_regclass('public.properties') is null or to_regclass('public.booking_inquiries') is null then
    raise exception 'message_controls: reply_templates, properties or booking_inquiries is missing' using errcode = '55000';
  end if;
end $g$;

-- 1. the key check: built-in list OR a template key ----------------------------------------------------------------------------------------------------------
alter table public.guest_message_log drop constraint guest_message_log_message_key_check;
alter table public.guest_message_log add constraint guest_message_log_message_key_check
  check (message_key = any (array['confirmation', 'pre_arrival', 'door_code', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined'])
         or message_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

-- 2. tables ---------------------------------------------------------------------------------------------------------------------------------------------------
create table public.message_settings (
  property_id  uuid not null references public.properties(id),
  message_key  text not null
    check (message_key = any (array['confirmation', 'pre_arrival', 'door_code', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined'])
           or message_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
  mode         text not null check (mode in ('auto', 'remind', 'by_hand')),
  anchor       text not null check (anchor in ('confirmed', 'before_checkin', 'checkin_day', 'after_checkin', 'checkout_day', 'after_checkout')),
  day_offset   smallint not null check (day_offset between 0 and 30),
  hour         smallint not null check (hour between 0 and 23),
  window_hours smallint not null check (window_hours between 1 and 12),
  text_source  text not null check (text_source in ('builtin', 'template')),
  template_id  uuid references public.reply_templates(id) on delete set null,
  version      integer not null default 1 check (version >= 1),
  updated_by   uuid,
  updated_at   timestamptz not null default now(),
  primary key (property_id, message_key),
  check (text_source = 'builtin' or message_key like 'tpl:%' or message_key in ('pre_arrival', 'checkout_reminder', 'after_departure'))
);
comment on table public.message_settings is 'Per property and message: mode (auto sends, remind posts a card, by_hand nothing), when (anchor, day offset, hour, window) and the text source. Written only by message_setting_save_v1. updated_at gates back-sends: the schedule never returns a row whose due time is before it. The seed carries epoch so the seeded rules behave exactly as 20261222.';

create table public.message_skips (
  booking_id  uuid not null references public.booking_inquiries(id),
  message_key text not null
    check (message_key = any (array['confirmation', 'pre_arrival', 'door_code', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined'])
           or message_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
  skipped_by  uuid,
  skipped_at  timestamptz not null default now(),
  primary key (booking_id, message_key)
);
comment on table public.message_skips is 'Staff skipped this message for this booking. Undo deletes the row, only while the message has no guest_message_log row. Written only by message_skip_v1 / message_unskip_v1. door_code_offer is stored under its log key door_code.';

create table public.message_hand_sends (
  booking_id  uuid not null references public.booking_inquiries(id),
  message_key text not null
    check (message_key = any (array['confirmation', 'pre_arrival', 'door_code', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined'])
           or message_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
  sent_by     uuid,
  sent_at     timestamptz not null default now(),
  note        text check (char_length(note) <= 200),
  primary key (booking_id, message_key)
);
comment on table public.message_hand_sends is 'Staff marked this message as sent by hand. Never touches guest_message_log (the sender''s once-only lock stays the sender''s). Written only by message_sent_by_hand_v1.';

create table public.message_pause (
  property_id uuid primary key references public.properties(id),
  paused_at   timestamptz,
  resumed_at  timestamptz,
  updated_by  uuid
);
comment on table public.message_pause is 'One row per property. Paused = paused_at is not null and (resumed_at is null or resumed_at < paused_at). Written only by messages_pause_v1. Only the latest pause period is kept.';

alter table public.message_settings   enable row level security;
alter table public.message_skips      enable row level security;
alter table public.message_hand_sends enable row level security;
alter table public.message_pause      enable row level security;
revoke all on table public.message_settings   from public, anon, authenticated;
revoke all on table public.message_skips      from public, anon, authenticated;
revoke all on table public.message_hand_sends from public, anon, authenticated;
revoke all on table public.message_pause      from public, anon, authenticated;
grant select, insert, update on table public.message_settings   to service_role;
grant select, insert, update on table public.message_skips      to service_role;
grant select, insert, update on table public.message_hand_sends to service_role;
grant select, insert, update on table public.message_pause      to service_role;

-- 3. defaults (today's rules) and the seed --------------------------------------------------------------------------------------------------------------------
-- confirmation: its 48 h rule and has_prev stay in code, only the mode is settable (hour and window here are placeholders the schedule ignores).
create or replace function public.message_setting_defaults_v1()
 returns table(message_key text, mode text, anchor text, day_offset smallint, hour smallint, window_hours smallint, text_source text)
 language sql
 immutable security definer
 set search_path to ''
as $function$
  select * from (values
    ('confirmation'::text,      'auto'::text, 'confirmed'::text,      0::smallint,  0::smallint, 12::smallint, 'builtin'::text),
    ('pre_arrival'::text,       'auto'::text, 'before_checkin'::text, 2::smallint, 15::smallint,  6::smallint, 'builtin'::text),
    ('checkout_reminder'::text, 'auto'::text, 'checkout_day'::text,   0::smallint,  9::smallint,  3::smallint, 'builtin'::text),
    ('after_departure'::text,   'auto'::text, 'checkout_day'::text,   0::smallint, 16::smallint,  6::smallint, 'builtin'::text)
  ) v(message_key, mode, anchor, day_offset, hour, window_hours, text_source);
$function$;
revoke all on function public.message_setting_defaults_v1() from public, anon, authenticated, service_role;

insert into public.message_settings (property_id, message_key, mode, anchor, day_offset, hour, window_hours, text_source, template_id, version, updated_by, updated_at)
select p.id, d.message_key, d.mode, d.anchor, d.day_offset, d.hour, d.window_hours, d.text_source, null, 1, null, 'epoch'::timestamptz
  from public.properties p
 cross join public.message_setting_defaults_v1() d
on conflict (property_id, message_key) do nothing;

-- 4. helpers --------------------------------------------------------------------------------------------------------------------------------------------------
-- Why a message may not be automatic, or null. One place: the save RPC, the settings list and the schedule all call it (ML-10).
create or replace function public.message_auto_refusal_v1(p_property_id uuid, p_key text, p_template_id uuid, p_text_source text)
 returns text
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_tid uuid;
  v_t   record;
begin
  if p_key in ('door_code', 'door_code_offer') then return 'door_code_offer'; end if;
  if p_key = 'declined' then return 'declined'; end if;
  if p_key = 'mid_stay' then return 'mid_stay'; end if;
  v_tid := coalesce(p_template_id,
                    case when p_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then substr(p_key, 5)::uuid end);
  -- a built-in message that follows a template whose row is gone (template_id is set null by the foreign key) has no text: never automatic (S12)
  if v_tid is null then return case when p_text_source = 'template' then 'template_missing' end; end if;
  select r.property_id, r.archived_at, r.body_airbnb, r.body_messenger, r.airbnb_key into v_t from public.reply_templates r where r.id = v_tid;
  if not found or v_t.property_id is distinct from p_property_id or v_t.archived_at is not null then return 'template_missing'; end if;
  if coalesce(v_t.body_airbnb, '') ~* '\{(door_pin|wifi_password)\}' or coalesce(v_t.body_messenger, '') ~* '\{(door_pin|wifi_password)\}' then return 'secret_placeholder'; end if;
  if v_t.airbnb_key = 'guest_review' then return 'guest_review'; end if;
  -- ruling 12: no Messenger version = remind for EVERY booking, with or without an e-mail (safer than checking the booking's e-mail per row)
  if v_t.body_messenger = '' then return 'no_messenger_version'; end if;
  return null;
end;
$function$;
revoke all on function public.message_auto_refusal_v1(uuid, text, uuid, text) from public, anon, authenticated, service_role;

-- Does the property's pause stop this row? Paused now: stops automatic rows (remind cards still go). A finished pause: stops every row whose due time lay inside it (never back-sent).
create or replace function public.message_pause_blocks_v1(p_property_id uuid, p_due_at timestamptz, p_mode text)
 returns boolean
 language sql
 stable security definer
 set search_path to ''
as $function$
  select coalesce((
    select case
             when z.paused_at is null then false
             when z.resumed_at is null or z.resumed_at < z.paused_at then p_mode = 'auto'
             else p_due_at >= z.paused_at and p_due_at < z.resumed_at
           end
      from public.message_pause z
     where z.property_id = p_property_id), false);
$function$;
revoke all on function public.message_pause_blocks_v1(uuid, timestamptz, text) from public, anon, authenticated, service_role;

-- The caller's one property: their single staff_property_access row; an owner with none, the single active property. Null when there is none or it is ambiguous.
create or replace function public.message_caller_property_v1()
 returns uuid
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_ids uuid[];
begin
  if auth.uid() is null then return null; end if;
  select array_agg(distinct a.property_id) into v_ids from public.staff_property_access a where a.user_id = auth.uid();
  if coalesce(cardinality(v_ids), 0) = 1 then return v_ids[1]; end if;
  if coalesce(cardinality(v_ids), 0) = 0
     and exists (select 1 from public.staff_access_profiles p where p.user_id = auth.uid() and p.role = 'owner') then
    select array_agg(x.id) into v_ids from public.properties x where x.is_active;
    if coalesce(cardinality(v_ids), 0) = 1 then return v_ids[1]; end if;
  end if;
  return null;
end;
$function$;
revoke all on function public.message_caller_property_v1() from public, anon, authenticated, service_role;

-- 5. the one schedule ----------------------------------------------------------------------------------------------------------------------------------------
-- Rows for confirmed direct bookings whose [due_at, window_end) meets [p_from, p_to). Every chain rule of 20261222 is kept (has_prev, has_next, the pre_arrival "confirmation inside 48 h" skip,
-- the confirmation 48 h rule, the door-code ID-on-file rule). `mode` is the effective mode: a setting of auto that section 3 forbids is returned as remind. logged_* is the guest_message_log row
-- (door_code_offer logs as door_code), skipped / hand_sent_at the staff rows, paused the property's pause state now.
create or replace function public.guest_message_schedule_v1(p_now timestamp with time zone, p_from timestamp with time zone, p_to timestamp with time zone)
 returns table(property_id uuid, booking_id uuid, message_key text, due_at timestamp with time zone, window_end timestamp with time zone, mode text, text_source text,
               template_id uuid, logged_status text, logged_channel text, logged_detail text, skipped boolean, paused boolean, hand_sent_at timestamp with time zone)
 language sql
 stable security definer
 set search_path to ''
as $function$
  with t as (select (p_now at time zone 'Asia/Manila')::date as d),
  b as (
    select bi.id, bi.property_id, bi.checkin_date, bi.checkout_date, bi.updated_at, bi.guest_id,
           -- D-290, direct chains (same guest_id, confirmed direct, one ends the day the other starts). has_next: another
           -- booking of this guest starts the day this one ends. has_prev: one ends the day this one starts and was made
           -- first. A chain that cannot be proven (no guest_id, no submitted_at) behaves as before.
           exists (select 1 from public.booking_inquiries n
                    where n.id <> bi.id and bi.guest_id is not null and n.guest_id = bi.guest_id
                      and n.property_id = bi.property_id and n.status = 'confirmed' and n.source = 'direct'
                      and n.checkin_date = bi.checkout_date) as has_next,
           exists (select 1 from public.booking_inquiries p
                    where p.id <> bi.id and bi.guest_id is not null and p.guest_id = bi.guest_id
                      and p.property_id = bi.property_id and p.status = 'confirmed' and p.source = 'direct'
                      and p.checkout_date = bi.checkin_date and p.submitted_at < bi.submitted_at) as has_prev
      from public.booking_inquiries bi
     where bi.status = 'confirmed'
       and bi.source = 'direct'
       and bi.checkout_date >= (p_from at time zone 'Asia/Manila')::date - 31
  ), cfg as (
    -- the four built-in rules: the saved row, else the default (epoch = never gates a back-send)
    select bp.property_id, d.message_key,
           coalesce(ms.mode, d.mode) as mode, coalesce(ms.anchor, d.anchor) as anchor,
           coalesce(ms.day_offset, d.day_offset)::int as day_offset, coalesce(ms.hour, d.hour)::int as hour,
           coalesce(ms.window_hours, d.window_hours)::int as window_hours,
           coalesce(ms.text_source, d.text_source) as text_source, ms.template_id,
           coalesce(ms.updated_at, 'epoch'::timestamptz) as cfg_at
      from (select distinct b.property_id from b) bp
     cross join public.message_setting_defaults_v1() d
      left join public.message_settings ms on ms.property_id = bp.property_id and ms.message_key = d.message_key
    union all
    -- editable templates: only a saved row makes one a message
    select ms.property_id, ms.message_key, ms.mode, ms.anchor, ms.day_offset::int, ms.hour::int, ms.window_hours::int, ms.text_source, ms.template_id, ms.updated_at
      from public.message_settings ms
     where ms.message_key like 'tpl:%'
       and ms.property_id in (select b.property_id from b)
  ), slot as (
    select b.id, b.property_id, c.message_key, c.mode as cfg_mode, c.text_source as cfg_text_source, c.template_id as cfg_template_id, c.cfg_at,
           case
             when c.message_key = 'confirmation' then b.updated_at
             when c.anchor = 'confirmed' then b.updated_at + c.day_offset * interval '1 day'
             else ((case c.anchor
                      when 'before_checkin' then b.checkin_date - c.day_offset
                      when 'checkin_day' then b.checkin_date
                      when 'after_checkin' then b.checkin_date + c.day_offset
                      when 'checkout_day' then b.checkout_date
                      else b.checkout_date + c.day_offset
                    end) + c.hour * interval '1 hour') at time zone 'Asia/Manila'
           end as due_at,
           case
             when c.message_key = 'confirmation' then b.updated_at + interval '48 hours'
             when c.anchor = 'confirmed' then b.updated_at + c.day_offset * interval '1 day' + c.window_hours * interval '1 hour'
             else (((case c.anchor
                       when 'before_checkin' then b.checkin_date - c.day_offset
                       when 'checkin_day' then b.checkin_date
                       when 'after_checkin' then b.checkin_date + c.day_offset
                       when 'checkout_day' then b.checkout_date
                       else b.checkout_date + c.day_offset
                     end) + c.hour * interval '1 hour') at time zone 'Asia/Manila') + c.window_hours * interval '1 hour'
           end as window_end
      from b
      join cfg c on c.property_id = b.property_id
     where case when c.anchor in ('confirmed', 'before_checkin', 'checkin_day', 'after_checkin') then not b.has_prev else not b.has_next end
       -- confirmation: the stay is not over (20261222 line 62)
       and (c.message_key <> 'confirmation' or b.checkout_date > (select t.d from t))
       -- pre_arrival: skipped when the booking was confirmed inside 48 h of its 14:00 check-in and message 1 already went (20261222 lines 68-71)
       and (c.message_key <> 'pre_arrival' or not exists (
             select 1 from public.guest_message_log lc
              where lc.booking_id = b.id and lc.message_key = 'confirmation'
                and lc.created_at > ((b.checkin_date + time '14:00') at time zone 'Asia/Manila') - interval '48 hours'))
    union all
    -- door_code_offer: fixed built-in rule, ID on file, from 7 days before check-in to the end of check-in day (Manila)
    select b.id, b.property_id, 'door_code_offer'::text, 'auto'::text, 'builtin'::text, null::uuid, 'epoch'::timestamptz,
           ((b.checkin_date - 7) + time '00:00') at time zone 'Asia/Manila',
           ((b.checkin_date + 1) + time '00:00') at time zone 'Asia/Manila'
      from b
     where exists (select 1 from public.guest_profile_details g where g.guest_id = b.guest_id and g.id_on_file)
  )
  select s.property_id, s.id, s.message_key, s.due_at, s.window_end,
         case when s.cfg_mode = 'auto' and s.message_key <> 'door_code_offer'
                   and public.message_auto_refusal_v1(s.property_id, s.message_key, s.cfg_template_id, s.cfg_text_source) is not null
              then 'remind' else s.cfg_mode end as mode,
         s.cfg_text_source, s.cfg_template_id,
         l.status, l.channel, l.detail,
         exists (select 1 from public.message_skips k
                  where k.booking_id = s.id and k.message_key = (case s.message_key when 'door_code_offer' then 'door_code' else s.message_key end)) as skipped,
         exists (select 1 from public.message_pause z
                  where z.property_id = s.property_id and z.paused_at is not null and (z.resumed_at is null or z.resumed_at < z.paused_at)) as paused,
         h.sent_at
    from slot s
    left join public.guest_message_log l
      on l.booking_id = s.id and l.message_key = (case s.message_key when 'door_code_offer' then 'door_code' else s.message_key end)
    left join public.message_hand_sends h
      on h.booking_id = s.id and h.message_key = (case s.message_key when 'door_code_offer' then 'door_code' else s.message_key end)
   where s.due_at < p_to and s.window_end > p_from;
$function$;
revoke all on function public.guest_message_schedule_v1(timestamptz, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function public.guest_message_schedule_v1(timestamptz, timestamptz, timestamptz) to service_role;
comment on function public.guest_message_schedule_v1(timestamptz, timestamptz, timestamptz) is
  'Staff 3.4.70: the one place guest-message due times are computed. Rows for confirmed direct bookings whose window meets [p_from, p_to), with effective mode, text source, log row, staff skip, hand send and the property pause. service_role only.';

-- 5.1 what the sender may act on now -------------------------------------------------------------------------------------------------------------------------
create or replace function public.due_guest_messages_v2(p_now timestamp with time zone DEFAULT now())
 returns table(booking_id uuid, message_key text, mode text, text_source text, template_id uuid)
 language sql
 stable security definer
 set search_path to ''
as $function$
  select s.booking_id, s.message_key, s.mode, s.text_source, s.template_id
    from public.guest_message_schedule_v1(p_now, p_now, p_now + interval '1 microsecond') s
    left join public.message_settings ms on ms.property_id = s.property_id and ms.message_key = s.message_key
   where s.mode in ('auto', 'remind')
     and p_now >= s.due_at
     and p_now <  s.window_end
     and s.logged_status is null
     and not s.skipped
     and s.hand_sent_at is null
     -- turning a message on or moving its time never back-sends
     and s.due_at >= coalesce(ms.updated_at, 'epoch'::timestamptz)
     and not public.message_pause_blocks_v1(s.property_id, s.due_at, s.mode);
$function$;
revoke all on function public.due_guest_messages_v2(timestamptz) from public, anon, authenticated;
grant execute on function public.due_guest_messages_v2(timestamptz) to service_role;
comment on function public.due_guest_messages_v2(timestamptz) is
  'Staff 3.4.70: what guest-messages may act on at p_now: mode auto or remind, window open, no log row, not skipped, not hand-sent, not paused (remind cards still go while paused), never back-sent. service_role only.';

-- 5.2 v1 keeps its signature, grants and result: the automatic, built-in rows of v2 (never a template row: the old sender cannot render one, ruling 7) ------------------------------------------------------------------------------------
create or replace function public.due_guest_messages_v1(p_now timestamp with time zone DEFAULT now())
 returns table(booking_id uuid, message_key text)
 language sql
 stable security definer
 set search_path to ''
as $function$
  select v.booking_id, v.message_key from public.due_guest_messages_v2(p_now) v
   where v.mode = 'auto' and v.text_source = 'builtin' and v.message_key not like 'tpl:%';
$function$;
revoke all on function public.due_guest_messages_v1(timestamptz) from public, anon, authenticated;
grant execute on function public.due_guest_messages_v1(timestamptz) to service_role;

-- 6. the states every screen shows -----------------------------------------------------------------------------------------------------------------------------
-- One vocabulary: sent, sent_by_hand, needs_you, held, next, remind, skipped, skipped_paused, by_hand, not_sent_window_passed. For one booking the log rows the schedule does not
-- cover (declined, a past stay, an Airbnb booking) are added so the timeline shows what really happened. A mid_stay row (by_hand) is added here and nowhere else.
create or replace function public.message_states_v1(p_now timestamp with time zone, p_from timestamp with time zone, p_to timestamp with time zone, p_property_id uuid, p_booking_id uuid DEFAULT NULL::uuid)
 returns table(property_id uuid, booking_id uuid, guest_name text, checkin_date date, checkout_date date, message_key text, title text, state text, at_ts timestamp with time zone,
               channel text, expected boolean, reason text, can_skip boolean, can_undo boolean, can_mark_sent boolean, mode text, due_at timestamp with time zone,
               window_end timestamp with time zone, paused boolean)
 language sql
 stable security definer
 set search_path to ''
as $function$
  with s as (
    -- cfg_at = the settings row's updated_at, the same never-back-send gate due_guest_messages_v2 applies (ruling 9); no saved row = epoch = never gated
    select x.property_id, x.booking_id, x.message_key, x.due_at, x.window_end, x.mode, x.text_source, x.template_id,
           x.logged_status, x.logged_channel, x.logged_detail, x.skipped, x.paused, x.hand_sent_at,
           coalesce(ms.updated_at, 'epoch'::timestamptz) as cfg_at,
           public.message_pause_blocks_v1(x.property_id, x.due_at, x.mode) as blocks
      from public.guest_message_schedule_v1(p_now, p_from, p_to) x
      left join public.message_settings ms on ms.property_id = x.property_id and ms.message_key = x.message_key
     where x.property_id = p_property_id and (p_booking_id is null or x.booking_id = p_booking_id)
  ), mid as (
    -- mid_stay (ruling 2): a by_hand row that only this function knows (never in the schedule, v2 or v1, so v1 stays free of it): from the start of check-in day to the end of
    -- checkout day, Manila. Nothing sends it; staff may mark it sent inside that window.
    select bi.property_id, bi.id as booking_id, 'mid_stay'::text as message_key,
           ((bi.checkin_date + time '00:00') at time zone 'Asia/Manila') as due_at,
           (((bi.checkout_date + 1) + time '00:00') at time zone 'Asia/Manila') as window_end,
           'by_hand'::text as mode, 'builtin'::text as text_source, null::uuid as template_id,
           l.status as logged_status, l.channel as logged_channel, l.detail as logged_detail, false as skipped,
           exists (select 1 from public.message_pause z
                    where z.property_id = bi.property_id and z.paused_at is not null and (z.resumed_at is null or z.resumed_at < z.paused_at)) as paused,
           h.sent_at as hand_sent_at, 'epoch'::timestamptz as cfg_at, false as blocks
      from public.booking_inquiries bi
      left join public.guest_message_log l on l.booking_id = bi.id and l.message_key = 'mid_stay'
      left join public.message_hand_sends h on h.booking_id = bi.id and h.message_key = 'mid_stay'
     where bi.property_id = p_property_id and bi.status = 'confirmed' and bi.source = 'direct'
       and (p_booking_id is null or bi.id = p_booking_id)
       and ((bi.checkin_date + time '00:00') at time zone 'Asia/Manila') < p_to
       and (((bi.checkout_date + 1) + time '00:00') at time zone 'Asia/Manila') > p_from
  ), sm as (
    select * from s union all select * from mid
  ), o as (
    select bi.property_id, l.booking_id,
           (case l.message_key when 'door_code' then 'door_code_offer' else l.message_key end) as message_key,
           null::timestamptz as due_at, null::timestamptz as window_end, null::text as mode, null::text as text_source, null::uuid as template_id,
           l.status as logged_status, l.channel as logged_channel, l.detail as logged_detail, false as skipped, false as paused,
           h.sent_at as hand_sent_at, 'epoch'::timestamptz as cfg_at, false as blocks
      from public.guest_message_log l
      join public.booking_inquiries bi on bi.id = l.booking_id
      left join public.message_hand_sends h on h.booking_id = l.booking_id and h.message_key = l.message_key
     where p_booking_id is not null and l.booking_id = p_booking_id and bi.property_id = p_property_id
       and not exists (select 1 from sm where sm.booking_id = l.booking_id
                          and sm.message_key = (case l.message_key when 'door_code' then 'door_code_offer' else l.message_key end))
  ), m as (
    select * from sm union all select * from o
  ), st as (
    select m.*, bi.guest_name, bi.checkin_date, bi.checkout_date, bi.guest_email,
           lg.created_at as logged_at,
           case
             when m.logged_status = 'sent' then 'sent'
             -- ruling 8: the door code offer is a card to Finance, logged skipped / card_only / 'card offered' by the sender: offered, never needs_you, never markable
             when m.logged_status = 'skipped' and m.logged_detail = 'card offered' then 'sent'
             when m.hand_sent_at is not null then 'sent_by_hand'
             when m.logged_status = 'failed' then 'needs_you'
             when m.logged_status = 'skipped' and m.logged_detail in ('host handling', 'open complaint') then 'held'
             when m.logged_status = 'skipped' and m.logged_detail = 'reminder' then 'remind'
             when m.logged_status = 'skipped' and m.logged_detail like 'recorded offline%' then 'skipped'
             when m.logged_status = 'skipped' and m.logged_channel = 'card_only' then 'needs_you'
             when m.logged_status is not null then 'skipped'
             when m.skipped then 'skipped'
             when m.blocks and p_now >= m.due_at then 'skipped_paused'
             -- ruling 9: due before its setting was saved or moved = v2 never returns it (never back-sent)
             when m.mode in ('auto', 'remind') and m.due_at < m.cfg_at then 'not_sent_window_passed'
             when m.mode = 'by_hand' then 'by_hand'
             when p_now >= m.window_end then 'not_sent_window_passed'
             when m.mode = 'auto' then 'next'
             else 'remind'
           end as msg_state
      from m
      join public.booking_inquiries bi on bi.id = m.booking_id
      left join public.guest_message_log lg
        on lg.booking_id = m.booking_id and lg.message_key = (case m.message_key when 'door_code_offer' then 'door_code' else m.message_key end)
  )
  select st.property_id, st.booking_id, st.guest_name, st.checkin_date, st.checkout_date, st.message_key,
         case st.message_key
           when 'confirmation' then 'Booking confirmation'
           when 'pre_arrival' then 'Before you arrive'
           when 'door_code_offer' then 'Door code offer'
           when 'mid_stay' then 'Mid-stay check'
           when 'checkout_reminder' then 'Check-out reminder'
           when 'after_departure' then 'After you leave'
           when 'declined' then 'Booking declined'
           else coalesce((select r.title from public.reply_templates r
                           where st.message_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and r.id = substr(st.message_key, 5)::uuid), 'Guest message')
         end as title,
         st.msg_state as state,
         case when st.msg_state = 'sent_by_hand' then st.hand_sent_at when st.logged_at is not null then st.logged_at else st.due_at end as at_ts,
         coalesce(st.logged_channel, case when nullif(btrim(coalesce(st.guest_email, '')), '') is not null then 'email' else 'messenger_or_card' end) as channel,
         (st.logged_channel is null) as expected,
         case st.msg_state
           when 'sent' then case when st.logged_detail = 'card offered' then 'Offered to Finance' else null end
           when 'sent_by_hand' then 'Marked as sent by hand'
           when 'needs_you' then case when st.logged_status = 'failed'
                                      then case when st.logged_detail = 'started' then 'Sending did not finish' else 'Sending failed' end
                                      else 'No open chat and no e-mail: please send it' end
           when 'held' then case st.logged_detail when 'host handling' then 'You are handling this chat' else 'Open complaint: please handle it by hand' end
           when 'remind' then 'Reminder: please send this'
           when 'skipped' then case when st.skipped then 'Skipped by staff'
                                    when st.logged_detail like 'recorded offline%' then 'Confirmed in the chat when the booking was recorded'
                                    else 'Skipped' end
           when 'skipped_paused' then 'Skipped while paused'
           when 'by_hand' then 'Not scheduled: you send this one'
           when 'not_sent_window_passed' then case when st.mode in ('auto', 'remind') and st.due_at < st.cfg_at then 'Changed after its time: not sent'
                                                   else 'Not sent: the sending time has passed' end
           else null
         end as reason,
         (st.msg_state in ('next', 'remind') and st.logged_status is null) as can_skip,
         (st.skipped and st.logged_status is null) as can_undo,
         -- "I sent it" only records; nothing sends. Allowed on: failed rows; card-only skips that are not the offline-recorded confirmation or the door code offer, which includes HELD rows
         -- (host handling, open complaint: the host may have sent it themself, ruling 11); rows no sender will ever send (not_sent_window_passed rulings 1 and 9, skipped_paused ruling 13);
         -- remind and by_hand rows whose time has come; mid_stay only from check-in day through checkout day, Manila (ruling 2).
         coalesce(st.hand_sent_at is null and (
            st.logged_status = 'failed'
            or (st.logged_status = 'skipped' and st.logged_channel = 'card_only'
                and coalesce(st.logged_detail, '') not like 'recorded offline%' and coalesce(st.logged_detail, '') <> 'card offered')
            or (st.logged_status is null and not st.skipped and (
                  st.msg_state in ('not_sent_window_passed', 'skipped_paused')
                  or (st.message_key = 'mid_stay' and p_now >= st.due_at and p_now < st.window_end)
                  or (st.message_key <> 'mid_stay' and st.mode in ('remind', 'by_hand') and p_now >= st.due_at and not st.blocks)))), false) as can_mark_sent,
         st.mode, st.due_at, st.window_end, st.paused
    from st;
$function$;
revoke all on function public.message_states_v1(timestamptz, timestamptz, timestamptz, uuid, uuid) from public, anon, authenticated, service_role;

-- 7. app RPCs ---------------------------------------------------------------------------------------------------------------------------------------------------
-- 7.1 one booking's messages
create or replace function public.guest_timeline_v1(p_booking_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_b record;
begin
  select bi.property_id, bi.checkin_date, bi.checkout_date into v_b from public.booking_inquiries bi where bi.id = p_booking_id;
  if not found or not coalesce(public.current_staff_authorized('manage_operations', v_b.property_id), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'key', x.message_key, 'title', x.title, 'state', x.state, 'at', x.at_ts, 'channel', x.channel, 'expected', x.expected, 'reason', x.reason,
             'can_skip', x.can_skip, 'can_undo', x.can_undo, 'can_mark_sent', x.can_mark_sent)
           order by coalesce(x.at_ts, 'infinity'::timestamptz), x.message_key)
      from public.message_states_v1(now(), (v_b.checkin_date - 40)::timestamp at time zone 'Asia/Manila', (v_b.checkout_date + 40)::timestamp at time zone 'Asia/Manila',
                                    v_b.property_id, p_booking_id) x), '[]'::jsonb);
end;
$function$;

-- 7.2 coming up, across bookings (from two days back so a card that needs the staff is still listed)
create or replace function public.messages_upcoming_v1(p_days integer DEFAULT 7)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_prop uuid;
begin
  v_prop := public.message_caller_property_v1();
  if v_prop is null or not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  if p_days is null or p_days not between 1 and 14 then
    raise exception 'p_days must be 1 to 14' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'booking_id', x.booking_id, 'guest_name', x.guest_name, 'checkin_date', x.checkin_date, 'checkout_date', x.checkout_date,
             'key', x.message_key, 'title', x.title, 'state', x.state, 'at', x.at_ts, 'channel', x.channel, 'expected', x.expected, 'reason', x.reason,
             'can_skip', x.can_skip, 'can_undo', x.can_undo, 'can_mark_sent', x.can_mark_sent, 'paused', x.paused)
           order by coalesce(x.at_ts, 'infinity'::timestamptz), x.checkin_date, x.booking_id, x.message_key)
      from public.message_states_v1(now(), now() - interval '2 days', now() + p_days * interval '1 day', v_prop, null) x), '[]'::jsonb);
end;
$function$;

-- 7.3 settings and the pause state
create or replace function public.message_settings_list_v1()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_prop uuid;
  v_z    public.message_pause%rowtype;
begin
  v_prop := public.message_caller_property_v1();
  if v_prop is null or not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  select * into v_z from public.message_pause z where z.property_id = v_prop;
  return jsonb_build_object(
    'property_id', v_prop,
    'paused', coalesce(v_z.paused_at is not null and (v_z.resumed_at is null or v_z.resumed_at < v_z.paused_at), false),
    'paused_at', v_z.paused_at, 'resumed_at', v_z.resumed_at,
    'settings', coalesce((
      select jsonb_agg(jsonb_build_object(
               'key', y.message_key,
               'title', case y.message_key
                          when 'confirmation' then 'Booking confirmation' when 'pre_arrival' then 'Before you arrive'
                          when 'checkout_reminder' then 'Check-out reminder' when 'after_departure' then 'After you leave' when 'mid_stay' then 'Mid-stay check'
                          else coalesce((select r.title from public.reply_templates r where r.id = substr(y.message_key, 5)::uuid), 'Guest message') end,
               'mode', y.mode, 'anchor', y.anchor, 'day_offset', y.day_offset, 'hour', y.hour, 'window_hours', y.window_hours,
               'text_source', y.text_source, 'template_id', y.template_id, 'version', y.version, 'updated_at', y.updated_at,
               'only_mode_settable', y.message_key = 'confirmation',
               'auto_allowed', public.message_auto_refusal_v1(v_prop, y.message_key, y.template_id, y.text_source) is null,
               'auto_why_not', public.message_auto_refusal_v1(v_prop, y.message_key, y.template_id, y.text_source),
               'by_hand_only', y.message_key = 'mid_stay')
             order by (case y.message_key when 'confirmation' then 1 when 'pre_arrival' then 2 when 'checkout_reminder' then 3 when 'after_departure' then 4 when 'mid_stay' then 5 else 6 end), y.message_key)
        from (
          select d.message_key, coalesce(ms.mode, d.mode) as mode, coalesce(ms.anchor, d.anchor) as anchor, coalesce(ms.day_offset, d.day_offset) as day_offset,
                 coalesce(ms.hour, d.hour) as hour, coalesce(ms.window_hours, d.window_hours) as window_hours, coalesce(ms.text_source, d.text_source) as text_source,
                 ms.template_id, coalesce(ms.version, 0) as version, ms.updated_at
            from public.message_setting_defaults_v1() d
            left join public.message_settings ms on ms.property_id = v_prop and ms.message_key = d.message_key
          union all
          -- mid_stay: by hand only (D-451, ruling 2): listed so the screen can say so; never automatic, no timing of its own
          select 'mid_stay'::text, 'by_hand'::text, coalesce(ms.anchor, 'after_checkin'), coalesce(ms.day_offset, 3::smallint), coalesce(ms.hour, 9::smallint),
                 coalesce(ms.window_hours, 3::smallint), 'builtin'::text, null::uuid, coalesce(ms.version, 0), ms.updated_at
            from (select 1) one
            left join public.message_settings ms on ms.property_id = v_prop and ms.message_key = 'mid_stay'
          union all
          select ms.message_key, ms.mode, ms.anchor, ms.day_offset, ms.hour, ms.window_hours, ms.text_source, ms.template_id, ms.version, ms.updated_at
            from public.message_settings ms
           where ms.property_id = v_prop and ms.message_key like 'tpl:%') y), '[]'::jsonb));
end;
$function$;

-- 7.4 save one setting (optimistic version; 40001 on a conflict; 22023 when section 3 refuses 'auto' or an input is wrong)
create or replace function public.message_setting_save_v1(p_key text, p_mode text, p_anchor text, p_day_offset integer, p_hour integer, p_text_source text, p_expected_version integer)
 returns jsonb
 language plpgsql
 volatile security definer
 set search_path to ''
as $function$
declare
  v_prop   uuid;
  v_old    public.message_settings%rowtype;
  v_have   boolean;
  v_def    record;
  v_anchor text;
  v_off    integer;
  v_hour   integer;
  v_src    text;
  v_tid    uuid;
  v_win    integer;
  v_why    text;
  v_ak     text;
  v_new    public.message_settings%rowtype;
begin
  v_prop := public.message_caller_property_v1();
  if v_prop is null or not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  if p_key is null or not (p_key in ('confirmation', 'pre_arrival', 'checkout_reminder', 'after_departure', 'mid_stay', 'door_code', 'door_code_offer', 'declined')
                           or p_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
    raise exception 'message_setting_save_v1: unknown message key' using errcode = '22023';
  end if;
  if p_key in ('door_code', 'door_code_offer', 'declined') then
    -- fixed, never automatic, not settable (section 1.2)
    raise exception 'auto_not_allowed:%', public.message_auto_refusal_v1(v_prop, p_key, null, 'builtin') using errcode = '22023', detail = 'not settable';
  end if;
  if p_mode is null or p_mode not in ('auto', 'remind', 'by_hand') then
    raise exception 'message_setting_save_v1: mode must be auto, remind or by_hand' using errcode = '22023';
  end if;
  if p_key = 'mid_stay' then
    if p_mode = 'auto' then
      raise exception 'auto_not_allowed:mid_stay' using errcode = '22023', detail = 'D-451: the mid-stay message is by hand only';
    end if;
    if p_mode <> 'by_hand' then
      raise exception 'message_setting_save_v1: mid_stay is by_hand only' using errcode = '22023';
    end if;
  end if;

  select * into v_old from public.message_settings s where s.property_id = v_prop and s.message_key = p_key for update;
  v_have := found;
  if (v_have and p_expected_version is distinct from v_old.version) or (not v_have and coalesce(p_expected_version, 0) <> 0) then
    raise exception 'version_conflict' using errcode = '40001', detail = coalesce(v_old.version, 0)::text;
  end if;

  select * into v_def from public.message_setting_defaults_v1() d where d.message_key = p_key;
  if p_key = 'confirmation' or p_key = 'mid_stay' then
    -- only the mode is settable: its timing is in code (confirmation) or none (mid_stay)
    v_anchor := coalesce(v_old.anchor, v_def.anchor, 'after_checkin');
    v_off    := coalesce(v_old.day_offset, v_def.day_offset, 3);
    v_hour   := coalesce(v_old.hour, v_def.hour, 9);
    v_win    := coalesce(v_old.window_hours, v_def.window_hours, 3);
    v_src    := 'builtin';
    v_tid    := null;
  else
    v_anchor := p_anchor;
    v_off    := p_day_offset;
    v_hour   := p_hour;
    v_win    := coalesce(v_old.window_hours, v_def.window_hours, 6);
    v_src    := p_text_source;
    if v_anchor is null or v_anchor not in ('confirmed', 'before_checkin', 'checkin_day', 'after_checkin', 'checkout_day', 'after_checkout') then
      raise exception 'message_setting_save_v1: unknown anchor' using errcode = '22023';
    end if;
    if v_off is null or v_off not between 0 and 30 then
      raise exception 'message_setting_save_v1: day offset must be 0 to 30' using errcode = '22023';
    end if;
    if v_anchor = 'confirmed' then
      -- ruling 10: bookings carry no confirmed_at (updated_at moves on every edit, so the due time would drift); only confirmation keeps its own rule in code
      raise exception 'confirmed_anchor_not_allowed' using errcode = '22023', detail = 'no confirmed_at column yet: the due time would move with every booking edit';
    end if;
    if v_anchor in ('checkin_day', 'checkout_day') and v_off <> 0 then
      raise exception 'message_setting_save_v1: this anchor takes no day offset' using errcode = '22023';
    end if;
    if v_hour is null or v_hour not between 0 and 23 then
      raise exception 'message_setting_save_v1: hour must be 0 to 23' using errcode = '22023';
    end if;
    if v_src is null or v_src not in ('builtin', 'template') then
      raise exception 'message_setting_save_v1: text source must be builtin or template' using errcode = '22023';
    end if;
    if p_key like 'tpl:%' then
      v_src := 'template';
      v_tid := substr(p_key, 5)::uuid;
    elsif v_src = 'template' then
      -- a built-in key that follows its template: the property's template with the matching Airbnb key
      v_ak := case p_key when 'pre_arrival' then 'pre_arrival_welcome' when 'checkout_reminder' then 'checkout_reminder' when 'after_departure' then 'after_departure' end;
      select r.id into v_tid from public.reply_templates r where r.property_id = v_prop and r.airbnb_key = v_ak and r.archived_at is null;
      if v_tid is null then
        raise exception 'message_setting_save_v1: no template for this message' using errcode = '22023';
      end if;
    else
      v_tid := null;
    end if;
  end if;

  if p_mode = 'auto' then
    v_why := public.message_auto_refusal_v1(v_prop, p_key, v_tid, v_src);
    if v_why is not null then
      raise exception 'auto_not_allowed:%', v_why using errcode = '22023';
    end if;
  elsif p_key like 'tpl:%' and public.message_auto_refusal_v1(v_prop, p_key, v_tid, v_src) = 'template_missing' then
    raise exception 'message_setting_save_v1: the template is missing or archived' using errcode = '22023';
  end if;

  if v_have and v_old.mode = p_mode and v_old.anchor = v_anchor and v_old.day_offset = v_off and v_old.hour = v_hour
     and v_old.text_source = v_src and v_old.template_id is not distinct from v_tid then
    return jsonb_build_object('ok', true, 'outcome', 'unchanged', 'key', p_key, 'version', v_old.version);
  end if;

  if v_have then
    update public.message_settings s
       set mode = p_mode, anchor = v_anchor, day_offset = v_off, hour = v_hour, text_source = v_src, template_id = v_tid,
           version = v_old.version + 1, updated_by = auth.uid(), updated_at = now()
     where s.property_id = v_prop and s.message_key = p_key
     returning * into v_new;
  else
    insert into public.message_settings (property_id, message_key, mode, anchor, day_offset, hour, window_hours, text_source, template_id, version, updated_by, updated_at)
    values (v_prop, p_key, p_mode, v_anchor, v_off, v_hour, v_win, v_src, v_tid, 1, auth.uid(), now())
    on conflict (property_id, message_key) do nothing
    returning * into v_new;
    if v_new.message_key is null then
      raise exception 'version_conflict' using errcode = '40001', detail = '1';
    end if;
  end if;
  return jsonb_build_object('ok', true, 'outcome', 'saved', 'key', v_new.message_key, 'version', v_new.version, 'mode', v_new.mode, 'anchor', v_new.anchor,
                            'day_offset', v_new.day_offset, 'hour', v_new.hour, 'text_source', v_new.text_source, 'template_id', v_new.template_id);
end;
$function$;

-- 7.5 skip and undo (only while the message has no log row)
create or replace function public.message_skip_v1(p_booking_id uuid, p_key text)
 returns jsonb
 language plpgsql
 volatile security definer
 set search_path to ''
as $function$
declare
  v_b   record;
  v_key text;
  v_s   record;
  v_n   integer;
begin
  select bi.property_id, bi.checkin_date, bi.checkout_date into v_b from public.booking_inquiries bi where bi.id = p_booking_id;
  if not found or not coalesce(public.current_staff_authorized('manage_operations', v_b.property_id), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  v_key := case p_key when 'door_code' then 'door_code_offer' else p_key end;
  if v_key is null or not (v_key in ('confirmation', 'pre_arrival', 'door_code_offer', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined')
                           or v_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
    raise exception 'message_skip_v1: unknown message key' using errcode = '22023';
  end if;
  select x.* into v_s
    from public.message_states_v1(now(), (v_b.checkin_date - 40)::timestamp at time zone 'Asia/Manila', (v_b.checkout_date + 40)::timestamp at time zone 'Asia/Manila',
                                  v_b.property_id, p_booking_id) x
   where x.message_key = v_key;
  if not found then
    raise exception 'no_such_message' using errcode = '22023';
  end if;
  if exists (select 1 from public.guest_message_log l where l.booking_id = p_booking_id and l.message_key = (case v_key when 'door_code_offer' then 'door_code' else v_key end)) then
    raise exception 'already_logged' using errcode = '22023';
  end if;
  if v_s.state = 'sent_by_hand' then
    raise exception 'already_sent' using errcode = '22023';
  end if;
  if v_s.state = 'skipped' and v_s.can_undo then
    return jsonb_build_object('ok', true, 'outcome', 'already_skipped', 'key', v_key);
  end if;
  if not v_s.can_skip then
    raise exception 'not_skippable' using errcode = '22023', detail = v_s.state;
  end if;
  insert into public.message_skips (booking_id, message_key, skipped_by, skipped_at)
  select p_booking_id, (case v_key when 'door_code_offer' then 'door_code' else v_key end), auth.uid(), now()
   where not exists (select 1 from public.guest_message_log l where l.booking_id = p_booking_id and l.message_key = (case v_key when 'door_code_offer' then 'door_code' else v_key end))
  on conflict (booking_id, message_key) do nothing;
  get diagnostics v_n = row_count;
  if v_n = 0 and not exists (select 1 from public.message_skips k where k.booking_id = p_booking_id and k.message_key = (case v_key when 'door_code_offer' then 'door_code' else v_key end)) then
    raise exception 'already_logged' using errcode = '22023';
  end if;
  return jsonb_build_object('ok', true, 'outcome', 'skipped', 'key', v_key);
end;
$function$;

create or replace function public.message_unskip_v1(p_booking_id uuid, p_key text)
 returns jsonb
 language plpgsql
 volatile security definer
 set search_path to ''
as $function$
declare
  v_prop uuid;
  v_key  text;
  v_log  text;
  v_n    integer;
begin
  select bi.property_id into v_prop from public.booking_inquiries bi where bi.id = p_booking_id;
  if not found or not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  v_key := case p_key when 'door_code_offer' then 'door_code' else p_key end;
  if v_key is null or not (v_key in ('confirmation', 'pre_arrival', 'door_code', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined')
                           or v_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
    raise exception 'message_unskip_v1: unknown message key' using errcode = '22023';
  end if;
  v_log := v_key;
  if exists (select 1 from public.guest_message_log l where l.booking_id = p_booking_id and l.message_key = v_log) then
    raise exception 'already_logged' using errcode = '22023';
  end if;
  delete from public.message_skips k where k.booking_id = p_booking_id and k.message_key = v_key;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'outcome', case when v_n > 0 then 'unskipped' else 'not_skipped' end, 'key', case v_key when 'door_code' then 'door_code_offer' else v_key end);
end;
$function$;

-- 7.6 pause all / resume
create or replace function public.messages_pause_v1(p_paused boolean)
 returns jsonb
 language plpgsql
 volatile security definer
 set search_path to ''
as $function$
declare
  v_prop uuid;
  v_z    public.message_pause%rowtype;
begin
  v_prop := public.message_caller_property_v1();
  if v_prop is null or not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  if p_paused is null then
    raise exception 'messages_pause_v1: p_paused is required' using errcode = '22023';
  end if;
  insert into public.message_pause (property_id) values (v_prop) on conflict (property_id) do nothing;
  select * into v_z from public.message_pause z where z.property_id = v_prop for update;
  if p_paused then
    if not (v_z.paused_at is not null and (v_z.resumed_at is null or v_z.resumed_at < v_z.paused_at)) then
      update public.message_pause z set paused_at = now(), updated_by = auth.uid() where z.property_id = v_prop returning * into v_z;
    end if;
  else
    if v_z.paused_at is not null and (v_z.resumed_at is null or v_z.resumed_at < v_z.paused_at) then
      update public.message_pause z set resumed_at = now(), updated_by = auth.uid() where z.property_id = v_prop returning * into v_z;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'paused', v_z.paused_at is not null and (v_z.resumed_at is null or v_z.resumed_at < v_z.paused_at),
                            'paused_at', v_z.paused_at, 'resumed_at', v_z.resumed_at);
end;
$function$;

-- 7.7 mark a message as sent by hand (never sends)
create or replace function public.message_sent_by_hand_v1(p_booking_id uuid, p_key text, p_note text)
 returns jsonb
 language plpgsql
 volatile security definer
 set search_path to ''
as $function$
declare
  v_b    record;
  v_key  text;
  v_logk text;
  v_s    record;
  v_n    integer;
begin
  select bi.property_id, bi.checkin_date, bi.checkout_date into v_b from public.booking_inquiries bi where bi.id = p_booking_id;
  if not found or not coalesce(public.current_staff_authorized('manage_operations', v_b.property_id), false) then
    raise exception 'staff access denied' using errcode = '42501';
  end if;
  v_key := case p_key when 'door_code' then 'door_code_offer' else p_key end;
  if v_key is null or not (v_key in ('confirmation', 'pre_arrival', 'door_code_offer', 'mid_stay', 'checkout_reminder', 'after_departure', 'declined')
                           or v_key ~ '^tpl:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
    raise exception 'message_sent_by_hand_v1: unknown message key' using errcode = '22023';
  end if;
  if p_note is not null and char_length(p_note) > 200 then
    raise exception 'message_sent_by_hand_v1: note is at most 200 characters' using errcode = '22023';
  end if;
  v_logk := case v_key when 'door_code_offer' then 'door_code' else v_key end;
  select x.* into v_s
    from public.message_states_v1(now(), (v_b.checkin_date - 40)::timestamp at time zone 'Asia/Manila', (v_b.checkout_date + 40)::timestamp at time zone 'Asia/Manila',
                                  v_b.property_id, p_booking_id) x
   where x.message_key = v_key;
  if not found then
    raise exception 'no_such_message' using errcode = '22023';
  end if;
  if v_s.state in ('sent', 'sent_by_hand') then
    raise exception 'already_sent' using errcode = '22023';
  end if;
  if not v_s.can_mark_sent then
    if v_s.mode = 'auto' and v_s.state = 'next' then
      -- the sender still owns it: the app offers Skip there (a skipped_paused row is markable, ruling 13)
      raise exception 'sender_owns_it' using errcode = '22023', detail = v_s.state;
    end if;
    raise exception 'not_allowed' using errcode = '22023', detail = v_s.state;
  end if;
  insert into public.message_hand_sends (booking_id, message_key, sent_by, sent_at, note)
  values (p_booking_id, v_logk, auth.uid(), now(), nullif(btrim(p_note), ''))
  on conflict (booking_id, message_key) do nothing;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    raise exception 'already_sent' using errcode = '22023';
  end if;
  return jsonb_build_object('ok', true, 'outcome', 'sent_by_hand', 'key', v_key);
end;
$function$;

-- 8. grants, restated in full (ML-21) ---------------------------------------------------------------------------------------------------------------------------
revoke all on function public.guest_timeline_v1(uuid)                                      from public, anon, authenticated, service_role;
revoke all on function public.messages_upcoming_v1(integer)                                from public, anon, authenticated, service_role;
revoke all on function public.message_settings_list_v1()                                   from public, anon, authenticated, service_role;
revoke all on function public.message_setting_save_v1(text, text, text, integer, integer, text, integer) from public, anon, authenticated, service_role;
revoke all on function public.message_skip_v1(uuid, text)                                  from public, anon, authenticated, service_role;
revoke all on function public.message_unskip_v1(uuid, text)                                from public, anon, authenticated, service_role;
revoke all on function public.messages_pause_v1(boolean)                                   from public, anon, authenticated, service_role;
revoke all on function public.message_sent_by_hand_v1(uuid, text, text)                    from public, anon, authenticated, service_role;
grant execute on function public.guest_timeline_v1(uuid)                                   to authenticated;
grant execute on function public.messages_upcoming_v1(integer)                             to authenticated;
grant execute on function public.message_settings_list_v1()                                to authenticated;
grant execute on function public.message_setting_save_v1(text, text, text, integer, integer, text, integer) to authenticated;
grant execute on function public.message_skip_v1(uuid, text)                               to authenticated;
grant execute on function public.message_unskip_v1(uuid, text)                             to authenticated;
grant execute on function public.messages_pause_v1(boolean)                                to authenticated;
grant execute on function public.message_sent_by_hand_v1(uuid, text, text)                 to authenticated;

comment on function public.guest_timeline_v1(uuid) is 'Staff 3.4.70: one booking''s guest messages, one object per message (key, title, state, at, channel, expected, reason, can_skip, can_undo, can_mark_sent). manage_operations on the booking''s property; 42501 otherwise. Reads only.';
comment on function public.messages_upcoming_v1(integer) is 'Staff 3.4.70: the same object per message across the caller''s property (from two days back to p_days ahead, 1 to 14), plus booking_id, guest_name, checkin_date, checkout_date and the property pause flag. 42501 without manage_operations. Reads only.';
comment on function public.message_settings_list_v1() is 'Staff 3.4.70: the caller''s property settings (defaults when a message has no saved row, version 0), the pause state, and per row auto_allowed with auto_why_not. 42501 without manage_operations.';
comment on function public.message_setting_save_v1(text, text, text, integer, integer, text, integer) is 'Staff 3.4.70: saves one setting with an optimistic version (40001 on a conflict; version 0 = no saved row). 22023 auto_not_allowed:<reason> where section 3 forbids automatic. 42501 without manage_operations. Sends nothing.';
comment on function public.message_skip_v1(uuid, text) is 'Staff 3.4.70: skip a scheduled message for one booking, only while it has no log row and is next or remind. 42501 without manage_operations. Sends nothing.';
comment on function public.message_unskip_v1(uuid, text) is 'Staff 3.4.70: undo a skip, only while the message has no log row. 42501 without manage_operations.';
comment on function public.messages_pause_v1(boolean) is 'Staff 3.4.70: pause or resume automatic guest messages for the caller''s property. Remind cards still go while paused; rows due during a finished pause are never back-sent. 42501 without manage_operations.';
comment on function public.message_sent_by_hand_v1(uuid, text, text) is 'Staff 3.4.70: record that staff sent a message by hand. Allowed for needs_you and held rows, for not_sent_window_passed and skipped_paused rows, for remind or by_hand rows whose time has passed, and for mid_stay from check-in day through checkout day (Manila); 22023 sender_owns_it while the sender still owns an automatic row. Never sends, never touches guest_message_log.';

-- 9. post-conditions ------------------------------------------------------------------------------------------------------------------------------------------
do $v$
declare
  f text;
begin
  foreach f in array array[
    'public.guest_message_schedule_v1(timestamptz,timestamptz,timestamptz)', 'public.due_guest_messages_v2(timestamptz)', 'public.due_guest_messages_v1(timestamptz)'] loop
    if has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute') or not has_function_privilege('service_role', f, 'execute') then
      raise exception 'message_controls: % grants are wrong (service_role only)', f;
    end if;
  end loop;
  foreach f in array array[
    'public.message_setting_defaults_v1()', 'public.message_auto_refusal_v1(uuid,text,uuid,text)', 'public.message_pause_blocks_v1(uuid,timestamptz,text)',
    'public.message_caller_property_v1()', 'public.message_states_v1(timestamptz,timestamptz,timestamptz,uuid,uuid)'] loop
    if has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'message_controls: % must have no client or service grant', f;
    end if;
  end loop;
  foreach f in array array[
    'public.guest_timeline_v1(uuid)', 'public.messages_upcoming_v1(integer)', 'public.message_settings_list_v1()',
    'public.message_setting_save_v1(text,text,text,integer,integer,text,integer)', 'public.message_skip_v1(uuid,text)', 'public.message_unskip_v1(uuid,text)',
    'public.messages_pause_v1(boolean)', 'public.message_sent_by_hand_v1(uuid,text,text)'] loop
    if has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'message_controls: % grants are wrong (authenticated only)', f;
    end if;
  end loop;
  foreach f in array array['public.message_settings', 'public.message_skips', 'public.message_hand_sends', 'public.message_pause'] loop
    if not (select c.relrowsecurity from pg_class c where c.oid = f::regclass)
       or has_table_privilege('anon', f, 'select') or has_table_privilege('authenticated', f, 'select')
       or not has_table_privilege('service_role', f, 'select') or not has_table_privilege('service_role', f, 'insert') then
      raise exception 'message_controls: table % is not RLS-on and service_role-only', f;
    end if;
  end loop;
  if position('mid_stay' in (select p.prosrc from pg_proc p where p.oid = to_regprocedure('public.due_guest_messages_v1(timestamptz)'))) > 0 then
    raise exception 'message_controls: due_guest_messages_v1 must not mention mid_stay';
  end if;
end $v$;
