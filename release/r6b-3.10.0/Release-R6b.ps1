# Release-R6b.ps1
# Production release of round 6 set B (go-live 2 of "Build both", Dec 22 2026): Staff 3.10.0 (cs-shell-v145) with the 13 approved merges, the KPIs
# screen without its notes, Report a problem that reaches Needs you and the team Telegram group, and pay lines that say what they pay.
# One database migration (release contract r6b_server_20270129, next to this script), one new edge function (report-problem), the Staff app.
# Windows PowerShell 5.1. Runs only after go-live 1 (Staff 3.9.3, now 3.9.4) is live, the owner's phone checks are done and the first fix release (r7) is out.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/r6b-3.10.0):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r6b-3.10.0\Release-R6b.ps1"
#   where <checkout> is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql, ACL-REPLAY.sql, render-gate.mjs and r6b_server_20270129.release.json are in the same folder as this script.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\Cascade-Staff"  -AllowNoBrowser
#
# What ships (heads pinned below; step 0 stops if a head moved):
#   Stay_At_CascadeGSC #130 claude/r6b-problem-pay-lines -> main: 20270129000400_r6b_problem_pay_lines.sql (staff_problem_report_v1, r6b_pay_line_stay_v1,
#     staff_pay_admin_list_v1 and staff_pay_history_v1 re-created over the go-live 1 bodies)
#   Stay_At_CascadeGSC #131 claude/r6b-report-problem-fn -> codex/cascade-waves-0-1-sol: report-problem (new, verify_jwt ON; no new secret)
#   Cascade-Staff #55 claude/staff-3.10.0-merges -> main: Staff 3.10.0, cs-shell-v145 (GitHub Pages)
#
# Steps (stops at the first failure):
#   0. Read-only: tools, the GitHub account pin, go-live 1 in place (Cascade-Staff main 3.9.4 / cs-shell-v144, or held by #55; Stay_At main and the sol
#      branch hold the go-live 1 merges; the ledger has its five rows), every PR head, base, files, merge state and CI, the DB PR and the function PR
#      merged LOCALLY in a private worktree each, the release contract and the migration hash, the database state, PRECHECKS.sql (the md5 guards of
#      #130), every staff account's role and registered name, the full Staff test run (npm test, browser tests included) in a private worktree of
#      #55, the RENDER GATE (owner, admin, finance, cleaner and supplies at 390x844 in ?demo, PNGs listed beside their boards), report-problem
#      (live or not, drift) and the secret names. Then the list of steps still to do and their confirm words, in order (CONFIRM-ORDER line).
#   1. Backup, restore proof and rehearsal on a copy (the migration, its forward checks, #130's pgTAP and the pay and task      [types APPLY]
#      suites it touches), then the migration applied to production in one transaction with its ledger row, the forward checks, the stamped
#      contract pushed to release/r6b-3.10.0 as the record, then #130 merged into main.
#   2. report-problem (new, verify_jwt on) and release-expired-holds (updated, verify_jwt off) deployed from the local merge of #131 and #150, drift-checked, then both merged into the sol     [types DEPLOY]
#      branch and the function checked again against the merged head.
#   3. Cascade-Staff #55 merged into main; wait up to 15 minutes for GitHub Pages to serve 3.10.0 / cs-shell-v145.          [types GOLIVE]
# Ends with the read-only checks after go-live, the phone checks and the exact rollback (also saved in the run folder as SUMMARY-and-ROLLBACK.txt).
#
# Every step that changes production or GitHub says what it will do and waits for a typed word. Re-running after a stop is safe: an applied
# migration (ledger row), the pushed record, report-problem already in sync and merged PRs are detected; a FINISHED step is skipped and its word
# is not asked again; the words of the steps still to do are asked in the fixed order APPLY, DEPLOY, GOLIVE (never DEPLOY before an unfinished APPLY).
# GitHub: the whole run acts as cascadereservations-del (its token from gh's store is set as GH_TOKEN for this process, never printed); the account is
# checked before every push and every merge, and the run stops if GitHub answers as anyone else.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own bash runners read them;
# the Supabase CLI uses its stored login; secret NAMES only are checked.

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
  [string]$PrecheckFile = '',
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
$StaffRepoName = 'Cascade-Staff'   # the repo was renamed from cascade-staff; clone and remote matching ignores case
$SolBranch = 'codex/cascade-waves-0-1-sol'
$RelBranch = 'release/r6b-3.10.0'
$RelDir    = 'release/r6b-3.10.0'
# The database PR (the apply and merge order). Head = #130 after main (3.9.4, release 7, #148) was merged into it, Dec 23; CI green.
$DbPrs = @(
  @{ N = 130; Branch = 'claude/r6b-problem-pay-lines'; Head = '34b7cfe88124ecd6203c04b50af03300f8ae8bd4'; Mig = '20270129000400_r6b_problem_pay_lines.sql'; Sha = 'a001520c91659c84c77444cfda0bcb830e1e10f2ca179be71042ed1be82e3f93'; Rb = 'supabase/rollbacks/20270129_r6b_problem_pay_lines.sql'; RbNote = 'own begin/commit; puts back the go-live 1 pay bodies, drops staff_problem_report_v1 and r6b_pay_line_stay_v1; work orders already saved stay';
     Files = @('supabase/migrations/20270129000400_r6b_problem_pay_lines.sql', 'supabase/rollbacks/20270129_r6b_problem_pay_lines.sql', 'supabase/tests/database/r6b_problem_pay_lines.sql',
       # run 3: 12 suites set the restored copy's own rows aside before their fixtures (run 2's rehearsal failed 11 checks on real rows)
       'supabase/tests/database/canonical_booking_decision.sql', 'supabase/tests/database/direct_booking_transition.sql', 'supabase/tests/database/s135_pay_extras_fix.sql',
       'supabase/tests/database/s81_staff_pay_push.sql', 'supabase/tests/database/s82_staff_31.sql', 'supabase/tests/database/s82_staff_31_fix.sql', 'supabase/tests/database/s84_pay_cancel.sql',
       'supabase/tests/database/s94_pay_ahead.sql', 'supabase/tests/database/s99_staff_pay_ahead.sql', 'supabase/tests/database/staff_pay_manila_day.sql', 'supabase/tests/database/staff_pay_requests.sql') },
  # The missing cleaning report notice (owner, Dec 23: "Staff should be notified on the app and gently nudge to send the reports"). New objects only.
  @{ N = 149; Branch = 'claude/missing-report-nudge-db'; Head = '0999daf4f3c88dc97b42c8508306e7de482ce28e'; Mig = '20270201000000_missing_report_nudge.sql'; Sha = '19aed38b4918fc40d1c104eb471f0972d0d978cad14c562d8747b22c4d6a3f90'; Rb = 'supabase/rollbacks/20270201_missing_report_nudge.sql'; RbNote = 'own begin/commit; drops its new functions and the push ledger table, nothing else changed';
     Files = @('supabase/migrations/20270201000000_missing_report_nudge.sql', 'supabase/rollbacks/20270201_missing_report_nudge.sql') })
# pgTAP on the rehearsal copy: #130's own suite and the pay and task suites it touches (file, plan).
$RehearsalSuites = @(@('r6b_problem_pay_lines', 30), @('r6_pay_history', 14), @('r6_report_photos', 26), @('one_fee_per_stay', 21), @('s135_pay_extras_fix', 21),
  @('s94_pay_ahead', 52), @('d301_pay_rates_tasks', 101), @('midstay_clean_task', 36), @('s81_staff_pay_push', 92), @('s82_staff_31', 101), @('s82_staff_31_fix', 48),
  @('admin_read_models_v1', 22), @('guest_message_reads', 12), @('s84_pay_cancel', 10), @('s99_staff_pay_ahead', 85), @('staff_pay_manila_day', 8), @('staff_pay_requests', 70))
$ContractName = 'r6b_server_20270129.release.json'
$ContractRel  = 'supabase/releases/' + $ContractName
$ContractId   = 'r6b_server_20270129'
$ForwardCount = 11
$Versions   = @('20270129000400', '20270201000000')
$R6Versions = @('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300')
# The first fix release of the Dec 23 audit (release/r7-direct-booking) goes first; 0300 is its guest limits (left out with -KeepOldLimits).
$R7Versions = @('20270131000100', '20270131000200'); $R7Limits = '20270131000300'
$R5Versions = @('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400', '20270128000500', '20270128000600')
# The md5 of the pay reads: before (go-live 1, live now) and after this release.
$Md5AdminBefore = 'ae47d0544e8a342ee7cbda9e298d530a'; $Md5AdminAfter = '7a919ad3b98c3a3b1d00e9ee92ca4870'
$Md5HistBefore  = '85404cd944ad8430f59f6f2f79d1a116'; $Md5HistAfter  = '23230bc91c4283c299a3d18284715ad7'
$PreSqlRel = 'supabase/releases/support/s136_pre_grants.sql'
$AclRoles = 'public|anon|authenticated|service_role'
$AclShapes = @(
  ('^do \$acl\$ declare r text; begin foreach r in array array\[''anon'', ''authenticated'', ''service_role''\] loop if not exists \(select 1 from pg_roles where rolname = r\) then execute format\(''create role %I nologin noinherit'', r\); end if; end loop; end \$acl\$;$'),
  ('^revoke all on (schema public|all (routines|tables|sequences) in schema public) from public, anon, authenticated, service_role;$'),
  ('^grant [^;]+ to (' + $AclRoles + ')( with grant option)?;$'),
  ('^do \$g\$ begin grant [^;]+ to (' + $AclRoles + ')( with grant option)?; exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name then raise warning ''acl replay skipped \(not on the copy\): %'', sqlerrm; end \$g\$;$'),
  ('^alter default privileges( in schema public)? grant [A-Z, ]+ on (tables|sequences|functions|types|schemas) to (' + $AclRoles + ')( with grant option)?;$'),
  ('^alter default privileges revoke all on (tables|sequences|functions|types|schemas) from public, anon, authenticated, service_role;$'))
