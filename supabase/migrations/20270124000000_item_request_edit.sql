-- item_request_edit_20270124: Staff 3.8.6 item 10. Admin edits, removes and restores (Undo) a guest or staff extra-items request on the
-- "Extra items requested" card (Lloyd 2026-12-19/20: mockup item10-v3 approved, "yes to 10 sql migration", "apply the item 10 SQL migration").
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- HISTORY: the body of this file (all but the push lines in remove/restore) was applied by hand to production on 2026-12-20 ~02:10 Manila
-- (docs/mockup-386/item10-migration-APPLIED.sql in the Cascade folder, no ledger row). This migration makes the chain match production and adds
-- the push cancel. Every statement is idempotent, so applying it on top of the hand-applied state is safe.
--
-- WHAT IT ADDS
--   item_requests       status may be 'removed' (a soft delete: the row stays as history); column edited_at.
--   authenticated       item_request_edit_v1(uuid, jsonb, text)  only an open request; items validated like item_request_create_v1; manage_operations.
--                       item_request_remove_v1(uuid[])           open -> removed (1..50 ids); closes its Follow-ups task; cancels its unsent
--                                                                item_request_new push (push_status 'request_removed').
--                       item_request_restore_v1(uuid[])          removed -> open within 1 hour (the Undo); puts the cancelled push back in the
--                                                                deferred queue (the 07:00 job sends it if it is still within its day).
--   item_requests_v1    and guest_prep_memory_v1 skip status 'removed'.
-- No push and no notice to the requester on edit or remove (owner rule). Grants: authenticated only; each function checks manage_operations.

do $g$
begin
  if to_regclass('public.item_requests') is null
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'supply_reminders' and column_name = 'request_id') then
    raise exception using errcode = '55000', message = 'item_request_edit: item_requests / supply_reminders.request_id missing (s137 applied?)';
  end if;
end $g$;


alter table public.item_requests drop constraint if exists item_requests_status_check;
alter table public.item_requests add constraint item_requests_status_check check (status in ('open', 'done', 'cant_get', 'removed'));
alter table public.item_requests add column if not exists edited_at timestamptz;

