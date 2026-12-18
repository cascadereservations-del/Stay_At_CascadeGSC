# Release-StayTimesFees.ps1
# Production release of "stay times and fees" (stay_times_fees_20270117): early check-in / late check-out picks on the booking
# site with their per-hour fees, the times on every staff card, and Staff 3.5.3 (cs-shell-v129). Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/stay-times-fees):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\stay-times-fees\Release-StayTimesFees.ps1"
#   where "..." is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql and ACL-REPLAY.sql are in the same folder as this script. The Stay_At_CascadeGSC clone is found from this script's own checkout.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\cascade-staff"  -AllowNoBrowser
#
# What ships (all three PRs reviewed before this script was written, heads pinned below):
#   Stay_At_CascadeGSC #91  claude/stay-times-fees     -> main                          migration 20270117000000_stay_times_fees.sql,
#                                                                                         pgTAP (87), rollback, release.json, the booking site
#   Stay_At_CascadeGSC #92  claude/stay-times-fees-sol -> codex/cascade-waves-0-1-sol    the six edge functions (the live source branch)
#   cascade-staff      #35  claude/staff-3.5.3         -> main                          Staff 3.5.3 (cs-shell-v129), already bumped
# Merging #91 publishes the booking site (static.yml deploys main to GitHub Pages), so #91 merges LAST, after the functions.
#
# Steps (stops at the first failure):
#   0. Read-only: tools, repos, PR heads and CI, release contract, Supabase CLI login and the six live functions, database state,
#      PRECHECKS.sql, Staff 3.5.3 pins, Staff main still 3.5.2, and the full Staff test run in a private worktree.
#   1. PRECHECKS.sql again (read-only): every row must be ok.
#   2. Encrypted backup, restore proof, rehearsal of the migration and six pgTAP suites on a copy (production is only read).
#      The copy gets production's real grants first: ACL-REPLAY.sql reads them from production (read-only) and the rehearsal
#      runs them as its pre-SQL, because the backup is taken without grants.
#   3. Apply the migration in one transaction with its ledger row and forward checks, push the record commit
#      (restore point and rehearsal evidence) to #91, optional pgTAP in production. #91 is NOT merged here.   [types APPLY, TEST or SKIP]
#   4. Deploy the six edge functions from #92 (each checked against #92 by the drift check), then merge #92 into the sol branch
#      and check the six against the merged sol head.                                                           [types DEPLOY, then MERGE]
#   5. Merge #91 (booking site live, wait for Pages), then merge cascade-staff #35 (Staff 3.5.3 live, wait for Pages).
#                                                                                                              [types GOLIVE, then GOLIVE]
#   6. Full drift check of every live function (reported, not fixed).
# Ends with a summary and the exact rollback commands for each part (also saved in the run folder).
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: an applied migration (ledger row), a pushed record commit, functions already in sync with #92,
# and merged PRs are detected and skipped.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own
# bash runners read them; the Supabase CLI uses the stored login.

param(
  # Your clone of github.com/cascadereservations-del/Stay_At_CascadeGSC. Empty: the checkout this script runs from, else found
  # by its GitHub remote in the usual folders.
  [string]$SiteRepoPath = '',
  # Your clone of github.com/cascadereservations-del/cascade-staff. Empty: found by its GitHub remote in the usual folders.
  [string]$StaffRepoPath = '',
  # Supabase project ref (scripts/check-deploy-drift.mjs PROJECT_REF on the sol branch).
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  # Git Bash, SSH, backup root and secret folder (same as the s137 and s139 releases).
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  # fill-restore-point.mjs writes the newest C:/Cascade-Backups set into the contract, so keep this default unless that script changes.
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here).
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$PrecheckFile = '',
  # Worktrees, SQL wrappers and logs for this run. Default: the folder cascade-release-stay-times in %TEMP%, one subfolder per run.
  [string]$WorkRoot = '',
  [string]$LiveAppUrl = 'https://cascadereservations-del.github.io/Cascade-Staff/',
  [string]$LiveSiteUrl = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/',
  # Supabase CLI through npx, with --use-api (no Docker on the laptop), as check-deploy-drift.mjs does.
  [string]$SupabaseCli = 'supabase@latest',
  # Only if npm test fails on "a real browser is available" because Playwright Chromium is not installed on this laptop.
  [switch]$AllowNoBrowser
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# ---- pinned release facts (from the reviewed PRs, 2026-12-18) -------------------------------------------------------------
$SiteSlug    = 'cascadereservations-del/Stay_At_CascadeGSC'
$StaffSlug   = 'cascadereservations-del/cascade-staff'
$SolBranch   = 'codex/cascade-waves-0-1-sol'
$Pr91 = 91; $Pr91Branch = 'claude/stay-times-fees';     $Pr91Head = '66852876642e612612815dc6939f9b6db258186f'
$Pr92 = 92; $Pr92Branch = 'claude/stay-times-fees-sol'; $Pr92Head = '4ad2339b058298d5acc330fd58399bc59082faf9'
$Pr35 = 35; $Pr35Branch = 'claude/staff-3.5.3';         $Pr35Head = '04a05b340d55e2ce1f99a145e54a00886024e52f'
$Migration    = '20270117000000_stay_times_fees.sql'
$MigVersion   = '20270117000000'
$PrevVersion  = '20270116000000'
$FolioVersion = '20261227000000'
$MigSha256    = 'eb57ec7ff67141775ebc7afbe3bfb3b9deceada42495f114a873d2f848afa771'
$ContractRel  = 'supabase/releases/stay_times_fees_20270117.release.json'
$TestRel      = 'supabase/tests/database/stay_times_fees.sql'
$TestPlan     = 87
# The suites the rehearsal runs on the copy (the contract's notes list them): file name and plan.
$RehearsalSuites = @(
  @('stay_times_fees', 87), @('booking_folio', 167), @('booking_payments', 95),
  @('staff_guest_ledger', 38), @('booking_lifecycle', 43), @('record_offline_booking', 61))