$PrecheckRows = 13
$RecSubj = 'Record: r6b server release applied'
# The function PR. Head = #131 after the sol branch (release 7, report email fix #138, sol 22c22e74) was merged into it, Dec 23; CI green.
$FnPrs = @(
  @{ N = 131; Branch = 'claude/r6b-report-problem-fn'; Head = 'f8da9ef3beb30ed96604ef881e5c7977ffa12054'; Fns = @('report-problem');
     Files = @('.github/workflows/cascade-ci.yml', 'docs/architecture/edge-auth-manifest.json', 'supabase/functions/report-problem/index.ts', 'supabase/functions/report-problem/problem.test.ts', 'supabase/functions/report-problem/problem.ts') },
  # The missing-report push: the hourly release-expired-holds drain (one push per cleaner per run, 4:00 pm on the check-out day, 8:00 am the next day).
  @{ N = 150; Branch = 'claude/missing-report-nudge-fn'; Head = '8dc17361722824813bfb0c63ee1deacc5eef1d79'; Fns = @('release-expired-holds');
     Files = @('supabase/functions/release-expired-holds/drain-wiring.test.ts', 'supabase/functions/release-expired-holds/index.ts', 'supabase/functions/release-expired-holds/report-reminders.test.ts', 'supabase/functions/release-expired-holds/report-reminders.ts') })
# New = $false: already live; it must match the sol branch before this release, and DEPLOY updates it. Its verify_jwt stays as live (off: cron secret header).
$Fns = @(@{ Name = 'report-problem'; New = $true; Jwt = $true }, @{ Name = 'release-expired-holds'; New = $false; Jwt = $false })
$FnSecretsNeeded = @('TELEGRAM_BOT_TOKEN', 'TELEGRAM_CHAT_ID')   # report-problem posts to the team OPS group (as submit-cleaning); nothing new
# Go-live 1, which must be in place: its PRs merged (merge commits on main and on the sol branch).
$GoLive1Db = @(@{ N = 124; M = 'b1e453562143448f62fa7f8c402d4bb4318d79be' }, @{ N = 120; M = '87bde1be976e52601edb9a692b2b8a9bb15a0786' }, @{ N = 122; M = '4902a522438e45faf2f468d166b88c9d44cb3665' },
               @{ N = 126; M = '64732ed0d55149ecfe0b71470429b9cee0e91243' }, @{ N = 129; M = '710f8d666cca9b21670edb1f500466fccfa68434' })
$GoLive1Fn = @(@{ N = 118; M = '7870b0abdb64e66909043f2ecebc839d8fcfa359' }, @{ N = 123; M = 'b8b8a1ff961005e85c9944b2b3ac301eac5e7a1b' }, @{ N = 127; M = 'aa25a81fb95106f0a8ff240b68ff95ed6152432d' },
               @{ N = 128; M = 'eb30fcd09f467e9d6274ba2042d373dd759b320d' }, @{ N = 114; M = '69ec00fda128bc0ba05333f7f30e764e0df4cd5c' }, @{ N = 121; M = '6ca11ea4c38346b7c01000c08b6959cc0e3a9bfc' },
               @{ N = 125; M = '24b3319d831e91d19d64e527a67049bfa0db3a75' })
# The Staff app. Head = #55 after main (3.9.4), Staff #58 (audit fixes), #59 (report sent only on ok:true), the laptop's Dec 23 findings and #60's missing-report notice (no 3.10.1 bump) were merged into it, Dec 23 (node --test: only the 16 known cloud-only failures).
$Pr55 = 55; $Pr55Branch = 'claude/staff-3.10.0-merges'; $Pr55Head = '9b074c8a017b85773e7f7ad7379c51e0e1183ebf'
$StaffMainPinned = '70452ea7c0090045b3fe7de35a07c10cc544117a'
$AppLiveOk = '3.9.4'; $ShellLive = 'cs-shell-v144'; $AppTo = '3.10.0'; $ShellTo = 'cs-shell-v145'; $ShellRollback = 'cs-shell-v146'
$AppMarkers = @('function PB_sheet(', 'function PB_copy(', "'payex', 'help', 'bookings', 'mreview', 'mops'")
$BoardUrl = 'https://claude.ai/artifact/TWeWwxzTdrz1Edd84iEZLj'

$script:RegNames = @()

# ---- output and stopping --------------------------------------------------------------------------------------------------
$script:Changed = New-Object System.Collections.ArrayList
$script:Rollback = New-Object System.Collections.ArrayList
$script:Transcript = $false
$script:RehearsalPreDone = $false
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
# Fix (b), Dec 23: on a rerun the finished steps are skipped, so only the words of the steps still to do are asked, always in the order
# APPLY, DEPLOY, GOLIVE. Step 0 fixes that list ($script:ToAsk, printed as CONFIRM-ORDER); a word asked out of that order stops the run.
$script:ToAsk = @(); $script:AskIdx = 0
function Confirm-Word([string]$word, [string]$what) {
  if ($script:AskIdx -ge $script:ToAsk.Count -or $script:ToAsk[$script:AskIdx] -ne $word) {
    Stop-Here ('Internal order check: ' + $word + ' is not the next confirm word of this run (expected: ' + $(if ($script:AskIdx -lt $script:ToAsk.Count) { $script:ToAsk[$script:AskIdx] } else { 'none' }) + '). Nothing more was done.')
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
  # Fix (a): GitHub fetches and pushes use gh's credential, i.e. the pinned account in GH_TOKEN, never a login the credential manager picks.
  $all = @('-c', 'safe.directory=*', '-c', 'core.autocrlf=false', '-c', 'credential.helper=', '-c', 'credential.helper=!gh auth git-credential', '-C', $Repo) + $GitArgs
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
    # fallback: the GraphQL mutation gh pr ready uses, called directly with the PR's node id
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
  $inV = "('" + ($Versions -join "', '") + "')"
  $inR6 = "('" + ($R6Versions -join "', '") + "')"
  $inR5 = "('" + ($R5Versions -join "', '") + "')"
  $inR7 = "('" + ($R7Versions -join "', '") + "')"
  $sql = @"
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'LEDGER=' || (select count(*) from supabase_migrations.schema_migrations where version in $inV)::text;
select 'APPLIED=' || coalesce((select string_agg(version, ',' order by version) from supabase_migrations.schema_migrations where version in $inV), 'none');
select 'R6=' || (select count(*) from supabase_migrations.schema_migrations where version in $inR6)::text;
select 'R5=' || (select count(*) from supabase_migrations.schema_migrations where version in $inR5)::text;
select 'R7=' || (select count(*) from supabase_migrations.schema_migrations where version in $inR7)::text;
select 'R7L=' || (select count(*) from supabase_migrations.schema_migrations where version = '$R7Limits')::text;
select 'PROB=' || (to_regprocedure('public.staff_problem_report_v1(uuid,text,boolean,text,text)') is not null)::text;
select 'STAY=' || (to_regprocedure('public.r6b_pay_line_stay_v1(uuid,jsonb)') is not null)::text;
select 'ADMIN=' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_admin_list_v1()')), 'missing');
select 'HIST=' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_history_v1(date)')), 'missing');
rollback;
"@
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'APPLIED', 'R6', 'R5', 'R7', 'R7L', 'PROB', 'STAY', 'ADMIN', 'HIST')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|APPLIED|R6|R5|R7|R7L|PROB|STAY|ADMIN|HIST)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
  foreach ($k in $keys) { if (-not $st.ContainsKey($k)) { Stop-Here ('The database state read did not return ' + $k + '.') } }
  return $st
}
# Every enabled staff account: its role and its registered name (app_metadata display_name, else user_metadata display_name). Read-only.
# Prints; WARN for an account with no name. Keeps the names in $script:RegNames for the render gate (written to a file only for the gate,
# deleted right after it).
function Show-StaffNames {
  $sql = @'
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'STAFF|' || p.role || '|' || coalesce(n.nm, '') || '|' || case when n.nm is null then coalesce(u.email, p.user_id::text) else '' end
  from public.staff_access_profiles p
  join auth.users u on u.id = p.user_id
  cross join lateral (select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), '')) as nm) n
 where p.disabled_at is null and u.deleted_at is null
 order by array_position(array['owner', 'admin', 'finance', 'inspector', 'cleaner', 'supplies', 'laundry', 'maintenance'], p.role), n.nm nulls last;
