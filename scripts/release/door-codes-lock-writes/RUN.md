# Automatic door codes on (app_settings door_codes lock_writes true): one run, right after Staff 3.11.12 is live

The owner's choice (25 Dec 00:52 Manila, answering whether to switch on now that adding and deleting codes worked on the real lock): "After 3.11.12 is live".
Run this ONLY after the door code safeguards release (migration 20270206000400, door_code_safeguards_20270206, applied with lock_writes off on its own
yes) is in the ledger: preview.sql and switch.sql refuse until it is (G STOP / ERROR "the door code safeguards ... are not in the ledger"). And only after the door-code-guest-card run finished Live: Staff 3.11.12 live, its step 7 checks passed (gc-after.sql 11 lines ok), the three codes
set on the lock by hand recorded in the app and held (adopt only). If that run stopped or was undone, do not start this one.

What changes: ONE setting, `lock_writes` false to true. `enabled` stays true and `auto_send_direct` stays false (no guest message is sent by itself).
From then on the door-codes job (every 5 minutes) may add, change and delete ONLY the passcodes it recorded itself (its own door code rows, the three
adopted ones included). It never touches a passcode it did not record (the current guest's code, the family and back-up codes), never an IC card.
Expected: no lock job, or only an ADD of the code the app made for a DIRECT or AIRBNB stay not yet checked in (owner pick 2, 25 Dec 06:15: Airbnb stays
get their code by themselves, as direct stays; the safeguards release made them as pending rows while lock_writes was off). An Airbnb stay in the next 30
days still without a code gets an owner/admin alert (airbnb_no_code), nothing on the lock.

Rules: stop at the first unexpected line and say what you saw. Keep outputs on the laptop (`rb-logs/door-codes-lock-writes`) EXCEPT the preview and
switch output: their J lines show a first name for your eyes only, so never save those two outputs to a file, git, rb-logs or the vault. Write down the
start and end time of each step. Never print a secret, a token, a door code or an unlock link. Never call entry-unlock, never press the door, never run the
TTLock API check, never open the TTLock app to change anything. PowerShell 5.1: one command per line (no `&&`).

F = `scripts/release/door-codes-lock-writes` in a worktree of `release/door-codes-lock-writes` (this branch). `$ref = 'qkgfhsdppslwunarczeq'`.
"run X" below = `scripts/migrations/run-sql-on-host.sh X`, the way the door-codes and door-code-guest-card runs did it (same host, same user).
No file here has a placeholder: run them as they are.

## 1. Before (nothing live changes)
1. `git worktree add ..\wt-lw origin/release/door-codes-lock-writes`, then in it `git rev-parse HEAD`: the full sha the main chat gave you. Otherwise stop.
2. run `F/preview.sql`. One transaction that is always rolled back (it turns lock_writes on inside it, asks the pass what it would do, throws it away).
   It must read:
   - `G ok` (any `G STOP ...`: stop and report the words)
   - `H held count` and one `H held` line per code held by hand, each `on_lock id true` (3 lines on 25 Dec; fewer only if a window has ended)
   - `Q pg_net requests queued by the pass 0`
   - `S pass answered ok true enabled true lock_writes true ...`
   - `P airbnb made by the app, pending <n>` and one `P airbnb` line per stay (owner pick 2, 25 Dec 06:15 "Build with both picks": Airbnb stays get their
     code by themselves). Write down the count. Before the switch, look in the TTLock app (look only, change nothing) that none of these stays (by first
     name and dates) already has a code set there by hand: such a stay would get a second code at switch-on. If one has: stop and report the stay hash.
   - `P made by this pass ...` (none, or a few made in the last 5 minutes)
   - no `J` line, or only `J OK   add ... direct|airbnb ... held false ... checked_in false ...` lines (one per pending code arriving later than now)
   - `A` lines: counts only (airbnb_no_code = Airbnb stays in the next 30 days without a code; alert only)
   - `N ...`: the job's last read of the lock's passcode list (count and id hash), or none: write it down
   - `V PREVIEW OK <n> job(s)`
   Anything else (`V PREVIEW STOP`, any `J STOP` line: a delete, a change, an add for an Airbnb stay or a stay already in the house): stop, nothing is
   changed. Report the J lines with the stay hash and the why only (no first name).

## 2. Switch
1. run `F/switch.sql`. It repeats every check of the preview inside one transaction and commits only if all hold. It must end with
   `S setting {"enabled": true, "lock_writes": true, "auto_send_direct": false}` and `V SWITCHED <n> job(s) expected on the next run`, with the same
   J lines as the preview (same stay hashes). Write down the `W since` value.
   An ERROR (`switch refused, nothing changed: ...`): nothing was changed; stop and report the words.
2. run `F/kick.sql` (one run now, exactly as the cron job does; or wait for the next 5-minute run), then `Start-Sleep -Seconds 30`.

## 3. After (prove it)
1. run `F/after.sql > after-1.txt`. It finds the switch time by itself. Needed:
   - at least one `R` line since the switch: `http 200 ok true lock_writes true jobs <n> done <n> failed 0` (n = the J lines of step 2.1).
     No R line yet: wait 5 minutes (the cron run) and run after.sql again; still none after 10 minutes: undo, then report.
   - `ok 1.` to `ok 7.` (7 compares the lock's passcode count and id hash, read before any add, with the last read before the switch; n/a when either
     was not read, which is normal when no add was due)
   - `C` lines: only `on_lock add direct held false` or `on_lock add airbnb held false` lines, one per J line of step 2.1, same stay hashes;
     `C deleted on the lock 0`
   - `M held by hand` lines: the same codes and windows as the H lines of step 1.2
   Any FAIL, or any other C line: run `F/undo.sql` at once, then report.
2. Run after.sql once more after the next 5-minute run (`after-2.txt`): the same, with `jobs 0` on the newer R line.

## UNDO (only when a check fails, or when the main chat says so)
run `F/undo.sql`. One change: lock_writes back to false (prints `U setting {"enabled": true, "lock_writes": false, "auto_send_direct": false} ...`).
From the next run the job writes nothing to the lock again. NOTHING on the lock is undone by it: a code the job added since the switch (after.sql C
lines, `on_lock add`) stays on the lock until its window ends, and with writes off the job will not delete it if that stay is cancelled. Name those stay
hashes in the report; the main chat decides with the owner. Never remove anything in the TTLock app yourself.

## Finish with a short summary here
Live or stopped; the start and end time of each step; the branch sha; the preview's G, Q, S, A, N and V lines and its J lines by stay hash and why only
(no first names); the switch's W and V lines; after-1 and after-2 (R lines, the 7 lines, C and M lines); what you did not check. No names, no booking ids,
no codes. Record it in the vault as usual.
