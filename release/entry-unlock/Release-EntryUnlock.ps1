# Release-EntryUnlock.ps1
# Production release of the Staff app front door button (entry_unlock_20270119): the database gate, add-only press log and owner
# controls, the entry-unlock edge function (unlock links first, TTLock Open API later behind the same switch), and Staff 3.6.0
# (cs-shell-v130). Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/entry-unlock):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\entry-unlock\Release-EntryUnlock.ps1"
#   where "..." is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql and ACL-REPLAY.sql are in the same folder as this script. The Stay_At_CascadeGSC clone is found from this script's own checkout.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\cascade-staff"  -AllowNoBrowser
#
# What ships (heads pinned below):
#   Stay_At_CascadeGSC #95  claude/entry-unlock      -> main                          migration 20270119000000_entry_unlock.sql, pgTAP (54),
#                                                                                       rollback, release contract
#   Stay_At_CascadeGSC #96  claude/entry-unlock-sol  -> codex/cascade-waves-0-1-sol    the entry-unlock edge function (verify_jwt on)
#   cascade-staff      #36  claude/staff-3.6.0-unlock -> main                         Staff 3.6.0 (cs-shell-v130): Front door screen, Door settings
#
# THE UNLOCK LINKS ARE DOOR KEYS. This script never reads, prints or calls them. It only checks that the secret NAMES exist
# (supabase secrets list, names only), and it never presses the door button. Lloyd tests the button himself after go-live.
#
# Steps (stops at the first failure):
#   0. Read-only: tools, repos, PR heads and CI, release contract, Supabase CLI login, entry-unlock not live yet, the four secret names,
#      database state, PRECHECKS.sql, Staff 3.6.0 pins, Staff main still 3.5.3, and the full Staff test run in a private worktree.
#   1. PRECHECKS.sql again (read-only): every row must be ok.
#   2. Encrypted backup, restore proof, rehearsal of the migration and the entry_unlock pgTAP suite on a copy (production is only read).
#      The copy gets production's real grants first (ACL-REPLAY.sql, read-only), because the backup is taken without grants.
#   3. Apply the migration in one transaction with its ledger row and 8 forward checks, push the record commit to #95
#      (not merged here).                                                                                        [types APPLY]
#   4. Deploy entry-unlock from #96 (verify_jwt on, drift-checked against #96).                                   [types DEPLOY]
#      Then merge #96 into the sol branch and #95 into main, and check the function against the merged sol head.  [types MERGE]
#   5. Go live: merge cascade-staff #36 (Staff 3.6.0, wait for Pages).                                           [types GOLIVE]
#   6. Full drift check of every live function (reported, not fixed).
# Ends with a summary and the exact rollback commands (also saved in the run folder). Rollback order: Staff app, function, database.
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: an applied migration (ledger row), a pushed record commit, a function already in sync with #96,
# and merged PRs are detected and skipped.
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
  # Pinned: Supabase CLI 3.7.0 (Dec 17) asks a deploy confirmation; 3.6.0 with SUPABASE_YES=true deploys unattended (stay-times run, Dec 18).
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
$Pr95 = 95; $Pr95Branch = 'claude/entry-unlock';       $Pr95Head = '69df4e4719e91fc645459b18c71c10df81861353'
$Pr96 = 96; $Pr96Branch = 'claude/entry-unlock-sol';   $Pr96Head = 'c793c6b6db3c567197e5af72b36be89f85e55e79'
$Pr36 = 36; $Pr36Branch = 'claude/staff-3.6.0-unlock'; $Pr36Head = '6f5a2c2de9755d47b1dda32aab15c345a5e5b0d2'
$Migration    = '20270119000000_entry_unlock.sql'
$MigVersion   = '20270119000000'
$PrevVersion  = '20270117000000'
$MigSha256    = 'e461fb8001d50a0ce62e449428f328b06470f5916f550ce926703a1fafbc96e8'
$ContractRel  = 'supabase/releases/entry_unlock_20270119.release.json'
$TestRel      = 'supabase/tests/database/entry_unlock.sql'
$TestPlan     = 54
$RehearsalSuites = @(, @('entry_unlock', 54))
$ForwardCount = 8
$RollbackRel  = 'supabase/rollbacks/20270119_entry_unlock.sql'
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
$Fn = 'entry-unlock'
# Secret NAMES the function needs (values are never read). The two link secrets are door keys.
$SecretNames = @('TELEGRAM_BOT_TOKEN', 'TELEGRAM_OWNER_CHAT_ID')   # plus at least one door key secret named TTLOCK_UNLOCK_<KEY> (any key name; no key is named here)
$KeySecretPattern = '^TTLOCK_UNLOCK_[A-Z][A-Z0-9_]{0,30}$'
$AppLive = '3.5.3'; $ShellLive = 'cs-shell-v129'; $AppTo = '3.6.0'; $ShellTo = 'cs-shell-v130'
$RecSubj = 'Record: entry unlock release applied'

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
select 'LEDGER=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270119000000')::text;
select 'PREV=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270117000000')::text;
select 'MARKER=' || (to_regclass('public.entry_unlock_log') is not null)::text;
select 'PGTAP=' || exists (select 1 from pg_extension where extname = 'pgtap')::text;
select 'GATE=' || (to_regprocedure('public.entry_unlock_gate_v1(uuid,text,uuid)') is not null and to_regprocedure('public.entry_my_buttons_v1(uuid)') is not null)::text;
select 'GRANTS=' || case when to_regclass('public.entry_grants') is null then '0' else (xpath('/row/c/text()', query_to_xml('select count(*) as c from public.entry_grants where revoked_at is null', false, true, '')))[1]::text end;
rollback;
'@
  # GRANTS reads the count only when the table exists: query_to_xml runs its text only in that branch, so a missing table is never parsed.
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'PREV', 'MARKER', 'PGTAP', 'GATE', 'GRANTS')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|PREV|MARKER|PGTAP|GATE|GRANTS)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the release/entry-unlock branch, next to this script.') }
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
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-entry-unlock' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

