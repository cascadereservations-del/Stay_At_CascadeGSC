# Release-Staff352.ps1
# Production release of Staff 3.5.2 (cs-shell-v128): guest request box with the type field first and 3 smart suggestions,
# the tour once per phone, Day sheet stay cards with the guest photo, Unit ready with a small sparkle, Shortcuts and More
# grouped by the 8 kinds with one icon colour per kind, early check-in / late check-out ("fee due") and extra bed (free,
# to prepare) as request options.
#
# Run (by the laptop Claude Code session, from its own checkout of release/staff-3.5.2):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<clone>\release\staff-3.5.2\Release-Staff352.ps1"
#
# What ships:
#   cascade-staff #34  claude/staff-3.5.2 -> main   Staff 3.5.2 (cs-shell-v128), already bumped on the branch
# No database change and no edge function change: 3.5.2 calls only RPCs that 3.5.1 already calls.
#
# Steps:
#   0. Read-only: tools, the cascade-staff clone, #34 head and merge state, the 3.5.2 pins, main still at 3.5.1,
#      and the full Staff test run in a private worktree (nothing pushed).
#   1. Merge cascade-staff #34 into main, then wait for GitHub Pages to serve 3.5.2.          [types GOLIVE]
# Ends with a summary, the hand checks and the exact rollback commands (also saved in the run folder).
# Re-running after a stop is safe: a merged #34 is detected and skipped.

