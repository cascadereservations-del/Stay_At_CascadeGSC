# Release-EntryDefaultKeys.ps1
# Production release of "the door works out of the box" (entry_default_keys_20270121): every active cleaner account gets the honey key and every
# active owner and admin account the lloyd key by role (no setup step), plus the Staff door access switch for owner and admin accounts
# (on by default; off at once; on again only with the PIN). The entry-unlock function adds the switch action, and Staff 3.8.1 (cs-shell-v132)
# shows the navy Front door card on Today and the switch on the door screen. The PIN on every press and the owner alert on every unlock are unchanged.
# Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/entry-default-keys):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "...\release\entry-default-keys\Release-EntryDefaultKeys.ps1"
#   where "..." is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql and ACL-REPLAY.sql are in the same folder as this script. The Stay_At_CascadeGSC clone is found from this script's own checkout.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\cascade-staff"  -AllowNoBrowser
#
# What ships (heads pinned below):
#   Stay_At_CascadeGSC #98  claude/entry-default-keys      -> main                          migration 20270121000000_entry_default_keys.sql,
#                                                                                             pgTAP (entry_default_keys 34, entry_unlock 54), rollback, contract
#   Stay_At_CascadeGSC #99  claude/entry-default-keys-sol  -> codex/cascade-waves-0-1-sol    entry-unlock: the staff switch action, staff_on and can_switch
#   cascade-staff      #41  claude/staff-door-today        -> main                          Staff 3.8.1 (cs-shell-v132): Front door card on Today, switch
#
# THE UNLOCK LINKS ARE DOOR KEYS. This script never reads, prints or calls them. It only checks that the secret NAMES exist
# (supabase secrets list, names only), and it never presses the door button. Lloyd tests the button himself after go-live.
#
# Steps (stops at the first failure):
#   0. Read-only: tools, repos, PR heads and CI, release contract, Supabase CLI login, entry-unlock live and in sync with the sol branch (or with
#      #99 on a resume), the secret names, database state, PRECHECKS.sql, Staff 3.8.1 pins, Staff main still 3.8.0, and the full Staff test run.
#   1. PRECHECKS.sql again (read-only): every row must be ok.
#   2. Encrypted backup, restore proof, rehearsal of the migration and the pgTAP suites entry_default_keys and entry_unlock on a copy.
#      The copy gets production's real grants first (ACL-REPLAY.sql, read-only), because the backup is taken without grants.
#   3. Apply the migration in one transaction with its ledger row and 6 forward checks, push the record commit to #98 (not merged here). [types APPLY]
#   4. Deploy entry-unlock from #99 (verify_jwt on, drift-checked against #99).                                           [types DEPLOY]
#      Then merge #99 into the sol branch and #98 into main, and check the function against the merged sol head.          [types MERGE]
#   5. Go live: merge cascade-staff #41 (Staff 3.8.1, wait for Pages).                                                   [types GOLIVE]
#   6. Full drift check of every live function (reported, not fixed).
# Ends with a summary and the exact rollback commands (also saved in the run folder). Rollback order: Staff app, function, database.
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: an applied migration (ledger row), a pushed record commit, a function already in sync with #99,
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

