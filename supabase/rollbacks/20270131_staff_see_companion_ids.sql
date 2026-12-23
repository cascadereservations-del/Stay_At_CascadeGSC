-- Rollback of 20270131000000_staff_see_companion_ids.sql: staff see only the main guest's ID photo again; the list function is dropped.
-- The app keeps working: without the function it draws the Guest ID card as before. One transaction: a refusal changes nothing.
begin;
drop function if exists public.staff_stay_id_photos_v1(text);
create or replace function public.staff_can_view_guest_id_object_v1(p_name text)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (
    select 1 from public.guest_companions c
     where c.id_photo_path = p_name
       and public.staff_may_see_guest_id_v1(c.property_id)
       and public.staff_primary_id_path_v1(c.guest_id) = p_name
       and exists (select 1 from public.staff_current_next_stays_v1(c.property_id) s where s.guest_id = c.guest_id));
$$;
revoke all on function public.staff_can_view_guest_id_object_v1(text) from public, anon;
grant execute on function public.staff_can_view_guest_id_object_v1(text) to authenticated;
comment on function public.staff_can_view_guest_id_object_v1(text) is
  'Storage policy helper: true only for the primary ID photo of the guest in the house or arriving next, for a staff role that may see it.';
commit;
