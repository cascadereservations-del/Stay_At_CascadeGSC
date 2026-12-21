-- r5_server_20270128 (3 of 7): who is staying, the lead guest, guest face thumbnails and guest phones for the Cascade Staff app 3.9.0
-- (round 5, owner approval 2026-12-20). Build spec r5 "Server contracts" items 6, 7 and 8.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   stay_staying.lead_companion_id   uuid null -> guest_companions(id) on delete set null: the person the stay is FOR when the booker books
--                                    for someone else ("With Rita · booked by Mark"). History action 'lead' (stay_staying_history).
--   set_stay_lead_v1(text, uuid)     sets or clears (null) the lead of a stay. Gate = set_stay_staying_v1's: submit_cleaning (owner, admin,
--                                    inspector, cleaner); staff without manage_operations only on the current or next stay and only while no
--                                    lead is set (review fix). The companion must belong to the stay's guest. Same advisory lock as
--                                    set_stay_staying_v1, version bump, history row. Same lead again = unchanged, no bump.
--   staff_primary_id_path_v1(uuid)   prefers the lead's ID photo (lead of the guest's current or next stay, else the latest stay with a lead),
--                                    then the old rule (companion named like the guest, else the oldest photo). So staff_guest_card_v1, the
--                                    storage policy (staff_can_view_guest_id_object_v1) and every face box follow the lead with no other change.
--   guest_companions.id_face_thumb_path  path of a small face crop in the new PRIVATE bucket guest-faces (2 MB, jpeg/webp/png; "<companion id>/<file>"), null until a
--                                    cropper writes it with set_id_face_thumb_v1 (service_role). Reset to null when the ID photo changes.
--                                    NOTE: nothing writes crops yet (id-face-locate stores only the box); see the build spec's contract changes.
--   storage policy "guest faces staff read": owner/admin read every crop; other staff only the crops of the guest in the house or arriving next.
--   staff_stay_people_v1(text)       {ok, stay_uid, booker:{name, phone}, booker_staying, count, people:[{companion_id, name, age_group, is_lead,
--                                    phone, has_id, face_path}]} (has_id = an ID photo is on file; the flag only, never the path). owner/admin any stay; cleaner/supplies (old value laundry too) only the current or next stay, and phones only from
--                                    24 h before check-in to check-out (Manila clock, house_times), else phone null. Never e-mail, never an ID path.
--   staff_guest_faces_v1(text[])     {ok, faces:[{stay_uid, companion_id, path}]}: crop paths only, one batch (at most 60 stays). owner/admin any
--                                    stay of their houses; other staff only the current or next stay.
-- Guards (55000, nothing changes): staff_primary_id_path_v1 must be the 20261005120000 body or this release's; the history action check must
-- be the s120 list or this release's. Rollback: supabase/rollbacks/20270128_r5_who_is_staying.sql

do $g$
declare v text; c text;
begin
  if to_regclass('public.stay_staying') is null or to_regclass('public.guest_companions') is null or to_regclass('public.stay_staying_history') is null then
    raise exception 'r5 who is staying: stay_staying / stay_staying_history / guest_companions missing (s119 applied?)' using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.staff_primary_id_path_v1(uuid)');
  if v is null or v not in ('16524051ea4b9fde853a8f0226433125', '6ac1b20f258db799f35ef2ca9ce2e4b5') then
    raise exception 'r5 who is staying: staff_primary_id_path_v1 is not a known body (md5 %): re-cut it from the live body', coalesce(v, 'missing') using errcode = '55000';
  end if;
  select pg_get_constraintdef(k.oid) into c from pg_constraint k where k.conrelid = 'public.stay_staying_history'::regclass and k.conname = 'stay_staying_history_action_check';
  if c is distinct from 'CHECK ((action = ANY (ARRAY[''set''::text, ''accept''::text, ''reject''::text, ''suggest''::text, ''count''::text])))'
     and c is distinct from 'CHECK ((action = ANY (ARRAY[''set''::text, ''accept''::text, ''reject''::text, ''suggest''::text, ''count''::text, ''lead''::text])))' then
    raise exception 'r5 who is staying: stay_staying_history_action_check is not the s120 list (%)', coalesce(c, 'missing') using errcode = '55000';
  end if;
end $g$;

