HANDOFF: round 6 go-live 1 (Staff 3.9.3), production release
=============================================================

What it runs
  Release-R6.ps1 (Windows PowerShell 5.1) ships thirteen reviewed PRs, heads pinned in the script (step 0 stops if a head moved).
  Database, Stay_At_CascadeGSC -> main, applied and merged in migration-timestamp order (release contract r6_server_20270129, the file
  r6_server_20270129.release.json next to the script; each migration in its own transaction with its ledger row):
    #124 claude/r6-pay-history         953fc953  20270128000700_r6_pay_history.sql      staff_pay_history_v1 (Pay and expenses)
    #120 claude/airbnb-block-alert-sql 9f041a69  20270129000000_airbnb_block_alert.sql  missed Airbnb block alert, hourly job at :20
    #122 claude/audit-db-dec22         bb9d8ee5  20270129000100_audit_dec22_fixes.sql   audit Dec 22: five database faults
    #126 claude/one-fee-per-stay       6457ed34  20270129000200_one_fee_per_stay.sql    one cleaning fee per stay
    #129 claude/r6-report-photos       97714c79  20270129000300_r6_report_photos.sql    report photos by group (also holds #126's commit)
    Each PR adds exactly its migration, its rollback file and (except #120) its pgTAP suite; #122 also updates s105_contact_fallback.sql,
    #126 and #129 update s135_pay_extras_fix.sql (the same change). #129 repeats #126's three files because it holds #126's commit.
  Edge functions, Stay_At_CascadeGSC -> codex/cascade-waves-0-1-sol, deployed and merged in this order:
    #118 claude/r6-owner-name          d1e4c96b  staff-users          (live verify_jwt kept)
    #123 claude/audit-upload-finance   ac2423c4  upload-photo         (live verify_jwt kept)
    #127 claude/one-fee-per-stay-fn    7113d865  submit-cleaning, telegram-expense (merged first)
    #128 claude/r6-report-photos-fn    2274d338  submit-cleaning, telegram-expense (holds #127's commit; this is what deploys)
    #114 claude/ask-cassy-admin        ce8cbe41  admin-ask-cassy      NEW, verify_jwt ON
    #121 claude/airbnb-block-alert     e440060f  notify-airbnb-block  NEW, --no-verify-jwt (needs #120 first)
    #125 claude/direct-ical-feed       67bb8947  direct-ical          NEW, --no-verify-jwt; before it, the secret CASCADE_ICAL_FEED_TOKEN gets
                                                                       a new random value (32 bytes as hex) made by the script, never printed,
                                                                       skipped when the secret already exists
  App, Cascade-Staff #54 claude/staff-3.9.3-r6 91463956 -> main: Staff 3.9.3, service worker cs-shell-v143 (live now 3.9.2 / cs-shell-v141 at
    db5207e). #54 holds Cascade-Staff #48 (Ask Cassy screen), #52 and #53 (audit app fixes): after #54 merges GitHub shows them merged; the
    script checks that and never merges them separately.
  Next to the script (all needed): PRECHECKS.sql (read-only, 21 rows: 11 stops, then the 10 read-only checks of audit-dec22/RELEASE-CHECKS.md
  as information rows), ACL-REPLAY.sql (read-only, the same file as round 5: production's grants for the rehearsal copy), render-gate.mjs
  (the render gate, Playwright), r6_server_20270129.release.json (the release contract: five migrations with sha256, 13 forward checks).
  Supabase project ref qkgfhsdppslwunarczeq. The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself.

Exact command (the laptop Claude Code session runs it in its own terminal, from its own clone of branch release/r6-3.9.3)
  powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r6-3.9.3\Release-R6.ps1"
  where <checkout> is the full path of the session's own checkout of the GitHub branch release/r6-3.9.3.
  Optional: -SiteRepoPath "C:\full\path"   the Stay_At_CascadeGSC clone, if not found from the script's own checkout
            -StaffRepoPath "C:\full\path"  the Cascade-Staff clone, if not found by itself
            -AllowNoBrowser               ONLY if this laptop cannot have Playwright and a Chromium/Edge: then the browser tests may fail
                                          only for that reason and the render gate is skipped (said in the summary).
  Playwright: the script looks for playwright-core (PW_CORE, the global npm folders, playwright-mcp-server, omniroute) and a browser
  (PW_CHROME, %LOCALAPPDATA%\ms-playwright\chromium-*, then Edge or Chrome) and sets PW_CORE / PW_CHROME for the tests itself.
  None found: it stops with nothing changed and prints the install commands
  (npm.cmd install -g playwright-core   and   npx.cmd playwright install chromium).

Order of the steps: 0 (read-only), then APPLY, DEPLOY, GOLIVE
  0  Read-only: tools, gh login, Alfred over ssh, every PR head, base, merge state and CI (all must be green), Cascade-Staff main 3.9.2 /
     cs-shell-v141 at db5207e (or main moved but #54 holds every commit of it), #54 pins 3.9.3 / cs-shell-v143 and holds #48, #52, #53.
     The five DB PRs are merged LOCALLY onto main, and the seven function PRs LOCALLY onto the sol branch, each in a private worktree
     (nothing pushed); a conflict stops here. The sol branch must not have touched _shared or a PR's functions since that PR branched.
     Then the contract (sha256 of each migration, 13 forward checks, rollback files, the six pgTAP suites), the database state (round 5
     complete: 7 ledger rows), PRECHECKS.sql, every enabled staff account's role and registered name (WARN for an account with no name),
     the FULL Staff test run (npm test with the 15 Playwright browser tests that cannot run in the cloud; 0 failures expected) in a private
     worktree of #54, then the RENDER GATE, then the seven functions (live version, verify_jwt, drift) and the secret names.
  1  PRECHECKS again, encrypted backup, restore proof, rehearsal on a copy (five migrations, 13 forward checks, pgTAP r6_pay_history 14,
     audit_dec22_fixes 24, s105_contact_fallback 9, one_fee_per_stay 21, s135_pay_extras_fix 21, r6_report_photos 26; production is only
     read), restore point stamped into the contract, verify-only pre-state, then APPLY.
  2  DEPLOY.
  3  GOLIVE (waits up to 15 minutes for GitHub Pages to serve 3.9.3).
  Then the read-only checks after GOLIVE, the summary, the phone checks, the owner's own step and the rollback, saved as
  SUMMARY-and-ROLLBACK.txt in the run folder (%TEMP%\cascade-release-r6-3.9.3\<time>).

RENDER GATE (step 0; the Dec 19 lesson: the live layout did not match the mockup)
  owner, admin, finance, cleaner and supplies at 390x844 in ?demo, one full-page PNG per screen in <run folder>\render-gate, with
  RENDER-GATE.txt listing each PNG beside its board; the folder opens in Explorer.
    owner and admin: #home (R6Today, a pay request waiting), #home again with none (R6TodayClosed), #payex (R6Pay), #payex/q/demo-req-1
      (R6PayItem), #more (R6More), #calendar (R6Calendar), #reports (R6Reports), #reports/demo-rep-1 (R6Report), the photo viewer opened
      from that report (R6ReportZoom), #payrates with For: Cleaner and with For: Supplies (R6PayRates), Edit booking opened from Stay times
      on Today (R6StayTimes), #money (R6WMoney), #stock (R6WStock), #expenses (R6WExpenses)
    finance: #home, #reports, #reports/demo-rep-1, #money, #expenses, #payex
    cleaner and supplies: #home, #calendar, #stock, and #reports and #payrates, which must land on Today
  demo.js has no round 6 data, so the gate answers staff_pay_history_v1, staff_pay_admin_list_v1 (one waiting request), cleaning_reports_v1,
  cleaning_report_v1 (photo groups, missing photos, incomplete lines, notes), staff_stay_people_v1 and the supplies rate in admin_pay_rates_v1
  with made-up rows (Demo / Sample names, placeholder photos). The app is not changed. The demo ids demo-req-1 and demo-rep-1 come from the gate.
  It STOPS the release when: a screen of any role shows a registered person's name (the names step 0 read from production; the demo shows only
  made-up names), the word "laundry" appears (the weather advice "bring in the laundry before the rain" is about clothes and is not counted),
  the tab bar does not have exactly 5 tabs for owner, admin or finance (cleaner 4 and supplies 2: the app's own tab rule), Today shows Unit
  status above Coming up, or a cleaner or supplies #reports / #payrates does not land on Today.
  A screen that needs a tap (viewer, For options, Stay times) is listed under MISSING when the tap did not open it; that is not a stop: open it
  by hand in ?demo and compare.
  LAPTOP SESSION, BEFORE THE OWNER TYPES APPLY: compare each PNG with its board on https://claude.ai/artifact/TWeWwxzTdrz1Edd84iEZLj (the
  board name is beside each PNG in RENDER-GATE.txt) and list every difference you see, screen by screen, for the owner. If there is any
  difference, the owner decides before APPLY.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: the five migrations, each in ONE transaction with its ledger row (20270128000700, 20270129000000, 0100,
              0200, 0300), then the 13 forward checks. Patched bodies are guarded by md5 (PRECHECKS rows 6 to 9 show the same guards before
              anything runs). No existing row changes. Staff 3.9.2 keeps working. Then GitHub: the stamped contract is pushed to
              release/r6-3.9.3 as the record ("Record: r6 server release applied ..."), then #124, #120, #122, #126, #129 are merged into main
              in that order, each pinned to its reviewed head (each merge runs the booking site Pages workflow; no page changes).
  2. DEPLOY   Production: the secret CASCADE_ICAL_FEED_TOKEN when absent (value written only to C:\Users\Lloyd\Cascade-Secrets\
              direct-ical-feed-link.txt as the full feed link, and to Supabase), then staff-users, upload-photo, submit-cleaning,
              telegram-expense, admin-ask-cassy, notify-airbnb-block, direct-ical, from the local merge of the function PRs, each
              drift-checked. Existing functions keep their live verify_jwt; admin-ask-cassy ON, notify-airbnb-block and direct-ical OFF.
              Then GitHub: #118, #123, #127, #128, #114, #121, #125 merged into codex/cascade-waves-0-1-sol in that order (pinned heads),
              and every function checked again against the merged sol head and its verify_jwt.
  3. GOLIVE   GitHub: #54 marked ready and merged into Cascade-Staff main; GitHub Pages then serves Staff 3.9.3 / cs-shell-v143. Then the
              script checks that #48, #52 and #53 show as merged (WARN, not a stop, if GitHub left one open: its commits are in main).
  Any other answer stops the script with nothing changed at that step. Draft PRs are marked ready just before their merge.

Do the merges deploy anything by themselves? (as in round 5)
  DB PRs into main: only the booking site Pages workflow (static.yml) and CI; the migrations reach production only through APPLY.
  Function PRs into the sol branch: only the functions type-check workflow; the functions reach production only through DEPLOY.
  #54 into Cascade-Staff main: YES, that is the go-live.

Read-only checks after GOLIVE (the script runs them and prints them in the summary)
  - airbnb_block_gaps_v1() runs (the count of direct stays not blocked on Airbnb is printed, never the stays);
  - the job airbnb-block-alert has the schedule 20 * * * *;
  - get_missed_cleanings has 1 version; the cleaning-photos read rule names read_finance and inspect_cleaning;
  - the feed link is fetched once (never printed): a calendar file whose only text is "Not available" events, no names.
  - Ask Cassy is checked on the phone (phone check 10).

Phone checks after GOLIVE (Lloyd; reload once, close and reopen the app if the old version stays)
  1. Every role: the footer reads v3.9.3.
  2. Admin Today: no "Add a name" row once every account is named; Needs you is closed unless a pay request or a red item waits.
  3. Pay and expenses opens from Today's Pay staff tile and from More; a paid request of an earlier month shows under Paid.
  4. A cleaning report shows all its photos by group; a tap opens the viewer with zoom, Previous and Next.
  5. Pay rates: a supplies rate can be set (For: Supplies).
  6. Admin: Add payment, close it, open it again: the form is there both times.
  7. Admin: take a person off a stay, leave the screen and come back: the person is still off.
  8. Admin, on a turnover day after check-out time: Unit status shows Cleaning, then Ready can be set.
  9. Cleaner: Today shows the time the guest left once the admin has tapped Check-out; Guests on the current or next stay opens Who is staying.
 10. Ask Cassy (More > Guests and bookings): "What's low on stock?" as admin answers; a cleaner account has no Ask Cassy and #ask goes Home.
 11. Supplies: leave one extra unticked and mark ready: the cleaner reads "Short:" with its name.
 12. Cleaner: an old report and the pay page: their own photos still open.
 13. Cleaner: ask to be paid for one clean and one expense together: admin sees one request with both lines.
 14. Everyone: phone alerts, camera and meter photos, receipt scan, door page, and the app with no signal.

The owner's own step after GOLIVE (Airbnb calendar import, once)
  Airbnb > Calendar > Cascade Hideaway > Availability > Connect calendars > Connect to another website, paste the feed link, name it
  "Cascade direct stays", Add calendar. Airbnb refreshes every 3 hours.
  The feed link is in C:\Users\Lloyd\Cascade-Secrets\direct-ical-feed-link.txt; the script opens it in Notepad at the end for him.
  LAPTOP SESSION: never read, cat, print or paste that file or the link in a chat or a transcript; hand it to the owner only by opening the
  file for him (notepad), as the script does. If the secret already existed and the file is missing, the link is unknown on this laptop:
  tell the owner; rotating it (a new secret value and a new Airbnb import) is his decision.

Rollback (each part on its own; to undo everything go in reverse: Staff app, functions and the secret, sol branch, database, main)
  The summary prints every line with the exact merge commits and paths of the run's worktrees.
  1. Staff app: revert the #54 merge on Cascade-Staff main in a worktree, set the shell to cs-shell-v144 (sw.js CACHE_NAME, app.js PC_SHELL
     and the test pins), npm test, commit, push to main (Staff 3.9.2 again).
  2. Airbnb: if the feed was added there, remove "Cascade direct stays" in Airbnb first.
  3. Functions: from the run's worktree wt\site-sol-before (the sol head before this release), each existing one:
       npx.cmd --yes supabase@3.6.0 functions deploy <name> --project-ref qkgfhsdppslwunarczeq [--no-verify-jwt] --use-api
     for staff-users, upload-photo, submit-cleaning, telegram-expense, with --no-verify-jwt exactly where it was off before; and the new ones:
       npx.cmd --yes supabase@3.6.0 functions delete admin-ask-cassy | notify-airbnb-block | direct-ical --project-ref qkgfhsdppslwunarczeq
     then, if the run set it: npx.cmd --yes supabase@3.6.0 secrets unset CASCADE_ICAL_FEED_TOKEN --project-ref qkgfhsdppslwunarczeq, and
     delete C:\Users\Lloyd\Cascade-Secrets\direct-ical-feed-link.txt.
  4. Sol branch: revert the merges of #125, #121, #114, #128, #127, #123, #118 (git revert -m 1 <merge>, newest first), so the drift check stays clean.
  5. Database: the five rollback files with scripts/migrations/run-sql-on-host.sh, newest first:
       supabase/rollbacks/20270129_r6_report_photos.sql   (own begin/commit; keeps cleaning_sessions.photo_manifest and its rows)
       supabase/rollbacks/20270129_one_fee_per_stay.sql   (no begin/commit around the whole file; reports saved with fee 0 keep the 0)
       supabase/rollbacks/20270129_audit_dec22_fixes.sql  (own begin/commit; DATA LOSS: stay_staying.left_out)
       supabase/rollbacks/20270129_airbnb_block_alert.sql (no begin/commit; stops the hourly job, drops the two functions)
       supabase/rollbacks/20270128_r6_pay_history.sql     (own begin/commit; drops staff_pay_history_v1)
     Each refuses (55000) when a body is not this release's. Delete the ledger rows only if the migrations are to be applied again later.
  6. Main: revert the merges of #129, #126, #122, #120, #124 (newest first), only after the database rollback.

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not, with the rollback for what changed.
  Re-running is safe: applied migrations (ledger rows), the pushed record (or the stamped contract of an earlier run folder), functions in
  sync with this release, an existing feed secret and merged PRs are detected and skipped. A partial apply stops step 0 with the rollback files.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners, the feed token only goes to
  the owner-only folder and Supabase (the CLI's output of that set is not shown), secrets are checked by name only, and the Supabase CLI uses
  its stored login. The registered names step 0 reads are printed (as in round 5) and passed to the render gate in a run-folder file that is
  deleted right after the gate.