param(
  # Your clone of github.com/cascadereservations-del/cascade-staff. Empty: found by its GitHub remote in the usual folders.
  [string]$StaffRepoPath = '',
  # Worktrees and logs for this run. Default: the folder cascade-release-staff352 in %TEMP%, one subfolder per run.
  [string]$WorkRoot = '',
  [string]$LiveAppUrl = 'https://cascadereservations-del.github.io/Cascade-Staff/',
  # Only if npm test fails on "a real browser is available" because Playwright Chromium is not installed on this laptop.
  [switch]$AllowNoBrowser
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# ---- pinned release facts (from the reviewed PR, 2026-12-18) -------------------------------------------------------------
$StaffSlug = 'cascadereservations-del/cascade-staff'
$Pr34 = 34; $Pr34Branch = 'claude/staff-3.5.2'; $Pr34Head = '61e9ee56f67ec5273431a57bc43b7ad7f56decb6'
$AppLive = '3.5.1'; $ShellLive = 'cs-shell-v127'; $AppTo = '3.5.2'; $ShellTo = 'cs-shell-v128'

# ---- output and stopping --------------------------------------------------------------------------------------------------
$script:Changed = New-Object System.Collections.ArrayList
$script:Rollback = New-Object System.Collections.ArrayList
$script:Transcript = $false
function Say([string]$t) { Write-Host ''; Write-Host ('== ' + $t) -ForegroundColor Cyan }
function Ok([string]$t) { Write-Host ('   OK    ' + $t) -ForegroundColor Green }
function Info([string]$t) { Write-Host ('   ' + $t) }
function Warn([string]$t) { Write-Host ('   WARN  ' + $t) -ForegroundColor Yellow }
function Add-Changed([string]$t) { [void]$script:Changed.Add($t); Write-Host ('   DONE  ' + $t) -ForegroundColor Green }
function Show-State {
  Write-Host ''
  if ($script:Changed.Count -eq 0) {
    Write-Host 'Changed by this run: nothing. Production, GitHub and your branches are as they were (only the run folder and its private worktrees were made).' -ForegroundColor Yellow
  } else {
    Write-Host 'Changed by this run (not undone):' -ForegroundColor Yellow
    foreach ($c in $script:Changed) { Write-Host ('   - ' + $c) -ForegroundColor Yellow }
    Write-Host 'Everything not listed above was NOT changed.' -ForegroundColor Yellow
  }
}
function Stop-Here([string]$t) {
  Write-Host ''
  Write-Host ('STOPPED: ' + $t) -ForegroundColor Red
  Show-State
  if ($script:Rollback.Count -gt 0) {
    Write-Host ''
    Write-Host 'Rollback for what was changed (run only if you want to undo it):' -ForegroundColor Yellow
    foreach ($l in $script:Rollback) { Write-Host ('   ' + $l) }
  }
  Write-Host ''
  Write-Host 'Fix the item above and run the script again; finished steps are detected and skipped.' -ForegroundColor Red
  if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
  exit 1
}
function Confirm-Word([string]$word, [string]$what) {
  Write-Host ''
  Write-Host ('   NEXT (changes ' + $what + ')') -ForegroundColor Magenta
  $a = Read-Host ('   Type ' + $word + ' to go ahead, anything else to stop')
  if ($a -cne $word) { Stop-Here ('You did not type ' + $word + ', so this was not done: ' + $what + '.') }
}
function Get-Prop($o, [string]$name) {
  if ($null -eq $o) { return $null }
  $p = $o.PSObject.Properties[$name]
  if ($null -eq $p) { return $null }
  return $p.Value
}
function Write-Utf8([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text.Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
}
function To-BashPath([string]$p) {
  $full = [IO.Path]::GetFullPath($p)
  if ($full -match '^([A-Za-z]):\\(.*)$') { return '/' + $Matches[1].ToLower() + '/' + ($Matches[2] -replace '\\', '/') }
  return ($full -replace '\\', '/')
}
function Fwd([string]$p) { return ([IO.Path]::GetFullPath($p) -replace '\\', '/') }

# Runs a native program. Output is shown (or captured with -Capture); $LASTEXITCODE is checked; the first failure stops the run.
function Invoke-Native {
  param([string]$Label, [string]$Exe, [string[]]$ArgList, [switch]$Capture, [int[]]$OkCodes = @(0), [string]$LogFile = '')
  $out = @()
  if ($Capture) { $out = @(& $Exe @ArgList) } else { & $Exe @ArgList | Out-Host }
  $code = $LASTEXITCODE
  $global:LASTEXITCODE = 0
  if ($LogFile -ne '') { Write-Utf8 $LogFile (($out | ForEach-Object { [string]$_ }) -join "`n") }
  if ($OkCodes -notcontains $code) {
    if ($Capture) { foreach ($l in ($out | Select-Object -Last 25)) { Write-Host ('   | ' + $l) } }
    Stop-Here ($Label + ' failed (exit code ' + $code + ').')
  }
  return @{ Code = $code; Out = $out }
}
function Git {
  param([string]$Repo, [string[]]$GitArgs, [switch]$Capture, [int[]]$OkCodes = @(0), [string]$Label = '')
  $all = @('-c', 'safe.directory=*', '-c', 'core.autocrlf=false', '-C', $Repo) + $GitArgs
  if ($Label -eq '') { $Label = 'git ' + ($GitArgs -join ' ') }
  return (Invoke-Native -Label $Label -Exe 'git.exe' -ArgList $all -Capture:$Capture -OkCodes $OkCodes)
}
function Get-Pr([string]$slug, [int]$n) {
  $r = Invoke-Native -Label ('gh pr view ' + $n) -Exe 'gh' -ArgList @('pr', 'view', [string]$n, '--repo', $slug, '--json',
    'number,state,isDraft,headRefOid,headRefName,baseRefName,mergeable,mergeCommit,statusCheckRollup') -Capture
  return (($r.Out -join "`n") | ConvertFrom-Json)
}
# 'ok', 'none' (no checks), or stops on a red or unfinished check.
function Assert-PrChecks($pr, [string]$label) {
  $roll = Get-Prop $pr 'statusCheckRollup'
  if ($null -eq $roll) { return 'none' }
  $items = @($roll | Where-Object { $null -ne $_ })
  if ($items.Count -eq 0) { return 'none' }
  $bad = @(); $wait = @()
  foreach ($c in $items) {
    $name = Get-Prop $c 'name'; if (-not $name) { $name = Get-Prop $c 'context' }
    $concl = [string](Get-Prop $c 'conclusion'); $state = [string](Get-Prop $c 'state'); $status = [string](Get-Prop $c 'status')
    $res = 'PENDING'
    if ($concl -ne '') { $res = $concl } elseif ($state -ne '') { $res = $state }
    if ($status -ne '' -and $status -ne 'COMPLETED' -and $concl -eq '') { $res = 'PENDING' }
    $u = $res.ToUpper()
    if ($u -eq 'SUCCESS' -or $u -eq 'NEUTRAL' -or $u -eq 'SKIPPED') { continue }
    if ($u -eq 'PENDING' -or $u -eq 'QUEUED' -or $u -eq 'IN_PROGRESS' -or $u -eq 'EXPECTED' -or $u -eq 'WAITING') { $wait += [string]$name; continue }
    $bad += ([string]$name + ' (' + $res + ')')
  }
  if ($bad.Count -gt 0) { Stop-Here ($label + ': GitHub checks are red: ' + ($bad -join ', ') + '. Get them green first.') }
  if ($wait.Count -gt 0) { Stop-Here ($label + ': GitHub checks have not finished: ' + ($wait -join ', ') + '. Wait for them and run again.') }
  return 'ok'
}
# A PR head may be the pinned commit, or the pinned commit plus only commits this script makes (subjects listed).
function Assert-Head([string]$repo, [string]$label, [string]$head, [string]$pinned, [string[]]$ownSubjects) {
  if ($head -eq $pinned) { return 'pinned' }
  $r = Git -Repo $repo -GitArgs @('merge-base', '--is-ancestor', $pinned, $head) -OkCodes @(0, 1) -Label 'git merge-base'
  if ($r.Code -ne 0) { Stop-Here ($label + ' head moved to ' + $head + ' (reviewed: ' + $pinned + '). Someone changed the PR after review; check it first.') }
  $subs = @((Git -Repo $repo -GitArgs @('log', '--format=%s', ($pinned + '..' + $head)) -Capture).Out)
  foreach ($s in $subs) {
    $mine = $false
    foreach ($o in $ownSubjects) { if (([string]$s).StartsWith($o)) { $mine = $true } }
    if (-not $mine) { Stop-Here ($label + ' has a commit after review that this script did not make: "' + $s + '". Check it first.') }
  }
  return 'resumed'
}
function Get-RemoteName([string]$repo, [string]$name) {
  $r = Git -Repo $repo -GitArgs @('remote', '-v') -Capture
  foreach ($line in @($r.Out)) {
    if (([string]$line) -match ('^(\S+)\s+\S*[/:]' + [regex]::Escape($name) + '(\.git)?\s+\(push\)')) { return $Matches[1] }
  }
  Stop-Here ('The clone ' + $repo + ' has no remote that points at ' + $name + ' on GitHub.')
}
function Find-Clones([string]$repoName) {
  $roots = @(
    @{ P = 'C:\Users\Lloyd\Claude\Projects'; D = 4 }, @{ P = 'D:\Claude'; D = 4 },
    @{ P = (Join-Path $env:USERPROFILE 'Documents\GitHub'); D = 2 }, @{ P = (Join-Path $env:USERPROFILE 'source\repos'); D = 2 },
    @{ P = (Join-Path $env:USERPROFILE 'Claude'); D = 2 }, @{ P = 'D:\'; D = 2 })
  $seen = @{}; $hits = @()
  foreach ($root in $roots) {
    if (-not (Test-Path -LiteralPath $root.P)) { continue }
    $gits = Get-ChildItem -LiteralPath $root.P -Recurse -Depth $root.D -Force -Filter '.git' -ErrorAction SilentlyContinue
    foreach ($g in $gits) {
      if (-not $g.PSIsContainer) { continue }   # a .git FILE is a worktree, not a clone
      $p = $g.Parent.FullName
      if ($seen.ContainsKey($p)) { continue }
      $seen[$p] = $true
      $out = & git.exe -c safe.directory=* -C $p remote -v
      $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
      if ($code -eq 0 -and ([string]($out -join ' ')) -match ('[/:]' + [regex]::Escape($repoName) + '(\.git)?(\s|$)')) { $hits += $p }
    }
  }
  return ,$hits
}
function Pick-Clone([string]$given, [string]$repoName, [string]$paramName) {
  if ($given -ne '') {
    if (-not (Test-Path -LiteralPath (Join-Path $given '.git'))) { Stop-Here ($given + ' is not a git clone.') }
    return (Resolve-Path -LiteralPath $given).Path
  }
  $found = Find-Clones $repoName
  $list = @($found | Where-Object { $_ })
  if ($list.Count -eq 0) { Stop-Here ('No clone of ' + $repoName + ' was found. Pass its folder with -' + $paramName + '.') }
  if ($list.Count -eq 1) { return $list[0] }
  Write-Host ('   More than one ' + $repoName + ' clone found (any of them works; the script uses its own worktrees):')
  for ($i = 0; $i -lt $list.Count; $i++) { Write-Host ('     ' + ($i + 1) + '. ' + $list[$i]) }
  $n = Read-Host '   Type the number of the one to use'
  $k = 0
  if (-not [int]::TryParse($n, [ref]$k) -or $k -lt 1 -or $k -gt $list.Count) { Stop-Here 'No valid number typed.' }
  return $list[$k - 1]
}
# True when the file at ref contains the text (git grep -F; exit 1 = not found).
function Test-RefHas([string]$repo, [string]$ref, [string]$path, [string]$text) {
  $r = Git -Repo $repo -GitArgs @('grep', '-q', '-F', '-e', $text, $ref, '--', $path) -OkCodes @(0, 1) -Label ('git grep in ' + $path)
  return ($r.Code -eq 0)
}


# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-staff352' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

foreach ($t in @('git.exe', 'gh.exe', 'node.exe', 'npm.cmd')) {
  if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Stop-Here ($t + ' was not found on PATH.') }
}
$nodeVer = [string](& node.exe --version)
$global:LASTEXITCODE = 0
if ($nodeVer -notmatch '^v(\d+)\.' -or [int]$Matches[1] -lt 21) { Stop-Here ('Node ' + $nodeVer + ' is too old: the tests need Node 21 or later (22 LTS recommended).') }
$null = Invoke-Native -Label 'gh auth status (gh is not signed in: run gh auth login)' -Exe 'gh' -ArgList @('auth', 'status') -Capture
Ok 'git, gh (signed in), node, npm'

$StaffRepo = Pick-Clone $StaffRepoPath 'cascade-staff' 'StaffRepoPath'
$StaffRemote = Get-RemoteName $StaffRepo 'cascade-staff'
Info ('Staff app clone: ' + $StaffRepo + ' (remote ' + $StaffRemote + ')')
$staffRefs = @('main', $Pr34Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)

$p34 = Get-Pr $StaffSlug $Pr34
$Done34 = ($p34.state -eq 'MERGED')
if ($p34.state -eq 'CLOSED') { Stop-Here 'cascade-staff #34 is closed without merging.' }
if ($p34.state -eq 'OPEN' -and $p34.baseRefName -ne 'main') { Stop-Here ('cascade-staff #34 targets ' + $p34.baseRefName + ', expected main.') }
if (-not $Done34) {
  $null = Assert-Head $StaffRepo '#34' $p34.headRefOid $Pr34Head @()
  if ([string]$p34.mergeable -eq 'CONFLICTING') { Stop-Here 'cascade-staff #34 has merge conflicts with main.' }
  if ((Assert-PrChecks $p34 'cascade-staff #34') -eq 'none') { Info 'cascade-staff has no GitHub CI; the full Staff test run below stands in for it (as for 3.5.0 and 3.5.1).' }
  Ok ('#34 open at the reviewed head ' + $Pr34Head.Substring(0, 8))
} else { Ok '#34 already merged' }

$WtDir = Join-Path $RunDir 'wt'; $WtApp = Join-Path $WtDir 'staff'
if (-not $Done34) {
  $null = Git -Repo $StaffRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtApp, $Pr34Head)
  Ok ('private worktree ' + $WtApp + ' (your own checkout is not touched)')
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#34 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  Ok ('#34 carries Staff ' + $AppTo + ' / ' + $ShellTo)
  $mainRef = $StaffRemote + '/main'
  if (-not (Test-RefHas $StaffRepo $mainRef 'app.js' ("version: '" + $AppLive + "'")) -or -not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) {
    Stop-Here ('cascade-staff main is not at ' + $AppLive + ' / ' + $ShellLive + ' (the version this release replaces). Check main first.')
  }
  $MainBefore = ((Git -Repo $StaffRepo -GitArgs @('rev-parse', $mainRef) -Capture).Out | Select-Object -First 1).Trim()
  Ok ('cascade-staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $MainBefore.Substring(0, 8) + ' (the rollback target)')
  Info ('Staff ' + $AppTo + ': full test run in the private worktree (nothing is pushed here)')
  if ($AllowNoBrowser) { $env:S120_ALLOW_NO_BROWSER = '1' }
  Push-Location $WtApp
  try {
    $t = Invoke-Native -Label 'npm test in the Staff worktree' -Exe 'npm.cmd' -ArgList @('test') -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir 'staff-npm-test.log')
  } finally { Pop-Location }
  foreach ($l in @($t.Out | Where-Object { ([string]$_) -match '^(not ok |# (tests|pass|fail|skipped) )' })) { Info ([string]$l) }
  if ($t.Code -ne 0) {
    $nb = @($t.Out | Where-Object { ([string]$_) -match '^not ok .* a real browser is available' }).Count
    if ($nb -gt 0) { Stop-Here 'npm test failed (Playwright Chromium not found). Install it (npx.cmd playwright install chromium) or run again with -AllowNoBrowser. Full log: logs\staff-npm-test.log' }
    Stop-Here ('npm test failed on the Staff ' + $AppTo + ' worktree. Full log: logs\staff-npm-test.log')
  }
  Ok 'npm test passed'
}
Ok 'step 0 finished: nothing has been changed yet'

# ===========================================================================================================================
Say ('1. Staff ' + $AppTo + ' live: merge cascade-staff #34 into main')
# ===========================================================================================================================
if ($Done34) {
  Ok '#34 already merged'
} else {
  Info ('Merges #34 (head ' + $Pr34Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellLive + ').')
  Info 'No database or edge function change goes with it.'
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (cascade-staff main)'
  $p34 = Get-Pr $StaffSlug $Pr34
  if ($p34.headRefOid -ne $Pr34Head) { Stop-Here ('#34 head moved to ' + $p34.headRefOid + ' (reviewed: ' + $Pr34Head + '). Nothing was merged.') }
  if ($p34.isDraft) { $null = Invoke-Native -Label 'gh pr ready 34' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr34, '--repo', $StaffSlug) }
  $null = Invoke-Native -Label 'gh pr merge 34' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr34, '--repo', $StaffSlug, '--merge', '--match-head-commit', $Pr34Head)
  $p34 = Get-Pr $StaffSlug $Pr34
  if ($p34.state -ne 'MERGED') { Stop-Here '#34 does not show as merged after gh pr merge.' }
  Add-Changed ('cascade-staff #34 merged into main (merge commit ' + $p34.mergeCommit.oid.Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
}
$Merge34 = [string]$p34.mergeCommit.oid
[void]$script:Rollback.Add(('Staff app:     git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge34))
[void]$script:Rollback.Add(('               cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge34 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main   (Staff ' + $AppLive + ' / ' + $ShellLive + ' again)'))

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$live = $false
for ($k = 1; $k -le 45; $k++) {
  try {
    $cb = '?cb=' + [DateTime]::UtcNow.Ticks
    $ja = (Invoke-WebRequest -UseBasicParsing -Uri ($LiveAppUrl + 'app.js' + $cb) -Headers @{ 'Cache-Control' = 'no-cache' } -TimeoutSec 30).Content
    $jw = (Invoke-WebRequest -UseBasicParsing -Uri ($LiveAppUrl + 'sw.js' + $cb) -Headers @{ 'Cache-Control' = 'no-cache' } -TimeoutSec 30).Content
    if ($ja -is [byte[]]) { $ja = [Text.Encoding]::UTF8.GetString($ja) }
    if ($jw -is [byte[]]) { $jw = [Text.Encoding]::UTF8.GetString($jw) }
    if ($ja.Contains("version: '" + $AppTo + "'") -and $jw.Contains("CACHE_NAME = '" + $ShellTo + "'")) { $live = $true; break }
  } catch { }
  Info ('waiting for GitHub Pages (' + $k + '/45)...')
  Start-Sleep -Seconds 20
}
if ($live) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo) } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for cascade-staff, then open ' + $LiveAppUrl + 'app.js.') }

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Staff ' + $AppTo + ' - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database and edge functions: none changed.')
[void]$sum.Add('Staff app: #34 merge ' + $Merge34 + ', live ' + $AppTo + ': ' + [string]$live)
[void]$sum.Add('')
[void]$sum.Add('Check by hand now:')
[void]$sum.Add('  1. Footer reads v' + $AppTo + ' after one reload (close and reopen the PWA if the old version stays).')
[void]$sum.Add('  2. Prepare > "Guest request": the type field is on top, 3 suggestions under it with Show more; early check-in and late check-out say "fee due", extra bed says "to prepare".')
[void]$sum.Add('  3. The tour plays at most once on this phone; More > Show the tour plays it again.')
[void]$sum.Add('  4. Calendar > tap an arrival day: stay cards with the guest photo where an ID is on file, and the Out, Clean, In bar.')
[void]$sum.Add('  5. Home and More: icons coloured by kind (Guests, Bookings, Money, Stock, Work, Figures, Guides, House). On an arrival day, once the room is marked ready, the Next card says Unit ready with a short sparkle.')
foreach ($r in @('owner', 'admin', 'cleaner', 'laundry')) { [void]$sum.Add('     ' + $LiveAppUrl + '?demo&role=' + $r) }
[void]$sum.Add('')
[void]$sum.Add('Rollback (Staff app back to ' + $AppLive + ' / ' + $ShellLive + ', revert the #34 merge on main):')
[void]$sum.Add('             git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge34)
[void]$sum.Add('             cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge34 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main')
[void]$sum.Add('             Pages then serves ' + $AppLive + ' again; phones pick it up on the next open.')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
