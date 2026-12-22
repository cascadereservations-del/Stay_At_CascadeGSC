# Release-R6.ps1
# Production release of round 6 (go-live 1 of "Build both", Dec 22 2026): Staff 3.9.3 (cs-shell-v143) with set A, the audit fixes, the
# one-fee-per-stay pay rule, Pay and expenses, Ask Cassy, the missed Airbnb block alert and the direct-stays calendar feed for Airbnb.
# Five database migrations (release contract r6_server_20270129, next to this script), seven edge functions, the Staff app.
# Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/r6-3.9.3):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r6-3.9.3\Release-R6.ps1"
#   where <checkout> is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql, ACL-REPLAY.sql, render-gate.mjs and r6_server_20270129.release.json are in the same folder as this script.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"  -StaffRepoPath "C:\path\to\Cascade-Staff"  -AllowNoBrowser
#
# What ships (heads pinned below; step 0 stops if a head moved):
#   Stay_At_CascadeGSC -> main, applied and merged in migration-timestamp order:
#     #124 claude/r6-pay-history          20270128000700_r6_pay_history.sql        (Pay and expenses: staff_pay_history_v1)
#     #120 claude/airbnb-block-alert-sql  20270129000000_airbnb_block_alert.sql    (missed Airbnb block alert, hourly pg_cron)
#     #122 claude/audit-db-dec22          20270129000100_audit_dec22_fixes.sql     (audit Dec 22: five database faults)
#     #126 claude/one-fee-per-stay        20270129000200_one_fee_per_stay.sql      (one cleaning fee per stay)
#     #129 claude/r6-report-photos        20270129000300_r6_report_photos.sql      (set A report photos; also holds #126's commit)
#   Stay_At_CascadeGSC -> codex/cascade-waves-0-1-sol (functions), deployed and merged in this order:
#     #118 staff-users, #123 upload-photo, #127 then #128 submit-cleaning + telegram-expense (#128 holds #127's commit),
#     #114 admin-ask-cassy (new, verify_jwt ON), #121 notify-airbnb-block (new, --no-verify-jwt), #125 direct-ical (new, --no-verify-jwt;
#     its secret CASCADE_ICAL_FEED_TOKEN is made here, 32 random bytes as hex, never printed)
#   Cascade-Staff #54 claude/staff-3.9.3-r6 -> main: Staff 3.9.3, cs-shell-v143 (GitHub Pages). It holds Cascade-Staff #48, #52 and #53;
#     GitHub marks those merged when #54 merges (checked, never merged separately).
#
# Steps (stops at the first failure):
#   0. Read-only: tools, gh login, every PR head, base, merge state and CI, Cascade-Staff main 3.9.2 at db5207e (or held by #54), the DB PRs
#      and the function PRs merged LOCALLY in a private worktree each (a conflict stops here), the release contract and migration hashes,
#      the database state, PRECHECKS.sql (the read-only checks of audit-dec22/RELEASE-CHECKS.md included), every staff account's role and
#      registered name, the full Staff test run (npm test, the 15 Playwright browser tests included) in a private worktree of #54, the
#      RENDER GATE (owner, admin, finance, cleaner and supplies at 390x844 in ?demo, PNGs listed beside their boards), the seven functions
#      (live version, verify_jwt, drift) and the secret names.
#   1. Backup, restore proof and rehearsal on a copy (five migrations, 13 forward checks, six pgTAP suites), then        [types APPLY]
#      the five migrations applied to production (one transaction each, with its ledger row), the forward checks, the stamped contract
#      pushed to release/r6-3.9.3 as the record, then the five DB PRs merged into main in order.
#   2. The feed secret (made only when absent), the seven functions deployed from the local merge of the function PRs,  [types DEPLOY]
#      drift-checked, then the seven function PRs merged into the sol branch in order and every function checked again.
#   3. Cascade-Staff #54 merged into main; wait up to 15 minutes for GitHub Pages to serve 3.9.3.                     [types GOLIVE]
# Ends with the read-only checks after go-live, the phone checks, the owner's own step (the Airbnb calendar import) and the exact
# rollback commands (also saved in the run folder as SUMMARY-and-ROLLBACK.txt).
#
# Every step that changes production or GitHub says what it will do and waits for a typed word.
# Re-running after a stop is safe: applied migrations (ledger rows), the pushed record, functions already in sync, an existing feed secret
# and merged PRs are detected and skipped.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own bash runners
# read them; the feed token goes only into the owner-only folder and the Supabase secret; the Supabase CLI uses its stored login; secret
# NAMES only are checked.

param(
  [string]$SiteRepoPath = '',
  [string]$StaffRepoPath = '',
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here). The feed link
  # direct-ical-feed-link.txt is written here (owner-only), never printed.
  [string]$SecretRoot = (Join-Path $env:USERPROFILE 'Cascade-Secrets'),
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

# ---- pinned release facts (2026-12-22) ------------------------------------------------------------------------------------
$SiteSlug  = 'cascadereservations-del/Stay_At_CascadeGSC'
$StaffSlug = 'cascadereservations-del/Cascade-Staff'
$StaffRepoName = 'Cascade-Staff'   # the repo was renamed from cascade-staff; clone and remote matching ignores case
$SolBranch = 'codex/cascade-waves-0-1-sol'
$RelBranch = 'release/r6-3.9.3'
$RelDir    = 'release/r6-3.9.3'
# The database PRs, in migration-timestamp order (the apply order and the merge order). Suites: pgTAP files each PR adds or updates, with plan.
$DbPrs = @(
  @{ N = 124; Branch = 'claude/r6-pay-history';         Head = '953fc953bf62aa9ed9d10e526df366deb4dd5848'; Mig = '20270128000700_r6_pay_history.sql';     Sha = '79b03cd8091776356f9a3b5abb8386869e5738400f04ca432f55dcb0568b4ff6'; Rb = 'supabase/rollbacks/20270128_r6_pay_history.sql';    RbNote = 'own begin/commit; drops staff_pay_history_v1, no data' },
  @{ N = 120; Branch = 'claude/airbnb-block-alert-sql'; Head = '9f041a69213cb6aa0ea1fc4a82b7f09749ccf331'; Mig = '20270129000000_airbnb_block_alert.sql'; Sha = '1f7a9b88b7cc677c03bb3f73158e50d7023f2a47815a2d6ccc65df1a54b5b514'; Rb = 'supabase/rollbacks/20270129_airbnb_block_alert.sql'; RbNote = 'no begin/commit (three statements); stops the hourly job, drops the two functions, no data' },
  @{ N = 122; Branch = 'claude/audit-db-dec22';         Head = 'bb9d8ee59809947d1a2ad303a0b4bf6e7666e2fe'; Mig = '20270129000100_audit_dec22_fixes.sql';  Sha = 'b0e980666d59c874e0f5355334231e757bd14a66be6b7b16d117d4c7916e61ac'; Rb = 'supabase/rollbacks/20270129_audit_dec22_fixes.sql'; RbNote = 'own begin/commit; DATA LOSS: stay_staying.left_out (people left off a stay are listed again)' },
  @{ N = 126; Branch = 'claude/one-fee-per-stay';       Head = '6457ed34216f79fd2e4d790b21517f3c6c899f93'; Mig = '20270129000200_one_fee_per_stay.sql';   Sha = '439024964f07056e9d881e4ee5e1f0744dd55c5e933757684c876057bbd8c2cd'; Rb = 'supabase/rollbacks/20270129_one_fee_per_stay.sql';  RbNote = 'no begin/commit around the whole file; reports saved with fee 0 keep the 0' },
  @{ N = 129; Branch = 'claude/r6-report-photos';       Head = '97714c7924107e5b4ec3d2ddf60b09446e374d3f'; Mig = '20270129000300_r6_report_photos.sql';   Sha = '778eb8e162778ce9ecef762181c6d1cdc7a07dc36b51ad42f0629b1b0ddd7990'; Rb = 'supabase/rollbacks/20270129_r6_report_photos.sql';  RbNote = 'own begin/commit; keeps cleaning_sessions.photo_manifest and its rows' })
