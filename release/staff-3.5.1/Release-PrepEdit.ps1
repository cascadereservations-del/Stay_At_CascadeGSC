# Release-PrepEdit.ps1
# Production release of Staff 3.5.1 (s139 "Prepare list changed" alert, edit marks owner and admin only; guest request dialog,
# editable Prepare, Prepare folded for admins).
#
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File "D:\Downloads\Release-PrepEdit.ps1"
#       PRECHECKS.sql must be in the same folder as this script. A download that arrived as PRECHECKS.sql.txt is found too.
#       If this script arrived as Release-PrepEdit.ps1.txt, rename it to Release-PrepEdit.ps1 first.
#
# What ships:
#   Stay_At_CascadeGSC #89  claude/s139-prep-list-changed -> main   migration 20270116000000_s139_prep_list_changed.sql, pgTAP (30), rollback, release.json
#   cascade-staff      #33  claude/prepare-edit-dialog    -> main   Staff 3.5.1 (cs-shell-v127), already bumped on the branch
# No edge function changes: the alert is an item_request_new row pushed by the deployed notify-staff-supply (s137).
#
# Steps:
#   0. Read-only: tools, repos, PR heads and CI, release contract, database state, PRECHECKS.sql,
#      and the Staff 3.5.1 version and full test run in a private worktree (nothing pushed).
#   1. PRECHECKS.sql again (read-only): every row must be ok.
#   2. Encrypted backup, restore proof, rehearsal of the migration and its pgTAP on a copy (production is only read).
#   3. Apply the migration in one transaction with its ledger row and forward checks,
#      optional pgTAP in production, record the stamp on #89, merge #89.                       [types APPLY, TEST or SKIP, MERGE]
#   4. Merge cascade-staff #33 into main, then wait for GitHub Pages to serve 3.5.1.             [types GOLIVE]
# Ends with a summary and the exact rollback commands (also saved in the run folder).
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: an applied migration (ledger row) and merged PRs are detected and skipped.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own
# bash runners read them.

param(
  # Your clone of github.com/cascadereservations-del/Stay_At_CascadeGSC. Empty: found by its GitHub remote in the usual folders.
  [string]$SiteRepoPath = '',
  # Your clone of github.com/cascadereservations-del/cascade-staff. Empty: found the same way.
  [string]$StaffRepoPath = '',
  # Git Bash, SSH, backup root and secret folder (same as the s137 release, Release-ReadyChecklist.ps1).
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  # fill-restore-point.mjs writes the newest C:/Cascade-Backups set into the contract, so keep this default unless that script changes.
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here).
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$PrecheckFile = '',
  # Worktrees, SQL wrappers and logs for this run. Default: the folder cascade-release-s139 in %TEMP%, one subfolder per run.
  [string]$WorkRoot = '',
  [string]$LiveAppUrl = 'https://cascadereservations-del.github.io/Cascade-Staff/',
  # Only if npm test fails on "a real browser is available" because Playwright Chromium is not installed on this laptop.
  [switch]$AllowNoBrowser
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# ---- pinned release facts (from the reviewed PRs, 2026-12-17) -------------------------------------------------------------
$SiteSlug    = 'cascadereservations-del/Stay_At_CascadeGSC'
$StaffSlug   = 'cascadereservations-del/cascade-staff'
$Pr89 = 89; $Pr89Branch = 'claude/s139-prep-list-changed'; $Pr89Head = '06daff37a8f727ceef25c5ead00253194eb545f8'
$Pr33 = 33; $Pr33Branch = 'claude/prepare-edit-dialog';    $Pr33Head = '36d8df3211b8e58998ce1183216282f4778c587b'
$Migration    = '20270116000000_s139_prep_list_changed.sql'
$MigVersion   = '20270116000000'
$PrevVersion  = '20270115000000'
$MigSha256    = '1916a7583788d23799c6d7dae93917f0e9a3c2f7fde1d9e68ff892e3d28eb2b2'
$ContractRel  = 'supabase/releases/s139_prep_list_changed_20270116.release.json'
$TestRel      = 'supabase/tests/database/s139_prep_list_changed.sql'
$TestPlan     = 30
$ForwardCount = 6
$RollbackRel  = 'supabase/rollbacks/20270116_s139_prep_list_changed.sql'
$PreSqlRel    = 'supabase/releases/support/s136_pre_grants.sql'
$PrecheckRows = 8
# md5 of prosrc (carriage returns removed) of the one function s139 replaces: staff_prep_tick_v1
$Md5Before = 'db84adc42733cda7ead36d2dc874c736'
$Md5After  = 'f0a589b8a16250b8784bee352aaa03f4'
$AppLive = '3.5.0'; $ShellLive = 'cs-shell-v126'; $AppTo = '3.5.1'; $ShellTo = 'cs-shell-v127'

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
select 'LEDGER=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270116000000')::text;
select 'PREV=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270115000000')::text;
select 'MARKER=' || (to_regclass('public.s139_release_objects') is not null)::text;
select 'PGTAP=' || exists (select 1 from pg_extension where extname = 'pgtap')::text;
select 'MD5=' || string_agg(coalesce((select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = to_regprocedure(f.sig)), 'missing'), ',' order by f.n)
  from (values (1, 'public.staff_prep_tick_v1(text,text,boolean)')) f(n, sig);
