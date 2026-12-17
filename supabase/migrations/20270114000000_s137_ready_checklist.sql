-- Session 137 (SQL, Staff app): release s137_ready_checklist_20270114. Ready for the next booking (Lloyd 2026-12-17 "Build them").
-- Contract: Cascade/build-dec17/CONTRACT.md "Database" items 1 to 5 and Addendum A items 7 and 8 (item 6 is the notify-staff-supply edge function, its own PR on
-- codex/cascade-waves-0-1-sol). Addendum A decisions: the cleaner side is cleaner + inspector; no staff member's name on a lock screen (in-app text may name them).
-- Spec: the approved mockup boards (Main, Honey, Request, Admin, Flow, Returning, Ask). Flow.dc.html "Who gets told" decides every push below.
-- NOT APPLIED. Rollback: supabase/rollbacks/20270114_s137_ready_checklist.sql. pgTAP: supabase/tests/database/s137_ready_checklist.sql.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   1. table  staff_stay_marks                     the draft docs v7_today_marks (20261215000000), fixed. RLS on, no policy, no API grant.
--      ADOPTION: production already has that draft, pasted by hand on 2026-12-15 (outside the migration ledger): the table and v7_staff_ctx() plus the four staff_* functions.
--      When they exist with exactly the draft's shape (columns, primary key, one signature per name) this release takes them over: the table and its rows stay,
--      the five functions get the s137 bodies, and the marker keeps each one's v7 definition, grants and comment, so the rollback puts the v7 version back
--      and keeps the table with its rows. Any other shape still refuses.
--      staff  staff_stay_marks_v1(p_stay_key text, p_day date)                        {ok, ticks:{id:true}, answers:{key:'yes'|'no'} (owner, admin), room_ready:{day, at}|null}
--             staff_prep_tick_v1(p_stay_key text, p_item_id text, p_done boolean)    the name and arguments cascade-staff app.js already calls (V7_srv)
--             staff_request_answer_v1(p_stay_key text, p_request_key text, p_answer text)   owner, admin
--             staff_room_ready_v1(p_day date, p_ready boolean)                          owner, admin, cleaner, inspector, maintenance
--             staff_stay_mark_set_v1(p_stay_key text, p_kind text, p_item_key text, p_value text)   the contract's one writer: dispatches to the three above
--             (prep_tick value 'done' or null, answer 'yes'|'no'|null, room_ready item_key = the day, value 'ready' or null).
--      V7_TODO_SQL_ACCESS fixed: public.current_staff_access() returns jsonb {user_id, role, property_ids, disabled, session_current} (20260828000400); v7_staff_ctx reads it
--      directly, search_path ''. An owner with no staff_property_access row (current_staff_authorized lets an owner reach every property) falls back to the first active property.
--      Laundry may now read the marks and tick Prepare (the draft left laundry out). Answers stay owner and admin; room ready stays the roles that clean.
--   2. table  item_requests                         one row per "Request items" send. RLS on, no policy, no API grant.
--      staff  item_request_create_v1(p_property_id uuid, p_stay_key text, p_items jsonb, p_note text)   read_operations (every staff role, laundry included)
--             p_items: 1 to 10 lines [{item_id uuid|null, name text, qty 1..20}]; a catalogue line takes the catalogue name; a free line needs a name (1..80).
--             {ok:true, request_id, push:'now'|'deferred'|'skipped', listed:[name]} or {ok:false, reason: not_authorized | bad_items | bad_stay_key}.
--             Low or out catalogue items go on the shopping list the way supply_remind_v1 does (Request board: "A low or out item you pick still goes on the shopping list"),
--             each through one supply_reminders kind 'staff' row (push_status 'in_request': the request push tells, not a second one) under the same 6-hour per-item rule.
--             One Follow-ups task per request (system_task_open_v1 kind item_request; Admin board: "Each request also sits in Tasks until closed").
--             One push (supply_reminders kind item_request_new): owners and admins plus the other side (laundry asks: cleaner side; cleaner side asks: laundry;
--             anyone else asks: both), never the requester. Skipped (push 'skipped') when every line is a catalogue item already in an earlier request of the last 6 hours
--             whose push was asked for (now or deferred) (Flow board). Lock screen: catalogue names; free-text lines only counted ("plus 2 other items").
--             item_requests_v1(p_property_id uuid, p_scope text 'mine'|'open'|'recent')   read_operations. Owner and admin see every request; others their own plus the open ones.
--             {ok:true, requests:[{id, stay_key, requester_name, requester_role, items, note, status, created_at, resolved_at, resolved_note, is_mine}]}, newest first, 50 at most.
--             item_request_resolve_v1(p_request_id uuid, p_status text 'done'|'cant_get', p_note text)   manage_operations (owner, admin). {ok:true} or {ok:false, reason}.
--             Closes the request's Follow-ups task. Push (kind item_request_resolved): done = the requester and the other side (Flow board); cant_get = the requester only,
--             and the admin's reason stays in the app (lock screen: "Can't get it: see the app.").
--   3. table  stay_prep_answers                     "Anything else for this guest?". RLS on, no policy, no API grant.
--      staff  stay_prep_answer_save_v1(p_property_id uuid, p_stay_key text, p_mode text, p_picks text[], p_details text, p_photo_path text)  read_operations. No push.
--             stay_prep_answers_v1(p_property_id uuid, p_stay_key text)   read_operations. {ok:true, answers:[{id, mode, picks, details, photo_path, answered_by_name, role, created_at, is_mine}]}
--   4. staff  guest_prep_memory_v1(p_property_id uuid, p_stay_key text)    read_operations.
--             {ok:true, returning, vip, last_stay:{arrive, depart}|null, items:[{label, qty|null, source}]}, source last_ticks | last_request | last_answer | preference | default.
--             last_ticks = the catalogue ticks of the last stay only (app keys s:<item uuid> and L:s:<item uuid>, counted once, labelled by the item's name).
--             Every returning guest gets the default 1 chocolate and 2 extra water (lib.js PERKS std). Labels go through staff_redact_v1; no phone, email or ID field is read out.
--   5. REPLACED supply_arrival_v1(date, uuid) (pg_cron supply-arrival-1600, 16:00 Manila the day before a check-in; s136 body, guarded by md5): it now also writes ONE
--             prep_ask row per stay ("What are you preparing for <first name>?"), audience the cleaner side and laundry, which the edge function opens at ?ask=<stay_key>.
--   7. staff  prep_handoff_v1(p_property_id uuid, p_stay_key text, p_kind text 'laundry_ready'|'tell_laundry', p_short text)   (Addendum A item 7)
--             laundry_ready: laundry, owner or admin; push (kind prep_laundry_ready) to the cleaner side only, "Linens and pack ready", the body names what is short.
--             tell_laundry: the cleaner side, owner or admin; p_short required; push (kind prep_tell_laundry) to laundry only.
--             No admin push, no item_requests row, no shopping list. Quiet hours as every staff push (supply_push_due_v1). The same kind for the same stay within
--             10 minutes is one push: {ok:true, push:'now'|'deferred'|'skipped'} or {ok:false, reason: not_authorized | bad_kind | bad_stay_key | bad_short | short_required}.
--   8. table  guest_prep_memory_hidden              a From-last-stay line the owner or admin left out for a guest (guest key + normalised label). RLS on, no policy, no API grant.
--      staff  guest_prep_memory_hide_v1(p_property_id uuid, p_stay_key text, p_label text)     manage_operations (owner, admin). {ok:true} or {ok:false, reason: not_authorized | bad_label | no_guest}
--             guest_prep_memory_unhide_v1(same args)   the undo. guest_prep_memory_v1 omits a hidden line on every later stay of that guest.
--   push      supply_reminders gains kinds item_request_new, item_request_resolved, prep_ask, prep_laundry_ready, prep_tell_laundry and the columns audience_roles, to_user, skip_user, push_title, push_body, request_id.
--             staff_push_role_recipients_v1(p_property_id, p_roles, p_to_user, p_skip_user)  service_role only: the phones of active staff of the property in those roles, plus one person,
--             never skip_user. A phone counts when it holds the notices topic, or the inbox topic for an owner or admin.
--   internal  v7_staff_ctx(), s137_role_v1(), s137_stay_key_v1(text), s137_stay_v1(uuid, text), s137_other_side_v1(text), s137_items_text_v1(jsonb),
--             s137_push_items_text_v1(jsonb), s137_role_label_v1(text), s137_label_norm_v1(text): granted to nobody.
--   marker    table s137_release_objects: every object this release made or took over. On a first run the guard REFUSES if any of them already exists (any signature of a
--             function name, the tables, the supply_reminders columns, constraint and indexes), except the v7 draft objects in their exact draft shape, which are marked
--             adopted with their prior definition. The rollback drops exactly the marker's made objects and restores the adopted ones, so it never drops something older.
--   ends with notify pgrst, 'reload schema'.
-- Lock screen (push_title, push_body): never a staff member's name. A request names the side that asked (s137_role_label_v1), never the person.
--
-- Sides: the cleaner side is the roles cleaner and inspector (the cleaner layout); laundry is the role laundry. No person's name is in this file.
-- Stay key: the app's CS.V7_stayKey, the calendar uid with every character outside [0-9A-Za-z_-] removed, 64 at most (s137_stay_key_v1).

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record; v_found text; v_v7_fns oid[]; v_v7_table boolean;
begin
  for r in select * from (values ('public.properties'), ('public.staff_access_profiles'), ('public.staff_property_access'), ('public.inventory_items'), ('public.inventory_shopping_list'),
                                  ('public.follow_up_tasks'), ('public.calendar_events'), ('public.supply_reminders'), ('public.airbnb_reservations'), ('public.booking_inquiries'),
                                  ('public.guests'), ('public.guest_profile_details'), ('public.staff_push_subscriptions')) t(rel) loop
    if to_regclass(r.rel) is null then raise exception using errcode = '55000', message = 's137: ' || r.rel || ' is missing: apply the earlier releases first'; end if;
  end loop;
  for r in select * from (values ('public.current_staff_authorized(text,uuid)'), ('public.current_staff_access()'), ('public.staff_redact_v1(text)'), ('public.s_inventory_actor_name_v1(uuid)'),
                                  ('public.supply_push_v1(uuid[])'), ('public.supply_push_due_v1(timestamp with time zone)'), ('public.supply_names_v1(text[])'),
                                  ('public.system_task_open_v1(uuid,text,text,text,text,text)'), ('public.manila_today()'), ('public.staff_stay_guest_id_v1(uuid,text,uuid,date,date)'),
                                  ('public.supply_arrival_v1(date,uuid)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 's137: ' || r.sig || ' is missing: apply the earlier releases first'; end if;
  end loop;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'guests' and column_name = 'tier')
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items' and column_name = 'is_optional') then
    raise exception using errcode = '55000', message = 's137: guests.tier or inventory_items.is_optional is missing (s95 and s136 applied?)';
  end if;
  -- Rollback safety: the rollback drops only what s137 made (public.s137_release_objects, section 0b). So on a first run NONE of the objects s137 makes may exist yet
  -- (any signature of its function names, its four tables, its supply_reminders columns, constraint and indexes): the release refuses instead of taking them over.
  -- A second run (the marker is there) goes through: every statement below is if-not-exists or create-or-replace.
  -- The v7 draft objects (docs v7_today_marks, pasted by hand on 2026-12-15) may exist in exactly the draft's shape: they are adopted (marker 0b), not refused.
  perform set_config('s137.first_run', case when to_regclass('public.s137_release_objects') is null then 'on' else 'off' end, true);
  select coalesce(array_agg(o) filter (where o is not null), '{}') into v_v7_fns from unnest(array[to_regprocedure('public.v7_staff_ctx()'),
         to_regprocedure('public.staff_stay_marks_v1(text,date)'), to_regprocedure('public.staff_prep_tick_v1(text,text,boolean)'),
         to_regprocedure('public.staff_request_answer_v1(text,text,text)'), to_regprocedure('public.staff_room_ready_v1(date,boolean)')]::oid[]) o;
  v_v7_table := coalesce(to_regclass('public.staff_stay_marks') is not null
    and (select string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod), ',' order by a.attnum) from pg_attribute a
          where a.attrelid = to_regclass('public.staff_stay_marks') and a.attnum > 0 and not a.attisdropped)
        = 'property_id uuid,stay_key text,kind text,item_key text,value text,updated_by uuid,updated_at timestamp with time zone'
    and exists (select 1 from pg_constraint k where k.conrelid = to_regclass('public.staff_stay_marks') and k.contype = 'p'
                 and pg_get_constraintdef(k.oid) = 'PRIMARY KEY (property_id, stay_key, kind, item_key)'), false);
  if to_regclass('public.s137_release_objects') is null then
    select string_agg(x, ', ' order by x) into v_found from (
      select 'table ' || t as x from unnest(array['staff_stay_marks', 'item_requests', 'stay_prep_answers', 'guest_prep_memory_hidden']) t
       where to_regclass('public.' || t) is not null and not (t = 'staff_stay_marks' and v_v7_table)
      union all
      select distinct 'function ' || p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and not (p.oid = any (v_v7_fns)) and p.proname = any (array['v7_staff_ctx', 'staff_stay_marks_v1', 'staff_prep_tick_v1', 'staff_request_answer_v1', 'staff_room_ready_v1',
             'staff_stay_mark_set_v1', 's137_role_v1', 's137_stay_key_v1', 's137_stay_v1', 's137_other_side_v1', 's137_items_text_v1', 's137_push_items_text_v1', 's137_role_label_v1',
             's137_label_norm_v1', 'staff_push_role_recipients_v1', 'item_request_create_v1', 'item_requests_v1', 'item_request_resolve_v1', 'stay_prep_answer_save_v1',
             'stay_prep_answers_v1', 'guest_prep_memory_v1', 'prep_handoff_v1', 'guest_prep_memory_hide_v1', 'guest_prep_memory_unhide_v1'])
      union all
      select 'column supply_reminders.' || c.column_name from information_schema.columns c
       where c.table_schema = 'public' and c.table_name = 'supply_reminders' and c.column_name in ('audience_roles', 'to_user', 'skip_user', 'push_title', 'push_body', 'request_id')
      union all
      select 'constraint ' || k.conname from pg_constraint k where k.conrelid = 'public.supply_reminders'::regclass and k.conname = 'supply_reminders_push_text_check'
      union all
      select 'index ' || i from unnest(array['supply_reminders_prep_ask_uq', 'supply_reminders_handoff_idx', 'supply_reminders_request_idx']) i where to_regclass('public.' || i) is not null) z;
    if v_found is not null then
      raise exception using errcode = '55000', message = 's137: these exist already and were not made by s137 (no s137_release_objects marker): ' || v_found
        || '. The s137 rollback would drop them, so this release refuses: compare them with s137 and remove or rename them first';
    end if;
  end if;
  -- supply_arrival_v1 is replaced: it must be the s136 body this was cut from, or this release's own body (a second run)
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.supply_arrival_v1(date,uuid)'::regprocedure)
       not in ('e4036face20afa2e2a9cc3221e26f82b', '68c72d97e3977dce115a0e95037d84b3') then
    raise exception using errcode = '55000', message = 's137: public.supply_arrival_v1 is not the s136 body this release was cut from: re-cut section 6 from the live body';
  end if;