$RehearsalSuites = @(@('r6_pay_history', 14), @('audit_dec22_fixes', 24), @('s105_contact_fallback', 9), @('one_fee_per_stay', 21), @('s135_pay_extras_fix', 21), @('r6_report_photos', 26))
$ContractName = 'r6_server_20270129.release.json'
$ContractRel  = 'supabase/releases/' + $ContractName
$ContractId   = 'r6_server_20270129'
$ForwardCount = 13
$Versions = @('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300')
$R5Versions = @('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400', '20270128000500', '20270128000600')
$PreSqlRel = 'supabase/releases/support/s136_pre_grants.sql'
$AclRoles = 'public|anon|authenticated|service_role'
$AclShapes = @(
  ('^do \$acl\$ declare r text; begin foreach r in array array\[''anon'', ''authenticated'', ''service_role''\] loop if not exists \(select 1 from pg_roles where rolname = r\) then execute format\(''create role %I nologin noinherit'', r\); end if; end loop; end \$acl\$;$'),
  ('^revoke all on (schema public|all (routines|tables|sequences) in schema public) from public, anon, authenticated, service_role;$'),
  ('^grant [^;]+ to (' + $AclRoles + ')( with grant option)?;$'),
  ('^do \$g\$ begin grant [^;]+ to (' + $AclRoles + ')( with grant option)?; exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name then raise warning ''acl replay skipped \(not on the copy\): %'', sqlerrm; end \$g\$;$'),
  ('^alter default privileges( in schema public)? grant [A-Z, ]+ on (tables|sequences|functions|types|schemas) to (' + $AclRoles + ')( with grant option)?;$'),
  ('^alter default privileges revoke all on (tables|sequences|functions|types|schemas) from public, anon, authenticated, service_role;$'))
$PrecheckRows = 21
$RecSubj = 'Record: r6 server release applied'
# The function PRs, in merge order. #128 holds #127's commit, so #127 merges first. Each lists the functions it carries.
$FnPrs = @(
  @{ N = 118; Branch = 'claude/r6-owner-name';         Head = 'd1e4c96b3233161d717bc50f9ae627c0bc323de6'; Fns = @('staff-users') },
  @{ N = 123; Branch = 'claude/audit-upload-finance';  Head = 'ac2423c4b1d13b652006148e6d8ebb6c7dcfc507'; Fns = @('upload-photo') },
  @{ N = 127; Branch = 'claude/one-fee-per-stay-fn';   Head = '7113d8659947ff6644f3175334ca11d5b7713027'; Fns = @('submit-cleaning', 'telegram-expense') },
  @{ N = 128; Branch = 'claude/r6-report-photos-fn';   Head = '2274d3384139cfc6a417b9b0415edefb7037e4d9'; Fns = @('submit-cleaning', 'telegram-expense') },
  @{ N = 114; Branch = 'claude/ask-cassy-admin';       Head = 'ce8cbe412621f9c431716840a75c4f4f90333bc8'; Fns = @('admin-ask-cassy') },
  @{ N = 121; Branch = 'claude/airbnb-block-alert';    Head = 'ec2961477db65ce9624679be47b81397c4cf18e0'; Fns = @('notify-airbnb-block') },
  @{ N = 125; Branch = 'claude/direct-ical-feed';      Head = 'a1360a7f9518c455b0c88c21f1b0288f7fb056ce'; Fns = @('direct-ical') })
# The functions, in deploy order. Existing ones keep the verify_jwt they have live (read in step 0); new ones get the one given here.
$Fns = @(
  @{ Name = 'staff-users';         New = $false; Jwt = $null },
  @{ Name = 'upload-photo';        New = $false; Jwt = $null },
  @{ Name = 'submit-cleaning';     New = $false; Jwt = $null },
  @{ Name = 'telegram-expense';    New = $false; Jwt = $null },
  @{ Name = 'admin-ask-cassy';     New = $true;  Jwt = $true },
  @{ Name = 'notify-airbnb-block'; New = $true;  Jwt = $false },
  @{ Name = 'direct-ical';         New = $true;  Jwt = $false })
