# Release-CleaningAlertSig.ps1
# Production release of the missed-cleaning-alert cron-signature fix (cleaning_alert_cron_sig_20270118). Windows PowerShell 5.1.
# missed-cleaning-alert was open to any POST (each call can send OPS Telegram alerts and open Follow-ups tasks). v5 requires the
# x-cascade-cron-secret header (CASCADE_CRON_SHARED_SECRET, fails closed), and its pg_cron job learns to send it from Vault.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/cleaning-alert-sig):
#   git fetch origin "+refs/heads/release/*:refs/remotes/origin/release/*"
#   powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\cleaning-alert-sig\Release-CleaningAlertSig.ps1"
#   where "..." is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql is in the same folder as this script. The Stay_At_CascadeGSC clone is found from this script's own checkout.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"
#
# What ships (both PRs reviewed before this script was written, heads pinned below):
#   Stay_At_CascadeGSC #94  claude/cleaning-alert-cron-sig-sql -> main                         migration 20270118000000 (re-points
#                                                                                                the pg_cron job), rollback, pgTAP (8), contract
#   Stay_At_CascadeGSC #93  claude/cleaning-alert-cron-sig     -> codex/cascade-waves-0-1-sol   missed-cleaning-alert v5 (the live source):
#                                                                                                the cron gate plus a no-op {"probe":true} answer
# Both stack on the stay-times-fees release (#91 into main, #92 into sol), which must be finished first: step 0 checks it.
#
# Steps (stops at the first failure):
#   0. Read-only: tools, repos, the stay-times-fees release is done (#91 and #92 merged, ledger 20270117000000, missed-cleaning-alert
#      live = the sol head), #93 and #94 heads and CI, release contract, the edge secret CASCADE_CRON_SHARED_SECRET is set,
#      database and cron state, PRECHECKS.sql.
#   1. Encrypted backup and restore proof (the contract needs a restore point under one hour old). No rehearsal copy: the copy has
#      no pg_cron, so the migration skips there; the forward checks on production are the proof (as for cron_secret_three_jobs).
#   2. Apply the migration in one transaction with its ledger row and 4 forward checks; the job now sends the header (the live
#      function ignores it). Push the record commit to #94. Optional pgTAP in production.                  [types APPLY, TEST or SKIP]
#   3. Deploy missed-cleaning-alert v5 from #93 (drift-checked).                                             [types DEPLOY]
#   4. Live checks: ONE plain POST with no header and no body must get 401 unauthorized; then ONE signed probe sent the way the
#      job sends its call (net.http_post from the database, header read from Vault inside SQL, body {"probe":true}) must get
#      200 {"ok":true,"probe":true}. If the probe gets anything else (401 = the Edge and Vault secrets differ, or no answer), the
#      script redeploys the #92 build of the function by itself and stops. Runs again on a re-run, also when already merged.
#   5. Merge #93 into the sol branch, then drift check against the merged sol head.                       [types MERGE]
#   6. Merge #94 into main (the migration line matches the ledger).                                          [types MERGE]
#   7. Drift check of every live function (reported, not fixed).
# Ends with a summary and the exact rollback commands for each part (also saved in the run folder).
#
# Order: the job must send the header BEFORE the function demands it. Sending it to the old function is harmless; the new function
# without it is a 401 and no alert. So the database goes first and a rollback undoes the function first.
# The only signed call the script makes is the probe (v5 answers it before any database, heartbeat, RPC or Telegram call); it is
# sent only after the drift check proved the live function is #93. The secret never leaves the database and is never printed.
# The first real signed run is the 00:00 UTC (08:00 Manila) job after the release: the summary gives the read-only SQL to check it.
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: an applied migration (ledger row), a pushed record commit, a function already in sync with #93
# and merged PRs are detected and skipped.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own bash
# runners read them; the Vault secret is read only inside the probe's SQL and never returned; the Supabase CLI uses the stored login.

param(
  # Your clone of github.com/cascadereservations-del/Stay_At_CascadeGSC. Empty: the checkout this script runs from, else found
  # by its GitHub remote in the usual folders.
  [string]$SiteRepoPath = '',
  # Supabase project ref (scripts/check-deploy-drift.mjs PROJECT_REF on the sol branch).
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  # Git Bash, SSH, backup root and secret folder (same as the stay-times-fees release).
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  # fill-restore-point.mjs writes the newest C:/Cascade-Backups set into the contract, so keep this default unless that script changes.
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here).
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$PrecheckFile = '',
  # Worktrees, SQL wrappers and logs for this run. Default: the folder cascade-release-cleaning-sig in %TEMP%, one subfolder per run.
  [string]$WorkRoot = '',
  # Supabase CLI through npx, with --use-api (no Docker on the laptop), as check-deploy-drift.mjs does.
  [string]$SupabaseCli = 'supabase@latest'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# ---- pinned release facts (from the reviewed PRs, 2026-12-18) -------------------------------------------------------------
$SiteSlug    = 'cascadereservations-del/Stay_At_CascadeGSC'
$SolBranch   = 'codex/cascade-waves-0-1-sol'
$Pr91 = 91; $Pr91Branch = 'claude/stay-times-fees'
$Pr92 = 92; $Pr92Branch = 'claude/stay-times-fees-sol';         $Pr92Head = '4ad2339b058298d5acc330fd58399bc59082faf9'
$Pr93 = 93; $Pr93Branch = 'claude/cleaning-alert-cron-sig';     $Pr93Head = '64435d194dbb643104d8375c55febeaa0f4ad5b3'
$Pr94 = 94; $Pr94Branch = 'claude/cleaning-alert-cron-sig-sql'; $Pr94Head = 'b8752318a9fdeaa5370c893c6a8cf43ecd247b2e'
$Migration    = '20270118000000_cleaning_alert_cron_sig.sql'
$MigVersion   = '20270118000000'
$PrevVersion  = '20270117000000'
$MigSha256    = '9ba1e189f2744aeb9873e9af757552fa53247934a2f9ac28a307f6e1055bdacc'
$ContractRel  = 'supabase/releases/cleaning_alert_cron_sig_20270118.release.json'
$TestRel      = 'supabase/tests/database/cleaning_alert_cron_sig.sql'
$TestPlan     = 8
$ForwardCount = 4
$RollbackRel  = 'supabase/rollbacks/20270118_cleaning_alert_cron_sig.sql'
$PrecheckRows = 10
$Fn = 'missed-cleaning-alert'
# The files #93 changes on top of #92's head; nothing else may differ.
$Pr93Files = @(
  '.github/workflows/cascade-ci.yml', 'docs/architecture/edge-auth-manifest.json', 'docs/runbooks/heartbeat-stale.md',
  'supabase/functions/missed-cleaning-alert/auth.test.ts', 'supabase/functions/missed-cleaning-alert/index.ts',
  'tests/security/endpoint-boundaries.test.mjs')
