-- ds-runs.sql (copy of door-code-safeguards/sg-runs.sql, three keys more): read-only. Every door-codes run since __SINCE__ (the W value of state-before.txt; replace it in a copy on the laptop, never committed),
-- from the job's own answers (net._http_response). One line each: counts and a short hash of the lock's passcode ids only; the job's answer never
-- holds digits, names or secrets.
--   lock_writes false, jobs 0, done 0, failed 0 on every line: no code was added, changed or deleted on the lock.
--   lock_codes / ids: shown on a run that read the lock's passcode list (adopt or verify, read-only); every such run must show the same count and ids hash.
--   entries / verified: code uses found in the lock records, windows found on the lock (read-only).
--   list_read / backfilled / protected (only from the new door-codes, Stay PR 169): true = the lock's passcode list was read whole for the database
--   (door_codes_report_v4; false = it could not be read whole and nothing was decided from it; - = not asked); codes whose use history was read once on
--   link; jobs the guard held back for a protected lock entry (always - or 0 with lock_writes off: there are no jobs).
begin transaction read only;
set local timezone to 'Asia/Manila';
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'R ' || to_char(r.created, 'YYYY-MM-DD HH24:MI:SS') || ' http ' || r.status_code
    || ' ok ' || coalesce(j ->> 'ok', '-') || ' lock_writes ' || coalesce(j ->> 'lock_writes', '-')
    || ' jobs ' || coalesce(j ->> 'jobs', '-') || ' done ' || coalesce(j ->> 'done', '-') || ' failed ' || coalesce(j ->> 'failed', '-')
    || ' tests ' || coalesce(j ->> 'tests', '-') || ' tested ' || coalesce(j ->> 'tested', '-')
    || ' adopt_checked ' || coalesce(j ->> 'adopt_checked', '-') || ' adopted ' || coalesce(j ->> 'adopted', '-')
    || ' verified ' || coalesce(j ->> 'verified', '-') || ' entries ' || coalesce(j ->> 'entries', '-')
    || ' lock_codes ' || coalesce(j ->> 'lock_codes', '-') || ' ids ' || coalesce(j ->> 'lock_codes_ids', '-')
    || ' list_read ' || coalesce(j ->> 'list_read', '-') || ' backfilled ' || coalesce(j ->> 'backfilled', '-') || ' protected ' || coalesce(j ->> 'protected_skipped', '-')
    || ' alerts ' || coalesce(j ->> 'alerts', '-') || ' sent ' || coalesce(j ->> 'alerts_sent', '-') || ' connected ' || coalesce(j ->> 'connected', '-')
    || ' reason ' || coalesce(j ->> 'reason', '-')
  from net._http_response r, lateral (select r.content::jsonb j) x
 where r.created >= timestamptz '__SINCE__' and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'
 order by r.created;
rollback;
