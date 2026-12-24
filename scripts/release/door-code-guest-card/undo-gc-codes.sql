-- undo-gc-codes.sql: UNDO 2 only. Takes the codes recorded in step 6 OUT OF THE APP and leaves the lock exactly as it is (the owner's codes stay on
-- the lock, as set by hand). Run it with run-sql-on-host.sh from a copy with __SINCE__ replaced by the W value of state-before.txt.
-- Which rows: active codes the owner account recorded since W (set_by = the owner, set_at >= W). Each is marked removed ('changed'), its digits wiped
-- and its TTLock id forgotten, so no later run (also with lock_writes on) ever deletes or changes the passcode on the lock. One event 'removed' each
-- with {"reason": "undo", "lock": "kept"}. Prints counts only. One transaction. Works before or after the database rollback (no new column used).
-- A stay that had a code before step 6 (a direct stay's proposed code) gets a new proposed code from the next run by itself, as any direct stay.
begin;
\pset format unaligned
\pset tuples_only on
\pset pager off
select set_config('gc.since', '__SINCE__', true);
do $u$
declare v_since timestamptz; v_owner uuid; v_n int := 0; r record;
begin
  if current_setting('gc.since') like '\_\_%' then raise exception 'undo-gc-codes: __SINCE__ was not replaced' using errcode = '22023'; end if;
  v_since := current_setting('gc.since')::timestamptz;
  select p.user_id into v_owner from public.staff_access_profiles p where p.role = 'owner' and p.disabled_at is null;
  for r in select d.id from public.door_codes d where d.removed_at is null and d.set_by = v_owner and d.set_at >= v_since for update loop
    update public.door_codes d set removed_at = now(), removed_reason = 'changed', lock_status = 'removed', code = null, ttlock_pwd_id = null, lock_error = null
     where d.id = r.id;
    perform public.door_code_event_v1(r.id, 'removed', null, '{"reason": "undo", "lock": "kept"}'::jsonb);
    v_n := v_n + 1;
  end loop;
  perform set_config('gc.n', v_n::text, true);
end $u$;
select 'U codes taken out of the app (the lock untouched) ' || current_setting('gc.n');
select 'U codes left with a TTLock id ' || count(*) from public.door_codes where ttlock_pwd_id is not null and removed_at is null;
commit;
