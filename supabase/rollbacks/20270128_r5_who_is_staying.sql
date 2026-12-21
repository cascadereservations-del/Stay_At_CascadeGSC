-- Rollback of 20270128000200_r5_who_is_staying.sql (r5_server_20270128, 3 of 7). Roll back 7, 6, 5 and 4 first.
-- Restores staff_primary_id_path_v1 to the 20261005120000 body (md5 16524051ea4b9fde853a8f0226433125: the lead no longer picks the ID shown);
-- drops staff_guest_faces_v1, staff_stay_people_v1, set_stay_lead_v1, set_id_face_thumb_v1, the storage policy "guest faces staff read" and its helper,
-- the crop reset trigger, guest_companions.id_face_thumb_path (DATA LOSS: crop paths; the objects stay in the bucket) and stay_staying.lead_companion_id
-- (DATA LOSS: every lead), deletes the 'lead' history rows (DATA LOSS) and puts the s120 history action check back.
-- The private bucket guest-faces is kept with its limits (2 MB, image/jpeg, image/webp, image/png): storage objects are not deleted by SQL; empty and
-- delete it in the dashboard if wanted.
-- Refuses (55000) unless staff_primary_id_path_v1 is this release's body. One transaction: a refusal changes nothing.
begin;

do $r$
begin
  if (select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = to_regprocedure('public.staff_primary_id_path_v1(uuid)')) is distinct from '6ac1b20f258db799f35ef2ca9ce2e4b5' then
    raise exception using errcode = '55000', message = 'r5 who is staying rollback: staff_primary_id_path_v1 is not the r5 body, so the release is not applied here (or it was changed since)';
  end if;
end $r$;

create or replace function public.staff_primary_id_path_v1(p_guest_id uuid)
returns text language sql stable security definer set search_path to '' as $$
  select c.id_photo_path
    from public.guest_companions c join public.guests g on g.id = c.guest_id
   where c.guest_id = p_guest_id and c.id_photo_path is not null
   order by (lower(btrim(c.name)) = lower(btrim(g.name))) desc, c.created_at, c.id
   limit 1;
$$;

drop policy if exists "guest faces staff read" on storage.objects;
drop function if exists public.staff_can_view_guest_face_v1(text);
drop function if exists public.staff_guest_faces_v1(text[]);
drop function if exists public.staff_stay_people_v1(text);
drop function if exists public.set_stay_lead_v1(text, uuid);
drop function if exists public.set_id_face_thumb_v1(uuid, text, text);
drop trigger if exists guest_companions_reset_face_thumb on public.guest_companions;
drop function if exists public.guest_companions_reset_face_thumb();
alter table public.guest_companions drop column if exists id_face_thumb_path;
alter table public.stay_staying drop column if exists lead_companion_id;
delete from public.stay_staying_history where action = 'lead';
alter table public.stay_staying_history drop constraint if exists stay_staying_history_action_check;
alter table public.stay_staying_history add constraint stay_staying_history_action_check check (action in ('set', 'accept', 'reject', 'suggest', 'count'));
notify pgrst, 'reload schema';
commit;