$GateText = "cronAuthFailure(req, Deno.env.get('CASCADE_CRON_SHARED_SECRET'))"
$ProbeText = 'await probeKind(req)'
$RecSubj = 'Record: cleaning alert cron sig release applied'

# ---- output and stopping --------------------------------------------------------------------------------------------------
$script:Changed = New-Object System.Collections.ArrayList
$script:RollbackFn = New-Object System.Collections.ArrayList
$script:RollbackDb = New-Object System.Collections.ArrayList
$script:Transcript = $false
function Say([string]$t) { Write-Host ''; Write-Host ('== ' + $t) -ForegroundColor Cyan }
function Ok([string]$t) { Write-Host ('   OK    ' + $t) -ForegroundColor Green }
function Info([string]$t) { Write-Host ('   ' + $t) }
function Warn([string]$t) { Write-Host ('   WARN  ' + $t) -ForegroundColor Yellow }
function Add-Changed([string]$t) { [void]$script:Changed.Add($t); Write-Host ('   DONE  ' + $t) -ForegroundColor Green }
# Two groups, printed function first: undo the function before the database, or the job gets 401.
function Add-Rollback([string]$t, [string]$group = 'db') {
  $list = $script:RollbackDb; if ($group -eq 'fn') { $list = $script:RollbackFn }
  if (-not $list.Contains($t)) { [void]$list.Add($t) }
}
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
  if (($script:RollbackFn.Count + $script:RollbackDb.Count) -gt 0) {
    Write-Host ''
    Write-Host 'Rollback for what was changed (run only if you want to undo it; the function lines FIRST, then the database lines):' -ForegroundColor Yellow
    foreach ($l in $script:RollbackFn) { Write-Host ('   ' + $l) }
    foreach ($l in $script:RollbackDb) { Write-Host ('   ' + $l) }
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
# Database and cron state, read-only. The Vault secret is only measured, never selected.
function Get-DbState {
  $sql = @'
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'LEDGER=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270118000000')::text;
select 'PREV=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270117000000')::text;
select 'CRON=' || (to_regclass('cron.job') is not null and to_regnamespace('net') is not null and to_regclass('vault.decrypted_secrets') is not null)::text;
select 'VAULT=' || coalesce((select count(*) = 1 and bool_and(length(decrypted_secret) > 0) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret'), false)::text;
select 'JOBS=' || count(*)::text from cron.job where command like '%/functions/v1/missed-cleaning-alert%';
select 'SIGNED=' || coalesce(bool_and(command like '%x-cascade-cron-secret%' and command like '%cascade_cron_shared_secret%'), false)::text from cron.job where command like '%/functions/v1/missed-cleaning-alert%';
select 'ACTIVE=' || coalesce(bool_and(active), false)::text from cron.job where command like '%/functions/v1/missed-cleaning-alert%';
select 'JOB=' || coalesce(string_agg('jobid ' || jobid || ' ' || coalesce(jobname, '(no name)') || ' at ' || schedule, '; '), 'none') from cron.job where command like '%/functions/v1/missed-cleaning-alert%';
select 'PGTAP=' || exists (select 1 from pg_extension where extname = 'pgtap')::text;
rollback;
'@
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'PREV', 'CRON', 'VAULT', 'JOBS', 'SIGNED', 'ACTIVE', 'JOB', 'PGTAP')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|PREV|CRON|VAULT|JOBS|SIGNED|ACTIVE|JOB|PGTAP)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the release/cleaning-alert-sig branch, next to this script.') }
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
# True when the Edge project lists the secret NAME (supabase secrets list shows names and digests, never values; nothing is logged).
function Test-EdgeSecretSet([string]$secretName) {
  $sl = Invoke-Native -Label ('supabase secrets list (CLI not signed in? run: npx.cmd ' + $SupabaseCli + ' login)') -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'secrets', 'list', '--project-ref', $ProjectRef) -Capture
  return (@($sl.Out | Where-Object { ([string]$_) -match ('(^|[\s|])' + [regex]::Escape($secretName) + '([\s|]|$)') }).Count -ge 1)
}
# Drift check of one function against the HEAD of the given worktree. True when it reports "in sync".
function Test-InSync([string]$wt, [string]$fn, [string]$tag) {
  Push-Location $wt
  try {
    $d = Invoke-Native -Label ('drift check of ' + $fn) -Exe 'node' -ArgList @('scripts/check-deploy-drift.mjs', '--only', $fn) -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir ('drift-' + $tag + '-' + $fn + '.log'))
  } finally { Pop-Location }
  return (@($d.Out | Where-Object { ([string]$_) -match ('^\s*' + [regex]::Escape($fn) + '\s+in sync') }).Count -eq 1)
}
# ONE plain POST to the function: no Authorization, no apikey, no cron header, no body. Returns the HTTP status (0 = no answer).
# Call it ONLY when the live function is proven to be #93 (v5) (it refuses before doing anything); the old function would run.
function Invoke-UnsignedPost([string]$url) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $res = @{ Status = 0; Body = '' }
  try {
    $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -TimeoutSec 60 -MaximumRedirection 0
    $res.Status = [int]$r.StatusCode; $res.Body = [string]$r.Content
  } catch [System.Net.WebException] {
    $resp = $_.Exception.Response
    if ($null -ne $resp) {
      $res.Status = [int]$resp.StatusCode
      try { $sr = New-Object IO.StreamReader($resp.GetResponseStream()); $res.Body = $sr.ReadToEnd(); $sr.Close() } catch { }
    } else { $res.Body = [string]$_.Exception.Message }
  } catch {
    $res.Body = [string]$_.Exception.Message
  }
  return $res
}

