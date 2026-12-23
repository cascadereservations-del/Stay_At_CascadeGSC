# Release-3.10.1.ps1
# Production release of Staff 3.10.1 (cs-shell-v146): the missing cleaning report notice (owner, Dec 23 2026: "Staff should be notified on the app and
# gently nudge to send the reports"). A check-out with no cleaning report shows a calm card on the cleaner's Today with "Send the report" (it opens the
# checklist on that stay), a "Cleaning report not in" row on the owner and admin Needs you, and the hourly release-expired-holds run sends each active
# cleaner a gentle push (4:00 pm on the check-out day, 8:00 am the next day; 8 am to 8 pm Manila only). Everything clears by itself once the report is saved.
# One database migration (release contract missing_report_nudge_20270201, next to this script), one changed edge function, the Staff app.
# Windows PowerShell 5.1. Runs only after Staff 3.10.0 is live (step 0 checks it and stops, with nothing changed, if it is not).
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/missing-report-3.10.1):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\missing-report-3.10.1\Release-3.10.1.ps1"
#   where <checkout> is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql, missing_report_nudge_rehearsal.sql, render-gate.mjs and missing_report_nudge_20270201.release.json are in the same folder.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\Cascade-Staff"  -AllowNoBrowser
#
# What ships (heads pinned below; step 0 stops if a head moved):
#   Stay_At_CascadeGSC #149 claude/missing-report-nudge-db -> main: 20270201000000_missing_report_nudge.sql (new objects only)
#   Stay_At_CascadeGSC #150 claude/missing-report-nudge-fn -> codex/cascade-waves-0-1-sol: release-expired-holds v5 (existing function, verify_jwt
#     stays off: it is a signed cron function, x-cascade-cron-secret; no new secret)
#   Cascade-Staff #60 claude/missing-report-nudge -> main (retargeted from claude/staff-3.10.0-merges once #55 is merged): Staff 3.10.1, cs-shell-v146
#
# Steps (stops at the first failure):
#   0. Read-only: tools, the GitHub account pin, 3.10.0 live (#130, #131 and Cascade-Staff #55 merged, the ledger row 20270129000400, report-problem
#      deployed, the app served as 3.10.0 / cs-shell-v145 or later), every PR head, base, files, merge state and CI, #149 merged LOCALLY onto main and
#      #150 onto the sol branch (private worktrees, nothing pushed; a conflict stops here), the contract and the migration hash, the database state,
#      PRECHECKS.sql, the full Staff test run on #60 merged locally onto Cascade-Staff main, the RENDER GATE (cleaner, admin, owner at 390x844 in
#      ?demo), release-expired-holds (verify_jwt, drift), the secret names. Then the steps still to do and their confirm words (CONFIRM-ORDER line).
#   1. Backup, restore proof and rehearsal on a copy (the migration, its forward checks, the rehearsal suite), then the     [types APPLY]
#      migration on production in one transaction with its ledger row, the forward checks, the dates still without a report (read-only),
#      the stamped contract pushed to release/missing-report-3.10.1 as the record, then #149 merged into main.
#   2. release-expired-holds deployed from the local merge of #150, drift-checked, ONE signed dry run (?dry=1, no push),    [types DEPLOY]
#      then #150 merged into the sol branch and the function checked again against the merged head. A failed dry run puts the old build back.
#   3. Cascade-Staff #60 retargeted to main and merged; wait up to 15 minutes for GitHub Pages to serve 3.10.1 / cs-shell-v146. [types GOLIVE]
# Ends with the read-only checks after go-live, the phone checks and the exact rollback (also saved in the run folder as SUMMARY-and-ROLLBACK.txt).
#
# Re-running after a stop is safe: an applied migration (ledger row), the pushed record, the function already in sync and merged PRs are detected; a
# FINISHED step is skipped and its word is not asked again; the words still to do are asked in the fixed order APPLY, DEPLOY, GOLIVE.
# GitHub: the whole run acts as cascadereservations-del (its token from gh's store is set as GH_TOKEN for this process, never printed); the account is
# checked before every push and every merge. No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only
# the repo's own bash runners read them; the cron secret is read from Vault inside the database and never leaves it; secret NAMES only are checked.

param(
  [string]$SiteRepoPath = '',
  [string]$StaffRepoPath = '',
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here).
  [string]$SecretRoot = (Join-Path $env:USERPROFILE 'Cascade-Secrets'),
  [string]$WorkRoot = '',
  [string]$LiveAppUrl = 'https://cascadereservations-del.github.io/Cascade-Staff/',
  # Pinned: Supabase CLI 3.7.0 (Dec 17) asks a deploy confirmation; 3.6.0 with SUPABASE_YES=true deploys unattended.
  [string]$SupabaseCli = 'supabase@3.6.0',
  # Only when this laptop cannot have Playwright and a Chromium/Edge: the browser tests may fail ONLY for that reason and the
  # render gate is skipped (said loudly in the summary). Without it, a missing browser stops the run.
  [switch]$AllowNoBrowser
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$env:SUPABASE_YES = 'true'

# ---- pinned release facts (2026-12-23) ------------------------------------------------------------------------------------
$GhAccount = 'cascadereservations-del'
$SiteSlug  = 'cascadereservations-del/Stay_At_CascadeGSC'
$StaffSlug = 'cascadereservations-del/Cascade-Staff'
$StaffRepoName = 'Cascade-Staff'
$SolBranch = 'codex/cascade-waves-0-1-sol'
$RelBranch = 'release/missing-report-3.10.1'
$RelDir    = 'release/missing-report-3.10.1'
$DbPrs = @(
  @{ N = 149; Branch = 'claude/missing-report-nudge-db'; Head = 'b500cce973ccd118a7affed8711096fa4417e327'; Mig = '20270201000000_missing_report_nudge.sql'; Sha = '81fe284937a5d8b8950e94c7b7ca4dc4ea0ce5c3f53ffb955a52747e7eee86ef';
     Rb = 'supabase/rollbacks/20270201_missing_report_nudge.sql'; RbNote = 'own begin/commit; drops only the new objects (five functions and the push ledger table)';
     Files = @('supabase/migrations/20270201000000_missing_report_nudge.sql', 'supabase/rollbacks/20270201_missing_report_nudge.sql') })
$RehearsalSuite = 'missing_report_nudge_rehearsal.sql'; $RehearsalPlan = 6
$ContractName = 'missing_report_nudge_20270201.release.json'
$ContractRel  = 'supabase/releases/' + $ContractName
$ContractId   = 'missing_report_nudge_20270201'
$ForwardCount = 6
$Version = '20270201000000'
$PrecheckRows = 8
$RecSubj = 'Record: missing report nudge server release applied'
$FnPrs = @(
  @{ N = 150; Branch = 'claude/missing-report-nudge-fn'; Head = '8dc17361722824813bfb0c63ee1deacc5eef1d79'; Fns = @('release-expired-holds');
     Files = @('supabase/functions/release-expired-holds/drain-wiring.test.ts', 'supabase/functions/release-expired-holds/index.ts', 'supabase/functions/release-expired-holds/report-reminders.test.ts', 'supabase/functions/release-expired-holds/report-reminders.ts') })
$Fn = 'release-expired-holds'
$FnSecretsNeeded = @('CASCADE_CRON_SHARED_SECRET', 'VAPID_PUBLIC_KEY', 'VAPID_PRIVATE_KEY', 'VAPID_SUBJECT')   # all already set; nothing new
# 3.10.0, which must be live: release/r6b-3.10.0 (DB #130, function #131 report-problem, Cascade-Staff #55).
$Gate = @{ Db = 130; Fn = 131; App = 55; AppHead = 'e87fdb0b5ca027ede9f05ec86b499ee4f0c511c2'; Ledger = '20270129000400'; FnName = 'report-problem'; AppMin = '3.10.0'; ShellMin = 145 }
$Pr55Branch = 'claude/staff-3.10.0-merges'
# The Staff app: #60 = #55 (e87fdb0b) + the notice + 3.10.1 / cs-shell-v146.
$Pr60 = 60; $Pr60Branch = 'claude/missing-report-nudge'; $Pr60Head = '7170b7ab46989db88102b77c84e048c4bfd04aca'
$AppTo = '3.10.1'; $ShellTo = 'cs-shell-v146'
$AppMarkers = @('function S_missCard(', 'function M_loadMissing(', "sb.rpc('staff_reports_missing_v1')")
$LibMarkers = @('function missingList(', 'Cleaning report not in')

