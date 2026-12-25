# release.ps1: guest-words-dec25 (Stay PR 179: the guest message words and Cassy's "door code"). Windows PowerShell 5.1.
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<this folder>\release.ps1" -Part A
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<this folder>\release.ps1" -Part B -OwnerYes "<the owner's go-live words, quoted exactly>"
# PART A changes nothing live (checks, fresh worktrees, practice run, the golden table before). Run it any time before the owner's yes.
# PART B is the live part: 11 edge functions from PR 179's head, a dry run of guest-messages, the merge of PR 179, the first hourly run read back.
# Stops at the first failure. If any function is already live when a check fails, it runs undo.ps1 for the deployed ones (last first), then stops.
# Before the release 9 functions run the base d5a1de72; airbnb-email-sync and messenger-concierge-canary run 93c3242c (the 24 Dec pricing release left them
# there). Each is checked against, and undone to, its own live_ref (gw-functions.json). At the head those two also get the 24 Dec pricing and Cassy wording
# changes already live in the other functions (b081c06d, a3fd3063, d01fa075, 268896dc): see RUN.md.
# No database change, no SQL that writes (gw-dry.sql only asks the function for a dry run), no message to any guest from this script.
# Never prints a secret: the cron secret stays in Vault, the GitHub and Supabase sign-ins stay in their tools.
param(
  [ValidateSet('A', 'B')][string]$Part = 'A',
  [string]$OwnerYes = '',
  [switch]$SkipGolden,
  [switch]$NoWaitHourly
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$Here = $PSScriptRoot
$Cfg = Get-Content -Raw -Path (Join-Path $Here 'gw-functions.json') | ConvertFrom-Json
$Ref = $Cfg.project_ref
$Repo = $Cfg.repo
$Pr = $Cfg.pr
$BaseSha = $Cfg.base_sha
$HeadSha = $Cfg.head_sha
$OldSha = $Cfg.old_sha
$BaseBranch = $Cfg.base_branch
$Owner = 'cascadereservations-del'
$FnUrl = 'https://' + $Ref + '.supabase.co/functions/v1'

$RelRoot = (& git -C $Here rev-parse --show-toplevel | Out-String).Trim()
if (-not $RelRoot) { Write-Host 'STOP: this script must run from its release worktree (git rev-parse failed)'; exit 1 }
$RelRoot = $RelRoot -replace '/', '\'
$Parent = Split-Path $RelRoot -Parent
$WtBase = Join-Path $Parent 'wt-gw-base'
$WtOld = Join-Path $Parent 'wt-gw-old'
$WtFn = Join-Path $Parent 'wt-gw-fn'
$LogDir = Join-Path $Parent 'rb-logs\guest-words-dec25'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogFile = Join-Path $LogDir ('part-' + $Part + '-' + $Stamp + '.log')
$script:Deployed = @()
$script:LastCode = 0

function Log([string]$s) {
  $line = (Get-Date -Format 'HH:mm:ss') + ' ' + $s
  Write-Host $line
  Add-Content -Path $LogFile -Value $line -Encoding UTF8
}
function Fwd([string]$p) { return ($p -replace '\\', '/') }
function Stop-Release([string]$why) {
  Log ('STOP: ' + $why)
  if ($script:Deployed.Count -gt 0) {
    Log ('Live already: ' + ($script:Deployed -join ', ') + '. Running undo.ps1 for them now (last first).')
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Here 'undo.ps1') -Only ($script:Deployed -join ',') -Reason $why
    if ($LASTEXITCODE -ne 0) { Log 'UNDO DID NOT FINISH: read its log in rb-logs\guest-words-dec25 and tell the coordinator at once.' } else { Log 'Undo finished: the functions are their code from before the release again (9 at the base, 2 at 93c3242c).' }
  } else { Log 'Nothing live was changed by this run.' }
  exit 1
}
# Runs a native command, logs every output line, returns the lines; stops the release when the exit code is not 0 (unless -Soft).
# Its own variables carry a run_ prefix so a script block never reads them by mistake (PowerShell looks names up through the callers' scopes).
function Run([string]$run_what, [scriptblock]$run_cmd, [switch]$Soft) {
  Log ('-- ' + $run_what)
  $run_lines = @(& $run_cmd | ForEach-Object { ([string]$_).TrimEnd([char]13) })
  $run_code = $LASTEXITCODE
  foreach ($run_l in $run_lines) { Log ('   ' + $run_l) }
  $script:LastCode = $run_code
  if ($run_code -ne 0 -and -not $Soft) { Stop-Release ($run_what + ' (exit ' + $run_code + ')') }
  return ,$run_lines
}
function Need-Line([string[]]$out, [string]$line, [string]$what) {
  if (-not ($out -contains $line)) { Stop-Release ($what + ': the line "' + $line + '" was not printed') }
}

