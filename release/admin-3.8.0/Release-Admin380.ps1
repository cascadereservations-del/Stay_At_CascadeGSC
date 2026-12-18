# Release-Admin380.ps1
# Production release of the Staff 3.8.0 admin revamp (s140_admin_marks_age_20270120): the Guest in / Check-out marks per stay, a companion's
# age group, and Staff 3.8.0 (cs-shell-v131), which carries Staff 3.6.0 (door) and 3.7.0 (simpler screens) with it. Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/admin-3.8.0):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\admin-3.8.0\Release-Admin380.ps1"
#   where "..." is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql and ACL-REPLAY.sql are in the same folder as this script. The Stay_At_CascadeGSC clone is found from this script's own checkout.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\cascade-staff"  -AllowNoBrowser
#
# Run it AFTER the signature release (release/cleaning-alert-sig) and the door release (release/entry-unlock) have finished.
#
# What ships (heads pinned below):
#   Stay_At_CascadeGSC #97  claude/admin-3.8.0-marks -> main   migration 20270120000000_s140_admin_marks_age.sql, pgTAP (64),
#                                                                rollback, release contract. No edge function.
#   cascade-staff      #38  claude/staff-3.8.0-admin -> main   Staff 3.8.0 (cs-shell-v131): admin Today and More; it already holds
#                                                                Staff 3.6.0 (#36) and 3.7.0 (#37). Its base must be main.
#
# Steps (stops at the first failure):
#   0. Read-only: tools, repos, PR heads, bases and CI, release contract, Supabase CLI login, database state, PRECHECKS.sql, Staff 3.8.0 pins,
#      Staff main at 3.6.0 or 3.7.0, and the full Staff test run in a private worktree.
#   1. PRECHECKS.sql again (read-only): every row must be ok.
#   2. Encrypted backup, restore proof, rehearsal of the migration and the pgTAP suites on a copy (production is only read).
#      The copy gets production's real grants first (ACL-REPLAY.sql, read-only), because the backup is taken without grants.
#   3. Apply the migration in one transaction with its ledger row and 7 forward checks, push the record commit to #97
#      (not merged here).                                                                                        [types APPLY]
#      Then the pgTAP suite in production inside a rolled-back transaction, only if pgTAP is installed.         [types TEST or SKIP]
#   4. Merge #97 into main.                                                                                      [types MERGE]
#   5. Go live: merge cascade-staff #38 (Staff 3.8.0, wait for Pages).                                          [types GOLIVE]
#   6. Full drift check of every live function (reported, not fixed; this release changes no function).
# Ends with a summary and the exact rollback commands (also saved in the run folder). Rollback order: Staff app, then database.
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: an applied migration (ledger row), a pushed record commit and merged PRs are detected and skipped.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own
# bash runners read them; the Supabase CLI uses the stored login.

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
  # Pinned: Supabase CLI 3.7.0 (Dec 17) asks a deploy confirmation; 3.6.0 with SUPABASE_YES=true runs unattended (stay-times run, Dec 18).
  # This release deploys nothing; the CLI is used for the login check and the drift check (read-only).
  [string]$SupabaseCli = 'supabase@3.6.0',
  [switch]$AllowNoBrowser
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$env:SUPABASE_YES = 'true'