$ForwardCount = 8
$RollbackRel  = 'supabase/rollbacks/20270117_stay_times_fees.sql'
$PreSqlRel    = 'supabase/releases/support/s136_pre_grants.sql'
# Statement shapes ACL-REPLAY.sql may emit (anything else stops step 2 before the rehearsal). Grants only, client roles only.
$AclRoles = 'public|anon|authenticated|service_role'
$AclShapes = @(
  ('^do \$acl\$ declare r text; begin foreach r in array array\[''anon'', ''authenticated'', ''service_role''\] loop if not exists \(select 1 from pg_roles where rolname = r\) then execute format\(''create role %I nologin noinherit'', r\); end if; end loop; end \$acl\$;$'),
  ('^revoke all on (schema public|all (routines|tables|sequences) in schema public) from public, anon, authenticated, service_role;$'),
  ('^grant [^;]+ to (' + $AclRoles + ')( with grant option)?;$'),
  ('^do \$g\$ begin grant [^;]+ to (' + $AclRoles + ')( with grant option)?; exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name then raise warning ''acl replay skipped \(not on the copy\): %'', sqlerrm; end \$g\$;$'),
  ('^alter default privileges( in schema public)? grant [A-Z, ]+ on (tables|sequences|functions|types|schemas) to (' + $AclRoles + ')( with grant option)?;$'),
  ('^alter default privileges revoke all on (tables|sequences|functions|types|schemas) from public, anon, authenticated, service_role;$'))
$PrecheckRows = 13
# md5 of prosrc (carriage returns removed) of the three functions the migration replaces, in this order:
# _booking_policy_v1(), booking_policy_set_v1(text,jsonb,text), staff_booking_folio_v1(uuid,uuid,text)
$Md5Before = '8781e11204ac6a34f917ce29636c8c47,cc0b592a064efdce98935d680774273e,f51ea7b6679d76fbcb46488bbfb71f0d'
$Md5After  = 'c74106f730df12a1c576366d70b1eb38,73836b24f6bfd226128e848d6eb0b1a7,26365ab47ff583a8d93e86b6ee6bdcd1'
# Deploy order: the three readers that only show times first, then the Airbnb mail sync, then rate-card (the site reads it),
# then submit-booking last (the money path). Every one of them still works for the live (old) booking site.
$Functions = @('daily-digest', 'missed-cleaning-alert', 'turnover-verifier', 'airbnb-email-sync', 'rate-card', 'submit-booking')
# The function files #91 changed after copying the live source (5659e21); #92 must carry exactly these bytes.
$FnFiles = @(
  'supabase/functions/_shared/cascade-core/stay-times.ts', 'supabase/functions/_shared/cascade-core/stay-times.test.ts',
  'supabase/functions/airbnb-email-sync/index.ts', 'supabase/functions/airbnb-email-sync/index.test.ts',
  'supabase/functions/daily-digest/index.ts', 'supabase/functions/daily-digest/report.ts', 'supabase/functions/daily-digest/digest.test.ts',
  'supabase/functions/missed-cleaning-alert/index.ts', 'supabase/functions/rate-card/index.ts',
  'supabase/functions/submit-booking/index.ts', 'supabase/functions/submit-booking/stay-times.test.ts',
  'supabase/functions/turnover-verifier/index.ts')
$SiteMarker = 'id="bsArriveRow"'
$AppLive = '3.5.2'; $ShellLive = 'cs-shell-v128'; $AppTo = '3.5.3'; $ShellTo = 'cs-shell-v129'
$RecSubj = 'Record: stay times and fees release applied'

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
select 'LEDGER=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270117000000')::text;
select 'PREV=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270116000000')::text;
select 'FOLIO=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20261227000000')::text;
select 'MARKER=' || (to_regclass('public.stay_time_changes') is not null)::text;
select 'PGTAP=' || exists (select 1 from pg_extension where extname = 'pgtap')::text;
select 'MD5=' || string_agg(coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure(f.sig)), 'missing'), ',' order by f.n)
  from (values (1, 'public._booking_policy_v1()'), (2, 'public.booking_policy_set_v1(text,jsonb,text)'), (3, 'public.staff_booking_folio_v1(uuid,uuid,text)')) f(n, sig);
