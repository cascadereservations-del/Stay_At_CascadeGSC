HANDOFF: Staff 3.10.1, the missing cleaning report notice, production release
=============================================================================

Why
  Owner, Dec 23 2026: "Staff should be notified on the app and gently nudge to send the reports". A check-out with no cleaning report gets a calm
  card on the cleaner's Today ("2 cleaning reports are not sent yet", one row per check-out, each with Send the report, which opens the checklist
  on that stay), a "Cleaning report not in" row on the owner and admin Needs you (first 3 days), and a gentle push to every active cleaner from the
  hourly release-expired-holds run (4:00 pm on the check-out day, 8:00 am the next day, 8 am to 8 pm Manila only). All of it clears by itself
  once the report is saved.

When
  Only after Staff 3.10.0 (release/r6b-3.10.0) is live. Step 0 stops, with nothing changed, unless: Stay_At_CascadeGSC #130 is merged and on main,
  #131 is merged and on codex/cascade-waves-0-1-sol, Cascade-Staff #55 is merged and main contains e87fdb0b, the live app serves 3.10.0 /
  cs-shell-v145 or later, the ledger has 20270129000400, and report-problem is deployed.

What it runs
  Release-3.10.1.ps1 (Windows PowerShell 5.1) ships three reviewed PRs, heads pinned in the script (step 0 stops if a head moved).
  Database, Stay_At_CascadeGSC #149 claude/missing-report-nudge-db b500cce9 -> main (release contract missing_report_nudge_20270201, the file
  missing_report_nudge_20270201.release.json next to the script; the migration in ONE transaction with its ledger row):
    20270201000000_missing_report_nudge.sql, new objects only: s_missing_reports_v1(timestamptz) (no client grant), staff_reports_missing_v1()
    (authenticated only), the table staff_missing_report_nudges (RLS on, no policy, service_role only), staff_missing_report_nudges_due_v1,
    staff_missing_report_nudge_claim_v1 / _release_v1 / _sent_v1 (service_role only). Files (step 0 checks the PR changes only these two):
    supabase/migrations/20270201000000_missing_report_nudge.sql, supabase/rollbacks/20270201_missing_report_nudge.sql.
  Edge function, Stay_At_CascadeGSC #150 claude/missing-report-nudge-fn 8dc17361 -> codex/cascade-waves-0-1-sol: release-expired-holds v5 (the
    existing function; verify_jwt stays off, it is mode "signed" in docs/architecture/edge-auth-manifest.json: x-cascade-cron-secret, which the
    pg_cron job reads from Vault). No new secret (CASCADE_CRON_SHARED_SECRET and the three VAPID names are checked by name).
  App, Cascade-Staff #60 claude/missing-report-nudge 7170b7ab: Staff 3.10.1, service worker cs-shell-v146. It is based on #55's branch; GOLIVE
    retargets it to main (only once #55 is merged) and merges it.
  Next to the script (all needed): PRECHECKS.sql (read-only, 8 rows: 6 stops, 2 information rows), missing_report_nudge_rehearsal.sql (pgTAP,
  6 tests, run on the rehearsal copy only), render-gate.mjs (Playwright), the release contract (one migration with its sha256, 6 forward checks).
  Supabase project ref qkgfhsdppslwunarczeq. The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself.

Exact command (the laptop Claude Code session runs it in its own terminal, from its own clone of branch release/missing-report-3.10.1)
  powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\missing-report-3.10.1\Release-3.10.1.ps1"
  where <checkout> is the full path of the session's own https checkout of the branch (step 0 stops on an ssh remote: the GitHub account pin
  works through gh's https credential).
  Optional: -SiteRepoPath "C:\full\path"  -StaffRepoPath "C:\full\path"  -AllowNoBrowser (ONLY if this laptop cannot have Playwright and a
            Chromium/Edge: the browser tests may then fail only for that reason and the render gate is skipped, said in the summary).

Order of the steps: 0 (read-only), then APPLY, DEPLOY, GOLIVE
  0  Read-only: tools, the GitHub account pin (cascadereservations-del, GH_TOKEN for this process only, never printed), Alfred over ssh, the
     3.10.0 gate above, every PR head, base, files, merge state and CI (all green), #149 merged LOCALLY onto main and #150 onto the sol branch,
     each in a private worktree (nothing pushed; a conflict stops here; this also covers main or sol having moved), the contract (sha256 of the
     migration, 6 forward checks, the rollback file), the database state (the Vault cron secret and the one signed hourly job are there),
     PRECHECKS.sql, #60 merged LOCALLY onto Cascade-Staff main (only its own files change), the FULL Staff test run there (npm test with the
     Playwright browser tests; 0 failures expected), the RENDER GATE, release-expired-holds (verify_jwt off, drift: live = the sol branch before
     #150, or already this release), the secret names. Step 0 ends with the steps still to do and the line  CONFIRM-ORDER: <words>.
  1  APPLY: PRECHECKS again, encrypted backup, restore proof, rehearsal on a copy of production (the migration, its 6 forward checks and
     missing_report_nudge_rehearsal.sql 6/6: the two reads run, their rows are sane, the push ledger starts empty, the app read refuses a caller
     with no sign-in), restore point stamped into the contract, verify-only pre-state, then the production apply, the forward checks, the
     check-outs still without a report and the pushes due now (read-only, dates and counts only), the stamped contract pushed to
     release/missing-report-3.10.1 as the record, then #149 merged into main.
  2  DEPLOY: release-expired-holds from the local merge of #150 (--no-verify-jwt, as it is live), drift-checked, then ONE signed dry run sent
     the way the hourly job calls it (net.http_post from the database, the job's own Authorization, x-cascade-cron-secret read from Vault inside
     the SQL, ?dry=1: no hold released, no Telegram, no push; only the job heartbeat). It must answer 200 {"ok":true,"dry":true}; otherwise the
     script puts the build from before #150 back and stops (#150 not merged). Then #150 merged into the sol branch and the function checked again
     against the merged sol head.
  3  GOLIVE: #60 retargeted to main if needed, marked ready and merged; waits up to 15 minutes for GitHub Pages to serve 3.10.1 / cs-shell-v146.
  Then the read-only checks after GOLIVE, the summary, the phone checks and the rollback, saved as SUMMARY-and-ROLLBACK.txt in the run folder
  (%TEMP%\cascade-release-3.10.1\<time>).

RENDER GATE (step 0)
  cleaner, admin and owner at 390x844 in ?demo. The pages are served at the live app's own address from the worktree files (every other request is
  aborted, nothing leaves the laptop), so Send the report is built exactly as live. demo.js answers staff_reports_missing_v1 with an empty list,
  so the gate answers that call with two made-up rows (Manila dates): check-out today-2 (check-in today-4) and check-out today (check-in today-2).
  PNGs in <run folder>\render-gate with RENDER-GATE.txt; the folder opens in Explorer.
    cleaner-home.png             the card "2 cleaning reports are not sent yet" with two "Send the report" buttons
    cleaner-send-the-report.png  after tapping the first one: it must go to #door/checklist/<today-2> (the demo then says the checklist opens in
                                 the live app and goes back to Today), or to the checklist address with ?stay=<today-2>. Nothing is submitted.
    admin-home.png, owner-home.png  Needs you open, with "Cleaning report not in - <d> check-out" for both dates (or in its See all list,
                                 saved as <role>-needs-you-all.png)
  Any of those missing stops the release (exit 3, nothing changed).

