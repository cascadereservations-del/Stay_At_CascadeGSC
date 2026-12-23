-- Staff 3.11.0, before GOLIVE: can the app draw a face for the IDs already on file? READ-ONLY, counts only: no name, id, path or picture is printed.
-- Run after APPLY: bash scripts/migrations/run-sql-on-host.sh supabase/releases/support/staying_switches_face_check.sql
-- STOP on any row marked STOP. "initials" is not a fault: the app shows initials when no face was found on that ID.
begin transaction read only;
with ids as (
  select c.id_photo_path as path, c.id_face_box as b, c.id_face_box ->> 'src' as src, c.id_face_tried_at as tried,
         exists (select 1 from public.staff_current_next_stays_v1(c.property_id) s where s.guest_id = c.guest_id) as soon,
         exists (select 1 from storage.objects o where o.bucket_id = 'guest-id-photos' and o.name = c.id_photo_path) as file_there
    from public.guest_companions c where c.id_photo_path is not null
), n as (
  select k.scope, count(*) as total, count(*) filter (where src = 'vision') as faces, count(*) filter (where src = 'none') as initials,
         count(*) filter (where b is null) as waiting, count(*) filter (where not file_there) as lost,
         count(*) filter (where src = 'vision' and ((b ->> 'w')::numeric < 0.03 or (b ->> 'h')::numeric < 0.03 or (b ->> 'w')::numeric * (b ->> 'h')::numeric > 0.8)) as odd
    from (values ('current and next stay', true), ('all IDs on file', false)) k(scope, only_soon) left join ids on ids.soon or not k.only_soon
   where ids.path is not null group by k.scope
)
select scope, total as "IDs", faces as "face found", initials as "no face, initials", waiting as "not looked at yet", lost as "photo file missing", odd as "odd face size",
       case when scope = 'all IDs on file' then case when faces = 0 then 'STOP: no face found on any ID' else 'ok' end
            when waiting > 0 or lost > 0 or odd > 0 then 'STOP' else 'ok' end as verdict
  from n order by scope desc;
rollback;