select 'QUOTE=' || (to_regprocedure('public.stay_time_quote_v1(date,date,uuid)') is not null and to_regprocedure('public.airbnb_stay_times_set_v1(uuid,date,date,time,time)') is not null)::text;
rollback;
'@
  # QUOTE: whether the two service_role functions the new edge functions call exist (stay_time_quote_v1, airbnb_stay_times_set_v1).
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'PREV', 'FOLIO', 'MARKER', 'PGTAP', 'MD5', 'QUOTE')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|PREV|FOLIO|MARKER|PGTAP|MD5|QUOTE)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the release/stay-times-fees branch, next to this script.') }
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
# Drift check of one function against the HEAD of the given worktree. True when it reports "in sync".
function Test-InSync([string]$wt, [string]$fn, [string]$tag) {
  Push-Location $wt
  try {
    $d = Invoke-Native -Label ('drift check of ' + $fn) -Exe 'node' -ArgList @('scripts/check-deploy-drift.mjs', '--only', $fn) -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir ('drift-' + $tag + '-' + $fn + '.log'))
  } finally { Pop-Location }
  return (@($d.Out | Where-Object { ([string]$_) -match ('^\s*' + [regex]::Escape($fn) + '\s+in sync') }).Count -eq 1)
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
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-stay-times' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