# ---- output and stopping --------------------------------------------------------------------------------------------------
$script:Changed = New-Object System.Collections.ArrayList
$script:Rollback = New-Object System.Collections.ArrayList
$script:Transcript = $false
function Say([string]$t) { Write-Host ''; Write-Host ('== ' + $t) -ForegroundColor Cyan }
function Ok([string]$t) { Write-Host ('   OK    ' + $t) -ForegroundColor Green }
function Info([string]$t) { Write-Host ('   ' + $t) }
function Warn([string]$t) { Write-Host ('   WARN  ' + $t) -ForegroundColor Yellow }
function Add-Changed([string]$t) { [void]$script:Changed.Add($t); Write-Host ('   DONE  ' + $t) -ForegroundColor Green }
function Add-Rollback([string]$t) { if (-not $script:Rollback.Contains($t)) { [void]$script:Rollback.Add($t) } }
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
# The rollback lines in the order to undo: Staff app, function, sol branch, database, main (a line that starts with spaces continues the one above).
function Get-RollbackOrdered {
  $out = New-Object System.Collections.ArrayList; $printed = @{}
  foreach ($o in @('Staff app:', 'Function:', 'Sol branch:', 'Database:', 'Main:')) {
    $inBlock = $false
    foreach ($l in $script:Rollback) {
      if ($l.StartsWith($o)) { $inBlock = $true } elseif (-not $l.StartsWith('               ')) { $inBlock = $false }
      if ($inBlock -and -not $printed.ContainsKey($l)) { [void]$out.Add($l); $printed[$l] = $true }
    }
  }
  foreach ($l in $script:Rollback) { if (-not $printed.ContainsKey($l)) { [void]$out.Add($l) } }
  return ,$out
}
function Stop-Here([string]$t) {
  Write-Host ''
  Write-Host ('STOPPED: ' + $t) -ForegroundColor Red
  Show-State
  if ($script:Rollback.Count -gt 0) {
    Write-Host ''
    Write-Host 'Rollback for what was changed, in the order to run it (run only if you want to undo it):' -ForegroundColor Yellow
    foreach ($l in (Get-RollbackOrdered)) { Write-Host ('   ' + $l) }
  }
  Write-Host ''
  Write-Host 'Fix the item above and run the script again; finished steps are detected and skipped.' -ForegroundColor Red
  if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
  exit 1
}
# Only the words of the steps still to do are asked, always in the order APPLY, DEPLOY, GOLIVE. Step 0 fixes that list ($script:ToAsk, printed as
# CONFIRM-ORDER); a word asked out of that order stops the run.
$script:ToAsk = @(); $script:AskIdx = 0
function Confirm-Word([string]$word, [string]$what) {
  if ($script:AskIdx -ge $script:ToAsk.Count -or $script:ToAsk[$script:AskIdx] -ne $word) {
    $exp = 'none'; if ($script:AskIdx -lt $script:ToAsk.Count) { $exp = $script:ToAsk[$script:AskIdx] }
    Stop-Here ('Internal order check: ' + $word + ' is not the next confirm word of this run (expected: ' + $exp + '). Nothing more was done.')
  }
  $script:AskIdx++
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
# Text printed from other tools: dashes other than "-" become "-" (this script prints no long dashes).
function Plain([string]$t) { return ($t -replace ('[' + [char]0x2013 + [char]0x2014 + ']'), '-') }

# Runs a native program. Output is shown (or captured with -Capture); $LASTEXITCODE is checked; the first failure stops the run.
function Invoke-Native {
  param([string]$Label, [string]$Exe, [string[]]$ArgList, [switch]$Capture, [int[]]$OkCodes = @(0), [string]$LogFile = '')
  $out = @()
  if ($Capture) { $out = @(& $Exe @ArgList) } else { & $Exe @ArgList | Out-Host }
  $code = $LASTEXITCODE
  $global:LASTEXITCODE = 0
  if ($LogFile -ne '') { Write-Utf8 $LogFile (($out | ForEach-Object { [string]$_ }) -join "`n") }
  if ($OkCodes -notcontains $code) {
    if ($Capture) { foreach ($l in ($out | Select-Object -Last 25)) { Write-Host ('   | ' + (Plain ([string]$l))) } }
    Stop-Here ($Label + ' failed (exit code ' + $code + ').')
  }
  return @{ Code = $code; Out = $out }
}
function Git {
  param([string]$Repo, [string[]]$GitArgs, [switch]$Capture, [int[]]$OkCodes = @(0), [string]$Label = '')
  # GitHub fetches and pushes use gh's credential, i.e. the pinned account in GH_TOKEN, never a login the credential manager picks.
  $all = @('-c', 'safe.directory=*', '-c', 'core.autocrlf=false', '-c', 'credential.helper=', '-c', 'credential.helper=!gh auth git-credential', '-C', $Repo) + $GitArgs
  if ($Label -eq '') { $Label = 'git ' + ($GitArgs -join ' ') }
  return (Invoke-Native -Label $Label -Exe 'git.exe' -ArgList $all -Capture:$Capture -OkCodes $OkCodes)
}
function Git-Line([string]$Repo, [string[]]$GitArgs) {
  return ([string]((Git -Repo $Repo -GitArgs $GitArgs -Capture).Out | Select-Object -First 1)).Trim()
}
function Test-Ancestor([string]$Repo, [string]$a, [string]$b) {
  return ((Git -Repo $Repo -GitArgs @('merge-base', '--is-ancestor', $a, $b) -OkCodes @(0, 1) -Label 'git merge-base').Code -eq 0)
}
function Bash {
  param([string]$Label, [string[]]$BashArgs, [switch]$Capture, [int[]]$OkCodes = @(0), [string]$LogFile = '')
  return (Invoke-Native -Label $Label -Exe $GitBash -ArgList (@('--noprofile', '--norc') + $BashArgs) -Capture:$Capture -OkCodes $OkCodes -LogFile $LogFile)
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
function Assert-Head([string]$label, [string]$head, [string]$pinned) {
  if ($head -ne $pinned) { Stop-Here ($label + ' head moved to ' + $head + ' (reviewed: ' + $pinned + '). Someone changed the PR after review; check it first (then re-pin it in this script). Nothing was changed.') }
}
# Draft PRs are marked ready first (gh pr ready; if that fails, the GraphQL mutation it uses), then merged by REST, pinned to the head commit.
function Set-PrReady([string]$slug, [int]$n) {
  $d = ([string]((Invoke-Native -Label ('read draft state of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', ('repos/' + $slug + '/pulls/' + $n), '--jq', '.draft') -Capture).Out | Select-Object -First 1)).Trim()
  if ($d -ne 'true') { return }
  $r = Invoke-Native -Label ('gh pr ready ' + $n) -Exe 'gh' -ArgList @('pr', 'ready', [string]$n, '--repo', $slug) -Capture -OkCodes @(0..255)
  if ($r.Code -ne 0) {
    $nid = ([string]((Invoke-Native -Label ('node id of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', ('repos/' + $slug + '/pulls/' + $n), '--jq', '.node_id') -Capture).Out | Select-Object -First 1)).Trim()
    $null = Invoke-Native -Label ('ready for review of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', 'graphql', '-f', 'query=mutation($id:ID!){markPullRequestReadyForReview(input:{pullRequestId:$id}){pullRequest{isDraft}}}', '-f', ('id=' + $nid)) -Capture
  }
  $d = ([string]((Invoke-Native -Label ('read draft state of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', ('repos/' + $slug + '/pulls/' + $n), '--jq', '.draft') -Capture).Out | Select-Object -First 1)).Trim()
  if ($d -ne 'false') { Stop-Here ($slug + ' #' + $n + ' is still a draft after the ready step. Mark it ready for review on GitHub, then run again. Nothing was merged.') }
}
function Merge-Pr([string]$slug, [int]$n, [string]$sha) {
  Assert-GhAccount ('the merge of ' + $slug + ' #' + $n)
  Set-PrReady $slug $n
  $null = Invoke-Native -Label ('merge of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', '-X', 'PUT', ('repos/' + $slug + '/pulls/' + $n + '/merge'), '-f', 'merge_method=merge', '-f', ('sha=' + $sha)) -Capture
  $p = Get-Pr $slug $n
  if ($p.state -ne 'MERGED') { Stop-Here ($slug + ' #' + $n + ' does not show as merged after the merge call.') }
  return $p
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
  $list = @((Find-Clones $repoName) | Where-Object { $_ })
  if ($list.Count -eq 0) { Stop-Here ('No clone of ' + $repoName + ' was found. Pass its folder with -' + $paramName + '.') }
  if ($list.Count -eq 1) { return $list[0] }
  Write-Host ('   More than one ' + $repoName + ' clone found (any of them works; the script uses its own worktrees):')
  for ($i = 0; $i -lt $list.Count; $i++) { Write-Host ('     ' + ($i + 1) + '. ' + $list[$i]) }
  $n = Read-Host '   Type the number of the one to use'
  $k = 0
  if (-not [int]::TryParse($n, [ref]$k) -or $k -lt 1 -or $k -gt $list.Count) { Stop-Here 'No valid number typed.' }
  return $list[$k - 1]
}
# The checkout this script runs from, when it is a Stay_At_CascadeGSC clone (or a worktree of one); else ''.
function Get-OwnSiteRepo {
  $out = & git.exe -c safe.directory=* -C $PSScriptRoot rev-parse --show-toplevel
  $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
  if ($code -ne 0) { return '' }
  $top = ([string]($out | Select-Object -First 1)).Trim()
  if ($top -eq '') { return '' }
  $rv = & git.exe -c safe.directory=* -C $top remote -v
  $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
  if ($code -eq 0 -and ([string]($rv -join ' ')) -match '[/:]Stay_At_CascadeGSC(\.git)?(\s|$)') { return [IO.Path]::GetFullPath($top) }
  return ''
}
function Get-Web([string]$url) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $body = (Invoke-WebRequest -UseBasicParsing -Uri ($url + '?cb=' + [DateTime]::UtcNow.Ticks) -Headers @{ 'Cache-Control' = 'no-cache' } -TimeoutSec 30).Content
  if ($body -is [byte[]]) { $body = [Text.Encoding]::UTF8.GetString($body) }
  return [string]$body
}
# The version and service worker shell the live app serves now: @{ V = '3.10.0'; N = 145 } (V '' and N 0 when not read).
function Get-ServedApp {
  $res = @{ V = ''; N = 0 }
  try {
    $a = Get-Web ($LiveAppUrl + 'app.js'); if ($a -match "version: '(\d+\.\d+\.\d+)'") { $res.V = $Matches[1] }
    $s = Get-Web ($LiveAppUrl + 'sw.js'); if ($s -match "CACHE_NAME = 'cs-shell-v(\d+)'") { $res.N = [int]$Matches[1] }
  } catch { }
  return $res
}
function Wait-Served([string]$url, [string[]]$texts, [string]$what) {
  for ($k = 1; $k -le 45; $k++) {
    try {
      $all = $true
      foreach ($pair in $texts) {
        $i = $pair.IndexOf('|'); $path = $pair.Substring(0, $i); $want = $pair.Substring($i + 1)
        if (-not (Get-Web ($url + $path)).Contains($want)) { $all = $false }
      }
      if ($all) { return $true }
    } catch { }
    Info ('waiting for GitHub Pages to serve ' + $what + ' (' + $k + '/45)...')
    Start-Sleep -Seconds 20
  }
  return $false
}
# Runs SQL against production through the repo's own runner (scripts/migrations/run-sql-on-host.sh: psql in the pinned image on
# Alfred, connection file read there, nothing printed). Read-only callers wrap their SQL in "begin transaction read only; ... rollback;".
function Invoke-ProdSql([string]$name, [string]$sql, [int[]]$OkCodes = @(0)) {
  $f = Join-Path $script:SqlDir ($name + '.sql')
  Write-Utf8 $f $sql
  return (Bash -Label ('SQL ' + $name + ' on production') -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh')), (To-BashPath $f)) -Capture -OkCodes $OkCodes -LogFile (Join-Path $script:LogDir ($name + '.log')))
}
$NewObjSql = "(select count(*) from unnest(array['public.s_missing_reports_v1(timestamptz)', 'public.staff_reports_missing_v1()', 'public.staff_missing_report_nudges_due_v1(timestamptz)', " +
  "'public.staff_missing_report_nudge_claim_v1(date,smallint,uuid)', 'public.staff_missing_report_nudge_release_v1(date,smallint,uuid)', 'public.staff_missing_report_nudge_sent_v1(date,smallint,uuid)']) as x(sig) " +
  "where to_regprocedure(x.sig) is not null) + (case when to_regclass('public.staff_missing_report_nudges') is null then 0 else 1 end)"
function Get-DbState {
  $sql = @"
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'LEDGER=' || (select count(*) from supabase_migrations.schema_migrations where version = '$Version')::text;
select 'GATE=' || (select count(*) from supabase_migrations.schema_migrations where version = '$($Gate.Ledger)')::text;
select 'OBJ=' || ($NewObjSql)::text;
select 'VAULT=' || coalesce((select count(*) = 1 and bool_and(length(decrypted_secret) > 0) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), false)::text;
select 'CRON=' || (select count(*) from cron.job where active and command like '%/functions/v1/release-expired-holds%' and command like '%x-cascade-cron-secret%')::text;
rollback;
"@
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|GATE|OBJ|VAULT|CRON)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
  foreach ($k in @('LEDGER', 'GATE', 'OBJ', 'VAULT', 'CRON')) { if (-not $st.ContainsKey($k)) { Stop-Here ('The database state read did not return ' + $k + '.') } }
  return $st
}
# The check-outs still without a report and the pushes due now, from production (read-only; dates and counts only, no names).
function Show-MissingNow([string]$tag) {
  $sql = @'
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'MISS=' || coalesce((select string_agg(m.checkout_date::text || ' (' || m.days_late::text || ' days ago)', ', ' order by m.checkout_date) from public.s_missing_reports_v1(now()) m), 'none');
select 'DUE=' || (select count(*) from public.staff_missing_report_nudges_due_v1(now()))::text || ' (cleaner, check-out) pairs, ' || (select count(distinct d.user_id) from public.staff_missing_report_nudges_due_v1(now()) d)::text || ' cleaner(s)';
select 'SENT=' || (select count(*) from public.staff_missing_report_nudges)::text || ' claimed, ' || (select count(*) from public.staff_missing_report_nudges where sent_at is not null)::text || ' sent';
rollback;
'@
  $r = Invoke-ProdSql ('missing-now-' + $tag) $sql
  $v = @{ MISS = '(not read)'; DUE = '(not read)'; SENT = '(not read)' }
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(MISS|DUE|SENT)=(.*)$') { $v[$Matches[1]] = $Matches[2] } }
  $lines = @(('check-outs with no cleaning report now (s_missing_reports_v1): ' + $v['MISS']),
             ('pushes due now (8 am to 8 pm Manila only; the hourly run sends them): ' + $v['DUE']),
             ('push ledger: ' + $v['SENT']))
  foreach ($l in $lines) { Info $l }
  return ,$lines
}
function Invoke-Prechecks([string]$when) {
  $body = [IO.File]::ReadAllText($script:PrecheckPath)
  $sql = "\pset format unaligned`n\pset fieldsep '\t'`n\pset tuples_only on`n\pset footer off`nbegin transaction read only;`n" + $body + "`nrollback;`n"
  $r = Invoke-ProdSql ('prechecks-' + $when) $sql
  $rows = @(); $bad = 0
  foreach ($l in @($r.Out)) {
    if (([string]$l) -match "^([^\t]+)\t([tf])\t(.*)$") {
      $rows += $Matches[1]
      if ($Matches[2] -eq 't') { Ok ($Matches[1] + '  (' + $Matches[3] + ')') } else { $bad++; Write-Host ('   FAIL  ' + $Matches[1] + '  (' + $Matches[3] + ')') -ForegroundColor Red }
    }
  }
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql next to this script (' + $RelDir + ').') }
  if ($bad -gt 0) { Stop-Here ($bad.ToString() + ' of ' + $PrecheckRows + ' prechecks are not ok. Nothing was applied.') }
  Ok ('all ' + $PrecheckRows + ' prechecks ok (rows 7 and 8 are information rows; the log is logs\prechecks-' + $when + '.log)')
}
# Merges the given PR heads, in order, into a private detached worktree at $baseRef (local only: nothing is pushed). A conflict stops.
function New-LocalMerge([string]$repo, [string]$wt, [string]$baseRef, $prs, [string]$label) {
  $null = Git -Repo $repo -GitArgs @('worktree', 'add', '--detach', '--quiet', $wt, $baseRef)
  foreach ($p in $prs) {
    $m = Git -Repo $wt -GitArgs @('-c', 'user.name=Release-3.10.1 local merge', '-c', 'user.email=release-3101@localhost', 'merge', '--no-ff', '--no-edit', '--quiet', '-m', ('local merge of #' + $p.N + ' (' + $label + ', not pushed)'), $p.Head) -Capture -OkCodes @(0, 1) -Label ('local merge of #' + $p.N)
    if ($m.Code -ne 0) {
      $u = @((Git -Repo $wt -GitArgs @('diff', '--name-only', '--diff-filter=U') -Capture -OkCodes @(0, 1)).Out | Where-Object { $_ })
      $null = Git -Repo $wt -GitArgs @('merge', '--abort') -OkCodes @(0, 1, 128)
      Stop-Here ('#' + $p.N + ' conflicts with ' + $label + ' (' + ($u -join ', ') + '). On GitHub its merge would fail. The PR needs one update that keeps both sides (then re-pin its head in this script). Nothing was changed.')
    }
  }
}
function Get-MergeOid($pr) { $mc = Get-Prop $pr 'mergeCommit'; if ($null -eq $mc) { return '' }; return [string](Get-Prop $mc 'oid') }
# Which secret NAMES exist in the project. The CLI output is parsed here and never shown or saved (it also lists digests).
function Get-SecretNames {
  $out = @(& npx.cmd --yes $SupabaseCli secrets list --project-ref $ProjectRef -o json)
  $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
  if ($code -ne 0) { Stop-Here ('supabase secrets list failed (exit code ' + $code + '). Is the CLI signed in? Run: npx.cmd ' + $SupabaseCli + ' login. Nothing was shown.') }
  $raw = ($out -join "`n"); $i0 = $raw.IndexOf('[')
  if ($i0 -lt 0) { Stop-Here 'supabase secrets list did not return JSON. Nothing was shown.' }
  $names = @{}
  foreach ($s in (ConvertFrom-Json $raw.Substring($i0))) { $names[[string]$s.name] = $true }
  $raw = $null; $out = $null
  return $names
}
# The live functions (supabase functions list), as a hashtable slug -> object.
function Get-LiveFunctions {
  $fl = Invoke-Native -Label ('supabase functions list (CLI not signed in? run: npx.cmd ' + $SupabaseCli + ' login)') -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'list', '--project-ref', $ProjectRef, '-o', 'json') -Capture
  $raw = ($fl.Out -join "`n"); $i0 = $raw.IndexOf('[')
  if ($i0 -lt 0) { Stop-Here 'supabase functions list did not return JSON.' }
  $h = @{}
  foreach ($f in (ConvertFrom-Json $raw.Substring($i0))) { $h[[string]$f.slug] = $f }
  return $h
}
# Drift check of one function against the HEAD of the given worktree. True when it reports "in sync".
function Test-InSync([string]$wt, [string]$fn, [string]$tag) {
  Push-Location $wt
  try {
    $d = Invoke-Native -Label ('drift check of ' + $fn) -Exe 'node' -ArgList @('scripts/check-deploy-drift.mjs', '--only', $fn) -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir ('drift-' + $tag + '-' + $fn + '.log'))
  } finally { Pop-Location }
  return (@($d.Out | Where-Object { ([string]$_) -match ('^\s*' + [regex]::Escape($fn) + '\s+in sync') }).Count -eq 1)
}
function Deploy-Fn([string]$wt, [string]$label) {
  $dArgs = @('--yes', $SupabaseCli, 'functions', 'deploy', $Fn, '--project-ref', $ProjectRef)
  if (-not $script:FnJwt) { $dArgs += '--no-verify-jwt' }
  $dArgs += '--use-api'
  Push-Location $wt
  try { $null = Invoke-Native -Label ('supabase functions deploy ' + $Fn + ' (' + $label + ')') -Exe 'npx.cmd' -ArgList $dArgs } finally { Pop-Location }
}
# ONE signed dry run, sent the way the pg_cron job sends its call: net.http_post from inside the database, the job's Authorization taken from its own
# command, x-cascade-cron-secret read from Vault inside the SQL, ?dry=1 (no hold is released, no Telegram, no push; only the job heartbeat is written).
# The secret never leaves the database and is never printed; only the status code and whether the answer is the dry answer come back.
function Invoke-SignedDry {
  $url = 'https://' + $ProjectRef + '.supabase.co/functions/v1/' + $Fn + '?dry=1'
  $sql = @'
\pset format unaligned
\pset tuples_only on
\pset footer off
set statement_timeout = '120s';
select net.http_post(
    url     := '__FN_URL__',
    headers := jsonb_strip_nulls(jsonb_build_object(
                 'Content-Type', 'application/json',
                 'Authorization', j.auth,
                 'x-cascade-cron-secret', s.secret)),
    body    := '{}'::jsonb,
    timeout_milliseconds := 60000
  ) as probe_id
from (
  select coalesce(substring(command from $re$'Authorization'\s*,\s*'([^']+)'$re$),
                  substring(command from $re$"Authorization"\s*:\s*"([^"]+)"$re$)) as auth
  from cron.job where command like '%/functions/v1/release-expired-holds%'
) j
cross join (select decrypted_secret as secret from vault.decrypted_secrets
            where name = 'cascade_cron_shared_secret' and length(decrypted_secret) > 0) s
