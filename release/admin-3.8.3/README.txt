HANDOFF: Staff 3.8.3 admin More grouping, production release
=============================================================

What it runs
  Release-Admin383.ps1 (Windows PowerShell 5.1) ships one reviewed PR, head pinned in the script:
    cascade-staff #39  claude/staff-3.8.1-admin-groups -> main   Staff 3.8.3 (cs-shell-v136): the admin More in five closed
                                                                   groups with closed sub groups, and the Next card dot that
                                                                   ended a line on its own. App only: no database change,
                                                                   no edge function, no secret.
  #39 is built on PR 40 (Staff screens 3.8.2) which is built on PR 41 (door 3.8.1).

Run it AFTER the door release (PR 41, 3.8.1) and the Staff screens release (PR 40, 3.8.2 / cs-shell-v134) are live.
  Step 0 stops unless cascade-staff main is at 3.8.2 / cs-shell-v134 and #39 holds every commit of main.
  If PR 40 or 41 changed after 14d1c457, the admin thread merges main into #39 and moves the pinned head first.

Exact command (the laptop Claude Code session runs it in its own terminal)
  powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\admin-3.8.3\Release-Admin383.ps1"
  where "..." is the full path of the session's own checkout of the GitHub branch release/admin-3.8.3.
  Optional: -AllowNoBrowser  only if the Staff npm test fails because Playwright Chromium is not installed.
            -StaffRepoPath "C:\full\path"  if the cascade-staff clone is not found by itself.

Order of the steps
  0  Read-only checks: tools, gh login, #39 head, base, merge state and checks, Staff main at 3.8.2 / cs-shell-v134 with
     nothing #39 lacks, the 3.8.3 pins, and the full Staff test run in a private worktree.
  1  GOLIVE: merges #39 into main and waits for GitHub Pages to serve 3.8.3.
  Then a summary and the rollback, saved as SUMMARY-and-ROLLBACK.txt in the run folder.

Confirm word and what it changes
  GOLIVE   GitHub: merges cascade-staff #39 into main. GitHub Pages serves Staff 3.8.3 / cs-shell-v136.

Rollback
  Revert the #39 merge on main in a worktree, set the shell to cs-shell-v137, npm test, commit, push to main.
  The script prints the exact commands with the merge commit filled in. (cs-shell-v135 stays reserved for the 3.8.2 rollback.)

Phone checks after go-live
  1. Footer reads v3.8.3 after one reload.
  2. Admin More shows five closed groups; opening one closes the other; each sub group opens on a tap.
  3. On the Next card, the dot before the guest tier never sits alone at the end of a line.
  4. A staff or laundry account sees its More as before.