# ONE signed probe, sent the way the pg_cron job sends its call: net.http_post from inside the database, url and Authorization
# taken from the job's own command (as the migration reads them), x-cascade-cron-secret read from Vault inside the SQL, body
# {"probe":true}. The secret and the Authorization never leave the database and are never printed; only the status code and
# whether the answer is the probe answer come back. Not read-only: pg_net queues the request and sends it after the commit
# (psql autocommit), then the script waits up to 75 s for net._http_response. Call it ONLY when the live function is proven #93.
function Invoke-SignedProbe([string]$url) {
  $sql = @'
\pset format unaligned
\pset tuples_only on
\pset footer off
set statement_timeout = '120s';
select net.http_post(
    url     := j.url,
    headers := jsonb_strip_nulls(jsonb_build_object(
                 'Content-Type', 'application/json',
                 'Authorization', j.auth,
                 'x-cascade-cron-secret', s.secret)),
    body    := '{"probe":true}'::jsonb,
    timeout_milliseconds := 60000
  ) as probe_id
from (
  select coalesce(substring(command from $re$url\s*:=\s*'(https://[^']*/functions/v1/missed-cleaning-alert[^']*)'$re$), '__FN_URL__') as url,
         coalesce(substring(command from $re$'Authorization'\s*,\s*'([^']+)'$re$),
                  substring(command from $re$"Authorization"\s*:\s*"([^"]+)"$re$)) as auth
  from cron.job where command like '%/functions/v1/missed-cleaning-alert%'
) j
cross join (select decrypted_secret as secret from vault.decrypted_secrets
            where name = 'cascade_cron_shared_secret' and length(decrypted_secret) > 0) s
where (select count(*) from cron.job where command like '%/functions/v1/missed-cleaning-alert%') = 1
  and (select count(*) from vault.decrypted_secrets where name = 'cascade_cron_shared_secret') = 1
  and j.url like '__FN_URL__%'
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
select 'PROBE_ANSWER=' || coalesce((select (coalesce(content, '') like '%"probe":true%')::text from net._http_response where id = current_setting('cascade.probe_id')::bigint), 'false');
select 'PROBE_TIMED_OUT=' || coalesce((select coalesce(timed_out, false)::text from net._http_response where id = current_setting('cascade.probe_id')::bigint), 'no-response');
'@
  $r = Invoke-ProdSql 'signed-probe' ($sql.Replace('__FN_URL__', $url)) @(0..255)
  $res = @{ Sent = $false; Status = 'none'; Answer = $false; TimedOut = 'no-response'; Code = $r.Code }
  foreach ($l in @($r.Out)) {
    $t = ([string]$l).Trim()
    if ($t -eq 'PROBE_SENT=true') { $res.Sent = $true }
    if ($t -match '^PROBE_STATUS=(\d{3}|none)$') { $res.Status = $Matches[1] }
    if ($t -eq 'PROBE_ANSWER=true') { $res.Answer = $true }
    if ($t -match '^PROBE_TIMED_OUT=(true|false|no-response)$') { $res.TimedOut = $Matches[1] }
  }
  return $res
}

# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-cleaning-sig' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

