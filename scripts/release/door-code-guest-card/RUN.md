# Staff 3.11.12 live, and the three door codes set on the lock by hand recorded in the app (adopt only): one run

The owner's go (24 Dec, Manila): "Yes, live with codes" (23:25) and "Yes when ready and issues fixed" (23:36).
Three timed codes were put on the lock BY HAND on 24 Dec (TTLock "Custom" codes named after the guests, windows 26 Dec 12:00 to 27 Dec 12:00,
27 Dec 12:00 to 28 Dec 12:00, 29 Dec 00:00 to 8 Jan 12:00 Manila). This run records them in the app through the app's own path
(`staff_door_code_set_v1`, as the owner account) and lets the door-codes job mark them "on the lock" by READING the lock (adopt only).
`app_settings` `door_codes` stays exactly `{"enabled": true, "lock_writes": false, "auto_send_direct": false}`: NOTHING is added, changed or deleted on the
lock in this run. Turning `lock_writes` on is NOT part of it (the owner's own yes after the Dec 26 lock test).

Run it once, in this order. Stop at the first failure and say what you saw. If something is already live when a check fails, undo first (UNDO below), then explain.
Keep every output on the laptop (`rb-logs/door-code-guest-card`): the repositories are public. Write down the start and end time of each step.
**The three first names, check-in dates and digits are typed ONLY into the step 6 command** (they are not in any file here). Never write them, or any
output that holds them, to a file, rb-logs, git, the vault or the summary. Never print a secret, a token, a door code or an unlock link. Never call
entry-unlock, never press the door, never run the TTLock API check, never open the TTLock app to change anything.

| What | Where | Commit (full) |
|---|---|---|
| Functions door-codes, notify-staff-inbox | Stay PR 161, `claude/door-codes-adopt` into `codex/cascade-waves-0-1-sol` | `a118c3f4fb7291103f9d2026840b2d702e47bc71` |
| Database (1 migration, contract C) | Stay PR 160, `claude/door-code-staff-read` into `main` | `fec7c83847db8f0efa9ddf1068e69169983bb11f` |
| Staff app 3.11.12 (shell `cs-shell-v158`) | cascade-staff PR 74, `claude/guest-card-door-code` into `main` | `0508044fb002dbc089f1b7a5572a93ce6f4dae98` |

Bases they were checked on (live now): Stay `main` `72983753728053beec815e786a04ec6a74c81446`, `codex/cascade-waves-0-1-sol` `7f6f2cca0e3dd710123f1a25cd60a0c90d664db5`,
cascade-staff `main` `823b9121eac83959871db219d51910d0f0458f0a` (3.11.11, `cs-shell-v157`). All online checks passed on the three heads. If a head is another
commit, or a base got new commits, stop.

F = `scripts/release/door-code-guest-card` in a worktree of `release/door-code-guest-card` (this branch). C = `supabase/releases/door_code_staff_read_20270206.release.json`
in a worktree of the PR 160 head. Run the `*-on-host.sh` scripts from the PR 160 worktree, exactly as in the door-codes run. `$ref = 'qkgfhsdppslwunarczeq'`.
"run X" below = `scripts/migrations/run-sql-on-host.sh X` the way the door-codes run did it. A file with `__SINCE__` is always run from a temp copy with the
W value of state-before.txt in its place: `(Get-Content F\<file>) -replace '__SINCE__', '<W value>' | Set-Content -Encoding ascii $env:TEMP\<file>`.

**Not part of this run:** switching `lock_writes` or `auto_send_direct` on; the code-notice drafts (Stay PRs 163, 164); `ttlock-code-proof` (the Dec 26 test); entry-unlock.

## 0. Clean up the stopped run (nothing live changes)
1. List the worktrees left by the stopped run: `git worktree list` in the Stay repository; write down every path whose folder name starts with `wt-gc-`.
2. Remove each of those, one at a time: `git worktree remove --force <path>`, then `git worktree prune`. `git worktree list` shows no `wt-gc-` path. Remove
   no other worktree. Step 1.1 makes them again at the heads below.
3. The backup folder of the stopped run (unfinished, from before the check 15 fix) may stay where it is: do not delete it; step 2.3 takes a fresh one.

## 1. Before (nothing live changes)
1. Worktrees: `wt-gc-fn` (PR 161 head), `wt-gc-db` (PR 160 head), `wt-gc-app` (PR 74 head), `wt-gc-sol` (`7f6f2cca`), `wt-gc-rel` (this branch). Check each by full sha
   with `git rev-parse HEAD`, and the three PR heads with `gh pr view <n> --json headRefOid`.
2. In `wt-gc-db`: `node scripts/migrations/verify-expand-contract.mjs --release C` prints `"ok":true`.
3. Secrets, names only: `supabase secrets list --project-ref $ref`. Write `Set` or `Not set` for TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET, TTLOCK_USERNAME,
   TTLOCK_PASSWORD, CASCADE_CRON_SHARED_SECRET. Copy no other column. Any `Not set`: stop.
4. `supabase functions list --project-ref $ref`: note the versions of door-codes, notify-staff-inbox and entry-unlock.
5. Drift check from `wt-gc-sol`: `node scripts/check-deploy-drift.mjs --only door-codes,notify-staff-inbox,entry-unlock`: all in sync. Otherwise stop.
6. `node F/gc-quotes.mjs > quotes-before.txt` (81 lines).

## 2. Backup, state, snapshot, rehearsal
1. run `F/gc-state.sql > state-before.txt`. It must read exactly what its header lists (setting exact; ledger door `20270206000000,20270206000100`; column
   absent; tick adopt no; cron 1 active; heartbeat last ok within 10 minutes; codes held by hand 0; codes on the lock 0; vault Set) and
   `S owner accounts active 1`. Anything else: stop. Keep its `W since ...` value: it starts the release window.
2. run `F/gc-snapshot.sql > snap-before.txt` and `F/gc-schema.sql > schema-before.txt`.
3. Fresh backup and restore proof, as for door codes (`supabase-backup-over-alfred.sh`, `supabase-restore-check-on-alfred.sh`). Stamp C locally with
   `node scripts/migrations/fill-restore-point.mjs <backup-root> C` (do not commit the stamp).
4. Rehearse on that set: `CASCADE_REHEARSAL_PRE_SQL=F/gc-rehearsal-pre.sql migration-rehearsal-on-host.sh <set> C F/gc_rehearsal.sql`. Needed: 1 migration
   applied, 7 forward checks passed, `gc_rehearsal.sql` 16 of 16, leftovers 0. On the restored records it proves: no lock job with lock_writes false; a
   MADE-UP stay recorded by the owner account found by its role; the adopt-only answer keeps the window set by hand; a second pass keeps it; no real code
   moves; no message, push, to-do or alert; every N to D line the same; then the undo (undo-gc-codes.sql's block and undo-gc-db.sql word for word) and the
   schema fingerprint back as before. (The backup has no grants; `gc-rehearsal-pre.sql` gives `door_codes_tick_v1`, the one function the undo
   rebuilds, the grants live has before it takes the 'before' fingerprint, so check 15 compares like with like. Nothing is left out of the check.)

## 3. Functions (release order 1)
1. From `wt-gc-fn`: deploy notify-staff-inbox, then door-codes, each with `--use-api --no-verify-jwt --yes`. Note both versions.
2. `curl.exe -s -o NUL -w "%{http_code}" -X POST https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes` prints `401`. Anything else: undo.
3. Drift check from `wt-gc-fn`: `--only door-codes,notify-staff-inbox,entry-unlock`: the first two in sync with the PR head, entry-unlock unchanged (1.4).
4. Wait for the next 5-minute run (or run `F/gc-kick.sql`, which asks for one run exactly as the cron job does), then run the `__SINCE__` copy of
   `F/gc-runs.sql`: the newest R line reads `http 200 ok true lock_writes false jobs 0 done 0 failed 0`. (The database has no adopt list yet: nothing to read.)

## 4. Database (release order 2)
1. `apply-release-on-host.sh C --verify-only` (the new checks fail: expected), then `apply-release-on-host.sh C`. Ledger holds 20270206000200, 7 forward
   checks pass. The backup must be under an hour old; if not, take a fresh one and stamp again.
2. run `F/gc-state.sql`: `S column window_hand_key present`, `S tick adopt yes`, `S report v2 present, peek present`, the setting unchanged, codes held by hand 0.

## 5. Merges and Staff app (release order 3)
1. PR 161: `gh pr ready 161`, `gh pr merge 161 --merge --match-head-commit a118c3f4fb7291103f9d2026840b2d702e47bc71`. The merged commit's `supabase/functions`
   must equal the PR head's (`git diff --stat <merge> a118c3f4 -- supabase/functions` is empty).
2. PR 160: `gh pr ready 160`, `gh pr merge 160 --merge --match-head-commit fec7c83847db8f0efa9ddf1068e69169983bb11f`.
3. PR 74: `gh pr ready 74`, `gh pr merge 74 --merge --match-head-commit 0508044fb002dbc089f1b7a5572a93ce6f4dae98`. Wait until
   https://cascadereservations-del.github.io/Cascade-Staff/sw.js reads `cs-shell-v158` and `app.js` reads `3.11.12`.
4. Open the live Staff app with its demo data as owner, admin, cleaner, supplies and finance. No page error. Cleaner: the Now and Next guest cards on the
   Calendar have the view-only Door code row (one reads "Not confirmed on the lock" with muted digits). Owner and admin: the Door code row on the guest
   cards; Today's "Message <name>" button text stays inside the button at 360 px. What's new lists "Door code on the guest card (3.11.12)". Finance and
   supplies: no door code. Open nothing with real guest data.

## 6. Record the three codes (the app's own path; nothing reaches the lock)
Do the three stays ONE AT A TIME (a, b, c below), in the order of their check-in dates. For each one:
1. In PowerShell, from `wt-gc-db`, the chat types the stay's three values into this one command (first name exactly as the app shows it AND as the lock's
   code name holds it, one word; check-in date `YYYY-MM-DD`; the digits without `#`). Nothing else holds them:
   `try { (Get-Content F\gc-record.sql) -replace '__NAME__', '<first name>' -replace '__IN__', '<YYYY-MM-DD>' -replace '__CODE__', '<digits>' | Set-Content -Encoding ascii $env:TEMP\gc-rec.sql; <run $env:TEMP\gc-rec.sql> } finally { Remove-Item -ErrorAction SilentlyContinue $env:TEMP\gc-rec.sql }`
   It prints two lines: `G stay <hash>: exactly one stay found; it had a code before: ...` and `G stay <hash>: recorded, pending, custom, active codes for the stay 1`.
   Write down the stay hash (no name next to it). Any ERROR: nothing was recorded for that stay; stop and report the error words (they never hold the values).
   `0 confirmed stays` most often means the first name differs from the app's spelling: do not guess another spelling, report it.
2. Run `F/gc-kick.sql` (or wait for the next 5-minute run), wait 30 seconds, run the `__SINCE__` copy of `F/gc-runs.sql`. The newest R line must read
   `http 200 ok true lock_writes false jobs 0 done 0 failed 0 ... adopted 1 lock_codes <N> ids <H>` (adopt_checked may be more than 1 if a direct stay's
   code also waits). `adopted 0`: stop and report (the lock has no timed code with exactly those digits under a name holding that first name). The code then
   stays in the app as "Not confirmed on the lock", which is harmless: undo only if the main chat says so.
3. Every R line with `lock_codes` must show the same `<N>` and `<H>` (the lock's passcodes did not change between the job's reads). Otherwise stop.

## 7. After (prove it)
1. run `F/gc-snapshot.sql > snap-after.txt`. Compare with snap-before.txt: every N C F B T E P K D line the same (one exception: a B, E, P or K line of a
   booking, stay, report or mark a guest or a person changed in these minutes, named by its short hash). X lines: every before line still there, except
   rows of the three stay hashes of step 6 (and a code whose window ended in these minutes: `removed ended`); the only new X lines are those three stays'
   rows, each `on_lock custom pwd true ... held true` with its window. Anything else: undo. Then `node F/gc-quotes.mjs > quotes-after.txt`: the same 81 lines.
2. run the `__SINCE__` copy of `F/gc-after.sql`. 11 lines, all ok: 1 switches exact; 2 ledger; 3 every run 200, lock_writes false, jobs/done/failed 0;
   4 three adopted, the lock's passcode count and ids the same on every read; 5 three codes held by hand, on the lock, distinct TTLock ids, recorded by
   the owner account; 6 their windows exactly the three set by hand; 7 each went on the lock once by adopt only, no other code moved, failed or clashed;
   8 one active code per stay; 9 no guest message queued or sent; 10 no staff push except a lock alert or a Sent reminder of the three stays;
   11 the same for door code alerts.
   Expected and not a stop: `not_sent_24h` / `not_sent_today` for one of the three stays (from 24 hours before its check-in a code on the lock that is not
   marked Sent reminds owner/admin: say so with the count), and a FAIL on 9 or 10 that the M lines show is ordinary activity (a guest writing in: say the
   kind and count). Any other FAIL: undo.
3. run `F/gc-state.sql > state-after.txt` and `supabase functions list`: entry-unlock the same version as in 1.4.
4. Drift check from the merged sol commit: `--only door-codes,notify-staff-inbox,entry-unlock`: all in sync.

## UNDO (only when a live check fails; only what is already live, in this order; the lock is never touched)
1. Staff app: `git revert -m 1` of the PR 74 merge on cascade-staff `main`, with the shell name moved on to `cs-shell-v159` in `sw.js` (CACHE_NAME) and
   `app.js` (PC_SHELL) so phones fetch it. Wait for Pages.
2. Codes (only if step 6 recorded any): run the `__SINCE__` copy of `F/undo-gc-codes.sql`. It takes the codes the owner account recorded since W out of
   the app and forgets their TTLock ids, so no run ever deletes or changes them on the lock (the owner's codes stay on the lock as set by hand).
   `U codes left with a TTLock id 0`.
3. Functions: deploy door-codes and notify-staff-inbox from `wt-gc-sol` (`7f6f2cca`) with `--use-api --no-verify-jwt --yes`. Drift check
   `--only door-codes,notify-staff-inbox,entry-unlock` from `wt-gc-sol`: in sync.
4. Database (only if step 4 applied): run `F/undo-gc-db.sql`. One transaction: the rollback file word for word and the ledger row 20270206000200; it
   refuses (55000) if a part is left. Rehearsed in 2.4. Then `F/gc-schema.sql` reads the same line as schema-before.txt.
5. Git: `git revert -m 1` of the PR 160 merge on Stay `main` and of the PR 161 merge on `codex/cascade-waves-0-1-sol`, if merged.
6. `F/gc-snapshot.sql` N to D lines and `F/gc-quotes.mjs`: the same as before.

## Finish with a short summary here
Live or stopped; the start and end time of each step; backup set; the rehearsal result; the comparison results; function versions before and after
(door-codes, notify-staff-inbox, entry-unlock); the three merge commits; per stay of step 6 only its hash, `adopted 1` and the run time; the lock's
passcode count from the R lines (a number only); the 11 gc-after lines and its M lines; the Set/Not set list; what you did not check. No names, no booking
ids, no codes, no figures of his. Record it in the vault as usual.
