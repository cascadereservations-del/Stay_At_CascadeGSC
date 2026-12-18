# Staff 3.5.2 release

App only: cascade-staff PR #34 (claude/staff-3.5.2, head 61e9ee5) into main. No database or edge function change.

Run from this branch's checkout on the laptop:

    powershell -NoProfile -ExecutionPolicy Bypass -File "<this clone>\release\staff-3.5.2\Release-Staff352.ps1"

Step 0 only reads and runs the Staff tests in a private worktree. Step 1 waits for the typed word GOLIVE, merges #34 and waits for GitHub Pages to serve 3.5.2. Rollback to 3.5.1 is printed at the end and saved in the run folder.
