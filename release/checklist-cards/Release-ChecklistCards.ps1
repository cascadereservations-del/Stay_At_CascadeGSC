# Release-ChecklistCards.ps1 - the card checklist (Staff 3.11.34). Windows PowerShell 5.1.
# Order: 1 server (four photos are complete), 2 report e-mail, 3 app. Stops at the first failure; run it again and finished steps are skipped.
# The server goes first: before it, a report with four photos is marked Incomplete and the fee card is held back.
param([string]$ScriptId = '', [string]$DeploymentId = '')
$ErrorActionPreference = 'Stop'
$env:SUPABASE_YES = 'true'
$org = 'cascadereservations-del'; $ref = 'qkgfhsdppslwunarczeq'; $sol = 'codex/cascade-waves-0-1-sol'; $fn = 'submit-cleaning'
$server = @{ Repo = "$org/Stay_At_CascadeGSC"; N = 218; Sha = '0e26580d61c564b6f77b8ed055d0ddb6923ca291' }
$app    = @{ Repo = "$org/Cascade-Staff"; N = 100; Sha = '4b1fc35260759795e60009d629913ee33b5f2f21' }
$mail   = @{ Repo = "$org/CH-Cleaners-Checklist"; N = 5; Sha = '5b78519f56fa9f52f7077286534672ecb171de34' }
$codeHash = '58811557c306c0a959849cac3aa3e5bd78dbc3f5c055a59971c5a9006298e27a'
$oldHash  = '75540378e658b64ea6b79b5f9f492b8e6497d859eda4877004161274ecdac368'
$newHash  = '0de7e2f3d6ae4bd44af0f4b0d76e150edba7e7238ad2d5466990e1e315afaae6'
$clasp = '@google/clasp@2.4.2'; $gasDesc = 'v3.12 card checklist e-mail'
$work = "C:\Cascade-Backups\checklist-cards-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
$sb = "$env:USERPROFILE\.local\bin\supabase.exe"
New-Item -ItemType Directory -Force $work | Out-Null