rollback;
'@
  $r = Invoke-ProdSql 'staff-names' $sql
  $n = 0; $noName = 0; $names = @()
  foreach ($l in @($r.Out)) {
    if (([string]$l) -match '^STAFF\|([^|]*)\|(.*)\|([^|]*)$') {
      $n++
      $role = $Matches[1]; $name = $Matches[2]; $who = $Matches[3]
      if ($name -ne '') { Info ('staff account: ' + $role + ' -> ' + $name); $names += $name }
      else {
        $noName++
        Warn ('staff account: ' + $role + ' (' + $who + ') has NO registered name: admin Today shows an "Add a name" row for it until one is given.')
      }
    }
  }
  $script:RegNames = $names
  if ($n -eq 0) { Warn 'No enabled staff account was read (staff_access_profiles). Check by hand; not a stop. The render gate checks no registered name.' }
  elseif ($noName -eq 0) { Ok ($n.ToString() + ' enabled staff accounts, every one with a registered name') }
  else { Warn ($noName.ToString() + ' of ' + $n + ' enabled staff accounts have no registered name (listed above; not a stop).') }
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
  if ($rows.Count -ne $PrecheckRows) { Stop-Here ('PRECHECKS.sql returned ' + $rows.Count + ' rows, expected ' + $PrecheckRows + '. Use the PRECHECKS.sql from the ' + $RelBranch + ' branch, next to this script.') }
  if ($bad -gt 0) { Stop-Here ($bad.ToString() + ' of ' + $PrecheckRows + ' prechecks are not ok. Nothing was applied.') }
  Ok ('all ' + $PrecheckRows + ' prechecks ok (rows 10 to 13 are information rows: keep them; the log is logs\prechecks-' + $when + '.log)')
}
# Merges the given PR heads, in order, into a private detached worktree at $baseRef (local only: nothing is pushed). A conflict stops.
function New-LocalMerge([string]$repo, [string]$wt, [string]$baseRef, $prs, [string]$label) {
  $null = Git -Repo $repo -GitArgs @('worktree', 'add', '--detach', '--quiet', $wt, $baseRef)
  foreach ($p in $prs) {
    $m = Git -Repo $wt -GitArgs @('-c', 'user.name=Release-R6b local merge', '-c', 'user.email=release-r6b@localhost', 'merge', '--no-ff', '--no-edit', '--quiet', '-m', ('local merge of #' + $p.N + ' (' + $label + ', not pushed)'), $p.Head) -Capture -OkCodes @(0, 1) -Label ('local merge of #' + $p.N)
    if ($m.Code -ne 0) {
      $u = @((Git -Repo $wt -GitArgs @('diff', '--name-only', '--diff-filter=U') -Capture -OkCodes @(0, 1)).Out | Where-Object { $_ })
      $null = Git -Repo $wt -GitArgs @('merge', '--abort') -OkCodes @(0, 1, 128)
      Stop-Here ('#' + $p.N + ' conflicts with the ' + $label + ' merged before it (' + ($u -join ', ') + '). On GitHub its merge would fail after the earlier ones. ' +
        'The PR needs one update that keeps both sides (then re-pin its head in this script). Nothing was changed.')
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
# Production's grants for the rehearsal copy (read-only on production), once per run: sets CASCADE_REHEARSAL_PRE_SQL.
function Set-RehearsalPre {
  if ($script:RehearsalPreDone) { return }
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
  $script:RehearsalPreDone = $true
}

# ---- GitHub account pin (fix (a), Dec 23: pushes got 403 when the gh login switched to a personal account mid-run) ---------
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
# Before every push and merge: GH_TOKEN is still the pinned token and GitHub answers with the pinned login; else stop.
function Assert-GhAccount([string]$why) {
  if ($script:GhTok -eq '' -or $env:GH_TOKEN -ne $script:GhTok) { Stop-Here ('Before ' + $why + ': the GitHub token of this run was changed or removed. Nothing more was done; run the script again.') }
  $who = @(& gh.exe api user --jq .login)
  $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
  $login = ([string]($who | Select-Object -First 1)).Trim()
  if ($code -ne 0 -or $login -ne $GhAccount) { Stop-Here ('Before ' + $why + ': GitHub answers as "' + $login + '", not ' + $GhAccount + '. Nothing more was done; sign gh in as ' + $GhAccount + ' and run again.') }
  Info ('GitHub account ' + $login + ' (checked before ' + $why + ')')
}
# Pushes always check the account first.
function Push-Ref([string]$repo, [string]$remote, [string]$refspec, [string]$why) {
  Assert-GhAccount $why
  $null = Git -Repo $repo -GitArgs @('push', '--quiet', $remote, $refspec) -Label ('git push (' + $why + ')')
}
# The files a PR changes (REST, paginated).
function Get-PrFiles([string]$slug, [int]$n) {
  $r = Invoke-Native -Label ('files of ' + $slug + ' #' + $n) -Exe 'gh' -ArgList @('api', '--paginate', ('repos/' + $slug + '/pulls/' + $n + '/files'), '--jq', '.[].filename') -Capture
  return @($r.Out | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -ne '' } | Sort-Object)
}

# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
$script:AclReplayPath = Join-Path $PSScriptRoot 'ACL-REPLAY.sql'
$RenderGateJs = Join-Path $PSScriptRoot 'render-gate.mjs'
$ContractSrc = Join-Path $PSScriptRoot $ContractName
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-r6b-3.10.0' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

# deno is optional: #131's GitHub CI (deno check and deno test) ran at its pinned head, and step 0 stops unless that CI is green.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from #131''s CI instead (checked green below).' }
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
foreach ($pair in @(@($PrecheckFile, 'PRECHECKS.sql'), @($script:AclReplayPath, 'ACL-REPLAY.sql'), @($RenderGateJs, 'render-gate.mjs'), @($ContractSrc, $ContractName))) {
  if (-not (Test-Path -LiteralPath $pair[0] -PathType Leaf)) { Stop-Here ($pair[1] + ' was not found at ' + $pair[0] + '. It belongs next to this script (' + $RelDir + ').') }
}
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
# Fix (a): the whole run acts as the pinned GitHub account (GH_TOKEN for this process; checked again before every push and merge).
Use-GhAccount
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok ('tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, PRECHECKS.sql, ACL-REPLAY.sql, render-gate.mjs, the contract, GitHub as ' + $GhAccount)

# ---- go-live 1 must be in place -------------------------------------------------------------------------------------------
if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
$siteUrl = Git-Line $SiteRepo @('remote', 'get-url', '--push', $SiteRemote)
if ($siteUrl -notmatch '^https://github\.com/') { Stop-Here ('The clone ' + $SiteRepo + ' pushes to ' + $siteUrl + ', not over https://github.com/, so the GitHub account pin (gh credential) would not apply to its pushes. Use an https clone (-SiteRepoPath). Nothing was changed.') }
$StaffRepo = Pick-Clone $StaffRepoPath $StaffRepoName 'StaffRepoPath'
$StaffRemote = Get-RemoteName $StaffRepo $StaffRepoName
Info ('Staff app clone: ' + $StaffRepo + ' (remote ' + $StaffRemote + ')')

$DbP = @{}; $FnP = @{}
foreach ($d in $DbPrs) { $DbP[$d.N] = Get-Pr $SiteSlug $d.N }
foreach ($f in $FnPrs) { $FnP[$f.N] = Get-Pr $SiteSlug $f.N }
$p55 = Get-Pr $StaffSlug $Pr55   # gh follows the repo rename
foreach ($d in $DbPrs) { $pp = $DbP[$d.N]; if ($pp.state -eq 'CLOSED') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' is closed without merging.') }; if ($pp.state -eq 'OPEN' -and $pp.baseRefName -ne 'main') { Stop-Here ('#' + $d.N + ' targets ' + $pp.baseRefName + ', expected main.') } }
foreach ($f in $FnPrs) { $pp = $FnP[$f.N]; if ($pp.state -eq 'CLOSED') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' is closed without merging.') }; if ($pp.state -eq 'OPEN' -and $pp.baseRefName -ne $SolBranch) { Stop-Here ('#' + $f.N + ' targets ' + $pp.baseRefName + ', expected ' + $SolBranch + '.') } }
if ($p55.state -eq 'CLOSED') { Stop-Here 'Cascade-Staff #55 is closed without merging.' }
if ($p55.state -eq 'OPEN' -and $p55.baseRefName -ne 'main') { Stop-Here ('Cascade-Staff #55 targets ' + $p55.baseRefName + ', expected main.') }
$DbMerged = @($DbPrs | Where-Object { $DbP[$_.N].state -eq 'MERGED' }); $DbOpen = @($DbPrs | Where-Object { $DbP[$_.N].state -ne 'MERGED' })
$FnMerged = @($FnPrs | Where-Object { $FnP[$_.N].state -eq 'MERGED' }); $FnOpen = @($FnPrs | Where-Object { $FnP[$_.N].state -ne 'MERGED' })
$Done55 = ($p55.state -eq 'MERGED')
if ($FnMerged.Count -gt 0 -and $DbOpen.Count -gt 0) { Stop-Here 'The function PR #131 is merged while the database PR #130 is not: the order was not followed. Check by hand.' }
if ($Done55 -and $FnOpen.Count -gt 0) { Stop-Here 'Cascade-Staff #55 is merged but the function PR #131 is not: the order was not followed. Check by hand.' }
# A merged PR's branch may be deleted on GitHub, so it is fetched only while its PR is open (its merge commit is on its base).
$siteBranches = @('main', $SolBranch, $RelBranch) + @($DbOpen | ForEach-Object { $_.Branch }) + @($FnOpen | ForEach-Object { $_.Branch })
$siteRefs = $siteBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$MainNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/main'))
$SolNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
foreach ($g in $GoLive1Db) {
  $r = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $g.M, $MainNow) -OkCodes @(0, 1) -Label 'git merge-base'
  if ($r.Code -ne 0) { Stop-Here ('Go-live 1 is not in place: the merge of #' + $g.N + ' (' + $g.M.Substring(0, 8) + ') is not on Stay_At_CascadeGSC main. Nothing was changed.') }
}
foreach ($g in $GoLive1Fn) {
  $r = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $g.M, $SolNow) -OkCodes @(0, 1) -Label 'git merge-base'
  if ($r.Code -ne 0) { Stop-Here ('Go-live 1 is not in place: the merge of #' + $g.N + ' (' + $g.M.Substring(0, 8) + ') is not on ' + $SolBranch + '. Nothing was changed.') }
}
Ok ('go-live 1 merges are in place: main ' + $MainNow.Substring(0, 8) + ' holds #' + (($GoLive1Db | ForEach-Object { $_.N }) -join ', #') + '; ' + $SolBranch + ' ' + $SolNow.Substring(0, 8) + ' holds #' + (($GoLive1Fn | ForEach-Object { $_.N }) -join ', #'))