# ---- pinned release facts (2026-12-18) ------------------------------------------------------------------------------------
$SiteSlug    = 'cascadereservations-del/Stay_At_CascadeGSC'
$StaffSlug   = 'cascadereservations-del/cascade-staff'
$SolBranch   = 'codex/cascade-waves-0-1-sol'
$Pr97 = 97; $Pr97Branch = 'claude/admin-3.8.0-marks'; $Pr97Head = '9bbff9a17dbec22ad142e7638af816f2c0fbf99d'
$Pr38 = 38; $Pr38Branch = 'claude/staff-3.8.0-admin'; $Pr38Head = '4cb7172500d01c5606ff4a372ebac0bc88165708'
$Migration    = '20270120000000_s140_admin_marks_age.sql'
$MigVersion   = '20270120000000'
$SigVersion   = '20270118000000'
$DoorVersion  = '20270119000000'
$MigSha256    = 'ace856821ffc8afb343d296c86069bd9cc0aee0369502b76e507df11c66c9ad2'
$ContractRel  = 'supabase/releases/s140_admin_marks_age_20270120.release.json'
$TestRel      = 'supabase/tests/database/s140_admin_marks_age.sql'
$TestPlan     = 64
# The contract's rehearsal suites: s140 itself, the two earlier suites that read staff_stay_marks and the two that read staff_guest_companions_v1.
$RehearsalSuites = @(@('s140_admin_marks_age', 64), @('s137_ready_checklist', 121), @('s139_prep_list_changed', 30), @('s129_staying_companions', 26), @('s79_staff_home_companions', 20))
$ForwardCount = 7
$ContractPrechecks = 7
$RollbackRel  = 'supabase/rollbacks/20270120_s140_admin_marks_age.sql'
$PreSqlRel    = 'supabase/releases/support/s136_pre_grants.sql'
$AclRoles = 'public|anon|authenticated|service_role'
$AclShapes = @(
  ('^do \$acl\$ declare r text; begin foreach r in array array\[''anon'', ''authenticated'', ''service_role''\] loop if not exists \(select 1 from pg_roles where rolname = r\) then execute format\(''create role %I nologin noinherit'', r\); end if; end loop; end \$acl\$;$'),
  ('^revoke all on (schema public|all (routines|tables|sequences) in schema public) from public, anon, authenticated, service_role;$'),
  ('^grant [^;]+ to (' + $AclRoles + ')( with grant option)?;$'),
  ('^do \$g\$ begin grant [^;]+ to (' + $AclRoles + ')( with grant option)?; exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name then raise warning ''acl replay skipped \(not on the copy\): %'', sqlerrm; end \$g\$;$'),
  ('^alter default privileges( in schema public)? grant [A-Z, ]+ on (tables|sequences|functions|types|schemas) to (' + $AclRoles + ')( with grant option)?;$'),
  ('^alter default privileges revoke all on (tables|sequences|functions|types|schemas) from public, anon, authenticated, service_role;$'))
