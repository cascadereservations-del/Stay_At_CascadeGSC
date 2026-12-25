-- sg-runs.sql: read-only. Every door-codes run since __SINCE__ (the W value of state-before.txt; replace it in a copy on the laptop, never committed),
-- from the job's own answers (net._http_response). One line each: counts and a short hash of the lock's passcode ids only; the job's answer never
-- holds digits, names or secrets.
--   lock_writes false, jobs 0, done 0, failed 0 on every line: no code was added, changed or deleted on the lock.
--   lock_codes / ids: shown on a run that read the lock's passcode list (adopt or verify, read-only); every such run must show the same count and ids hash.
--   entries / verified: only from the new door-codes (PR 166): code uses found in the lock records, windows found on the lock (read-only).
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
    || ' alerts ' || coalesce(j ->> 'alerts', '-') || ' sent ' || coalesce(j ->> 'alerts_sent', '-') || ' connected ' || coalesce(j ->> 'connected', '-')
    || ' reason ' || coalesce(j ->> 'reason', '-')
  from net._http_response r, lateral (select r.content::jsonb j) x
 where r.created >= timestamptz '__SINCE__' and r.content like '{%' and r.content like '%"alerts_sent"%' and r.content like '%"jobs"%'
 order by r.created;
rollback;