$FnSecretsNeeded = @('TELEGRAM_BOT_TOKEN', 'TELEGRAM_FINANCE_CHAT_ID', 'CASCADE_CRON_SHARED_SECRET')
$FnSecretsCassy  = @('CASCADE_OPENROUTER_BOT_KEY', 'CASCADE_GEMINI_BOT_KEY')   # at least one (Ask Cassy's model)
$FnSecretsPush   = @('VAPID_PUBLIC_KEY', 'VAPID_PRIVATE_KEY', 'VAPID_SUBJECT')
$IcalSecret = 'CASCADE_ICAL_FEED_TOKEN'
$IcalLinkName = 'direct-ical-feed-link.txt'
# The Staff app.
$Pr54 = 54; $Pr54Branch = 'claude/staff-3.9.3-r6'; $Pr54Head = '91463956630fe6a4881c384593dc1ebc9414b8ce'
$StaffMainPinned = 'db5207e9c7d656431fb74189441da1c3bd5d5b89'
$StaffInside = @(@{ N = 48; Head = 'edbc5520fb74a17b2a8521d7c78bf3e079c451b6' }, @{ N = 52; Head = '88d1b68ae3f23143bcf7fce5d73b8dd5fd8c327b' }, @{ N = 53; Head = '3a3397a0ae7e89621c5028da76147e2ce5622dff' })
$AppLiveOk = '3.9.2'; $ShellLive = 'cs-shell-v141'; $AppTo = '3.9.3'; $ShellTo = 'cs-shell-v143'; $ShellRollback = 'cs-shell-v144'
$AppMarkers = @('function renderPayex(', 'function R6R_page(')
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
  $inV = "('" + ($Versions -join "', '") + "')"
  $inR5 = "('" + ($R5Versions -join "', '") + "')"
  $sql = @"
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'LEDGER=' || (select count(*) from supabase_migrations.schema_migrations where version in $inV)::text;
select 'APPLIED=' || coalesce((select string_agg(version, ',' order by version) from supabase_migrations.schema_migrations where version in $inV), 'none');
select 'R5=' || (select count(*) from supabase_migrations.schema_migrations where version in $inR5)::text;
select 'HIST=' || (to_regprocedure('public.staff_pay_history_v1(date)') is not null)::text;
select 'GAPS=' || (to_regprocedure('public.airbnb_block_gaps_v1()') is not null)::text;
select 'LEFTOUT=' || exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'stay_staying' and column_name = 'left_out')::text;
select 'ONEFEE=' || exists (select 1 from pg_trigger where not tgisinternal and tgname = 'cleaning_sessions_one_fee')::text;
select 'MANIFEST=' || exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cleaning_sessions' and column_name = 'photo_manifest')::text;
select 'REPORT=' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.cleaning_report_v1(uuid)')) = 'e5008e853dffeeaa09d9cf11d632835f', false)::text;
rollback;
"@
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'APPLIED', 'R5', 'HIST', 'GAPS', 'LEFTOUT', 'ONEFEE', 'MANIFEST', 'REPORT')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|APPLIED|R5|HIST|GAPS|LEFTOUT|ONEFEE|MANIFEST|REPORT)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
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
  Ok ('all ' + $PrecheckRows + ' prechecks ok (rows 12 to 21 are the RELEASE-CHECKS.md answers: keep them; the log is logs\prechecks-' + $when + '.log)')
}
# Merges the given PR heads, in order, into a private detached worktree at $baseRef (local only: nothing is pushed). A conflict stops.
function New-LocalMerge([string]$repo, [string]$wt, [string]$baseRef, $prs, [string]$label) {
  $null = Git -Repo $repo -GitArgs @('worktree', 'add', '--detach', '--quiet', $wt, $baseRef)
  foreach ($p in $prs) {
    $m = Git -Repo $wt -GitArgs @('-c', 'user.name=Release-R6 local merge', '-c', 'user.email=release-r6@localhost', 'merge', '--no-ff', '--no-edit', '--quiet', '-m', ('local merge of #' + $p.N + ' (' + $label + ', not pushed)'), $p.Head) -Capture -OkCodes @(0, 1) -Label ('local merge of #' + $p.N)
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

# ===========================================================================================================================
Say '0. Read-only checks (nothing is changed in this step)'
# ===========================================================================================================================
if ($PSVersionTable.PSVersion.Major -ne 5) { Warn ('This script was written for Windows PowerShell 5.1; this is ' + $PSVersionTable.PSVersion.ToString() + '.') }
if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
$script:AclReplayPath = Join-Path $PSScriptRoot 'ACL-REPLAY.sql'
$RenderGateJs = Join-Path $PSScriptRoot 'render-gate.mjs'
$ContractSrc = Join-Path $PSScriptRoot $ContractName
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-r6-3.9.3' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

# deno is optional: every function PR's GitHub CI (deno check and deno test) ran at its pinned head, and step 0 stops unless that CI is green.
if (-not (Get-Command 'deno' -ErrorAction SilentlyContinue)) {
  $denoDirs = @((Join-Path $env:USERPROFILE '.deno\bin'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'), (Join-Path $env:USERPROFILE 'scoop\shims'), 'C:\ProgramData\chocolatey\bin')
  foreach ($d in $denoDirs) { if (Test-Path -LiteralPath (Join-Path $d 'deno.exe') -PathType Leaf) { $env:Path = $d + ';' + $env:Path; Info ('Using deno from ' + $d); break } }
}
$HaveDeno = [bool](Get-Command 'deno' -ErrorAction SilentlyContinue)
if (-not $HaveDeno) { Info 'deno is not on this laptop: the edge function checks come from each function PR''s CI instead (checked green below).' }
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
$null = Invoke-Native -Label 'gh auth status (gh is not signed in: run gh auth login)' -Exe 'gh' -ArgList @('auth', 'status') -Capture
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok 'tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, PRECHECKS.sql, ACL-REPLAY.sql, render-gate.mjs, the contract, gh login'

# ---- the PRs ---------------------------------------------------------------------------------------------------------------
if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
$StaffRepo = Pick-Clone $StaffRepoPath $StaffRepoName 'StaffRepoPath'
$StaffRemote = Get-RemoteName $StaffRepo $StaffRepoName
Info ('Staff app clone: ' + $StaffRepo + ' (remote ' + $StaffRemote + ')')

$DbP = @{}; $FnP = @{}
foreach ($d in $DbPrs) { $DbP[$d.N] = Get-Pr $SiteSlug $d.N }
foreach ($f in $FnPrs) { $FnP[$f.N] = Get-Pr $SiteSlug $f.N }
$p54 = Get-Pr $StaffSlug $Pr54   # gh follows the repo rename
foreach ($d in $DbPrs) { $pp = $DbP[$d.N]; if ($pp.state -eq 'CLOSED') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' is closed without merging.') }; if ($pp.state -eq 'OPEN' -and $pp.baseRefName -ne 'main') { Stop-Here ('#' + $d.N + ' targets ' + $pp.baseRefName + ', expected main.') } }
foreach ($f in $FnPrs) { $pp = $FnP[$f.N]; if ($pp.state -eq 'CLOSED') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' is closed without merging.') }; if ($pp.state -eq 'OPEN' -and $pp.baseRefName -ne $SolBranch) { Stop-Here ('#' + $f.N + ' targets ' + $pp.baseRefName + ', expected ' + $SolBranch + '.') } }
if ($p54.state -eq 'CLOSED') { Stop-Here 'Cascade-Staff #54 is closed without merging.' }
if ($p54.state -eq 'OPEN' -and $p54.baseRefName -ne 'main') { Stop-Here ('Cascade-Staff #54 targets ' + $p54.baseRefName + ', expected main.') }
$DbMerged = @($DbPrs | Where-Object { $DbP[$_.N].state -eq 'MERGED' }); $DbOpen = @($DbPrs | Where-Object { $DbP[$_.N].state -ne 'MERGED' })
$FnMerged = @($FnPrs | Where-Object { $FnP[$_.N].state -eq 'MERGED' }); $FnOpen = @($FnPrs | Where-Object { $FnP[$_.N].state -ne 'MERGED' })
$Done54 = ($p54.state -eq 'MERGED')
if ($FnMerged.Count -gt 0 -and $DbOpen.Count -gt 0) { Stop-Here ('A function PR is merged (#' + (($FnMerged | ForEach-Object { $_.N }) -join ', #') + ') while a database PR is not: the order was not followed. Check by hand.') }
if ($Done54 -and $FnOpen.Count -gt 0) { Stop-Here 'Cascade-Staff #54 is merged but a function PR is not: the order was not followed. Check by hand.' }
# A merged PR's branch may be deleted on GitHub, so it is fetched only while its PR is open (its merge commit is on its base).
$siteBranches = @('main', $SolBranch, $RelBranch) + @($DbOpen | ForEach-Object { $_.Branch }) + @($FnOpen | ForEach-Object { $_.Branch })
$siteRefs = $siteBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$MainNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/main'))
$SolNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
foreach ($d in $DbOpen) {
  $pp = $DbP[$d.N]
  $null = Assert-Head $SiteRepo ('#' + $d.N) $pp.headRefOid $d.Head @()
  if ((Assert-PrChecks $pp ('Stay_At_CascadeGSC #' + $d.N)) -eq 'none') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' shows no CI checks; Cascade CI (the database job) should have run on it.') }
  if ([string]$pp.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #' + $d.N + ' has merge conflicts with main.') }
  Ok ('#' + $d.N + ' open at the reviewed head ' + $d.Head.Substring(0, 8) + ', base main, CI green')
}
foreach ($d in $DbMerged) { Ok ('#' + $d.N + ' already merged') }
foreach ($f in $FnOpen) {
  $pp = $FnP[$f.N]
  $null = Assert-Head $SiteRepo ('#' + $f.N) $pp.headRefOid $f.Head @()
  if ((Assert-PrChecks $pp ('Stay_At_CascadeGSC #' + $f.N)) -eq 'none') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' shows no CI checks; deno-check and Cascade CI should have run on it.') }
  if ([string]$pp.mergeable -eq 'CONFLICTING') { Stop-Here ('Stay_At_CascadeGSC #' + $f.N + ' has merge conflicts with ' + $SolBranch + '.') }
  # R5 rule: the sol branch must not have changed _shared or this PR's functions since the PR branched.
  $mb = Git-Line $SiteRepo @('merge-base', $f.Head, $SolNow)
  $paths = @('supabase/functions/_shared') + @($f.Fns | ForEach-Object { 'supabase/functions/' + $_ })
  $null = Git -Repo $SiteRepo -GitArgs (@('diff', '--quiet', $mb, $SolNow, '--') + $paths) -Label ('_shared or a function of #' + $f.N + ' changed on ' + $SolBranch + ' since #' + $f.N + ' branched: update #' + $f.N + ' first')
  Ok ('#' + $f.N + ' open at the reviewed head ' + $f.Head.Substring(0, 8) + ', base ' + $SolBranch + ', CI green, ' + ($f.Fns -join ' + ') + ' unchanged on ' + $SolBranch + ' since it branched')
}
foreach ($f in $FnMerged) { Ok ('#' + $f.N + ' already merged') }

