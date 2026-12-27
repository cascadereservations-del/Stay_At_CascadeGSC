-- guest_ask_on_stay_20270207: what a guest typed on the booking site under "Anything we should prepare?" reaches the people who prepare the stay
-- (owner, 25 Dec 2026: "all interactions, notices should be in the cascade app, not in telegram"). DRAFT: applying it needs the owner's own yes.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- The site puts the words in front of the booking's notes: "Please prepare: extra bed, baby cot. With: ... . Paying by GCash". An admin reads them on the request
-- (staff_inquiry_details_v1 sends the notes already). Until now confirming the booking left them behind.
--   guest_site_ask_v1         the guest's words out of those notes, or null.
--   guest_ask_to_stay_v1      puts them on the stay as an ordinary guest request (item_requests, source guest, channel site): both checklists show it as
--                             "Extra items . Requested by guest", staff tick it, an owner or admin edits or removes it. One per stay. The words are split and
--                             masked by guest_request_items_v1, like a saved "Request:" note. The cleaner side and supplies get the one push a guest request sends;
--                             the admins do not, one of them has just confirmed the booking.
--   calendar_guest_ask        runs it when a direct stay becomes confirmed, by any road (the app, Telegram, recorded by hand). A stay that is cancelled takes its open
--                             request off the lists; confirmed again, it is back. It never stops the booking: any error is a warning.
--   At the end: stays that are confirmed already get theirs, with no push.
-- Rollback: supabase/rollbacks/20270207_guest_ask_on_stay.sql

do $g$
declare r text;
begin
  foreach r in array array['public.guest_request_items_v1(text)', 'public.staff_redact_v1(text)', 'public.s137_stay_key_v1(text)', 'public.s137_stay_v1(uuid,text)',
                           'public.s137_items_text_v1(jsonb)', 'public.s137_push_items_text_v1(jsonb)', 'public.supply_push_due_v1(timestamptz)', 'public.supply_push_v1(uuid[])',
                           'public.system_task_open_v1(uuid,text,text,text,text,text)'] loop
    if to_regprocedure(r) is null then raise exception 'guest ask on stay: % is missing', r using errcode = '55000'; end if;
  end loop;
end $g$;

alter table public.item_requests drop constraint if exists item_requests_channel_check;
alter table public.item_requests add constraint item_requests_channel_check check (channel is null or channel in ('airbnb', 'messenger', 'call', 'site'));
comment on column public.item_requests.channel is 'Where the guest asked: airbnb, messenger, call (typed in by an owner or admin) or site (the guest''s own words from the booking site). Staff requests: null.';
create unique index if not exists item_requests_site_uq on public.item_requests(property_id, stay_key) where channel = 'site';

-- "Please prepare: <words>. With: <names>. Paying by GCash. ₱800 refundable deposit sent together" -> <words>. The site writes the parts after the words itself, so the
-- last of each is the site's and anything like it before that is the guest's.
create or replace function public.guest_site_ask_v1(p_notes text)
returns text language sql immutable set search_path = '' as $$
  select case when w.t !~* '^(none|no|nope|nothing|n/?a|wala|[-.]+)[.!]*$' then nullif(w.t, '') end -- "None" is not a request
    from (select btrim(left(regexp_replace(regexp_replace(regexp_replace(
           substring(p_notes from '(?:^|\. )Please prepare: (.*)$'),
           '^(.*)\. Paying by (bank transfer|GCash)(\. .*)?$', '\1'), '^(.*)\. With: .*$', '\1'), '[[:space:][:cntrl:]]+', ' ', 'g'), 300)) as t) w;
$$;
revoke all on function public.guest_site_ask_v1(text) from public, anon, authenticated, service_role;
comment on function public.guest_site_ask_v1(text) is 'What the guest typed under "Anything we should prepare?" on the booking site, out of the booking''s notes. Internal.';

create or replace function public.guest_ask_to_stay_v1(p_property_id uuid, p_uid text, p_push boolean)
returns uuid language plpgsql volatile security definer set search_path = '' as $$
declare
  v_ask text; v_key text := public.s137_stay_key_v1(p_uid); v_items jsonb; v_all text; v_by uuid := auth.uid(); v_role text; v_req uuid; v_rid uuid; v_st record; v_due timestamptz;
