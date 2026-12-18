HANDOFF: cleaning report e-mail v2 (Verifier box, meter photos, utility cost of the stay), production release
==========================================================================================================

What it runs
  Release-ReportEmail.ps1 (Windows PowerShell 5.1) ships four reviewed PRs, heads pinned in the script:
    Stay_At_CascadeGSC    #102 claude/report-email-rates     -> main                         migration 20270123000000_cleaning_report_rates.sql,
                                                                                               pgTAP (9), rollback, release contract
    Stay_At_CascadeGSC    #101 claude/report-email-facts-sol -> codex/cascade-waves-0-1-sol   submit-cleaning: sends the checked meter facts and the
                                                                                               stay's utility costs with each report (payload.verified)
    CH-Cleaners-Checklist #2   claude/report-email-v2        -> main                         Apps Script v3.11 built on v3.9   (variant A)
    CH-Cleaners-Checklist #3   claude/report-email-v2-v310   -> s38/drive-archive            Apps Script v3.11 built on v3.10  (variant B)
  Only one Apps Script variant ships: the script hashes the live Code file (Code.js or Code.gs) and picks A for v3.9, B for v3.10.
  Any other hash stops the run before anything is pushed. The unused variant's PR is closed with a comment after GASLIVE.
  PRECHECKS.sql (read-only, 8 rows, every one must say ok) runs in step 0 and again in step 1. It prints counts only.
  Rows 7 and 8 are information only: whether the door release (20270121000000) and Staff 3.8.1 staff names (20270122000000) are applied.
  ACL-REPLAY.sql (read-only, the same file as the earlier releases) runs in step 2 so the rehearsal copy carries production's grants.
  Both files belong next to the script.

  NOT in this release: cascade-staff #42. It rides the next Staff version.

Order with the other releases
  This release does not depend on the door release (ledger 20270121000000) or Staff 3.8.1 (20270122000000). When those are released the
  same day, run them first; this one uses ledger version 20270123000000.

Exact command (the laptop Claude Code session runs it in its own terminal, from its own clone of branch release/report-email)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\report-email\Release-ReportEmail.ps1" -ScriptId <id> -DeploymentId <id>
  where "..." is the full path of the session's own checkout of the GitHub branch release/report-email.
  -ScriptId      the Apps Script project id of the cleaners checklist web app. Unknown? Run without it: the script lists the projects
                 (clasp list) and stops with nothing changed, printing the command to run again.
  -DeploymentId  the web app deployment whose /exec URL is the GAS_SCRIPT_URL secret of submit-cleaning (the id is the part between /s/
                 and /exec; Lloyd can see the URL in the Supabase dashboard, Edge Functions > Secrets). Unknown? Run with -ScriptId only:
                 the script lists the deployments and stops with nothing changed. Never paste the secret anywhere.
  clasp is pinned (npx -y @google/clasp@2.4.2). If it is not signed in, the script stops with nothing changed and prints the sign-in
  command for Lloyd: npx.cmd -y @google/clasp@2.4.2 login   (a browser opens; use the Google account that owns the script).
  The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself.
  Optional: -SiteRepoPath "C:\full\path"  if the Stay_At_CascadeGSC clone is not found by itself.

