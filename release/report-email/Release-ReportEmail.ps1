# Release-ReportEmail.ps1
# Production release of the cleaning report e-mail upgrade (report e-mail v2): one read-only database function
# (cleaning_report_rates_20270123: cleaning_report_rates_v1(), service_role only), the submit-cleaning edge function that sends the
# checked meter facts and the stay's utility costs with the report (payload.verified), and the Google Apps Script web app
# v3.11 (ReportEmail.gs: Verifier box, the two meter photos side by side, Utilities this booking). Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/report-email):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\report-email\Release-ReportEmail.ps1" -ScriptId <id> -DeploymentId <id>
#   where "..." is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql and ACL-REPLAY.sql are in the same folder as this script. The Stay_At_CascadeGSC clone is found from this script's own checkout.
#   Without -ScriptId the script lists the Apps Script projects (clasp list) and stops; without -DeploymentId it lists the
#   deployments (clasp deployments) and stops. Both stops change nothing.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"
#
# It does not depend on the door release (ledger 20270121000000) or Staff 3.8.1 (20270122000000); when those go the same day,
# run them first. Step 0 shows both as information only.
#
# What ships (heads pinned below):
#   Stay_At_CascadeGSC   #102 claude/report-email-rates     -> main                         migration 20270123000000_cleaning_report_rates.sql,
#                                                                                             pgTAP (9), rollback, release contract
#   Stay_At_CascadeGSC   #101 claude/report-email-facts-sol -> codex/cascade-waves-0-1-sol   submit-cleaning: report facts (report-facts.ts)
#   CH-Cleaners-Checklist #2  claude/report-email-v2        -> main                         Apps Script v3.11 on v3.9  (variant A)
#   CH-Cleaners-Checklist #3  claude/report-email-v2-v310   -> s38/drive-archive            Apps Script v3.11 on v3.10 (variant B)
#   The live Apps Script Code decides the variant (hash); the other variant's PR is closed with a comment.
#   cascade-staff #42 is NOT in this release (it rides the next Staff version).
#
# Steps (stops at the first failure):
#   0. Read-only: tools, PR heads, bases and CI, release contract, Supabase CLI login, submit-cleaning live and in sync with the sol
#      branch, the GAS_SCRIPT_URL secret name, database state, PRECHECKS.sql, the Apps Script files on GitHub (hashes), clasp login,
#      the live Apps Script Code (hash decides variant A or B), its deployments and the version the web app serves now.
#   1. PRECHECKS.sql again (read-only): every row must be ok.
#   2. Encrypted backup, restore proof, rehearsal of the migration and the pgTAP suite on a copy (production is only read).
#      The copy gets production's real grants first (ACL-REPLAY.sql, read-only), because the backup is taken without grants.
#   3. Apply the migration in one transaction with its ledger row and 2 forward checks, push the record commit to #102
#      (not merged here).                                                                                        [types APPLY]
#      Then the pgTAP suite in production inside a rolled-back transaction, only if pgTAP is installed.         [types TEST or SKIP]
#   4. Merge #102 into main.                                                                                     [types MERGE]
#   5. Merge #101 into the sol branch, deploy submit-cleaning from the merged sol head, drift-check it.         [types DEPLOY]
#   6. Apps Script: push Code and ReportEmail (the chosen variant) with clasp, make version v3.11, point the web app deployment
#      at it (same /exec URL), then merge the chosen GAS PR and close the other one.                             [types GASLIVE]
#   7. Full drift check of every live function (reported, not fixed).
# Ends with a summary and the exact rollback commands (also saved in the run folder). Rollback order: Apps Script, function, database.
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: an applied migration (ledger row), a pushed record commit, merged PRs, a function already in sync,
# and Apps Script files already pushed or deployed are detected and skipped.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own
# bash runners read them; the Supabase CLI and clasp use their stored logins; secret NAMES only are checked.

param(
  [string]$SiteRepoPath = '',
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here).
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$PrecheckFile = '',
  [string]$WorkRoot = '',
  # Pinned: Supabase CLI 3.7.0 (Dec 17) asks a deploy confirmation; 3.6.0 with SUPABASE_YES=true deploys unattended (stay-times run, Dec 18).
  [string]$SupabaseCli = 'supabase@3.6.0',
  # The Apps Script project of the cleaners checklist web app, and the web app deployment whose /exec URL is submit-cleaning's GAS_SCRIPT_URL.
  [string]$ScriptId = '',
  [string]$DeploymentId = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$env:SUPABASE_YES = 'true'

# ---- pinned release facts (2026-12-18) ------------------------------------------------------------------------------------
$SiteSlug    = 'cascadereservations-del/Stay_At_CascadeGSC'
$GasSlug     = 'cascadereservations-del/CH-Cleaners-Checklist'
$SolBranch   = 'codex/cascade-waves-0-1-sol'
$Pr102 = 102; $Pr102Branch = 'claude/report-email-rates';     $Pr102Head = '092c2a87ecf492c0ad2691d9e21460cf5e94deca'
$Pr101 = 101; $Pr101Branch = 'claude/report-email-facts-sol'; $Pr101Head = 'c999910ce4291aaccf0c324a16751136219306d7'
$Migration    = '20270123000000_cleaning_report_rates.sql'
$MigVersion   = '20270123000000'
$DoorVersion  = '20270121000000'
$NamesVersion = '20270122000000'
$MigSha256    = '3e16d5fd62c10f2033bee08748af56ff3209a86eb1625ec1f26a57eed8db9ca3'
$ContractRel  = 'supabase/releases/cleaning_report_rates_20270123.release.json'
$TestRel      = 'supabase/tests/database/cleaning_report_rates.sql'
$TestPlan     = 9
$RehearsalSuites = @(,@('cleaning_report_rates', 9))
$ForwardCount = 2
$ContractPrechecks = 0
$RollbackRel  = 'supabase/rollbacks/20270123_cleaning_report_rates.sql'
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
$Fn = 'submit-cleaning'
# Secret NAMES the new path needs (values are never read): the Apps Script web app URL the function posts the report to.
$SecretNames = @('GAS_SCRIPT_URL')
$RecSubj = 'Record: cleaning report rates release applied'

