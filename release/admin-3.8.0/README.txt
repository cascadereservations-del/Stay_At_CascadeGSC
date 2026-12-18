HANDOFF: Staff 3.8.0 admin revamp, production release
=====================================================

What it runs
  Release-Admin380.ps1 (Windows PowerShell 5.1) ships two reviewed PRs, heads pinned in the script:
    Stay_At_CascadeGSC #97  claude/admin-3.8.0-marks -> main   migration 20270120000000_s140_admin_marks_age.sql,
                                                                 pgTAP suite (64), rollback, release contract. No edge function.
    cascade-staff      #38  claude/staff-3.8.0-admin -> main   Staff 3.8.0 (cs-shell-v131): admin Today and More (KPIs tab kept),
                                                                 Guest in / Check-out by hand, companion ages. It already holds
                                                                 Staff 3.6.0 (#36, door) and 3.7.0 (#37, simpler screens).
  PRECHECKS.sql (read-only, 8 rows, every one must say ok) runs in step 0 and again in step 1. It prints counts only.
  ACL-REPLAY.sql (read-only, the same file as the door release) runs in step 2 so the rehearsal copy carries
  production's grants. Both files belong next to the script.

Run it AFTER the signature release (release/cleaning-alert-sig) and the door release (release/entry-unlock) have finished.
  This release uses ledger version 20270120000000; the signature release uses 20270118000000 and the door release
  20270119000000. Step 0 stops unless both are in the ledger and cascade-staff main is at 3.6.0 or 3.7.0.

PR 38's base must be main
  PR 38 was built on claude/staff-3.7.0-simple-screens (PR 37). Step 0 stops if PR 38 does not target main and says so.
  The fix: change PR 38's base to main on GitHub (the Edit button next to the PR title, then base: main). GitHub does this
  by itself once PR 37 merges and its branch is deleted. If main is still 3.6.0 at GOLIVE, PR 38 brings 3.7.0 live with
  3.8.0, and PR 37 can be closed after.

Exact command (the laptop Claude Code session runs it in its own terminal)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\admin-3.8.0\Release-Admin380.ps1"
  where "..." is the full path of the session's own checkout of the GitHub branch release/admin-3.8.0
  (the folder that holds the release folder; the session puts its own clone path there).
  The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself (3.7.0 asks a confirmation). It deploys nothing:
  the CLI is used only for the login check and the drift check.
  Optional: -AllowNoBrowser  only if the Staff npm test fails because Playwright Chromium is not installed.
            -SiteRepoPath "C:\full\path"  -StaffRepoPath "C:\full\path"  if the clones are not found by themselves.

Order of the steps
  0  Read-only checks: tools, PR heads, bases and CI (#97 must show green CI; cascade-staff has none, so the full Staff
     test run stands in), contract and pins, Supabase login, database state (both earlier releases in the ledger, s140 not
     yet), PRECHECKS, Staff 3.8.0 pins, Staff main at 3.6.0 or 3.7.0 with nothing PR 38 lacks, and the full Staff test run.
  1  PRECHECKS again (read-only).
  2  Encrypted backup, restore proof, rehearsal on a copy (migration, 7 forward checks, pgTAP s140_admin_marks_age 64/64,
     s137_ready_checklist 121/121, s139_prep_list_changed 30/30, s129_staying_companions 26/26,
     s79_staff_home_companions 20/20), with production's grants replayed on the copy first
     (ACL-REPLAY.sql, read-only, counts only).
  3  APPLY, then optional TEST or SKIP.
  4  MERGE (#97).
  5  GOLIVE (Staff app).
  6  Full drift check of every live function (reported only; this release changes none), summary and rollback for each
     part, saved as SUMMARY-and-ROLLBACK.txt.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: applies the migration in one transaction with its ledger row and 7 forward checks
              (the staff_stay_marks kind check also takes checked_in and checked_out, two new functions
              staff_stay_checked_v1 and set_companion_age_v1 for signed-in staff, owner and admin only inside, the column
              guest_companions.age_group, the s140_release_objects marker, and the bodies of staff_stay_marks_v1 and
              staff_guest_companions_v1 replaced between md5 guards; no existing row changes), then pushes the record
              commit "Record: admin 3.8.0 marks release applied ..." to #97. #97 is NOT merged here.
  2. TEST or SKIP  (asked only if pgTAP is installed in production)
              TEST runs the 64-assertion suite in production inside one transaction that rolls back. It uses invented
              houses and accounts. SKIP, or any other answer, skips it (it passed on the copy).
  3. MERGE    GitHub: merges #97 into main. It changes no live site and nothing in production.
  4. GOLIVE   GitHub: merges cascade-staff #38 into main. GitHub Pages serves Staff 3.8.0 / cs-shell-v131.
  Any other answer at APPLY, MERGE or GOLIVE stops the script with nothing changed at that step.

Phone checks for Lloyd after the run
  1. Staff app footer reads v3.8.0 (close and reopen the app if it still shows the old version).
  2. Admin Today and More show the new layout, and the KPIs tab is still there.
  3. On a unit card, set Guest in or Check-out by hand, then Undo: the mark comes and goes.
  4. On a guest card, set a companion to adult or child: it stays after a reload.
  5. A staff or laundry account sees the simpler screens of 3.7.0, and anyone given a door key still sees the Front door button.

Why this order, and the rollback order
  The Staff app calls the two new functions, so the database goes first. Staff 3.7.0 and 3.6.0 keep working after the
  apply (they never call the new functions and ignore the new key and column). A rollback goes the other way:
  1. Staff app first: revert the #38 merge commit on cascade-staff main (git revert -m 1 with the merge commit id; the summary
     prints the exact commands), then bump the cache name to cs-shell-v132 (CACHE_NAME in sw.js and PC_SHELL in app.js,
     and the test pins that name the shell), run npm test, commit and push to main, so phones drop 3.8.0.
     Main is then the version it was before (3.6.0 or 3.7.0) with a fresh cache.
  2. Then the database: run supabase/rollbacks/20270120_s140_admin_marks_age.sql with run-sql-on-host.sh (the file has
     its own begin/commit). It drops the two new functions and guest_companions.age_group (saved ages are lost; the
     companion history keeps them), deletes the Guest in / Check-out marks, and puts the s137 kind check and both old
     bodies back (md5 checked). It refuses if the marker is missing or a body changed since. Delete the ledger row
     20270120000000 only if the migration is to be applied again later.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not.
  Re-running is safe: an applied migration (ledger row), a pushed record commit and merged PRs are detected and skipped.
  If a PR head moves after review, it stops before merging.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners.
