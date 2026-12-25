# Door code safeguards live: one DB change, two functions, Staff 3.11.13. Nothing changes on the lock.

The owner's go (25 Dec, Manila): "Put it live". The release is the door code safeguards (Stay PR 165 migration `20270206000400`, Stay PR 166 functions
door-codes and notify-staff-inbox, cascade-staff PR 75 Staff 3.11.13), with the owner's two picks ("Build with both picks") and the 6-hour check-out rule.
Staff 3.11.13 also carries the owner's 25 Dec reports card change (one Today card counts every cleaning report not sent yet; "Reports still owed" removed).
`app_settings` `door_codes` stays exactly `{"enabled": true, "lock_writes": false, "auto_send_direct": false}`: NOTHING is added, changed or deleted on the
lock in this run (with lock_writes off the job only reads the lock). Turning `lock_writes` on is NOT part of it (the owner's own yes, later).
No door code is recorded by hand in this run.

Run it once, in this order. Stop at the first failure and say what you saw, and say what changed and what did not (the table at the end of each step).
If something is already live when a check fails, undo first (UNDO below), then explain.
Keep every output on the laptop (`rb-logs/door-code-safeguards`): the repositories are public. Write down the start and end time of each step.
Never print a secret, a token, a door code, a TTLock id or an unlock link. Never call entry-unlock, never press the door, never run the TTLock API check,
never open the TTLock app to change anything.

**When to run:** at a time when no door code ends within 3 hours (state line `S codes ending within 3 h 0`; on a check-out day not between 9 AM and
12:30 PM Manila). A code that ends during the run meets the new end rules (the check-out hold, the wait for a lock read) and the after-checks would flag it.

| What | Where | Commit (full) |
|---|---|---|
| Functions door-codes, notify-staff-inbox | Stay PR 166, `claude/door-code-missing-alert` into `codex/cascade-waves-0-1-sol` | `d56a2c0c04379150f4c242393384d08427558244` |
| Database (1 migration, contract C) | Stay PR 165, `claude/door-code-missing-guard` into `main` | `4c2366279cc6d03f933b8be9c482b643452d710d` |
| Staff app 3.11.13 (shell `cs-shell-v159`) | cascade-staff PR 75, `claude/door-code-missing` into `main` | `dd5f1ad3e6555ec47dea0ce067eb18d359d3fc2d` |

Bases they were checked on (live now): Stay `main` `3e0526a596f8132d521033dd1e77d82c09d980b1`, `codex/cascade-waves-0-1-sol`
`52ff49bccf7c0745889c4528b4d13259e62aebdf`, cascade-staff `main` `862dc75670c1eba3e602cccd4ac0878474f9695f` (3.11.12, `cs-shell-v158`). Every check run on the
three heads passed (Stay: source-and-security, database, browser, deno-check; Staff: tests 1-4, screens per role). If a head is another commit, or a base got
new commits, stop (`sg-preflight.sh` checks all of it).

F = `scripts/release/door-code-safeguards` in a worktree of `release/door-code-safeguards` (this branch). C = `supabase/releases/door_code_safeguards_20270206.release.json`
in the PR 165 worktree. Run the `*-on-host.sh` scripts from the PR 165 worktree, exactly as in the door-code-guest-card run. `$ref = 'qkgfhsdppslwunarczeq'`.
"run X" below = `scripts/migrations/run-sql-on-host.sh X` the way the door-code-guest-card run did it. A file with `__SINCE__` / `__APPLIED__` is always run
from a temp copy with the W value of state-before.txt / state-applied.txt in its place:
`(Get-Content F\<file>) -replace '__SINCE__', '<W of state-before>' -replace '__APPLIED__', '<W of state-applied>' | Set-Content -Encoding ascii $env:TEMP\<file>`.

**Release order and why: functions first, then the migration, then the Staff app** (the release contract's notes say the same).
- The new functions run on the database as it is now (checked in their code, PR 166 head): door-codes reports to `door_codes_report_v3` and falls back to
  `door_codes_report_v2` (then v1) when v3 is missing (PGRST202 / 42883; the code uses it would send are left out), and every new key of the pass's answer
  (`uses`, `verify`, `made`) is optional (`?? []`), so on the old pass it does exactly what the live job does. notify-staff-inbox only adds push reasons,
  words and an optional `lock_writes` field; it reads no table or function the migration adds. Step 4.4 proves it live (a run on the old schema, 200, no lock job).
- The migration's pass raises new alert reasons (booking_missing, window_hold, late_not_on_lock, no_code_48h / 24h / today, tick_error,
  checkout_recent_use). The live notify-staff-inbox refuses an unknown reason (bad_reason), so it must already be the new one when the migration goes in;
  otherwise those alerts are refused for an hour at a time (a missed alert, no harm to the codes).
- The Staff app 3.11.13 calls the migration's new reads and answers (`staff_door_codes_missing_v1`, Keep / Remove, late check-out); it goes last. (Without
  them it shows no new rows, so the order is a matter of tidiness for the app.)