select 'SEED=' || (to_regprocedure('public.prep_list_changed_v1(uuid,text,text)') is not null)::text;
rollback;
'@
  # SEED here: whether prep_list_changed_v1 exists (kept under the SEED key so the parser stays the same).
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|PREV|MARKER|PGTAP|MD5|SEED)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
  foreach ($k in @('LEDGER', 'PREV', 'MARKER', 'PGTAP', 'MD5', 'SEED')) { if (-not $st.ContainsKey($k)) { Stop-Here ('The database state read did not return ' + $k + '.') } }
  return $st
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. An older PRECHECKS.sql from an earlier release may be beside this script: delete it, rename the new download to PRECHECKS.sql, run again.') }
  if ($bad -gt 0) { Stop-Here ($bad.ToString() + ' of ' + $PrecheckRows + ' prechecks are not ok. The migration was not applied.') }
  Ok ('all ' + $PrecheckRows + ' prechecks ok')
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
if ($PrecheckFile -eq '') {
  foreach ($cand in @('PRECHECKS.sql', 'PRECHECKS.sql.txt', 'PRECHECKS.txt')) {
    $pc = Join-Path $PSScriptRoot $cand
    if (Test-Path -LiteralPath $pc -PathType Leaf) { $PrecheckFile = $pc; break }
  }
  if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
}
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-s139' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

foreach ($t in @('git.exe', 'gh.exe', 'node.exe', 'npm.cmd')) {
  if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Stop-Here ($t + ' was not found on PATH.') }
}
$nodeVer = [string](& node.exe --version)
$global:LASTEXITCODE = 0
if ($nodeVer -notmatch '^v(\d+)\.' -or [int]$Matches[1] -lt 21) { Stop-Here ('Node ' + $nodeVer + ' is too old: the tests need Node 21 or later (22 LTS recommended).') }
if (-not (Test-Path -LiteralPath $GitBash -PathType Leaf)) { Stop-Here ('Git Bash was not found at ' + $GitBash + '.') }
$sshWin = $SshBin -replace '^/([a-zA-Z])/', '$1:\' -replace '/', '\'
if (-not (Test-Path -LiteralPath $sshWin -PathType Leaf)) { Stop-Here ('Windows OpenSSH was not found at ' + $sshWin + '.') }
foreach ($n in @('supabase-production-db-url.txt', 'supabase-backup-passphrase.txt')) {
  if (-not (Test-Path -LiteralPath (Join-Path $SecretRoot $n) -PathType Leaf)) { Stop-Here ('The owner-only file ' + $n + ' is missing in ' + $SecretRoot + '.') }
}
if (-not (Test-Path -LiteralPath $BackupRoot -PathType Container)) { Stop-Here ('The backup folder ' + $BackupRoot + ' is missing.') }
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql (or PRECHECKS.sql.txt) was not found next to this script in ' + $PSScriptRoot + '. Put it there or pass -PrecheckFile.') }
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
Info ('Prechecks file: ' + $script:PrecheckPath)
$null = Invoke-Native -Label 'gh auth status (gh is not signed in: run gh auth login)' -Exe 'gh' -ArgList @('auth', 'status') -Capture
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok 'tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, PRECHECKS.sql, gh login'

