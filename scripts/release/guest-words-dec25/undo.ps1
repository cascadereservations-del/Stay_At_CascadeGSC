# undo.ps1: guest-words-dec25 undo. Windows PowerShell 5.1. Puts the 11 functions back to the base code (codex/cascade-waves-0-1-sol at d5a1de72,
# what was live before the release) and, if PR 179 was merged, reverts that merge on the functions branch so the branch matches live again.
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<this folder>\undo.ps1"                       (all 11, guest-messages first)
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<this folder>\undo.ps1" -Only "a,b" -Reason "<why>"   (release.ps1 calls it this way)
# Order: the guest-facing ones first (guest-messages, messenger-concierge), the canary last. Same sign-in flags as the release (gw-functions.json).
# No database change. Nothing is sent to anyone. Never prints a secret.
param(
  [string]$Only = '',
  [string]$Reason = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Here = $PSScriptRoot
$Cfg = Get-Content -Raw -Path (Join-Path $Here 'gw-functions.json') | ConvertFrom-Json
$Ref = $Cfg.project_ref
$Repo = $Cfg.repo
$BaseSha = $Cfg.base_sha
$HeadSha = $Cfg.head_sha
$BaseBranch = $Cfg.base_branch
$Owner = 'cascadereservations-del'
$RelRoot = ((& git -C $Here rev-parse --show-toplevel | Out-String).Trim()) -replace '/', '\'
$Parent = Split-Path $RelRoot -Parent
$WtBase = Join-Path $Parent 'wt-gw-base'
$WtSol = Join-Path $Parent 'wt-gw-undo-sol'
$LogDir = Join-Path $Parent 'rb-logs\guest-words-dec25'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$LogFile = Join-Path $LogDir ('undo-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
$bad = 0

function Log([string]$s) { $line = (Get-Date -Format 'HH:mm:ss') + ' ' + $s; Write-Host $line; Add-Content -Path $LogFile -Value $line -Encoding UTF8 }
$Supa = @('supabase')
if (-not (Get-Command supabase -ErrorAction SilentlyContinue)) { $Supa = @('npx', '--yes', 'supabase@latest') }
function Supa([string[]]$a) { $all = @($Supa) + $a; & $all[0] $all[1..($all.Count - 1)] }

Log ('guest-words-dec25 UNDO. Reason: ' + $(if ($Reason) { $Reason } else { '(run by hand)' }))
$tok = (& gh auth token --user $Owner | Out-String).Trim()
if ($tok) { $env:GH_TOKEN = $tok } else { Log ('note    no GitHub sign-in for ' + $Owner + ': the functions are put back, the merge revert (if needed) is left for the coordinator') }
Remove-Variable tok

# The base worktree, at the base, clean (made fresh if missing)
& git -C $RelRoot fetch --quiet origin $BaseBranch
if (-not (Test-Path $WtBase)) { & git -C $RelRoot worktree add --detach $WtBase $BaseSha }
$h = (& git -C $WtBase rev-parse HEAD | Out-String).Trim()
$dirty = (& git -C $WtBase status --porcelain | Out-String).Trim()
if ($h -ne $BaseSha -or $dirty) { Log ('STOP: ' + $WtBase + ' is at ' + $h + $(if ($dirty) { ' with local changes' } else { '' }) + ', expected a clean ' + $BaseSha + '. Remove it (git worktree remove --force) and run undo.ps1 again.'); exit 1 }
Log ('ok      undo deploys from ' + $WtBase + ' at ' + $BaseSha)

# Which functions, in which order: given (release.ps1 passes the deployed ones, last first), else all 11 in reverse release order
$all = @($Cfg.deploy_order | ForEach-Object { $_.slug })
[array]::Reverse($all)
if ($Only) { $list = @($Only.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) } else { $list = $all }
foreach ($s in $list) { if (-not ($all -contains $s)) { Log ('STOP: ' + $s + ' is not a function of this release'); exit 1 } }
Log ('undo order: ' + ($list -join ', '))

Push-Location $WtBase
try {
  foreach ($s in $list) {
    $f = $Cfg.deploy_order | Where-Object { $_.slug -eq $s }
    $a = @('functions', 'deploy', $s, '--project-ref', $Ref, '--use-api', '--yes')
    if (-not $f.verify_jwt) { $a += '--no-verify-jwt' }
    Log ('-- deploy ' + $s + ' from the base')
    $lines = @(Supa $a | ForEach-Object { ([string]$_).TrimEnd([char]13) })
    $code = $LASTEXITCODE
    foreach ($l in $lines) { Log ('   ' + $l) }
    if ($code -ne 0) {
      # one more try: an undo must not stop half way on a passing network fault
      Log ('   failed (exit ' + $code + '), trying once more in 20 s')
      Start-Sleep -Seconds 20
      $lines = @(Supa $a | ForEach-Object { ([string]$_).TrimEnd([char]13) })
      $code = $LASTEXITCODE
      foreach ($l in $lines) { Log ('   ' + $l) }
      if ($code -ne 0) { Log ('NOT OK  ' + $s + ' could not be put back (exit ' + $code + '): go on with the others, then tell the coordinator'); $bad = 1 }
    }
  }
} finally { Pop-Location }

# Prove it: live code is the base again, sign-in settings as before
$lines = @(& node (Join-Path $Here 'gw-check.mjs') live --repo $WtBase --ref $BaseSha --only ($list -join ',') --jwt --coverage | ForEach-Object { ([string]$_).TrimEnd([char]13) })
foreach ($l in $lines) { Log ('   ' + $l) }
if (-not ($lines -contains 'GW CHECK OK')) { Log 'NOT OK  the live code is not the base for every function above'; $bad = 1 } else { Log 'ok      the functions are the base code again' }

# The functions branch: if PR 179 was merged, revert that merge (merge commit, first parent kept), so the branch matches what is live
& git -C $RelRoot fetch --quiet origin $BaseBranch
$sol = (& git -C $RelRoot rev-parse ('origin/' + $BaseBranch) | Out-String).Trim()
& git -C $RelRoot merge-base --is-ancestor $HeadSha $sol
if ($LASTEXITCODE -eq 0) {
  $merge = $null
  foreach ($c in @(& git -C $RelRoot rev-list --merges --ancestry-path ($HeadSha + '..' + $sol))) {
    $parents = (& git -C $RelRoot rev-list --parents -n 1 $c | Out-String).Trim().Split(' ')
    if ($parents.Count -ge 3 -and $parents[2] -eq $HeadSha) { $merge = $c }
  }
  if (-not $merge) { Log ('NOT OK  PR 179 is in ' + $BaseBranch + ' but its merge commit was not found: revert it by hand'); $bad = 1 }
  elseif (-not $env:GH_TOKEN) { Log ('NOT OK  merge ' + $merge + ' still on ' + $BaseBranch + ' (no GitHub sign-in here): the coordinator reverts it'); $bad = 1 }
  else {
    if (Test-Path $WtSol) { & git -C $RelRoot worktree remove --force $WtSol }
    & git -C $RelRoot worktree add --quiet -B undo/guest-words-dec25 $WtSol $sol
    & git -C $WtSol revert -m 1 --no-edit $merge
    if ($LASTEXITCODE -ne 0) { Log ('NOT OK  git revert of ' + $merge + ' did not apply cleanly: left in ' + $WtSol + ' for the coordinator'); $bad = 1 }
    else {
      & git -C $WtSol commit --amend -m ('Undo guest-words-dec25: revert the merge of PR 179 (' + $merge.Substring(0, 8) + '), live functions are the base again') -m ('Reason: ' + $(if ($Reason) { $Reason } else { 'run by hand' })) -m 'Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>'
      & git -C $WtSol push origin ('HEAD:' + $BaseBranch)
      if ($LASTEXITCODE -ne 0) { Log ('NOT OK  the revert could not be pushed to ' + $BaseBranch + ' (it moved?): the revert commit waits in ' + $WtSol); $bad = 1 }
      else {
        $new = (& git -C $WtSol rev-parse HEAD | Out-String).Trim()
        & git -C $WtSol diff --quiet $new $BaseSha -- supabase/functions/_shared/cascade-core/facts.ts supabase/functions/guest-messages
        if ($LASTEXITCODE -eq 0) { Log ('ok      ' + $BaseBranch + ' at ' + $new + ': the release files are the base again') } else { Log ('NOT OK  ' + $BaseBranch + ' at ' + $new + ' still differs from the base in the release files'); $bad = 1 }
      }
    }
  }
} else { Log ('ok      PR 179 was not merged into ' + $BaseBranch + ': nothing to revert there') }

if ($bad) { Log 'UNDO NOT COMPLETE: see the NOT OK lines above.'; exit 1 }
Log 'UNDO DONE: the 11 functions (or the ones named) are the base code, and the functions branch matches.'
exit 0
