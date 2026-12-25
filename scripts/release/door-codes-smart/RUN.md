# Smart door codes live: Staff 3.11.14 (words) and 3.11.15 (the lock is the record), one DB change, four functions. Nothing is written to the lock.

The owner's go (25 Dec 12:29, Manila): "Yes, both when green", to "Can both go live together once every check is green?". It covers Staff 3.11.14 and
3.11.15 with their DB change and functions. It does NOT cover `lock_writes`, automatic codes or any lock write.
`app_settings` `door_codes` stays exactly `{"enabled": true, "lock_writes": false, "auto_send_direct": false}`: with lock_writes off the door-codes job only
reads the lock (its list, records, battery, gateway). No TTLock add, change or delete in this run. No door code is typed, linked or sent by hand in this run.

Run it once, in this order. Stop at the first failure and say what you saw, and say what changed and what did not (the line at the end of each step).
If something is already live when a check fails, undo first (UNDO below), then explain.
Keep every output on the laptop (`rb-logs/door-codes-smart`): the repositories are public. Write down the start and end time of each step.
Never print a secret, a token, a door code, a TTLock id or an unlock link. Never call entry-unlock, never press the door, never run the TTLock API check,
never open the TTLock app to change anything.

**When to run:** at a time when no door code ends within 3 hours (state line `S codes ending within 3 h 0`; on a check-out day not between 9 AM and
12:30 PM Manila) and no check-out is held (`S codes held at check-out 0`). A code that ends during the run meets the end rules and the after-checks flag it.

| What | Where | Commit (full) |
|---|---|---|
| Functions release-expired-holds, notify-cleaner-payment (words) | Stay PR 167, `claude/report-reminder-words` into `codex/cascade-waves-0-1-sol` | `7918cdff32e4dda90f0e7d67c3cf1c27e6967d30` |
| Functions door-codes, notify-staff-inbox | Stay PR 169, `claude/door-lock-codes-fn` into `codex/cascade-waves-0-1-sol` | `3d23aa2847962a3429d6a13c375e1b942adbb0d7` |
| Database (1 migration `20270206000500`, contract C) | Stay PR 168, `claude/door-lock-codes` into `main` | `3d1dbcd422645fca64bbc32511aa922d9499d2e2` |
| Staff app 3.11.14 (shell `cs-shell-v160`) | cascade-staff PR 76, `claude/pay-words` into `main` | `624208a58399f471ef7cb64c5a1ca5e959de0857` |
| Staff app 3.11.15 (shell `cs-shell-v161`) | cascade-staff PR 77, `claude/door-lock-codes-app` into `claude/pay-words` | `892d9d86c7d14b2b2adf1d7e9b8ac9f387123b4e` |

Bases they were checked on (live now): Stay `codex/cascade-waves-0-1-sol` `62a2e910f6fa0b989ab737bbd3a31e98e000b3cb`, Stay `main`
`676c0417f9b934aab8297ee41aa90ad83dc76eb1`, cascade-staff `main` `3f64d372c3175cd01261c419f08e5c546300342d` (3.11.13, `cs-shell-v159`), cascade-staff
`claude/pay-words` = PR 76 head. Every check run on the five heads passed (Stay: source-and-security, database, browser, deno-check; Staff: tests 1-4, screens
per role). If a head is another commit, or a base got new commits, stop (`ds-preflight.sh` checks all of it, and that PRs 167 and 169 are mergeable).

F = `scripts/release/door-codes-smart` in a worktree of `release/door-codes-smart` (this branch). C = `supabase/releases/door_lock_codes_20270206.release.json`
in the PR 168 worktree. Run the `*-on-host.sh` scripts from the PR 168 worktree, exactly as in the door-code-safeguards run. `$ref = 'qkgfhsdppslwunarczeq'`.
"run X" below = `scripts/migrations/run-sql-on-host.sh X` the way the door-code-safeguards run did it. A file with `__SINCE__` / `__APPLIED__` is always run
from a temp copy with the W value of state-before.txt / state-applied.txt in its place:
`(Get-Content F\<file>) -replace '__SINCE__', '<W of state-before>' -replace '__APPLIED__', '<W of state-applied>' | Set-Content -Encoding ascii $env:TEMP\<file>`.

