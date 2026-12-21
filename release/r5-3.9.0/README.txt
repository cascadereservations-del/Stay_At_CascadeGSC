HANDOFF: round 5 (Staff 3.9.0), production release
===================================================

What it runs
  Release-R5.ps1 (Windows PowerShell 5.1) ships three reviewed PRs, heads pinned in the script (step 0 stops if a head moved):
    Stay_At_CascadeGSC #112 claude/r5-server-sql  d8a35d68 -> main                         six migrations 20270128000000..0500 (release
                                                                                            r5_server_20270128: staff names, house settings,
                                                                                            Who is staying, Reports, supplies pay, the role
                                                                                            value supplies accepted wherever laundry is),
                                                                                            plus 20270128000600 (release r5_supplies_data_20270128:
                                                                                            stored role laundry -> supplies, applied only at
                                                                                            ROLE), seven rollbacks, pgTAP, both contracts
    Stay_At_CascadeGSC #113 claude/r5-pay-push    ef61d538 -> codex/cascade-waves-0-1-sol  five edge functions: notify-cleaner-payment,
                                                                                            telegram-expense, notify-staff-supply, staff-users,
                                                                                            staff-access (supplies and laundry are one role;
                                                                                            supplies may ask to be paid; every owner/admin phone
                                                                                            gets the pay request push)
    Cascade-Staff      #47  claude/staff-3.9.0-r5 ac95d109 -> main                         Staff 3.9.0, service worker cs-shell-v139
                                                                                            (the repo was renamed from cascade-staff; gh and the
                                                                                            clone search accept either name)
  Next to the script (all needed): PRECHECKS.sql (read-only, 15 rows, every one must say ok), ACL-REPLAY.sql (read-only, the same file as
  the earlier releases: production's grants for the rehearsal copy), render-gate.mjs (the render gate, Playwright).
  Supabase project ref qkgfhsdppslwunarczeq. The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself.

Exact command (the laptop Claude Code session runs it in its own terminal, from its own clone of branch release/r5-3.9.0)
  powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r5-3.9.0\Release-R5.ps1"
  where <checkout> is the full path of the session's own checkout of the GitHub branch release/r5-3.9.0.
  Optional: -SiteRepoPath "C:\full\path"   the Stay_At_CascadeGSC clone, if not found from the script's own checkout
            -StaffRepoPath "C:\full\path"  the Cascade-Staff clone, if not found by itself
            -AllowNoBrowser               ONLY if this laptop cannot have Playwright and a Chromium/Edge: then the browser tests may fail
                                          only for that reason and the render gate is skipped (said in the summary).
  Playwright: the script looks for playwright-core (PW_CORE, the global npm folders, playwright-mcp-server, omniroute) and a browser
  (PW_CHROME, %LOCALAPPDATA%\ms-playwright\chromium-*, then Edge or Chrome) and sets PW_CORE / PW_CHROME for the tests itself.
  None found: it stops with nothing changed and prints the install commands
  (npm.cmd install -g playwright-core   and   npx.cmd playwright install chromium).

Order of the steps: 0 (read-only), then APPLY, DEPLOY, GOLIVE, ROLE
  0  Read-only: tools, gh login, Alfred over ssh, the three PR heads, bases, merge state and CI (#112 and #113 must be green), Cascade-Staff
     main still 3.8.6 / cs-shell-v138 with nothing #47 lacks, #47 pins (3.9.0 / cs-shell-v139), the FULL Staff test run (npm test, the
     Playwright browser tests included, 0 failures expected) in a private worktree of #47, then the RENDER GATE: owner, admin, cleaner and
     supplies at 390x844 in ?demo, one full-page PNG each of Today, More, Calendar, Who is staying (#stay/demo-stay-1), Reports and one
     report (#reports/demo-rep-1), saved in <run folder>\render-gate with RENDER-GATE.txt; the folder opens in Explorer. The gate answers
     the round 5 reads with made-up accounts ("Demo" and "Sample" names, no photos): roles owner, admin, cleaner, supplies, one legacy
     laundry account and one supplies account with no registered name. It STOPS the release when any cleaner or supplies screen shows the
     word "laundry", or when a Staying now name on Today is overlapped by its Call pill (.R5_call) or cut short.
     Then: both release contracts and the seven migration hashes, the five live functions (version, verify_jwt, drift against the sol
     branch), the secret names (values never read), the database state, PRECHECKS.sql, and every enabled staff account's role and
     registered name. An account with NO registered name gets a WARN (not a stop): add a name in the dashboard, Settings > Staff (rename);
     until then the app shows "Supplies team" / "Cleaning team" for it.
     COMPARE THE PNGs WITH THE ROUND 5 BOARD before typing APPLY: https://claude.ai/artifact/DW5TBVE5ayvXz5zv2pL3Ym
  1  PRECHECKS again, encrypted backup, restore proof, rehearsal on a copy (six migrations, 19 forward checks, 13 pgTAP suites: r5 x4 and
     the 9 suites #112 updated), a second rehearsal that adds the data step (22 forward checks, pgTAP r5_supplies_role 40/40; production
     is only read), restore point stamped into the contract, then APPLY.
  2  DEPLOY.
  3  GOLIVE (waits up to 15 minutes for GitHub Pages to serve 3.9.0).
  4  Backup, restore proof and rehearsal of the data step on a copy (pgTAP r5_supplies_role 40/40, 3 forward checks), restore point
     stamped into the data contract, then ROLE. Then the summary and rollback, saved as SUMMARY-and-ROLLBACK.txt in the run folder
     (%TEMP%\cascade-release-r5-3.9.0\<time>).

Confirm words, in order, and what each one changes
  1. APPLY    Production database: the six migrations, each in ONE transaction with its ledger row (20270128000000, 0100, 0200, 0300,
              0400, 0500), then the 19 forward checks. 0500 widens three role checks and patches 13 live bodies behind md5 guards
              (PRECHECKS rows 13 and 14 show the same guards before anything runs). No stored role value changes here. Staff 3.8.6
              keeps working. Then GitHub: the record commit "Record: r5 server release applied ..." is pushed to #112 and #112 is
              merged into main (main then also holds the data migration file; it is applied only at ROLE).
  2. DEPLOY   Production, in this order: notify-cleaner-payment, telegram-expense, notify-staff-supply, staff-users, staff-access, each
              from #113's head with the verify_jwt it has live today (read in step 0; notify-cleaner-payment must be off), each
              drift-checked against #113. A function that is not live today is not created (WARN). Then GitHub: #113 merged into
              codex/cascade-waves-0-1-sol and every function checked again against the merged sol head, verify_jwt unchanged.
  3. GOLIVE   GitHub: #47 marked ready and merged into Cascade-Staff main; GitHub Pages then serves Staff 3.9.0 / cs-shell-v139.
  4. ROLE     Production database: 20270128000600 (release r5_supplies_data_20270128) in ONE transaction with its ledger row. The
              stored role value laundry becomes supplies (staff profiles, account app_metadata, item requests, prep answers, Cassy
              draft log, supply reminder audiences); each changed row is recorded in r5_supplies_role_audit; then its 3 forward checks
              and the audit row count is printed. Runs only once GitHub Pages serves 3.9.0 (else it stops; run again later).
  Any other answer stops the script with nothing changed at that step. Draft PRs are marked ready just before their merge; every
  merge is pinned to the reviewed head commit (#112: the head plus the script's own record commit).

Do the merges deploy anything by themselves? (checked in .github/workflows on each base branch)
  #112 into main:      YES, but only the booking site: static.yml (push to main) republishes Stay_At_CascadeGSC to GitHub Pages. #112
                       changes no page (only supabase/ files), so the public site looks the same. cascade-ci.yml also runs (CI only).
                       Nothing deploys to Supabase from GitHub: the migrations reach production only through APPLY and ROLE.
  #113 into the sol:   NO deploy. Only functions-typecheck.yml runs (deno check, CI only). The functions reach production only through DEPLOY.
  #47 into Cascade-Staff main: YES, that is the go-live (GitHub Pages serves the Staff app from main).

Phone checks after ROLE (Lloyd; reload once, close and reopen the app if the old version stays)
  Every role (owner, admin, cleaner, supplies):
    1. The footer reads v3.9.0.
    2. Every name on screen is the registered account's name (staff, supplies, admin, owner); none is typed into the app, none is a role word.
    3. Nobody sees the word "laundry" anywhere: the team, its Reports, pay runs and hand-offs say "Supplies".
  Supplies account:
    4. Its own registered name shows everywhere (Today, Reports, pay request, the owner's and admin's screens).
    5. Ask for pay is there. NOTE: it answers no_rate ("no rate yet") until the owner sets a supplies rate in the app (Pay rates).
       The summary says whether a supplies rate exists.
  Cleaner and supplies:
    6. Today, Staying now: each guest's whole name shows; the Call button sits beside it and never cuts it.
  Owner and admin:
    7. Who is staying shows the guests with their photos and a Call button for the lead guest.
    8. Reports is reachable in 2 taps (the Reports row on Today, then a report; Reports is also in More); Mark reviewed works.
    9. Pay request alert: when the cleaner or supplies asks to be paid, EVERY owner and admin phone gets the push
       "<name> sent a payment request. Open Cascade Staff to pay." (a phone that has never allowed notifications gets none;
       then one Telegram line appears under the Finance card).
  Any account step 0 listed with no registered name: add one in the dashboard, Settings > Staff; the app shows it at once.

Known, not fixed by this release
  - The admin dashboard's Add staff form still offers the old label "laundry" until that repo is rebuilt; staff-users stores it as
    supplies, so nothing breaks and the Staff app shows Supplies.
  - Face crops: nothing writes crops yet (id-face-locate stores only the box), so Who is staying shows the current ID face as before.
  - The Cascade-Staff #47 PR has no GitHub CI checks; the full test run and the render gate in step 0 are its gate.
  - A signed-in supplies account keeps app_metadata.role laundry inside its current JWT until it refreshes; nothing reads that value.

Why this order, and the rollback order
  Database code first (the functions call the new SQL; both role values work), then the functions, then the app, then the stored data
  (only once the app that reads supplies is live). To undo, go the other way: ROLE data, app, functions, database code.
  1. Data (ROLE): run supabase/rollbacks/20270128_r5_supplies_role_data.sql with scripts/migrations/run-sql-on-host.sh (own begin/commit):
     it puts laundry back on exactly the rows r5_supplies_role_audit recorded and drops that table. Safe any time.
  2. Staff app: revert the #47 merge on Cascade-Staff main in a worktree, set the shell to cs-shell-v140 (sw.js CACHE_NAME, app.js
     PC_SHELL and the test pins), npm test, commit, push to main. The summary prints the exact commands with the merge commit.
  3. Functions: from the run's worktree wt\site-sol-before (the sol head before #113), each of the five:
       npx.cmd --yes supabase@3.6.0 functions deploy <name> --project-ref qkgfhsdppslwunarczeq [--no-verify-jwt] --use-api
     with --no-verify-jwt exactly where it was off before (the summary prints each line), then revert the #113 merge on
     codex/cascade-waves-0-1-sol (git revert -m 1 <merge>) so the drift check stays clean.
  4. Database code: the six rollback files with scripts/migrations/run-sql-on-host.sh, in this order (each has its own begin/commit):
       supabase/rollbacks/20270128_r5_supplies_role.sql, 20270128_r5_laundry_pay.sql, 20270128_r5_reports.sql,
       20270128_r5_who_is_staying.sql, 20270128_r5_app_settings_keys.sql, 20270128_r5_staff_names.sql
     The supplies role rollback refuses while any row holds supplies (roll ROLE back first). DATA LOSS by design: supplies rates,
     hand-offs, review marks, leads and face crop paths; the pay rollback refuses while a requested or paying request carries a supplies
     line. Then revert the #112 merge on main. Delete the ledger rows only if the migrations are to be applied again later.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not, with the rollback for what changed.
  Re-running is safe: applied migrations (ledger rows), the pushed record commit, functions already in sync with #113, merged PRs and an
  applied data step are detected and skipped. A partial apply (some of the six in the ledger) stops step 0 with the rollback files listed.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners, secrets are checked by
  name only, and the Supabase CLI uses its stored login.