**Not part of this run:** switching `lock_writes` or `auto_send_direct` on; recording a code by hand; the code-notice drafts (Stay PRs 163, 164; the ledger
must not hold `20270206000300`); `ttlock-code-proof`; entry-unlock; Home Assistant.

## 0. Clean up (nothing live changes)
1. `git worktree list` in the Stay repository and in cascade-staff: remove any `wt-sg-` path left by an earlier try (`git worktree remove --force <path>`,
   then `git worktree prune`). Remove no other worktree.

## 1. Before (nothing live changes)
1. Worktrees: `wt-sg-fn` (PR 166 head), `wt-sg-db` (PR 165 head), `wt-sg-app` (PR 75 head, cascade-staff), `wt-sg-sol` (`52ff49bc`), `wt-sg-rel` (this branch).
   Check each by full sha with `git rev-parse HEAD`.
2. `bash F/sg-preflight.sh` (Git Bash): 15 `ok` lines and `PREFLIGHT OK` (each PR open, head and base exactly as pinned, every check run completed success).
   `PREFLIGHT STOP`: stop.
3. In `wt-sg-db`: `node scripts/migrations/verify-expand-contract.mjs --release C` prints `"ok":true`.
4. Secrets, names only: `supabase secrets list --project-ref $ref`. Write `Set` or `Not set` for TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET, TTLOCK_USERNAME,
   TTLOCK_PASSWORD, CASCADE_CRON_SHARED_SECRET. Copy no other column. Any `Not set`: stop.
5. `supabase functions list --project-ref $ref`: note the versions of door-codes, notify-staff-inbox and entry-unlock (entry-unlock reads 25; another number: stop).
6. Drift check from `wt-sg-sol`: `node scripts/check-deploy-drift.mjs --only door-codes,notify-staff-inbox,entry-unlock`: all in sync. Otherwise stop.
7. `node F/sg-quotes.mjs > quotes-before.txt` (81 lines).

Changed so far: nothing.

## 2. State, snapshot, backup, rehearsal (nothing live changes)
1. run `F/sg-state.sql > state-before.txt`. It must read exactly what its header lists: the setting exact (lock_writes false, auto_send_direct false); ledger
   door `20270206000000,20270206000100,20270206000200` (no 300, no 400); `S safeguards absent (columns 0, tick no)`; cron 1 active; heartbeat last ok within
   10 minutes; vault Set; `S codes ending within 3 h 0`; `S codes ended in the last hour 0`; `S owner accounts active 1`. Write down `S codes active`,
   `S codes held by hand` and `S airbnb stays ahead with no code` (numbers only). Anything else: stop. Keep its `W since ...` value: it starts the release window.
2. run `F/sg-snapshot.sql > snap-before.txt` and `F/sg-schema.sql > schema-before.txt`.
3. Fresh backup and restore proof, as before (`supabase-backup-over-alfred.sh`, `supabase-restore-check-on-alfred.sh`). Stamp C locally with
   `node scripts/migrations/fill-restore-point.mjs <backup-root> C` (do not commit the stamp).