**Release order and why: functions first (all four, from one tree with both 167 and 169), then the migration, then the merges and the Staff app.**
- The new door-codes runs on the database as it is now (PR 169 head, `deps.ts`): it reports to `door_codes_report_v4` and falls back to v3 (then v2, v1)
  when v4 is missing (PGRST202 / 42883; the list and the history are left out). The sign-in cache calls `door_lock_token_v1` / `_put_v1`; when they are
  missing the read answers null and the write's error is ignored, so it signs in every run, as today. It reads the passcode list for the database only when
  the pass asks (`reads.list`, which the live pass never sends), so on the old pass the adopt-only step runs exactly as now. `protect` absent = nothing
  held. Its wiring test "report v4, v3 or v2 missing" covers the fallback; step 4.4 proves it live (one run on the old schema: 200, no writes).
- The new pass needs the new door-codes: it asks for the lock list (`reads.list`) and Send is allowed only from a list read under 60 minutes old. With the old
  door-codes the list would never be read, every card would say "not read yet" and Sent would be refused. So the functions go before the migration.
- The migration raises six new alert reasons (lock_code_no_end, _still_open, _unclear, _leftover, _missing, _ends_early). The live notify-staff-inbox refuses
  an unknown reason (bad_reason): it must already be the new one when the migration goes in (otherwise a missed push for an hour at a time).
- release-expired-holds and notify-cleaner-payment (PR 167) change words only and read nothing new: they go in the same step so the four functions are
  deployed from one tree that holds both PRs (deploying PR 169's tree alone would put the old words back, and the other way round).
- The Staff app 3.11.15 calls the migration's new reads and taps (`staff_door_code_set_v2`, `staff_door_lock_codes_v1`, the lock words in
  `staff_door_code_v1`); it goes last (without them the card falls back to the old Save, so the order is tidiness, not safety). 3.11.14 is words only.

**Not part of this run:** switching `lock_writes` or `auto_send_direct` on; typing, linking or sending a code; ticking the house codes (the owner's, after
go-live); the code-notice drafts (Stay PRs 163, 164; the ledger must not hold `20270206000300`); `ttlock-code-proof`; entry-unlock; Home Assistant.

## 0. Clean up (nothing live changes)
1. `git worktree list` in the Stay repository and in cascade-staff: remove any `wt-ds-` path left by an earlier try (`git worktree remove --force <path>`,
   then `git worktree prune`). Remove no other worktree.

