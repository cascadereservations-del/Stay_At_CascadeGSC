HANDOFF: first fixes of the second app audit (direct booking, Cassy, booking site, guest guide), production release
==================================================================================================================

What it runs
  Release-R7.ps1 (Windows PowerShell 5.1) ships eight reviewed PRs, heads pinned in the script (step 0 stops if a head moved).
  Database, Stay_At_CascadeGSC -> main (release contract r7_direct_booking_20270131, next to the script; each migration in ONE transaction):
    #141 20270131000100  a booking note stays a note; only a note marked "Request:" shows as something to prepare
    #142 20270131000200  a direct booking keeps everyone's name and its deposit; the guest page and the admin's request row show both
    #146 20270131000300  the booking settings: 9:00 AM is the earliest a guest can ask for (PHP 500), 3 guests at most
  Edge functions, Stay_At_CascadeGSC -> codex/cascade-waves-0-1-sol, deployed after the database, then merged:
    #143 submit-booking, upload-booking-receipt, guest-access, guest-intake, telegram-expense, daily-digest
    #145 Cassy and guest messages say what the booking site says; the on-ground name and number come only from the app's settings
    #147 Cassy says up to 3 guests, children included
    Shared files changed, so these go out again too: staff-guest-details, guest-messages, messenger-concierge (and its canary when live),
    telegram-cassy, guest-reply-draft, staff-reply-context, airbnb-email-sync, release-expired-holds. No new function, no new secret.
  Booking site: #144 -> main (GitHub Pages). Guest guide: Welcome-To-Cascades- #8 -> main (GitHub Pages).
  The Staff app is not in it. Staff 3.10.0 comes after: see NEXT-3.10.0.txt.
  Next to the script (all needed): PRECHECKS.sql (read-only, 14 rows), ACL-REPLAY.sql (read-only, the same file as rounds 5 and 6), the two
  .release.json contracts (with and without the limits).

Exact command (the laptop Claude Code session runs it in its own terminal, from its own https clone at branch release/r7-direct-booking)
  1. Read-only first. Changes nothing, asks nothing:
     powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r7-direct-booking\Release-R7.ps1" -CheckOnly
  2. The release:
     powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r7-direct-booking\Release-R7.ps1"
  <checkout> is the full path of the session's own checkout. Optional: -SiteRepoPath "C:\full\path" when the clone is not found by itself.
  -KeepOldLimits leaves out #146 and #147 (12 noon earliest, Cassy's "3 adults, or 2 adults with 2 children"). ONLY when the owner says so,
  and then on every run of this release.

LAPTOP SESSION: what to tell the owner, and when
  - After -CheckOnly: the audit's five live checks in plain words (PRECHECKS rows 1 to 5), above all row 3: how many past direct bookings need
    their deposit added by hand. If row 1 stops the run: the owner or an admin fills the on-ground name and mobile in the app
    (Templates, House details), then run again.
  - Before each word: what that step changes (the script prints it). Type APPLY, DEPLOY or GOLIVE into the script only after the owner typed
    that word in your chat. Any other answer: stop.
  - Stop at the first failure and show the owner the STOPPED line. Nothing is retried around a stop.

Order of the steps
  0  Read-only: tools, the GitHub account pin (cascadereservations-del), Alfred over ssh, every PR head, base, merge state and CI, all PRs merged
     LOCALLY in private worktrees, the contract (sha256 of each migration), the database state, PRECHECKS.sql, every function's version,
     verify_jwt and drift. Ends with the steps still to do and the line CONFIRM-ORDER.
  1  APPLY    PRECHECKS again, encrypted backup, restore proof, rehearsal on a copy of production (the migrations, 15 forward checks, 8 pgTAP
              suites), then the word, then production, the forward checks, the record pushed to this branch, #141 #142 #146 merged into main.
  2  DEPLOY   the functions one by one, each checked byte for byte and with the verify_jwt it had, then #143 #145 #147 merged and checked again.
  3  GOLIVE   #144 then #8 merged; waits up to 15 minutes for GitHub Pages to serve both.
  Then the summary, the phone checks and the rollback, saved as SUMMARY-and-ROLLBACK.txt in the run folder (%TEMP%\cascade-release-r7\<time>).

Safe to stop in between: after APPLY or after DEPLOY the parts still on the earlier version keep taking bookings and receipts (tested both ways).
Re-runs: a FINISHED step is skipped and its word is not asked again; a half-finished step asks its word for the part that is left.

Left by hand (the script lists them again at the end)
  - Past direct bookings from PRECHECKS row 3: add each deposit in the app.
  - The e-mail relay script is not in the repository: check that its booking e-mail still shows the private page link (status_url).
  - Cassy's golden set (messenger-concierge/golden-run.ts, focus set) after DEPLOY, when its keys are set on the laptop.

Still open with the owner, NOT in this release: the lost key card fee, who receives the ID photos, and the drinking water line.

How it was tested (Dec 23, in the cloud, nothing live)
  The whole script ran against a copy: first run to the end; a rerun when finished (no word asked); a function deploy that fails half way and the
  resume; a wrong word; -KeepOldLimits; a partial apply (stops). PowerShell 7 there, so 5.1 on the laptop is its first real 5.1 run: -CheckOnly
  first shows that. Site, functions and database together: 65 of 65 direct booking checks.
