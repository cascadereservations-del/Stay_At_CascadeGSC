HANDOFF: the door works out of the box + staff door switch, production release
===========================================================================

What it runs
  Release-EntryDefaultKeys.ps1 (Windows PowerShell 5.1) ships three reviewed PRs, heads pinned in the script:
    Stay_At_CascadeGSC #98  claude/entry-default-keys      -> main                         migration 20270121000000_entry_default_keys.sql,
                                                                                             pgTAP (entry_default_keys 34, entry_unlock 54), rollback, contract
    Stay_At_CascadeGSC #99  claude/entry-default-keys-sol  -> codex/cascade-waves-0-1-sol   entry-unlock update: the staff switch action, staff_on, can_switch
    cascade-staff      #41  claude/staff-door-today        -> main                         Staff 3.8.1 (cs-shell-v132): navy Front door card on Today,
                                                                                             Staff door access switch for owner and admin
  PRECHECKS.sql (read-only, 9 rows, every one must say ok) runs in step 0 and again in step 1. It prints counts only.
  ACL-REPLAY.sql (read-only, the same file as the entry unlock release) runs in step 2 so the rehearsal copy carries production's grants.

Run it FIRST, before the Staff screens release (cascade-staff #40) and the admin groups release (#39): the owner's order is door, then
Staff screens, then admin. Those two PRs must move to 3.8.2 / 3.8.3 and rebase on Staff 3.8.1 after this one is live.

What changes for people
  Owner (Dec 18): the door must not stay hidden until someone gives a key, and owner and admin can switch staff door access off any time.
  - Every active cleaner account gets the honey key, and every active owner and admin account the lloyd key, by role (no names, no setup step).
    Laundry never has a key. A key the owner sets on Door settings for a person still wins, and "No key" set there sticks.
  - Staff door access switch (owner and admin, on the door screen): on by default. Off works at once; staff then see no door card and the
    server refuses their unlock. On again needs the PIN.
  - Unchanged: the PIN on every press and the alert to the owner on every unlock (Staff push and Telegram), Pause all, the rate limit.
  - The door button: after the PIN, the phone opens that key's saved door page (TTLock link from Supabase secrets); the person taps Unlock there.
    The page opens inside the app (full-screen sheet with Close) when the TTLock site allows framing; the function checks the site's root page
    headers only. If the site does not allow it, the page opens in the browser instead.
    The server hands the link only to that signed-in key holder for that one press. It is never logged, stored in the app or put in an alert.
    The owner still gets "Front door page opened" each time. The staff switch off stops staff presses before any link is handed over.

THE UNLOCK LINKS ARE DOOR KEYS
  The script never reads, prints, saves or calls them, and it never presses the door button. It only checks secret NAMES
  (supabase secrets list, names only; the output is not shown): TELEGRAM_BOT_TOKEN, TELEGRAM_FINANCE_CHAT_ID and at least one
  TTLOCK_UNLOCK_<KEY>. Never paste a value into a chat, a file or a command.

Exact command (the laptop Claude Code session runs it in its own terminal)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\entry-default-keys\Release-EntryDefaultKeys.ps1"
  where "..." is the full path of the session's own checkout of the GitHub branch release/entry-default-keys.
  The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself.
  Optional: -AllowNoBrowser  only if the Staff npm test fails because Playwright Chromium is not installed.
            -SiteRepoPath "C:\full\path"  -StaffRepoPath "C:\full\path"  if the clones are not found by themselves.

Order of the steps
  0  Read-only checks: tools, PR heads and CI, contract and pins, Supabase login, entry-unlock live with verify_jwt on and in sync with the
     sol branch (the version this release replaces), the secret names, database state, PRECHECKS, #99 config, Staff pins, Staff main still
     3.8.0, and the full Staff test run.
  1  PRECHECKS again (read-only).
  2  Encrypted backup, restore proof, rehearsal on a copy (migration, 6 forward checks, pgTAP entry_default_keys 34/34 and entry_unlock 54/54),
     with production's grants replayed on the copy first.
  3  APPLY, then optional TEST or SKIP.
  4  DEPLOY, then MERGE.
  5  GOLIVE (Staff app).
  6  Full drift check (reported only), summary and rollback for each part, saved as SUMMARY-and-ROLLBACK.txt.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: the migration in one transaction with its ledger row and 6 forward checks, then the record commit
              "Record: entry default keys release applied ..." on #98 (not merged here). From this moment the live Staff 3.8.0 already
              shows the door button to the cleaner, owner and admin accounts.
  2. TEST or SKIP  (asked only if pgTAP is installed in production) runs the 34-assertion suite in one transaction that rolls back.
  3. DEPLOY   entry-unlock updated from #99, verify_jwt ON, drift-checked right after.
  4. MERGE    GitHub: merges #99 into codex/cascade-waves-0-1-sol and #98 into main. Neither merge changes a live site.
  5. GOLIVE   GitHub: merges cascade-staff #41 into main. GitHub Pages serves Staff 3.8.1 / cs-shell-v132.
  Any other answer at APPLY, DEPLOY, MERGE or GOLIVE stops the script with nothing changed at that step.

Phone checks for Lloyd after the run
  1. Staff app footer reads v3.8.1 (close and reopen the app if it still shows 3.8.0).
  2. Your Today shows the navy Front door card; on the door screen the Staff door access switch reads On.
  3. The cleaner account, signed in, sees the Front door card with no setup step. Laundry sees none.
  4. One press: PIN, then the door page opens; tap Unlock there. The push and the Telegram alert "Front door page opened" arrive.
  5. Switch staff door access Off, then On again (PIN asked). While Off, the cleaner sees no door card.

Rollback order: Staff app first (revert the #41 merge), then the function (redeploy entry-unlock from the sol head before #99; the script
prints the exact folder), then the database (supabase/rollbacks/20270121_entry_default_keys.sql: puts back the entry unlock functions and
drops the switch columns, entry_default_keys and the new functions; owner-set keys and the press log stay).

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not. Re-running is safe: an applied migration, a pushed
  record commit, a function already in sync with #99 and merged PRs are detected and skipped. If a PR head moves after review, it stops.
