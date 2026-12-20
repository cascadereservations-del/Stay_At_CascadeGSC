# Release-R5.ps1
# Production release of round 5 (Staff 3.9.0): five database migrations (release contract r5_server_20270128), the edge function
# notify-cleaner-payment (laundry may ask to be paid; every owner/admin phone gets a push) and the Staff app 3.9.0 (cs-shell-v139).
# Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/r5-3.9.0):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r5-3.9.0\Release-R5.ps1"
#   where <checkout> is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql, ACL-REPLAY.sql and render-gate.mjs are in the same folder as this script.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\cascade-staff"  -AllowNoBrowser
#
# What ships (heads pinned below; step 0 stops if a head moved):
#   Stay_At_CascadeGSC #112 claude/r5-server-sql -> main                          migrations 20270128000000..0400, rollbacks, pgTAP,
#                                                                                   release contract r5_server_20270128
#   Stay_At_CascadeGSC #113 claude/r5-pay-push   -> codex/cascade-waves-0-1-sol   notify-cleaner-payment (admin push, laundry asks)
#   cascade-staff      #47  claude/staff-3.9.0-r5 -> main                          Staff 3.9.0, cs-shell-v139 (GitHub Pages)
#
# Steps (stops at the first failure):
#   0. Read-only: tools, gh login, the three PR heads, bases, merge state and CI, cascade-staff main still 3.8.6 / cs-shell-v138 with
#      nothing #47 lacks, the full Staff test run (npm test, Playwright browser tests included) in a private worktree of #47, the
#      RENDER GATE (owner, admin, cleaner and laundry at 390x844 in ?demo, PNGs saved to the run folder), the release contract and
#      migration hashes, the live notify-cleaner-payment and its secret names, the database state and PRECHECKS.sql (read-only).
#   1. Backup, restore proof and rehearsal on a copy (production only read), then                                    [types APPLY]
#      the five migrations applied to production (one transaction each, with its ledger row), 14 forward checks, the record commit
#      pushed to #112, #112 merged into main.
#   2. notify-cleaner-payment deployed from #113's head (verify_jwt stays off), drift-checked, listed; #113 merged    [types DEPLOY]
#      into the sol branch and the function checked against the merged sol head.
#   3. cascade-staff #47 marked ready and merged into main; wait for GitHub Pages to serve 3.9.0.                    [types GOLIVE]
# Ends with a summary and the exact rollback commands (also saved in the run folder as SUMMARY-and-ROLLBACK.txt).
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: applied migrations (ledger rows), a pushed record commit, a function already in sync with #113,
# and merged PRs are detected and skipped.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own bash
# runners read them; the Supabase CLI uses its stored login; secret NAMES only are checked.

param(
  [string]$SiteRepoPath = '',
  [string]$StaffRepoPath = '',
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here).
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$PrecheckFile = '',
  [string]$WorkRoot = '',
  [string]$LiveAppUrl = 'https://cascadereservations-del.github.io/Cascade-Staff/',
  # Pinned: Supabase CLI 3.7.0 (Dec 17) asks a deploy confirmation; 3.6.0 with SUPABASE_YES=true deploys unattended (stay-times run, Dec 18).
  [string]$SupabaseCli = 'supabase@3.6.0',
  # Only when this laptop cannot have Playwright and a Chromium/Edge: the browser tests may fail ONLY for that reason and the
  # render gate is skipped (said loudly in the summary). Without it, a missing browser stops the run.
  [switch]$AllowNoBrowser
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$env:SUPABASE_YES = 'true'

# ---- pinned release facts (2026-12-20) ------------------------------------------------------------------------------------
$SiteSlug  = 'cascadereservations-del/Stay_At_CascadeGSC'
$StaffSlug = 'cascadereservations-del/cascade-staff'
$SolBranch = 'codex/cascade-waves-0-1-sol'
$Pr112 = 112; $Pr112Branch = 'claude/r5-server-sql';  $Pr112Head = 'cbff4b09200bbf21821c6e0eb457416ddb63c628'
$Pr113 = 113; $Pr113Branch = 'claude/r5-pay-push';    $Pr113Head = '653fae6d77a33c1e6e38bf5874fe108a34978464'
$Pr47  = 47;  $Pr47Branch  = 'claude/staff-3.9.0-r5'; $Pr47Head  = '5edcceb4166a304d315b21d882d69952d77a2897'
$Migrations = @(
  @('20270128000000_r5_staff_names.sql',       'f831496037df40a73b8de11759c185af6f91c13fdce2c8228f0ebf8aa7b8a544'),
  @('20270128000100_r5_app_settings_keys.sql', '762afb7319f93ce2a1900acbc24249a41e97a1e8e6d69ab7086a979f46b83e68'),
  @('20270128000200_r5_who_is_staying.sql',    'f51dea5d192453d1a8a414fcdb75fce82f2a89ae9c2883302b605f228acca985'),
  @('20270128000300_r5_reports.sql',           '79971246a68bd79eb67987ed8c9d69b288e72356bed75595703227341db034e1'),
  @('20270128000400_r5_laundry_pay.sql',       'e226d44643dd570e4192bad956e94b3d55365a4c341e581f0fe203a5dd5edb4b'))
$ContractRel  = 'supabase/releases/r5_server_20270128.release.json'
$ContractId   = 'r5_server_20270128'
$ForwardCount = 14
$ContractPrechecks = 0
# The rehearsal runs the four r5 suites and the four older suites #112 updated for the new bodies (plans as in each file).
$RehearsalSuites = @(
  @('r5_staff_names', 30), @('r5_who_is_staying', 56), @('r5_reports', 34), @('r5_laundry_pay', 29),
  @('s135_pay_extras_fix', 21), @('settings_lock_and_inventory_aal', 13), @('staff_signin_team', 13), @('staff_signin_pin', 10))
# Rollback files, in the order they run (5, 4, 3, 2, 1). Each carries its own begin/commit.
$RollbackRels = @(
  'supabase/rollbacks/20270128_r5_laundry_pay.sql', 'supabase/rollbacks/20270128_r5_reports.sql', 'supabase/rollbacks/20270128_r5_who_is_staying.sql',
  'supabase/rollbacks/20270128_r5_app_settings_keys.sql', 'supabase/rollbacks/20270128_r5_staff_names.sql')
$PreSqlRel = 'supabase/releases/support/s136_pre_grants.sql'
$AclRoles = 'public|anon|authenticated|service_role'
$AclShapes = @(
  ('^do \$acl\$ declare r text; begin foreach r in array array\[''anon'', ''authenticated'', ''service_role''\] loop if not exists \(select 1 from pg_roles where rolname = r\) then execute format\(''create role %I nologin noinherit'', r\); end if; end loop; end \$acl\$;$'),
  ('^revoke all on (schema public|all (routines|tables|sequences) in schema public) from public, anon, authenticated, service_role;$'),
  ('^grant [^;]+ to (' + $AclRoles + ')( with grant option)?;$'),
  ('^do \$g\$ begin grant [^;]+ to (' + $AclRoles + ')( with grant option)?; exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name then raise warning ''acl replay skipped \(not on the copy\): %'', sqlerrm; end \$g\$;$'),
  ('^alter default privileges( in schema public)? grant [A-Z, ]+ on (tables|sequences|functions|types|schemas) to (' + $AclRoles + ')( with grant option)?;$'),
  ('^alter default privileges revoke all on (tables|sequences|functions|types|schemas) from public, anon, authenticated, service_role;$'))