-- edit: only an open request; items [{item_id|null, name, qty}] 1..10, validated like item_request_create_v1 (s137 ~470-490): qty a number 1..20, item_id an active catalogue item of the
-- request's property, no duplicates, the stored name is the catalogue name; a free line needs a name. note optional.
create or replace function public.item_request_edit_v1(p_request_id uuid, p_items jsonb, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); r public.item_requests%rowtype; v_note text; v_line jsonb; v_qty int; v_id uuid; v_name text; v_seen uuid[] := '{}'; v_out jsonb := '[]'::jsonb;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select * into r from public.item_requests q where q.id = p_request_id;
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;  -- same answer as a request you may not touch: no id probing
  if not coalesce(public.current_staff_authorized('manage_operations', r.property_id), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if r.status <> 'open' then return jsonb_build_object('ok', false, 'reason', 'not_open'); end if;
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
      select i2.name into v_name from public.inventory_items i2 where i2.id = v_id and i2.property_id = r.property_id and i2.is_active;
      if v_name is null or v_id = any (v_seen) then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;
      v_seen := v_seen || v_id;
    else
      v_name := btrim(regexp_replace(coalesce(v_line ->> 'name', ''), '[[:cntrl:]]+', ' ', 'g'));
      if char_length(v_name) not between 1 and 80 then return jsonb_build_object('ok', false, 'reason', 'bad_items'); end if;
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('item_id', v_id, 'name', v_name, 'qty', v_qty));
  end loop;
  v_note := nullif(btrim(left(btrim(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]+', ' ', 'g')), 500)), '');
  update public.item_requests set items = v_out, note = v_note, edited_at = now() where id = r.id and status = 'open';
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_open'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- remove (soft): one or many; closes the Follow-ups task; reports how many had been prepared is the app's job (it reads the tick state before it asks)
create or replace function public.item_request_remove_v1(p_request_ids uuid[])
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_n int := 0; r public.item_requests%rowtype; i uuid;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_request_ids is null or cardinality(p_request_ids) not between 1 and 50 then return jsonb_build_object('ok', false, 'reason', 'bad_ids'); end if;
  foreach i in array p_request_ids loop
    if exists (select 1 from public.item_requests q where q.id = i and not coalesce(public.current_staff_authorized('manage_operations', q.property_id), false)) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  end loop;
  foreach i in array p_request_ids loop
    select * into r from public.item_requests q where q.id = i;
    if not found then continue; end if;
    if not coalesce(public.current_staff_authorized('manage_operations', r.property_id), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
    update public.item_requests set status = 'removed', resolved_by = v_uid, resolved_at = now(), resolved_note = null where id = r.id and status = 'open';
    if found then
      v_n := v_n + 1;
      update public.follow_up_tasks set status = 'done', completed_at = now(), completed_by = v_uid, updated_at = now(), version = version + 1, completion_note = 'Removed by admin.'
       where idempotency_key = 'system:item_request:' || r.id::text and status in ('open', 'in_progress');
      -- an unsent (quiet-hours) push is cancelled; the 07:00 job only sends rows with push_status null. A push already sent cannot be recalled.
      update public.supply_reminders set push_status = 'request_removed'
       where request_id = r.id and kind = 'item_request_new' and pushed_at is null and push_status is null;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'removed', v_n);
end $$;

-- restore (the Undo): only a request that was removed; the Follow-ups task is not reopened (staff see the request again on their checklist)
create or replace function public.item_request_restore_v1(p_request_ids uuid[])
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_n int := 0; r public.item_requests%rowtype; i uuid;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_request_ids is null or cardinality(p_request_ids) not between 1 and 50 then return jsonb_build_object('ok', false, 'reason', 'bad_ids'); end if;
  foreach i in array p_request_ids loop
    if exists (select 1 from public.item_requests q where q.id = i and not coalesce(public.current_staff_authorized('manage_operations', q.property_id), false)) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  end loop;
  foreach i in array p_request_ids loop
    select * into r from public.item_requests q where q.id = i;
    if not found then continue; end if;
    if not coalesce(public.current_staff_authorized('manage_operations', r.property_id), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
    update public.item_requests set status = 'open', resolved_by = null, resolved_at = null, resolved_note = null where id = r.id and status = 'removed' and resolved_at > now() - interval '1 hour';
    if found then
      v_n := v_n + 1;
      -- the push that remove cancelled goes back: still in quiet hours = the deferred queue (07:00 job); already due = sent now (supply_push_v1 never raises)
      update public.supply_reminders set push_status = null
       where request_id = r.id and kind = 'item_request_new' and pushed_at is null and push_status = 'request_removed';
      perform public.supply_push_v1(array(select s.id from public.supply_reminders s where s.request_id = r.id and s.kind = 'item_request_new'
                                            and s.pushed_at is null and s.push_status is null and s.push_due_at <= now()));
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'restored', v_n);
end $$;

revoke all on function public.item_request_edit_v1(uuid, jsonb, text), public.item_request_remove_v1(uuid[]), public.item_request_restore_v1(uuid[]) from public, anon, service_role;
grant execute on function public.item_request_edit_v1(uuid, jsonb, text), public.item_request_remove_v1(uuid[]), public.item_request_restore_v1(uuid[]) to authenticated;

-- patched live bodies: removed requests are hidden from the requester list and the prep memory
CREATE OR REPLACE FUNCTION public.guest_prep_memory_v1(p_property_id uuid, p_stay_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
     where r.property_id = p_property_id and r.stay_key = any (v_keys) and r.status <> 'removed'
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
end $function$
;

CREATE OR REPLACE FUNCTION public.item_requests_v1(p_property_id uuid, p_scope text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
               and (v_admin or q.requested_by = v_uid or q.status = 'open') and q.status <> 'removed'
               and case p_scope when 'mine' then q.requested_by = v_uid
                                when 'open' then q.status = 'open'
                                else q.created_at > now() - interval '14 days' or q.resolved_at > now() - interval '14 days' or q.status = 'open' end
             order by q.created_at desc, q.id limit 50) r), '[]'::jsonb));
end $function$
;

-- backfill: a request removed through the hand-applied version (before the push cancel existed) does not get its unsent push at 07:00
update public.supply_reminders s set push_status = 'request_removed'
 where s.kind = 'item_request_new' and s.pushed_at is null and s.push_status is null
   and exists (select 1 from public.item_requests q where q.id = s.request_id and q.status = 'removed');

notify pgrst, 'reload schema';
