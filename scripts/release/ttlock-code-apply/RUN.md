# TTLock passcode changes: one-time run (laptop Claude Code chat)

What it does: signs in to TTLock with the four secrets already set, finds the ONE lock by its alias, reads every passcode, checks every precondition, then (real run only) adds the new period codes one by one through the gateway, reading the list back after each, then deletes the old codes one by one, reading back after each, and finally re-reads the whole list to prove the kept codes are unchanged. It stops at the first thing that does not match.
It cannot unlock, lock, change, clear or touch IC cards (allowlist in code, proven by a test). The response and logs never carry digits.
Function: ttlock-code-apply, branch claude/ttlock-code-apply, full sha 0455b537a9220f6c354c77c9e531ff2806defe10 (folder supabase/functions/ttlock-code-apply).

Hard limits for this run:
- Two calls only: dry run first, then the real run, and the real run only if the dry run says ok. Never call entry-unlock or any other function. Never press the door.
- The digits and names live ONLY in the PowerShell variables typed below and in this chat. Never write the body or the response to rb-logs, any file, git, the vault, a transcript or a clipboard. No Start-Transcript, no Out-File, no Tee-Object, no Set-Clipboard.
- Never print the token, keys or TTLock secrets.
- Always delete the function and unset TTLOCK_TEST_TOKEN, even if a step fails (the finally block does it).
- If the real run stops part way: do NOT run again. Post the step log; the owner decides the next step.

## Fill in (in the command you run, not in this file)
Replace every <...> with the values from the owner's message: lock alias, the names to keep exactly as on the lock, one line per delete (name and current digits as on the lock), one line per add (name, digits, start and end in Manila time, on the hour, 'YYYY-MM-DD HH:00'). Add or remove lines so the lists match the changes; the block refuses to start if any <...> is left.

## Run (PowerShell 5.1, from the Stay_At_CascadeGSC folder; paste as one block)

```powershell
$ref = 'qkgfhsdppslwunarczeq'
$sha = '0455b537a9220f6c354c77c9e531ff2806defe10'
$fnName = 'ttlock-code-apply'
$lockAlias = '<LOCK_ALIAS>'
$keep = @('<KEEP_NAME_1>', '<KEEP_NAME_2>', '<KEEP_NAME_3>')
$deletes = @(
  @{ name = '<DELETE_1_NAME>'; digits = '<DELETE_1_DIGITS>' }
)
$adds = @(
  @{ name = '<ADD_1_NAME>'; digits = '<ADD_1_DIGITS>'; start_manila = '<YYYY-MM-DD HH:00>'; end_manila = '<YYYY-MM-DD HH:00>' }
)
$probe = (@($lockAlias) + $keep + @($deletes | ForEach-Object { $_.name; $_.digits }) + @($adds | ForEach-Object { $_.name; $_.digits; $_.start_manila; $_.end_manila })) -join '|'
if ($probe -match '<[A-Z0-9_: -]+>') { throw 'a <placeholder> is still in the values, stop (nothing deployed)' }
Remove-Variable probe
$env:SUPABASE_YES = 'true'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
git fetch origin claude/ttlock-code-apply
if ($LASTEXITCODE -ne 0) { throw 'git fetch failed' }
git merge-base --is-ancestor $sha FETCH_HEAD
if ($LASTEXITCODE -ne 0) { throw "function commit ${sha} is not on the branch, stop" }
git diff --quiet $sha FETCH_HEAD -- supabase/functions/ttlock-code-apply
if ($LASTEXITCODE -ne 0) { throw 'function files changed after the pinned commit, stop' }
git worktree add ..\ttlock-code-apply $sha
if ($LASTEXITCODE -ne 0) { throw 'worktree add failed' }
Push-Location ..\ttlock-code-apply
$r1 = $null
$r2 = $null
try {
  $t = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
  npx -y supabase@3.6.0 secrets set "TTLOCK_TEST_TOKEN=$t" --project-ref $ref | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'secrets set failed' }
  npx -y supabase@3.6.0 functions deploy $fnName --project-ref $ref --no-verify-jwt
  if ($LASTEXITCODE -ne 0) { throw 'deploy failed' }
  $url = "https://$ref.supabase.co/functions/v1/$fnName"
  $hdr = @{ Authorization = "Bearer $t" }
  $ct = 'application/json; charset=utf-8'

  # Call 1: dry run (reads and checks only, writes nothing).
  $b = @{ dry_run = $true; lock_alias = $lockAlias; keep = $keep; deletes = $deletes; adds = $adds } | ConvertTo-Json -Depth 5 -Compress
  $r1 = Invoke-RestMethod -Method Post -Uri $url -Headers $hdr -ContentType $ct -Body ([Text.Encoding]::UTF8.GetBytes($b))
  Remove-Variable b
  Write-Host ("DRY RUN  ok=" + $r1.ok + "  stopped_at=" + $r1.stopped_at + "  writes_made=" + $r1.writes_made + "  count_before=" + $r1.plan.count_before + "  count_expected_after=" + $r1.plan.count_expected_after)
  $r1.steps | Select-Object n, step, ok, errcode, errmsg, note | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  $r1.preconditions | Select-Object check, name, ok, found | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  Write-Host 'Would delete:'
  $r1.plan.deletes | Select-Object name, matched, start_manila, end_manila | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  Write-Host 'Would add:'
  $r1.plan.adds | Select-Object name, start_manila, end_manila | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  Write-Host 'Keep (untouched):'
  $r1.plan.keep | Select-Object name, rows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  if ($r1.ok -ne $true) { throw 'dry run not ok, stop (nothing changed on the lock)' }

  # Call 2: the real run.
  $b = @{ dry_run = $false; lock_alias = $lockAlias; keep = $keep; deletes = $deletes; adds = $adds } | ConvertTo-Json -Depth 5 -Compress
  $r2 = Invoke-RestMethod -Method Post -Uri $url -Headers $hdr -ContentType $ct -Body ([Text.Encoding]::UTF8.GetBytes($b)) -TimeoutSec 170
  Remove-Variable b
  Write-Host ("REAL RUN  ok=" + $r2.ok + "  stopped_at=" + $r2.stopped_at + "  writes_made=" + $r2.writes_made)
  $r2.steps | Select-Object n, step, name, ok, http, errcode, errmsg, error, note, on_lock_after_error, gone_after_error, start_manila, end_manila, count | Format-Table -AutoSize | Out-String -Width 250 | Write-Host
  if ($r2.final) { $r2.final | Format-List | Out-String -Width 200 | Write-Host }
}
catch {
  Write-Host ("Run stopped: " + $_.Exception.Message)
  if ($_.ErrorDetails -and $_.ErrorDetails.Message) { Write-Host ("Function answer: " + $_.ErrorDetails.Message) }
}
finally {
  npx -y supabase@3.6.0 functions delete $fnName --project-ref $ref
  npx -y supabase@3.6.0 secrets unset TTLOCK_TEST_TOKEN --project-ref $ref
  Remove-Variable t, hdr, deletes, adds, keep, lockAlias -ErrorAction SilentlyContinue
  Pop-Location
  git worktree remove --force ..\ttlock-code-apply
  $fl = npx -y supabase@3.6.0 functions list --project-ref $ref | Out-String
  $sc = npx -y supabase@3.6.0 secrets list --project-ref $ref | Out-String
  if ($fl -match 'ttlock-code-apply') { Write-Host 'CHECK FAILED: ttlock-code-apply still deployed' } else { Write-Host 'Confirmed: ttlock-code-apply deleted' }
  if ($sc -match 'TTLOCK_TEST_TOKEN') { Write-Host 'CHECK FAILED: TTLOCK_TEST_TOKEN still set' } else { Write-Host 'Confirmed: TTLOCK_TEST_TOKEN unset' }
  Remove-Variable fl, sc -ErrorAction SilentlyContinue
}
```

