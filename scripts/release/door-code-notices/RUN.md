# Door code notices live: one DB change (code_update to owner/admin), two functions, Staff 3.11.17 (late check-out warning). Nothing is written to the lock.

Two parts. **PART A** is prep and changes nothing live: run it any time before the owner's go-live yes. **PART B** is the live run: start it only after the
owner's own go-live yes for this release, quoted at the top of the run log (the coordinator gives it; a yes for an earlier release does not count).

What this release is (owner, 24 Dec 22:31 Manila: "also notify marifel & admin about the code updates ..."; Staff 3.11.17, owner 25 Dec 14:40: "Yes, draft
it"): the owner/admin phones get one push per stay when a stay's door code is added, changed, linked from the lock or removed (at most one per stay per 10
minutes, first name and dates only, never a code); and the Staff app asks once before a later check-out on a day another guest checks in.
It does NOT cover `lock_writes`, automatic codes, any lock write, the Dec 26 code test, or any message to a guest.
`app_settings` `door_codes` stays exactly `{"enabled": true, "lock_writes": false, "auto_send_direct": false}`. No TTLock add, change or delete. No door code
is typed, linked or sent by hand in this run.

Stop at the first failure and say what you saw, what changed and what did not (the line at the end of each step). If something is already live when a
check fails, undo first (UNDO below), then explain. Keep every output on the laptop (`rb-logs/door-code-notices`): the repositories are public. Write down
the start and end time of each step. Never print a secret, a token, a door code, a TTLock id or an unlock link. Never call entry-unlock, never press the
door, never run the TTLock API check, never open the TTLock app to change anything.

**Waits** watch something that moves: a workflow run (`gh run watch <id> --exit-status`), the live file (`dn-wait-pages.mjs`) or the job's answers
(`dn-runs.sql`). If the answer is the same for 2 minutes, look at what is being watched (the right run, branch, commit, address, the kick's request in
`net._http_response`) before waiting on.

**When to run PART B:** when no door code ends within 3 hours and none is held at check-out (state lines `S codes ending within 3 h 0`,
`S codes held at check-out 0`). On 26 Dec that rules out about 9 AM to 1:30 PM Manila (check-out at noon and the code test between noon and 1 PM).

| What | Where | Commit (full) |
|---|---|---|
| Database (1 migration `20270206000600`, contract C, rollback) | Stay PR 170, `claude/door-code-notices-v2` into `main` | `f9ae9f251a1dd0c836ea3b9e985088d43925e879` |
| Functions door-codes, notify-staff-inbox | Stay PR 171, `claude/door-code-notices-fn-v2` into `codex/cascade-waves-0-1-sol` | `a94b5670a0d24652e17825e89207a1e6ada335f9` |
| Staff app 3.11.17 (shell `cs-shell-v163`) | cascade-staff PR 79, `claude/late-checkout-warning` into `main` | `6763276f75a9c469a9f3b9cb66399747e0565644` |

Bases (live now): Stay `main` `cbbd6b06c4f451b400a45b0e0da47656fbaf33f9` (#183, booking site; receipts 550, the one-run checks #178, the booking page #182 and the nightly file #181 are in it), Stay `codex/cascade-waves-0-1-sol`
`d5a1de72b2a7a33269e8e0eb1b83ec06e2fd317a`, cascade-staff `main` `9fac41a0637017ac17ea6219cc4373c08411134a` (3.11.16 receipts, `cs-shell-v162`). Every check run on
the three heads passed. `dn-preflight.sh` and `scripts/release/early-checks.sh F/plan.json` check all of it.
Staff PR 80 (simpler notifications, `claude/do-now` at `7741853c`) merges into #79's head without a conflict (checked 25 Dec evening: clean merge,
unit tests pass, its small-phone browser test passes); PR 80 keeps 3.11.16, so the combined app goes out as #79's 3.11.17 / `cs-shell-v163`.

**#177 is not in this release.** #174 (merged into main on 25 Dec) already brought the same test-193 clock fix to main, the same file blob, and main's
CI is green on it after 2 PM Manila. #177 now adds nothing to main (close it). #170 was brought up to date with main by merge commits (`fb90dcfa`, then `7d0e403e` `b60d77a9` and `f9ae9f25` on 25 Dec evening, no
rebase: its migration, rollback and stamped contract are byte for byte as at `c9fa84f2`, and `source.commit` `658b67eb` stays in its history); main's tree
after #170 merges is #170's own tree (`6af9191cd788833fb489275ad718469ca5b963af`).