Confirm words, in order, and what each one changes
  1. APPLY    Production database (new objects only, one transaction with the ledger row 20270201000000), then GitHub: the record on
              release/missing-report-3.10.1, then #149 merged into main (the booking site Pages workflow runs; no page changes).
  2. DEPLOY   Production: release-expired-holds v5 and one signed dry run, then GitHub: #150 merged into codex/cascade-waves-0-1-sol.
  3. GOLIVE   GitHub: Cascade-Staff #60 retargeted to main and merged; GitHub Pages then serves Staff 3.10.1.
  A FINISHED step is skipped and its word is not asked again; the words still to do are asked in this order. LAPTOP SESSION: pass the owner's
  words in exactly the CONFIRM-ORDER order; type a word only after the owner typed it in your chat.

Phone checks after GOLIVE
  1. Every role: the footer reads v3.10.1.
  2. Cleaner phone, Today: the card for each check-out of the last 7 days with no report (today's from 4:00 pm); Send the report opens the
     checklist on that stay. Nothing shows when every report is in.
  3. Admin (and owner) Needs you: "Cleaning report not in - <day> check-out" for each such check-out of the last 3 days.
  4. After a report is sent, its rows are gone at the next load.
  5. Cleaner phone with alerts on: one gentle push at 4:00 pm on a check-out day with no report, one at 8:00 am the next day, never at night.

Rollback (each part on its own; to undo everything go in this order; the summary prints every line with the exact commits and paths)
  1. Staff app: in a worktree of Cascade-Staff main, git revert -m 1 <#60 merge>, npm test, push to main (back to 3.10.0 / cs-shell-v145).
  2. Function: redeploy release-expired-holds from the sol commit before #150's merge (the run's site-sol-before worktree), --no-verify-jwt.
  3. Sol branch: git revert -m 1 <#150 merge> on codex/cascade-waves-0-1-sol, push (so the drift check matches again).
  4. Database: supabase/rollbacks/20270201_missing_report_nudge.sql with scripts/migrations/run-sql-on-host.sh (own begin/commit; drops only the
     new objects). Delete the ledger row 20270201000000 only if the migration is to be applied again later.
  5. Main: only after the database rollback, git revert -m 1 <#149 merge> on main, push.
  The app and the function both work without the SQL (they treat it as not there yet), so the database can also be rolled back alone.

Stops
  The script stops at the first failure and prints what changed so far and what did not, with the rollback for what changed. A partial apply
  cannot happen (one migration, one transaction). No secret is printed: the database URL and the backup passphrase are read only by the repo's
  own bash runners, the cron secret stays inside the database, the GitHub token lives only in this process's GH_TOKEN, secrets are checked by
  name only. Only dates and counts are printed from the new reads, never a name.