# Tools
$Bash = 'C:\Program Files\Git\bin\bash.exe'
if (-not (Test-Path $Bash)) { Stop-Release 'Git Bash is not at C:\Program Files\Git\bin\bash.exe' }
foreach ($t in @('git', 'gh', 'node', 'curl.exe')) { if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Stop-Release ($t + ' is missing') } }
$Supa = @('supabase')
if (-not (Get-Command supabase -ErrorAction SilentlyContinue)) { $Supa = @('npx', '--yes', 'supabase@latest') }
$Ssh = 'C:\Windows\System32\OpenSSH\ssh.exe'
if (-not (Test-Path $Ssh)) { $Ssh = 'ssh' }
$Deno = $null
$dc = Get-Command deno -ErrorAction SilentlyContinue
if ($dc) { $Deno = $dc.Source } elseif (Test-Path (Join-Path $env:USERPROFILE '.deno\bin\deno.exe')) { $Deno = Join-Path $env:USERPROFILE '.deno\bin\deno.exe' }
function Supa([string[]]$a) { $all = @($Supa) + $a; & $all[0] $all[1..($all.Count - 1)] }

Log ('guest-words-dec25 PART ' + $Part + ' on ' + $env:COMPUTERNAME + ', log ' + $LogFile)
Log ('PR ' + $Pr + ' head ' + $HeadSha + ' into ' + $BaseBranch + ' at ' + $BaseSha)

# The Cascade GitHub account for this run only (another account can be the active one at any moment: lesson 3)
$tok = (& gh auth token --user $Owner | Out-String).Trim()
if (-not $tok) { Stop-Release ('no GitHub sign-in for ' + $Owner + ' on this computer') }
$env:GH_TOKEN = $tok
Remove-Variable tok
$login = (& gh api user --jq .login | Out-String).Trim()
if ($login -ne $Owner) { Stop-Release ('GitHub answers as "' + $login + '", expected ' + $Owner) }
$push = (& gh api ('repos/' + $Repo) --jq .permissions.push | Out-String).Trim()
if ($push -ne 'true') { Stop-Release ($Owner + ' cannot merge in ' + $Repo) }
Log ('ok      GitHub account ' + $login + ', can merge in ' + $Repo)