# ---- the Staff app ---------------------------------------------------------------------------------------------------------
$staffBranches = @('main'); if (-not $Done54) { $staffBranches += $Pr54Branch }
$staffRefs = $staffBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $StaffRemote + '/' + $_ }
$null = Git -Repo $StaffRepo -GitArgs (@('fetch', '--quiet', $StaffRemote) + $staffRefs)
$mainRef = $StaffRemote + '/main'
$WtDir = Join-Path $RunDir 'wt'; $WtApp = Join-Path $WtDir 'staff'
$AppLive = ''; $StaffMainBefore = ''; $ShellBefore = ''
$RenderGateNote = 'not run (#54 already merged)'
if (-not $Done54) {
  $null = Assert-Head $StaffRepo '#54' $p54.headRefOid $Pr54Head @()
  if ([string]$p54.mergeable -eq 'CONFLICTING') { Stop-Here 'Cascade-Staff #54 has merge conflicts with main.' }
  $ck54 = Assert-PrChecks $p54 'Cascade-Staff #54'
  Ok ('#54 open at the reviewed head ' + $Pr54Head.Substring(0, 8) + ', base main (GitHub checks: ' + $ck54 + '; the full test run below is the gate)')
  $StaffMainBefore = Git-Line $StaffRepo @('rev-parse', $mainRef)
  $mainPkg = ((Git -Repo $StaffRepo -GitArgs @('show', ($mainRef + ':package.json')) -Capture).Out -join "`n") | ConvertFrom-Json
  $AppLive = [string]$mainPkg.version
  $extra = Git-Line $StaffRepo @('rev-list', '--no-merges', '--count', ($Pr54Head + '..' + $StaffMainBefore))
  if ($extra -ne '0') { Stop-Here ('Cascade-Staff main (' + $AppLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ') has ' + $extra + ' commit(s) that #54 does not contain. #54 must merge main and this script be re-pinned.') }
  if ($StaffMainBefore -eq $StaffMainPinned) {
    if ($AppLive -ne $AppLiveOk -or -not (Test-RefHas $StaffRepo $mainRef 'sw.js' ("CACHE_NAME = '" + $ShellLive + "'"))) { Stop-Here ('Cascade-Staff main is at the pinned ' + $StaffMainPinned.Substring(0, 8) + ' but is not ' + $AppLiveOk + ' / ' + $ShellLive + '. Check main first.') }
    Ok ('Cascade-Staff main is ' + $AppLive + ' / ' + $ShellLive + ' at ' + $StaffMainBefore.Substring(0, 8) + ' (pinned; the rollback target)')
  } else {
    Warn ('Cascade-Staff main moved to ' + $StaffMainBefore.Substring(0, 8) + ' (' + $AppLive + ') since the pin ' + $StaffMainPinned.Substring(0, 8) + ', but #54 contains every commit of it; carrying on.')
  }
  foreach ($s in $StaffInside) {
    $r = Git -Repo $StaffRepo -GitArgs @('merge-base', '--is-ancestor', $s.Head, $Pr54Head) -OkCodes @(0, 1) -Label 'git merge-base'
    if ($r.Code -ne 0) { Stop-Here ('Cascade-Staff #54 does not contain #' + $s.N + ' (' + $s.Head.Substring(0, 8) + '). Nothing was changed.') }
  }
  Ok ('#54 contains Cascade-Staff #' + (($StaffInside | ForEach-Object { $_.N }) -join ', #') + ' (they show as merged once #54 merges; not merged separately)')
  foreach ($l in @((Git -Repo $StaffRepo -GitArgs @('show', ($mainRef + ':sw.js')) -Capture).Out)) { if (([string]$l) -match "CACHE_NAME = '([^']+)'") { $ShellBefore = $Matches[1]; break } }
  $null = Git -Repo $StaffRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $WtApp, $Pr54Head)
  $enc = New-Object System.Text.UTF8Encoding($false)
  $appJs = [IO.File]::ReadAllText((Join-Path $WtApp 'app.js'), $enc); $swJs = [IO.File]::ReadAllText((Join-Path $WtApp 'sw.js'), $enc)
  $pkg = [IO.File]::ReadAllText((Join-Path $WtApp 'package.json'), $enc) | ConvertFrom-Json
  if ($pkg.version -ne $AppTo -or -not $appJs.Contains("version: '" + $AppTo + "'") -or -not $appJs.Contains("PC_SHELL = '" + $ShellTo + "'") -or -not $swJs.Contains("CACHE_NAME = '" + $ShellTo + "'")) {
    Stop-Here ('#54 does not carry ' + $AppTo + ' / ' + $ShellTo + ' in package.json, app.js (version, PC_SHELL) and sw.js.')
  }
  foreach ($mk in $AppMarkers) { if (-not $appJs.Contains($mk)) { Stop-Here ('#54 app.js does not carry the round 6 screens (' + $mk + ').') } }
  Ok ('#54 carries Staff ' + $AppTo + ' / ' + $ShellTo + ' and the round 6 screens (Pay and expenses, report photos)')
} else { Ok 'Cascade-Staff #54 already merged' }