## 1. Before (nothing live changes)
1. Worktrees: `wt-ds-sol` (`62a2e910`), `wt-ds-db` (PR 168 head), `wt-ds-app` (PR 77 head, cascade-staff), `wt-ds-rel` (this branch) and `wt-ds-fn`,
   the merge-ready function tree: `git worktree add --detach wt-ds-fn 62a2e910f6fa0b989ab737bbd3a31e98e000b3cb`, then in it
   `git merge --no-ff --no-edit 7918cdff32e4dda90f0e7d67c3cf1c27e6967d30` and `git merge --no-ff --no-edit 3d23aa2847962a3429d6a13c375e1b942adbb0d7`
   (local commits only, never pushed; both merge without a conflict). Check each worktree by full sha with `git rev-parse HEAD` (wt-ds-fn: `HEAD^1^1` is
   `62a2e910`), and in wt-ds-fn that each function folder is its PR head's: `git diff --stat 7918cdff HEAD -- supabase/functions/release-expired-holds
   supabase/functions/notify-cleaner-payment` and `git diff --stat 3d23aa28 HEAD -- supabase/functions/door-codes supabase/functions/notify-staff-inbox`
   are empty, `git diff --stat 62a2e910 HEAD -- supabase/functions/_shared` is empty.
2. `bash F/ds-preflight.sh` (Git Bash): 27 `ok` lines, one `skip` (switches) and `PREFLIGHT OK`. `PREFLIGHT STOP`: stop.
3. In `wt-ds-db`: `node scripts/migrations/verify-expand-contract.mjs --release C` prints `"ok":true`.
4. Secrets, names only: `supabase secrets list --project-ref $ref`. Write `Set` or `Not set` for TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET, TTLOCK_USERNAME,
   TTLOCK_PASSWORD, CASCADE_CRON_SHARED_SECRET. Copy no other column. Any `Not set`: stop.
5. `supabase functions list --project-ref $ref`: note the versions of door-codes, notify-staff-inbox, release-expired-holds, notify-cleaner-payment and
   entry-unlock (entry-unlock reads 27: its code is unchanged since 24 Dec; the 25 Dec 10:50 read-only check set and unset a temporary secret, which raised its version by 2. Another number: stop).
6. Drift check from `wt-ds-sol`: `node scripts/check-deploy-drift.mjs --only door-codes,notify-staff-inbox,release-expired-holds,notify-cleaner-payment,entry-unlock`:
   all in sync, with one known exception: release-expired-holds may differ only in the two shared pricing files (the 24 Dec pricing release did not
   redeploy it; it uses only the site address from them, unchanged). Step 4 redeploys it and clears this. Any other difference: stop.
7. `node F/ds-quotes.mjs > quotes-before.txt` (81 lines).

Changed so far: nothing.

## 2. State, snapshot, backup, rehearsal (nothing live changes)
1. run `F/ds-state.sql > state-before.txt`. It must read exactly what its header lists: the setting exact (lock_writes false, auto_send_direct false);
   ledger door `20270206000000,20270206000100,20270206000200,20270206000400` (no 300, no 500); `S safeguards present (columns 15, tick yes)`;
   `S lock codes absent (tables 0, door_codes columns 0, status columns 0, report v4 no)`; cron 1 active; heartbeat last ok within 10 minutes, ops_risk false;
   vault Set; `S codes ending within 3 h 0`; `S codes ended in the last hour 0`; `S codes held at check-out 0`; `S owner accounts active 1`. Write down
   `S codes active` (with its sent and TTLock id counts) and `S airbnb stays ahead with no code` (numbers only). Anything else: stop. Keep its `W since ...`
   value: it starts the release window.
2. run `F/ds-snapshot.sql > snap-before.txt` and `F/ds-schema.sql > schema-before.txt`.
3. Fresh backup and restore proof, as before (`scripts/recovery/p5/supabase-backup-over-alfred.sh`, `scripts/recovery/p5/supabase-restore-check-on-alfred.sh`).
   Stamp C locally with `node scripts/migrations/fill-restore-point.mjs <backup-root> C` (do not commit the stamp).
4. Rehearse on that set: `CASCADE_REHEARSAL_PRE_SQL=F/ds-rehearsal-pre.sql scripts/recovery/p6/migration-rehearsal-on-host.sh <set> C F/ds_rehearsal.sql`.
   Needed: `migrations applied: 1, failed: 0`, `forward verification: 11 passed, 0 failed`, `ok ds_rehearsal.sql (26/26)`, cleanup leftovers 0.
   On the restored records it proves: restore, apply, forward checks; a pass with lock_writes false gives no lock job and no error and asks for the list
   read; a failed list read changes nothing; a full list read made up from the restored codes themselves (each code with a TTLock id as its own entry,
   plus three made-up entries that are no guest's) fills the copy with every entry once, keeps digits only for entries tied to a stay, links the recorded
   codes and moves no door code row except as the lock read may; a second pass protects the entries that are no guest's; the owner's lock list answers
   with no digits and every card answers with the lock's word; the sign-in cache; no message, push or to-do; every N to D line the same; then the
   rollback (undo-ds-db.sql's block, word for word): the schema fingerprint back as before and every door code row as before; then the migration again
   (re-apply): the fingerprint as after the first apply. (The backup has no grants: `ds-rehearsal-pre.sql` gives the five functions the rollback recreates,
   door_codes_tick_v1, staff_door_code_v1, staff_door_code_sent_v1, door_code_read_v1 and door_code_peek_at_v1, their live grants before it takes the
   'before' fingerprint.) It prints counts only (`# the made-up lock list: <n> entries`, `# codes after the read: ...`).

Changed so far: nothing live (a backup set on alfred, a stamped C on the laptop).

## 3. Ready the pins once more
1. `DS_STATE=state-before.txt bash F/ds-preflight.sh` right before step 4: 28 `ok` lines (the switches included) and `PREFLIGHT OK`. Otherwise stop.

