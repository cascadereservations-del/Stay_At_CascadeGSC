HANDOFF: missed-cleaning-alert cron signature, production release
==================================================================

Why
  missed-cleaning-alert answered any POST: each call could send OPS Telegram alerts and open Follow-ups tasks.
  The edge-auth manifest had it as migration_blocked ("must require cron signature before next deployment").
  v4 requires the x-cascade-cron-secret header (CASCADE_CRON_SHARED_SECRET, constant-time, fails closed when unset),
  exactly like release-expired-holds. Its only caller is its own pg_cron job (runbook: jobid 7, 00:00 UTC = 08:00 Manila),
  which now sends the secret read from Vault cascade_cron_shared_secret at run time. No new secret.

What it runs
  Release-CleaningAlertSig.ps1 (Windows PowerShell 5.1) ships two reviewed PRs, heads pinned in the script:
    Stay_At_CascadeGSC #94  claude/cleaning-alert-cron-sig-sql -> main                         migration 20270118000000 (re-points the job)
    Stay_At_CascadeGSC #93  claude/cleaning-alert-cron-sig     -> codex/cascade-waves-0-1-sol   missed-cleaning-alert v4 (live source branch)
  Both stack on the stay-times-fees release (#91, #92). Step 0 stops unless that release is finished:
  #91 and #92 merged, ledger row 20270117000000 in production, missed-cleaning-alert live = the sol head.
  PRECHECKS.sql (read-only, 10 rows, every one must say ok) runs in step 0 and again in step 1.

Exact commands (the laptop Claude Code session runs them in its own terminal)
  git fetch origin "+refs/heads/release/*:refs/remotes/origin/release/*"
  (check out the branch release/cleaning-alert-sig, then:)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\cleaning-alert-sig\Release-CleaningAlertSig.ps1"
  where "..." is the full path of the session's own checkout of the GitHub branch release/cleaning-alert-sig
  (the folder that holds the release folder; the session puts its own clone path there).
  Optional: -SiteRepoPath "C:\full\path"  if the Stay_At_CascadeGSC clone is not found by itself.

Order of the steps
  0  Read-only checks: tools, the stay-times-fees release is done, #93 / #94 heads and CI, #93 changes only its six files,
     contract and pins, Supabase login, the live function (version, verify_jwt off, = sol head), the Edge secret
     CASCADE_CRON_SHARED_SECRET is set (name only), database and cron state, PRECHECKS.
  1  PRECHECKS again, encrypted backup, restore proof. No rehearsal copy: a restored copy has no pg_cron, so the migration
     only skips there; it was rehearsed on a scratch Postgres with stub cron/net/vault (#94), and the 4 forward checks
     on production are the proof.
  2  APPLY, then optional TEST or SKIP.
  3  DEPLOY, then MERGE (#93 into sol).
  4  Live check: ONE plain POST, no header, no body, must get 401 {"ok":false,"error":"unauthorized"}. Nothing else is sent.
  5  MERGE (#94 into main).
  6  Drift check of every live function (reported only), summary and rollback for each part, saved as SUMMARY-and-ROLLBACK.txt.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: re-points the one pg_cron job that calls missed-cleaning-alert so its call also sends
              x-cascade-cron-secret from Vault (same jobid, schedule and active flag; one transaction with the ledger row
              and 4 forward checks), then pushes the record commit "Record: cleaning alert cron sig release applied ..." to #94.
              The live function ignores the extra header, so nothing changes for tomorrow's alert even if the run stops here.
  2. TEST or SKIP  (asked only if pgTAP is installed in production)
              TEST runs the 8-assertion pgTAP suite in production inside one transaction that rolls back.
              SKIP, or any other answer here, skips it and goes on (the forward checks cover the same facts).
  3. DEPLOY   The live edge function missed-cleaning-alert v4 from #93 (verify_jwt off), drift-checked after the deploy.
  4. MERGE    GitHub: merges #93 into codex/cascade-waves-0-1-sol, then checks the function against the merged sol head,
              then the live check (one unsigned POST must get 401).
  5. MERGE    GitHub: merges #94 into main (migration, rollback, pgTAP, contract). No page changes, nothing in production.
  For APPLY, DEPLOY and MERGE, any other answer stops the script with nothing changed at that step.

Why this order
  The job must send the header BEFORE the function demands it: the old function ignores the header, the new one refuses
  a call without it (401, no alert). So the database goes first, and a rollback undoes the function FIRST.
  The script never calls the function with the secret (a real run sends OPS alerts). The first signed run is the
  00:00 UTC job after the release: the summary gives the read-only SQL to check job_heartbeats the next morning.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not.
  Re-running is safe: an applied migration (ledger row), a pushed record commit, a function already in sync with #93
  and merged PRs are detected and skipped. If #93 or #94 moves after review, it stops before merging.
  It also stops if v4 is live while the job sends no secret (every run would be a 401).
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners,
  the Vault secret is never selected (only measured), and the Edge secret is checked by name only.

What the owner must do himself
  Nothing new: the Vault secret cascade_cron_shared_secret and the Edge secret CASCADE_CRON_SHARED_SECRET already exist
  (release-expired-holds-hourly, finance-watch-daily, verify-meter-photo-daily, rain-alert-2h and power-watch-hourly use
  them). If step 0 says either is missing, the script stops with nothing changed: secrets are his to set.
  The morning after: check that missed-cleaning-alert's last_succeeded_at moved (SQL in the summary).