where (select count(*) from cron.job where command like '%/functions/v1/release-expired-holds%') = 1
  and (select count(*) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret') = 1
\gset
select 'PROBE_SENT=' || (set_config('cascade.probe_id', :'probe_id', false) <> '')::text;
do $$
declare
  v_id bigint := current_setting('cascade.probe_id')::bigint;
  i    int    := 0;
begin
  while i < 75 and not exists (select 1 from net._http_response where id = v_id) loop
    perform pg_sleep(1);
    i := i + 1;
  end loop;
end $$;
select 'PROBE_STATUS=' || coalesce((select status_code::text from net._http_response where id = current_setting('cascade.probe_id')::bigint), 'none');
select 'PROBE_ANSWER=' || coalesce((select (coalesce(content, '') like '%"ok":true%' and coalesce(content, '') like '%"dry":true%')::text from net._http_response where id = current_setting('cascade.probe_id')::bigint), 'false');
'@
  $r = Invoke-ProdSql 'signed-dry-run' ($sql.Replace('__FN_URL__', $url)) @(0..255)
  $res = @{ Sent = $false; Status = 'none'; Answer = $false }
  foreach ($l in @($r.Out)) {
    $t = ([string]$l).Trim()
    if ($t -eq 'PROBE_SENT=true') { $res.Sent = $true }
    if ($t -match '^PROBE_STATUS=(\d{3}|none)$') { $res.Status = $Matches[1] }
    if ($t -eq 'PROBE_ANSWER=true') { $res.Answer = $true }
  }
  return $res
}
# Playwright and a browser for the Staff browser tests and the render gate (same places the Staff tests look, then Edge or Chrome).
function Find-PwCore {
  $c = @()
  if ($env:PW_CORE) { $c += $env:PW_CORE }
  if ($env:APPDATA) {
    $c += (Join-Path $env:APPDATA 'npm\node_modules\playwright-mcp-server\node_modules\playwright-core')
    $c += (Join-Path $env:APPDATA 'npm\node_modules\omniroute\node_modules\playwright-core')
    $c += (Join-Path $env:APPDATA 'npm\node_modules\playwright-core')
    $c += (Join-Path $env:APPDATA 'npm\node_modules\playwright\node_modules\playwright-core')
    $c += (Join-Path $env:APPDATA 'npm\node_modules\@playwright\mcp\node_modules\playwright-core')
    $c += (Join-Path $env:APPDATA 'npm\node_modules\@playwright\test\node_modules\playwright-core')
  }
  $groot = @(& npm.cmd root -g)
  $gcode = $LASTEXITCODE; $global:LASTEXITCODE = 0
  if ($gcode -eq 0 -and $groot.Count -gt 0) {
    $g = ([string]$groot[0]).Trim()
    if ($g -ne '') { $c += (Join-Path $g 'playwright-core'); $c += (Join-Path $g 'playwright\node_modules\playwright-core') }
  }
  foreach ($p in $c) { if ($p -and (Test-Path -LiteralPath (Join-Path $p 'package.json') -PathType Leaf)) { return (Resolve-Path -LiteralPath $p).Path } }
  return ''
}
function Find-PwChrome {
  if ($env:PW_CHROME -and (Test-Path -LiteralPath $env:PW_CHROME -PathType Leaf)) { return $env:PW_CHROME }
  $la = $env:LOCALAPPDATA; if (-not $la) { $la = Join-Path $env:USERPROFILE 'AppData\Local' }
  $base = Join-Path $la 'ms-playwright'
  if (Test-Path -LiteralPath $base) {
    $dirs = @(Get-ChildItem -LiteralPath $base -Directory | Where-Object { $_.Name -match '^chromium-(\d+)$' } | Sort-Object { [int]($_.Name.Substring(9)) } -Descending)
    foreach ($d in $dirs) {
      foreach ($sub in @('chrome-win64\chrome.exe', 'chrome-win\chrome.exe')) { $x = Join-Path $d.FullName $sub; if (Test-Path -LiteralPath $x -PathType Leaf) { return $x } }
    }
  }
  $more = @('C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe', 'C:\Program Files\Microsoft\Edge\Application\msedge.exe',
            'C:\Program Files\Google\Chrome\Application\chrome.exe', 'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe')
  foreach ($x in $more) { if (Test-Path -LiteralPath $x -PathType Leaf) { return $x } }
  return ''
}
# npm test output (TAP): true when every failing top-level test failed only because no browser was found.
function Test-OnlyBrowserMissing($lines) {
  $all = @($lines | ForEach-Object { [string]$_ })
  $fails = 0; $browserOnly = 0
  for ($i = 0; $i -lt $all.Count; $i++) {
    if ($all[$i] -match '^not ok \d+') {
      $fails++
      $hit = $false
      for ($j = $i + 1; $j -lt $all.Count; $j++) {
        if ($all[$j] -match '^(ok|not ok) \d+') { break }
        if ($all[$j] -match 'was not found') { $hit = $true }
      }
      if ($hit) { $browserOnly++ }
    }
  }
  return ($fails -gt 0 -and $fails -eq $browserOnly)
}
# A fresh encrypted backup (newest COMPLETE set, at most 30 minutes old) and its restore proof. Answers @{ Name; Path }.
function New-BackupSet {
  $null = Bash -Label 'encrypted backup (supabase-backup-over-alfred.sh)' -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p5\supabase-backup-over-alfred.sh')))
  $set = Get-ChildItem -LiteralPath $BackupRoot -Directory -Filter 'cascade-supabase-*' |
    Where-Object { (Test-Path -LiteralPath (Join-Path $_.FullName 'COMPLETE') -PathType Leaf) -and -not (Test-Path -LiteralPath (Join-Path $_.FullName 'INCOMPLETE')) } |
    Sort-Object Name -Descending | Select-Object -First 1
  if ($null -eq $set) { Stop-Here 'No COMPLETE backup set was found after the backup.' }
  if ($set.Name -notmatch '^cascade-supabase-(\d{8}T\d{6})Z$') { Stop-Here ('Unexpected backup set name ' + $set.Name + '.') }
  $setAge = ((Get-Date).ToUniversalTime() - [datetime]::ParseExact($Matches[1], 'yyyyMMddTHHmmss', $null)).TotalMinutes
  if ($setAge -gt 30) { Stop-Here ('The newest backup set ' + $set.Name + ' is ' + [int]$setAge + ' minutes old: the backup did not make a new one.') }
  $setPath = (Fwd $set.FullName)
  Ok ('backup set ' + $set.Name)
  $null = Bash -Label 'restore proof (supabase-restore-check-on-alfred.sh)' -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p5\supabase-restore-check-on-alfred.sh')), $setPath)
  Ok 'restore proof passed'
  return @{ Name = $set.Name; Path = $setPath }
}