Order of the steps
  0  Read-only checks: tools, clasp login, the live Apps Script (cloned into the run folder, backed up, hashed: variant A or B), its
     deployments and the version the web app serves now (saved as the rollback target), the Apps Script files on GitHub at the pinned
     heads (hashes), PR heads, bases and CI, contract and pins, Supabase login, submit-cleaning live with verify_jwt on and in sync with
     the sol branch, the GAS_SCRIPT_URL secret name (name only), database state (ledger 20270123000000 and cleaning_report_rates_v1
     absent; utility_rate_by_month_v1 and utility_billing_cfg_v1 present; utility_rates has rows) and PRECHECKS.
  1  PRECHECKS again (read-only).
  2  Encrypted backup, restore proof, rehearsal on a copy (migration, 2 forward checks, pgTAP cleaning_report_rates 9/9), with
     production's grants replayed on the copy first.
  3  APPLY, then optional TEST or SKIP.
  4  MERGE (#102).
  5  DEPLOY (#101 into the sol branch, then submit-cleaning from the merged sol head).
  6  GASLIVE (Apps Script push, version, web app deployment; then the GAS PR merge and the other variant closed).
  7  Full drift check of every live function (reported only), summary and rollback for each part, saved as SUMMARY-and-ROLLBACK.txt.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: the migration in one transaction with its ledger row and 2 forward checks. It adds one read-only
              function, cleaning_report_rates_v1(), for service_role only (the edge functions; never the apps). It returns the
              electricity rate per month and the water and electric billing settings. Nothing is replaced and no row is written.
              Then it pushes the record commit "Record: cleaning report rates release applied ..." to #102. #102 is NOT merged here.
  2. TEST or SKIP  (asked only if pgTAP is installed in production) runs the 9-assertion suite in one transaction that rolls back.
  3. MERGE    GitHub: merges #102 into main. It changes no live site and nothing in production.
  4. DEPLOY   GitHub: merges #101 into codex/cascade-waves-0-1-sol; then production: submit-cleaning deployed from the merged sol head,
              verify_jwt ON, drift-checked right after. From then on each report also carries the checked meter facts and the stay's
              utility cost. The function waits at most 3 seconds for them and sends the report without them on any failure.
  5. GASLIVE  Google: pushes Code and ReportEmail of the chosen variant (every other live file stays as it is), makes version
              "v3.11 report e-mail v2" and points the web app deployment at it (same /exec URL, so GAS_SCRIPT_URL does not change).
              Then GitHub: merges the chosen GAS PR (#2 into main, or #3 into s38/drive-archive) and closes the other with a comment.
  Any other answer at APPLY, MERGE, DEPLOY or GASLIVE stops the script with nothing changed at that step.
  Draft PRs are marked ready for review just before their merge; every merge is pinned to the reviewed head commit.

Phone checks for Lloyd after the run (on the next cleaning report e-mail)
  1. The e-mail opens with the Verifier box (photo checks, photo dates, a photo used twice).
  2. The two meter photos sit side by side, small, with the typed reading, last reading and check under each.
  3. Utilities this booking (estimate): use, estimated cost, subtotal, water split per night.
  4. Each section shows up to three thumbnails that open full size in Drive; the two meter photos are attached at full size.
  If anything in the new e-mail fails, the classic e-mail is sent instead, so a report is never lost. Tell the report e-mail thread.

Why this order, and the rollback order
  The database goes first so submit-cleaning finds the rates the moment it is deployed (without them it simply sends no costs), and
  submit-cleaning goes before the Apps Script so v3.11 gets the checked facts from its first report (without them it shows the old
  meter box). Each part can be undone alone. To undo everything:
  1. Apps Script: in the backup folder the summary names (the live files before v3.11, with .clasp.json):
       npx.cmd -y @google/clasp@2.4.2 deploy -i <DeploymentId> -V <the version served before>    (same URL; do this FIRST)
       npx.cmd -y @google/clasp@2.4.2 push --force                                               (HEAD back, ReportEmail removed)
     then revert the merge of the chosen GAS PR on its base branch. The old version number is in the summary and in
     gas-state.txt in the work folder.
  2. Function: redeploy submit-cleaning from the sol head before #101 (the summary prints the folder and command), then revert the
     #101 merge on the sol branch so the drift check stays clean.
  3. Database: run supabase/rollbacks/20270123_cleaning_report_rates.sql with run-sql-on-host.sh (the file has its own begin/commit).
     It drops cleaning_report_rates_v1 only and refuses if the release is not applied. Delete the ledger row 20270123000000 only if the
     migration is to be applied again later.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not, with the rollback for what changed.
  Re-running is safe: an applied migration, a pushed record commit, merged PRs, a function already in sync, and Apps Script files already
  pushed or deployed are detected and skipped. If a PR head moves after review, or the live Apps Script changes, it stops.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners, secrets are checked by
  name only, and the Supabase CLI and clasp use their stored logins.
