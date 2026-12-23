HANDOFF: round 6 set B, go-live 2 (Staff 3.10.0), production release
=====================================================================

When
  Only after go-live 1 (Staff 3.9.3, live since Dec 23 03:10 Manila; 3.9.4 since 09:47) is checked on the owner's phone, and after the
  first fix release (release/r7-direct-booking): step 0 stops when its ledger rows 20270131000100 and 0200 are missing, and warns when it
  ran with -KeepOldLimits (3.10.0 offers early check-in from 9:00 AM and takes 1 to 3 guests). Step 0 also checks that go-live 1 is in place
  and stops if it is not.

What it runs
  Added Dec 23: the missing cleaning report notice. Database Stay_At_CascadeGSC #149 (20270201000000, new objects only), function #150
  (release-expired-holds, updated; verify_jwt stays off), app part folded into #55 (no 3.10.1). Each active cleaner gets at most one push per
  hourly run (4:00 pm on the check-out day, 8:00 am the next day, all dates in one), 8 am to 8 pm Manila only; then only the Today card stays.
  Release-R6b.ps1 (Windows PowerShell 5.1) ships three reviewed PRs, heads pinned in the script (step 0 stops if a head moved).
  Database, Stay_At_CascadeGSC -> main (release contract r6b_server_20270129, the file r6b_server_20270129.release.json next to the script;
  the migration in ONE transaction with its ledger row):
    #130 claude/r6b-problem-pay-lines  f8f55b51  20270129000400_r6b_problem_pay_lines.sql
         staff_problem_report_v1 (new, authenticated): Report a problem saved as an open work order, so it shows on Needs you as a task;
         r6b_pay_line_stay_v1 (new, internal, no grant); staff_pay_admin_list_v1 and staff_pay_history_v1 re-created so each pay line also
         gives transport, receipt_path, checkin_date and checkout_date (every other key unchanged).
         Files: supabase/migrations/20270129000400_r6b_problem_pay_lines.sql, supabase/rollbacks/20270129_r6b_problem_pay_lines.sql,
                supabase/tests/database/r6b_problem_pay_lines.sql (step 0 checks the PR changes only these three).
  Edge function, Stay_At_CascadeGSC -> codex/cascade-waves-0-1-sol, deployed after #130 is applied, then merged:
    #131 claude/r6b-report-problem-fn  a08d31c2  report-problem   NEW, verify_jwt ON. No new secret (TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID,
         already set, are checked by name). Files: supabase/functions/report-problem/index.ts, problem.ts, problem.test.ts,
         .github/workflows/cascade-ci.yml (the deno test line), docs/architecture/edge-auth-manifest.json (the report-problem entry).
  App, Cascade-Staff #55 claude/staff-3.10.0-merges 9b074c8a -> main: Staff 3.10.0, service worker cs-shell-v145 (live now 3.9.4 /
    cs-shell-v144 at 70452ea0). The 13 approved merges, the KPIs screen without its notes, Report a problem through report-problem.
  Next to the script (all needed): PRECHECKS.sql (read-only, 13 rows: 9 stops including the md5 guards of #130, then 4 information rows; row 13
  lists the check-outs of the last 7 days with no cleaning report, which the missing-report notice will name),
  ACL-REPLAY.sql (read-only, the same file as rounds 5 and 6: production's grants for the rehearsal copy), render-gate.mjs (the render gate,
  Playwright), r6b_server_20270129.release.json (the release contract: one migration with its sha256, 7 forward checks).
  Supabase project ref qkgfhsdppslwunarczeq. The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself.

Exact command (the laptop Claude Code session runs it in its own terminal, from its own clone of branch release/r6b-3.10.0)
  powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r6b-3.10.0\Release-R6b.ps1"
  where <checkout> is the full path of the session's own checkout of the GitHub branch release/r6b-3.10.0 (an https clone of
  Stay_At_CascadeGSC: step 0 stops on an ssh remote, because the GitHub account pin works through gh's https credential).
  Optional: -SiteRepoPath "C:\full\path"   the Stay_At_CascadeGSC clone, if not found from the script's own checkout
            -StaffRepoPath "C:\full\path"  the Cascade-Staff clone, if not found by itself
            -AllowNoBrowser               ONLY if this laptop cannot have Playwright and a Chromium/Edge: then the browser tests may fail
                                          only for that reason and the render gate is skipped (said in the summary).
  Playwright: as in go-live 1 (PW_CORE / PW_CHROME found or set by the script; none found: it stops with nothing changed and prints
  npm.cmd install -g playwright-core   and   npx.cmd playwright install chromium).