-- 1. the lead -------------------------------------------------------------------------------------------------------------------------------------
alter table public.stay_staying add column if not exists lead_companion_id uuid references public.guest_companions(id) on delete set null;
create index if not exists stay_staying_lead_idx on public.stay_staying(lead_companion_id) where lead_companion_id is not null;
comment on column public.stay_staying.lead_companion_id is 'r5: the companion the stay is for (lead guest) when the booker books for someone else. null = the old rule (the guest''s own row). Set with set_stay_lead_v1.';

alter table public.stay_staying_history drop constraint if exists stay_staying_history_action_check;
alter table public.stay_staying_history add constraint stay_staying_history_action_check check (action in ('set', 'accept', 'reject', 'suggest', 'count', 'lead'));

create or replace function public.set_stay_lead_v1(p_stay_uid text, p_companion_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_role text := public.r5_caller_role_v1();
  e public.calendar_events%rowtype;
  v_n int; v_guest uuid; v_row public.stay_staying%rowtype; v_before jsonb; v_manage boolean;
begin
  if auth.uid() is null or v_role is null or not public.staff_access_allowed(v_role, 'submit_cleaning', null, null) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_stay_uid is null or btrim(p_stay_uid) = '' then raise exception 'uid_required' using errcode = '22023'; end if;
  select count(*) into v_n from public.calendar_events x
   where x.uid = p_stay_uid and x.status = 'confirmed' and public.current_staff_authorized('submit_cleaning', x.property_id);
  if v_n = 0 then raise exception 'stay_not_found' using errcode = 'P0002'; end if;
  if v_n > 1 then raise exception 'stay_ambiguous' using errcode = '22023'; end if;
  select * into e from public.calendar_events x
   where x.uid = p_stay_uid and x.status = 'confirmed' and public.current_staff_authorized('submit_cleaning', x.property_id);
  -- review fix: staff (no manage_operations) only on the current or next stay, and only while no lead is set; owner/admin always
  v_manage := public.current_staff_authorized('manage_operations', e.property_id);
  if not v_manage and not exists (select 1 from public.staff_current_next_stays_v1(e.property_id) s where s.uid = e.uid) then
    raise exception 'not_current_or_next' using errcode = '42501';
  end if;
  if p_companion_id is not null then
    v_guest := public.staff_stay_guest_id_v1(e.property_id, e.uid, e.linked_reservation_id, e.checkin_date, e.checkout_date);
    if v_guest is null or not exists (select 1 from public.guest_companions c where c.id = p_companion_id and c.guest_id = v_guest and c.property_id = e.property_id) then
      raise exception 'companion_not_on_stay' using errcode = '22023';
    end if;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(e.property_id::text || '/' || e.uid, 0));
  select * into v_row from public.stay_staying s where s.property_id = e.property_id and s.stay_uid = e.uid for update;
  if found and v_row.lead_companion_id is not distinct from p_companion_id then
    return jsonb_build_object('ok', true, 'stay_uid', e.uid, 'lead_companion_id', v_row.lead_companion_id, 'version', v_row.version, 'changed', false);
  end if;
  if not v_manage and found and v_row.lead_companion_id is not null then
    raise exception 'lead_already_set' using errcode = '42501';
  end if;
  if not found and p_companion_id is null then
    return jsonb_build_object('ok', true, 'stay_uid', e.uid, 'lead_companion_id', null, 'version', 0, 'changed', false);
  end if;
  if v_row.stay_uid is null then
    v_before := null;
    insert into public.stay_staying(property_id, stay_uid, lead_companion_id, version, updated_by)
    values (e.property_id, e.uid, p_companion_id, 1, auth.uid()) returning * into v_row;
  else
    v_before := to_jsonb(v_row);
    update public.stay_staying set lead_companion_id = p_companion_id, version = version + 1, updated_by = auth.uid(), updated_at = now()
     where property_id = e.property_id and stay_uid = e.uid returning * into v_row;
  end if;
  insert into public.stay_staying_history(property_id, stay_uid, action, before_state, after_state, changed_by)
  values (e.property_id, e.uid, 'lead', v_before, to_jsonb(v_row), auth.uid());
  return jsonb_build_object('ok', true, 'stay_uid', e.uid, 'lead_companion_id', v_row.lead_companion_id, 'version', v_row.version, 'changed', true);