# Apps Script (Google) side. Hash rule (the owner's Get-LfHash): UTF-8 text, CRLF to LF, TrimEnd, SHA-256, lowercase hex.
$Clasp      = '@google/clasp@2.4.2'
$GasDesc    = 'v3.11 report e-mail v2'
$ReportHash = 'fae0412aa479a170e17b946e26b54538ee536c2103e43a0e14668b7c3b7af22c'
$Variants = @{
  'A' = @{ Key = 'A'; Pr = 2; Branch = 'claude/report-email-v2';      Head = '31eb5e6dd4226f08f24b8f96446176653341f323'; Base = 'main';
           BaseSha = '06cd706d001742a4c787a4e5536acf80ba7ab6fe'; Live = 'v3.9';  LiveHash = 'ca924120f6c74ab6b5d228dcc9c369c6a0810ab38e6ea9f333fdf580ec92cb83';
           NewHash = 'afffecd8821a0477c4bddd8208f4e83d5a1e084f70bc5befbbf3775160407b05' }
  'B' = @{ Key = 'B'; Pr = 3; Branch = 'claude/report-email-v2-v310'; Head = 'd3cd08ebab30be6f2d836134d5ad9b15112acff0'; Base = 's38/drive-archive';
           BaseSha = '8b777a0063196442de3291a14fc6a419d4ec8f35'; Live = 'v3.10'; LiveHash = '6e218ccfdbf81bb5fa6c8d155adbe7568b138a5a812d250bd282855efeb56726';
           NewHash = '65d245a81adfb8181a24f4afb46446d068e8fe4bdc12caf6c7927380e03595df' }
}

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
    Write-Host 'Changed by this run: nothing. Production, GitHub, the Apps Script and your branches are as they were (only the run folder and its private worktrees were made).' -ForegroundColor Yellow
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
select 'LEDGER=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270123000000')::text;
select 'DOOR=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270121000000')::text;
select 'NAMES=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270122000000')::text;
select 'PGTAP=' || exists (select 1 from pg_extension where extname = 'pgtap')::text;
select 'RPCS=' || (to_regprocedure('public.cleaning_report_rates_v1()') is not null)::text;
select 'DEPS=' || (to_regprocedure('public.utility_rate_by_month_v1()') is not null and to_regprocedure('public.utility_billing_cfg_v1()') is not null)::text;
select 'RATES=' || case when to_regclass('public.utility_rates') is null then '0' else (xpath('/row/c/text()', query_to_xml('select count(*) as c from public.utility_rates', false, true, '')))[1]::text end;
rollback;
'@
  # RATES reads the count only when the table exists: query_to_xml runs its text only in that branch, so a missing table is never parsed.
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'DOOR', 'NAMES', 'PGTAP', 'RPCS', 'DEPS', 'RATES')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|DOOR|NAMES|PGTAP|RPCS|DEPS|RATES)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
  foreach ($k in $keys) { if (-not $st.ContainsKey($k)) { Stop-Here ('The database state read did not return ' + $k + '.') } }
  return $st
}
# Which of the secret NAMES exist in the project. The CLI output is parsed here and never shown or saved (it also lists digests).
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the release/report-email branch, next to this script.') }
  if ($bad -gt 0) { Stop-Here ($bad.ToString() + ' of ' + $PrecheckRows + ' prechecks are not ok. The migration was not applied.') }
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

# ---- Apps Script helpers --------------------------------------------------------------------------------------------------
function Get-LfHashText([string]$text) {
  $t = $text.Replace("`r`n", "`n").TrimEnd()
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $b = $sha.ComputeHash((New-Object System.Text.UTF8Encoding($false)).GetBytes($t)) } finally { $sha.Dispose() }
  return (($b | ForEach-Object { $_.ToString('x2') }) -join '')
}
function Get-LfHash([string]$path) { return (Get-LfHashText ([IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false))))) }
# One file of a GitHub repo at a commit, saved byte for byte (base64 from the contents API, so no console code page touches it).
function Save-GhFile([string]$slug, [string]$path, [string]$ref, [string]$outFile) {
  $r = Invoke-Native -Label ('read ' + $path + ' at ' + $ref.Substring(0, 8) + ' from ' + $slug) -Exe 'gh' -ArgList @('api', ('repos/' + $slug + '/contents/' + $path + '?ref=' + $ref), '--jq', '.content') -Capture
  $b64 = (($r.Out | ForEach-Object { [string]$_ }) -join '') -replace '\s', ''
  if ($b64 -eq '') { Stop-Here ('GitHub returned no content for ' + $path + ' at ' + $ref + '.') }
  $dir = Split-Path -Parent $outFile
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  [IO.File]::WriteAllBytes($outFile, [Convert]::FromBase64String($b64))
}
function Invoke-Clasp {
  param([string]$Label, [string]$Dir, [string[]]$ClaspArgs, [switch]$Capture, [int[]]$OkCodes = @(0), [string]$LogFile = '')
  Push-Location $Dir
  try {
    $r = Invoke-Native -Label $Label -Exe 'npx.cmd' -ArgList (@('-y', $Clasp) + $ClaspArgs) -Capture:$Capture -OkCodes $OkCodes -LogFile $LogFile
  } finally { Pop-Location }
  return $r
}
# Clones the Apps Script project (HEAD, or a version) into a new folder. Returns the folder, the Code file and its hash, and the
# ReportEmail file and its hash when there is one. The Code file may be Code.js or Code.gs; ReportEmail uses the same extension.
function Get-GasClone([string]$dir, [string]$version, [string]$tag) {
  if (Test-Path -LiteralPath $dir) { Stop-Here ('The folder ' + $dir + ' already exists; clasp clones only into a new folder.') }
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $a = @('clone', $ScriptId); if ($version -ne '') { $a += $version }
  $null = Invoke-Clasp -Label ('clasp clone (' + $tag + ')') -Dir $dir -ClaspArgs $a -Capture -LogFile (Join-Path $script:LogDir ('clasp-clone-' + $tag + '.log'))
  $codes = @(@('js', 'gs') | Where-Object { Test-Path -LiteralPath (Join-Path $dir ('Code.' + $_)) -PathType Leaf })
  if ($codes.Count -ne 1) { Stop-Here ('The cloned Apps Script (' + $tag + ') has ' + $codes.Count + ' Code files (Code.js or Code.gs); expected exactly one. Nothing was pushed.') }
  $ext = $codes[0]
  $codePath = Join-Path $dir ('Code.' + $ext)
  $reports = @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.BaseName -eq 'ReportEmail' })
  $rp = ''; $rh = ''
  if ($reports.Count -gt 1) { Stop-Here ('The cloned Apps Script (' + $tag + ') has more than one ReportEmail file. Nothing was pushed.') }
  if ($reports.Count -eq 1) { $rp = $reports[0].FullName; $rh = Get-LfHash $rp }
  return @{ Dir = $dir; Ext = $ext; Code = $codePath; CodeHash = (Get-LfHash $codePath); Report = $rp; ReportHash = $rh }
}
# clasp deployments, as a list of @{ Id; Version ('HEAD' or a number); Desc }.
function Get-GasDeployments([string]$dir, [string]$tag) {
  $r = Invoke-Clasp -Label 'clasp deployments' -Dir $dir -ClaspArgs @('deployments') -Capture -LogFile (Join-Path $script:LogDir ('clasp-deployments-' + $tag + '.log'))
  $list = @()
  foreach ($l in @($r.Out)) {
    if (([string]$l) -match '^- (\S+) @(\S+)\s*(.*)$') {
      $desc = $Matches[3].Trim(); if ($desc.StartsWith('- ')) { $desc = $desc.Substring(2) }
      $list += @{ Id = $Matches[1]; Version = $Matches[2]; Desc = $desc }
    }
  }
  return ,$list
}
function Show-GasDeployments($deps) {
  foreach ($d in $deps) { Info ('  ' + $d.Id + '   version ' + $d.Version + '   ' + (Plain $d.Desc)) }
}
function Find-GasDeployment($deps, [string]$id) {
  foreach ($d in $deps) { if ($d.Id -ceq $id) { return $d } }
  return $null
}
# Every file of the clone (not .clasp.json), name -> LF hash.
function Get-GasFileHashes([string]$dir) {
  $h = @{}
  foreach ($f in (Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Name -ne '.clasp.json' })) { $h[$f.Name] = Get-LfHash $f.FullName }
  return $h
}
function Read-GasState([string]$file) {
  $s = @{}
  if (Test-Path -LiteralPath $file -PathType Leaf) {
    foreach ($l in [IO.File]::ReadAllLines($file)) { if ($l -match '^([a-z_]+)=(.*)$') { $s[$Matches[1]] = $Matches[2] } }
  }
  return $s
}

# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
$script:AclReplayPath = Join-Path $PSScriptRoot 'ACL-REPLAY.sql'
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-report-email' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)
$GasStateFile = Join-Path $WorkRoot 'gas-state.txt'
$RerunBase = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'