function Step($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Ok($t) { Write-Host "   OK  $t" -ForegroundColor Green }
function Check($t) { if ($LASTEXITCODE -ne 0) { throw "$t failed (exit $LASTEXITCODE)" } }
function Supa([string[]]$a) { if (Test-Path $sb) { & $sb @a } else { & npx.cmd --yes supabase@3.6.0 @a } }
function LfHash($path) {
  $t = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8).Replace("`r`n", "`n").TrimEnd()
  -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($t)) | ForEach-Object { $_.ToString('x2') })
}
function Get-Pr($p) { $j = (gh api "repos/$($p.Repo)/pulls/$($p.N)") -join "`n"; Check "read PR $($p.N)"; ConvertFrom-Json $j }
function Test-Pr($p) {
  $x = Get-Pr $p
  if ($x.merged) { Ok "$($p.Repo) #$($p.N) is already merged"; return }
  if ($x.state -ne 'open' -or $x.head.sha -ne $p.Sha) { throw "$($p.Repo) #$($p.N) is not the reviewed version" }
  $c = ConvertFrom-Json ((gh api "repos/$($p.Repo)/commits/$($p.Sha)/check-runs?per_page=100") -join "`n"); Check 'read checks'
  $bad = @($c.check_runs | Where-Object { $_.status -ne 'completed' -or @('success', 'neutral', 'skipped') -notcontains $_.conclusion })
  if ($bad.Count -gt 0) { throw "$($p.Repo) #$($p.N): checks not green: $(($bad | ForEach-Object { $_.name }) -join ', ')" }
  Ok "$($p.Repo) #$($p.N) is the reviewed version"
}
function Test-Push { try { (((gh api "repos/$($app.Repo)") -join "`n") | ConvertFrom-Json).permissions.push -eq $true } catch { $false } }
function Select-Account {   # a saved GitHub account that may merge, for this run only; the laptop's own setting is not changed
  if (Test-Push) { return $true }
  $names = @([regex]::Matches(((gh auth status) -join "`n"), 'account (\S+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
  foreach ($n in $names) {
    $env:GH_TOKEN = (gh auth token --user $n) -join ''
    if ($env:GH_TOKEN -and (Test-Push)) { Ok "using the GitHub account $n for this run"; return $true }
    Remove-Item Env:GH_TOKEN -ErrorAction SilentlyContinue
  }
  $global:LASTEXITCODE = 0
  $false
}
function Merge-Pr($p) {
  if ((Get-Pr $p).merged) { return }
  gh api -X PUT "repos/$($p.Repo)/pulls/$($p.N)/merge" -f merge_method=merge -f "sha=$($p.Sha)" | Out-Null; Check "merge PR $($p.N)"
  Ok "merged $($p.Repo) #$($p.N)"
}
function Get-Sol($dir) { git clone -q --depth 1 --branch $sol "https://github.com/$($server.Repo).git" $dir; Check 'clone the server code' }
function Test-Sync($dir) {
  Push-Location $dir
  try { $o = (node scripts/check-deploy-drift.mjs --only $fn) -join "`n" } finally { Pop-Location }
  $global:LASTEXITCODE = 0
  if ($o -match "(?m)^\s*$fn\s+in sync") { return $true }
  Write-Host $o; return $false
}
function Clasp($dir, [string[]]$a) { Push-Location $dir; try { $o = & npx.cmd -y $clasp @a; Check "clasp $($a[0])" } finally { Pop-Location }; $o }
function Get-Gas($name, $version) {
  $dir = "$work\$name"; New-Item -ItemType Directory -Force $dir | Out-Null
  $a = @('clone', $ScriptId); if ($version) { $a += $version }
  Clasp $dir $a | Out-Null
  $code = @(Get-ChildItem $dir -File | Where-Object { $_.BaseName -eq 'Code' }); $rep = @(Get-ChildItem $dir -File | Where-Object { $_.BaseName -eq 'ReportEmail' })
  if ($code.Count -ne 1 -or $rep.Count -ne 1) { throw 'the live Google script does not hold one Code and one ReportEmail file' }
  @{ Dir = $dir; Report = $rep[0].FullName; CodeHash = (LfHash $code[0].FullName); Hash = (LfHash $rep[0].FullName) }
}

try {
  Step 'Checks first (nothing is changed)'
  gh auth status | Out-Null; Check 'GitHub sign-in (run: gh auth login)'
  $canMerge = Select-Account
  $server, $app, $mail | ForEach-Object { Test-Pr $_ }
  Supa @('functions', 'list', '--project-ref', $ref) | Out-Null; Check 'Supabase sign-in (run: supabase login)'
  Ok 'Supabase is signed in'
  $merged = (Get-Pr $server).merged
  Get-Sol "$work\server-before"
  $sync = Test-Sync "$work\server-before"
  if (-not $merged -and -not $sync) { throw "the live $fn is not what GitHub has. Nothing was changed; show this to Claude." }

  Step '1 of 3  Server: four photos before and after are complete'
  if ($merged -and $sync) { Ok 'already live' } else {
    Merge-Pr $server
    Get-Sol "$work\server"
    if (-not (Select-String -Path "$work\server\supabase\functions\$fn\index.ts" -Pattern 'submit-cleaning v33' -Quiet)) { throw 'the merged code is not v33' }
    Push-Location "$work\server"
    try { Supa @('functions', 'deploy', $fn, '--project-ref', $ref, '--use-api'); Check 'server deploy' } finally { Pop-Location }
    if (-not (Test-Sync "$work\server")) { throw 'the live server is not the merged version' }
    Ok 'live and checked'
  }

  Step '2 of 3  Report e-mail: the new design with the stay cost'
  if (-not $ScriptId) {
    $ids = @(Get-ChildItem 'C:\Cascade-Backups' -Recurse -Force -Filter '.clasp.json' -ErrorAction SilentlyContinue |
      Where-Object { @(Get-ChildItem $_.DirectoryName -File -Filter 'ReportEmail.*').Count -gt 0 } |
      ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).scriptId } | Sort-Object -Unique)
    if ($ids.Count -ne 1) { throw "found $($ids.Count) saved ids for the report e-mail script. The server is live. Show this to Claude." }
    $ScriptId = $ids[0]
  }
  $g = Get-Gas 'mail-before' ''
  if ($g.CodeHash -ne $codeHash -or @($oldHash, $newHash) -notcontains $g.Hash) { throw 'the live Google script is not the version on GitHub. The e-mail was not changed; the server is live.' }
  $deps = @(Clasp $g.Dir @('deployments') | Where-Object { $_ -match '^- (\S+) @(\d+)' } | ForEach-Object { $null = $_ -match '^- (\S+) @(\d+)'; [pscustomobject]@{ Id = $Matches[1]; Version = [int]$Matches[2] } })
  if ($DeploymentId) { $deps = @($deps | Where-Object { $_.Id -ceq $DeploymentId }) }
  elseif ($deps.Count -gt 1) { $top = ($deps | Measure-Object Version -Maximum).Maximum; $deps = @($deps | Where-Object { $_.Version -eq $top }) }
  if ($deps.Count -ne 1) { throw 'could not tell which web app deployment is the live one. The e-mail was not changed; the server is live.' }
  $dep = $deps[0]
  $served = Get-Gas 'mail-served' ([string]$dep.Version)
  if ($served.Hash -eq $newHash) { Ok 'already live' } else {
    if ($served.Hash -ne $oldHash) { throw 'the version the web app serves is not the one on GitHub. The e-mail was not changed; the server is live.' }
    if ($g.Hash -ne $newHash) {
      $b64 = (gh api "repos/$($mail.Repo)/contents/ReportEmail.gs?ref=$($mail.Sha)" --jq .content) -join ''; Check 'read the new e-mail file'
      Copy-Item $g.Dir "$work\mail-push" -Recurse
      $to = Join-Path "$work\mail-push" (Split-Path -Leaf $g.Report)
      [IO.File]::WriteAllBytes($to, [Convert]::FromBase64String($b64))
      if ((LfHash $to) -ne $newHash) { throw 'the new e-mail file is not the reviewed one' }
      Clasp "$work\mail-push" @('push', '--force') | Out-Null
      $back = Get-Gas 'mail-after' ''
      if ($back.Hash -ne $newHash -or $back.CodeHash -ne $codeHash) { throw 'the script read back is not the reviewed one. The web app still serves the old version.' }
    }
    $v = (Clasp $g.Dir @('version', $gasDesc)) -join ' '
    if ($v -notmatch 'version (\d+)') { throw 'no version number came back. The web app still serves the old version.' }
    $nv = $Matches[1]
    Clasp $g.Dir @('deploy', '-i', $dep.Id, '-V', $nv, '-d', $gasDesc) | Out-Null
    Ok "live as version $nv (it was $($dep.Version))"
    Write-Host "   To undo the e-mail: cd `"$($g.Dir)`"; npx.cmd -y $clasp deploy -i $($dep.Id) -V $($dep.Version)"
  }
  if ($canMerge) { Merge-Pr $mail }

  Step '3 of 3  App: Staff 3.11.34 with the card checklist'
  if (-not $canMerge -and -not (Get-Pr $app).merged) {
    Write-Host ''; Write-Host 'SERVER AND E-MAIL ARE LIVE. Tell Claude: it merges the app from its side.' -ForegroundColor Green
    exit 0
  }
  Merge-Pr $app
  $live = $false
  for ($i = 0; $i -lt 40 -and -not $live; $i++) {
    if ($i) { Start-Sleep 15 }
    try { $live = (Invoke-WebRequest -UseBasicParsing "https://$org.github.io/Cascade-Staff/checklist/sw.js?t=$(Get-Random)").Content -match 'ch-shell-v17-cards' } catch { }
  }
  if (-not $live) { throw 'merged, but GitHub Pages does not show it after 10 minutes. Run this again in a while.' }
  Ok 'live on the website'

  Write-Host ''; Write-Host 'ALL LIVE: server, app and report e-mail.' -ForegroundColor Green
} catch {
  Write-Host ''; Write-Host "STOPPED: $($_.Exception.Message)" -ForegroundColor Red
  Write-Host 'Everything marked OK above is done. Running it again skips the finished steps.' -ForegroundColor Yellow
  exit 1
}