# ---- GitHub account pin -------------------------------------------------------------------------------------------------
# The token of the pinned account is read once from gh's own store (never printed) and set as GH_TOKEN for this process, so every gh call
# and every git fetch or push (through gh auth git-credential) acts as that account, whatever gh's active login becomes meanwhile.
$script:GhTok = ''
function Use-GhAccount {
  Remove-Item Env:GH_TOKEN -ErrorAction SilentlyContinue
  Remove-Item Env:GITHUB_TOKEN -ErrorAction SilentlyContinue
  $tok = @(& gh.exe auth token --hostname github.com --user $GhAccount)
  $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
  if ($code -ne 0) {
    Info ('gh auth token --user did not answer (an older gh?); switching gh to ' + $GhAccount + ' instead')
    $sw = @(& gh.exe auth switch --hostname github.com --user $GhAccount)
    $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
    if ($code -ne 0) { Stop-Here ('gh is not signed in as ' + $GhAccount + ' on this laptop. Run: gh auth login (as ' + $GhAccount + '), then run this script again. Nothing was changed.') }
    $tok = @(& gh.exe auth token --hostname github.com)
    $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
    if ($code -ne 0) { Stop-Here ('gh auth token failed for ' + $GhAccount + '. Nothing was changed.') }
  }
  $script:GhTok = ([string]($tok | Select-Object -First 1)).Trim()
  $tok = $null
  if ($script:GhTok -eq '') { Stop-Here ('gh gave no token for ' + $GhAccount + '. Nothing was changed.') }
  $env:GH_TOKEN = $script:GhTok
  Assert-GhAccount 'the start of the run'
}
function Assert-GhAccount([string]$why) {
  if ($script:GhTok -eq '' -or $env:GH_TOKEN -ne $script:GhTok) { Stop-Here ('Before ' + $why + ': the GitHub token of this run was changed or removed. Nothing more was done; run the script again.') }
  $who = @(& gh.exe api user --jq .login)
  $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
  $login = ([string]($who | Select-Object -First 1)).Trim()
  if ($code -ne 0 -or $login -ne $GhAccount) { Stop-Here ('Before ' + $why + ': GitHub answers as "' + $login + '", not ' + $GhAccount + '. Nothing more was done; sign gh in as ' + $GhAccount + ' and run again.') }
  Info ('GitHub account ' + $login + ' (checked before ' + $why + ')')
}
function Push-Ref([string]$repo, [string]$remote, [string]$refspec, [string]$why) {
  Assert-GhAccount $why
  $null = Git -Repo $repo -GitArgs @('push', '--quiet', $remote, $refspec) -Label ('git push (' + $why + ')')
}
function Get-PrFiles([string]$slug, [int]$n) {
  $r = Invoke-Native -Label ('files of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', '--paginate', ('repos/' + $slug + '/pulls/' + $n + '/files'), '--jq', '.[].filename') -Capture
  return @($r.Out | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -ne '' } | Sort-Object)
}

# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
$script:PrecheckPath = Join-Path $PSScriptRoot 'PRECHECKS.sql'
$RehearsalPath = Join-Path $PSScriptRoot $RehearsalSuite
$RenderGateJs = Join-Path $PSScriptRoot 'render-gate.mjs'
$ContractSrc = Join-Path $PSScriptRoot $ContractName
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-3.10.1' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

foreach ($t in @('git.exe', 'gh.exe', 'node.exe', 'npx.cmd', 'npm.cmd')) {
  if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Stop-Here ($t + ' was not found on PATH.') }
}
$nodeVer = [string](& node.exe --version)
$global:LASTEXITCODE = 0
if ($nodeVer -notmatch '^v(\d+)\.' -or [int]$Matches[1] -lt 21) { Stop-Here ('Node ' + $nodeVer + ' is too old: the scripts and tests need Node 21 or later (22 LTS recommended).') }
if (-not (Test-Path -LiteralPath $GitBash -PathType Leaf)) { Stop-Here ('Git Bash was not found at ' + $GitBash + '.') }
$sshWin = $SshBin -replace '^/([a-zA-Z])/', '$1:\' -replace '/', '\'
if (-not (Test-Path -LiteralPath $sshWin -PathType Leaf)) { Stop-Here ('Windows OpenSSH was not found at ' + $sshWin + '.') }
foreach ($n in @('supabase-production-db-url.txt', 'supabase-backup-passphrase.txt')) {
  if (-not (Test-Path -LiteralPath (Join-Path $SecretRoot $n) -PathType Leaf)) { Stop-Here ('The owner-only file ' + $n + ' is missing in ' + $SecretRoot + '.') }
}
if (-not (Test-Path -LiteralPath $BackupRoot -PathType Container)) { Stop-Here ('The backup folder ' + $BackupRoot + ' is missing.') }
foreach ($pair in @(@($script:PrecheckPath, 'PRECHECKS.sql'), @($RehearsalPath, $RehearsalSuite), @($RenderGateJs, 'render-gate.mjs'), @($ContractSrc, $ContractName))) {
  if (-not (Test-Path -LiteralPath $pair[0] -PathType Leaf)) { Stop-Here ($pair[1] + ' was not found at ' + $pair[0] + '. It belongs next to this script (' + $RelDir + ').') }
}
Use-GhAccount
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
Remove-Item Env:CASCADE_REHEARSAL_PRE_SQL -ErrorAction SilentlyContinue   # this release's rehearsal needs no grant replay (the migration states its own grants)
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok ('tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, the four files next to the script, GitHub as ' + $GhAccount)

if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
$siteUrl = Git-Line $SiteRepo @('remote', 'get-url', '--push', $SiteRemote)
if ($siteUrl -notmatch '^https://github\.com/') { Stop-Here ('The clone ' + $SiteRepo + ' pushes to ' + $siteUrl + ', not over https://github.com/, so the GitHub account pin would not apply to its pushes. Use an https clone (-SiteRepoPath). Nothing was changed.') }
$StaffRepo = Pick-Clone $StaffRepoPath $StaffRepoName 'StaffRepoPath'
$StaffRemote = Get-RemoteName $StaffRepo $StaffRepoName
Info ('Staff app clone: ' + $StaffRepo + ' (remote ' + $StaffRemote + ')')

# ---- the gate: 3.10.0 must be live ------------------------------------------------------------------------------------------
$g130 = Get-Pr $SiteSlug $Gate.Db; $g131 = Get-Pr $SiteSlug $Gate.Fn; $g55 = Get-Pr $StaffSlug $Gate.App
$notLive = @()
if ($g130.state -ne 'MERGED') { $notLive += ('Stay_At_CascadeGSC #' + $Gate.Db + ' is ' + $g130.state) }
if ($g131.state -ne 'MERGED') { $notLive += ('Stay_At_CascadeGSC #' + $Gate.Fn + ' is ' + $g131.state) }
if ($g55.state -ne 'MERGED') { $notLive += ('Cascade-Staff #' + $Gate.App + ' is ' + $g55.state) }
if ($notLive.Count -gt 0) { Stop-Here ('Staff 3.10.0 is not live yet (' + ($notLive -join '; ') + '). Run release/r6b-3.10.0 first; this release goes after it. Nothing was changed.') }

$p149 = Get-Pr $SiteSlug $DbPrs[0].N; $p150 = Get-Pr $SiteSlug $FnPrs[0].N; $p60 = Get-Pr $StaffSlug $Pr60
foreach ($pp in @(@($p149, 'Stay_At_CascadeGSC #149'), @($p150, 'Stay_At_CascadeGSC #150'), @($p60, 'Cascade-Staff #60'))) { if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') } }
$DbOpen = @(); if ($p149.state -ne 'MERGED') { $DbOpen = @($DbPrs[0]) }
$FnOpen = @(); if ($p150.state -ne 'MERGED') { $FnOpen = @($FnPrs[0]) }
$Done60 = ($p60.state -eq 'MERGED')
if ($FnOpen.Count -eq 0 -and $DbOpen.Count -gt 0) { Stop-Here 'The function PR #150 is merged while the database PR #149 is not: the order was not followed. Check by hand.' }
if ($Done60 -and $FnOpen.Count -gt 0) { Stop-Here 'Cascade-Staff #60 is merged but the function PR #150 is not: the order was not followed. Check by hand.' }

$siteBranches = @('main', $SolBranch, $RelBranch) + @($DbOpen | ForEach-Object { $_.Branch }) + @($FnOpen | ForEach-Object { $_.Branch })
$siteRefs = $siteBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$MainNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/main'))
$SolNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$m130 = Get-MergeOid $g130; $m131 = Get-MergeOid $g131
if ($m130 -eq '' -or -not (Test-Ancestor $SiteRepo $m130 $MainNow)) { Stop-Here ('Stay_At_CascadeGSC main ' + $MainNow.Substring(0, 8) + ' does not contain the merge of #' + $Gate.Db + '. Nothing was changed.') }
if ($m131 -eq '' -or -not (Test-Ancestor $SiteRepo $m131 $SolNow)) { Stop-Here ($SolBranch + ' ' + $SolNow.Substring(0, 8) + ' does not contain the merge of #' + $Gate.Fn + '. Nothing was changed.') }

$staffBranches = @('main'); if (-not $Done60) { $staffBranches += $Pr60Branch }
$staffRefs = $staffBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)
$mainRef = $StaffRemote + '/main'
$StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
if (-not (Test-Ancestor $StaffRepo $Gate.AppHead $StaffMainBefore)) { Stop-Here ('Cascade-Staff main ' + $StaffMainBefore.Substring(0, 8) + ' does not contain #' + $Gate.App + ' (' + $Gate.AppHead.Substring(0, 8) + '). Nothing was changed.') }
$served0 = Get-ServedApp
if ($served0.V -eq '' -or $served0.N -eq 0) { Stop-Here ('Could not read the version the live app serves (' + $LiveAppUrl + 'app.js and sw.js). Check the connection and run again. Nothing was changed.') }
if (([version]($served0.V)) -lt ([version]($Gate.AppMin)) -or $served0.N -lt $Gate.ShellMin) { Stop-Here ('The live app serves ' + $served0.V + ' / cs-shell-v' + $served0.N + ', not 3.10.0 / cs-shell-v145 or later. Wait for GitHub Pages after the 3.10.0 go-live, then run again. Nothing was changed.') }
$live0 = Get-LiveFunctions
if (-not $live0.ContainsKey($Gate.FnName)) { Stop-Here ($Gate.FnName + ' is not deployed: 3.10.0 is not complete. Nothing was changed.') }
Ok ('3.10.0 is live: #' + $Gate.Db + ' on main, #' + $Gate.Fn + ' on ' + $SolBranch + ', Cascade-Staff #' + $Gate.App + ' on main ' + $StaffMainBefore.Substring(0, 8) + ', the app serves ' + $served0.V + ' / cs-shell-v' + $served0.N + ', ' + $Gate.FnName + ' deployed (the ledger row is checked below)')