After the tables are in the chat: `Remove-Variable r1, r2` (the responses carry names, never digits).

## Post back in the chat
1. Dry run: ok, the preconditions table, and the Would delete / Would add / Keep tables.
2. Real run (if it ran): ok, stopped_at, writes_made, the step table as printed, and the final block (count_before, deleted, added, count_after, count_expected, keep_rows_changed, deletes_still_on_lock, adds_missing, other_rows_same).
3. The two "Confirmed" lines. If either says CHECK FAILED, say so and run that one delete/unset line again by hand.
4. If the real run stopped part way: the last step's name, errcode, errmsg, note and on_lock_after_error / gone_after_error word for word. Do not run again.

## Body (built in the PowerShell session only)
```
{ dry_run: bool, lock_alias: string, keep: [string],
  deletes: [ { name: string, digits: '4 to 9 digits' } ],
  adds:    [ { name: string, digits: '4 to 9 digits', start_manila: 'YYYY-MM-DD HH:00', end_manila: 'YYYY-MM-DD HH:00' } ] }
```
Refused with 400 (nothing read or written): digits not 4 to 9 digits, a time not 'YYYY-MM-DD HH:mm', not on the hour, end not after start, end already past, two adds with the same name or digits, a delete or add name also in keep, more than 10 changes, nothing to do.

## Response shape (no digits)
```
{ ok, dry_run, unlock_called: false, api, started_manila, lock_alias, writes_made, stopped_at?,
  steps: [ { n, step, name?, ok, http?, errcode?, errmsg? (4+ digit runs masked), error?, note?, on_lock_after_error?, gone_after_error?,
             start_manila?, end_manila?, count? } ],
  preconditions: [ { check: delete_matches_one|keep_present|add_digits_free|add_name_free, name, ok, found? } ],
  plan: { deletes: [ {name, matched, start_manila, end_manila} ], adds: [ {name, start_manila, end_manila} ], keep: [ {name, rows} ],
          count_before, count_expected_after },
  final?: { count_before, deleted, added, count_after, count_expected, keep_rows_checked, keep_rows_changed[], deletes_still_on_lock[],
            adds_missing[], other_rows_same } }
```
Steps in order: sign_in, find_lock, read_before, preconditions, add_first (+ read back), add (+ read back) per remaining add, delete (+ read back) per delete, read_after.
Caller check answers: GET 405, no token 401, wrong token 403.
