# Release-R7.ps1
# Production release of the second app audit's first fixes (Dec 23 2026): the database, the edge functions, the booking site and the guest guide.
# Three database migrations (release contract r7_direct_booking_20270131, next to this script), the edge functions that changed, then the two sites.
# The Staff app is NOT part of it: Staff 3.10.0 (release/r6b-3.10.0) comes after, with its own script.
# Windows PowerShell 5.1.
#
# Run (by the laptop Claude Code session, from its own checkout of the GitHub branch release/r7-direct-booking):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<checkout>\release\r7-direct-booking\Release-R7.ps1"
#   where <checkout> is the full path of that checkout on the laptop (the session puts its own clone path there).
#   PRECHECKS.sql, ACL-REPLAY.sql and the two .release.json files are in the same folder as this script.
# Optional: -SiteRepoPath "C:\path\to\Stay_At_CascadeGSC"
#           -CheckOnly       step 0 only: every read-only check, then stop. Nothing is changed and no word is asked.
#           -KeepOldLimits   leave out the two limits (#146 and #147): a guest may then ask for 12 noon at the earliest, and Cassy keeps "3 adults, or
#                            2 adults with 2 children". Only on the owner's word. Give it on every run of the same release.
#
# What ships (heads pinned below; step 0 stops if a head moved):
#   Database, Stay_At_CascadeGSC -> main: #141 notes stay notes, #142 people and deposit of a direct booking, #146 the two limits in the settings
#   Functions, Stay_At_CascadeGSC -> codex/cascade-waves-0-1-sol: #143 direct booking functions, #145 Cassy and guest messages, #147 Cassy says 3 guests
#   Booking site, Stay_At_CascadeGSC #144 -> main (GitHub Pages)
#   Guest guide, Welcome-To-Cascades- #8 -> main (GitHub Pages)
#
# Steps (stops at the first failure):
#   0. Read-only: tools, the GitHub account pin, every PR head, base, merge state and CI, the PRs merged LOCALLY in private worktrees, the release
#      contract and the migration hashes, the database state, PRECHECKS.sql (the audit's five live checks first, then the md5 guards), every function
#      this release touches (live or not, drift), the live sites. Then the steps still to do and their confirm words (CONFIRM-ORDER line).
#   1. Backup, restore proof and rehearsal on a copy (the migrations, their forward checks, the pgTAP suites), then the          [types APPLY]
#      migrations applied to production, each in one transaction with its ledger row, the forward checks, the stamped contract
#      pushed to release/r7-direct-booking as the record, then the database PRs merged into main.
#   2. The changed functions deployed from the local merge of the function PRs, each drift-checked and with the verify_jwt      [types DEPLOY]
#      it has live, then the function PRs merged into the sol branch and every function checked again.
#   3. The booking site (#144) and then the guest guide (#8) merged into main; wait for GitHub Pages to serve both.             [types GOLIVE]
# Ends with the read-only checks after go-live, the phone checks and the exact rollback (also saved in the run folder as SUMMARY-and-ROLLBACK.txt).
#
# Every step that changes production or GitHub says what it will do and waits for a typed word. Re-running after a stop is safe: applied
# migrations (ledger rows), the pushed record, functions already in sync and merged PRs are detected; a FINISHED step is skipped and its word
# is not asked again; the words of the steps still to do are asked in the fixed order APPLY, DEPLOY, GOLIVE.
# GitHub: the whole run acts as cascadereservations-del (its token from gh's store is set as GH_TOKEN for this process, never printed); the account is
# checked before every push and every merge, and the run stops if GitHub answers as anyone else.
# No secret is ever printed: the database URL and backup passphrase stay in their owner-only files and only the repo's own bash runners read them;
# the Supabase CLI uses its stored login. This release needs no new secret.