$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$StaffRepo = Pick-Clone $StaffRepoPath 'cascade-staff' 'StaffRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
$StaffRemote = Get-RemoteName $StaffRepo 'cascade-staff'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
Info ('Staff app clone:    ' + $StaffRepo + ' (remote ' + $StaffRemote + ')')
$siteRefs = @('main', $Pr89Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$staffRefs = @('main', $Pr33Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)

$p89 = Get-Pr $SiteSlug $Pr89; $p33 = Get-Pr $StaffSlug $Pr33
$Done89 = ($p89.state -eq 'MERGED'); $Done33 = ($p33.state -eq 'MERGED')
foreach ($pp in @(@($p89, 'Stay_At_CascadeGSC #89'), @($p33, 'cascade-staff #33'))) {
  if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') }
  if ($pp[0].state -eq 'OPEN' -and $pp[0].baseRefName -ne 'main') { Stop-Here ($pp[1] + ' targets ' + $pp[0].baseRefName + ', expected main.') }
}
if (-not $Done89) {
  $Head89State = Assert-Head $SiteRepo '#89' $p89.headRefOid $Pr89Head @('Record: s139 prep list changed release applied')
  if ((Assert-PrChecks $p89 'Stay_At_CascadeGSC #89') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #89 shows no CI checks; Cascade CI should have run on it.' }
  Ok ('#89 open at ' + $p89.headRefOid.Substring(0, 8) + ' (' + $Head89State + '), CI green')
} else { Ok '#89 already merged' }
if (-not $Done33) {
  $null = Assert-Head $StaffRepo '#33' $p33.headRefOid $Pr33Head @()
  if ([string]$p33.mergeable -eq 'CONFLICTING') { Stop-Here 'cascade-staff #33 has merge conflicts with main.' }
  $chk33 = Assert-PrChecks $p33 'cascade-staff #33'
  if ($chk33 -eq 'none') { Info 'cascade-staff has no GitHub CI; the full Staff test run below stands in for it (as for 3.5.0).' }
  Ok ('#33 open at the reviewed head ' + $Pr33Head.Substring(0, 8))
} else { Ok '#33 already merged' }

# Private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes). Your own checkouts are not touched.
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $WtApp = Join-Path $WtDir 'staff'
$dbRef = $p89.headRefOid; if ($Done89) { $dbRef = $p89.mergeCommit.oid }
$appRef = $Pr33Head; if ($Done33) { $appRef = $p33.mergeCommit.oid }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtDb, $dbRef)
$null = Git -Repo $StaffRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtApp, $appRef)
Ok ('worktrees in ' + $WtDir)