## 4. Functions (release order 1)
1. From `wt-ds-fn` (the merge-ready tree): deploy notify-staff-inbox, notify-cleaner-payment, release-expired-holds, then door-codes, each with
   `supabase functions deploy <name> --project-ref $ref --use-api --no-verify-jwt --yes`. Note the four versions (each one higher than in 1.5).
2. `curl.exe -s -o NUL -w "%{http_code}" -X POST https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes` prints `401`. Anything else: undo.
3. Drift check from `wt-ds-fn`: `--only door-codes,notify-staff-inbox,release-expired-holds,notify-cleaner-payment,entry-unlock`: the first four in sync
   with the tree, entry-unlock unchanged (1.5).
4. run `F/ds-kick.sql` (one run, exactly as the cron job asks), wait 30 seconds, run the `__SINCE__` copy of `F/ds-runs.sql`: the newest R line reads
   `http 200 ok true lock_writes false jobs 0 done 0 failed 0 ... list_read - ... protected - ... reason -` (the new door-codes on the old schema; the
   adopt read may show `lock_codes 7` and its ids). Anything else: undo.

Changed so far: the four functions (live code), nothing in the database, nothing on the lock.

## 5. Database (release order 2)
1. `apply-release-on-host.sh C --verify-only` (the new checks fail: expected; `lock_writes_still_off` passes), then `apply-release-on-host.sh C`.
   Ledger holds 20270206000500, `forward verification: 11 passed, 0 failed`. The backup must be under an hour old; if not, take a fresh one and stamp again.
   The migration refuses (55000, nothing applied) if lock_writes is on or if a function of the safeguards it needs is missing.
2. run `F/ds-state.sql > state-applied.txt`: `S ledger 20270206000500 present door_lock_codes`, `S lock codes present (tables 3, door_codes columns 9,
   status columns 10, report v4 yes)`, `S lock list not read yet`, `S lock copy on the lock 0`, the setting unchanged. Keep its `W since ...` value: it is
   A, the apply time.
3. run `F/ds-kick.sql`, wait 30 seconds, run the `__SINCE__` copy of `F/ds-runs.sql`: the newest R line (after A) reads
   `http 200 ok true lock_writes false jobs 0 done 0 failed 0 ... lock_codes 7 ids <same as 4.4> list_read true ... protected -` (the first list read: the
   pass asks for it because it was never read). `list_read false` (not read whole): kick once more after 2 minutes; twice false: undo. Every R line with
   `lock_codes` shows the same count and ids. Then run `F/ds-state.sql`: `S lock list read <time> n 7`, `S lock copy on the lock 7 (house 0, guest <g>,
   unsorted <u>, ...) gone 0 digits kept <g> (all guest true)` and `S code lock reads ...` (counts only; house 0 because the house list is not ticked yet).
   Anything else: undo.

Changed so far: the four functions and the migration (three new tables, new columns, the new pass and reads); the app's copy of the lock list (read only);
codes recorded in the app linked to their lock entry by digits; nothing on the lock.

## 6. Merges and Staff app (release order 3)
1. PR 167: `gh pr ready 167`, `gh pr merge 167 --merge --match-head-commit 7918cdff32e4dda90f0e7d67c3cf1c27e6967d30`.
2. PR 169: `gh pr ready 169`, `gh pr merge 169 --merge --match-head-commit 3d23aa2847962a3429d6a13c375e1b942adbb0d7` (its base moved by the merge of
   167; the two touch other files, so GitHub merges it without a conflict). The merged sol commit's four function folders must equal `wt-ds-fn`'s:
   `git diff --stat <sol after the merge> <wt-ds-fn HEAD> -- supabase/functions/door-codes supabase/functions/notify-staff-inbox
   supabase/functions/release-expired-holds supabase/functions/notify-cleaner-payment supabase/functions/_shared` is empty.