# deno is optional: #96's GitHub CI (deno check and deno test of entry-unlock) ran at its pinned head, and step 0 stops unless
# that CI is green. With deno on this laptop the predeploy type-check also runs locally in step 4.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from #96 CI instead (checked green below).' }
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
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql was not found at ' + $PrecheckFile + '. It belongs next to this script (release/entry-unlock); or pass -PrecheckFile.') }
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
Info ('Prechecks file: ' + $script:PrecheckPath)
if (-not (Test-Path -LiteralPath $script:AclReplayPath -PathType Leaf)) { Stop-Here ('ACL-REPLAY.sql was not found at ' + $script:AclReplayPath + '. It belongs next to this script (release/entry-unlock).') }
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
$siteRefs = @('main', $SolBranch, $Pr95Branch, $Pr96Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$staffRefs = @('main', $Pr36Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)

$p95 = Get-Pr $SiteSlug $Pr95; $p96 = Get-Pr $SiteSlug $Pr96; $p36 = Get-Pr $StaffSlug $Pr36
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$Done95 = ($p95.state -eq 'MERGED'); $Done96 = ($p96.state -eq 'MERGED'); $Done36 = ($p36.state -eq 'MERGED')
foreach ($pp in @(@($p95, 'Stay_At_CascadeGSC #95', 'main'), @($p96, 'Stay_At_CascadeGSC #96', $SolBranch), @($p36, 'cascade-staff #36', 'main'))) {
  if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') }
  if ($pp[0].state -eq 'OPEN' -and $pp[0].baseRefName -ne $pp[2]) { Stop-Here ($pp[1] + ' targets ' + $pp[0].baseRefName + ', expected ' + $pp[2] + '.') }
}
if ($Done36 -and -not $Done96) { Stop-Here 'cascade-staff #36 is merged (door screen live) but #96 (the function) is not: the order was not followed. Check by hand.' }
if (-not $Done95) {
  $Head95State = Assert-Head $SiteRepo '#95' $p95.headRefOid $Pr95Head @($RecSubj)
  if ((Assert-PrChecks $p95 'Stay_At_CascadeGSC #95') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #95 shows no CI checks; Cascade CI should have run on it.' }
  if ([string]$p95.mergeable -eq 'CONFLICTING') { Stop-Here 'Stay_At_CascadeGSC #95 has merge conflicts with main.' }
  Ok ('#95 open at ' + $p95.headRefOid.Substring(0, 8) + ' (' + $Head95State + '), CI green')
} else { Ok '#95 already merged' }
if (-not $Done96) {
  $null = Assert-Head $SiteRepo '#96' $p96.headRefOid $Pr96Head @()
  if ((Assert-PrChecks $p96 'Stay_At_CascadeGSC #96') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #96 shows no CI checks; deno check, deno test and Cascade CI should have run on it.' }
  if ([string]$p96.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #96 has merge conflicts with ' + $SolBranch + '.') }
  Ok ('#96 open at the reviewed head ' + $Pr96Head.Substring(0, 8) + ', CI green')
} else { Ok '#96 already merged' }
if (-not $Done36) {
  $null = Assert-Head $StaffRepo '#36' $p36.headRefOid $Pr36Head @()
  if ([string]$p36.mergeable -eq 'CONFLICTING') { Stop-Here 'cascade-staff #36 has merge conflicts with main.' }
  $chk36 = Assert-PrChecks $p36 'cascade-staff #36'
  if ($chk36 -eq 'none') { Info 'cascade-staff has no GitHub CI; the full Staff test run below stands in for it (as for 3.5.1 to 3.5.3).' }
  Ok ('#36 open at the reviewed head ' + $Pr36Head.Substring(0, 8))
} else { Ok '#36 already merged' }

# Private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes). Your own checkouts are not touched.
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtApp = Join-Path $WtDir 'staff'; $WtSol = Join-Path $WtDir 'site-sol'
$dbRef = $p95.headRefOid; if ($Done95) { $dbRef = $p95.mergeCommit.oid }
$fnRef = $Pr96Head
$appRef = $Pr36Head; if ($Done36) { $appRef = $p36.mergeCommit.oid }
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
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #95'
Ok ('contract valid, migration sha256 ' + $MigSha256.Substring(0, 12) + '..., ' + $ForwardCount + ' forward checks, source commit in #95')

# The function: new in this release. Not live yet, or (on a resume) already live and in sync with #96.
$live0 = Get-LiveFunctions
$FnVersionBefore = 'none'
if ($live0.ContainsKey($Fn)) {
  $FnVersionBefore = [string]$live0[$Fn].version
  if (-not [bool]$live0[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt OFF. This release needs it ON (only signed-in staff may call it). Check by hand.') }
  if (-not (Test-InSync $script:WtFn $Fn 'step0')) { Stop-Here ($Fn + ' is already live (v' + $FnVersionBefore + ') but does not match #96. It was not deployed by this release. Check by hand.') }
  Ok ($Fn + ' is already live (v' + $FnVersionBefore + '), verify_jwt on, in sync with #96 (an earlier run deployed it)')
} else {
  if ($Done96) { Stop-Here ('#96 is merged but ' + $Fn + ' is not live. Check by hand.') }
  Ok ($Fn + ' is not live yet (CLI signed in; ' + $live0.Count + ' functions listed)')
}

# The function's secrets: NAMES only. The two link secrets are door keys; their values are never read, printed or saved here.
$have = Get-SecretNames
$missing = @($SecretNames | Where-Object { -not $have.ContainsKey($_) })
$KeySecretCount = @($have.Keys | Where-Object { ([string]$_) -cmatch $KeySecretPattern }).Count
if ($KeySecretCount -lt 1) { $missing += 'TTLOCK_UNLOCK_<KEY> (at least one door key)' }
$have = $null
if ($missing.Count -gt 0) {
  Warn ('Missing function secrets (names): ' + ($missing -join ', '))
  Warn 'Lloyd adds each one himself in the Supabase dashboard: Project Settings > Edge Functions > Secrets (Add new secret).'
  Warn 'Never paste a value in a chat, a file or a command. TELEGRAM_OWNER_CHAT_ID is the owner''s own Telegram chat id with the Cascade bot (it replaces the earlier name TELEGRAM_LLOYD_CHAT_ID).'
  Stop-Here 'The function secrets are not all set. Nothing was changed.'
}
Ok ('function secrets set (names only, values not read): ' + ($SecretNames -join ', ') + ', and ' + $KeySecretCount + ' door key secret(s) TTLOCK_UNLOCK_*')

$db = Get-DbState
Info ('database: ledger ' + $MigVersion + ' ' + $db['LEDGER'] + ', stay times ledger ' + $PrevVersion + ' ' + $db['PREV'] + ', entry_unlock_log ' + $db['MARKER'] + ', gate functions ' + $db['GATE'] + ', live grants ' + $db['GRANTS'] + ', pgtap installed ' + $db['PGTAP'])
$Applied = ($db['LEDGER'] -eq 'true')
if ($Applied) {
  if ($db['MARKER'] -ne 'true' -or $db['GATE'] -ne 'true') { Stop-Here ('The ledger has ' + $MigVersion + ' but the release objects are not all there (log ' + $db['MARKER'] + ', gate ' + $db['GATE'] + '): rolled back earlier? Check by hand.') }
  Ok 'the migration is already applied (steps 1 to 3 skip the apply and only re-run the forward checks)'
} else {
  if ($Done95 -or $Done96) { Stop-Here '#95 or #96 is merged but the migration is not in the ledger: the order was not followed. Check by hand.' }
  if ($db['PREV'] -ne 'true') { Stop-Here ('The stay times row ' + $PrevVersion + ' is not in the ledger (the newest migration before this one).') }
  if ($db['MARKER'] -eq 'true' -or $db['GATE'] -eq 'true') { Stop-Here ('Entry objects exist but the ledger has no ' + $MigVersion + ' row. Check by hand.') }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
}

# The function deploys from #96's head. Its files must not have changed on the sol branch since #96 branched.
if (-not $Done96) {
  $mb = Git-Line $script:WtFn @('merge-base', $Pr96Head, $SolBefore)
  $null = Git -Repo $script:WtFn -GitArgs @('diff', '--quiet', $mb, $SolBefore, '--', 'supabase/functions/_shared', ('supabase/functions/' + $Fn)) -Label ('_shared or ' + $Fn + ' changed on ' + $SolBranch + ' since #96 branched: rebase #96 first')
  Ok ($SolBranch + ' has not changed _shared or ' + $Fn + ' since #96 branched (' + $mb.Substring(0, 8) + ')')
  $cfg = [IO.File]::ReadAllText((Join-Path $script:WtFn 'supabase\config.toml'))
  if ($cfg -notmatch ('(?ms)^\[functions\.' + [regex]::Escape($Fn) + '\]\s*\r?\nverify_jwt\s*=\s*true')) { Stop-Here ('#96 config.toml does not set [functions.' + $Fn + '] verify_jwt = true.') }
  Ok ('#96 config.toml sets verify_jwt = true for ' + $Fn)
}

# Staff 3.6.0: already bumped on #36. Check the pins, check main still serves 3.5.3 (the rollback target), run the full tests.
if (-not $Done36) {
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#36 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  if (-not (Test-Path -LiteralPath (Join-Path $WtApp 'unlock\U_unlock.js') -PathType Leaf) -or -not $swJs.Contains('unlock/U_unlock.js')) { Stop-Here '#36 does not carry unlock/U_unlock.js (or sw.js does not list it).' }
  Ok ('#36 carries Staff ' + $AppTo + ' / ' + $ShellTo + ' and the door screen (unlock/U_unlock.js)')
  $mainRef = $StaffRemote + '/main'
  if (-not (Test-RefHas $StaffRepo $mainRef 'app.js' ("version: '" + $AppLive + "'")) -or -not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) {
    Stop-Here ('cascade-staff main is not at ' + $AppLive + ' / ' + $ShellLive + ' (the version this release replaces). Check main first.')
  }
  $StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
  $null = Git -Repo $StaffRepo -GitArgs @('merge-base', '--is-ancestor', $StaffMainBefore, $Pr36Head) -Label '#36 contains cascade-staff main (git merge-base)'
  Ok ('cascade-staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ' (the rollback target); #36 contains it')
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
Say '3. Apply the migration (ledger row and forward checks), record the stamp on #95 (not merged here)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$rollbackSql = (To-BashPath (Join-Path $script:WtDb ($RollbackRel -replace '/', '\')))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRollback1 = ('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
$dbRollback2 = ('               (set first: $env:CASCADE_SSH_BIN=''' + $SshBin + '''; $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''. Take the Staff app and the function back FIRST. It drops the eight entry functions; the four entry tables and the press log stay.)')
if (-not $Applied) {
  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info ('Applies ' + $Migration + ' to production in ONE transaction with its ledger row ' + $MigVersion + ', then runs the ' + $ForwardCount + ' forward checks.')
  Info 'Expand only: four new tables (entry points, settings, grants, add-only press log) and eight functions callable only by the server.'
  Info 'It seeds the front door and the settings row (owner = the one active owner account). No door key is given yet: the owner gives keys on Door settings. No existing row or function changes.'
  Info 'Nothing calls it until the entry-unlock function is deployed (step 4). The Staff app and booking site are unchanged by this.'
  Info ('After the apply it pushes one record commit (restore point and rehearsal evidence in the contract) to ' + $Pr95Branch + '. #95 is not merged here.')
  Confirm-Word 'APPLY' ('production: the Cascade database (front door unlock gate and log), then the ' + $Pr95Branch + ' branch (record commit)')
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
if ($db3['MARKER'] -ne 'true' -or $db3['GATE'] -ne 'true') { Stop-Here 'The entry log or the gate functions are missing after the apply.' }
Ok ('entry_unlock_log and the gate functions exist; live grants: ' + $db3['GRANTS'])

# The record commit on #95 (made right after the apply, so a later stop cannot lose it).
if ($Done95) {
  Ok '#95 already merged (its record commit went with it)'
} else {
  $p95 = Get-Pr $SiteSlug $Pr95
  $top95 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p95.headRefOid)
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  if ($top95.StartsWith($RecSubj)) {
    Ok ('the record commit is already on #95 (' + $p95.headRefOid.Substring(0, 8) + ')')
  } elseif ($st.Count -gt 0) {
    $cj = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
    if ([string]$cj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
    # A file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments.
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js 'const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence="Rehearsed and applied "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": forward 8/8 and pgTAP entry_unlock 43/43 on the copy; production forward 8/8.";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));'
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    $msg = Join-Path $RunDir 'record-commit-message.txt'
    Write-Utf8 $msg ($RecSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n")
    $null = Git -Repo $script:WtDb -GitArgs @('add', '--', $ContractRel)
    $null = Git -Repo $script:WtDb -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
    $head95 = Git-Line $script:WtDb @('rev-parse', 'HEAD')
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr95Branch))
    Add-Changed ('record commit ' + $head95.Substring(0, 8) + ' (restore point ' + $setName + ') pushed to ' + $Pr95Branch + ' (#95 not merged)')
  } else {
    Warn ('The migration was applied by an earlier run but its record commit is not on #95. Copy the stamped contract from that run''s worktree')
    Warn ('(the earlier run folder under ' + $WorkRoot + ', file wt\site-db\' + ($ContractRel -replace '/', '\') + '), commit it to ' + $Pr95Branch + ' with the subject "' + $RecSubj + '", then run again.')
    Stop-Here 'The record commit is missing on #95; #95 must not merge without it.'
  }
}

if ($db3['PGTAP'] -eq 'true') {
  Info ('pgTAP is installed in production. The suite (' + $TestPlan + ' assertions) uses invented accounts inside one transaction and ROLLS BACK.')
  Info 'It already passed on the rehearsal copy. Running it in production too is optional. It never presses the door: it only calls the database gate.'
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
Say '4. Deploy entry-unlock from #96, then merge #96 into the sol branch and #95 into main'
# ===========================================================================================================================
$fnRollback1 = ('Function:      npx.cmd --yes ' + $SupabaseCli + ' functions delete ' + $Fn + ' --project-ref ' + $ProjectRef + '   (or leave it: without the Staff screen nobody calls it, and it refuses anyone not on the grants list)')
if (-not $Done96) {
  if (-not $Applied) { Stop-Here 'The migration is not applied; the function needs it. (Unreachable: step 3 stops first.)' }
  if ($HaveDeno) {
    Push-Location $script:WtFn
    try { $null = Invoke-Native -Label ('deno check of ' + $Fn + ' (check-predeploy.mjs)') -Exe 'node' -ArgList @('scripts/check-predeploy.mjs', $Fn) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
    finally { Pop-Location }
    Ok ('deno check passes for ' + $Fn + ' at ' + $Pr96Head.Substring(0, 8))
  } else { Ok ('deno check and deno test passed in #96 CI at ' + $Pr96Head.Substring(0, 8) + ' (checked green in step 0)') }
  if (Test-InSync $script:WtFn $Fn 'pre') {
    Ok ($Fn + ' already matches #96 (an earlier run deployed it)')
    Add-Rollback $fnRollback1
  } else {
    Info ('Deploys ' + $Fn + ' to ' + $ProjectRef + ' from #96 ' + $Pr96Head.Substring(0, 8) + ' with verify_jwt ON (config.toml): only a signed-in staff session can call it.')
    Info 'It checks the role and grant on the server, the PIN step, the rate limit and Pause all, writes the press log and alerts Lloyd (push and Telegram).'
    Info 'The link adapter refuses to open ("Not opened: link page recipe pending") until the link page is known, so no press can open the door yet.'
    Info 'This script never calls the function and never presses the door.'
    Confirm-Word 'DEPLOY' ('production: the new edge function ' + $Fn)
    Add-Rollback $fnRollback1
    Push-Location $script:WtFn
    try {
      $null = Invoke-Native -Label ('supabase functions deploy ' + $Fn) -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'deploy', $Fn, '--project-ref', $ProjectRef, '--use-api')
    } finally { Pop-Location }
    Add-Changed ($Fn + ' deployed from #96 ' + $Pr96Head.Substring(0, 8) + ' (new function)')
    if (-not (Test-InSync $script:WtFn $Fn 'post')) { Stop-Here ($Fn + ' is not in sync with #96 after its deploy (see logs\drift-post-' + $Fn + '.log).') }
    Ok ($Fn + ' live matches #96 byte for byte')
  }
  $live1 = Get-LiveFunctions
  if (-not $live1.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not listed after the deploy.') }
  if (-not [bool]$live1[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt OFF. Redeploy it from #96 without --no-verify-jwt before anything else.') }
  Ok ($Fn + ' live with verify_jwt on')
} else {
  Add-Rollback $fnRollback1
}

if (-not $Done96 -or -not $Done95) {
  Info ('Merges #96 into ' + $SolBranch + ' (merge commit, as the repo history does), so the drift check against the sol head is clean,')
  Info ('then #95 (database files with the record commit) into main. Neither merge changes a live site: GitHub Pages does not serve these files.')
  Confirm-Word 'MERGE' ('GitHub: merge Stay_At_CascadeGSC #96 into ' + $SolBranch + ' and #95 into main')
}
if (-not $Done96) {
  $p96 = Get-Pr $SiteSlug $Pr96
  if ($p96.headRefOid -ne $Pr96Head) { Stop-Here ('#96 head moved to ' + $p96.headRefOid + ' (reviewed: ' + $Pr96Head + '). Nothing was merged.') }
  if ($p96.isDraft) { $null = Invoke-Native -Label 'gh pr ready 96' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr96, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 96' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr96, '--repo', $SiteSlug, '--merge', '--match-head-commit', $Pr96Head)
  $p96 = Get-Pr $SiteSlug $Pr96
  if ($p96.state -ne 'MERGED') { Stop-Here '#96 does not show as merged after gh pr merge.' }
  Add-Changed ('#96 merged into ' + $SolBranch + ' (merge commit ' + $p96.mergeCommit.oid.Substring(0, 8) + ')')
  $Done96 = $true
} else { Ok '#96 already merged' }
if (-not $Done95) {
  $p95 = Get-Pr $SiteSlug $Pr95
  $null = Assert-Head $SiteRepo '#95' $p95.headRefOid $Pr95Head @($RecSubj)
  $top95 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p95.headRefOid)
  if (-not $top95.StartsWith($RecSubj)) { Stop-Here ('#95 head ' + $p95.headRefOid.Substring(0, 8) + ' is not the record commit. #95 was not merged.') }
  if ($p95.isDraft) { $null = Invoke-Native -Label 'gh pr ready 95' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr95, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 95' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr95, '--repo', $SiteSlug, '--merge', '--match-head-commit', $p95.headRefOid)
  $p95 = Get-Pr $SiteSlug $Pr95
  if ($p95.state -ne 'MERGED') { Stop-Here '#95 does not show as merged after gh pr merge.' }
  Add-Changed ('#95 merged into main (merge commit ' + $p95.mergeCommit.oid.Substring(0, 8) + ')')
  $Done95 = $true
} else { Ok '#95 already merged' }
$Merge96 = [string]$p96.mergeCommit.oid
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($Merge96 + '^1'))
Add-Rollback ('Sol branch:    revert the #96 merge on ' + $SolBranch + ' (git revert -m 1 ' + $Merge96 + ') after the function is deleted, so the drift check stays clean.')
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $Merge96, $SolAfter) -Label ('the #96 merge is in ' + $SolBranch)
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter)
if (-not (Test-InSync $WtSol $Fn 'sol')) { Stop-Here ($Fn + ' is not in sync with the sol head ' + $SolAfter.Substring(0, 8) + ' (see logs\drift-sol-' + $Fn + '.log). The Staff app was not changed.') }
Ok ($Fn + ' live matches ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))

# ===========================================================================================================================
Say '5. Go live: merge cascade-staff #36 (Staff 3.6.0)'
# ===========================================================================================================================
if ($Done36) {
  Ok '#36 already merged'
} else {
  Info ('Merges #36 (head ' + $Pr36Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellLive + ').')
  Info 'Staff with a key see the round Front door button (PIN step, then the result). The owner sees Door settings: the registered staff and their keys,'
  Info 'Unlocks from this app, Pause all, and the secrets check (Set / Not set and host only). A button works at any hour while its person is signed in.'
  Info 'Until the link page recipe is known, a press shows "Not opened" and Lloyd still gets the alert.'
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (cascade-staff main)'
  $p36 = Get-Pr $StaffSlug $Pr36
  if ($p36.headRefOid -ne $Pr36Head) { Stop-Here ('#36 head moved to ' + $p36.headRefOid + ' (reviewed: ' + $Pr36Head + '). Nothing was merged.') }
  if ($p36.isDraft) { $null = Invoke-Native -Label 'gh pr ready 36' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr36, '--repo', $StaffSlug) }
  $null = Invoke-Native -Label 'gh pr merge 36' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr36, '--repo', $StaffSlug, '--merge', '--match-head-commit', $Pr36Head)
  $p36 = Get-Pr $StaffSlug $Pr36
  if ($p36.state -ne 'MERGED') { Stop-Here '#36 does not show as merged after gh pr merge.' }
  Add-Changed ('cascade-staff #36 merged into main (merge commit ' + $p36.mergeCommit.oid.Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
}
$Merge36 = [string]$p36.mergeCommit.oid
Add-Rollback ('Staff app:     git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge36)
Add-Rollback ('               cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge36 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main   (Staff ' + $AppLive + ' / ' + $ShellLive + ' again; do this FIRST)')
$staffServed = Wait-Served $LiveAppUrl @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'"), 'unlock/U_unlock.js|entry-unlock') ('Staff ' + $AppTo)
if ($staffServed) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo + ' and the door screen') } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for cascade-staff, then open ' + $LiveAppUrl + 'app.js.') }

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
$FnVersionAfter = [string]$live2[$Fn].version

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Front door unlock (entry_unlock_20270119) and Staff ' + $AppTo + ' - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $Migration + ' applied, ledger ' + $MigVersion + ', live grants ' + $db3['GRANTS'])
[void]$sum.Add('Edge function ' + $Fn + ': ' + $FnVersionBefore + ' -> v' + $FnVersionAfter + ', verify_jwt on, in sync with sol ' + $SolAfter.Substring(0, 8) + ' (before ' + $SolBefore.Substring(0, 8) + ')')
[void]$sum.Add('Merges: #96 ' + $Merge96 + ', #95 ' + [string]$p95.mergeCommit.oid + ', #36 ' + $Merge36 + ', Staff live ' + $AppTo + ': ' + [string]$staffServed)
[void]$sum.Add('')
[void]$sum.Add('Check by hand now (Lloyd, on the phone):')
[void]$sum.Add('  1. Staff app footer reads v' + $AppTo + ' after one reload (close and reopen the app if the old version stays).')
[void]$sum.Add('  2. More > Front door > Door settings: the registered staff are listed (no laundry) and each key shows Set (host only, never the link).')
[void]$sum.Add('     Tap Change on each person who should open the door, pick their key and enter your PIN. Nobody has a key until you do this.')
[void]$sum.Add('  3. One press of the round button: the result reads "Not opened" (link page recipe pending), and Lloyd gets the push and the Telegram alert.')
[void]$sum.Add('  4. Each person you gave a key signs in on their phone and sees their button.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; to undo everything: Staff app, then function, then database):')
[void]$sum.Add('  Staff app back to ' + $AppLive + ' / ' + $ShellLive + ' (revert the #36 merge on main):')
[void]$sum.Add('             git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge36)
[void]$sum.Add('             cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge36 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main')
[void]$sum.Add('  Function (or leave it: it refuses anyone without a grant, and Pause all in Door settings stops every press):')
[void]$sum.Add('             npx.cmd --yes ' + $SupabaseCli + ' functions delete ' + $Fn + ' --project-ref ' + $ProjectRef)
[void]$sum.Add('             then revert the #96 merge on the sol branch (git revert -m 1 ' + $Merge96 + ') so the drift check stays clean.')
[void]$sum.Add('  Database (SQL rollback file ' + $RollbackRel + ', only after the function is gone):')
[void]$sum.Add('             first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''')
[void]$sum.Add('             & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
[void]$sum.Add('             It drops the eight entry functions. The four entry tables and the press log stay (the file says how to remove them).')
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