# deno is optional: #92's GitHub CI (Functions type-check and Cascade CI) checked the functions at its pinned head, and step 0
# stops unless that CI is green. With deno on this laptop the predeploy type-check also runs locally in step 4.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from #92 CI instead (checked green below).' }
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
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql was not found at ' + $PrecheckFile + '. It belongs next to this script (release/stay-times-fees); or pass -PrecheckFile.') }
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
Info ('Prechecks file: ' + $script:PrecheckPath)
if (-not (Test-Path -LiteralPath $script:AclReplayPath -PathType Leaf)) { Stop-Here ('ACL-REPLAY.sql was not found at ' + $script:AclReplayPath + '. It belongs next to this script (release/stay-times-fees).') }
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
$siteRefs = @('main', $SolBranch, $Pr91Branch, $Pr92Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$staffRefs = @('main', $Pr35Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)

$p91 = Get-Pr $SiteSlug $Pr91; $p92 = Get-Pr $SiteSlug $Pr92; $p35 = Get-Pr $StaffSlug $Pr35
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$SiteMainBefore = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/main'))
$Done91 = ($p91.state -eq 'MERGED'); $Done92 = ($p92.state -eq 'MERGED'); $Done35 = ($p35.state -eq 'MERGED')
foreach ($pp in @(@($p91, 'Stay_At_CascadeGSC #91', 'main'), @($p92, 'Stay_At_CascadeGSC #92', $SolBranch), @($p35, 'cascade-staff #35', 'main'))) {
  if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') }
  if ($pp[0].state -eq 'OPEN' -and $pp[0].baseRefName -ne $pp[2]) { Stop-Here ($pp[1] + ' targets ' + $pp[0].baseRefName + ', expected ' + $pp[2] + '.') }
}
if ($Done91 -and -not $Done92) { Stop-Here '#91 is merged (booking site live) but #92 is not: the order was not followed. Check by hand.' }
if (-not $Done91) {
  $Head91State = Assert-Head $SiteRepo '#91' $p91.headRefOid $Pr91Head @($RecSubj)
  if ((Assert-PrChecks $p91 'Stay_At_CascadeGSC #91') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #91 shows no CI checks; Cascade CI should have run on it.' }
  if ([string]$p91.mergeable -eq 'CONFLICTING') { Stop-Here 'Stay_At_CascadeGSC #91 has merge conflicts with main.' }
  Ok ('#91 open at ' + $p91.headRefOid.Substring(0, 8) + ' (' + $Head91State + '), CI green')
} else { Ok '#91 already merged' }
if (-not $Done92) {
  $null = Assert-Head $SiteRepo '#92' $p92.headRefOid $Pr92Head @()
  if ((Assert-PrChecks $p92 'Stay_At_CascadeGSC #92') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #92 shows no CI checks; Functions type-check and Cascade CI should have run on it.' }
  if ([string]$p92.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #92 has merge conflicts with ' + $SolBranch + '.') }
  Ok ('#92 open at the reviewed head ' + $Pr92Head.Substring(0, 8) + ', CI green')
} else { Ok '#92 already merged' }
# #92 must carry exactly the function bytes of #91 (the same reviewed change on the live source branch).
$null = Git -Repo $SiteRepo -GitArgs (@('diff', '--quiet', $Pr91Head, $Pr92Head, '--') + $FnFiles) -Label '#92 carries the same function files as #91 (git diff)'
Ok ('#92 carries the same ' + $FnFiles.Count + ' function files as #91, byte for byte')
if (-not $Done35) {
  $null = Assert-Head $StaffRepo '#35' $p35.headRefOid $Pr35Head @()
  if ([string]$p35.mergeable -eq 'CONFLICTING') { Stop-Here 'cascade-staff #35 has merge conflicts with main.' }
  $chk35 = Assert-PrChecks $p35 'cascade-staff #35'
  if ($chk35 -eq 'none') { Info 'cascade-staff has no GitHub CI; the full Staff test run below stands in for it (as for 3.5.1 and 3.5.2).' }
  Ok ('#35 open at the reviewed head ' + $Pr35Head.Substring(0, 8))
} else { Ok '#35 already merged' }

# Private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes). Your own checkouts are not touched.
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtApp = Join-Path $WtDir 'staff'; $WtSol = Join-Path $WtDir 'site-sol'
$dbRef = $p91.headRefOid; if ($Done91) { $dbRef = $p91.mergeCommit.oid }
$fnRef = $Pr92Head
$appRef = $Pr35Head; if ($Done35) { $appRef = $p35.mergeCommit.oid }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtDb, $dbRef)
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtFn, $fnRef)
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
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #91'
Ok ('contract valid, migration sha256 ' + $MigSha256.Substring(0, 12) + '..., ' + $ForwardCount + ' forward checks, source commit in #91')

$live0 = Get-LiveFunctions
$VersionBefore = @{}
foreach ($fn in $Functions) {
  if (-not $live0.ContainsKey($fn)) { Stop-Here ($fn + ' is not deployed in ' + $ProjectRef + '. Check the project ref.') }
  $VersionBefore[$fn] = [string]$live0[$fn].version
  if ([bool]$live0[$fn].verify_jwt) { Stop-Here ($fn + ' is live with verify_jwt on; this release deploys it with verify_jwt off as the baseline (check-deploy-drift.mjs) says. Check first.') }
}
Ok ('the six functions are live with verify_jwt off (CLI signed in); versions now: ' + (($Functions | ForEach-Object { $_ + ' v' + $VersionBefore[$_] }) -join ', '))

$db = Get-DbState
Info ('database: ledger ' + $MigVersion + ' ' + $db['LEDGER'] + ', s139 ledger ' + $db['PREV'] + ', folio ledger ' + $db['FOLIO'] + ', stay_time_changes ' + $db['MARKER'] + ', pgtap installed ' + $db['PGTAP'])
Info ('md5 of _booking_policy_v1, booking_policy_set_v1, staff_booking_folio_v1 now: ' + $db['MD5'])
$Applied = ($db['LEDGER'] -eq 'true')
if ($Applied) {
  if ($db['MD5'] -ne $Md5After -or $db['QUOTE'] -ne 'true') { Stop-Here ('The ledger has ' + $MigVersion + ' but the release objects are not all there (md5 ' + $db['MD5'] + ', service functions ' + $db['QUOTE'] + '): rolled back earlier? Check by hand.') }
  Ok 'the migration is already applied (steps 1 to 3 skip the apply and only re-run the forward checks)'
} else {
  if ($Done92) { Stop-Here '#92 is merged (new functions) but the migration is not in the ledger: the order was not followed. Check by hand.' }
  if ($db['FOLIO'] -ne 'true') { Stop-Here ('The booking_folio row ' + $FolioVersion + ' is not in the ledger. This release builds on it.') }
  if ($db['PREV'] -ne 'true') { Stop-Here ('The s139 row ' + $PrevVersion + ' is not in the ledger (the newest migration before this one).') }
  if ($db['MARKER'] -eq 'true') { Stop-Here ('public.stay_time_changes exists but the ledger has no ' + $MigVersion + ' row. Check by hand.') }
  if ($db['MD5'] -ne $Md5Before) { Stop-Here ('The three folio functions are not the booking_folio bodies (' + $db['MD5'] + '). The migration guard would refuse.') }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
}

if (-not $Done91) {
  if (Test-RefHas $SiteRepo ($SiteRemote + '/main') 'index.html' $SiteMarker) { Stop-Here 'main already has the arrive/leave picks in index.html, but #91 is not merged. Check main first.' }
  Ok ('booking site main ' + $SiteMainBefore.Substring(0, 8) + ' has no arrive/leave picks yet (the live site is the old one)')
}

# Staff 3.5.3: already bumped on #35. Check the pins, check main still serves 3.5.2 (the rollback target), run the full tests.
if (-not $Done35) {
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#35 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  Ok ('#35 carries Staff ' + $AppTo + ' / ' + $ShellTo)
  $mainRef = $StaffRemote + '/main'
  if (-not (Test-RefHas $StaffRepo $mainRef 'app.js' ("version: '" + $AppLive + "'")) -or -not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) {
    Stop-Here ('cascade-staff main is not at ' + $AppLive + ' / ' + $ShellLive + ' (the version this release replaces). Check main first.')
  }
  $StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
  $null = Git -Repo $StaffRepo -GitArgs @('merge-base', '--is-ancestor', $StaffMainBefore, $Pr35Head) -Label '#35 contains cascade-staff main (git merge-base)'
  Ok ('cascade-staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ' (the rollback target); #35 contains it')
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
Say '3. Apply the migration (ledger row and forward checks), record the stamp on #91 (not merged here)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$rollbackSql = (To-BashPath (Join-Path $script:WtDb ($RollbackRel -replace '/', '\')))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRollback1 = ('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
$dbRollback2 = ('               (set first: $env:CASCADE_SSH_BIN=''' + $SshBin + '''; $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''. Roll the functions back FIRST. It drops the three triggers and the release functions and puts the booking_folio bodies back; columns, stay_time_changes, saved times and fee lines stay.)')
if (-not $Applied) {
  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info ('Applies ' + $Migration + ' to production in ONE transaction with its ledger row ' + $MigVersion + ', then runs the ' + $ForwardCount + ' forward checks.')
  Info 'The migration guard refuses (55000) and changes nothing if the three folio bodies are not the booking_folio ones.'
  Info 'Expand only: new columns, the stay_time_changes log, new functions and three triggers; three folio bodies replaced. No row changes.'
  Info 'The live edge functions and the live booking site are unchanged by this; they keep working (they do not read the new objects).'
  Info ('After the apply it pushes one record commit (restore point and rehearsal evidence in the contract) to ' + $Pr91Branch + '. #91 is not merged here.')
  Confirm-Word 'APPLY' ('production: the Cascade database (stay times and fees), then the ' + $Pr91Branch + ' branch (record commit)')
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
if ($db3['MD5'] -ne $Md5After) { Stop-Here ('The three folio functions are not the release bodies after the apply (' + $db3['MD5'] + ').') }
if ($db3['QUOTE'] -ne 'true') { Stop-Here 'stay_time_quote_v1 or airbnb_stay_times_set_v1 is missing after the apply.' }
Ok 'the three folio bodies are the release bodies and stay_time_quote_v1 / airbnb_stay_times_set_v1 exist'

# The record commit on #91 (made right after the apply, so a later stop cannot lose it).
if ($Done91) {
  Ok '#91 already merged (its record commit went with it)'
} else {
  $p91 = Get-Pr $SiteSlug $Pr91
  $top91 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p91.headRefOid)
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  if ($top91.StartsWith($RecSubj)) {
    Ok ('the record commit is already on #91 (' + $p91.headRefOid.Substring(0, 8) + ')')
  } elseif ($st.Count -gt 0) {
    $cj = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
    if ([string]$cj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
    # A file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments.
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js 'const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence="Rehearsed and applied "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": forward 8/8 and pgTAP stay_times_fees 87/87, booking_folio 167/167, booking_payments 95/95, staff_guest_ledger 38/38, booking_lifecycle 43/43, record_offline_booking 61/61 on the copy; production forward 8/8.";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));'
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    $msg = Join-Path $RunDir 'record-commit-message.txt'
    Write-Utf8 $msg ($RecSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n")
    $null = Git -Repo $script:WtDb -GitArgs @('add', '--', $ContractRel)
    $null = Git -Repo $script:WtDb -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
    $head91 = Git-Line $script:WtDb @('rev-parse', 'HEAD')
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr91Branch))
    Add-Changed ('record commit ' + $head91.Substring(0, 8) + ' (restore point ' + $setName + ') pushed to ' + $Pr91Branch + ' (#91 not merged)')
  } else {
    Warn ('The migration was applied by an earlier run but its record commit is not on #91. Copy the stamped contract from that run''s worktree')
    Warn ('(the earlier run folder under ' + $WorkRoot + ', file wt\site-db\' + ($ContractRel -replace '/', '\') + '), commit it to ' + $Pr91Branch + ' with the subject "' + $RecSubj + '", then run again.')
    Stop-Here 'The record commit is missing on #91; #91 must not merge without it.'
  }
}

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
} else { Info 'pgTAP is not installed in production; the suites ran on the rehearsal copy (not installed here on purpose).' }

# ===========================================================================================================================
Say '4. Deploy the six edge functions from #92, then merge #92 into the sol branch'
# ===========================================================================================================================
$fnRollbackWt = Join-Path $WtDir 'fn-rollback'
function Add-FnRollback([string]$fn) {
  Add-Rollback ('Functions:     git -C "' + $SiteRepo + '" worktree add --detach "' + $fnRollbackWt + '" ' + $SolBefore + '   (once)')
  Add-Rollback ('               cd "' + $fnRollbackWt + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $fn + ' --project-ref ' + $ProjectRef + ' --no-verify-jwt --use-api   (was v' + $VersionBefore[$fn] + ')')
}
if ($Done92) {
  Ok '#92 is already merged; the six are checked against the merged sol head below'
} else {
  if (-not $Applied) { Stop-Here 'The migration is not applied; the new functions need it. (Unreachable: step 3 stops first.)' }
  # The functions deploy from #92's head. Their files must not have changed on the sol branch since #92 branched.
  $mb = Git-Line $script:WtFn @('merge-base', $Pr92Head, $SolBefore)
  $solPaths = @('supabase/functions/_shared') + ($Functions | ForEach-Object { 'supabase/functions/' + $_ })
  $null = Git -Repo $script:WtFn -GitArgs (@('diff', '--quiet', $mb, $SolBefore, '--') + $solPaths) -Label ('the six functions or _shared changed on ' + $SolBranch + ' since #92 branched: rebase #92 first')
  Ok ($SolBranch + ' has not changed the six functions or _shared since #92 branched (' + $mb.Substring(0, 8) + ')')
  if ($HaveDeno) {
    Push-Location $script:WtFn
    try { $null = Invoke-Native -Label 'deno check of the six (check-predeploy.mjs)' -Exe 'node' -ArgList (@('scripts/check-predeploy.mjs') + $Functions) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
    finally { Pop-Location }
    Ok ('deno check passes for the six at ' + $Pr92Head.Substring(0, 8))
  } else { Ok ('deno check and deno test passed in #92 CI at ' + $Pr92Head.Substring(0, 8) + ' (checked green in step 0)') }
  Info 'Drift check of each of the six against #92 (a function already in sync, from an earlier run, is not deployed again):'
  $toDeploy = @()
  foreach ($fn in $Functions) {
    if (Test-InSync $script:WtFn $fn 'pre') { Ok ($fn + ' already matches #92'); Add-FnRollback $fn } else { $toDeploy += $fn; Info ($fn + ': to deploy (live is v' + $VersionBefore[$fn] + ' from the sol branch)') }
  }
  if ($toDeploy.Count -gt 0) {
    Info ('Deploys, in this order, with verify_jwt off (as today): ' + ($toDeploy -join ', ') + ', to ' + $ProjectRef + ' from #92 ' + $Pr92Head.Substring(0, 8) + '.')
    Info 'Order: the three that only show times first, then the Airbnb mail sync, then rate-card, then submit-booking last.'
    Info 'Each new function works for the live (old) booking site: without arrive_time / leave_time submit-booking books exactly as before,'
    Info 'and rate-card only adds the stay_times field. Each is drift-checked against #92 right after its deploy.'
    Warn 'The edge-auth manifest lists missed-cleaning-alert as migration_blocked ("must require cron signature before next deployment").'
    Warn 'This release does not change its auth (it is live without the signature today); it only adds the check-out time to its text.'
    Confirm-Word 'DEPLOY' ('production: the live edge functions ' + ($toDeploy -join ', '))
    foreach ($fn in $toDeploy) {
      Add-FnRollback $fn
      Push-Location $script:WtFn
      try {
        $null = Invoke-Native -Label ('supabase functions deploy ' + $fn) -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'deploy', $fn, '--project-ref', $ProjectRef, '--no-verify-jwt', '--use-api')
      } finally { Pop-Location }
      Add-Changed ($fn + ' deployed from #92 ' + $Pr92Head.Substring(0, 8) + ' (was v' + $VersionBefore[$fn] + ' from sol ' + $SolBefore.Substring(0, 8) + ')')
      if (-not (Test-InSync $script:WtFn $fn 'post')) { Stop-Here ($fn + ' is not in sync with #92 after its deploy (see logs\drift-post-' + $fn + '.log).') }
      Ok ($fn + ' live matches #92 byte for byte')
    }
  }
  $live1 = Get-LiveFunctions
  foreach ($fn in $Functions) { if ([bool]$live1[$fn].verify_jwt) { Stop-Here ($fn + ' is live with verify_jwt on after the deploy. Redeploy it with --no-verify-jwt.') } }
  Ok 'all six live with verify_jwt off'

  Info ('Merges #92 into ' + $SolBranch + ' (merge commit, as the repo history does), so the drift check against the sol head is clean.')
  Confirm-Word 'MERGE' ('GitHub: merge Stay_At_CascadeGSC #92 into ' + $SolBranch)
  $p92 = Get-Pr $SiteSlug $Pr92
  if ($p92.headRefOid -ne $Pr92Head) { Stop-Here ('#92 head moved to ' + $p92.headRefOid + ' (reviewed: ' + $Pr92Head + '). Nothing was merged.') }
  if ($p92.isDraft) { $null = Invoke-Native -Label 'gh pr ready 92' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr92, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 92' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr92, '--repo', $SiteSlug, '--merge', '--match-head-commit', $Pr92Head)
  $p92 = Get-Pr $SiteSlug $Pr92
  if ($p92.state -ne 'MERGED') { Stop-Here '#92 does not show as merged after gh pr merge.' }
  Add-Changed ('#92 merged into ' + $SolBranch + ' (merge commit ' + $p92.mergeCommit.oid.Substring(0, 8) + ')')
  $Done92 = $true
  foreach ($fn in $Functions) { Add-FnRollback $fn }
}
if (-not ($script:Rollback | Where-Object { ([string]$_).StartsWith('Functions:') })) {
  # Resumed after #92 merged: the sol head before #92 is its merge commit's first parent.
  $SolBefore = Git-Line $SiteRepo @('rev-parse', ([string]$p92.mergeCommit.oid + '^1'))
  foreach ($fn in $Functions) { Add-FnRollback $fn }
}
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', [string]$p92.mergeCommit.oid, $SolAfter) -Label ('the #92 merge is in ' + $SolBranch)
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter)
foreach ($fn in $Functions) {
  if (-not (Test-InSync $WtSol $fn 'sol')) { Stop-Here ($fn + ' is not in sync with the sol head ' + $SolAfter.Substring(0, 8) + ' (see logs\drift-sol-' + $fn + '.log). The booking site was not changed.') }
}
Ok ('all six live functions match ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))

# ===========================================================================================================================
Say '5. Go live: merge #91 (booking site), then cascade-staff #35 (Staff 3.5.3)'
# ===========================================================================================================================
if ($Done91) {
  Ok '#91 already merged'
} else {
  $p91 = Get-Pr $SiteSlug $Pr91
  $null = Assert-Head $SiteRepo '#91' $p91.headRefOid $Pr91Head @($RecSubj)
  $top91 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p91.headRefOid)
  if (-not $top91.StartsWith($RecSubj)) { Stop-Here ('#91 head ' + $p91.headRefOid.Substring(0, 8) + ' is not the record commit. Nothing was merged.') }
  Info ('Merges #91 (head ' + $p91.headRefOid.Substring(0, 8) + ', with the record commit) into main. static.yml then publishes the booking site:')
  Info 'guests see the Arrive / Leave picks in the booking sheet. The functions they call are live and checked (step 4).'
  Info 'main also gets the migration, rollback, pgTAP, contract and the copies of the six functions (they deploy from the sol branch, not main).'
  Confirm-Word 'GOLIVE' 'the live booking site on GitHub Pages (Stay_At_CascadeGSC main)'
  if ($p91.isDraft) { $null = Invoke-Native -Label 'gh pr ready 91' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr91, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 91' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr91, '--repo', $SiteSlug, '--merge', '--match-head-commit', $p91.headRefOid)
  $p91 = Get-Pr $SiteSlug $Pr91
  if ($p91.state -ne 'MERGED') { Stop-Here '#91 does not show as merged after gh pr merge.' }
  Add-Changed ('#91 merged into main (merge commit ' + $p91.mergeCommit.oid.Substring(0, 8) + '): the booking site goes live')
}
$Merge91 = [string]$p91.mergeCommit.oid
$siteRbWt = Join-Path $WtDir 'site-rollback'
Add-Rollback ('Booking site:  git -C "' + $SiteRepo + '" worktree add -b rollback/stay-times-site "' + $siteRbWt + '" ' + $SiteRemote + '/main')
Add-Rollback ('               cd "' + $siteRbWt + '"; git checkout ' + $Merge91 + '^1 -- index.html package.json; git rm -q tests/stay-times-site.test.mjs; git commit -m "Booking site: take the arrive/leave picks out"; git push ' + $SiteRemote + ' HEAD:refs/heads/main')
Add-Rollback '               (site only: the migration, contract and function copies stay on main. Undo the site FIRST, before the functions.)'
$siteServed = Wait-Served $LiveSiteUrl @(('index.html|' + $SiteMarker)) 'the booking site with the arrive/leave picks'
if ($siteServed) { Ok ('live: ' + $LiveSiteUrl + ' serves the booking sheet with the Arrive / Leave picks') } else { Warn ('GitHub Pages did not serve the new index.html within 15 minutes. Check the Pages build (Deploy static content to Pages) on main, then open ' + $LiveSiteUrl + '.') }

if ($Done35) {
  Ok '#35 already merged'
} else {
  Info ('Merges #35 (head ' + $Pr35Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellLive + ').')
  Info 'The database part is live, so the stay times, fee lines and payment links work at once; 3.5.3 also degrades cleanly without them.'
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (cascade-staff main)'
  $p35 = Get-Pr $StaffSlug $Pr35
  if ($p35.headRefOid -ne $Pr35Head) { Stop-Here ('#35 head moved to ' + $p35.headRefOid + ' (reviewed: ' + $Pr35Head + '). Nothing was merged.') }
  if ($p35.isDraft) { $null = Invoke-Native -Label 'gh pr ready 35' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr35, '--repo', $StaffSlug) }
  $null = Invoke-Native -Label 'gh pr merge 35' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr35, '--repo', $StaffSlug, '--merge', '--match-head-commit', $Pr35Head)
  $p35 = Get-Pr $StaffSlug $Pr35
  if ($p35.state -ne 'MERGED') { Stop-Here '#35 does not show as merged after gh pr merge.' }
  Add-Changed ('cascade-staff #35 merged into main (merge commit ' + $p35.mergeCommit.oid.Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
}
$Merge35 = [string]$p35.mergeCommit.oid
Add-Rollback ('Staff app:     git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge35)
Add-Rollback ('               cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge35 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main   (Staff ' + $AppLive + ' / ' + $ShellLive + ' again)')
$staffServed = Wait-Served $LiveAppUrl @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'")) ('Staff ' + $AppTo)
if ($staffServed) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo) } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for cascade-staff, then open ' + $LiveAppUrl + 'app.js.') }

# ===========================================================================================================================
Say '6. Full drift check (reported, not fixed)'
# ===========================================================================================================================
Info 'Full drift check of every live function against the sol head (about 8 minutes). Drift in other functions is not from this release.'
Push-Location $WtSol
try {
  $dr = Invoke-Native -Label 'full drift check' -Exe 'node' -ArgList @('scripts/check-deploy-drift.mjs') -OkCodes @(0, 1)
} finally { Pop-Location }
if ($dr.Code -eq 0) { Ok 'every live function matches the sol head' } else { Warn 'some functions differ from the sol head (listed above with !). Not changed by this script; tell the deploy lane.' }
$live2 = Get-LiveFunctions
$VersionAfter = @{}
foreach ($fn in $Functions) { $VersionAfter[$fn] = [string]$live2[$fn].version }

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Stay times and fees (stay_times_fees_20270117) and Staff ' + $AppTo + ' - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $Migration + ' applied, ledger ' + $MigVersion + ', folio bodies md5 ' + $db3['MD5'])
[void]$sum.Add('Edge functions (from #92 ' + $Pr92Head.Substring(0, 8) + ', sol now ' + $SolAfter.Substring(0, 8) + ', before ' + $SolBefore.Substring(0, 8) + '):')
foreach ($fn in $Functions) { [void]$sum.Add('  ' + $fn + ': v' + $VersionBefore[$fn] + ' -> v' + $VersionAfter[$fn] + ', in sync') }
[void]$sum.Add('Booking site: #91 merge ' + $Merge91 + ', live with the picks: ' + [string]$siteServed)
[void]$sum.Add('Staff app: #35 merge ' + $Merge35 + ', live ' + $AppTo + ': ' + [string]$staffServed)
[void]$sum.Add('')
[void]$sum.Add('Check by hand now:')
[void]$sum.Add('  1. ' + $LiveSiteUrl + ' > Book: pick dates; under Guests the Arrive and Leave rows show the hours with their prices (or "Not open").')
[void]$sum.Add('     Pick one hour early: the fee line joins the total. Do not send a real request unless you mean it.')
[void]$sum.Add('  2. Staff app footer reads v' + $AppTo + ' after one reload (close and reopen the PWA if the old version stays).')
[void]$sum.Add('  3. Staff app, a stay: set its check-in / check-out time; the folio shows the fee due on a direct stay.')
[void]$sum.Add('  4. Next morning digest and the cleaning alerts show each stay''s own check-out time (house time when none is set).')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; if undoing everything: booking site, then Staff app, then functions, then database):')
[void]$sum.Add('  Booking site (take the picks out; old functions would silently ignore a pick, so this goes first):')
[void]$sum.Add('             git -C "' + $SiteRepo + '" worktree add -b rollback/stay-times-site "' + $siteRbWt + '" ' + $SiteRemote + '/main')
[void]$sum.Add('             cd "' + $siteRbWt + '"; git checkout ' + $Merge91 + '^1 -- index.html package.json; git rm -q tests/stay-times-site.test.mjs')
[void]$sum.Add('             git commit -m "Booking site: take the arrive/leave picks out"; git push ' + $SiteRemote + ' HEAD:refs/heads/main')
[void]$sum.Add('  Staff app back to ' + $AppLive + ' / ' + $ShellLive + ' (revert the #35 merge on main):')
[void]$sum.Add('             git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge35)
[void]$sum.Add('             cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge35 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main')
[void]$sum.Add('  Functions back to the sol head before #92 (' + $SolBefore + '):')
[void]$sum.Add('             git -C "' + $SiteRepo + '" worktree add --detach "' + $fnRollbackWt + '" ' + $SolBefore)
foreach ($fn in $Functions) { [void]$sum.Add('             cd "' + $fnRollbackWt + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $fn + ' --project-ref ' + $ProjectRef + ' --no-verify-jwt --use-api') }
[void]$sum.Add('             then revert the #92 merge on the sol branch (git revert -m 1 ' + [string]$p92.mergeCommit.oid + ') so the drift check stays clean.')
[void]$sum.Add('  Database (SQL rollback file ' + $RollbackRel + ', only after the functions are back):')
[void]$sum.Add('             first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''')
[void]$sum.Add('             & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
[void]$sum.Add('             It drops the three triggers and the release functions and puts the booking_folio bodies back (md5 checked).')
[void]$sum.Add('             The new columns, stay_time_changes, saved times and fee lines stay (reverse a fee line with booking_charge_reverse_v1).')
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
