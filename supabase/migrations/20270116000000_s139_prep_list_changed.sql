-- Session 139 (SQL, Staff app): release s139_prep_list_changed_20270116. Staff 3.5.1 (Lloyd 2026-12-18 01:12 Manila: "make also the prepare editable so that we can add or
-- remove items, insert from inventory or manually insert"; 01:17 "Build them"; mockup v5 board 13). Plan: Cascade/build-dec18/PLAN.md.
-- NOT APPLIED. Rollback: supabase/rollbacks/20270116_s139_prep_list_changed.sql. pgTAP: supabase/tests/database/s139_prep_list_changed.sql.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   The edits themselves need no schema: the app saves each one as a Prepare mark through staff_prep_tick_v1 (E:x:<target> removed, E:q:<target>:<n> a new count,
--   E:a:<key>:<item id or ->:<name> an added item). This release adds only the one alert when the owner or admin taps Done on the list.
--   staff  prep_list_changed_v1(p_property_id uuid, p_stay_key text, p_summary text)   manage_operations (owner, admin).
--             stay key ^[0-9A-Za-z_-]{1,80}$ (as prep_handoff_v1); summary 1..300 characters after spaces and control characters are folded (the app's "Removed X; Added Y").
--             One supply_reminders row, kind item_request_new (no request_id; ref = the stay key), audience cleaner, inspector, laundry, never the one who edited.
--             Title 'Prepare list changed'; body 'For <first name> (<Dy>): <summary>' (redacted with staff_redact_v1, at most 200 characters). Never a staff member's name.
--             The same body for the same stay within 10 minutes is skipped (a double tap). Pushed now, or at 07:00 Manila in quiet hours (supply_push_due_v1).
--             {ok:true, push:'now'|'deferred'|'skipped'} or {ok:false, reason: not_authorized | bad_stay_key | bad_summary}.
--             The item request counters (the 6-hour rule, the open-request flags) read request_id, so a row without one is never counted as a request.
--   REPLACED staff_prep_tick_v1(text, text, boolean): a mark that starts with E: (an edit of the list) is written or removed by an owner or admin only; anyone else gets
--             {ok:false, reason:'not_authorized'}. Every other mark (ticks, Laundry ready) works as in s137 for every staff role. md5 guarded.
--   marker    table s139_release_objects: every object this release made. On a first run the guard REFUSES if any of them already exists; the rollback drops exactly those.
--   ends with notify pgrst, 'reload schema'.
--
-- md5 guards (md5 of prosrc with carriage returns removed, as s137 and s138):
--   staff_prep_tick_v1(text,text,boolean)   s137 db84adc42733cda7ead36d2dc874c736 -> s139 f0a589b8a16250b8784bee352aaa03f4
--   (the s137 value is the body in 20270114000000_s137_ready_checklist.sql, the last migration that sets it; read the live one before release:
--    select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_prep_tick_v1(text,text,boolean)'::regprocedure;)

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record; v_found text;
begin
  for r in select * from (values ('public.properties'), ('public.supply_reminders'), ('public.staff_property_access'), ('public.s138_release_objects')) t(rel) loop
    if to_regclass(r.rel) is null then raise exception using errcode = '55000', message = 's139: ' || r.rel || ' is missing: apply the earlier releases (s138) first'; end if;
  end loop;
  for r in select * from (values ('public.current_staff_authorized(text,uuid)'), ('public.staff_redact_v1(text)'), ('public.supply_push_v1(uuid[])'),
                                  ('public.supply_push_due_v1(timestamp with time zone)'), ('public.s137_role_v1()'), ('public.s137_stay_v1(uuid,text)'),
                                  ('public.staff_prep_tick_v1(text,text,boolean)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 's139: ' || r.sig || ' is missing: apply the earlier releases first'; end if;
  end loop;
  if not exists (select 1 from pg_constraint k where k.conname = 'supply_reminders_kind_check' and k.conrelid = 'public.supply_reminders'::regclass
                   and pg_get_constraintdef(k.oid) like '%item_request_new%') then
    raise exception using errcode = '55000', message = 's139: supply_reminders does not take kind item_request_new (s137 applied?)';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_prep_tick_v1(text,text,boolean)'::regprocedure)
       not in ('db84adc42733cda7ead36d2dc874c736', 'f0a589b8a16250b8784bee352aaa03f4') then
    raise exception using errcode = '55000', message = 's139: public.staff_prep_tick_v1 is not the s137 body this release was cut from: re-cut section 2 from the live body';
  end if;
  if to_regclass('public.s139_release_objects') is null then
    select string_agg(x, ', ' order by x) into v_found from (
      select distinct 'function ' || p.proname as x from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.proname = 'prep_list_changed_v1') z;
    if v_found is not null then
      raise exception using errcode = '55000', message = 's139: these exist already and were not made by s139 (no s139_release_objects marker): ' || v_found
        || '. The s139 rollback would drop them, so this release refuses: compare them with s139 and remove or rename them first';
    end if;
  end if;
end $g$;

-- 0b. the marker: what s139 made, so the rollback drops exactly that. RLS on, no policy, no API grant. ------------------------------------------------------------------------------
create table if not exists public.s139_release_objects (
  object     text primary key check (object ~ '^(function|column|constraint):[a-z0-9_.]{1,80}$'),
  created_at timestamptz not null default now()
);
alter table public.s139_release_objects enable row level security;
revoke all on public.s139_release_objects from public, anon, authenticated, service_role;
comment on table public.s139_release_objects is 's139: the objects release s139_prep_list_changed_20270116 created. The rollback drops exactly these, then this table.';
insert into public.s139_release_objects(object) values ('function:prep_list_changed_v1') on conflict (object) do nothing;

-- 1. the one alert when the list for a stay is edited ---------------------------------------------------------------------------------------------------------------------------------
create or replace function public.prep_list_changed_v1(p_property_id uuid, p_stay_key text, p_summary text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_now timestamptz := now(); v_due timestamptz; v_sum text; v_st record; v_for text; v_body text; v_rid uuid; v_push text;
begin
  if v_uid is null or public.s137_role_v1() is null or p_property_id is null or not coalesce(public.current_staff_authorized('manage_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if p_stay_key is null or p_stay_key !~ '^[0-9A-Za-z_-]{1,80}$' then return jsonb_build_object('ok', false, 'reason', 'bad_stay_key'); end if;
  v_sum := btrim(regexp_replace(coalesce(p_summary, ''), '[[:space:][:cntrl:]]+', ' ', 'g'));
  if v_sum = '' or char_length(v_sum) > 300 then return jsonb_build_object('ok', false, 'reason', 'bad_summary'); end if;

  select * into v_st from public.s137_stay_v1(p_property_id, p_stay_key);
  v_for := case when v_st.checkin_date is null then 'the next guest'
                else coalesce(v_st.first_name, 'the guest') || ' (' || to_char(v_st.checkin_date, 'Dy') || ')' end;
  v_body := left('For ' || v_for || ': ' || public.staff_redact_v1(v_sum), 200);

  perform pg_advisory_xact_lock(hashtextextended('s139_prep_list_changed:' || p_property_id::text || ':' || p_stay_key, 0));
  if exists (select 1 from public.supply_reminders s where s.property_id = p_property_id and s.kind = 'item_request_new' and s.ref = p_stay_key and s.request_id is null
                and s.push_body = v_body and s.created_at > v_now - interval '10 minutes') then
    return jsonb_build_object('ok', true, 'push', 'skipped');
  end if;
  v_due := public.supply_push_due_v1(v_now);
  insert into public.supply_reminders(property_id, kind, ref, sent_by, created_at, push_due_at, audience_roles, skip_user, push_title, push_body)
  values (p_property_id, 'item_request_new', p_stay_key, v_uid, v_now, v_due, array['cleaner', 'inspector', 'laundry'], v_uid, 'Prepare list changed', v_body)
  returning id into v_rid;
  if v_due <= v_now then perform public.supply_push_v1(array[v_rid]); v_push := 'now'; else v_push := 'deferred'; end if;
  return jsonb_build_object('ok', true, 'push', v_push);
end $$;
comment on function public.prep_list_changed_v1(uuid, text, text) is 's139: manage_operations (owner, admin). One alert to laundry, the cleaner and the inspector that the Prepare list for a stay was edited: title Prepare list changed, body For <first name> (<Dy>): <summary>. Same body within 10 minutes: skipped. {ok, push} or {ok:false, reason}.';

-- 2. only an owner or admin edits the list: staff_prep_tick_v1, the s137 body plus one check (md5 guarded above and in the forward check) ------------------------------------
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
  -- s139: the Prepare edit marks (E:x removed, E:q a new count, E:a an added item) change the list for everyone, so only an owner or admin writes them.
  if p_item_id like 'E:%' and c.role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if coalesce(p_done, false) then
    insert into public.staff_stay_marks (property_id, stay_key, kind, item_key, value, updated_by) values (c.property_id, p_stay_key, 'prep_tick', p_item_id, 'done', auth.uid())
      on conflict (property_id, stay_key, kind, item_key) do update set value = 'done', updated_by = auth.uid(), updated_at = now();
  else
    delete from public.staff_stay_marks m where m.property_id = c.property_id and m.stay_key = p_stay_key and m.kind = 'prep_tick' and m.item_key = p_item_id;
  end if;
  return jsonb_build_object('ok', true);
end $$;
comment on function public.staff_prep_tick_v1(text, text, boolean) is 's137: every staff role (laundry included). Adds (true) or removes (false) one Prepare tick for the stay. s139: a mark starting E: (an edit of the list for the stay) is owner and admin only.';

-- 3. grants (ML-21: restated, rehearsal restores are --no-acl) --------------------------------------------------------------------------------------------------------------------
revoke all on function public.prep_list_changed_v1(uuid, text, text) from public, anon, service_role;
grant execute on function public.prep_list_changed_v1(uuid, text, text) to authenticated;
revoke all on function public.staff_prep_tick_v1(text, text, boolean) from public, anon, service_role;
grant execute on function public.staff_prep_tick_v1(text, text, boolean) to authenticated;

-- forward check -------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $f$
begin
  if not (select relrowsecurity from pg_class where oid = 'public.s139_release_objects'::regclass)
     or has_table_privilege('anon', 'public.s139_release_objects', 'select') or has_table_privilege('authenticated', 'public.s139_release_objects', 'select') then
    raise exception 's139: the marker table is reachable or has RLS off'; end if;
  if not (select p.prosecdef and coalesce(p.proconfig @> array['search_path=""'], false) from pg_proc p where p.oid = 'public.prep_list_changed_v1(uuid,text,text)'::regprocedure) then
    raise exception 's139: prep_list_changed_v1 is not security definer with search_path '''''; end if;
  if has_function_privilege('anon', 'public.prep_list_changed_v1(uuid,text,text)', 'execute')
     or not has_function_privilege('authenticated', 'public.prep_list_changed_v1(uuid,text,text)', 'execute') then
    raise exception 's139: grants are wrong'; end if;
  if not has_function_privilege('authenticated', 'public.staff_prep_tick_v1(text,text,boolean)', 'execute')
     or has_function_privilege('anon', 'public.staff_prep_tick_v1(text,text,boolean)', 'execute')
     or not (select p.prosecdef and coalesce(p.proconfig @> array['search_path=""'], false) from pg_proc p where p.oid = 'public.staff_prep_tick_v1(text,text,boolean)'::regprocedure)
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_prep_tick_v1(text,text,boolean)'::regprocedure) <> 'f0a589b8a16250b8784bee352aaa03f4' then
    raise exception 's139: staff_prep_tick_v1 is not this release''s body or its grants are wrong'; end if;
end $f$;

-- PostgREST: pick up the new function now, not at the next cache reload (delivered when the apply transaction commits).
notify pgrst, 'reload schema';