GitHub account (fix from the go-live 1 run, where pushes got 403 after the gh login switched to a personal account)
  At the start the script reads the token of cascadereservations-del from gh's own store (gh auth token --user; on an older gh it switches
  gh to that account first) and sets it as GH_TOKEN for this process only; it is never printed. Every gh call and every git fetch or push
  (through gh auth git-credential) then acts as that account. Before every push and every merge it checks that GitHub answers as
  cascadereservations-del and stops if it answers as anyone else. If gh is not signed in as that account: gh auth login, then run again.

Order of the steps: 0 (read-only), then APPLY, DEPLOY, GOLIVE
  0  Read-only: tools, the GitHub account pin, Alfred over ssh, go-live 1 in place (the merges of #124 #120 #122 #126 #129 on main and of
     #118 #123 #127 #128 #114 #121 #125 on the sol branch; Cascade-Staff main 3.9.4 / cs-shell-v144 at 70452ea0, or main moved but #55 holds
     every commit of it; the ledger has go-live 1's five rows), every PR head, base, files, merge state and CI (all green), #130 merged LOCALLY
     onto main and #131 onto the sol branch, each in a private worktree (nothing pushed; a conflict stops here), the contract (sha256 of the
     migration, 7 forward checks, the rollback file, the 17 pgTAP suites present), the database state, PRECHECKS.sql, every enabled staff
     account's role and registered name, the FULL Staff test run (npm test with the Playwright browser tests; 0 failures expected) in a
     private worktree of #55, then the RENDER GATE, then report-problem (live or not, verify_jwt, drift) and the secret names.
     Step 0 ends with the steps still to do and the line  CONFIRM-ORDER: <words>  (see "Re-runs" below).
  1  PRECHECKS again, encrypted backup, restore proof, rehearsal on a copy of production (the migration, its 7 forward checks, and pgTAP
     r6b_problem_pay_lines 30, r6_pay_history 14, r6_report_photos 26, one_fee_per_stay 21, s135_pay_extras_fix 21, s94_pay_ahead 52,
     d301_pay_rates_tasks 101, midstay_clean_task 36, s81_staff_pay_push 92, s82_staff_31 101, s82_staff_31_fix 48, admin_read_models_v1 22,
     guest_message_reads 12; production is only read), restore point stamped into the contract, verify-only pre-state, then APPLY.
  2  DEPLOY.
  3  GOLIVE (waits up to 15 minutes for GitHub Pages to serve 3.10.0 / cs-shell-v145).
  Then the read-only checks after GOLIVE, the summary, the phone checks and the rollback, saved as SUMMARY-and-ROLLBACK.txt in the run
  folder (%TEMP%\cascade-release-r6b-3.10.0\<time>).

