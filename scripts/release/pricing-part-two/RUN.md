# New Pricing live (database, functions, booking site, Staff 3.11.10): one run

This is run 2. Run 1 stopped at the first check and changed nothing live. Run it once, in this order. Stop at the first failure and say what you saw. If something is already live when a check fails, undo first (UNDO below), then explain.
Keep every output on the laptop (`rb-logs/pricing-part-two`): the repositories are public. Write down the start and end time of each step.

| What | Where | Commit |
|---|---|---|
| Database and booking site | Stay PR 156, `claude/pricing-part-two` into `main` | `6fa031b5330ecd2ddb7ae55cb4d041104136be67` |
| Functions | Stay PR 157, `claude/pricing-part-two-fn` into `codex/cascade-waves-0-1-sol` | `592ae35f5173291710e3a97f4fa27a0c43cf2f22` |
| Staff app 3.11.10 | cascade-staff PR 71, `claude/pricing-part-two-app` into `main` | `be01ebe523cc38d840def52a9a9aa7610e32f0b9` |

All online checks passed on these three commits. If a head is another commit, or its base got new commits, stop.
Live before this: Staff 3.11.9 (`37a8fc72`), functions base `cb4daa53`, newest ledger row 20270203000000.

**Not part of this run:** `load-advisor-data.sql` and any earnings figures, "Test Promo S55", the door (`entry-unlock` and PRs 158, 159 and cascade-staff 73), PRs 155 and 70 (their content is already inside 156 and 71; leave them open).

Files of this folder are named F/... below. C = `supabase/releases/pricing_part_two_20270205.release.json` in a worktree of the PR 156 head.

## 1. Before (nothing live changes)
1. Worktrees of the three heads (the `wt-pp-*` ones of the first try hold the old database commit: remove `wt-pp-db` and make it again). `verify-expand-contract.mjs --release C` prints ok. The first try at 17:07 stopped here on a DELETE in the second migration. It is gone: a discount no longer earned is closed, never deleted. The checker passes on this commit.
2. Fresh backup, restore proof, stamp C locally with `fill-restore-point.mjs` (do not commit the stamp).
3. Rehearse on that set: `migration-rehearsal-on-host.sh <set> C F/pricing_rehearsal.sql`. Needed: 2 migrations applied, 10 forward checks, `pricing_rehearsal.sql` 18 of 18, leftovers 0. That file compares 400 nights and every booking with and without the change on the restored records, runs the undo, and applies it again. The older suites are not run on the copy: five of them fail there with or without any change (you proved that at 13:33), and the online database check ran them all on this commit.
4. Drift check from a worktree of `cb4daa53`: `check-deploy-drift.mjs --only` the 11 functions of step 3 below. Differences are fine only in `_shared/cascade-core/facts.ts`, `_shared/cascade-core/pricing.ts`, `messenger-concierge/booking.ts` and `messenger-concierge/persona.ts` (this morning's Cassy wording went to four functions only). Any other file that differs: stop. The old notes on `report-problem` and `admin-ask-cassy` don't count.
5. `node F/pricing-quotes.mjs > quotes-before.txt` (81 lines).

## 2. Database
1. `run-sql-on-host.sh F/pricing-snapshot.sql > snap-before.txt`. The F line must read `deposit 800 early 100 late 200` (what the site and Cassy say today); otherwise stop.
2. `apply-release-on-host.sh C --verify-only`: none of the new checks passes yet, and an error that a new function is missing is expected. Then the apply. The backup must be under an hour old.
3. Ledger holds 20270204000000 and 20270205000000, and 10 forward checks pass.
4. `run-sql-on-host.sh F/pricing-snapshot.sql > snap-after.txt` right away. Compare the N, C, F, B and T lines: all the same. One exception: a B or T line of a booking that a guest or a person changed in those minutes (its `updated_at` or `created_at` shows it); name it by its short hash. Anything else: undo.
5. `run-sql-on-host.sh F/pricing-after.sql`: 9 lines, all ok. The M lines are counts of messages in the last hour, for the report.

## 3. Functions
1. PR 157: ready for review, merge with `--match-head-commit`. Worktree of the merged commit; its `supabase/functions` must equal the PR head's.
2. Deploy these 11 from it, one by one, with `--use-api --yes`: `rate-card submit-booking messenger-concierge telegram-cassy telegram-expense guest-access guest-messages upload-booking-receipt notify-staff-inbox` with `--no-verify-jwt`; `guest-reply-draft staff-reply-context` without that flag (they check the sign-in). Note each version before and after.
3. The drift check for the 11 from the new worktree: in sync, and each keeps its verify_jwt.
4. Wait 2 minutes, `node F/pricing-quotes.mjs > quotes-after.txt`: the same 81 lines as before. Anything else: undo.

## 4. Booking site and Staff app
1. PR 156: ready for review, merge with `--match-head-commit`. Wait for Pages. Open the live booking site, pick a free two-night stay and read the total: it is the total of `pricing-quotes.mjs` for those dates, the refundable deposit reads 800, and no promotion is named. Submit nothing.
2. PR 71: ready for review, merge with `--match-head-commit`. Wait until the live `sw.js` reads `cs-shell-v156` and `app.js` reads 3.11.10.
3. Open the live Staff app with its demo data as owner, admin, cleaner, supplies and finance. No page error; owner and admin open Pricing (Calendar, Rates and fees, Advisor); the others don't see it.
4. `run-sql-on-host.sh F/pricing-after.sql` and `F/pricing-snapshot.sql` once more: 9 ok, and the prices still the same.

## UNDO (only when a live check fails; only what is already live, in this order)
1. Staff app: `git revert -m 1` of the PR 71 merge on cascade-staff `main`, with the shell name moved on to `cs-shell-v157` so phones fetch it. Booking site: `git revert -m 1` of the PR 156 merge on Stay `main`.
2. Functions: deploy the same 11 from `cb4daa53` with the same flags, then `git revert -m 1` of the PR 157 merge.
3. Database: `run-sql-on-host.sh F/undo-pricing-db.sql`. One transaction; it also removes the two ledger rows. Rehearsed in step 1.3.
4. `F/pricing-snapshot.sql` and `F/pricing-quotes.mjs` again: the same as before.

## Finish with a short summary here
Live or stopped; the time each step took; backup set; the comparison results; function versions; the three merge commits; the M lines; what you did not check. No names, no booking ids, no figures of his. Record it in the vault as usual.