4. Rehearse on that set: `CASCADE_REHEARSAL_PRE_SQL=F/sg-rehearsal-pre.sql scripts/recovery/p6/migration-rehearsal-on-host.sh <set> C F/sg_rehearsal.sql`.
   Needed: `migrations applied: 1, failed: 0`, `forward verification: 10 passed, 0 failed`, `ok sg_rehearsal.sql (21/21)`, cleanup leftovers 0.
   On the restored records it proves: restore, apply, forward checks; two passes with lock_writes false give no lock job and no error, the only new rows are
   app-made Airbnb rows (pending, no TTLock id), every door code row of before is unchanged; the owner's new reads answer on the real codes; no message, push or
   to-do; every N to D line the same; then the rollback (undo-sg-db.sql's block, word for word): the schema fingerprint back as before and every door code row
   as before; then the migration again (re-apply): the fingerprint as after the first apply. (The backup has no grants: `sg-rehearsal-pre.sql` gives the two
   functions the rollback recreates, `door_codes_tick_v1` and `staff_door_code_v1`, their live grants before it takes the 'before' fingerprint.)

Changed so far: nothing live (a backup set on alfred, a stamped C on the laptop).

## 3. Ready the pins once more
1. `bash F/sg-preflight.sh` again right before step 4: `PREFLIGHT OK`. Otherwise stop.

## 4. Functions (release order 1)
1. From `wt-sg-fn`: deploy notify-staff-inbox, then door-codes, each with `supabase functions deploy <name> --project-ref $ref --use-api --no-verify-jwt --yes`.
   Note both versions (each one higher than in 1.5).
2. `curl.exe -s -o NUL -w "%{http_code}" -X POST https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes` prints `401`. Anything else: undo.
3. Drift check from `wt-sg-fn`: `--only door-codes,notify-staff-inbox,entry-unlock`: the first two in sync with the PR head, entry-unlock unchanged (1.5).
4. run `F/sg-kick.sql` (one run, exactly as the cron job asks), wait 30 seconds, run the `__SINCE__` copy of `F/sg-runs.sql`: the newest R line reads
   `http 200 ok true lock_writes false jobs 0 done 0 failed 0 ... reason -` (the new door-codes on the old schema). Anything else: undo.

Changed so far: the two functions (live code), nothing in the database, nothing on the lock.

## 5. Database (release order 2)
1. `apply-release-on-host.sh C --verify-only` (the new checks fail: expected; `lock_writes_still_off` passes), then `apply-release-on-host.sh C`.
   Ledger holds 20270206000400, `forward verification: 10 passed, 0 failed`. The backup must be under an hour old; if not, take a fresh one and stamp again.
   The migration refuses (55000, nothing applied) if lock_writes is on, if a function it needs is missing, or on a test copy of an older draft.
2. run `F/sg-state.sql > state-applied.txt`: `S ledger 20270206000400 present door_code_safeguards`, `S safeguards present (columns 15, tick yes)`, the
   setting unchanged, `S safeguard states missing 0, held change 0, held check-out 0`. Keep its `W since ...` value: it is A, the apply time.
3. run `F/sg-kick.sql`, wait 30 seconds, run the `__SINCE__` copy of `F/sg-runs.sql`: the newest R line (after A) reads
   `http 200 ok true lock_writes false jobs 0 done 0 failed 0`. `adopt_checked` may show the app-made Airbnb codes (the job only reads the lock's list for
   them); `adopted` must be `0` or `-`. Every R line with `lock_codes` shows the same `<N>` and `<H>`. Anything else: undo.

Changed so far: the two functions and the migration (15 new columns, one new table, the new pass and reads); app-made Airbnb rows may wait as pending;
nothing on the lock.

## 6. Merges and Staff app (release order 3)
1. PR 166: `gh pr ready 166`, `gh pr merge 166 --merge --match-head-commit d56a2c0c04379150f4c242393384d08427558244`. The merged commit's function folders
   must equal the PR head's (`git diff --stat <merge> d56a2c0c -- supabase/functions/door-codes supabase/functions/notify-staff-inbox` is empty).
2. PR 165: `gh pr ready 165`, `gh pr merge 165 --merge --match-head-commit 4c2366279cc6d03f933b8be9c482b643452d710d`.
3. PR 75: `gh pr ready 75`, `gh pr merge 75 --merge --match-head-commit dd5f1ad3e6555ec47dea0ce067eb18d359d3fc2d`. Wait until
   https://cascadereservations-del.github.io/Cascade-Staff/sw.js reads `cs-shell-v159` and `app.js` reads `3.11.13`.
4. Open the live Staff app with its demo data as owner, admin, cleaner, supplies and finance. No page error. Owner and admin: What's new lists
   "Door code safeguards (3.11.13)"; Needs you shows the demo's held check-out row (Guest C, Remove code only) and a missing booking (Keep code / Remove code).
   Cleaner, supplies, finance: nothing new about door codes. Cleaner: Today has one card "4 cleaning reports are not sent yet" (three rows, Show all 4
   opens the fourth in place) and no "Reports still owed" card; What's new lists "Cleaning reports in one card (3.11.13)". Open nothing with real guest data, tap no Keep, Remove or late check-out on real data.

Changed so far: everything of the release is live (functions, database, Staff 3.11.13, the three merges); nothing on the lock.

## 7. After (prove it)
1. run `F/sg-snapshot.sql > snap-after.txt`, then `node F/sg-compare.mjs snap-before.txt snap-after.txt`. Three `ok` lines:
   1 every N C F B T E P K D line the same (one exception: a line of a booking, stay, report or mark a guest or a person changed in these minutes: say its kind);
   2 every door code row of before is there, unchanged (ids, stays, state, kind, TTLock ids, windows, removed, held: this covers the current guest's code if it
   is recorded and the three adopted rows for the 26, 27 and 29 Dec check-ins); 3 the only new rows are app-made Airbnb rows, pending, no TTLock id. Then
   the `P airbnb pending <n>` lines (stay dates only; n at most the `S airbnb stays ahead with no code` of 2.1). Then `node F/sg-quotes.mjs > quotes-after.txt`:
   the same 81 lines as quotes-before.txt.
2. run the `__SINCE__` / `__APPLIED__` copy of `F/sg-after.sql`. 13 lines, all `ok`: 1 switches exact (lock_writes and auto_send_direct false); 2 ledger
   (20270206000400 present, no 300); 3 the safeguards in place; 4 every run 200, lock_writes false, no TTLock add/change/delete (jobs/done/failed 0), runs both
   before and after the migration; 5 the lock's passcode count and ids the same on every read; 6 nothing went on the lock or was adopted or verified; 7 new
   rows only app-made Airbnb pending ones; 8 no pass or lock history on rows of before (moved, held, missing, removed, on the lock; a staff Sent or Test is not counted); 9 none of them removed, held or marked missing; 10 no guest
   message queued or sent; 11 every door code push has a known reason; 12 heartbeat fresh, not an OPS risk; 13 no tick_error. Then the M and P lines.
   Expected and not a stop: `no_code_48h` / `no_code_24h` / `no_code_today` alerts and their pushes for a stay whose code is not on the lock (the
   safeguards' reminders; with lock_writes off an app-made Airbnb code waits in the app): say which and how many. A FAIL on 10 that the M lines show is
   ordinary activity (a guest writing in): say the kind and count. A new direct booking in these minutes shows on 7 (its code made by the pass, as before):
   say so. Any other FAIL: undo.
3. `supabase functions list`: door-codes and notify-staff-inbox each one version higher than in 1.5; entry-unlock the same (25).
4. run `F/sg-state.sql > state-after.txt`: the setting unchanged; `S safeguard states` (counts only) for the report.
5. Drift check from the merged sol commit: `--only door-codes,notify-staff-inbox,entry-unlock`: all in sync.

## UNDO (only when a live check fails; only what is already live, in this order; the lock is never touched)
1. Staff app (only if 6.3 merged): `git revert -m 1` of the PR 75 merge on cascade-staff `main`, with the shell name moved on to `cs-shell-v160` in `sw.js`
   (CACHE_NAME) and `app.js` (PC_SHELL) so phones fetch it. Wait for Pages.
2. Database (only if 5.1 applied): run `F/undo-sg-db.sql`. One transaction: the rollback file word for word and the ledger row 20270206000400; it refuses
   (55000) while lock_writes is on and if a part is left. Rehearsed in 2.4. It also takes the app-made Airbnb codes (pending, never on the lock) out of the app.
   Then `F/sg-schema.sql` reads the same line as schema-before.txt, and `sg-compare.mjs snap-before.txt <new snapshot>` reads ok on 1 and 2 (3 then lists
   the app-made rows as removed: expected after an undo).
3. Functions (only if 4.1 deployed): deploy door-codes and notify-staff-inbox from `wt-sg-sol` (`52ff49bc`) with `--use-api --no-verify-jwt --yes`.
   Drift check `--only door-codes,notify-staff-inbox,entry-unlock` from `wt-sg-sol`: in sync. (Either order of 2 and 3 works: the new door-codes runs on the
   old schema, step 4.4, and the old one on the new; the database first stops the new alerts before the old notify-staff-inbox would refuse them.)
4. Git: `git revert -m 1` of the PR 165 merge on Stay `main` and of the PR 166 merge on `codex/cascade-waves-0-1-sol`, if merged.
5. `F/sg-snapshot.sql` N to D lines and `F/sg-quotes.mjs`: the same as before.

## Finish with a short summary here
Live or stopped (and at which step, with what changed and what did not); the start and end time of each step; backup set; the rehearsal result (21/21,
10 checks); function versions before and after (door-codes, notify-staff-inbox, entry-unlock); the three merge commits; the sg-compare lines; the 13 sg-after
lines and its M and P lines; the lock's passcode count from the R lines (a number only); the Set/Not set list; what you did not check. No names, no booking
ids, no codes, no TTLock ids, no figures of his. Record it in the vault as usual.