# deno is optional: #93's GitHub CI (Functions type-check and Cascade CI, which now runs missed-cleaning-alert's tests) checked the
# function at its pinned head, and step 0 stops unless that CI is green. With deno on this laptop the type-check also runs locally.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from #93 CI instead (checked green below).' }
foreach ($t in @('git.exe', 'gh.exe', 'node.exe', 'npx.cmd')) {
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
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql was not found at ' + $PrecheckFile + '. It belongs next to this script (release/cleaning-alert-sig); or pass -PrecheckFile.') }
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

if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
Info ('Stay_At_CascadeGSC clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
$siteRefs = @('main', $SolBranch, $Pr93Branch, $Pr94Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$siteRefs += ('+refs/heads/release/*:refs/remotes/' + $SiteRemote + '/release/*')
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)

# -- the stay-times-fees release must be finished: #91 and #92 merged (checked here), its ledger row and the live function (below).
$p91 = Get-Pr $SiteSlug $Pr91; $p92 = Get-Pr $SiteSlug $Pr92
if ($p91.state -ne 'MERGED' -or $p92.state -ne 'MERGED') {
  Stop-Here ('The stay-times-fees release is not finished (#91 ' + $p91.state + ', #92 ' + $p92.state + '). Run release/stay-times-fees first; this release builds on it.')
}
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $Pr92Head, $SolBefore) -Label ('#92 (' + $Pr92Head.Substring(0, 8) + ') is in ' + $SolBranch)
Ok ('stay-times-fees: #91 and #92 merged; ' + $SolBranch + ' is at ' + $SolBefore.Substring(0, 8) + ' and contains #92')

$p93 = Get-Pr $SiteSlug $Pr93; $p94 = Get-Pr $SiteSlug $Pr94
$Done93 = ($p93.state -eq 'MERGED'); $Done94 = ($p94.state -eq 'MERGED')
foreach ($pp in @(@($p93, 'Stay_At_CascadeGSC #93', $SolBranch), @($p94, 'Stay_At_CascadeGSC #94', 'main'))) {
  if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') }
  if ($pp[0].state -eq 'OPEN' -and $pp[0].baseRefName -ne $pp[2]) { Stop-Here ($pp[1] + ' targets ' + $pp[0].baseRefName + ', expected ' + $pp[2] + '.') }
}
if ($Done94 -and -not $Done93) { Stop-Here '#94 is merged but #93 is not: the order was not followed. Check by hand.' }
if (-not $Done93) {
  $null = Assert-Head $SiteRepo '#93' $p93.headRefOid $Pr93Head @()
  if ((Assert-PrChecks $p93 'Stay_At_CascadeGSC #93') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #93 shows no CI checks; Functions type-check and Cascade CI should have run on it.' }
  if ([string]$p93.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #93 has merge conflicts with ' + $SolBranch + '.') }
  Ok ('#93 open at the reviewed head ' + $Pr93Head.Substring(0, 8) + ', CI green')
} else { Ok '#93 already merged' }
if (-not $Done94) {
  $Head94State = Assert-Head $SiteRepo '#94' $p94.headRefOid $Pr94Head @($RecSubj)
  if ((Assert-PrChecks $p94 'Stay_At_CascadeGSC #94') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #94 shows no CI checks; Cascade CI should have run on it.' }
  if ([string]$p94.mergeable -eq 'CONFLICTING') { Stop-Here 'Stay_At_CascadeGSC #94 has merge conflicts with main.' }
  Ok ('#94 open at ' + $p94.headRefOid.Substring(0, 8) + ' (' + $Head94State + '), CI green')
} else { Ok '#94 already merged' }
# #93 must change exactly its six files on top of #92, and the function must not have moved on sol since #92.
$d93 = @((Git -Repo $SiteRepo -GitArgs @('diff', '--name-only', $Pr92Head, $Pr93Head) -Capture).Out | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() } | Sort-Object)
if ((($d93) -join ',') -ne ((@($Pr93Files | Sort-Object)) -join ',')) { Stop-Here ('#93 changes other files than the reviewed six on top of #92: ' + ($d93 -join ', ')) }
# Once #93 is merged (a re-run), sol must hold #93's function, not #92's.
$solBase = $Pr92Head; $solBaseName = '#92'
if ($Done93) { $solBase = $Pr93Head; $solBaseName = '#93' }
$null = Git -Repo $SiteRepo -GitArgs @('diff', '--quiet', $solBase, $SolBefore, '--', 'supabase/functions/_shared', ('supabase/functions/' + $Fn)) -Label ($Fn + ' or _shared changed on ' + $SolBranch + ' after ' + $solBaseName + ': rebase #93 first')
Ok ('#93 changes only its six files on top of #92, and ' + $Fn + ' / _shared on ' + $SolBranch + ' are as in ' + $solBaseName)

# Private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes). Your own checkouts are not touched.
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtSol0 = Join-Path $WtDir 'site-sol-before'; $WtSol = Join-Path $WtDir 'site-sol'
$dbRef = $p94.headRefOid; if ($Done94) { $dbRef = $p94.mergeCommit.oid }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtDb, $dbRef)
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtFn, $Pr93Head)
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol0, $SolBefore)
Ok ('worktrees in ' + $WtDir)
$fnSrc = [IO.File]::ReadAllText((Join-Path $script:WtFn ('supabase\functions\' + $Fn + '\index.ts')))
if (-not $fnSrc.Contains($GateText)) { Stop-Here ('#93 ' + $Fn + '/index.ts does not carry the cron gate.') }
if ($fnSrc.IndexOf($ProbeText) -lt $fnSrc.IndexOf($GateText)) { Stop-Here ('#93 ' + $Fn + '/index.ts has no probe after the cron gate; the signed probe in step 4 would run the real job.') }
Ok ('#93 ' + $Fn + ' carries the cron gate (cronAuthFailure with CASCADE_CRON_SHARED_SECRET) and the no-op probe after it')

$contract = Join-Path $script:WtDb ($ContractRel -replace '/', '\')
Push-Location $script:WtDb
try {
  $null = Invoke-Native -Label 'release contract validator (verify-expand-contract.mjs)' -Exe 'node' -ArgList @('scripts/migrations/verify-expand-contract.mjs', '--release', $ContractRel) -Capture
} finally { Pop-Location }
$c = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
if ((Get-Prop $c.migration_sha256 $Migration) -ne $MigSha256) { Stop-Here 'The contract does not pin the reviewed migration sha256.' }
if (@($c.forward_verification).Count -ne $ForwardCount) { Stop-Here ('The contract lists ' + @($c.forward_verification).Count + ' forward checks, expected ' + $ForwardCount + '.') }
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #94'
Ok ('contract valid, migration sha256 ' + $MigSha256.Substring(0, 12) + '..., ' + $ForwardCount + ' forward checks, source commit in #94')

$live0 = Get-LiveFunctions
if (-not $live0.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not deployed in ' + $ProjectRef + '. Check the project ref.') }
$VersionBefore = [string]$live0[$Fn].version
if ([bool]$live0[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt on; this release deploys it with verify_jwt off (the baseline). Check first.') }
Ok ($Fn + ' is live, v' + $VersionBefore + ', verify_jwt off (CLI signed in)')
if (-not (Test-EdgeSecretSet 'CASCADE_CRON_SHARED_SECRET')) { Stop-Here 'The Edge project does not list the secret CASCADE_CRON_SHARED_SECRET: v5 would refuse every call. It is the owner''s to set; nothing was changed.' }
Ok 'the Edge project has the secret CASCADE_CRON_SHARED_SECRET (name only; release-expired-holds and others already read it)'

$FnLiveIs93 = Test-InSync $script:WtFn $Fn 'pre93'
$db = Get-DbState
Info ('database: ledger ' + $MigVersion + ' ' + $db['LEDGER'] + ', stay-times-fees ledger ' + $PrevVersion + ' ' + $db['PREV'] + ', pg_cron/pg_net/vault ' + $db['CRON'] + ', pgtap installed ' + $db['PGTAP'])
Info ('cron: ' + $db['JOBS'] + ' job(s) call ' + $Fn + ' (' + $db['JOB'] + '), active ' + $db['ACTIVE'] + ', sends the secret ' + $db['SIGNED'] + '; Vault secret present ' + $db['VAULT'])
if ($db['PREV'] -ne 'true') { Stop-Here ('The stay-times-fees ledger row ' + $PrevVersion + ' is not in production: that release is not finished.') }
if ($db['CRON'] -ne 'true') { Stop-Here 'pg_cron, pg_net or vault is missing in production. Check by hand.' }
if ($db['VAULT'] -ne 'true') { Stop-Here 'The Vault secret cascade_cron_shared_secret is missing or empty. It is the owner''s to set; nothing was changed.' }
if ($db['JOBS'] -ne '1') { Stop-Here ('Expected exactly one pg_cron job calling ' + $Fn + ', found ' + $db['JOBS'] + '. Read cron.job first.') }
if ($FnLiveIs93 -and $db['SIGNED'] -ne 'true') { Stop-Here ($Fn + ' v5 is live but its job sends no secret: every run is a 401 and no alert. Roll the function back (or apply the migration) now; check by hand.') }
$Applied = ($db['LEDGER'] -eq 'true')
if ($Applied) {
  if ($db['SIGNED'] -ne 'true') { Stop-Here ('The ledger has ' + $MigVersion + ' but the job sends no secret: rolled back earlier? Check by hand.') }
  Ok 'the migration is already applied (steps 1 and 2 skip the apply and only re-run the forward checks)'
} else {
  if ($Done93) { Stop-Here '#93 is merged (v5) but the migration is not in the ledger: the order was not followed. Check by hand.' }
  if ($FnLiveIs93) { Stop-Here ($Fn + ' v5 is live but the migration is not applied: the order was not followed. Check by hand.') }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
}
if ($FnLiveIs93) {
  Ok ($Fn + ' already matches #93 (an earlier run deployed it)')
} elseif ($Done93) {
  # A re-run after #93 merged and a later probe failed put the #92 build back: accept exactly that state, so step 3 redeploys v5.
  $WtFn92 = Join-Path $WtDir 'site-fn-92'
  $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtFn92, $Pr92Head)
  if (-not (Test-InSync $WtFn92 $Fn 'fn-92')) { Stop-Here ($Fn + ' live is neither #93 nor the #92 build while #93 is merged (see logs\drift-fn-92-' + $Fn + '.log). Check first.') }
  Ok ($Fn + ' live (v' + $VersionBefore + ') is the #92 build (put back after an earlier probe failed); #93 is merged, so step 3 deploys v5 again')
} else {
  if (-not (Test-InSync $WtSol0 $Fn 'sol-before')) { Stop-Here ($Fn + ' live is not the ' + $SolBranch + ' head ' + $SolBefore.Substring(0, 8) + ' (see logs\drift-sol-before-' + $Fn + '.log): the stay-times-fees deploy is not finished, or something else changed it. Check first.') }
  Ok ($Fn + ' live (v' + $VersionBefore + ') matches ' + $SolBranch + ' ' + $SolBefore.Substring(0, 8) + ' (the stay-times-fees build, the rollback target)')
}
Ok 'step 0 finished: nothing has been changed yet'

# ===========================================================================================================================
Say '1. Backup and restore proof (production is only read)'
# ===========================================================================================================================
$setName = ''
if ($Applied) {
  Ok 'skipped: the migration is already applied'
} else {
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
  Info 'No rehearsal copy: a restored copy has no pg_cron, so the migration only skips there. It was rehearsed on a scratch'
  Info 'Postgres with stub cron/net/vault (see #94); on production the 4 forward checks right after the apply are the proof.'
}

# ===========================================================================================================================
Say '2. Apply the migration (ledger row and forward checks), record the stamp on #94 (merged in step 6)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$rollbackSql = (To-BashPath (Join-Path $script:WtDb ($RollbackRel -replace '/', '\')))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRollback1 = ('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
$dbRollback2 = ('               (set first: $env:CASCADE_SSH_BIN=''' + $SshBin + '''; $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''. Usually NOT needed: the old function ignores the header. Roll the function back FIRST, or the job gets 401.)')
if (-not $Applied) {
  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the_job_sends_the_vault_secret should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info ('Applies ' + $Migration + ' to production in ONE transaction with its ledger row ' + $MigVersion + ', then runs the ' + $ForwardCount + ' forward checks.')
  Info ('It changes only the command of the pg_cron job that calls ' + $Fn + ' (' + $db['JOB'] + '): the call also sends x-cascade-cron-secret,')
  Info 'read from Vault cascade_cron_shared_secret when the job runs. Same jobid, schedule and active flag; no table, column or function.'
  Info ('The live ' + $Fn + ' ignores the extra header, so tomorrow''s alert works the same even if the script stops after this step.')
  Info 'It refuses (55000) and changes nothing if the Vault secret is missing or not exactly one job calls the function.'
  Info ('After the apply it pushes one record commit (restore point in the contract) to ' + $Pr94Branch + '. #94 is merged in step 6.')
  Confirm-Word 'APPLY' ('production: the pg_cron job of ' + $Fn + ' (sends the cron secret), then the ' + $Pr94Branch + ' branch (record commit)')
  Add-Rollback $dbRollback1; Add-Rollback $dbRollback2
  $ap = Bash -Label 'apply-release-on-host.sh (production apply)' -BashArgs @($applyScript, (To-BashPath $contract)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'apply.log')
  foreach ($l in @($ap.Out)) { Info ([string]$l) }
  $db2 = Get-DbState
  if ($db2['LEDGER'] -eq 'true') { Add-Changed ('migration ' + $Migration + ' applied to production, ledger row ' + $MigVersion + ' (the ' + $Fn + ' job sends the cron secret)') }
  if ($ap.Code -ne 0) {
    if ($db2['LEDGER'] -eq 'true') { Stop-Here ('The migration is applied but a forward check failed (exit ' + $ap.Code + '). See logs\apply.log. The live function ignores the header, so alerts still work; check the job by hand.') }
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
if ($db3['SIGNED'] -ne 'true' -or $db3['JOBS'] -ne '1' -or $db3['ACTIVE'] -ne 'true') { Stop-Here ('After the apply the job is not one active job sending the secret (' + $db3['JOB'] + ', active ' + $db3['ACTIVE'] + ', signed ' + $db3['SIGNED'] + ').') }
Ok ('the job (' + $db3['JOB'] + ') is active and sends the Vault secret')

# The record commit on #94 (made right after the apply, so a later stop cannot lose it).
if ($Done94) {
  Ok '#94 already merged (its record commit went with it)'
} else {
  $p94 = Get-Pr $SiteSlug $Pr94
  $top94 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p94.headRefOid)
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  if ($top94.StartsWith($RecSubj)) {
    Ok ('the record commit is already on #94 (' + $p94.headRefOid.Substring(0, 8) + ')')
  } elseif ($st.Count -gt 0) {
    $cj = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
    if ([string]$cj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
    # A file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments.
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js 'const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence="Applied "+new Date().toISOString().slice(0,10)+" after backup "+process.argv[3]+" and its restore proof: production forward 4/4 (Vault secret present; one active job calls missed-cleaning-alert; it sends the header read from Vault; no literal secret). Scratch rehearsal with stub cron/net/vault: pgTAP 8/8, rollback and re-apply.";fs.writeFileSync(f,JSON.stringify(c,null,1)+(raw.endsWith("\n")?"\n":""));'
    $null = Invoke-Native -Label 'record the evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    $msg = Join-Path $RunDir 'record-commit-message.txt'
    Write-Utf8 $msg ($RecSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n`nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`n")
    $null = Git -Repo $script:WtDb -GitArgs @('add', '--', $ContractRel)
    $null = Git -Repo $script:WtDb -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
    $head94 = Git-Line $script:WtDb @('rev-parse', 'HEAD')
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr94Branch))
    Add-Changed ('record commit ' + $head94.Substring(0, 8) + ' (restore point ' + $setName + ') pushed to ' + $Pr94Branch + ' (#94 not merged yet)')
  } else {
    Warn ('The migration was applied by an earlier run but its record commit is not on #94. Copy the stamped contract from that run''s worktree')
    Warn ('(the earlier run folder under ' + $WorkRoot + ', file wt\site-db\' + ($ContractRel -replace '/', '\') + '), commit it to ' + $Pr94Branch + ' with the subject "' + $RecSubj + '", then run again.')
    Stop-Here 'The record commit is missing on #94; #94 must not merge without it.'
  }
}

if ($db3['PGTAP'] -eq 'true') {
  Info ('pgTAP is installed in production. The suite (' + $TestPlan + ' assertions) only reads cron.job and Vault (the secret is measured, not read out),')
  Info 'inside one transaction that ROLLS BACK. Running it in production is optional.'
  $a = Read-Host '   Type TEST to run it in production now, or SKIP'
  if ($a -ceq 'TEST') {
    $suite = "\pset format unaligned`n\pset tuples_only on`nset search_path = public, extensions;`n" + [IO.File]::ReadAllText((Join-Path $script:WtDb ($TestRel -replace '/', '\')))
    $tp = Invoke-ProdSql 'pgtap-production' $suite @(0..255)
    $okc = @($tp.Out | Where-Object { ([string]$_) -match '^ok \d+' }).Count
    $nok = @($tp.Out | Where-Object { ([string]$_) -match '^not ok \d+' }).Count
    $skc = @($tp.Out | Where-Object { ([string]$_) -match '^ok \d+ # SKIP' }).Count
    if ($tp.Code -ne 0 -or $nok -gt 0 -or $okc -ne $TestPlan -or $skc -gt 0) { Stop-Here ('pgTAP in production: ok ' + $okc + ' of ' + $TestPlan + ' (skipped ' + $skc + '), not ok ' + $nok + ', exit ' + $tp.Code + '. It rolled back; the release itself is applied. See logs\pgtap-production.log.') }
    Ok ('pgTAP in production ' + $okc + '/' + $TestPlan + ' (rolled back)')
  } else { Info 'pgTAP in production skipped (the forward checks above cover the same facts).' }
} else { Info 'pgTAP is not installed in production; the forward checks above cover the same facts.' }

# ===========================================================================================================================
Say ('3. Deploy ' + $Fn + ' v5 from #93 (cron gate and no-op probe)')
# ===========================================================================================================================
# The rollback target is the pinned #92 head (the stay-times-fees build, v3): step 0 proved the function and _shared there are
# the bytes sol held before #93, and it stays right on a re-run after #93 merged (when the sol head already holds #93).
$fnRollbackWt = Join-Path $WtDir 'fn-rollback'
$fnRollback1 = ('Function:      git -C "' + $SiteRepo + '" worktree add --detach "' + $fnRollbackWt + '" ' + $Pr92Head + '   (#92 head: the stay-times-fees build, v3)')
$fnRollback2 = ('               cd "' + $fnRollbackWt + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --no-verify-jwt --use-api   (was v' + $VersionBefore + '; the job keeps sending the header, v3 ignores it)')
if (-not $Applied) { Stop-Here 'The migration is not applied; v5 needs the job to send the header first. (Unreachable: step 2 stops first.)' }
if ($FnLiveIs93) {
  Add-Rollback $fnRollback1 'fn'; Add-Rollback $fnRollback2 'fn'
  Ok ($Fn + ' already matches #93; not deployed again (step 4 still checks it)')
} else {
  if ($HaveDeno) {
    Push-Location $script:WtFn
    try { $null = Invoke-Native -Label ('deno check of ' + $Fn + ' (check-predeploy.mjs)') -Exe 'node' -ArgList @('scripts/check-predeploy.mjs', $Fn) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
    finally { Pop-Location }
    Ok ('deno check passes for ' + $Fn + ' at ' + $Pr93Head.Substring(0, 8))
  } else { Ok ('deno check and deno test passed in #93 CI at ' + $Pr93Head.Substring(0, 8) + ' (checked green in step 0)') }
  Info ('Deploys ' + $Fn + ' v5 from #93 ' + $Pr93Head.Substring(0, 8) + ' to ' + $ProjectRef + ', with verify_jwt off (as today).')
  Info 'From then on every call without the right x-cascade-cron-secret is refused (401) before it reads anything or sends anything.'
  Info ('Its job (' + $db3['JOB'] + ') already sends the secret from Vault. Step 4 proves that secret is the one the function expects,')
  Info 'and puts the old function back by itself if it is not.'
  Confirm-Word 'DEPLOY' ('production: the live edge function ' + $Fn)
  Add-Rollback $fnRollback1 'fn'; Add-Rollback $fnRollback2 'fn'
  Push-Location $script:WtFn
  try {
    $null = Invoke-Native -Label ('supabase functions deploy ' + $Fn) -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'deploy', $Fn, '--project-ref', $ProjectRef, '--no-verify-jwt', '--use-api')
  } finally { Pop-Location }
  Add-Changed ($Fn + ' deployed from #93 ' + $Pr93Head.Substring(0, 8) + ' (was v' + $VersionBefore + ', the #92 build)')
  if (-not (Test-InSync $script:WtFn $Fn 'post')) { Stop-Here ($Fn + ' is not in sync with #93 after its deploy (see logs\drift-post-' + $Fn + '.log).') }
  Ok ($Fn + ' live matches #93 byte for byte')
}
$live1 = Get-LiveFunctions
if ([bool]$live1[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt on after the deploy. Redeploy it with --no-verify-jwt.') }
Ok ($Fn + ' live with verify_jwt off')

# ===========================================================================================================================
Say '4. Live checks: an unsigned call is refused, a call signed like the job is accepted (probe, no alert)'
# ===========================================================================================================================
# Only when the live function is proven #93 (step 0 or the drift check above): v5 refuses an unsigned call, and answers the
# probe, before any database, heartbeat, RPC or Telegram call. The old v3 would run the real job on either call, so never then.
if (-not (Test-InSync $script:WtFn $Fn 'pre-live-checks')) { Stop-Here ($Fn + ' live is not #93 (see logs\drift-pre-live-checks-' + $Fn + '.log); the live checks were not sent.') }
$fnUrl = 'https://' + $ProjectRef + '.supabase.co/functions/v1/' + $Fn
Info ('Sends ONE plain POST to ' + $fnUrl + ' with no header and no body. Expected: 401 unauthorized.')
$lc = Invoke-UnsignedPost $fnUrl
if ($lc.Status -ne 401 -or -not ([string]$lc.Body).Contains('unauthorized')) {
  $bodyShort = ([string]$lc.Body) -replace '\s+', ' '
  if ($bodyShort.Length -gt 160) { $bodyShort = $bodyShort.Substring(0, 160) }
  Stop-Here ('The unsigned POST got ' + $lc.Status + ' "' + $bodyShort + '" (expected 401 {"ok":false,"error":"unauthorized"} from the function). If it is not the function''s own refusal, the function may still be open: check it by hand now, or roll the function back with the lines below.')
}
Ok 'an unsigned POST is refused: 401 {"ok":false,"error":"unauthorized"}'

Info 'Sends ONE probe from the database the way the job sends its call: net.http_post, the job''s url and Authorization, the header'
Info 'x-cascade-cron-secret read from Vault cascade_cron_shared_secret inside the SQL, body {"probe":true}. Expected: 200 probe.'
Info 'v5 answers it without any database, heartbeat, RPC or Telegram call, so no alert is sent. The secret is not printed.'
$pr = Invoke-SignedProbe $fnUrl
Info ('probe: sent ' + $pr.Sent + ', HTTP status ' + $pr.Status)
if ($pr.Sent -and $pr.Status -eq '200' -and $pr.Answer) {
  Ok 'the signed probe got 200 {"ok":true,"probe":true}: the Edge secret and the Vault secret match, the 08:00 Manila job will be accepted'
} else {
  $why = 'the probe could not be sent from the database (see logs\signed-probe.log for the psql error; nothing secret is in it)'
  if ($pr.Sent) {
    if ($pr.Status -eq '401') { $why = 'the probe signed with the Vault secret got 401: Vault cascade_cron_shared_secret and the Edge secret CASCADE_CRON_SHARED_SECRET hold different values' }
    elseif ($pr.Status -eq 'none') { $why = ('the probe got no answer within 75 s (pg_net timed out: ' + $pr.TimedOut + ')') }
    else { $why = ('the probe got HTTP ' + $pr.Status + ' instead of 200 with the probe answer') }
  }
  Write-Host ''
  Write-Host ('   PROBE FAILED: ' + $why + '.') -ForegroundColor Red
  Write-Host ('   With v5 live, the 08:00 Manila job would be refused and no missed-cleaning alert would be sent. Putting the #92 build back now.') -ForegroundColor Red
  if (-not (Test-Path -LiteralPath $fnRollbackWt)) { $null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $fnRollbackWt, $Pr92Head) }
  Push-Location $fnRollbackWt
  try {
    $null = Invoke-Native -Label ('rollback deploy of ' + $Fn + ' from #92 ' + $Pr92Head.Substring(0, 8) + ' (run the Function rollback lines below by hand)') -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'deploy', $Fn, '--project-ref', $ProjectRef, '--no-verify-jwt', '--use-api')
  } finally { Pop-Location }
  Add-Changed ($Fn + ' rolled back by this script: redeployed from #92 ' + $Pr92Head.Substring(0, 8) + ' (v3, open to any POST as before this release) after the probe failed')
  $backOk = Test-InSync $fnRollbackWt $Fn 'rollback'
  # No unsigned call is sent to show it: v3 would run the real job (OPS alerts, Follow-ups tasks). The drift check is the proof.
  if ($backOk) { Ok ($Fn + ' live matches #92 ' + $Pr92Head.Substring(0, 8) + ' again (drift check; no call sent, v3 would run the real job)') }
  else { Warn ($Fn + ' is NOT in sync with #92 after the rollback deploy (see logs\drift-rollback-' + $Fn + '.log). Run the Function rollback lines by hand.') }
  $script:RollbackFn.Clear()
  if ($Done93) {
    Add-Rollback ('Sol branch:    #93 is merged, so the drift check now flags ' + $Fn + ': revert the #93 merge on ' + $SolBranch + ' (git revert -m 1 ' + [string]$p93.mergeCommit.oid + ').') 'fn'
  } else {
    Add-Rollback ('Function:      done by the script (live = #92 ' + $Pr92Head.Substring(0, 8) + '). #93 was NOT merged.') 'fn'
  }
  $script:RollbackDb.Clear()
  Add-Rollback ('Database (OPTIONAL, safe to leave): the job keeps sending the header and v3 ignores it, so alerts run as before.') 'db'
  Add-Rollback $dbRollback1 'db'; Add-Rollback $dbRollback2 'db'
  Stop-Here ('The Edge secret CASCADE_CRON_SHARED_SECRET and the Vault secret cascade_cron_shared_secret do not match (' + $why + '). ' +
    $Fn + ' was put back to the #92 build by the script; nothing else was changed after the deploy. The database change is left in ' +
    'place on purpose (harmless: v3 ignores the extra header); its rollback below is optional. The secrets are the owner''s: make ' +
    'the two hold the same value, then run this script again (it redeploys v5 and probes again).')
}

# ===========================================================================================================================
Say '5. Merge #93 into the sol branch (the function is proven live and accepted)'
# ===========================================================================================================================
if ($Done93) {
  Ok '#93 is already merged'
} else {
  Info ('Merges #93 into ' + $SolBranch + ' (merge commit, as the repo history does), so the drift check against the sol head is clean.')
  Confirm-Word 'MERGE' ('GitHub: merge Stay_At_CascadeGSC #93 into ' + $SolBranch)
  $p93 = Get-Pr $SiteSlug $Pr93
  if ($p93.headRefOid -ne $Pr93Head) { Stop-Here ('#93 head moved to ' + $p93.headRefOid + ' (reviewed: ' + $Pr93Head + '). Nothing was merged.') }
  if ($p93.isDraft) { $null = Invoke-Native -Label 'gh pr ready 93' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr93, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 93' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr93, '--repo', $SiteSlug, '--merge', '--match-head-commit', $Pr93Head)
  $p93 = Get-Pr $SiteSlug $Pr93
  if ($p93.state -ne 'MERGED') { Stop-Here '#93 does not show as merged after gh pr merge.' }
  Add-Changed ('#93 merged into ' + $SolBranch + ' (merge commit ' + $p93.mergeCommit.oid.Substring(0, 8) + ')')
  $Done93 = $true
}
Add-Rollback ('               then revert the #93 merge on ' + $SolBranch + ': git revert -m 1 ' + [string]$p93.mergeCommit.oid + ' (so the drift check stays clean)') 'fn'
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', [string]$p93.mergeCommit.oid, $SolAfter) -Label ('the #93 merge is in ' + $SolBranch)
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter)
if (-not (Test-InSync $WtSol $Fn 'sol')) { Stop-Here ($Fn + ' is not in sync with the sol head ' + $SolAfter.Substring(0, 8) + ' (see logs\drift-sol-' + $Fn + '.log).') }
Ok ($Fn + ' live matches ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))

# ===========================================================================================================================
Say '6. Merge #94 into main (the migration line matches the production ledger)'
# ===========================================================================================================================
if ($Done94) {
  Ok '#94 already merged'
} else {
  $p94 = Get-Pr $SiteSlug $Pr94
  $null = Assert-Head $SiteRepo '#94' $p94.headRefOid $Pr94Head @($RecSubj)
  $top94 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p94.headRefOid)
  if (-not $top94.StartsWith($RecSubj)) { Stop-Here ('#94 head ' + $p94.headRefOid.Substring(0, 8) + ' is not the record commit. Nothing was merged.') }
  Info ('Merges #94 (head ' + $p94.headRefOid.Substring(0, 8) + ', with the record commit) into main: the migration, rollback, pgTAP and contract.')
  Info 'No site page changes (GitHub Pages republishes the same booking site). Nothing in production changes.'
  Confirm-Word 'MERGE' 'GitHub: merge Stay_At_CascadeGSC #94 into main'
  if ($p94.isDraft) { $null = Invoke-Native -Label 'gh pr ready 94' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr94, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 94' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr94, '--repo', $SiteSlug, '--merge', '--match-head-commit', $p94.headRefOid)
  $p94 = Get-Pr $SiteSlug $Pr94
  if ($p94.state -ne 'MERGED') { Stop-Here '#94 does not show as merged after gh pr merge.' }
  Add-Changed ('#94 merged into main (merge commit ' + $p94.mergeCommit.oid.Substring(0, 8) + ')')
}
$Merge94 = [string]$p94.mergeCommit.oid

# ===========================================================================================================================
Say '7. Full drift check (reported, not fixed)'
# ===========================================================================================================================
Info 'Full drift check of every live function against the sol head (about 8 minutes). Drift in other functions is not from this release.'
Push-Location $WtSol
try {
  $dr = Invoke-Native -Label 'full drift check' -Exe 'node' -ArgList @('scripts/check-deploy-drift.mjs') -OkCodes @(0, 1)
} finally { Pop-Location }
if ($dr.Code -eq 0) { Ok 'every live function matches the sol head' } else { Warn 'some functions differ from the sol head (listed above with !). Not changed by this script; tell the deploy lane.' }
$live2 = Get-LiveFunctions
$VersionAfter = [string]$live2[$Fn].version

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('missed-cleaning-alert cron signature (cleaning_alert_cron_sig_20270118) - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $Migration + ' applied, ledger ' + $MigVersion + '; job ' + $db3['JOB'] + ' sends x-cascade-cron-secret from Vault')
[void]$sum.Add('Edge function: ' + $Fn + ' v' + $VersionBefore + ' -> v' + $VersionAfter + ' (from #93 ' + $Pr93Head.Substring(0, 8) + ', sol now ' + $SolAfter.Substring(0, 8) + ', before ' + $SolBefore.Substring(0, 8) + '), in sync')
[void]$sum.Add('Live checks: an unsigned POST got 401 unauthorized; the probe signed from the database with the Vault secret got 200 {"ok":true,"probe":true}.')
[void]$sum.Add('main: #94 merge ' + $Merge94)
[void]$sum.Add('')
[void]$sum.Add('Check by hand after the next run (00:00 UTC = 08:00 Manila), read-only SQL with run-sql-on-host.sh:')
[void]$sum.Add('  select job_name, last_started_at, last_succeeded_at, last_error_code from public.job_heartbeats where job_name = ''missed-cleaning-alert'';')
[void]$sum.Add('  -> last_succeeded_at moves past the release time. If it does not move: the job got 401 (the Edge secret and the Vault secret differ;')
[void]$sum.Add('     runbook heartbeat-stale cause 1). Then roll the FUNCTION back (line below) and tell the owner; the secrets are his.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; if undoing everything: the function FIRST, then the database):')
[void]$sum.Add('  Function back to v3 (the stay-times-fees build, #92 head ' + $Pr92Head + '):')
[void]$sum.Add('             git -C "' + $SiteRepo + '" worktree add --detach "' + $fnRollbackWt + '" ' + $Pr92Head)
[void]$sum.Add('             cd "' + $fnRollbackWt + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --no-verify-jwt --use-api')
[void]$sum.Add('             then revert the #93 merge on the sol branch (git revert -m 1 ' + [string]$p93.mergeCommit.oid + ') so the drift check stays clean.')
[void]$sum.Add('             (v3 is open to any POST again, as before this release.)')
[void]$sum.Add('  Database (usually not needed: v3 ignores the header; only after the function is back):')
[void]$sum.Add('             first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''')
[void]$sum.Add('             & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
[void]$sum.Add('             It strips the x-cascade-cron-secret entry from the job and keeps its jobid, schedule, url, Authorization and body.')
[void]$sum.Add('             Delete the ledger row ' + $MigVersion + ' only if the migration is to be applied again later.')
[void]$sum.Add('  main (#94): leave it; if the database part is rolled back for good, revert the #94 merge (git revert -m 1 ' + $Merge94 + ').')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