function Fresh-Worktrees {
  Run 'fetch the pinned commits' { git -C $RelRoot fetch --quiet origin $BaseBranch 'claude/door-code-wording' } | Out-Null
  foreach ($w in @(@($WtBase, $BaseSha), @($WtOld, $OldSha), @($WtFn, $HeadSha))) {
    if (Test-Path $w[0]) { Run ('remove the old worktree ' + $w[0]) { git -C $RelRoot worktree remove --force $w[0] } | Out-Null }
  }
  Run 'prune worktrees' { git -C $RelRoot worktree prune } | Out-Null
  Run 'worktree at the base (what 9 of the functions run now)' { git -C $RelRoot worktree add --detach $WtBase $BaseSha } | Out-Null
  Run 'worktree at 93c3242c (what airbnb-email-sync and messenger-concierge-canary run now; their undo)' { git -C $RelRoot worktree add --detach $WtOld $OldSha } | Out-Null
  Run 'worktree at PR 179 head (what goes live)' { git -C $RelRoot worktree add --detach $WtFn $HeadSha } | Out-Null
}
function Check-Worktrees {
  foreach ($w in @(@($WtBase, $BaseSha), @($WtOld, $OldSha), @($WtFn, $HeadSha))) {
    if (-not (Test-Path $w[0])) { Stop-Release ($w[0] + ' is missing: run PART A again') }
    $h = (& git -C $w[0] rev-parse HEAD | Out-String).Trim()
    if ($h -ne $w[1]) { Stop-Release ($w[0] + ' is at ' + $h + ', expected ' + $w[1]) }
    $dirty = (& git -C $w[0] status --porcelain | Out-String).Trim()
    if ($dirty) { Stop-Release ($w[0] + ' has local changes') }
    Log ('ok      ' + $w[0] + ' at ' + $w[1] + ', clean')
  }
}
function Early-Checks {
  $env:SOL_DIR = Fwd $WtBase
  $env:DB_DIR = Fwd $RelRoot
  # plan.json names only the 9 functions whose live_ref is the base; the 2 at 93c3242c are compared by gw-check --ref live right after this (Gw-Live 'live')
  $o = Run 'early checks (GitHub account, PR 179 open, mergeable, behind 0, checks green; live state; the 9 functions at the base are the base code)' { & $Bash (Fwd (Join-Path $RelRoot 'scripts\release\early-checks.sh')) (Fwd (Join-Path $Here 'plan.json')) }
  Need-Line $o 'EARLY CHECKS OK' 'early checks'
}
function Gw-Live([string]$sha, [string]$only, [string]$what) {
  if ($only) { $o = Run $what { node (Join-Path $Here 'gw-check.mjs') live --repo $WtFn --ref $sha --only $only --jwt --coverage } }
  else { $o = Run $what { node (Join-Path $Here 'gw-check.mjs') live --repo $WtFn --ref $sha --jwt --coverage } }
  Need-Line $o 'GW CHECK OK' $what
}
function Supa-List([string]$file) {
  $j = Supa @('functions', 'list', '--project-ref', $Ref, '-o', 'json') | Out-String
  if ($LASTEXITCODE -ne 0) { Stop-Release 'supabase functions list failed (signed out?)' }
  Set-Content -Path $file -Value $j -Encoding UTF8
}
function Versions([string]$mode, [string]$file, [switch]$Soft) {
  $tmp = Join-Path $LogDir ('list-' + (Get-Date -Format 'HHmmss') + '.json')
  Supa-List $tmp
  if ($Soft) { return Run ('function versions ' + $mode) { Get-Content -Raw $tmp | node (Join-Path $Here 'gw-check.mjs') versions $mode $file } -Soft }
  return Run ('function versions ' + $mode) { Get-Content -Raw $tmp | node (Join-Path $Here 'gw-check.mjs') versions $mode $file }
}
function Wait-Hourly-Window([string]$what) {
  # guest-messages runs at minute 5 of every hour (cron guest-messages-hourly). Keep a deploy or a dry run out of minutes 2 to 9.
  while ($true) {
    $m = (Get-Date).Minute
    if ($m -lt 2 -or $m -gt 9) { return }
    Log ('wait    minute ' + $m + ': the hourly guest-messages run is near; ' + $what + ' waits until minute 10')
    Start-Sleep -Seconds 30
  }
}
function Golden([string]$url, [string]$wt, [string]$goldenFile) {
  # Read-only for guests: the probe stubs every outward effect and deletes its own probe thread. Spends about USD 0.10 to 0.60 on the golden-run key.
  if ($SkipGolden) { Log 'skip    golden run: -SkipGolden'; return $false }
  if (-not $Deno) { Log 'skip    golden run: deno is not on this computer'; return $false }
  if (-not $env:CASCADE_PROBE_SECRET) { Log 'skip    golden run: CASCADE_PROBE_SECRET is not set in this window (never paste it into a chat)'; return $false }
  $env:CASCADE_PROBE_URL = $url
  Push-Location (Join-Path $wt 'supabase\functions\messenger-concierge')
  try { Run ('golden run, focus x1, against ' + $url) { & $Deno run --allow-net --allow-env --allow-write --allow-read golden-run.ts --out $goldenFile } -Soft | Out-Null }
  finally { Pop-Location; Remove-Item Env:\CASCADE_PROBE_URL -ErrorAction SilentlyContinue }
  if ($script:LastCode -eq 2 -or $script:LastCode -eq 3) { Log ('note    golden run not usable (exit ' + $script:LastCode + ': key health or AI calls failed); nothing was deployed by it'); return $false }
  return (Test-Path $goldenFile)
}

