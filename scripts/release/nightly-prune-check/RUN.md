# Nightly clean-up fix: upload its file and read what is live

Nothing here changes anything live: one new branch on GitHub and three read-only looks. No backup, no merge, no deploy. About 3 minutes.
Why: `20270209000000 nightly_prune_fix` is live since 25 Dec 01:36, but its three commits exist only in the laptop's `stay-site`. Until its file is in main, every
release with a database change stops, the one of 26 Dec included.
Stop at the first failure and say what you saw. Keep outputs on the laptop (`rb-logs/nightly-prune-check`). Never print a secret.

Run in Git Bash from `/d/Claude/Projects/Cascade`, after `export GH_TOKEN="$(gh auth token --user cascadereservations-del)"`:

1. A fresh worktree of this branch: `git -C stay-site fetch origin` and `git -C stay-site worktree add --detach ../wt-np origin/release/nightly-prune-check`.
2. What would be uploaded: `git -C stay-site log --oneline origin/main..9e9459be` and `git -C stay-site diff --stat origin/main...9e9459be`.
   Go on only when every file named belongs to the fix (its migration, release file, rollback, test). Anything else, or a secret in it: stop and list the names.
3. Upload it: `git -C stay-site push origin 9e9459be:refs/heads/claude/nightly-prune-fix`. A new branch only; never force, never to main.
4. In `wt-np`: `bash scripts/migrations/run-sql-on-host.sh scripts/release/nightly-prune-check/nightly-live.sql`. It must read
   - `S ledger 20270209000000 nightly_prune_fix`
   - `S jobs 1, active 1, schedule 0 17 * * *`
   - `S called_at true, created_at left false, telegram line true`
5. In `wt-np`, the live list against main's files:
   `bash scripts/migrations/run-sql-on-host.sh scripts/release/ledger.sql > ../rb-logs/nightly-prune-check/ledger.txt` and
   `node scripts/release/live-checks.mjs ledger supabase/migrations scripts/release/nightly-prune-check/plan.json . < ../rb-logs/nightly-prune-check/ledger.txt`.
   Expected: one line, `NOT OK  20270209000000 nightly_prune_fix: live, but its file is not here`. Any other line is news: copy it into the answer, do not fix it.
6. In `wt-np`: `bash scripts/migrations/run-sql-on-host.sh scripts/release/structure.sql > ../rb-logs/nightly-prune-check/structure.txt`, then say its number of lines and
   that it ended with `sql run finished`. This is the first run of that listing on the real host.
7. Remove the worktree: `git -C stay-site worktree remove ../wt-np`.

Answer with: the files of step 2, the pushed commit, the three lines of step 4, every line of step 5, the line count of step 6.
