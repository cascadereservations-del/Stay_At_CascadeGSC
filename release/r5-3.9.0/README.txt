HANDOFF: round 5 (Staff 3.9.0), production release
===================================================

What it runs
  Release-R5.ps1 (Windows PowerShell 5.1) ships three reviewed PRs, heads pinned in the script (step 0 stops if a head moved):
    Stay_At_CascadeGSC #112 claude/r5-server-sql  cbff4b09 -> main                         five migrations 20270128000000..0400
                                                                                            (staff names, house settings, Who is staying,
                                                                                            Reports, laundry pay), five rollbacks, pgTAP,
                                                                                            release contract r5_server_20270128 (14 checks)
    Stay_At_CascadeGSC #113 claude/r5-pay-push    653fae6d -> codex/cascade-waves-0-1-sol  edge function notify-cleaner-payment: the laundry
                                                                                            may ask to be paid; every owner/admin phone gets
                                                                                            a push (Telegram line when no phone got it)
    cascade-staff      #47  claude/staff-3.9.0-r5 5edcceb4 -> main                         Staff 3.9.0, service worker cs-shell-v139
  Next to the script (all needed): PRECHECKS.sql (read-only, 12 rows, every one must say ok), ACL-REPLAY.sql (read-only, the same file as
  the earlier releases: production's grants for the rehearsal copy), render-gate.mjs (the render gate, Playwright).
  Supabase project ref qkgfhsdppslwunarczeq. The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself.

Exact command (the laptop Claude Code session runs it in its own terminal, from its own clone of branch release/r5-3.9.0)
  powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r5-3.9.0\Release-R5.ps1"
  where <checkout> is the full path of the session's own checkout of the GitHub branch release/r5-3.9.0.
  Optional: -SiteRepoPath "C:\full\path"   the Stay_At_CascadeGSC clone, if not found from the script's own checkout
            -StaffRepoPath "C:\full\path"  the cascade-staff clone, if not found by itself
            -AllowNoBrowser               ONLY if this laptop cannot have Playwright and a Chromium/Edge: then the browser tests may fail
                                          only for that reason and the render gate is skipped (said in the summary).
  Playwright: the script looks for playwright-core (PW_CORE, the global npm folders, playwright-mcp-server, omniroute) and a browser
  (PW_CHROME, %LOCALAPPDATA%\ms-playwright\chromium-*, then Edge or Chrome) and sets PW_CORE / PW_CHROME for the tests itself.
  None found: it stops with nothing changed and prints the install commands
  (npm.cmd install -g playwright-core   and   npx.cmd playwright install chromium).

Order of the steps
  0  Read-only: tools, gh login, Alfred over ssh, the three PR heads, bases, merge state and CI (#112 and #113 must be green), cascade-staff
     main still 3.8.6 / cs-shell-v138 with nothing #47 lacks, #47 pins (3.9.0 / cs-shell-v139), the FULL Staff test run (npm test, the
     Playwright browser tests included, 0 failures expected) in a private worktree of #47, then the RENDER GATE: owner, admin, cleaner and
     laundry at 390x844 in ?demo, one full-page PNG each of Today, More, Calendar, Who is staying (#stay/demo-stay-1), Reports and one
     report (#reports/demo-rep-1), saved in <run folder>\render-gate with RENDER-GATE.txt (list and notes); the folder opens in Explorer.
     demo.js does not answer the round 5 reads, so the gate answers them with made-up rows ("Demo" and "Sample" names, no photos);
     a screen that still shows an older-server line, or a role that may not open a screen (cleaner and laundry: Reports; laundry:
     Who is staying), is listed under Notes. Then: the release contract and the five migration hashes, the live notify-cleaner-payment
     (verify_jwt off, in sync with the sol branch), its secret names (values never read), the database state and PRECHECKS.sql.
     COMPARE THE PNGs WITH THE ROUND 5 BOARD before typing APPLY: https://claude.ai/artifact/DW5TBVE5ayvXz5zv2pL3Ym
  1  PRECHECKS again, encrypted backup, restore proof, rehearsal on a copy (five migrations, 14 forward checks, 8 pgTAP suites: r5 x4 and
     the 4 suites #112 updated; production is only read), restore point stamped into the contract, then APPLY.
  2  DEPLOY.
  3  GOLIVE, then the summary and rollback, saved as SUMMARY-and-ROLLBACK.txt in the run folder (%TEMP%\cascade-release-r5-3.9.0\<time>).

Confirm words, in order, and what each one changes
  1. APPLY    Production database: the five migrations, each in ONE transaction with its ledger row (20270128000000, 0100, 0200, 0300,
              0400), then the 14 forward checks. Staff 3.8.6 calls none of the new functions, so the live app keeps working.
              Then GitHub: the record commit "Record: r5 server release applied ..." (restore point and rehearsal evidence) is pushed to
              #112 and #112 is merged into main.
  2. DEPLOY   Production: notify-cleaner-payment deployed from #113's head with --no-verify-jwt (as it runs today; the function checks
              the session and role itself), drift-checked against #113, listed (version, verify_jwt off). Then GitHub: #113 merged into
              codex/cascade-waves-0-1-sol and the function checked again against the merged sol head.
  3. GOLIVE   GitHub: #47 marked ready and merged into cascade-staff main; GitHub Pages then serves Staff 3.9.0 / cs-shell-v139
              (the script waits up to 15 minutes for app.js 3.9.0 and sw.js cs-shell-v139).
  Any other answer stops the script with nothing changed at that step. Draft PRs are marked ready just before their merge; every
  merge is pinned to the reviewed head commit (#112: the head plus the script's own record commit).

Do the merges deploy anything by themselves? (checked in .github/workflows on each base branch)
  #112 into main:      YES, but only the booking site: static.yml (push to main) republishes Stay_At_CascadeGSC to GitHub Pages. #112
                       changes no page (only supabase/ files), so the public site looks the same. cascade-ci.yml also runs (CI only).
                       Nothing deploys to Supabase from GitHub: the migrations reach production only through APPLY.
  #113 into the sol:   NO deploy. Only functions-typecheck.yml runs (deno check, CI only); static.yml and cascade-ci.yml run on main only.
                       The function reaches production only through DEPLOY.
  #47 into cascade-staff main: YES, that is the go-live (GitHub Pages serves the Staff app from main).

Phone checks after GOLIVE (Lloyd; reload once, close and reopen the app if the old version stays)
  Every role (owner, admin, cleaner, laundry):
    1. The footer reads v3.9.0.
    2. Every name on screen is the registered account's name (staff, laundry, admin, owner); none is typed into the app.
  Owner and admin:
    3. Who is staying shows the guests with their photos and a Call button for the lead guest.
    4. Reports is reachable in 2 taps (the Reports row on Today, then a report; Reports is also in More); Mark reviewed works.
    5. Pay request alert: when the cleaner or the laundry asks to be paid, EVERY owner and admin phone gets the push
       "<name> sent a payment request. Open Cascade Staff to pay." (a phone that has never allowed notifications gets none;
       then one Telegram line appears under the Finance card).
  Cleaner:
    6. Today: the pay card (earned line, Ask for, pay page link); Who is staying with photos and Call for the current and next guest.
  Laundry:
    7. Ask for pay is there. NOTE: every laundry pay request answers no_rate ("no rate yet") until the owner sets a laundry rate in the
       app (Pay rates, the laundry line). The summary says whether a laundry rate exists.

Known, not fixed by this release
  - telegram-expense bundles the same _shared/cascade-core/staffpay.ts that #113 changes (the "Laundry services" block). It is NOT
    deployed here. Until it is redeployed from the sol branch, a Finance card redrawn after a Telegram tap (I'm paying / paid) lists no
    laundry lines; the request, the money and the ledger are not affected. The script reports its drift after DEPLOY.
  - Face crops: nothing writes crops yet (id-face-locate stores only the box), so Who is staying shows the current ID face as before.
  - The cascade-staff #47 PR has no GitHub CI checks; the full test run and the render gate in step 0 are its gate.

Why this order, and the rollback order
  Database first (the function calls staff_display_name_v1 and the laundry branch; the app reads the new functions and falls back while
  they are missing), then the function (laundry asks and the admin push), then the app. To undo, go the other way: app, function, database.
  1. Staff app: revert the #47 merge on cascade-staff main in a worktree, set the shell to cs-shell-v140 (sw.js CACHE_NAME, app.js
     PC_SHELL and the test pins), npm test, commit, push to main. The summary prints the exact commands with the merge commit.
  2. Function: from the run's worktree wt\site-sol-before (the sol head before #113):
       npx.cmd --yes supabase@3.6.0 functions deploy notify-cleaner-payment --project-ref qkgfhsdppslwunarczeq --no-verify-jwt --use-api
     then revert the #113 merge on codex/cascade-waves-0-1-sol (git revert -m 1 <merge>) so the drift check stays clean.
  3. Database: the five rollback files with scripts/migrations/run-sql-on-host.sh, in this order (each has its own begin/commit):
       supabase/rollbacks/20270128_r5_laundry_pay.sql, 20270128_r5_reports.sql, 20270128_r5_who_is_staying.sql,
       20270128_r5_app_settings_keys.sql, 20270128_r5_staff_names.sql
     DATA LOSS by design: laundry rates, hand-offs, review marks, leads and face crop paths. The laundry pay rollback refuses while a
     requested or paying request carries a laundry line. Then revert the #112 merge on main. Delete the ledger rows only if the
     migrations are to be applied again later. The summary prints the exact commands with the run's paths.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not, with the rollback for what changed.
  Re-running is safe: applied migrations (ledger rows), the pushed record commit, a function already in sync with #113, and merged PRs
  are detected and skipped. A partial apply (some of the five in the ledger) stops step 0 with the rollback files listed.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners, secrets are checked by
  name only, and the Supabase CLI uses its stored login.