# deno is optional: #101's GitHub CI (deno check and deno test of submit-cleaning) ran at its pinned head, and step 0 stops unless
# that CI is green. With deno on this laptop the predeploy type-check also runs locally in step 5.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from #101 CI instead (checked green below).' }
foreach ($t in @('git.exe', 'gh.exe', 'node.exe', 'npx.cmd', 'npm.cmd')) {
  if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Stop-Here ($t + ' was not found on PATH.') }
}
$nodeVer = [string](& node.exe --version)
$global:LASTEXITCODE = 0
if ($nodeVer -notmatch '^v(\d+)\.' -or [int]$Matches[1] -lt 21) { Stop-Here ('Node ' + $nodeVer + ' is too old: the scripts need Node 21 or later (22 LTS recommended).') }
if (-not (Test-Path -LiteralPath $GitBash -PathType Leaf)) { Stop-Here ('Git Bash was not found at ' + $GitBash + '.') }
$sshWin = $SshBin -replace '^/([a-zA-Z])/', '$1:\' -replace '/', '\'
if (-not (Test-Path -LiteralPath $sshWin -PathType Leaf)) { Stop-Here ('Windows OpenSSH was not found at ' + $sshWin + '.') }
foreach ($n in @('supabase-production-db-url.txt', 'supabase-backup-passphrase.txt')) {
  if (-not (Test-Path -LiteralPath (Join-Path $SecretRoot $n) -PathType Leaf)) { Stop-Here ('The owner-only file ' + $n + ' is missing in ' + $SecretRoot + '.') }
}
if (-not (Test-Path -LiteralPath $BackupRoot -PathType Container)) { Stop-Here ('The backup folder ' + $BackupRoot + ' is missing.') }
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql was not found at ' + $PrecheckFile + '. It belongs next to this script (release/report-email); or pass -PrecheckFile.') }
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
Info ('Prechecks file: ' + $script:PrecheckPath)
if (-not (Test-Path -LiteralPath $script:AclReplayPath -PathType Leaf)) { Stop-Here ('ACL-REPLAY.sql was not found at ' + $script:AclReplayPath + '. It belongs next to this script (release/report-email).') }
$null = Invoke-Native -Label 'gh auth status (gh is not signed in: run gh auth login)' -Exe 'gh' -ArgList @('auth', 'status') -Capture
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok 'tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, PRECHECKS.sql, ACL-REPLAY.sql, gh login'

# ---- Apps Script first (read-only): clasp login, the project and the deployment. A missing -ScriptId or -DeploymentId stops here.
$GasDir = Join-Path $RunDir 'gas'
New-Item -ItemType Directory -Force -Path $GasDir | Out-Null
$ls = Invoke-Clasp -Label 'clasp login --status' -Dir $GasDir -ClaspArgs @('login', '--status') -Capture
$lsText = (($ls.Out | ForEach-Object { [string]$_ }) -join ' ')
if ($lsText -match 'not logged in' -or $lsText -notmatch 'You are logged in') {
  Info 'clasp (the Apps Script command line) is not signed in to Google on this laptop.'
  Info 'Lloyd signs in once, in PowerShell (a browser window opens; use the Google account that owns the cleaners checklist script):'
  Info ('  npx.cmd -y ' + $Clasp + ' login')
  Info ('  (in Command Prompt the same command is: npx -y ' + $Clasp + ' login)')
  Stop-Here 'clasp is not signed in. Nothing was changed. Sign in with the command above, then run this script again.'
}
Ok 'clasp signed in'
if ($ScriptId -eq '') {
  $cl = Invoke-Clasp -Label 'clasp list' -Dir $GasDir -ClaspArgs @('list', '--noShorten') -Capture
  Info 'Apps Script projects of this Google account (name - edit link; the script id is the part after /d/):'
  foreach ($l in @($cl.Out)) { Info ('  ' + (Plain ([string]$l))) }
  Info 'Pick the cleaners checklist web app (the project with Code and AirbnbEmailSync), then run again with its id:'
  Info ('  ' + $RerunBase + ' -ScriptId <script id> -DeploymentId <deployment id>')
  Info '  (no -DeploymentId yet? run with -ScriptId only; the script then lists the deployments and stops)'
  Stop-Here 'No -ScriptId was given. Nothing was changed.'
}
if ($ScriptId -notmatch '^[A-Za-z0-9_-]{20,}$') { Stop-Here ('-ScriptId ' + $ScriptId + ' does not look like an Apps Script id. Nothing was changed.') }
$g0 = Get-GasClone (Join-Path $GasDir 'head') '' 'head'
Info ('Live Apps Script (HEAD): ' + (Split-Path -Leaf $g0.Code) + ' hash ' + $g0.CodeHash)
$VarKey = ''; $GasState = ''
foreach ($k in @('A', 'B')) {
  if ($g0.CodeHash -eq $Variants[$k].LiveHash) { $VarKey = $k; $GasState = 'fresh' }
  elseif ($g0.CodeHash -eq $Variants[$k].NewHash) { $VarKey = $k; $GasState = 'pushed' }
}
if ($VarKey -eq '') {
  Stop-Here ('The live Apps Script Code hash ' + $g0.CodeHash + ' is neither v3.9 (' + $Variants['A'].LiveHash.Substring(0, 12) + '...) nor v3.10 (' + $Variants['B'].LiveHash.Substring(0, 12) + '...), nor the v3.11 this release pushes. Someone changed the script by hand; nothing was pushed. Check it first.')
}
$V = $Variants[$VarKey]
if ($GasState -eq 'fresh') {
  if ($g0.Report -ne '') { Stop-Here ('The live Apps Script already has ' + (Split-Path -Leaf $g0.Report) + ' but its Code is still ' + $V.Live + '. Check by hand; nothing was pushed.') }
  Ok ('live Code is ' + $V.Live + ': variant ' + $VarKey + ' (CH-Cleaners-Checklist #' + $V.Pr + ' ' + $V.Branch + ' -> ' + $V.Base + ')')
} else {
  if ($g0.ReportHash -ne $ReportHash) { Stop-Here ('The live Code is the v3.11 of variant ' + $VarKey + ' but ReportEmail is missing or differs (hash ' + $g0.ReportHash + '). Check by hand.') }
  Ok ('live Code and ReportEmail are already the v3.11 of variant ' + $VarKey + ' (an earlier run pushed them)')
}
$GasBackup = Join-Path $RunDir 'gas-backup-before'
Copy-Item -LiteralPath $g0.Dir -Destination $GasBackup -Recurse
Ok ('backup of the live Apps Script files (HEAD, with .clasp.json): ' + $GasBackup)
$deps0 = Get-GasDeployments $g0.Dir 'step0'
if ($DeploymentId -eq '') {
  Info 'Deployments of this script (id, version, description):'
  Show-GasDeployments $deps0
  Info 'The right one is the web app deployment whose /exec URL is the GAS_SCRIPT_URL secret of submit-cleaning.'
  Info 'Lloyd can see that URL in the Supabase dashboard (Edge Functions > Secrets, GAS_SCRIPT_URL): the id is the part between /s/ and /exec.'
  Info 'Do not paste the secret anywhere; only the deployment id is needed. Run again with it:'
  Info ('  ' + $RerunBase + ' -ScriptId ' + $ScriptId + ' -DeploymentId <deployment id>')
  Stop-Here 'No -DeploymentId was given. Nothing was changed.'
}
$dep0 = Find-GasDeployment $deps0 $DeploymentId
if ($null -eq $dep0) { Show-GasDeployments $deps0; Stop-Here ('Deployment ' + $DeploymentId + ' is not a deployment of script ' + $ScriptId + ' (list above). Nothing was changed.') }
if ($dep0.Version -eq 'HEAD') { Stop-Here ('Deployment ' + $DeploymentId + ' serves HEAD (the test deployment), not a version. The web app deployment serves a numbered version; check the id. Nothing was changed.') }
if ($dep0.Version -notmatch '^\d+$') { Stop-Here ('Deployment ' + $DeploymentId + ' shows version ' + $dep0.Version + ', not a number. Nothing was changed.') }
$GasDeployed = ($GasState -eq 'pushed' -and $dep0.Desc.Contains($GasDesc))
$gs = Read-GasState $GasStateFile
$GasOldVersion = ''; $GasOldBackup = $GasBackup
if ($GasState -eq 'fresh') {
  $GasOldVersion = $dep0.Version
  Write-Utf8 $GasStateFile ("script_id=" + $ScriptId + "`ndeployment_id=" + $DeploymentId + "`nold_version=" + $GasOldVersion + "`nbackup=" + $GasBackup + "`nvariant=" + $VarKey + "`n")
  Ok ('web app deployment ' + $DeploymentId.Substring(0, 12) + '... serves version ' + $GasOldVersion + ' now (the rollback target, saved in ' + $GasStateFile + ')')
  # Information: files that differ between HEAD and the version the web app serves now (a push ships HEAD, so these go live too).
  $gv = Get-GasClone (Join-Path $GasDir ('deployed-v' + $GasOldVersion)) $GasOldVersion ('v' + $GasOldVersion)
  $hHead = Get-GasFileHashes $g0.Dir; $hDep = Get-GasFileHashes $gv.Dir
  $diff = @()
  foreach ($n in $hHead.Keys) { if (-not $hDep.ContainsKey($n) -or $hDep[$n] -ne $hHead[$n]) { $diff += $n } }
  foreach ($n in $hDep.Keys) { if (-not $hHead.ContainsKey($n)) { $diff += ($n + ' (only in version ' + $GasOldVersion + ')') } }
  if ($diff.Count -eq 0) { Ok ('HEAD matches version ' + $GasOldVersion + ' file for file: the push changes only Code and adds ReportEmail') }
  else { Warn ('HEAD differs from the served version ' + $GasOldVersion + ' in: ' + ($diff -join ', ') + '. The GASLIVE push ships HEAD, so these go live too.') }
} else {
  if ($gs.ContainsKey('old_version') -and $gs['deployment_id'] -eq $DeploymentId) { $GasOldVersion = $gs['old_version']; if ($gs.ContainsKey('backup')) { $GasOldBackup = $gs['backup'] } }
  if ($GasOldVersion -eq '') { Warn ('The version the web app served before v3.11 is not recorded in ' + $GasStateFile + '. For a rollback, read it from the Apps Script editor (Deploy > Manage deployments).') }
  if ($GasDeployed) { Ok ('web app deployment already serves version ' + $dep0.Version + ' (' + $GasDesc + ')') } else { Info ('web app deployment serves version ' + $dep0.Version + '; v3.11 is pushed but not deployed yet (step 6 does it)') }
}

