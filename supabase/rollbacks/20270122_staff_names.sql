-- Rollback for release staff_names_20270122 (supabase/migrations/20270122000000_staff_names.sql).
-- Drops public.staff_names_v1(uuid), the only object the release made. No data is lost (the function reads, it never writes).
-- Refuses (55000) if the function body is not this release's (md5 4eedd4409f2df0012f41eb9d782f67b5). Staff 3.8.1 keeps working after this rollback: its name read falls
-- back to task_assignees_v1, so owner and admin still see names and the cleaner and laundry see the role words again. One transaction: any refusal changes nothing.
begin;
do $r$
begin
  if to_regprocedure('public.staff_names_v1(uuid)') is null then
    raise exception using errcode = '55000', message = 'staff_names rollback: public.staff_names_v1(uuid) is missing, so the release is not applied here (nothing to roll back)';
  end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_names_v1(uuid)'::regprocedure) <> '4eedd4409f2df0012f41eb9d782f67b5' then
    raise exception using errcode = '55000', message = 'staff_names rollback: staff_names_v1 was changed after the release: compare it by hand before rolling back';
  end if;
  drop function public.staff_names_v1(uuid);
end $r$;
notify pgrst, 'reload schema';
commit;
