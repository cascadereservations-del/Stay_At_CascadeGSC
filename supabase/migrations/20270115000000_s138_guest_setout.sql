-- Session 138 (SQL, Staff app): release s138_guest_setout_20270115. Refinements to Staff 3.4.99 (Lloyd 2026-12-17 22:58 Manila "Build them", mockup v4 boards 9 and 11).
-- Contract: Cascade/build-dec17b/CONTRACT.md sections 1 (guest set-out amounts) and 2 (guest requests set by admin). Section 3 (merged standard set) is app-only.
-- NOT APPLIED. Rollback: supabase/rollbacks/20270115_s138_guest_setout.sql. pgTAP: supabase/tests/database/s138_guest_setout.sql.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   1. column inventory_items.guest_setout_qty integer null, check 0..20 (inventory_items_guest_setout_qty_check).
--             null = the app's default rule (linen: on the list when usage per turnover >= 0.5, qty round(usage); consumables: off); 0 = off; n > 0 = set out n per booking.
--      seed   first run only, by exact item name in every property, only where the column is null: 'Bottled Water' 2, 'Coffee (3-in-1)' 2, 'Toiletries (toothbrush, toothpaste, soap)' 2
--             (Cascade manual CH-Cleaners-Checklist check_7_7: "coffee packs (2), water bottles (2), and full toiletries"). Laundry Detergent (Breeze) stays null (off).
--             Through s138_guest_qty_seed_v1() (internal, granted to nobody) so pgTAP can prove it on fixtures.
--      PATCHED get_inventory_catalogue_v1(uuid) (s125 + the s132 and s136 patches): each item gains "guestQty" (integer or null), placed after "critical". Nothing else changes.
--             Pattern-patched from pg_get_functiondef (the s132 / s136 way) between two md5 guards: the body must be the s136 one (or this release's on a second run).
--      staff  inventory_item_guest_qty_set_v1(p_item_id uuid, p_qty integer)   manage_operations (owner, admin) on the item's property, judged before the row is locked
--             (the s136 follow-up shape of inventory_item_flags_v1). p_qty null = back to the default rule; 0..20.
--             {ok:true, guestQty:<int|null>} or {ok:false, reason: not_authorized | not_found | bad_qty}. Usage learning and shopping amounts are not touched.
--   2. columns item_requests.source text not null default 'staff' (item_requests_source_check: staff | guest) and item_requests.channel text null
--             (item_requests_channel_check: airbnb | messenger | call). Every existing row reads source 'staff'.
--      internal s138_item_request_core_v1(p_property_id, p_stay_key, p_items, p_note, p_source, p_channel): the s137 item_request_create_v1 body, with source and channel. Granted to nobody.
--      REPLACED item_request_create_v1(uuid, text, jsonb, text): now calls the core with source 'staff'. Same arguments, same checks, same answers, same pushes as s137 (md5 guarded).
--      staff  item_request_guest_v1(p_property_id uuid, p_stay_key text, p_items jsonb, p_note text, p_channel text)   manage_operations (owner, admin).
--             Same answer shape as item_request_create_v1: {ok:true, request_id, push:'now'|'deferred', listed:[name]} or {ok:false, reason: not_authorized | bad_stay_key | bad_channel | bad_items}.
--             stay_key required (null or empty: bad_stay_key); channel null or airbnb | messenger | call. Same item validation; low or out catalogue items go on the shopping list
--             the same way (reason 'Guest request (from the staff app)'). Never skipped by the 6-hour rule (and not counted by it for a guest request).
--             Push kind item_request_new, title 'Extra items requested: guest' (2b), body = the items (catalogue names, typed lines counted) and the guest's first name and day,
--             audience owner, admin, cleaner, inspector, laundry, never the one who added it. Follow-ups task (kind item_request) titled "Extra items requested by guest: <items>".
--             item_request_resolve_v1 closes it as any request (unchanged).
--      REPLACED item_requests_v1(uuid, text): every row gains "source" and "channel"; all other keys unchanged (md5 guarded).
--   2b. phone-alert and task wording (Lloyd 2026-12-17 23:00 Manila, checklist phraseology: one name per thing, Extra items / Standard set / Requested by):
--             item_request_new titles 'Extra items requested: <side>' (laundry | cleaner | admin | finance | maintenance | staff, lower case; never a person) and
--             'Extra items requested: guest'; Follow-ups task titles 'Extra items requested by <name>: <items>' and 'Extra items requested by guest: <items>'.
--      REPLACED item_request_resolve_v1(uuid, text, text): titles 'Extra items: done' and 'Extra items: can''t get' (body "<items>. Can't get: see the app."). Logic as s137 (md5 guarded).
--      REPLACED prep_handoff_v1(uuid, text, text, text): titles 'Laundry ready: standard set packed' (body "For <guest> (<day>)." plus " Short: ...") and
--             'Standard set short' (body unchanged). Logic as s137 (md5 guarded). Shopping-list reasons stay as they were (internal).
--             guest_prep_memory_v1 is untouched and keeps reading item_requests, so guest requests feed returning-guest memory.
--   marker    table s138_release_objects: every object this release made. On a first run the guard REFUSES if any of them already exists; the rollback drops exactly those.
--   ends with notify pgrst, 'reload schema'.
-- Lock screen (push_title, push_body): never a staff member's name.
--
-- md5 guards (md5 of prosrc with carriage returns removed, as s137):
--   item_request_create_v1(uuid,text,jsonb,text)   s137 d4054fdfcf68ffd18e7ca0c7cf36cbef -> s138 545afcaa90d481fc7b303760bd2d5c3e
--   item_requests_v1(uuid,text)                    s137 43d2ec23de28f84fc08f26a22cfb36dd -> s138 d8f6c1e8e8ee2d57e6cc1263f4bd01bc
--   get_inventory_catalogue_v1(uuid)               s136 4b64607bfaf46edc02122f83cbd44e79 -> s138 b9cdf672312c23842dfe86edf7aa9931
--   item_request_resolve_v1(uuid,text,text)        s137 752defbbf694867eba64edde5641f5b9 -> s138 703daa4713791ecb4bb6f0418d398097
--   prep_handoff_v1(uuid,text,text,text)           s137 8e173dc04635a5d497140a57ab13b41f -> s138 270c5c715a82e0ec58946458d0c6927e
--   (s136 / s137 values computed from the migration chain applied to a local Postgres 16; read the live ones before release:
--    select p.oid::regprocedure, md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid in ('public.item_request_create_v1(uuid,text,jsonb,text)'::regprocedure,
--      'public.item_requests_v1(uuid,text)'::regprocedure, 'public.get_inventory_catalogue_v1(uuid)'::regprocedure,
--      'public.item_request_resolve_v1(uuid,text,text)'::regprocedure, 'public.prep_handoff_v1(uuid,text,text,text)'::regprocedure);)

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record; v_found text;
begin
  for r in select * from (values ('public.properties'), ('public.inventory_items'), ('public.inventory_shopping_list'), ('public.follow_up_tasks'), ('public.supply_reminders'),
                                  ('public.item_requests'), ('public.staff_property_access'), ('public.s137_release_objects')) t(rel) loop
    if to_regclass(r.rel) is null then raise exception using errcode = '55000', message = 's138: ' || r.rel || ' is missing: apply the earlier releases (s137) first'; end if;
  end loop;
  for r in select * from (values ('public.current_staff_authorized(text,uuid)'), ('public.staff_redact_v1(text)'), ('public.s_inventory_actor_name_v1(uuid)'),
                                  ('public.supply_push_v1(uuid[])'), ('public.supply_push_due_v1(timestamp with time zone)'), ('public.system_task_open_v1(uuid,text,text,text,text,text)'),
                                  ('public.s137_role_v1()'), ('public.s137_stay_v1(uuid,text)'), ('public.s137_other_side_v1(text)'), ('public.s137_items_text_v1(jsonb)'),
                                  ('public.s137_push_items_text_v1(jsonb)'), ('public.s137_role_label_v1(text)'), ('public.item_request_create_v1(uuid,text,jsonb,text)'),
                                  ('public.item_requests_v1(uuid,text)'), ('public.get_inventory_catalogue_v1(uuid)'), ('public.item_request_resolve_v1(uuid,text,text)'),
                                  ('public.prep_handoff_v1(uuid,text,text,text)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 's138: ' || r.sig || ' is missing: apply the earlier releases first'; end if;
  end loop;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items' and column_name = 'is_critical') then
    raise exception using errcode = '55000', message = 's138: inventory_items.is_critical is missing (s136 applied?)';
  end if;
  -- Rollback safety: the rollback drops only what s138 made (public.s138_release_objects, section 0b). So on a first run NONE of the objects s138 makes may exist yet.
  -- A second run (the marker is there) goes through: every statement below is if-not-exists, guarded, or create-or-replace.
  perform set_config('s138.first_run', case when to_regclass('public.s138_release_objects') is null then 'on' else 'off' end, true);
  if to_regclass('public.s138_release_objects') is null then
    select string_agg(x, ', ' order by x) into v_found from (
      select distinct 'function ' || p.proname as x from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.proname = any (array['s138_guest_qty_seed_v1', 'inventory_item_guest_qty_set_v1', 's138_item_request_core_v1', 'item_request_guest_v1'])
      union all
      select 'column ' || c.table_name || '.' || c.column_name from information_schema.columns c
       where c.table_schema = 'public' and ((c.table_name = 'inventory_items' and c.column_name = 'guest_setout_qty') or (c.table_name = 'item_requests' and c.column_name in ('source', 'channel')))
      union all
      select 'constraint ' || k.conname from pg_constraint k
       where k.conname in ('inventory_items_guest_setout_qty_check', 'item_requests_source_check', 'item_requests_channel_check')
         and k.conrelid in ('public.inventory_items'::regclass, 'public.item_requests'::regclass)) z;
    if v_found is not null then
      raise exception using errcode = '55000', message = 's138: these exist already and were not made by s138 (no s138_release_objects marker): ' || v_found
        || '. The s138 rollback would drop them, so this release refuses: compare them with s138 and remove or rename them first';
    end if;
  end if;
  -- replaced bodies: each must be the body this release was cut from, or this release's own body (a second run)
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_request_create_v1(uuid,text,jsonb,text)'::regprocedure)
       not in ('d4054fdfcf68ffd18e7ca0c7cf36cbef', '545afcaa90d481fc7b303760bd2d5c3e') then
    raise exception using errcode = '55000', message = 's138: public.item_request_create_v1 is not the s137 body this release was cut from: re-cut section 2 from the live body';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_requests_v1(uuid,text)'::regprocedure)
       not in ('43d2ec23de28f84fc08f26a22cfb36dd', 'd8f6c1e8e8ee2d57e6cc1263f4bd01bc') then
    raise exception using errcode = '55000', message = 's138: public.item_requests_v1 is not the s137 body this release was cut from: re-cut section 2 from the live body';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.get_inventory_catalogue_v1(uuid)'::regprocedure)
       not in ('4b64607bfaf46edc02122f83cbd44e79', 'b9cdf672312c23842dfe86edf7aa9931') then
    raise exception using errcode = '55000', message = 's138: public.get_inventory_catalogue_v1 is not the s136 body this release was cut from: re-cut section 1 from the live body';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_request_resolve_v1(uuid,text,text)'::regprocedure)
       not in ('752defbbf694867eba64edde5641f5b9', '703daa4713791ecb4bb6f0418d398097') then
    raise exception using errcode = '55000', message = 's138: public.item_request_resolve_v1 is not the s137 body this release was cut from: re-cut section 2b from the live body';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.prep_handoff_v1(uuid,text,text,text)'::regprocedure)
       not in ('8e173dc04635a5d497140a57ab13b41f', '270c5c715a82e0ec58946458d0c6927e') then
    raise exception using errcode = '55000', message = 's138: public.prep_handoff_v1 is not the s137 body this release was cut from: re-cut section 2b from the live body';
  end if;
end $g$;

-- 0b. the marker: what s138 made, so the rollback drops exactly that --------------------------------------------------------------------------------------------------------------
-- The guard above refused to run if any of these existed before s138, so every name listed here is s138's own. The five replaced functions are not listed: the rollback puts
-- their earlier bodies back (md5 checked). RLS on, no policy, no API grant.
create table if not exists public.s138_release_objects (
  object     text primary key check (object ~ '^(function|column|constraint):[a-z0-9_.]{1,80}$'),
  created_at timestamptz not null default now()
);
alter table public.s138_release_objects enable row level security;
revoke all on public.s138_release_objects from public, anon, authenticated, service_role;
comment on table public.s138_release_objects is 's138: the objects release s138_guest_setout_20270115 created. The rollback drops exactly these, restores the five replaced functions, then drops this table.';
insert into public.s138_release_objects(object)
select k || ':' || n from (values
  ('function', 's138_guest_qty_seed_v1'), ('function', 'inventory_item_guest_qty_set_v1'), ('function', 's138_item_request_core_v1'), ('function', 'item_request_guest_v1'),
  ('column', 'inventory_items.guest_setout_qty'), ('column', 'item_requests.source'), ('column', 'item_requests.channel'),
  ('constraint', 'inventory_items_guest_setout_qty_check'), ('constraint', 'item_requests_source_check'), ('constraint', 'item_requests_channel_check')) t(k, n)
on conflict (object) do nothing;

-- 1. guest set-out amounts --------------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.inventory_items add column if not exists guest_setout_qty integer;
do $c$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.inventory_items'::regclass and conname = 'inventory_items_guest_setout_qty_check') then
    alter table public.inventory_items add constraint inventory_items_guest_setout_qty_check check (guest_setout_qty is null or guest_setout_qty between 0 and 20);
  end if;
end $c$;
comment on column public.inventory_items.guest_setout_qty is 's138: left for guests per booking. null = the app''s default rule (linen when usage per turnover >= 0.5, qty round(usage); consumables off), 0 = off, 1..20 = set out that many. Set with inventory_item_guest_qty_set_v1.';

-- the seed (contract 1): exact names, every property, only where still null. Internal, granted to nobody; returns the rows it set.
create or replace function public.s138_guest_qty_seed_v1()
returns integer language plpgsql volatile security definer set search_path = '' as $$
declare v_n integer;
begin
  update public.inventory_items i set guest_setout_qty = s.qty
    from (values ('Bottled Water', 2), ('Coffee (3-in-1)', 2), ('Toiletries (toothbrush, toothpaste, soap)', 2)) s(name, qty)
   where i.name = s.name and i.guest_setout_qty is null;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
do $s$
declare v_n integer;
begin
  if current_setting('s138.first_run', true) = 'on' then
    v_n := public.s138_guest_qty_seed_v1();
    raise notice 's138: guest set-out seeded on % item(s)', v_n;
  end if;
end $s$;

-- get_inventory_catalogue_v1: "guestQty" after "critical" (pattern patch of the live body, the s136 way, between md5 guards)
do $p$
declare
  v_def text; v_old integer; v_new integer;
  c_old constant text := '''optional'', i.is_optional, ''critical'', i.is_critical,';
  c_new constant text := '''optional'', i.is_optional, ''critical'', i.is_critical, ''guestQty'', i.guest_setout_qty,';
begin
  v_def := replace(pg_get_functiondef('public.get_inventory_catalogue_v1(uuid)'::regprocedure), chr(13), '');
  v_new := (length(v_def) - length(replace(v_def, c_new, ''))) / length(c_new);
  v_old := (length(v_def) - length(replace(v_def, c_old, ''))) / length(c_old);
  if v_new = 1 then
    raise notice 's138: get_inventory_catalogue_v1 already carries guestQty (skipped)';
  else
    if v_new <> 0 or v_old <> 1 then
      raise exception using errcode = '55000', message = format('s138: get_inventory_catalogue_v1 found the old text %s times and the new text %s times, expected 1 and 0: re-cut it from the live body', v_old, v_new);
    end if;
    execute replace(v_def, c_old, c_new);
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.get_inventory_catalogue_v1(uuid)'::regprocedure) <> 'b9cdf672312c23842dfe86edf7aa9931' then
    raise exception using errcode = '55000', message = 's138: get_inventory_catalogue_v1 patch did not produce the expected body';
  end if;
end $p$;

-- the setter: the s136 follow-up shape of inventory_item_flags_v1 (authorize first, lock second), with manage_operations (contract 1).
-- A missing item is judged on the caller's own first property, so "not_found" is never shown to someone who could not edit anything.
create or replace function public.inventory_item_guest_qty_set_v1(p_item_id uuid, p_qty integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_prop uuid; v_was integer;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select i.property_id into v_prop from public.inventory_items i where i.id = p_item_id;
  if not found then
    if coalesce(public.current_staff_authorized('manage_operations', (select s.property_id from public.staff_property_access s where s.user_id = v_uid order by s.property_id limit 1)), false) then
      return jsonb_build_object('ok', false, 'reason', 'not_found');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if not coalesce(public.current_staff_authorized('manage_operations', v_prop), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_qty is not null and p_qty not between 0 and 20 then return jsonb_build_object('ok', false, 'reason', 'bad_qty'); end if;
  select i.guest_setout_qty into v_was from public.inventory_items i where i.id = p_item_id and i.property_id = v_prop for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if p_qty is distinct from v_was then
    update public.inventory_items set guest_setout_qty = p_qty, updated_at = now(), updated_by = v_uid where id = p_item_id;
  end if;
  return jsonb_build_object('ok', true, 'guestQty', p_qty);
end $$;

-- 2. guest requests set by admin --------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.item_requests add column if not exists source text not null default 'staff';
alter table public.item_requests add column if not exists channel text;
do $c$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.item_requests'::regclass and conname = 'item_requests_source_check') then
    alter table public.item_requests add constraint item_requests_source_check check (source in ('staff', 'guest'));
  end if;
  if not exists (select 1 from pg_constraint where conrelid = 'public.item_requests'::regclass and conname = 'item_requests_channel_check') then
    alter table public.item_requests add constraint item_requests_channel_check check (channel is null or channel in ('airbnb', 'messenger', 'call'));
  end if;
end $c$;
comment on column public.item_requests.source is 's138: staff (Request items, item_request_create_v1) or guest (what a guest asked for, typed in by an owner or admin, item_request_guest_v1).';
comment on column public.item_requests.channel is 's138: where the guest asked (airbnb, messenger, call), or null. Staff requests: null.';

-- the s137 item_request_create_v1 body with source and channel; both public functions call it
create or replace function public.s138_item_request_core_v1(p_property_id uuid, p_stay_key text, p_items jsonb, p_note text, p_source text, p_channel text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_role text; v_now timestamptz := now(); v_due timestamptz; v_note text; v_stay text; v_guest boolean;
  v_items jsonb := '[]'::jsonb; v_line jsonb; v_id uuid; v_name text; v_qty integer; v_seen uuid[] := '{}'; v_free integer := 0; v_cat integer := 0; v_recent integer := 0;
  v_req uuid; v_rid uuid; v_last timestamptz; v_target numeric; v_listed text[] := '{}'; v_by text; v_what text; v_push_what text; v_st record; v_push text; v_title text; v_body text;
  i record;
begin
  if p_source is null or p_source not in ('staff', 'guest') then raise exception using errcode = '22023', message = 's138_item_request_core_v1: source must be staff or guest'; end if;
  v_guest := p_source = 'guest';
  v_role := public.s137_role_v1();
  -- staff: read_operations (every staff role, laundry included); guest: manage_operations (owner, admin), who type in what the guest asked for
  if v_uid is null or v_role is null or p_property_id is null
     or not coalesce(public.current_staff_authorized(case when v_guest then 'manage_operations' else 'read_operations' end, p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_stay := nullif(btrim(coalesce(p_stay_key, '')), '');
  if v_stay is not null and v_stay !~ '^[0-9A-Za-z_-]{1,80}$' then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;
  if v_guest and v_stay is null then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;            -- a guest request always belongs to a stay
  if v_guest and p_channel is not null and p_channel not in ('airbnb', 'messenger', 'call') then return jsonb_build_object('ok', false, 'reason', 'bad_channel'); end if;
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
  -- skipped, does not silence a request. A guest request is never skipped (contract build-dec17b 2), so it is not counted for one.
  if not v_guest then
    select count(*) into v_recent from unnest(v_seen) s(item_id)
     where exists (select 1 from public.item_requests r
                    where r.property_id = p_property_id and r.created_at > v_now - interval '6 hours'
                      and r.items @> jsonb_build_array(jsonb_build_object('item_id', s.item_id))
                      and exists (select 1 from public.supply_reminders x where x.request_id = r.id and x.kind = 'item_request_new'));
  end if;

  insert into public.item_requests(property_id, stay_key, requested_by, requester_role, items, note, created_at, source, channel)
  values (p_property_id, v_stay, v_uid, v_role, v_items, v_note, v_now, p_source, case when v_guest then p_channel end) returning id into v_req;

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
              i.purchase_unit, case when v_guest then 'Guest request (from the staff app)' else 'Item request (from the staff app)' end, v_uid, 'supply-' || v_rid::text);
      v_listed := v_listed || i.name;
    end if;
  end loop;

  v_by := coalesce(public.s_inventory_actor_name_v1(v_uid), 'Staff');
  v_what := coalesce(public.s137_items_text_v1(v_items), 'Items');          -- in-app (the task): every line, redacted
  v_push_what := coalesce(public.s137_push_items_text_v1(v_items), 'Items'); -- lock screen: catalogue names, free lines counted
  select * into v_st from public.s137_stay_v1(p_property_id, v_stay);
  if v_guest then
    -- in-app task: names who added it (in-app text may name staff); the lock screen below never does
    perform public.system_task_open_v1(p_property_id, 'item_request', v_req::text,
      left(public.staff_redact_v1('Extra items requested by guest: ' || v_what), 200),
      public.staff_redact_v1('The guest asked' || case p_channel when 'airbnb' then ' in the Airbnb chat' when 'messenger' then ' on Messenger' when 'call' then ' by call or text' else '' end
        || coalesce(' for the stay arriving ' || to_char(v_st.checkin_date, 'Dy DD Mon'), '') || '. Added by ' || v_by || ' in the Staff app.'
        || case when cardinality(v_listed) > 0 then E'\nAdded to the shopping list: ' || array_to_string(v_listed, ', ') || '.' else '' end
        || coalesce(E'\nNote: ' || v_note, '')), 'normal');
  else
    perform public.system_task_open_v1(p_property_id, 'item_request', v_req::text,
      left(public.staff_redact_v1('Extra items requested by ' || v_by || ': ' || v_what), 200),
      public.staff_redact_v1('Asked in the Staff app' || coalesce(' for the stay arriving ' || to_char(v_st.checkin_date, 'Dy DD Mon'), '') || '.'
        || case when cardinality(v_listed) > 0 then E'\nAdded to the shopping list: ' || array_to_string(v_listed, ', ') || '.' else '' end
        || coalesce(E'\nNote: ' || v_note, '')), 'normal');
  end if;

  if not v_guest and v_free = 0 and v_recent = v_cat then
    v_push := 'skipped';
  else
    -- the side that asked (staff, lower case; the cleaner side reads 'cleaner') or 'guest', never a person (the in-app task above names them)
    v_title := case when v_guest then 'Extra items requested: guest'
                    else left('Extra items requested: ' || case when v_role in ('cleaner', 'inspector') then 'cleaner' else lower(public.s137_role_label_v1(v_role)) end, 80) end;
    v_body := left(v_push_what || coalesce(' for ' || v_st.first_name || ' (' || to_char(v_st.checkin_date, 'Dy') || ')', ''), 200);
    -- guest: laundry, the cleaner side and the owners and admins (the one who added it skipped); staff: owners, admins and the other side, never the requester
    insert into public.supply_reminders(property_id, kind, ref, sent_by, created_at, push_due_at, audience_roles, skip_user, push_title, push_body, request_id)
    values (p_property_id, 'item_request_new', v_req::text, v_uid, v_now, v_due,
            case when v_guest then array['owner', 'admin', 'cleaner', 'inspector', 'laundry'] else array['owner', 'admin'] || public.s137_other_side_v1(v_role) end,
            v_uid, v_title, v_body, v_req)
    returning id into v_rid;
    if v_due <= v_now then perform public.supply_push_v1(array[v_rid]); v_push := 'now'; else v_push := 'deferred'; end if;
  end if;
  return jsonb_build_object('ok', true, 'request_id', v_req, 'push', v_push, 'listed', to_jsonb(v_listed));
end $$;

-- item_request_create_v1: same arguments and answers as s137; the body moved into the core (source 'staff')
create or replace function public.item_request_create_v1(p_property_id uuid, p_stay_key text, p_items jsonb, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
  return public.s138_item_request_core_v1(p_property_id, p_stay_key, p_items, p_note, 'staff', null);
end $$;

-- item_request_guest_v1 (contract 2): owner or admin types in what a guest asked for
create or replace function public.item_request_guest_v1(p_property_id uuid, p_stay_key text, p_items jsonb, p_note text, p_channel text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
  return public.s138_item_request_core_v1(p_property_id, p_stay_key, p_items, p_note, 'guest', p_channel);
end $$;

-- item_requests_v1: every row gains source and channel (the rest as s137)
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
             'resolved_note', public.staff_redact_v1(r.resolved_note), 'is_mine', r.requested_by = v_uid,
             'source', r.source, 'channel', r.channel) order by r.created_at desc, r.id)
      from (select q.* from public.item_requests q
             where q.property_id = p_property_id
               and (v_admin or q.requested_by = v_uid or q.status = 'open')
               and case p_scope when 'mine' then q.requested_by = v_uid
                                when 'open' then q.status = 'open'
                                else q.created_at > now() - interval '14 days' or q.resolved_at > now() - interval '14 days' or q.status = 'open' end
             order by q.created_at desc, q.id limit 50) r), '[]'::jsonb));
end $$;

-- 2b. phone-alert wording: item_request_resolve_v1 and prep_handoff_v1, the s137 bodies with the new titles (md5 guarded above and in the forward check) ----------------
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

  -- Flow board: Done tells whoever asked and the other side; Can't get tells whoever asked. Lock screen: catalogue names, free lines counted; the admin's
  -- reason stays in the app (item_requests_v1 resolved_note), the lock screen only says to look there.
  v_what := coalesce(public.s137_push_items_text_v1(r.items), 'Your items');
  if p_status = 'done' then
    v_title := 'Extra items: done'; v_body := left(v_what, 200);
  else
    v_title := 'Extra items: can''t get'; v_body := left(v_what || '. Can''t get: see the app.', 200);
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
    v_title := 'Laundry ready: standard set packed';
    v_body := 'For ' || v_for || '.' || coalesce(' Short: ' || v_short, '');
  else
    v_title := 'Standard set short';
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

-- 3. grants (ML-21: restated, rehearsal restores are --no-acl) --------------------------------------------------------------------------------------------------------------------
revoke all on function public.s138_guest_qty_seed_v1() from public, anon, authenticated, service_role;
revoke all on function public.s138_item_request_core_v1(uuid, text, jsonb, text, text, text) from public, anon, authenticated, service_role;
revoke all on function public.inventory_item_guest_qty_set_v1(uuid, integer) from public, anon, service_role;
revoke all on function public.item_request_guest_v1(uuid, text, jsonb, text, text) from public, anon, service_role;
revoke all on function public.item_request_create_v1(uuid, text, jsonb, text) from public, anon, service_role;
revoke all on function public.item_requests_v1(uuid, text) from public, anon, service_role;
revoke all on function public.get_inventory_catalogue_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.inventory_item_guest_qty_set_v1(uuid, integer) to authenticated;
grant execute on function public.item_request_guest_v1(uuid, text, jsonb, text, text) to authenticated;
grant execute on function public.item_request_create_v1(uuid, text, jsonb, text) to authenticated;
grant execute on function public.item_requests_v1(uuid, text) to authenticated;
grant execute on function public.get_inventory_catalogue_v1(uuid) to authenticated;
revoke all on function public.item_request_resolve_v1(uuid, text, text) from public, anon, service_role;
revoke all on function public.prep_handoff_v1(uuid, text, text, text) from public, anon, service_role;
grant execute on function public.item_request_resolve_v1(uuid, text, text) to authenticated;
grant execute on function public.prep_handoff_v1(uuid, text, text, text) to authenticated;

comment on function public.s138_guest_qty_seed_v1() is 's138: internal. The contract 1 seed (Bottled Water 2, Coffee (3-in-1) 2, Toiletries (toothbrush, toothpaste, soap) 2) where guest_setout_qty is null. Run once by the release.';
comment on function public.s138_item_request_core_v1(uuid, text, jsonb, text, text, text) is 's138: internal. The item request body (s137) for source staff (item_request_create_v1) and guest (item_request_guest_v1).';
comment on function public.inventory_item_guest_qty_set_v1(uuid, integer) is 's138: manage_operations (owner, admin), checked before the row is locked. Guest set-out per booking: null = default rule, 0 = off, 1..20. {ok:true, guestQty} or {ok:false, reason: not_authorized | not_found | bad_qty}.';
comment on function public.item_request_guest_v1(uuid, text, jsonb, text, text) is 's138: manage_operations (owner, admin). A guest''s request typed in by an owner or admin: stay key required, channel airbnb | messenger | call | null. Shopping list as item_request_create_v1; never skipped by the 6-hour rule; one push "Extra items requested: guest" to owners, admins, the cleaner side and laundry, never the one who added it.';
comment on function public.item_request_create_v1(uuid, text, jsonb, text) is 's137: read_operations (laundry included). 1 to 10 lines; low or out catalogue items to the shopping list (6 h per item); one Follow-ups task; one push to owners, admins and the other side, never the requester. s138: body in s138_item_request_core_v1 (source staff).';
comment on function public.item_requests_v1(uuid, text) is 's137: read_operations. scope mine | open | recent (14 days). Owner and admin see all; others their own plus the open ones. Free text redacted. s138: rows carry source and channel.';

-- forward check -------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $f$
declare r record;
begin
  if not (select relrowsecurity from pg_class where oid = 'public.s138_release_objects'::regclass)
     or has_table_privilege('anon', 'public.s138_release_objects', 'select') or has_table_privilege('authenticated', 'public.s138_release_objects', 'select') then
    raise exception 's138: the marker table is reachable or has RLS off'; end if;
  for r in select p.oid::regprocedure sig, p.prosecdef, p.proconfig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in ('s138_guest_qty_seed_v1', 'inventory_item_guest_qty_set_v1', 's138_item_request_core_v1', 'item_request_guest_v1',
              'item_request_create_v1', 'item_requests_v1', 'get_inventory_catalogue_v1', 'item_request_resolve_v1', 'prep_handoff_v1') loop
    if not r.prosecdef or not coalesce(r.proconfig @> array['search_path=""'], false) then raise exception 's138: % is not security definer with search_path ''''', r.sig; end if;
  end loop;
  if has_function_privilege('authenticated', 'public.s138_item_request_core_v1(uuid,text,jsonb,text,text,text)', 'execute')
     or has_function_privilege('authenticated', 'public.s138_guest_qty_seed_v1()', 'execute')
     or has_function_privilege('anon', 'public.item_request_guest_v1(uuid,text,jsonb,text,text)', 'execute')
     or has_function_privilege('anon', 'public.inventory_item_guest_qty_set_v1(uuid,integer)', 'execute')
     or not has_function_privilege('authenticated', 'public.item_request_guest_v1(uuid,text,jsonb,text,text)', 'execute')
     or not has_function_privilege('authenticated', 'public.inventory_item_guest_qty_set_v1(uuid,integer)', 'execute')
     or not has_function_privilege('authenticated', 'public.item_request_create_v1(uuid,text,jsonb,text)', 'execute')
     or not has_function_privilege('authenticated', 'public.get_inventory_catalogue_v1(uuid)', 'execute') then
    raise exception 's138: grants are wrong'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_request_create_v1(uuid,text,jsonb,text)'::regprocedure) <> '545afcaa90d481fc7b303760bd2d5c3e'
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_requests_v1(uuid,text)'::regprocedure) <> 'd8f6c1e8e8ee2d57e6cc1263f4bd01bc'
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.get_inventory_catalogue_v1(uuid)'::regprocedure) <> 'b9cdf672312c23842dfe86edf7aa9931'
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_request_resolve_v1(uuid,text,text)'::regprocedure) <> '703daa4713791ecb4bb6f0418d398097'
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.prep_handoff_v1(uuid,text,text,text)'::regprocedure) <> '270c5c715a82e0ec58946458d0c6927e' then
    raise exception 's138: a replaced function is not this release''s body'; end if;
  if exists (select 1 from public.item_requests where source is null) then raise exception 's138: an item request has no source'; end if;
  if exists (select 1 from public.s138_release_objects o where o.object like 'function:%'
               and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = substr(o.object, 10))) then
    raise exception 's138: the marker lists a function this release did not make'; end if;
end $f$;

-- PostgREST: pick up the new functions and columns now, not at the next cache reload (delivered when the apply transaction commits).
notify pgrst, 'reload schema';
