HANDOFF: Staff 3.8.2 staff and laundry screen fixes, production release
=======================================================================

What it runs
  Release-Staff382.ps1 (Windows PowerShell 5.1) ships two reviewed PRs, heads pinned in the script:
    Stay_At_CascadeGSC #100 claude/staff-names-v1 -> main            migration 20270122000000_staff_names.sql,
                                                                      pgTAP suite (18), rollback, release contract. No edge function.
    cascade-staff      #40  claude/staff-3.8.1-staff-polish -> main  Staff 3.8.2 (cs-shell-v134): the cleaner and laundry
                                                                      screens fixed to match the approved mockup, and the
                                                                      registered names in place of the role words.
  PRECHECKS.sql (read-only, 6 rows, every one must say ok) runs in step 0 and again in step 1. It prints counts only.
  Row 6 is information: how many active cleaner and laundry accounts have a display name (the names the screens show).
  ACL-REPLAY.sql (read-only, the same file as the earlier releases) runs in step 2 so the rehearsal copy carries
  production's grants. Both files belong next to the script.

Run it AFTER the door release (default door keys, ledger 20270121000000) has finished.
  This release uses ledger version 20270122000000. Step 0 stops unless 20270120000000 (Staff 3.8.0) and 20270121000000
  (door) are in the ledger and cascade-staff main is at 3.8.1 / cs-shell-v132 (the door release, Staff PR 41) with nothing PR 40 lacks.
  If the door release changed the Staff app (main not 3.8.1, or the door PR changed after it was merged into #40), step 0 stops with nothing changed: the Staff screens
  thread then updates PR 40 with main and re-pins this script.
  Staff 3.8.3 (admin More grouping, its own release branch) goes AFTER this one: it expects main at 3.8.2 / cs-shell-v134.

Exact command (the laptop Claude Code session runs it in its own terminal)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\staff-3.8.2\Release-Staff382.ps1"
  where "..." is the full path of the session's own checkout of the GitHub branch release/staff-3.8.2
  (the folder that holds the release folder; the session puts its own clone path there).
  The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself. It deploys nothing:
  the CLI is used only for the login check and the drift check.
  Optional: -AllowNoBrowser  only if the Staff npm test fails because Playwright Chromium is not installed.
            -SiteRepoPath "C:\full\path"  -StaffRepoPath "C:\full\path"  if the clones are not found by themselves.

Order of the steps
  0  Read-only checks: tools, PR heads, bases and CI (#100 must show green CI; cascade-staff has none, so the full Staff
     test run stands in), contract and pins, Supabase login, database state (Staff 3.8.0 and door in the ledger,
     staff_names not yet), PRECHECKS, Staff 3.8.2 pins, Staff main at 3.8.1 with nothing PR 40 lacks, and the full Staff test run.
  1  PRECHECKS again (read-only).
  2  Encrypted backup, restore proof, rehearsal on a copy (migration, 3 forward checks, pgTAP staff_names 18/18), with
     production's grants replayed on the copy first (ACL-REPLAY.sql, read-only, counts only).
  3  APPLY, then optional TEST or SKIP.
  4  MERGE (#100).
  5  GOLIVE (Staff app).
  6  Full drift check of every live function (reported only; this release changes none), summary and rollback for each
     part, saved as SUMMARY-and-ROLLBACK.txt.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: applies the migration in one transaction with its ledger row and 3 forward checks.
              It adds one function, staff_names_v1(uuid), for signed-in staff with read_operations (owner, admin, cleaner,
              laundry). It returns only the role and display name of the house's owner, admin, cleaner and laundry
              accounts (no id, e-mail or phone). Nothing is replaced and no row is written. Then it pushes the record
              commit "Record: staff names release applied ..." to #100. #100 is NOT merged here.
  2. TEST or SKIP  (asked only if pgTAP is installed in production)
              TEST runs the 18-assertion suite in production inside one transaction that rolls back. It uses invented
              houses and accounts. SKIP, or any other answer, skips it (it passed on the copy).
  3. MERGE    GitHub: merges #100 into main. It changes no live site and nothing in production.
  4. GOLIVE   GitHub: merges cascade-staff #40 into main. GitHub Pages serves Staff 3.8.2 / cs-shell-v134.
  Any other answer at APPLY, MERGE or GOLIVE stops the script with nothing changed at that step.

Phone checks for Lloyd after the run
  1. Staff app footer reads v3.8.2 (close and reopen the app if it still shows the old version).
  2. Honey (cleaner) Today: the supplies line names the laundry account by its registered name,
     e.g. "Tell Mama Saning (laundry) what's short". If it still says "laundry", that account has no display name yet:
     set it on the admin Staff page (Display name) and reload.
  3. Honey Today: the rabbit sits in the middle of its track; the unit status bar is under the guest card;
     Get ready is closed until tapped.
  4. Your pay leads with the amount still to ask for, with the month's total earned in small text under it,
     closed until tapped.
  5. Mama Saning (laundry) Today: the ready card names the cleaner by her registered name.

Why this order, and the rollback order
  The database goes first so 3.8.2 finds staff_names_v1 the moment it goes live. Either part can be undone alone:
  Staff 3.8.2 falls back to task_assignees_v1 when staff_names_v1 is missing (the cleaner and laundry then see role
  words again), and 3.8.1 never calls the new function.
  1. Staff app: revert the #40 merge commit on cascade-staff main (git revert -m 1 with the merge commit id; the summary
     prints the exact commands), then bump the cache name to cs-shell-v135 (or the next unused number if Staff 3.8.3
     already used it): CACHE_NAME in sw.js and PC_SHELL in app.js, and the test pins that name the shell; run npm test,
     commit and push to main, so phones drop 3.8.2.
  2. Database: run supabase/rollbacks/20270122_staff_names.sql with run-sql-on-host.sh (the file has its own
     begin/commit). It drops staff_names_v1 only, and refuses if the release is not applied or the body changed.
     Delete the ledger row 20270122000000 only if the migration is to be applied again later.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not.
  Re-running is safe: an applied migration (ledger row), a pushed record commit and merged PRs are detected and skipped.
  If a PR head moves after review, it stops before merging.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners.