RENDER GATE (step 0; the Dec 19 lesson: the live layout did not match the mockup)
  owner, admin, finance, cleaner and supplies at 390x844 in ?demo, one full-page PNG per screen in <run folder>\render-gate, with
  RENDER-GATE.txt listing each PNG beside its board on the round 6 canvas, set B (R6Merges is the overview of the 13 merges; every PNG
  belongs to one of its rows). The folder opens in Explorer.
    owner and admin: #home (R6MTodayAdmin), #bookings (R6MTodayAdmin booking rows, R6MMore Bookings), #money, #money/review, #money/ops
      (R6MMoney), #payex (R6MPayFor), #more (R6MMore), #hub (R6MHub), #reply (R6MCassy), #reply/templates (R6MCassyTpl), #help (R6MHelp),
      #calendar/house (R6MCalendar), the guest page from the card's Edit row (R6MGuest) and its Edit (R6MGuestEdit), #kpis (R6MKpis), its
      Inventory segment (R6MKpisInv) and Admin segment (R6MKpisAdmin), and the old addresses #manage, #manage/inquiries, #manage/money,
      #manage/ops, #templates (each PNG shows where it landed)
    finance: #home, #money, #payex, #more, #help, #kpis, and the same five old addresses
    cleaner: #home (R6MCleaner), Report a problem opened from Today (R6MProblem), #calendar/house (R6MCalendar, notes to read, no Edit),
      #kpis, #more, and #reports and #payrates, which must land on Today
    supplies: #home (R6MSupplies), #stock, and #reports, #payrates, #kpis and #more, which must land on Today
  The gate shows the app's own ?demo with nothing added (run 3: demo.js answers the two pay reads itself; run 2's gate answered them with
  its own rows, which hid a broken demo row).
  It STOPS the release (exit 3, nothing changed) when: a screen of any role shows a real person's name (the registered names step 0 read
  from production, and the household names the Staff tests already forbid in the code; the demo shows only made-up names, so a real name
  on a demo screen is a name typed into the app), the word "laundry" appears (the rain tip no longer says it), "undefined", "NaN", "null",
  "Invalid Date" or "[object Object]" shows as text or in a link (run 2: "Paid in undefined 0" passed), the tab bar does not have exactly 5 tabs for owner, admin or finance (cleaner 4 and supplies 2: the
  app's own tab rule), Today shows Unit status above Coming up, an old address does not land on its new home (owner and admin: #manage ->
  #money, #manage/inquiries -> #bookings, #manage/money -> #money/review, #manage/ops -> #money/ops, #templates -> #reply/templates;
  finance never stays on a retired Manage address), or a cleaner or supplies account sent to a screen it does not have does not land on Today.
  A screen that needs a tap (guest page, its Edit, Report a problem, the KPIs segments) is listed under MISSING when the tap did not open
  it; that is not a stop: open it by hand in ?demo and compare.
  LAPTOP SESSION, BEFORE THE OWNER TYPES APPLY: compare each PNG with its board on https://claude.ai/artifact/TWeWwxzTdrz1Edd84iEZLj (the
  board name is beside each PNG in RENDER-GATE.txt) and list every difference you see, screen by screen, for the owner. If there is any
  difference, the owner decides before APPLY.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: the migration 20270129000400 in ONE transaction with its ledger row, then the 7 forward checks. The two
              pay bodies are guarded by md5 (PRECHECKS rows 7 and 8 show the same guards before anything runs: staff_pay_admin_list_v1
              ae47d0544e8a342ee7cbda9e298d530a, staff_pay_history_v1 85404cd944ad8430f59f6f2f79d1a116). No existing row changes. Staff
              3.9.4 keeps working. Then GitHub: the stamped contract is pushed to release/r6b-3.10.0 as the record ("Record: r6b server
              release applied ..."), then #130 is merged into main pinned to its reviewed head (the merge runs the booking site Pages
              workflow; no page changes).
  2. DEPLOY   Production: report-problem (new, verify_jwt on) from the local merge of #131, drift-checked. Then GitHub: #131 merged into
              codex/cascade-waves-0-1-sol (pinned head) and the function checked again against the merged sol head and its verify_jwt.
  3. GOLIVE   GitHub: #55 marked ready and merged into Cascade-Staff main; GitHub Pages then serves Staff 3.10.0 / cs-shell-v145.
  Any other answer stops the script with nothing changed at that step. Draft PRs are marked ready just before their merge.