end $g$;

-- 0b. the marker: what s137 made or took over, so the rollback drops or restores exactly that ---------------------------------------------------------------------------------------------------------------
-- The guard above refused to run if any of these existed before s137 (the v7 draft objects aside, recorded first as adopted), so every other name listed here is s137's own. supply_arrival_v1 is not listed: it is replaced, not made,
-- and the rollback puts the s136 body back (md5 checked). RLS on, no policy, no API grant.
create table if not exists public.s137_release_objects (
  object        text primary key check (object ~ '^(table|function|column|constraint|index):[a-z0-9_.]{1,80}$'),
  created_at    timestamptz not null default now(),
  adopted       boolean not null default false,  -- true: a v7 draft object that existed before s137; the rollback restores it instead of dropping it
  prior_def     text,                            -- adopted function: pg_get_functiondef before s137 replaced it
  prior_acl     text,                            -- adopted object: its grants before s137 (aclitem[] as text; the default spelled out when it had none)
  prior_comment text                             -- adopted object: its comment before s137
);
alter table public.s137_release_objects enable row level security;
revoke all on public.s137_release_objects from public, anon, authenticated, service_role;
comment on table public.s137_release_objects is 's137: the objects release s137_ready_checklist_20270114 created, plus the v7 draft objects it took over (adopted). The rollback drops exactly the created ones, restores the adopted ones, then drops this table.';
-- First run only: the v7 draft objects that exist now (the guard checked their shape) are recorded as adopted, with what the rollback needs to put them back.
insert into public.s137_release_objects(object, adopted, prior_def, prior_acl, prior_comment)
select 'function:' || p.proname, true, pg_get_functiondef(p.oid), coalesce(p.proacl, acldefault('f', p.proowner))::text, obj_description(p.oid, 'pg_proc')
  from pg_proc p
 where current_setting('s137.first_run', true) = 'on'
   and p.oid in (select o from unnest(array[to_regprocedure('public.v7_staff_ctx()'), to_regprocedure('public.staff_stay_marks_v1(text,date)'),
                   to_regprocedure('public.staff_prep_tick_v1(text,text,boolean)'), to_regprocedure('public.staff_request_answer_v1(text,text,text)'),
                   to_regprocedure('public.staff_room_ready_v1(date,boolean)')]::oid[]) o where o is not null)
union all
select 'table:staff_stay_marks', true, null, coalesce(c.relacl, acldefault('r', c.relowner))::text, obj_description(c.oid, 'pg_class')
  from pg_class c where current_setting('s137.first_run', true) = 'on' and c.oid = to_regclass('public.staff_stay_marks')
on conflict (object) do nothing;
insert into public.s137_release_objects(object)
select k || ':' || n from (values
  ('table', 'staff_stay_marks'), ('table', 'item_requests'), ('table', 'stay_prep_answers'), ('table', 'guest_prep_memory_hidden'),
  ('function', 'v7_staff_ctx'), ('function', 'staff_stay_marks_v1'), ('function', 'staff_prep_tick_v1'), ('function', 'staff_request_answer_v1'), ('function', 'staff_room_ready_v1'),
  ('function', 'staff_stay_mark_set_v1'), ('function', 's137_role_v1'), ('function', 's137_stay_key_v1'), ('function', 's137_stay_v1'), ('function', 's137_other_side_v1'),
  ('function', 's137_items_text_v1'), ('function', 's137_push_items_text_v1'), ('function', 's137_role_label_v1'), ('function', 's137_label_norm_v1'),
  ('function', 'staff_push_role_recipients_v1'), ('function', 'item_request_create_v1'), ('function', 'item_requests_v1'), ('function', 'item_request_resolve_v1'),
  ('function', 'stay_prep_answer_save_v1'), ('function', 'stay_prep_answers_v1'), ('function', 'guest_prep_memory_v1'), ('function', 'prep_handoff_v1'),
  ('function', 'guest_prep_memory_hide_v1'), ('function', 'guest_prep_memory_unhide_v1'),
  ('column', 'supply_reminders.audience_roles'), ('column', 'supply_reminders.to_user'), ('column', 'supply_reminders.skip_user'), ('column', 'supply_reminders.push_title'),
  ('column', 'supply_reminders.push_body'), ('column', 'supply_reminders.request_id'),
  ('constraint', 'supply_reminders_push_text_check'),
  ('index', 'supply_reminders_prep_ask_uq'), ('index', 'supply_reminders_handoff_idx'), ('index', 'supply_reminders_request_idx')) t(k, n)