# The Apps Script files on GitHub at the pinned heads and base commits, checked against the reviewed hashes (both variants).
$GhDir = Join-Path $GasDir 'github'
foreach ($k in @('A', 'B')) {
  $x = $Variants[$k]
  Save-GhFile $GasSlug 'Code.gs' $x.Head (Join-Path $GhDir ($k + '\Code.gs'))
  Save-GhFile $GasSlug 'ReportEmail.gs' $x.Head (Join-Path $GhDir ($k + '\ReportEmail.gs'))
  Save-GhFile $GasSlug 'Code.gs' $x.BaseSha (Join-Path $GhDir ($k + '-base\Code.gs'))
  if ((Get-LfHash (Join-Path $GhDir ($k + '\Code.gs'))) -ne $x.NewHash) { Stop-Here ('Code.gs at #' + $x.Pr + ' ' + $x.Head.Substring(0, 8) + ' does not hash to the reviewed ' + $x.NewHash + '.') }
  if ((Get-LfHash (Join-Path $GhDir ($k + '\ReportEmail.gs'))) -ne $ReportHash) { Stop-Here ('ReportEmail.gs at #' + $x.Pr + ' ' + $x.Head.Substring(0, 8) + ' does not hash to the reviewed ' + $ReportHash + '.') }
  if ((Get-LfHash (Join-Path $GhDir ($k + '-base\Code.gs'))) -ne $x.LiveHash) { Stop-Here ('Code.gs at ' + $x.Base + ' ' + $x.BaseSha.Substring(0, 8) + ' does not hash to the ' + $x.Live + ' hash ' + $x.LiveHash + '.') }
}
Ok 'GitHub Apps Script files: Code.gs and ReportEmail.gs of #2 and #3, and the v3.9 and v3.10 base Code.gs, all match the reviewed hashes'
$pGas = Get-Pr $GasSlug $V.Pr
$OtherKey = 'B'; if ($VarKey -eq 'B') { $OtherKey = 'A' }
$O = $Variants[$OtherKey]
$pGasOther = Get-Pr $GasSlug $O.Pr
$DoneGasPr = ($pGas.state -eq 'MERGED')
if ($pGas.state -eq 'CLOSED') { Stop-Here ('CH-Cleaners-Checklist #' + $V.Pr + ' (the variant the live script needs) is closed without merging.') }
if ($DoneGasPr -and -not $GasDeployed) { Stop-Here ('CH-Cleaners-Checklist #' + $V.Pr + ' is merged but the web app does not serve v3.11: the order was not followed. Check by hand.') }
if (-not $DoneGasPr) {
  if ($pGas.headRefOid -ne $V.Head) { Stop-Here ('CH-Cleaners-Checklist #' + $V.Pr + ' head moved to ' + $pGas.headRefOid + ' (reviewed: ' + $V.Head + '). Check it first.') }
  if ($pGas.baseRefName -ne $V.Base) { Stop-Here ('CH-Cleaners-Checklist #' + $V.Pr + ' targets ' + $pGas.baseRefName + ', expected ' + $V.Base + '.') }
  if ([string]$pGas.mergeable -eq 'CONFLICTING') { Stop-Here ('CH-Cleaners-Checklist #' + $V.Pr + ' has merge conflicts with ' + $V.Base + '.') }
  $null = Assert-PrChecks $pGas ('CH-Cleaners-Checklist #' + $V.Pr)
  $baseNow = ([string]((Invoke-Native -Label ('read ' + $V.Base + ' of CH-Cleaners-Checklist') -Exe 'gh' -ArgList @('api', ('repos/' + $GasSlug + '/branches/' + $V.Base), '--jq', '.commit.sha') -Capture).Out | Select-Object -First 1)).Trim()
  if ($baseNow -ne $V.BaseSha) { Warn ($V.Base + ' of CH-Cleaners-Checklist moved to ' + $baseNow.Substring(0, 8) + ' (reviewed base ' + $V.BaseSha.Substring(0, 8) + '). The merge after GASLIVE brings those commits in; the live script gets only the files checked here.') }
  Ok ('CH-Cleaners-Checklist #' + $V.Pr + ' open at the reviewed head ' + $V.Head.Substring(0, 8) + ', base ' + $V.Base)
} else { Ok ('CH-Cleaners-Checklist #' + $V.Pr + ' already merged') }
if ($pGasOther.state -eq 'MERGED') { Stop-Here ('CH-Cleaners-Checklist #' + $O.Pr + ' (the other variant) is merged. Only the variant that matches the live script may merge; check by hand.') }
Ok ('CH-Cleaners-Checklist #' + $O.Pr + ' (variant ' + $OtherKey + ', not used) is ' + $pGasOther.state.ToLower() + '; it is closed with a comment after GASLIVE')

