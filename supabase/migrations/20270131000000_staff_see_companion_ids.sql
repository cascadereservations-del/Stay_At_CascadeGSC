-- staff_see_companion_ids_20270131: staff see the ID photos of everyone on the stay, not only the main guest's (Lloyd, 23 Dec 2026).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
--   staff_can_view_guest_id_object_v1(text)  the storage policy helper. Before: true only for the ONE photo staff_primary_id_path_v1 picks for the
--                                            guest in the house or arriving next. Now: true for the ID photo of any person on that guest's list
--                                            (the same people staff_stay_people_v1 shows). Still only the current and the next stay, still only a
--                                            staff role that may see the main ID (staff_may_see_guest_id_v1), still read only. Receipts are not touched.
--                                            staff_photo_rotation_v1 asks this helper, so the saved turn of these photos follows with no other change.
--   staff_stay_id_photos_v1(text)            new: {ok, stay_uid, photos:[{companion_id, name, path}]}, the main guest's photo first. Same callers as
--                                            staff_stay_people_v1: owner/admin any stay; cleaner/supplies (laundry) only the current or next stay.
--                                            No ID type, number, phone or e-mail. The app then signs a short link with its own login.
-- Guard (55000, nothing changes): the helper must be the 20261005120000 body or this release's.
-- Rollback: supabase/rollbacks/20270131_staff_see_companion_ids.sql

do $g$
declare v text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.staff_can_view_guest_id_object_v1(text)');
  if v is null or v not in ('06e78cfb30166b918383201fb44215f2', 'fef0bf53cbe8c0d29cd2d9d3df82978e') then
    raise exception 'staff see companion ids: staff_can_view_guest_id_object_v1 is not a known body (md5 %): re-cut it from the live body', coalesce(v, 'missing') using errcode = '55000';
  end if;
end $g$;

create or replace function public.staff_can_view_guest_id_object_v1(p_name text)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (
    select 1 from public.guest_companions c
     where c.id_photo_path = p_name
       and public.staff_may_see_guest_id_v1(c.property_id)
       and exists (select 1 from public.staff_current_next_stays_v1(c.property_id) s where s.guest_id = c.guest_id));
$$;
revoke all on function public.staff_can_view_guest_id_object_v1(text) from public, anon;
grant execute on function public.staff_can_view_guest_id_object_v1(text) to authenticated;
comment on function public.staff_can_view_guest_id_object_v1(text) is
  'Storage policy helper: true for the ID photo of anyone on the list of the guest in the house or arriving next, for a staff role that may see it (all companions since 20270131, Lloyd 23 Dec 2026).';

create or replace function public.staff_stay_id_photos_v1(p_stay_uid text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := public.r5_caller_role_v1();
  e public.calendar_events%rowtype;
  v_n int; v_manage boolean; v_guest uuid; v_main text; v_photos jsonb;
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
  v_guest := public.staff_stay_guest_id_v1(e.property_id, e.uid, e.linked_reservation_id, e.checkin_date, e.checkout_date);
  v_main := public.staff_primary_id_path_v1(v_guest);
  select coalesce(jsonb_agg(jsonb_build_object('companion_id', c.id,
           'name', case when v_manage then btrim(c.name) else public.staff_redact_v1(c.name) end, 'path', c.id_photo_path)
           order by (c.id_photo_path = v_main) desc nulls last, c.created_at, c.id), '[]'::jsonb)
    into v_photos
    from public.guest_companions c
   where v_guest is not null and c.guest_id = v_guest and c.property_id = e.property_id and c.id_photo_path is not null;
  return jsonb_build_object('ok', true, 'stay_uid', e.uid, 'photos', v_photos);
end $$;
revoke all on function public.staff_stay_id_photos_v1(text) from public, anon, service_role;
grant execute on function public.staff_stay_id_photos_v1(text) to authenticated;
comment on function public.staff_stay_id_photos_v1(text) is
  'The ID photo paths (guest-id-photos) of the people on a stay, the main guest first. owner/admin any stay; cleaner/supplies/laundry only the current or next stay. Never an ID type, number, phone or e-mail.';