on conflict (object) do nothing;

-- 1. staff_stay_marks (the draft, fixed) ------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.staff_stay_marks (
  property_id uuid not null,
  stay_key    text not null check (char_length(stay_key) between 1 and 80),   -- the stay key (CS.V7_stayKey), or the day for room_ready
  kind        text not null check (kind in ('prep_tick', 'answer', 'room_ready')),
  item_key    text not null check (char_length(item_key) between 1 and 300), -- the Prepare task id, the request key (date|words), or the day for room_ready
  value       text not null check (char_length(value) <= 20),                -- 'done', 'yes', 'no' or 'ready'
  updated_by  uuid not null default auth.uid(),
  updated_at  timestamptz not null default now(),
  primary key (property_id, stay_key, kind, item_key)
);
comment on table public.staff_stay_marks is 's137 (v7 Today marks): Prepare ticks, request answers, room ready. Written and read only through the staff_*_v1 functions. RLS on, no policy.';
alter table public.staff_stay_marks enable row level security;
revoke all on public.staff_stay_marks from public, anon, authenticated, service_role;

-- The caller's role and property, or nulls when the caller is not active staff with a current session.
create or replace function public.v7_staff_ctx(out role text, out property_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare a jsonb;
begin
  a := public.current_staff_access();
  if a is null or coalesce((a ->> 'disabled')::boolean, true) or not coalesce((a ->> 'session_current')::boolean, false) then return; end if;
  role := a ->> 'role';
  property_id := nullif(a -> 'property_ids' ->> 0, '')::uuid;
  if property_id is null and role = 'owner' then
    select p.id into property_id from public.properties p where p.is_active order by p.id limit 1;
  end if;
end $$;

create or replace function public.staff_stay_marks_v1(p_stay_key text, p_day date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; t jsonb; a jsonb; r jsonb;
begin
  select * into c from public.v7_staff_ctx();
  if c.role is null or c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry') or c.property_id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  select coalesce(jsonb_object_agg(m.item_key, true), '{}'::jsonb) into t from public.staff_stay_marks m
   where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'prep_tick';
  if c.role in ('owner', 'admin') then
    select coalesce(jsonb_object_agg(m.item_key, m.value), '{}'::jsonb) into a from public.staff_stay_marks m
     where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'answer';
  else a := '{}'::jsonb; end if;
  if p_day is not null then
    select jsonb_build_object('day', m.item_key, 'at', m.updated_at) into r from public.staff_stay_marks m
     where m.property_id = c.property_id and m.stay_key = p_day::text and m.kind = 'room_ready' and m.item_key = p_day::text;
  end if;
  return jsonb_build_object('ok', true, 'ticks', t, 'answers', a, 'room_ready', r);
end $$;

-- Prepare tick: done true adds it, false takes it off. Laundry ticks too (s137).
create or replace function public.staff_prep_tick_v1(p_stay_key text, p_item_id text, p_done boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record;
begin
  select * into c from public.v7_staff_ctx();
  if c.role is null or c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry') or c.property_id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_stay_key is null or char_length(p_stay_key) not between 1 and 80 or p_item_id is null or char_length(p_item_id) not between 1 and 300 then
    return jsonb_build_object('ok', false, 'reason', 'invalid_input');
  end if;
  if coalesce(p_done, false) then
    insert into public.staff_stay_marks (property_id, stay_key, kind, item_key, value, updated_by) values (c.property_id, p_stay_key, 'prep_tick', p_item_id, 'done', auth.uid())
      on conflict (property_id, stay_key, kind, item_key) do update set value = 'done', updated_by = auth.uid(), updated_at = now();
  else
    delete from public.staff_stay_marks m where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'prep_tick' and m.item_key = p_item_id;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- A guest request's answer (owner and admin): 'yes', 'no', or null to take it back.
create or replace function public.staff_request_answer_v1(p_stay_key text, p_request_key text, p_answer text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record;
begin
  select * into c from public.v7_staff_ctx();
  if c.role is null or c.role not in ('owner', 'admin') or c.property_id is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_stay_key is null or char_length(p_stay_key) not between 1 and 80 or p_request_key is null or char_length(p_request_key) not between 1 and 300 then
    return jsonb_build_object('ok', false, 'reason', 'invalid_input');
  end if;
  if p_answer is null then
    delete from public.staff_stay_marks m where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'answer' and m.item_key = p_request_key;
  elsif p_answer in ('yes', 'no') then
    insert into public.staff_stay_marks (property_id, stay_key, kind, item_key, value, updated_by) values (c.property_id, p_stay_key, 'answer', p_request_key, p_answer, auth.uid())
      on conflict (property_id, stay_key, kind, item_key) do update set value = excluded.value, updated_by = auth.uid(), updated_at = now();
  else
    return jsonb_build_object('ok', false, 'reason', 'invalid_input');
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- Room ready for a day: ready true marks it, false is the undo. At most tomorrow (Manila).
create or replace function public.staff_room_ready_v1(p_day date, p_ready boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c record; r jsonb;
begin
  select * into c from public.v7_staff_ctx();
  if c.role is null or c.role not in ('owner', 'admin', 'cleaner', 'inspector', 'maintenance') or c.property_id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_day is null or p_day > public.manila_today() + 1 then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
  if coalesce(p_ready, false) then
    insert into public.staff_stay_marks (property_id, stay_key, kind, item_key, value, updated_by) values (c.property_id, p_day::text, 'room_ready', p_day::text, 'ready', auth.uid())
      on conflict (property_id, stay_key, kind, item_key) do update set value = 'ready', updated_by = auth.uid(), updated_at = now();
    r := jsonb_build_object('day', p_day::text, 'at', now());
  else
    delete from public.staff_stay_marks m where m.property_id = c.property_id and m.stay_key = p_day::text and m.kind = 'room_ready';
  end if;
  return jsonb_build_object('ok', true, 'room_ready', r);
end $$;

-- The contract's one writer. Each kind keeps its own function's roles and checks.
create or replace function public.staff_stay_mark_set_v1(p_stay_key text, p_kind text, p_item_key text, p_value text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_day date;
begin
  if p_kind = 'prep_tick' then
    if p_value is not null and p_value <> 'done' then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
    return public.staff_prep_tick_v1(p_stay_key, p_item_key, p_value is not null);
  elsif p_kind = 'answer' then
    return public.staff_request_answer_v1(p_stay_key, p_item_key, p_value);
  elsif p_kind = 'room_ready' then
    if p_value is not null and p_value <> 'ready' then return jsonb_build_object('ok', false, 'reason', 'invalid_input'); end if;
    begin
      v_day := coalesce(p_item_key, p_stay_key)::date;
    exception when others then
      return jsonb_build_object('ok', false, 'reason', 'invalid_input');
    end;
    return public.staff_room_ready_v1(v_day, p_value is not null);
  end if;
  return jsonb_build_object('ok', false, 'reason', 'invalid_input');
end $$;

-- 2. shared internal helpers ------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.s137_role_v1()
returns text language sql stable security definer set search_path = '' as $$
  select p.role from public.staff_access_profiles p where p.user_id = auth.uid() and p.disabled_at is null
$$;

-- CS.V7_stayKey: the uid with every character outside [0-9A-Za-z_-] removed, 64 at most
create or replace function public.s137_stay_key_v1(p_uid text)
returns text language sql immutable set search_path = '' as $$
  select nullif(left(regexp_replace(coalesce(p_uid, ''), '[^0-9A-Za-z_-]', '', 'g'), 64), '')
$$;

-- The stay a key names (a confirmed calendar event of the property, by its key or, for a stay without uid, its arrival day) and its guest. Never a phone, email or ID field.
create or replace function public.s137_stay_v1(p_property_id uuid, p_stay_key text,
  out uid text, out checkin_date date, out checkout_date date, out first_name text, out guest_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare e record;
begin
  if p_property_id is null or p_stay_key is null then return; end if;
  select c.uid, c.checkin_date, c.checkout_date, c.guest_name, c.linked_reservation_id into e
    from public.calendar_events c
   where c.property_id = p_property_id and c.status = 'confirmed'
     and (public.s137_stay_key_v1(c.uid) = p_stay_key or c.checkin_date::text = p_stay_key)
   order by (public.s137_stay_key_v1(c.uid) = p_stay_key) desc, c.checkin_date desc, c.uid
   limit 1;
  if e.uid is null then return; end if;
  uid := e.uid; checkin_date := e.checkin_date; checkout_date := e.checkout_date;
  guest_id := public.staff_stay_guest_id_v1(p_property_id, e.uid, e.linked_reservation_id, e.checkin_date, e.checkout_date);
  first_name := nullif(left(public.staff_redact_v1(split_part(btrim(coalesce(
                  (select nullif(btrim(d.display_name), '') from public.guest_profile_details d where d.guest_id = s137_stay_v1.guest_id),
                  nullif(btrim(e.guest_name), ''), '')), ' ', 1)), 40), '');
end $$;

-- Who hears about a request from this role besides owners and admins: laundry -> the cleaner side; the cleaner side -> laundry; anyone else -> both.
create or replace function public.s137_other_side_v1(p_role text)
returns text[] language sql immutable set search_path = '' as $$
  select case when p_role = 'laundry' then array['cleaner', 'inspector']
              when p_role in ('cleaner', 'inspector') then array['laundry']
              else array['cleaner', 'inspector', 'laundry'] end
$$;

-- "Bath mat, Extra blanket", "Water bottles x3, Towels and 2 more": the lock-screen and task line of a request's items (redacted, 120 at most)
create or replace function public.s137_items_text_v1(p_items jsonb)
returns text language sql stable set search_path = '' as $$
  select left(public.staff_redact_v1(public.supply_names_v1(array_agg(
           btrim(x ->> 'name') || case when coalesce((x ->> 'qty')::integer, 1) > 1 then ' x' || (x ->> 'qty') else '' end order by o))), 120)
    from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) with ordinality as t(x, o)
$$;

-- The lock-screen words for a request's items (review fix): catalogue lines by their catalogue name, free-text lines only counted ("Zz Towel x2, plus 1 other item",
-- "2 items"), because a free line is typed by staff and may hold anything. The in-app task and list keep the full words (s137_items_text_v1, redacted).
create or replace function public.s137_push_items_text_v1(p_items jsonb)
returns text language sql stable set search_path = '' as $$
  with l as (select x, o from jsonb_array_elements(case when jsonb_typeof(p_items) = 'array' then p_items else '[]'::jsonb end) with ordinality t(x, o)),
       c as (select public.s137_items_text_v1(jsonb_agg(l.x order by l.o)) cat from l where nullif(l.x ->> 'item_id', '') is not null),
       f as (select count(*)::integer n from l where nullif(l.x ->> 'item_id', '') is null)
  select nullif(case when nullif(c.cat, '') is null then case when f.n = 1 then '1 item' when f.n > 1 then f.n || ' items' end
                     when f.n = 1 then c.cat || ', plus 1 other item'
                     when f.n > 1 then c.cat || ', plus ' || f.n || ' other items'
                     else c.cat end, '')
    from c, f
$$;

-- The lock-screen word for who asked: a role, never a person (Addendum A: no staff name on the lock screen).
create or replace function public.s137_role_label_v1(p_role text)
returns text language sql immutable set search_path = '' as $$
  select case when p_role = 'laundry' then 'Laundry'
              when p_role in ('cleaner', 'inspector') then 'Cleaning'
              when p_role in ('owner', 'admin') then 'Admin'
              when p_role = 'finance' then 'Finance'
              when p_role = 'maintenance' then 'Maintenance'
              else 'Staff' end
$$;

-- A memory line as compared for "Leave one out": lower case, spaces collapsed, trimmed, 300 at most.
create or replace function public.s137_label_norm_v1(p_label text)
returns text language sql immutable set search_path = '' as $$
  select nullif(left(lower(btrim(regexp_replace(coalesce(p_label, ''), '[[:space:][:cntrl:]]+', ' ', 'g'))), 300), '')
$$;

-- 3. supply_reminders: the push queue gains five event kinds -----------------------------------------------------------------------------------------------------------------------
alter table public.supply_reminders drop constraint if exists supply_reminders_kind_check;
alter table public.supply_reminders add constraint supply_reminders_kind_check
  check (kind in ('staff', 'arrival', 'critical_out', 'daily_low', 'sunday_count', 'proposed_stale', 'item_request_new', 'item_request_resolved', 'prep_ask',
                  'prep_laundry_ready', 'prep_tell_laundry'));
alter table public.supply_reminders add column if not exists audience_roles text[];
alter table public.supply_reminders add column if not exists to_user uuid;
alter table public.supply_reminders add column if not exists skip_user uuid;
alter table public.supply_reminders add column if not exists push_title text;
alter table public.supply_reminders add column if not exists push_body text;
do $c$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.supply_reminders'::regclass and conname = 'supply_reminders_push_text_check') then
    alter table public.supply_reminders add constraint supply_reminders_push_text_check
      check ((push_title is null or char_length(push_title) between 1 and 80) and (push_body is null or char_length(push_body) between 1 and 200)
             and (audience_roles is null or cardinality(audience_roles) <= 7));
  end if;
end $c$;
create unique index if not exists supply_reminders_prep_ask_uq on public.supply_reminders(property_id, kind, ref) where kind = 'prep_ask';
create index if not exists supply_reminders_handoff_idx on public.supply_reminders(property_id, kind, ref, created_at desc) where kind in ('prep_laundry_ready', 'prep_tell_laundry');
comment on column public.supply_reminders.audience_roles is 's137: for the five s137 kinds (item_request_new, item_request_resolved, prep_ask, prep_laundry_ready, prep_tell_laundry): the roles whose phones hear it (notify-staff-supply audience roles).';
comment on column public.supply_reminders.to_user is 's137: one person who hears it as well (the requester of a resolved request).';
comment on column public.supply_reminders.skip_user is 's137: never this person (the one who asked or resolved).';
comment on column public.supply_reminders.push_title is 's137: the lock-screen title, composed and redacted by the database for the five s137 kinds. Never a staff member''s name.';
comment on column public.supply_reminders.push_body is 's137: the lock-screen line, composed and redacted by the database for the five s137 kinds. Never a staff member''s name.';

-- the phones for an audience of roles: active staff of the property in those roles (an owner reaches every property), plus one person, never skip_user.
-- A phone counts when it holds the notices topic, or the inbox topic for an owner or admin (the two audiences notify-staff-supply already uses).
create or replace function public.staff_push_role_recipients_v1(p_property_id uuid, p_roles text[], p_to_user uuid default null, p_skip_user uuid default null)
returns table(id uuid, endpoint text, p256dh text, auth text)
language sql stable security definer set search_path = '' as $$
  select s.id, s.endpoint, s.p256dh, s.auth
    from public.staff_push_subscriptions s
    join public.staff_access_profiles p on p.user_id = s.user_id
   where p.disabled_at is null
     and s.user_id is distinct from p_skip_user
     and ('notices' = any(s.topics) or ('inbox' = any(s.topics) and p.role in ('owner', 'admin')))
     and ((p.role = any(coalesce(p_roles, '{}'::text[]))
           and (p.role = 'owner' or exists (select 1 from public.staff_property_access a where a.user_id = s.user_id and a.property_id = p_property_id)))
          or (p_to_user is not null and s.user_id = p_to_user))
   order by s.created_at, s.id;
$$;

-- 4. item_requests ----------------------------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.item_requests (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  stay_key text check (stay_key is null or stay_key ~ '^[0-9A-Za-z_-]{1,80}$'),
  requested_by uuid not null,
  requester_role text not null check (requester_role in ('owner', 'admin', 'finance', 'inspector', 'cleaner', 'maintenance', 'laundry')),
  items jsonb not null check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) between 1 and 10),
  note text check (note is null or (char_length(note) between 1 and 500 and note = btrim(note))),
  status text not null default 'open' check (status in ('open', 'done', 'cant_get')),
  resolved_by uuid,
  resolved_at timestamptz,
  resolved_note text check (resolved_note is null or (char_length(resolved_note) between 1 and 300 and resolved_note = btrim(resolved_note))),
  created_at timestamptz not null default now(),
  constraint item_requests_resolved_check check ((status = 'open') = (resolved_at is null))
);
create index if not exists item_requests_prop_idx on public.item_requests(property_id, created_at desc);
create index if not exists item_requests_open_idx on public.item_requests(property_id) where status = 'open';
create index if not exists item_requests_stay_idx on public.item_requests(property_id, stay_key) where stay_key is not null;
alter table public.item_requests enable row level security;
revoke all on public.item_requests from public, anon, authenticated, service_role;
comment on table public.item_requests is 's137: one row per Request items send (items [{item_id|null, name, qty}]). Written and read only through the item_request*_v1 functions. RLS on, no policy.';

alter table public.supply_reminders add column if not exists request_id uuid references public.item_requests(id) on delete cascade;
create index if not exists supply_reminders_request_idx on public.supply_reminders(request_id) where request_id is not null;
comment on column public.supply_reminders.request_id is 's137: the item request an item_request_new / item_request_resolved row (or an in_request staff row) belongs to.';

create or replace function public.item_request_create_v1(p_property_id uuid, p_stay_key text, p_items jsonb, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_role text; v_now timestamptz := now(); v_due timestamptz; v_note text; v_stay text;
  v_items jsonb := '[]'::jsonb; v_line jsonb; v_id uuid; v_name text; v_qty integer; v_seen uuid[] := '{}'; v_free integer := 0; v_cat integer := 0; v_recent integer := 0;
  v_req uuid; v_rid uuid; v_last timestamptz; v_target numeric; v_listed text[] := '{}'; v_by text; v_what text; v_push_what text; v_st record; v_push text; v_title text; v_body text;
  i record;
begin
  v_role := public.s137_role_v1();
  if v_uid is null or v_role is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_stay := nullif(btrim(coalesce(p_stay_key, '')), '');
  if v_stay is not null and v_stay !~ '^[0-9A-Za-z_-]{1,80}$' then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 10 then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;

  for v_line in select x from jsonb_array_elements(p_items) x loop
    if jsonb_typeof(v_line) <> 'object' or jsonb_typeof(v_line -> 'qty') is distinct from 'number' then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;
    begin
      v_qty := (v_line ->> 'qty')::integer;
      if (v_line ->> 'qty')::numeric <> v_qty then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;
      v_id := nullif(v_line ->> 'item_id', '')::uuid;
    exception when others then
      return jsonb_build_object('ok', false, 'reason', 'bad_items');
    end;
    if v_qty not between 1 and 20 then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;
    if v_id is not null then
      select i2.name into v_name from public.inventory_items i2 where i2.id = v_id and i2.property_id = p_property_id and i2.is_active;
      if v_name is null or v_id = any (v_seen) then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;
      v_seen := v_seen || v_id; v_cat := v_cat + 1;
    else
      v_name := btrim(regexp_replace(coalesce(v_line ->> 'name', ''), '[[:cntrl:]]+', ' ', 'g'));
      if char_length(v_name) not between 1 and 80 then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;
      v_free := v_free + 1;
    end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('item_id', v_id, 'name', v_name, 'qty', v_qty));
  end loop;
  v_note := nullif(btrim(left(btrim(coalesce(p_note, '')), 500)), '');

  perform pg_advisory_xact_lock(hashtextextended('s136_supply_remind:' || p_property_id::text, 0)); -- the same lock as supply_remind_v1: one 6-hour judgement at a time
  -- Flow board: the same item asked again within 6 hours is one alert, not two. Counted before this request is written, and only against earlier requests whose
  -- push was really asked for (push 'now' or 'deferred': they have an item_request_new row). A plain supply_remind_v1 reminder, or an earlier request that was itself
  -- skipped, does not silence a request.
  select count(*) into v_recent from unnest(v_seen) s(item_id)
   where exists (select 1 from public.item_requests r
                  where r.property_id = p_property_id and r.created_at > v_now - interval '6 hours'
                    and r.items @> jsonb_build_array(jsonb_build_object('item_id', s.item_id))
                    and exists (select 1 from public.supply_reminders x where x.request_id = r.id and x.kind = 'item_request_new'));

  insert into public.item_requests(property_id, stay_key, requested_by, requester_role, items, note, created_at)
  values (p_property_id, v_stay, v_uid, v_role, v_items, v_note, v_now) returning id into v_req;

  -- the shopping part, as supply_remind_v1: a low or out catalogue item, once per 6 hours, goes on the shopping list (skipped when already proposed or approved)
  v_due := public.supply_push_due_v1(v_now);
  for i in select it.id, it.name, it.qty_on_hand, it.reorder_below, it.par_qty, it.units_per_purchase, it.purchase_unit
             from public.inventory_items it where it.id = any (v_seen)
              and (it.qty_on_hand <= 0 or (it.reorder_below is not null and it.qty_on_hand <= it.reorder_below))
            order by it.name, it.id loop
    select max(s.created_at) into v_last from public.supply_reminders s where s.item_id = i.id and s.kind = 'staff';
    if v_last is not null and v_last > v_now - interval '6 hours' then continue; end if;
    insert into public.supply_reminders(property_id, item_id, kind, ref, sent_by, note, created_at, push_due_at, push_status, request_id)
    values (p_property_id, i.id, 'staff', v_req::text, v_uid, nullif(btrim(left(v_note, 200)), ''), v_now, v_due, 'in_request', v_req) returning id into v_rid;
    if not exists (select 1 from public.inventory_shopping_list l where l.property_id = p_property_id and l.item_id = i.id and l.status in ('proposed', 'approved')) then
      v_target := coalesce(i.par_qty, i.reorder_below * 2);
      insert into public.inventory_shopping_list(property_id, item_id, item_name, quantity, purchase_unit, reason, proposed_by, idempotency_key)
      values (p_property_id, i.id, i.name,
              case when v_target is null or i.qty_on_hand is null then 1
                   else greatest(1, ceil(greatest(v_target - i.qty_on_hand, 0) / coalesce(nullif(i.units_per_purchase, 0), 1))) end,
              i.purchase_unit, 'Item request (from the staff app)', v_uid, 'supply-' || v_rid::text);
      v_listed := v_listed || i.name;
    end if;
  end loop;

  v_by := coalesce(public.s_inventory_actor_name_v1(v_uid), 'Staff');
  v_what := coalesce(public.s137_items_text_v1(v_items), 'Items');          -- in-app (the task): every line, redacted
  v_push_what := coalesce(public.s137_push_items_text_v1(v_items), 'Items'); -- lock screen: catalogue names, free lines counted
  select * into v_st from public.s137_stay_v1(p_property_id, v_stay);
  perform public.system_task_open_v1(p_property_id, 'item_request', v_req::text,
    left(public.staff_redact_v1('Item request from ' || v_by || ': ' || v_what), 200),
    public.staff_redact_v1('Asked in the Staff app' || coalesce(' for the stay arriving ' || to_char(v_st.checkin_date, 'Dy DD Mon'), '') || '.'
      || case when cardinality(v_listed) > 0 then E'\nAdded to the shopping list: ' || array_to_string(v_listed, ', ') || '.' else '' end
      || coalesce(E'\nNote: ' || v_note, '')), 'normal');

  if v_free = 0 and v_recent = v_cat then
    v_push := 'skipped';
  else
    v_title := left('Item request: ' || public.s137_role_label_v1(v_role), 80); -- the side that asked, never the person (the in-app task above names them)
    v_body := left(v_push_what || coalesce(' for ' || v_st.first_name || ' (' || to_char(v_st.checkin_date, 'Dy') || ')', ''), 200);
    insert into public.supply_reminders(property_id, kind, ref, sent_by, created_at, push_due_at, audience_roles, skip_user, push_title, push_body, request_id)
    values (p_property_id, 'item_request_new', v_req::text, v_uid, v_now, v_due, array['owner', 'admin'] || public.s137_other_side_v1(v_role), v_uid, v_title, v_body, v_req)
    returning id into v_rid;
    if v_due <= v_now then perform public.supply_push_v1(array[v_rid]); v_push := 'now'; else v_push := 'deferred'; end if;
  end if;
  return jsonb_build_object('ok', true, 'request_id', v_req, 'push', v_push, 'listed', to_jsonb(v_listed));
end $$;

create or replace function public.item_requests_v1(p_property_id uuid, p_scope text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_admin boolean;
begin
  if v_uid is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_scope is null or p_scope not in ('mine', 'open', 'recent') then return jsonb_build_object('ok', false, 'reason', 'bad_scope'); end if;
  v_admin := coalesce(public.current_staff_authorized('manage_operations', p_property_id), false);
  return jsonb_build_object('ok', true, 'requests', coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id, 'stay_key', r.stay_key,
             'requester_name', coalesce(public.s_inventory_actor_name_v1(r.requested_by), 'Staff'), 'requester_role', r.requester_role,
             'items', (select jsonb_agg(jsonb_build_object('item_id', x -> 'item_id', 'name', public.staff_redact_v1(x ->> 'name'), 'qty', x -> 'qty') order by o)
                         from jsonb_array_elements(r.items) with ordinality t(x, o)),
             'note', public.staff_redact_v1(r.note), 'status', r.status, 'created_at', r.created_at, 'resolved_at', r.resolved_at,
             'resolved_note', public.staff_redact_v1(r.resolved_note), 'is_mine', r.requested_by = v_uid) order by r.created_at desc, r.id)
      from (select q.* from public.item_requests q
             where q.property_id = p_property_id
               and (v_admin or q.requested_by = v_uid or q.status = 'open')
               and case p_scope when 'mine' then q.requested_by = v_uid
                                when 'open' then q.status = 'open'
                                else q.created_at > now() - interval '14 days' or q.resolved_at > now() - interval '14 days' or q.status = 'open' end
             order by q.created_at desc, q.id limit 50) r), '[]'::jsonb));