# ---- the PRs ---------------------------------------------------------------------------------------------------------------
foreach ($d in $DbOpen) {
  $pp = $DbP[$d.N]
  $null = Assert-Head $SiteRepo ('#' + $d.N) $pp.headRefOid $d.Head @()
  if ((Assert-PrChecks $pp ('Stay_At_CascadeGSC #' + $d.N)) -eq 'none') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' shows no CI checks; Cascade CI should have run on it.') }
  if ([string]$pp.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' has merge conflicts with main.') }
  $pf = Get-PrFiles $SiteSlug $d.N
  if (($pf -join ',') -ne ((@($d.Files) | Sort-Object) -join ',')) { Stop-Here ('#' + $d.N + ' changes other files than its own: ' + ($pf -join ', ') + '. Check it first.') }
  Ok ('#' + $d.N + ' open at the reviewed head ' + $d.Head.Substring(0, 8) + ', base main, CI green, only its ' + $pf.Count + ' files')
}
foreach ($d in $DbMerged) { Ok ('#' + $d.N + ' already merged') }
foreach ($f in $FnOpen) {
  $pp = $FnP[$f.N]
  $null = Assert-Head $SiteRepo ('#' + $f.N) $pp.headRefOid $f.Head @()
  if ((Assert-PrChecks $pp ('Stay_At_CascadeGSC #' + $f.N)) -eq 'none') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' shows no CI checks; deno-check and Cascade CI should have run on it.') }
  if ([string]$pp.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' has merge conflicts with ' + $SolBranch + '.') }
  $pf = Get-PrFiles $SiteSlug $f.N
  if (($pf -join ',') -ne ((@($f.Files) | Sort-Object) -join ',')) { Stop-Here ('#' + $f.N + ' changes other files than its own five: ' + ($pf -join ', ') + '. Check it first.') }
  # R5 rule: the sol branch must not have changed _shared or this PR's function since the PR's last merge of it.
  $mb = Git-Line $SiteRepo @('merge-base', $f.Head, $SolNow)
  $paths = @('supabase/functions/_shared') + @($f.Fns | ForEach-Object { 'supabase/functions/' + $_ })
  $null = Git -Repo $SiteRepo -GitArgs (@('diff', '--quiet', $mb, $SolNow, '--') + $paths) -Label ('_shared or a function of #' + $f.N + ' changed on ' + $SolBranch + ' since #' + $f.N + ' last took it: update #' + $f.N + ' first')
  Ok ('#' + $f.N + ' open at the reviewed head ' + $f.Head.Substring(0, 8) + ', base ' + $SolBranch + ', CI green, only its ' + $pf.Count + ' files, _shared unchanged since')
}
foreach ($f in $FnMerged) { Ok ('#' + $f.N + ' already merged') }

# ---- the Staff app ---------------------------------------------------------------------------------------------------------
$staffBranches = @('main'); if (-not $Done55) { $staffBranches += $Pr55Branch }
$staffRefs = $staffBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)
$mainRef = $StaffRemote + '/main'
$WtDir = Join-Path $RunDir 'wt'; $WtApp = Join-Path $WtDir 'staff'
$AppLive = ''; $StaffMainBefore = ''; $ShellBefore = ''
$RenderGateNote = 'not run (#55 already merged)'
if (-not $Done55) {
  $null = Assert-Head $StaffRepo '#55' $p55.headRefOid $Pr55Head @()
  if ([string]$p55.mergeable -eq 'CONFLICTING') { Stop-Here 'Cascade-Staff #55 has merge conflicts with main.' }
  $ck55 = Assert-PrChecks $p55 'Cascade-Staff #55'
  Ok ('#55 open at the reviewed head ' + $Pr55Head.Substring(0, 8) + ', base main (GitHub checks: ' + $ck55 + '; Cascade-Staff has no CI, the full test run below is the gate)')
  $StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
  $mainPkg = ((Git -Repo $StaffRepo -GitArgs @('show', ($mainRef + ':package.json')) -Capture).Out -join "`n") | ConvertFrom-Json
  $AppLive = [string]$mainPkg.version
  $extra = Git-Line $StaffRepo @('rev-list', '--count', ($Pr55Head + '..' + $StaffMainBefore))
  if ($extra -ne '0') { Stop-Here ('Cascade-Staff main (' + $AppLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ') has ' + $extra + ' commit(s) that #55 does not contain. #55 must merge main and this script be re-pinned.') }
  if ($StaffMainBefore -eq $StaffMainPinned) {
    if ($AppLive -ne $AppLiveOk -or -not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) { Stop-Here ('Cascade-Staff main is at the pinned ' + $StaffMainPinned.Substring(0, 8) + ' but is not ' + $AppLiveOk + ' / ' + $ShellLive + '. Check main first.') }
    Ok ('Cascade-Staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ' (go-live 1, pinned; the rollback target)')
  } else {
    Warn ('Cascade-Staff main moved to ' + $StaffMainBefore.Substring(0, 8) + ' (' + $AppLive + ') since the pin ' + $StaffMainPinned.Substring(0, 8) + ', but #55 contains every commit of it; carrying on.')
  }
  foreach ($l in @((Git -Repo $StaffRepo -GitArgs @('show', ($mainRef + ':sw.js')) -Capture).Out)) { if (([string]$l) -match "CACHE_NAME = '([^']+)'") { $ShellBefore = $Matches[1]; break } }
  $null = Git -Repo $StaffRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtApp, $Pr55Head)
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#55 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  foreach ($mk in $AppMarkers) { if (-not $appJs.Contains($mk)) { Stop-Here ('#55 app.js does not carry the set B screens (' + $mk + ').') } }
  Ok ('#55 carries Staff ' + $AppTo + ' / ' + $ShellTo + ' and the set B screens (Report a problem, the merged homes)')
} else { Ok 'Cascade-Staff #55 already merged' }