# ---- the PRs ---------------------------------------------------------------------------------------------------------------
foreach ($d in $DbOpen) {
  Assert-Head ('#' + $d.N) $p149.headRefOid $d.Head
  if ($p149.baseRefName -ne 'main') { Stop-Here ('#' + $d.N + ' targets ' + $p149.baseRefName + ', expected main.') }
  if ((Assert-PrChecks $p149 ('Stay_At_CascadeGSC #' + $d.N)) -eq 'none') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' shows no CI checks; Cascade CI should have run on it.') }
  if ([string]$p149.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' has merge conflicts with main.') }
  $pf = Get-PrFiles $SiteSlug $d.N
  if (($pf -join ',') -ne ((@($d.Files) | Sort-Object) -join ',')) { Stop-Here ('#' + $d.N + ' changes other files than its own two: ' + ($pf -join ', ') + '. Check it first.') }
  Ok ('#' + $d.N + ' open at the reviewed head ' + $d.Head.Substring(0, 8) + ', base main, CI green, only its ' + $pf.Count + ' files')
}
if ($DbOpen.Count -eq 0) { Ok '#149 already merged' }
foreach ($f in $FnOpen) {
  Assert-Head ('#' + $f.N) $p150.headRefOid $f.Head
  if ($p150.baseRefName -ne $SolBranch) { Stop-Here ('#' + $f.N + ' targets ' + $p150.baseRefName + ', expected ' + $SolBranch + '.') }
  if ((Assert-PrChecks $p150 ('Stay_At_CascadeGSC #' + $f.N)) -eq 'none') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' shows no CI checks; deno-check and Cascade CI should have run on it.') }
  if ([string]$p150.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' has merge conflicts with ' + $SolBranch + '.') }
  $pf = Get-PrFiles $SiteSlug $f.N
  if (($pf -join ',') -ne ((@($f.Files) | Sort-Object) -join ',')) { Stop-Here ('#' + $f.N + ' changes other files than its own four: ' + ($pf -join ', ') + '. Check it first.') }
  # The sol branch must not have changed _shared or this function since the PR last took the sol branch.
  $mb = Git-Line $SiteRepo @('merge-base', $f.Head, $SolNow)
  $null = Git -Repo $SiteRepo -GitArgs @('diff', '--quiet', $mb, $SolNow, '--', 'supabase/functions/_shared', ('supabase/functions/' + $Fn)) -Label ('_shared or ' + $Fn + ' changed on ' + $SolBranch + ' since #' + $f.N + ' last took it: update #' + $f.N + ' first')
  Ok ('#' + $f.N + ' open at the reviewed head ' + $f.Head.Substring(0, 8) + ', base ' + $SolBranch + ', CI green, only its ' + $pf.Count + ' files, _shared and ' + $Fn + ' unchanged on the sol branch since')
}
if ($FnOpen.Count -eq 0) { Ok '#150 already merged' }