# ---- Booking site repo, PRs, worktrees
if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
$p102 = Get-Pr $SiteSlug $Pr102; $p101 = Get-Pr $SiteSlug $Pr101
$Done102 = ($p102.state -eq 'MERGED'); $Done101 = ($p101.state -eq 'MERGED')
# A merged PR's branch may be deleted on GitHub, so it is fetched only while its PR is open (its merge commit is on its base).
$siteBranches = @('main', $SolBranch); if (-not $Done102) { $siteBranches += $Pr102Branch }; if (-not $Done101) { $siteBranches += $Pr101Branch }
$siteRefs = $siteBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
foreach ($pp in @(@($p102, 'Stay_At_CascadeGSC #102', 'main'), @($p101, 'Stay_At_CascadeGSC #101', $SolBranch))) {
  if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') }
  if ($pp[0].state -eq 'OPEN' -and $pp[0].baseRefName -ne $pp[2]) { Stop-Here ($pp[1] + ' targets ' + $pp[0].baseRefName + ', expected ' + $pp[2] + '.') }
}
if ($Done101 -and -not $Done102) { Stop-Here '#101 (submit-cleaning) is merged but #102 (the database files) is not: the order was not followed. Check by hand.' }
if (($GasState -eq 'pushed' -or $DoneGasPr) -and -not $Done101) { Stop-Here 'The Apps Script already has v3.11 but #101 (submit-cleaning) is not merged: the order was not followed. Check by hand.' }
if (-not $Done102) {
  $Head102State = Assert-Head $SiteRepo '#102' $p102.headRefOid $Pr102Head @($RecSubj)
  if ((Assert-PrChecks $p102 'Stay_At_CascadeGSC #102') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #102 shows no CI checks; Cascade CI (the database job) should have run on it.' }
  if ([string]$p102.mergeable -eq 'CONFLICTING') { Stop-Here 'Stay_At_CascadeGSC #102 has merge conflicts with main.' }
  Ok ('#102 open at ' + $p102.headRefOid.Substring(0, 8) + ' (' + $Head102State + '), CI green')
} else { Ok '#102 already merged' }
if (-not $Done101) {
  $null = Assert-Head $SiteRepo '#101' $p101.headRefOid $Pr101Head @()
  if ((Assert-PrChecks $p101 'Stay_At_CascadeGSC #101') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #101 shows no CI checks; deno check, deno test and Cascade CI should have run on it.' }
  if ([string]$p101.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #101 has merge conflicts with ' + $SolBranch + '.') }
  Ok ('#101 open at the reviewed head ' + $Pr101Head.Substring(0, 8) + ', CI green')
} else { Ok '#101 already merged' }

# Private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes). Your own checkouts are not touched.
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtSol = Join-Path $WtDir 'site-sol'
$script:WtSol0 = Join-Path $WtDir 'site-sol-before'
$dbRef = $p102.headRefOid; if ($Done102) { $dbRef = $p102.mergeCommit.oid }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtDb, $dbRef)
if (-not $Done101) { $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtFn, $Pr101Head) }
# The sol head before #101 (the function this release replaces, and its rollback target). On a resume after the merge: the merge's first parent.
$SolBase = $SolBefore
if ($Done101) { $SolBase = Git-Line $SiteRepo @('rev-parse', ([string]$p101.mergeCommit.oid + '^1')) }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtSol0, $SolBase)
Ok ('worktrees in ' + $WtDir)