# ---- private worktrees of the booking site repo (LF checkout, so the bash runners and hashed SQL keep their bytes) ------------
# site-db:  main + #130 merged locally (the migration, rollback, suites and runners the release uses).
# site-fn:  the sol branch + #131 merged locally (what the sol branch becomes; the deploy source).
# site-sol-before: the sol head before #131's merge (the rollback target of the sol branch).
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtSol = Join-Path $WtDir 'site-sol'
$script:WtSol0 = Join-Path $WtDir 'site-sol-before'; $WtRel = Join-Path $WtDir 'site-release'
New-LocalMerge $SiteRepo $script:WtDb $MainNow $DbOpen 'database PR'
Ok ('the ' + $DbOpen.Count + ' open database PR merges cleanly onto main ' + $MainNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
New-LocalMerge $SiteRepo $script:WtFn $SolNow $FnOpen 'function PR'
Ok ('the ' + $FnOpen.Count + ' open function PR merges cleanly onto ' + $SolBranch + ' ' + $SolNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
$SolBase = $SolNow
if ($FnMerged.Count -gt 0) { $SolBase = Git-Line $SiteRepo @('rev-parse', ((Get-MergeOid $FnP[$FnMerged[0].N]) + '^1')) }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtSol0, $SolBase)
Ok ('worktrees in ' + $WtDir)

# ---- the release contract and the migration file -----------------------------------------------------------------------------
$contract = Join-Path $script:WtDb ($ContractRel -replace '/', '\')
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $contract) | Out-Null
Copy-Item -LiteralPath $ContractSrc -Destination $contract -Force
Push-Location $script:WtDb
try {
  $null = Invoke-Native -Label 'release contract validator (verify-expand-contract.mjs)' -Exe 'node' -ArgList @('scripts/migrations/verify-expand-contract.mjs', '--release', $ContractRel) -Capture
} finally { Pop-Location }
$c = [IO.File]::ReadAllText($contract) | ConvertFrom-Json
if ([string]$c.release_id -ne $ContractId) { Stop-Here ('The contract release_id is ' + $c.release_id + ', expected ' + $ContractId + '.') }
$cm = @($c.migrations)
if ($cm.Count -ne $DbPrs.Count) { Stop-Here ('The contract lists ' + $cm.Count + ' migrations, expected ' + $DbPrs.Count + '.') }
for ($i = 0; $i -lt $DbPrs.Count; $i++) {
  $d = $DbPrs[$i]
  if ([string]$cm[$i] -ne $d.Mig) { Stop-Here ('The contract migration ' + ($i + 1) + ' is ' + $cm[$i] + ', expected ' + $d.Mig + '.') }
  if ((Get-Prop $c.migration_sha256 $d.Mig) -ne $d.Sha) { Stop-Here ('The contract does not pin the reviewed sha256 of ' + $d.Mig + '.') }
  $mf = Join-Path $script:WtDb ('supabase\migrations\' + $d.Mig)
  if (-not (Test-Path -LiteralPath $mf -PathType Leaf)) { Stop-Here ('The migration ' + $d.Mig + ' (#' + $d.N + ') is missing in the merged worktree.') }
  if ((Get-FileHash -LiteralPath $mf -Algorithm SHA256).Hash.ToLower() -ne $d.Sha) { Stop-Here ('The file ' + $d.Mig + ' does not hash to the reviewed sha256 ' + $d.Sha + '.') }
  if (-not (Test-Path -LiteralPath (Join-Path $script:WtDb ($d.Rb -replace '/', '\')) -PathType Leaf)) { Stop-Here ('The rollback file ' + $d.Rb + ' (#' + $d.N + ') is missing.') }
}
if (@($c.forward_verification).Count -ne $ForwardCount) { Stop-Here ('The contract lists ' + @($c.forward_verification).Count + ' forward checks, expected ' + $ForwardCount + '.') }
$null = Git -Repo $script:WtDb -GitArgs @('merge-base', '--is-ancestor', $c.source.commit, 'HEAD') -Label 'contract source.commit is in the merged worktree'
foreach ($s in $RehearsalSuites) { if (-not (Test-Path -LiteralPath (Join-Path $script:WtDb ('supabase\tests\database\' + $s[0] + '.sql')) -PathType Leaf)) { Stop-Here ('The pgTAP suite ' + $s[0] + '.sql is missing in the merged worktree.') } }
Ok ('contract ' + $ContractId + ' valid: ' + $DbPrs.Count + ' migration (sha256 checked against the file), ' + $ForwardCount + ' forward checks, the rollback file, ' + $RehearsalSuites.Count + ' pgTAP suites')

# ---- the database ---------------------------------------------------------------------------------------------------------
$db = Get-DbState
$MigN = $DbPrs.Count
Info ('database: r6b ledger rows ' + $db['LEDGER'] + ' of ' + $MigN + ' (' + $db['APPLIED'] + '), go-live 1 rows ' + $db['R6'] + ' of 5, round 5 rows ' + $db['R5'] + ' of 7, staff_problem_report_v1 ' + $db['PROB'] + ', r6b_pay_line_stay_v1 ' + $db['STAY'] + ', admin list md5 ' + $db['ADMIN'] + ', history md5 ' + $db['HIST'])
if ($db['R6'] -ne '5') { Stop-Here ('Go-live 1 is not complete in the ledger (' + $db['R6'] + ' of 5 rows). Set B builds on it. Nothing was changed.') }
if ($db['R7'] -ne '2') { Stop-Here ('The first fix release (release/r7-direct-booking) is not in the ledger (' + $db['R7'] + ' of 2 rows). Staff 3.10.0 goes after it. Nothing was changed.') }
if ($db['R7L'] -ne '1') { Warn 'The first fix release ran with -KeepOldLimits: Staff 3.10.0 offers early check-in from 9:00 AM and takes 1 to 3 guests, which the booking settings do not say yet. Tell the owner before GOLIVE.' }
$Applied = $false
if ($db['LEDGER'] -eq [string]$MigN) {
  if ($db['PROB'] -ne 'true' -or $db['STAY'] -ne 'true' -or $db['ADMIN'] -ne $Md5AdminAfter -or $db['HIST'] -ne $Md5HistAfter) { Stop-Here 'The ledger has the r6b row but the set B functions are not all in place: rolled back by hand? Check by hand.' }
  $Applied = $true
  Ok 'the migration is already applied (step 1 skips the backup, rehearsal and apply, and re-runs the forward checks)'
} elseif ($db['LEDGER'] -eq '0') {
  if ($DbMerged.Count -gt 0) { Stop-Here '#130 is merged but the r6b migration is not in the ledger: the order was not followed. Check by hand.' }
  Info 'PRECHECKS.sql (read-only; rows 7 and 8 are the md5 guards of #130):'
  Invoke-Prechecks 'step0'
} else { Stop-Here ('Unexpected ledger state for r6b: ' + $db['APPLIED'] + '. Check by hand.') }
$NamesFile = Join-Path $RunDir 'registered-names.txt'
Info 'Staff accounts and their registered names (read-only; the render gate checks that none of them is typed into the app):'
Show-StaffNames
# ---- the Staff test run and the render gate --------------------------------------------------------------------------------
if (-not $Done55) {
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

  Info ('Staff ' + $AppTo + ': full test run in the private worktree, the Playwright browser tests included (nothing is pushed here; a few minutes)')
  Push-Location $WtApp
  try {
    $t = Invoke-Native -Label 'npm test in the Staff worktree' -Exe 'npm.cmd' -ArgList @('test', '--', '--test-concurrency=4') -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir 'staff-npm-test.log')
  } finally { Pop-Location }
  foreach ($l in @($t.Out | Where-Object { ([string]$_) -match '^(not ok |# (tests|pass|fail|skipped) )' })) { Info ([string]$l) }
  if ($t.Code -ne 0) {
    $onlyBrowser = Test-OnlyBrowserMissing $t.Out
    if ($onlyBrowser -and $AllowNoBrowser -and -not $HaveBrowser) {
      Warn 'npm test: every failure above is "Playwright or a browser was not found" (-AllowNoBrowser). All other tests passed.'
    } elseif ($onlyBrowser) {
      Stop-Here 'npm test failed only because the browser tests could not start a browser. Check PW_CORE / PW_CHROME (printed above). Full log: logs\staff-npm-test.log'
    } else {
      # Wall-clock photo tests (s120) fail now and then only under the full parallel load (3 runs on 22-23 Dec, a different test each
      # time, each passing alone). A few failures: rerun ONLY the files that hold them, alone, once; every one must pass, else stop.
      $outL = @($t.Out | ForEach-Object { [string]$_ })
      $nFail = 0; foreach ($l in $outL) { if ($l -match '^\S*\s*fail (\d+)\s*$') { $nFail = [int]$Matches[1] } }
      $fi = -1; for ($i = 0; $i -lt $outL.Count; $i++) { if ($outL[$i] -match 'failing tests:') { $fi = $i; break } }
      $files = @(); if ($fi -ge 0) { $files = @($outL[$fi..($outL.Count - 1)] | ForEach-Object { [regex]::Matches($_, 'tests[\\/]([\w.-]+\.test\.mjs)') } | ForEach-Object { 'tests/' + $_.Groups[1].Value } | Sort-Object -Unique) }
      if ($nFail -lt 1 -or $nFail -gt 3 -or $files.Count -lt 1) {
        Stop-Here ('npm test failed on the Staff ' + $AppTo + ' worktree (' + $nFail + ' failures; 0 expected). Full log: logs\staff-npm-test.log')
      }
      Warn ('npm test: ' + $nFail + ' failure(s) under the full parallel run, in ' + ($files -join ', ') + '. Rerunning only those files, alone, once.')
      Push-Location $WtApp
      try { $t2 = Invoke-Native -Label 'npm test rerun of the failing files' -Exe 'node' -ArgList (@('--test', '--test-timeout=120000', '--test-concurrency=1') + $files) -Capture -OkCodes @(0, 1) -LogFile (Join-Path $script:LogDir 'staff-npm-test-rerun.log') } finally { Pop-Location }
      foreach ($l in @($t2.Out | Where-Object { ([string]$_) -match '(tests|pass|fail) \d+\s*$' })) { Info ([string]$l) }
      if ($t2.Code -ne 0) { Stop-Here ('npm test failed, and the failing files failed again alone (' + ($files -join ', ') + '). Logs: logs\staff-npm-test.log, logs\staff-npm-test-rerun.log') }
      Warn ('npm test: the failing files passed alone (' + ($files -join ', ') + '): load-timing only; every other test passed in the full run.')
    }
  } else { Ok 'npm test passed (0 failures, the browser tests included)' }

  # RENDER GATE (the Dec 19 lesson: the live layout did not match the mockup): compare every PNG with its board before typing APPLY.
  $ShotDir = Join-Path $RunDir 'render-gate'
  if ($HaveBrowser) {
    Info 'RENDER GATE: owner, admin, finance, cleaner and supplies at 390x844 in ?demo, one full-page PNG per screen (list with boards in RENDER-GATE.txt)'
    Info '  stops on: a real person''s name on a demo screen, the word "laundry", undefined/NaN/null on a screen or in a link, a tab bar that is not 5 tabs (owner/admin/finance;'
    Info '  cleaner 4, supplies 2), Unit status above Coming up on Today, an old address (#manage, #manage/inquiries, #manage/money,'
    Info '  #manage/ops, #templates) not landing on its new home, a cleaner or supplies screen it does not have not landing on Today'
    Write-Utf8 $NamesFile ((@($script:RegNames) -join "`n") + "`n")
    $rg = Invoke-Native -Label 'render gate (render-gate.mjs)' -Exe 'node' -ArgList @($RenderGateJs, '--root', $WtApp, '--out', $ShotDir, '--names', $NamesFile) -Capture -OkCodes @(0, 1, 2, 3) -LogFile (Join-Path $script:LogDir 'render-gate.log')
    Remove-Item -LiteralPath $NamesFile -Force -ErrorAction SilentlyContinue
    foreach ($l in @($rg.Out)) { Info (Plain ([string]$l)) }
    if ($rg.Code -eq 3) { Stop-Here ('The render gate saved every screen but a CHECK failed (listed above under "Checks failed"). #55 needs a fix and this script a re-pin. Screens in ' + $ShotDir + '. Nothing was changed.') }
    if ($rg.Code -ne 0) { Stop-Here ('The render gate could not save every screen (exit ' + $rg.Code + ', see the notes above and logs\render-gate.log). Nothing was changed.') }
    $RenderGateNote = 'screenshots in ' + $ShotDir + ' (list with boards in RENDER-GATE.txt)'
    $missLine = @($rg.Out | Where-Object { ([string]$_) -match 'RENDER-GATE-RESULT .*missing=(\d+)' })
    if ($missLine.Count -gt 0 -and ([string]$missLine[0]) -match 'missing=(\d+)' -and [int]$Matches[1] -gt 0) { Warn ($Matches[1] + ' tapped screen(s) could not be opened by the gate (listed under MISSING): compare them by hand in ?demo before APPLY.'); $RenderGateNote += '; ' + $Matches[1] + ' screen(s) MISSING, compared by hand' }
    Ok ('render gate: screenshots saved in ' + $ShotDir)
    Info ('BEFORE APPLY: compare each PNG with its board on ' + $BoardUrl + ' and list every difference (RENDER-GATE.txt names the board of each PNG).')
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $ShotDir + '"') | Out-Null } catch { }
  } else {
    Remove-Item -LiteralPath $NamesFile -Force -ErrorAction SilentlyContinue
    $RenderGateNote = 'SKIPPED (-AllowNoBrowser, no browser on this laptop): compare the screens on a phone after GOLIVE'
    Warn ('render gate ' + $RenderGateNote)
  }
} else { Remove-Item -LiteralPath $NamesFile -Force -ErrorAction SilentlyContinue }


# ---- the edge function ------------------------------------------------------------------------------------------------------
# report-problem is new. Live and in sync with the local merge (site-fn) = an earlier run deployed it; live and not in sync = someone deployed
# it by hand (stop); absent = DEPLOY creates it. Its verify_jwt must be on.
$live0 = Get-LiveFunctions
$FnBefore = @{}; $FnJwt = @{}; $FnDone = @{}
foreach ($f in $Fns) {
  $n = $f.Name
  $FnDone[$n] = $false; $FnJwt[$n] = [bool]$f.Jwt
  if (-not $live0.ContainsKey($n)) {
    $FnBefore[$n] = 'none'
    Info ($n + ' is not live yet: DEPLOY creates it with verify_jwt ' + $(if ($f.Jwt) { 'on' } else { 'off' }))
    continue
  }
  $FnBefore[$n] = [string]$live0[$n].version
  $liveJwt = [bool]$live0[$n].verify_jwt
  if ($liveJwt -ne [bool]$f.Jwt) { Stop-Here ($n + ' is live with verify_jwt ' + $liveJwt + '; this release gives it ' + [bool]$f.Jwt + '. Check by hand. Nothing was changed.') }
  if (-not $f.New) {
    if (Test-InSync $script:WtFn $n 'step0-merged') { $FnDone[$n] = $true; Ok ($n + ' is live (v' + $FnBefore[$n] + '), already in sync with this release (an earlier run deployed it)') }
    elseif (Test-InSync $script:WtSol0 $n 'step0-before') { Ok ($n + ' is live (v' + $FnBefore[$n] + ', verify_jwt ' + $liveJwt + ') and matches ' + $SolBranch + ' before this release; DEPLOY updates it') }
    else { Stop-Here ($n + ' is live (v' + $FnBefore[$n] + ') but matches neither ' + $SolBranch + ' nor this release (see logs\drift-step0-before-' + $n + '.log). Someone deployed it by hand; check first. Nothing was changed.') }
    continue
  }
  if (-not $Applied) { Stop-Here ($n + ' is live but the r6b migration is not applied: it was deployed out of order. Delete it or check by hand. Nothing was changed.') }
  if (Test-InSync $script:WtFn $n 'step0-merged') { $FnDone[$n] = $true; Ok ($n + ' is live (v' + $FnBefore[$n] + ', verify_jwt on), already in sync with this release (an earlier run deployed it)') }
  else { Stop-Here ($n + ' is live (v' + $FnBefore[$n] + ') but does not match this release. Someone deployed it by hand; check first. Nothing was changed.') }
}
$have = Get-SecretNames
$missing = @($FnSecretsNeeded | Where-Object { -not $have.ContainsKey($_) })
$have = $null
if ($missing.Count -gt 0) { Stop-Here ('Missing function secret (name): ' + ($missing -join ', ') + '. report-problem posts to the team group with them. Nothing was changed.') }
Ok ('function secrets set (names only, values not read): ' + ($FnSecretsNeeded -join ', ') + '; nothing new for this release')

# ---- which steps are still to do (fix (b)) ----------------------------------------------------------------------------------
$null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $RelBranch + ':refs/remotes/' + $SiteRemote + '/' + $RelBranch))
$RecordDone = (@((Git -Repo $SiteRepo -GitArgs @('log', '-n', '30', '--format=%s', ($SiteRemote + '/' + $RelBranch)) -Capture).Out | Where-Object { ([string]$_).StartsWith($RecSubj) }).Count -gt 0)
$ApplyDone  = ($Applied -and $DbOpen.Count -eq 0)   # the record is best effort: a finished apply and merge are never asked again for it
if ($ApplyDone -and -not $RecordDone) { Warn ('The release record ("' + $RecSubj + '") is not on ' + $RelBranch + ' although APPLY is finished. Tell the owner; the apply log of that run is the evidence.') }
$DeployDone = ((@($Fns | Where-Object { -not $FnDone[$_.Name] }).Count -eq 0) -and $FnOpen.Count -eq 0)
$GoliveDone = $Done55
if ($DeployDone -and -not $ApplyDone) { Info 'DEPLOY looks finished while APPLY is not (record or #130 merge missing): APPLY finishes its part first.' }
if ($GoliveDone -and -not $DeployDone) { Stop-Here 'Cascade-Staff #55 is merged but DEPLOY is not finished: the order was not followed. Check by hand.' }
$script:ToAsk = @()
if (-not $ApplyDone)  { $script:ToAsk += 'APPLY' }
if (-not $DeployDone) { $script:ToAsk += 'DEPLOY' }
if (-not $GoliveDone) { $script:ToAsk += 'GOLIVE' }
$script:AskIdx = 0
Info ('Step 1 APPLY:  ' + $(if ($ApplyDone) { 'FINISHED (migration applied, #130 merged): skipped, not asked' } elseif ($Applied) { 'to do: the migration is applied; left: ' + $(if (-not $RecordDone) { 'the record, ' } else { '' }) + $(if ($DbOpen.Count -gt 0) { 'the #130 merge' } else { 'nothing but the check' }) } else { 'to do (backup, rehearsal, apply, record, #130 merge)' }))
Info ('Step 2 DEPLOY: ' + $(if ($DeployDone) { 'FINISHED (report-problem in sync, #131 merged): skipped, not asked' } else { 'to do' }))
Info ('Step 3 GOLIVE: ' + $(if ($GoliveDone) { 'FINISHED (#55 merged): skipped, not asked' } else { 'to do' }))
if ($script:ToAsk.Count -gt 0) { Write-Host ('   CONFIRM-ORDER: ' + ($script:ToAsk -join ' ')) -ForegroundColor Magenta } else { Write-Host '   CONFIRM-ORDER: none (every step is finished; the run only checks and prints the summary)' -ForegroundColor Magenta }
Info 'Only these words are asked, in this order, each just before its step. A word that is not the one asked stops the run with nothing more changed.'
Ok 'step 0 finished: nothing has been changed yet'

# ===========================================================================================================================
Say '1. Database: backup, restore proof, rehearsal on a copy, then APPLY (the migration, forward checks, record, merge #130)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRb = @('Database:      first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''; then (only after report-problem is deleted):')
foreach ($d in $DbPrs) { $dbRb += ('               & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + (To-BashPath (Join-Path $script:WtDb ($d.Rb -replace '/', '\'))) + '"   (#' + $d.N + ' ' + $d.Rb + ': ' + $d.RbNote + ')') }
$dbRb += ('               the ledger row ' + ($Versions -join ', ') + ' stays unless the migration is to be applied again later (then delete it by hand)')
$setName = ''
$RehearsalText = ''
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
    $setPath = $bk.Path
    $setName = $bk.Name
    Set-RehearsalPre
    $suiteArgs = @()
    foreach ($s in $RehearsalSuites) { $suiteArgs += (To-BashPath (Join-Path $script:WtDb ('supabase\tests\database\' + $s[0] + '.sql'))) }
    $rh = Bash -Label ('rehearsal of the migration and ' + $RehearsalSuites.Count + ' pgTAP suites on the copy (migration-rehearsal-on-host.sh)') -BashArgs (@((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p6\migration-rehearsal-on-host.sh')), $setPath, (To-BashPath $contract)) + $suiteArgs) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'rehearsal.log')
    foreach ($l in @($rh.Out)) { Info ([string]$l) }
    if ($rh.Code -ne 0) { Stop-Here ('The rehearsal failed (exit ' + $rh.Code + '). Production was not touched. See logs\rehearsal.log (each failing suite and its not-ok lines are listed above).') }
    foreach ($s in $RehearsalSuites) {
      $tapLine = $s[0] + '.sql (' + $s[1] + '/' + $s[1] + ')'
      if (@($rh.Out | Where-Object { ([string]$_).Contains($tapLine) }).Count -ne 1) { Stop-Here ('The rehearsal did not report pgTAP ' + $tapLine + '.') }
    }
    if (@($rh.Out | Where-Object { ([string]$_) -match ('^forward verification: ' + $ForwardCount + ' passed, 0 failed') }).Count -ne 1) { Stop-Here ('The rehearsal did not report all ' + $ForwardCount + ' forward checks passed.') }
    $RehearsalText = 'forward ' + $ForwardCount + '/' + $ForwardCount + ' and pgTAP ' + (($RehearsalSuites | ForEach-Object { $_[0] + ' ' + $_[1] + '/' + $_[1] }) -join ', ') + ' on the copy'
    Ok ('rehearsal passed on ' + $setName + ': ' + $RehearsalText)

    $null = Invoke-Native -Label 'fill-restore-point.mjs (stamp the fresh backup into the contract)' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\fill-restore-point.mjs'), (Fwd $BackupRoot), $contract)
    $null = Invoke-Native -Label 'contract validator after the stamp' -Exe 'node' -ArgList @((Join-Path $script:WtDb 'scripts\migrations\verify-expand-contract.mjs'), '--root', $script:WtDb, '--release', $contract) -Capture
    Info 'Pre-state (verify-only): the checks this release is about to satisfy should show FAIL now; nothing is written.'
    $null = Bash -Label 'apply-release-on-host.sh --verify-only' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only') -OkCodes @(0, 7)
    Info 'APPLY changes the production database: one migration, in ONE transaction with its ledger row:'
    foreach ($d in $DbPrs) { Info ('  ' + $d.Mig + '   (#' + $d.N + ')') }
    Info 'It adds staff_problem_report_v1 (Report a problem saved as an open work order that Needs you lists, owner and admin) and the internal'
    Info 'r6b_pay_line_stay_v1, and re-creates staff_pay_admin_list_v1 and staff_pay_history_v1 so each pay line also gives its transport,'
    Info ('receipt and stay dates (every other key unchanged; md5 guards: admin list ' + $Md5AdminBefore.Substring(0, 8) + ', history ' + $Md5HistBefore.Substring(0, 8) + '). No existing row changes. Staff 3.9.3')
    Info ('keeps working. Then the ' + $ForwardCount + ' forward checks. Then the stamped contract is pushed to ' + $RelBranch + ' as the record, and #130 is merged')
    Info 'into main (the merge runs the booking site Pages workflow; no page of the site changes).'
    Confirm-Word 'APPLY' ('production: the Cascade database (the r6b migration), then GitHub: the record on ' + $RelBranch + ' and #130 merged into main')
    foreach ($l in $dbRb) { Add-Rollback $l }
    $ap = Bash -Label 'apply-release-on-host.sh (production apply)' -BashArgs @($applyScript, (To-BashPath $contract)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'apply.log')
    foreach ($l in @($ap.Out)) { Info ([string]$l) }
    $db2 = Get-DbState
    if ($db2['LEDGER'] -ne '0') { Add-Changed ('production database: r6b migration applied, ledger row ' + $db2['APPLIED']) }
    if ($ap.Code -ne 0) {
      if ($db2['LEDGER'] -eq [string]$MigN) { Stop-Here ('The migration is applied but a forward check failed (exit ' + $ap.Code + '). See logs\apply.log; roll back with the database lines below if needed.') }
      Stop-Here ('The apply failed (exit ' + $ap.Code + ') and the ledger has no r6b row: the transaction rolled back, the database is unchanged. See logs\apply.log.')
    }
    if ($db2['LEDGER'] -ne [string]$MigN) { Stop-Here ('The apply reported success but the ledger has ' + $db2['LEDGER'] + ' of ' + $MigN + ' r6b rows. Check by hand.') }
    Ok ('applied, all ' + $ForwardCount + ' forward checks ok')
    # The evidence goes into the stamped contract (a file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments).
    $evidence = $RehearsalText + '; production forward ' + $ForwardCount + '/' + $ForwardCount + '.'
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js ('const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence=(c.compatibility.evidence?c.compatibility.evidence+" ":"")+"Production release "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": ' + $evidence + '";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));')
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    Copy-Item -LiteralPath $contract -Destination $stampedOut -Force
    $Applied = $true
  } else {
    Info ('APPLY is not finished: the migration is applied, but ' + $(if (-not $RecordDone) { 'the record is not on ' + $RelBranch + ' and ' } else { '' }) + $(if ($DbOpen.Count -gt 0) { '#130 is not merged' } else { 'nothing else' }) + '. Only that part is left.')
    Confirm-Word 'APPLY' ('GitHub: ' + $(if (-not $RecordDone) { 'the record on ' + $RelBranch + ' and ' } else { '' }) + '#130 merged into main (the database is already applied)')
    foreach ($l in $dbRb) { Add-Rollback $l }
    $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
    Ok ('forward checks ok on production (' + $ForwardCount + ')')
  }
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
$db3 = Get-DbState
if ($db3['PROB'] -ne 'true' -or $db3['STAY'] -ne 'true' -or $db3['ADMIN'] -ne $Md5AdminAfter -or $db3['HIST'] -ne $Md5HistAfter) { Stop-Here 'After the apply the set B functions are not all in place (staff_problem_report_v1, r6b_pay_line_stay_v1, the two pay bodies). Check by hand.' }
Ok 'staff_problem_report_v1, r6b_pay_line_stay_v1 and the set B pay bodies are live'

# #130 into main, pinned to its reviewed head.
$DbMergeOid = @{}
foreach ($d in $DbPrs) {
  $pp = Get-Pr $SiteSlug $d.N
  if ($pp.state -eq 'MERGED') { $DbMergeOid[$d.N] = Get-MergeOid $pp; Ok ('#' + $d.N + ' already merged'); continue }
  if ($pp.baseRefName -ne 'main') { Stop-Here ('#' + $d.N + ' now targets ' + $pp.baseRefName + ', expected main. It was not merged.') }
  if ($pp.headRefOid -ne $d.Head) { Stop-Here ('#' + $d.N + ' head moved to ' + $pp.headRefOid + ' (reviewed: ' + $d.Head + '). It was not merged; the database already has the reviewed migration.') }
  $pp = Merge-Pr $SiteSlug $d.N $d.Head
  $DbMergeOid[$d.N] = Get-MergeOid $pp
  Add-Changed ('#' + $d.N + ' merged into main (merge commit ' + $DbMergeOid[$d.N].Substring(0, 8) + '); the booking site Pages workflow runs (no page changed)')
}
foreach ($d in $DbPrs) {
  Add-Rollback ('Main:          only after the database rollback: in a worktree of main, git revert -m 1 --no-edit ' + $DbMergeOid[$d.N] + ' (#' + $d.N + '; removes ' + ($d.Files -join ', ') + '), then push to main')
}

# ===========================================================================================================================
Say '2. DEPLOY report-problem and release-expired-holds (from the local merge of #131 and #150), then merge both into the sol branch'
# ===========================================================================================================================
$fnRbs = @()
foreach ($f in $Fns) {
  if ($f.New) { $fnRbs += ('Function:      npx.cmd --yes ' + $SupabaseCli + ' functions delete ' + $f.Name + ' --project-ref ' + $ProjectRef + '   (new in this release; the 3.10.0 app then copies the problem and opens the team group)') }
  else { $fnRbs += ('Function:      cd "' + $script:WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $f.Name + ' --project-ref ' + $ProjectRef + $(if ($f.Jwt) { '' } else { ' --no-verify-jwt' }) + ' --use-api   (puts back the version before this release; the missing-report pushes stop)') }
}
$FnPending = @($Fns | Where-Object { -not $FnDone[$_.Name] } | ForEach-Object { $_.Name })
if ($DeployDone) {
  foreach ($l in $fnRbs) { Add-Rollback $l }
  Ok 'step 2 is finished (not asked again): report-problem is live from this release and #131 is merged'
} else {
  if ($FnPending.Count -gt 0) {
    if ($HaveDeno) {
      Push-Location $script:WtFn
      try { $null = Invoke-Native -Label ('deno check of ' + ($FnPending -join ', ') + ' (check-predeploy.mjs)') -Exe 'node' -ArgList (@('scripts/check-predeploy.mjs') + $FnPending) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
      finally { Pop-Location }
      Ok ('deno check passes for ' + ($FnPending -join ', ') + ' in the local merge')
    } else { Ok 'deno check passed in #131''s CI at its pinned head (checked green in step 0)' }
    Info ('Deploys to ' + $ProjectRef + ' from the local merge of #131 and #150: ' + ($FnPending -join ', ') + ' (report-problem NEW with verify_jwt on; release-expired-holds updated, verify_jwt stays off). No new secret.')
    Info 'Updated: the hourly release-expired-holds run also sends the gentle "cleaning report not sent yet" push, one per cleaner per run (4:00 pm on the check-out day, 8:00 am the next day).'
    Info 'New: a cleaner, supplies, inspector, owner or admin account sends Report a problem; it is saved by staff_problem_report_v1 under their own'
    Info 'token (so it shows on Needs you) and posted once to the team Telegram group, with the photo when there is one.'
  } else { Info 'report-problem is already live from this release; only the #131 merge is left.' }
  Info ('Then #131 is merged into ' + $SolBranch + ' (no workflow there deploys).')
  Confirm-Word 'DEPLOY' ('production: ' + $(if ($FnPending.Count -gt 0) { 'the edge function ' + ($FnPending -join ', ') + ', then ' } else { '' }) + 'GitHub: #131 merged into ' + $SolBranch)
  foreach ($l in $fnRbs) { Add-Rollback $l }
  foreach ($n in $FnPending) {
    $dArgs = @('--yes', $SupabaseCli, 'functions', 'deploy', $n, '--project-ref', $ProjectRef)
    if (-not $FnJwt[$n]) { $dArgs += '--no-verify-jwt' }
    $dArgs += '--use-api'
    Push-Location $script:WtFn
    try {
      $null = Invoke-Native -Label ('supabase functions deploy ' + $n) -Exe 'npx.cmd' -ArgList $dArgs
    } finally { Pop-Location }
    Add-Changed ($n + ' deployed from the local merge of #131 and #150' + $(if (@($Fns | Where-Object { $_.Name -eq $n -and $_.New }).Count) { ' (new)' } else { ' (updated)' }))
    if (-not (Test-InSync $script:WtFn $n 'post')) { Stop-Here ($n + ' is not in sync with the local merge after its deploy (see logs\drift-post-' + $n + '.log).') }
    Ok ($n + ' live matches the reviewed code byte for byte')
  }
  foreach ($f in $FnPrs) {
    $pp = Get-Pr $SiteSlug $f.N
    if ($pp.state -eq 'MERGED') { Ok ('#' + $f.N + ' already merged'); continue }
    if ($pp.headRefOid -ne $f.Head) { Stop-Here ('#' + $f.N + ' head moved to ' + $pp.headRefOid + ' (reviewed: ' + $f.Head + '). It was not merged; its function is already live from the reviewed head.') }
    if ($pp.baseRefName -ne $SolBranch) { Stop-Here ('#' + $f.N + ' now targets ' + $pp.baseRefName + ', expected ' + $SolBranch + '. Nothing more was merged.') }
    $pp = Merge-Pr $SiteSlug $f.N $f.Head
    Add-Changed ('#' + $f.N + ' merged into ' + $SolBranch + ' (merge commit ' + (Get-MergeOid $pp).Substring(0, 8) + '); only the functions type-check workflow runs, nothing deploys')
  }
}
$FnMergeOid = @{}; foreach ($f in $FnPrs) { $FnMergeOid[$f.N] = Get-MergeOid (Get-Pr $SiteSlug $f.N) }
foreach ($f in $FnPrs) {
  Add-Rollback ('Sol branch:    after the function is deleted: in a worktree of ' + $SolBranch + ', git revert -m 1 --no-edit ' + $FnMergeOid[$f.N] + ' (#' + $f.N + '; removes ' + (($f.Files | Where-Object { $_ -like 'supabase/functions/*' }) -join ', ') + ', and takes report-problem out of .github/workflows/cascade-ci.yml and docs/architecture/edge-auth-manifest.json), then push to ' + $SolBranch)
}
$null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $SolBranch + ':refs/remotes/' + $SiteRemote + '/' + $SolBranch))
$SolAfter = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
foreach ($f in $FnPrs) { $null = Git -Repo $SiteRepo -GitArgs @('merge-base', '--is-ancestor', $FnMergeOid[$f.N], $SolAfter) -Label ('the #' + $f.N + ' merge is in ' + $SolBranch) }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtSol, $SolAfter)
$live1 = Get-LiveFunctions
$FnAfter = @{}
foreach ($f in $Fns) {
  $n = $f.Name
  if (-not (Test-InSync $WtSol $n 'sol-after')) { Stop-Here ($n + ' does not match the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8) + ' (see logs\drift-sol-after-' + $n + '.log). Check by hand.') }
  if (-not $live1.ContainsKey($n)) { Stop-Here ($n + ' is not listed after the deploy.') }
  if ([bool]$live1[$n].verify_jwt -ne $FnJwt[$n]) { Stop-Here ($n + ' is live with verify_jwt ' + [string][bool]$live1[$n].verify_jwt + ' after the deploy; expected ' + [string]$FnJwt[$n] + '. Redeploy it with the right flag before anything else.') }
  $FnAfter[$n] = [string]$live1[$n].version
  Ok ($n + ' live v' + $FnAfter[$n] + ', status ' + [string]$live1[$n].status + ', verify_jwt ' + [string]$FnJwt[$n] + ', matches the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))
}

# ===========================================================================================================================
Say '3. GOLIVE: Cascade-Staff #55 into main (Staff 3.10.0 on GitHub Pages)'
# ===========================================================================================================================
if ($Done55) {
  Ok 'step 3 is finished (not asked again): Cascade-Staff #55 already merged'
} else {
  Info ('Marks #55 ready and merges it (head ' + $Pr55Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellBefore + ').')
  Info 'Admin Today: one House list, one row per booking to confirm (Confirm or Review). One Money page with Transactions to review and Ops;'
  Info 'Manage retired (old links land on the new homes). More: one Cassy (Draft a reply and Templates), one Money, one Help, Bookings. Calendar guest'
  Info 'card: notes once and one Edit. Cleaner: one pay button and Report a problem (Needs you and the team group, with a photo). Pay rows say what'
  Info 'each line is for. KPIs without the chart notes.'
  Info ('Render gate: ' + $RenderGateNote)
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (Cascade-Staff main)'
  $p55 = Get-Pr $StaffSlug $Pr55
  if ($p55.headRefOid -ne $Pr55Head) { Stop-Here ('#55 head moved to ' + $p55.headRefOid + ' (reviewed: ' + $Pr55Head + '). Nothing was merged.') }
  if ($p55.baseRefName -ne 'main') { Stop-Here ('#55 now targets ' + $p55.baseRefName + ', expected main. Nothing was merged.') }
  $p55 = Merge-Pr $StaffSlug $Pr55 $Pr55Head
  Add-Changed ('Cascade-Staff #55 merged into main (merge commit ' + (Get-MergeOid $p55).Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
  $Done55 = $true
}
$Merge55 = Get-MergeOid $p55
$AppBack = $AppLive; if ($AppBack -eq '') { $AppBack = $AppLiveOk }
$rb1 = 'git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $StaffRemote + '/main'
$rb2 = 'cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge55 + '   (Staff ' + $AppBack + ' again; reverts every file #55 changed: git diff --stat ' + $Merge55 + '^1 ' + $Merge55 + ')'
$rb3 = 'then set CACHE_NAME in sw.js and PC_SHELL in app.js to ' + $ShellRollback + ' (and the test pins that name the shell, e.g. tests that read sw.js), npm test, commit, git push ' + $StaffRemote + ' HEAD:refs/heads/main'
Add-Rollback ('Staff app:     ' + $rb1); Add-Rollback ('               ' + $rb2); Add-Rollback ('               ' + $rb3)
$served = @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'")) + @($AppMarkers | ForEach-Object { 'app.js|' + $_ })
$staffServed = Wait-Served $LiveAppUrl $served ('Staff ' + $AppTo)
if ($staffServed) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo) } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for Cascade-Staff, then open ' + $LiveAppUrl + 'app.js.') }

# ===========================================================================================================================
Say 'Read-only checks after GOLIVE'
# ===========================================================================================================================
$post = @'
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'PROB=' || (to_regprocedure('public.staff_problem_report_v1(uuid,text,boolean,text,text)') is not null and has_function_privilege('authenticated', 'public.staff_problem_report_v1(uuid,text,boolean,text,text)', 'execute'))::text;
select 'PAY=' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_admin_list_v1()')), 'missing') || '/' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_history_v1(date)')), 'missing');
select 'WO=' || (select count(*) from public.work_orders where source_kind = 'cleaning_issue' and source_ref like 'staff_app:%')::text || ' saved, ' || (select count(*) from public.work_orders where source_kind = 'cleaning_issue' and source_ref like 'staff_app:%' and status in ('open', 'in_progress', 'awaiting_external'))::text || ' open';
rollback;
'@
$pr = Invoke-ProdSql 'post-golive' $post
$pv = @{}; foreach ($l in @($pr.Out)) { if (([string]$l) -match '^(PROB|PAY|WO)=(.*)$') { $pv[$Matches[1]] = $Matches[2] } }
foreach ($k in @('PROB', 'PAY', 'WO')) { if (-not $pv.ContainsKey($k)) { $pv[$k] = '(not read)' } }
$PostLines = @()
$PostLines += ('staff_problem_report_v1 live and callable by signed-in staff: ' + $pv['PROB'] + ' (expected true)')
$PostLines += ('pay bodies (admin list / history): ' + $pv['PAY'] + ' (expected ' + $Md5AdminAfter + '/' + $Md5HistAfter + ')')
$PostLines += ('problems reported from the app so far (work orders, counts only): ' + $pv['WO'])
$PostLines += ('report-problem: live v' + $FnAfter['report-problem'] + ', verify_jwt ' + [string]$FnJwt['report-problem'] + ' (expected True)')
if ($pv['PROB'] -ne 'true' -or $pv['PAY'] -ne ($Md5AdminAfter + '/' + $Md5HistAfter)) { Warn 'The set B database functions are not as this release sets them. Check by hand.' }
foreach ($l in $PostLines) { Info $l }

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Round 6 set B, go-live 2 (Staff 3.10.0, r6b_server_20270129, report-problem) - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $MigN + ' migration applied (ledger ' + $db3['APPLIED'] + '), ' + $ForwardCount + ' forward checks ok' + $(if ($setName -ne '') { ', restore point ' + $setName } else { '' }))
[void]$sum.Add('Database merge: ' + (($DbPrs | ForEach-Object { '#' + $_.N + ' ' + $DbMergeOid[$_.N] }) -join ', '))
foreach ($f in $Fns) { $n = $f.Name; [void]$sum.Add('Edge function ' + $n + ': ' + $(if ($FnBefore[$n] -eq 'none') { 'new' } else { 'v' + $FnBefore[$n] }) + ' to v' + $FnAfter[$n] + ', verify_jwt ' + [string]$FnJwt[$n] + ', in sync with sol ' + $SolAfter.Substring(0, 8) + ' (before ' + $SolBase.Substring(0, 8) + ')') }
[void]$sum.Add('Function merge: ' + (($FnPrs | ForEach-Object { '#' + $_.N + ' ' + $FnMergeOid[$_.N] }) -join ', '))
[void]$sum.Add('Staff app: ' + $AppTo + ' / ' + $ShellTo + ' served: ' + [string]$staffServed + '; Cascade-Staff #55 ' + $Merge55)
[void]$sum.Add('Render gate: ' + $RenderGateNote)
[void]$sum.Add('GitHub account for every push and merge: ' + $GhAccount)
[void]$sum.Add('')
[void]$sum.Add('Read-only checks after GOLIVE:')
foreach ($l in $PostLines) { [void]$sum.Add('  ' + $l) }
[void]$sum.Add('')
[void]$sum.Add('Phone checks now (Lloyd; reload once, close and reopen the app if the old version stays):')
[void]$sum.Add('  1. Every role: the footer reads v' + $AppTo + '.')
[void]$sum.Add('  2. Admin Today: one House list (Inbox, Money, Pay and expenses, Reports, Inventory) under Coming up and Unit status; a booking to confirm shows')
[void]$sum.Add('     one row with Confirm (receipt matches) or Review (short).')
[void]$sum.Add('  3. Money: one page, with Transactions to review and Ops (owner and admin); finance sees Money without those two.')
[void]$sum.Add('  4. More: one Cassy row (Draft a reply and Templates on one page), one Help row (guides, What''s new, the tour, search), Bookings beside Guests.')
[void]$sum.Add('  5. Old Manage links land right: an old bookmark or alert to Manage opens Money; Inquiries opens Bookings; Manage Money opens Transactions to')
[void]$sum.Add('     review; Ops opens Ops in Money; Templates opens Cassy > Templates.')
[void]$sum.Add('  6. Calendar guest card: the notes show once, under the name, and there is one Edit row (owner and admin); the cleaner reads the notes, no Edit.')
[void]$sum.Add('  7. Cleaner: Report a problem with a photo and "Blocks the next guest" on: it shows on admin Needs you as a task (At risk, Blocks the next')
[void]$sum.Add('     arrival) and in the team Telegram group with the photo; close the test task on Tasks afterwards.')
[void]$sum.Add('  8. Pay and expenses (and a waiting request on Today): each line says what it is for, e.g. "Cleaning fee - stay 12 to 15 Oct - amount",')
[void]$sum.Add('     transport and receipts on their own lines.')
[void]$sum.Add('  9. KPIs: no chart notes; an item over its usual amount says so on its row; Admin shows Last reading as one row; Meter checks only when needed.')
[void]$sum.Add(' 10. Cleaner: one pay button. Supplies: Tell admin what to buy, no Need supplies?.')
[void]$sum.Add(' 11. Everyone: phone alerts, camera and meter photos, receipt scan, door page, and the app with no signal.')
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