if ($Part -eq 'A') {
  Log '== PART A: nothing live changes'
  Fresh-Worktrees
  Check-Worktrees
  $o = Run 'practice run, offline: release and undo send exactly the head files and each function''s live_ref files; the checker ignores line endings and catches a difference' { node (Join-Path $Here 'gw-check.mjs') rehearse --repo $WtFn }
  Need-Line $o 'REHEARSAL OK' 'practice run'
  Early-Checks
  Gw-Live 'live' '' 'live code of the 11 functions, each against its own live_ref (9 at the base, airbnb-email-sync and messenger-concierge-canary at 93c3242c), line endings ignored; sign-in settings; changed files covered'
  Versions 'save' (Join-Path $LogDir 'versions-A.txt') | Out-Null
  $c = (& curl.exe -s -o NUL -w '%{http_code}' -X POST ($FnUrl + '/guest-messages') | Out-String).Trim()
  if ($c -ne '401') { Stop-Release ('guest-messages without the cron secret answered ' + $c + ', expected 401 (project reachable, function guarded)') }
  Log 'ok      Supabase project reachable: guest-messages without the cron secret answers 401'
  if ($Deno) {
    Push-Location $WtFn
    try { $o = Run 'guest-messages tests at PR 179 head' { & $Deno test --allow-env --allow-read supabase/functions/guest-messages/ } } finally { Pop-Location }
  } else { Log 'skip    guest-messages tests: deno is not on this computer (the online checks ran them on the head: source-and-security green)' }
  $gb = Join-Path $LogDir 'golden-before.md'
  if (Golden ($FnUrl + '/messenger-concierge-canary') $WtBase $gb) { Log ('ok      golden table before (canary = its live code, 93c3242c, without the 24 Dec pricing and Cassy wording): ' + $gb) }
  Log 'PART A done. Bring the owner the go-live question. PART A stays good until a pinned commit, the functions branch or a live function changes, 24 hours at most.'
  exit 0
}

# ===================== PART B: LIVE (only after the owner's own go-live yes for THIS release) =====================
if (-not $OwnerYes.Trim()) { Log 'STOP: PART B needs -OwnerYes with the owner''s go-live words for this release, quoted exactly. Nothing was changed.'; exit 1 }
Log ('== PART B, LIVE. Owner''s yes: "' + $OwnerYes + '"')
Check-Worktrees
Early-Checks
$t0 = Get-Date
& $Ssh -n -o BatchMode=yes -o ConnectTimeout=20 alfred true
$sshCode = $LASTEXITCODE
$secs = [int]((Get-Date) - $t0).TotalSeconds
if ($sshCode -ne 0 -or $secs -gt 60) { Stop-Release ('the backup host alfred did not answer within 1 minute (' + $secs + ' s, exit ' + $sshCode + '); the dry-run read goes through it') }
Log ('ok      alfred answered in ' + $secs + ' s')
$va = Join-Path $LogDir 'versions-A.txt'
if (Test-Path $va) {
  Versions 'check' $va -Soft | Out-Null
  if ($script:LastCode -ne 0) { Log 'note    a version number moved since PART A: the code compare below decides (same code = go on)' }
}
Gw-Live 'live' '' 'FRESH: live code of the 11 functions is still each one''s live_ref, 9 at the base and 2 at 93c3242c (lesson 3)'
$vb = Join-Path $LogDir 'versions-B.txt'
Versions 'save' $vb | Out-Null
$since = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss') + '+00'
Log ('deploy start (UTC) ' + $since)

function Deploy([string]$slug) {
  $f = $Cfg.deploy_order | Where-Object { $_.slug -eq $slug }
  $a = @('functions', 'deploy', $slug, '--project-ref', $Ref, '--use-api', '--yes')
  if (-not $f.verify_jwt) { $a += '--no-verify-jwt' }
  Push-Location $WtFn
  try {
    Log ('-- deploy ' + $slug + ' from ' + $HeadSha.Substring(0, 8) + $(if ($f.verify_jwt) { ' (sign-in required, as config.toml)' } else { ' (--no-verify-jwt)' }))
    $dep_lines = @(Supa $a | ForEach-Object { ([string]$_).TrimEnd([char]13) })
    $code = $LASTEXITCODE
    foreach ($l in $dep_lines) { Log ('   ' + $l) }
  } finally { Pop-Location }
  # Counted as live from the first try: a deploy that failed half way is undone too.
  $script:Deployed = @($slug) + $script:Deployed
  if ($code -ne 0) { Stop-Release ('deploy ' + $slug + ' (exit ' + $code + ')') }
}