3. PR 168: `gh pr ready 168`, `gh pr merge 168 --merge --match-head-commit 3d1dbcd422645fca64bbc32511aa922d9499d2e2`.
4. Staff, in this order (a merge commit each, never squash or rebase, so PR 77's three commits stay on top of PR 76's head and nothing conflicts):
   a. PR 76: `gh pr ready 76`, `gh pr merge 76 --merge --match-head-commit 624208a58399f471ef7cb64c5a1ca5e959de0857`. Do not delete `claude/pay-words`.
   b. Retarget PR 77 to main: `gh api -X PATCH repos/cascadereservations-del/Cascade-Staff/pulls/77 -f base=main`. Its head stays `892d9d86`; PR 76's head
      `624208a5` is now in main, so the PR shows only its own three commits (`gh api repos/cascadereservations-del/Cascade-Staff/pulls/77 --jq
      '.base.ref,.head.sha,.commits'` reads `main`, `892d9d86...`, `3`). The check runs stay on the head commit (they are per commit).
   c. PR 77: `gh pr ready 77`, `gh pr merge 77 --merge --match-head-commit 892d9d86c7d14b2b2adf1d7e9b8ac9f387123b4e`.
   (Why not merge 77 into `claude/pay-words` first: that would make PR 76's head a new commit that no check ran on, and the pins would no longer hold.
   Pages may serve 3.11.14 / `cs-shell-v160` for the minute between a and c: words only, harmless.)
5. Wait until https://cascadereservations-del.github.io/Cascade-Staff/sw.js reads `cs-shell-v161` and `app.js` reads `3.11.15`.
6. Open the live Staff app with its demo data (`index.html?demo&role=<role>`) as owner, admin, cleaner, supplies and finance. No page error.
   Cleaner: Today has the one card "Cleaning reports not sent yet" (rows, Show all opens the rest in place); Pay: "Reports to send" says "paid", the help
   line under Cleans with no report yet reads "When you have a moment, please send each report. The app will remind you."; What's new lists "Clearer words
   about payments and reports (3.11.14)" and "Door codes read the lock (3.11.15)"; the guest card shows the code with "On the lock" (`&door=lk-on`) and
   "Not in the lock's list, tell admin" (`&door=lk-notfound`). Owner and admin: What's new lists "Door codes read the lock (3.11.15)"; the Door code card
   shows one state line with "checked <time>" for `&door=lk-on`, `lk-noend`, `lk-differs`, `lk-notfound`, `lk-couldnt`, `lk-suggested`; Door settings,
   Lock codes (`#doorcode/lock-codes`) lists "Which of these are house codes?" and "Codes with dates" with its rows padded like the ones above. Supplies and
   finance: nothing new about door codes. Open nothing with real guest data; tap no Save, Link, Send, Check the lock or house tick on real data.

Changed so far: everything of the release is live (functions, database, Staff 3.11.14 and 3.11.15, the five merges); nothing on the lock.

## 7. After (prove it)
1. run `F/ds-snapshot.sql > snap-after.txt`, then `node F/ds-compare.mjs snap-before.txt snap-after.txt`. Three `ok` lines:
   1 every N C F B T E P K D line the same (one exception: a line of a booking, stay, report or mark a guest or a person changed in these minutes: say its kind);
   2 every door code row of before is there, unchanged or changed only as the lock read allows; 3 the only new rows are app-made Airbnb rows (pending, no
   TTLock id) or the lock's digits for a code not sent. Then the five `A` lines (allowed changes, counts) and the `P airbnb pending` lines. Expected: linked
   and state filled only for codes whose digits the lock has; `not in the lock's list` 0 (any other number: say it; a `NOTE` line about a code already
   sent: tell the owner at once, it may lock a guest out); `took the lock's digits` 0 unless the lock has other digits for a code not sent (say it).
   Then `node F/ds-quotes.mjs > quotes-after.txt`: the same 81 lines as quotes-before.txt.
