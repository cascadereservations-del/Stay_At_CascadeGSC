-- undo.sql: turns lock writes off again. One change: app_settings door_codes lock_writes true -> false (enabled and auto_send_direct untouched).
-- From the next run (within 5 minutes) the job writes nothing to the lock again; codes the app shows wait as before (adopt only).
-- NOTHING on the lock is undone: a code the job added since the switch stays on the lock until its window ends (TTLock stops it then) or someone removes
-- it in the TTLock app; with writes off the job will not delete it when its stay ends or is cancelled. after.sql's C lines name every such code by stay hash.
begin;
\pset format unaligned
\pset tuples_only on
\pset pager off
update public.app_settings set value = value || '{"lock_writes": false}'::jsonb, updated_at = now()
 where key = 'door_codes' and value ->> 'lock_writes' = 'true';
do $u$
begin
  if (select value from public.app_settings where key = 'door_codes') is distinct from '{"enabled": true, "lock_writes": false, "auto_send_direct": false}'::jsonb then
    raise exception 'undo: the setting does not read {"enabled": true, "lock_writes": false, "auto_send_direct": false}; nothing changed' using errcode = '55000';
  end if;
end $u$;
select 'U setting ' || value::text || ' at ' || to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') from public.app_settings where key = 'door_codes';
commit;