end $$;

create or replace function public.item_request_resolve_v1(p_request_id uuid, p_status text, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); r public.item_requests%rowtype; v_note text; v_due timestamptz; v_rid uuid; v_what text; v_title text; v_body text;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select * into r from public.item_requests q where q.id = p_request_id;
  if not found then
    return jsonb_build_object('ok', false, 'reason', case when coalesce(public.s137_role_v1() in ('owner', 'admin'), false) then 'not_found' else 'not_authorized' end);
  end if;
  if not coalesce(public.current_staff_authorized('manage_operations', r.property_id), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_status is null or p_status not in ('done', 'cant_get') then return jsonb_build_object('ok', false, 'reason', 'bad_status'); end if;
  v_note := nullif(btrim(left(btrim(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]+', ' ', 'g')), 300)), '');
  update public.item_requests set status = p_status, resolved_by = v_uid, resolved_at = now(), resolved_note = v_note
   where id = r.id and status = 'open';
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_open'); end if;

  update public.follow_up_tasks set status = 'done', completed_at = now(), completed_by = v_uid, updated_at = now(), version = version + 1,
         completion_note = left(case when p_status = 'done' then 'Done in the Staff app.' else 'Could not get it' || coalesce(': ' || public.staff_redact_v1(v_note), '.') end, 500)
   where idempotency_key = 'system:item_request:' || r.id::text and status in ('open', 'in_progress');

  -- Flow board: Done tells whoever asked and the other side; Can't get it tells whoever asked. Lock screen: catalogue names, free lines counted; the admin's
  -- reason stays in the app (item_requests_v1 resolved_note), the lock screen only says to look there.
  v_what := coalesce(public.s137_push_items_text_v1(r.items), 'Your items');
  if p_status = 'done' then
    v_title := 'Item request done'; v_body := left(v_what, 200);
  else
    v_title := 'Item request: can''t get it'; v_body := left(v_what || '. Can''t get it: see the app.', 200);
  end if;
  v_due := public.supply_push_due_v1(now());
  insert into public.supply_reminders(property_id, kind, ref, sent_by, push_due_at, audience_roles, to_user, skip_user, push_title, push_body, request_id)
  values (r.property_id, 'item_request_resolved', r.id::text, v_uid, v_due,
          case when p_status = 'done' then public.s137_other_side_v1(r.requester_role) else '{}'::text[] end,
          r.requested_by, v_uid, v_title, v_body, r.id)
  returning id into v_rid;
  if v_due <= now() then perform public.supply_push_v1(array[v_rid]); end if;
  return jsonb_build_object('ok', true);
end $$;

-- 5. stay_prep_answers ------------------------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.stay_prep_answers (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  stay_key text not null check (stay_key ~ '^[0-9A-Za-z_-]{1,80}$'),
  guest_key text check (guest_key is null or char_length(guest_key) between 1 and 80),
  answered_by uuid not null,
  role text not null check (role in ('owner', 'admin', 'finance', 'inspector', 'cleaner', 'maintenance', 'laundry')),
  mode text not null check (mode in ('prepared', 'will_prepare')),
  picks text[] not null default '{}' check (cardinality(picks) <= 10),
  details text check (details is null or (char_length(details) between 1 and 500 and details = btrim(details))),
  photo_path text check (photo_path is null or (char_length(photo_path) between 1 and 300 and photo_path ~ '^[0-9A-Za-z_][0-9A-Za-z_./-]*$' and position('..' in photo_path) = 0)),
  created_at timestamptz not null default now()
);
create index if not exists stay_prep_answers_stay_idx on public.stay_prep_answers(property_id, stay_key, created_at desc);
create index if not exists stay_prep_answers_guest_idx on public.stay_prep_answers(guest_key) where guest_key is not null;
alter table public.stay_prep_answers enable row level security;
revoke all on public.stay_prep_answers from public, anon, authenticated, service_role;
comment on table public.stay_prep_answers is 's137: "Anything else for this guest?" answers (prepared / will prepare, quick picks, details, photo). guest_key = the guest id when the stay resolves to one. RLS on, no policy.';

create or replace function public.stay_prep_answer_save_v1(p_property_id uuid, p_stay_key text, p_mode text, p_picks text[], p_details text, p_photo_path text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_role text; v_picks text[]; v_details text; v_photo text; v_st record; v_id uuid;
begin
  v_role := public.s137_role_v1();
  if v_uid is null or v_role is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_stay_key is null or p_stay_key !~ '^[0-9A-Za-z_-]{1,80}$' then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;
  if p_mode is null or p_mode not in ('prepared', 'will_prepare') then return jsonb_build_object('ok', false, 'reason', 'bad_mode'); end if;
  -- blank picks drop out, a repeat (any case) counts once, a pick over 40 characters or more than 10 picks is refused
  if cardinality(coalesce(p_picks, '{}'::text[])) > 10
     or exists (select 1 from unnest(coalesce(p_picks, '{}'::text[])) x where char_length(btrim(regexp_replace(coalesce(x, ''), '[[:cntrl:]]+', ' ', 'g'))) > 40) then
    return jsonb_build_object('ok', false, 'reason', 'bad_picks');
  end if;
  select coalesce(array_agg(z.p order by z.o), '{}') into v_picks
    from (select distinct on (lower(y.p)) y.p, y.o
            from (select btrim(regexp_replace(coalesce(x, ''), '[[:cntrl:]]+', ' ', 'g')) p, o from unnest(coalesce(p_picks, '{}'::text[])) with ordinality u(x, o)) y
           where y.p <> '' order by lower(y.p), y.o) z;
  v_details := nullif(btrim(left(btrim(coalesce(p_details, '')), 500)), '');
  v_photo := nullif(btrim(coalesce(p_photo_path, '')), '');
  if v_photo is not null and (char_length(v_photo) > 300 or v_photo !~ '^[0-9A-Za-z_][0-9A-Za-z_./-]*$' or position('..' in v_photo) > 0) then
    return jsonb_build_object('ok', false, 'reason', 'bad_photo_path');
  end if;
  if cardinality(v_picks) = 0 and v_details is null and v_photo is null then return jsonb_build_object('ok', false, 'reason', 'empty'); end if;
  select * into v_st from public.s137_stay_v1(p_property_id, p_stay_key);
  insert into public.stay_prep_answers(property_id, stay_key, guest_key, answered_by, role, mode, picks, details, photo_path)
  values (p_property_id, p_stay_key, v_st.guest_id::text, v_uid, v_role, p_mode, v_picks, v_details, v_photo) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.stay_prep_answers_v1(p_property_id uuid, p_stay_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  return jsonb_build_object('ok', true, 'answers', coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'mode', a.mode,
             'picks', (select coalesce(jsonb_agg(public.staff_redact_v1(p) order by o), '[]'::jsonb) from unnest(a.picks) with ordinality u(p, o)),
             'details', public.staff_redact_v1(a.details), 'photo_path', a.photo_path,
             'answered_by_name', coalesce(public.s_inventory_actor_name_v1(a.answered_by), 'Staff'), 'role', a.role, 'created_at', a.created_at,
             'is_mine', a.answered_by = v_uid) order by a.created_at desc, a.id)
      from (select x.* from public.stay_prep_answers x where x.property_id = p_property_id and x.stay_key = p_stay_key order by x.created_at desc, x.id limit 50) a), '[]'::jsonb));
end $$;

-- 6. guest_prep_memory_v1 ---------------------------------------------------------------------------------------------------------------------------------------------------------
-- Addendum A item 8: the lines an owner or admin left out for a guest ("Leave one out"). Keyed on the guest (guest key = the guest id, as stay_prep_answers.guest_key).
create table if not exists public.guest_prep_memory_hidden (
  guest_key   text not null check (char_length(guest_key) between 1 and 80),
  label_norm  text not null check (char_length(label_norm) between 1 and 300 and label_norm = lower(label_norm) and label_norm = btrim(label_norm)),
  property_id uuid not null references public.properties(id),
  hidden_by   uuid not null,
  hidden_at   timestamptz not null default now(),
  primary key (guest_key, label_norm)
);
alter table public.guest_prep_memory_hidden enable row level security;
revoke all on public.guest_prep_memory_hidden from public, anon, authenticated, service_role;
comment on table public.guest_prep_memory_hidden is 's137 (Addendum A item 8): a From-last-stay line left out for a guest (normalised label). guest_prep_memory_v1 omits it on every later stay. RLS on, no policy.';

create or replace function public.guest_prep_memory_v1(p_property_id uuid, p_stay_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_st record; v_tier text; v_vip boolean := false; v_prefs text; v_n integer := 0; v_last record; v_keys text[] := '{}'; v_returning boolean := false;
  v_items jsonb := '[]'::jsonb;
begin
  if auth.uid() is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  select * into v_st from public.s137_stay_v1(p_property_id, p_stay_key);
  if v_st.guest_id is not null then
    select g.tier into v_tier from public.guests g where g.id = v_st.guest_id;
    select coalesce(d.vip, false), d.stay_preferences into v_vip, v_prefs from public.guest_profile_details d where d.guest_id = v_st.guest_id;
    v_vip := coalesce(v_vip, false) or coalesce(v_tier = 'vip', false);
    -- the earlier stays, as staff_guest_card_v1 counts them
    select count(*)::integer as n, (array_agg(s.checkin_date order by s.checkout_date desc))[1] as ci, (array_agg(s.checkout_date order by s.checkout_date desc))[1] as co
      into v_last
      from (select a.checkin_date, a.checkout_date from public.airbnb_reservations a where a.guest_id = v_st.guest_id and a.status <> 'cancelled'
            union
            select b.checkin_date, b.checkout_date from public.booking_inquiries b where b.guest_id = v_st.guest_id and b.status = 'confirmed') s
     where s.checkout_date <= v_st.checkin_date and s.checkin_date < v_st.checkin_date;
    v_n := coalesce(v_last.n, 0);
    v_returning := v_n >= 1 or coalesce(v_tier in ('returning', 'regular', 'vip'), false);
    if v_n >= 1 then
      select coalesce(array_agg(distinct k), '{}') into v_keys
        from (select public.s137_stay_key_v1(c.uid) k from public.calendar_events c
               where c.property_id = p_property_id and c.checkin_date = v_last.ci and c.checkout_date = v_last.co
              union all select v_last.ci::text) z where k is not null;
    end if;
  end if;

  with src as (
    -- what staff ticked on the last stay. The app's tick keys are machine ids (cascade-staff lib.js RC_std / RC_perks / RC_memItems / RC_requests / RC_readyKey):
    --   s:<item uuid> and L:s:<item uuid> (laundry's copy of the same catalogue item), s:pack, p:<perk>, r:<request uuid>:<n>, m:<slug>, L:ready:<minute>, n:..., i:...
    -- Only the catalogue ticks carry over: (L:)s:<uuid>, the two copies counted once, labelled by the item's name in this house's inventory. Perks come back from the
    -- tier defaults, saved preferences from stay_preferences, requests from last_request; notices, issues, the pack and the ready mark belong to that stay.
    select 1 o, min(m.updated_at)::text || ' ' || lower(it.name) t, public.staff_redact_v1(it.name) label, null::integer qty, 'last_ticks' source
      from public.staff_stay_marks m
      join public.inventory_items it on it.property_id = p_property_id
                                    and it.id::text = lower(substring(m.item_key from '^(?:L:)?s:([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})$'))
     where m.property_id = p_property_id and m.kind = 'prep_tick' and m.stay_key = any (v_keys)
       and m.item_key ~ '^(L:)?s:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$'
     group by it.id, it.name
    union all
    select 2, r.created_at::text || lpad(x.o::text, 3, '0'), public.staff_redact_v1(x.x ->> 'name'), (x.x ->> 'qty')::integer, 'last_request'
      from public.item_requests r cross join lateral jsonb_array_elements(r.items) with ordinality x(x, o)
     where r.property_id = p_property_id and r.stay_key = any (v_keys)
    union all
    select 3, a.created_at::text || lpad(u.o::text, 3, '0'), public.staff_redact_v1(u.p), null, 'last_answer'
      from public.stay_prep_answers a cross join lateral unnest(a.picks) with ordinality u(p, o)
     where a.property_id = p_property_id and a.stay_key = any (v_keys) and a.mode = 'prepared'
    union all
    select 3, a.created_at::text || '999', public.staff_redact_v1(left(a.details, 80)), null, 'last_answer'
      from public.stay_prep_answers a
     where a.property_id = p_property_id and a.stay_key = any (v_keys) and a.mode = 'prepared' and a.details is not null
    union all
    select 4, lpad(u.o::text, 3, '0'), public.staff_redact_v1(left(btrim(u.p), 80)), null, 'preference'
      from unnest(regexp_split_to_array(coalesce(v_prefs, ''), '\s*[\n;,]\s*')) with ordinality u(p, o)
     where btrim(u.p) <> '' and u.o <= 5
    union all
    select 5, '1', 'Chocolate', 1, 'default' where v_returning
    union all
    select 5, '2', 'Extra water', 2, 'default' where v_returning),
  one as (select distinct on (lower(btrim(s.label))) s.* from src s where nullif(btrim(s.label), '') is not null
              -- Addendum A item 8: a line left out for this guest stays out on every later stay
              and not exists (select 1 from public.guest_prep_memory_hidden h where h.guest_key = v_st.guest_id::text and h.label_norm = public.s137_label_norm_v1(s.label))
            order by lower(btrim(s.label)), s.o, s.t)
  select coalesce(jsonb_agg(jsonb_build_object('label', btrim(one.label), 'qty', one.qty, 'source', one.source) order by one.o, one.t), '[]'::jsonb) into v_items
    from (select * from one order by o, t limit 20) one;

  return jsonb_build_object('ok', true, 'returning', v_returning, 'vip', v_vip,
    'last_stay', case when v_n >= 1 then jsonb_build_object('arrive', v_last.ci, 'depart', v_last.co) end,
    'items', v_items);
end $$;

-- 7. supply_arrival_v1: the 16:00 day-before job also asks the cleaner side and laundry what they are preparing ---------------------------------------------------------------------
-- The s136 body (unchanged lines kept) plus one prep_ask row per stay, written before the low-stock part so a stay with nothing low still gets the ask.
create or replace function public.supply_arrival_v1(p_on date default null, p_property_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := coalesce(p_on, public.manila_today()); v_prop uuid; v_due timestamptz := public.supply_push_due_v1(now());
  v_ids uuid[]; v_stays integer := 0; v_rows integer := 0; v_ps integer; v_pr integer; e record;
  v_asks integer := 0; v_pa integer; v_key text; v_st record; v_vip boolean; v_ask uuid;
begin
  for v_prop in select p.id from public.properties p where p.is_active and (p_property_id is null or p.id = p_property_id) order by p.id loop
    begin
      v_ps := 0; v_pr := 0; v_pa := 0;
      for e in select c.uid from public.calendar_events c
                where c.property_id = v_prop and c.status = 'confirmed' and c.checkin_date = v_today + 1 and c.uid is not null and char_length(c.uid) <= 200
                order by c.uid loop
        -- s137: "What are you preparing for <first name>?" once per stay (ref = the app's stay key), the cleaner side and laundry, opens ?ask=<stay key>
        v_key := public.s137_stay_key_v1(e.uid);
        if v_key is not null then
          select * into v_st from public.s137_stay_v1(v_prop, v_key);
          v_vip := coalesce((select coalesce(d.vip, false) from public.guest_profile_details d where d.guest_id = v_st.guest_id), false)
                   or coalesce((select g.tier = 'vip' from public.guests g where g.id = v_st.guest_id), false);
          v_ask := null;
          insert into public.supply_reminders(property_id, kind, ref, push_due_at, audience_roles, push_title, push_body)
          values (v_prop, 'prep_ask', v_key, v_due, array['cleaner', 'inspector', 'laundry'],
                  case when v_vip then 'VIP arriving tomorrow' else 'Guest arriving tomorrow' end,
                  left('What are you preparing for ' || coalesce(v_st.first_name, 'the guest') || '?', 200))
          on conflict (property_id, kind, ref) where kind = 'prep_ask' do nothing returning id into v_ask;
          if v_ask is not null then
            v_pa := v_pa + 1;
            if v_due <= now() then perform public.supply_push_v1(array[v_ask]); end if;
          end if;
        end if;
        if exists (select 1 from public.supply_reminders s where s.property_id = v_prop and s.kind = 'arrival' and s.ref = e.uid) then continue; end if;
        with ins as (
          insert into public.supply_reminders(property_id, item_id, kind, ref, push_due_at)
          select v_prop, i.id, 'arrival', e.uid, v_due from public.inventory_items i
           where i.property_id = v_prop and i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below
           order by i.name, i.id
          on conflict do nothing returning id)
        select array_agg(id) into v_ids from ins;
        if v_ids is null then continue; end if;
        v_ps := v_ps + 1; v_pr := v_pr + cardinality(v_ids);
        if v_due <= now() then perform public.supply_push_v1(v_ids); end if;
      end loop;
      v_stays := v_stays + v_ps; v_rows := v_rows + v_pr; v_asks := v_asks + v_pa;
    exception when others then
      raise warning 'supply_arrival_v1: property % skipped (sqlstate %)', v_prop, sqlstate;
    end;
  end loop;
  return jsonb_build_object('on', v_today, 'stays', v_stays, 'reminders', v_rows, 'asks', v_asks);
end $$;

-- 8. prep_handoff_v1 (Addendum A item 7): "Mark ready" tells the cleaner side, "Tell laundry: N short" tells laundry ---------------------------------------------------------
-- One push row (kind prep_laundry_ready or prep_tell_laundry, ref = the stay key). No admin push, no item_requests row, no shopping list, no Follow-ups task.
-- Lock screen: a role's words and the guest's first name, never a staff member's name. The same kind for the same stay within 10 minutes is one push.
create or replace function public.prep_handoff_v1(p_property_id uuid, p_stay_key text, p_kind text, p_short text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_role text; v_now timestamptz := now(); v_due timestamptz; v_short text; v_kind text; v_roles text[];
  v_st record; v_for text; v_title text; v_body text; v_rid uuid; v_push text;
begin
  v_role := public.s137_role_v1();
  if v_uid is null or v_role is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_kind is null or p_kind not in ('laundry_ready', 'tell_laundry') then return jsonb_build_object('ok', false, 'reason', 'bad_kind'); end if;
  -- laundry_ready: laundry (or owner, admin). tell_laundry: the cleaner side, cleaner and inspector (or owner, admin).
  if (p_kind = 'laundry_ready' and v_role not in ('laundry', 'owner', 'admin'))
     or (p_kind = 'tell_laundry' and v_role not in ('cleaner', 'inspector', 'owner', 'admin')) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_stay_key is null or p_stay_key !~ '^[0-9A-Za-z_-]{1,80}$' then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;
  v_short := btrim(regexp_replace(coalesce(p_short, ''), '[[:space:][:cntrl:]]+', ' ', 'g'));
  if char_length(v_short) > 300 then return jsonb_build_object('ok', false, 'reason', 'bad_short'); end if;
  v_short := nullif(v_short, '');
  if p_kind = 'tell_laundry' and v_short is null then return jsonb_build_object('ok', false, 'reason', 'short_required'); end if;
  v_kind := 'prep_' || p_kind;
  v_roles := case when p_kind = 'laundry_ready' then array['cleaner', 'inspector'] else array['laundry'] end;

  perform pg_advisory_xact_lock(hashtextextended('s137_prep_handoff:' || p_property_id::text || ':' || v_kind || ':' || p_stay_key, 0));
  if exists (select 1 from public.supply_reminders s where s.property_id = p_property_id and s.kind = v_kind and s.ref = p_stay_key
                and s.created_at > v_now - interval '10 minutes') then
    return jsonb_build_object('ok', true, 'push', 'skipped');
  end if;

  select * into v_st from public.s137_stay_v1(p_property_id, p_stay_key);
  v_for := case when v_st.checkin_date is null then 'the next guest'
                else coalesce(v_st.first_name, 'the guest') || ' (' || to_char(v_st.checkin_date, 'Dy') || ')' end;
  v_short := public.staff_redact_v1(v_short);
  if p_kind = 'laundry_ready' then
    v_title := 'Linens and pack ready';
    v_body := 'Ready for ' || v_for || '.' || coalesce(' Short: ' || v_short, '');
  else
    v_title := 'Short for the next guest';
    v_body := 'Short: ' || v_short || '. For ' || v_for || '.';
  end if;
  v_body := left(v_body, 200);
  v_due := public.supply_push_due_v1(v_now);
  insert into public.supply_reminders(property_id, kind, ref, sent_by, created_at, push_due_at, audience_roles, skip_user, push_title, push_body)
  values (p_property_id, v_kind, p_stay_key, v_uid, v_now, v_due, v_roles, v_uid, v_title, v_body)
  returning id into v_rid;
  if v_due <= v_now then perform public.supply_push_v1(array[v_rid]); v_push := 'now'; else v_push := 'deferred'; end if;
  return jsonb_build_object('ok', true, 'push', v_push);
end $$;

-- 9. "Leave one out" (Addendum A item 8): owner and admin hide a From-last-stay line for the guest of a stay, or undo it ----------------------------------------------------------
create or replace function public.guest_prep_memory_hide_v1(p_property_id uuid, p_stay_key text, p_label text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_norm text; v_st record;
begin
  if v_uid is null or p_property_id is null or not coalesce(public.current_staff_authorized('manage_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_norm := public.s137_label_norm_v1(p_label);
  if v_norm is null then return jsonb_build_object('ok', false, 'reason', 'bad_label'); end if;
  if p_stay_key is null or p_stay_key !~ '^[0-9A-Za-z_-]{1,80}$' then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;
  select * into v_st from public.s137_stay_v1(p_property_id, p_stay_key);
  if v_st.guest_id is null then return jsonb_build_object('ok', false, 'reason', 'no_guest'); end if;
  insert into public.guest_prep_memory_hidden(guest_key, label_norm, property_id, hidden_by)
  values (v_st.guest_id::text, v_norm, p_property_id, v_uid)
  on conflict (guest_key, label_norm) do update set hidden_by = excluded.hidden_by, hidden_at = now(), property_id = excluded.property_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.guest_prep_memory_unhide_v1(p_property_id uuid, p_stay_key text, p_label text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_norm text; v_st record; v_n integer;
begin
  if v_uid is null or p_property_id is null or not coalesce(public.current_staff_authorized('manage_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_norm := public.s137_label_norm_v1(p_label);
  if v_norm is null then return jsonb_build_object('ok', false, 'reason', 'bad_label'); end if;
  if p_stay_key is null or p_stay_key !~ '^[0-9A-Za-z_-]{1,80}$' then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;
  select * into v_st from public.s137_stay_v1(p_property_id, p_stay_key);
  if v_st.guest_id is null then return jsonb_build_object('ok', false, 'reason', 'no_guest'); end if;
  delete from public.guest_prep_memory_hidden h where h.guest_key = v_st.guest_id::text and h.label_norm = v_norm;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'removed', v_n > 0);
end $$;

-- 10. grants (ML-21) ---------------------------------------------------------------------------------------------------------------------------------------------------------------
revoke all on function public.v7_staff_ctx() from public, anon, authenticated, service_role;
revoke all on function public.s137_role_v1() from public, anon, authenticated, service_role;
revoke all on function public.s137_stay_key_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.s137_stay_v1(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.s137_other_side_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.s137_items_text_v1(jsonb) from public, anon, authenticated, service_role;
revoke all on function public.s137_push_items_text_v1(jsonb) from public, anon, authenticated, service_role;
revoke all on function public.s137_role_label_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.s137_label_norm_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.supply_arrival_v1(date, uuid) from public, anon, authenticated, service_role;
revoke all on function public.staff_push_role_recipients_v1(uuid, text[], uuid, uuid) from public, anon, authenticated;
grant execute on function public.staff_push_role_recipients_v1(uuid, text[], uuid, uuid) to service_role;
revoke all on function public.staff_stay_marks_v1(text, date) from public, anon, service_role;
revoke all on function public.staff_prep_tick_v1(text, text, boolean) from public, anon, service_role;
revoke all on function public.staff_request_answer_v1(text, text, text) from public, anon, service_role;
revoke all on function public.staff_room_ready_v1(date, boolean) from public, anon, service_role;
revoke all on function public.staff_stay_mark_set_v1(text, text, text, text) from public, anon, service_role;
revoke all on function public.item_request_create_v1(uuid, text, jsonb, text) from public, anon, service_role;
revoke all on function public.item_requests_v1(uuid, text) from public, anon, service_role;
revoke all on function public.item_request_resolve_v1(uuid, text, text) from public, anon, service_role;
revoke all on function public.stay_prep_answer_save_v1(uuid, text, text, text[], text, text) from public, anon, service_role;
revoke all on function public.stay_prep_answers_v1(uuid, text) from public, anon, service_role;
revoke all on function public.guest_prep_memory_v1(uuid, text) from public, anon, service_role;
revoke all on function public.prep_handoff_v1(uuid, text, text, text) from public, anon, service_role;
revoke all on function public.guest_prep_memory_hide_v1(uuid, text, text) from public, anon, service_role;
revoke all on function public.guest_prep_memory_unhide_v1(uuid, text, text) from public, anon, service_role;
grant execute on function public.staff_stay_marks_v1(text, date) to authenticated;
grant execute on function public.staff_prep_tick_v1(text, text, boolean) to authenticated;
grant execute on function public.staff_request_answer_v1(text, text, text) to authenticated;
grant execute on function public.staff_room_ready_v1(date, boolean) to authenticated;
grant execute on function public.staff_stay_mark_set_v1(text, text, text, text) to authenticated;
grant execute on function public.item_request_create_v1(uuid, text, jsonb, text) to authenticated;
grant execute on function public.item_requests_v1(uuid, text) to authenticated;
grant execute on function public.item_request_resolve_v1(uuid, text, text) to authenticated;
grant execute on function public.stay_prep_answer_save_v1(uuid, text, text, text[], text, text) to authenticated;
grant execute on function public.stay_prep_answers_v1(uuid, text) to authenticated;
grant execute on function public.guest_prep_memory_v1(uuid, text) to authenticated;
grant execute on function public.prep_handoff_v1(uuid, text, text, text) to authenticated;
grant execute on function public.guest_prep_memory_hide_v1(uuid, text, text) to authenticated;
grant execute on function public.guest_prep_memory_unhide_v1(uuid, text, text) to authenticated;

comment on function public.staff_stay_marks_v1(text, date) is 's137: every staff role (laundry included). {ok, ticks:{id:true}, answers (owner, admin), room_ready:{day, at}|null} or {ok:false, reason:not_authorized}.';
comment on function public.staff_prep_tick_v1(text, text, boolean) is 's137: every staff role (laundry included). Adds (true) or removes (false) one Prepare tick for the stay.';
comment on function public.staff_request_answer_v1(text, text, text) is 's137: owner, admin. yes | no | null (take it back) for one guest request of the stay.';
comment on function public.staff_room_ready_v1(date, boolean) is 's137: owner, admin, cleaner, inspector, maintenance. Room ready for a day (at most tomorrow), or the undo.';
comment on function public.staff_stay_mark_set_v1(text, text, text, text) is 's137: the one writer: kind prep_tick (value done|null), answer (yes|no|null), room_ready (item_key = the day, value ready|null). Each kind keeps its function''s roles.';
comment on function public.item_request_create_v1(uuid, text, jsonb, text) is 's137: read_operations (laundry included). 1 to 10 lines; low or out catalogue items to the shopping list (6 h per item); one Follow-ups task; one push to owners, admins and the other side, never the requester.';
comment on function public.item_requests_v1(uuid, text) is 's137: read_operations. scope mine | open | recent (14 days). Owner and admin see all; others their own plus the open ones. Free text redacted.';
comment on function public.item_request_resolve_v1(uuid, text, text) is 's137: manage_operations (owner, admin). done | cant_get an open request; closes its task; push: done = requester and the other side, cant_get = requester only.';
comment on function public.stay_prep_answer_save_v1(uuid, text, text, text[], text, text) is 's137: read_operations. One "Anything else for this guest?" answer. No push.';
comment on function public.stay_prep_answers_v1(uuid, text) is 's137: read_operations. The answers for one stay, newest first.';
comment on function public.guest_prep_memory_v1(uuid, text) is 's137: read_operations. Returning-guest memory for a stay: last stay ticks, requests and answers, saved preferences, the returning default (1 chocolate, 2 extra water). Lines left out for the guest (guest_prep_memory_hidden) are omitted. No phone, email or ID data.';
comment on function public.prep_handoff_v1(uuid, text, text, text) is 's137 (Addendum A item 7): laundry_ready (laundry, owner, admin) pushes the cleaner side; tell_laundry (cleaner, inspector, owner, admin; p_short required) pushes laundry. No admin push, no request row, no shopping list. Quiet hours; one push per kind and stay per 10 minutes. No staff name on the lock screen.';
comment on function public.guest_prep_memory_hide_v1(uuid, text, text) is 's137 (Addendum A item 8): manage_operations (owner, admin). Leave one From-last-stay line out for the guest of the stay, on every later stay.';
comment on function public.guest_prep_memory_unhide_v1(uuid, text, text) is 's137 (Addendum A item 8): manage_operations (owner, admin). The undo of guest_prep_memory_hide_v1. {ok:true, removed}.';
comment on function public.staff_push_role_recipients_v1(uuid, text[], uuid, uuid) is 's137 (service role): phones of active staff of the property in the given roles (notices topic, or inbox for owner/admin), plus to_user, never skip_user.';
comment on function public.supply_arrival_v1(date, uuid) is 's136 + s137: internal, pg_cron supply-arrival-1600. The day before a check-in: the items low now (one set per stay) and one prep_ask per stay to the cleaner side and laundry.';

-- forward check -------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $f$
declare r record;
begin
  for r in select * from (values ('public.staff_stay_marks'), ('public.item_requests'), ('public.stay_prep_answers'), ('public.guest_prep_memory_hidden'),
                                  ('public.s137_release_objects')) t(rel) loop
    if not (select relrowsecurity from pg_class where oid = r.rel::regclass) then raise exception 's137: RLS is not on for %', r.rel; end if;
    if has_table_privilege('anon', r.rel, 'select') or has_table_privilege('authenticated', r.rel, 'select') or has_table_privilege('authenticated', r.rel, 'insert') then
      raise exception 's137: an API role can reach %', r.rel; end if;
    if exists (select 1 from pg_policy where polrelid = r.rel::regclass) then raise exception 's137: % has a policy', r.rel; end if;
  end loop;
  for r in select p.oid::regprocedure sig, p.prosecdef, p.proconfig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in ('staff_stay_marks_v1', 'staff_prep_tick_v1', 'staff_request_answer_v1', 'staff_room_ready_v1', 'staff_stay_mark_set_v1',
              'item_request_create_v1', 'item_requests_v1', 'item_request_resolve_v1', 'stay_prep_answer_save_v1', 'stay_prep_answers_v1', 'guest_prep_memory_v1',
              'v7_staff_ctx', 's137_role_v1', 's137_stay_v1', 'staff_push_role_recipients_v1', 'supply_arrival_v1',
              'prep_handoff_v1', 'guest_prep_memory_hide_v1', 'guest_prep_memory_unhide_v1') loop
    if not r.prosecdef or not coalesce(r.proconfig @> array['search_path=""'], false) then raise exception 's137: % is not security definer with search_path ''''', r.sig; end if;
  end loop;
  if has_function_privilege('authenticated', 'public.v7_staff_ctx()', 'execute') or has_function_privilege('authenticated', 'public.s137_stay_v1(uuid,text)', 'execute')
     or has_function_privilege('authenticated', 'public.staff_push_role_recipients_v1(uuid,text[],uuid,uuid)', 'execute')
     or has_function_privilege('anon', 'public.item_request_create_v1(uuid,text,jsonb,text)', 'execute')
     or not has_function_privilege('authenticated', 'public.guest_prep_memory_v1(uuid,text)', 'execute')
     or not has_function_privilege('authenticated', 'public.prep_handoff_v1(uuid,text,text,text)', 'execute')
     or has_function_privilege('anon', 'public.guest_prep_memory_hide_v1(uuid,text,text)', 'execute')
     or has_function_privilege('authenticated', 'public.s137_role_label_v1(text)', 'execute')
     or has_function_privilege('authenticated', 'public.s137_push_items_text_v1(jsonb)', 'execute') then
    raise exception 's137: grants are wrong'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.supply_arrival_v1(date,uuid)'::regprocedure) <> '68c72d97e3977dce115a0e95037d84b3' then
    raise exception 's137: supply_arrival_v1 is not this release''s body'; end if;
  if exists (select 1 from public.s137_release_objects o where o.object like 'function:%'
               and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = substr(o.object, 10))) then
    raise exception 's137: the marker lists a function this release did not make'; end if;
end $f$;

-- PostgREST: pick up the new functions and columns now, not at the next cache reload (delivered when the apply transaction commits).
notify pgrst, 'reload schema';