# ---- private worktrees of the booking site repo (LF checkout, so the bash runners and hashed SQL keep their bytes) ------------
# site-db:  main + the open DB PRs merged locally in order (the migrations, rollbacks, suites and runners the release uses).
# site-fn:  the sol branch + the open function PRs merged locally in order (what the sol branch becomes; the deploy source).
# site-sol-before: the sol head before the first function PR merge (the functions this release replaces, and the rollback target).
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtSol = Join-Path $WtDir 'site-sol'
$script:WtSol0 = Join-Path $WtDir 'site-sol-before'; $WtRel = Join-Path $WtDir 'site-release'
New-LocalMerge $SiteRepo $script:WtDb $MainNow $DbOpen 'database PRs'
Ok ('the ' + $DbOpen.Count + ' open database PR(s) merge cleanly, in order, onto main ' + $MainNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
New-LocalMerge $SiteRepo $script:WtFn $SolNow $FnOpen 'function PRs'
Ok ('the ' + $FnOpen.Count + ' open function PR(s) merge cleanly, in order, onto ' + $SolBranch + ' ' + $SolNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
$SolBase = $SolNow
if ($FnMerged.Count -gt 0) { $SolBase = Git-Line $SiteRepo @('rev-parse', ((Get-MergeOid $FnP[$FnMerged[0].N]) + '^1')) }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtSol0, $SolBase)
Ok ('worktrees in ' + $WtDir)

# ---- the release contract and the five migration files -------------------------------------------------------------------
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
Ok ('contract ' + $ContractId + ' valid: ' + $DbPrs.Count + ' migrations (sha256 checked against the files), ' + $ForwardCount + ' forward checks, ' + $DbPrs.Count + ' rollback files, ' + $RehearsalSuites.Count + ' pgTAP suites')

# ---- the database ---------------------------------------------------------------------------------------------------------
$db = Get-DbState
$MigN = $DbPrs.Count
Info ('database: r6 ledger rows ' + $db['LEDGER'] + ' of ' + $MigN + ' (' + $db['APPLIED'] + '), round 5 rows ' + $db['R5'] + ' of 7, staff_pay_history_v1 ' + $db['HIST'] + ', airbnb_block_gaps_v1 ' + $db['GAPS'] + ', left_out ' + $db['LEFTOUT'] + ', one-fee trigger ' + $db['ONEFEE'] + ', photo_manifest ' + $db['MANIFEST'] + ', r6 report body ' + $db['REPORT'])
$ledgerN = 0; [void][int]::TryParse([string]$db['LEDGER'], [ref]$ledgerN)
$Applied = $false
if ($ledgerN -eq $MigN) {
  foreach ($k in @('HIST', 'GAPS', 'LEFTOUT', 'ONEFEE', 'MANIFEST', 'REPORT')) { if ($db[$k] -ne 'true') { Stop-Here ('The ledger has all ' + $MigN + ' r6 rows but ' + $k + ' is not in place: rolled back by hand? Check by hand.') } }
  $Applied = $true
  Ok ('the ' + $MigN + ' migrations are already applied (step 1 skips the apply and re-runs the forward checks)')
} elseif ($ledgerN -eq 0) {
  if ($DbMerged.Count -gt 0) { Stop-Here ('A database PR is merged but no r6 migration is in the ledger: the order was not followed. Check by hand.') }
  if ($db['R5'] -ne '7') { Stop-Here ('Round 5 is not complete in the ledger (' + $db['R5'] + ' of 7 rows). Round 6 builds on it. Nothing was changed.') }
  Info 'PRECHECKS.sql (read-only):'
  Invoke-Prechecks 'step0'
} else {
  Info ('Only some of the ' + $MigN + ' migrations are in the ledger: an earlier apply stopped part way (each migration is its own transaction).')
  Info ('Applied: ' + $db['APPLIED'] + '. Read logs\apply.log of that run. To undo the applied part, run the rollback files of the applied ones, newest first:')
  for ($i = $DbPrs.Count - 1; $i -ge 0; $i--) { Info ('  ' + $DbPrs[$i].Rb + '   (' + $DbPrs[$i].RbNote + ')') }
  Stop-Here 'Partial apply found. Nothing was changed by this run. Decide by hand: roll the applied part back, or fix the failing migration (a new reviewed head) and re-pin.'
}
$NamesFile = Join-Path $RunDir 'registered-names.txt'
Info 'Staff accounts and their registered names (read-only; the render gate checks that none of them is typed into the app):'
Show-StaffNames

# ---- the Staff test run and the render gate --------------------------------------------------------------------------------
if (-not $Done54) {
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
    Info '  stops on: a registered person''s name on a demo screen, the word "laundry", a tab bar that is not 5 tabs (owner/admin/finance;'
    Info '  cleaner 4, supplies 2), Unit status above Coming up on Today, a cleaner or supplies #reports / #payrates not landing on Today'
    Write-Utf8 $NamesFile ((@($script:RegNames) -join "`n") + "`n")
    $rg = Invoke-Native -Label 'render gate (render-gate.mjs)' -Exe 'node' -ArgList @($RenderGateJs, '--root', $WtApp, '--out', $ShotDir, '--names', $NamesFile) -Capture -OkCodes @(0, 1, 2, 3) -LogFile (Join-Path $script:LogDir 'render-gate.log')
    Remove-Item -LiteralPath $NamesFile -Force -ErrorAction SilentlyContinue
    foreach ($l in @($rg.Out)) { Info (Plain ([string]$l)) }
    if ($rg.Code -eq 3) { Stop-Here ('The render gate saved every screen but a CHECK failed (listed above under "Checks failed"). #54 needs a fix and this script a re-pin. Screens in ' + $ShotDir + '. Nothing was changed.') }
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

# ---- the edge functions ---------------------------------------------------------------------------------------------------
# Each is checked live: version and verify_jwt, and drift: in sync with the local merge (site-fn; an earlier run deployed it), or with the
# sol head before this release (the version it replaces). A new function may be absent. Anything else stops: someone deployed it by hand.
$live0 = Get-LiveFunctions
$FnBefore = @{}; $FnJwt = @{}; $FnDone = @{}; $FnWasLive = @{}
foreach ($f in $Fns) {
  $n = $f.Name
  $FnDone[$n] = $false; $FnWasLive[$n] = $live0.ContainsKey($n)
  if (-not $live0.ContainsKey($n)) {
    if (-not $f.New) { Stop-Here ($n + ' is not live. This release only redeploys it; check by hand.') }
    $FnBefore[$n] = 'none'; $FnJwt[$n] = [bool]$f.Jwt
    Info ($n + ' is not live yet: DEPLOY creates it with verify_jwt ' + $(if ($f.Jwt) { 'on' } else { 'off' }))
    continue
  }
  $FnBefore[$n] = [string]$live0[$n].version
  $liveJwt = [bool]$live0[$n].verify_jwt
  if ($f.New) {
    if ($liveJwt -ne [bool]$f.Jwt) { Stop-Here ($n + ' is live with verify_jwt ' + $liveJwt + '; this release gives it ' + [bool]$f.Jwt + '. Check by hand. Nothing was changed.') }
    $FnJwt[$n] = [bool]$f.Jwt
  } else { $FnJwt[$n] = $liveJwt }
  $jwtTxt = 'verify_jwt off'; if ($FnJwt[$n]) { $jwtTxt = 'verify_jwt on' }
  if (Test-InSync $script:WtFn $n 'step0-merged') { $FnDone[$n] = $true; Ok ($n + ' is live (v' + $FnBefore[$n] + ', ' + $jwtTxt + '), already in sync with this release (an earlier run deployed it)') }
  elseif (-not $f.New -and (Test-InSync $script:WtSol0 $n 'step0-sol')) { Ok ($n + ' is live (v' + $FnBefore[$n] + ', ' + $jwtTxt + '), in sync with ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' (the version this release replaces and the rollback target)') }
  else { Stop-Here ($n + ' is live (v' + $FnBefore[$n] + ') but matches neither ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' nor this release. Someone deployed it by hand; check first. Nothing was changed.') }
}
$have = Get-SecretNames
$missing = @($FnSecretsNeeded | Where-Object { -not $have.ContainsKey($_) })
$cassyKeys = @($FnSecretsCassy | Where-Object { $have.ContainsKey($_) })
$missingPush = @($FnSecretsPush | Where-Object { -not $have.ContainsKey($_) })
$IcalExists = $have.ContainsKey($IcalSecret)
$have = $null
if ($missing.Count -gt 0) { Stop-Here ('Missing function secret (name): ' + ($missing -join ', ') + '. Nothing was changed.') }
if ($cassyKeys.Count -eq 0) { Stop-Here ('Neither ' + ($FnSecretsCassy -join ' nor ') + ' is set: Ask Cassy would have no model. Nothing was changed.') }
if ($missingPush.Count -gt 0) { Warn ('Missing push secret (name): ' + ($missingPush -join ', ') + '. Without them no phone gets the missed Airbnb block alert.') }
Ok ('function secrets set (names only, values not read): ' + (($FnSecretsNeeded + $cassyKeys) -join ', ') + $(if ($missingPush.Count -eq 0) { ', ' + ($FnSecretsPush -join ', ') } else { '' }))
$IcalLink = Join-Path $SecretRoot $IcalLinkName
if ($IcalExists) {
  if (Test-Path -LiteralPath $IcalLink -PathType Leaf) { Ok ($IcalSecret + ' is already set and the feed link is in ' + $IcalLink + ' (DEPLOY keeps both)') }
  else { Warn ($IcalSecret + ' is already set but this laptop has no feed link file (' + $IcalLink + '). DEPLOY keeps the secret; the owner decides whether to rotate it (README).') }
} else { Info ($IcalSecret + ' is not set yet: DEPLOY makes a new random value (never printed) before direct-ical deploys') }
Ok 'step 0 finished: nothing has been changed yet'

# ===========================================================================================================================
Say '1. Database: backup, restore proof, rehearsal on a copy, then APPLY (five migrations, forward checks, record, merge the DB PRs)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRb = @('Database:      first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''; then, newest first (only after the functions are back):')
for ($i = $DbPrs.Count - 1; $i -ge 0; $i--) { $dbRb += ('               & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + (To-BashPath (Join-Path $script:WtDb ($DbPrs[$i].Rb -replace '/', '\'))) + '"   (#' + $DbPrs[$i].N + ': ' + $DbPrs[$i].RbNote + ')') }
$setName = ''
$RehearsalText = ''
$stampedOut = Join-Path $RunDir ($ContractId + '.release.stamped.json')
if (-not $Applied) {
  Info 'PRECHECKS.sql again (read-only):'
  Invoke-Prechecks 'step1'
  $bk = New-BackupSet
  $setPath = $bk.Path
  $setName = $bk.Name
  Set-RehearsalPre
  $suiteArgs = @()
  foreach ($s in $RehearsalSuites) { $suiteArgs += (To-BashPath (Join-Path $script:WtDb ('supabase\tests\database\' + $s[0] + '.sql'))) }
  $rh = Bash -Label ('rehearsal of the ' + $MigN + ' migrations and ' + $RehearsalSuites.Count + ' pgTAP suites on the copy (migration-rehearsal-on-host.sh)') -BashArgs (@((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p6\migration-rehearsal-on-host.sh')), $setPath, (To-BashPath $contract)) + $suiteArgs) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'rehearsal.log')
  foreach ($l in @($rh.Out)) { Info ([string]$l) }
  if ($rh.Code -ne 0) { Stop-Here ('The rehearsal failed (exit ' + $rh.Code + '). Production was not touched. See logs\rehearsal.log.') }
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
  Info 'APPLY changes the production database: the five migrations, each in ONE transaction with its ledger row, in this order:'
  foreach ($d in $DbPrs) { Info ('  ' + $d.Mig + '   (#' + $d.N + ')') }
  Info 'They add staff_pay_history_v1 (Pay and expenses), the missed Airbnb block alert (two functions and the hourly job airbnb-block-alert at :20),'
  Info 'the audit fixes (who was left off a stay, the typed phone first, Edit booking keeps the edited guest, one get_missed_cleanings, payment'
  Info 'screenshots readable only by owner, admin, finance, inspector and the uploader), one cleaning fee per stay (a second check-out report'
  Info 'for the same check-out date is saved with no fee; reports already saved keep theirs) and the report photos by group. Staff 3.9.2 keeps'
  Info ('working. Then the ' + $ForwardCount + ' forward checks. Then the stamped contract is pushed to ' + $RelBranch + ' as the record, and the five PRs')
  Info ('are merged into main in the order above (each merge runs the booking site Pages workflow; no page of the site changes).')
  Confirm-Word 'APPLY' ('production: the Cascade database (five r6 migrations), then GitHub: the record on ' + $RelBranch + ' and #' + (($DbPrs | ForEach-Object { $_.N }) -join ', #') + ' merged into main')
  foreach ($l in $dbRb) { Add-Rollback $l }
  $ap = Bash -Label 'apply-release-on-host.sh (production apply)' -BashArgs @($applyScript, (To-BashPath $contract)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'apply.log')
  foreach ($l in @($ap.Out)) { Info ([string]$l) }
  $db2 = Get-DbState
  if ($db2['LEDGER'] -ne '0') { Add-Changed ('production database: r6 migrations applied, ledger rows ' + $db2['APPLIED']) }
  if ($ap.Code -ne 0) {
    if ($db2['LEDGER'] -eq [string]$MigN) { Stop-Here ('The five migrations are applied but a forward check failed (exit ' + $ap.Code + '). See logs\apply.log; roll back with the database lines below if needed.') }
    if ($db2['LEDGER'] -ne '0') { Stop-Here ('Only ' + $db2['LEDGER'] + ' of the five migrations applied (' + $db2['APPLIED'] + '); the next one failed and rolled back (exit ' + $ap.Code + '). See logs\apply.log. Roll back the applied ones (the database lines below, newest first) or fix and re-pin.') }
    Stop-Here ('The apply failed (exit ' + $ap.Code + ') and the ledger has no r6 row: the transaction rolled back, the database is unchanged. See logs\apply.log.')
  }
  if ($db2['LEDGER'] -ne [string]$MigN) { Stop-Here ('The apply reported success but the ledger has ' + $db2['LEDGER'] + ' of ' + $MigN + ' r6 rows. Check by hand.') }
  Ok ('applied, all ' + $ForwardCount + ' forward checks ok')
  # The evidence goes into the stamped contract (a file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments).
  $evidence = $RehearsalText + '; production forward ' + $ForwardCount + '/' + $ForwardCount + '.'
  $js = Join-Path $RunDir 'record-evidence.js'
  Write-Utf8 $js ('const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence=(c.compatibility.evidence?c.compatibility.evidence+" ":"")+"Production release "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": ' + $evidence + '";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));')
  $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
  Copy-Item -LiteralPath $contract -Destination $stampedOut -Force
  $Applied = $true
} else {
  foreach ($l in $dbRb) { Add-Rollback $l }
  $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
  Ok ('forward checks ok on production (' + $ForwardCount + ')')
}
$db3 = Get-DbState
foreach ($k in @('HIST', 'GAPS', 'LEFTOUT', 'ONEFEE', 'MANIFEST', 'REPORT')) { if ($db3[$k] -ne 'true') { Stop-Here ('After the apply ' + $k + ' is not in place. Check by hand.') } }
Ok 'staff_pay_history_v1, airbnb_block_gaps_v1, stay_staying.left_out, the one-fee trigger, photo_manifest and the r6 report body are live'

# The record (the stamped contract) on the release branch, before any merge. On a resume it is found there, or in an earlier run folder.
$null = Git -Repo $SiteRepo -GitArgs @('fetch', '--quiet', $SiteRemote, ('+refs/heads/' + $RelBranch + ':refs/remotes/' + $SiteRemote + '/' + $RelBranch))
$relTop = Git-Line $SiteRepo @('log', '-1', '--format=%s', ($SiteRemote + '/' + $RelBranch))
if ($relTop.StartsWith($RecSubj) -or @((Git -Repo $SiteRepo -GitArgs @('log', '-n', '30', '--format=%s', ($SiteRemote + '/' + $RelBranch)) -Capture).Out | Where-Object { ([string]$_).StartsWith($RecSubj) }).Count -gt 0) {
  Ok ('the record is already on ' + $RelBranch)
} else {
  if (-not (Test-Path -LiteralPath $stampedOut -PathType Leaf)) {
    $earlier = Get-ChildItem -LiteralPath $WorkRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName ($ContractId + '.release.stamped.json') } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if ($earlier) { Copy-Item -LiteralPath $earlier -Destination $stampedOut -Force; Info ('using the stamped contract of an earlier run: ' + $earlier) }
  }
  if (-not (Test-Path -LiteralPath $stampedOut -PathType Leaf)) {
    Warn ('The migrations were applied by an earlier run but its stamped contract was not found under ' + $WorkRoot + '. No record is pushed; the merges go on.')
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
    $null = Git -Repo $WtRel -GitArgs @('push', '--quiet', $SiteRemote, ('HEAD:refs/heads/' + $RelBranch))
    Add-Changed ('record commit ' + $recHead.Substring(0, 8) + ' (stamped contract, restore point ' + $setName + ') pushed to ' + $RelBranch)
  }
}

# The database PRs into main, in order, each pinned to its reviewed head.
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
$revDb = @(); for ($i = $DbPrs.Count - 1; $i -ge 0; $i--) { $revDb += ('git revert -m 1 ' + $DbMergeOid[$DbPrs[$i].N]) }
Add-Rollback ('Main:          revert the database PR merges on main, newest first, only after the database rollback: ' + ($revDb -join '; '))

# ===========================================================================================================================
Say '2. DEPLOY the seven edge functions (from the local merge of the function PRs), then merge the function PRs into the sol branch'
# ===========================================================================================================================
# Rollback of each function: an existing one is redeployed from the sol head before this release (worktree site-sol-before) with the
# verify_jwt it had live; a new one is deleted.
$fnRbs = @()
foreach ($f in $Fns) {
  $n = $f.Name
  if ($f.New) { $fnRbs += ('Function:      npx.cmd --yes ' + $SupabaseCli + ' functions delete ' + $n + ' --project-ref ' + $ProjectRef + '   (new in this release)'); continue }
  $jf = ''; if (-not $FnJwt[$n]) { $jf = ' --no-verify-jwt' }
  $fnRbs += ('Function:      cd "' + $script:WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $n + ' --project-ref ' + $ProjectRef + $jf + ' --use-api   (' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ', was v' + $FnBefore[$n] + ')')
}
$FnPending = @($Fns | Where-Object { -not $FnDone[$_.Name] } | ForEach-Object { $_.Name })
if ($FnOpen.Count -gt 0 -or $FnPending.Count -gt 0 -or -not $IcalExists) {
  if ($FnPending.Count -gt 0) {
    if ($HaveDeno) {
      Push-Location $script:WtFn
      try { $null = Invoke-Native -Label ('deno check of ' + ($FnPending -join ', ') + ' (check-predeploy.mjs)') -Exe 'node' -ArgList (@('scripts/check-predeploy.mjs') + $FnPending) -Capture -LogFile (Join-Path $script:LogDir 'predeploy.log') }
      finally { Pop-Location }
      Ok ('deno check passes for ' + ($FnPending -join ', ') + ' in the local merge')
    } else { Ok 'deno check passed in each function PR''s CI at its pinned head (checked green in step 0)' }
  }
  Info ('Deploys to ' + $ProjectRef + ' from the local merge of the function PRs, in this order:')
  foreach ($n in $FnPending) { $jt = 'off'; if ($FnJwt[$n]) { $jt = 'on' }; $was = 'live v' + $FnBefore[$n]; if ($FnBefore[$n] -eq 'none') { $was = 'NEW' }; Info ('  ' + $n + '  (' + $was + ', verify_jwt ' + $jt + ')') }
  if (-not $IcalExists) { Info ('First: the secret ' + $IcalSecret + ' gets a new random value (32 bytes as hex, never printed); the feed link is written to ' + $IcalLink + ' (owner-only).') }
  Info 'New: owners can be given a name (staff-users); finance can attach a payment screenshot (upload-photo); the Finance message and /payclean follow'
  Info 'one fee per stay and submit-cleaning saves the report''s photo list (submit-cleaning, telegram-expense); Ask Cassy for owner and admin, read only'
  Info '(admin-ask-cassy); the phone alert for a direct stay not blocked on Airbnb (notify-airbnb-block); the calendar link Airbnb imports (direct-ical).'
  Info ('Each is drift-checked, then #' + (($FnOpen | ForEach-Object { $_.N }) -join ', #') + ' are merged into ' + $SolBranch + ' in that order (no workflow there deploys).')
  Confirm-Word 'DEPLOY' ('production: the edge functions ' + ($FnPending -join ', ') + $(if (-not $IcalExists) { ' and the secret ' + $IcalSecret } else { '' }) + ', then GitHub: the function PRs merged into ' + $SolBranch)
  foreach ($l in $fnRbs) { Add-Rollback $l }
  if (-not $IcalExists) {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($bytes); $rng.Dispose()
    $tok = -join ($bytes | ForEach-Object { $_.ToString('x2') }); $bytes = $null
    $envFile = Join-Path $SecretRoot 'direct-ical-secret.env.tmp'
    # The link first, so the value is never lost: a failed set leaves a link that is not live yet, and the next run makes a new one.
    Write-Utf8 $IcalLink ('https://' + $ProjectRef + '.supabase.co/functions/v1/direct-ical?t=' + $tok + "`n")
    Write-Utf8 $envFile ($IcalSecret + '=' + $tok + "`n")
    $tok = $null
    try {
      $null = & npx.cmd --yes $SupabaseCli secrets set --env-file $envFile --project-ref $ProjectRef
      $code = $LASTEXITCODE; $global:LASTEXITCODE = 0
    } finally { Remove-Item -LiteralPath $envFile -Force -ErrorAction SilentlyContinue }
    if ($code -ne 0) { Stop-Here ('supabase secrets set ' + $IcalSecret + ' failed (exit code ' + $code + '; its output is not shown, it may hold the value). Nothing else was deployed.') }
    $chk = Get-SecretNames
    if (-not $chk.ContainsKey($IcalSecret)) { Stop-Here ($IcalSecret + ' does not show in the secret names after the set. Nothing else was deployed.') }
    $chk = $null
    Add-Changed ('secret ' + $IcalSecret + ' set (value only in ' + $IcalLink + ' and in Supabase)')
    Add-Rollback ('Secret:        npx.cmd --yes ' + $SupabaseCli + ' secrets unset ' + $IcalSecret + ' --project-ref ' + $ProjectRef + '   (after direct-ical is deleted; then delete ' + $IcalLink + ')')
    $IcalExists = $true
  }
  foreach ($n in $FnPending) {
    $dArgs = @('--yes', $SupabaseCli, 'functions', 'deploy', $n, '--project-ref', $ProjectRef)
    if (-not $FnJwt[$n]) { $dArgs += '--no-verify-jwt' }
    $dArgs += '--use-api'
    Push-Location $script:WtFn
    try {
      $null = Invoke-Native -Label ('supabase functions deploy ' + $n) -Exe 'npx.cmd' -ArgList $dArgs
    } finally { Pop-Location }
    $was = 'was v' + $FnBefore[$n] + ' from sol ' + $SolBase.Substring(0, 8); if ($FnBefore[$n] -eq 'none') { $was = 'new' }
    Add-Changed ($n + ' deployed from the local merge of the function PRs (' + $was + ')')
    if (-not (Test-InSync $script:WtFn $n 'post')) { Stop-Here ($n + ' is not in sync with the local merge after its deploy (see logs\drift-post-' + $n + '.log).') }
    Ok ($n + ' live matches the reviewed code byte for byte')
  }
  foreach ($f in $FnPrs) {
    $pp = Get-Pr $SiteSlug $f.N
    if ($pp.state -eq 'MERGED') { Ok ('#' + $f.N + ' already merged'); continue }
    if ($pp.headRefOid -ne $f.Head) { Stop-Here ('#' + $f.N + ' head moved to ' + $pp.headRefOid + ' (reviewed: ' + $f.Head + '). It was not merged; its functions are already live from the reviewed head.') }
    if ($pp.baseRefName -ne $SolBranch) { Stop-Here ('#' + $f.N + ' now targets ' + $pp.baseRefName + ', expected ' + $SolBranch + '. Nothing more was merged.') }
    $pp = Merge-Pr $SiteSlug $f.N $f.Head
    Add-Changed ('#' + $f.N + ' merged into ' + $SolBranch + ' (merge commit ' + (Get-MergeOid $pp).Substring(0, 8) + '); only the functions type-check workflow runs, nothing deploys')
  }
} else {
  foreach ($l in $fnRbs) { Add-Rollback $l }
  Ok 'every function is live from this release and every function PR is merged'
}
$FnMergeOid = @{}; foreach ($f in $FnPrs) { $FnMergeOid[$f.N] = Get-MergeOid (Get-Pr $SiteSlug $f.N) }
$revFn = @(); for ($i = $FnPrs.Count - 1; $i -ge 0; $i--) { $revFn += ('git revert -m 1 ' + $FnMergeOid[$FnPrs[$i].N]) }
Add-Rollback ('Sol branch:    revert the function PR merges on ' + $SolBranch + ', newest first, after the functions are redeployed or deleted: ' + ($revFn -join '; '))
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
  Ok ($n + ' live v' + $FnAfter[$n] + ' (was ' + $(if ($FnBefore[$n] -eq 'none') { 'not live' } else { 'v' + $FnBefore[$n] }) + '), status ' + [string]$live1[$n].status + ', verify_jwt ' + [string]$FnJwt[$n] + ', matches the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))
}

# ===========================================================================================================================
Say '3. GOLIVE: Cascade-Staff #54 into main (Staff 3.9.3 on GitHub Pages)'
# ===========================================================================================================================
if ($Done54) {
  Ok 'Cascade-Staff #54 already merged'
} else {
  Info ('Marks #54 ready and merges it (head ' + $Pr54Head.Substring(0, 8) + ') into main. GitHub Pages then serves Staff ' + $AppTo + ' / ' + $ShellTo + ' (live now: ' + $AppLive + ' / ' + $ShellBefore + ').')
  Info 'Owner and admin: a name line on Today until named, Needs you folded unless a pay request or a red item waits, Pay and expenses from the'
  Info 'Today Pay staff tile and More, reports with every photo by group and zoom, the supplies rate in Pay rates, Ask Cassy (More), the set A'
  Info 'screen fixes and the audit fixes. Cascade-Staff #48, #52 and #53 are inside #54 and show as merged with it.'
  Info ('Render gate: ' + $RenderGateNote)
  Confirm-Word 'GOLIVE' 'the live Staff app on GitHub Pages (Cascade-Staff main)'
  $p54 = Get-Pr $StaffSlug $Pr54
  if ($p54.headRefOid -ne $Pr54Head) { Stop-Here ('#54 head moved to ' + $p54.headRefOid + ' (reviewed: ' + $Pr54Head + '). Nothing was merged.') }
  if ($p54.baseRefName -ne 'main') { Stop-Here ('#54 now targets ' + $p54.baseRefName + ', expected main. Nothing was merged.') }
  $p54 = Merge-Pr $StaffSlug $Pr54 $Pr54Head
  Add-Changed ('Cascade-Staff #54 merged into main (merge commit ' + (Get-MergeOid $p54).Substring(0, 8) + '): Staff ' + $AppTo + ' goes live')
  $Done54 = $true
}
$Merge54 = Get-MergeOid $p54
$AppBack = $AppLive; if ($AppBack -eq '') { $AppBack = $AppLiveOk }
$rb1 = 'git -C "' + $StaffRepo + '" worktree add --detach "' + (Join-Path $WtDir 'app-rollback') + '" ' + $Merge54
$rb2 = 'cd "' + (Join-Path $WtDir 'app-rollback') + '"; git revert -m 1 --no-edit ' + $Merge54 + '   (Staff ' + $AppBack + ' again)'
$rb3 = 'then set CACHE_NAME in sw.js and PC_SHELL in app.js to ' + $ShellRollback + ' (and the test pins that name the shell), npm test, commit, git push ' + $StaffRemote + ' HEAD:refs/heads/main'
Add-Rollback ('Staff app:     ' + $rb1); Add-Rollback ('               ' + $rb2); Add-Rollback ('               ' + $rb3)
$served = @(("app.js|version: '" + $AppTo + "'"), ("sw.js|CACHE_NAME = '" + $ShellTo + "'")) + @($AppMarkers | ForEach-Object { 'app.js|' + $_ })
$staffServed = Wait-Served $LiveAppUrl $served ('Staff ' + $AppTo)
if ($staffServed) { Ok ('live: ' + $LiveAppUrl + ' serves Staff ' + $AppTo + ' with ' + $ShellTo) } else { Warn ('GitHub Pages did not serve ' + $AppTo + ' within 15 minutes. Check the Pages build for Cascade-Staff, then open ' + $LiveAppUrl + 'app.js.') }
$null = Git -Repo $StaffRepo -GitArgs @('fetch', '--quiet', $StaffRemote, ('+refs/heads/main:refs/remotes/' + $StaffRemote + '/main'))
foreach ($s in $StaffInside) {
  $ps = Get-Pr $StaffSlug $s.N
  $inMain = (Git -Repo $StaffRepo -GitArgs @('merge-base', '--is-ancestor', $s.Head, $mainRef) -OkCodes @(0, 1) -Label 'git merge-base').Code -eq 0
  if ($ps.state -eq 'MERGED') { Ok ('Cascade-Staff #' + $s.N + ' shows as merged (inside #54)') }
  elseif ($inMain) { Warn ('Cascade-Staff #' + $s.N + ' is ' + $ps.state + ' on GitHub but every commit of it is in main (inside #54). Close it with a note that #54 shipped it.') }
  else { Warn ('Cascade-Staff #' + $s.N + ': its head ' + $s.Head.Substring(0, 8) + ' is not in main. Check by hand.') }
}

# ===========================================================================================================================
Say 'Read-only checks after GOLIVE'
# ===========================================================================================================================
$post = @'
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'GAPS=' || jsonb_array_length(public.airbnb_block_gaps_v1())::text;
select 'CRON=' || case when to_regclass('cron.job') is null then 'no pg_cron' else coalesce((xpath('/row/s/text()', query_to_xml('select string_agg(schedule, '','') as s from cron.job where jobname = ''airbnb-block-alert''', false, true, '')))[1]::text, 'missing') end;
select 'MISSED=' || (select count(*) from pg_proc where proname = 'get_missed_cleanings' and pronamespace = 'public'::regnamespace)::text;
select 'RULE=' || coalesce((select (position('read_finance' in pg_get_expr(polqual, polrelid)) > 0 and position('inspect_cleaning' in pg_get_expr(polqual, polrelid)) > 0)::text from pg_policy where polname = 'cleaning_photos_ops_read' limit 1), 'missing');
rollback;
'@
$pr = Invoke-ProdSql 'post-golive' $post
$pv = @{}; foreach ($l in @($pr.Out)) { if (([string]$l) -match '^(GAPS|CRON|MISSED|RULE)=(.*)$') { $pv[$Matches[1]] = $Matches[2] } }
$PostLines = @()
foreach ($k in @('GAPS', 'CRON', 'MISSED', 'RULE')) { if (-not $pv.ContainsKey($k)) { $pv[$k] = '(not read)' } }
$PostLines += ('airbnb_block_gaps_v1() runs: ' + $pv['GAPS'] + ' direct stay(s) not blocked on Airbnb right now (0 is normal; each pushes once to owner and admin phones)')
$PostLines += ('cron job airbnb-block-alert schedule: ' + $pv['CRON'] + ' (expected 20 * * * *)')
$PostLines += ('get_missed_cleanings versions: ' + $pv['MISSED'] + ' (expected 1)')
$PostLines += ('cleaning-photos read rule has read_finance and inspect_cleaning: ' + $pv['RULE'] + ' (expected true)')
if ($pv['CRON'] -ne '20 * * * *') { Warn ('the airbnb-block-alert job schedule reads "' + $pv['CRON'] + '", expected "20 * * * *". Check by hand.') }
if ($pv['MISSED'] -ne '1' -or $pv['RULE'] -ne 'true') { Warn 'get_missed_cleanings or the cleaning-photos rule is not as the audit release sets it. Check by hand.' }
# The feed, fetched once (the link is never printed): a calendar file, only "Not available" events, no names.
$FeedNote = 'not checked'
if (Test-Path -LiteralPath $IcalLink -PathType Leaf) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $u = ([IO.File]::ReadAllText($IcalLink)).Trim()
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Uri $u -TimeoutSec 60
    $body = $resp.Content; if ($body -is [byte[]]) { $body = [Text.Encoding]::UTF8.GetString($body) }
    $body = [string]$body
    $ev = ([regex]::Matches($body, 'BEGIN:VEVENT')).Count
    $other = @(($body -split "`r?`n") | Where-Object { $_ -match '^SUMMARY:' -and $_ -ne 'SUMMARY:Not available' }).Count
    if ($body.StartsWith('BEGIN:VCALENDAR') -and $other -eq 0) { $FeedNote = 'ok: a calendar file with ' + $ev + ' "Not available" event(s), no other text'; Ok ('the feed answers: ' + $FeedNote) }
    else { $FeedNote = 'NOT a clean calendar file (check by hand)'; Warn ('the feed answered but is ' + $FeedNote) }
  } catch {
    $sc = ''; try { $sc = [string][int]$_.Exception.Response.StatusCode } catch { }
    $FeedNote = 'did not answer (HTTP ' + $sc + '; 404 means the link and the secret differ)'; Warn ('the feed ' + $FeedNote)
  }
  $u = $null
} else { $FeedNote = 'no link file on this laptop (' + $IcalLink + '): not checked'; Warn ('the feed ' + $FeedNote) }

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Round 6 go-live 1 (Staff 3.9.3, r6_server_20270129, seven edge functions) - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $MigN + ' migrations applied (ledger ' + $db3['APPLIED'] + '), ' + $ForwardCount + ' forward checks ok' + $(if ($setName -ne '') { ', restore point ' + $setName } else { '' }))
[void]$sum.Add('Database merges: ' + (($DbPrs | ForEach-Object { '#' + $_.N + ' ' + $DbMergeOid[$_.N] }) -join ', '))
foreach ($f in $Fns) { $n = $f.Name; [void]$sum.Add('Edge function ' + $n + ': ' + $(if ($FnBefore[$n] -eq 'none') { 'new' } else { 'v' + $FnBefore[$n] }) + ' to v' + $FnAfter[$n] + ', verify_jwt ' + [string]$FnJwt[$n] + ', in sync with sol ' + $SolAfter.Substring(0, 8) + ' (before ' + $SolBase.Substring(0, 8) + ')') }
[void]$sum.Add('Function merges: ' + (($FnPrs | ForEach-Object { '#' + $_.N + ' ' + $FnMergeOid[$_.N] }) -join ', '))
[void]$sum.Add('Staff app: ' + $AppTo + ' / ' + $ShellTo + ' served: ' + [string]$staffServed + '; Cascade-Staff #54 ' + $Merge54)
[void]$sum.Add('Render gate: ' + $RenderGateNote)
[void]$sum.Add('')
[void]$sum.Add('Read-only checks after GOLIVE:')
foreach ($l in $PostLines) { [void]$sum.Add('  ' + $l) }
[void]$sum.Add('  feed link (direct-ical): ' + $FeedNote)
[void]$sum.Add('  Ask Cassy: one question as admin ("What''s low on stock?") answers; a cleaner account gets "Not available for your role" (phone check 10).')
[void]$sum.Add('')
[void]$sum.Add('Phone checks now (Lloyd; reload once, close and reopen the app if the old version stays):')
[void]$sum.Add('  1. Every role: the footer reads v' + $AppTo + '.')
[void]$sum.Add('  2. Admin Today: no "Add a name" row once every account is named; Needs you is closed unless a pay request or a red item waits.')
[void]$sum.Add('  3. Pay and expenses opens from Today''s Pay staff tile and from More; a paid request of an earlier month shows under Paid.')
[void]$sum.Add('  4. A cleaning report shows all its photos by group; a tap opens the viewer with zoom, Previous and Next.')
[void]$sum.Add('  5. Pay rates: a supplies rate can be set (For: Supplies).')
[void]$sum.Add('  6. Admin: Add payment, close it, open it again: the form is there both times.')
[void]$sum.Add('  7. Admin: take a person off a stay, leave the screen and come back: the person is still off.')
[void]$sum.Add('  8. Admin, on a turnover day after check-out time: Unit status shows Cleaning, then Ready can be set.')
[void]$sum.Add('  9. Cleaner: Today shows the time the guest left once the admin has tapped Check-out; Guests on the current or next stay opens Who is staying.')
[void]$sum.Add(' 10. Ask Cassy (More > Guests and bookings): one question as admin answers; a cleaner account does not have it.')
[void]$sum.Add(' 11. Supplies: leave one extra unticked and mark ready: the cleaner reads "Short:" with its name.')
[void]$sum.Add(' 12. Cleaner: an old report and the pay page: their own photos still open.')
[void]$sum.Add(' 13. Cleaner: ask to be paid for one clean and one expense together: admin sees one request with both lines.')
[void]$sum.Add(' 14. Everyone: phone alerts, camera and meter photos, receipt scan, door page, and the app with no signal.')
[void]$sum.Add('')
[void]$sum.Add('The owner''s own step (Airbnb calendar import, once):')
[void]$sum.Add('  Airbnb > Calendar > Cascade Hideaway > Availability > Connect calendars > Connect to another website; paste the feed link,')
[void]$sum.Add('  name it "Cascade direct stays", Add calendar. Airbnb refreshes every 3 hours. The link is in ' + $IcalLink + ' (owner-only; never paste it in a chat).')
[void]$sum.Add('')
[void]$sum.Add('Rollback (each part on its own; to undo everything go in this order: Staff app, then functions and the secret, then sol, then database, then main):')
foreach ($l in $script:Rollback) { [void]$sum.Add('  ' + $l) }
[void]$sum.Add('  Airbnb:        if the feed was added in Airbnb, remove "Cascade direct stays" there before the secret is unset.')
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if (Test-Path -LiteralPath $IcalLink -PathType Leaf) {
  Write-Host ('The feed link for the Airbnb import opens in Notepad now (file ' + $IcalLink + '); it is not shown here.') -ForegroundColor Green
  try { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $IcalLink + '"') | Out-Null } catch { }
}
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