$PrecheckRows = 12
$RecSubj = 'Record: r5 server release applied'
# The edge function. verify_jwt stays OFF as it is live today (requireStaffAccess checks the JWT and the role inside).
$Fn = 'notify-cleaner-payment'
# telegram-expense bundles the same _shared/cascade-core/staffpay.ts #113 changes; it is NOT deployed here (drift reported only).
$FnShared = 'telegram-expense'
$FnSecretsNeeded = @('TELEGRAM_BOT_TOKEN', 'TELEGRAM_FINANCE_CHAT_ID')
$FnSecretsPush   = @('VAPID_PUBLIC_KEY', 'VAPID_PRIVATE_KEY', 'VAPID_SUBJECT')
# The Staff app.
$AppLiveOk = @('3.8.6'); $ShellLive = 'cs-shell-v138'; $AppTo = '3.9.0'; $ShellTo = 'cs-shell-v139'; $ShellRollback = 'cs-shell-v140'
$AppMarker = 'function R5_reportPage('
$BoardUrl = 'https://claude.ai/artifact/DW5TBVE5ayvXz5zv2pL3Ym'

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
  $all = @('-c', 'safe.directory=*', '-c', 'core.autocrlf=false', '-C', $Repo) + $GitArgs
  if ($Label -eq '') { $Label = 'git ' + ($GitArgs -join ' ') }
  return (Invoke-Native -Label $Label -Exe 'git.exe' -ArgList $all -Capture:$Capture -OkCodes $OkCodes)
}
function Git-Line([string]$Repo, [string[]]$GitArgs) {
  return ([string]((Git -Repo $Repo -GitArgs $GitArgs -Capture).Out | Select-Object -First 1)).Trim()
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
# Draft PRs are marked ready first (gh pr ready; if that fails, the REST ready_for_review call), then merged by REST,
# pinned to the head commit (GitHub refuses the merge if the head moved).
function Set-PrReady([string]$slug, [int]$n) {
  $d = ([string]((Invoke-Native -Label ('read draft state of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', ('repos/' + $slug + '/pulls/' + $n), '--jq', '.draft') -Capture).Out | Select-Object -First 1)).Trim()
  if ($d -ne 'true') { return }
  $r = Invoke-Native -Label ('gh pr ready ' + $n) -Exe 'gh' -ArgList @('pr', 'ready', [string]$n, '--repo', $slug) -Capture -OkCodes @(0..255)
  if ($r.Code -ne 0) {
    $null = Invoke-Native -Label ('ready_for_review of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', '-X', 'POST', ('repos/' + $slug + '/pulls/' + $n + '/ccr/ready_for_review')) -Capture
  }
  $d = ([string]((Invoke-Native -Label ('read draft state of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', ('repos/' + $slug + '/pulls/' + $n), '--jq', '.draft') -Capture).Out | Select-Object -First 1)).Trim()
  if ($d -ne 'false') { Stop-Here ($slug + ' #' + $n + ' is still a draft after the ready step. Mark it ready for review on GitHub, then run again. Nothing was merged.') }
}
function Merge-Pr([string]$slug, [int]$n, [string]$sha) {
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
function Test-RefHas([string]$repo, [string]$ref, [string]$path, [string]$text) {
  $r = Git -Repo $repo -GitArgs @('grep', '-q', '-F', '-e', $text, $ref, '--', $path) -OkCodes @(0, 1) -Label ('git grep in ' + $path)
  return ($r.Code -eq 0)
}
function Wait-Served([string]$url, [string[]]$texts, [string]$what) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  for ($k = 1; $k -le 45; $k++) {
    try {
      $all = $true
      foreach ($pair in $texts) {
        $i = $pair.IndexOf('|'); $path = $pair.Substring(0, $i); $want = $pair.Substring($i + 1)
        $body = (Invoke-WebRequest -UseBasicParsing -Uri ($url + $path + '?cb=' + [DateTime]::UtcNow.Ticks) -Headers @{ 'Cache-Control' = 'no-cache' } -TimeoutSec 30).Content
        if ($body -is [byte[]]) { $body = [Text.Encoding]::UTF8.GetString($body) }
        if (-not ([string]$body).Contains($want)) { $all = $false }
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
function Get-DbState {
  $sql = @'
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'LEDGER=' || (select count(*) from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400'))::text;
select 'APPLIED=' || coalesce((select string_agg(version, ',' order by version) from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400')), 'none');
select 'NAMESV2=' || (to_regprocedure('public.staff_names_v2()') is not null)::text;
select 'DISPNAME=' || (to_regprocedure('public.staff_display_name_v1(uuid)') is not null)::text;
select 'LAUNDRY=' || (to_regprocedure('public.admin_add_role_pay_rate_v1(uuid,text,date,numeric,text)') is not null)::text;
select 'RATES=' || case when to_regclass('public.staff_role_pay_rates') is null then '-1' else (xpath('/row/c/text()', query_to_xml('select count(*) as c from public.staff_role_pay_rates where role = ''laundry''', false, true, '')))[1]::text end;
rollback;
'@
  # RATES reads the count only when the table exists: query_to_xml runs its text only in that branch, so a missing table is never parsed.
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'APPLIED', 'NAMESV2', 'DISPNAME', 'LAUNDRY', 'RATES')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|APPLIED|NAMESV2|DISPNAME|LAUNDRY|RATES)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
  foreach ($k in $keys) { if (-not $st.ContainsKey($k)) { Stop-Here ('The database state read did not return ' + $k + '.') } }
  return $st
}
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the release/r5-3.9.0 branch, next to this script.') }
  if ($bad -gt 0) { Stop-Here ($bad.ToString() + ' of ' + $PrecheckRows + ' prechecks are not ok. Nothing was applied.') }
  Ok ('all ' + $PrecheckRows + ' prechecks ok')
}
# The live functions (supabase functions list), as a hashtable slug -> object.
function Get-LiveFunctions {
  $fl = Invoke-Native -Label ('supabase functions list (CLI not signed in? run: npx.cmd ' + $SupabaseCli + ' login)') -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'list', '--project-ref', $ProjectRef, '-o', 'json') -Capture
  $raw = ($fl.Out -join "`n"); $i0 = $raw.IndexOf('[')
  if ($i0 -lt 0) { Stop-Here 'supabase functions list did not return JSON.' }
  $h = @{}
  foreach ($f in (ConvertFrom-Json $raw.Substring($i0))) { $h[[string]$f.slug] = $f }   # foreach: 5.1 returns a JSON array as one object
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

# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
$script:AclReplayPath = Join-Path $PSScriptRoot 'ACL-REPLAY.sql'
$RenderGateJs = Join-Path $PSScriptRoot 'render-gate.mjs'
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-r5-3.9.0' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

# deno is optional: #113's GitHub CI (deno check and deno test) ran at its pinned head, and step 0 stops unless that CI is green.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from #113 CI instead (checked green below).' }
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
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql was not found at ' + $PrecheckFile + '. It belongs next to this script (release/r5-3.9.0); or pass -PrecheckFile.') }
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
if (-not (Test-Path -LiteralPath $script:AclReplayPath -PathType Leaf)) { Stop-Here ('ACL-REPLAY.sql was not found at ' + $script:AclReplayPath + '. It belongs next to this script (release/r5-3.9.0).') }
if (-not (Test-Path -LiteralPath $RenderGateJs -PathType Leaf)) { Stop-Here ('render-gate.mjs was not found at ' + $RenderGateJs + '. It belongs next to this script (release/r5-3.9.0).') }
$null = Invoke-Native -Label 'gh auth status (gh is not signed in: run gh auth login)' -Exe 'gh' -ArgList @('auth', 'status') -Capture
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok 'tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, PRECHECKS.sql, ACL-REPLAY.sql, render-gate.mjs, gh login'

# ---- the three PRs ---------------------------------------------------------------------------------------------------------
if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
$StaffRepo = Pick-Clone $StaffRepoPath 'cascade-staff' 'StaffRepoPath'
$StaffRemote = Get-RemoteName $StaffRepo 'cascade-staff'
Info ('Staff app clone: ' + $StaffRepo + ' (remote ' + $StaffRemote + ')')
$p112 = Get-Pr $SiteSlug $Pr112; $p113 = Get-Pr $SiteSlug $Pr113; $p47 = Get-Pr $StaffSlug $Pr47
$Done112 = ($p112.state -eq 'MERGED'); $Done113 = ($p113.state -eq 'MERGED'); $Done47 = ($p47.state -eq 'MERGED')
foreach ($pp in @(@($p112, 'Stay_At_CascadeGSC #112', 'main'), @($p113, 'Stay_At_CascadeGSC #113', $SolBranch), @($p47, 'cascade-staff #47', 'main'))) {
  if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') }
  if ($pp[0].state -eq 'OPEN' -and $pp[0].baseRefName -ne $pp[2]) { Stop-Here ($pp[1] + ' targets ' + $pp[0].baseRefName + ', expected ' + $pp[2] + '.') }
}
if ($Done113 -and -not $Done112) { Stop-Here '#113 (the function) is merged but #112 (the database) is not: the order was not followed. Check by hand.' }
if ($Done47 -and -not $Done113) { Stop-Here 'cascade-staff #47 (Staff 3.9.0) is merged but #113 (the function) is not: the order was not followed. Check by hand.' }
# A merged PR's branch may be deleted on GitHub, so it is fetched only while its PR is open (its merge commit is on its base).
$siteBranches = @('main', $SolBranch); if (-not $Done112) { $siteBranches += $Pr112Branch }; if (-not $Done113) { $siteBranches += $Pr113Branch }
$siteRefs = $siteBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
if (-not $Done112) {
  $Head112State = Assert-Head $SiteRepo '#112' $p112.headRefOid $Pr112Head @($RecSubj)
  if ((Assert-PrChecks $p112 'Stay_At_CascadeGSC #112') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #112 shows no CI checks; Cascade CI (the database job) should have run on it.' }
  if ([string]$p112.mergeable -eq 'CONFLICTING') { Stop-Here 'Stay_At_CascadeGSC #112 has merge conflicts with main.' }
  Ok ('#112 open at ' + $p112.headRefOid.Substring(0, 8) + ' (' + $Head112State + '), base main, CI green')
} else { Ok '#112 already merged' }
if (-not $Done113) {
  $null = Assert-Head $SiteRepo '#113' $p113.headRefOid $Pr113Head @()
  if ((Assert-PrChecks $p113 'Stay_At_CascadeGSC #113') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #113 shows no CI checks; deno-check and Cascade CI should have run on it.' }
  if ([string]$p113.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #113 has merge conflicts with ' + $SolBranch + '.') }
  Ok ('#113 open at the reviewed head ' + $Pr113Head.Substring(0, 8) + ', base ' + $SolBranch + ', CI green')
} else { Ok '#113 already merged' }

$staffBranches = @('main'); if (-not $Done47) { $staffBranches += $Pr47Branch }
$staffRefs = $staffBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)
$mainRef = $StaffRemote + '/main'
$WtDir = Join-Path $RunDir 'wt'; $WtApp = Join-Path $WtDir 'staff'
$AppLive = ''; $StaffMainBefore = ''
$RenderGateDone = $false; $RenderGateNote = 'not run (#47 already merged)'
if (-not $Done47) {
  $null = Assert-Head $StaffRepo '#47' $p47.headRefOid $Pr47Head @()
  if ([string]$p47.mergeable -eq 'CONFLICTING') { Stop-Here 'cascade-staff #47 has merge conflicts with main.' }
  $ck47 = Assert-PrChecks $p47 'cascade-staff #47'
  Ok ('#47 open at the reviewed head ' + $Pr47Head.Substring(0, 8) + ', base main (GitHub checks: ' + $ck47 + '; the full test run below is the gate)')
  $mainPkg = ((Git -Repo $StaffRepo -GitArgs @('show', ($mainRef + ':package.json')) -Capture).Out -join "`n") | ConvertFrom-Json
  $AppLive = [string]$mainPkg.version
  if ($AppLiveOk -notcontains $AppLive) { Stop-Here ('cascade-staff main is at ' + $AppLive + ', expected ' + ($AppLiveOk -join ' or ') + '. Someone shipped another Staff version; #47 must be brought up to date and this script re-pinned.') }
  if (-not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) { Stop-Here ('cascade-staff main is ' + $AppLive + ' but sw.js is not ' + $ShellLive + '. Check main first.') }
  $StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
  $extra = Git-Line $StaffRepo @('rev-list', '--no-merges', '--count', ($Pr47Head + '..' + $StaffMainBefore))
  if ($extra -ne '0') { Stop-Here ('cascade-staff main has ' + $extra + ' commit(s) that #47 does not contain. #47 must merge main and this script be re-pinned.') }
  Ok ('cascade-staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ' (the rollback target); #47 holds every commit of it')

  $null = Git -Repo $StaffRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtApp, $Pr47Head)
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#47 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  if (-not $appJs.Contains($AppMarker)) { Stop-Here '#47 app.js does not carry the round 5 Reports page (R5_reportPage).' }
  Ok ('#47 carries Staff ' + $AppTo + ' / ' + $ShellTo + ' and the round 5 screens')

  # Playwright and a browser: the Staff browser tests read PW_CORE and PW_CHROME; the render gate uses the same two.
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
    Info ('  playwright-core found: ' + $(if ($pwCore -ne '') { $pwCore } else { 'no' }) + '; browser found: ' + $(if ($pwChrome -ne '') { $pwChrome } else { 'no' }))
    Info '  To add them on this laptop:  npm.cmd install -g playwright-core   and   npx.cmd playwright install chromium'
    Info '  (or set PW_CORE and PW_CHROME to an existing playwright-core folder and chrome.exe / msedge.exe, then run again)'
    Stop-Here 'No browser for the Staff browser tests and the render gate. Nothing was changed. Run again with -AllowNoBrowser only if this laptop cannot have one.'
  }

  Info ('Staff ' + $AppTo + ': full test run in the private worktree (nothing is pushed here; a few minutes)')
  Push-Location $WtApp
  try {
    $t = Invoke-Native -Label 'npm test in the Staff worktree' -Exe 'npm.cmd' -ArgList @('test') -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir 'staff-npm-test.log')
  } finally { Pop-Location }
  foreach ($l in @($t.Out | Where-Object { ([string]$_) -match '^(not ok |# (tests|pass|fail|skipped) )' })) { Info ([string]$l) }
  if ($t.Code -ne 0) {
    $onlyBrowser = Test-OnlyBrowserMissing $t.Out
    if ($onlyBrowser -and $AllowNoBrowser -and -not $HaveBrowser) {
      Warn 'npm test: every failure above is "Playwright or a browser was not found" (-AllowNoBrowser). All other tests passed.'
    } elseif ($onlyBrowser) {
      Stop-Here 'npm test failed only because the browser tests could not start a browser. Check PW_CORE / PW_CHROME (printed above). Full log: logs\staff-npm-test.log'
    } else {
      Stop-Here ('npm test failed on the Staff ' + $AppTo + ' worktree. Full log: logs\staff-npm-test.log')
    }
  } else { Ok 'npm test passed (0 failures)' }

  # RENDER GATE: the screens the owner compares with the round 5 board before typing APPLY.
  $ShotDir = Join-Path $RunDir 'render-gate'
  if ($HaveBrowser) {
    Info ('RENDER GATE: owner, admin, cleaner and laundry at 390x844 in ?demo (Today, More, Calendar, Who is staying, Reports, one report)')
    $rg = Invoke-Native -Label 'render gate (render-gate.mjs)' -Exe 'node' -ArgList @($RenderGateJs, '--root', $WtApp, '--out', $ShotDir) -Capture -OkCodes @(0, 1, 2) -LogFile (Join-Path $script:LogDir 'render-gate.log')
    foreach ($l in @($rg.Out)) { Info (Plain ([string]$l)) }
    if ($rg.Code -ne 0) { Stop-Here ('The render gate could not save every screen (exit ' + $rg.Code + ', see the notes above and logs\render-gate.log). Nothing was changed.') }
    $RenderGateDone = $true; $RenderGateNote = 'screenshots in ' + $ShotDir + ' (list in RENDER-GATE.txt)'
    Ok ('render gate: screenshots saved in ' + $ShotDir)
    Info ('Compare them with the round 5 board before typing APPLY: ' + $BoardUrl)
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $ShotDir + '"') | Out-Null } catch { }
  } else {
    $RenderGateNote = 'SKIPPED (-AllowNoBrowser, no browser on this laptop): compare the screens on a phone after GOLIVE'
    Warn ('render gate ' + $RenderGateNote)
  }
} else { Ok 'cascade-staff #47 already merged' }

# ---- private worktrees of the booking site repo (LF checkout, so the bash runners and hashed SQL keep their bytes) ------------
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtSol = Join-Path $WtDir 'site-sol'
$script:WtSol0 = Join-Path $WtDir 'site-sol-before'
$dbRef = $p112.headRefOid; if ($Done112) { $dbRef = $p112.mergeCommit.oid }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtDb, $dbRef)
if (-not $Done113) { $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtFn, $Pr113Head) }
# The sol head before #113 (the function this release replaces, and its rollback target). On a resume after the merge: the merge's first parent.
$SolBase = $SolBefore
if ($Done113) { $SolBase = Git-Line $SiteRepo @('rev-parse', ([string]$p113.mergeCommit.oid + '^1')) }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtSol0, $SolBase)
Ok ('worktrees in ' + $WtDir)

