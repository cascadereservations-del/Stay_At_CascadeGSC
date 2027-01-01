-- Rollback of staff_guide_open_20270305. The Staff app then opens the guide as a guest sees it. Sessions made by the staff code stay.
drop function if exists public.staff_guide_open_v1();
delete from public.guide_staff_sessions where staff_user_id is not null;
alter table public.guide_staff_sessions drop column if exists staff_user_id;