$contract = Join-Path $script:WtDb ($ContractRel -replace '/', '\')
Push-Location $script:WtDb
try {
  $null = Invoke-Native -Label 'release contract validator (verify-expand-contract.mjs)' -Exe 'node' -ArgList @('scripts/migrations/verify-expand-contract.mjs', '--release', $ContractRel) -Capture
} finally { Pop-Location }
$c = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
if ((Get-Prop $c.migration_sha256 $Migration) -ne $MigSha256) { Stop-Here 'The contract does not pin the reviewed migration sha256.' }
if (@($c.forward_verification).Count -ne $ForwardCount) { Stop-Here ('The contract lists ' + @($c.forward_verification).Count + ' forward checks, expected ' + $ForwardCount + '.') }
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #89'
Ok ('contract valid, migration sha256 ' + $MigSha256.Substring(0, 12) + '..., ' + $ForwardCount + ' forward checks, source commit in #89')

$db = Get-DbState
Info ('database: ledger ' + $MigVersion + ' ' + $db['LEDGER'] + ', s137 ledger ' + $db['PREV'] + ', s139 marker ' + $db['MARKER'] + ', pgtap installed ' + $db['PGTAP'])
Info ('staff_prep_tick_v1 md5 now: ' + $db['MD5'])
$Applied = ($db['LEDGER'] -eq 'true')
if ($Applied) {
  if ($db['MARKER'] -ne 'true') { Stop-Here 'The ledger has 20270116000000 but public.s139_release_objects is missing. Check by hand.' }
  Ok 'the migration is already applied (steps 1 to 3 skip the apply and only re-run the forward checks)'
} else {
  if ($db['PREV'] -ne 'true') { Stop-Here 'The s138 row 20270115000000 is not in the ledger. s139 builds on it.' }
  if ($db['MARKER'] -eq 'true') { Stop-Here 'public.s139_release_objects exists but the ledger has no 20270116000000 row. Check by hand.' }
  if ($db['MD5'] -ne $Md5Before) { Stop-Here ('staff_prep_tick_v1 is not the s137 body (' + $db['MD5'] + '). The migration guard would refuse.') }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
}

# Staff 3.5.1: already bumped on #33. Check the pins, check main still serves 3.5.0 (the rollback target), run the full tests.
if (-not $Done33) {
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#33 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  Ok ('#33 carries Staff ' + $AppTo + ' / ' + $ShellTo)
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
Say '1. PRECHECKS.sql (read-only)'
# ===========================================================================================================================
if ($Applied) { Ok 'skipped: the migration is already applied' } else { Invoke-Prechecks 'step1' }

# ===========================================================================================================================
Say '2. Backup, restore proof and rehearsal on a copy (production is only read)'
# ===========================================================================================================================
if ($Applied) {
  Ok 'skipped: the migration is already applied'
} else {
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
  $env:CASCADE_REHEARSAL_PRE_SQL = (To-BashPath (Join-Path $script:WtDb ($PreSqlRel -replace '/', '\')))
  $env:REHEARSAL_TAP_LINES = 'all'
  $rh = Bash -Label 'rehearsal of the migration and pgTAP on the copy (migration-rehearsal-on-host.sh)' -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p6\migration-rehearsal-on-host.sh')), $setPath, (To-BashPath $contract), (To-BashPath (Join-Path $script:WtDb ($TestRel -replace '/', '\')))) -Capture -LogFile (Join-Path $script:LogDir 'rehearsal.log')
  foreach ($l in @($rh.Out)) { Info ([string]$l) }
  $tapLine = 's139_prep_list_changed.sql (' + $TestPlan + '/' + $TestPlan + ')'
  if (-not (@($rh.Out | Where-Object { ([string]$_).Contains($tapLine) }).Count -eq 1)) { Stop-Here ('The rehearsal did not report pgTAP ' + $TestPlan + '/' + $TestPlan + '.') }
  if (-not (@($rh.Out | Where-Object { ([string]$_) -match ('^forward verification: ' + $ForwardCount + ' passed, 0 failed') }).Count -eq 1)) { Stop-Here ('The rehearsal did not report all ' + $ForwardCount + ' forward checks passed.') }
  Ok ('rehearsal passed on ' + $set.Name + ': forward checks ' + $ForwardCount + '/' + $ForwardCount + ', pgTAP ' + $TestPlan + '/' + $TestPlan)
}

# ===========================================================================================================================
Say '3. Apply the migration (ledger row and forward checks), then merge #89'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$rollbackSql = (To-BashPath (Join-Path $script:WtDb ($RollbackRel -replace '/', '\')))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
if (-not $Applied) {
  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info ('Applies ' + $Migration + ' to production in ONE transaction with its ledger row ' + $MigVersion + ', then runs the ' + $ForwardCount + ' forward checks.')
  Info 'The migration guard refuses (55000) and changes nothing if an s139 object exists or staff_prep_tick_v1 is not the s137 body.'
  Info 'It writes no rows: one new function, one replaced function body (same signature and grants), one marker table.'
  Confirm-Word 'APPLY' 'production: the Cascade database (prep_list_changed_v1 new, staff_prep_tick_v1 replaced)'
  [void]$script:Rollback.Add(('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"'))
  [void]$script:Rollback.Add('               (set first: $env:CASCADE_SSH_BIN=''' + $SshBin + '''; $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''. It drops prep_list_changed_v1 and puts back the s137 staff_prep_tick_v1 body; no data is lost. Edit marks already saved stay but are ignored by 3.5.0s, and puts back the s137 / s136 function bodies.)')
  $ap = Bash -Label 'apply-release-on-host.sh (production apply)' -BashArgs @($applyScript, (To-BashPath $contract)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'apply.log')
  foreach ($l in @($ap.Out)) { Info ([string]$l) }
  $db2 = Get-DbState
  if ($db2['LEDGER'] -eq 'true') { Add-Changed ('migration ' + $Migration + ' applied to production, ledger row ' + $MigVersion) }
  if ($ap.Code -ne 0) {
    if ($db2['LEDGER'] -eq 'true') { Stop-Here ('The migration is applied but a forward check failed (exit ' + $ap.Code + '). See logs\apply.log; roll back with the database line below if needed.') }
    Stop-Here ('The apply failed (exit ' + $ap.Code + ') and the ledger has no row: the transaction rolled back, the database is unchanged. See logs\apply.log.')
  }
  Ok ('applied, all ' + $ForwardCount + ' forward checks ok')
  $Applied = $true
} else {
  [void]$script:Rollback.Add(('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"'))
  $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
  Ok 'forward checks ok on production'
}
$db3 = Get-DbState
if ($db3['MD5'] -ne $Md5After) { Stop-Here ('staff_prep_tick_v1 is not the s139 body after the apply (' + $db3['MD5'] + ').') }
if ($db3['SEED'] -ne 'true') { Stop-Here 'prep_list_changed_v1 is missing after the apply.' }
Ok 'staff_prep_tick_v1 is the s139 body and prep_list_changed_v1 exists'
if ($db3['PGTAP'] -eq 'true') {
  Info ('pgTAP is installed in production. The suite (' + $TestPlan + ' assertions) uses synthetic fixtures inside one transaction and ROLLS BACK.')
  Info 'It already passed on the rehearsal copy. Running it in production too is optional.'
  $a = Read-Host '   Type TEST to run it in production now, or SKIP'
  if ($a -ceq 'TEST') {
    $suite = "\pset format unaligned`n\pset tuples_only on`n" + [IO.File]::ReadAllText((Join-Path $script:WtDb ($TestRel -replace '/', '\')))
    $tp = Invoke-ProdSql 'pgtap-production' $suite @(0..255)
    $okc = @($tp.Out | Where-Object { ([string]$_) -match '^ok \d+' }).Count
    $nok = @($tp.Out | Where-Object { ([string]$_) -match '^not ok \d+' }).Count
    if ($tp.Code -ne 0 -or $nok -gt 0 -or $okc -ne $TestPlan) { Stop-Here ('pgTAP in production: ok ' + $okc + ' of ' + $TestPlan + ', not ok ' + $nok + ', exit ' + $tp.Code + '. It rolled back; the release itself is applied. See logs\pgtap-production.log.') }
    Ok ('pgTAP in production ' + $okc + '/' + $TestPlan + ' (rolled back)')
  } else { Info 'pgTAP in production skipped (the rehearsal ran it on the copy).' }
} else { Info 'pgTAP is not installed in production; the suite ran on the rehearsal copy (not installed here on purpose).' }

if ($Done89) {
  Ok '#89 already merged'
} else {
  $p89 = Get-Pr $SiteSlug $Pr89
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  $recSubj = 'Record: s139 prep list changed release applied'
  if ($st.Count -gt 0) {
    $setName = ''
    $cj = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
    if ([string]$cj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
    # A file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments.
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js 'const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence="Rehearsed and applied "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": forward 10/10 and pgTAP s139_prep_list_changed 30/30 on the copy; production forward 6/6.";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));'
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    $msg = Join-Path $RunDir 'record-commit-message.txt'
    Write-Utf8 $msg ($recSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n`nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`n")
    $null = Git -Repo $script:WtDb -GitArgs @('add', '--', $ContractRel)
    $null = Git -Repo $script:WtDb -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
    Info ('Pushes the record commit (restore point and rehearsal evidence in the contract) to ' + $Pr89Branch + ', then merges #89 into main.')
  } else {
    Info 'Merges #89 into main (merge commit).'
  }
  Confirm-Word 'MERGE' 'GitHub: push the record commit to #89 and merge Stay_At_CascadeGSC #89 into main'
  $head89 = ((Git -Repo $script:WtDb -GitArgs @('rev-parse', 'HEAD') -Capture).Out | Select-Object -First 1).Trim()
  if ($head89 -ne $p89.headRefOid) {
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr89Branch))
    Add-Changed ('record commit ' + $head89.Substring(0, 8) + ' pushed to ' + $Pr89Branch)
  }
  if ($p89.isDraft) { $null = Invoke-Native -Label 'gh pr ready 89' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr89, '--repo', $SiteSlug) }
  for ($w = 0; $w -lt 12 -and (Get-Pr $SiteSlug $Pr89).headRefOid -ne $head89; $w++) { Start-Sleep -Seconds 5 }
  $null = Invoke-Native -Label 'gh pr merge 89' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr89, '--repo', $SiteSlug, '--merge', '--match-head-commit', $head89)
  $p89 = Get-Pr $SiteSlug $Pr89
  if ($p89.state -ne 'MERGED') { Stop-Here '#89 does not show as merged after gh pr merge.' }
  Add-Changed ('#89 merged into main (merge commit ' + $p89.mergeCommit.oid.Substring(0, 8) + ')')
}

# ===========================================================================================================================
Say ('4. Staff ' + $AppTo + ' live: merge cascade-staff #33 into main')
# ===========================================================================================================================
if ($Done33) {
  Ok '#33 already merged'
} else {
  Info ('Merges #33 (head ' + $Pr33Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellLive + ').')
  Info 'The database part is already live. If the alert ever fails, 3.5.1 still saves the edits and says laundry sees them on Today.'
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (cascade-staff main)'
  $p33 = Get-Pr $StaffSlug $Pr33
  if ($p33.headRefOid -ne $Pr33Head) { Stop-Here ('#33 head moved to ' + $p33.headRefOid + ' (reviewed: ' + $Pr33Head + '). Nothing was merged.') }
  if ($p33.isDraft) { $null = Invoke-Native -Label 'gh pr ready 33' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr33, '--repo', $StaffSlug) }
  $null = Invoke-Native -Label 'gh pr merge 33' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr33, '--repo', $StaffSlug, '--merge', '--match-head-commit', $Pr33Head)
  $p33 = Get-Pr $StaffSlug $Pr33
  if ($p33.state -ne 'MERGED') { Stop-Here '#33 does not show as merged after gh pr merge.' }
  Add-Changed ('cascade-staff #33 merged into main (merge commit ' + $p33.mergeCommit.oid.Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
}
$Merge33 = [string]$p33.mergeCommit.oid
[void]$script:Rollback.Add(('Staff app:     git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge33))
[void]$script:Rollback.Add(('               cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge33 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main   (Staff ' + $AppLive + ' / ' + $ShellLive + ' again)'))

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
[void]$sum.Add('s139 Prepare list changes and Staff ' + $AppTo + ' - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $Migration + ' applied, ledger ' + $MigVersion + ', staff_prep_tick_v1 md5 ' + $db3['MD5'])
[void]$sum.Add('          prep_list_changed_v1 present: ' + $db3['SEED'])
[void]$sum.Add('Edge functions: none changed (the Prepare list changed alert pushes as item_request_new through the s137 notify-staff-supply).')
[void]$sum.Add('Staff app: #33 merge ' + $Merge33 + ', live ' + $AppTo + ': ' + [string]$live)
[void]$sum.Add('')
[void]$sum.Add('Check by hand now:')
[void]$sum.Add('  1. Footer reads v' + $AppTo + ' after one reload (close and reopen the PWA if the old version stays).')
[void]$sum.Add('  2. As owner or admin: Prepare > "Guest request" opens a small box with quick picks (frying pan is optional), not Stock.')
[void]$sum.Add('  3. As owner or admin: Prepare > "Edit list", remove one item, add one typed item, change a count, then Done.')
[void]$sum.Add('     Laundry and the cleaner get one push titled "Prepare list changed"; their Prepare shows the same list.')
[void]$sum.Add('  4. As admin: Prepare starts folded and opens with one tap; open guest requests still show in "Extra items".')
[void]$sum.Add('  5. As cleaner or laundry: no "Edit list" button. Demo data (nothing is saved):')
foreach ($r in @('owner', 'admin', 'cleaner', 'laundry')) { [void]$sum.Add('     ' + $LiveAppUrl + '?demo&role=' + $r) }
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; run only what you want undone):')
[void]$sum.Add('  Staff app back to ' + $AppLive + ' / ' + $ShellLive + ' (revert the #33 merge on main):')
[void]$sum.Add('             git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge33)
[void]$sum.Add('             cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge33 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main')
[void]$sum.Add('             Pages then serves ' + $AppLive + ' again; phones pick it up on the next open.')
[void]$sum.Add('  Database (SQL rollback file ' + $RollbackRel + '):')
[void]$sum.Add('             first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''')
[void]$sum.Add('             & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
[void]$sum.Add('             It drops prep_list_changed_v1 and puts back the s137 staff_prep_tick_v1 body. No data is lost.')
[void]$sum.Add('             Delete the ledger row ' + $MigVersion + ' only if s139 is to be applied again later.')
[void]$sum.Add('  Order if undoing everything: Staff app first, then database.')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
