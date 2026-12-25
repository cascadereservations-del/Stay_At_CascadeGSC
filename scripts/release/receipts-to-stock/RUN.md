# Receipts to stock: Staff 3.11.16 (shell cs-shell-v162), one database change, one function

**First half (sections 1 and 2) changes nothing live. The second half (from section 3) runs ONLY when the whole first half has passed. The owner's yes: Dec 25 2026 15:48, "yes put it live once yeady", for this release as shown to him (database, ocr-receipt, Staff 3.11.16). If anything fails, or what would go live differs from the commits below, stop: that yes does not cover it.** Keep every output on the laptop (`rb-logs/receipts-to-stock`): the repositories are public. Never print a secret, a name, an amount or an order number.
Stop at the first failure and say what you saw, what changed and what did not. Write down start and end of each step.

| What | Where | Commit |
|---|---|---|
| Database, migration `20270206000550`, contract C | Stay PR 175 into `main` | `dfbf3534189c2f3b74d6d806e9a42fe1da0e2552` |
| Function ocr-receipt | Stay PR 176 into `codex/cascade-waves-0-1-sol` | `ce25ba2e6278ffc3ef83a60ede8bceabb224f80b` |
| Staff 3.11.16 | cascade-staff PR 78 into `main` | `6de13fd9b7393c311940ffc8159add581d001ab8` |

Live now: Stay `main` `2f3da9155faa42bd47dd9590bb19bd2f9cee9635`, `codex/cascade-waves-0-1-sol` `06ad1dccd825d8ef8912ff3a13f1c10104136826`, cascade-staff `main` `c6dcbe041821c60b933766bf9590f7f6f55a1b96` (3.11.15, v161).
F = `scripts/release/receipts-to-stock` in a worktree of `release/receipts-to-stock`. C = `supabase/releases/receipt_stock_memory_20270206.release.json` in the PR 175 worktree.
"run X" = `bash scripts/migrations/run-sql-on-host.sh X` from the PR 175 worktree. `$ref = 'qkgfhsdppslwunarczeq'`.

## 1. Early checks (nothing live changes)
1. Worktrees, detached at the commits above: `wt-rs-db` (175), `wt-rs-fn` (176), `wt-rs-sol` (`abfb5e504dd3747c6c5cdfa92e64f070674a48d8`: the live functions branch plus one line in the checker's own list, which had missed that admin-ask-cassy and report-problem were released with sign-in required; no function differs from `06ad1dcc`), `wt-rs-rel` (this branch). Remove only older `wt-rs-` paths first.
2. From `wt-rs-rel`: `SOL_DIR=<wt-rs-sol> DB_DIR=<wt-rs-db> bash scripts/release/early-checks.sh F/plan.json` ends with `EARLY CHECKS OK`.
3. run `F/rs-state.sql > state-before.txt`: exactly what its header lists (one later migration, `20270209000000` nightly_prune_fix, is expected; any other is a stop). The two `L` lines are for the report only.
4. run `F/rs-schema.sql > schema-before.txt`, run `F/rs-snapshot.sql > snap-before.txt`.

## 2. Backup and practice run (nothing live changes)
1. Fresh backup and restore proof: `scripts/recovery/p5/supabase-backup-over-alfred.sh`, `scripts/recovery/p5/supabase-restore-check-on-alfred.sh`. Stamp C locally with `node scripts/migrations/fill-restore-point.mjs <backup-root> C` (never commit the stamp).
2. From `wt-rs-db`: `CASCADE_REHEARSAL_PRE_SQL=F/rs-rehearsal-pre.sql scripts/recovery/p6/migration-rehearsal-on-host.sh <set> C F/rs_rehearsal.sql supabase/tests/database/receipt_stock_memory.sql`.
   Needed: `migrations applied: 1, failed: 0`, `forward verification: 11 passed, 0 failed`, `ok rs_rehearsal.sql (17/17)`, `ok receipt_stock_memory.sql (49/49)`, cleanup leftovers 0.
   It proves on a copy of the real records: no row moves; the undo puts every function back; applying again gives the same; a real item goes through the new path and back.

**CHECKPOINT.** Write the result and the two `L` lines in the chat. Go on to section 3 only when every line above passed exactly; otherwise STOP. Changed so far: nothing live. The first half stays good for 24 hours while every commit, `rs-schema.sql` and live function stay the same.

## 3. Live half (his yes of 15:48, only after a full pass)
0. Read fresh: `gh` is signed in to the account that can merge, alfred answers within 1 minute, the three pull request heads and three live branch heads are the commits above.
1. Backup older than 60 minutes: a fresh one with its restore proof, stamp C again. Then section 1 steps 2 and 3 again; `rs-schema.sql` must equal schema-before.txt. New `snap-before.txt`.
2. Database: `apply-release-on-host.sh C`: `forward verification: 11 passed, 0 failed`. run `F/rs-state.sql`: 550 present, new functions 3, new columns 5.
3. Function, from `wt-rs-fn`: `supabase functions deploy ocr-receipt --project-ref $ref --use-api --yes`. NOT with `--no-verify-jwt`: this function keeps its sign-in check (config.toml verify_jwt true).
   `curl.exe -s -o NUL -w "%{http_code}" -X POST https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/ocr-receipt` prints 401. Drift check `node scripts/check-deploy-drift.mjs --only ocr-receipt` from `wt-rs-fn`: in sync.
4. Merges, each `gh pr ready <n>` then `gh pr merge <n> --merge --match-head-commit <commit>`: 175, 176, 78.
5. `bash scripts/release/wait-for-app.sh 3.11.16 cs-shell-v162`.

## 4. After
1. run `F/rs-after.sql`: 6 lines ok. run `F/rs-snapshot.sql`: the same six lines as before, or say which line a person changed.
2. Open the live app with its demo data as owner, admin, cleaner, supplies, finance: no page error. Report supply with `&rcpt=auto`, `&rcpt=again`, `&rcpt=nodate` and any small picture shows the three approved pages.
3. Tap nothing on real data. The first real receipt is the owner's.

## UNDO (only what is live, in this order)
1. Staff: `git revert -m 1` of the PR 78 merge, shell name on to `cs-shell-v163` in sw.js and app.js (never back), push, wait-for-app 3.11.15 cs-shell-v163.
2. Function: deploy ocr-receipt from `wt-rs-sol` (same command as 3.3).
3. Database: run `F/undo-rs-db.sql`; `rs-schema.sql` equals schema-before.txt.
4. Git: revert the merges of 176 and 175.