# ---- the release contract and the five migration files ----------------------------------------------------------------------
$contract = Join-Path $script:WtDb ($ContractRel -replace '/', '\')
Push-Location $script:WtDb
try {
  $null = Invoke-Native -Label 'release contract validator (verify-expand-contract.mjs)' -Exe 'node' -ArgList @('scripts/migrations/verify-expand-contract.mjs', '--release', $ContractRel) -Capture
} finally { Pop-Location }
$c = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
if ([string]$c.release_id -ne $ContractId) { Stop-Here ('The contract release_id is ' + $c.release_id + ', expected ' + $ContractId + '.') }
$cm = @($c.migrations)
if ($cm.Count -ne $Migrations.Count) { Stop-Here ('The contract lists ' + $cm.Count + ' migrations, expected ' + $Migrations.Count + '.') }
for ($i = 0; $i -lt $Migrations.Count; $i++) {
  $m = $Migrations[$i]
  if ([string]$cm[$i] -ne $m[0]) { Stop-Here ('The contract migration ' + ($i + 1) + ' is ' + $cm[$i] + ', expected ' + $m[0] + '.') }
  if ((Get-Prop $c.migration_sha256 $m[0]) -ne $m[1]) { Stop-Here ('The contract does not pin the reviewed sha256 of ' + $m[0] + '.') }
  $mf = Join-Path $script:WtDb ('supabase\migrations\' + $m[0])
  if ((Get-FileHash -LiteralPath $mf -Algorithm SHA256).Hash.ToLower() -ne $m[1]) { Stop-Here ('The file ' + $m[0] + ' in the #112 worktree does not hash to the reviewed sha256 ' + $m[1] + '.') }
}
$cPre = Get-Prop $c 'prechecks'; $cPreN = 0; if ($null -ne $cPre) { $cPreN = @($cPre).Count }
if ($cPreN -ne $ContractPrechecks) { Stop-Here ('The contract lists ' + $cPreN + ' prechecks, expected ' + $ContractPrechecks + ' (the prechecks of this release are in PRECHECKS.sql).') }
if (@($c.forward_verification).Count -ne $ForwardCount) { Stop-Here ('The contract lists ' + @($c.forward_verification).Count + ' forward checks, expected ' + $ForwardCount + '.') }
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #112'
foreach ($rb in $RollbackRels) { if (-not (Test-Path -LiteralPath (Join-Path $script:WtDb ($rb -replace '/', '\')) -PathType Leaf)) { Stop-Here ('The rollback file ' + $rb + ' is missing in the #112 worktree.') } }
foreach ($s in $RehearsalSuites) { if (-not (Test-Path -LiteralPath (Join-Path $script:WtDb ('supabase\tests\database\' + $s[0] + '.sql')) -PathType Leaf)) { Stop-Here ('The pgTAP suite ' + $s[0] + '.sql is missing in the #112 worktree.') } }
Ok ('contract ' + $ContractId + ' valid: 5 migrations (sha256 checked against the files), ' + $ForwardCount + ' forward checks, 5 rollback files, 8 pgTAP suites, source commit in #112')

# ---- the edge function --------------------------------------------------------------------------------------------------
$live0 = Get-LiveFunctions
if (-not $live0.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not live. Check by hand.') }
$FnVersionBefore = [string]$live0[$Fn].version
if ([bool]$live0[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt ON; it has run with it off (requireStaffAccess checks the JWT inside). Check by hand before this release changes it.') }
$FnDeployed = $false
if (-not $Done113) {
  if (Test-InSync $script:WtFn $Fn 'step0-pr') { $FnDeployed = $true; Ok ($Fn + ' is live (v' + $FnVersionBefore + '), already in sync with #113 ' + $Pr113Head.Substring(0, 8) + ' (an earlier run deployed it)') }
  elseif (Test-InSync $script:WtSol0 $Fn 'step0-sol') { Ok ($Fn + ' is live (v' + $FnVersionBefore + '), verify_jwt off, in sync with ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' (the version this release replaces and the rollback target)') }
  else { Stop-Here ($Fn + ' is live (v' + $FnVersionBefore + ') but matches neither ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' nor #113. Someone deployed it by hand; check first.') }
  $mb = Git-Line $SiteRepo @('merge-base', $Pr113Head, $SolBefore)
  $null = Git -Repo $SiteRepo -GitArgs @('diff', '--quiet', $mb, $SolBefore, '--', 'supabase/functions/_shared', ('supabase/functions/' + $Fn)) -Label ('_shared or ' + $Fn + ' changed on ' + $SolBranch + ' since #113 branched: update #113 first')
  Ok ($SolBranch + ' has not changed _shared or ' + $Fn + ' since #113 branched (' + $mb.Substring(0, 8) + ')')
} else {
  $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolBefore)
  if (Test-InSync $WtSol $Fn 'step0-sol') { $FnDeployed = $true; Ok ($Fn + ' is live (v' + $FnVersionBefore + '), in sync with ' + $SolBranch + ' ' + $SolBefore.Substring(0, 8) + ' (#113 merged and deployed earlier)') }
  else { Stop-Here ('#113 is merged but the live ' + $Fn + ' does not match ' + $SolBranch + ' ' + $SolBefore.Substring(0, 8) + '. Check by hand.') }
}
$have = Get-SecretNames
$missing = @($FnSecretsNeeded | Where-Object { -not $have.ContainsKey($_) })
$missingPush = @($FnSecretsPush | Where-Object { -not $have.ContainsKey($_) })
$have = $null
if ($missing.Count -gt 0) { Stop-Here ('Missing function secret (name): ' + ($missing -join ', ') + '. The Finance card cannot be posted without it. Nothing was changed.') }
if ($missingPush.Count -gt 0) { Warn ('Missing push secret (name): ' + ($missingPush -join ', ') + '. Without them no admin phone gets the pay request push; the Telegram line under the Finance card is sent instead.') }
else { Ok ('function secrets set (names only, values not read): ' + (($FnSecretsNeeded + $FnSecretsPush) -join ', ')) }

# ---- the database ---------------------------------------------------------------------------------------------------------
$db = Get-DbState
Info ('database: r5 ledger rows ' + $db['LEDGER'] + ' of 5 (' + $db['APPLIED'] + '), staff_names_v2 ' + $db['NAMESV2'] + ', staff_display_name_v1 ' + $db['DISPNAME'] + ', laundry rates ' + $db['RATES'])
$ledgerN = 0; [void][int]::TryParse([string]$db['LEDGER'], [ref]$ledgerN)
$Applied = $false
if ($ledgerN -eq 5) {
  if ($db['NAMESV2'] -ne 'true' -or $db['DISPNAME'] -ne 'true' -or $db['LAUNDRY'] -ne 'true') { Stop-Here 'The ledger has all five r5 rows but an r5 function is missing: rolled back by hand? Check by hand.' }
  $Applied = $true
  Ok 'the five migrations are already applied (step 1 skips the apply and re-runs the forward checks)'
} elseif ($ledgerN -eq 0) {
  if ($Done112) { Stop-Here '#112 is merged but no r5 migration is in the ledger: the order was not followed. Check by hand.' }
  if ($db['NAMESV2'] -eq 'true') { Stop-Here 'staff_names_v2 exists but the ledger has no r5 row. Check by hand.' }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
} else {
  Info 'Only some of the five migrations are in the ledger: an earlier apply stopped part way (each migration is its own transaction).'
  Info ('Applied: ' + $db['APPLIED'] + '. Read logs\apply.log of that run. To undo the applied part, run the rollback files of the applied migrations in reverse order:')
  foreach ($rb in $RollbackRels) { Info ('  ' + $rb) }
  Stop-Here 'Partial apply found. Nothing was changed by this run. Decide by hand: roll the applied part back, or fix the failing migration (a new reviewed head) and re-pin.'
}
Ok 'step 0 finished: nothing has been changed yet'

# ===========================================================================================================================
Say '1. Database: backup, restore proof, rehearsal on a copy, then APPLY (five migrations, forward checks, record commit, merge #112)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRb = @('Database:      first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''; then, in this order (5, 4, 3, 2, 1):')
foreach ($rb in $RollbackRels) { $dbRb += ('               & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + (To-BashPath (Join-Path $script:WtDb ($rb -replace '/', '\'))) + '"') }
$dbRb += '               DATA LOSS by design: laundry rates, hand-offs, review marks, leads and face crop paths. The laundry pay rollback refuses while a requested or paying request carries a laundry line.'
$setName = ''
$RehearsalText = ''
if (-not $Applied) {
  Info 'PRECHECKS.sql again (read-only):'
  Invoke-Prechecks 'step1'
  $null = Bash -Label 'encrypted backup (supabase-backup-over-alfred.sh)' -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p5\supabase-backup-over-alfred.sh')))
  $set = Get-ChildItem -LiteralPath $BackupRoot -Directory -Filter 'cascade-supabase-*' |
    Where-Object { (Test-Path -LiteralPath (Join-Path $_.FullName 'COMPLETE') -PathType Leaf) -and -not (Test-Path -LiteralPath (Join-Path $_.FullName 'INCOMPLETE')) } |
    Sort-Object Name -Descending | Select-Object -First 1
  if ($null -eq $set) { Stop-Here 'No COMPLETE backup set was found after the backup.' }
  if ($set.Name -notmatch '^cascade-supabase-(\d{8}T\d{6})Z$') { Stop-Here ('Unexpected backup set name ' + $set.Name + '.') }
  $setAge = ((Get-Date).ToUniversalTime() - [datetime]::ParseExact($Matches[1], 'yyyyMMddTHHmmss', $null)).TotalMinutes
  if ($setAge -gt 30) { Stop-Here ('The newest backup set ' + $set.Name + ' is ' + [int]$setAge + ' minutes old: the backup did not make a new one.') }
  $setPath = (Fwd $set.FullName)
  $setName = $set.Name
  Ok ('backup set ' + $set.Name)
  $null = Bash -Label 'restore proof (supabase-restore-check-on-alfred.sh)' -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p5\supabase-restore-check-on-alfred.sh')), $setPath)
  Ok 'restore proof passed'
  # The backup is pg_dump --no-acl and the copy is restored --no-owner, so it has no grants of its own. The suites assert production's
  # exact grants, so the copy gets them first: ACL-REPLAY.sql reads production's grants (read-only) and they run on the copy.
  $aclSql = "\pset format unaligned`n\pset tuples_only on`n\pset footer off`nbegin transaction read only;`n" + [IO.File]::ReadAllText($script:AclReplayPath) + "`nrollback;`n"
  $ar = Invoke-ProdSql 'acl-replay-gen' $aclSql
  $aclStmts = New-Object System.Collections.ArrayList
  $aclCounts = @{}; $aclEnd = -1
  foreach ($l in @($ar.Out)) {
    $t = [string]$l
    if ($t.StartsWith('ACLSQL|')) { [void]$aclStmts.Add($t.Substring(7)) }
    elseif ($t -match '^ACLN\|([a-z_]+)\|(\d+)$') { $aclCounts[$Matches[1]] = [int]$Matches[2] }
    elseif ($t -match '^ACLEND\|(\d+)$') { $aclEnd = [int]$Matches[1] }
  }
  if ($aclEnd -lt 0 -or $aclStmts.Count -ne $aclEnd) { Stop-Here ('The grants read from production are incomplete (' + $aclStmts.Count + ' statements, end mark ' + $aclEnd + '). Production was only read. See logs\acl-replay-gen.log.') }
  foreach ($k in @('roles', 'schema', 'routines', 'relations')) {
    if (-not $aclCounts.ContainsKey($k) -or $aclCounts[$k] -lt 1) { Stop-Here ('The grants read from production have no ' + $k + ' rows. Production was only read. See logs\acl-replay-gen.log.') }
  }
  $aclBad = 0
  foreach ($t in $aclStmts) {
    $fits = $false
    foreach ($re in $AclShapes) { if ($t -cmatch $re) { $fits = $true; break } }
    if (-not $fits -or $t -match '[^\x20-\x7E]') { $aclBad++; if ($aclBad -le 5) { Write-Host ('   | ' + $t) } }
  }
  if ($aclBad -gt 0) { Stop-Here ($aclBad.ToString() + ' statements from ACL-REPLAY.sql are not plain client-role grants (first ones above). Production was only read.') }
  $preFile = Join-Path $RunDir 'rehearsal-pre.sql'
  $preBase = [IO.File]::ReadAllText((Join-Path $script:WtDb ($PreSqlRel -replace '/', '\')))
  Write-Utf8 $preFile ($preBase.TrimEnd() + "`n`n-- Production's grants for schema public (ACL-REPLAY.sql, read-only, " + (Get-Date -Format 'yyyy-MM-dd HH:mm') + "). Grants only.`n" + ($aclStmts -join "`n") + "`n")
  Ok ('production grants for the copy: ' + $aclStmts.Count + ' statements, in rehearsal-pre.sql in the run folder')
  $env:CASCADE_REHEARSAL_PRE_SQL = (To-BashPath $preFile)
  $env:REHEARSAL_TAP_LINES = 'all'
  $suiteArgs = @()
  foreach ($s in $RehearsalSuites) { $suiteArgs += (To-BashPath (Join-Path $script:WtDb ('supabase\tests\database\' + $s[0] + '.sql'))) }
  $rh = Bash -Label 'rehearsal of the five migrations and eight pgTAP suites on the copy (migration-rehearsal-on-host.sh)' -BashArgs (@((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p6\migration-rehearsal-on-host.sh')), $setPath, (To-BashPath $contract)) + $suiteArgs) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'rehearsal.log')
  foreach ($l in @($rh.Out)) { Info ([string]$l) }
  if ($rh.Code -ne 0) { Stop-Here ('The rehearsal failed (exit ' + $rh.Code + '). Production was not touched. See logs\rehearsal.log.') }
  foreach ($s in $RehearsalSuites) {
    $tapLine = $s[0] + '.sql (' + $s[1] + '/' + $s[1] + ')'
    if (@($rh.Out | Where-Object { ([string]$_).Contains($tapLine) }).Count -ne 1) { Stop-Here ('The rehearsal did not report pgTAP ' + $tapLine + '.') }
  }
  if (@($rh.Out | Where-Object { ([string]$_) -match ('^forward verification: ' + $ForwardCount + ' passed, 0 failed') }).Count -ne 1) { Stop-Here ('The rehearsal did not report all ' + $ForwardCount + ' forward checks passed.') }
  $RehearsalText = 'forward ' + $ForwardCount + '/' + $ForwardCount + ' and pgTAP ' + (($RehearsalSuites | ForEach-Object { $_[0] + ' ' + $_[1] + '/' + $_[1] }) -join ', ') + ' on the copy'
  Ok ('rehearsal passed on ' + $set.Name + ': ' + $RehearsalText)

  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info 'APPLY changes the production database: the five migrations, each in ONE transaction with its ledger row, in this order:'
  foreach ($m in $Migrations) { Info ('  ' + $m[0]) }
  Info 'They add the staff names, house settings (app_settings: Telegram groups, address, area; seeded only when absent), Who is staying'
  Info '(lead guest, face crops in the private bucket guest-faces), cleaning and laundry Reports, and laundry pay (rate table, laundry'
  Info 'branch in the pay functions). Staff 3.8.6 calls none of the new functions, so the live app keeps working. Then the 14 forward checks.'
  Info ('Then it pushes the record commit (restore point and rehearsal evidence) to ' + $Pr112Branch + ' and merges #112 into main.')
  Info 'Merging #112 into main also runs the booking site Pages workflow (static.yml): it republishes the site, whose pages #112 does not change.'
  Confirm-Word 'APPLY' ('production: the Cascade database (five r5 migrations), then GitHub: record commit on ' + $Pr112Branch + ' and #112 merged into main')
  foreach ($l in $dbRb) { Add-Rollback $l }
  $ap = Bash -Label 'apply-release-on-host.sh (production apply)' -BashArgs @($applyScript, (To-BashPath $contract)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'apply.log')
  foreach ($l in @($ap.Out)) { Info ([string]$l) }
  $db2 = Get-DbState
  if ($db2['LEDGER'] -ne '0') { Add-Changed ('production database: r5 migrations applied, ledger rows ' + $db2['APPLIED']) }
  if ($ap.Code -ne 0) {
    if ($db2['LEDGER'] -eq '5') { Stop-Here ('The five migrations are applied but a forward check failed (exit ' + $ap.Code + '). See logs\apply.log; roll back with the database lines below if needed.') }
    if ($db2['LEDGER'] -ne '0') { Stop-Here ('Only ' + $db2['LEDGER'] + ' of the five migrations applied (' + $db2['APPLIED'] + '); the next one failed and rolled back (exit ' + $ap.Code + '). See logs\apply.log. Roll back the applied ones (the database lines below, from the last applied one down) or fix and re-pin.') }
    Stop-Here ('The apply failed (exit ' + $ap.Code + ') and the ledger has no r5 row: the transaction rolled back, the database is unchanged. See logs\apply.log.')
  }
  if ($db2['LEDGER'] -ne '5') { Stop-Here ('The apply reported success but the ledger has ' + $db2['LEDGER'] + ' of 5 r5 rows. Check by hand.') }
  Ok ('applied, all ' + $ForwardCount + ' forward checks ok')
  $Applied = $true
} else {
  foreach ($l in $dbRb) { Add-Rollback $l }
  $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
  Ok ('forward checks ok on production (' + $ForwardCount + ')')
}
$db3 = Get-DbState
if ($db3['NAMESV2'] -ne 'true' -or $db3['DISPNAME'] -ne 'true' -or $db3['LAUNDRY'] -ne 'true') { Stop-Here 'An r5 function is missing after the apply (staff_names_v2, staff_display_name_v1 or admin_add_role_pay_rate_v1).' }
Ok 'staff_names_v2, staff_display_name_v1 and admin_add_role_pay_rate_v1 exist'

# The record commit on #112 (made right after the apply, so a later stop cannot lose it), then the merge.
if ($Done112) {
  Ok '#112 already merged (its record commit went with it)'
} else {
  $p112 = Get-Pr $SiteSlug $Pr112
  $top112 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p112.headRefOid)
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  if ($top112.StartsWith($RecSubj)) {
    Ok ('the record commit is already on #112 (' + $p112.headRefOid.Substring(0, 8) + ')')
  } elseif ($st.Count -gt 0) {
    $cj = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
    if ([string]$cj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
    if ($RehearsalText -eq '') { $RehearsalText = 'rehearsal in an earlier run' }
    $evidence = $RehearsalText + '; production forward ' + $ForwardCount + '/' + $ForwardCount + '.'
    # A file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments.
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js ('const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence=(c.compatibility.evidence?c.compatibility.evidence+" ":"")+"Production release "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": ' + $evidence + '";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));')
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    $msg = Join-Path $RunDir 'record-commit-message.txt'
    Write-Utf8 $msg ($RecSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n")
    $null = Git -Repo $script:WtDb -GitArgs @('add', '--', $ContractRel)
    $null = Git -Repo $script:WtDb -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
    $head112 = Git-Line $script:WtDb @('rev-parse', 'HEAD')
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr112Branch))
    Add-Changed ('record commit ' + $head112.Substring(0, 8) + ' (restore point ' + $setName + ') pushed to ' + $Pr112Branch)
  } else {
    Warn ('The migrations were applied by an earlier run but the record commit is not on #112. Copy the stamped contract from that run''s worktree')
    Warn ('(the earlier run folder under ' + $WorkRoot + ', file wt\site-db\' + ($ContractRel -replace '/', '\') + '), commit it to ' + $Pr112Branch + ' with the subject "' + $RecSubj + '", then run again.')
    Stop-Here 'The record commit is missing on #112; #112 must not merge without it.'
  }
  $p112 = Get-Pr $SiteSlug $Pr112
  if ($p112.baseRefName -ne 'main') { Stop-Here ('#112 now targets ' + $p112.baseRefName + ', expected main. Nothing was merged.') }
  $null = Assert-Head $SiteRepo '#112' $p112.headRefOid $Pr112Head @($RecSubj)
  $top112 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p112.headRefOid)
  if (-not $top112.StartsWith($RecSubj)) {
    $null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $Pr112Branch + ':refs/remotes/' + $SiteRemote + '/' + $Pr112Branch))
    $top112 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p112.headRefOid)
  }
  if (-not $top112.StartsWith($RecSubj)) { Stop-Here ('#112 head ' + $p112.headRefOid.Substring(0, 8) + ' is not the record commit. #112 was not merged.') }
  $p112 = Merge-Pr $SiteSlug $Pr112 $p112.headRefOid
  Add-Changed ('#112 merged into main (merge commit ' + $p112.mergeCommit.oid.Substring(0, 8) + '); the booking site Pages workflow runs (no page changed)')
  $Done112 = $true
}
$Merge112 = [string]$p112.mergeCommit.oid
Add-Rollback ('Main:          revert the #112 merge on main (git revert -m 1 ' + $Merge112 + ') only after the database rollback, so the repo matches production.')

# ===========================================================================================================================
Say '2. DEPLOY notify-cleaner-payment from #113, then merge #113 into the sol branch'
# ===========================================================================================================================
$fnRollbackWt = $script:WtSol0
$fnRb = ('Function:      cd "' + $fnRollbackWt + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --no-verify-jwt --use-api   (the version before this release, ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ', was v' + $FnVersionBefore + ')')
if (-not $Done113) {
  if (-not $Applied) { Stop-Here 'The migrations are not applied; the order is APPLY first, then DEPLOY. (Unreachable: step 1 stops first.)' }
  if (-not $FnDeployed) {
    if ($HaveDeno) {
      Push-Location $script:WtFn
      try { $null = Invoke-Native -Label ('deno check of ' + $Fn + ' (check-predeploy.mjs)') -Exe 'node' -ArgList @('scripts/check-predeploy.mjs', $Fn) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
      finally { Pop-Location }
      Ok ('deno check passes for ' + $Fn + ' at ' + $Pr113Head.Substring(0, 8))
    } else { Ok ('deno check passed in #113 CI at ' + $Pr113Head.Substring(0, 8) + ' (checked green in step 0)') }
    Info ('Deploys ' + $Fn + ' (live v' + $FnVersionBefore + ') to ' + $ProjectRef + ' from #113 ' + $Pr113Head.Substring(0, 8) + ' with verify_jwt OFF, as it runs today')
    Info '(requireStaffAccess checks the caller''s session and role inside). New: the laundry may ask to be paid like the cleaner (the database'
    Info 'decides cleans or laundry runs), and after the Finance card every owner and admin phone gets a push: "<name> sent a payment request.'
    Info 'Open Cascade Staff to pay." (no amount). When no phone gets it, one Telegram line goes under the Finance card. Unchanged: the Finance'
    Info 'and OPS cards, the QR, the Telegram taps. Then it is drift-checked against #113, and #113 is merged into the sol branch.'
    Confirm-Word 'DEPLOY' ('production: the edge function ' + $Fn + ', then GitHub: merge #113 into ' + $SolBranch)
    Add-Rollback $fnRb
    Push-Location $script:WtFn
    try {
      $null = Invoke-Native -Label ('supabase functions deploy ' + $Fn) -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'deploy', $Fn, '--project-ref', $ProjectRef, '--no-verify-jwt', '--use-api')
    } finally { Pop-Location }
    Add-Changed ($Fn + ' deployed from #113 ' + $Pr113Head.Substring(0, 8) + ' (was v' + $FnVersionBefore + ' from sol ' + $SolBase.Substring(0, 8) + ')')
    if (-not (Test-InSync $script:WtFn $Fn 'post')) { Stop-Here ($Fn + ' is not in sync with #113 after its deploy (see logs\drift-post-' + $Fn + '.log).') }
    Ok ($Fn + ' live matches #113 byte for byte')
  } else {
    Add-Rollback $fnRb
    Info ($Fn + ' already matches #113 (an earlier run deployed it); only the merge of #113 is left.')
    Confirm-Word 'DEPLOY' ('GitHub: merge #113 into ' + $SolBranch)
  }
  $p113 = Get-Pr $SiteSlug $Pr113
  if ($p113.headRefOid -ne $Pr113Head) { Stop-Here ('#113 head moved to ' + $p113.headRefOid + ' (reviewed: ' + $Pr113Head + '). It was not merged; the function is already live from the reviewed head.') }
  if ($p113.baseRefName -ne $SolBranch) { Stop-Here ('#113 now targets ' + $p113.baseRefName + ', expected ' + $SolBranch + '. Nothing was merged.') }
  $p113 = Merge-Pr $SiteSlug $Pr113 $Pr113Head
  Add-Changed ('#113 merged into ' + $SolBranch + ' (merge commit ' + $p113.mergeCommit.oid.Substring(0, 8) + '); only the functions type-check workflow runs, nothing deploys')
  $Done113 = $true
} else {
  Add-Rollback $fnRb
  Ok '#113 already merged'
}
$Merge113 = [string]$p113.mergeCommit.oid
Add-Rollback ('Sol branch:    revert the #113 merge on ' + $SolBranch + ' (git revert -m 1 ' + $Merge113 + ') after the function is redeployed from the earlier version, so the drift check stays clean.')
$null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $SolBranch + ':refs/remotes/' + $SiteRemote + '/' + $SolBranch))
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $Merge113, $SolAfter) -Label ('the #113 merge is in ' + $SolBranch)
if (Test-Path -LiteralPath $WtSol) { $null = Git -Repo $WtSol -GitArgs @('checkout', '--detach', '--quiet', $SolAfter) }
else { $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter) }
if (-not (Test-InSync $WtSol $Fn 'sol-after')) { Stop-Here ($Fn + ' does not match the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + ' (see logs\drift-sol-after-' + $Fn + '.log). Check by hand.') }
Ok ($Fn + ' live matches the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))
$live1 = Get-LiveFunctions
if (-not $live1.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not listed after the deploy.') }
if ([bool]$live1[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt ON after the deploy. Redeploy it with --no-verify-jwt before anything else (the line above).') }
$FnVersionAfter = [string]$live1[$Fn].version
Ok ($Fn + ' live v' + $FnVersionAfter + ' (was v' + $FnVersionBefore + '), status ' + [string]$live1[$Fn].status + ', verify_jwt off')
# telegram-expense bundles the same staffpay.ts: reported only (not deployed by this release).
$SharedInSync = Test-InSync $WtSol $FnShared 'sol-after'
if ($SharedInSync) { Ok ($FnShared + ' matches the merged sol head') }
else { Warn ($FnShared + ' differs from the merged sol head (it bundles _shared/cascade-core/staffpay.ts that #113 changed). Not deployed by this release: until it is, a Finance card redrawn after a Telegram tap lists no "Laundry services" lines. Tell the deploy lane.') }

# ===========================================================================================================================
Say '3. GOLIVE: cascade-staff #47 into main (Staff 3.9.0 on GitHub Pages)'
# ===========================================================================================================================
if ($Done47) {
  Ok 'cascade-staff #47 already merged'
} else {
  Info ('Marks #47 ready and merges it (head ' + $Pr47Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellLive + ').')
  Info 'Every role: names come from the registered accounts; Who is staying with photos and Call; owner, admin and finance reach Reports in'
  Info 'two taps; the laundry gets Ask for pay (answers "no rate yet" until the owner sets a laundry rate in the app).'
  Info ('Render gate: ' + $RenderGateNote)
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (cascade-staff main)'
  $p47 = Get-Pr $StaffSlug $Pr47
  if ($p47.headRefOid -ne $Pr47Head) { Stop-Here ('#47 head moved to ' + $p47.headRefOid + ' (reviewed: ' + $Pr47Head + '). Nothing was merged.') }
  if ($p47.baseRefName -ne 'main') { Stop-Here ('#47 now targets ' + $p47.baseRefName + ', expected main. Nothing was merged.') }
  $p47 = Merge-Pr $StaffSlug $Pr47 $Pr47Head
  Add-Changed ('cascade-staff #47 merged into main (merge commit ' + $p47.mergeCommit.oid.Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
  $Done47 = $true
}
$Merge47 = [string]$p47.mergeCommit.oid
$AppBack = $AppLive; if ($AppBack -eq '') { $AppBack = '3.8.6' }
$rb1 = 'git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge47
$rb2 = 'cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge47 + '   (Staff ' + $AppBack + ' again)'
$rb3 = 'then set CACHE_NAME in sw.js and PC_SHELL in app.js to ' + $ShellRollback + ' (and the test pins that name the shell), npm test, commit, git push ' + $StaffRemote + ' HEAD:refs/heads/main'
Add-Rollback ('Staff app:     ' + $rb1); Add-Rollback ('               ' + $rb2); Add-Rollback ('               ' + $rb3)
$staffServed = Wait-Served $LiveAppUrl @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'"), ('app.js|' + $AppMarker)) ('Staff ' + $AppTo)
if ($staffServed) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo) } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for cascade-staff, then open ' + $LiveAppUrl + 'app.js.') }
$dbEnd = Get-DbState
$ratesN = 0; [void][int]::TryParse([string]$dbEnd['RATES'], [ref]$ratesN)

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Round 5 (Staff 3.9.0, r5_server_20270128, notify-cleaner-payment) - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: five migrations applied (ledger ' + $dbEnd['APPLIED'] + '), ' + $ForwardCount + ' forward checks ok' + $(if ($setName -ne '') { ', restore point ' + $setName } else { '' }))
[void]$sum.Add('Edge function ' + $Fn + ': v' + $FnVersionBefore + ' to v' + $FnVersionAfter + ', verify_jwt off, in sync with sol ' + $SolAfter.Substring(0, 8) + ' (before ' + $SolBase.Substring(0, 8) + ')')
[void]$sum.Add($FnShared + ' against the merged sol head: ' + $(if ($SharedInSync) { 'in sync' } else { 'DIFFERS (not deployed here; Finance card redraws after a tap omit laundry lines until it is redeployed)' }))
[void]$sum.Add('Staff app: ' + $AppTo + ' / ' + $ShellTo + ' served: ' + [string]$staffServed)
[void]$sum.Add('Merges: #112 ' + $Merge112 + ', #113 ' + $Merge113 + ', cascade-staff #47 ' + $Merge47)
[void]$sum.Add('Render gate: ' + $RenderGateNote)
[void]$sum.Add('Laundry rate rows: ' + $(if ($ratesN -gt 0) { [string]$ratesN } else { 'none yet: every laundry Ask for pay answers no_rate until the owner adds a laundry rate in the app (Pay rates)' }))
[void]$sum.Add('')
[void]$sum.Add('Check by hand now (Lloyd, on the phone; reload once, close and reopen the app if the old version stays):')
[void]$sum.Add('  Every role (owner, admin, cleaner, laundry): footer reads v' + $AppTo + '; every name shown is a registered account name, never a typed one.')
[void]$sum.Add('  Owner and admin: Who is staying shows the guests with photos and a Call button; a report opens in 2 taps (the Reports row on')
[void]$sum.Add('    Today, then a report; also in More) with Mark reviewed; when the laundry or the cleaner asks to be paid, EVERY owner and admin phone gets')
[void]$sum.Add('    the push "<name> sent a payment request. Open Cascade Staff to pay."')
[void]$sum.Add('  Cleaner: Today pay card (earned line, Ask for, pay page link); Who is staying with photos and Call for the current and next guest.')
[void]$sum.Add('  Laundry: Ask for pay is there; it answers "no rate" until the owner sets a laundry rate in the app.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; to undo everything: Staff app, then function, then database):')
foreach ($l in $script:Rollback) { [void]$sum.Add('  ' + $l) }
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