# 1. Cassy's canary (never wired to Facebook), then the golden table after (a note, not a stop: golden runs vary run to run)
Deploy 'messenger-concierge-canary'
Gw-Live $HeadSha 'messenger-concierge-canary' 'canary is PR 179 head'
$gb = Join-Path $LogDir 'golden-before.md'
$ga = Join-Path $LogDir 'golden-after.md'
if (Test-Path $gb) {
  if (Golden ($FnUrl + '/messenger-concierge-canary') $WtFn $ga) {
    Run 'golden: cases failing after but not before (a note for the summary: the canary moved from 93c3242c, so the 24 Dec pricing and Cassy wording show here too; the two-word facts change is covered by the 460 messenger-concierge tests)' { node (Join-Path $Here 'gw-golden-compare.mjs') $gb $ga } -Soft | Out-Null
  }
} else { Log 'skip    golden after: no golden table from PART A' }

# 2. The functions that only bundle facts.ts, and the reply-draft helpers
foreach ($s in @('airbnb-email-sync', 'release-expired-holds', 'submit-booking', 'telegram-expense', 'upload-booking-receipt', 'guest-reply-draft', 'staff-reply-context', 'telegram-cassy')) { Deploy $s }
Gw-Live $HeadSha 'airbnb-email-sync,release-expired-holds,submit-booking,telegram-expense,upload-booking-receipt,guest-reply-draft,staff-reply-context,telegram-cassy' 'the 8 functions are PR 179 head, sign-in settings unchanged'

# 3. Cassy on Messenger
Deploy 'messenger-concierge'
Gw-Live $HeadSha 'messenger-concierge' 'messenger-concierge is PR 179 head'

# 4. guest-messages, outside the hourly run's minutes
Wait-Hourly-Window 'the guest-messages deploy'
Deploy 'guest-messages'
Gw-Live $HeadSha 'guest-messages' 'guest-messages is PR 179 head'
$c = (& curl.exe -s -o NUL -w '%{http_code}' -X POST ($FnUrl + '/guest-messages') | Out-String).Trim()
if ($c -ne '401') { Stop-Release ('guest-messages without the cron secret answered ' + $c + ', expected 401') }
Log 'ok      guest-messages boots and still refuses a call without the cron secret (401)'

# 5. Dry run of guest-messages: sends nothing (see gw-dry.sql); proves the new code loads, reads the due list and plans each row
Wait-Hourly-Window 'the dry run'
$k = Run 'ask guest-messages for one dry run (?dry=1, the hourly job''s header from Vault)' { & $Bash (Fwd (Join-Path $RelRoot 'scripts\migrations\run-sql-on-host.sh')) (Fwd (Join-Path $Here 'gw-dry.sql')) }
$id = $null
foreach ($l in $k) { if ($l -match '^K request (\d+)$') { $id = $Matches[1] } }
if (-not $id) { Stop-Release 'the dry-run request id was not printed' }
$readTmp = Join-Path $env:TEMP 'gw-dry-read.sql'
(Get-Content (Join-Path $Here 'gw-dry-read.sql')) -replace '__ID__', $id | Set-Content -Encoding ascii $readTmp
$dl = $null
for ($i = 0; $i -lt 8; $i++) {
  Start-Sleep -Seconds 15
  $r = Run ('read the dry run answer (try ' + ($i + 1) + ')') { & $Bash (Fwd (Join-Path $RelRoot 'scripts\migrations\run-sql-on-host.sh')) (Fwd $readTmp) }
  $dl = $r | Where-Object { $_ -like 'D http *' }
  if ($dl) { break }
}
if (-not $dl) { Stop-Release 'no answer to the dry run after 2 minutes (check net._http_response for the request, and the function logs)' }
if (-not ($dl -like 'D http 200 timed_out false error - ok true dry true rpc *')) { Stop-Release ('dry run answered: ' + $dl) }
if (-not ($r -contains 'D rows with an error 0')) { Stop-Release 'the dry run lists a row with an error or a template problem' }
Log 'ok      dry run: 200, ok, dry, no row with an error (nothing was sent)'