end $$;
revoke all on function public.set_stay_lead_v1(text, uuid) from public, anon, service_role;
grant execute on function public.set_stay_lead_v1(text, uuid) to authenticated;
comment on function public.set_stay_lead_v1(text, uuid) is 'r5: set (companion id) or clear (null) the lead guest of a confirmed stay. submit_cleaning (owner, admin, inspector, cleaner), like set_stay_staying_v1; staff without manage_operations only on the current or next stay and only while no lead is set (42501 not_current_or_next / lead_already_set). The companion must belong to the stay''s guest. History action lead.';

-- 2. the ID photo shown for a guest follows the lead ---------------------------------------------------------------------------------------------
create or replace function public.staff_primary_id_path_v1(p_guest_id uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(
    (select c.id_photo_path
       from public.stay_staying s
       join public.guest_companions c on c.id = s.lead_companion_id
       left join public.calendar_events e on e.property_id = s.property_id and e.uid = s.stay_uid
      where s.lead_companion_id is not null and c.guest_id = p_guest_id and c.id_photo_path is not null
      order by (e.checkout_date >= (now() at time zone 'Asia/Manila')::date) desc nulls last,
               case when e.checkout_date >= (now() at time zone 'Asia/Manila')::date then e.checkin_date end asc nulls last,
               e.checkout_date desc nulls last, s.updated_at desc
      limit 1),
    (select c.id_photo_path
       from public.guest_companions c join public.guests g on g.id = c.guest_id
      where c.guest_id = p_guest_id and c.id_photo_path is not null
      order by (lower(btrim(c.name)) = lower(btrim(g.name))) desc, c.created_at, c.id
      limit 1));
$$;

-- 3. face crops ----------------------------------------------------------------------------------------------------------------------------------
alter table public.guest_companions add column if not exists id_face_thumb_path text
  constraint guest_companions_face_thumb_shape check (id_face_thumb_path is null or id_face_thumb_path ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}\.(webp|jpg|jpeg|png)$');
comment on column public.guest_companions.id_face_thumb_path is 'r5: a small face crop of the ID photo in the private guest-faces bucket ("<companion id>/<file>"). Written by set_id_face_thumb_v1 (service role); reset to null when id_photo_path changes. Staff see crops, never the ID.';

create or replace function public.guest_companions_reset_face_thumb()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.id_photo_path is distinct from old.id_photo_path then new.id_face_thumb_path := null; end if;
  return new;
end $$;
revoke all on function public.guest_companions_reset_face_thumb() from public, anon, authenticated, service_role;
drop trigger if exists guest_companions_reset_face_thumb on public.guest_companions;
create trigger guest_companions_reset_face_thumb before update of id_photo_path on public.guest_companions
  for each row execute function public.guest_companions_reset_face_thumb();

create or replace function public.set_id_face_thumb_v1(p_companion_id uuid, p_photo_path text, p_thumb_path text)
returns boolean language plpgsql volatile security definer set search_path = '' as $$
declare v_n integer;
begin
  if p_companion_id is null or p_photo_path is null or p_thumb_path is null or left(p_thumb_path, 37) <> p_companion_id::text || '/' then return false; end if;
  begin
    update public.guest_companions c set id_face_thumb_path = p_thumb_path where c.id = p_companion_id and c.id_photo_path = p_photo_path;
    get diagnostics v_n = row_count;
  exception when check_violation then
    return false;
  end;
  return v_n = 1;
end $$;
revoke all on function public.set_id_face_thumb_v1(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.set_id_face_thumb_v1(uuid, text, text) to service_role;
comment on function public.set_id_face_thumb_v1(uuid, text, text) is 'r5 (service role): store the face crop path of a companion''s ID photo, only while the row still holds that photo (a replaced photo = false). A bad path = false, never raises.';

-- review fix: small images only (2 MB, jpeg/webp/png). Rollback keeps the bucket and these limits (storage objects are not deleted by SQL).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('guest-faces', 'guest-faces', false, 2097152, array['image/jpeg', 'image/webp', 'image/png'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- the one helper the storage policy calls (policies run as the caller, so authenticated needs execute on it)
create or replace function public.staff_can_view_guest_face_v1(p_name text)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (
    select 1 from public.guest_companions c
     where c.id_face_thumb_path = p_name
       and (public.current_staff_authorized('manage_operations', c.property_id)
            or (public.staff_may_see_guest_id_v1(c.property_id)
                and exists (select 1 from public.staff_current_next_stays_v1(c.property_id) s where s.guest_id = c.guest_id))));
$$;
revoke all on function public.staff_can_view_guest_face_v1(text) from public, anon, service_role;
grant execute on function public.staff_can_view_guest_face_v1(text) to authenticated;
comment on function public.staff_can_view_guest_face_v1(text) is 'r5: may the caller read this face crop? owner/admin: any crop of their houses; other staff (read_operations): crops of the guest in the house or arriving next.';

drop policy if exists "guest faces staff read" on storage.objects;
create policy "guest faces staff read" on storage.objects for select to authenticated
  using (bucket_id = 'guest-faces' and public.staff_can_view_guest_face_v1(name));

-- 4. people of a stay, phones in the window ------------------------------------------------------------------------------------------------------
create or replace function public.staff_stay_people_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := public.r5_caller_role_v1();
  e public.calendar_events%rowtype;
  v_n int; v_manage boolean; v_phones boolean; v_guest uuid; v_hv jsonb; v_in timestamp; v_out timestamp; v_now timestamp := (now() at time zone 'Asia/Manila');
  v_st public.stay_staying%rowtype; v_names text[]; v_booker text; v_bphone text; v_people jsonb; v_lead uuid; v_booker_staying boolean;
begin
  if auth.uid() is null or v_role is null or v_role not in ('owner', 'admin', 'cleaner', 'supplies', 'laundry') then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_stay_uid is null or btrim(p_stay_uid) = '' then raise exception 'uid_required' using errcode = '22023'; end if;
  select count(*) into v_n from public.calendar_events x where x.uid = p_stay_uid and x.status = 'confirmed' and public.current_staff_authorized('read_operations', x.property_id);
  if v_n = 0 then raise exception 'stay_not_found' using errcode = 'P0002'; end if;
  if v_n > 1 then raise exception 'stay_ambiguous' using errcode = '22023'; end if;
  select * into e from public.calendar_events x where x.uid = p_stay_uid and x.status = 'confirmed' and public.current_staff_authorized('read_operations', x.property_id);
  v_manage := public.current_staff_authorized('manage_operations', e.property_id);
  if not v_manage and not exists (select 1 from public.staff_current_next_stays_v1(e.property_id) s where s.uid = e.uid) then
    raise exception 'not_current_or_next' using errcode = '42501';
  end if;
  -- phones: owner/admin always; staff from 24 h before check-in time to check-out time (stay times, else house_times, else 14:00 / 12:00), Manila clock
  select coalesce((select s.value from public.app_settings s where s.key = 'house_times'), '{}'::jsonb) into v_hv;
  v_in := e.checkin_date + coalesce(e.checkin_time, case when v_hv->>'check_in' ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then (v_hv->>'check_in')::time end, time '14:00');
  v_out := e.checkout_date + coalesce(e.checkout_time, case when v_hv->>'check_out' ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' then (v_hv->>'check_out')::time end, time '12:00');
  v_phones := v_manage or (v_now >= v_in - interval '24 hours' and v_now < v_out);

  v_guest := public.staff_stay_guest_id_v1(e.property_id, e.uid, e.linked_reservation_id, e.checkin_date, e.checkout_date);
  select * into v_st from public.stay_staying s where s.property_id = e.property_id and s.stay_uid = e.uid;
  v_names := case when v_st.names is null then '{}'::text[]
                  else array(select btrim(x) from unnest(string_to_array(v_st.names, ',')) x where btrim(x) <> '') end;
  select coalesce(nullif(btrim(d.display_name), ''), nullif(btrim(g.name), ''), nullif(btrim(e.guest_name), '')),
         coalesce(nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''), nullif(btrim(d.contact_number), ''), nullif(btrim(e.guest_phone), ''))
    into v_booker, v_bphone
    from (select 1) o left join public.guests g on g.id = v_guest left join public.guest_profile_details d on d.guest_id = v_guest;

  with comp as (
    select c.id, btrim(c.name) as name, c.age_group, nullif(btrim(c.contact_number), '') as phone, c.id_face_thumb_path, c.created_at,
           c.id_photo_path is not null as has_id,
           array_position(array(select lower(x) from unnest(v_names) x), lower(btrim(c.name))) as pos
      from public.guest_companions c where v_guest is not null and c.guest_id = v_guest and c.property_id = e.property_id),
  typed as (
    select null::uuid as id, n.x as name, null::text as age_group, null::text as phone, null::text as id_face_thumb_path, null::timestamptz as created_at,
           false as has_id, n.o::int as pos
      from unnest(v_names) with ordinality n(x, o)
     where not exists (select 1 from comp c where lower(c.name) = lower(n.x))),
  everyone as (select * from comp union all select * from typed),
  ranked as (select w.*, row_number() over (order by w.pos nulls last, w.created_at nulls last, w.name) as rn from everyone w),
  ld as (
    select coalesce(
      (select r.rn from ranked r where r.id = v_st.lead_companion_id),
      (select min(r.rn) from ranked r where v_booker is not null and lower(r.name) = lower(btrim(v_booker))),
      (select min(r.rn) from ranked r)) as rn)
  select coalesce(jsonb_agg(jsonb_build_object(
           'companion_id', r.id,
           'name', case when v_manage then r.name else public.staff_redact_v1(r.name) end,
           'age_group', r.age_group,
           'is_lead', r.rn = l.rn,
           'phone', case when v_phones then r.phone end,
           'has_id', r.has_id,
           'face_path', r.id_face_thumb_path) order by r.rn), '[]'::jsonb),
         -- review fix: compare the booker with the raw names, before staff_redact_v1
         coalesce(bool_or(v_booker is not null and lower(r.name) = lower(btrim(v_booker))), false)
    into v_people, v_booker_staying
    from ranked r cross join ld l;

  return jsonb_build_object('ok', true, 'stay_uid', e.uid,
    'booker', jsonb_build_object('name', case when v_manage then v_booker else public.staff_redact_v1(v_booker) end, 'phone', case when v_phones then v_bphone end),
    'booker_staying', v_booker_staying,
    'count', v_st.guest_count,
    'people', v_people);
end $$;
revoke all on function public.staff_stay_people_v1(text) from public, anon, service_role;
grant execute on function public.staff_stay_people_v1(text) to authenticated;
comment on function public.staff_stay_people_v1(text) is 'r5: the booker and the people of a stay (companions of the stay''s guest plus names typed on the stay), lead first rule: set lead, else the booker''s own name, else the first. has_id = an ID photo is on file (flag only). owner/admin any stay; cleaner/supplies (old value laundry too) only the current or next stay, phones from 24 h before check-in to check-out (Manila), else null. Never e-mail or an ID path; face_path is a crop.';

-- 5. faces, one batch ----------------------------------------------------------------------------------------------------------------------------
create or replace function public.staff_guest_faces_v1(p_stay_uids text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_out jsonb;
begin
  if auth.uid() is null or v_role is null or not public.staff_access_allowed(v_role, 'read_operations', null, null) then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_stay_uids is null or cardinality(p_stay_uids) > 60 then raise exception 'too_many_stays' using errcode = '22023'; end if;
  with ev as (
    select e.property_id, e.uid, public.staff_stay_guest_id_v1(e.property_id, e.uid, e.linked_reservation_id, e.checkin_date, e.checkout_date) as guest_id,
           public.current_staff_authorized('manage_operations', e.property_id) as manage
      from public.calendar_events e
     where e.uid = any (p_stay_uids) and e.status = 'confirmed' and public.current_staff_authorized('read_operations', e.property_id)),
  near as (
    select p.property_id, s.uid from (select distinct ev.property_id from ev where not ev.manage) p
    cross join lateral public.staff_current_next_stays_v1(p.property_id) s),
  ok as (select ev.* from ev where ev.guest_id is not null and (ev.manage or exists (select 1 from near n where n.property_id = ev.property_id and n.uid = ev.uid)))
  select coalesce(jsonb_agg(jsonb_build_object('stay_uid', ok.uid, 'companion_id', c.id, 'path', c.id_face_thumb_path) order by ok.uid, c.created_at, c.id), '[]'::jsonb)
    into v_out
    from ok join public.guest_companions c on c.guest_id = ok.guest_id and c.property_id = ok.property_id
   where c.id_face_thumb_path is not null;
  return jsonb_build_object('ok', true, 'faces', v_out);
end $$;
revoke all on function public.staff_guest_faces_v1(text[]) from public, anon, service_role;
grant execute on function public.staff_guest_faces_v1(text[]) to authenticated;
comment on function public.staff_guest_faces_v1(text[]) is 'r5: face crop paths (guest-faces bucket) for up to 60 stays in one call. owner/admin any stay of their houses; other staff only the current or next stay. Never an ID photo path.';