2. run the `__SINCE__` / `__APPLIED__` copy of `F/ds-after.sql`. 16 lines, all `ok`: 1 switches exact (lock_writes and auto_send_direct false); 2 ledger
   (20270206000500 present, no 300); 3 the lock codes parts in place; 4 every run 200, lock_writes false, no TTLock add/change/delete (jobs/done/failed 0,
   none held by the guard), runs before and after the migration; 5 the lock's passcode count and ids the same on every read, one full read after the
   migration; 6 nothing written to the lock (no on_lock / lock_failed history, nothing adopted or verified); 7 the copy is from one full read: its count
   equals the runs' lock_codes and list_n (7), none gone, digits only on entries tied to a stay, as many as the codes tied to an entry; 8 no code of before
   removed (except a code not sent that took the lock's digits); 9 no code already sent swapped, closed or given other digits; 10 no pass history on codes of
   before but the lock read's own (linked, lock_gone, taken_from_lock, entry); 11 none held, held at check-out or missing, no window moved; 12 new rows only
   app-made Airbnb ones or the lock's digits for a code not sent; 13 no guest message queued or sent; 14 every door code push has a known reason (staff
   pushes by reason only); 15 heartbeat fresh, not an OPS risk; 16 no tick_error. Then the M, A and P lines (`M lock passcodes 7`; `M lock copy on the lock
   7: house 0, guest <g>, unsorted <u>`).
   Expected and not a stop: `lock_code_no_end` alerts and pushes for a stay whose linked entry has no end date, `lock_code_unclear` (the lock has other
   digits than the ones sent: tell the owner), `no_code_*` reminders as before: say which and how many. A FAIL on 13 that the M lines show is ordinary
   activity (a guest writing in): say the kind and count. A new direct booking in these minutes shows on 12: say so. Any other FAIL: undo.
3. `supabase functions list`: door-codes, notify-staff-inbox, release-expired-holds and notify-cleaner-payment each one version higher than in 1.5;
   entry-unlock the same (27).
4. run `F/ds-state.sql > state-after.txt`: the setting unchanged; `S lock list`, `S lock copy`, `S code lock reads` (counts only) for the report.
5. Drift check from the merged sol commit: `--only door-codes,notify-staff-inbox,release-expired-holds,notify-cleaner-payment,entry-unlock`: all in sync.

## UNDO (only when a live check fails; only what is already live, in this order; the lock is never touched)
1. Staff app (only if 6.4 merged anything): on cascade-staff `main`, `git revert -m 1` of the PR 77 merge, then of the PR 76 merge (whichever merged), so the
   files are 3.11.13 again; then move the shell name on to `cs-shell-v162` in `sw.js` (CACHE_NAME) and `app.js` (PC_SHELL), never back to v159, so phones
   holding v160 or v161 drop it; one commit, push, wait for Pages (`sw.js` reads `cs-shell-v162`, `app.js` `3.11.13`).
2. Database (only if 5.1 applied): run `F/undo-ds-db.sql`. One transaction: the rollback file word for word and the ledger row 20270206000500; it refuses
   (55000) while lock_writes is on and if a part is left. Rehearsed in 2.4. Codes linked to a lock entry keep their TTLock id and on the lock (as an adopted
   code). Then `F/ds-schema.sql` reads the same line as schema-before.txt, and `ds-compare.mjs snap-before.txt <new snapshot>` reads ok on 1, 2 and 3.
3. Functions (only if 4.1 deployed): deploy door-codes, notify-staff-inbox, release-expired-holds and notify-cleaner-payment from `wt-ds-sol` (`62a2e910`)
   with `--use-api --no-verify-jwt --yes`. Drift check `--only door-codes,notify-staff-inbox,release-expired-holds,notify-cleaner-payment,entry-unlock` from
   `wt-ds-sol`: in sync. (Database first, then functions: the old door-codes on the new pass would never read the list, and the old notify-staff-inbox
   refuses the new alerts; the new door-codes on the old schema is proved by 4.4.)
4. Git: `git revert -m 1` of the merges that happened: PR 168 on Stay `main`; PR 169, then PR 167, on `codex/cascade-waves-0-1-sol`.
5. `F/ds-snapshot.sql` N to D lines and `F/ds-quotes.mjs`: the same as before.

## Finish with a short summary here
Live or stopped (and at which step, with what changed and what did not); the start and end time of each step; backup set; the rehearsal result (26/26,
11 checks); function versions before and after (door-codes, notify-staff-inbox, release-expired-holds, notify-cleaner-payment, entry-unlock); the five merge
commits; the ds-compare lines and A lines; the 16 ds-after lines and its M, A and P lines; the lock's passcode count from the R lines (a number only); the
Set/Not set list; what you did not check. No names, no booking ids, no codes, no TTLock ids, no figures of his. Record it in the vault as usual.

For the owner after go-live (not this run's job): tick the house codes once in Door settings, Lock codes (until then a typed code on a no-end entry asks
once, and no-end entries read unsorted); Sent now needs a lock read under 60 minutes old (the card checks first).