# 6. Everything once more, by code and sign-in setting, with the repository's own drift check too
Gw-Live $HeadSha '' 'all 11 functions are PR 179 head'
Push-Location $WtFn
try {
  $o = Run 'drift check from PR 179 head (also every function''s sign-in setting)' { node scripts/check-deploy-drift.mjs --only ($Cfg.deploy_order.slug -join ',') }
} finally { Pop-Location }
Versions 'after' $vb -Soft | Out-Null
if ($script:LastCode -ne 0) { Log 'note    a version did not rise by exactly one (a retried deploy raises it twice); the code compare above is what counts' }
Log 'Changed so far: the 11 functions are PR 179 head. Nothing in the database, no message sent by this run.'

# 7. Merge PR 179 into the functions branch (merge commit, pinned head). A refused merge does not undo: the live code is right, only the branch waits.
Run 'mark PR 179 ready' { gh pr ready $Pr -R $Repo } -Soft | Out-Null
$m = Run 'merge PR 179 (merge commit, head pinned)' { gh pr merge $Pr -R $Repo --merge --match-head-commit $HeadSha } -Soft
if ($script:LastCode -ne 0) {
  Log 'STOP: the merge was refused. The live functions ARE PR 179 head (checked above); the functions branch does not have them yet. Do not undo. Tell the coordinator: merge PR 179 the same day (lesson 9).'
  exit 1
}
Run 'fetch the functions branch' { git -C $WtFn fetch --quiet origin $BaseBranch } | Out-Null
$sol = (& git -C $WtFn rev-parse ('origin/' + $BaseBranch) | Out-String).Trim()
& git -C $WtFn diff --quiet $sol $HeadSha -- supabase/functions/_shared/cascade-core/facts.ts supabase/functions/guest-messages
if ($LASTEXITCODE -ne 0) { Log ('NOTE: ' + $BaseBranch + ' at ' + $sol + ' differs from PR 179 head in the release files. Tell the coordinator.') } else { Log ('ok      ' + $BaseBranch + ' at ' + $sol + ' holds PR 179''s files') }

# 8. The first hourly run after the deploy, read back (counts only)
if ($NoWaitHourly) { Log 'skip    hourly run read: -NoWaitHourly (run gw-after.sql after the next minute 7 by hand)'; Log 'PART B done (hourly run not read).'; exit 0 }
$now = Get-Date
$target = $now.Date.AddHours($now.Hour).AddMinutes(7)
if ($target -le $now.AddMinutes(1)) { $target = $target.AddHours(1) }
Log ('wait    for the hourly guest-messages run (minute 5) to finish: reading at ' + $target.ToString('HH:mm'))
while ((Get-Date) -lt $target) { Start-Sleep -Seconds 60; Log ('wait    ' + [int]($target - (Get-Date)).TotalMinutes + ' min to the read') }
$afterTmp = Join-Path $env:TEMP 'gw-after.sql'
(Get-Content (Join-Path $Here 'gw-after.sql')) -replace '__SINCE__', $since | Set-Content -Encoding ascii $afterTmp
$a = Run 'the first hourly run after the deploy (heartbeat, message log rows by message and status)' { & $Bash (Fwd (Join-Path $RelRoot 'scripts\migrations\run-sql-on-host.sh')) (Fwd $afterTmp) }
$hb = $a | Where-Object { $_ -like 'A heartbeat *' }
# The job itself not finishing is the new code's fault: undo. A failed message row may be the channel's (Messenger, e-mail): the messages already went,
# an undo would not call them back, so it is a stop for the coordinator to judge, not an automatic undo.
if (-not ($hb -like 'A heartbeat ran since the deploy, succeeded, failures in a row 0')) { Stop-Release ('hourly run after the deploy: ' + $hb) }
if (-not ($a -contains 'A log rows failed since the deploy 0')) {
  Log 'STOP (no undo): a guest message row failed since the deploy. The A log lines above give message, channel and status. Tell the coordinator; undo.ps1 is ready if the cause is the new code.'
  exit 1
}
Log 'PART B done: live, the dry run and the first hourly run are clean.'
exit 0