F = `scripts/release/door-code-notices` in the `wt-dn-rel` worktree (this branch). C = `supabase/releases/door_code_notices_20270206.release.json` in
`wt-dn-db` (it also holds main's `scripts/release/early-checks.sh`). Run the `*-on-host.sh` scripts from `wt-dn-db`, as in the door-codes-smart run. `$ref = 'qkgfhsdppslwunarczeq'`. "run X" = 
`scripts/migrations/run-sql-on-host.sh X` the way the door-codes-smart run did it. A file with `__SINCE__` / `__APPLIED__` is always run from a temp copy:
`(Get-Content F\<file>) -replace '__SINCE__', '<W of state-before>' -replace '__APPLIED__', '<W of state-applied>' | Set-Content -Encoding ascii $env:TEMP\<file>`.

**Release order and why: functions first (notify-staff-inbox, then door-codes), then the migration, then the merges, the Staff app last.**
- The migration adds the alert reason `code_update`. The live notify-staff-inbox refuses an unknown reason (`bad_reason`): it must already be the new one
  when the migration goes in, or every code update push is lost and retried for an hour at a time. The new one takes code_update with its stay words.
- The live door-codes would push code updates grouped, with generic words. The new one pushes each code update on its own with the stay's words and tag.
- The new door-codes on the old database never sees a code_update (the old pass makes none) and does exactly what it does today: B.8 proves it live.
- notify-staff-inbox before door-codes: the new door-codes sends stay words only on code_update, which only the new inbox understands.
- Staff 3.11.17 needs no server change (`staff_door_code_late_v1` is live); it goes last so the server part is proved first.

**Not part of this run:** `lock_writes` / `auto_send_direct`; typing, linking or sending a code; the house codes tick; draft PR 163 (the ledger must not hold
`20270206000300`); `ttlock-code-proof`; entry-unlock; Home Assistant; the Dec 26 code test.

# PART A: prep (nothing live changes; before the owner's yes)

A.0 Clean up: `git worktree list` in the Stay repository and in cascade-staff; remove any `wt-dn-` path left by an earlier try
(`git worktree remove --force <path>`, `git worktree prune`). Remove no other worktree.

A.1 Worktrees, each checked by full sha with `git rev-parse HEAD`: `wt-dn-sol` (`d5a1de72...`), `wt-dn-fn` (PR 171 head `a94b5670...`), `wt-dn-db` (PR 170
head `f9ae9f25...`), `wt-dn-rel` (this branch), and in cascade-staff `wt-dn-app` (PR 79 head `6763276f...`). In `wt-dn-fn`: `git diff --stat d5a1de72 HEAD`
lists only files under `supabase/functions/door-codes` and `supabase/functions/notify-staff-inbox` (nothing in `_shared`): PR 171's head is its base plus
those two folders, so it is the tree to deploy from.

A.2 `bash F/dn-preflight.sh` (Git Bash): 22 `ok` lines, one `skip` (switches), `PREFLIGHT OK`. Then the shared early checks:
`SOL_DIR=<wt-dn-sol> DB_DIR=<wt-dn-db> bash <wt-dn-db>/scripts/release/early-checks.sh F/plan.json`: `EARLY CHECKS OK` (GitHub account can merge in both
repositories, the three PRs open, mergeable, behind 0, checks green, C passes the release checker, alfred answers with its images, the key files Set, the
five secrets Set, live door-codes, notify-staff-inbox and entry-unlock are the repository's code). Any STOP: stop.

A.3 Release checker on its own, in `wt-dn-db`: `node scripts/migrations/verify-expand-contract.mjs --release C` prints `"ok":true` (also in A.2).

A.4 Secrets, names only: copy the five `Set` / `Not set` lines of A.2 (CASCADE_CRON_SHARED_SECRET, TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET,
TTLOCK_USERNAME, TTLOCK_PASSWORD) into the log. Any `Not set`: stop.

A.5 Function versions, read (not pinned): `supabase functions list --project-ref $ref | node F/dn-versions.mjs save versions-A.txt` (door-codes,
notify-staff-inbox, entry-unlock). Then the drift check from `wt-dn-sol`: `node scripts/check-deploy-drift.mjs --only door-codes,notify-staff-inbox,entry-unlock`:
all in sync. Any difference: stop (live is not what the release was built on).

A.6 run `F/dn-state.sql > state-prep.txt`: it reads what its header lists (the setting exact; ledger door `...000,...100,...200,...400,...500,...550` (550 = receipts; if receipts is not live it ends at `...500`, also fine), no 300, no 600;
safeguards present; lock codes present; `S notices absent`; cron active; heartbeat within 10 minutes, ops_risk false; vault Set; owner accounts 1; lock list
read within the last 2 hours). Codes ending / held: note them (they matter in PART B, not here).

A.7 Backup and restore proof, as before: `scripts/recovery/p5/supabase-backup-over-alfred.sh`, then `scripts/recovery/p5/supabase-restore-check-on-alfred.sh`.
Stamp C locally: `node scripts/migrations/fill-restore-point.mjs <backup-root> C` (do not commit the stamp). Write down the set's time.

A.8 Practice run on that set (restore, apply 600, forward checks, rollback, re-apply):
`CASCADE_REHEARSAL_PRE_SQL=F/dn-rehearsal-pre.sql scripts/recovery/p6/migration-rehearsal-on-host.sh <set> C F/dn_rehearsal.sql`. Needed:
`migrations applied: 1, failed: 0`, `forward verification: 6 passed, 0 failed`, `ok dn_rehearsal.sql (24/24)`, cleanup leftovers 0. On the restored records
it proves: the migration moves no door code row and no N to D line; exactly the stays with a code change in the last day are marked as already told and
nothing is due right after; a pass (no lock job, no error, no code update); a person's change gives one code update for that stay (first name, dates, tag;
never a code) after 10 minutes; a second change within 10 minutes waits, then one notice covers it and the older unsent one is dropped; no message, push
or to-do from the database; the rollback (undo-dn-db.sql's block, word for word): fingerprint and reason check back as before, no code_update row left, the
old pass runs; the re-apply: fingerprint as after the first apply. It prints counts only (`# stays with a code change in the last day ...: <n>`).

A.9 `bash F/dn-preflight.sh` once more: `PREFLIGHT OK`; `F/dn-schema.sql > schema-A.txt` (B.6 must read the same line). Report "PART A done" with the times, the backup set, 24/24 and 6/6, versions-A, the Set/Not set
list, EARLY CHECKS OK. Then wait for the owner's go-live yes. PART A stays good until a pinned commit, a live branch, the schema fingerprint or a
switch changes, 24 hours at most (docs/runbooks/release-in-two-halves.md).

Changed so far: nothing live (a backup set on alfred, a stamped C and versions-A.txt on the laptop).

# PART B: live (only after the owner's go-live yes)

B.1 Fresh preflight: run `F/dn-state.sql > state-go.txt`, then `DN_STATE=state-go.txt bash F/dn-preflight.sh`: 23 `ok` lines (the switches included) and
`PREFLIGHT OK`. Otherwise stop.

B.2 GitHub account and backup host: the early checks of A.2 again (same command): `EARLY CHECKS OK`. Its account lines say the signed-in account can merge
in both repositories; its alfred line says the backup host answered with its images. Otherwise stop (no merge or fresh backup would be possible).

B.3 Backup host answers within 1 minute: `ssh -o BatchMode=yes -o ConnectTimeout=20 alfred true`, timed. Slower: stop.

B.4 Function versions, read fresh: `supabase functions list --project-ref $ref | node F/dn-versions.mjs check versions-A.txt`. `same` for all three: go on.
`moved` for one: run the drift check for it from `wt-dn-sol` (`node scripts/check-deploy-drift.mjs --only <name>`): in sync = the code is the same (a secret
change raises the number); write the new number down and go on. Not in sync = stop. Then save the baseline for the after-check:
`supabase functions list --project-ref $ref | node F/dn-versions.mjs save versions-B.txt`.

B.5 Backup age: C's restore point must be under an hour old when B.9 applies. If the PART A set is older than 40 minutes now, take a fresh one
(`supabase-backup-over-alfred.sh`, `supabase-restore-check-on-alfred.sh`) and stamp C again. The practice run of A.8 need not be repeated.

B.6 Before: `F/dn-schema.sql` reads the same line as schema-A.txt (different: stop, back to PART A). Run `F/dn-state.sql > state-before.txt`: as A.6, and also `S codes ending within 3 h 0`, `S codes ended in the last hour 0`,
`S codes held at check-out 0`. Write down `S codes active` and `S stays with a code change in the last day <n>`. Keep its `W since ...` value: SINCE.
Then run `F/dn-snapshot.sql > snap-before.txt`, `F/dn-schema.sql > schema-before.txt`, and `node F/dn-quotes.mjs > quotes-before.txt` (81 lines).

B.7 Functions (release order 1), from `wt-dn-fn`: `supabase functions deploy notify-staff-inbox --project-ref $ref --use-api --no-verify-jwt --yes`, then the
same for door-codes. Then `curl.exe -s -o NUL -w "%{http_code}" -X POST https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes` prints `401`.
Drift check from `wt-dn-fn`: `--only door-codes,notify-staff-inbox,entry-unlock`: all three in sync. Anything else: undo.

B.8 One run on the old database: run `F/dn-kick.sql`, wait 30 seconds, run the SINCE copy of `F/dn-runs.sql`: the newest R line reads
`http 200 ok true lock_writes false jobs 0 done 0 failed 0 ... reason -` (lock_codes and ids as before when the hourly read falls in it). No new R line after
2 minutes: check the kick's request (`net._http_response` by its id) and the cron job, then kick once more. Anything else: undo.

Changed so far: two functions (live code), nothing in the database, nothing on the lock.

B.9 Database (release order 2), from `wt-dn-db`: `scripts/migrations/apply-release-on-host.sh C --verify-only` (the new checks fail: expected;
`lock_writes_unchanged_off` passes), then `scripts/migrations/apply-release-on-host.sh C`: ledger holds 20270206000600, `forward verification: 6 passed, 0
failed`. It refuses (55000, nothing applied) if door_lock_codes is missing. The restore point must be under an hour old (B.5).

B.10 run `F/dn-state.sql > state-applied.txt`: `S ledger 20270206000600 present door_code_notices`, `S notices present (reason code_update yes, helpers 3,
tick yes)`, `S code updates due now 0`, `S code_update alerts <n> (marked told at apply <n>, pushed by the job 0, ...)` with n as written down in B.6 (one
more if a person changed a code in between: say so), the setting unchanged. Keep its `W since ...` value: APPLIED.

B.11 One run on the new database: run `F/dn-kick.sql`, wait 30 seconds, run the SINCE copy of `F/dn-runs.sql`: the newest R line (after APPLIED) reads
`http 200 ok true lock_writes false jobs 0 done 0 failed 0 ... reason -`; `alerts` and `sent` are 0 unless a code changed since APPLIED (then one per stay).
Anything else: undo.

Changed so far: the two functions and the migration (code_update allowed, three helpers, the new pass, the day's code changes marked as told); nothing
on the lock.

B.12 Merges (release order 3), each a merge commit, never squash or rebase:
1. (PR 177 is not merged: main already has its change.)
2. PR 170: `gh pr ready 170`, `gh pr merge 170 --merge --match-head-commit f9ae9f251a1dd0c836ea3b9e985088d43925e879`. Then `git fetch` and
   `git rev-parse origin/main^{tree}` prints `10548493749929df446d342f45f7fd70e537dd89` (#170's own tree). Main's CI: `gh run list --branch main --limit 3`,
   then `gh run watch <id> --exit-status` for the run of that merge commit: green (red: report it; it does not undo live).
3. PR 171: `gh pr ready 171`, `gh pr merge 171 --merge --match-head-commit a94b5670a0d24652e17825e89207a1e6ada335f9`. Then
   `git diff --stat <sol after the merge> a94b5670 -- supabase/functions/door-codes supabase/functions/notify-staff-inbox supabase/functions/_shared` is empty.
4. cascade-staff PR 79: `gh pr ready 79`, `gh pr merge 79 --merge --match-head-commit 6763276f75a9c469a9f3b9cb66399747e0565644`.

B.13 Wait for the live Staff app: `node F/dn-wait-pages.mjs` until `LIVE: cs-shell-v163 and 3.11.17` (it says when the answer stays the same for 2 minutes).

B.14 Demo screens, live app with demo data only (`index.html?demo&role=<role>`); no page error on any:
- Owner and admin, `&door=late` (the guest in the house leaves today, the next guest arrives today): on the Door code card tap `+2 h`: one warning in
  place of the save buttons, naming the arriving guest and their check-in time ("<name> checks in at <time> that day.") with "Save anyway" and "Cancel"; tap Cancel: the +1 h / +2 h buttons come back.
  Stay tab picker: open that guest's booking, Edit booking, Stay tab, Check-out time 2:00 pm, Save times: the same warning; Cancel. What's new lists
  "Late check-out warns when a guest arrives the same day".
- Cleaner, `&door=late`: unchanged (no +1 h / +2 h, no warning, nothing new in What's new). Supplies and finance: open Today: nothing new.
Open nothing with real guest data; tap no Save anyway, Save, Link, Send or Check the lock on real data.

Changed so far: everything of the release is live (two functions, the migration, the three merges, Staff 3.11.17); nothing on the lock.

B.15 After (prove it):
1. run `F/dn-snapshot.sql > snap-after.txt`, then `node F/dn-compare.mjs snap-before.txt snap-after.txt`: three `ok` lines (1 every N C F B T E P K D line
   the same, one exception: a line a guest or a person changed in these minutes: say its kind; 2 every door code row of before unchanged; 3 no new row but
   an app-made Airbnb one), every `A` line 0 (any other number: say it; a `NOTE` line: tell the owner at once). `node F/dn-quotes.mjs > quotes-after.txt`:
   the same 81 lines as quotes-before.txt.
2. run the SINCE / APPLIED copy of `F/dn-after.sql`: 16 lines, all `ok`: 1 switches exact (lock_writes and auto_send_direct false); 2 ledger (600 present,
   no 300); 3 notices parts in place, lock codes parts unchanged; 4 every run 200, lock_writes false, no TTLock add/change/delete, runs before and after the
   migration; 5 the lock's passcode count and ids the same on every read; 6 nothing written to the lock; 7 no code of before removed, no sent code swapped;
   8 no pass history on codes of before but the lock read's own, none held; 9 new rows only app-made Airbnb ones; 10 no guest message; 11 the day's code
   changes marked as told at the apply, one per stay, nothing due right after; 12 no catch-up flood (every code update after the apply covers a change made
   after it, at most one per stay per 10 minutes); 13 every door code push has a known reason (staff pushes by reason only); 14 heartbeat fresh, not an OPS
   risk; 15 no tick_error; 16 the lock copy unchanged in kind. Then the M lines (code updates marked told / pushed / waiting, stays by dates, pushes by
   reason). A FAIL on 10 that the M lines show is ordinary (a guest writing in): say the kind and count. A FAIL on 12 or 13: undo. Any other FAIL: undo.
3. `supabase functions list --project-ref $ref | node F/dn-versions.mjs after versions-B.txt`: door-codes and notify-staff-inbox up by one, entry-unlock the same.
4. run `F/dn-state.sql > state-after.txt`: the setting unchanged; `S code updates due now`, `S code_update alerts` for the report.
5. Drift check from the merged sol commit: `--only door-codes,notify-staff-inbox,entry-unlock`: all in sync.

# UNDO (only when a live check fails; only what is already live, in this order; the lock is never touched)
1. Staff app (only if B.12.4 merged): on cascade-staff `main`, `git revert -m 1` of the PR 79 merge (the files are 3.11.16 again), then move the shell name on
   to `cs-shell-v164` in `sw.js` (CACHE_NAME) and `app.js` (PC_SHELL), never back to v162, so phones holding v163 drop it; one commit, push, wait for Pages
   (`sw.js` reads `cs-shell-v164`, `app.js` `3.11.16`).
2. Database (only if B.9 applied): run `F/undo-dn-db.sql`. One transaction: the rollback file word for word and the ledger row 20270206000600; it refuses
   (55000) while lock_writes is on and if a part is left. Rehearsed in A.8. Then `F/dn-schema.sql` reads the same line as schema-before.txt and
   `dn-compare.mjs snap-before.txt <new snapshot>` reads ok on 1, 2 and 3.
3. Functions (only if B.7 deployed): deploy notify-staff-inbox and door-codes from `wt-dn-sol` (`d5a1de72`) with `--use-api --no-verify-jwt --yes`. Drift
   check `--only door-codes,notify-staff-inbox,entry-unlock` from `wt-dn-sol`: in sync. (Database first, then functions: the old notify-staff-inbox refuses
   code_update, and the old door-codes groups it with generic words; the new functions on the old database are proved by B.8.)
4. Git: `git revert -m 1` of the merges that happened: PR 171 on `codex/cascade-waves-0-1-sol`; PR 170 on Stay `main` (main keeps the
   test-193 fix: it came in with #174).
5. `F/dn-snapshot.sql` N to D lines and `F/dn-quotes.mjs`: the same as before.

# Finish with a short summary
Live or stopped (at which step, what changed, what did not); start and end time of each step; backup set; PART A results (24/24, 6/6); function versions
before and after (door-codes, notify-staff-inbox, entry-unlock); the three merge commits; the dn-compare and A lines; the 16 dn-after lines and the M lines;
the Set/Not set list; what you did not check. No names, no booking ids, no codes, no TTLock ids, no figures of his. Record it in the vault as usual.
