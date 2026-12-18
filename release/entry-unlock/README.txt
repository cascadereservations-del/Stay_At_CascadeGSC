HANDOFF: front door unlock, production release
==============================================

What it runs
  Release-EntryUnlock.ps1 (Windows PowerShell 5.1) ships three reviewed PRs, heads pinned in the script:
    Stay_At_CascadeGSC #95  claude/entry-unlock        -> main                         migration 20270119000000_entry_unlock.sql,
                                                                                         pgTAP suite (54), rollback, release contract
    Stay_At_CascadeGSC #96  claude/entry-unlock-sol    -> codex/cascade-waves-0-1-sol   the entry-unlock edge function (verify_jwt on)
    cascade-staff      #36  claude/staff-3.6.0-unlock  -> main                         Staff 3.6.0 (cs-shell-v130): Front door screen
                                                                                         and the owner's Door settings
  PRECHECKS.sql (read-only, 8 rows, every one must say ok) runs in step 0 and again in step 1. It prints counts only.
  ACL-REPLAY.sql (read-only, the same file as the stay times release) runs in step 2 so the rehearsal copy carries
  production's grants. Both files belong next to the script.

Run it AFTER the signature release (release/cleaning-alert-sig, PRs 93 and 94) has finished, so the two releases do
not overlap. This release uses ledger version 20270119000000 because the signature release uses 20270118000000.

THE UNLOCK LINKS ARE DOOR KEYS
  The script never reads, prints, saves or calls them, and it never presses the door button.
  It only checks secret NAMES (supabase secrets list, names only; the output is not shown):
    TELEGRAM_BOT_TOKEN, TELEGRAM_OWNER_CHAT_ID, and at least one door key named TTLOCK_UNLOCK_<KEY>
  Any key name works (the two already added, TTLOCK_UNLOCK_LLOYD and TTLOCK_UNLOCK_HONEY, show as "Lloyd key" and
  "Honey key"); no key or person is named in the code. TELEGRAM_OWNER_CHAT_ID replaces the earlier name
  TELEGRAM_LLOYD_CHAT_ID: if that one was added already, add the same chat id again under the new name.
  If one is missing it stops before any change and says so. Lloyd adds it himself in the Supabase dashboard
  (Project Settings > Edge Functions > Secrets). Never paste a value into a chat, a file or a command.

Exact command (the laptop Claude Code session runs it in its own terminal)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\entry-unlock\Release-EntryUnlock.ps1"
  where "..." is the full path of the session's own checkout of the GitHub branch release/entry-unlock
  (the folder that holds the release folder; the session puts its own clone path there).
  The script sets SUPABASE_YES=true and pins supabase@3.6.0 itself (3.7.0 asks a deploy confirmation).
  Optional: -AllowNoBrowser  only if the Staff npm test fails because Playwright Chromium is not installed.
            -SiteRepoPath "C:\full\path"  -StaffRepoPath "C:\full\path"  if the clones are not found by themselves.

Order of the steps
  0  Read-only checks: tools, PR heads and CI, contract and pins, Supabase login, entry-unlock not live yet,
     the secret names, database state, PRECHECKS, #96 config (verify_jwt = true), Staff pins, Staff main still
     3.5.3, and the full Staff test run.
  1  PRECHECKS again (read-only).
  2  Encrypted backup, restore proof, rehearsal on a copy (migration, 8 forward checks, pgTAP entry_unlock 54/54),
     with production's grants replayed on the copy first (ACL-REPLAY.sql, read-only, counts only).
  3  APPLY, then optional TEST or SKIP.
  4  DEPLOY, then MERGE.
  5  GOLIVE (Staff app).
  6  Full drift check (reported only), summary and rollback for each part, saved as SUMMARY-and-ROLLBACK.txt.

Confirm words, in order, and what each one changes
  1. APPLY    Production database: applies the migration in one transaction with its ledger row and 8 forward checks
              (four new tables, eight server-only functions, the front door, and the settings row owned by the one
              active owner account; no door key is given yet), then pushes the record commit "Record: entry unlock release applied ..." to #95.
              #95 is NOT merged here.
  2. TEST or SKIP  (asked only if pgTAP is installed in production)
              TEST runs the 54-assertion suite in production inside one transaction that rolls back. It uses invented
              accounts and never presses the door. SKIP, or any other answer, skips it (it passed on the copy).
  3. DEPLOY   The new edge function entry-unlock from #96, verify_jwt ON, drift-checked right after.
  4. MERGE    GitHub: merges #96 into codex/cascade-waves-0-1-sol and #95 into main, then checks the function against
              the merged sol head. Neither merge changes a live site.
  5. GOLIVE   GitHub: merges cascade-staff #36 into main. GitHub Pages serves Staff 3.6.0 / cs-shell-v130.
  Any other answer at APPLY, DEPLOY, MERGE or GOLIVE stops the script with nothing changed at that step.

What staff see after go-live
  Staff with a door key see the round Front door button, a PIN step and the result. The owner also sees Door
  settings: the registered staff (from their accounts, laundry never) with the key each holds and a Change button
  (pick a key or No key, then the owner's PIN), the Unlocks from this app list, Pause all, and the secrets check
  (Set / Not set and the host only, never the link). A button works at any hour while its person is signed in.
  Every press alerts the owner (Staff push and Telegram). Until the link page recipe is known, a press shows
  "Not opened" and opens nothing; the owner still gets the alert.

Phone checks for Lloyd after the run
  1. Staff app footer reads v3.6.0 (close and reopen the app if it still shows 3.5.3).
  2. More > Front door > Door settings: the registered staff are listed and each key shows Set.
     Tap Change on each person who should open the door, pick their key, enter your PIN. Nobody has a key until then.
  3. One press: the result reads "Not opened", and the push and the Telegram alert arrive.
  4. Each person given a key signs in on their phone and sees their button.

Why this order, and the rollback order
  The function needs the database objects, so the database goes first. The Staff screen calls the function, so the
  Staff app goes live last. A rollback goes the other way: Staff app first, then the function (delete it, or leave it:
  it refuses anyone without a grant and Pause all stops every press), then the database rollback file
  supabase/rollbacks/20270119_entry_unlock.sql (drops the eight functions; the tables and the press log stay).

Stops and re-runs
  The script stops at the first failure and prints what changed so far and what did not.
  Re-running is safe: an applied migration (ledger row), a pushed record commit, a function already in sync with #96
  and merged PRs are detected and skipped. If a PR head moves after review, it stops before merging.
  No secret is printed: the database URL and the backup passphrase are read only by the repo's own bash runners,
  and the function secrets are checked by name only.
