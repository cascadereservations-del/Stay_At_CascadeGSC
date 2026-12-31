# Release-ChecklistCards.ps1 - the card checklist (Staff 3.11.34). Windows PowerShell 5.1.
# LESSON (31 Dec 2026): never move this web app with clasp signed in as rocloyd87. Google then runs it as rocloyd87, which may not send mail
# (?action=selftest says mail:false). Release it in the editor as cascadereservations: Deploy > Manage deployments > edit > version > Deploy.
# Order: 1 server (four photos are complete), 2 report e-mail, 3 app. Stops at the first failure; run it again and finished steps are skipped.
# The server goes first: before it, a report with four photos is marked Incomplete and the fee card is held back.
$ErrorActionPreference = 'Stop'
$env:SUPABASE_YES = 'true'
$org = 'cascadereservations-del'; $ref = 'qkgfhsdppslwunarczeq'; $sol = 'codex/cascade-waves-0-1-sol'; $fn = 'submit-cleaning'
$server = @{ Repo = "$org/Stay_At_CascadeGSC"; N = 218; Sha = '0e26580d61c564b6f77b8ed055d0ddb6923ca291' }
$app    = @{ Repo = "$org/Cascade-Staff"; N = 100; Sha = '4b1fc35260759795e60009d629913ee33b5f2f21' }
$mail   = @{ Repo = "$org/CH-Cleaners-Checklist"; N = 5; Sha = '5b78519f56fa9f52f7077286534672ecb171de34' }
# the report e-mail's Google script: what is live today (18 Dec), and the reviewed files
$scriptId = '1BKvEcv_L-U84R_4Z1xzZWgOf_E4RrxjlCf6x_G9EQWGXGXggNTWRO3Fq'; $depId = 'AKfycbxNPXXbihH0kO0_dRETzcNeqXTH0xV1B_PxnCln6D7p5CK53W-smpVmoI59ZcqTt3L8'
$oldGas = '65d245a81adfb8181a24f4afb46446d068e8fe4bdc12caf6c7927380e03595df fae0412aa479a170e17b946e26b54538ee536c2103e43a0e14668b7c3b7af22c'
$newGas = '58811557c306c0a959849cac3aa3e5bd78dbc3f5c055a59971c5a9006298e27a 0de7e2f3d6ae4bd44af0f4b0d76e150edba7e7238ad2d5466990e1e315afaae6'
$clasp = "$env:APPDATA\npm\clasp.cmd"; $gasDesc = 'v3.12 card checklist e-mail'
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
function Clasp($dir, [string[]]$a) { Push-Location $dir; try { $o = & $clasp @a; Check "clasp $($a[0])" } finally { Pop-Location }; $o }
function Get-Gas($name, $version) {
  $dir = "$work\$name"; New-Item -ItemType Directory -Force $dir | Out-Null
  $a = @('clone-script', $scriptId); if ($version) { $a += $version }
  Clasp $dir $a | Out-Null
  $files = (Get-ChildItem $dir -File | Where-Object { $_.Name -ne '.clasp.json' } | ForEach-Object { $_.Name } | Sort-Object) -join ' '
  if ($files -ne 'AirbnbEmailSync.js appsscript.json Code.js ReportEmail.js') { throw "the Google script holds other files than expected: $files" }
  @{ Dir = $dir; Hash = "$(LfHash "$dir\Code.js") $(LfHash "$dir\ReportEmail.js")"; Rest = "$(LfHash "$dir\AirbnbEmailSync.js") $(LfHash "$dir\appsscript.json")" }
}
function Get-Served { $l = @(Clasp $work @('list-deployments', $scriptId) | Where-Object { $_ -match "$depId @(\d+)" }); if ($l.Count -ne 1) { throw 'the live web app deployment was not found' }; $null = $l[0] -match "$depId @(\d+)"; $Matches[1] }
function Test-Gas {   # the script's own check that Google still lets it use Drive, the sheet and mail
  for ($i = 0; $i -lt 4; $i++) {
    if ($i) { Start-Sleep 8 }
    try { $c = (Invoke-WebRequest -UseBasicParsing "https://script.google.com/macros/s/$depId/exec?action=selftest").Content; Write-Host "   self-test: $c"; if ($c -match '"ok":true,"checks"') { return $true } } catch { Write-Host "   self-test: $($_.Exception.Message)" }
  }
  $false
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
  $was = Get-Served
  $served = Get-Gas 'mail-served' $was
  if ($served.Hash -eq $newGas) { Ok 'already live' } else {
    if ($served.Hash -ne $oldGas) { throw 'the live Google script is not the known version. The e-mail was not changed; the server is live.' }
    $g = Get-Gas 'mail-before' ''
    if (@($oldGas, $newGas) -notcontains $g.Hash) { throw 'the Google script was edited since. The e-mail was not changed; the server is live.' }
    if ($g.Hash -ne $newGas) {
      Copy-Item $g.Dir "$work\mail-push" -Recurse
      foreach ($f in 'Code', 'ReportEmail') {
        $b64 = (gh api "repos/$($mail.Repo)/contents/$f.gs?ref=$($mail.Sha)" --jq .content) -join ''; Check "read $f"
        [IO.File]::WriteAllBytes("$work\mail-push\$f.js", [Convert]::FromBase64String($b64))
      }
      if ("$(LfHash "$work\mail-push\Code.js") $(LfHash "$work\mail-push\ReportEmail.js")" -ne $newGas) { throw 'the new e-mail files are not the reviewed ones' }
      Clasp "$work\mail-push" @('push', '--force') | Out-Null
      $back = Get-Gas 'mail-after' ''
      if ($back.Hash -ne $newGas -or $back.Rest -ne $g.Rest) { throw 'the script read back is not the reviewed one. The web app still serves the old version.' }
    }
    $v = (Clasp $g.Dir @('create-version', $gasDesc)) -join ' '
    if ($v -notmatch 'version (\d+)') { throw 'no version number came back. The web app still serves the old version.' }
    $nv = $Matches[1]
    Clasp $g.Dir @('update-deployment', $depId, '-V', $nv, '-d', $gasDesc) | Out-Null
    if ((Get-Served) -ne $nv -or -not (Test-Gas)) {
      Clasp $g.Dir @('update-deployment', $depId, '-V', $was, '-d', 'v3.11 report e-mail v2') | Out-Null
      throw "version $nv did not pass its self-test, so the e-mail is back on version $(Get-Served)."
    }
    Ok "live as version $nv (it was $was), self-test passed"
    Write-Host "   To undo the e-mail: cd `"$($g.Dir)`"; & `"$clasp`" update-deployment $depId -V $was"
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
