-- Rollback of 20270115000000_s138_guest_setout.sql (s138 guest set-out amounts and guest requests). NOT APPLIED.
-- Drops exactly what s138 made, as listed in its marker public.s138_release_objects (the migration refused to run if any of those objects existed before it):
-- the column inventory_items.guest_setout_qty (with its check), the columns item_requests.source and item_requests.channel (with their checks), and the functions
-- s138_guest_qty_seed_v1, inventory_item_guest_qty_set_v1, s138_item_request_core_v1 and item_request_guest_v1.
-- Puts back the s137 bodies of item_request_create_v1 (md5 of prosrc d4054fdfcf68ffd18e7ca0c7cf36cbef) and item_requests_v1 (43d2ec23de28f84fc08f26a22cfb36dd), verbatim,
-- and takes "guestQty" out of get_inventory_catalogue_v1 (pattern patch back to the s136 body, 4b64607bfaf46edc02122f83cbd44e79). Puts back the s137 bodies (the old phone-alert
-- titles) of item_request_resolve_v1 (752defbbf694867eba64edde5641f5b9) and prep_handoff_v1 (8e173dc04635a5d497140a57ab13b41f), verbatim. Refuses to run when the marker is missing.
-- Data note: every guest set-out amount is DELETED with its column. Guest requests stay as ordinary item requests (their source and channel are deleted with the columns);
-- their Follow-ups tasks, shopping-list rows and pushes stay as they are.
-- The app keeps working: it feature-detects guestQty and item_request_guest_v1 (PGRST202: "Available after the next update.").
begin;

do $g$
begin
  if to_regclass('public.s138_release_objects') is null then
    raise exception using errcode = '55000', message = 's138 rollback: no public.s138_release_objects marker, so s138 is not applied here (or not as released): nothing was changed';
  end if;
end $g$;

-- get_inventory_catalogue_v1: "guestQty" out again (before the column goes)
do $p$
declare
  v_def text;
  c_old constant text := '''optional'', i.is_optional, ''critical'', i.is_critical,';
  c_new constant text := '''optional'', i.is_optional, ''critical'', i.is_critical, ''guestQty'', i.guest_setout_qty,';
begin
  v_def := replace(pg_get_functiondef('public.get_inventory_catalogue_v1(uuid)'::regprocedure), chr(13), '');
  if (length(v_def) - length(replace(v_def, c_new, ''))) / length(c_new) = 1 then
    execute replace(v_def, c_new, c_old);
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.get_inventory_catalogue_v1(uuid)'::regprocedure) <> '4b64607bfaf46edc02122f83cbd44e79' then
    raise exception 's138 rollback: get_inventory_catalogue_v1 is not the s136 body after taking guestQty out'; end if;
end $p$;

-- item_request_create_v1 and item_requests_v1: the s137 bodies, verbatim (before the core and the columns go)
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

-- item_request_resolve_v1 and prep_handoff_v1: the s137 bodies, verbatim (the s137 phone-alert titles)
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

-- exactly the marker's objects: functions (every signature of a listed name), the constraints, then the columns
do $d$
declare r record;
begin
  for r in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in (select substr(o.object, 10) from public.s138_release_objects o where o.object like 'function:%')
            order by p.proname loop
    execute format('drop function %s', r.sig);
  end loop;
  if exists (select 1 from public.s138_release_objects o where o.object = 'constraint:inventory_items_guest_setout_qty_check') then
    alter table public.inventory_items drop constraint if exists inventory_items_guest_setout_qty_check;
  end if;
  if exists (select 1 from public.s138_release_objects o where o.object = 'constraint:item_requests_source_check') then
    alter table public.item_requests drop constraint if exists item_requests_source_check;
  end if;
  if exists (select 1 from public.s138_release_objects o where o.object = 'constraint:item_requests_channel_check') then
    alter table public.item_requests drop constraint if exists item_requests_channel_check;
  end if;
  for r in select split_part(substr(o.object, 8), '.', 1) t, split_part(substr(o.object, 8), '.', 2) c from public.s138_release_objects o where o.object like 'column:%' order by o.object loop
    execute format('alter table public.%I drop column if exists %I', r.t, r.c);
  end loop;
end $d$;

drop table public.s138_release_objects;

-- grants and comments as s137 / s132 left them
revoke all on function public.item_request_create_v1(uuid, text, jsonb, text) from public, anon, service_role;
revoke all on function public.item_requests_v1(uuid, text) from public, anon, service_role;
revoke all on function public.get_inventory_catalogue_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.item_request_create_v1(uuid, text, jsonb, text) to authenticated;
grant execute on function public.item_requests_v1(uuid, text) to authenticated;
grant execute on function public.get_inventory_catalogue_v1(uuid) to authenticated;
revoke all on function public.item_request_resolve_v1(uuid, text, text) from public, anon, service_role;
revoke all on function public.prep_handoff_v1(uuid, text, text, text) from public, anon, service_role;
grant execute on function public.item_request_resolve_v1(uuid, text, text) to authenticated;
grant execute on function public.prep_handoff_v1(uuid, text, text, text) to authenticated;
comment on function public.item_request_create_v1(uuid, text, jsonb, text) is 's137: read_operations (laundry included). 1 to 10 lines; low or out catalogue items to the shopping list (6 h per item); one Follow-ups task; one push to owners, admins and the other side, never the requester.';
comment on function public.item_requests_v1(uuid, text) is 's137: read_operations. scope mine | open | recent (14 days). Owner and admin see all; others their own plus the open ones. Free text redacted.';

do $f$
begin
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_request_create_v1(uuid,text,jsonb,text)'::regprocedure) <> 'd4054fdfcf68ffd18e7ca0c7cf36cbef'
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_requests_v1(uuid,text)'::regprocedure) <> '43d2ec23de28f84fc08f26a22cfb36dd' then
    raise exception 's138 rollback: item_request_create_v1 or item_requests_v1 is not the s137 body'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.item_request_resolve_v1(uuid,text,text)'::regprocedure) <> '752defbbf694867eba64edde5641f5b9'
     or (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.prep_handoff_v1(uuid,text,text,text)'::regprocedure) <> '8e173dc04635a5d497140a57ab13b41f' then
    raise exception 's138 rollback: item_request_resolve_v1 or prep_handoff_v1 is not the s137 body'; end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and ((table_name = 'inventory_items' and column_name = 'guest_setout_qty')
               or (table_name = 'item_requests' and column_name in ('source', 'channel'))))
     or to_regprocedure('public.item_request_guest_v1(uuid,text,jsonb,text,text)') is not null
     or to_regprocedure('public.s138_item_request_core_v1(uuid,text,jsonb,text,text,text)') is not null then
    raise exception 's138 rollback: an s138 object is still there'; end if;
end $f$;

notify pgrst, 'reload schema';

commit;
