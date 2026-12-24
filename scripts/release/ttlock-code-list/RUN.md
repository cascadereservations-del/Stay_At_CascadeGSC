# TTLock passcode list: one-time, read-only run (laptop Claude Code chat)

What it does: signs in to TTLock with the four secrets already set, lists the lock(s), reads EVERY page of the passcode list, counts IC cards, and answers the caller only. It cannot add, change, delete, unlock or lock (read-only allowlist in code, proven by a test).
Function: ttlock-code-list, branch claude/ttlock-code-list, full sha 060746fb31fcd868ff319a4bf6a5184c3a17c8d1 (folder supabase/functions/ttlock-code-list).

Hard limits for this run:
- Call it ONCE. Never call entry-unlock or any other function. Never press the door.
- Keep the response ONLY in the PowerShell variable and the chat. Never write it to rb-logs, any file, git, the vault, a transcript or a clipboard. No Start-Transcript, no Out-File, no Tee-Object.
- Never print the token, keys or TTLock secrets.
- Always delete the function and unset TTLOCK_TEST_TOKEN, even if a step fails (the finally block does it).

## Run (PowerShell 5.1, from the Stay_At_CascadeGSC folder; paste as one block)

```powershell
$ref = 'qkgfhsdppslwunarczeq'
$sha = '060746fb31fcd868ff319a4bf6a5184c3a17c8d1'
$env:SUPABASE_YES = 'true'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
git fetch origin claude/ttlock-code-list
if ($LASTEXITCODE -ne 0) { throw 'git fetch failed' }
git merge-base --is-ancestor $sha FETCH_HEAD
if ($LASTEXITCODE -ne 0) { throw "function commit ${sha} is not on the branch, stop" }
git diff --quiet $sha FETCH_HEAD -- supabase/functions/ttlock-code-list
if ($LASTEXITCODE -ne 0) { throw 'function files changed after the pinned commit, stop' }
git worktree add ..\ttlock-code-list $sha
if ($LASTEXITCODE -ne 0) { throw 'worktree add failed' }
Push-Location ..\ttlock-code-list
$r = $null
try {
  $t = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
  npx -y supabase@3.6.0 secrets set "TTLOCK_TEST_TOKEN=$t" --project-ref $ref | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'secrets set failed' }
  npx -y supabase@3.6.0 functions deploy ttlock-code-list --project-ref $ref --no-verify-jwt
  if ($LASTEXITCODE -ne 0) { throw 'deploy failed' }
  # The ONE call.
  $r = Invoke-RestMethod -Method Post -Uri "https://$ref.supabase.co/functions/v1/ttlock-code-list" -Headers @{ Authorization = "Bearer $t" }
  Write-Host ("ok=" + $r.ok + "  read_at_manila=" + $r.read_at_manila + "  step=" + $r.step + "  errcode=" + $r.errcode + "  errmsg=" + $r.errmsg)
  foreach ($L in $r.locks) {
    Write-Host ("Lock: " + $L.lockAlias + "  total=" + $L.total + "  pages_read=" + $L.pages_read + "  all_pages_read=" + $L.all_pages_read + "  ic_card_count=" + $L.ic_card_count)
    if ($L.error) { Write-Host ("  page error: page=" + $L.error.page + " errcode=" + $L.error.errcode + " errmsg=" + $L.error.errmsg) }
    $L.passcodes | Select-Object @{n='name';e={$_.keyboardPwdName}}, @{n='digits';e={$_.keyboardPwd}}, @{n='start (Manila)';e={$_.startManila}}, @{n='end (Manila)';e={$_.endManila}}, @{n='type';e={$_.typeName}} | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  }
}
catch {
  Write-Host ("Run stopped: " + $_.Exception.Message)
}
finally {
  npx -y supabase@3.6.0 functions delete ttlock-code-list --project-ref $ref
  npx -y supabase@3.6.0 secrets unset TTLOCK_TEST_TOKEN --project-ref $ref
  Remove-Variable t -ErrorAction SilentlyContinue
  Pop-Location
  git worktree remove --force ..\ttlock-code-list
  $fn = npx -y supabase@3.6.0 functions list --project-ref $ref | Out-String
  $sc = npx -y supabase@3.6.0 secrets list --project-ref $ref | Out-String
  if ($fn -match 'ttlock-code-list') { Write-Host 'CHECK FAILED: ttlock-code-list still deployed' } else { Write-Host 'Confirmed: ttlock-code-list deleted' }
  if ($sc -match 'TTLOCK_TEST_TOKEN') { Write-Host 'CHECK FAILED: TTLOCK_TEST_TOKEN still set' } else { Write-Host 'Confirmed: TTLOCK_TEST_TOKEN unset' }
  Remove-Variable fn, sc -ErrorAction SilentlyContinue
}
```

After the table is in the chat: `Remove-Variable r` (drops the only copy on the laptop).

## Post back in the chat
1. The table exactly as printed: name, digits, start (Manila), end (Manila), type. "no end" = permanent or endDate 0.
2. Per lock: total, pages_read, all_pages_read, ic_card_count.
3. The two "Confirmed" lines (function deleted, token unset). If either says CHECK FAILED, say so and run that one delete/unset line again by hand.
4. If ok is false: step, errcode and errmsg word for word. Do not retry with other settings and do not call again.

## Response shape (what $r holds)
```
{ ok, read_only: true, unlock_called: false, api, read_at_manila,
  // on failure only: step ('secrets'|'sign_in'|'lock_list'), http, errcode, errmsg (4+ digit runs masked), missing[], error
  locks: [ { lockAlias, total, pages_read, all_pages_read, ic_card_count, error?: {page, http, errcode, errmsg},
             passcodes: [ { keyboardPwdName, keyboardPwd, keyboardPwdType, typeName, startDate, startManila,
                            endDate, endManila ('no end' if permanent or 0), noEnd, isCustom, status, senderUsername } ] } ] }
```
Caller check answers: GET 405, no token 401, wrong token 403.