Re-runs (fix from the go-live 1 run)
  A FINISHED step is skipped and its word is NOT asked again: APPLY is finished when the ledger row is there and #130 is merged; DEPLOY when
  report-problem is live in sync with this release and #131 is merged; GOLIVE when #55 is merged. The words of the steps still to do are
  asked in the fixed order APPLY, DEPLOY, GOLIVE, each just before its step, never DEPLOY before an unfinished APPLY. A step that is half
  done (for example applied but #130 not merged) still asks its word, for the part that is left only. Step 0 prints
     CONFIRM-ORDER: APPLY DEPLOY GOLIVE      (first run)
     CONFIRM-ORDER: DEPLOY GOLIVE            (rerun after APPLY finished)
  LAPTOP SESSION: read that line and pass the owner's words in exactly that order; type a word only after the owner typed it in your chat.

Do the merges deploy anything by themselves?
  #130 into main: only the booking site Pages workflow (static.yml) and CI; the migration reaches production only through APPLY.
  #131 into the sol branch: only the functions type-check workflow; report-problem reaches production only through DEPLOY.
  #55 into Cascade-Staff main: YES, that is the go-live.

Read-only checks after GOLIVE (the script runs them and prints them in the summary)
  - staff_problem_report_v1 is live and callable by signed-in staff;
  - the pay bodies are the set B ones (7a919ad3... / 23230bc9...);
  - how many problems were reported from the app so far (counts only);
  - report-problem live, verify_jwt on.

Phone checks after GOLIVE (Lloyd; reload once, close and reopen the app if the old version stays)
  1. Every role: the footer reads v3.10.0.
  2. Admin Today: one House list (Inbox, Money, Pay and expenses, Reports, Inventory) under Coming up and Unit status; a booking to confirm
     shows one row with Confirm (receipt matches) or Review (short).
  3. Money: one page, with Transactions to review and Ops (owner and admin); finance sees Money without those two.
  4. More: one Cassy row (Draft a reply and Templates on one page), one Help row (guides, What's new, the tour, search), Bookings beside Guests.
  5. Old Manage links land right: an old bookmark or alert to Manage opens Money; Inquiries opens Bookings; Manage Money opens Transactions to
     review; Ops opens Ops in Money; Templates opens Cassy > Templates.
  6. Calendar guest card: the notes show once, under the name, and there is one Edit row (owner and admin); the cleaner reads the notes, no Edit.
  7. Cleaner: Report a problem with a photo and "Blocks the next guest" on: it shows on admin Needs you as a task (At risk, Blocks the next
     arrival) and in the team Telegram group with the photo; close the test task on Tasks afterwards.
  8. Pay and expenses (and a waiting request on Today): each line says what it is for, e.g. "Cleaning fee - stay 12 to 15 Oct - amount",
     transport and receipts on their own lines.
  9. KPIs: no chart notes; an item over its usual amount says so on its row; Admin shows Last reading as one row; Meter checks only when needed.
 10. Cleaner: one pay button. Supplies: Tell admin what to buy, no Need supplies?.
 11. Everyone: phone alerts, camera and meter photos, receipt scan, door page, and the app with no signal.

Rollback (each part on its own; to undo everything go in this order). The summary prints every line with the exact merge commits and the
paths of the run's worktrees.
  1. Staff app: in a worktree of Cascade-Staff main, git revert -m 1 <#55 merge> (reverts every file #55 changed; list them with
     git diff --stat <merge>^1 <merge>), then set the shell to cs-shell-v146 (sw.js CACHE_NAME, app.js PC_SHELL and the test pins that
     name the shell), npm test, commit, push to main (Staff 3.9.4 again).
  2. Function: npx.cmd --yes supabase@3.6.0 functions delete report-problem --project-ref qkgfhsdppslwunarczeq
     (the 3.10.0 app, if still live, then copies the problem and opens the team group, as before).
  3. Sol branch: git revert -m 1 <#131 merge> on codex/cascade-waves-0-1-sol: removes supabase/functions/report-problem/index.ts,
     supabase/functions/report-problem/problem.ts, supabase/functions/report-problem/problem.test.ts, and takes report-problem out of
     .github/workflows/cascade-ci.yml and docs/architecture/edge-auth-manifest.json. Push to the sol branch.
  4. Database: supabase/rollbacks/20270129_r6b_problem_pay_lines.sql with scripts/migrations/run-sql-on-host.sh (own begin/commit; puts back
     the go-live 1 bodies ae47d054 / 85404cd9, drops staff_problem_report_v1 and r6b_pay_line_stay_v1; work orders already saved stay, no
     data loss; refuses with 55000 when a pay body is neither set B's nor go-live 1's). Delete the ledger row 20270129000400 only if the
     migration is to be applied again later.
  5. Main: only after the database rollback, git revert -m 1 <#130 merge> on main: removes
     supabase/migrations/20270129000400_r6b_problem_pay_lines.sql, supabase/rollbacks/20270129_r6b_problem_pay_lines.sql and
     supabase/tests/database/r6b_problem_pay_lines.sql. Push to main.
  The release record on release/r6b-3.10.0 stays (it records what was applied).

Stops
  The script stops at the first failure and prints what changed so far and what did not, with the rollback for what changed (in the order
  above). A partial apply cannot happen (one migration, one transaction). No secret is printed: the database URL and the backup passphrase
  are read only by the repo's own bash runners, the GitHub token only lives in this process's GH_TOKEN, secrets are checked by name only, and
  the Supabase CLI uses its stored login. The registered names step 0 reads are printed (as in rounds 5 and 6) and passed to the render gate
  in a run-folder file that is deleted right after the gate.