# ---- private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes) --------------------------------------
# site-db: main + #149 merged locally. site-fn: the sol branch + #150 merged locally (the deploy source). site-sol-before: the sol head
# before #150's merge (the rollback build). staff: Cascade-Staff main + #60 merged locally (the test run and the render gate).
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtSol = Join-Path $WtDir 'site-sol'
$WtSol0 = Join-Path $WtDir 'site-sol-before'; $WtRel = Join-Path $WtDir 'site-release'; $WtApp = Join-Path $WtDir 'staff'
New-LocalMerge $SiteRepo $script:WtDb $MainNow $DbOpen 'main'
Ok ('#149 merges cleanly onto main ' + $MainNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
New-LocalMerge $SiteRepo $script:WtFn $SolNow $FnOpen $SolBranch
Ok ('#150 merges cleanly onto ' + $SolBranch + ' ' + $SolNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
$SolBase = $SolNow
if ($FnOpen.Count -eq 0) { $SolBase = Git-Line $SiteRepo @('rev-parse', ((Get-MergeOid $p150) + '^1')) }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol0, $SolBase)
# release-expired-holds is a signed cron function: verify_jwt off, x-cascade-cron-secret checked in code (the auth manifest says so).
$manifest = [IO.File]::ReadAllText((Join-Path $script:WtFn 'docs\architecture\edge-auth-manifest.json')) | ConvertFrom-Json
$me = @($manifest.entries | Where-Object { [string]$_.slug -eq $Fn })
if ($me.Count -ne 1 -or [string]$me[0].mode -ne 'signed') { Stop-Here ('docs/architecture/edge-auth-manifest.json does not list ' + $Fn + ' as mode "signed". Check it first. Nothing was changed.') }
Ok ('edge-auth-manifest: ' + $Fn + ' mode signed (no JWT; x-cascade-cron-secret)')

# ---- the release contract and the migration file -----------------------------------------------------------------------------
$contract = Join-Path $script:WtDb ($ContractRel -replace '/', '\')
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $contract) | Out-Null
Copy-Item -LiteralPath $ContractSrc -Destination $contract -Force
Push-Location $script:WtDb
try { $null = Invoke-Native -Label 'release contract validator (verify-expand-contract.mjs)' -Exe 'node' -ArgList @('scripts/migrations/verify-expand-contract.mjs', '--release', $ContractRel) -Capture }
finally { Pop-Location }
$c = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
if ([string]$c.release_id -ne $ContractId) { Stop-Here ('The contract release_id is ' + $c.release_id + ', expected ' + $ContractId + '.') }
$d = $DbPrs[0]
if (@($c.migrations).Count -ne 1 -or [string]@($c.migrations)[0] -ne $d.Mig) { Stop-Here ('The contract does not list exactly ' + $d.Mig + '.') }
if ((Get-Prop $c.migration_sha256 $d.Mig) -ne $d.Sha) { Stop-Here ('The contract does not pin the reviewed sha256 of ' + $d.Mig + '.') }
$mf = Join-Path $script:WtDb ('supabase\migrations\' + $d.Mig)
if (-not (Test-Path -LiteralPath $mf -PathType Leaf)) { Stop-Here ('The migration ' + $d.Mig + ' is missing in the merged worktree.') }
if ((Get-FileHash -LiteralPath $mf -Algorithm SHA256).Hash.ToLower() -ne $d.Sha) { Stop-Here ('The file ' + $d.Mig + ' does not hash to the reviewed sha256 ' + $d.Sha + '.') }
if (-not (Test-Path -LiteralPath (Join-Path $script:WtDb ($d.Rb -replace '/', '\')) -PathType Leaf)) { Stop-Here ('The rollback file ' + $d.Rb + ' is missing.') }
if (@($c.forward_verification).Count -ne $ForwardCount) { Stop-Here ('The contract lists ' + @($c.forward_verification).Count + ' forward checks, expected ' + $ForwardCount + '.') }
if (-not (Test-Ancestor $script:WtDb $c.source.commit 'HEAD')) { Stop-Here 'The contract source.commit is not in the merged worktree.' }
Ok ('contract ' + $ContractId + ' valid: 1 migration (sha256 checked against the file), ' + $ForwardCount + ' forward checks, the rollback file, the rehearsal suite ' + $RehearsalSuite)

# ---- the database ---------------------------------------------------------------------------------------------------------
$db = Get-DbState
Info ('database: ledger ' + $Version + ' ' + $db['LEDGER'] + ' of 1, 3.10.0 row ' + $Gate.Ledger + ' ' + $db['GATE'] + ' of 1, new objects present ' + $db['OBJ'] + ' of 7, Vault cron secret ' + $db['VAULT'] + ', signed hourly job ' + $db['CRON'] + ' of 1')
if ($db['GATE'] -ne '1') { Stop-Here ('The 3.10.0 database row ' + $Gate.Ledger + ' is not in the ledger: 3.10.0 is not live. Nothing was changed.') }
if ($db['VAULT'] -ne 'true') { Stop-Here 'Vault has no single non-empty cascade_cron_shared_secret: the hourly job and the signed dry run could not sign. Nothing was changed.' }
if ($db['CRON'] -ne '1') { Stop-Here ('There is not exactly one active pg_cron job that sends the cron secret to ' + $Fn + ' (found ' + $db['CRON'] + '). Check cron.job by hand. Nothing was changed.') }
$Applied = $false
if ($db['LEDGER'] -eq '1') {
  if ($db['OBJ'] -ne '7') { Stop-Here 'The ledger has the row but not all 7 new objects are there: rolled back by hand? Check by hand.' }
  $Applied = $true
  Ok 'the migration is already applied (step 1 skips the backup, rehearsal and apply, and re-runs the forward checks)'
} elseif ($db['LEDGER'] -eq '0') {
  if ($DbOpen.Count -eq 0) { Stop-Here '#149 is merged but the migration is not in the ledger: the order was not followed. Check by hand.' }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
} else { Stop-Here ('Unexpected ledger state for ' + $Version + ': ' + $db['LEDGER'] + ' rows. Check by hand.') }

# ---- the Staff app: #60 merged locally onto main, the full test run and the render gate --------------------------------------
$RenderGateNote = 'not run (#60 already merged)'
$AppLive = $served0.V; $ShellBefore = 'cs-shell-v' + $served0.N
if (-not $Done60) {
  Assert-Head '#60' $p60.headRefOid $Pr60Head
  if ($p60.baseRefName -ne 'main' -and $p60.baseRefName -ne $Pr55Branch) { Stop-Here ('Cascade-Staff #60 targets ' + $p60.baseRefName + ', expected main or ' + $Pr55Branch + '.') }
  if (-not (Test-Ancestor $StaffRepo $Gate.AppHead $Pr60Head)) { Stop-Here ('#60 does not contain #' + $Gate.App + ' (' + $Gate.AppHead.Substring(0, 8) + ').') }
  $ck60 = Assert-PrChecks $p60 'Cascade-Staff #60'
  New-LocalMerge $StaffRepo $WtApp $StaffMainBefore @(@{ N = $Pr60; Head = $Pr60Head }) ('Cascade-Staff main ' + $StaffMainBefore.Substring(0, 8))
  $own = @((Git -Repo $StaffRepo -GitArgs @('diff', '--name-only', $Gate.AppHead, $Pr60Head) -Capture).Out | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -ne '' })
  $got = @((Git -Repo $WtApp -GitArgs @('diff', '--name-only', $StaffMainBefore, 'HEAD') -Capture).Out | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -ne '' })
  $extraFiles = @($got | Where-Object { $own -notcontains $_ })
  if ($got.Count -eq 0 -or $extraFiles.Count -gt 0) { Stop-Here ('#60 merged onto Cascade-Staff main changes files that are not #60''s own (' + ($extraFiles -join ', ') + '). Check it first. Nothing was changed.') }
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc); $libJs = [IO.File]::ReadAllText((Join-Path $WtApp 'lib.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#60 merged onto main does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  foreach ($mk in $AppMarkers) { if (-not $appJs.Contains($mk)) { Stop-Here ('#60 app.js does not carry the missing-report notice (' + $mk + ').') } }
  foreach ($mk in $LibMarkers) { if (-not $libJs.Contains($mk)) { Stop-Here ('#60 lib.js does not carry the missing-report notice (' + $mk + ').') } }
  Ok ('#60 open at the reviewed head ' + $Pr60Head.Substring(0, 8) + ' (base ' + $p60.baseRefName + ', GitHub checks: ' + $ck60 + '; Cascade-Staff has no CI, the full test run below is the gate), merges cleanly onto main ' + $StaffMainBefore.Substring(0, 8) + ', changes only its own ' + $got.Count + ' files, carries ' + $AppTo + ' / ' + $ShellTo)

  $pwCore = Find-PwCore; $pwChrome = Find-PwChrome
  $HaveBrowser = ($pwCore -ne '' -and $pwChrome -ne '')
  if ($HaveBrowser) {
    $env:PW_CORE = $pwCore; $env:PW_CHROME = $pwChrome
    Ok ('Playwright: ' + $pwCore + '; browser: ' + $pwChrome)
  } elseif ($AllowNoBrowser) {
    $env:S120_ALLOW_NO_BROWSER = '1'
    Warn 'No Playwright or no Chromium/Edge was found and -AllowNoBrowser was given: the browser tests may fail only for that reason, and the render gate is SKIPPED.'
  } else {
    Info 'The Staff browser tests and the render gate need Playwright (playwright-core) and a Chromium, Chrome or Edge.'
    Info '  To add them on this laptop:  npm.cmd install -g playwright-core   and   npx.cmd playwright install chromium'
    Info '  (or set PW_CORE and PW_CHROME to an existing playwright-core folder and chrome.exe / msedge.exe, then run again)'
    Stop-Here 'No browser for the Staff browser tests and the render gate. Nothing was changed. Run again with -AllowNoBrowser only if this laptop cannot have one.'
  }

  Info ('Staff ' + $AppTo + ': full test run in the private worktree, the Playwright browser tests included (nothing is pushed here; a few minutes)')
  Push-Location $WtApp
  try { $t = Invoke-Native -Label 'npm test in the Staff worktree' -Exe 'npm.cmd' -ArgList @('test', '--', '--test-concurrency=4') -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir 'staff-npm-test.log') }
  finally { Pop-Location }
  foreach ($l in @($t.Out | Where-Object { ([string]$_) -match '^(not ok |# (tests|pass|fail|skipped) )' })) { Info ([string]$l) }
  if ($t.Code -ne 0) {
    $onlyBrowser = Test-OnlyBrowserMissing $t.Out
    if ($onlyBrowser -and $AllowNoBrowser -and -not $HaveBrowser) {
      Warn 'npm test: every failure above is "Playwright or a browser was not found" (-AllowNoBrowser). All other tests passed.'
    } elseif ($onlyBrowser) {
      Stop-Here 'npm test failed only because the browser tests could not start a browser. Check PW_CORE / PW_CHROME (printed above). Full log: logs\staff-npm-test.log'
    } else {
      # Wall-clock photo tests (s120) fail now and then only under the full parallel load. A few failures: rerun ONLY the files that hold them, alone, once.
      $outL = @($t.Out | ForEach-Object { [string]$_ })
      $nFail = 0; foreach ($l in $outL) { if ($l -match '^\S*\s*fail (\d+)\s*$') { $nFail = [int]$Matches[1] } }
      $fi = -1; for ($i = 0; $i -lt $outL.Count; $i++) { if ($outL[$i] -match 'failing tests:') { $fi = $i; break } }
      $files = @(); if ($fi -ge 0) { $files = @($outL[$fi..($outL.Count - 1)] | ForEach-Object { [regex]::Matches($_, 'tests[\\/]([\w.-]+\.test\.mjs)') } | ForEach-Object { 'tests/' + $_.Groups[1].Value } | Sort-Object -Unique) }
      if ($nFail -lt 1 -or $nFail -gt 3 -or $files.Count -lt 1) { Stop-Here ('npm test failed on the Staff ' + $AppTo + ' worktree (' + $nFail + ' failures; 0 expected). Full log: logs\staff-npm-test.log') }
      Warn ('npm test: ' + $nFail + ' failure(s) under the full parallel run, in ' + ($files -join ', ') + '. Rerunning only those files, alone, once.')
      Push-Location $WtApp
      try { $t2 = Invoke-Native -Label 'npm test rerun of the failing files' -Exe 'node' -ArgList (@('--test', '--test-timeout=120000', '--test-concurrency=1') + $files) -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir 'staff-npm-test-rerun.log') } finally { Pop-Location }
      foreach ($l in @($t2.Out | Where-Object { ([string]$_) -match '(tests|pass|fail) \d+\s*$' })) { Info ([string]$l) }
      if ($t2.Code -ne 0) { Stop-Here ('npm test failed, and the failing files failed again alone (' + ($files -join ', ') + '). Logs: logs\staff-npm-test.log, logs\staff-npm-test-rerun.log') }
      Warn ('npm test: the failing files passed alone (' + ($files -join ', ') + '): load-timing only; every other test passed in the full run.')
    }
  } else { Ok 'npm test passed (0 failures, the browser tests included)' }

  $ShotDir = Join-Path $RunDir 'render-gate'
  if ($HaveBrowser) {
    Info 'RENDER GATE: cleaner, admin and owner at 390x844 in ?demo, the missing-report read answered with two made-up rows (check-out 2 days ago and today):'
    Info '  stops unless the cleaner Today shows "2 cleaning reports are not sent yet" with two "Send the report" buttons, the first one goes to'
    Info '  #door/checklist/<that date> (or the checklist with ?stay=<that date>), and admin and owner Needs you show "Cleaning report not in" for both dates'
    $rg = Invoke-Native -Label 'render gate (render-gate.mjs)' -Exe 'node' -ArgList @($RenderGateJs, '--root', $WtApp, '--out', $ShotDir) -Capture -OkCodes @(0, 1, 2, 3) -LogFile (Join-Path $script:LogDir 'render-gate.log')
    foreach ($l in @($rg.Out)) { Info (Plain ([string]$l)) }
    if ($rg.Code -eq 3) { Stop-Here ('The render gate saved every screen but a CHECK failed (listed above under "Checks failed"). #60 needs a fix and this script a re-pin. Screens in ' + $ShotDir + '. Nothing was changed.') }
    if ($rg.Code -ne 0) { Stop-Here ('The render gate could not save every screen (exit ' + $rg.Code + ', see the notes above and logs\render-gate.log). Nothing was changed.') }
    $RenderGateNote = 'passed; screenshots in ' + $ShotDir + ' (list in RENDER-GATE.txt)'
    Ok ('render gate passed: screenshots and RENDER-GATE.txt in ' + $ShotDir)
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $ShotDir + '"') | Out-Null } catch { }
  } else {
    $RenderGateNote = 'SKIPPED (-AllowNoBrowser, no browser on this laptop): check the screens on a phone after GOLIVE'
    Warn ('render gate ' + $RenderGateNote)
  }
} else { Ok 'Cascade-Staff #60 already merged' }

# ---- the edge function ------------------------------------------------------------------------------------------------------
# release-expired-holds is live. In sync with the local merge (site-fn) = an earlier run deployed it; in sync with the sol head before #150 = to deploy;
# neither = someone deployed it by hand (stop). Its verify_jwt stays as it is live (off: a signed cron function).
if (-not $live0.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not deployed at all. Check by hand. Nothing was changed.') }
$FnBefore = [string]$live0[$Fn].version
$script:FnJwt = [bool]$live0[$Fn].verify_jwt
if ($script:FnJwt) { Stop-Here ($Fn + ' is live with verify_jwt on, but the auth manifest says signed (no JWT; the cron sends the secret and the publishable key). Check by hand. Nothing was changed.') }
$FnDone = $false
if (Test-InSync $script:WtFn $Fn 'step0-merged') {
  if (-not $Applied) { Stop-Here ($Fn + ' is already live from #150 but the migration is not applied: it was deployed out of order (harmless: it skips the missing nudges until the SQL is there). Check by hand.') }
  $FnDone = $true; Ok ($Fn + ' is live (v' + $FnBefore + ', verify_jwt off), already in sync with this release (an earlier run deployed it)')
} elseif ($FnOpen.Count -gt 0 -and (Test-InSync $WtSol0 $Fn 'step0-before')) {
  Ok ($Fn + ' is live (v' + $FnBefore + ', verify_jwt off) and matches ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' (before #150): DEPLOY updates it')
} else { Stop-Here ($Fn + ' is live (v' + $FnBefore + ') but matches neither this release nor ' + $SolBranch + ' before #150. Someone deployed it by hand; check first. Nothing was changed.') }
$have = Get-SecretNames
$missing = @($FnSecretsNeeded | Where-Object { -not $have.ContainsKey($_) })
$have = $null
if ($missing.Count -gt 0) { Stop-Here ('Missing function secret (name): ' + ($missing -join ', ') + '. ' + $Fn + ' needs it to accept the cron call and to send the pushes. Nothing was changed.') }
Ok ('function secrets set (names only, values not read): ' + ($FnSecretsNeeded -join ', ') + '; nothing new for this release')

# ---- which steps are still to do ----------------------------------------------------------------------------------------------
$RecordDone = (@((Git -Repo $SiteRepo -GitArgs @('log', '-n', '30', '--format=%s', ($SiteRemote + '/' + $RelBranch)) -Capture).Out | Where-Object { ([string]$_).StartsWith($RecSubj) }).Count -gt 0)
$ApplyDone  = ($Applied -and $DbOpen.Count -eq 0)
if ($ApplyDone -and -not $RecordDone) { Warn ('The release record ("' + $RecSubj + '") is not on ' + $RelBranch + ' although APPLY is finished. Tell the owner; the apply log of that run is the evidence.') }
$DeployDone = ($FnDone -and $FnOpen.Count -eq 0)
$GoliveDone = $Done60
$script:ToAsk = @()
if (-not $ApplyDone)  { $script:ToAsk += 'APPLY' }
if (-not $DeployDone) { $script:ToAsk += 'DEPLOY' }
if (-not $GoliveDone) { $script:ToAsk += 'GOLIVE' }
$script:AskIdx = 0
$s1 = 'to do (backup, rehearsal, apply, record, #149 merge)'; if ($ApplyDone) { $s1 = 'FINISHED (migration applied, #149 merged): skipped, not asked' } elseif ($Applied) { $s1 = 'to do: the migration is applied; left: the record (if missing) and the #149 merge' }
$s2 = 'to do (deploy, drift check, signed dry run, #150 merge)'; if ($DeployDone) { $s2 = 'FINISHED (' + $Fn + ' in sync, #150 merged): skipped, not asked' } elseif ($FnDone) { $s2 = 'to do: ' + $Fn + ' is live from #150; left: the signed dry run and the #150 merge' }
$s3 = 'to do (#60 to main, wait for GitHub Pages)'; if ($GoliveDone) { $s3 = 'FINISHED (#60 merged): skipped, not asked' }
Info ('Step 1 APPLY:  ' + $s1)
Info ('Step 2 DEPLOY: ' + $s2)
Info ('Step 3 GOLIVE: ' + $s3)
if ($script:ToAsk.Count -gt 0) { Write-Host ('   CONFIRM-ORDER: ' + ($script:ToAsk -join ' ')) -ForegroundColor Magenta } else { Write-Host '   CONFIRM-ORDER: none (every step is finished; the run only checks and prints the summary)' -ForegroundColor Magenta }
Info 'Only these words are asked, in this order, each just before its step. A word that is not the one asked stops the run with nothing more changed.'
Ok 'step 0 finished: nothing has been changed yet'

# ===========================================================================================================================
Say '1. Database: backup, restore proof, rehearsal on a copy, then APPLY (the migration, forward checks, record, merge #149)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRb = @('Database:      first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''; then:',
  ('               & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + (To-BashPath (Join-Path $script:WtDb ($d.Rb -replace '/', '\'))) + '"   (#' + $d.N + ' ' + $d.Rb + ': ' + $d.RbNote + ')'),
  ('               the ledger row ' + $Version + ' stays unless the migration is to be applied again later (then delete it by hand)'))
$setName = ''
$RehearsalText = ''
$MissAfterApply = @()
$stampedOut = Join-Path $RunDir ($ContractId + '.release.stamped.json')
if ($ApplyDone) {
  foreach ($l in $dbRb) { Add-Rollback $l }
  $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
  Ok ('step 1 is finished (not asked again); forward checks ok on production (' + $ForwardCount + ')')
} else {
  if (-not $Applied) {
    Info 'PRECHECKS.sql again (read-only):'
    Invoke-Prechecks 'step1'
    $bk = New-BackupSet
    $setName = $bk.Name
    $rh = Bash -Label 'rehearsal of the migration and its suite on the copy (migration-rehearsal-on-host.sh)' -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p6\migration-rehearsal-on-host.sh')), $bk.Path, (To-BashPath $contract), (To-BashPath $RehearsalPath)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'rehearsal.log')
    foreach ($l in @($rh.Out)) { Info ([string]$l) }
    if ($rh.Code -ne 0) { Stop-Here ('The rehearsal failed (exit ' + $rh.Code + '). Production was not touched. See logs\rehearsal.log.') }
    $tapLine = $RehearsalSuite + ' (' + $RehearsalPlan + '/' + $RehearsalPlan + ')'
    if (@($rh.Out | Where-Object { ([string]$_).Contains($tapLine) }).Count -ne 1) { Stop-Here ('The rehearsal did not report pgTAP ' + $tapLine + '.') }
    if (@($rh.Out | Where-Object { ([string]$_) -match ('^forward verification: ' + $ForwardCount + ' passed, 0 failed') }).Count -ne 1) { Stop-Here ('The rehearsal did not report all ' + $ForwardCount + ' forward checks passed.') }
    $RehearsalText = 'forward ' + $ForwardCount + '/' + $ForwardCount + ' and pgTAP ' + $RehearsalSuite + ' ' + $RehearsalPlan + '/' + $RehearsalPlan + ' on the copy'
    Ok ('rehearsal passed on ' + $setName + ': ' + $RehearsalText)

    $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
    $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
    Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
    $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
    Info ('APPLY changes the production database: ' + $d.Mig + ' (#' + $d.N + ') in ONE transaction with its ledger row.')
    Info 'New objects only, nothing existing changes: s_missing_reports_v1 (the check-outs with no cleaning report, dates only, no client grant),'
    Info 'staff_reports_missing_v1 (the app read, signed-in staff only), the push ledger staff_missing_report_nudges (RLS on, service role only) and its'
    Info ('four service-role functions. Staff 3.10.0 calls none of them. Then the ' + $ForwardCount + ' forward checks, the dates still without a report')
    Info ('(read-only), the stamped contract pushed to ' + $RelBranch + ' as the record, and #149 merged into main (the merge runs the booking site')
    Info 'Pages workflow; no page of the site changes).'
    Confirm-Word 'APPLY' ('production: the Cascade database (the missing report migration), then GitHub: the record on ' + $RelBranch + ' and #149 merged into main')
    foreach ($l in $dbRb) { Add-Rollback $l }
    $ap = Bash -Label 'apply-release-on-host.sh (production apply)' -BashArgs @($applyScript, (To-BashPath $contract)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'apply.log')
    foreach ($l in @($ap.Out)) { Info ([string]$l) }
    $db2 = Get-DbState
    if ($db2['LEDGER'] -ne '0') { Add-Changed ('production database: migration ' + $Version + ' applied (ledger row)') }
    if ($ap.Code -ne 0) {
      if ($db2['LEDGER'] -eq '1') { Stop-Here ('The migration is applied but a forward check failed (exit ' + $ap.Code + '). See logs\apply.log; roll back with the database lines below if needed.') }
      Stop-Here ('The apply failed (exit ' + $ap.Code + ') and the ledger has no row: the transaction rolled back, the database is unchanged. See logs\apply.log.')
    }
    if ($db2['LEDGER'] -ne '1' -or $db2['OBJ'] -ne '7') { Stop-Here ('The apply reported success but the ledger has ' + $db2['LEDGER'] + ' row(s) and ' + $db2['OBJ'] + ' of 7 new objects. Check by hand.') }
    Ok ('applied, all ' + $ForwardCount + ' forward checks ok')
    # The evidence goes into the stamped contract (a file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments).
    $evidence = $RehearsalText + '; production forward ' + $ForwardCount + '/' + $ForwardCount + '.'
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js ('const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence=(c.compatibility.evidence?c.compatibility.evidence+" ":"")+"Production release "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": ' + $evidence + '";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));')
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    Copy-Item -LiteralPath $contract -Destination $stampedOut -Force
    $Applied = $true
  } else {
    Info ('APPLY is not finished: the migration is applied, but #149 is not merged' + $(if (-not $RecordDone) { ' and the record is not on ' + $RelBranch } else { '' }) + '. Only that part is left.')
    Confirm-Word 'APPLY' ('GitHub: ' + $(if (-not $RecordDone) { 'the record on ' + $RelBranch + ' and ' } else { '' }) + '#149 merged into main (the database is already applied)')
    foreach ($l in $dbRb) { Add-Rollback $l }
    $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
    Ok ('forward checks ok on production (' + $ForwardCount + ')')
  }
  Info 'Read-only, from production (dates and counts only):'
  $MissAfterApply = Show-MissingNow 'after-apply'
  # The record (the stamped contract) on the release branch, before the merge. On a resume it is found there, or in an earlier run folder.
  if ($RecordDone) {
    Ok ('the record is already on ' + $RelBranch)
  } else {
    if (-not (Test-Path -LiteralPath $stampedOut -PathType Leaf)) {
      $earlier = Get-ChildItem -LiteralPath $WorkRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName ($ContractId + '.release.stamped.json') } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
      if ($earlier) { Copy-Item -LiteralPath $earlier -Destination $stampedOut -Force; Info ('using the stamped contract of an earlier run: ' + $earlier) }
    }
    if (-not (Test-Path -LiteralPath $stampedOut -PathType Leaf)) {
      Warn ('The migration was applied by an earlier run but its stamped contract was not found under ' + $WorkRoot + '. No record is pushed; the merge goes on.')
      Warn ('Tell the owner: the release record on ' + $RelBranch + ' is missing (the production apply and its checks are in that run''s logs).')
    } else {
      $sj = [IO.File]::ReadAllText($stampedOut) | ConvertFrom-Json
      if ([string]$sj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
      $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtRel, ($SiteRemote + '/' + $RelBranch))
      Copy-Item -LiteralPath $stampedOut -Destination (Join-Path $WtRel (($RelDir -replace '/', '\') + '\' + $ContractName)) -Force
      $msg = Join-Path $RunDir 'record-commit-message.txt'
      Write-Utf8 $msg ($RecSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n")
      $null = Git -Repo $WtRel -GitArgs @('add', '--', ($RelDir + '/' + $ContractName))
      $null = Git -Repo $WtRel -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
      $recHead = Git-Line $WtRel @('rev-parse', 'HEAD')
      Push-Ref $WtRel $SiteRemote ('HEAD:refs/heads/' + $RelBranch) ('the push of the release record to ' + $RelBranch)
      Add-Changed ('record commit ' + $recHead.Substring(0, 8) + ' (stamped contract, restore point ' + $setName + ') pushed to ' + $RelBranch)
    }
  }
}
# #149 into main, pinned to its reviewed head.
$p149 = Get-Pr $SiteSlug $d.N
if ($p149.state -ne 'MERGED') {
  if ($p149.baseRefName -ne 'main') { Stop-Here ('#' + $d.N + ' now targets ' + $p149.baseRefName + ', expected main. It was not merged.') }
  if ($p149.headRefOid -ne $d.Head) { Stop-Here ('#' + $d.N + ' head moved to ' + $p149.headRefOid + ' (reviewed: ' + $d.Head + '). It was not merged; the database already has the reviewed migration.') }
  $p149 = Merge-Pr $SiteSlug $d.N $d.Head
  Add-Changed ('#' + $d.N + ' merged into main (merge commit ' + (Get-MergeOid $p149).Substring(0, 8) + '); the booking site Pages workflow runs (no page changed)')
} else { Ok ('#' + $d.N + ' already merged') }
$DbMergeOid = Get-MergeOid $p149
Add-Rollback ('Main:          only after the database rollback: in a worktree of main, git revert -m 1 --no-edit ' + $DbMergeOid + ' (#' + $d.N + '; removes ' + ($d.Files -join ', ') + '), then push to main')

# ===========================================================================================================================
Say ('2. DEPLOY ' + $Fn + ' (from the local merge of #150), ONE signed dry run, then merge #150 into the sol branch')
# ===========================================================================================================================
$fnRb = @(('Function:      put the build from before #150 back (' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + '; verify_jwt stays off):'),
  ('               cd "' + $WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --no-verify-jwt --use-api'),
  ('               (if that folder is gone: git -C "' + $SiteRepo + '" worktree add --detach "' + $WtSol0 + '" ' + $SolBase + ')'))
if ($DeployDone) {
  foreach ($l in $fnRb) { Add-Rollback $l }
  Ok ('step 2 is finished (not asked again): ' + $Fn + ' is live from this release and #150 is merged')
} else {
  if (-not $FnDone) {
    Info ('Deploys to ' + $ProjectRef + ' from the local merge of #150: ' + $Fn + ' (live v' + $FnBefore + ', verify_jwt off, stays off). No new secret.')
    Info 'New in it: after the hold job and its two drains, the hourly run also sends the missing report push (staff_missing_report_nudges_due_v1:'
    Info 'each active cleaner, one push per run for every check-out still without a report; 4:00 pm on the check-out day, 8:00 am the next day,'
    Info '8 am to 8 pm Manila only; claimed before it is sent, so a push goes once).'
  } else { Info ($Fn + ' is already live from this release; left: the signed dry run and the #150 merge.') }
  Info ('Then ONE signed dry run (?dry=1: no hold released, no Telegram, no push) from the database, the way the hourly job calls it, then #150 merged into ' + $SolBranch + ' (no workflow there deploys).')
  Confirm-Word 'DEPLOY' ('production: ' + $(if (-not $FnDone) { 'the edge function ' + $Fn + ', ' } else { '' }) + 'one signed dry run, then GitHub: #150 merged into ' + $SolBranch)
  foreach ($l in $fnRb) { Add-Rollback $l }
  if (-not $FnDone) {
    Deploy-Fn $script:WtFn 'the local merge of #150'
    Add-Changed ($Fn + ' deployed from the local merge of #150 (verify_jwt off, as before)')
    if (-not (Test-InSync $script:WtFn $Fn 'post')) { Stop-Here ($Fn + ' is not in sync with the local merge after its deploy (see logs\drift-post-' + $Fn + '.log).') }
    Ok ($Fn + ' live matches the reviewed code byte for byte')
  }
  $pr = Invoke-SignedDry
  Info ('signed dry run: sent ' + $pr.Sent + ', HTTP status ' + $pr.Status)
  if (-not ($pr.Sent -and $pr.Status -eq '200' -and $pr.Answer)) {
    $why = 'the call could not be sent from the database (see logs\signed-dry-run.log for the psql error; nothing secret is in it)'
    if ($pr.Sent) {
      if ($pr.Status -eq '401') { $why = 'it got 401: Vault cascade_cron_shared_secret and the Edge secret CASCADE_CRON_SHARED_SECRET hold different values (the hourly job is refused too)' }
      elseif ($pr.Status -eq 'none') { $why = 'it got no answer within 75 s' }
      else { $why = ('it got HTTP ' + $pr.Status + ' instead of 200 {"ok":true,"dry":true}') }
    }
    Write-Host ('   DRY RUN FAILED: ' + $why + '. Putting the build from before #150 back now.') -ForegroundColor Red
    Deploy-Fn $WtSol0 ('rollback to ' + $SolBase.Substring(0, 8))
    Add-Changed ($Fn + ' put back by this script: redeployed from ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' (before #150) after the dry run failed')
    if (Test-InSync $WtSol0 $Fn 'rollback') { Ok ($Fn + ' live matches ' + $SolBase.Substring(0, 8) + ' again') } else { Warn ($Fn + ' is NOT in sync with ' + $SolBase.Substring(0, 8) + ' after the rollback deploy. Run the Function rollback lines by hand.') }
    Stop-Here ('The signed dry run of ' + $Fn + ' failed (' + $why + '). The function was put back; #150 was NOT merged. The database change stays (harmless: nothing calls it but Staff 3.10.1, not live yet).')
  }
  Ok 'the signed dry run got 200 {"ok":true,"dry":true}: the hourly job''s call is accepted by the new build (no push was sent)'
  $p150 = Get-Pr $SiteSlug $FnPrs[0].N
  if ($p150.state -ne 'MERGED') {
    if ($p150.headRefOid -ne $FnPrs[0].Head) { Stop-Here ('#150 head moved to ' + $p150.headRefOid + ' (reviewed: ' + $FnPrs[0].Head + '). It was not merged; the function is already live from the reviewed head.') }
    if ($p150.baseRefName -ne $SolBranch) { Stop-Here ('#150 now targets ' + $p150.baseRefName + ', expected ' + $SolBranch + '. Nothing more was merged.') }
    $p150 = Merge-Pr $SiteSlug $FnPrs[0].N $FnPrs[0].Head
    Add-Changed ('#150 merged into ' + $SolBranch + ' (merge commit ' + (Get-MergeOid $p150).Substring(0, 8) + '); only the functions type-check workflow runs, nothing deploys')
  }
}
$FnMergeOid = Get-MergeOid $p150
Add-Rollback ('Sol branch:    after the function rollback: in a worktree of ' + $SolBranch + ', git revert -m 1 --no-edit ' + $FnMergeOid + ' (#150), then push to ' + $SolBranch + ' (so the drift check matches again)')
$null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $SolBranch + ':refs/remotes/' + $SiteRemote + '/' + $SolBranch))
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
if (-not (Test-Ancestor $SiteRepo $FnMergeOid $SolAfter)) { Stop-Here ('The #150 merge is not in ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + '. Check by hand.') }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter)
if (-not (Test-InSync $WtSol $Fn 'sol-after')) { Stop-Here ($Fn + ' does not match the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + ' (see logs\drift-sol-after-' + $Fn + '.log). Check by hand.') }
$live1 = Get-LiveFunctions
if ([bool]$live1[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt on after the deploy; the hourly job sends no user token. Redeploy it with --no-verify-jwt before anything else.') }
$FnAfter = [string]$live1[$Fn].version
Ok ($Fn + ' live v' + $FnAfter + ', status ' + [string]$live1[$Fn].status + ', verify_jwt off, matches the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))

# ===========================================================================================================================
Say '3. GOLIVE: Cascade-Staff #60 into main (Staff 3.10.1 on GitHub Pages)'
# ===========================================================================================================================
if ($Done60) {
  Ok 'step 3 is finished (not asked again): Cascade-Staff #60 already merged'
} else {
  Info ('Retargets #60 to main (if it still targets ' + $Pr55Branch + '), marks it ready and merges it (head ' + $Pr60Head.Substring(0, 8) + ') into main.')
  Info ('GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellBefore + ').')
  Info 'Cleaner Today: one calm card per check-out with no report ("N cleaning reports are not sent yet"), each with Send the report, which opens the'
  Info 'checklist on that stay. Owner, admin and finance: a "Cleaning report not in" row on Needs you for the first 3 days. It clears once the report is saved.'
  Info ('Render gate: ' + $RenderGateNote)
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (Cascade-Staff main)'
  $g55 = Get-Pr $StaffSlug $Gate.App
  if ($g55.state -ne 'MERGED') { Stop-Here ('Cascade-Staff #' + $Gate.App + ' is not merged, so #60 cannot go to main. Nothing was merged.') }
  $p60 = Get-Pr $StaffSlug $Pr60
  if ($p60.headRefOid -ne $Pr60Head) { Stop-Here ('#60 head moved to ' + $p60.headRefOid + ' (reviewed: ' + $Pr60Head + '). Nothing was merged.') }
  if ($p60.baseRefName -ne 'main') {
    if ($p60.baseRefName -ne $Pr55Branch) { Stop-Here ('#60 targets ' + $p60.baseRefName + ', expected main or ' + $Pr55Branch + '. Nothing was merged.') }
    Assert-GhAccount 'the retarget of Cascade-Staff #60 to main'
    $null = Invoke-Native -Label 'retarget of Cascade-Staff #60 to main' -Exe 'gh' -ArgList @('api', '-X', 'PATCH', ('repos/' + $StaffSlug + '/pulls/' + $Pr60), '-f', 'base=main') -Capture
    Add-Changed 'Cascade-Staff #60 now targets main (was the #55 branch, already merged)'
    Start-Sleep -Seconds 5
    $p60 = Get-Pr $StaffSlug $Pr60
    if ($p60.baseRefName -ne 'main') { Stop-Here ('#60 still targets ' + $p60.baseRefName + ' after the retarget. Nothing was merged.') }
  }
  $p60 = Merge-Pr $StaffSlug $Pr60 $Pr60Head
  Add-Changed ('Cascade-Staff #60 merged into main (merge commit ' + (Get-MergeOid $p60).Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
  $Done60 = $true
}
$Merge60 = Get-MergeOid $p60
$rb1 = 'git -C "' + $StaffRepo + '" fetch ' + $StaffRemote + '; git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $StaffRemote + '/main'
$rb2 = 'cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge60 + '   (back to Staff 3.10.0 / cs-shell-v145; reverts every file #60 changed)'
$rb3 = 'npm.cmd test, then git push ' + $StaffRemote + ' HEAD:refs/heads/main (if a phone stays on 3.10.1 after that, name the shell cs-shell-v147 in sw.js CACHE_NAME and app.js PC_SHELL, commit, push)'
Add-Rollback ('Staff app:     ' + $rb1); Add-Rollback ('               ' + $rb2); Add-Rollback ('               ' + $rb3)
$served = @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'"), 'lib.js|function missingList(')
$staffServed = Wait-Served $LiveAppUrl $served ('Staff ' + $AppTo)
if ($staffServed) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo) } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for Cascade-Staff, then open ' + $LiveAppUrl + 'app.js.') }

# ===========================================================================================================================
Say 'Read-only checks after GOLIVE'
# ===========================================================================================================================
$post = @'
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'READ=' || (has_function_privilege('authenticated', 'public.staff_reports_missing_v1()', 'execute') and not has_function_privilege('anon', 'public.staff_reports_missing_v1()', 'execute'))::text;
rollback;
'@
$pq = Invoke-ProdSql 'post-golive' $post
$readOk = '(not read)'; foreach ($l in @($pq.Out)) { if (([string]$l) -match '^READ=(.*)$') { $readOk = $Matches[1] } }
$PostLines = @(('staff_reports_missing_v1 callable by signed-in staff only: ' + $readOk + ' (expected true)'))
$PostLines += (Show-MissingNow 'post-golive')
$PostLines += ($Fn + ': live v' + $FnAfter + ', verify_jwt off, in sync with ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))
if ($readOk -ne 'true') { Warn 'staff_reports_missing_v1 is not callable as this release sets it. Check by hand.' }
foreach ($l in $PostLines) { Info $l }

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Staff 3.10.1, missing cleaning report notice (' + $ContractId + ', ' + $Fn + ') - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: migration ' + $Version + ' applied, ' + $ForwardCount + ' forward checks ok' + $(if ($setName -ne '') { ', restore point ' + $setName } else { '' }) + '; #149 merge ' + $DbMergeOid)
[void]$sum.Add('Edge function ' + $Fn + ': v' + $FnBefore + ' to v' + $FnAfter + ', verify_jwt off, signed dry run 200, in sync with sol ' + $SolAfter.Substring(0, 8) + ' (before ' + $SolBase.Substring(0, 8) + '); #150 merge ' + $FnMergeOid)
[void]$sum.Add('Staff app: ' + $AppTo + ' / ' + $ShellTo + ' served: ' + [string]$staffServed + '; Cascade-Staff #60 merge ' + $Merge60)
[void]$sum.Add('Render gate: ' + $RenderGateNote)
[void]$sum.Add('GitHub account for every push and merge: ' + $GhAccount)
[void]$sum.Add('')
[void]$sum.Add('Read-only checks after GOLIVE:')
foreach ($l in $PostLines) { [void]$sum.Add('  ' + $l) }
[void]$sum.Add('')
[void]$sum.Add('Phone checks now (reload once; close and reopen the app if the old version stays):')
[void]$sum.Add('  1. Every role: the footer reads v' + $AppTo + '.')
[void]$sum.Add('  2. Cleaner phone, Today: the card "N cleaning report(s) not sent yet" (one row per check-out of the last 7 days with no report; today''s')
[void]$sum.Add('     check-out from 4:00 pm), and Send the report opens the checklist on that stay. Nothing shows when every report is in.')
[void]$sum.Add('  3. Admin (and owner) Today, Needs you: a row "Cleaning report not in - <day> check-out" for each such check-out of the last 3 days.')
[void]$sum.Add('  4. After a report is sent, its card row and its Needs you row are gone at the next load.')
[void]$sum.Add('  5. Cleaner phone with alerts on: one gentle push at 4:00 pm on a check-out day with no report, one at 8:00 am the next day, never at night.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; to undo everything go in this order: Staff app, then the function, then the sol branch, then the database,')
[void]$sum.Add('then main):')
foreach ($l in (Get-RollbackOrdered)) { [void]$sum.Add('  ' + $l) }
[void]$sum.Add('  Release record: the commit "' + $RecSubj + ' ..." on ' + $RelBranch + ' stays (it records what was applied).')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