# ---- pinned release facts (2026-12-19) ------------------------------------------------------------------------------------
$SiteSlug    = 'cascadereservations-del/Stay_At_CascadeGSC'
$StaffSlug   = 'cascadereservations-del/cascade-staff'
$SolBranch   = 'codex/cascade-waves-0-1-sol'
$Pr98 = 98; $Pr98Branch = 'claude/entry-default-keys';     $Pr98Head = '0fa721ce13f1ea89239762156230163ce45d7fa6'
$Pr99 = 99; $Pr99Branch = 'claude/entry-default-keys-sol'; $Pr99Head = 'af291946a1802908be032f23ede8f2252de1746a'
$Pr41 = 41; $Pr41Branch = 'claude/staff-door-today';       $Pr41Head = '4875062be3bf4ece696b92d4fbfc46296948cb3e'
$Migration    = '20270121000000_entry_default_keys.sql'
$MigVersion   = '20270121000000'
$PrevVersion  = '20270120000000'
$BaseVersion  = '20270119000000'
$MigSha256    = '51e30c24d492ce7ad14cb4eea03dd99939714ddfbfc759feb4d14a25044af6ab'
$ContractRel  = 'supabase/releases/entry_default_keys_20270121.release.json'
$TestRel      = 'supabase/tests/database/entry_default_keys.sql'
$TestPlan     = 34
$RehearsalSuites = @(@('entry_default_keys', 34), @('entry_unlock', 54))
$ForwardCount = 6
$RollbackRel  = 'supabase/rollbacks/20270121_entry_default_keys.sql'
$PreSqlRel    = 'supabase/releases/support/s136_pre_grants.sql'
$AclRoles = 'public|anon|authenticated|service_role'
$AclShapes = @(
  ('^do \$acl\$ declare r text; begin foreach r in array array\[''anon'', ''authenticated'', ''service_role''\] loop if not exists \(select 1 from pg_roles where rolname = r\) then execute format\(''create role %I nologin noinherit'', r\); end if; end loop; end \$acl\$;$'),
  ('^revoke all on (schema public|all (routines|tables|sequences) in schema public) from public, anon, authenticated, service_role;$'),
  ('^grant [^;]+ to (' + $AclRoles + ')( with grant option)?;$'),
  ('^do \$g\$ begin grant [^;]+ to (' + $AclRoles + ')( with grant option)?; exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name then raise warning ''acl replay skipped \(not on the copy\): %'', sqlerrm; end \$g\$;$'),
  ('^alter default privileges( in schema public)? grant [A-Z, ]+ on (tables|sequences|functions|types|schemas) to (' + $AclRoles + ')( with grant option)?;$'),
  ('^alter default privileges revoke all on (tables|sequences|functions|types|schemas) from public, anon, authenticated, service_role;$'))
$PrecheckRows = 9
$Fn = 'entry-unlock'
# Secret NAMES the function needs (values are never read). The two link secrets are door keys.
$SecretNames = @('TELEGRAM_BOT_TOKEN', 'TELEGRAM_FINANCE_CHAT_ID')   # plus at least one door key secret named TTLOCK_UNLOCK_<KEY> (any key name; no key is named here)
$KeySecretPattern = '^TTLOCK_UNLOCK_[A-Z][A-Z0-9_]{0,30}$'
$AppLive = '3.8.0'; $ShellLive = 'cs-shell-v131'; $AppTo = '3.8.1'; $ShellTo = 'cs-shell-v132'
$RecSubj = 'Record: entry default keys release applied'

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
select 'LEDGER=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270121000000')::text;
select 'PREV=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270120000000')::text;
select 'BASE=' || exists (select 1 from supabase_migrations.schema_migrations where version = '20270119000000')::text;
select 'MARKER=' || (to_regclass('public.entry_default_keys') is not null)::text;
select 'PGTAP=' || exists (select 1 from pg_extension where extname = 'pgtap')::text;
select 'GATE=' || (to_regprocedure('public.entry_set_staff_v1(uuid,boolean)') is not null and to_regprocedure('public.entry_effective_key(uuid,text)') is not null)::text;
select 'GRANTS=' || case when to_regclass('public.entry_grants') is null then '0' else (xpath('/row/c/text()', query_to_xml('select count(*) as c from public.entry_grants where revoked_at is null', false, true, '')))[1]::text end;
rollback;
'@
  # GRANTS reads the count only when the table exists: query_to_xml runs its text only in that branch, so a missing table is never parsed.
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'PREV', 'BASE', 'MARKER', 'PGTAP', 'GATE', 'GRANTS')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|PREV|BASE|MARKER|PGTAP|GATE|GRANTS)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the release/entry-default-keys branch, next to this script.') }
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
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-entry-default-keys' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

# deno is optional: #99's GitHub CI (deno check and deno test of entry-unlock) ran at its pinned head, and step 0 stops unless
# that CI is green. With deno on this laptop the predeploy type-check also runs locally in step 4.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from #99 CI instead (checked green below).' }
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
if (-not (Test-Path -LiteralPath $PrecheckFile -PathType Leaf)) { Stop-Here ('PRECHECKS.sql was not found at ' + $PrecheckFile + '. It belongs next to this script (release/entry-default-keys); or pass -PrecheckFile.') }
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
Info ('Prechecks file: ' + $script:PrecheckPath)
if (-not (Test-Path -LiteralPath $script:AclReplayPath -PathType Leaf)) { Stop-Here ('ACL-REPLAY.sql was not found at ' + $script:AclReplayPath + '. It belongs next to this script (release/entry-default-keys).') }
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
$siteRefs = @('main', $SolBranch, $Pr98Branch, $Pr99Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$staffRefs = @('main', $Pr41Branch) | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)

