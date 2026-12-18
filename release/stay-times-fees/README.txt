HANDOFF: stay times and fees, production release
================================================

What it runs
  Release-StayTimesFees.ps1 (Windows PowerShell 5.1) ships three reviewed PRs, heads pinned in the script:
    Stay_At_CascadeGSC #91  claude/stay-times-fees     -> main                         migration 20270117000000_stay_times_fees.sql + booking site
    Stay_At_CascadeGSC #92  claude/stay-times-fees-sol -> codex/cascade-waves-0-1-sol   the six edge functions (live source branch)
    cascade-staff      #35  claude/staff-3.5.3         -> main                         Staff 3.5.3 (cs-shell-v129)
  PRECHECKS.sql (read-only, 13 rows, every one must say ok) runs in step 0 and again in step 1.
  ACL-REPLAY.sql (read-only) runs in step 2: it reads production's grants so the rehearsal copy carries them (see step 2).
  Both files belong next to the script.

Exact command (the laptop Claude Code session runs it in its own terminal)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\stay-times-fees\Release-StayTimesFees.ps1"
  where "..." is the full path of the session's own checkout of the GitHub branch release/stay-times-fees
  (the folder that holds the release folder; the session puts its own clone path there).
  Optional: -AllowNoBrowser  only if the Staff npm test fails because Playwright Chromium is not installed.
            -SiteRepoPath "C:\full\path"  -StaffRepoPath "C:\full\path"  if the clones are not found by themselves.

Order of the steps
  0  Read-only checks: tools, PR heads and CI, contract and pins, Supabase login, the six live functions
     (version before, verify_jwt off), database state, PRECHECKS, Staff pins and full Staff test run.
  1  PRECHECKS again (read-only).
  2  Encrypted backup, restore proof, rehearsal on a copy (migration, 8 forward checks, six pgTAP suites).
     The backup is taken without grants (--no-acl), so before the rehearsal the script reads production's real grants
     (ACL-REPLAY.sql, read-only: schema public, every function, table, view, sequence and column grant for PUBLIC, anon,
     authenticated and service_role, plus the default privileges of the login that applies migrations). It checks every
     statement is a plain grant to those roles, writes them after s136_pre_grants.sql into rehearsal-pre.sql in the run
     folder, and the rehearsal runs that file on the copy before the migration. It prints only the counts. The six suites
     and their plans (87, 167, 95, 38, 43, 61) are unchanged.
  3  APPLY, then optional TEST or SKIP.
  4  DEPLOY, then MERGE.
  5  GOLIVE (booking site), then GOLIVE (Staff app).
  6  Full drift check (reported only), summary and rollback for each part, saved as SUMMARY-and-ROLLBACK.txt.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: applies the migration in one transaction with its ledger row and forward checks,
              then pushes the record commit "Record: stay times and fees release applied ..." to #91 (no co-author line).
              #91 is NOT merged.
  2. TEST or SKIP  (asked only if pgTAP is installed in production)
              TEST runs the 87-assertion pgTAP suite in production inside one transaction that rolls back.
              SKIP, or any other answer here, skips it and goes on (it already passed on the rehearsal copy).
  3. DEPLOY   The six live edge functions, from #92, in this order: daily-digest, missed-cleaning-alert,
              turnover-verifier, airbnb-email-sync, rate-card, submit-booking. Each is drift-checked after its deploy.
  4. MERGE    GitHub: merges #92 into codex/cascade-waves-0-1-sol, then checks the six against the merged sol head.
  5. GOLIVE   GitHub: merges #91 into main. GitHub Pages publishes the booking site with the Arrive / Leave picks.
  6. GOLIVE   GitHub: merges cascade-staff #35 into main. GitHub Pages serves Staff 3.5.3 / cs-shell-v129.
  For APPLY, DEPLOY, MERGE and GOLIVE, any other answer stops the script with nothing changed at that step.

Why this order
  The database goes first: the new submit-booking always writes the new columns. The new functions still serve the old
  site. The old submit-booking would silently drop a guest's pick, so the booking site goes live only after the functions.
  For the same reason, a rollback undoes the booking site FIRST, then Staff, then the functions, then the database.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not.
  Re-running is safe: an applied migration (ledger row), a pushed record commit, functions already in sync with #92
  and merged PRs are detected and skipped. If #91 or #35 moves after review, it stops before merging.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners.