param(
  [string]$SiteRepoPath = '',
  [switch]$CheckOnly,
  [switch]$KeepOldLimits,
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  [string]$BackupRoot = 'C:\Cascade-Backups',
  # Holds supabase-production-db-url.txt and supabase-backup-passphrase.txt (only checked to exist; never read here).
  [string]$SecretRoot = (Join-Path $env:USERPROFILE 'Cascade-Secrets'),
  [string]$PrecheckFile = '',
  [string]$WorkRoot = '',
  [string]$LiveSiteUrl = 'https://cascadereservations-del.github.io/Stay_At_CascadeGSC/',
  [string]$LiveGuideUrl = 'https://cascadereservations-del.github.io/Welcome-To-Cascades-/',
  # Pinned: Supabase CLI 3.7.0 (Dec 17) asks a deploy confirmation; 3.6.0 with SUPABASE_YES=true deploys unattended.
  [string]$SupabaseCli = 'supabase@3.6.0'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$env:SUPABASE_YES = 'true'

# ---- pinned release facts (2026-12-23) ------------------------------------------------------------------------------------
$GhAccount = 'cascadereservations-del'
$SiteSlug  = 'cascadereservations-del/Stay_At_CascadeGSC'
$GuideSlug = 'cascadereservations-del/Welcome-To-Cascades-'
$SolBranch = 'codex/cascade-waves-0-1-sol'
$RelBranch = 'release/r7-direct-booking'
$RelDir    = 'release/r7-direct-booking'
# The database PRs, in the apply and merge order.
$DbPrs = @(
  @{ N = 141; Branch = 'claude/notes-not-items'; Head = '5370e469746baa05832e8d9e867a0831a9a57840'; Mig = '20270131000100_notes_are_not_items.sql'; Sha = '69ef93bcbe4ac0c7988b566a6e8c91139a139818f630c8e4cee67654c2239e13'; Rb = 'supabase/rollbacks/20270131_notes_are_not_items.sql'; RbNote = 'own begin/commit; the prep list reads the whole notes field again' },
  @{ N = 142; Branch = 'claude/direct-booking-db'; Head = '44acc0af616b308ab4a7e12971d9a5aa8b29104b'; Mig = '20270131000200_direct_booking_people_deposit.sql'; Sha = '274ba4f1dec5e8851f64b1f6f17e0a3889628c98836be5f4686ccb8f781d50f7'; Rb = 'supabase/rollbacks/20270131_direct_booking_people_deposit.sql'; RbNote = 'own begin/commit; puts the six earlier bodies back and drops the three new functions; names and payments already saved stay' },
  @{ N = 146; Branch = 'claude/guest-limits-setting'; Head = '7da5840e0538d95ae58f206dfceef804b8cac978'; Mig = '20270131000300_guest_limits_in_settings.sql'; Sha = '134adfedbd6ed00812e8aa993a87d40a0efbbe353b89d48e8e90e1f01b0e1cd2'; Rb = 'supabase/rollbacks/20270131_guest_limits_in_settings.sql'; RbNote = 'own begin/commit; takes the two settings out again, so 12 noon and 4 guests count' })
# pgTAP on the rehearsal copy (file, plan). Suites that book fixed near dates are left to CI: on a copy of production they can meet a real stay.
$RehearsalSuites = @(@('notes_are_not_items', 17), @('s137_ready_checklist', 121), @('direct_booking_people_deposit', 27), @('guest_limits_in_settings', 6),
  @('stay_times_fees', 87), @('booking_folio', 167), @('booking_payments', 95), @('s135_pay_extras_fix', 21))
$ContractId   = 'r7_direct_booking_20270131'
$ForwardCount = 15
# The function PRs, in the merge order. Fns: the functions whose own files each one changes (the shared files reach the others listed in $Fns).
$FnPrs = @(
  @{ N = 143; Branch = 'claude/direct-booking-fn'; Head = 'a3ac94bfe10ac7721e1494e86d510cf74a248286'; Fns = @('submit-booking', 'upload-booking-receipt', 'guest-intake', 'guest-access', 'telegram-expense', 'daily-digest') },
  @{ N = 145; Branch = 'claude/cassy-facts-dec23'; Head = '389b6ff9a6546370b51652d390549f6da505d309'; Fns = @('guest-messages', 'messenger-concierge', 'telegram-cassy') },
  @{ N = 147; Branch = 'claude/guest-limit-three'; Head = 'dd719ebab0565b7e76e824919709531a82e85f77'; Fns = @('messenger-concierge') })
if ($KeepOldLimits) {
  $DbPrs = @($DbPrs | Where-Object { $_.N -ne 146 }); $FnPrs = @($FnPrs | Where-Object { $_.N -ne 147 })
  $RehearsalSuites = @($RehearsalSuites | Where-Object { $_[0] -ne 'guest_limits_in_settings' })
  $ContractId = 'r7_direct_booking_20270131_old_limits'; $ForwardCount = 13
}
$ContractName = $ContractId + '.release.json'
$ContractRel  = 'supabase/releases/' + $ContractName
# Every function whose code, its own or a shared file it uses, changes in this release. Guests first. Opt = skipped when it is not live.
$Fns = @(
  @{ Name = 'submit-booking' }, @{ Name = 'upload-booking-receipt' }, @{ Name = 'guest-access' }, @{ Name = 'guest-intake' }, @{ Name = 'staff-guest-details' },
  @{ Name = 'telegram-expense' }, @{ Name = 'daily-digest' }, @{ Name = 'guest-messages' }, @{ Name = 'messenger-concierge' }, @{ Name = 'messenger-concierge-canary'; Opt = $true },
  @{ Name = 'telegram-cassy' }, @{ Name = 'guest-reply-draft' }, @{ Name = 'staff-reply-context' }, @{ Name = 'airbnb-email-sync' }, @{ Name = 'release-expired-holds' })
# The two sites (merged at GOLIVE), with a text each must serve afterwards.
$SitePr  = @{ N = 144; Branch = 'claude/site-direct-fixes'; Head = '46e3ce06490cf5ea5ddd7aabe9b802332a4d2d7b' }
$GuidePr = @{ N = 8; Head = '1938d93156c16fc98d6624e5ba8576236763e70b'; Back = '4128d9b' }
$SiteMarks  = @('assets/js/site.js|PAID_TAKEN')
$GuideMarks = @('index.html|before 2:00 PM and late', 'index.html|messenger.com/t/699640026568720', 'sw.js|cascade-shell-v21')
$Versions   = @($DbPrs | ForEach-Object { $_.Mig.Substring(0, 14) })
$R6Versions = @('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300')
$PreSqlRel = 'supabase/releases/support/s136_pre_grants.sql'
$AclRoles = 'public|anon|authenticated|service_role'
$AclShapes = @(
  ('^do \$acl\$ declare r text; begin foreach r in array array\[''anon'', ''authenticated'', ''service_role''\] loop if not exists \(select 1 from pg_roles where rolname = r\) then execute format\(''create role %I nologin noinherit'', r\); end if; end loop; end \$acl\$;$'),
  ('^revoke all on (schema public|all (routines|tables|sequences) in schema public) from public, anon, authenticated, service_role;$'),
  ('^grant [^;]+ to (' + $AclRoles + ')( with grant option)?;$'),
  ('^do \$g\$ begin grant [^;]+ to (' + $AclRoles + ')( with grant option)?; exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name then raise warning ''acl replay skipped \(not on the copy\): %'', sqlerrm; end \$g\$;$'),
  ('^alter default privileges( in schema public)? grant [A-Z, ]+ on (tables|sequences|functions|types|schemas) to (' + $AclRoles + ')( with grant option)?;$'),
  ('^alter default privileges revoke all on (tables|sequences|functions|types|schemas) from public, anon, authenticated, service_role;$'))
$PrecheckRows = 14
$RecSubj = 'Record: r7 direct booking release applied'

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
# The rollback lines in the order to undo: guide, site, functions, sol branch, database, main (a line that starts with spaces continues the one above).
function Get-RollbackOrdered {
  $out = New-Object System.Collections.ArrayList; $printed = @{}
  foreach ($o in @('Guide:', 'Site:', 'Function:', 'Sol branch:', 'Database:', 'Main:')) {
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
  $sql = @"
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'LEDGER=' || (select count(*) from supabase_migrations.schema_migrations where version in $inV)::text;
select 'APPLIED=' || coalesce((select string_agg(version, ',' order by version) from supabase_migrations.schema_migrations where version in $inV), 'none');
select 'R6=' || (select count(*) from supabase_migrations.schema_migrations where version in $inR6)::text;
select 'NOTES=' || (to_regprocedure('public.guest_request_items_v1(text)') is not null)::text;
select 'PEOPLE=' || (to_regprocedure('public.set_direct_stay_people_v1(uuid,text[])') is not null and to_regprocedure('public.staff_inquiry_details_v1(uuid)') is not null
                     and to_regprocedure('public.telegram_receipt_check_v1(uuid)') is not null)::text;
select 'EARLY=' || coalesce(public._booking_policy_v1() ->> 'early_max_hours', 'none');
select 'GUESTS=' || coalesce(public._booking_policy_v1() ->> 'max_guests', 'none');
select 'BYHAND=' || exists (select 1 from public.app_settings a where a.key = 'booking_policy'
                              and ((a.value ? 'early_max_hours' and a.value -> 'early_max_hours' <> '5'::jsonb) or (a.value ? 'max_guests' and a.value -> 'max_guests' <> '3'::jsonb)))::text;
rollback;
"@
  $r = Invoke-ProdSql 'db-state' $sql
  $st = @{}
  $keys = @('LEDGER', 'APPLIED', 'R6', 'NOTES', 'PEOPLE', 'EARLY', 'GUESTS', 'BYHAND')
  foreach ($l in @($r.Out)) { if (([string]$l) -match '^(LEDGER|APPLIED|R6|NOTES|PEOPLE|EARLY|GUESTS|BYHAND)=(.*)$') { $st[$Matches[1]] = $Matches[2] } }
  foreach ($k in $keys) { if (-not $st.ContainsKey($k)) { Stop-Here ('The database state read did not return ' + $k + '.') } }
  return $st
}
# Whether the release's database part is in place (state from Get-DbState).
function Test-DbInPlace($st) {
  if ($st['NOTES'] -ne 'true' -or $st['PEOPLE'] -ne 'true') { return $false }
  if (-not $KeepOldLimits -and ($st['EARLY'] -ne '5' -or $st['GUESTS'] -ne '3')) { return $false }
  return $true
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
  Ok ('all ' + $PrecheckRows + ' prechecks ok (rows 2 to 5 and 14 are information rows: read them out to the owner; the log is logs\prechecks-' + $when + '.log)')
}
# Merges the given PR heads, in order, into a private detached worktree at $baseRef (local only: nothing is pushed). A conflict stops.
function New-LocalMerge([string]$repo, [string]$wt, [string]$baseRef, $prs, [string]$label) {
  $null = Git -Repo $repo -GitArgs @('worktree', 'add', '--detach', '--quiet', $wt, $baseRef)
  foreach ($p in $prs) {
    $m = Git -Repo $wt -GitArgs @('-c', 'user.name=Release-R7 local merge', '-c', 'user.email=release-r7@localhost', 'merge', '--no-ff', '--no-edit', '--quiet', '-m', ('local merge of #' + $p.N + ' (' + $label + ', not pushed)'), $p.Head) -Capture -OkCodes @(0, 1) -Label ('local merge of #' + $p.N)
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
if ($KeepOldLimits) { Warn '-KeepOldLimits: #146 and #147 are left out. A guest may ask for 12 noon at the earliest and Cassy keeps "3 adults, or 2 adults with 2 children".' }
if ($CheckOnly) { Info '-CheckOnly: only the read-only checks run. Nothing is changed and no word is asked.' }
if ($PrecheckFile -eq '') { $PrecheckFile = Join-Path $PSScriptRoot 'PRECHECKS.sql' }
$script:AclReplayPath = Join-Path $PSScriptRoot 'ACL-REPLAY.sql'
$ContractSrc = Join-Path $PSScriptRoot $ContractName
if ($WorkRoot -eq '') { $WorkRoot = Join-Path $env:TEMP 'cascade-release-r7' }
$RunDir = Join-Path $WorkRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
$script:SqlDir = Join-Path $RunDir 'sql'; $script:LogDir = Join-Path $RunDir 'logs'
New-Item -ItemType Directory -Force -Path $script:SqlDir, $script:LogDir | Out-Null
try { Start-Transcript -Path (Join-Path $RunDir 'release-transcript.log') | Out-Null; $script:Transcript = $true } catch { Warn 'No transcript (Start-Transcript failed); the screen is the only log.' }
Info ('Run folder: ' + $RunDir)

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
foreach ($pair in @(@($PrecheckFile, 'PRECHECKS.sql'), @($script:AclReplayPath, 'ACL-REPLAY.sql'), @($ContractSrc, $ContractName))) {
  if (-not (Test-Path -LiteralPath $pair[0] -PathType Leaf)) { Stop-Here ($pair[1] + ' was not found at ' + $pair[0] + '. It belongs next to this script (' + $RelDir + ').') }
}
$script:PrecheckPath = (Resolve-Path -LiteralPath $PrecheckFile).Path
Use-GhAccount
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_BACKUP_DIR = (To-BashPath $BackupRoot)
$env:CASCADE_SUPABASE_URL_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = (To-BashPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt'))
$null = Invoke-Native -Label ('ssh to ' + $SshHost) -Exe $sshWin -ArgList @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', $SshHost, 'hostname') -Capture
Ok ('tools, Git Bash, OpenSSH, Alfred, owner-only files (not read), backup folder, PRECHECKS.sql, ACL-REPLAY.sql, the contract, GitHub as ' + $GhAccount)

# ---- the clone and the PRs --------------------------------------------------------------------------------------------------
if ($SiteRepoPath -eq '') { $SiteRepoPath = Get-OwnSiteRepo }
$SiteRepo = Pick-Clone $SiteRepoPath 'Stay_At_CascadeGSC' 'SiteRepoPath'
$SiteRemote = Get-RemoteName $SiteRepo 'Stay_At_CascadeGSC'
Info ('Booking site clone: ' + $SiteRepo + ' (remote ' + $SiteRemote + ')')
$siteUrl = Git-Line $SiteRepo @('remote', 'get-url', '--push', $SiteRemote)
if ($siteUrl -notmatch '^https://([^@/]+@)?github\.com/') { Stop-Here ('The clone ' + $SiteRepo + ' does not push over https://github.com/, so the GitHub account pin (gh credential) would not apply to its pushes. Use an https clone (-SiteRepoPath). Nothing was changed.') }

$DbP = @{}; $FnP = @{}
foreach ($d in $DbPrs) { $DbP[$d.N] = Get-Pr $SiteSlug $d.N }
foreach ($f in $FnPrs) { $FnP[$f.N] = Get-Pr $SiteSlug $f.N }
$pSite = Get-Pr $SiteSlug $SitePr.N
$pGuide = Get-Pr $GuideSlug $GuidePr.N
foreach ($d in $DbPrs) { $pp = $DbP[$d.N]; if ($pp.state -eq 'CLOSED') { Stop-Here ('#' + $d.N + ' is closed without merging.') }; if ($pp.state -eq 'OPEN' -and $pp.baseRefName -ne 'main') { Stop-Here ('#' + $d.N + ' targets ' + $pp.baseRefName + ', expected main.') } }
foreach ($f in $FnPrs) { $pp = $FnP[$f.N]; if ($pp.state -eq 'CLOSED') { Stop-Here ('#' + $f.N + ' is closed without merging.') }; if ($pp.state -eq 'OPEN' -and $pp.baseRefName -ne $SolBranch) { Stop-Here ('#' + $f.N + ' targets ' + $pp.baseRefName + ', expected ' + $SolBranch + '.') } }
foreach ($x in @(@($pSite, 'The booking site PR #144'), @($pGuide, 'The guest guide PR #8'))) {
  if ($x[0].state -eq 'CLOSED') { Stop-Here ($x[1] + ' is closed without merging.') }
  if ($x[0].state -eq 'OPEN' -and $x[0].baseRefName -ne 'main') { Stop-Here ($x[1] + ' targets ' + $x[0].baseRefName + ', expected main.') }
}
$DbMerged = @($DbPrs | Where-Object { $DbP[$_.N].state -eq 'MERGED' }); $DbOpen = @($DbPrs | Where-Object { $DbP[$_.N].state -ne 'MERGED' })
$FnMerged = @($FnPrs | Where-Object { $FnP[$_.N].state -eq 'MERGED' }); $FnOpen = @($FnPrs | Where-Object { $FnP[$_.N].state -ne 'MERGED' })
$SiteDone = ($pSite.state -eq 'MERGED'); $GuideDone = ($pGuide.state -eq 'MERGED')
if ($FnMerged.Count -gt 0 -and $DbOpen.Count -gt 0) { Stop-Here 'A function PR is merged while a database PR is not: the order was not followed (or -KeepOldLimits was given in one run and not in the other). Check by hand.' }
if ($SiteDone -and $FnOpen.Count -gt 0) { Stop-Here 'The booking site PR #144 is merged but a function PR is not: the order was not followed (or -KeepOldLimits changed between runs). Check by hand.' }
# A merged PR's branch may be deleted on GitHub, so it is fetched only while its PR is open (its merge commit is on its base).
$siteBranches = @('main', $SolBranch, $RelBranch) + @($DbOpen | ForEach-Object { $_.Branch }) + @($FnOpen | ForEach-Object { $_.Branch })
if (-not $SiteDone) { $siteBranches += $SitePr.Branch }
$siteRefs = $siteBranches | ForEach-Object { '+refs/heads/' + $_ + ':refs/remotes/' + $SiteRemote + '/' + $_ }
$null = Git -Repo $SiteRepo -GitArgs (@('fetch', '--quiet', $SiteRemote) + $siteRefs)
$MainNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/main'))
$SolNow = Git-Line $SiteRepo @('rev-parse', ($SiteRemote + '/' + $SolBranch))
foreach ($d in $DbOpen) {
  $pp = $DbP[$d.N]
  $null = Assert-Head $SiteRepo ('#' + $d.N) $pp.headRefOid $d.Head @()
  if ((Assert-PrChecks $pp ('#' + $d.N)) -eq 'none') { Stop-Here ('#' + $d.N + ' shows no CI checks; Cascade CI (the database job) should have run on it.') }
  if ([string]$pp.mergeable -eq 'CONFLICTING') { Stop-Here ('#' + $d.N + ' has merge conflicts with main.') }
  Ok ('#' + $d.N + ' open at the reviewed head ' + $d.Head.Substring(0, 8) + ', base main, CI green')
}
foreach ($d in $DbMerged) { Ok ('#' + $d.N + ' already merged') }
foreach ($f in $FnOpen) {
  $pp = $FnP[$f.N]
  $null = Assert-Head $SiteRepo ('#' + $f.N) $pp.headRefOid $f.Head @()
  if ((Assert-PrChecks $pp ('#' + $f.N)) -eq 'none') { Stop-Here ('#' + $f.N + ' shows no CI checks; deno-check and Cascade CI should have run on it.') }
  if ([string]$pp.mergeable -eq 'CONFLICTING') { Stop-Here ('#' + $f.N + ' has merge conflicts with ' + $SolBranch + '.') }
  Ok ('#' + $f.N + ' open at the reviewed head ' + $f.Head.Substring(0, 8) + ', base ' + $SolBranch + ', CI green')
}
foreach ($f in $FnMerged) { Ok ('#' + $f.N + ' already merged') }
# R5 rule: the sol branch must not have changed any function since these PRs branched, or their CI did not see what goes live.
if ($FnMerged.Count -eq 0) {
  foreach ($f in $FnOpen) {
    $mb = Git-Line $SiteRepo @('merge-base', $f.Head, $SolNow)
    $null = Git -Repo $SiteRepo -GitArgs @('diff', '--quiet', $mb, $SolNow, '--', 'supabase/functions') -Label ('a function changed on ' + $SolBranch + ' since #' + $f.N + ' branched: update #' + $f.N + ' first')
  }
  Ok ('no function changed on ' + $SolBranch + ' (' + $SolNow.Substring(0, 8) + ') since the function PRs branched')
}
if (-not $SiteDone) {
  $null = Assert-Head $SiteRepo '#144' $pSite.headRefOid $SitePr.Head @()
  if ((Assert-PrChecks $pSite '#144') -eq 'none') { Stop-Here '#144 shows no CI checks; Cascade CI (the browser job) should have run on it.' }
  if ([string]$pSite.mergeable -eq 'CONFLICTING') { Stop-Here '#144 has merge conflicts with main.' }
  Ok ('#144 (booking site) open at the reviewed head ' + $SitePr.Head.Substring(0, 8) + ', CI green, the browser tests included')
} else { Ok '#144 (booking site) already merged' }
if (-not $GuideDone) {
  if ($pGuide.headRefOid -ne $GuidePr.Head) { Stop-Here ('The guide PR #8 head moved to ' + $pGuide.headRefOid + ' (reviewed: ' + $GuidePr.Head + '). Check it first.') }
  if ([string]$pGuide.mergeable -eq 'CONFLICTING') { Stop-Here 'The guide PR #8 has merge conflicts with main.' }
  $gck = Assert-PrChecks $pGuide 'The guide PR #8'
  Ok ('#8 (guest guide) open at the reviewed head ' + $GuidePr.Head.Substring(0, 8) + ' (GitHub checks: ' + $gck + ')')
} else { Ok '#8 (guest guide) already merged' }

# ---- private worktrees (LF checkout, so the bash runners and hashed SQL keep their bytes; nothing is pushed from them) ------
# site-db:  main + the open DB PRs (the migrations, rollbacks, suites and runners the release uses).
# site-fn:  the sol branch + the open function PRs (the deploy source).
# site-sol-before: the sol head before the first function PR merge (the versions this release replaces, and the rollback target).
$WtDir = Join-Path $RunDir 'wt'
$script:WtDb = Join-Path $WtDir 'site-db'; $script:WtFn = Join-Path $WtDir 'site-fn'; $WtSol = Join-Path $WtDir 'site-sol'
$script:WtSol0 = Join-Path $WtDir 'site-sol-before'; $WtRel = Join-Path $WtDir 'site-release'
New-LocalMerge $SiteRepo $script:WtDb $MainNow $DbOpen 'database PRs'
Ok ('the ' + $DbOpen.Count + ' open database PR(s) merge cleanly, in order, onto main ' + $MainNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
if (-not $SiteDone) {
  New-LocalMerge $SiteRepo (Join-Path $WtDir 'site-pages') $MainNow (@($DbOpen) + @($SitePr)) 'database PRs and the booking site PR'
  Ok 'the booking site PR merges cleanly after them'
}
New-LocalMerge $SiteRepo $script:WtFn $SolNow $FnOpen 'function PRs'
Ok ('the ' + $FnOpen.Count + ' open function PR(s) merge cleanly, in order, onto ' + $SolBranch + ' ' + $SolNow.Substring(0, 8) + ' (local worktree, nothing pushed)')
$SolBase = $SolNow
if ($FnMerged.Count -gt 0) { $SolBase = Git-Line $SiteRepo @('rev-parse', ((Get-MergeOid $FnP[$FnMerged[0].N]) + '^1')) }
$null = Git -Repo $SiteRepo -GitArgs @('worktree', 'add', '--detach', '--quiet', $script:WtSol0, $SolBase)
Ok ('worktrees in ' + $WtDir)

# ---- the release contract and the migration files ---------------------------------------------------------------------------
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

# ---- the database -----------------------------------------------------------------------------------------------------------
$db = Get-DbState
$MigN = $DbPrs.Count
Info ('database: ledger rows of this release ' + $db['LEDGER'] + ' of ' + $MigN + ' (' + $db['APPLIED'] + '), Staff 3.9.3 rows ' + $db['R6'] + ' of 5, limits now: early ' + $db['EARLY'] + ' h, guests ' + $db['GUESTS'])
if ($db['R6'] -ne '5') { Stop-Here ('Staff 3.9.3''s database release is not complete in the ledger (' + $db['R6'] + ' of 5 rows). Nothing was changed.') }
if (-not $KeepOldLimits -and $db['BYHAND'] -eq 'true') { Stop-Here ('Someone already set the early check-in hours or the most guests by hand (early ' + $db['EARLY'] + ' h, guests ' + $db['GUESTS'] + '), and this release would leave them. Ask the owner: keep them (run again with -KeepOldLimits) or set them to 5 and 3 first. Nothing was changed.') }
$Applied = $false
if ($db['LEDGER'] -eq [string]$MigN) {
  if (-not (Test-DbInPlace $db)) { Stop-Here 'The ledger has every row of this release but the database is not as it leaves it: rolled back by hand? Check by hand.' }
  $Applied = $true
  Ok 'the migrations are already applied (step 1 skips the backup, rehearsal and apply, and re-runs the forward checks)'
} elseif ($db['LEDGER'] -eq '0') {
  if ($DbMerged.Count -gt 0) { Stop-Here 'A database PR is merged but no migration of this release is in the ledger: the order was not followed. Check by hand.' }
  Info 'PRECHECKS.sql (read-only; rows 1 to 5 are the live checks of the audit, rows 8 and 9 the md5 guards):'
  Invoke-Prechecks 'step0'
} else {
  Info ('Only some of the ' + $MigN + ' migrations are in the ledger: an earlier apply stopped part way (each migration is its own transaction). Applied: ' + $db['APPLIED'] + '.')
  Info 'To undo the applied part, run the rollback files of the applied ones, newest first, with scripts/migrations/run-sql-on-host.sh:'
  for ($i = $DbPrs.Count - 1; $i -ge 0; $i--) { Info ('  ' + $DbPrs[$i].Rb + '   (' + $DbPrs[$i].RbNote + ')') }
  Stop-Here 'Partial apply found. Nothing was changed by this run. Read logs\apply.log of the earlier run and decide by hand.'
}

# ---- the edge functions ------------------------------------------------------------------------------------------------------
# Each is checked live: version, verify_jwt and drift: in sync with the local merge (an earlier run deployed it), or with the sol head before
# this release (the version it replaces, the rollback target). Anything else stops: someone deployed it by hand.
$live0 = Get-LiveFunctions
$skip = @($Fns | Where-Object { $_.ContainsKey('Opt') -and -not $live0.ContainsKey($_.Name) } | ForEach-Object { $_.Name })
foreach ($n in $skip) { Info ($n + ' is not live: skipped') }
$Fns = @($Fns | Where-Object { $skip -notcontains $_.Name })
$FnBefore = @{}; $FnJwt = @{}; $FnDone = @{}
foreach ($f in $Fns) {
  $n = $f.Name
  if (-not $live0.ContainsKey($n)) { Stop-Here ($n + ' is not live. This release only redeploys it; check by hand. Nothing was changed.') }
  $FnBefore[$n] = [string]$live0[$n].version; $FnJwt[$n] = [bool]$live0[$n].verify_jwt; $FnDone[$n] = $false
  $jt = 'verify_jwt off'; if ($FnJwt[$n]) { $jt = 'verify_jwt on' }
  if (Test-InSync $script:WtFn $n 'step0-merged') { $FnDone[$n] = $true; Ok ($n + ' is live (v' + $FnBefore[$n] + ', ' + $jt + '), already in sync with this release') }
  elseif (Test-InSync $script:WtSol0 $n 'step0-sol') { Ok ($n + ' is live (v' + $FnBefore[$n] + ', ' + $jt + '), in sync with ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' (the version this release replaces)') }
  else { Stop-Here ($n + ' is live (v' + $FnBefore[$n] + ') but matches neither ' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ' nor this release. Someone deployed it by hand; check first. Nothing was changed.') }
}

# ---- which steps are still to do --------------------------------------------------------------------------------------------
$RecordDone = (@((Git -Repo $SiteRepo -GitArgs @('log', '-n', '30', '--format=%s', ($SiteRemote + '/' + $RelBranch)) -Capture).Out | Where-Object { ([string]$_).StartsWith($RecSubj) }).Count -gt 0)
$FnPending  = @($Fns | Where-Object { -not $FnDone[$_.Name] } | ForEach-Object { $_.Name })
$ApplyDone  = ($Applied -and $DbOpen.Count -eq 0)
$DeployDone = ($FnPending.Count -eq 0 -and $FnOpen.Count -eq 0)
$GoliveDone = ($SiteDone -and $GuideDone)
if ($ApplyDone -and -not $RecordDone) { Warn ('The release record ("' + $RecSubj + '") is not on ' + $RelBranch + ' although APPLY is finished. Tell the owner; the apply log of that run is the evidence.') }
$script:ToAsk = @()
if (-not $ApplyDone)  { $script:ToAsk += 'APPLY' }
if (-not $DeployDone) { $script:ToAsk += 'DEPLOY' }
if (-not $GoliveDone) { $script:ToAsk += 'GOLIVE' }
$script:AskIdx = 0
Info ('Step 1 APPLY:  ' + $(if ($ApplyDone) { 'FINISHED: skipped, not asked' } elseif ($Applied) { 'to do: the migrations are applied; the record and the database PR merges are left' } else { 'to do (backup, rehearsal, apply, record, database PR merges)' }))
Info ('Step 2 DEPLOY: ' + $(if ($DeployDone) { 'FINISHED: skipped, not asked' } else { 'to do: ' + $FnPending.Count + ' function(s) to deploy, ' + $FnOpen.Count + ' function PR(s) to merge' }))
Info ('Step 3 GOLIVE: ' + $(if ($GoliveDone) { 'FINISHED: skipped, not asked' } else { 'to do' + $(if ($SiteDone) { ' (only the guest guide is left)' } else { '' }) }))
if ($script:ToAsk.Count -gt 0) { Write-Host ('   CONFIRM-ORDER: ' + ($script:ToAsk -join ' ')) -ForegroundColor Magenta } else { Write-Host '   CONFIRM-ORDER: none (every step is finished; the run only checks and prints the summary)' -ForegroundColor Magenta }
Info 'Only these words are asked, in this order, each just before its step. A word that is not the one asked stops the run with nothing more changed.'
Ok 'step 0 finished: nothing has been changed yet'
if ($CheckOnly) {
  Write-Host ''
  Write-Host 'CHECK-ONLY: every read-only check passed. Nothing was changed. Run again without -CheckOnly for the release.' -ForegroundColor Green
  if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
  exit 0
}

# ===========================================================================================================================
Say '1. Database: backup, restore proof, rehearsal on a copy, then APPLY (the migrations, forward checks, record, database PR merges)'
# ===========================================================================================================================
$applyScript = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\apply-release-on-host.sh'))
$runSql = (To-BashPath (Join-Path $script:WtDb 'scripts\migrations\run-sql-on-host.sh'))
$dbRb = @('Database:      first set $env:CASCADE_SSH_BIN=''' + $SshBin + ''' and $env:CASCADE_SUPABASE_URL_FILE=''' + $env:CASCADE_SUPABASE_URL_FILE + '''; then, newest first (only after the functions are back):')
for ($i = $DbPrs.Count - 1; $i -ge 0; $i--) { $dbRb += ('               & "' + $GitBash + '" --noprofile --norc "' + $runSql + '" "' + (To-BashPath (Join-Path $script:WtDb ($DbPrs[$i].Rb -replace '/', '\'))) + '"   (#' + $DbPrs[$i].N + ': ' + $DbPrs[$i].RbNote + ')') }
$dbRb += ('               the ledger rows ' + ($Versions -join ', ') + ' stay unless a migration is to be applied again later (then delete its row by hand)')
$PrList = '#' + (($DbPrs | ForEach-Object { $_.N }) -join ', #')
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
    $rh = Bash -Label ('rehearsal of the ' + $MigN + ' migrations and ' + $RehearsalSuites.Count + ' pgTAP suites on the copy (migration-rehearsal-on-host.sh)') -BashArgs (@((To-BashPath (Join-Path $script:WtDb 'scripts\recovery\p6\migration-rehearsal-on-host.sh')), $setPath, (To-BashPath $contract)) + $suiteArgs) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'rehearsal.log')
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
    Info 'APPLY changes the production database: each migration in ONE transaction with its ledger row, in this order:'
    foreach ($d in $DbPrs) { Info ('  ' + $d.Mig + '   (#' + $d.N + ')') }
    Info '- Booking notes stay notes: only a note marked "Request:" shows as something to prepare.'
    Info '- A direct booking keeps the names of everyone staying and its deposit, and the guest page and the admin''s request row show both.'
    if ($KeepOldLimits) { Info '- The limits stay as they are (-KeepOldLimits).' }
    else { Info '- A direct guest may ask for 9:00 AM (PHP 100 an hour before 2:00 PM, so PHP 500), only on a day nobody checks out; at most 3 guests.' }
    Info ('No table changes and nothing already saved is deleted; the app, the sites and the functions live now keep working. Then the ' + $ForwardCount + ' forward checks,')
    Info ('the record on ' + $RelBranch + ', and ' + $PrList + ' merged into main (each merge runs the booking site Pages workflow; no page changes yet).')
    Confirm-Word 'APPLY' ('production: the Cascade database (' + $MigN + ' migrations), then GitHub: the record on ' + $RelBranch + ' and ' + $PrList + ' merged into main')
    foreach ($l in $dbRb) { Add-Rollback $l }
    $ap = Bash -Label 'apply-release-on-host.sh (production apply)' -BashArgs @($applyScript, (To-BashPath $contract)) -Capture -OkCodes @(0..255) -LogFile (Join-Path $script:LogDir 'apply.log')
    foreach ($l in @($ap.Out)) { Info ([string]$l) }
    $db2 = Get-DbState
    if ($db2['LEDGER'] -ne '0') { Add-Changed ('production database: migrations applied, ledger rows ' + $db2['APPLIED']) }
    if ($ap.Code -ne 0) {
      if ($db2['LEDGER'] -eq [string]$MigN) { Stop-Here ('The migrations are applied but a forward check failed (exit ' + $ap.Code + '). See logs\apply.log; roll back with the database lines below if needed.') }
      if ($db2['LEDGER'] -ne '0') { Stop-Here ('Only ' + $db2['LEDGER'] + ' of the ' + $MigN + ' migrations applied (' + $db2['APPLIED'] + '); the next one failed and rolled back (exit ' + $ap.Code + '). See logs\apply.log. Roll back the applied ones (the database lines below, newest first) or fix and re-pin.') }
      Stop-Here ('The apply failed (exit ' + $ap.Code + ') and the ledger has no row of this release: the transaction rolled back, the database is unchanged. See logs\apply.log.')
    }
    if ($db2['LEDGER'] -ne [string]$MigN) { Stop-Here ('The apply reported success but the ledger has ' + $db2['LEDGER'] + ' of ' + $MigN + ' rows. Check by hand.') }
    Ok ('applied, all ' + $ForwardCount + ' forward checks ok')
    # The evidence goes into the stamped contract (a file, not node -e: Windows PowerShell 5.1 does not escape double quotes inside native arguments).
    $evidence = $RehearsalText + '; production forward ' + $ForwardCount + '/' + $ForwardCount + '.'
    $js = Join-Path $RunDir 'record-evidence.js'
    Write-Utf8 $js ('const fs=require("fs");const f=process.argv[2];const raw=fs.readFileSync(f,"utf8");const c=JSON.parse(raw);c.compatibility.verified=true;c.compatibility.evidence=(c.compatibility.evidence?c.compatibility.evidence+" ":"")+"Production release "+new Date().toISOString().slice(0,10)+" on backup "+process.argv[3]+": ' + $evidence + '";fs.writeFileSync(f,JSON.stringify(c,null,2)+(raw.endsWith("\n")?"\n":""));')
    $null = Invoke-Native -Label 'record the rehearsal evidence in the contract' -Exe 'node' -ArgList @($js, $contract, $setName)
    Copy-Item -LiteralPath $contract -Destination $stampedOut -Force
    $Applied = $true
  } else {
    Info 'APPLY is not finished: the migrations are applied, but the record or a database PR merge is left. Only that part is left.'
    Confirm-Word 'APPLY' ('GitHub: ' + $(if (-not $RecordDone) { 'the record on ' + $RelBranch + ' and ' } else { '' }) + 'the open database PRs merged into main (the database is already applied)')
    foreach ($l in $dbRb) { Add-Rollback $l }
    $null = Bash -Label 'forward checks on production (apply-release-on-host.sh --verify-only)' -BashArgs @($applyScript, (To-BashPath $contract), '--verify-only')
    Ok ('forward checks ok on production (' + $ForwardCount + ')')
  }
  # The record (the stamped contract) on the release branch, before the merges. On a resume it is found there, or in an earlier run folder.
  if ($RecordDone) {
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
      Push-Ref $WtRel $SiteRemote ('HEAD:refs/heads/' + $RelBranch) ('the push of the release record to ' + $RelBranch)
      Add-Changed ('record commit ' + $recHead.Substring(0, 8) + ' (stamped contract, restore point ' + $setName + ') pushed to ' + $RelBranch)
    }
  }
}
$db3 = Get-DbState
if (-not (Test-DbInPlace $db3)) { Stop-Here 'After the apply the database is not as this release leaves it. Check by hand.' }
Ok ('the database part is live (early ' + $db3['EARLY'] + ' h, guests ' + $db3['GUESTS'] + ')')

# The database PRs into main, in order, each pinned to its reviewed head.
$DbMergeOid = @{}
foreach ($d in $DbPrs) {
  $pp = Get-Pr $SiteSlug $d.N
  if ($pp.state -eq 'MERGED') { $DbMergeOid[$d.N] = Get-MergeOid $pp; Ok ('#' + $d.N + ' already merged'); continue }
  if ($pp.baseRefName -ne 'main') { Stop-Here ('#' + $d.N + ' now targets ' + $pp.baseRefName + ', expected main. It was not merged.') }
  if ($pp.headRefOid -ne $d.Head) { Stop-Here ('#' + $d.N + ' head moved to ' + $pp.headRefOid + ' (reviewed: ' + $d.Head + '). It was not merged; the database already has the reviewed migration.') }
  $pp = Merge-Pr $SiteSlug $d.N $d.Head
  $DbMergeOid[$d.N] = Get-MergeOid $pp
  Add-Changed ('#' + $d.N + ' merged into main (merge commit ' + $DbMergeOid[$d.N].Substring(0, 8) + ')')
}
$revDb = @(); for ($i = $DbPrs.Count - 1; $i -ge 0; $i--) { $revDb += ('git revert -m 1 --no-edit ' + $DbMergeOid[$DbPrs[$i].N]) }
Add-Rollback ('Main:          only after the database rollback: in a worktree of main, newest first: ' + ($revDb -join '; ') + '; then push to main')

# ===========================================================================================================================
Say '2. DEPLOY the changed edge functions (from the local merge of the function PRs), then merge the function PRs into the sol branch'
# ===========================================================================================================================
$fnRbs = @()
foreach ($f in $Fns) {
  $n = $f.Name; $jf = ''; if (-not $FnJwt[$n]) { $jf = ' --no-verify-jwt' }
  $fnRbs += ('Function:      cd "' + $script:WtSol0 + '"; npx.cmd --yes ' + $SupabaseCli + ' functions deploy ' + $n + ' --project-ref ' + $ProjectRef + $jf + ' --use-api   (' + $SolBranch + ' ' + $SolBase.Substring(0, 8) + ', live before this run: v' + $FnBefore[$n] + ')')
}
if ($DeployDone) {
  foreach ($l in $fnRbs) { Add-Rollback $l }
  Ok 'step 2 is finished (not asked again): every function is live from this release and every function PR is merged'
} else {
  Info ('Deploys to ' + $ProjectRef + ' from the local merge of the function PRs, in this order (each keeps the verify_jwt it has live):')
  foreach ($n in $FnPending) { $jt = 'off'; if ($FnJwt[$n]) { $jt = 'on' }; Info ('  ' + $n + '  (live v' + $FnBefore[$n] + ', verify_jwt ' + $jt + ')') }
  Info '- Direct booking: a second tap or an own ended hold no longer blocks the guest, the deposit in the receipt is saved, everyone staying is named,'
  Info '  the site no longer gets another guest''s name, a receipt link has a clear reason when it is refused.'
  Info '- Cassy and guest messages say what the booking site says; the on-ground name and number come only from the app''s settings.'
  if (-not $KeepOldLimits) { Info '- Cassy says up to 3 guests, children included.' }
  Info ('Each is drift-checked, then #' + (($FnOpen | ForEach-Object { $_.N }) -join ', #') + ' merged into ' + $SolBranch + ' in that order (no workflow there deploys). No new secret.')
  Confirm-Word 'DEPLOY' ('production: ' + $(if ($FnPending.Count -gt 0) { [string]$FnPending.Count + ' edge functions, then ' } else { '' }) + 'GitHub: the function PRs merged into ' + $SolBranch)
  foreach ($l in $fnRbs) { Add-Rollback $l }
  foreach ($n in $FnPending) {
    $dArgs = @('--yes', $SupabaseCli, 'functions', 'deploy', $n, '--project-ref', $ProjectRef)
    if (-not $FnJwt[$n]) { $dArgs += '--no-verify-jwt' }
    $dArgs += '--use-api'
    Push-Location $script:WtFn
    try {
      $null = Invoke-Native -Label ('supabase functions deploy ' + $n) -Exe 'npx.cmd' -ArgList $dArgs
    } finally { Pop-Location }
    Add-Changed ($n + ' deployed from the local merge of the function PRs (was v' + $FnBefore[$n] + ')')
    if (-not (Test-InSync $script:WtFn $n 'post')) { Stop-Here ($n + ' is not in sync with the local merge after its deploy (see logs\drift-post-' + $n + '.log).') }
    Ok ($n + ' live matches the reviewed code byte for byte')
  }
  foreach ($f in $FnPrs) {
    $pp = Get-Pr $SiteSlug $f.N
    if ($pp.state -eq 'MERGED') { Ok ('#' + $f.N + ' already merged'); continue }
    if ($pp.headRefOid -ne $f.Head) { Stop-Here ('#' + $f.N + ' head moved to ' + $pp.headRefOid + ' (reviewed: ' + $f.Head + '). It was not merged; its functions are already live from the reviewed head.') }
    if ($pp.baseRefName -ne $SolBranch) { Stop-Here ('#' + $f.N + ' now targets ' + $pp.baseRefName + ', expected ' + $SolBranch + '. Nothing more was merged.') }
    $pp = Merge-Pr $SiteSlug $f.N $f.Head
    Add-Changed ('#' + $f.N + ' merged into ' + $SolBranch + ' (merge commit ' + (Get-MergeOid $pp).Substring(0, 8) + '); nothing deploys from there')
  }
}
$FnMergeOid = @{}; foreach ($f in $FnPrs) { $FnMergeOid[$f.N] = Get-MergeOid (Get-Pr $SiteSlug $f.N) }
$revFn = @(); for ($i = $FnPrs.Count - 1; $i -ge 0; $i--) { $revFn += ('git revert -m 1 --no-edit ' + $FnMergeOid[$FnPrs[$i].N]) }
Add-Rollback ('Sol branch:    after the functions are back: in a worktree of ' + $SolBranch + ', newest first: ' + ($revFn -join '; ') + '; then push to ' + $SolBranch)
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
  Ok ($n + ' live v' + $FnAfter[$n] + ' (was v' + $FnBefore[$n] + '), status ' + [string]$live1[$n].status + ', matches the merged ' + $SolBranch + ' ' + $SolAfter.Substring(0, 8))
}

# ===========================================================================================================================
Say '3. GOLIVE: the booking site (#144), then the guest guide (#8), into main (GitHub Pages)'
# ===========================================================================================================================
if ($GoliveDone) {
  Ok 'step 3 is finished (not asked again): the booking site and the guest guide are merged'
} else {
  Info ('Marks each PR ready and merges it: #144 (head ' + $SitePr.Head.Substring(0, 8) + ') into the booking site, #8 (head ' + $GuidePr.Head.Substring(0, 8) + ') into the guest guide.')
  Info '- Booking site: a taken date, a wrong photo type or a refused receipt says what to do; changed details reach the host; the private page names who'
  Info '  still owes an ID and whether the deposit is due.'
  Info '- Guest guide: the early check-in fee says before 2:00 PM, Messenger opens the right chat, parking and Wi-Fi lines match the house rules.'
  Confirm-Word 'GOLIVE' 'the live booking site and the live guest guide on GitHub Pages'
  if (-not $SiteDone) {
    $pSite = Get-Pr $SiteSlug $SitePr.N
    if ($pSite.headRefOid -ne $SitePr.Head) { Stop-Here ('#144 head moved to ' + $pSite.headRefOid + ' (reviewed: ' + $SitePr.Head + '). It was not merged.') }
    $pSite = Merge-Pr $SiteSlug $SitePr.N $SitePr.Head
    Add-Changed ('#144 merged into main (merge commit ' + (Get-MergeOid $pSite).Substring(0, 8) + '): the booking site goes live')
  }
  if (-not $GuideDone) {
    $pGuide = Get-Pr $GuideSlug $GuidePr.N
    if ($pGuide.headRefOid -ne $GuidePr.Head) { Stop-Here ('The guide PR #8 head moved to ' + $pGuide.headRefOid + ' (reviewed: ' + $GuidePr.Head + '). It was not merged.') }
    $pGuide = Merge-Pr $GuideSlug $GuidePr.N $GuidePr.Head
    Add-Changed ('Welcome-To-Cascades- #8 merged into main (merge commit ' + (Get-MergeOid $pGuide).Substring(0, 8) + '): the guest guide goes live')
  }
}
$SiteOid = Get-MergeOid $pSite; $GuideOid = Get-MergeOid $pGuide
Add-Rollback ('Site:          in a worktree of Stay_At_CascadeGSC main: git revert -m 1 --no-edit ' + $SiteOid + '; then push to main (GitHub Pages serves the earlier site again)')
Add-Rollback ('Guide:         in a clone of Welcome-To-Cascades-: git revert -m 1 --no-edit ' + $GuideOid + '; then push to main (GitHub Pages serves ' + $GuidePr.Back + ' again)')
$siteServed = Wait-Served $LiveSiteUrl $SiteMarks 'the new booking site'
if ($siteServed) { Ok ('live: ' + $LiveSiteUrl + ' serves the new booking site') } else { Warn ('GitHub Pages did not serve the new booking site within 15 minutes. Check the Pages run of Stay_At_CascadeGSC, then open ' + $LiveSiteUrl) }
$guideServed = Wait-Served $LiveGuideUrl $GuideMarks 'the new guest guide'
if ($guideServed) { Ok ('live: ' + $LiveGuideUrl + ' serves the new guest guide') } else { Warn ('GitHub Pages did not serve the new guest guide within 15 minutes. Check the Pages run of Welcome-To-Cascades-, then open ' + $LiveGuideUrl) }

# ===========================================================================================================================
Say 'Summary'
# ===========================================================================================================================
Show-State
$sum = New-Object System.Collections.ArrayList
[void]$sum.Add('Direct booking fixes (' + $ContractId + ', ' + $Fns.Count + ' edge functions, booking site, guest guide) - release run ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
[void]$sum.Add('Database: ' + $MigN + ' migrations applied (ledger ' + $db3['APPLIED'] + '), ' + $ForwardCount + ' forward checks ok' + $(if ($setName -ne '') { ', restore point ' + $setName } else { '' }))
[void]$sum.Add('Limits: a guest may ask up to ' + $db3['EARLY'] + ' h before 2:00 PM; at most ' + $db3['GUESTS'] + ' guests')
[void]$sum.Add('Database merges: ' + (($DbPrs | ForEach-Object { '#' + $_.N + ' ' + $DbMergeOid[$_.N] }) -join ', '))
foreach ($f in $Fns) { $n = $f.Name; [void]$sum.Add('Edge function ' + $n + ': v' + $FnBefore[$n] + ' to v' + $FnAfter[$n] + ', verify_jwt ' + [string]$FnJwt[$n]) }
[void]$sum.Add('Function merges: ' + (($FnPrs | ForEach-Object { '#' + $_.N + ' ' + $FnMergeOid[$_.N] }) -join ', ') + ' (sol ' + $SolBase.Substring(0, 8) + ' to ' + $SolAfter.Substring(0, 8) + ')')
[void]$sum.Add('Booking site: #144 ' + $SiteOid + ', served: ' + [string]$siteServed)
[void]$sum.Add('Guest guide: #8 ' + $GuideOid + ', served: ' + [string]$guideServed)
[void]$sum.Add('')
[void]$sum.Add('Phone checks now (Lloyd):')
[void]$sum.Add('  1. Booking site: pick free dates, 3 guests, fill in the names and go as far as the QR code; go back, change the phone number and go on: it carries on.')
[void]$sum.Add('  2. Booking site: at the receipt step choose a video or a HEIC photo: it says what to send instead. (Stop there, or cancel the test request in the app.)')
[void]$sum.Add('  3. Staff app, the test request under Bookings: the names of everyone staying show. Decline it afterwards.')
[void]$sum.Add('  4. Staff app, the next stay: a plain booking note no longer shows as an item to prepare; a "Request:" note does.')
[void]$sum.Add('  5. Guest guide: Message us opens the Cascade Messenger chat; the early check-in line says before 2:00 PM.')
[void]$sum.Add('  6. Messenger, from another account: ask Cassy "how many can stay?" and "how much is 9 AM check-in?".')
[void]$sum.Add('')
[void]$sum.Add('Left by hand:')
[void]$sum.Add('  - Precheck row 3: past direct bookings that need their deposit added in the app (none if it said 0).')
[void]$sum.Add('  - The e-mail relay script is not in the repository: check that its booking e-mail still shows the private page link (status_url).')
[void]$sum.Add('  - Cassy''s golden set (messenger-concierge/golden-run.ts, focus set) from the laptop, when its keys are set there.')
[void]$sum.Add('  - Staff 3.10.0 is next: its script needs the updates listed in NEXT-3.10.0.txt before it runs.')
[void]$sum.Add('')
[void]$sum.Add('Rollback (to undo everything go in this order: guide, site, functions, sol branch, database, main):')
foreach ($l in (Get-RollbackOrdered)) { [void]$sum.Add('  ' + $l) }
[void]$sum.Add('')
[void]$sum.Add('Worktrees used by this run (remove later with git worktree remove and the folder path): ' + $WtDir)
$sumFile = Join-Path $RunDir 'SUMMARY-and-ROLLBACK.txt'
Write-Utf8 $sumFile (($sum | ForEach-Object { [string]$_ }) -join "`n")
Write-Host ''
foreach ($l in $sum) { Write-Host $l }
Write-Host ''
Write-Host ('Saved: ' + $sumFile) -ForegroundColor Green
if ($script:Transcript) { try { Stop-Transcript | Out-Null } catch { } }