$p98 = Get-Pr $SiteSlug $Pr98; $p99 = Get-Pr $SiteSlug $Pr99; $p41 = Get-Pr $StaffSlug $Pr41
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$Done98 = ($p98.state -eq 'MERGED'); $Done99 = ($p99.state -eq 'MERGED'); $Done41 = ($p41.state -eq 'MERGED')
foreach ($pp in @(@($p98, 'Stay_At_CascadeGSC #98', 'main'), @($p99, 'Stay_At_CascadeGSC #99', $SolBranch), @($p41, 'cascade-staff #41', 'main'))) {
  if ($pp[0].state -eq 'CLOSED') { Stop-Here ($pp[1] + ' is closed without merging.') }
  if ($pp[0].state -eq 'OPEN' -and $pp[0].baseRefName -ne $pp[2]) { Stop-Here ($pp[1] + ' targets ' + $pp[0].baseRefName + ', expected ' + $pp[2] + '.') }
}
if ($Done41 -and -not $Done99) { Stop-Here 'cascade-staff #41 is merged (door screen live) but #99 (the function) is not: the order was not followed. Check by hand.' }
if (-not $Done98) {
  $Head98State = Assert-Head $SiteRepo '#98' $p98.headRefOid $Pr98Head @($RecSubj)
  if ((Assert-PrChecks $p98 'Stay_At_CascadeGSC #98') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #98 shows no CI checks; Cascade CI should have run on it.' }
  if ([string]$p98.mergeable -eq 'CONFLICTING') { Stop-Here 'Stay_At_CascadeGSC #98 has merge conflicts with main.' }
  Ok ('#98 open at ' + $p98.headRefOid.Substring(0, 8) + ' (' + $Head98State + '), CI green')
} else { Ok '#98 already merged' }
if (-not $Done99) {
  $null = Assert-Head $SiteRepo '#99' $p99.headRefOid $Pr99Head @()
  if ((Assert-PrChecks $p99 'Stay_At_CascadeGSC #99') -eq 'none') { Stop-Here 'Stay_At_CascadeGSC #99 shows no CI checks; deno check, deno test and Cascade CI should have run on it.' }
  if ([string]$p99.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #99 has merge conflicts with ' + $SolBranch + '.') }
  Ok ('#99 open at the reviewed head ' + $Pr99Head.Substring(0, 8) + ', CI green')
} else { Ok '#99 already merged' }
if (-not $Done41) {
  $null = Assert-Head $StaffRepo '#41' $p41.headRefOid $Pr41Head @()
  if ([string]$p41.mergeable -eq 'CONFLICTING') { Stop-Here 'cascade-staff #41 has merge conflicts with main.' }
  $chk41 = Assert-PrChecks $p41 'cascade-staff #41'
  if ($chk41 -eq 'none') { Info 'cascade-staff has no GitHub CI; the full Staff test run below stands in for it (as for every Staff release).' }
  Ok ('#41 open at the reviewed head ' + $Pr41Head.Substring(0, 8))
} else { Ok '#41 already merged' }

# Private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes). Your own checkouts are not touched.
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtApp = Join-Path $WtDir 'staff'; $WtSol = Join-Path $WtDir 'site-sol'
$dbRef = $p98.headRefOid; if ($Done98) { $dbRef = $p98.mergeCommit.oid }
$fnRef = $Pr99Head
$appRef = $Pr41Head; if ($Done41) { $appRef = $p41.mergeCommit.oid }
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
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in #98'
Ok ('contract valid, migration sha256 ' + $MigSha256.Substring(0, 12) + '..., ' + $ForwardCount + ' forward checks, source commit in #98')

# The function: live since the entry unlock release. Before this release it matches the sol branch head; on a resume it matches #99.
$live0 = Get-LiveFunctions
if (-not $live0.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not live. The entry unlock release (Dec 18) deployed it; check by hand.') }
$FnVersionBefore = [string]$live0[$Fn].version
if (-not [bool]$live0[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt OFF. This release needs it ON (only signed-in staff may call it). Check by hand.') }
# The sol head before #99 (the function this release replaces, and its rollback target). On a resume after the merge: the merge's first parent.
$SolBase = $SolBefore
if ($Done99) { $SolBase = Git-Line $SiteRepo @('rev-parse', ([string]$p99.mergeCommit.oid + '^1')) }
$script:WtSol0 = Join-Path $WtDir 'site-sol-before'
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtSol0, $SolBase)
$FnDeployed = $false
if (Test-InSync $script:WtFn $Fn 'step0') {
  $FnDeployed = $true
  Ok ($Fn + ' is live (v' + $FnVersionBefore + '), verify_jwt on, already in sync with #99 (an earlier run deployed it)')
} elseif ($Done99) {
  Stop-Here ('#99 is merged but the live ' + $Fn + ' does not match it. Check by hand.')
} elseif (Test-InSync $script:WtSol0 $Fn 'step0-sol') {
  Ok ($Fn + ' is live (v' + $FnVersionBefore + '), verify_jwt on, in sync with ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' (the version this release replaces and the rollback target)')
} else {
  Stop-Here ($Fn + ' is live (v' + $FnVersionBefore + ') but matches neither ' + $SolBranch + ' nor #99. Someone deployed it by hand; check first.')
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
  Warn 'Never paste a value in a chat, a file or a command. TELEGRAM_FINANCE_CHAT_ID is the owner''s Telegram chat (Telegram Finance); the Staff app push is the main owner alert.'
  Stop-Here 'The function secrets are not all set. Nothing was changed.'
}
Ok ('function secrets set (names only, values not read): ' + ($SecretNames -join ', ') + ', and ' + $KeySecretCount + ' door key secret(s) TTLOCK_UNLOCK_*')

$db = Get-DbState
Info ('database: ledger ' + $MigVersion + ' ' + $db['LEDGER'] + ', admin marks ledger ' + $PrevVersion + ' ' + $db['PREV'] + ', entry unlock ledger ' + $BaseVersion + ' ' + $db['BASE'] + ', entry_default_keys ' + $db['MARKER'] + ', switch functions ' + $db['GATE'] + ', live owner-set keys ' + $db['GRANTS'] + ', pgtap installed ' + $db['PGTAP'])
if ($db['BASE'] -ne 'true') { Stop-Here ('The entry unlock row ' + $BaseVersion + ' is not in the ledger: this release builds on it. Check by hand.') }
$Applied = ($db['LEDGER'] -eq 'true')
if ($Applied) {
  if ($db['MARKER'] -ne 'true' -or $db['GATE'] -ne 'true') { Stop-Here ('The ledger has ' + $MigVersion + ' but the release objects are not all there (entry_default_keys ' + $db['MARKER'] + ', switch functions ' + $db['GATE'] + '): rolled back earlier? Check by hand.') }
  Ok 'the migration is already applied (steps 1 to 3 skip the apply and only re-run the forward checks)'
} else {
  if ($Done98 -or $Done99) { Stop-Here '#98 or #99 is merged but the migration is not in the ledger: the order was not followed. Check by hand.' }
  if ($db['PREV'] -ne 'true') { Stop-Here ('The admin marks row ' + $PrevVersion + ' is not in the ledger (the newest migration before this one).') }
  if ($db['MARKER'] -eq 'true' -or $db['GATE'] -eq 'true') { Stop-Here ('Entry objects exist but the ledger has no ' + $MigVersion + ' row. Check by hand.') }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
}

# The function deploys from #99's head. Its files must not have changed on the sol branch since #99 branched.
if (-not $Done99) {
  $mb = Git-Line $script:WtFn @('merge-base', $Pr99Head, $SolBefore)
  $null = Git -Repo $script:WtFn -GitArgs @('diff', '--quiet', $mb, $SolBefore, '--', 'supabase/functions/_shared', ('supabase/functions/' + $Fn)) -Label ('_shared or ' + $Fn + ' changed on ' + $SolBranch + ' since #99 branched: rebase #99 first')
  Ok ($SolBranch + ' has not changed _shared or ' + $Fn + ' since #99 branched (' + $mb.Substring(0, 8) + ')')
  $cfg = [IO.File]::ReadAllText((Join-Path $script:WtFn 'supabase\config.toml'))
  if ($cfg -notmatch ('(?ms)^\[functions\.' + [regex]::Escape($Fn) + '\]\s*\r?\nverify_jwt\s*=\s*true')) { Stop-Here ('#99 config.toml does not set [functions.' + $Fn + '] verify_jwt = true.') }
  Ok ('#99 config.toml sets verify_jwt = true for ' + $Fn)
}

# Staff 3.8.1: already bumped on #41. Check the pins, check main still serves 3.8.0 (the rollback target), run the full tests.
if (-not $Done41) {
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#41 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  $unl = [IO.File]::ReadAllText((Join-Path $WtApp 'unlock\U_unlock.js'), $enc)
  if (-not $unl.Contains('staff_off') -or -not $unl.Contains('link_page') -or -not $appJs.Contains('function U_todayCard')) { Stop-Here '#41 does not carry the staff switch and the door page button (unlock/U_unlock.js) or the Front door card on Today (app.js U_todayCard).' }
  Ok ('#41 carries Staff ' + $AppTo + ' / ' + $ShellTo + ', the Front door card on Today and the staff switch')
  $mainRef = $StaffRemote + '/main'
  if (-not (Test-RefHas $StaffRepo $mainRef 'app.js' ("version: '" + $AppLive + "'")) -or -not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) {
    Stop-Here ('cascade-staff main is not at ' + $AppLive + ' / ' + $ShellLive + ' (the version this release replaces). Check main first.')
  }
  $StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
  $null = Git -Repo $StaffRepo -GitArgs @('merge-base', '--is-ancestor', $StaffMainBefore, $Pr41Head) -Label '#41 contains cascade-staff main (git merge-base)'
  Ok ('cascade-staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ' (the rollback target); #41 contains it')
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
Say '3. Apply the migration (ledger row and forward checks), record the stamp on #98 (not merged here)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$rollbackSql = (To-BashPath (Join-Path $script:WtDb ($RollbackRel -replace '/', '\')))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRollback1 = ('Database:      & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
$dbRollback2 = ('               (set first: $env:CASCADE_SSH_BIN=''' + $SshBin + '''; $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''. Take the Staff app and the function back FIRST. It puts back the entry unlock functions and drops the switch columns, entry_default_keys and the new functions; owner-set keys and the press log stay.)')
if (-not $Applied) {
  $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
  $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
  Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
  $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
  Info ('Applies ' + $Migration + ' to production in ONE transaction with its ledger row ' + $MigVersion + ', then runs the ' + $ForwardCount + ' forward checks.')
  Info 'Expand only: the staff door switch on the settings row (on by default), the table entry_default_keys (server only) seeded by role:'
  Info '  cleaner -> honey key, owner and admin -> lloyd key (key names, not people; laundry never has a key), four server-only functions,'
  Info '  and the four door functions replaced with the same signatures and grants, so a key comes from the owner''s choice, else the role default.'
  Info 'From this moment the live Staff 3.8.0 already shows the door button to every active cleaner, owner and admin account (no setup step).'
  Info 'Every press still needs the PIN and still alerts the owner. After the PIN the phone opens that key''s saved door page; the person taps Unlock there.'
  Info ('After the apply it pushes one record commit (restore point and rehearsal evidence in the contract) to ' + $Pr98Branch + '. #98 is not merged here.')
  Confirm-Word 'APPLY' ('production: the Cascade database (door keys by role and the staff switch), then the ' + $Pr98Branch + ' branch (record commit)')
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
if ($db3['MARKER'] -ne 'true' -or $db3['GATE'] -ne 'true') { Stop-Here 'entry_default_keys or the switch functions are missing after the apply.' }
Ok ('entry_default_keys and the switch functions exist; live owner-set keys: ' + $db3['GRANTS'])

# The record commit on #98 (made right after the apply, so a later stop cannot lose it).
if ($Done98) {
  Ok '#98 already merged (its record commit went with it)'
} else {
  $p98 = Get-Pr $SiteSlug $Pr98
  $top98 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p98.headRefOid)
  $st = @((Git -Repo $script:WtDb -GitArgs @('status', '--porcelain', '--', $ContractRel) -Capture).Out | Where-Object { $_ })
  if ($top98.StartsWith($RecSubj)) {
    Ok ('the record commit is already on #98 (' + $p98.headRefOid.Substring(0, 8) + ')')
  } elseif ($st.Count -gt 0) {
    $cj = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
    if ([string]$cj.backup.restore_point -match '(cascade-supabase-\d{8}T\d{6}Z)$') { $setName = $Matches[1] }
    # A file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments.
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js 'const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence="Rehearsed and applied "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": forward 6/6 and pgTAP entry_default_keys 34/34 and entry_unlock 54/54 on the copy; production forward 6/6.";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));'
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    $msg = Join-Path $RunDir 'record-commit-message.txt'
    Write-Utf8 $msg ($RecSubj + ' ' + (Get-Date -Format 'yyyy-MM-dd') + ', restore point ' + $setName + "`n")
    $null = Git -Repo $script:WtDb -GitArgs @('add', '--', $ContractRel)
    $null = Git -Repo $script:WtDb -GitArgs @('commit', '--quiet', '-F', $msg) -Label 'git commit of the release record (is your git user.name and user.email set?)'
    $head98 = Git-Line $script:WtDb @('rev-parse', 'HEAD')
    $null = Git -Repo $script:WtDb -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $Pr98Branch))
    Add-Changed ('record commit ' + $head98.Substring(0, 8) + ' (restore point ' + $setName + ') pushed to ' + $Pr98Branch + ' (#98 not merged)')
  } else {
    Warn ('The migration was applied by an earlier run but its record commit is not on #98. Copy the stamped contract from that run''s worktree')
    Warn ('(the earlier run folder under ' + $WorkRoot + ', file wt\site-db\' + ($ContractRel -replace '/', '\') + '), commit it to ' + $Pr98Branch + ' with the subject "' + $RecSubj + '", then run again.')
    Stop-Here 'The record commit is missing on #98; #98 must not merge without it.'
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
Say '4. Deploy entry-unlock from #99, then merge #99 into the sol branch and #98 into main'
# ===========================================================================================================================
$fnRollback1 = ('Function:      cd "' + $script:WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --use-api   (the version before this release, ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ')')
if (-not $Done99) {
  if (-not $Applied) { Stop-Here 'The migration is not applied; the function needs it. (Unreachable: step 3 stops first.)' }
  if ($HaveDeno) {
    Push-Location $script:WtFn
    try { $null = Invoke-Native -Label ('deno check of ' + $Fn + ' (check-predeploy.mjs)') -Exe 'node' -ArgList @('scripts/check-predeploy.mjs', $Fn) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
    finally { Pop-Location }
    Ok ('deno check passes for ' + $Fn + ' at ' + $Pr99Head.Substring(0, 8))
  } else { Ok ('deno check and deno test passed in #99 CI at ' + $Pr99Head.Substring(0, 8) + ' (checked green in step 0)') }
  if (Test-InSync $script:WtFn $Fn 'pre') {
    Ok ($Fn + ' already matches #99 (an earlier run deployed it)')
    Add-Rollback $fnRollback1
  } else {
    Info ('Updates ' + $Fn + ' (live v' + $FnVersionBefore + ') on ' + $ProjectRef + ' from #99 ' + $Pr99Head.Substring(0, 8) + ' with verify_jwt ON (config.toml).')
    Info 'Adds the staff switch action (owner and admin only: off at once, on again only with the PIN) and tells the app whether staff access is on.'
    Info 'Unchanged: the PIN on every press, the rate limit, Pause all, the press log and the owner alert on every unlock (push and Telegram).'
    Info 'After this deploy, a press with the right PIN opens that key''s saved door page on the phone. The link is never logged or alerted.'
    Info 'This script never calls the function and never presses the door.'
    Confirm-Word 'DEPLOY' ('production: the edge function ' + $Fn + ' (update)')
    Add-Rollback $fnRollback1
    Push-Location $script:WtFn
    try {
      $null = Invoke-Native -Label ('supabase functions deploy ' + $Fn) -Exe 'npx.cmd' -ArgList @('--yes', $SupabaseCli, 'functions', 'deploy', $Fn, '--project-ref', $ProjectRef, '--use-api')
    } finally { Pop-Location }
    Add-Changed ($Fn + ' deployed from #99 ' + $Pr99Head.Substring(0, 8) + ' (was v' + $FnVersionBefore + ')')
    if (-not (Test-InSync $script:WtFn $Fn 'post')) { Stop-Here ($Fn + ' is not in sync with #99 after its deploy (see logs\drift-post-' + $Fn + '.log).') }
    Ok ($Fn + ' live matches #99 byte for byte')
  }
  $live1 = Get-LiveFunctions
  if (-not $live1.ContainsKey($Fn)) { Stop-Here ($Fn + ' is not listed after the deploy.') }
  if (-not [bool]$live1[$Fn].verify_jwt) { Stop-Here ($Fn + ' is live with verify_jwt OFF. Redeploy it from #99 without --no-verify-jwt before anything else.') }
  Ok ($Fn + ' live with verify_jwt on')
} else {
  Add-Rollback $fnRollback1
}

if (-not $Done99 -or -not $Done98) {
  Info ('Merges #99 into ' + $SolBranch + ' (merge commit, as the repo history does), so the drift check against the sol head is clean,')
  Info ('then #98 (database files with the record commit) into main. Neither merge changes a live site: GitHub Pages does not serve these files.')
  Confirm-Word 'MERGE' ('GitHub: merge Stay_At_CascadeGSC #99 into ' + $SolBranch + ' and #98 into main')
}
if (-not $Done99) {
  $p99 = Get-Pr $SiteSlug $Pr99
  if ($p99.headRefOid -ne $Pr99Head) { Stop-Here ('#99 head moved to ' + $p99.headRefOid + ' (reviewed: ' + $Pr99Head + '). Nothing was merged.') }
  if ($p99.isDraft) { $null = Invoke-Native -Label 'gh pr ready 99' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr99, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 99' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr99, '--repo', $SiteSlug, '--merge', '--match-head-commit', $Pr99Head)
  $p99 = Get-Pr $SiteSlug $Pr99
  if ($p99.state -ne 'MERGED') { Stop-Here '#99 does not show as merged after gh pr merge.' }
  Add-Changed ('#99 merged into ' + $SolBranch + ' (merge commit ' + $p99.mergeCommit.oid.Substring(0, 8) + ')')
  $Done99 = $true
} else { Ok '#99 already merged' }
if (-not $Done98) {
  $p98 = Get-Pr $SiteSlug $Pr98
  $null = Assert-Head $SiteRepo '#98' $p98.headRefOid $Pr98Head @($RecSubj)
  $top98 = Git-Line $SiteRepo @('log', '-1', '--format=%s', $p98.headRefOid)
  if (-not $top98.StartsWith($RecSubj)) { Stop-Here ('#98 head ' + $p98.headRefOid.Substring(0, 8) + ' is not the record commit. #98 was not merged.') }
  if ($p98.isDraft) { $null = Invoke-Native -Label 'gh pr ready 98' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr98, '--repo', $SiteSlug) }
  $null = Invoke-Native -Label 'gh pr merge 98' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr98, '--repo', $SiteSlug, '--merge', '--match-head-commit', $p98.headRefOid)
  $p98 = Get-Pr $SiteSlug $Pr98
  if ($p98.state -ne 'MERGED') { Stop-Here '#98 does not show as merged after gh pr merge.' }
  Add-Changed ('#98 merged into main (merge commit ' + $p98.mergeCommit.oid.Substring(0, 8) + ')')
  $Done98 = $true
} else { Ok '#98 already merged' }
$Merge99 = [string]$p99.mergeCommit.oid
$SolBefore = Git-Line $SiteRepo @('rev-parse', ($Merge99 + '^1'))
Add-Rollback ('Sol branch:    revert the #99 merge on ' + $SolBranch + ' (git revert -m 1 ' + $Merge99 + ') after the function is redeployed from the earlier version, so the drift check stays clean.')
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
$null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $Merge99, $SolAfter) -Label ('the #99 merge is in ' + $SolBranch)
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter)
if (-not (Test-InSync $WtSol $Fn 'sol')) { Stop-Here ($Fn + ' is not in sync with the sol head ' + $SolAfter.Substring(0, 8) + ' (see logs\drift-sol-' + $Fn + '.log). The Staff app was not changed.') }
Ok ($Fn + ' live matches ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))

# ===========================================================================================================================
Say '5. Go live: merge cascade-staff #41 (Staff 3.8.1)'
# ===========================================================================================================================
if ($Done41) {
  Ok '#41 already merged'
} else {
  Info ('Merges #41 (head ' + $Pr41Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellLive + ').')
  Info 'Today shows the navy Front door card to every account with a door button (cleaner, owner, admin; never laundry). Owner and admin also get'
  Info 'the Staff door access switch on the door screen. The PIN step and the owner alert are unchanged. A button works at any hour while signed in.'
  Info 'A press with the right PIN opens the saved door page on that phone; the owner gets the alert "Front door page opened".'
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (cascade-staff main)'
  $p41 = Get-Pr $StaffSlug $Pr41
  if ($p41.headRefOid -ne $Pr41Head) { Stop-Here ('#41 head moved to ' + $p41.headRefOid + ' (reviewed: ' + $Pr41Head + '). Nothing was merged.') }
  if ($p41.isDraft) { $null = Invoke-Native -Label 'gh pr ready 41' -Exe 'gh' -ArgList @('pr', 'ready', [string]$Pr41, '--repo', $StaffSlug) }
  $null = Invoke-Native -Label 'gh pr merge 41' -Exe 'gh' -ArgList @('pr', 'merge', [string]$Pr41, '--repo', $StaffSlug, '--merge', '--match-head-commit', $Pr41Head)
  $p41 = Get-Pr $StaffSlug $Pr41
  if ($p41.state -ne 'MERGED') { Stop-Here '#41 does not show as merged after gh pr merge.' }
  Add-Changed ('cascade-staff #41 merged into main (merge commit ' + $p41.mergeCommit.oid.Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
}
$Merge41 = [string]$p41.mergeCommit.oid
Add-Rollback ('Staff app:     git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge41)
Add-Rollback ('               cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge41 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main   (Staff ' + $AppLive + ' / ' + $ShellLive + ' again; do this FIRST)')
$staffServed = Wait-Served $LiveAppUrl @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'"), 'unlock/U_unlock.js|link_page') ('Staff ' + $AppTo)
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
[void]$sum.Add('Door works out of the box (entry_default_keys_20270121) and Staff ' + $AppTo + ' - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $Migration + ' applied, ledger ' + $MigVersion + ', live owner-set keys ' + $db3['GRANTS'])
[void]$sum.Add('Edge function ' + $Fn + ': v' + $FnVersionBefore + ' -> v' + $FnVersionAfter + ', verify_jwt on, in sync with sol ' + $SolAfter.Substring(0, 8) + ' (before ' + $SolBase.Substring(0, 8) + ')')
[void]$sum.Add('Merges: #99 ' + $Merge99 + ', #98 ' + [string]$p98.mergeCommit.oid + ', #41 ' + $Merge41 + ', Staff live ' + $AppTo + ': ' + [string]$staffServed)
[void]$sum.Add('')
[void]$sum.Add('Check by hand now (Lloyd, on the phone):')
[void]$sum.Add('  1. Staff app footer reads v' + $AppTo + ' after one reload (close and reopen the app if the old version stays).')
[void]$sum.Add('  2. Your Today shows the navy Front door card. Open it: the Staff door access switch reads On.')
[void]$sum.Add('  3. The cleaner account, signed in, sees the Front door card on Today with no setup step. Laundry sees none.')
[void]$sum.Add('  4. One press: PIN step, then the door page opens (inside the app if the TTLock site allows it, else the browser); tap Unlock there. You get the push and the Telegram alert "Front door page opened".')
[void]$sum.Add('  5. Switch staff door access Off, then On again (the PIN is asked). While Off, the cleaner sees no door card.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; to undo everything: Staff app, then function, then database):')
[void]$sum.Add('  Staff app back to ' + $AppLive + ' / ' + $ShellLive + ' (revert the #41 merge on main):')
[void]$sum.Add('             git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge41)
[void]$sum.Add('             cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge41 + '; git push ' + $StaffRemote + ' HEAD:refs/heads/main')
[void]$sum.Add('  Function back to the version before this release (' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + '):')
[void]$sum.Add('             cd "' + $script:WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $Fn + ' --project-ref ' + $ProjectRef + ' --use-api')
[void]$sum.Add('             then revert the #99 merge on the sol branch (git revert -m 1 ' + $Merge99 + ') so the drift check stays clean.')
[void]$sum.Add('  Database (SQL rollback file ' + $RollbackRel + ', only after the function is back):')
[void]$sum.Add('             first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''')
[void]$sum.Add('             & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + $rollbackSql + '"')
[void]$sum.Add('             It puts back the entry unlock functions and drops the switch columns, entry_default_keys and the new functions.')
[void]$sum.Add('             Owner-set keys and the press log stay. Delete the ledger row ' + $MigVersion + ' only if the migration is to be applied again later.')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