$contract = Join-Path $script:WtDb ($ContractRel -replace '/', '\')
Push-Location $script:WtDb
try {
  $null = Invoke-Native -Label 'release contract validator (verify-expand-contract.mjs)' -Exe 'node' -ArgList @('scripts/migrations/verify-expand-contract.mjs', '--release', $ContractRel) -Capture
} finally { Pop-Location }
$c = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
if ((Get-Prop $c.migration_sha256 $Migration) -ne $MigSha256) { Stop-Here 'The contract does not pin the reviewed migration sha256.' }
$cPre = Get-Prop $c 'prechecks'; $cPreN = 0; if ($null -ne $cPre) { $cPreN = @($cPre).Count }
if ($cPreN -ne $ContractPrechecks) { Stop-Here ('The contract lists ' + $cPreN + ' prechecks, expected ' + $ContractPrechecks + ' (the prechecks of this release are in PRECHECKS.sql).') }
if (@($c.forward_verification).Count -ne $ForwardCount) { Stop-Here ('The contract lists ' + @($c.forward_verification).Count + ' forward checks, expected ' + $ForwardCount + '.') }
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #102'
$migFile = Join-Path $script:WtDb ('supabase\migrations\' + $Migration)
if ((Get-FileHash -LiteralPath $migFile -Algorithm SHA256).Hash.ToLower() -ne $MigSha256) { Stop-Here ('The migration file in the #102 worktree does not hash to the reviewed sha256 ' + $MigSha256 + '.') }
Ok ('contract valid, migration sha256 ' + $MigSha256.Substring(0, 12) + '... (file checked), ' + $ForwardCount + ' forward checks, source commit in #102')

# The function: live since the first cleaning release. Before this release it matches the sol branch head.
$live0 = Get-LiveFunctions
if (-not $live0.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not live. Check by hand.') }
$FnVersionBefore = [string]$live0[$Fn].version
if (-not [bool]$live0[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt OFF. It must stay ON (only signed-in staff may call it). Check by hand.') }
$FnDeployed = $false
if ($Done101) {
  $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolBefore)
  if (Test-InSync $WtSol $Fn 'step0-sol') { $FnDeployed = $true; Ok ($Fn + ' is live (v' + $FnVersionBefore + '), already in sync with ' + $SolBranch + ' ' + $SolBefore.Substring(0, 8) + ' (#101 merged and deployed earlier)') }
  elseif (Test-InSync $script:WtSol0 $Fn 'step0-before') { Ok ($Fn + ' is live (v' + $FnVersionBefore + '), in sync with the sol head before #101; #101 is merged, the deploy is still to do (step 5)') }
  else { Stop-Here ('#101 is merged but the live ' + $Fn + ' matches neither the sol head nor the version before #101. Check by hand.') }
} elseif (Test-InSync $script:WtSol0 $Fn 'step0-sol') {
  Ok ($Fn + ' is live (v' + $FnVersionBefore + '), verify_jwt on, in sync with ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' (the version this release replaces and the rollback target)')
} else {
  Stop-Here ($Fn + ' is live (v' + $FnVersionBefore + ') but does not match ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + '. Someone deployed it by hand; check first (the deploy lane).')
}
if (-not $Done101) {
  $mb = Git-Line $SiteRepo @('merge-base', $Pr101Head, $SolBefore)
  $null = Git -Repo $SiteRepo -GitArgs @('diff', '--quiet', $mb, $SolBefore, '--', 'supabase/functions/_shared', ('supabase/functions/' + $Fn)) -Label ('_shared or ' + $Fn + ' changed on ' + $SolBranch + ' since #101 branched: update #101 first')
  Ok ($SolBranch + ' has not changed _shared or ' + $Fn + ' since #101 branched (' + $mb.Substring(0, 8) + ')')
  $cfg = [IO.File]::ReadAllText((Join-Path $script:WtFn 'supabase\config.toml'))
  if ($cfg -notmatch ('(?ms)^\[functions\.' + [regex]::Escape($Fn) + '\]\s*\r?\nverify_jwt\s*=\s*true')) { Stop-Here ('#101 config.toml does not set [functions.' + $Fn + '] verify_jwt = true.') }
  Ok ('#101 config.toml sets verify_jwt = true for ' + $Fn)
}

# The function's secret NAMES (values are never read, printed or saved).
$have = Get-SecretNames
$missing = @($SecretNames | Where-Object { -not $have.ContainsKey($_) })
$have = $null
if ($missing.Count -gt 0) { Stop-Here ('Missing function secret (name): ' + ($missing -join ', ') + '. The report e-mail cannot reach the Apps Script without it. Nothing was changed.') }
Ok ('function secret set (name only, value not read): ' + ($SecretNames -join ', '))

$db = Get-DbState
Info ('database: ledger ' + $MigVersion + ' ' + $db['LEDGER'] + ', cleaning_report_rates_v1 ' + $db['RPCS'] + ', utility functions ' + $db['DEPS'] + ', utility_rates rows ' + $db['RATES'] + ', pgtap installed ' + $db['PGTAP'])
Info ('information only (not needed by this release): door ' + $DoorVersion + ' ' + $db['DOOR'] + ', staff names ' + $NamesVersion + ' ' + $db['NAMES'])
$Applied = ($db['LEDGER'] -eq 'true')
if ($Applied) {
  if ($db['RPCS'] -ne 'true') { Stop-Here ('The ledger has ' + $MigVersion + ' but cleaning_report_rates_v1 is missing: rolled back earlier? Check by hand.') }
  Ok 'the migration is already applied (steps 1 to 3 skip the apply and only re-run the forward checks)'
} else {
  if ($Done102 -or $Done101) { Stop-Here '#102 or #101 is merged but the migration is not in the ledger: the order was not followed. Check by hand.' }
  if ($db['RPCS'] -eq 'true') { Stop-Here ('cleaning_report_rates_v1 exists but the ledger has no ' + $MigVersion + ' row. Check by hand.') }
  if ($db['DEPS'] -ne 'true') { Stop-Here 'utility_rate_by_month_v1() or utility_billing_cfg_v1() is missing: the new function reads both. Check by hand.' }
  $rateRows = 0; [void][int]::TryParse([string]$db['RATES'], [ref]$rateRows)
  if ($rateRows -lt 1) { Stop-Here 'utility_rates has no row: the e-mail would have no electricity rate. Add the current rate on the admin page first.' }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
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
Say '3. Apply the migration (ledger row and forward checks), record the stamp on #102 (not merged here)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$rollbackSql = (To-BashPath (Join-Path $script:WtDb ($RollbackRel -replace '/', '\')))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRollback1 = ('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
$dbRollback2 = ('               (set first: $env:CASCADE_SSH_BIN=''' + $SshBin + '''; $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''. It drops cleaning_report_rates_v1 only. submit-cleaning then sends no costs and the e-mail leaves the cost lines out.)')
if (-not $Applied) {
  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info ('Applies ' + $Migration + ' to production in ONE transaction with its ledger row ' + $MigVersion + ', then runs the ' + $ForwardCount + ' forward checks.')
  Info 'It adds one read-only function, cleaning_report_rates_v1(), callable by service_role only (the edge functions), never by the apps.'
  Info 'It returns the electricity rate per month and the water and electric billing settings, for the utility cost in the report e-mail.'
  Info 'Nothing is replaced and no row is written. The live submit-cleaning does not call it yet.'
  Info ('After the apply it pushes one record commit (restore point and rehearsal evidence in the contract) to ' + $Pr102Branch + '. #102 is not merged here.')
  Confirm-Word 'APPLY' ('production: the Cascade database (adds cleaning_report_rates_v1), then the ' + $Pr102Branch + ' branch (record commit)')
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
if ($db3['RPCS'] -ne 'true') { Stop-Here 'cleaning_report_rates_v1 is missing after the apply.' }
Ok 'cleaning_report_rates_v1 exists'

# The record commit on #102 (made right after the apply, so a later stop cannot lose it).
if ($Done102) {
  Ok '#102 already merged (its record commit went with it)'
} else {
  $p102 = Get-Pr $SiteSlug $Pr102
  $top102 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p102.headRefOid)
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  if ($top102.StartsWith($RecSubj)) {
    Ok ('the record commit is already on #102 (' + $p102.headRefOid.Substring(0, 8) + ')')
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
    $head102 = Git-Line $script:WtDb @('rev-parse', 'HEAD')
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr102Branch))
    Add-Changed ('record commit ' + $head102.Substring(0, 8) + ' (restore point ' + $setName + ') pushed to ' + $Pr102Branch + ' (#102 not merged)')
  } else {
    Warn ('The migration was applied by an earlier run but its record commit is not on #102. Copy the stamped contract from that run''s worktree')
    Warn ('(the earlier run folder under ' + $WorkRoot + ', file wt\site-db\' + ($ContractRel -replace '/', '\') + '), commit it to ' + $Pr102Branch + ' with the subject "' + $RecSubj + '", then run again.')
    Stop-Here 'The record commit is missing on #102; #102 must not merge without it.'
  }
}

if ($db3['PGTAP'] -eq 'true') {
  Info ('pgTAP is installed in production. The suite (' + $TestPlan + ' assertions) adds one invented past rate inside one transaction and ROLLS BACK.')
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
Say '4. Merge #102 into main'
# ===========================================================================================================================
if (-not $Done102) {
  Info 'Merges #102 (migration, rollback, pgTAP and the contract with its record commit) into main. It changes no live site and nothing in production.'
  Confirm-Word 'MERGE' 'GitHub: merge Stay_At_CascadeGSC #102 into main'
  $p102 = Get-Pr $SiteSlug $Pr102
  if ($p102.baseRefName -ne 'main') { Stop-Here ('#102 now targets ' + $p102.baseRefName + ', expected main. Nothing was merged.') }
  $null = Assert-Head $SiteRepo '#102' $p102.headRefOid $Pr102Head @($RecSubj)
  $top102 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p102.headRefOid)
  if (-not $top102.StartsWith($RecSubj)) { Stop-Here ('#102 head ' + $p102.headRefOid.Substring(0, 8) + ' is not the record commit. #102 was not merged.') }
  $p102 = Merge-Pr $SiteSlug $Pr102 $p102.headRefOid
  Add-Changed ('#102 merged into main (merge commit ' + $p102.mergeCommit.oid.Substring(0, 8) + ')')
  $Done102 = $true
} else { Ok '#102 already merged' }

# ===========================================================================================================================
Say '5. Merge #101 into the sol branch, deploy submit-cleaning from it'
# ===========================================================================================================================
$fnRollback1 = ('Function:      cd "' + $script:WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --use-api   (the version before this release, ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ')')
if (-not $Done101 -or -not $FnDeployed) {
  if (-not $Applied) { Stop-Here 'The migration is not applied; the order is APPLY first, then DEPLOY. (Unreachable: step 3 stops first.)' }
  Info ('Merges #101 (head ' + $Pr101Head.Substring(0, 8) + ') into ' + $SolBranch + ' (merge commit, as the repo history does), then deploys ' + $Fn)
  Info ('(live v' + $FnVersionBefore + ') on ' + $ProjectRef + ' from the merged sol head with verify_jwt ON, and drift-checks it right after.')
  Info 'New: with each cleaning report the function also sends the checked meter facts (typed readings against the photos, photo dates,'
  Info 'repeated photos) and the stay''s utility use and estimated cost to the Apps Script (payload.verified). It waits at most 3 seconds'
  Info 'for those facts; on any failure it sends the report without them, so the e-mail goes out as before.'
  Info 'Unchanged: the cleaning record, the meter readings, the Telegram cards, and the Apps Script URL (GAS_SCRIPT_URL).'
  Info 'This script never calls the function.'
  $deployWhat = 'production: the edge function ' + $Fn + ' (update)'
  if (-not $Done101) { $deployWhat = 'GitHub: merge #101 into ' + $SolBranch + ', then ' + $deployWhat }
  Confirm-Word 'DEPLOY' $deployWhat
  Add-Rollback $fnRollback1
  if (-not $Done101) {
    $p101 = Get-Pr $SiteSlug $Pr101
    if ($p101.headRefOid -ne $Pr101Head) { Stop-Here ('#101 head moved to ' + $p101.headRefOid + ' (reviewed: ' + $Pr101Head + '). Nothing was merged or deployed.') }
    if ($p101.baseRefName -ne $SolBranch) { Stop-Here ('#101 now targets ' + $p101.baseRefName + ', expected ' + $SolBranch + '. Nothing was merged or deployed.') }
    $p101 = Merge-Pr $SiteSlug $Pr101 $Pr101Head
    Add-Changed ('#101 merged into ' + $SolBranch + ' (merge commit ' + $p101.mergeCommit.oid.Substring(0, 8) + ')')
    $Done101 = $true
  }
} else {
  Add-Rollback $fnRollback1
  Ok ('#101 already merged and ' + $Fn + ' already in sync with the sol head')
}
$Merge101 = [string]$p101.mergeCommit.oid
Add-Rollback ('Sol branch:    revert the #101 merge on ' + $SolBranch + ' (git revert -m 1 ' + $Merge101 + ') after the function is redeployed from the earlier version, so the drift check stays clean.')
$null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $SolBranch + ':refs/remotes/' + $SiteRemote + '/' + $SolBranch))
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $Merge101, $SolAfter) -Label ('the #101 merge is in ' + $SolBranch)
if (Test-Path -LiteralPath $WtSol) {
  $null = Git -Repo $WtSol -GitArgs @('checkout', '--detach', '--quiet', $SolAfter)
} else {
  $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter)
}
if (-not $FnDeployed -or $SolAfter -ne $SolBefore) {
  if (Test-InSync $WtSol $Fn 'pre') {
    Ok ($Fn + ' already matches ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + ' (an earlier run deployed it)')
  } else {
    if ($HaveDeno) {
      Push-Location $WtSol
      try { $null = Invoke-Native -Label ('deno check of ' + $Fn + ' (check-predeploy.mjs)') -Exe 'node' -ArgList @('scripts/check-predeploy.mjs', $Fn) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
      finally { Pop-Location }
      Ok ('deno check passes for ' + $Fn + ' at ' + $SolAfter.Substring(0, 8))
    } else { Ok ('deno check and deno test passed in #101 CI at ' + $Pr101Head.Substring(0, 8) + ' (checked green in step 0)') }
    Push-Location $WtSol
    try {
      $null = Invoke-Native -Label ('supabase functions deploy ' + $Fn) -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'deploy', $Fn, '--project-ref', $ProjectRef, '--use-api')
    } finally { Pop-Location }
    Add-Changed ($Fn + ' deployed from ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + ' (was v' + $FnVersionBefore + ')')
    if (-not (Test-InSync $WtSol $Fn 'post')) { Stop-Here ($Fn + ' is not in sync with ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + ' after its deploy (see logs\drift-post-' + $Fn + '.log).') }
    Ok ($Fn + ' live matches ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + ' byte for byte')
  }
}
$live1 = Get-LiveFunctions
if (-not $live1.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not listed after the deploy.') }
if (-not [bool]$live1[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt OFF. Redeploy it from the sol head without --no-verify-jwt before anything else.') }
$FnVersionAfter = [string]$live1[$Fn].version
Ok ($Fn + ' live v' + $FnVersionAfter + ' with verify_jwt on')

# ===========================================================================================================================
Say '6. Apps Script v3.11: push Code and ReportEmail, new version, web app deployment, then merge the GAS PR'
# ===========================================================================================================================
$gasRb1 = ('Apps Script:   cd "' + $GasOldBackup + '"; npx.cmd -y ' + $Clasp + ' deploy -i ' + $DeploymentId + ' -V ' + $GasOldVersion + '   (the web app serves version ' + $GasOldVersion + ' again, same URL; do this FIRST)')
$gasRb2 = ('               then, in the same folder: npx.cmd -y ' + $Clasp + ' push --force   (HEAD back to the files before v3.11, ReportEmail removed)')
if ($GasOldVersion -eq '') { $gasRb1 = ('Apps Script:   cd "' + $GasOldBackup + '"; npx.cmd -y ' + $Clasp + ' deploy -i ' + $DeploymentId + ' -V <the version before v3.11, see Deploy > Manage deployments>') }
if (-not $GasDeployed) {
  Info ('Live Apps Script: ' + $V.Live + ' (variant ' + $VarKey + '). Pushes Code and ReportEmail from CH-Cleaners-Checklist #' + $V.Pr + ' ' + $V.Head.Substring(0, 8))
  Info ('(hashes checked in step 0), keeps every other live file as it is, makes version "' + $GasDesc + '" and points the web app')
  Info ('deployment ' + $DeploymentId.Substring(0, 12) + '... at it (same /exec URL, so GAS_SCRIPT_URL does not change). It serves version ' + $dep0.Version + ' now.')
  Info 'The next cleaning report e-mail: Verifier box, the two meter photos side by side with the readings, and Utilities this booking'
  Info '(estimate). Any error in the new e-mail sends the classic e-mail instead.'
  Info ('Then merges CH-Cleaners-Checklist #' + $V.Pr + ' into ' + $V.Base + ' and closes #' + $O.Pr + ' (the ' + $O.Live + ' variant, not used) with a comment.')
  Confirm-Word 'GASLIVE' ('Google: the Apps Script web app (push, new version, deployment), then GitHub: merge CH-Cleaners-Checklist #' + $V.Pr + ', close #' + $O.Pr)
  Add-Rollback $gasRb1; Add-Rollback $gasRb2
  $g1 = Get-GasClone (Join-Path $GasDir 'push') '' 'push'
  if ($g1.CodeHash -eq $V.LiveHash -and $g1.Report -eq '') {
    if ($g1.Ext -ne $g0.Ext) { Stop-Here 'The Code file extension changed since step 0. Nothing was pushed; run again.' }
    $codeDst = $g1.Code; $repDst = Join-Path $g1.Dir ('ReportEmail.' + $g1.Ext)
    Copy-Item -LiteralPath (Join-Path $GhDir ($VarKey + '\Code.gs')) -Destination $codeDst -Force
    Copy-Item -LiteralPath (Join-Path $GhDir ($VarKey + '\ReportEmail.gs')) -Destination $repDst -Force
    if ((Get-LfHash $codeDst) -ne $V.NewHash -or (Get-LfHash $repDst) -ne $ReportHash) { Stop-Here 'The files written for the push do not hash to the reviewed v3.11. Nothing was pushed.' }
    $null = Invoke-Clasp -Label 'clasp push --force' -Dir $g1.Dir -ClaspArgs @('push', '--force') -Capture -LogFile (Join-Path $script:LogDir 'clasp-push.log')
    Add-Changed ('Apps Script HEAD: Code (' + $V.Live + ' to v3.11) and ReportEmail pushed; the web app still serves version ' + $dep0.Version + ' until the deployment step')
  } elseif ($g1.CodeHash -eq $V.NewHash -and $g1.ReportHash -eq $ReportHash) {
    Ok 'Code and ReportEmail are already the v3.11 files (an earlier run pushed them)'
  } else {
    Stop-Here ('The live Apps Script changed since step 0 (Code hash ' + $g1.CodeHash + '). Nothing was pushed. Check by hand.')
  }
  $g2 = Get-GasClone (Join-Path $GasDir 'after-push') '' 'after-push'
  if ($g2.CodeHash -ne $V.NewHash -or $g2.ReportHash -ne $ReportHash) { Stop-Here ('After the push the Apps Script HEAD does not read back as v3.11 (Code ' + $g2.CodeHash + ', ReportEmail ' + $g2.ReportHash + '). The web app still serves version ' + $dep0.Version + '.') }
  $hB = Get-GasFileHashes $GasBackup; $hA = Get-GasFileHashes $g2.Dir
  foreach ($n in $hB.Keys) {
    if ($n -eq (Split-Path -Leaf $g0.Code)) { continue }
    if (-not $hA.ContainsKey($n) -or $hA[$n] -ne $hB[$n]) { Stop-Here ('After the push the live file ' + $n + ' is not what it was before. The web app still serves version ' + $dep0.Version + '. Check by hand.') }
  }
  Ok 'Apps Script HEAD reads back as v3.11: Code and ReportEmail match the reviewed hashes, every other file unchanged'
  $vr = Invoke-Clasp -Label 'clasp version' -Dir $g2.Dir -ClaspArgs @('version', $GasDesc) -Capture -LogFile (Join-Path $script:LogDir 'clasp-version.log')
  $GasNewVersion = ''
  foreach ($l in @($vr.Out)) { if (([string]$l) -match 'Created version (\d+)') { $GasNewVersion = $Matches[1] } }
  if ($GasNewVersion -eq '') { Stop-Here 'clasp version did not report the new version number. The web app still serves the old version. See logs\clasp-version.log.' }
  Add-Changed ('Apps Script version ' + $GasNewVersion + ' "' + $GasDesc + '" made (not served yet)')
  $null = Invoke-Clasp -Label 'clasp deploy' -Dir $g2.Dir -ClaspArgs @('deploy', '-i', $DeploymentId, '-V', $GasNewVersion, '-d', $GasDesc) -Capture -LogFile (Join-Path $script:LogDir 'clasp-deploy.log')
  $deps1 = Get-GasDeployments $g2.Dir 'after-deploy'
  $dep1 = Find-GasDeployment $deps1 $DeploymentId
  if ($null -eq $dep1 -or $dep1.Version -ne $GasNewVersion) { Stop-Here ('The web app deployment does not show version ' + $GasNewVersion + ' after clasp deploy. See logs\clasp-deploy.log.') }
  Add-Changed ('web app deployment ' + $DeploymentId.Substring(0, 12) + '... serves version ' + $GasNewVersion + ' (was ' + $dep0.Version + '), same /exec URL')
  $GasDeployed = $true
} else {
  Add-Rollback $gasRb1; Add-Rollback $gasRb2
  $GasNewVersion = $dep0.Version
  Ok ('the web app already serves v3.11 (version ' + $GasNewVersion + ')')
}
if (-not $DoneGasPr) {
  $pGas = Get-Pr $GasSlug $V.Pr
  if ($pGas.headRefOid -ne $V.Head) { Stop-Here ('CH-Cleaners-Checklist #' + $V.Pr + ' head moved to ' + $pGas.headRefOid + ' (reviewed: ' + $V.Head + '). It was not merged; the web app already serves v3.11.') }
  $pGas = Merge-Pr $GasSlug $V.Pr $V.Head
  Add-Changed ('CH-Cleaners-Checklist #' + $V.Pr + ' merged into ' + $V.Base + ' (merge commit ' + $pGas.mergeCommit.oid.Substring(0, 8) + ')')
  $DoneGasPr = $true
} else { Ok ('CH-Cleaners-Checklist #' + $V.Pr + ' already merged') }
$pGasOther = Get-Pr $GasSlug $O.Pr
if ($pGasOther.state -eq 'OPEN') {
  $note = 'Not used: the live Apps Script was ' + $V.Live + ', so the release ' + (Get-Date -Format 'yyyy-MM-dd') + ' shipped variant ' + $VarKey + ' (#' + $V.Pr + ') as version ' + $GasNewVersion + '. Closed by the release script release/report-email.'
  $null = Invoke-Native -Label ('comment on CH-Cleaners-Checklist #' + $O.Pr) -Exe 'gh' -ArgList @('api', '-X', 'POST', ('repos/' + $GasSlug + '/issues/' + $O.Pr + '/comments'), '-f', ('body=' + $note)) -Capture
  $null = Invoke-Native -Label ('close CH-Cleaners-Checklist #' + $O.Pr) -Exe 'gh' -ArgList @('api', '-X', 'PATCH', ('repos/' + $GasSlug + '/pulls/' + $O.Pr), '-f', 'state=closed') -Capture
  Add-Changed ('CH-Cleaners-Checklist #' + $O.Pr + ' (variant ' + $OtherKey + ') closed with a comment')
} else { Ok ('CH-Cleaners-Checklist #' + $O.Pr + ' is already ' + $pGasOther.state.ToLower()) }
$MergeGas = [string]$pGas.mergeCommit.oid

# ===========================================================================================================================
Say '7. Full drift check (reported, not fixed)'
# ===========================================================================================================================
Info ('Full drift check of every live function against the sol head ' + $SolAfter.Substring(0, 8) + ' (about 8 minutes). Drift in other functions is not from this release.')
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
[void]$sum.Add('Cleaning report e-mail v2 (cleaning_report_rates_20270123, submit-cleaning report facts, Apps Script v3.11) - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $Migration + ' applied, ledger ' + $MigVersion + '; cleaning_report_rates_v1 present (service_role only)')
[void]$sum.Add('Edge function ' + $Fn + ': v' + $FnVersionBefore + ' to v' + $FnVersionAfter + ', verify_jwt on, in sync with sol ' + $SolAfter.Substring(0, 8) + ' (before ' + $SolBase.Substring(0, 8) + ')')
[void]$sum.Add('Apps Script ' + $ScriptId + ': variant ' + $VarKey + ' (' + $V.Live + ' to v3.11), web app deployment ' + $DeploymentId + ' serves version ' + $GasNewVersion + ' (before: ' + $GasOldVersion + ')')
[void]$sum.Add('Merges: #102 ' + [string]$p102.mergeCommit.oid + ', #101 ' + $Merge101 + ', CH-Cleaners-Checklist #' + $V.Pr + ' ' + $MergeGas + ' (#' + $O.Pr + ' closed)')
[void]$sum.Add('Drift check of every live function against sol ' + $SolAfter.Substring(0, 8) + ': ' + $(if ($DriftClean) { 'clean' } else { 'differences (listed on screen and in the transcript; not from this release)' }))
[void]$sum.Add('Not in this release: cascade-staff #42 (it rides the next Staff version).')
[void]$sum.Add('')
[void]$sum.Add('Check by hand (Lloyd, on the phone, after the next cleaning report is submitted):')
[void]$sum.Add('  1. The report e-mail opens with the Verifier box (photo checks, photo dates, repeated photos).')
[void]$sum.Add('  2. The two meter photos sit side by side, small, with the typed reading, the last reading and the check under each.')
[void]$sum.Add('  3. Utilities this booking (estimate): use, estimated cost and subtotal, water split per night.')
[void]$sum.Add('  4. Each section shows up to three thumbnails that open full size in Drive; the meter photos are attached at full size.')
[void]$sum.Add('  If the new e-mail fails, the classic e-mail arrives instead: the report is never lost. Tell the report e-mail thread if that happens.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; to undo everything: Apps Script, then function, then database):')
[void]$sum.Add('  Apps Script back to version ' + $GasOldVersion + ' (same URL), then HEAD back to the files before v3.11:')
[void]$sum.Add('             cd "' + $GasOldBackup + '"')
[void]$sum.Add('             npx.cmd -y ' + $Clasp + ' deploy -i ' + $DeploymentId + ' -V ' + $GasOldVersion)
[void]$sum.Add('             npx.cmd -y ' + $Clasp + ' push --force')
[void]$sum.Add('             then revert the merge of CH-Cleaners-Checklist #' + $V.Pr + ' on ' + $V.Base + ' (git revert -m 1 ' + $MergeGas + ') so the repo matches.')
[void]$sum.Add('  Function back to the version before this release (' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + '):')
[void]$sum.Add('             cd "' + $script:WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --use-api')
[void]$sum.Add('             then revert the #101 merge on the sol branch (git revert -m 1 ' + $Merge101 + ') so the drift check stays clean.')
[void]$sum.Add('  Database (SQL rollback file ' + $RollbackRel + '):')
[void]$sum.Add('             first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''')
[void]$sum.Add('             & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
[void]$sum.Add('             It drops cleaning_report_rates_v1 (one transaction). submit-cleaning then sends no costs and the e-mail leaves the cost')
[void]$sum.Add('             lines out. Delete the ledger row ' + $MigVersion + ' only if the migration is to be applied again later.')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
[void]$sum.Add('Apps Script backup of the files before v3.11: ' + $GasOldBackup)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
