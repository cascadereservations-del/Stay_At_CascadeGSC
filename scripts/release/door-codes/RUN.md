# Door codes live, held off the lock (functions, database, Staff 3.11.11): one run

The owner's go (24 Dec): "Lets proceed with go live.. We tested it earlier. Though we run a second confirmatory test on 26".
It goes live with the codes HELD OFF the lock: `app_settings` `door_codes` = `{"enabled": true, "lock_writes": false, "auto_send_direct": false}`.
Nothing reaches TTLock but read-only reads (battery, gateway, last entry). Turning `lock_writes` on is NOT part of this run (the owner's own yes after the Dec 26 lock test).

Run it once, in this order. Stop at the first failure and say what you saw. If something is already live when a check fails, undo first (UNDO below), then explain.
Keep every output on the laptop (`rb-logs/door-codes`): the repositories are public. Write down the start and end time of each step.
Never print a secret, a token, a door code or an unlock link. Never call entry-unlock, never press the door, never run the TTLock API check.

| What | Where | Commit (full) |
|---|---|---|
| Functions notify-staff-inbox, door-codes | Stay PR 159, `claude/door-codes-fn` into `codex/cascade-waves-0-1-sol` | `a2b1415c6d98b2bb0b48c4f258decb0d44c4b7a6` |
| Database (2 migrations, 2 contracts) | Stay PR 158, `claude/door-codes-db` into `main` | `69ccce25087a1b51efa0815ab9886ac60f6b7e9e` |
| Staff app 3.11.11 (shell `cs-shell-v157`) | cascade-staff PR 73, `claude/door-codes-app` into `main` | `3b82b15ad4c03c2ee6db36dab6330c520826fdce` |

Bases they were checked on: Stay `main` `48c5b8d039287dd2bcd7ef35f708cb8b7cde3776`, `codex/cascade-waves-0-1-sol` `54027f6f9d68100a0dcfa53a617be38440cc428a`, cascade-staff `main` `d2486d2ad2238cc8381d553f2341b223a4336be2` (3.11.10, `cs-shell-v156`).
All online checks passed on the three heads. If a head is another commit, or a base got new commits, stop.
Live before this: Staff 3.11.10, functions from `54027f6f`, newest ledger row 20270205000000, no door code table.

F = `scripts/release/door-codes` in a worktree of `release/door-codes` (this branch). C1 = `supabase/releases/door_codes_20270206.release.json`, C2 = `supabase/releases/door_codes_cron_20270206.release.json`, both in a worktree of the PR 158 head. Run the `*-on-host.sh` scripts from the PR 158 worktree, as for pricing. `$ref = 'qkgfhsdppslwunarczeq'`. Supabase CLI: the one of the pricing run, with `--project-ref $ref`.

**Not part of this run:** switching `lock_writes` or `auto_send_direct` on; `ttlock-code-proof` (the Dec 26 test); entry-unlock; PRs 70, 155 and cascade-staff 70.

## 1. Before (nothing live changes)
1. Worktrees: `wt-dc-fn` (PR 159 head), `wt-dc-db` (PR 158 head), `wt-dc-app` (PR 73 head), `wt-dc-sol` (`54027f6f`), `wt-dc-rel` (this branch). Check each head by full sha with `git rev-parse HEAD`, and the three PR heads with `gh pr view <n> --json headRefOid`.
2. In `wt-dc-db`: `node scripts/migrations/verify-expand-contract.mjs --release C1` and the same for C2. Both print `"ok":true`. (The online checks do not run it.)
3. Secrets, names only: `supabase secrets list --project-ref $ref`. Write `Set` or `Not set` for TTLOCK_CLIENT_ID, TTLOCK_CLIENT_SECRET, TTLOCK_USERNAME, TTLOCK_PASSWORD, CASCADE_CRON_SHARED_SECRET. Copy no other column. Any `Not set`: stop.
4. `supabase functions list --project-ref $ref`: note the version of notify-staff-inbox and entry-unlock. door-codes must not be listed; if it is, stop.
5. Drift check from `wt-dc-sol`: `node scripts/check-deploy-drift.mjs --only notify-staff-inbox,entry-unlock`: both in sync. Otherwise stop.
6. `node F/door-quotes.mjs > quotes-before.txt` (81 lines).

## 2. Backup, state, snapshot, rehearsal
1. `run-sql-on-host.sh F/door-state.sql > state-before.txt`. It must read: `S setting absent`, `S door tables none`, `S ledger newest 20270205000000 door none`, `S cron door-codes-5m 0`, `S heartbeat door-codes-5m 0`, `S vault cascade_cron_shared_secret Set`, `S stay in the unit now 1`. Anything else: stop. Keep its `W since ...` value: it starts the release window.
2. `run-sql-on-host.sh F/door-snapshot.sql > snap-before.txt` and `run-sql-on-host.sh F/door-schema.sql > schema-before.txt`.
3. Fresh backup and restore proof, as for pricing (`supabase-backup-over-alfred.sh`, `supabase-restore-check-on-alfred.sh`). Stamp C1 and C2 locally with `node scripts/migrations/fill-restore-point.mjs <backup-root> C1 C2` (do not commit the stamp). The `compatibility.evidence` line still reads PLACEHOLDER: expected, this rehearsal is the evidence.
4. Rehearse on that set: `CASCADE_REHEARSAL_PRE_SQL=F/door-rehearsal-pre.sql migration-rehearsal-on-host.sh <set> F/door-rehearsal.release.json F/door_codes_rehearsal.sql`. Needed: 2 migrations applied, 5 forward checks, `door_codes_rehearsal.sql` 19 of 19, leftovers 0. On the restored records it runs one job pass as the function makes it (lock_writes false), proves no lock call, no message, no push, no code for the stay in the unit now, every snapshot line the same, then runs `undo-door-codes-db.sql` word for word and proves the schema fingerprint is back to the one before. (`door-rehearsal.release.json` is for this rehearsal only: never apply it.)

## 3. Functions (release order 1 to 3)
1. From `wt-dc-fn`: deploy notify-staff-inbox with `--use-api --no-verify-jwt --yes`. Note its version.
2. From `wt-dc-fn`: deploy door-codes with `--use-api --no-verify-jwt --yes`. Note its version.
3. `curl.exe -s -o NUL -w "%{http_code}" -X POST https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/door-codes` prints `401`. Anything else: undo.
4. Drift check from `wt-dc-fn`: `--only notify-staff-inbox,door-codes,entry-unlock`: notify-staff-inbox and door-codes in sync with the PR head, entry-unlock unchanged (same version as 1.4).

## 4. Database (release order 4 and 5)
1. `apply-release-on-host.sh C1 --verify-only` (the new checks fail: expected), then `apply-release-on-host.sh C1`. Ledger holds 20270206000000, 4 forward checks pass. The backup must be under an hour old; if not, take a fresh one and stamp again.
2. `apply-release-on-host.sh C2 --verify-only`, then `apply-release-on-host.sh C2`. Ledger holds 20270206000100, 2 forward checks pass (one active `door-codes-5m` job every 5 minutes, its heartbeat row).
3. Do not set the switches by hand: the migration seeds the row only when absent, and 2.1 proved it was absent. Step 6.2 line 1 checks it is exactly `{"enabled": true, "lock_writes": false, "auto_send_direct": false}`.
4. Wait for the first job run (up to 6 minutes): `run-sql-on-host.sh F/door-state.sql` shows `S heartbeat door-codes-5m 1 last ok` later than the W time.

## 5. Merges and Staff app (release order 6)
1. PR 159: `gh pr ready 159`, `gh pr merge 159 --merge --match-head-commit a2b1415c6d98b2bb0b48c4f258decb0d44c4b7a6`. The merged commit's `supabase/functions` must equal the PR head's (`git diff --stat <merge> a2b1415c -- supabase/functions` is empty).
2. PR 158: `gh pr ready 158`, `gh pr merge 158 --merge --match-head-commit 69ccce25087a1b51efa0815ab9886ac60f6b7e9e`.
3. PR 73: `gh pr ready 73`, `gh pr merge 73 --merge --match-head-commit 3b82b15ad4c03c2ee6db36dab6330c520826fdce`. Wait until https://cascadereservations-del.github.io/Cascade-Staff/sw.js reads `cs-shell-v157` and `app.js` reads `3.11.11`.
4. Open the live Staff app with its demo data as owner, admin, cleaner, supplies and finance. No page error. Owner and admin: a stay's day sheet has the Door code section, Door code history opens with the lock card on top, and What's new lists "Door codes (3.11.11)". Finance: no door code. Open nothing with real guest data. (The live card shows "Waiting for the lock test" with no Copy message, Sent switch or Allow check-in now while lock_writes is false; demo data shows every state, so judge that from the online screens check, not from demo.)

## 6. After (prove it)
1. `run-sql-on-host.sh F/door-snapshot.sql > snap-after.txt`. Compare with snap-before.txt: every line the same (N C F B T prices and money, E calendar, P pay, K stay marks, D the door press). One exception: a B, E, P or K line of a booking, stay, report or mark that a guest or a person changed in these minutes (the M lines of 6.2 or the app show it); name it by its short hash. Anything else: undo. Then `node F/door-quotes.mjs > quotes-after.txt`: the same 81 lines.
2. Make a copy of `F/door-after.sql` on the laptop with `__SINCE__` replaced by the W value of state-before.txt (PowerShell: `(Get-Content F\door-after.sql) -replace '__SINCE__', '<W value>' | Set-Content -Encoding ascii $env:TEMP\door-after-run.sql`), then `run-sql-on-host.sh` it. 11 lines, all ok:
   1 switches exact; 2 ledger; 3 cron job and heartbeat; 4 the job ran and answered 200; 5 every run: lock_writes false, 0 add/change/delete, 0 tests (read from the job's own answers in `net._http_response`); 6 no code on the lock or tried there; 7 codes only for direct stays not yet checked in; 8 the stay in the unit now (in 23 Dec, out 26 Dec) has no door_codes row and no door_code_nudges row; 9 no guest message queued or sent since W; 10 no staff push claimed since W except a door lock alert; 11 the only door code alerts are lock alerts.
   A FAIL on 9 or 10 that the M lines show is ordinary activity (for example `guest_wrote`, a guest writing in) and not the door codes: not a stop, say so with the kind and count. A `door_code` push other than battery_low, lock_unreachable or lock_back, or any FAIL on 1 to 8 or 11: undo.
   If `M lock alert claimed battery_low` or `M battery to-do opened 1` shows, the battery really read 30% or under: say so with the `M lock battery` line (one push to owner/admin and one team to-do "Replace the door lock batteries" are then correct). `lock_unreachable` likewise means the lock could not be read for 30 minutes.
3. `run-sql-on-host.sh F/door-state.sql > state-after.txt` and `supabase functions list`: entry-unlock version the same as in 1.4.
4. Drift check from the merged sol commit: `--only notify-staff-inbox,door-codes,entry-unlock`: all in sync.

## UNDO (only when a live check fails; only what is already live, in this order)
1. Staff app: `git revert -m 1` of the PR 73 merge on cascade-staff `main`, with the shell name moved on to `cs-shell-v158` in `sw.js` (CACHE_NAME) and `app.js` (PC_SHELL) so phones fetch it. Wait for Pages.
2. Functions: `supabase functions delete door-codes --project-ref $ref` (it did not exist before). Deploy notify-staff-inbox from `wt-dc-sol` (`54027f6f`) with `--use-api --no-verify-jwt --yes`. Drift check `--only notify-staff-inbox,entry-unlock` from `wt-dc-sol`: in sync.
3. Database: `run-sql-on-host.sh F/undo-door-codes-db.sql`. One transaction: stops the cron job, deletes what the job wrote (codes never on the lock), drops every door code table and function, the settings row and the two ledger rows. It refuses (55000) if a code ever reached the lock: then stop and report; a person deletes that code in the TTLock app first. Rehearsed in 2.4. A battery to-do the job opened stays as an ordinary to-do (tick it by hand).
4. Git: `git revert -m 1` of the PR 158 merge on Stay `main` and of the PR 159 merge on `codex/cascade-waves-0-1-sol`, if merged.
5. `F/door-schema.sql`: the same line as schema-before.txt. `F/door-snapshot.sql` and `F/door-quotes.mjs`: the same as before.

## Finish with a short summary here
Live or stopped; the start and end time of each step; backup set; the rehearsal result; the comparison results; function versions before and after (notify-staff-inbox, door-codes, entry-unlock); the three merge commits; the 11 door-after lines and its M lines; the Set/Not set list; what you did not check. No names, no booking ids, no codes, no figures of his. Record it in the vault as usual.