$PrecheckRows = 8
# Staff main before go-live: 3.6.0 (door release done, #37 not merged) or 3.7.0 (#37 merged). Both serve cs-shell-v130.
$AppLiveOk = @('3.6.0', '3.7.0'); $ShellLive = 'cs-shell-v130'; $AppTo = '3.8.0'; $ShellTo = 'cs-shell-v131'; $ShellRollback = 'cs-shell-v132'
$RecSubj = 'Record: admin 3.8.0 marks release applied'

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
select 'LEDGER=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270120000000')::text;
select 'SIG=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270118000000')::text;
select 'DOOR=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270119000000')::text;
select 'MARKER=' || (to_regclass('public.s140_release_objects') is not null)::text;
select 'PGTAP=' || exists (select 1 from pg_extension where extname = 'pgtap')::text;
select 'RPCS=' || (to_regprocedure('public.staff_stay_checked_v1(text,text,boolean)') is not null and to_regprocedure('public.set_companion_age_v1(uuid,text)') is not null)::text;
select 'AGECOL=' || exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'guest_companions' and column_name = 'age_group')::text;
rollback;
'@
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'SIG', 'DOOR', 'MARKER', 'PGTAP', 'RPCS', 'AGECOL')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|SIG|DOOR|MARKER|PGTAP|RPCS|AGECOL)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
  foreach ($k in $keys) { if (-not $st.ContainsKey($k)) { Stop-Here ('The database state read did not return ' + $k + '.') } }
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the release/admin-3.8.0 branch, next to this script.') }
  if ($bad -gt 0) { Stop-Here ($bad.ToString() + ' of ' + $PrecheckRows + ' prechecks are not ok. The migration was not applied.') }
  Ok ('all ' + $PrecheckRows + ' prechecks ok')
}
# True when the file at ref contains the text (git grep -F; exit 1 = not found).
function Test-RefHas([string]$repo, [string]$ref, [string]$path, [string]$text) {
  $r = Git -Repo $repo -GitArgs @('grep', '-q', '-F', '-e', $text, $ref, '--', $path) -OkCodes @(0, 1) -Label ('git grep in ' + $path)
  return ($r.Code -eq 0)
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
# Waits up to 15 minutes for every text to be served at the URL (cache-busted). True when all are there.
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

# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
$script:AclReplayPath = Join-Path $PSScriptRoot 'ACL-REPLAY.sql'
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-admin-3.8.0' }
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
if ($nodeVer -notmatch '^v(\d+)\.' -or [int]$Matches[1] -lt 21) { Stop-Here ('Node ' + $nodeVer + ' is too old: the tests need Node 21 or later (22 LTS recommended).') }
if (-not (Test-Path -LiteralPath $GitBash -PathType Leaf)) { Stop-Here ('Git Bash was not found at ' + $GitBash + '.') }
$sshWin = $SshBin -replace '^/([a-zA-Z])/', '$1:\' -replace '/', '\'
if (-not (Test-Path -LiteralPath $sshWin -PathType Leaf)) { Stop-Here ('Windows OpenSSH was not found at ' + $sshWin + '.') }
foreach ($n in @('supabase-production-db-url.txt', 'supabase-backup-passphrase.txt')) {
  if (-not (Test-Path -LiteralPath (Join-Path $SecretRoot $n) -PathType Leaf)) { Stop-Here ('The owner-only file ' + $n + ' is missing in ' + $SecretRoot + '.') }
}
if (-not (Test-Path -LiteralPath $BackupRoot -PathType Container)) { Stop-Here ('The backup folder ' + $BackupRoot + ' is missing.') }
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql was not found at ' + $PrecheckFile + '. It belongs next to this script (release/admin-3.8.0); or pass -PrecheckFile.') }
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
Info ('Prechecks file: ' + $script:PrecheckPath)
if (-not (Test-Path -LiteralPath $script:AclReplayPath -PathType Leaf)) { Stop-Here ('ACL-REPLAY.sql was not found at ' + $script:AclReplayPath + '. It belongs next to this script (release/admin-3.8.0).') }
$null = Invoke-Native -Label 'gh auth status (gh is not signed in: run gh auth login)' -Exe 'gh' -ArgList @('auth', 'status') -Capture
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok 'tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, PRECHECKS.sql, ACL-REPLAY.sql, gh login'

if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$StaffRepo = Pick-Clone $StaffRepoPath 'cascade-staff' 'StaffRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
$StaffRemote = Get-RemoteName $StaffRepo 'cascade-staff'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
Info ('Staff app clone:    ' + $StaffRepo + ' (remote ' + $StaffRemote + ')')
$p97 = Get-Pr $SiteSlug $Pr97; $p38 = Get-Pr $StaffSlug $Pr38
$Done97 = ($p97.state -eq 'MERGED'); $Done38 = ($p38.state -eq 'MERGED')
# A merged PR's branch may be deleted on GitHub, so it is fetched only while its PR is open (its merge commit is on main).
$siteBranches = @('main', $SolBranch); if (-not $Done97) { $siteBranches += $Pr97Branch }
$staffBranches = @('main'); if (-not $Done38) { $staffBranches += $Pr38Branch }
$siteRefs = $siteBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$staffRefs = $staffBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)
if ($p97.state -eq 'CLOSED') { Stop-Here 'Stay_At_CascadeGSC #97 is closed without merging.' }
if ($p38.state -eq 'CLOSED') { Stop-Here 'cascade-staff #38 is closed without merging.' }
if ($p97.state -eq 'OPEN' -and $p97.baseRefName -ne 'main') { Stop-Here ('Stay_At_CascadeGSC #97 targets ' + $p97.baseRefName + ', expected main.') }
if ($p38.state -eq 'OPEN' -and $p38.baseRefName -ne 'main') {
  Warn ('cascade-staff #38 targets ' + $p38.baseRefName + ', not main. GOLIVE must merge it into main.')
  Warn 'Change PR 38''s base to main on GitHub (the Edit button next to the PR title, then base: main).'
  Warn 'This happens by itself once PR 37 merges and its branch claude/staff-3.7.0-simple-screens is deleted.'
  Stop-Here 'cascade-staff #38 does not target main. Nothing was changed.'
}
if ($Done38 -and -not $Done97) { Stop-Here 'cascade-staff #38 is merged (Staff 3.8.0 live) but #97 (the database files) is not: the order was not followed. Check by hand.' }
if (-not $Done97) {
  $Head97State = Assert-Head $SiteRepo '#97' $p97.headRefOid $Pr97Head @($RecSubj)
  if ((Assert-PrChecks $p97 'Stay_At_CascadeGSC #97') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #97 shows no CI checks; Cascade CI (the database job) should have run on it.' }
  if ([string]$p97.mergeable -eq 'CONFLICTING') { Stop-Here 'Stay_At_CascadeGSC #97 has merge conflicts with main.' }
  Ok ('#97 open at ' + $p97.headRefOid.Substring(0, 8) + ' (' + $Head97State + '), CI green')
} else { Ok '#97 already merged' }
if (-not $Done38) {
  $null = Assert-Head $StaffRepo '#38' $p38.headRefOid $Pr38Head @()
  if ([string]$p38.mergeable -eq 'CONFLICTING') { Stop-Here 'cascade-staff #38 has merge conflicts with main.' }
  $chk38 = Assert-PrChecks $p38 'cascade-staff #38'
  if ($chk38 -eq 'none') { Info 'cascade-staff has no GitHub CI; the full Staff test run below stands in for it (as for 3.5.1 to 3.6.0).' }
  Ok ('#38 open at the reviewed head ' + $Pr38Head.Substring(0, 8) + ', base main')
} else { Ok '#38 already merged' }

# Private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes). Your own checkouts are not touched.
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $WtApp = Join-Path $WtDir 'staff'; $WtSol = Join-Path $WtDir 'site-sol'
$dbRef = $p97.headRefOid; if ($Done97) { $dbRef = $p97.mergeCommit.oid }
$appRef = $Pr38Head; if ($Done38) { $appRef = $p38.mergeCommit.oid }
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
if (@($c.prechecks).Count -ne $ContractPrechecks) { Stop-Here ('The contract lists ' + @($c.prechecks).Count + ' prechecks, expected ' + $ContractPrechecks + '.') }
if (@($c.forward_verification).Count -ne $ForwardCount) { Stop-Here ('The contract lists ' + @($c.forward_verification).Count + ' forward checks, expected ' + $ForwardCount + '.') }
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #97'
$migFile = Join-Path $script:WtDb ('supabase\migrations\' + $Migration)
if ((Get-FileHash -LiteralPath $migFile -Algorithm SHA256).Hash.ToLower() -ne $MigSha256) { Stop-Here ('The migration file in the #97 worktree does not hash to the reviewed sha256 ' + $MigSha256 + '.') }
Ok ('contract valid, migration sha256 ' + $MigSha256.Substring(0, 12) + '... (file checked), ' + $ContractPrechecks + ' prechecks, ' + $ForwardCount + ' forward checks, source commit in #97')

# Supabase CLI login (read-only). This release deploys no edge function; the CLI also runs the drift check in step 6.
$live0 = Get-LiveFunctions
Ok ('Supabase CLI signed in (' + $live0.Count + ' live functions listed; none is changed by this release)')

$db = Get-DbState
Info ('database: ledger ' + $MigVersion + ' ' + $db['LEDGER'] + ', signature ' + $SigVersion + ' ' + $db['SIG'] + ', door ' + $DoorVersion + ' ' + $db['DOOR'] + ', s140 marker ' + $db['MARKER'] + ', new functions ' + $db['RPCS'] + ', age_group column ' + $db['AGECOL'] + ', pgtap installed ' + $db['PGTAP'])
$Applied = ($db['LEDGER'] -eq 'true')
if ($Applied) {
  if ($db['MARKER'] -ne 'true' -or $db['RPCS'] -ne 'true' -or $db['AGECOL'] -ne 'true') { Stop-Here ('The ledger has ' + $MigVersion + ' but the release objects are not all there (marker ' + $db['MARKER'] + ', functions ' + $db['RPCS'] + ', age_group ' + $db['AGECOL'] + '): rolled back earlier? Check by hand.') }
  Ok 'the migration is already applied (steps 1 to 3 skip the apply and only re-run the forward checks)'
} else {
  if ($Done97 -or $Done38) { Stop-Here '#97 or #38 is merged but the migration is not in the ledger: the order was not followed. Check by hand.' }
  if ($db['SIG'] -ne 'true') { Stop-Here ('The signature release row ' + $SigVersion + ' is not in the ledger. Run release/cleaning-alert-sig to the end first.') }
  if ($db['DOOR'] -ne 'true') { Stop-Here ('The door release row ' + $DoorVersion + ' is not in the ledger. Run release/entry-unlock to the end first.') }
  if ($db['MARKER'] -eq 'true' -or $db['RPCS'] -eq 'true' -or $db['AGECOL'] -eq 'true') { Stop-Here ('s140 objects exist but the ledger has no ' + $MigVersion + ' row. Check by hand.') }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
}

# Staff 3.8.0: already bumped on #38. Check the pins, check main is 3.6.0 or 3.7.0 (the rollback target) and holds nothing #38 lacks, run the full tests.
$AppLive = ''
if (-not $Done38) {
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#38 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  if (-not $appJs.Contains('staff_stay_checked_v1') -or -not $appJs.Contains('set_companion_age_v1')) { Stop-Here '#38 app.js does not call staff_stay_checked_v1 and set_companion_age_v1 (the s140 functions).' }
  if (-not (Test-Path -LiteralPath (Join-Path $WtApp 'unlock\U_unlock.js') -PathType Leaf)) { Stop-Here '#38 does not carry unlock/U_unlock.js (Staff 3.6.0, the door screen).' }
  Ok ('#38 carries Staff ' + $AppTo + ' / ' + $ShellTo + ', the s140 calls and the door screen from 3.6.0')
  $mainRef = $StaffRemote + '/main'
  $mainPkg = ((Git -Repo $StaffRepo -GitArgs @('show', ($mainRef + ':package.json')) -Capture).Out -join "`n") | ConvertFrom-Json
  $AppLive = [string]$mainPkg.version
  if ($AppLiveOk -notcontains $AppLive) {
    Stop-Here ('cascade-staff main is at ' + $AppLive + ', expected ' + ($AppLiveOk -join ' or ') + '. Finish the door release (release/entry-unlock, GOLIVE) first.')
  }
  if (-not (Test-RefHas $StaffRepo $mainRef 'app.js' ("version: '" + $AppLive + "'")) -or -not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) {
    Stop-Here ('cascade-staff main package.json reads ' + $AppLive + ' but app.js / sw.js are not ' + $AppLive + ' / ' + $ShellLive + '. Check main first.')
  }
  $StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
  # main got #36 (and maybe #37) as merge commits, so main itself is not an ancestor of #38. Every non-merge commit on main must be in #38.
  $extra = Git-Line $StaffRepo @('rev-list', '--no-merges', '--count', ($Pr38Head + '..' + $StaffMainBefore))
  if ($extra -ne '0') { Stop-Here ('cascade-staff main has ' + $extra + ' commit(s) that #38 does not contain. #38 must be updated with main first.') }
  Ok ('cascade-staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ' (the rollback target); #38 holds every commit of it')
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
$setName = ''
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
  $setName = $set.Name
  Ok ('backup set ' + $set.Name)
  $null = Bash -Label 'restore proof (supabase-restore-check-on-alfred.sh)' -BashArgs @((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p5\supabase-restore-check-on-alfred.sh')), $setPath)
  Ok 'restore proof passed'
  # The backup is pg_dump --no-acl and the copy is restored --no-owner, so it has no grants of its own (every function open to
  # PUBLIC). The suites assert production's exact grants, so the copy gets them first: ACL-REPLAY.sql reads production's
  # grants (read-only, grants only, client roles only) and its statements run on the copy after s136_pre_grants.sql.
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
  $aclShow = @()
  foreach ($k in @('roles', 'schema', 'routines', 'relations', 'columns', 'default_privileges')) { $n = 0; if ($aclCounts.ContainsKey($k)) { $n = $aclCounts[$k] }; $aclShow += ($k + ' ' + $n) }
  Ok ('production grants for the copy: ' + $aclStmts.Count + ' statements (' + ($aclShow -join ', ') + '), in rehearsal-pre.sql in the run folder')
  $env:CASCADE_REHEARSAL_PRE_SQL = (To-BashPath $preFile)
  $env:REHEARSAL_TAP_LINES = 'all'
  $suiteArgs = @()
  foreach ($s in $RehearsalSuites) { $suiteArgs += (To-BashPath (Join-Path $script:WtDb ('supabase\tests\database\' + $s[0] + '.sql'))) }
  $rh = Bash -Label 'rehearsal of the migration and pgTAP on the copy (migration-rehearsal-on-host.sh)' -BashArgs (@((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p6\migration-rehearsal-on-host.sh')), $setPath, (To-BashPath $contract)) + $suiteArgs) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'rehearsal.log')
  foreach ($l in @($rh.Out)) { Info ([string]$l) }
  if ($rh.Code -ne 0) { Stop-Here ('The rehearsal failed (exit ' + $rh.Code + '). Production was not touched. See logs\rehearsal.log.') }
  foreach ($s in $RehearsalSuites) {
    $tapLine = $s[0] + '.sql (' + $s[1] + '/' + $s[1] + ')'
    if (@($rh.Out | Where-Object { ([string]$_).Contains($tapLine) }).Count -ne 1) { Stop-Here ('The rehearsal did not report pgTAP ' + $tapLine + '.') }
  }
  if (@($rh.Out | Where-Object { ([string]$_) -match ('^forward verification: ' + $ForwardCount + ' passed, 0 failed') }).Count -ne 1) { Stop-Here ('The rehearsal did not report all ' + $ForwardCount + ' forward checks passed.') }
  Ok ('rehearsal passed on ' + $set.Name + ': forward checks ' + $ForwardCount + '/' + $ForwardCount + ', pgTAP ' + (($RehearsalSuites | ForEach-Object { $_[0] + ' ' + $_[1] + '/' + $_[1] }) -join ', '))
}

# ===========================================================================================================================
Say '3. Apply the migration (ledger row and forward checks), record the stamp on #97 (not merged here)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$rollbackSql = (To-BashPath (Join-Path $script:WtDb ($RollbackRel -replace '/', '\')))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRollback1 = ('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
$dbRollback2 = ('               (set first: $env:CASCADE_SSH_BIN=''' + $SshBin + '''; $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''. Take the Staff app back FIRST. It drops the two new functions and the age_group column, deletes the Guest in / Check-out marks, and puts the s137 kind check and both old bodies back, md5 checked.)')
if (-not $Applied) {
  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info ('Applies ' + $Migration + ' to production in ONE transaction with its ledger row ' + $MigVersion + ', then runs the ' + $ForwardCount + ' forward checks.')
  Info 'It widens the staff_stay_marks kind check with checked_in and checked_out (same constraint name), adds staff_stay_checked_v1 and'
  Info 'set_companion_age_v1 (signed-in staff; owner and admin only inside), the column guest_companions.age_group (empty for every row) and the'
  Info 's140_release_objects marker table, and replaces the bodies of staff_stay_marks_v1 and staff_guest_companions_v1 between md5 guards.'
  Info 'No existing row changes. The Staff app live now ignores the new key and the new column. No edge function changes.'
  Info ('After the apply it pushes one record commit (restore point and rehearsal evidence in the contract) to ' + $Pr97Branch + '. #97 is not merged here.')
  Confirm-Word 'APPLY' ('production: the Cascade database (Guest in / Check-out marks and companion age), then the ' + $Pr97Branch + ' branch (record commit)')
  Add-Rollback $dbRollback1; Add-Rollback $dbRollback2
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
  Add-Rollback $dbRollback1; Add-Rollback $dbRollback2
  $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
  Ok 'forward checks ok on production'
}
$db3 = Get-DbState
if ($db3['MARKER'] -ne 'true' -or $db3['RPCS'] -ne 'true' -or $db3['AGECOL'] -ne 'true') { Stop-Here 'The s140 marker, the two new functions or the age_group column are missing after the apply.' }
Ok 's140_release_objects, staff_stay_checked_v1, set_companion_age_v1 and guest_companions.age_group exist'

# The record commit on #97 (made right after the apply, so a later stop cannot lose it).
if ($Done97) {
  Ok '#97 already merged (its record commit went with it)'
} else {
  $p97 = Get-Pr $SiteSlug $Pr97
  $top97 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p97.headRefOid)
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  if ($top97.StartsWith($RecSubj)) {
    Ok ('the record commit is already on #97 (' + $p97.headRefOid.Substring(0, 8) + ')')
  } elseif ($st.Count -gt 0) {
    $cj = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
    if ([string]$cj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
    $evidence = 'forward ' + $ForwardCount + '/' + $ForwardCount + ' and pgTAP ' + (($RehearsalSuites | ForEach-Object { $_[0] + ' ' + $_[1] + '/' + $_[1] }) -join ', ') + ' on the copy; production forward ' + $ForwardCount + '/' + $ForwardCount + '.'
    # A file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments.
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js ('const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence="Rehearsed and applied "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": ' + $evidence + '";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));')
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    $msg = Join-Path $RunDir 'record-commit-message.txt'
    Write-Utf8 $msg ($RecSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n")
    $null = Git -Repo $script:WtDb -GitArgs @('add', '--', $ContractRel)
    $null = Git -Repo $script:WtDb -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
    $head97 = Git-Line $script:WtDb @('rev-parse', 'HEAD')
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr97Branch))
    Add-Changed ('record commit ' + $head97.Substring(0, 8) + ' (restore point ' + $setName + ') pushed to ' + $Pr97Branch + ' (#97 not merged)')
  } else {
    Warn ('The migration was applied by an earlier run but its record commit is not on #97. Copy the stamped contract from that run''s worktree')
    Warn ('(the earlier run folder under ' + $WorkRoot + ', file wt\site-db\' + ($ContractRel -replace '/', '\') + '), commit it to ' + $Pr97Branch + ' with the subject "' + $RecSubj + '", then run again.')
    Stop-Here 'The record commit is missing on #97; #97 must not merge without it.'
  }
}

if ($db3['PGTAP'] -eq 'true') {
  Info ('pgTAP is installed in production. The suite (' + $TestPlan + ' assertions) uses invented houses and accounts inside one transaction and ROLLS BACK.')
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

# ===========================================================================================================================
Say '4. Merge #97 into main'
# ===========================================================================================================================
if (-not $Done97) {
  Info 'Merges #97 (migration, rollback, pgTAP and the contract with its record commit) into main. It changes no live site and nothing in production.'
  Confirm-Word 'MERGE' 'GitHub: merge Stay_At_CascadeGSC #97 into main'
  $p97 = Get-Pr $SiteSlug $Pr97
  if ($p97.baseRefName -ne 'main') { Stop-Here ('#97 now targets ' + $p97.baseRefName + ', expected main. Nothing was merged.') }
  $null = Assert-Head $SiteRepo '#97' $p97.headRefOid $Pr97Head @($RecSubj)
  $top97 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p97.headRefOid)
  if (-not $top97.StartsWith($RecSubj)) { Stop-Here ('#97 head ' + $p97.headRefOid.Substring(0, 8) + ' is not the record commit. #97 was not merged.') }
  if ($p97.isDraft) { $null = Invoke-Native -Label 'gh pr ready 97' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr97, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 97' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr97, '--repo', $SiteSlug, '--merge', '--match-head-commit', $p97.headRefOid)
  $p97 = Get-Pr $SiteSlug $Pr97
  if ($p97.state -ne 'MERGED') { Stop-Here '#97 does not show as merged after gh pr merge.' }
  Add-Changed ('#97 merged into main (merge commit ' + $p97.mergeCommit.oid.Substring(0, 8) + ')')
  $Done97 = $true
} else { Ok '#97 already merged' }

# ===========================================================================================================================
Say '5. Go live: merge cascade-staff #38 (Staff 3.8.0)'
# ===========================================================================================================================
if ($Done38) {
  Ok '#38 already merged'
} else {
  Info ('Merges #38 (head ' + $Pr38Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellLive + ').')
  Info 'Admin and owner: the new Today and More (KPIs tab kept), Guest in / Check-out set by hand on a unit card, and the age of each companion.'
  if ($AppLive -eq '3.6.0') { Info 'Main is 3.6.0, so this also brings Staff 3.7.0 (the simpler staff and laundry screens) live; #37 can be closed after.' }
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (cascade-staff main)'
  $p38 = Get-Pr $StaffSlug $Pr38
  if ($p38.headRefOid -ne $Pr38Head) { Stop-Here ('#38 head moved to ' + $p38.headRefOid + ' (reviewed: ' + $Pr38Head + '). Nothing was merged.') }
  if ($p38.baseRefName -ne 'main') { Stop-Here ('#38 now targets ' + $p38.baseRefName + ', expected main. Nothing was merged.') }
  if ($p38.isDraft) { $null = Invoke-Native -Label 'gh pr ready 38' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr38, '--repo', $StaffSlug) }
  $null = Invoke-Native -Label 'gh pr merge 38' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr38, '--repo', $StaffSlug, '--merge', '--match-head-commit', $Pr38Head)
  $p38 = Get-Pr $StaffSlug $Pr38
  if ($p38.state -ne 'MERGED') { Stop-Here '#38 does not show as merged after gh pr merge.' }
  Add-Changed ('cascade-staff #38 merged into main (merge commit ' + $p38.mergeCommit.oid.Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
}
$Merge38 = [string]$p38.mergeCommit.oid
$AppBack = $AppLive; if ($AppBack -eq '') { $AppBack = 'the version before 3.8.0' }
Add-Rollback ('Staff app:     git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge38)
Add-Rollback ('               cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge38 + '   (Staff ' + $AppBack + ' again)')
Add-Rollback ('               then set CACHE_NAME in sw.js and PC_SHELL in app.js to ' + $ShellRollback + ' (and the test pins that name the shell), npm test, commit, git push ' + $StaffRemote + ' HEAD:refs/heads/main   (do this FIRST)')
$staffServed = Wait-Served $LiveAppUrl @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'"), 'app.js|staff_stay_checked_v1') ('Staff ' + $AppTo)
if ($staffServed) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo) } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for cascade-staff, then open ' + $LiveAppUrl + 'app.js.') }

# ===========================================================================================================================
Say '6. Full drift check (reported, not fixed)'
# ===========================================================================================================================
$null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $SolBranch + ':refs/remotes/' + $SiteRemote + '/' + $SolBranch))
$SolHead = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolHead)
Info ('Full drift check of every live function against the sol head ' + $SolHead.Substring(0, 8) + ' (about 8 minutes). This release changes no function, so any drift is not from it.')
Push-Location $WtSol
try {
  $dr = Invoke-Native -Label 'full drift check' -Exe 'node' -ArgList @('scripts/check-deploy-drift.mjs') -OkCodes @(0, 1)
} finally { Pop-Location }
$DriftClean = ($dr.Code -eq 0)
if ($DriftClean) { Ok 'every live function matches the sol head' } else { Warn 'some functions differ from the sol head (listed above with !). Not changed by this script; tell the deploy lane.' }

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Staff 3.8.0 admin revamp (s140_admin_marks_age_20270120) - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $Migration + ' applied, ledger ' + $MigVersion + '; marker, two new functions and age_group present')
[void]$sum.Add('Merges: #97 ' + [string]$p97.mergeCommit.oid + ', #38 ' + $Merge38 + ', Staff live ' + $AppTo + ' / ' + $ShellTo + ': ' + [string]$staffServed)
[void]$sum.Add('Drift check of every live function against sol ' + $SolHead.Substring(0, 8) + ': ' + $(if ($DriftClean) { 'clean' } else { 'differences (listed on screen and in the transcript; not from this release)' }))
[void]$sum.Add('')
[void]$sum.Add('Check by hand now (Lloyd, on the phone):')
[void]$sum.Add('  1. Staff app footer reads v' + $AppTo + ' after one reload (close and reopen the app if the old version stays).')
[void]$sum.Add('  2. Admin Today and More show the new layout, and the KPIs tab is still there.')
[void]$sum.Add('  3. On a unit card, set Guest in or Check-out by hand, then Undo: the mark comes and goes.')
[void]$sum.Add('  4. On a guest card, set a companion to adult or child: it stays after a reload.')
[void]$sum.Add('  5. A staff or laundry account sees the simpler screens of 3.7.0, and anyone given a door key still sees the Front door button.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; to undo everything: Staff app first, then database):')
[void]$sum.Add('  Staff app back to ' + $AppBack + ' (revert the #38 merge on main, then a cache bump so phones drop 3.8.0):')
[void]$sum.Add('             git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge38)
[void]$sum.Add('             cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge38)
[void]$sum.Add('             set CACHE_NAME in sw.js and PC_SHELL in app.js to ' + $ShellRollback + ' (and the test pins that name the shell), npm test, commit,')
[void]$sum.Add('             git push ' + $StaffRemote + ' HEAD:refs/heads/main')
[void]$sum.Add('  Database (SQL rollback file ' + $RollbackRel + ', only after the Staff app is back):')
[void]$sum.Add('             first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''')
[void]$sum.Add('             & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
[void]$sum.Add('             It drops staff_stay_checked_v1, set_companion_age_v1 and guest_companions.age_group (saved ages are lost; the history keeps them),')
[void]$sum.Add('             deletes the Guest in / Check-out marks and puts the s137 kind check and both old bodies back (md5 checked; one transaction).')
[void]$sum.Add('             Delete the ledger row ' + $MigVersion + ' only if the migration is to be applied again later.')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