begin
  if p_uid is null or p_uid !~ '^cascade-direct-[0-9a-fA-F-]{36}$' then return null; end if; -- the uid a direct stay has once it is confirmed: the app's key comes from it
  select public.guest_site_ask_v1(b.notes) into v_ask from public.booking_inquiries b
   where b.id = right(p_uid, 36)::uuid and b.property_id = p_property_id and b.source = 'direct';
  if v_ask is null then return null; end if;

  -- a stay that came back after a cancel: its request too, unless a person had removed it
  update public.item_requests q set status = 'open', resolved_at = null, resolved_note = null
   where q.property_id = p_property_id and q.stay_key = v_key and q.channel = 'site' and q.status = 'removed' and q.resolved_by is null returning q.id into v_req;
  if v_req is not null then
    update public.follow_up_tasks f set status = 'open', completed_at = null, completed_by = null, completion_note = null, updated_at = now(), version = f.version + 1
     where f.idempotency_key = 'system:item_request:' || v_req::text and f.status = 'done';
    update public.supply_reminders s set push_status = null where s.request_id = v_req and s.kind = 'item_request_new' and s.pushed_at is null and s.push_status = 'request_removed';
    return v_req;
  end if;

  -- | and [ ] mean something in saved notes, never in a guest's words
  select jsonb_agg(jsonb_build_object('item_id', null, 'name', upper(left(l.label, 1)) || substr(l.label, 2, 79), 'qty', 1) order by l.o), string_agg(l.label, '' order by l.o) into v_items, v_all
    from public.guest_request_items_v1('Request: ' || translate(v_ask, '|[]', '   ')) l;
  if v_items is null then return null; end if;

  -- requested_by is a staff account: whoever confirmed the booking, else (confirmed in Telegram) the owner. The app shows "From the booking site", not the name.
  select p.role into v_role from public.staff_access_profiles p where p.user_id = v_by and p.disabled_at is null;
  if v_role is null then
    select p.user_id, p.role into v_by, v_role from public.staff_access_profiles p where p.role in ('owner', 'admin') and p.disabled_at is null
     order by (p.role = 'owner') desc, p.created_at, p.user_id limit 1;
  end if;
  if v_by is null then return null; end if;

  insert into public.item_requests(property_id, stay_key, requested_by, requester_role, items, note, source, channel)
  values (p_property_id, v_key, v_by, v_role, v_items,
          -- the whole of a long request, when its line was cut
          case when regexp_replace(v_all, '[;,[:space:]]', '', 'g') <> regexp_replace(v_ask, '[;,[:space:]]', '', 'g') then nullif(btrim(public.staff_redact_v1(v_ask)), '') end,
          'guest', 'site')
  on conflict (property_id, stay_key) where channel = 'site' do nothing returning id into v_req;
  if v_req is null then return null; end if; -- there already

  select * into v_st from public.s137_stay_v1(p_property_id, v_key);
  perform public.system_task_open_v1(p_property_id, 'item_request', v_req::text,
    left(public.staff_redact_v1('Extra items requested by guest: ' || coalesce(public.s137_items_text_v1(v_items), 'Items')), 200),
    'Asked on the booking site' || coalesce(' for the stay arriving ' || to_char(v_st.checkin_date, 'Dy DD Mon'), '') || '.', 'normal');
  if p_push then
    v_due := public.supply_push_due_v1(now());
    insert into public.supply_reminders(property_id, kind, ref, sent_by, push_due_at, audience_roles, skip_user, push_title, push_body, request_id)
    values (p_property_id, 'item_request_new', v_req::text, v_by, v_due, array['cleaner', 'inspector', 'supplies', 'laundry'], v_by, 'Extra items requested: guest',
            left(coalesce(public.s137_push_items_text_v1(v_items), 'Items') || coalesce(' for ' || v_st.first_name || ' (' || to_char(v_st.checkin_date, 'Dy') || ')', ''), 200), v_req)
    returning id into v_rid;
    if v_due <= now() then perform public.supply_push_v1(array[v_rid]); end if;
  end if;
  return v_req;
end $$;
revoke all on function public.guest_ask_to_stay_v1(uuid, text, boolean) from public, anon, authenticated, service_role;
comment on function public.guest_ask_to_stay_v1(uuid, text, boolean) is 'The guest''s request from the booking site as a guest request on the stay (item_requests, channel site), once per stay. Internal.';

create or replace function public.fn_calendar_guest_ask()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and old.status is not distinct from new.status and old.uid is not distinct from new.uid then return null; end if;
  begin
    if new.status = 'confirmed' then
      perform public.guest_ask_to_stay_v1(new.property_id, new.uid, new.checkout_date >= (now() at time zone 'Asia/Manila')::date);
    else
      with gone as (update public.item_requests q set status = 'removed', resolved_by = null, resolved_at = now(), resolved_note = null
                     where q.property_id = new.property_id and q.stay_key = public.s137_stay_key_v1(new.uid) and q.channel = 'site' and q.status = 'open' returning q.id),
           task as (update public.follow_up_tasks f set status = 'done', completed_at = now(), updated_at = now(), version = f.version + 1, completion_note = 'Closed automatically: the stay was cancelled.'
                      from gone g where f.idempotency_key = 'system:item_request:' || g.id::text and f.status in ('open', 'in_progress'))
      update public.supply_reminders s set push_status = 'request_removed' from gone g
       where s.request_id = g.id and s.kind = 'item_request_new' and s.pushed_at is null and s.push_status is null;
    end if;
  exception when others then
    raise warning 'fn_calendar_guest_ask %: %', new.uid, sqlerrm; -- a booking is never stopped by its request
  end;
  return null;
end $$;
revoke all on function public.fn_calendar_guest_ask() from public, anon, authenticated, service_role;
drop trigger if exists calendar_guest_ask on public.calendar_events;
create trigger calendar_guest_ask after insert or update of status, uid on public.calendar_events
for each row when (new.source = 'direct' and new.status in ('confirmed', 'cancelled') and new.uid ~ '^cascade-direct-[0-9a-fA-F-]{36}$')
execute function public.fn_calendar_guest_ask();

-- Stays confirmed between the site's change and this one: on the lists, no push.
select public.guest_ask_to_stay_v1(c.property_id, c.uid, false)
  from public.calendar_events c
 where c.source = 'direct' and c.status = 'confirmed' and c.checkout_date >= (now() at time zone 'Asia/Manila')::date and c.uid ~ '^cascade-direct-[0-9a-fA-F-]{36}$';
